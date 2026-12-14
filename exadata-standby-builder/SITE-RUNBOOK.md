# Exadata Standby Builder 1.0.0-rc1 | Site rehearsal

**Use one isolated test database first.** This release has no live Oracle certification. The public package contains no customer configuration. No step initiates a primary login. Stop after finish to avoid primary interaction. Direct redo transport requires separate DBA action if it does not already exist.

Run blocks separately as the Oracle owner, with trusted profiles, umask 077 and a private work directory on an executable filesystem. Commands assume Bash 4.4+, GNU/Linux tools, English SRVCTL output, Oracle 19c database and Grid homes, administrator-managed standard RAC, broker off and local OS authentication. Never run the entire document as a script. Stop on any error. Do not mix manual and automatic execution.

## A. Active DR1 host

### A1. Extract and test before discovery

Put the published tar.gz and its .sha256 sidecar in a new private directory. Compare the digest against the published value independently. On both systems avoid paths with spaces and shell metacharacters.

```bash
umask 077
sha256sum -c exadata-standby-builder-1.0.0-rc1.tar.gz.sha256
tar -xzf exadata-standby-builder-1.0.0-rc1.tar.gz
cd exadata-standby-builder-1.0.0-rc1
sha256sum -c SHA256SUMS
mkdir -m 700 "$PWD/test-tmp"
TMPDIR="$PWD/test-tmp" bash test-standby-kit.sh
```

Require the final PASS message. The fixture creates throwaway directories, synthetic reports and command doubles. It tests control flow, not Oracle syntax, ASM, backup access or recoverability. It does not require a live database. If it fails, stop and retain the line number and sanitized log. Use a path under /tmp if the test directory is too deep or mounted noexec, provided /tmp permits execution.

### A2. Confirm source and edit configuration

```bash
hostname -f
printf '%s\n' "$ORACLE_HOME" "$ORACLE_SID"
srvctl config database
cp -n standby-site.example.sh standby-site.sh
chmod 600 standby-site.sh
vi standby-site.sh
bash -n standby-site.sh
```

- Set SOURCE_HOST to the exact hostname -f of the running DR1 instance. Supply SOURCE_HOME, SOURCE_SID and SOURCE_UNIQUE. If available, pin EXPECTED_DBID. Confirm one running and one offline RAC instance, two primary redo threads and explicit per-SID thread, instance_number and undo_tablespace parameters.
- Set TARGET_HOST to the selected DR2 node FQDN. ACTIVE_NODE and PEER_NODE are the actual Clusterware names. Map DR1 active to ORACLE_SID and the offline SID to PEER_SID. Choose an unused NEW_UNIQUE. Set target ORACLE_HOME, GRID_HOME, local ASM_SID, TARGET_ADMIN and FRA_GB. DATA and FRA are separate uppercase +diskgroup names.
- Set PRIMARY_UNIQUE, PRIMARY_TNS, DR2_TNS and a proposed unused PRIMARY_DEST slot 2–10. No validation query is sent to the primary. The source must use explicit DG_CONFIG membership. Confirm the primary TNS alias points only to the real RAC primary.
- Leave CF_HANDLE=AUTO and set SBT_IS_ZDLRA_ONLY=YES **only** if all DR1 SBT pieces are on the intended appliance. Otherwise leave NO and enter the tested standby control file handle. AUTO uses local control-file metadata, not the appliance catalog. For job-specific channels or different target paths, supply RA_LIB, RA_WALLET and RA_SERVICE explicitly. The RA credential wallet is separate from TDE. Choose CHANNELS (1–16). No passwords belong in the configuration.

### A3. Discover and verify locally

```bash
bash prepare-standby.sh collect
```

Use the exact generated path printed at completion. In the same directory set KIT to the archive basename without .tar.gz, replacing the example below.

```bash
KIT=DR2-FIN_DR2-XXXXXXXX
sha256sum -c "$KIT.tar.gz.sha256"
(cd "$KIT" && sha256sum -c manifest.sha256)
cat "$KIT/generated/handoff.txt"
cat "$KIT/generated/instance.ora" "$KIT/generated/redo-plan.txt"
cat "$KIT/generated/init.ora" "$KIT/generated/control.rman"
cat "$KIT/generated/preview.rman" "$KIT/generated/restore.rman"
grep -E '^(ID|WALLET|APPLIED|GAP|SBYCF|BYTES|TF)\|' "$KIT/snapshot/source.txt"
```

Check DBID, incarnation, backup handle, metadata coverage, memory, redo sizes, active/peer mappings, accessible keys, gaps and restore window. No usable control file, insufficient backup metadata or a stale snapshot means stop. Keep backup pieces and both threads' required archives available. NOCATALOG cannot discover later backups that are missing from the restored control file. Recollect after material configuration, file or wallet changes.

### A4. Transfer through the approved offline channel

Transfer only KIT.tar.gz and KIT.tar.gz.sha256 to a private directory on DR2. Independently verify the archive hash. Separately provision the approved current standard auto-login TDE files ewallet.p12 and cwallet.sso, with historical keys, plus the matching database password file named orapw. The source wallet location is recorded in the WALLET lines. Use srvctl config database -db with the DR1 unique name to identify the password file. For ASM use an authorized password-file export with no changes to the current resource. Never include secrets in the kit, repository or chat. Local auto-login and isolated PDB wallets are unsupported.

