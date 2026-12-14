# Production-hosted test primary to isolated Exadata DR | 1.1.0-rc1

**Run everything on the selected DR node.** Do not copy scripts to the production server. This is a separate test mode. Do not use the earlier DR1 collector on a primary. Stop at a mounted restore. There is no live environment certification.

## Source boundary

Only `bash discover-primary.sh collect` requests a remote session. It uses DR-local SQL*Plus, the existing dedicated reader and an existing Oracle Net test service. It starts a read-only transaction, checks identity, reads selected dictionary metadata and exits with rollback. No SSH, production file transfer, RMAN target login, log switch, new backup, transport setup, DDL, DML, wallet query or stored procedure is requested on the source. Authentication, listener/audit logging, logon triggers and normal performance statistics remain possible. No connection can guarantee zero physical writes on a database server. If even those effects are forbidden, do not run collect.

Use only an approved existing login with SELECT on V$DATABASE, GV$INSTANCE, GV$PARAMETER, V$DATAFILE, V$TEMPFILE and V$LOG plus ordinary session metadata. No grants or configuration changes are supplied. The collector rejects administrative identities and unexpected system privileges. Use the root service for a CDB. It requires the expected DBID, DB name and unique name, PRIMARY role, READ WRITE, ARCHIVELOG, two open RAC instances and matching hostnames. The configuration expects a 19c two-instance source, two redo threads and broker off. Confirm approved read-only access and the exact test alias before login. Do not use SYS or a production admin credential.

## 1. Prepare DR locally

Use the database owner, Bash 4.4+, GNU/Linux tools and a new private directory on an executable filesystem. Place the release and its checksum together. Compare against the published hash.

```bash
umask 077
sha256sum -c exadata-primary-test-1.1.0-rc1.tar.gz.sha256
tar -xzf exadata-primary-test-1.1.0-rc1.tar.gz
cd exadata-primary-test-1.1.0-rc1
sha256sum -c SHA256SUMS
mkdir -m 700 "$PWD/test-tmp"
TMPDIR="$PWD/test-tmp" bash test-primary-kit.sh
```

Wait for PASS before customer testing. This test uses only synthetic metadata and local command doubles. It does not verify Oracle privileges, SQL or backup contents. Do not proceed after an error.

```bash
hostname -f
cp -n test-site.example.sh test-site.sh
chmod 600 test-site.sh
vi test-site.sh
bash discover-primary.sh preview
```

Use plain KEY=value assignments without quotation marks, spaces, inline comments or substitutions. Replace all site values. SOURCE_HOST and SOURCE_PEER_HOST must match GV$INSTANCE.HOST_NAME for the two listed SIDs. TARGET_HOST is the DR hostname -f. The chosen active and peer nodes are DR Clusterware names. The alias must resolve only to the test service. Use AUTH_MODE=PROMPT for the existing reader or SEPS for a pre-existing DR external password store matching READ_USER. No password belongs in a file or on a command line. SQL*Plus uses restricted mode and checks the DR global profile. Do not modify a production profile if this check fails.

## 2. Make one read-only discovery connection

Review the SQL printed by preview. Then run once on DR.

```bash
bash discover-primary.sh collect
```

Replace the sample suffix below with the actual observed directory printed at completion.

```bash
CAPTURE="$PWD/observed.XXXXXXXX"
(cd "$CAPTURE" && sha256sum -c capture.sha256)
cat "$CAPTURE/identity.txt" "$CAPTURE/instances.txt"
```

Verify both instances, archive mode, file sizes, FORCE_LOGGING, role and incarnation. If force logging is off, assess NOLOGGING exposure with the DBA, without changing it. ORA-01476 indicates a failed identity, privilege or topology check. Do not retry with elevated credentials. No further source connection is needed.

## 3. Build the DR-local kit

Supply the exact existing control-file piece handle from the intended ZDLRA backup in CF_HANDLE. RMAN uses RESTORE STANDBY CONTROLFILE. A normal primary control-file backup can be converted on DR. The restored control file must hold usable SBT backup records for all datafiles. Catalog-only or later backups are not automatically discovered. Provide the DR-local Recovery Appliance module, authentication wallet path and credential alias. This program does not back up the source.

Use an existing, authorized, securely staged copy of the standard auto-login FILE keystore (united mode with all historical keys) and the matching database password file. The Oracle-owned, mode 700 input directory must contain ewallet.p12, cwallet.sso and orapw. Their hashes describe the local inputs, not files checked on production. Independently verify provenance and key coverage. Keep all credentials outside the software and snapshot directories. No production wallet or password-file access occurs. If anything is missing, stop.

```bash
INPUT=/secure/incoming/TST_DR
bash prepare-test.sh package "$CAPTURE" "$INPUT"
```

The command writes a generated directory and protected archive on DR. Substitute the actual name below. No transfer from production is needed. The kit excludes the reader identity, connection alias, discovery program and credential bytes.

```bash
KIT=DR2-TST_DR-XXXXXXXX
sha256sum -c "$KIT.tar.gz.sha256"
cd "$KIT"
sha256sum -c manifest.sha256
cat generated/handoff.txt generated/instance.ora generated/init.ora
cat generated/control.rman generated/preview.rman generated/restore.rman
bash build-standby.sh generate
```

Review the numbered text files. If using the automated path below, do not also execute those manual files. No automatic recovery or primary instructions are included.

## 4. Validate and restore on DR only

Confirm both /u05 ACFS mounts, local homes, patches, audit directories, available capacity, unused SID and database namespace, MANUAL restart policy and ASMCMD access. Check that DR cannot access production datafiles through shared ASM, NFS or other storage. RMAN file switching can affect accessible originals. Ensure the RA module and credential point at ZDLRA. Do not proceed on the source cluster.

```bash
bash build-standby.sh stage "$INPUT"
bash build-standby.sh plan
```

Require PLAN PASSED for this kit. Verify free space for DATA, RECO, FRA, tempfiles, redo and growth. Plan does not establish backup readability.

```bash
bash build-standby.sh build ISOLATED-ASM
bash build-standby.sh inspect
```

Build creates a temporary DR instance, restores and checks the standby control file and file inventory, previews the backup and restores datafiles to DR. Inspect the actual file paths, keystore state, headers and both redo threads. Stop for inherited foreign log paths or missing members. The engine never clears or drops existing groups. DBA reconciliation, if required, is strictly on DR. Review rac.ora.review in the build run directory.

## 5. RAC handoff and stop

Leave the temporary instance mounted. The next step writes a shared SPFILE and password file, stops the verified temporary DR instance, registers the DR database and both SIDs and mounts the selected SID.

```bash
bash build-standby.sh rac CONFIGURE-RAC
bash build-standby.sh finish
bash build-standby.sh status
```

Require two registered RAC instances, intended SID mounted, peer offline, two control files, DATA and RECO members on every online and standby log group and both threads. Review the alert log and engine.log. **This is a mounted restore test, not a synchronized standby.** No redo transport, FAL or apply is configured. The optional archives subcommand restores only known local-metadata ranges from ZDLRA. It does not apply redo.

Stop at any failure. Retain the exact kit and private logs under ~/.dr2-SID/run.*. Do not rerun build, remove markers or force overwrites. Have the DBA inspect the current DR state before recovery.

Oracle references: [RMAN RESTORE](https://docs.oracle.com/en/database/oracle/oracle-database/19/rcmrf/RESTORE.html) and [SET TRANSACTION](https://docs.oracle.com/en/database/oracle/oracle-database/19/sqlrf/SET-TRANSACTION.html).
