#!/usr/bin/env bash
# Render local text only. No SQL*Plus, RMAN, ASMCMD or SRVCTL invocation.
set -Eeuo pipefail
umask 077
cd "$(dirname "$0")"
sha256sum --check --quiet manifest.sha256
source ./standby-site.sh
source ./standby-setup.sh
set_standby_guard
IFS='|' read -r tag dbid db src role cdb incarnation < <(grep '^ID|' snapshot/source.txt)
[[ $dbid == "$EXPECTED_DBID" && $src == "${SOURCE_UNIQUE^^}" && $role == 'PHYSICAL STANDBY' && $incarnation =~ ^[0-9]+$ ]]
out=$(mktemp -d "$PWD/manual-$NEW_UNIQUE.XXXXXXXX")
cd "$out"
cat > 00-START-HERE.txt <<TXT
DR2 manual build for $NEW_UNIQUE on $TARGET_HOST  |  DBID $dbid
DR1 $src, backup $CF_HANDLE, resetlogs SCN $incarnation
Active $ORACLE_SID on $ACTIVE_NODE, offline $PEER_SID on $PEER_NODE
DATA $DATA, RECO $FRA, wallet /u05/wallets/$NEW_UNIQUE/tde

Generation did not run any database commands. Check the targets, backup coverage,
free space, staging and credentials yourself. The review files are private.
Choose either manual execution or the normal build. Do not run both.
Manual execution does not create automated restore or finish markers.

Work as the Oracle owner in this directory on $TARGET_HOST. Keep this directory
under its original kit. Use one fresh Bash session for the numbered Bash steps.
Copy each command or complete here-document separately. Read each result before
continuing. Never source this directory or run all files in a loop. Stop on any
error, unexpected output or conflicting file. A failed command can close the
subshell. Do not repeat completed operations after an interruption.

