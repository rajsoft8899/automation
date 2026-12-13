# DR Automation 2.1.0 — offline pilot planning release

**Release scope:** This is an executable collection, planning and reporting toolkit, not a complete standby deployment engine. It improves the V2 scaffold but does not yet execute RMAN DUPLICATE, copy wallets/password files, register RAC resources, change broker configuration or resume interrupted database writes. Generated PFILE and RMAN/broker commands are review material only. Do not execute them directly on a live database without a separately approved procedure. All database connections made by the toolkit are read-only metadata queries; catalog listing uses RMAN. Normal Oracle/OS audit and diagnostic effects remain possible.

## 1. Deployment: copy, configure, execute

Extract the archive on an approved workstation, then copy the extracted directory to each required Exadata database server using the customer's approved transfer process. Alternatively, copy the archive and extract using the already available OS `tar` utility. No install script, Internet, Git, Python, external dependencies, package installation or system-wide configuration changes are required. Run using the existing Oracle software owner's OS account. Do not use root. No executable permission change is needed when invoking `bash dr.sh`.

```
cd /approved/path/dr_automation_v2.1
bash dr.sh help
```

The optional integrity manifest can be checked using `sha256sum -c SHA256SUMS` from the package directory. Do this before editing configurations. The package requires Bash 4+, core Linux utilities (including flock, stat, sha256sum), Oracle 19c SQL*Plus/RMAN/SRVCTL/TNSPING, and existing intra-target-cluster SSH for the precheck. No network download is attempted. Existing local Oracle OS authentication, catalog external authentication, trusted SSH host keys and Oracle Net configuration must already be approved and functional. Review local `glogin.sql` / SQL*Plus startup profiles, Oracle client configuration, executable provenance and the package before running.

## 2. Configuration

Copy the templates locally and restrict access. This affects only the toolkit's own files, not system configuration.

```
cp config/environment.conf.example config/environment.conf
cp config/zdlra.conf.example config/zdlra.conf
cp config/databases/TESTDB.conf.example config/databases/TESTDB.conf
chmod 600 config/environment.conf config/zdlra.conf config/databases/TESTDB.conf
```

Edit all example values. Files use literal `KEY=value` syntax, one per line. Do not use shell expressions, quotes around values, spaces around `=`, or inline comments. Never insert passwords, tokens or wallet contents. The examples contain fictional values and are not ready for use. The selected database name must match its configuration filename and DB_NAME, including case. Configuration files must be owned by the invoking user and mode 400 or 600. Use one copy per operator on an approved private directory; local flock is not a distributed lock. Do not execute the same deployment from multiple hosts/copies simultaneously. The workspace must not be exposed to untrusted OS users. The tool trusts DBA-approved configuration and imported metadata.

| File | Fields |
| --- | --- |
| environment.conf | SOURCE_HOST, TARGET_HOST (exact `hostname -f`), SOURCE_HOME, TARGET_HOME, GRID_HOME, NODE1, NODE2, WALLET_BASE, DATA_DG, RECO_DG |
| zdlra.conf | CATALOG_ALIAS (existing external authentication alias), SBT_LIBRARY (approved absolute library path), SBT_ENV (non-secret media-manager settings), CHANNELS |
| databases/TESTDB.conf | DB_NAME, DBID, SOURCE_UNIQUE, SOURCE_SID, TARGET_UNIQUE, TARGET_SID, TARGET_SID2, PRIMARY_ALIAS, TARGET_ALIAS, FRA_GIB, SGA_GIB, PGA_GIB; optional DR1_HOST, DR1_HOME, DR1_SID, DR1_UNIQUE |

Source and target may be DEV and DR1 in the pilot. For the later production project, source is PRIMARY, optional existing DR is DR1, and target is DR2. Optional DR1 is an already existing standby for the selected source DB, not the pilot deployment target. Source and target host and database unique names must differ. Specify real RAC node SSH names and database instance names. The tool does not discover a remote Oracle SID or home automatically in this release. DBID must be verified from trusted source inventory. Configured SBT settings are not universally interchangeable across ZDLRA installations/RUs. TNS aliases are constrained to simple identifier names. No authentication information is generated or installed.

The common shared TDE filesystem is set by `WALLET_BASE`. The generated target wallet root is `<WALLET_BASE>/<TARGET_UNIQUE>` and the expected united-mode wallet directory is `<WALLET_ROOT>/tde`. Legacy source `sqlnet.ora` discovery, auto-transfer, portable wallet validation, historical encryption-key validation, local auto-login regeneration and isolated PDB wallets are not implemented. Provisioning must follow the customer's authorized keystore management process; do not put key files into report exports or Git. This release only checks expected file presence. It does not prove access to required encryption keys. `DATA_DG` and `RECO_DG` must be different; generated OMF parameters specify both online log destinations. Actual multiplexing must be checked post-restore.

