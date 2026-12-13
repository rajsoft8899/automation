#!/usr/bin/env bash
# Trusted config only. Edit before use. Run collect on DR1. Target settings are embedded in the generated kit.
# Oracle 19c, administrator-managed RAC, broker off. Explicit per-SID
# instance_number, thread and undo_tablespace in the DR1 SPFILE required.
# Prestage matching password file and shared auto-login wallet with historical keys
# at /u05/wallets/<NEW_UNIQUE>/tde on ACFS. Verify both nodes and ASM free space.
# DR2 requires a new unused SID, private storage namespace and matched Oracle home.
# NOCATALOG restore requires standby control file metadata and access to ZDLRA.
# Reconcile inherited redo groups and provision shared SPFILE and Clusterware
# manually before finish. Reserve primary destination and review generated SQL.
# Do not repeat build over a partial restore. Rehearse on an isolated test system.
TARGET_HOST=dr2node1.example.net
ACTIVE_NODE=dr2node1
PEER_NODE=dr2node2
PEER_SID=FINB2
SOURCE_HOST=dr1.example.net
SOURCE_HOME=/u01/app/oracle/product/19/dbhome_1
SOURCE_SID=FIN1
SOURCE_UNIQUE=FIN_DR1
ORACLE_HOME=/u01/app/oracle/product/19/dbhome_1
ORACLE_SID=FINB1
NEW_UNIQUE=FIN_DR2
EXPECTED_DBID=AUTO
TARGET_ADMIN=/u01/app/oracle/admin
# Set the actual target diskgroups and local ASM instance.
DATA=+DATAC1
FRA=+RECOC1
GRID_HOME=/u01/app/19/grid
ASM_SID=+ASM1
FRA_GB=500
PRIMARY_UNIQUE=FIN
PRIMARY_TNS=FIN_PRIMARY
# Proposed unused primary destination slot, verified by DBA
PRIMARY_DEST=3
DR2_TNS=FIN_DR2
RA_LIB=/u01/app/oracle/product/19/dbhome_1/lib/libra.so
RA_WALLET=/u01/secure/ra
RA_SERVICE=ra.example.net:1521/ra_service
CF_HANDLE=REPLACE_ME
CHANNELS=4
