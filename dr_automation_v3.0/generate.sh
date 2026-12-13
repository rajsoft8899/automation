# Sourced by engine.sh. Command generation only; no Oracle calls here.
generate_commands(){
  local comp block cdb pdb root out t count bytes k i
  source_meta
  comp=$(meta COMPATIBLE); block=$(meta BLOCK_SIZE); cdb=$(meta CDB)
  [[ $comp =~ ^[0-9]+(\.[0-9]+){1,4}$ && $block =~ ^(2048|4096|8192|16384|32768)$ && $cdb =~ ^(YES|NO)$ ]] || die 'Invalid source metadata'
  [[ $(awk -F'|' '$1=="DB_NAME"{print $2}' "$W/metadata/SOURCE.tsv") == "${C[DB_NAME]^^}" ]] || die 'Recollect source: DB_NAME metadata missing or different'
  local old="$W/metadata/DR1.tsv"
  [[ -f $old ]] || die 'Import DR1 metadata first'
  awk -F'|' -v id="${C[DBID]}" -v u="${C[DR1_UNIQUE]^^}" '$1=="DBID"{a++;x=$2} $1=="UNIQUE"{b++;y=$2} $1=="ROLE"{c++;z=$2} END{exit !(a==1&&b==1&&c==1&&x==id&&y==u&&z=="PHYSICAL STANDBY")}' "$old" || die 'DR1 identity mismatch'
  # Derive undo mapping from running primary instances, never DR1 topology.
  for k in 1 2; do
    t=$(awk -F'|' -v t="$k" '$1=="THREAD"&&$2==t{print $3"|"$4}' "$W/metadata/SOURCE.tsv")
    [[ $t =~ ^([1-9][0-9]{0,2})\|([1-9][0-9]{0,11})$ ]] || die "Invalid/missing source thread $k"
    C[UNDO$k]=$(awk -F'|' -v t="$k" '$1=="UNDO"&&$2==t{print toupper($3)}' "$W/metadata/SOURCE.tsv")
    [[ ${C[UNDO$k]} =~ ^[A-Za-z][A-Za-z0-9_]{0,29}$ ]] || die "Missing or invalid undo mapping for thread $k; collect with both primary instances running"
  done
  [[ ${C[UNDO1]} != "${C[UNDO2]}" ]] || die 'Undo tablespaces must differ'
  [[ $(grep -c '^THREAD|' "$W/metadata/SOURCE.tsv") == 2 ]] || die 'Only two source threads supported'
  root="${C[WALLET_BASE]}/${C[TARGET_UNIQUE]}"; pdb=false; [[ $cdb == YES ]] && pdb=true
  out="$D/commands"; mkdir "$out"
  cat > "$out/init.ora" <<EOF
*.db_name='${C[DB_NAME]}'
*.db_unique_name='${C[TARGET_UNIQUE]}'
*.compatible='$comp'
*.db_block_size=$block
*.enable_pluggable_database=$pdb
*.cluster_database=false
*.db_create_file_dest='${C[DATA_DG]}'
*.db_recovery_file_dest='${C[RECO_DG]}'
*.db_recovery_file_dest_size=${C[FRA_GIB]}G
*.db_create_online_log_dest_1='${C[DATA_DG]}'
*.db_create_online_log_dest_2='${C[RECO_DG]}'
*.sga_target=${C[SGA_GIB]}G
*.pga_aggregate_target=${C[PGA_GIB]}G
*.wallet_root='$root'
*.tde_configuration='KEYSTORE_CONFIGURATION=FILE'
*.standby_file_management='AUTO'
*.dg_broker_start=false
*.remote_login_passwordfile='EXCLUSIVE'
EOF
  { echo 'RUN {'; for ((i=1;i<=C[CHANNELS];i++)); do printf "ALLOCATE AUXILIARY CHANNEL c%d DEVICE TYPE SBT_TAPE PARMS 'SBT_LIBRARY=%s,ENV=(%s)';\n" "$i" "${C[SBT_LIBRARY]}" "${C[SBT_ENV]}"; done; printf "DUPLICATE DATABASE '%s' DBID %s FOR STANDBY DORECOVER;\n}\n" "$db" "${C[DBID]}"; } > "$out/duplicate.rman"
  # SQL identity guard for mounted standby stages. Generated commands are not executed.
  guard(){ cat <<EOF
whenever sqlerror exit failure
whenever oserror exit failure
DECLARE n NUMBER;
BEGIN
 SELECT count(*) INTO n FROM v\$database WHERE dbid=${C[DBID]} AND upper(db_unique_name)='${C[TARGET_UNIQUE]^^}' AND database_role='PHYSICAL STANDBY' AND open_mode='MOUNTED';
 IF n<>1 THEN raise_application_error(-20001,'Wrong database identity or open mode'); END IF;
END;
/
EOF
  }
  { guard; cat <<EOF
-- Run only on fresh mounted auxiliary after checking actual file locations.
ALTER SYSTEM SET cluster_database=TRUE SCOPE=SPFILE SID='*';
ALTER SYSTEM SET instance_number=1 SCOPE=SPFILE SID='${C[TARGET_SID]}';
ALTER SYSTEM SET instance_number=2 SCOPE=SPFILE SID='${C[TARGET_SID2]}';
ALTER SYSTEM SET thread=1 SCOPE=SPFILE SID='${C[TARGET_SID]}';
ALTER SYSTEM SET thread=2 SCOPE=SPFILE SID='${C[TARGET_SID2]}';
ALTER SYSTEM SET undo_tablespace='${C[UNDO1]}' SCOPE=SPFILE SID='${C[TARGET_SID]}';
ALTER SYSTEM SET undo_tablespace='${C[UNDO2]}' SCOPE=SPFILE SID='${C[TARGET_SID2]}';
exit
EOF
  } > "$out/rac_parameters.sql"
  { guard; cat <<EOF
-- Fail if existing online or standby groups are not multiplexed; never drop or clear logs.
DECLARE n NUMBER;
BEGIN
 SELECT count(*) INTO n FROM v\$controlfile WHERE upper(name) LIKE '${C[DATA_DG]^^}/%';
 IF n<1 THEN raise_application_error(-20002,'Missing DATA control file'); END IF;
 SELECT count(*) INTO n FROM v\$controlfile WHERE upper(name) LIKE '${C[RECO_DG]^^}/%';
 IF n<1 THEN raise_application_error(-20003,'Missing RECO control file'); END IF;
 SELECT count(*) INTO n FROM (SELECT group#,type FROM v\$logfile GROUP BY group#,type HAVING sum(CASE WHEN upper(member) LIKE '${C[DATA_DG]^^}/%' THEN 1 ELSE 0 END)<1 OR sum(CASE WHEN upper(member) LIKE '${C[RECO_DG]^^}/%' THEN 1 ELSE 0 END)<1);
 IF n>0 THEN raise_application_error(-20004,'Unmultiplexed redo group'); END IF;
END;
/
exit
EOF
  } > "$out/storage_validate.sql"
  { guard; echo 'set serveroutput on'; for t in 1 2; do IFS='|' read -r count bytes <<< "$(awk -F'|' -v t="$t" '$1=="THREAD"&&$2==t{print $3"|"$4}' "$W/metadata/SOURCE.tsv")"; cat <<EOF
-- Thread $t: $((count+1)) groups, minimum $bytes bytes.
DECLARE n NUMBER; bad NUMBER;
BEGIN
 SELECT count(*) INTO bad FROM v\$standby_log WHERE thread#=$t AND bytes<$bytes;
 IF bad>0 THEN raise_application_error(-20005,'Undersized existing SRL; review required'); END IF;
 SELECT count(*) INTO n FROM v\$standby_log WHERE thread#=$t AND bytes>=$bytes;
 FOR i IN 1..greatest(0,$((count+1))-n) LOOP
  EXECUTE IMMEDIATE 'ALTER DATABASE ADD STANDBY LOGFILE THREAD $t (''${C[DATA_DG]}'',''${C[RECO_DG]}'') SIZE $bytes';
 END LOOP;
END;
/
EOF
  done; echo exit; } > "$out/srl.sql"
  cat > "$out/broker_before.dgm" <<EOF
SHOW CONFIGURATION VERBOSE;
SHOW DATABASE VERBOSE '${C[SOURCE_UNIQUE]}';
SHOW DATABASE VERBOSE '${C[DR1_UNIQUE]}';
EOF
  cat > "$out/broker_add.dgm" <<EOF
ADD DATABASE '${C[TARGET_UNIQUE]}' AS CONNECT IDENTIFIER IS '${C[TARGET_ALIAS]}' MAINTAINED AS PHYSICAL;
ENABLE DATABASE '${C[TARGET_UNIQUE]}';
SHOW CONFIGURATION VERBOSE;
VALIDATE DATABASE VERBOSE '${C[TARGET_UNIQUE]}';
EOF
  local spfile="${C[DATA_DG]}/${C[TARGET_UNIQUE]}/spfile${C[TARGET_UNIQUE]}.ora"
  local pwfile="${C[DATA_DG]}/${C[TARGET_UNIQUE]}/orapw${C[TARGET_UNIQUE]}"
  [[ $out =~ ^/[A-Za-z0-9_./-]+$ ]] || die 'Use a package path without spaces or shell metacharacters'
  cat > "$out/auxiliary_start.sql" <<EOF
whenever sqlerror exit failure
whenever oserror exit failure
-- Run only on an independently verified fresh target SID.
STARTUP NOMOUNT PFILE='$out/init.ora';
exit
EOF
  { guard; cat <<EOF
-- Run after duplicate, after verifying fresh ASM alias and actual restored parameters.
CREATE SPFILE='$spfile' FROM MEMORY;
exit
EOF
  } > "$out/create_spfile.sql"
  printf "SPFILE='%s'\n" "$spfile" > "$out/init_rac_pointer.ora"
  cat > "$out/rac_registration.txt" <<EOF
# Review-only. Verify ASM aliases, shared password file and node names before use.
${C[TARGET_HOME]}/bin/srvctl add database -db ${C[TARGET_UNIQUE]} -dbname ${C[DB_NAME]} -oraclehome ${C[TARGET_HOME]} -dbtype RAC -role PHYSICAL_STANDBY -startoption MOUNT -spfile $spfile -pwfile $pwfile
${C[TARGET_HOME]}/bin/srvctl add instance -db ${C[TARGET_UNIQUE]} -instance ${C[TARGET_SID]} -node ${C[NODE1]%%.*}
${C[TARGET_HOME]}/bin/srvctl add instance -db ${C[TARGET_UNIQUE]} -instance ${C[TARGET_SID2]} -node ${C[NODE2]%%.*}
${C[TARGET_HOME]}/bin/srvctl start database -db ${C[TARGET_UNIQUE]} -startoption MOUNT
EOF
  cat > "$out/sequence.txt" <<EOF
REVIEW ONLY — do not run as a batch.
1. Verify fresh target, backup recovery window, compatible RU, all source-specific parameters, shared storage and authorized TDE/password-file provisioning.
2. Review target-only Oracle Net and static listener setup; prepare auxiliary with init.ora and start NOMOUNT.
3. After approved NOMOUNT startup, run ${C[TARGET_HOME]}/bin/rman auxiliary / catalog /@${C[CATALOG_ALIAS]} cmdfile "$out/duplicate.rman" after SBT validation.
4. Verify restored identity and actual control/redo locations; storage_validate.sql.
5. With apply stopped and one mounted instance, review and run srl.sql; repeat storage validation and check counts.
6. Verify fresh ASM alias paths; review create_spfile.sql (FROM MEMORY retains actual restored parameters); restart single instance using init_rac_pointer.ora before rac_parameters.sql. Verify both undo tablespaces and threads.
7. Review shared password file and SPFILE locations; shut down auxiliary before reviewed RAC registration. Mount both instances.
8. Review broker_before.dgm against approved configuration, protection mode, RedoRoutes and existing member health. Only after separate approval use broker_add.dgm.
9. Validate both standbys, redo lag and wallet readiness. No automatic execution or resume in this release.
EOF
  (cd "$out"; sha256sum ./* > "$D/validation.log")
  printf 'Generated command set: %s\nNo Oracle operations executed.\n' "$out" > "$D/execution.log"
  cat "$D/execution.log"
}
