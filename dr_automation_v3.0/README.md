# DR Automation 3.0 — three-site pilot planning release

**Not production-ready:** live build, integration and resume are blocked. This release simplifies the operator interface around the real PROD → existing DR1 + new DR2 (DEV) scenario. It does not perform standby restoration, wallet copying, RAC registration or broker changes. Do not execute generated drafts on a live system without independent DBA review. No live Exadata tests were possible.

## Copy and execute

Copy the extracted directory to a private approved path on each site. No installation, Git, internet, Python or package downloads are required. Use the database software owner, not root. Existing Bash 4+, coreutils, flock, SSH and Oracle utilities are required. Existing authorized ZDLRA external authentication and internal network connectivity are prerequisites. Review SQL*Plus startup profiles; normal audit records may be written. Only the selected database is queried, although target cluster inventory lists registered resource names for collision checks.

Edit three configuration files with identical site mapping on each server:
- environment.conf: PROD and DEV host FQDNs, Oracle/Grid homes, both DEV RAC nodes, DATA and RECO diskgroups, shared wallet base.
- zdlra.conf: catalog alias, SBT library and approved non-secret SBT ENV string, channel count. Do not enter credentials.
- database.conf: DB_NAME, DBID, PROD/DR1/DEV unique names and SIDs, DR1 host/home, aliases, memory and FRA sizes. Examples are fictional. Target unique name must differ from both existing members. Use a new target SID on both DEV nodes. Obtain customer approval before storing production data in DEV.

Set permissions with `chmod 600 environment.conf zdlra.conf database.conf`. Config files are read as data. Do not commit edited configs or reports. The engine's private config copies are generated within this directory. Only one database per package copy; local lock is not a cluster-wide lock. Source and DR1 metadata must be recent and independently reviewed. Never copy wallet or password files through metadata exchange.

## Commands and options

Run `bash dr.sh help` without configuration. All other commands take no options (except --help). Database selection is from database.conf. Unknown commands or arguments fail. No batch, wildcard or parallel modes.

| Command | Site | Behaviour |
|---|---|---|
| prereqs | PROD, DR1, DEV | Auto-detect configured local host; collect metadata and export to outbox |
| prepare | DEV | Import both existing members, verify DR1 identity, collect target data, analyze, precheck, list ZDLRA backups, generate drafts and report |
| build | none | blocked |
| integrate | none | blocked |
| validate | DEV | Read-only selected mounted standby validation, if it already exists |
| resume | none | blocked |
| status | local | List step status |
| report | local | Generate HTML/TXT/TSV |
| help | any | CLI help |

## Pilot sequence

On PROD and DR1 separately: `bash dr.sh prereqs`. Copy the corresponding newest outbox metadata file through approved transfer to DEV as `inbox/PROD.tsv` and `inbox/DR1.tsv`. Create the inbox directory if needed. On DEV: `bash dr.sh prepare`. Review every output in `workspace/<target_unique>/steps/`, `generated/`, and `reports/`. Existing metadata is reused only if identical; archive the old workspace before updating. Local report files may contain confidential topology and backup information. The engine is an internal implementation detail, not a separate supported operator interface.

## Storage and TDE

Generated PFILE contains DATA and RECO OMF log destinations, shared filesystem WALLET_ROOT/<target unique name> (the actual parameter is WALLET_ROOT=<base>/<unique>), TDE_CONFIGURATION=KEYSTORE_CONFIGURATION=FILE. No wallet views that could auto-open a wallet are queried; no key files are transferred. Portable approved keystore and historical keys, shared storage, password file and network provisioning remain external prerequisites. No automatic overwrite or rekey. Actual control files, every online and standby redo group, SRL sizes/counts and thread mapping must be verified independently. Oracle 19c two-node RAC only. Draft generation does not prove storage capacity or compatibility.

## Remaining execution gates

Backup metadata listing does not establish restore feasibility. Need verified ZDLRA version/authentication, recoverable SCN, source parameter conversion, actual ASM collision/capacity checks, TDE portability/key validation, RAC SPFILE/undo mapping, SRL generation and validation, broker baseline and approved integration, validated resume. Broker integration changes redo transport on PROD, even if no direct ALTER SYSTEM is issued. Never use generated files as a substitute for the customer's approved build procedure.

Oracle references: https://docs.oracle.com/en/engineered-systems/zero-data-loss-recovery-appliance/23.1/ampdb/database-duplication-recovery-appliance.html ; https://docs.oracle.com/en/database/oracle/oracle-database/19/dgbkr/managing-oracle-data-guard-configuration-members.html

## Build command generation enhancement

`bash dr.sh prepare` now generates a fresh review-only command bundle in `workspace/<target_unique>/steps/generate/<attempt>/commands/`. To regenerate after importing prerequisite metadata, use `bash dr.sh generate` on DEV. Recollect PROD metadata with both primary instances running: the enhanced collector adds DB_NAME and UNDO records, which are required for deterministic two-thread RAC mapping. Older metadata is rejected. Archive the prior workspace before importing refreshed metadata. The generator uses the primary redo topology, not DR1's runtime topology.

Generated files: init.ora, auxiliary_start.sql, duplicate.rman, create_spfile.sql, init_rac_pointer.ora, rac_parameters.sql, srl.sql, storage_validate.sql, rac_registration.txt, broker_before.dgm, broker_add.dgm, sequence.txt. Each attempt has execution.log, validation.log (SHA256 checksums of commands), report.txt and status. REVIEW means files generated, not approved for use. Inspect sequence.txt for ordering. The SQL identity checks are not a substitute for fresh-target checks. The SRL script adds only deficits and rejects undersized existing groups; it does not repair bad multiplexing. SPFILE and password-file aliases must be independently verified; password-file and wallet provisioning are not implemented. Source parameter completeness, ZDLRA recoverability, static listener setup, storage paths, broker properties and SQL/RMAN runtime behavior require DBA review. Build, integrate and resume remain blocked. Local fixture tests do not execute Oracle commands.

Offline test: `bash tests/test_generation.sh`.
