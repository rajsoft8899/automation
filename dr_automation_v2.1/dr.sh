#!/usr/bin/env bash
# Offline single-database pilot. No source/DR1 database writes in collection modes.
set -Eeuo pipefail
umask 077
export LC_ALL=C
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset TWO_TASK LOCAL SQLPATH ORACLE_PATH
BASE=$(cd -- "$(dirname -- "$0")" && pwd -P)
usage(){ cat <<'EOF'
DR Automation 2.1 pilot | bash dr.sh MODE --db NAME [options]
  help                          Show this help (no configuration required)
  steps                         List ordered deployment stages
  prereqs --site SOURCE|DR1|TARGET  Collect selected database / infrastructure
  export --site SOURCE|DR1|TARGET --file PATH  Export metadata TSV (not secrets)
  import --site SOURCE|DR1|TARGET --file PATH  Import metadata TSV
  analyze                       Check source identity and supported profile
  generate                      Generate draft PFILE, RMAN and RAC/broker plans
  precheck                      Check target binaries, cluster, storage and aliases
  zdlra                         List catalog backup metadata by DBID
  verify-step --step tde|password|network  Check manually provisioned prerequisites
  build --approve-build         BLOCKED: live build not implemented
  integrate --approve-broker    Show reviewed broker plan; execution disabled
  validate                      Check mounted target identity, storage and redo
  status                        Display step records
  logs --step NAME              Show latest execution log for named step
  report                        Generate local TXT/TSV/HTML reports
  resume --approve-build        BLOCKED: validated resume not implemented
Options: --db NAME (required, exactly one); --site SITE; --file PATH; --step NAME;
         --approve-build; --approve-broker; --help.
No --all, wildcards, batch or parallel builds. No install or internet required.
Read README.md before live use. 19c two-node RAC pilot; limited execution scope.
EOF
}
die(){ printf 'ERROR: %s\n' "$*" >&2; exit 1; }
mode=${1:-help}; shift || :
[[ $mode != help && $mode != --help ]] || { usage; exit; }
db= site= file= step= approve=NO broker=NO
while (($#)); do case $1 in
 --help) usage; exit;;
 --db|--site|--file|--step) [[ $# -ge 2 && $2 != --* ]] || die "Missing value for $1"; case $1 in --db) [[ -z $db ]] || die 'Repeated database'; db=$2;; --site) site=$2;; --file) file=$2;; --step) step=$2;; esac; shift 2;;
 --approve-build) approve=YES; shift;; --approve-broker) broker=YES; shift;; *) die "Unsupported option: $1";; esac; done
