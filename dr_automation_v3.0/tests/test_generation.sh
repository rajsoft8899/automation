#!/usr/bin/env bash
set -euo pipefail
base=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
cp "$base/"{engine.sh,generate.sh} "$t/"
mkdir -p "$t/config/databases" "$t/workspace/TESTDB_DR2/metadata"
cp "$base/environment.conf" "$base/zdlra.conf" "$t/config/"
cp "$base/database.conf" "$t/config/databases/TESTDB.conf"
chmod 600 "$t/config/"*.conf "$t/config/databases/TESTDB.conf"
w="$t/workspace/TESTDB_DR2"
cat > "$w/metadata/SOURCE.tsv" <<'EOF'
DBID|1234567890
DB_NAME|TESTDB
UNIQUE|TESTDB_PRD
ROLE|PRIMARY
CDB|YES
VERSION|19.28.0.0.0
DATA_BYTES|1073741824
COMPATIBLE|19.0.0
BLOCK_SIZE|8192
THREAD|1|3|1073741824
THREAD|2|4|2147483648
UNDO|1|UNDOTBS1
UNDO|2|UNDOTBS2
EOF
cat > "$w/metadata/DR1.tsv" <<'EOF'
DBID|1234567890
UNIQUE|TESTDB_DR1
ROLE|PHYSICAL STANDBY
EOF
for f in "$base/"*.sh; do bash -n "$f"; done
bash "$t/engine.sh" generate --db TESTDB
out=$(find "$w/steps/generate" -type d -name commands)
[[ -s $out/duplicate.rman && -s $out/rac_parameters.sql && -s $out/create_spfile.sql && -s $out/auxiliary_start.sql ]]
grep -q "DBID 1234567890 FOR STANDBY DORECOVER" "$out/duplicate.rman"
grep -q "db_create_online_log_dest_2='+RECO'" "$out/init.ora"
grep -q "wallet_root='/shared/oracle/wallets/TESTDB_DR2'" "$out/init.ora"
grep -q 'THREAD 1' "$out/srl.sql"; grep -q 'THREAD 2' "$out/srl.sql"
grep -q 'greatest(0,5-n)' "$out/srl.sql"
grep -q "undo_tablespace='UNDOTBS2'" "$out/rac_parameters.sql"
grep -q 'TESTDB_DR1' "$out/broker_before.dgm"
! grep -q NOFILENAMECHECK "$out/duplicate.rman"
(cd "$out"; sha256sum -c ../validation.log)
cp "$w/metadata/DR1.tsv" "$t/original"
sed -i 's/1234567890/1234567891/' "$w/metadata/DR1.tsv"
if bash "$t/engine.sh" generate --db TESTDB; then exit 1; fi
cp "$t/original" "$w/metadata/DR1.tsv"
sed -i '/^UNDO|2|/d' "$w/metadata/SOURCE.tsv"
if bash "$t/engine.sh" generate --db TESTDB; then exit 1; fi
echo 'PASS: syntax, command generation, per-thread SRL count, checksum, mismatched DR1 rejection, missing undo rejection. No Oracle execution.'
