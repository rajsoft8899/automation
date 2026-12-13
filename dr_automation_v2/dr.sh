#!/usr/bin/env bash
# V2 pilot: single database, fail closed. Config files are data, never sourced.
set -euo pipefail
umask 077
export LC_ALL=C
unset TWO_TASK LOCAL SQLPATH ORACLE_PATH
base=$(cd "$(dirname "$0")" && pwd)
die(){ echo "ERROR: $*" >&2; exit 1; }
mode=${1:-help}; shift || :
if [[ $mode == help ]]; then
 echo 'Usage: dr.sh MODE --db NAME [--site SOURCE|TARGET] [--step NAME] [--approve-build] [--approve-broker]'
 echo 'Modes: prereqs analyze generate precheck zdlra build integrate validate status report verify-step resume'
 exit 0
fi
db= site= step= build=NO broker=NO
while (($#)); do
 case $1 in
 --db) [[ $# -ge 2 && -z $db ]] || die 'Exactly one --db required'; db=$2; shift 2;;
 --site) site=$2; shift 2;;
 --step) step=$2; shift 2;;
 --approve-build) build=YES; shift;;
 --approve-broker) broker=YES; shift;;
 *) die "Unknown argument: $1";;
 esac
done
[[ $db =~ ^[A-Za-z][A-Za-z0-9_]{0,29}$ && ${db^^} != ALL ]] || die 'Select exactly one database'
declare -A c
load(){ local f=$1 k v; [[ -f $f && ! -L $f && -O $f ]] || die "Missing or unsafe configuration: $f"
 while IFS='=' read -r k v; do
 [[ -z $k || $k == \#* ]] && continue
 [[ $k =~ ^[A-Z][A-Z0-9_]*$ && $v != *$'\r'* ]] || die "Invalid configuration key: $k"
 c[$k]=$v
 done < "$f"
}
load "$base/config/environment.conf"
load "$base/config/zdlra.conf"
load "$base/config/databases/$db.conf"
get(){ printf '%s' "${c[$1]:-}"; }
for k in DB_NAME DBID SOURCE_UNIQUE TARGET_UNIQUE SOURCE_HOST TARGET_HOST SOURCE_SID TARGET_SID SOURCE_HOME TARGET_HOME CATALOG_ALIAS WALLET_BASE DATA_DG RECO_DG; do [[ -n ${c[$k]:-} ]] || die "Missing $k"; done
for k in DB_NAME SOURCE_UNIQUE TARGET_UNIQUE SOURCE_SID TARGET_SID CATALOG_ALIAS; do [[ ${c[$k]} =~ ^[A-Za-z][A-Za-z0-9_]{0,63}$ ]] || die "Invalid $k"; done
[[ ${c[DB_NAME]} == "$db" && ${c[DBID]} =~ ^[0-9]{1,10}$ && ${c[SOURCE_UNIQUE]^^} != "${c[TARGET_UNIQUE]^^}" && ${c[SOURCE_HOST]} != "${c[TARGET_HOST]}" ]] || die 'Invalid database mapping'
for k in SOURCE_HOME TARGET_HOME WALLET_BASE; do [[ ${c[$k]} =~ ^/[A-Za-z0-9_./-]+$ && ${c[$k]} != *..* ]] || die "Invalid path $k"; done
for k in DATA_DG RECO_DG; do [[ ${c[$k]} =~ ^\+[A-Za-z0-9_]+$ ]] || die "Invalid $k"; done
work="$base/workspace/${c[TARGET_UNIQUE]}"; mkdir -p "$work"/{steps,generated}
exec 9>"$base/workspace/.global.lock"; flock -n 9 || die 'Another local execution is active'
target(){ [[ $(hostname -f) == "${c[TARGET_HOST]}" && $(id -u) != 0 ]] || die 'Run as Oracle owner on approved target'; export ORACLE_HOME=${c[TARGET_HOME]} ORACLE_SID=${c[TARGET_SID]}; export PATH="$ORACLE_HOME/bin:/usr/bin:/bin"; }
source_site(){ [[ $(hostname -f) == "${c[SOURCE_HOST]}" && $(id -u) != 0 ]] || die 'Run as Oracle owner on approved source'; export ORACLE_HOME=${c[SOURCE_HOME]} ORACLE_SID=${c[SOURCE_SID]}; export PATH="$ORACLE_HOME/bin:/usr/bin:/bin"; }
sql(){ "$ORACLE_HOME/bin/sqlplus" -R 3 -L -s '/ as sysdba'; }
identity(){ sql <<'SQL'
whenever sqlerror exit failure
whenever oserror exit failure
set heading off feedback off pages 0
select db_unique_name||'|'||dbid||'|'||database_role from v$database;
exit
SQL
}
assert_identity(){ local expected=$1 got; got=$(identity) || die 'Identity unavailable'; grep -Fxi "$expected" <<< "$got" >/dev/null || die 'Database identity mismatch'; }
begin(){ dir="$work/steps/$1/$(date -u +%Y%m%dT%H%M%S)_$$"; mkdir -p "$dir"; echo "$dir"; exec > >(tee -a "$dir/execution.log") 2>&1; printf 'RUNNING\n' > "$dir/status"; trap 'rc=$?; if ((rc)); then echo FAILED > "$dir/status"; fi' EXIT; }
finish(){ printf '%s\n' "$1" > "$dir/status"; printf '%s\n' "$1" > "$dir/report.txt"; }
case $mode in
 prereqs)
 [[ $site == SOURCE || $site == TARGET ]] || die 'Use --site SOURCE or TARGET'
 begin "prereqs_$site"
 if [[ $site == SOURCE ]]; then
 source_site
 assert_identity "${c[SOURCE_UNIQUE]}|${c[DBID]}|PRIMARY"
 sql <<'SQL' | tee "$dir/validation.log"
whenever sqlerror exit failure
set pages 200 lines 240
select dbid,name,db_unique_name,database_role,open_mode,platform_name,force_logging,cdb from v$database;
select inst_id,instance_name,host_name,version,thread# from gv$instance;
select name,value from v$parameter where name in ('compatible','db_block_size','wallet_root','tde_configuration','cluster_database','enable_pluggable_database','sga_target','pga_aggregate_target','undo_tablespace','dg_broker_start');
select round(sum(bytes)/1073741824,2) data_gib from v$datafile;
select thread#,group#,bytes from v$log;
select thread#,group#,bytes from v$standby_log;
exit
SQL
 else
 target
 hostname -f; df -hP "${c[WALLET_BASE]}"; "$ORACLE_HOME/bin/srvctl" config database -db "${c[TARGET_UNIQUE]}" || :
 echo 'Target resource absence requires operator review; no database connection made.'
 fi
 finish REVIEW
 ;;
 analyze|generate)
 begin "$mode"
 root="${c[WALLET_BASE]}/${c[TARGET_UNIQUE]}"
 cat > "$work/generated/init${c[TARGET_SID]}.ora" <<EOF