[[ $db =~ ^[A-Za-z][A-Za-z0-9_]{0,7}$ && ${db^^} != ALL ]] || die 'Exactly one DB_NAME (1-8 characters) required'
case $mode in prereqs|export|import) [[ $site =~ ^(SOURCE|DR1|TARGET)$ ]] || die 'Specify --site SOURCE, DR1 or TARGET';; esac
case $mode in export|import) [[ -n $file ]] || die 'Specify --file';; esac
case $mode in verify-step|logs) [[ $step =~ ^[a-zA-Z0-9_-]+$ ]] || die 'Specify valid --step';; esac
case $mode in steps) printf '%s\n' prereqs_SOURCE prereqs_DR1 prereqs_TARGET analyze zdlra generate precheck tde password network auxiliary duplicate validate integrate report; exit;; esac
# Literal configuration, not executable shell. Do not accept secrets here.
declare -A C
load(){ local f=$1 k v; [[ -f $f && ! -L $f && -O $f ]] || die "Missing/unsafe config $f"; [[ $(stat -c %a "$f") == 600 || $(stat -c %a "$f") == 400 ]] || die "Use owner-only config permissions: $f"; while IFS='=' read -r k v || [[ -n $k ]]; do [[ -z $k || $k == \#* ]] && continue; [[ $k =~ ^[A-Z][A-Z0-9_]*$ && $v != *$'\r'* ]] || die "Invalid config line: $k"; C[$k]=$v; done < "$f"; }
load "$BASE/config/environment.conf"; load "$BASE/config/zdlra.conf"; load "$BASE/config/databases/$db.conf"
for k in DB_NAME DBID SOURCE_UNIQUE TARGET_UNIQUE SOURCE_HOST TARGET_HOST SOURCE_HOME TARGET_HOME SOURCE_SID TARGET_SID TARGET_SID2 NODE1 NODE2 GRID_HOME WALLET_BASE DATA_DG RECO_DG CATALOG_ALIAS SBT_LIBRARY SBT_ENV FRA_GIB SGA_GIB PGA_GIB CHANNELS PRIMARY_ALIAS TARGET_ALIAS; do [[ -n ${C[$k]:-} ]] || die "Missing $k"; done
for k in DB_NAME SOURCE_UNIQUE TARGET_UNIQUE SOURCE_SID TARGET_SID TARGET_SID2 CATALOG_ALIAS PRIMARY_ALIAS TARGET_ALIAS; do [[ ${C[$k]} =~ ^[A-Za-z][A-Za-z0-9_]{0,29}$ ]] || die "Invalid $k"; done
for k in SOURCE_HOST TARGET_HOST NODE1 NODE2; do [[ ${C[$k]} =~ ^[A-Za-z0-9][A-Za-z0-9.-]+$ ]] || die "Invalid $k"; done
for k in SOURCE_HOME TARGET_HOME GRID_HOME WALLET_BASE SBT_LIBRARY; do [[ ${C[$k]} =~ ^/[A-Za-z0-9_./-]+$ && ${C[$k]} != *..* ]] || die "Invalid path $k"; done
for k in DATA_DG RECO_DG; do [[ ${C[$k]} =~ ^\+[A-Za-z0-9_]+$ ]] || die "Invalid $k"; done
for k in DBID FRA_GIB SGA_GIB PGA_GIB CHANNELS; do [[ ${C[$k]} =~ ^[1-9][0-9]{0,9}$ ]] || die "Invalid $k"; done
(( C[CHANNELS] <= 32 )) || die 'Maximum 32 RMAN channels'
[[ ${C[DB_NAME]} == "$db" && ${C[SOURCE_UNIQUE]^^} != "${C[TARGET_UNIQUE]^^}" && ${C[SOURCE_HOST]} != "${C[TARGET_HOST]}" && ${C[NODE1]} != "${C[NODE2]}" && ${C[TARGET_SID]} != "${C[TARGET_SID2]}" && ${C[DATA_DG]^^} != "${C[RECO_DG]^^}" ]] || die 'Invalid identity/storage mapping'
[[ ${C[SBT_ENV]} =~ ^[A-Za-z0-9_=/.,:+-]+$ ]] || die 'SBT_ENV must be approved nonsecret media-manager environment string'
W="$BASE/workspace/${C[TARGET_UNIQUE]}"; mkdir -p "$W"/{metadata,generated,steps,reports}; chmod 700 "$W"
exec 9>"$BASE/workspace/.lock"; flock -n 9 || die 'Another process is active in this package copy'
D=; begin(){ D="$W/steps/$1/$(date -u +%Y%m%dT%H%M%S)_$$"; mkdir -p "$D"; printf 'RUNNING\n' > "$D/status"; printf 'step=%s\nstart=%s\n' "$1" "$(date -Is)" > "$D/report.txt"; echo "Step log: $D"; }
finish(){ printf '%s\n' "$1" > "$D/status"; printf 'status=%s\nend=%s\n' "$1" "$(date -Is)" >> "$D/report.txt"; D=; }
trap 'rc=$?; if [[ -n $D ]]; then printf "FAILED\n" > "$D/status"; printf "exit=%s\n" "$rc" >> "$D/report.txt"; fi' EXIT
capture(){ local out=$1; shift; "$@" > "$D/$out" 2>&1; }
owner(){ [[ $(id -u) != 0 ]] || die 'Run as database software owner, not root'; }
envdb(){ owner; export ORACLE_HOME=$1 ORACLE_SID=$2; export PATH="$ORACLE_HOME/bin:/usr/bin:/bin"; [[ -x $ORACLE_HOME/bin/sqlplus ]] || die 'Missing SQLPlus'; }
target(){ [[ $(hostname -f) == "${C[TARGET_HOST]}" ]] || die 'Wrong target host'; envdb "${C[TARGET_HOME]}" "${C[TARGET_SID]}"; }
source_db(){ [[ $(hostname -f) == "${C[SOURCE_HOST]}" ]] || die 'Wrong source host'; envdb "${C[SOURCE_HOME]}" "${C[SOURCE_SID]}"; }
sql(){ (cd "$W"; "$ORACLE_HOME/bin/sqlplus" -R 3 -L -s '/ as sysdba'); }
query(){ { printf 'whenever sqlerror exit failure\nwhenever oserror exit failure\nset pages 0 feedback off heading off verify off echo off lines 32767 trimspool on\n'; printf '%s\n' "$1"; printf 'exit\n'; } | sql; }
identity(){ query "select upper(db_unique_name)||'|'||dbid||'|'||database_role from v\$database;"; }
assertid(){ local expected=$1 actual; actual=$(identity) || die 'Identity query failed'; [[ $actual == "$expected" ]] || die "Identity mismatch: $actual"; }
meta(){ local k=$1; awk -F'|' -v k="$k" '$1==k{print $2}' "$W/metadata/SOURCE.tsv"; }
source_meta(){ [[ -f $W/metadata/SOURCE.tsv ]] || die 'Import source metadata first'; [[ $(meta DBID) == "${C[DBID]}" && $(meta UNIQUE) == "${C[SOURCE_UNIQUE]^^}" && $(meta ROLE) == PRIMARY && $(meta VERSION) == 19.* ]] || die 'Source identity/version mismatch'; }
# Target cluster inspection must succeed; absence is not inferred from arbitrary errors.
cluster(){ "$ORACLE_HOME/bin/srvctl" config database > "$D/crs_inventory.log" 2>&1 || die 'Cannot inspect CRS inventory'; if grep -Fxi "${C[TARGET_UNIQUE]}" "$D/crs_inventory.log"; then die 'Target database resource already exists'; fi; }
# Do not touch an existing target SID or existing ASM directory. SSH required for pilot node checks.
fresh(){ local n s; cluster; for n in "${C[NODE1]}" "${C[NODE2]}"; do s=$(ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=8 "$n" 'ps -eo args=' ) || die "Node check failed: $n"; if grep -Eq "^ora_pmon_(${C[TARGET_SID]}|${C[TARGET_SID2]})([[:space:]]|$)" <<< "$s"; then die "Target SID already running on $n"; fi; done; for s in "${C[TARGET_SID]}" "${C[TARGET_SID2]}"; do [[ ! -e $ORACLE_HOME/dbs/spfile$s.ora && ! -e $ORACLE_HOME/dbs/init$s.ora ]] || die "Existing init/SPFILE for $s"; done; }
case $mode in
 prereqs)
 begin "prereqs_$site"
 if [[ $site == SOURCE ]]; then source_db; assertid "${C[SOURCE_UNIQUE]^^}|${C[DBID]}|PRIMARY"; capture execution.log query "select 'DBID|'||dbid from v\$database union all select 'UNIQUE|'||upper(db_unique_name) from v\$database union all select 'ROLE|'||database_role from v\$database union all select 'CDB|'||cdb from v\$database union all select 'VERSION|'||version_full from v\$instance union all select 'DATA_BYTES|'||sum(bytes) from v\$datafile union all select 'COMPATIBLE|'||value from v\$parameter where name='compatible' union all select 'BLOCK_SIZE|'||value from v\$parameter where name='db_block_size' union all select 'THREAD|'||thread#||'|'||count(*)||'|'||max(bytes) from v\$log group by thread#;"; cp "$D/execution.log" "$W/metadata/SOURCE.tsv"; source_meta; capture validation.log query "select name||'|'||value from v\$parameter where name in ('wallet_root','tde_configuration','cluster_database','undo_tablespace','dg_broker_start','spfile'); select name from v\$controlfile; select group#||'|'||type||'|'||member from v\$logfile; select inst_id||'|'||instance_name||'|'||host_name from gv\$instance;"; finish PASS
 elif [[ $site == DR1 ]]; then
 [[ -n ${C[DR1_HOST]:-} && $(hostname -f) == "${C[DR1_HOST]}" ]] || die 'DR1 host not configured or mismatch'; [[ ${C[DR1_SID]:-} =~ ^[A-Za-z][A-Za-z0-9_]+$ && ${C[DR1_HOME]:-} =~ ^/[A-Za-z0-9_./-]+$ && ${C[DR1_UNIQUE]:-} =~ ^[A-Za-z][A-Za-z0-9_]+$ ]] || die 'Configure DR1 identity'; envdb "${C[DR1_HOME]}" "${C[DR1_SID]}"; assertid "${C[DR1_UNIQUE]^^}|${C[DBID]}|PHYSICAL STANDBY"; capture execution.log query "select 'DBID|'||dbid from v\$database union all select 'UNIQUE|'||upper(db_unique_name) from v\$database union all select 'ROLE|'||database_role from v\$database; select name||'|'||value from v\$parameter where name in ('wallet_root','tde_configuration','cluster_database');"; cp "$D/execution.log" "$W/metadata/DR1.tsv"; finish PASS
 else target; capture execution.log "$ORACLE_HOME/bin/srvctl" config database; capture validation.log "$ORACLE_HOME/bin/srvctl" config scan; df -hP "${C[WALLET_BASE]}" >> "$D/validation.log"; printf 'HOST|%s\n' "$(hostname -f)" > "$W/metadata/TARGET.tsv"; finish REVIEW; fi;;
 export) [[ -f $W/metadata/$site.tsv && ! -e $file ]] || die 'Missing metadata or output exists'; (set -o noclobber; cat "$W/metadata/$site.tsv" > "$file"); sha256sum "$file"; ;;
 import) [[ -f $file && ! -L $file && $(stat -c %s "$file") -lt 1048576 ]] || die 'Invalid metadata file'; [[ ! -e $W/metadata/$site.tsv ]] || die 'Metadata already present; archive workspace first'; cp "$file" "$W/metadata/$site.tsv"; if [[ $site == SOURCE ]]; then source_meta; fi; sha256sum "$file";;
 analyze) begin analyze; source_meta; cp "$W/metadata/SOURCE.tsv" "$D/execution.log"; echo '19c identity verified; source RU, parameters and recoverability require DBA review.' > "$D/validation.log"; finish REVIEW;;
 generate) begin generate; source_meta; comp=$(meta COMPATIBLE); block=$(meta BLOCK_SIZE); cdb=$(meta CDB); [[ $comp =~ ^[0-9]+(\.[0-9]+){1,4}$ && $block =~ ^(2048|4096|8192|16384|32768)$ && $cdb =~ ^(YES|NO)$ ]] || die 'Invalid source metadata'; root="${C[WALLET_BASE]}/${C[TARGET_UNIQUE]}"; pdb=false; [[ $cdb == YES ]] && pdb=true
 cat > "$W/generated/init.ora" <<EOF
