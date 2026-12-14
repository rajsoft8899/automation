#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
die(){ echo "STOP: $*" >&2; exit 1; }
tool_dir=$(cd "$(dirname "$0")" && pwd)
# DR only. No production credentials or remote command paths in this engine.
source "$tool_dir/standby-setup.sh"
if [[ ${0##*/} == generate-dr.sh ]]; then
 mode=package
[[ $# -gt 0 && -d $1 ]] || die "Usage: bash generate-dr.sh EXPORT_DIR --data +DATA --reco +RECO [--tde-base /u05/wallets]"
transfer=$(realpath "$1"); shift
[[ -O $transfer && $(stat -c %a "$transfer") == 700 ]] || die "Expected private mode 700 export directory"
for x in metadata.txt.gz source.spfile orapw SHA256SUMS; do
 [[ -f $transfer/$x && ! -L $transfer/$x && -s $transfer/$x ]] || die "Incomplete export: $x"
done
(cd "$transfer" && sha256sum metadata.txt.gz source.spfile orapw | cmp - SHA256SUMS) || die "Export checksum mismatch"
archive="$transfer/metadata.txt.gz"
DATA= FRA= TDE_BASE=/u05/wallets CHANNELS=4 NEW_UNIQUE= FRA_GB= RA_SERVICE= RA_LIB= RA_WALLET= CF_HANDLE=
ORACLE_SID= PEER_SID= ASM_SID= ACTIVE_NODE= PEER_NODE=
while (( $# )); do
 [[ $# -ge 2 ]] || die "Missing value for $1"
 case $1 in
  --data) DATA=${2^^} ;; --reco) FRA=${2^^} ;;
  --tde-base) TDE_BASE=${2%/} ;; --name) NEW_UNIQUE=${2^^} ;;
  --fra-gb) FRA_GB=$2 ;; --channels) CHANNELS=$2 ;;
  --sid) ORACLE_SID=$2 ;; --peer-sid) PEER_SID=$2 ;;
  --grid-home) GRID_HOME=$2 ;; --db-home) ORACLE_HOME=$2 ;; --asm-sid) ASM_SID=$2 ;;
  --ra-lib) RA_LIB=$2 ;; --ra-wallet) RA_WALLET=$2 ;; --ra-service) RA_SERVICE=$2 ;;
  --control-handle) CF_HANDLE=$2 ;;
  *) die "Unknown option $1" ;;
 esac
 shift 2
