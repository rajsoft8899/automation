# Exadata local primary standby builder 1.2.0-rc1

Linux Bash release candidate for a mounted Oracle 19c test restore. Run the synthetic test as an unprivileged user on a Linux lab host first. It uses fake tools and files through kit generation. It cannot certify Oracle or ASM behavior.

    sha256sum -c exadata-local-primary-1.2.0-rc1.tar.gz.sha256
    tar -xzf exadata-local-primary-1.2.0-rc1.tar.gz
    cd exadata-local-primary-1.2.0-rc1
    sha256sum -c SHA256SUMS
    bash test-local-kit.sh

## Production host

Run only collect-primary.sh as the local database software owner with the test instance ORACLE_HOME and ORACLE_SID already set. Verify the approved private transfer directory exists, is owned by that account and has mode 700. Use a dedicated encrypted mount outside the Oracle home. Replace TST_PROD with the actual test DB_UNIQUE_NAME. Both RAC instances must be open.

    bash collect-primary.sh --preview
    bash collect-primary.sh /mnt/private-transfer TST_PROD

Preview prints SQL without logging in. Collection uses a privileged local OS SYSDBA session with fixed SELECT statements and rollback. No database DDL, DML, RMAN, remote sessions, wallet reads or resource changes are requested. Oracle auditing, profiles and ASMCMD can produce normal host logs. Review the site profile and environment first. If the profile check rejects the home, stop without editing production.

The fresh standby-TST_PROD.* directory contains metadata.txt.gz, source.spfile, orapw and SHA256SUMS. Filesystem copies are compared. For ASM the collector tries spbackup and pwcopy with explicit source and new filesystem destination, without resource update options. Oracle documents spbackup for ASM instance SPFILEs. Database SPFILE export and local privileges must be validated on your release. If unsupported, stop and retain the error for review. Never change resource pointers or privileges to make a copy. Use only a COMPLETE export.

Transfer this directory over an approved encrypted channel to private DR storage. Keep it outside Git. Treat all captures, kits and logs as sensitive. Verify integrity via a trusted channel and remove sensitive staging copies according to site policy.

## DR host

Run on the intended active node with the DR database home set and the full package extracted. Use the exact received directory and actual groups. The destination node needs an existing ZDLRA module, credential wallet and service. The TDE ACFS mount must already be present on both nodes.

    export INPUT=/private/standby-TST_PROD.ABCDEFGH
    bash generate-dr.sh "$INPUT" --data +DATAC1 --reco +RECOC1 --tde-base /u05/wallets

The generator derives DB_NAME_DR, DB_NAMEDR1 and DB_NAMEDR2 from DB_NAME, maps the local node as active, reads source sizing and creates a fresh parameter file from selected settings. The source SPFILE stays in the transfer directory for reference. Override with --name, --sid, --peer-sid, --fra-gb, --channels, --grid-home, --db-home or --asm-sid as needed. Check the proposed SBT control file piece with the backup DBA. If settings are missing, ambiguous or different, add --ra-lib PATH --ra-wallet DIRECTORY --ra-service ALIAS --control-handle HANDLE. No configuration file editing is required.

Change to the exact printed DR2-* directory. Review manual-*/00-START-HERE.txt and generated/. Regenerate numbered manual text at any time before building. Choose one execution path.

    bash build-standby.sh generate

Manually transfer the matching ewallet.p12 and portable cwallet.sso into INPUT on DR only, mode 600 under the Oracle owner. Confirm the key history and wallet provenance independently. Staging records local hashes and installs both under /u05/wallets/<NEW_UNIQUE>/tde. It cannot establish that the supplied keys match the backup. The ZDLRA credential wallet is separate.

    bash build-standby.sh stage "$INPUT"
    bash build-standby.sh plan

Stop unless the DBID, backup coverage, capacity, empty target namespace, home versions, wallet and storage isolation have been verified. DR must have no access to production ASM files. The following restore changes DR and must run only once.

    bash build-standby.sh build ISOLATED-ASM
    bash build-standby.sh inspect

Review the restore and RAC report. Reconcile inherited redo paths and tempfiles on DR before proceeding. Confirm control files and each online and standby redo group span DATA and RECO. Leave the restored instance mounted.

    bash build-standby.sh rac CONFIGURE-RAC
    bash build-standby.sh finish
    bash build-standby.sh status

Expect two configured RAC instances with only the chosen one running. This test ends mounted. No primary transport changes, cascading, automatic FAL or managed apply. A mounted restore alone does not demonstrate recoverability or synchronization.
