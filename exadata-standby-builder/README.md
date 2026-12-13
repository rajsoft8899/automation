# Exadata Standby Builder

Offline Bash toolkit for preparing a second Oracle 19c physical standby on Exadata. The active DR1 host collects metadata locally. DR2 restores from ZDLRA and receives redo directly from the primary. Only the DBA runs primary SQL.

**Rehearsal release.** Validate on an isolated cluster before use. Requires Bash 4.4+, GNU/Linux utilities, Oracle and Grid tools, administrator-managed RAC with two configured instances and one running on each standby, broker off, and English SRVCTL output. The source SPFILE needs explicit instance_number, thread and undo_tablespace per SID.

## Test without Oracle

Run `bash test-standby-kit.sh` as a non-root user. It substitutes sample SQL*Plus and SRVCTL output, builds a test archive and checks tamper detection. It does not perform a restore.

## Prepare on DR1

```bash
cp standby-site.example.sh standby-site.sh
chmod 600 standby-site.sh
# Edit standby-site.sh for the source, target, primary aliases and ZDLRA handle.
bash prepare-standby.sh collect
```

Use a trusted configuration. Keep the generated archive private. Transfer it through an approved channel, compare the printed SHA-256 independently, then extract into a private directory on DR2. Keep wallet and password files separate.

## Build on DR2

From inside the extracted directory run `bash build-standby.sh help` and `bash build-standby.sh plan`. Review all generated commands. Confirm unused target resources, matching homes, DATA and RECO capacity, an ACFS wallet under /u05, password file, and ZDLRA access. The NOCATALOG restore needs usable backup metadata in the standby control file. Keep historical redo available for recovery.

1. Run `bash build-standby.sh build` once. It creates a temporary local SPFILE and restores the database. Do not rerun over a partial restore.
2. Review inherited redo paths, multiplexing and tempfiles. Provision shared files and register both RAC instances using the reviewed commands. Mount only the designated instance.
3. Run `bash build-standby.sh finish`. Review the printed SQL and confirm the destination slot on both primary instances before manual execution.
4. After transport is enabled, run `bash build-standby.sh apply` and `bash build-standby.sh status`. Verify advancing sequences for both threads and check for gaps.

The scripts do not provision encryption keys, automatically repair inherited log groups, or register Clusterware resources. No SSH or internet access is required by the scripts. Database traffic to ZDLRA and redo transport still require connectivity.
