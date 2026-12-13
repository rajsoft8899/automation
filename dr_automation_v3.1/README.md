# DR Build 3.1 discovery preview

Separate from V3.0. Run only on explicitly configured DR1/DR2 hosts. No PROD endpoint is configured.

Set database.conf to DB_NAME and TARGET_DB_UNIQUE_NAME. Configure environment.conf and zdlra.conf once, chmod 600 all three. Run bash dr_build.sh prereqs as the Oracle owner on DR1. This inspects local PMON candidates matching DB_NAME prefix; unusual naming, multiple candidates or remote-only databases require operator intervention. Transfer outbox archive through approved channel and extract into inbox on DR2. Verify archive provenance before extraction. Run bash dr_build.sh dry-run on DR2. It inventories local target infrastructure and lists catalog backups without restoring files.

This is a partial implementation: DR1 discovery and preliminary configuration, archive packaging and target dry-run inventory. No automatic remote discovery, complete command generation, TDE provisioning, restore, broker integration, resume or readiness approval is implemented. Live commands remain blocked. Catalog listings do not prove recoverability. Do not use as production-ready build tooling. No live Oracle tests or shell syntax tests performed.