done
unset TWO_TASK LOCAL ORACLE_PDB_SID ORACLE_PATH SQLPATH ORACLE_UNQNAME
export LC_ALL=C
[[ $(id -u) != 0 && -x ${ORACLE_HOME:?Use the DR Oracle home}/bin/srvctl ]] || die "Run on DR as Oracle owner"
TARGET_HOST=$(hostname -f)
if [[ -z ${GRID_HOME:-} && -r /etc/oracle/olr.loc ]]; then GRID_HOME=$(awk -F= '$1=="crs_home"{print $2;exit}' /etc/oracle/olr.loc); fi
[[ -x ${GRID_HOME:-}/bin/olsnodes && -x ${GRID_HOME:-}/bin/asmcmd ]] || die "Specify --grid-home"
ACTIVE_NODE=$("$GRID_HOME/bin/olsnodes" -l)
nodes=$("$GRID_HOME/bin/olsnodes")
PEER_NODE=$(awk -v n="$ACTIVE_NODE" '$1!=n {print $1}' <<< "$nodes")
[[ $(wc -w <<< "$nodes") == 2 && $PEER_NODE =~ ^[A-Za-z0-9_.-]+$ && $ACTIVE_NODE =~ ^[A-Za-z0-9_.-]+$ ]] || die "Expected two DR cluster nodes"
if [[ -z $ASM_SID ]]; then ASM_SID=$(ps -eo comm= | sed -n 's/^asm_pmon_\(+ASM[0-9][0-9]*\)$/\1/p'); fi
[[ $ASM_SID =~ ^\+ASM[0-9]+$ ]] || die "Supply --asm-sid +ASM1 or the actual local SID"
TARGET_ADMIN="${ORACLE_BASE:-$(dirname "$(dirname "$ORACLE_HOME")")}/admin"
if [[ -z ${ORACLE_BASE:-} && -x $ORACLE_HOME/bin/orabase ]]; then TARGET_ADMIN=$("$ORACLE_HOME/bin/orabase")/admin; fi
[[ $TDE_BASE =~ ^(/[a-zA-Z0-9_.-]+)+$ && $TDE_BASE/ != */../* && $TDE_BASE/ != */./* && $(realpath -m "$TDE_BASE") == "$TDE_BASE" ]] || die "Use an absolute TDE path without links"
ancestor=$TDE_BASE
while [[ ! -d $ancestor ]]; do ancestor=$(dirname "$ancestor"); done
ACFS_MOUNT=$(findmnt -rn -T "$ancestor" -o TARGET)
[[ $ACFS_MOUNT =~ ^(/[a-zA-Z0-9_.-]+)+$ && $(findmnt -rn -M "$ACFS_MOUNT" -o FSTYPE) == acfs ]] || die "Mount the destination ACFS first"
capture=$(mktemp -d "$tool_dir/import.XXXXXXXX")
(ulimit -f 65536; gzip -dc -- "$archive" > "$capture/source.txt")
cd "$capture"
grep -qx DONE source.txt || die "Incomplete source metadata"
[[ $(grep -c '^ID|' source.txt) == 1 && $(grep -c '^LOCAL|' source.txt) == 1 && $(grep -c '^RUNNING|' source.txt) == 2 ]] || die "Invalid source identity"
awk -F'|' '$1!~/^(LOCAL|ID|RUNNING|VERSION|RACPARAM|P|DF|TF|ORL|ONLINE|BYTES|SCN|RA|CF|ENDID|DONE)$/ {exit 1}
$1=="P" && $2!~/^(cluster_database|dg_broker_start|compatible|db_block_size|db_files|processes|sga_target|sga_max_size|pga_aggregate_target|pga_aggregate_limit|memory_target|memory_max_target|undo_tablespace|remote_login_passwordfile|db_domain|log_archive_config|db_cache_size|shared_pool_size|large_pool_size|java_pool_size|streams_pool_size|use_large_pages|open_cursors|audit_trail|parallel_max_servers|undo_retention|enable_pluggable_database|db_recovery_file_dest_size|wallet_root|tde_configuration)$/ {exit 1}' source.txt || die "Unsupported source metadata"
IFS='|' read -r tag EXPECTED_DBID EXPECTED_DB_NAME SOURCE_UNIQUE role cdb incarnation < <(grep '^ID|' source.txt)
[[ $role == PRIMARY && $EXPECTED_DBID =~ ^[1-9][0-9]*$ && $EXPECTED_DB_NAME =~ ^[A-Za-z][a-zA-Z0-9_]{0,7}$ ]] || die "Expected the test primary"
grep -Fxq "ENDID|$EXPECTED_DBID|$SOURCE_UNIQUE|PRIMARY" source.txt || die "Capture changed during discovery"
IFS='|' read -r tag SOURCE_SID SOURCE_HOST < <(grep '^LOCAL|' source.txt)
IFS='|' read -r tag SOURCE_PEER SOURCE_PEER_HOST number < <(awk -F'|' -v sid="$SOURCE_SID" '$1=="RUNNING" && toupper($2)!=toupper(sid)' source.txt)
for host in "$SOURCE_HOST" "$SOURCE_PEER_HOST"; do
 [[ $host =~ ^[A-Za-z0-9_.-]+$ ]] || die "Invalid source host"
 short=${host%%.*}
 for localnode in "$ACTIVE_NODE" "$PEER_NODE" "$TARGET_HOST"; do
  node=${localnode%%.*}
  [[ ${short,,} != "${node,,}" ]] || die "Refusing to prepare on the source cluster"
 done
done
NEW_UNIQUE=${NEW_UNIQUE:-${EXPECTED_DB_NAME}_DR}
ORACLE_SID=${ORACLE_SID:-${EXPECTED_DB_NAME}DR1}
PEER_SID=${PEER_SID:-${EXPECTED_DB_NAME}DR2}
if [[ -z $FRA_GB ]]; then
 FRA_GB=$(awk -F'|' '$1=="P" && $2=="db_recovery_file_dest_size" && $3 ~ /^[0-9]+$/ && $3>0 {printf "%.0f",int(($3+1073741823)/1073741824)}' source.txt)
 [[ -n $FRA_GB ]] || die "No positive FRA size on source. Use --fra-gb"
fi
mapfile -t settings < <(awk -F'|' '$1=="RA" && $2!="" && $3!="" && $4!="" {print $2"|"$3"|"$4}' source.txt | sort -u)
if [[ ${#settings[@]} == 1 ]]; then
 IFS='|' read -r lib wa service <<< "${settings[0]}"
 RA_SERVICE=${RA_SERVICE:-$service}
 RA_WALLET=${RA_WALLET:-$wa}
 RA_LIB=${RA_LIB:-$lib}
fi
if [[ ! -r $RA_LIB && -r $ORACLE_HOME/lib/libra.so ]]; then RA_LIB="$ORACLE_HOME/lib/libra.so"; fi
[[ -n $RA_LIB && -n $RA_SERVICE && -n $RA_WALLET ]] || die "Persistent RA channel absent/ambiguous. Use destination --ra-lib --ra-wallet --ra-service"
if [[ -z $CF_HANDLE ]]; then
 [[ ${#settings[@]} == 1 ]] || die "Confirm the intended SBT backup with --control-handle"
 CF_HANDLE=$(awk -F'|' '$1=="CF"{print $3;exit}' source.txt)
 [[ -n $CF_HANDLE ]] || die "No recorded primary control file piece. Use --control-handle"
 echo "Candidate only: $CF_HANDLE. Confirm this is the intended ZDLRA piece before restore."
fi
grep '^RUNNING|' source.txt > instances.txt
grep -E '^(ID|SCN|VERSION|ORL|BYTES)\|' source.txt > identity.txt
cat identity.txt instances.txt
echo "Selected DR cluster: $ACTIVE_NODE / $PEER_NODE. Active $ORACLE_SID, peer $PEER_SID"
echo "DR $NEW_UNIQUE, DATA $DATA, RECO $FRA, FRA ${FRA_GB}G, TDE $TDE_BASE/$NEW_UNIQUE/tde"
echo "Verify RA module $RA_LIB and credential wallet $RA_WALLET before use."

else
 mode=${1:-help}
 case $mode in stage|plan|build|inspect|rac|finish|archives|status) ;; *) die "Unknown DR command";; esac
 site="$tool_dir/standby-site.sh"
 fingerprint=$(sha256sum < "$site")
 source "$site"
fi
PRIMARY_UNIQUE=$SOURCE_UNIQUE
unset TWO_TASK LOCAL ORACLE_PDB_SID SQLPATH ORACLE_PATH ORACLE_UNQNAME
export ORACLE_HOME ORACLE_SID PATH="$ORACLE_HOME/bin:/usr/bin:/bin" LD_LIBRARY_PATH="$ORACLE_HOME/lib"
export LC_ALL=C NLS_LANG=AMERICAN_AMERICA.AL32UTF8
[[ $ACTIVE_NODE =~ ^[a-zA-Z0-9_.-]+$ && $PEER_NODE =~ ^[a-zA-Z0-9_.-]+$ && $ACTIVE_NODE != "$PEER_NODE" && ${PEER_SID^^} != ${ORACLE_SID^^} ]] || die "Check RAC mapping"
for v in "$PEER_SID" "$SOURCE_SID" "$SOURCE_UNIQUE" "$ORACLE_SID" "$NEW_UNIQUE" "$SOURCE_PEER" "$EXPECTED_DB_NAME"; do
 [[ $v =~ ^[A-Za-z][A-Za-z0-9_]{0,29}$ ]] || die "Invalid identifier $v"
done
[[ $EXPECTED_DBID =~ ^[1-9][0-9]*$ ]] || die "Invalid DBID"
[[ ${SOURCE_UNIQUE^^} != ${NEW_UNIQUE^^} && ${SOURCE_SID^^} != ${SOURCE_PEER^^} ]] || die "Duplicate identity"
for key in ORACLE_HOME RA_LIB RA_WALLET; do
 p=${!key}
 [[ $p =~ ^(/[A-Za-z0-9_.-]+)+$ && $p/ != */../* && $p/ != */./* ]] || die "Unsafe path $p"
done
[[ $DATA =~ ^\+[A-Z][A-Z0-9_]*$ && $FRA =~ ^\+[A-Z][A-Z0-9_]*$ && $DATA != "$FRA" ]] || die "Two different ASM groups required"
header='whenever oserror exit failure
whenever sqlerror exit failure
set define off
set pages 0 feedback off heading off verify off echo off lines 32767 trimspool on tab off'
check_rac(){
 local prefix=$1
 awk -v db="$2" -v active="$3" -v peer="${4:-}" -v host="${5:-}" -v other="${6:-}" '
 function clean(x){sub(/^[ \t]+/,"",x);sub(/[ \t\r]+$/,"",x);return toupper(x)}
 function fail(){print "Unexpected RAC configuration or placement; inspect SRVCTL reports" > "/dev/stderr";exit 1}
 NR==FNR {
   pos=index($0,":")
   if(pos){k=clean(substr($0,1,pos-1));if(k=="DATABASE TYPE") k="TYPE";v[k]=clean(substr($0,pos+1));seen[k]++}
   next
 }
 toupper($1)=="INSTANCE" {
   if(toupper($3)=="IS" && toupper($4)=="RUNNING" && toupper($5)=="ON" && toupper($6)=="NODE" && NF==7){
    running++;live=clean($2);node=clean($7)
   } else if(toupper($3)=="IS" && toupper($4)=="NOT" && toupper($5)=="RUNNING"){
    offline++;idle=clean($2)
   } else bad=1
 }
 END {
   if(bad || running!=1 || offline!=1 || live!=toupper(active) || idle==live || idle!~/^[A-Z][A-Z0-9_]*$/) fail()
   if(seen["DATABASE UNIQUE NAME"]!=1 || seen["DATABASE INSTANCES"]!=1 || seen["CONFIGURED NODES"]!=1 || seen["TYPE"]!=1 || seen["DATABASE ROLE"]!=1) fail()
   if(v["DATABASE UNIQUE NAME"]!=toupper(db) || v["TYPE"]!="RAC" || v["DATABASE ROLE"]!="PHYSICAL_STANDBY") fail()
   if(split(v["DATABASE INSTANCES"],a,",")!=2 || split(v["CONFIGURED NODES"],b,",")!=2) fail()
   for(i=1;i<=2;i++){inst[clean(a[i])]=1;nodes[clean(b[i])]=1}
   if(!inst[live] || !inst[idle] || !nodes[node] || clean(b[1])==clean(b[2]) || !clean(b[1]) || !clean(b[2])) fail()
   if(peer!="" && (idle!=toupper(peer) || node!=toupper(host) || !nodes[toupper(other)] || node==toupper(other))) fail()
   print idle
 }' "$prefix.config" "$prefix.status"
}
snapshot="$tool_dir/snapshot"
[[ ${TARGET_HOST%%.*} != "${SOURCE_HOST%%.*}" && ${TARGET_HOST%%.*} != "${SOURCE_PEER_HOST%%.*}" && $TARGET_HOST =~ ^[A-Za-z0-9.-]+$ && "${SOURCE_HOST,,}" != "${TARGET_HOST,,}" && "${SOURCE_PEER_HOST,,}" != "${TARGET_HOST,,}" ]] || die "Use a separate target FQDN"
[[ $TARGET_ADMIN =~ ^(/[A-Za-z0-9_.-]+)+$ && $TARGET_ADMIN/ != */../* && $TARGET_ADMIN/ != */./* && $GRID_HOME =~ ^(/[A-Za-z0-9_.-]+)+$ && $ASM_SID =~ ^\+ASM[0-9]+$ ]] || die "Check admin path and Grid settings"

if [[ $mode == package ]]; then
 [[ $(id -u) != 0 && $(hostname -f) == "$TARGET_HOST" ]] || die "Package only on DR"
 [[ $CF_HANDLE != AUTO && $CF_HANDLE != REPLACE_ME && $RA_SERVICE != AUTO ]] || die "Supply an existing ZDLRA control file piece and DR RA settings"
 bundle=$(mktemp -d "$tool_dir/DR2-$NEW_UNIQUE.XXXXXXXX")
 snapshot="$bundle/snapshot"
 mkdir "$snapshot"
 cd "$snapshot"
 for file in source.txt identity.txt instances.txt; do
  [[ -s $capture/$file && ! -L $capture/$file ]] || die "Missing discovery artifact $file"
  cp "$capture/$file" "$file"
 done
 hash=$(sha256sum < "$transfer/orapw")
 printf 'PWHASH|%s\n' "${hash%% *}" >> source.txt
 sha256sum source.txt identity.txt instances.txt > collected.sha256
 cp "$tool_dir/generate-dr.sh" "$bundle/standby-engine.sh"
 cp "$tool_dir/standby-setup.sh" "$tool_dir/standby-manual.sh" "$bundle/"
 for name in TARGET_HOST ACTIVE_NODE PEER_NODE PEER_SID SOURCE_HOST SOURCE_PEER_HOST SOURCE_SID SOURCE_PEER SOURCE_UNIQUE ORACLE_HOME ORACLE_SID NEW_UNIQUE EXPECTED_DBID EXPECTED_DB_NAME DATA FRA GRID_HOME ASM_SID FRA_GB RA_LIB RA_WALLET RA_SERVICE CF_HANDLE CHANNELS TARGET_ADMIN ACFS_MOUNT TDE_BASE; do
  printf '%s=%q\n' "$name" "${!name}"
 done > "$bundle/standby-site.sh"
 fingerprint=$(sha256sum < "$bundle/standby-site.sh")
 mode=generate
fi
wallet="$TDE_BASE/$NEW_UNIQUE"
base="$HOME/.dr2-$ORACLE_SID"
if [[ $mode != status && $mode != generate && $mode != stage ]]; then
 [[ $(findmnt -rn -M "$ACFS_MOUNT" -o FSTYPE) == acfs && $(findmnt -rn -T "$wallet/tde" -o TARGET) == "$ACFS_MOUNT" && $(realpath "$wallet/tde") == "$wallet/tde" ]] || die "Expected ACFS wallet on the selected mount"
 for file in ewallet.p12 cwallet.sso; do
  [[ -r $wallet/tde/$file && -s $wallet/tde/$file && ! -L $wallet/tde/$file ]] || die "Provision TDE wallet first"
 done
 if [[ $mode == build || $mode == plan || $mode == rac ]]; then verify_tde "$wallet/tde"; fi
fi
[[ $RA_SERVICE =~ ^[a-zA-Z0-9_./:-]+$ && $CF_HANDLE =~ ^[a-zA-Z0-9_./:-]+$ && $CHANNELS =~ ^([1-9]|1[0-6])$ && $FRA_GB =~ ^[1-9][0-9]*$ ]] || die "Check RA and sizing"
if [[ $mode == generate ]]; then
 run="$bundle/generated"
 mkdir "$run"
else
[[ $(hostname -f) == "$TARGET_HOST" && $(id -u) != 0 ]] || die "Wrong host or root"
base="$HOME/.dr2-$ORACLE_SID"
mkdir -p "$base"
exec 9>"$base/lock"
flock -n 9 || die "Already running"
run=$(mktemp -d "$base/run.XXXXXXXX")
fi
echo "Artifacts: $run"
cd "$run"
if [[ $mode != generate ]]; then exec > >(tee -a engine.log) 2>&1; fi

sql(){ { echo "$header"; cat; echo 'exit success'; } | sqlplus -L -s / as sysdba; }
set_standby_guard
check_target_rac(){
 "$ORACLE_HOME/bin/srvctl" config database -db "$NEW_UNIQUE" > target.config
 "$ORACLE_HOME/bin/srvctl" status database -db "$NEW_UNIQUE" > target.status
 cat target.status
 check_rac target "$NEW_UNIQUE" "$ORACLE_SID" "$PEER_SID" "$ACTIVE_NODE" "$PEER_NODE" > target.peer
}
verify_layout(){
 check_target_rac
 verify_rac_sql | sql
 verify_storage_sql | sql
 sql <<SQL > asm-files
$guard
select name from v\$controlfile union all select member from v\$logfile;
SQL
 sql <<SQL | sed '/^$/d;s/[[:space:]]*$//' | sort > target-orl
select 'ORL|'||thread#||'|'||count(*)||'|'||max(bytes) from v\$log group by thread#;
SQL
 cmp "$previous/source-orl" target-orl || die "Thread IDs, counts or sizes differ from source"
 [[ -s asm-files ]] || die "Empty ASM inventory"
 local f
 while IFS= read -r f; do
  [[ -n $f ]] || continue
  [[ $f =~ ^\+[A-Za-z0-9_./-]+$ ]] || die "Unexpected ASM name $f"
  ORACLE_HOME="$GRID_HOME" ORACLE_SID="$ASM_SID" LD_LIBRARY_PATH="$GRID_HOME/lib" "$GRID_HOME/bin/asmcmd" --privilege sysdba ls "$f" > asm-check || die "Missing ASM file $f"
  [[ -s asm-check ]] || die "Empty ASM result $f"
 done < asm-files
}
check_marker(){
 previous=""
 previous=$(cat "$base/restored")
 [[ $previous == "$base"/run.* && $(cat "$previous/config.sha") == "$fingerprint" ]] || die "Missing restore or changed configuration"
 cmp "$previous/collected.sha256" "$snapshot/collected.sha256" || die "Use original build snapshot"
 [[ $mode == archives ]] || cmp "$previous/source-orl" source-orl || die "Source thread layout changed"
}
finish_build(){
 check_marker
 verify_layout
 sql <<SQL
$guard
alter system set standby_file_management=AUTO scope=both sid='*';
SQL
printf '%s\n' "$previous" > "$base/verified"
echo "DR test mounted and verified. No source SQL generated. Transport and apply disabled."
}
if [[ $mode == archives ]]; then
 archive_range "${4:-}" "${5:-}" "${6:-}" "${7:-}"
 exit
fi
if [[ $mode == status ]]; then
 check_target_rac
 sql <<SQL
$guard
select db_unique_name,database_role,open_mode,current_scn from v\$database;
select process,status,thread#,sequence# from v\$managed_standby;
select * from v\$archive_gap;
select name,value,datum_time from v\$dataguard_stats;
select thread#,max(sequence#) last_applied from v\$archived_log where applied='YES' and resetlogs_change#=(select resetlogs_change# from v\$database) group by thread#;
SQL
 exit
fi
for f in source.txt identity.txt instances.txt collected.sha256; do
 [[ -s $snapshot/$f && ! -L $snapshot/$f ]] || die "Missing local snapshot file: $f"
 cp -- "$snapshot/$f" "$f"
done
sha256sum source.txt identity.txt instances.txt | cmp - collected.sha256 || die "Snapshot checksum failure"

sed -i 's/[[:space:]]*$//' source.txt
grep -qx DONE source.txt || die "Incomplete discovery"
! grep -Eq 'ORA-|SP2-' source.txt || die "Check source.txt"
get(){ awk -F'|' -v k="$1" '$1=="P" && $2==k {print $3}' source.txt; }
IFS='|' read -r tag dbid db src role cdb incarnation < <(grep '^ID|' source.txt)
[[ $(grep -c '^ORL|' source.txt) == 2 ]] || die "Expected two redo threads"
[[ $dbid == "$EXPECTED_DBID" && $src == "${SOURCE_UNIQUE^^}" && $role == PRIMARY && $db == "${EXPECTED_DB_NAME^^}" && $db =~ ^[A-Za-z][A-Za-z0-9_]*$ && $incarnation =~ ^[0-9]+$ ]] || die "Source identity"
[[ $(grep -c '^RUNNING|' source.txt) == 2 ]] || die "Expected two source RAC instances"
grep -Fiq "RUNNING|$SOURCE_SID|$SOURCE_HOST|" source.txt || die "Source mapping mismatch"
grep -Fiq "RUNNING|$SOURCE_PEER|$SOURCE_PEER_HOST|" source.txt || die "Source peer mismatch"
grep -q '^VERSION|19\.' source.txt && [[ $(get cluster_database) == TRUE && $(get dg_broker_start) == FALSE ]] || die "Requires 19c RAC without broker"
source_peer=$SOURCE_PEER
cat instances.txt
echo "Planned DR2: $ORACLE_SID on $ACTIVE_NODE running, $PEER_SID on $PEER_NODE offline"
: > instance.ora
for key in instance_number thread undo_tablespace; do
 values=()
 for sid in "$SOURCE_SID" "$source_peer"; do
  val=$(awk -F'|' -v sid="$sid" -v key="$key" '$1=="RACPARAM" && toupper($2)==toupper(sid) && $3==key {print $4}' source.txt)
  if [[ $key == undo_tablespace ]]; then
   [[ $val =~ ^[a-zA-Z][a-zA-Z0-9_]*$ ]] || die "Check explicit $sid.$key in source SPFILE"
  else
   [[ $val =~ ^[1-9][0-9]*$ ]] || die "Check explicit $sid.$key in source SPFILE"
  fi
  values+=("$val")
 done
 [[ ${values[0]^^} != ${values[1]^^} ]] || die "Duplicate RAC $key"
 echo "$ORACLE_SID.$key='${values[0]}'" >> instance.ora
 echo "$PEER_SID.$key='${values[1]}'" >> instance.ora
done
cat > clusterware.review <<EOF
# DR2 only. Provision the named shared ASM aliases first. Review restart policy.
$ORACLE_HOME/bin/srvctl add database -db $NEW_UNIQUE -dbname $db -oraclehome $ORACLE_HOME -dbtype RAC -role PHYSICAL_STANDBY -startoption MOUNT -policy MANUAL -spfile $DATA/$NEW_UNIQUE/spfile$NEW_UNIQUE.ora -pwfile $DATA/$NEW_UNIQUE/orapw$NEW_UNIQUE -acfspath $ACFS_MOUNT
$ORACLE_HOME/bin/srvctl add instance -db $NEW_UNIQUE -instance $ORACLE_SID -node $ACTIVE_NODE
$ORACLE_HOME/bin/srvctl add instance -db $NEW_UNIQUE -instance $PEER_SID -node $PEER_NODE
$ORACLE_HOME/bin/srvctl start instance -db $NEW_UNIQUE -instance $ORACLE_SID -startoption MOUNT
$ORACLE_HOME/bin/srvctl status database -db $NEW_UNIQUE
EOF
dg=$(get log_archive_config | tr -d ' ' | tr a-z A-Z)
if [[ -z $dg || $dg == NODG_CONFIG ]]; then dg="DG_CONFIG=($src)"; fi
[[ $dg =~ ^DG_CONFIG=\(([A-Z0-9_,]+)\)$ ]] || die "Expected explicit DG_CONFIG"
members=${BASH_REMATCH[1]}

[[ ,$members, == *",$src,"* ]] || die "Source missing from DG_CONFIG"
[[ ,$members, != *",${NEW_UNIQUE^^},"* ]] || die "DR name already in primary DG_CONFIG"
members+=",$NEW_UNIQUE"
awk -F'|' '$1=="TF"{print $2}' source.txt | sort -u > tempfile-ids.txt
grep '^DF|' source.txt > datafile-inventory.txt || die "Missing datafile inventory"
grep '^ORL|' source.txt | sort > source-orl
echo "$fingerprint" > config.sha
while IFS='|' read -r tag thread groups bytes; do
 [[ $thread =~ ^[1-9][0-9]*$ && $groups =~ ^[1-9][0-9]*$ && $bytes =~ ^[1-9][0-9]*$ ]] || die "Invalid redo discovery"
 echo "Thread $thread requires $groups online groups and at least $((groups+1)) standby groups."
 echo "Largest online size $bytes bytes. Each group needs one member in $DATA and one in $FRA."
 echo "Example for ONE missing standby group after DBA review only"
 echo "ALTER DATABASE ADD STANDBY LOGFILE THREAD $thread ('$DATA','$FRA') SIZE $bytes;"
done < source-orl > redo-plan.txt
cat redo-plan.txt
if [[ $mode == inspect ]]; then
 check_marker
 inspect_restored
 exit
fi
if [[ $mode == stage ]]; then stage_credentials "${4:-}"; exit; fi
if [[ $mode == rac ]]; then
 [[ ${4:-} == CONFIGURE-RAC ]] || die "Run rac CONFIGURE-RAC after reviewing DR2 paths"
 configure_rac
 exit
fi
if [[ $mode == finish ]]; then finish_build; exit; fi
if [[ $mode == build || $mode == plan ]]; then
 [[ ! -e $base/restored ]] || die "Existing restore record. Review before attempting a fresh build."
 [[ $mode == plan || ( ${4:-} == "BUILD-$NEW_UNIQUE-$dbid" && $CF_HANDLE != REPLACE_ME ) ]] || die "Need real handle and BUILD-$NEW_UNIQUE-$dbid"
 [[ -r $RA_LIB && -r $RA_WALLET/cwallet.sso && -s $ORACLE_HOME/dbs/orapw$ORACLE_SID ]] || die "Missing RA module, wallet or password file"
 for f in "$ORACLE_HOME/dbs/"{spfile$ORACLE_SID.ora,init$ORACLE_SID.ora,spfile.ora}; do
  [[ ! -e $f && ! -L $f ]] || die "Existing $f"
 done
 sql <<< 'select 1 from dual;' > probe 2>&1 && die "Instance running"
 grep -q 'ORA-01034' probe || die "Cannot confirm idle SID"
fi

cat > init.ora <<EOF
*.db_name='$db'
*.db_unique_name='$NEW_UNIQUE'
*.cluster_database=FALSE
*.db_create_file_dest='$DATA'
*.db_create_online_log_dest_1='$DATA'
*.db_create_online_log_dest_2='$FRA'
*.control_files='$DATA','$FRA'
*.wallet_root='$wallet'
*.tde_configuration='KEYSTORE_CONFIGURATION=FILE'
*.db_recovery_file_dest_size=${FRA_GB}G
*.db_recovery_file_dest='$FRA'
*.audit_file_dest='$TARGET_ADMIN/$NEW_UNIQUE/adump'
*.log_archive_config='DG_CONFIG=($members)'
*.log_archive_dest_1='LOCATION=USE_DB_RECOVERY_FILE_DEST VALID_FOR=(ALL_LOGFILES,ALL_ROLES) DB_UNIQUE_NAME=$NEW_UNIQUE'
*.standby_file_management='MANUAL'
*.dg_broker_start=FALSE
EOF
while IFS='|' read -r kind key val; do
 [[ $kind == P && -n $val ]] || continue
 case $key in cluster_database|dg_broker_start|log_archive_config|db_recovery_file_dest_size|wallet_root|tde_configuration) continue;; esac
 [[ $key =~ ^[a-z_0-9]+$ && $val =~ ^[A-Za-z0-9_.-]+$ ]] || die "Review $key"
 echo "*.$key='$val'" >> init.ora
done < source.txt
channel(){ echo "allocate channel ra$1 device type sbt_tape parms 'SBT_LIBRARY=$RA_LIB,ENV=(RA_WALLET=location=file:$RA_WALLET credential_alias=$RA_SERVICE)';"; }
cat > control.rman <<EOF
set dbid $dbid;
run {
$(channel 1)
restore standby controlfile from '$CF_HANDLE';
}
exit;
EOF
for action in preview restore; do
 {
 echo 'run {'
 for ((i=1;i<=CHANNELS;i++)); do channel "$i"; done
 if [[ $action == preview ]]; then
  echo 'restore database preview;'
 else
  echo 'set newname for database to new;'
  while IFS= read -r id; do
   [[ $id =~ ^[1-9][0-9]*$ ]] || die "Bad tempfile number"
   echo "set newname for tempfile $id to new;"
  done < tempfile-ids.txt
  echo 'restore database;'
  echo 'switch datafile all;'
  if [[ -s tempfile-ids.txt ]]; then echo 'switch tempfile all;'; fi
 fi
 echo '}'
 echo 'exit;'
 } > "$action.rman"
done
if [[ $mode == generate ]]; then
 cat > handoff.txt <<EOF
Source $src ($SOURCE_HOST / $SOURCE_SID), DBID $dbid, resetlogs SCN $incarnation
Target $NEW_UNIQUE on $TARGET_HOST, active $ORACLE_SID and offline $PEER_SID
Shared ASM $DATA and $FRA. Shared TDE directory $wallet/tde
Review source.txt for identity, redo sizes and datafile inventory. Verify approved TDE and password files separately on DR.
Datafile bytes at snapshot: $(awk -F'|' '$1=="BYTES"{print $2}' source.txt)
Keep the archive private. No keys, password files or backup pieces are included.
Selected control file backup: $CF_HANDLE
Review SBT library $RA_LIB, RA wallet $RA_WALLET and service $RA_SERVICE.
Confirm the standby control file handle, SBT access, archive coverage and free space.
Discovery used local OS authentication on the source. The generated kit has no discovery command.
EOF
 cat > "$bundle/build-standby.sh" <<'RUNNER'
#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
cd "$(dirname "$0")"
sha256sum --check --quiet manifest.sha256
source ./standby-site.sh
case ${1:-help} in
 generate) exec bash ./standby-manual.sh ;;
 stage|rac) exec bash ./standby-engine.sh "$1" ./standby-site.sh ./snapshot "${2:-}" ;;
 archives) exec bash ./standby-engine.sh archives ./standby-site.sh ./snapshot "${2:-}" "${3:-}" "${4:-}" "${5:-}" ;;
 plan|inspect|finish|status) exec bash ./standby-engine.sh "$1" ./standby-site.sh ./snapshot ;;
 build)
  [[ ${2:-} == ISOLATED-ASM ]] || { echo "Verify DR2 cannot see original ASM files, then use build ISOLATED-ASM" >&2; exit 2; }
  exec bash ./standby-engine.sh build ./standby-site.sh ./snapshot "BUILD-$NEW_UNIQUE-$EXPECTED_DBID" "$2" ;;
 help) cat <<INFO
DR2 $NEW_UNIQUE on $TARGET_HOST, DBID $EXPECTED_DBID. Run as the Oracle owner.
1. Review generated/ and snapshot/. Confirm two free SIDs, matching homes, ASM space,
   new ASM namespace, correct backup, usable archived logs and shared ACFS on both nodes.
   bash build-standby.sh stage /absolute/path/to/private-export
   Manually supply ewallet.p12 and cwallet.sso alongside orapw on DR only.
2. bash build-standby.sh plan
   bash build-standby.sh generate   (write numbered review files only)
   Choose manual execution OR continue with the automated steps below.
3. bash build-standby.sh build ISOLATED-ASM   (creates files and restores the database; do not repeat)
4. bash build-standby.sh inspect
   Review rac.ora.review, reconcile inherited redo paths and tempfiles. Leave the
   restored instance mounted. Run bash build-standby.sh rac CONFIGURE-RAC
   to add missing SRLs, create shared files, restart via Clusterware and verify.
5. bash build-standby.sh finish
6. bash build-standby.sh status
No automatic transport, FAL or recovery start. This is a mounted restore test only.
Optional: archives THREAD FIRST LAST preview (or RESTORE-LOGS) from ZDLRA.
INFO
 ;;
 *) echo "Unknown action" >&2; exit 2 ;;
esac
RUNNER
 bash -n "$bundle/build-standby.sh"
 chmod 700 "$bundle/build-standby.sh"
 cd "$bundle"
 sha256sum standby-engine.sh standby-setup.sh standby-manual.sh standby-site.sh build-standby.sh snapshot/* generated/* > manifest.sha256
 cd "$tool_dir"
 tar -czf "$bundle.tar.gz" -- "${bundle##*/}"
 tar -tzf "$bundle.tar.gz" >/dev/null
 echo "DR-local kit: $bundle"; echo "Protected backup copy: $bundle.tar.gz"
 sha256sum "${bundle##*/}.tar.gz" | tee "$bundle.tar.gz.sha256"
 bash "$bundle/build-standby.sh" generate
 echo "Next: cd '$bundle'"
 printf 'Stage after placing wallets: bash build-standby.sh stage %q\n' "$transfer"
 exit 0
fi
for artifact in tempfile-ids.txt instance.ora init.ora control.rman preview.rman restore.rman clusterware.review redo-plan.txt; do
 cmp "$tool_dir/generated/$artifact" "$artifact" || die "Generated plan differs: $artifact"
done
echo "Review source.txt, init.ora, and *.rman"
[[ -x $GRID_HOME/bin/asmcmd && -n $ASM_SID ]] || die "Check ASM environment"
target_cluster
[[ -r $RA_LIB && -r $RA_WALLET/cwallet.sso && -s $ORACLE_HOME/dbs/orapw$ORACLE_SID ]] || die "Missing RA module, wallet or password file"
ORACLE_HOME="$GRID_HOME" ORACLE_SID="$ASM_SID" LD_LIBRARY_PATH="$GRID_HOME/lib" "$GRID_HOME/bin/asmcmd" --privilege sysdba lsdg > disk-groups.txt
cat disk-groups.txt
for group in "$DATA" "$FRA"; do
 awk -v g="${group#+}/" '$1=="MOUNTED" && toupper($NF)==g {ok=1} END {exit !ok}' disk-groups.txt || die "ASM diskgroup unavailable: $group"
done
asm_local ls "$DATA/" > data-root.txt
asm_local ls "$FRA/" > reco-root.txt
if awk -v n="$NEW_UNIQUE/" '{for(i=1;i<=NF;i++) if(toupper($i)==toupper(n)) found=1} END {exit !found}' data-root.txt reco-root.txt; then die "Existing target ASM namespace"; fi
check_asm_roots
capacity_report
if [[ $mode == plan ]]; then
 printf '%s\n' "$fingerprint" > "$run/plan.sha"
 printf '%s\n' "$run" > "$base/latest-plan"
 echo "PLAN PASSED. Review ASM capacity, site isolation, SBT access, channel settings and backup coverage before build."
 exit 0
fi
planned=$(cat "$base/latest-plan") || die "Run plan first"
[[ $planned == "$base"/run.* && $(cat "$planned/plan.sha") == "$fingerprint" ]] || die "Run plan on this kit first"
cmp "$planned/collected.sha256" collected.sha256 || die "Plan snapshot differs"
[[ ${5:-} == ISOLATED-ASM ]] || die "Confirm independent ASM storage first"
mkdir -p "$TARGET_ADMIN/$NEW_UNIQUE/adump"
[[ $run =~ ^/[a-zA-Z0-9_./-]+$ ]] || die "Unsafe HOME"
sql <<SQL
create spfile from pfile='$run/init.ora';
startup nomount
SQL
rman target / nocatalog cmdfile=control.rman
sql <<SQL
alter database mount standby database;
$guard
select name,resetlogs_change#,controlfile_type from v\$database;
select con_id,status,wallet_type,wrl_parameter from v\$encryption_wallet;
declare n number;
begin
 select count(*) into n from v\$encryption_wallet where con_id in (0,1)
 and status in ('OPEN','OPEN_UNKNOWN_MASTER_KEY_STATUS') and wallet_type='AUTOLOGIN'
 and rtrim(wrl_parameter,'/')='$wallet/tde';
 if n=0 then raise_application_error(-20230,'Verify the target TDE auto-login wallet before datafile restore'); end if;
end;
/
SQL
sql > mounted <<SQL
select 'DF|'||file#||'|'||creation_change#||'|'||bytes from v\$datafile;
select 'TF|'||file# from v\$tempfile;
select 'MATCH' from v\$database where resetlogs_change#=$incarnation and controlfile_type='STANDBY';
select 'FILE|'||name from v\$datafile union all select 'FILE|'||member from v\$logfile union all select 'FILE|'||name from v\$tempfile;
SQL
grep -qx MATCH mounted || die "Wrong incarnation or controlfile type"
grep '^DF|' mounted | cut -d'|' -f1-3 | sort > mounted.files
grep '^DF|' source.txt | cut -d'|' -f1-3 | sort > source.files
cmp source.files mounted.files || die "Control file datafile inventory differs from source"
awk -F'|' '$1=="TF"{print $2}' mounted | sort -u > mounted.tempfiles
cmp tempfile-ids.txt mounted.tempfiles || die "Tempfile inventory differs from source"
check_inherited_paths
rman target / nocatalog cmdfile=preview.rman
rman target / nocatalog cmdfile=restore.rman
printf '%s\n' "$run" > "$base/restored"
sql <<SQL > controls.txt
$guard
select name from v\$controlfile order by name;
SQL
sed -i '/^$/d;s/[[:space:]]*$//' controls.txt
mapfile -t controls < controls.txt
[[ ${#controls[@]} == 2 ]] || die "Review actual control file names"
for f in "${controls[@]}"; do
 [[ $f =~ ^\+[A-Za-z0-9_./-]+$ ]] || die "Invalid control file name"
done
sed -e 's/^\*\.cluster_database=FALSE/*.cluster_database=TRUE/' -e '/^\*\.control_files=/d' -e '/^\*\.undo_tablespace=/d' init.ora > rac.ora.review
echo "*.control_files='${controls[0]}','${controls[1]}'" >> rac.ora.review
cat instance.ora >> rac.ora.review
grep '^RACPARAM|' source.txt | sed 's/^/# source /' >> rac.ora.review || true
cat > shared-files.review <<EOF
# DBA only. Stop the temporary instance first. Confirm correct local SID, shared ASM
# directories, no conflicting aliases, and both audit directories before proceeding.
# In SQL*Plus on idle DR2 as SYSDBA after validating the reviewed parameter file
create spfile='$DATA/$NEW_UNIQUE/spfile$NEW_UNIQUE.ora' from pfile='$run/rac.ora.review';
# Use approved password-file provisioning for $DATA/$NEW_UNIQUE/orapw$NEW_UNIQUE
# Retire the temporary local SPFILE safely before starting via Clusterware.
# Then follow clusterware.review. Recheck placement and restart policy.
EOF
sha256sum rac.ora.review > rac.sha
inspect_restored
echo "Review the RAC settings and inspect report before rac CONFIGURE-RAC."
