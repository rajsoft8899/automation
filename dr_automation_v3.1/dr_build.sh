#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
export LC_ALL=C PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset TWO_TASK LOCAL SQLPATH ORACLE_PATH
BASE=$(cd -- "$(dirname -- "$0")" && pwd -P)
die(){ echo "ERROR: $*" >&2; exit 1; }
cmd=${1:-help}
[[ $# -le 1 ]] || die 'Exactly one command'
case "$cmd" in help|--help) echo 'dr_build.sh prereqs|dry-run|build|integrate|validate|resume|status|report'; exit;; prereqs|dry-run|build|integrate|validate|resume|status|report) ;; *) die 'Unknown command';; esac
declare -A C
load(){
 local f=$1 allowed=$2 k v
 [[ -f $f && ! -L $f && -O $f ]] || die "Unsafe config $f"
 [[ $(stat -c %a "$f") =~ ^(400|600)$ ]] || die "chmod 600 $f"
 while IFS='=' read -r k v || [[ -n $k ]]; do
  [[ -z $k || $k == \#* ]] && continue
  [[ $k =~ ^[A-Z][A-Z0-9_]*$ && " $allowed " == *" $k "* && -z ${C[$k]:-} && -n $v ]] || die "Invalid or repeated key $k"
  C[$k]=$v
 done < "$f"
 for k in $allowed; do [[ -n ${C[$k]:-} ]] || die "Missing $k"; done
}
load "$BASE/database.conf" 'DB_NAME TARGET_DB_UNIQUE_NAME'
load "$BASE/environment.conf" 'DR1_NODE1 DR1_NODE2 DR2_NODE1 DR2_NODE2 GRID_HOME TARGET_HOME DATA_DG RECO_DG WALLET_BASE'
load "$BASE/zdlra.conf" 'CATALOG_ALIAS SBT_LIBRARY CHANNELS'
db=${C[DB_NAME]}; target=${C[TARGET_DB_UNIQUE_NAME]}
[[ $db =~ ^[A-Za-z][A-Za-z0-9_]{0,7}$ && $target =~ ^[A-Za-z][A-Za-z0-9_]{0,27}$ && ${db^^} != ALL ]] || die 'Invalid database name'
for k in DR1_NODE1 DR1_NODE2 DR2_NODE1 DR2_NODE2; do [[ ${C[$k]} =~ ^[A-Za-z0-9][A-Za-z0-9.-]+$ ]] || die "Invalid $k"; done
[[ $(printf '%s\n' "${C[DR1_NODE1]}" "${C[DR1_NODE2]}" "${C[DR2_NODE1]}" "${C[DR2_NODE2]}" | sort -u | wc -l) == 4 ]] || die 'Host names must be distinct'
for k in GRID_HOME TARGET_HOME WALLET_BASE SBT_LIBRARY; do [[ ${C[$k]} =~ ^/[A-Za-z0-9_./-]+$ && ${C[$k]} != *..* ]] || die "Invalid path $k"; done
for k in DATA_DG RECO_DG; do [[ ${C[$k]} =~ ^\+[A-Za-z0-9_]+$ ]] || die "Invalid $k"; done
[[ ${C[DATA_DG]} != ${C[RECO_DG]} && ${C[CATALOG_ALIAS]} =~ ^[A-Za-z][A-Za-z0-9_]{0,29}$ && ${C[CHANNELS]} =~ ^([1-9]|[12][0-9]|3[0-2])$ ]] || die 'Invalid storage/catalog config'
host=$(hostname -f)
case "$host" in "${C[DR1_NODE1]}"|"${C[DR1_NODE2]}") site=DR1;; "${C[DR2_NODE1]}"|"${C[DR2_NODE2]}") site=DR2;; *) die 'Host not authorized';; esac
[[ $(id -u) != 0 ]] || die 'Run as database software owner'
W="$BASE/workspace/$target"; mkdir -p "$W/steps" "$BASE/outbox" "$BASE/inbox"
exec 9>"$BASE/.lock"; flock -n 9 || die 'Another invocation active'
D="$W/steps/$cmd/$(date -u +%Y%m%dT%H%M%S)_$$"; mkdir -p "$D"
printf 'RUNNING\n' > "$D/status"
trap 'rc=$?; if [[ $(cat "$D/status") == RUNNING ]]; then echo FAILED > "$D/status"; fi; exit "$rc"' EXIT
finish(){ echo "$1" > "$D/status"; }
sql(){ local home=$1 sid=$2; shift 2; (export ORACLE_HOME="$home" ORACLE_SID="$sid"; export PATH="$home/bin:/usr/bin:/bin"; cd "$D"; { printf 'whenever sqlerror exit failure\nwhenever oserror exit failure\nset pages 0 feedback off heading off verify off echo off lines 32767 trimspool on\n'; printf '%s\n' "$@"; echo exit; } | "$home/bin/sqlplus" -R 3 -L -s '/ as sysdba'); }
field(){ awk -F'|' -v k="$1" '$1==k{n++;v=$2} END{if(n!=1||v=="")exit 1; print v}' "$2"; }
case "$cmd" in
prereqs)
 [[ $site == DR1 ]] || die 'prereqs only on DR1'
 # Inspect only local instances owned by the executing Oracle software owner.
 # If the selected standby is remote-only, run this same command on the other approved DR1 node.
 matches=0
 for pid in $(ps -u "$(id -un)" -o pid=,comm= | awk '$2 ~ /^ora_pmon_/ {print $1}'); do
  args=$(ps -p "$pid" -o args=); sid=${args#ora_pmon_}
  [[ $sid =~ ^[A-Za-z][A-Za-z0-9_]{0,29}$ ]] || continue
  # Candidate names must begin with selected DB_NAME; no connections to unrelated instances.
  [[ ${sid^^} == "${db^^}"* ]] || continue
  exe=$(readlink -f "/proc/$pid/exe") || continue
  [[ $exe == */bin/oracle ]] || continue
  home=${exe%/bin/oracle}
  sql "$home" "$sid" "select upper(name)||'|'||database_role from v\$database;" > "$D/candidate" || continue
  [[ $(cat "$D/candidate") == "${db^^}|PHYSICAL STANDBY" ]] || continue
  matches=$((matches+1)); chosen_sid=$sid; chosen_home=$home
 done
 [[ $matches == 1 ]] || die 'No unique local selected standby; check naming/owner or run on other DR1 node'
 B="$D/$${target}_deployment"; mkdir -p "$B/metadata" "$B/generated"
 m="$B/metadata/DR1.tsv"
 sql "$chosen_home" "$chosen_sid" "select 'DB_NAME|'||upper(name) from v\$database union all select 'DBID|'||dbid from v\$database union all select 'UNIQUE|'||upper(db_unique_name) from v\$database union all select 'ROLE|'||database_role from v\$database union all select 'CDB|'||cdb from v\$database union all select 'VERSION|'||version_full from v\$instance union all select 'DATA_BYTES|'||sum(bytes) from v\$datafile union all select 'COMPATIBLE|'||value from v\$parameter where name='compatible' union all select 'BLOCK_SIZE|'||value from v\$parameter where name='db_block_size' union all select 'THREAD|'||thread#||'|'||count(*)||'|'||max(bytes) from v\$log group by thread#; select 'PARAM|'||name||'|'||value from v\$parameter where name in ('sga_target','pga_aggregate_target','db_recovery_file_dest_size','wallet_root','tde_configuration','undo_tablespace','log_archive_config'); select 'CONTROL|'||name from v\$controlfile; select 'REDO|'||group#||'|'||type||'|'||member from v\$logfile;" > "$m"
 id=$(field DBID "$m"); unique=$(field UNIQUE "$m"); version=$(field VERSION "$m")
 [[ $id =~ ^[1-9][0-9]{0,9}$ && $unique =~ ^[A-Z][A-Z0-9_]{0,29}$ && $unique != ${target^^} && $version == 19.* && $(field ROLE "$m") == 'PHYSICAL STANDBY' && $(field DB_NAME "$m") == ${db^^} ]] || die 'Unsupported or mismatched standby'
 printf 'DB_NAME=%s\nDBID=%s\nDR1_UNIQUE=%s\nDR1_SID=%s\nDR1_HOME=%s\nTARGET_DB_UNIQUE_NAME=%s\nTARGET_SID1=%s1\nTARGET_SID2=%s2\n' "$db" "$id" "$unique" "$chosen_sid" "$chosen_home" "$target" "$target" "$target" > "$B/discovered.conf"
 cp "$B/discovered.conf" "$B/resolved.conf"
 echo 'Target sizing, undo mapping and recoverability remain unresolved; no production assumptions.' > "$B/validation.txt"
 (cd "$B"; sha256sum discovered.conf resolved.conf metadata/DR1.tsv validation.txt > SHA256SUMS)
 archive="$BASE/outbox/$${target}_deployment.tar.gz"
 [[ ! -e $archive ]] || die 'Archive exists; move previous archive before recollection'
 tar -czf "$archive" -C "$D" "$${target}_deployment"
 printf '%s\n' "$archive" | tee "$D/execution.log"; finish REVIEW;;
dry-run)
 [[ $site == DR2 ]] || die 'dry-run only on DR2'
 rm -f "$W/dry-run.sha256"
 B="$BASE/inbox/$${target}_deployment"
 [[ -d $B && ! -L $B ]] || die 'Extract approved DR1 deployment bundle into inbox first'
 (cd "$B"; sha256sum -c SHA256SUMS) > "$D/execution.log"
 m="$B/metadata/DR1.tsv"
 [[ $(field DB_NAME "$m") == ${db^^} && $(field ROLE "$m") == 'PHYSICAL STANDBY' && $(field UNIQUE "$m") != ${target^^} ]] || die 'DR1 identity mismatch'
 [[ -x ${C[TARGET_HOME]}/bin/sqlplus && -x ${C[TARGET_HOME]}/bin/rman && -x ${C[TARGET_HOME]}/bin/srvctl && -r ${C[SBT_LIBRARY]} && -d ${C[WALLET_BASE]} ]] || die 'Target infrastructure incomplete'
 "${C[TARGET_HOME]}/bin/srvctl" config database > "$D/cluster.log"
 if grep -Fxi "$target" "$D/cluster.log"; then die 'Target resource already exists'; fi
 "${C[GRID_HOME]}/bin/olsnodes" > "$D/nodes.log"
 "${C[GRID_HOME]}/bin/asmcmd" lsdg > "$D/asm.log"
 df -PT "${C[WALLET_BASE]}" > "$D/filesystem.log"
 id=$(field DBID "$m"); [[ $id =~ ^[1-9][0-9]{0,9}$ ]] || die 'Invalid DBID'
 printf 'SET DBID %s;\nLIST INCARNATION;\nLIST BACKUP SUMMARY;\nEXIT;\n' "$id" > "$D/catalog.rman"
 "${C[TARGET_HOME]}/bin/rman" catalog "/@${C[CATALOG_ALIAS]}" cmdfile "$D/catalog.rman" > "$D/catalog.log" 2>&1
 if grep -Eq 'RMAN-00569|RMAN-03002|ORA-[0-9]{5}' "$D/catalog.log"; then die 'Catalog errors'; fi
 echo 'REVIEW ONLY: ASM capacity, remote node conflicts, undo mapping, wallet portability, backup recovery and full command generation not validated.' | tee "$D/validation.log"
 finish REVIEW;;
build|resume|integrate)
 [[ $site == DR2 ]] || die 'Target only'
 echo 'BLOCKED: live execution and validated dry-run readiness gate are not implemented.' | tee "$D/execution.log"
 finish BLOCKED; exit 3;;
validate) echo 'BLOCKED: target database identity validation not implemented in this preview.'; finish BLOCKED; exit 3;;
status|report) find "$W/steps" -name status -print -exec cat {} \;; finish REVIEW;;
esac
