# Exadata Standby Builder

Generate an offline DR2 restore kit on the existing physical standby. Oracle 19c, administrator-managed two-node RAC, two configured instances and one running per standby, two primary threads, broker off. The program uses local OS authentication. It never logs in to the primary. No SSH, Python or internet connection is required. ZDLRA must be reachable from DR2.

**Rehearsal release.** Use an isolated test cluster first. The build creates Oracle files. The RAC command stops the temporary DR2 instance, preserves its local SPFILE as .pre-rac, registers resources and starts the selected instance. No automatic rollback. Do not retry a partially completed build or RAC transition without inspecting the recorded state.

## Sample manual build

Review the [complete FIN_DR2 runbook](examples/FIN_DR2-sample-manual.txt) or browse the [numbered steps and reference files](examples/FIN_DR2-SAMPLE/). [Download the sample ZIP](examples/FIN_DR2-sample-steps.zip). These examples use fictional hosts, backup handles, and wallet hashes. Do not run them on a live system. Use `bash build-standby.sh generate` in the site-specific DR2 kit to create your own files.

## DR1

Keep the scripts together. Use Bash 4.4+, standard GNU/Linux tools, util-linux, matching Oracle homes and English SRVCTL reports. Test kit generation with fabricated reports as a non-root account using `bash test-standby-kit.sh`.

```bash
cp standby-site.example.sh standby-site.sh
chmod 600 standby-site.sh
# Edit standby-site.sh for the selected database and destination
bash prepare-standby.sh collect
```

- Specify DR1 host, home, active SID and unique name. DR1 needs explicit per-SID instance_number, thread and undo_tablespace settings. The collector checks the role and discovers DBID, RAC configuration, selected parameters, datafiles, recovery information, redo and control file paths.
- Set the target hosts, SIDs, DATA and FRA (RECO) diskgroups, Grid and database homes, admin path, FRA size, channel count and service aliases. Confirm the target is a separate cluster with empty target namespaces. Reserve both SIDs and the unique name. Check ACFS and the audit directory on both nodes.
- AUTO for RA_LIB, RA_WALLET and RA_SERVICE looks for one distinct persistent RMAN SBT configuration with SBT_LIBRARY and RA_WALLET, location=file: and credential_alias. Oracle-home-relative paths follow the target home. For job-only settings, nonstandard formats or different DR2 paths, specify all three. No raw channel strings or credential files are exported. Install the authorized Recovery Appliance module and RA credential wallet separately.
- For CF_HANDLE=AUTO, first confirm SBT_IS_ZDLRA_ONLY=YES is true for this database. The latest available single-piece SBT standby control file in this incarnation is selected from DR1 control-file records. Mixed media requires an explicit tested handle. Review the choice in generated/handoff.txt. Local metadata cannot prove appliance availability. NOCATALOG restore needs a control file with the relevant datafile backup records. No historical archive recovery from the appliance is automated.
- Requires a standard shared auto-login FILE wallet, united mode. Local auto-login, isolated PDB keystores and external key managers are outside this workflow. The snapshot includes wallet paths and hashes. Historical key coverage and password-file currency require independent checks.

Transfer the generated tar.gz through a trusted channel, verify its separately communicated checksum, and extract in a private directory. Transfer the two DR1 wallet files and the matching database password file separately using the approved secure mechanism. Never commit secrets or generated kits.

## DR2

Use the database owner on TARGET_HOST. The stage input must be an absolute, private directory owned by that account with mode 700, containing ewallet.p12, cwallet.sso and the matching password file named orapw. Avoid shell profiles that change the connection target.

```bash
bash build-standby.sh help
bash build-standby.sh stage /secure/incoming/FIN_DR2
bash build-standby.sh plan
bash build-standby.sh generate
```

Stage checks both wallet hashes before installing them in /u05/wallets/NEW_UNIQUE/tde on ACFS and places the local password file in the database home. Existing different files are refused. Skip stage if identical wallet files and a valid local password file are already provisioned. Review generated commands, available capacity, backup coverage and the provisioned paths before continuing.

### Manual review and execution

Run `bash build-standby.sh generate` from the extracted DR2 kit. It checks the manifest and renders a fresh private `manual-<DB_UNIQUE_NAME>.<random>/` directory on each run. It needs no Oracle connection, does not run any database commands and can also be used before staging. Existing kits from older releases need to be regenerated on DR1.

Read `00-START-HERE.txt`. Use one fresh Bash session in that directory, reviewing each numbered text file before copying commands. Submit a complete here-document or compound statement as a unit. The reference files contain the actual generated parameter and RMAN inputs. Never run the directory in a loop. Review all target paths and permissions, including staging inputs if needed. The manual path does not create automatic engine markers. Choose **one** execution path.

| Text files | DBA task |
|---|---|
| 01-04 | Verify environment, optionally stage credentials, run preflight and start NOMOUNT |
| 05-09 | Restore and validate the standby control file, preview, restore datafiles, inspect actual ASM names |
| 10-12 | Check inherited members and add only missing standby groups |
| 13-15 | Prepare RAC parameters, shared files and Clusterware registrations |
| 16-17 | Verify RAC, both redo threads and storage, then stop without contacting the primary |
| 90 | Optional recovery only after independent confirmation of direct transport |

No passwords or wallet bytes are copied to the manual directory. Keep it private as it includes database and storage metadata. Generation does not validate live resources. Save the output of each step. Stop and inspect any failure before proceeding.

### Automated alternative

1. `bash build-standby.sh build` restores the standby control file and datafiles into the target diskgroups. Inspect rac.ora.review and verify actual redo and tempfile paths. Leave the exclusive instance mounted.
2. `bash build-standby.sh rac CONFIGURE-RAC` adds missing sized standby groups for both threads. Inherited groups must already have valid local DATA and RECO members. Reconcile stale groups with a DBA. No existing group is dropped or cleared. The command copies the password file into DATA via ASMCMD, creates the shared SPFILE, registers the database and both instances with MANUAL policy, mounts only the requested instance and checks the layout. Requires ASMCMD password file permissions. Review policy for site restart needs. The .review files are references, not additional steps after a successful RAC run.
3. `bash build-standby.sh finish` verifies DR2 and prints commented DBA notes. **Stop here for no primary changes.** Without existing direct transport this is a restored standby awaiting synchronization.
4. Only after independent verification of direct transport and redo availability, `bash build-standby.sh apply TRANSPORT-READY` enables FAL on DR2 and starts recovery. Oracle may request missing logs from the primary. Use `bash build-standby.sh status` and check both threads, fresh lag readings and no gaps.

Keep the original kit, Oracle user and configuration for the entire build. Logs and markers are under ~/.dr2-SID. Locks are local to the selected host. Keep trusted copies private and prevent concurrent starts on the peer.

## Oracle 19c references

[Backup set metadata](https://docs.oracle.com/en/database/oracle/oracle-database/19/refrn/V-BACKUP_SET.html), [persistent RMAN settings](https://docs.oracle.com/en/database/oracle/oracle-database/19/refrn/V-RMAN_CONFIGURATION.html), [ASMCMD password file operations](https://docs.oracle.com/en/database/oracle/oracle-database/19/ostmg/part-ii-oracle-asm-instances-and-disk-groups/managing-oracle-asm-with-asmcmd.html) and [SRVCTL syntax](https://docs.oracle.com/en/database/oracle/oracle-database/19/racad/server-control-utility-reference.html).