*.db_name='${C[DB_NAME]}'
*.db_unique_name='${C[TARGET_UNIQUE]}'
*.compatible='$comp'
*.db_block_size=$block
*.enable_pluggable_database=$pdb
*.cluster_database=false
*.db_create_file_dest='${C[DATA_DG]}'
*.db_recovery_file_dest='${C[RECO_DG]}'
*.db_recovery_file_dest_size=${C[FRA_GIB]}G
*.db_create_online_log_dest_1='${C[DATA_DG]}'
*.db_create_online_log_dest_2='${C[RECO_DG]}'
*.sga_target=${C[SGA_GIB]}G
*.pga_aggregate_target=${C[PGA_GIB]}G
*.wallet_root='$root'
*.tde_configuration='KEYSTORE_CONFIGURATION=FILE'
*.standby_file_management='AUTO'
*.dg_broker_start=false
*.remote_login_passwordfile='EXCLUSIVE'
EOF
 { echo 'RUN {'; for ((i=1;i<=C[CHANNELS];i++)); do printf "ALLOCATE AUXILIARY CHANNEL c%d DEVICE TYPE SBT_TAPE PARMS 'SBT_LIBRARY=%s,ENV=(%s)';\n" "$i" "${C[SBT_LIBRARY]}" "${C[SBT_ENV]}"; done; printf "DUPLICATE DATABASE '%s' DBID %s FOR STANDBY DORECOVER;\n}\n" "$db" "${C[DBID]}"; } > "$W/generated/duplicate.rman"
 printf "SHOW CONFIGURATION VERBOSE;\nADD DATABASE '%s' AS CONNECT IDENTIFIER IS '%s' MAINTAINED AS PHYSICAL;\nENABLE DATABASE '%s';\nSHOW CONFIGURATION VERBOSE;\n" "${C[TARGET_UNIQUE]}" "${C[TARGET_ALIAS]}" "${C[TARGET_UNIQUE]}" > "$W/generated/broker_review.dgm"
 printf 'Manual RAC completion required: shared SPFILE and password file; configure both instance numbers, threads, undo; register %s with SRVCTL on %s and %s; mount and validate.\n' "${C[TARGET_UNIQUE]}" "${C[NODE1]}" "${C[NODE2]}" > "$W/generated/rac_review.txt"
 cp "$W/generated/init.ora" "$D/commands.txt"; sha256sum "$W/generated/"* > "$D/validation.log"; echo 'Generated commands require DBA review; no changes executed.' > "$D/execution.log"; finish REVIEW;;
 precheck) begin precheck; target; source_meta; fresh; for b in rman srvctl tnsping; do [[ -x $ORACLE_HOME/bin/$b ]] || die "Missing $b"; done; [[ -r ${C[SBT_LIBRARY]} && -d ${C[WALLET_BASE]} ]] || die 'Missing SBT library or shared wallet base'; for n in "${C[NODE1]}" "${C[NODE2]}"; do ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=8 "$n" "df -PT '${C[WALLET_BASE]}'" >> "$D/execution.log" || die 'Shared storage node check failed'; done; capture catalog_ping.log "$ORACLE_HOME/bin/tnsping" "${C[CATALOG_ALIAS]}"; capture primary_ping.log "$ORACLE_HOME/bin/tnsping" "${C[PRIMARY_ALIAS]}"; echo 'Review same shared mount, actual ASM usable capacity, RU, SBT authentication and backup recoverability independently.' > "$D/validation.log"; finish REVIEW;;
 zdlra) begin zdlra; target; source_meta; printf 'SET DBID %s;\nLIST INCARNATION;\nLIST BACKUP SUMMARY;\nEXIT;\n' "${C[DBID]}" > "$D/commands.rman"; capture execution.log "$ORACLE_HOME/bin/rman" catalog "/@${C[CATALOG_ALIAS]}" cmdfile "$D/commands.rman"; if grep -Eq 'RMAN-00569|RMAN-03002|ORA-[0-9]{5}' "$D/execution.log"; then die 'RMAN error'; fi; echo 'Catalog list only; backup availability and recoverable SCN not proven.' > "$D/validation.log"; finish REVIEW;;
 verify-step) begin "$step"; target; case $step in tde) p="${C[WALLET_BASE]}/${C[TARGET_UNIQUE]}/tde"; [[ -d $p && ! -L $p && -r $p/ewallet.p12 && -r $p/cwallet.sso && ! -L $p/ewallet.p12 && ! -L $p/cwallet.sso ]] || die 'Approved wallet provisioning incomplete'; echo 'File presence only; historical keys and portable auto-login require independent validation.';; password) [[ -f $ORACLE_HOME/dbs/orapw${C[TARGET_SID]} && ! -L $ORACLE_HOME/dbs/orapw${C[TARGET_SID]} ]] || die 'Password file missing'; echo 'Presence only, not authentication proof.';; network) "$ORACLE_HOME/bin/tnsping" "${C[TARGET_ALIAS]}"; echo 'Alias reachability only.';; *) die 'Unknown verification step';; esac > "$D/execution.log" 2>&1; cp "$D/execution.log" "$D/validation.log"; finish REVIEW;;
 build|resume) begin "$mode"; echo 'Live writes disabled in this release: backup feasibility, ASM collision checks, TDE portability, RAC registration and broker safety gates are incomplete.' > "$D/execution.log"; finish BLOCKED; die 'Build/resume unavailable; generated files are review material only';;
 integrate) begin integrate; [[ $broker == YES ]] || die 'Explicit broker approval required'; echo 'Review-only broker plan; no DGMGRL mutations implemented.' > "$D/execution.log"; finish BLOCKED; die 'Broker execution disabled';;
 validate) begin validate; target; assertid "${C[TARGET_UNIQUE]^^}|${C[DBID]}|PHYSICAL STANDBY"; capture execution.log query "select name from v\$controlfile; select group#||'|'||type||'|'||member from v\$logfile; select thread#||'|'||group#||'|'||bytes from v\$standby_log; select name||'|'||value||'|'||datum_time from v\$dataguard_stats; select * from v\$archive_gap;"; capture validation.log query "select 'CONTROL_DATA|'||count(*) from v\$controlfile where upper(name) like '${C[DATA_DG]^^}/%'; select 'CONTROL_RECO|'||count(*) from v\$controlfile where upper(name) like '${C[RECO_DG]^^}/%'; select 'BAD_REDO_GROUP|'||group#||'|'||type from v\$logfile group by group#,type having sum(case when upper(member) like '${C[DATA_DG]^^}/%' then 1 else 0 end)<1 or sum(case when upper(member) like '${C[RECO_DG]^^}/%' then 1 else 0 end)<1;"; echo 'Review control file location per diskgroup, SRL counts and lag; not a production readiness verdict.' >> "$D/validation.log"; finish REVIEW;;
 status) find "$W/steps" -name status -print -exec cat {} \;;;
 logs) [[ -d $W/steps/$step ]] || die 'Unknown step'; latest=$(find "$W/steps/$step" -mindepth 1 -maxdepth 1 -type d | sort | tail -1); [[ -f $latest/execution.log ]] || die 'No execution log'; cat "$latest/execution.log";;
 report) { printf 'step\tattempt\tstatus\n'; while IFS= read -r p; do a=${p#"$W/steps/"}; printf '%s\t%s\t%s\n' "${a%%/*}" "$(basename "$(dirname "$p")")" "$(cat "$p")"; done < <(find "$W/steps" -name status | sort); } > "$W/reports/summary.tsv"; cp "$W/reports/summary.tsv" "$W/reports/summary.txt"; { echo '<!doctype html><meta charset="utf-8"><title>DR pilot report</title><h1>DR pilot status</h1><pre>'; sed -e 's/\&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' "$W/reports/summary.tsv"; echo '</pre>'; } > "$W/reports/summary.html"; cat "$W/reports/summary.txt";;
 *) die "Unknown mode $mode";;
esac
