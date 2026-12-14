#!/usr/bin/env bash
# Run on the selected primary host. Write only inside a new protected directory on transfer storage.
set +x
set -Eeuo pipefail
umask 077
ulimit -c 0
die(){ echo "STOP: $*" >&2; exit 1; }
[[ $# == 1 || $# == 2 ]] || die "Use --preview or TRANSFER_DIRECTORY EXPECTED_DB_UNIQUE_NAME"
dest=$1
expected=${2:-}
[[ $dest == --preview || $expected =~ ^[A-Za-z][A-Za-z0-9_]{0,29}$ ]] || die "Invalid expected unique name"
preview=0
if [[ $dest == --preview ]]; then preview=1; expected=; fi
[[ $(id -u) != 0 && ${ORACLE_SID:-} =~ ^[A-Za-z][A-Za-z0-9_]{0,29}$ && -x ${ORACLE_HOME:?Set the local database environment}/bin/sqlplus ]] || die "Use the test instance owner environment"
[[ -O $ORACLE_HOME/bin/oracle && -O $ORACLE_HOME/bin/sqlplus ]] || die "Run as the local Oracle database software owner"
if (( ! preview )); then
 [[ $dest != "$ORACLE_HOME" && $dest != "$ORACLE_HOME/"* && $dest =~ ^(/[a-zA-Z0-9_.-]+)+$ && -d $dest && -O $dest && -w $dest && $(realpath "$dest") == "$dest" && $(stat -c %a "$dest") == 700 ]] || die "Use an approved Oracle-owned mode 700 transfer directory, absolute path"
fi
unset TWO_TASK LOCAL ORACLE_PDB_SID SQLPATH ORACLE_PATH ORACLE_UNQNAME
export ORACLE_HOME ORACLE_SID PATH="$ORACLE_HOME/bin:/usr/bin:/bin" LD_LIBRARY_PATH="$ORACLE_HOME/lib"
export LC_ALL=C NLS_LANG=AMERICAN_AMERICA.AL32UTF8 ORA_PLUS_AUTOEXEC=DISABLE
profile="$ORACLE_HOME/sqlplus/admin/glogin.sql"
if [[ -e $profile ]]; then
 [[ -r $profile ]] || die "Cannot inspect local SQL*Plus profile"
 awk 'BEGIN{ok=1} {s=toupper($0); sub(/^[ \t]+/,"",s); if(s=="" || s~/^(REM([ \t]|$)|--)/) next;
 if(s~/^(COL(UMN)?|SET[ \t]+(SQLPLUSCOMPATIBILITY|PAGESIZE|LINESIZE|SQLPROMPT|FEEDBACK|HEADING|VERIFY|ECHO))[ \t]/ && s!~/[;&@!]/) next; ok=0} END{exit !ok}' "$profile" || die "Stop and review with the DBA. Site profile contains unreviewed commands"
fi

# No SQL script, spool, snapshot directory or configuration is created here.
read_metadata(){
 printf '%s\n' "whenever oserror exit failure rollback
whenever sqlerror exit failure rollback
set define off
set echo off feedback off verify off heading off pages 0 lines 32767 trimspool on tab off
select 1/case when count(*)=1 then 1 else 0 end from v\$database
 where ('${expected^^}' is null or upper(db_unique_name)='${expected^^}')
 and database_role='PRIMARY' and open_mode='READ WRITE' and log_mode='ARCHIVELOG'
 and sys_context('USERENV','ISDBA')='TRUE' and upper(sys_context('USERENV','INSTANCE_NAME'))='${ORACLE_SID^^}'
 and (cdb='NO' or sys_context('USERENV','CON_NAME')='CDB\$ROOT');
select 1/case when count(*)=2 and sum(case when upper(instance_name)='${ORACLE_SID^^}' then 1 else 0 end)=1
 then 1 else 0 end from gv\$instance where status='OPEN' and parallel='YES';
select 'PWPATH|'||file_name from v\$passwordfile_info where con_id=0;
select 'SPPATH|'||value from v\$parameter where name='spfile';
select 'LOCAL|'||instance_name||'|'||host_name from v\$instance;
select 'ID|'||dbid||'|'||name||'|'||upper(db_unique_name)||'|'||database_role||'|'||cdb||'|'||resetlogs_change# from v\$database;
select 'RUNNING|'||instance_name||'|'||host_name||'|'||instance_number from gv\$instance;
select 'VERSION|'||version_full from gv\$instance where upper(instance_name)='${ORACLE_SID^^}';
select 'RACPARAM|'||instance_name||'|instance_number|'||instance_number from gv\$instance;
select 'RACPARAM|'||instance_name||'|thread|'||thread# from gv\$instance;
select 'RACPARAM|'||i.instance_name||'|undo_tablespace|'||p.value from gv\$parameter p join gv\$instance i on i.inst_id=p.inst_id where p.name='undo_tablespace';
select 'P|'||name||'|'||value from gv\$parameter where inst_id=(select inst_id from gv\$instance where upper(instance_name)='${ORACLE_SID^^}') and name in
('cluster_database','dg_broker_start','compatible','db_block_size','db_files','processes','sga_target','sga_max_size','pga_aggregate_target','pga_aggregate_limit','memory_target','memory_max_target','undo_tablespace','remote_login_passwordfile','db_domain','log_archive_config','db_cache_size','shared_pool_size','large_pool_size','java_pool_size','streams_pool_size','use_large_pages','open_cursors','audit_trail','parallel_max_servers','undo_retention','enable_pluggable_database','db_recovery_file_dest_size','wallet_root','tde_configuration');
select 'DF|'||file#||'|'||creation_change#||'|'||bytes from v\$datafile;
select 'TF|'||file#||'|'||bytes from v\$tempfile;
select 'ORL|'||thread#||'|'||count(*)||'|'||max(bytes) from v\$log group by thread#;
select 'ONLINE|'||thread#||'|'||group#||'|'||bytes||'|'||blocksize from v\$log;
select 'BYTES|'||sum(bytes) from v\$datafile;
select 'SCN|'||current_scn||'|'||force_logging from v\$database;
prompt OPTIONAL_BEGIN
whenever sqlerror continue none
select 'RA|'||
 regexp_substr(value,'SBT_LIBRARY[[:space:]]*=[[:space:]]*(/[[:alnum:]_./-]+)',1,1,'i',1)||'|'||
 regexp_substr(value,'location=file:(/[[:alnum:]_./-]+)',1,1,'i',1)||'|'||
 regexp_substr(value,'credential_alias[[:space:]]*=[[:space:]]*([[:alnum:]_./:-]+)',1,1,'i',1)
 from v\$rman_configuration where upper(name) like '%CHANNEL%' and upper(value) like '%RA_WALLET%';
select 'CF|'||to_char(p.completion_time,'YYYYMMDDHH24MISS')||'|'||p.handle
 from v\$backup_piece p join v\$backup_set b on b.set_stamp=p.set_stamp and b.set_count=p.set_count
 where b.controlfile_included='YES' and b.pieces=1 and p.status='A' and p.deleted='NO'
 and p.device_type like 'SBT%' and p.handle is not null and p.completion_time is not null
 and exists (select 1 from v\$backup_datafile d where d.set_stamp=b.set_stamp and d.set_count=b.set_count
 and d.file#=0 and d.resetlogs_change#=(select resetlogs_change# from v\$database))
 order by p.completion_time desc,p.recid desc fetch first 10 rows only;

whenever sqlerror exit failure rollback
prompt OPTIONAL_END
select 'ENDID|'||dbid||'|'||upper(db_unique_name)||'|'||database_role from v\$database;
prompt DONE
exit success rollback"
}
if (( preview )); then read_metadata; exit 0; fi
cd /
if ! report=$(read_metadata | "$ORACLE_HOME/bin/sqlplus" -R 3 -L -s / as sysdba); then
 printf '%s\n' "$report" | grep -Eo '(ORA|SP2|TNS)-[0-9]+' >&2 || true
 die "Local Oracle login, test identity, RAC or metadata check failed"
fi
# Only selected file locations from this guarded local session are eligible.
pw=$(printf '%s\n' "$report" | awk -F'|' '$1=="PWPATH"{print $2}')
sp=$(printf '%s\n' "$report" | awk -F'|' '$1=="SPPATH"{print $2}')
db=$(printf '%s\n' "$report" | awk -F'|' '$1=="ID"{print $4}')
[[ $db =~ ^[A-Za-z][A-Za-z0-9_]{0,29}$ ]] || die "Invalid selected database"
for p in "$pw" "$sp"; do
 [[ $p =~ ^(\+[A-Za-z0-9_]+)?(/[a-zA-Z0-9_.-]+)+$ && $p/ != */../* && $p/ != */./* ]] || die "Invalid/missing active password file or SPFILE path"
 if [[ $p == +* ]]; then
  [[ ${p^^} == +*/${db^^}/* && ${p^^} != */ASMPARAMETERFILE/* ]] || die "ASM alias outside the selected DB namespace. Stop for DBA review."
 fi
done
[[ $pw != "$sp" ]] || die "Conflicting file identities"
out=$(mktemp -d "$dest/standby-$db.XXXXXXXX")
echo "Private export directory: $out"
printf 'Password file and SPFILE confirmed for %s. No TDE files will be read.\n' "$db"
# Validate all metadata before exporting the two sensitive files.
printf '%s\n' "$report" | awk -F'|' -v expected="$expected" '
 {sub(/[[:space:]]+$/,"")}
 /^OPTIONAL_BEGIN$/ {optional=1; next}
 /^OPTIONAL_END$/ {optional=0; next}
 /^(ORA-|SP2-|TNS-)/ {
   if(optional && /^ORA-(00942|01031):/) {print "Some RMAN metadata unavailable; use DR overrides." > "/dev/stderr"; next}
   bad=1; next
 }
 $1=="ID" {id++; dbid=$2; actual=toupper($4); if((expected!="" && actual!=toupper(expected))||$5!="PRIMARY") bad=1}
 $1=="ENDID" {if($2!=dbid||toupper($3)!=actual||$4!="PRIMARY") bad=1; last++}
 $1=="RUNNING"{nodes++}
 $1=="ORL"{threads++}
 /^(LOCAL|ID|RUNNING|VERSION|RACPARAM|P|DF|TF|ORL|ONLINE|BYTES|SCN|RA|CF|ENDID)\|/ {print;next}
 /^DONE$/{done++}
 END{if(bad||id!=1||last!=1||nodes!=2||threads!=2||done!=1||optional)exit 1; print "DONE"}
' | gzip -n -c > "$out/metadata.txt.gz"
gzip -t "$out/metadata.txt.gz"
if [[ $pw == +* || $sp == +* ]]; then
 asm_sid=${ASM_SID:-$(ps -eo comm= | sed -n 's/^asm_pmon_\(+ASM[0-9][0-9]*\)$/\1/p')}
 [[ $asm_sid =~ ^\+ASM[0-9]+$ && -x $ORACLE_HOME/bin/asmcmd ]] || die "Cannot resolve local ASM instance. Check ASM_SID and ASMCMD access"
fi
copy_active(){
 local kind=$1 src=$2 dst=$3
 [[ ! -e $dst && ! -L $dst ]] || die "Refusing to overwrite export"
 if [[ $src == +* ]]; then
  # Deliberately no --asm, --dbuniquename, -f or resource update flags.
  ORACLE_SID="$asm_sid" "$ORACLE_HOME/bin/asmcmd" --privilege sysdba "$kind" "$src" "$dst" || die "ASMCMD $kind did not export the database file. Stop. Do not retarget the resource."
 else
  [[ -f $src && -r $src ]] || die "Unreadable database file"
  cp -- "$src" "$dst"
  cmp -s "$src" "$dst" || die "File changed during copy"
 fi
 [[ -f $dst && ! -L $dst && -s $dst ]] || die "Incomplete export"
 chmod 600 "$dst"
}
copy_active spbackup "$sp" "$out/source.spfile"
copy_active pwcopy "$pw" "$out/orapw"
(cd "$out" && sha256sum metadata.txt.gz source.spfile orapw > SHA256SUMS && sha256sum -c SHA256SUMS)
echo "COMPLETE: transfer this private directory securely to DR: $out"
