#!/usr/bin/env bash
# Offline generator smoke test. Uses only fabricated reports in a private directory.
set -Eeuo pipefail
trap 'echo "Fixture test failed on line $LINENO" >&2' ERR
umask 077
cd "$(dirname "$0")"
bash -n prepare-standby.sh
bash -n standby-setup.sh
bash -n test-standby-kit.sh
bash -n standby-manual.sh
bash -n standby-site.example.sh
[[ $(id -u) != 0 ]] || { echo "Use a non-root account"; exit 1; }
testdir=$(mktemp -d "${TMPDIR:-/tmp}/dr2testXXXXXXXX")
echo "Test artifacts: $testdir"
cp prepare-standby.sh standby-setup.sh standby-manual.sh "$testdir/"
cd "$testdir"
mkdir -p fake/bin fake/tde target/bin target/dbs target/lib target/wallet grid/bin home private/incoming
# Redirect ACFS paths in the throwaway fixture copy only.
sed -i "s|/u05|$testdir/u05|g" prepare-standby.sh standby-setup.sh standby-manual.sh
mkdir "$testdir/u05"
echo fake-wallet-sentinel > fake/tde/ewallet.p12
echo fake-autologin-sentinel > fake/tde/cwallet.sso
cat > standby-site.sh <<'CONFIG'
SOURCE_HOST=$(hostname -f)
SOURCE_HOME="$PWD/fake"
SOURCE_UNIQUE=DEMO_DR1
SOURCE_SID=DEMO1
EXPECTED_DBID=AUTO
TARGET_HOST=unused.invalid
TARGET_ADMIN="$PWD/admin"
ACTIVE_NODE=target1
PEER_NODE=target2
ORACLE_HOME="$PWD/target"
ORACLE_SID=TARGET1
PEER_SID=TARGET2
NEW_UNIQUE=DEMO_DR2
PRIMARY_TNS=DEMO_MAIN
PRIMARY_UNIQUE=DEMO
DR2_TNS=DEMO_DR2
PRIMARY_DEST=3
GRID_HOME="$PWD/grid"
ASM_SID=+ASM1
DATA=+DATA
FRA=+RECO
FRA_GB=100
RA_LIB=AUTO
RA_WALLET=AUTO
RA_SERVICE=AUTO
CF_HANDLE=AUTO
SBT_IS_ZDLRA_ONLY=YES
CHANNELS=2
CONFIG
cat > fake/bin/sqlplus <<'SQLMOCK'
#!/usr/bin/env bash
cat >/dev/null
echo "RA|$ORACLE_HOME/lib/libra.so|$ORACLE_HOME/wallet|unused.invalid"
echo "WALLET|1|AUTOLOGIN|OPEN|$ORACLE_HOME/tde/"
cat <<'REPORT'
SBYCF|20260101120000|latest_handle
SBYCF|20251231090000|older_handle
ID|12345|DEMO|DEMO_DR1|PHYSICAL STANDBY|YES|800
RUNNING|DEMO1|node1|1
VERSION|19.25.0.0.0
P|cluster_database|TRUE
P|dg_broker_start|FALSE
P|log_archive_config|DG_CONFIG=(DEMO,DEMO_DR1)
P|db_block_size|8192
RACPARAM|DEMO1|instance_number|1
RACPARAM|DEMO2|instance_number|2
RACPARAM|DEMO1|thread|1
RACPARAM|DEMO2|thread|2
RACPARAM|DEMO1|undo_tablespace|UNDO1
RACPARAM|DEMO2|undo_tablespace|UNDO2
DF|1|800|104857600
TF|1|16777216
TF|4|16777216
BYTES|104857600
ORL|1|3|104857600
ORL|2|3|104857600
DONE
REPORT
SQLMOCK
cat > fake/bin/srvctl <<'SRVMOCK'
#!/usr/bin/env bash
case $1 in
 config) printf '%s\n' 'Database unique name: DEMO_DR1' 'Database role: PHYSICAL_STANDBY' 'Type: RAC' 'Database instances: DEMO1,DEMO2' 'Configured nodes: node1,node2';;
 status) printf '%s\n' 'Instance DEMO1 is running on node node1' 'Instance DEMO2 is not running on node node2';;
 *) exit 1;;