01 sets the environment. 02 is optional if stage was completed. 03 checks the
host. 04 starts a new temporary instance. 05-09 restore, mount and compare.
10-12 check local files and add only missing standby groups. 13-15 create the
shared RAC files and register the two instances. 16-17 verify and finish.
The reference*.txt files are inputs and evidence. Never execute references
separately. SQL and RMAN files are called from the Bash steps after review.
No primary change or recovery start is part of this build. Read 90 only after
the DBA has separately confirmed that direct transport already exists.
TXT
cp ../generated/init.ora reference-init.ora.txt
cp ../generated/instance.ora reference-instances.ora.txt
cp ../generated/handoff.txt reference-handoff.txt
cp ../generated/redo-plan.txt reference-redo.txt
cp ../generated/control.rman reference-control.rman.txt
cp ../generated/preview.rman reference-preview.rman.txt
cp ../generated/restore.rman reference-restore.rman.txt
cp ../generated/datafile-inventory.txt reference-datafiles.txt
cp ../generated/tempfile-ids.txt reference-tempfile-ids.txt
cp ../generated/source-orl reference-threads.txt
awk -F'|' '$1=="TDEHASH" {print $3"  "$2}' ../snapshot/source.txt > reference-wallet.sha256.txt
[[ $(wc -l < reference-wallet.sha256.txt) == 2 ]]
{
 cat <<'BASH'
# Bash. From this manual directory, start a separate shell with: bash --noprofile --norc
set -Eeuo pipefail
umask 077
unset TWO_TASK LOCAL ORACLE_PDB_SID SQLPATH ORACLE_PATH ORACLE_UNQNAME
[[ $PWD =~ ^/[a-zA-Z0-9_./-]+$ ]] || { echo "Use a simple working path"; exit 1; }
export LC_ALL=C NLS_LANG=AMERICAN_AMERICA.AL32UTF8
BASH
 for var in SOURCE_UNIQUE PRIMARY_UNIQUE TARGET_HOST ORACLE_HOME ORACLE_SID GRID_HOME ASM_SID TARGET_ADMIN NEW_UNIQUE DATA FRA RA_LIB RA_WALLET; do
  printf 'export %s=%q\n' "$var" "${!var}"
 done
 cat <<'BASH'
[[ $(id -u) != 0 && $(hostname -f) == "$TARGET_HOST" ]] || { echo "Wrong owner or host"; exit 1; }
export PATH="$ORACLE_HOME/bin:/usr/bin:/bin" LD_LIBRARY_PATH="$ORACLE_HOME/lib"
wallet="/u05/wallets/$NEW_UNIQUE/tde"
pw="$ORACLE_HOME/dbs/orapw$ORACLE_SID"
sp="$ORACLE_HOME/dbs/spfile$ORACLE_SID.ora"
asm_local(){ ORACLE_HOME="$GRID_HOME" ORACLE_SID="$ASM_SID" LD_LIBRARY_PATH="$GRID_HOME/lib" "$GRID_HOME/bin/asmcmd" "$@"; }
sha256sum -c manual.sha256.txt
srvctl config database > registered.dat
cat registered.dat
for name in "$NEW_UNIQUE" "$SOURCE_UNIQUE" "$PRIMARY_UNIQUE"; do if grep -ixFq "$name" registered.dat; then echo "Database already registered here: $name"; exit 1; fi; done
asm_local lsdg
findmnt -M /u05
# Before any changes, review the collected inventory in reference-handoff.txt.
# STOP unless both SIDs are unused, this is a dedicated target cluster, the
# target namespace is free, and both nodes have the expected homes and ACFS.
BASH
} > 01-environment.txt
cat > 02-optional-staging.txt <<'BASH'
# Bash. Skip if already staged. Enter the protected directory path, never a password.
read -r -p 'Absolute credential directory: ' input
[[ $input == /* && -O $input && $(stat -c %a "$input") == 700 && $(realpath "$input") == "$input" ]]
manifest="$PWD/reference-wallet.sha256.txt"
(cd "$input" && sha256sum -c "$manifest")
[[ $(findmnt -rn -M /u05 -o FSTYPE) == acfs && $(realpath -m "$wallet") == "$wallet" ]]
mkdir -p "$wallet"
[[ -O $wallet && $(stat -c %a "$wallet") == 700 && $(findmnt -rn -T "$wallet" -o TARGET) == /u05 ]]
# No replacements. Stop if any destination exists.
new_copy(){ [[ -f $1 && -s $1 && ! -L $1 && ! -e $2 && ! -L $2 ]] || return 1; (set -C; cat "$1" > "$2"); cmp "$1" "$2"; }
new_copy "$input/ewallet.p12" "$wallet/ewallet.p12"
new_copy "$input/cwallet.sso" "$wallet/cwallet.sso"
new_copy "$input/orapw" "$pw"
BASH
cat > 03-preflight.txt <<'BASH'
# Bash. Check usable ASM space against reference-handoff.txt, redo, tempfiles and FRA.
[[ $(findmnt -rn -T "$wallet" -o TARGET) == /u05 && $(findmnt -rn -M /u05 -o FSTYPE) == acfs ]]
manifest="$PWD/reference-wallet.sha256.txt"
(cd "$wallet" && sha256sum -c "$manifest")
[[ -s $pw && -r $RA_LIB && -r $RA_WALLET/cwallet.sso ]]
for f in "$sp" "$sp.pre-rac" "$ORACLE_HOME/dbs/init$ORACLE_SID.ora" "$ORACLE_HOME/dbs/spfile.ora"; do [[ ! -e $f && ! -L $f ]] || exit 1; done
asm_local ls "$DATA/" > data-root.dat
asm_local ls "$FRA/" > reco-root.dat
cat data-root.dat reco-root.dat
for reserved in "$NEW_UNIQUE" "$PRIMARY_UNIQUE" "$SOURCE_UNIQUE"; do
if awk -v n="$reserved/" '{for(i=1;i<=NF;i++) if(toupper($i)==toupper(n)) found=1} END {exit !found}' data-root.dat reco-root.dat; then echo "Existing ASM namespace"; exit 1; fi
done
# STOP if the target namespace already exists in either listing.
if sqlplus -L -s / as sysdba > idle-check.dat 2>&1 <<'SQL'
whenever sqlerror exit failure
select instance_name,status from v$instance;
exit
SQL
then echo "Instance running"; exit 1; fi
cat idle-check.dat
grep -q 'ORA-01034' idle-check.dat || exit 1
# Proceed ONLY on ORA-01034 indicating the unused local instance.
mkdir -p "$TARGET_ADMIN/$NEW_UNIQUE/adump"
BASH
cat > 04-start-nomount.txt <<'BASH'
# Bash. Review reference-init.ora.txt first.
sqlplus -L / as sysdba <<SQL
whenever sqlerror exit failure
whenever oserror exit failure
create spfile from pfile='$PWD/reference-init.ora.txt';
startup nomount
select instance_name,status from v\$instance;
show parameter db_unique_name
exit
SQL
# Confirm the intended DR2 SID and unique name, status STARTED.
BASH
echo 'rman target / nocatalog cmdfile=reference-control.rman.txt' > 05-restore-control.txt
header='whenever sqlerror exit failure
whenever oserror exit failure
set define off
set echo off heading off feedback off pages 0 lines 32767 trimspool on tab off'
cat > 06-mount-and-compare.txt <<EOF
# Bash. Mount the restored standby control file. The diff must be empty.
sqlplus -L -s / as sysdba <<'SQL'
$header
alter database mount standby database;
$guard
declare n number;
begin
 select count(*) into n from v\$database where resetlogs_change#=$incarnation and controlfile_type='STANDBY';
 if n<>1 then raise_application_error(-20217,'Wrong standby control file or incarnation'); end if;
end;
/
select con_id,status,wallet_type,wrl_parameter from v\$encryption_wallet;
spool mounted-files.dat
select 'DF|'||file#||'|'||creation_change# from v\$datafile;
select 'TF|'||file# from v\$tempfile;
spool off
exit
SQL
cut -d'|' -f1-3 reference-datafiles.txt | sort > expected.dat
grep '^DF|' mounted-files.dat | sort > actual.dat
diff -u expected.dat actual.dat
awk -F'|' '\$1=="TF"{print \$2}' mounted-files.dat | sort -u > actual-temp.dat
diff -u reference-tempfile-ids.txt actual-temp.dat
# STOP unless original ASM namespaces are unreachable and the /u05 TDE wallet is open on DR2.
EOF
echo 'rman target / nocatalog cmdfile=reference-preview.rman.txt' > 07-preview.txt
echo '# STOP unless the preview and required recovery range are acceptable.' >> 07-preview.txt
echo 'rman target / nocatalog cmdfile=reference-restore.rman.txt' > 08-restore-datafiles.txt
cat > 09-inventory.txt <<EOF
# Bash. Resolve actual ASM control file names after restore. Do not guess OMF paths.
sqlplus -L -s / as sysdba <<'SQL'
$header
$guard
select file#,name,error from v\$datafile_header;
select file#,name from v\$tempfile;
select group#,type,status,member from v\$logfile order by group#;
select thread#,bytes,blocksize,status from v\$standby_log;
select con_id,wrl_parameter,status,wallet_type from v\$encryption_wallet;
spool actual-controls.dat
select name from v\$controlfile order by name;
spool off
exit
SQL
# STOP for file errors, foreign paths, unusable TDE keys or inherited redo
# groups needing repair. Reconcile these locally with the DBA before continuing.
EOF
sql_step(){
 local fn=$1
 echo "# Bash. Review the SQL before submitting this complete block."
 echo "sqlplus -L -s / as sysdba <<'SQL'"
 echo "$header"
 "$fn"
 echo "exit"
 echo "SQL"
}
sql_step verify_restore_sql > 10-verify-restore.txt
cat > 11-check-members.txt <<EOF
# Bash. All members must be readable on target storage.
sqlplus -L -s / as sysdba <<'SQL'
$header
$guard
spool actual-members.dat
select member from v\$logfile union all select name from v\$controlfile;
spool off
exit
SQL
EOF
cat >> 11-check-members.txt <<'BASH'
grep '^+' actual-members.dat > check-members.dat
while IFS= read -r member; do asm_local ls "$member" || exit 1; done < check-members.dat
BASH
sql_step add_srl_sql > 12-add-missing-standby-groups.txt
cat > 13-prepare-rac.txt <<'BASH'
# Bash. Use only the two control file names discovered at step 09.
mapfile -t controls < <(grep '^+' actual-controls.dat)
[[ ${#controls[@]} == 2 ]]
for f in "${controls[@]}"; do [[ $f =~ ^\+[a-zA-Z0-9_./-]+$ ]] || exit 1; done
printf '%s\n' "${controls[@]}" | grep -iF "$DATA/$NEW_UNIQUE/"
printf '%s\n' "${controls[@]}" | grep -iF "$FRA/$NEW_UNIQUE/"
sed -e 's/^\*\.cluster_database=FALSE/*.cluster_database=TRUE/' -e '/^\*\.control_files=/d' -e '/^\*\.undo_tablespace=/d' reference-init.ora.txt > rac.ora
echo "*.control_files='${controls[0]}','${controls[1]}'" >> rac.ora
cat reference-instances.ora.txt >> rac.ora
cat rac.ora
asm_local ls "$DATA/$NEW_UNIQUE/"
# STOP if the shared password file or SPFILE alias already exists. Confirm both
# instance mappings, thread, undo, shared TDE, audit directory and redo layout.
BASH
cat > 14-shared-files-and-shutdown.txt <<EOF
# Bash. This step creates shared files and stops ONLY the verified bootstrap DR2.
asm_local pwcopy "\$pw" "$DATA/$NEW_UNIQUE/orapw$NEW_UNIQUE"
asm_local ls "$DATA/$NEW_UNIQUE/orapw$NEW_UNIQUE"
sqlplus -L / as sysdba <<SQL
$header
EOF
# Keep dollar signs literal in the unquoted SQL input except for the DBA's PWD.
verify_restore_sql | sed 's/\$/\\$/g' >> 14-shared-files-and-shutdown.txt
cat >> 14-shared-files-and-shutdown.txt <<EOF
create spfile='$DATA/$NEW_UNIQUE/spfile$NEW_UNIQUE.ora' from pfile='\$PWD/rac.ora';
exit
SQL
asm_local ls "$DATA/$NEW_UNIQUE/spfile$NEW_UNIQUE.ora"
# Confirm the shared files before the shutdown.
sqlplus -L / as sysdba <<'SQL'
$header
$guard
shutdown immediate
exit
SQL
EOF
cat >> 14-shared-files-and-shutdown.txt <<'BASH'
[[ -f $sp && ! -L $sp && ! -e $sp.pre-rac && ! -L $sp.pre-rac ]]
mv -n -- "$sp" "$sp.pre-rac"
[[ ! -e $sp ]]
BASH
cp ../generated/clusterware.review 15-register-rac.txt
echo "srvctl config database -db $NEW_UNIQUE" >> 15-register-rac.txt
echo "# Expect $ORACLE_SID on $ACTIVE_NODE running and $PEER_SID on $PEER_NODE offline." >> 15-register-rac.txt
{
 sql_step verify_rac_sql
 sql_step verify_storage_sql
 cat 11-check-members.txt
 cat <<EOF
sqlplus -L -s / as sysdba <<'SQL'
$header
$guard
spool target-threads.dat
select 'ORL|'||thread#||'|'||count(*)||'|'||max(bytes) from v\$log group by thread#;
spool off
exit
SQL
grep '^ORL|' target-threads.dat | sort > actual-threads.dat
diff -u reference-threads.txt actual-threads.dat
EOF
} > 16-verify-rac-and-storage.txt
cat > 17-finish.txt <<EOF
# Bash. Only after all layout checks pass and the thread diff is empty.
sqlplus -L / as sysdba <<'SQL'
$header
$guard
alter system set standby_file_management=AUTO scope=both sid='*';
select db_unique_name, database_role, open_mode, current_scn from v\$database;
exit
SQL
# STOP HERE for a build without primary interaction. Keep the verification output.
EOF
cat > 90-optional-recovery.txt <<EOF
# OPTIONAL. Outside the build. Do not proceed without confirmed transport and
# archived log coverage. Only DR2 is modified. Oracle may request logs from
# the primary. Skip this entire file when zero primary contact is required.
# Review the output of 16 and 17 and verify $PRIMARY_TNS resolves to the primary.
sqlplus -L / as sysdba <<'SQL'
$header
$guard
alter system set fal_server='$PRIMARY_TNS' scope=both sid='*';
alter database recover managed standby database disconnect from session;
select process,status,thread#,sequence# from v\$managed_standby;
select * from v\$archive_gap;
select name,value,datum_time from v\$dataguard_stats;
exit
SQL
# Verify increasing applied sequences on both threads over time.
EOF
# Check the generated Bash syntax without executing any customer commands.
for step in 0[1-9]-*.txt 1[0-7]-*.txt 90-*.txt; do
 bash -n "$step"
done
sha256sum [0-9]*.txt reference-*.txt > manual.sha256.txt
echo "Review only. No Oracle commands executed. Open $out/00-START-HERE.txt"
