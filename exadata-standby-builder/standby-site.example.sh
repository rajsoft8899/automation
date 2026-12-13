#!/usr/bin/env bash
# Trusted config only. Edit before use. Run collect on DR1. Target settings are embedded in the generated kit.
# Oracle 19c, administrator-managed RAC, broker off. Explicit per-SID
# instance_number, thread and undo_tablespace in the DR1 SPFILE required.
# Preinstall the ZDLRA software and credential wallet. Provide DR1's standard
# auto-login TDE pair and password file separately to the protected stage command.
# Review DR2 space, /u05 on both nodes and inherited redo before RAC transition.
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
# AUTO reads persistent RMAN channel metadata. Override for target-specific paths.
RA_LIB=AUTO
RA_WALLET=AUTO
RA_SERVICE=AUTO
# Only set YES if every SBT backup on DR1 belongs to the requested ZDLRA.
# Otherwise set CF_HANDLE explicitly to a tested standby control file handle.
SBT_IS_ZDLRA_ONLY=NO
CF_HANDLE=AUTO
CHANNELS=4
