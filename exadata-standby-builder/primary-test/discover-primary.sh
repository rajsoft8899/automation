#!/usr/bin/env bash
# Called on DR only. Does not copy scripts to, or open a shell on, the source.
set +x
ulimit -c 0
set -Eeuo pipefail
umask 077
die(){ echo "STOP: $*" >&2; exit 1; }
root=$(cd "$(dirname "$0")" && pwd)
source "$root/standby-setup.sh"
load_test_settings "$root/test-site.sh"
unset TWO_TASK LOCAL ORACLE_SID ORACLE_PDB_SID ORACLE_PATH SQLPATH ORACLE_UNQNAME
export ORACLE_HOME TNS_ADMIN="$DISCOVERY_TNS_ADMIN" PATH="$ORACLE_HOME/bin:/usr/bin:/bin"
export LD_LIBRARY_PATH="$ORACLE_HOME/lib" LC_ALL=C NLS_LANG=AMERICAN_AMERICA.AL32UTF8 ORA_PLUS_AUTOEXEC=DISABLE
[[ $(id -u) != 0 && $(hostname -f) == "$TARGET_HOST" && ${TARGET_HOST,,} != "${SOURCE_HOST,,}" && ${TARGET_HOST,,} != "${SOURCE_PEER_HOST,,}" ]] || die "Run only as the DR owner on TARGET_HOST"
[[ $EXPECTED_DBID =~ ^[1-9][0-9]{0,9}$ && $READ_USER != REPLACE_ME ]] || die "Pin the test DBID and existing reader"
for key in READ_ALIAS READ_USER EXPECTED_DB_NAME SOURCE_UNIQUE SOURCE_SID SOURCE_PEER NEW_UNIQUE; do
 [[ ${!key} =~ ^[a-zA-Z][a-zA-Z0-9_]{0,29}$ ]] || die "Invalid $key"
done
for host in "$SOURCE_HOST" "$SOURCE_PEER_HOST"; do [[ $host =~ ^[a-zA-Z0-9_.-]+$ ]] || die "Invalid host"; done
case ${READ_USER^^} in SYS|SYSTEM|SYSBACKUP|SYSDG|SYSKM|SYSRAC|DBSNMP|OUTLN|SYSMAN) die "Use a dedicated read-only account";; esac
[[ ${SOURCE_UNIQUE^^} != "${NEW_UNIQUE^^}" && ${SOURCE_SID^^} != "${SOURCE_PEER^^}" && ${SOURCE_HOST,,} != "${SOURCE_PEER_HOST,,}" ]] || die "Ambiguous source or destination"
[[ -d $TNS_ADMIN && -x $ORACLE_HOME/bin/sqlplus ]] || die "Missing DR Oracle client or TNS directory"
# Restricted SQL*Plus still reads the site profile on some 19c homes.
profile="$ORACLE_HOME/sqlplus/admin/glogin.sql"
if [[ -e $profile ]]; then
 [[ -r $profile ]] || die "Cannot inspect DR SQL*Plus profile"
 awk 'BEGIN{ok=1} {s=toupper($0); sub(/^[ \t]+/,"",s); if(s=="" || s~/^(REM([ \t]|$)|--)/) next;
 if(s~/^(COL(UMN)?|SET[ \t]+(SQLPLUSCOMPATIBILITY|PAGESIZE|LINESIZE|SQLPROMPT|FEEDBACK|HEADING|VERIFY|ECHO))[ \t]/ && s!~/[;&@!]/) next; ok=0} END{exit !ok}' "$profile" || die "Use a clean DR SQL*Plus home. Site profile contains unreviewed commands"
