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
testdir=$(mktemp -d /tmp/dr2test.XXXXXXXX)
echo "Test artifacts: $testdir"
cp prepare-standby.sh standby-setup.sh standby-manual.sh "$testdir/"
cd "$testdir"
mkdir -p fake/bin fake/tde
echo fake-wallet-sentinel > fake/tde/ewallet.p12
echo fake-autologin-sentinel > fake/tde/cwallet.sso
cat > standby-site.sh <<'CONFIG'
SOURCE_HOST=$(hostname -f)
SOURCE_HOME="$PWD/fake"
SOURCE_UNIQUE=DEMO_DR1
SOURCE_SID=DEMO1
EXPECTED_DBID=AUTO
TARGET_HOST=unused.invalid
TARGET_ADMIN=/tmp/demo
ACTIVE_NODE=target1
PEER_NODE=target2
ORACLE_HOME=/tmp/unconfigured
ORACLE_SID=TARGET1
PEER_SID=TARGET2
NEW_UNIQUE=DEMO_DR2
PRIMARY_TNS=DEMO_MAIN
PRIMARY_UNIQUE=DEMO
DR2_TNS=DEMO_DR2
PRIMARY_DEST=3
GRID_HOME=/tmp/unconfigured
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
mkdir extracted
tar -xzf DR2-*.tar.gz -C extracted
cd extracted/DR2-*
bash -n build-standby.sh
bash build-standby.sh help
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
grep -Fq 'SBT_LIBRARY=/tmp/unconfigured/lib/libra.so' generated/control.rman
grep -Fq 'RA_WALLET=location=file:/tmp/unconfigured/wallet credential_alias=unused.invalid' generated/control.rman
if grep -rEq 'fake-(wallet|autologin)-sentinel' .; then echo "Secret leaked"; exit 1; fi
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
echo "PASS: fixture kit generation, extraction, parameter mapping and checksum rejection"
