#!/usr/bin/env bash
# Single database, portable facade. No installation or external downloads.
set -euo pipefail
umask 077
BASE=$(cd -- "$(dirname -- "$0")" && pwd -P)
usage(){ cat <<'HELP'
DR Automation 3.0 pilot | bash dr.sh COMMAND [options]
  prereqs                 Collect on PROD, DR1 or DEV (auto-detect local host)
  prepare                 On DEV: import metadata, analyze, precheck, ZDLRA list, generate
  generate                On DEV: regenerate review-only commands from imported metadata
  build                   BLOCKED: live build requires validated implementation
  integrate               BLOCKED: broker changes require validated implementation
  validate                On DEV: inspect existing selected standby
  resume                  BLOCKED: safe resume not implemented
  status                  Show step status
  report                  Generate HTML, TXT and TSV summary
  help                    Show help
Options: --help. No database list, wildcards, parallel or bulk execution.
Set exactly one DB_NAME in database.conf. Copy metadata from PROD and DR1 to
DEV inbox/PROD.tsv and inbox/DR1.tsv using approved transfer. See README.
HELP
}
cmd=${1:-help}; shift || :
[[ $# == 0 ]] || { [[ $# == 1 && $1 == --help ]] && { usage; exit 0; }; echo 'Invalid options' >&2; exit 2; }
case $cmd in help|--help) usage; exit 0;; prereqs|prepare|generate|build|integrate|validate|resume|status|report) ;; *) echo 'Unknown command' >&2; exit 2;; esac
for f in environment.conf zdlra.conf database.conf; do [[ -f $BASE/$f && ! -L $BASE/$f && -O $BASE/$f ]] || { echo "Missing/unsafe $f" >&2; exit 1; }; [[ $(stat -c %a "$BASE/$f") =~ ^(400|600)$ ]] || { echo "Protect $f with mode 600" >&2; exit 1; }; done
value(){ awk -v key="$2" 'index($0,key"=")==1 {n++;v=substr($0,length(key)+2)} END {if(n!=1)exit 1;print v}' "$BASE/$1"; }
db=$(value database.conf DB_NAME); [[ $db =~ ^[A-Za-z][A-Za-z0-9_]{0,7}$ && ${db^^} != ALL ]] || exit 2
pu=$(value database.conf SOURCE_UNIQUE); ou=$(value database.conf DR1_UNIQUE); tu=$(value database.conf TARGET_UNIQUE)
[[ ${pu^^} != "${ou^^}" && ${pu^^} != "${tu^^}" && ${ou^^} != "${tu^^}" ]] || { echo 'Database unique names must be distinct' >&2; exit 2; }
prod=$(value environment.conf SOURCE_HOST); old=$(value database.conf DR1_HOST); dev=$(value environment.conf TARGET_HOST)
[[ $prod != "$old" && $prod != "$dev" && $old != "$dev" ]] || { echo 'Site hosts must be distinct' >&2; exit 2; }
# One lock across all subcommands in this package copy.
exec 8>"$BASE/.v3.lock"; flock -n 8 || { echo 'Another invocation is active' >&2; exit 1; }
mkdir -p "$BASE/config/databases" "$BASE/inbox" "$BASE/outbox"
for spec in "environment.conf:config/environment.conf" "zdlra.conf:config/zdlra.conf" "database.conf:config/databases/$db.conf"; do cp -- "$BASE/${spec%%:*}" "$BASE/${spec#*:}"; chmod 600 "$BASE/${spec#*:}"; done
run(){ bash "$BASE/engine.sh" "$@" --db "$db"; }
host=$(hostname -f)
case $cmd in
 prereqs)
  case $host in "$prod") site=SOURCE; label=PROD;; "$old") site=DR1; label=DR1;; "$dev") site=TARGET; label=DEV;; *) echo 'Host not approved' >&2; exit 1;; esac
  run prereqs --site "$site"
  stamp=$(date -u +%Y%m%dT%H%M%S)_$$
  run export --site "$site" --file "$BASE/outbox/${label}_${stamp}.tsv"
  ;;
 prepare)
  [[ $host == "$dev" ]] || { echo 'Prepare only on DEV/DR2' >&2; exit 1; }
  unique=$(value database.conf TARGET_UNIQUE); [[ $unique =~ ^[A-Za-z][A-Za-z0-9_]{0,29}$ ]] || exit 2
  for spec in SOURCE:PROD DR1:DR1; do
    site=${spec%%:*}; label=${spec#*:}; f="$BASE/inbox/$label.tsv"; dest="$BASE/workspace/$unique/metadata/$site.tsv"
    [[ -f $f && ! -L $f ]] || { echo "Missing $f" >&2; exit 1; }
    if [[ -f $dest ]]; then cmp -s "$f" "$dest" || { echo 'Metadata differs; archive workspace before reimport' >&2; exit 1; }; else run import --site "$site" --file "$f"; fi
  done
  # Verify original DR belongs to the same database before any plan is generated.
  id=$(value database.conf DBID); oldunique=$(value database.conf DR1_UNIQUE)
  awk -F'|' -v id="$id" -v u="${oldunique^^}" '$1=="DBID"{a++;x=$2} $1=="UNIQUE"{b++;y=$2} $1=="ROLE"{c++;z=$2} END{exit !(a==1&&b==1&&c==1&&x==id&&y==u&&z=="PHYSICAL STANDBY")}' "$BASE/inbox/DR1.tsv" || { echo 'DR1 metadata identity mismatch' >&2; exit 1; }
  run prereqs --site TARGET; run analyze; run precheck; run zdlra; run generate; run report
  ;;
 generate) [[ $host == "$dev" ]] || { echo "Generate only on DEV/DR2" >&2; exit 1; }; run generate; run report;;
 validate) [[ $host == "$dev" ]] || exit 1; run validate; run report;;
 status|report) run "$cmd";;
 build|integrate|resume) echo 'BLOCKED: live execution not validated or implemented in this pilot release.' >&2; exit 3;;
esac