fi
[[ $# == 1 && ( $1 == preview || $1 == collect ) ]] || die "Use preview (no login) or collect (one connection)"
if [[ $1 == preview ]]; then prefix=preview; else prefix=observed; fi
dir=$(mktemp -d "$root/$prefix.XXXXXXXX")
cd "$dir"
echo "DR-local discovery directory: $dir"
cat > discovery.sql <<SQL
whenever oserror exit failure rollback
whenever sqlerror exit failure rollback
set define off
set echo off feedback off verify off heading off pages 0 lines 32767 trimspool on tab off
set transaction read only;
select 1/case when count(*)=0 then 1 else 0 end from session_privs
 where privilege not in ('CREATE SESSION','SELECT ANY DICTIONARY','SELECT ANY TABLE','READ ANY TABLE','ALTER SESSION');
select 1/case when count(*)=1 then 1 else 0 end from v\$database
 where dbid=$EXPECTED_DBID and upper(name)='${EXPECTED_DB_NAME^^}' and upper(db_unique_name)='${SOURCE_UNIQUE^^}'
 and database_role='PRIMARY' and open_mode='READ WRITE' and log_mode='ARCHIVELOG'
 and sys_context('USERENV','ISDBA')='FALSE' and upper(sys_context('USERENV','SESSION_USER'))='${READ_USER^^}'
 and (cdb='NO' or sys_context('USERENV','CON_NAME')='CDB\$ROOT');
select 1/case when count(*)=2 and sum(case when
 (upper(instance_name)='${SOURCE_SID^^}' and lower(host_name)='${SOURCE_HOST,,}') or
 (upper(instance_name)='${SOURCE_PEER^^}' and lower(host_name)='${SOURCE_PEER_HOST,,}')
 then 1 else 0 end)=2 then 1 else 0 end from gv\$instance where status='OPEN' and parallel='YES';
select 'ID|'||dbid||'|'||name||'|'||upper(db_unique_name)||'|'||database_role||'|'||cdb||'|'||resetlogs_change# from v\$database;
select 'RUNNING|'||instance_name||'|'||host_name||'|'||instance_number from gv\$instance;
select 'VERSION|'||version_full from gv\$instance where upper(instance_name)='${SOURCE_SID^^}';
select 'RACPARAM|'||instance_name||'|instance_number|'||instance_number from gv\$instance;
select 'RACPARAM|'||instance_name||'|thread|'||thread# from gv\$instance;
select 'RACPARAM|'||i.instance_name||'|undo_tablespace|'||p.value from gv\$parameter p join gv\$instance i on i.inst_id=p.inst_id where p.name='undo_tablespace';
select 'P|'||name||'|'||value from gv\$parameter where inst_id=(select inst_id from gv\$instance where upper(instance_name)='${SOURCE_SID^^}') and name in
('cluster_database','dg_broker_start','compatible','db_block_size','db_files','processes','sga_target','sga_max_size','pga_aggregate_target','pga_aggregate_limit','memory_target','memory_max_target','undo_tablespace','remote_login_passwordfile','db_domain','log_archive_config','db_cache_size','shared_pool_size','large_pool_size','java_pool_size','streams_pool_size','use_large_pages','open_cursors','audit_trail','parallel_max_servers','undo_retention','enable_pluggable_database');
select 'DF|'||file#||'|'||creation_change#||'|'||bytes from v\$datafile;
select 'TF|'||file#||'|'||bytes from v\$tempfile;
select 'ORL|'||thread#||'|'||count(*)||'|'||max(bytes) from v\$log group by thread#;
select 'ONLINE|'||thread#||'|'||group#||'|'||bytes||'|'||blocksize from v\$log;
select 'BYTES|'||sum(bytes) from v\$datafile;
select 'SCN|'||current_scn||'|'||force_logging from v\$database;
select 'ENDID|'||dbid||'|'||upper(db_unique_name)||'|'||database_role from v\$database;
prompt DONE
exit success rollback
SQL
if [[ $1 == preview ]]; then
 cat discovery.sql
 echo "Preview only. No Oracle connection."
 exit 0
fi
# One SQL*Plus login. No password in argv, environment, disk, logs or generated kit.
case $AUTH_MODE in
 SEPS) login="/@$READ_ALIAS" ;;
 PROMPT) login="$READ_USER@$READ_ALIAS"
  unset secret
  IFS= read -r -s -p "Existing read-only Oracle password for $READ_USER: " secret </dev/tty
  echo >&2
  [[ -n $secret && $secret != * ;;
 *) die "Choose PROMPT or SEPS";;
esac
if ! { if [[ $AUTH_MODE == PROMPT ]]; then printf '%s\n' "$secret"; fi; cat discovery.sql; } |
 "$ORACLE_HOME/bin/sqlplus" -R 3 -L -s "$login" > source.txt; then
 unset secret
 die "Read-only discovery failed. Inspect DR-local source.txt. Confirm test identity, privileges and Oracle Net settings."
fi
unset secret
sed -i 's/[[:space:]]*$//' source.txt
! grep -Eq 'ORA-|SP2-|TNS-' source.txt || die "Oracle error in report"
grep -qx DONE source.txt && grep -Fxq "ENDID|$EXPECTED_DBID|${SOURCE_UNIQUE^^}|PRIMARY" source.txt || die "Incomplete discovery"
grep -Fq "ID|$EXPECTED_DBID|${EXPECTED_DB_NAME^^}|${SOURCE_UNIQUE^^}|PRIMARY|" source.txt || die "Unexpected database"
[[ $(grep -c '^RUNNING|' source.txt) == 2 && $(grep -c '^ORL|' source.txt) == 2 ]] || die "Two RAC instances and threads required"
grep '^RUNNING|' source.txt > instances.txt
grep -E '^(ID|VERSION|SCN|ORL|BYTES)\|' source.txt > identity.txt
sha256sum source.txt identity.txt instances.txt > capture.sha256
cat identity.txt instances.txt
echo "Discovery complete. Inspect $dir, then package offline on DR."
\r'* && $secret != * ;;
 *) die "Choose PROMPT or SEPS";;