## 3. Full command line reference

```
bash dr.sh MODE --db NAME [--site SITE] [--file PATH] [--step NAME] [--approve-build] [--approve-broker]
```

`bash dr.sh help` or `bash dr.sh --help` displays the CLI help without configuration. `--help` after a mode also displays help. All other modes require exactly one explicit database name (1–8 characters, letters/digits/underscore, beginning with a letter). `ALL`, wildcards, comma-separated names, repeated `--db`, unknown options and missing database selection are rejected. There is no bulk or parallel mode. The command parser accepts the documented common flags; irrelevant flags do not grant additional capabilities. Paths containing spaces must be shell-quoted, although Oracle configuration paths are intentionally restricted to simple absolute paths.

| Command | Options | Behavior / status |
| --- | --- | --- |
| `help` | none | Display help |
| `steps` | `--db` | Print stage names; no configuration needed |
| `prereqs` | `--db --site SOURCE` | Connect to selected local source SID after host/DBID/role check; collect source metadata and validation evidence |
| `prereqs` | `--db --site DR1` | Check existing standby identity and collect selected read-only metadata; optional DR1 configuration required |
| `prereqs` | `--db --site TARGET` | Collect target CRS inventory and scan/filesystem information; does not connect to unrelated DBs |
| `export` | `--db --site SITE --file PATH` | Export site metadata TSV to a new file and print SHA256; not a full report bundle |
| `import` | `--db --site SITE --file PATH` | Import small metadata TSV; no existing file overwrite; SOURCE identity/version checked |
| `analyze` | `--db` | Review imported source identity/version and copy evidence into step log |
| `generate` | `--db` | Generate draft PFILE, RMAN duplication script, broker review file, RAC review notes |
| `precheck` | `--db` | Basic target Oracle utilities, CRS naming, selected running SIDs on both nodes, local init/SPFILE collision, shared filesystem visibility, catalog/primary alias checks; not full readiness |
| `zdlra` | `--db` | RMAN catalog-only DBID/incarnation and backup summary; does not prove backup recoverability |
| `verify-step` | `--db --step tde` | Check approved wallet files present at expected target directory (not key or portability validation) |
| `verify-step` | `--db --step password` | Check expected local password file presence (not authentication validation) |
| `verify-step` | `--db --step network` | TNSPING target alias (not proof of database login) |
| `build` | `--db --approve-build` | **BLOCKED**; no live build implementation |
| `integrate` | `--db --approve-broker` | **BLOCKED**; no broker write implementation |
| `resume` | `--db --approve-build` | **BLOCKED**; no validated resume of writes |
| `validate` | `--db` | Read-only check of an independently built target standby identity, actual control/redo locations, SRLs, lag and archive gaps |
| `status` | `--db` | Show all logged step attempts and state |
| `logs` | `--db --step NAME` | Display most recent execution.log for named step (if present) |
| `report` | `--db` | Generate summary TXT/TSV/HTML of logged attempts |

`SITE` is exactly SOURCE, DR1 or TARGET. There are no `deploy`, `batch`, `--all`, `run-step`, `--parallel` or automatic source-to-target report copy modes in this release. `--approve-build` and `--approve-broker` do not override blocked execution. `steps` lists conceptual workflow stages, including not-yet-implemented stages; it is not a readiness claim.

## 4. DEV → DR1 pilot: exact order

On the DEV source host, as its database software owner:

```
bash dr.sh prereqs --site SOURCE --db TESTDB
bash dr.sh export --site SOURCE --db TESTDB --file TESTDB_SOURCE.tsv
```

Transfer the TSV using the approved offline file transfer process and compare SHA256 on both hosts. It contains internal database metadata, not wallet/password files. Copy any human-readable prerequisite logs separately as required; `export` only exports the metadata TSV. On DR1 deployment target, using its own configured package copy:

```
bash dr.sh import --site SOURCE --db TESTDB --file /approved/path/TESTDB_SOURCE.tsv
bash dr.sh prereqs --site TARGET --db TESTDB
bash dr.sh analyze --db TESTDB
bash dr.sh precheck --db TESTDB
bash dr.sh zdlra --db TESTDB
bash dr.sh generate --db TESTDB
bash dr.sh status --db TESTDB
bash dr.sh logs --db TESTDB --step generate
bash dr.sh report --db TESTDB
```

If an optional existing DR standby is involved in the production deployment, collect it on its own configured DR1 host and export/import its metadata independently:

