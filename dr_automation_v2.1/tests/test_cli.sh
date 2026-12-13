#!/usr/bin/env bash
set -euo pipefail
base=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
cp -a "$base/dr.sh" "$base/config" "$t/"
cd "$t"
for f in config/*.example config/databases/*.example; do cp "$f" "${f%.example}"; chmod 600 "${f%.example}"; done
bash -n dr.sh
bash dr.sh help | grep -q 'BLOCKED'
bash dr.sh steps --db TESTDB | grep -q duplicate
reject(){ if bash dr.sh "$@" > reject.log 2>&1; then echo "Unexpected success: $*"; exit 1; fi; }
reject generate --all
reject generate --db ALL
reject generate --db 'TEST*'
reject generate --db TESTDB --db OTHER
reject generate --db TESTDB,OTHER
reject generate
reject prereqs --db TESTDB --site BAD
reject analyze --db TESTDB
cat > source.tsv <<'META'
DBID|1234567890
UNIQUE|TESTDB_DEV
ROLE|PRIMARY
CDB|YES
VERSION|19.28.0.0.0
DATA_BYTES|1073741824
COMPATIBLE|19.0.0
BLOCK_SIZE|8192
THREAD|1|3|1073741824
THREAD|2|3|1073741824
META
bash dr.sh import --db TESTDB --site SOURCE --file source.tsv
bash dr.sh analyze --db TESTDB
bash dr.sh generate --db TESTDB
p=workspace/TESTDB_DR/generated
for x in db_create_online_log_dest_1 db_create_online_log_dest_2 wallet_root tde_configuration; do grep -q "$x" "$p/init.ora"; done
grep -q 'DBID 1234567890 FOR STANDBY DORECOVER' "$p/duplicate.rman"
[[ $(grep -c 'ALLOCATE AUXILIARY CHANNEL' "$p/duplicate.rman") == 4 ]]
! grep -q NOFILENAMECHECK "$p/duplicate.rman"
reject build --db TESTDB --approve-build
reject resume --db TESTDB --approve-build
reject integrate --db TESTDB --approve-broker
bash dr.sh status --db TESTDB
bash dr.sh report --db TESTDB
[[ -s workspace/TESTDB_DR/reports/summary.html ]]
bash dr.sh export --db TESTDB --site SOURCE --file copy.tsv
cmp source.tsv copy.tsv
reject import --db TESTDB --site SOURCE --file source.tsv
echo 'PASS: syntax, help, single-database rejection, metadata round trip, generation, blocked write modes, reporting.'