*.db_name='${c[DB_NAME]}'
*.db_unique_name='${c[TARGET_UNIQUE]}'
*.cluster_database=false
*.db_create_file_dest='${c[DATA_DG]}'
*.db_recovery_file_dest='${c[RECO_DG]}'
*.wallet_root='$root'
*.tde_configuration='KEYSTORE_CONFIGURATION=FILE'
*.standby_file_management='AUTO'
EOF
 cat > "$work/generated/duplicate.rman" <<EOF
# REVIEW TEMPLATE: configure approved ZDLRA SBT auxiliary channels first.
DUPLICATE DATABASE '${c[DB_NAME]}' DBID ${c[DBID]} FOR STANDBY DORECOVER;
EOF
 echo 'Generated draft only. Requires source parameter compatibility, FRA size, SBT channels, recovery window, password file, TDE keys, RAC and network validation.'
 finish REVIEW
 ;;
 precheck)
 begin precheck; target
 for b in sqlplus rman srvctl tnsping; do [[ -x $ORACLE_HOME/bin/$b ]] || die "Missing $b"; done
 [[ -d ${c[WALLET_BASE]} && -w ${c[WALLET_BASE]} ]] || die 'Wallet base unavailable'
 "$ORACLE_HOME/bin/tnsping" "${c[CATALOG_ALIAS]}"
 echo 'Shared mount, ASM usable capacity and patch compatibility require independent review.'
 finish REVIEW
 ;;
 zdlra)
 begin zdlra; target
 "$ORACLE_HOME/bin/rman" catalog "/@${c[CATALOG_ALIAS]}" <<EOF
SET DBID ${c[DBID]};
LIST INCARNATION;
LIST BACKUP SUMMARY;
EXIT;
EOF
 echo 'Catalog metadata only; recovery feasibility not established.'
 finish REVIEW
 ;;
 verify-step)
 begin "verify_manual"
 [[ $step == tde ]] || die 'Only tde presence check implemented'
 target; p="${c[WALLET_BASE]}/${c[TARGET_UNIQUE]}/tde"
 [[ -d $p && ! -L $p && -f $p/ewallet.p12 && ! -L $p/ewallet.p12 ]] || die 'Authorized keystore provisioning incomplete'
 echo 'Keystore file present. Historical key, portability and cross-node checks still required.'
 finish REVIEW
 ;;
 validate)
 begin validate; target
 assert_identity "${c[TARGET_UNIQUE]}|${c[DBID]}|PHYSICAL STANDBY"
 sql <<'SQL' | tee "$dir/validation.log"
whenever sqlerror exit failure
set pages 200 lines 240
select inst_id,instance_name,host_name,status from gv$instance;
select name,value,datum_time from v$dataguard_stats;
select * from v$archive_gap;
select thread#,group#,bytes,status from v$standby_log;
exit
SQL
 finish REVIEW
 ;;
 status|report) find "$work/steps" -name status -print -exec cat {} \; ;;
 build|integrate|resume) begin "$mode"; finish BLOCKED; die 'Execution disabled in pilot scaffold: Oracle-specific build and broker safety gates not implemented';;
 *) die 'Unsupported mode';;
esac