```
bash dr.sh prereqs --site DR1 --db TESTDB
bash dr.sh export --site DR1 --db TESTDB --file TESTDB_DR1.tsv
# On target, after approved transfer:
bash dr.sh import --site DR1 --db TESTDB --file /approved/path/TESTDB_DR1.tsv
```

The imported DR1 metadata is retained for review; it is not yet reconciled into an automatic build gate. If authorized preparation has already been carried out, run `verify-step` for the three individual checks. Do not interpret a REVIEW result as a successful prerequisite validation. `validate` is intended for an already independently built physical standby. It does not build one.

## 5. Output and troubleshooting

```
workspace/TESTDB_DR/
  metadata/SOURCE.tsv
  metadata/DR1.tsv                    # optional
  metadata/TARGET.tsv
  generated/init.ora
  generated/duplicate.rman
  generated/broker_review.dgm
  generated/rac_review.txt
  steps/<step>/<UTC timestamp>_<PID>/
    status
    report.txt
    execution.log                    # when available
    validation.log                   # when available
    commands.txt / commands.rman     # where applicable
  reports/summary.tsv
  reports/summary.txt
  reports/summary.html
```

Each recorded step creates a new attempt directory, preserving prior attempts. `PASS` is a completed limited collection check, `REVIEW` requires DBA interpretation, `FAILED` means the step failed, and `BLOCKED` means a deliberately unavailable write operation. `RUNNING` may remain after interruption. Export/import/status/logs are utility commands and do not yet produce independent step records. Report output is local only; no cross-host aggregation is automatic. Individual step reports are text; consolidated HTML is a basic offline status report, not a readiness dashboard. CLI errors before an attempt begins are written to stderr. Archive or move an existing workspace under your approved local retention process before importing revised metadata. Generated files are replaced on regeneration; prior command evidence is partial. No automated cleanup or rollback is attempted.

## 6. Live deployment gates still outstanding

- Actual source and target RU/OS/Oracle Home compatibility, cross-node binary verification and full source instance/undo parameter mapping.
- ASM usable capacity and namespace collision validation, and verified shared underlying TDE filesystem/ownership across both nodes.
- Recovery Appliance-specific SBT authentication, complete catalog DBID/incarnation matching, recoverable SCN and backup/archived-redo feasibility.
- Approved TDE and password file provisioning, historical key checks, portability and isolated keystore handling.
- Auxiliary NOMOUNT, RMAN DUPLICATE, RAC shared SPFILE, SRL creation, SRVCTL registration and startup.
- Existing broker topology and protection mode baseline, RedoRoutes/transport checks, approved add-member operation and post-change health comparison.
- Revalidated checkpoints, distributed locking, recovery of interrupted writes and live end-to-end tests.

The generated OMF parameters are based on Oracle's documented `DB_CREATE_ONLINE_LOG_DEST_n` behavior. They request multiplexed control and online redo locations, not guaranteed physical file placement. Standby redo group creation and count/size reconciliation remain unimplemented. The `validate` mode lists controlfile counts by diskgroup and redo groups missing a required member; review all results and actual file paths. It does not enforce a complete deployment acceptance gate. The RMAN draft does not include `NOFILENAMECHECK`, source connection, backup deletion, or catalog registration commands. It is not safe to execute without confirming all target storage and source naming mappings. The broker draft is for extending an existing configuration only; it does not support creating a new DEV broker configuration.

## 7. Local verification

`bash tests/test_cli.sh` runs in a temporary directory with fabricated metadata. It tests Bash syntax, CLI help, single-DB selection rejection, import/export, command generation and report creation, and rejects blocked write modes. No Oracle binaries or databases are involved. `tests/test_results.txt` records the included test run. Live Oracle/Exadata, SSH, SQL queries, RMAN catalog connectivity and generated command semantics are not validated by this test.

## 8. Oracle references (for review outside the customer network)

- Oracle Database 19c RMAN DUPLICATE: https://docs.oracle.com/en/database/oracle/oracle-database/19/rcmrf/DUPLICATE.html
- Oracle Database 19c RMAN standby creation: https://docs.oracle.com/en/database/oracle/oracle-database/19/sbydb/creating-data-guard-standby-database-using-RMAN.html
- Oracle Database 19c advanced duplication and OMF: https://docs.oracle.com/en/database/oracle/oracle-database/19/bradv/rman-duplicating-databases-advanced.html
- Oracle Database 19c SRVCTL reference: https://docs.oracle.com/en/database/oracle/oracle-database/19/racad/server-control-utility-reference.html

No URL is accessed at runtime.