esac
if ! { if [[ $AUTH_MODE == PROMPT ]]; then printf '%s\n' "$secret"; fi; cat discovery.sql; } |
 "$ORACLE_HOME/bin/sqlplus" -R 3 -L -s "$login" > source.txt; then
 unset secret
 die "Read-only discovery failed. Inspect DR-local source.txt. Confirm test identity, privileges and Oracle Net settings."
fi
unset secret
sed -i 's/[[:space:]]*$//' source.txt
! grep -Eq 'ORA-|SP2-|TNS-' source.txt || die "Oracle error in report"
grep -qx DONE source.txt && grep -Fxq "ENDID|$EXPECTED_DBID|${SOURCE_UNIQUE^^}|PRIMARY" source.txt || die "Incomplete discovery"
grep -Fq "ID|$EXPECTED_DBID|${EXPECTED_DB_NAME^^}|${SOURCE_UNIQUE^^}|PRIMARY|" source.txt || die "Unexpected database"
[[ $(grep -c '^RUNNING|' source.txt) == 2 && $(grep -c '^ORL|' source.txt) == 2 ]] || die "Two RAC instances and threads required"
grep '^RUNNING|' source.txt > instances.txt
grep -E '^(ID|VERSION|SCN|ORL|BYTES)\|' source.txt > identity.txt
sha256sum source.txt identity.txt instances.txt > capture.sha256
cat identity.txt instances.txt
echo "Discovery complete. Inspect $dir, then package offline on DR."
\n'* ]] || die "Invalid password input" ;;
 *) die "Choose PROMPT or SEPS";;
esac
if ! { if [[ $AUTH_MODE == PROMPT ]]; then printf '%s\n' "$secret"; fi; cat discovery.sql; } |
 "$ORACLE_HOME/bin/sqlplus" -R 3 -L -s "$login" > source.txt; then
 unset secret
 die "Read-only discovery failed. Inspect DR-local source.txt. Confirm test identity, privileges and Oracle Net settings."
fi
unset secret
sed -i 's/[[:space:]]*$//' source.txt
! grep -Eq 'ORA-|SP2-|TNS-' source.txt || die "Oracle error in report"
grep -qx DONE source.txt && grep -Fxq "ENDID|$EXPECTED_DBID|${SOURCE_UNIQUE^^}|PRIMARY" source.txt || die "Incomplete discovery"
grep -Fq "ID|$EXPECTED_DBID|${EXPECTED_DB_NAME^^}|${SOURCE_UNIQUE^^}|PRIMARY|" source.txt || die "Unexpected database"
[[ $(grep -c '^RUNNING|' source.txt) == 2 && $(grep -c '^ORL|' source.txt) == 2 ]] || die "Two RAC instances and threads required"
grep '^RUNNING|' source.txt > instances.txt
grep -E '^(ID|VERSION|SCN|ORL|BYTES)\|' source.txt > identity.txt
sha256sum source.txt identity.txt instances.txt > capture.sha256
cat identity.txt instances.txt
echo "Discovery complete. Inspect $dir, then package offline on DR."
