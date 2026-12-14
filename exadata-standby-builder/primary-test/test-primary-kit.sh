#!/usr/bin/env bash
set -Eeuo pipefail
trap 'echo "Synthetic test failed on line $LINENO" >&2' ERR
umask 077
cd "$(dirname "$0")"
for name in *.sh; do bash -n "$name"; done
[[ $(id -u) != 0 ]] || exit 1
testdir=$(mktemp -d "${TMPDIR:-/tmp}/drtestXXXXXXXX")
echo "Fixture directory $testdir"
cp discover-primary.sh prepare-test.sh standby-setup.sh standby-manual.sh test-site.example.sh "$testdir/"
cd "$testdir"
mkdir -p target/bin target/lib target/dbs target/wallet grid/bin home private/incoming u05
export HOME="$testdir/home" FIX="$testdir"
sed -i "s|/u05|$testdir/u05|g" prepare-test.sh standby-setup.sh standby-manual.sh
for file in orapw ewallet.p12 cwallet.sso; do echo synthetic-secret > "private/incoming/$file"; done
touch target/lib/libra.so target/wallet/cwallet.sso
sed -e "s|^TARGET_HOST=.*|TARGET_HOST=unused.invalid|" -e "s|^ORACLE_HOME=.*|ORACLE_HOME=$testdir/target|" \
 -e "s|^GRID_HOME=.*|GRID_HOME=$testdir/grid|" -e "s|^DISCOVERY_TNS_ADMIN=.*|DISCOVERY_TNS_ADMIN=$testdir/target|" \
 -e "s|^TARGET_ADMIN=.*|TARGET_ADMIN=$testdir/admin|" -e 's/^AUTH_MODE=.*/AUTH_MODE=SEPS/' \
 -e "s|^RA_LIB=.*|RA_LIB=$testdir/target/lib/libra.so|" -e "s|^RA_WALLET=.*|RA_WALLET=$testdir/target/wallet|" \
 -e 's/^EXPECTED_DBID=.*/EXPECTED_DBID=12345/' -e 's/^READ_USER=.*/READ_USER=FIXTURE_RO/' \
 -e 's/^CF_HANDLE=.*/CF_HANDLE=sample_handle/' -e 's/^DATA=.*/DATA=+DATA/' -e 's/^FRA=.*/FRA=+RECO/' \
 -e 's/^ACTIVE_NODE=.*/ACTIVE_NODE=target1/' -e 's/^PEER_NODE=.*/PEER_NODE=target2/' test-site.example.sh > test-site.sh
cat > "$FIX/target/bin/fake-tool" <<'MOCK'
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
  case "$1" in
   lsdg) printf '%s\n' 'State Usable_file_MB Name' 'MOUNTED 999999 DATA/' 'MOUNTED 999999 RECO/' ;;
   ls) echo "SAMPLEFILE" ;;
   pwcopy) echo "$*" >> "$FIX/operations" ;;
   *) exit 5 ;;
  esac ;;
 sqlplus)
  q=$(cat)
  if [[ $* == *"@TST_DISCOVERY"* ]]; then
   [[ $* == "-R 3 -L -s /@TST_DISCOVERY" ]]
   echo connected >> "$FIX/sessions"
   grep -Fxq "set transaction read only;" <<< "$q"
   grep -Fxq "exit success rollback" <<< "$q"
   if grep -Eiq '(^|[ ;])(alter|insert|update|delete|create|drop|grant|commit|execute|merge|begin)([ ;]|$)|encryption_wallet' <<< "$q"; then exit 7; fi
   cat <<'DATA'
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
   exit 0
  fi
  [[ $* != *"@"* ]]
  case "$q" in
   *'select 1 from dual;'*) echo ORA-01034; exit 1 ;;
   *'startup nomount'*) touch "$FIX/target/dbs/spfileTSTDR1.ora" ;;
   *"select 'MATCH'"*) printf '%s\n' 'DF|1|800|104857600' 'TF|1' 'TF|4' MATCH 'FILE|+DATA/TST_PROD/DATAFILE/a.1.1' ;;
   *'select name from v$controlfile order by name;'*) printf '%s\n' '+DATA/TST_DR/CONTROLFILE/c.1.1' '+RECO/TST_DR/CONTROLFILE/c.2.2' ;;
   *"select 'ORL|"*) printf '%s\n' 'ORL|1|3|104857600' 'ORL|2|3|104857600' ;;
   *'select member from v$logfile;'*) echo '+DATA/TST_DR/ONLINELOG/l.1.1' ;;

  esac ;;
 rman) [[ $* == 'target / nocatalog cmdfile='* ]] || exit 5; echo "$*" >> "$FIX/operations" ;;
 *) exit 5 ;;
esac
MOCK
chmod 700 "$FIX/target/bin/fake-tool"
for cmd in hostname findmnt srvctl sqlplus rman; do ln "$FIX/target/bin/fake-tool" "$FIX/target/bin/$cmd"; done
ln "$FIX/target/bin/fake-tool" "$FIX/grid/bin/asmcmd"
bash discover-primary.sh preview
[[ ! -e $FIX/sessions ]]
bash discover-primary.sh collect
bash prepare-test.sh package observed.* "$FIX/private/incoming"
sha256sum -c DR2-*.tar.gz.sha256
cd DR2-TST_DR.????????
[[ -d snapshot ]]
if grep -rEq 'synthetic-secret|TST_DISCOVERY|FIXTURE_RO' .; then exit 1; fi
bash build-standby.sh generate
[[ ! -e primary.sql ]]
if bash build-standby.sh apply TRANSPORT-READY; then exit 1; fi
grep -Fq "$FIX/u05/wallets/" standby-engine.sh
grep -Fxq "ORACLE_HOME=$FIX/target" standby-site.sh
bash build-standby.sh stage "$FIX/private/incoming"
bash build-standby.sh plan
bash build-standby.sh build ISOLATED-ASM
bash build-standby.sh inspect
bash build-standby.sh rac CONFIGURE-RAC
bash build-standby.sh finish
bash build-standby.sh status
[[ $(wc -l < "$FIX/sessions") == 1 && $(grep -c '^start instance' "$FIX/operations") == 1 ]]
echo "PASS: synthetic discovery, local restore and RAC sequence. No real connections."
