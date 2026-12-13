# Exadata Standby Builder

Offline Bash toolkit for preparing a second Oracle 19c physical standby on Exadata. The active DR1 host collects metadata locally. DR2 restores from ZDLRA and receives redo directly from the primary. The build stops at a mounted and verified DR2. No stage logs into the primary for administration. The primary DBA reference is commented plain text. Leave it unused to keep the primary unchanged.

**Rehearsal release.** Validate on an isolated cluster before use. Requires Bash 4.4+, GNU/Linux utilities, Oracle and Grid tools, administrator-managed RAC with two configured instances and one running on each standby, broker off, and English SRVCTL output. The source SPFILE needs explicit instance_number, thread and undo_tablespace per SID.

## Test without Oracle

Run `bash test-standby-kit.sh` as a non-root user. It substitutes sample SQL*Plus and SRVCTL output, builds a test archive and checks the local-only restore plan, recovery gate, commented handoff and tamper detection. It does not perform a restore.

## Prepare on DR1

```bash
cp standby-site.example.sh standby-site.sh
chmod 600 standby-site.sh
# Edit standby-site.sh for the source, target, primary aliases and ZDLRA handle.
bash prepare-standby.sh collect
```

Use a trusted configuration. Keep the generated archive private. Transfer it through an approved channel, compare the printed SHA-256 independently, then extract into a private directory on DR2. Keep wallet and password files separate.

## Build on DR2

From inside the extracted directory run `bash build-standby.sh help` and `bash build-standby.sh plan`. Read generated/handoff.txt and review all generated commands. Plan checks mounted diskgroups, Clusterware registrations and local prerequisites. Compare available ASM space with required capacity including redo, tempfiles and FRA. Plan does not prove backup availability or key coverage. The target cluster must be separate from the primary and DR1. Use trusted Oracle homes, SQL*Plus profiles and configuration files. Confirm unused target resources, matching homes, DATA and RECO capacity, an ACFS wallet under /u05, password file, and ZDLRA access. The NOCATALOG restore needs usable backup metadata in the standby control file. Keep historical redo available for recovery.

1. Run `bash build-standby.sh build` once. It creates a temporary local SPFILE and restores the database. Do not rerun over a partial restore.
2. Review inherited redo paths, multiplexing and tempfiles. Provision shared files and register both RAC instances using the reviewed commands. Mount only the designated instance.
3. Run `bash build-standby.sh finish`. The checks require an ASM SPFILE, both configured instances with one running, both threads, and DATA and RECO copies of controls and every redo group. The handoff is a commented primary-dba-review.txt. **Stop here for a build without primary changes.**

## Optional post-build recovery

Direct redo transport must already exist for continuous synchronization without changing the primary. The kit does not verify this remotely. Without transport the restore alone is not a synchronized standby. Do not run the optional recovery command when zero primary contact is required.

Only after the DBA independently confirms direct transport and availability of all required redo, use `bash build-standby.sh apply TRANSPORT-READY`. This requires a successful finish for this restore and configures FAL_SERVER on DR2 before initiating recovery. Oracle may then request missing logs from the primary. Use `bash build-standby.sh status` and verify advancing sequences for both threads and absence of gaps.

## Scope

DR1 is queried for identity, incarnation, active and configured RAC instances, selected effective parameters, per-instance undo/thread settings, file creation IDs and sizes, control and redo layout, wallet metadata, applied sequences and known gaps. DR1 cannot supply the remote node layout, validated ZDLRA backup handle, credentials, usable TDE keys or current primary configuration. Supply target values in the template and stage secrets separately. Keep the kit private.

The scripts do not provision encryption keys, automatically repair inherited log groups, restore historical archives or register Clusterware resources. No SSH or internet access is required. Restoring needs connectivity to ZDLRA. Review all manual Oracle commands before use.