## B. Selected new DR2 host

### B1. Extract and render without Oracle execution

Use an empty private directory. Set KIT to the same actual name as A3.

```bash
umask 077
hostname -f
KIT=DR2-FIN_DR2-XXXXXXXX
sha256sum -c "$KIT.tar.gz.sha256"
tar -xzf "$KIT.tar.gz"
cd "$KIT"
sha256sum -c manifest.sha256
bash build-standby.sh help
bash build-standby.sh generate
```

Read 00-START-HERE.txt in the printed manual directory. Do not execute manual commands if following this automated path. Confirm trusted, matched homes and patches, both nodes' /u05 ACFS mounts and audit directories, no active target resources or SID collisions on either node, and independent ASM storage with no access to original database files. The lock is host-local only. Exclude concurrent starts. Confirm authorized Recovery Appliance module and credential wallet, correct TNS entries and usable capacity for both diskgroups. Review memory and processes against other databases on the box.

### B2. Stage secrets and run local preflight

Use an Oracle-owned mode 700 input directory outside the kit. The files must be regular files with restricted permissions. Replace the sample input below. Stage checks the two TDE hashes and installs the password file locally. Skip staging only if the matching files have already been installed. It does not validate the password file against the primary.

```bash
INPUT=/secure/incoming/FIN_DR2
ls -ld "$INPUT"
ls -l "$INPUT/ewallet.p12" "$INPUT/cwallet.sso" "$INPUT/orapw"
bash build-standby.sh stage "$INPUT"
bash build-standby.sh plan
bash build-standby.sh generate
```

Require PLAN PASSED for this kit. Look at engine.log, disk-groups.txt, the manual commands, both ASM roots and the capacity estimates. Review unknown ASM usable space independently and allow growth. The plan is local and cannot prove SBT accessibility. Stop if the primary or DR1 ASM files could be accessible from this cluster. RMAN switching can affect original OMF files on shared storage.

### B3. First database writes and restore

Only after confirming genuine storage isolation and a new target namespace, run once.

```bash
bash build-standby.sh build ISOLATED-ASM
bash build-standby.sh inspect
```

Build creates a local bootstrap SPFILE, starts NOMOUNT, restores and mounts the control file, compares incarnation, datafile and tempfile inventories, previews and restores from SBT and switches names. Inspect logs in the printed run directory. Check rac.ora.review, shared-files.review and clusterware.review. Verify datafile headers, actual control file names, wallet status and all redo members. Look for stale DR1, primary or foreign ASM names. Stop for DBA reconciliation if they exist. The script never clears or drops redo. It adds missing standby groups only after existing groups are correctly multiplexed. Tempfiles may be materialized at open. Do not open or activate the standby for this test.

### B4. RAC transition

Leave the temporary DR2 instance mounted. Verify no conflicting ASM aliases and no other instance startup. Ensure ASMCMD password-file privileges and the MANUAL restart policy are acceptable. The next command changes DR2 Clusterware configuration and shuts down the verified temporary DR2 instance.

```bash
bash build-standby.sh rac CONFIGURE-RAC
bash build-standby.sh finish
bash build-standby.sh status
```

Require both registered SIDs, intended active SID mounted, peer offline, two control files, one member per diskgroup for each online and standby group, both threads and the required standby group counts. Inspect the alert log. The primary-dba-review.txt is commented text. **Stop here for zero primary changes. A mounted restore is not a synchronized standby.**

### B5. Optional historical archive gaps before managed recovery

For each known range from the current incarnation, confirm SBT coverage and FRA space. Example only for thread 1, sequences 100 through 105 inclusive. Replace with actual values. Repeat separately for thread 2 if required.

```bash
bash build-standby.sh archives 1 100 105 preview
# Review the exact preview before proceeding.
bash build-standby.sh archives 1 100 105 RESTORE-LOGS
```

This requires successful finish and no MRP. Only metadata visible in the local restored control file is available. Verify actual sequence coverage. Do not assume the absence of an archive gap row proves synchronization.

### B6. Optional direct redo and apply

Only after the primary DBA has independently confirmed working direct redo transport on both threads and approved connectivity. Skip this section if no primary interaction is allowed.

```bash
bash build-standby.sh apply TRANSPORT-READY
bash build-standby.sh status
```

Check RFS, MRP0, fresh timestamps, transport and apply lag, alert logs, and advancing applied sequences for both threads over multiple natural switches. DR2 may now request missing logs from the primary. No automatic primary login or transport change is performed.

## Failure handling

On any failure stop. Preserve the kit and private logs under ~/.dr2-ORACLE_SID/run.* and the alert log. Do not rerun build, delete markers, force overwrite, or run two transitions. Inventory the current Oracle, ASM and Clusterware state with the site DBA before any recovery. No automatic rollback. A successful test requires both verified storage and actual redo progression. Keep credentials, generated plans and infrastructure identifiers private.