esac
SRVMOCK
chmod 700 fake/bin/*
bash prepare-standby.sh collect
sha256sum -c DR2-*.tar.gz.sha256
mkdir extracted
tar -xzf DR2-*.tar.gz -C extracted
cd extracted/DR2-*
bash -n build-standby.sh
bash build-standby.sh help
if bash build-standby.sh build > refused.log 2>&1; then exit 1; fi
grep -q ISOLATED-ASM refused.log
grep -Fxq 'set newname for tempfile 1 to new;' generated/restore.rman
grep -Fxq 'set newname for tempfile 4 to new;' generated/restore.rman
# Generate twice without a real Oracle installation. No previous edits are overwritten.
bash build-standby.sh generate
bash build-standby.sh generate
kits=(manual-DEMO_DR2.*)
[[ ${#kits[@]} == 2 ]]
for dir in "${kits[@]}"; do
 (
  cd "$dir"
  sha256sum --check --quiet manual.sha256.txt
  for n in {00..17} 90; do steps=("$n"-*.txt); [[ ${#steps[@]} == 1 && -s ${steps[0]} ]]; done
  cmp reference-control.rman.txt ../generated/control.rman
  cmp reference-restore.rman.txt ../generated/restore.rman
  cmp reference-init.ora.txt ../generated/init.ora
  if grep -Ei 'fal_server|recover managed standby database|log_archive_dest_[2-9]=' 0[1-9]-*.txt 1[0-7]-*.txt; then exit 1; fi
  grep -Fq "alter system set fal_server='DEMO_MAIN'" 90-optional-recovery.txt
  grep -Fq 'TARGET1' 15-register-rac.txt
  grep -Fq 'TARGET2' 15-register-rac.txt
  [[ -z $(find . -type f -perm /111 -print -quit) ]]
 )
done
grep -Fq "restore standby controlfile from 'latest_handle'" generated/control.rman
grep -Fq "SBT_LIBRARY=$testdir/target/lib/libra.so" generated/control.rman
grep -Fq "RA_WALLET=location=file:$testdir/target/wallet credential_alias=unused.invalid" generated/control.rman
if grep -rEq 'fake-(wallet|autologin)-sentinel' .; then echo "Secret leaked"; exit 1; fi
# Only local fixture files and disposable command doubles below this point.
export HOME="$testdir/home" FIX="$testdir"
cp "$FIX/fake/tde/"* "$FIX/private/incoming/"
echo dummy > "$FIX/private/incoming/orapw"
touch "$FIX/target/lib/libra.so" "$FIX/target/wallet/cwallet.sso"
cat > "$FIX/target/bin/fake-tool" <<'MOCK'
#!/usr/bin/env bash
set -eu
case "${0##*/}" in
 hostname) echo unused.invalid ;;
 findmnt) if [[ $* == *FSTYPE* ]]; then echo acfs; else echo "$FIX/u05"; fi ;;
 srvctl)
  case "$1" in
   config) if [[ -e $FIX/registered ]]; then
    printf '%s\n' 'Database unique name: DEMO_DR2' 'Database role: PHYSICAL_STANDBY' 'Type: RAC' 'Database instances: TARGET1,TARGET2' 'Configured nodes: target1,target2'
   fi ;;
   add) echo "$*" >> "$FIX/operations"; touch "$FIX/registered" ;;
   start) echo "$*" >> "$FIX/operations" ;;
   status) printf '%s\n' 'Instance TARGET1 is running on node target1' 'Instance TARGET2 is not running on node target2' ;;
   *) exit 5 ;;
  esac ;;
 asmcmd)
  case "$1" in
   lsdg) printf '%s\n' 'State Usable_file_MB Name' 'MOUNTED 999999 DATA/' 'MOUNTED 999999 RECO/' ;;
   ls) echo "SAMPLEFILE" ;;
   pwcopy) echo "$*" >> "$FIX/operations" ;;
   *) exit 5 ;;
  esac ;;
 sqlplus)
  q=$(cat)
  case "$q" in
   *'select 1 from dual;'*) echo ORA-01034; exit 1 ;;
   *'startup nomount'*) touch "$FIX/target/dbs/spfileTARGET1.ora" ;;
   *"select 'MATCH'"*) printf '%s\n' 'DF|1|800|104857600' 'TF|1' 'TF|4' MATCH 'FILE|+DATA/DEMO_DR1/DATAFILE/a.1.1' ;;
   *'select name from v$controlfile order by name;'*) printf '%s\n' '+DATA/DEMO_DR2/CONTROLFILE/c.1.1' '+RECO/DEMO_DR2/CONTROLFILE/c.2.2' ;;
   *"select 'ORL|"*) printf '%s\n' 'ORL|1|3|104857600' 'ORL|2|3|104857600' ;;
   *'select member from v$logfile;'*) echo '+DATA/DEMO_DR2/ONLINELOG/l.1.1' ;;
   *'recover managed standby database disconnect'*) echo apply >> "$FIX/operations" ;;
  esac ;;
 rman) [[ $* == 'target / nocatalog cmdfile='* ]] || exit 5; echo "$*" >> "$FIX/operations" ;;
 *) exit 5 ;;
