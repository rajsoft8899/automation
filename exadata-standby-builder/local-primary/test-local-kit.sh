#!/usr/bin/env bash
set -Eeuo pipefail
trap 'echo "Synthetic test failed on line $LINENO" >&2' ERR
umask 077
cd "$(dirname "$0")"
for name in *.sh; do bash -n "$name"; done
[[ $(id -u) != 0 ]] || exit 1
testdir=$(mktemp -d "${TMPDIR:-/tmp}/drtestXXXXXXXX")
echo "Fixture directory $testdir"
cp collect-primary.sh generate-dr.sh standby-setup.sh standby-manual.sh "$testdir/"
cd "$testdir"
mkdir -p target/bin target/lib target/dbs target/wallet grid/bin home transfer u05
export HOME="$testdir/home" FIX="$testdir" ORACLE_HOME="$testdir/target" GRID_HOME="$testdir/grid" ORACLE_BASE="$testdir/admin" ORACLE_SID=TST1 PATH="$testdir/target/bin:/usr/bin:/bin"
touch target/bin/oracle target/lib/libra.so target/wallet/cwallet.sso
echo synthetic-password-file > mock.pass
echo synthetic-spfile > mock.sp
cat > target/bin/fake-tool <<'MOCK'
#!/usr/bin/env bash
set -eu
case "${0##*/}" in
 hostname) echo unused.invalid ;;
 findmnt) if [[ $* == *FSTYPE* ]]; then echo acfs; else echo "$FIX/u05"; fi ;;
 srvctl)
  case "$1" in
   config) if [[ -e $FIX/registered ]]; then
    printf '%s\n' 'Database unique name: TST_DR' 'Database role: PHYSICAL_STANDBY' 'Type: RAC' 'Database instances: TSTDR1,TSTDR2' 'Configured nodes: target1,target2'
   fi ;;
   add) echo "$*" >> "$FIX/operations"; touch "$FIX/registered" ;;
   start) echo "$*" >> "$FIX/operations" ;;
   status) printf '%s\n' 'Instance TSTDR1 is running on node target1' 'Instance TSTDR2 is not running on node target2' ;;
   *) exit 5 ;;
  esac ;;
 asmcmd)
  shift 2
  case "$1" in
   lsdg) printf '%s\n' 'State Usable_file_MB Name' 'MOUNTED 999999 DATA/' 'MOUNTED 999999 RECO/' ;;
   ls) echo "SAMPLEFILE" ;;
   pwcopy) echo "$*" >> "$FIX/operations" ;;
   *) exit 5 ;;
  esac ;;
 sqlplus)
  q=$(cat)
  [[ $ORACLE_SID == TST1 && $* == "-R 3 -L -s / as sysdba" ]]
  grep -Fxq 'exit success rollback' <<< "$q"
  if grep -Eiq '(^|[ ;])(alter|insert|update|delete|create|drop|grant|commit|execute|merge|begin)([ ;]|$)|encryption_wallet' <<< "$q"; then exit 7; fi
  echo "SPPATH|$FIX/mock.sp"
  echo "PWPATH|$FIX/mock.pass"
  cat <<'DATA'
LOCAL|TST1|prodnode1.example.invalid
P|db_recovery_file_dest_size|107374182400
CF|20250101000000|sample_handle
RA|/lib/libra.so|/wallet|fake
ID|12345|TST|TST_PROD|PRIMARY|YES|800
RUNNING|TST1|prodnode1.example.invalid|1
RUNNING|TST2|prodnode2.example.invalid|2
VERSION|19.25.0.0.0
P|cluster_database|TRUE
P|dg_broker_start|FALSE
P|log_archive_config|
P|db_block_size|8192
RACPARAM|TST1|instance_number|1
RACPARAM|TST2|instance_number|2
RACPARAM|TST1|thread|1
RACPARAM|TST2|thread|2
RACPARAM|TST1|undo_tablespace|UNDO1
RACPARAM|TST2|undo_tablespace|UNDO2
DF|1|800|104857600
TF|1|16777216
TF|4|16777216
BYTES|104857600
ORL|1|3|104857600
ORL|2|3|104857600
ENDID|12345|TST_PROD|PRIMARY
DONE
DATA
 ;;
 olsnodes) if [[ ${1:-} == -l ]]; then echo target1; else printf '%s\n' target1 target2; fi ;;
 *) exit 7 ;;
esac
MOCK
chmod 700 target/bin/fake-tool
for tool in sqlplus srvctl hostname findmnt; do ln -s fake-tool target/bin/"$tool"; done
for tool in olsnodes asmcmd; do ln -s "$FIX/target/bin/fake-tool" grid/bin/"$tool"; done
bash collect-primary.sh --preview > preview
bash collect-primary.sh "$FIX/transfer" TST_PROD
dirs=("$FIX"/transfer/standby-*)
input=${dirs[0]}
cmp mock.sp "$input/source.spfile"
cmp mock.pass "$input/orapw"
opts=(--data +DATA --reco +RECO --tde-base "$FIX/u05/wallets" --asm-sid +ASM1 --ra-lib "$FIX/target/lib/libra.so" --ra-wallet "$FIX/target/wallet")
bash generate-dr.sh "$input" "${opts[@]}"
cd DR2-TST_DR.????????
sha256sum -c manifest.sha256
bash -n standby-engine.sh
test -d manual-TST_DR.????????
if grep -rEq 'synthetic-password-file|synthetic-spfile' .; then exit 1; fi
echo tampered >> "$input/orapw"
if bash ../generate-dr.sh "$input" "${opts[@]}"; then exit 1; fi
echo "Synthetic export, generation and corruption checks passed"
