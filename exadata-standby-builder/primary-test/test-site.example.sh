#!/usr/bin/env bash
# Trusted DR-only settings. Do not add passwords. Use exact test identities.
TARGET_HOST=drnode1.example.invalid
ACTIVE_NODE=drnode1
PEER_NODE=drnode2
ORACLE_HOME=/u01/app/oracle/product/19/dbhome_1
GRID_HOME=/u01/app/19/grid
ASM_SID=+ASM1
ORACLE_SID=TSTDR1
PEER_SID=TSTDR2
NEW_UNIQUE=TST_DR
TARGET_ADMIN=/u01/app/oracle/admin
DATA=+DATAC1
FRA=+RECOC1
FRA_GB=500

# Oracle Net alias for the test service only. Never use a SYS account.
READ_ALIAS=TST_DISCOVERY
READ_USER=REPLACE_ME
AUTH_MODE=PROMPT
# Set SEPS instead of PROMPT only with an existing external password store.
DISCOVERY_TNS_ADMIN=/u01/app/oracle/product/19/dbhome_1/network/admin
EXPECTED_DBID=REPLACE_ME
EXPECTED_DB_NAME=TST
SOURCE_UNIQUE=TST_PROD
# First source SID maps to the running DR SID. Both must be open.
SOURCE_SID=TST1
SOURCE_PEER=TST2
SOURCE_HOST=prodnode1.example.invalid
SOURCE_PEER_HOST=prodnode2.example.invalid

# DR-local ZDLRA module and credentials. Use a known existing primary
# control file piece. No source RMAN, catalog resync or backup creation.
RA_LIB=/u01/app/oracle/product/19/dbhome_1/lib/libra.so
RA_WALLET=/u01/secure/ra
RA_SERVICE=ra.example.invalid:1521/ra_service
CF_HANDLE=REPLACE_ME
CHANNELS=4