esac
MOCK
chmod 700 "$FIX/target/bin/fake-tool"
for cmd in hostname findmnt srvctl sqlplus rman; do ln "$FIX/target/bin/fake-tool" "$FIX/target/bin/$cmd"; done
ln "$FIX/target/bin/fake-tool" "$FIX/grid/bin/asmcmd"
# Never invoke a real tool. Confirm this extracted kit has only test paths.
grep -Fxq "ORACLE_HOME=$FIX/target" standby-site.sh
grep -Fxq "GRID_HOME=$FIX/grid" standby-site.sh
grep -Fq "$FIX/u05/wallets/" standby-engine.sh
bash build-standby.sh stage "$FIX/private/incoming"
bash build-standby.sh plan
bash build-standby.sh build ISOLATED-ASM
bash build-standby.sh inspect
bash build-standby.sh rac CONFIGURE-RAC
bash build-standby.sh finish
bash build-standby.sh archives 1 10 12 preview
bash build-standby.sh archives 1 10 12 RESTORE-LOGS
bash build-standby.sh apply TRANSPORT-READY
bash build-standby.sh status
[[ $(grep -c '^add instance' "$FIX/operations") == 2 ]]
[[ $(grep -c '^start instance' "$FIX/operations") == 1 ]]
grep -qx apply "$FIX/operations"
source ./standby-setup.sh
die(){ echo "$*" >&2; exit 1; }
snapshot=$PWD/snapshot
verify_tde "$testdir/fake/tde"
echo mutated >> "$testdir/fake/tde/cwallet.sso"
if ( verify_tde "$testdir/fake/tde" ) 2>/dev/null; then echo "Wallet mismatch missed"; exit 1; fi
grep -Fxq "TARGET2.undo_tablespace='UNDO2'" generated/instance.ora
grep -Fxq "*.db_create_online_log_dest_2='+RECO'" generated/init.ora
grep -Fxq "set dbid 12345;" generated/control.rman
[[ -s generated/handoff.txt && -s generated/datafile-inventory.txt ]]
[[ ! -e generated/primary.sql && ! -e generated/primary-dba-review.txt ]]
if grep -Eiq 'fal_server|service[[:space:]]*=' generated/init.ora; then exit 1; fi
if grep -Eiq 'connect[[:space:]]|from service|@DEMO_MAIN' generated/*.rman; then exit 1; fi
if bash build-standby.sh apply > rejected.log 2>&1; then exit 1; fi
grep -Fq "direct transport must be confirmed" rejected.log
sed -n '/^cat > primary-dba-review.txt <<EOF$/,/^EOF$/p' standby-engine.sh | sed '1d;$d' > review.test
[[ -s review.test ]]
if grep -v '^--' review.test; then exit 1; fi
echo "tamper" >> generated/restore.rman
if bash build-standby.sh help >/dev/null 2>&1; then echo "Checksum failure was missed"; exit 1; fi
echo "PASS: synthetic DR1 and DR2 workflow, recovery gates and tamper checks. No Oracle tests performed."
