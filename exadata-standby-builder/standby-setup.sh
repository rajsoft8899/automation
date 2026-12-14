#!/usr/bin/env bash
# Sourced by prepare-standby.sh and its packaged copy. No remote logins.
resolve_dr1_settings(){
 local lib wallet_dir alias root hash file
 local -a channels
 if [[ $CF_HANDLE == AUTO ]]; then
  [[ ${SBT_IS_ZDLRA_ONLY:-NO} == YES ]] || die "Set SBT_IS_ZDLRA_ONLY=YES only for exclusive ZDLRA SBT use, or supply CF_HANDLE"
  CF_HANDLE=$(awk -F'|' '$1=="SBYCF"{print $3;exit}' source.txt)
 fi
 [[ $CF_HANDLE =~ ^[a-zA-Z0-9_./:-]+$ && $CF_HANDLE != REPLACE_ME ]] || die "No eligible single-piece standby control file. Set CF_HANDLE explicitly"
 if [[ $RA_LIB == AUTO || $RA_WALLET == AUTO || $RA_SERVICE == AUTO ]]; then
  mapfile -t channels < <(awk -F'|' '$1=="RA" && $2!="" && $3!="" && $4!="" {print $2"|"$3"|"$4}' source.txt | sort -u)
  [[ ${#channels[@]} == 1 ]] || die "Need one unambiguous stored ZDLRA channel or explicit RA_LIB, RA_WALLET and RA_SERVICE"
  IFS='|' read -r lib wallet_dir alias <<< "${channels[0]}"
  if [[ $RA_LIB == AUTO ]]; then
   RA_LIB=$lib
   if [[ $lib == "$SOURCE_HOME/"* ]]; then RA_LIB="$target_home/${lib#"$SOURCE_HOME/"}"; fi
  fi
  if [[ $RA_WALLET == AUTO ]]; then
   RA_WALLET=$wallet_dir
   if [[ $wallet_dir == "$SOURCE_HOME/"* ]]; then RA_WALLET="$target_home/${wallet_dir#"$SOURCE_HOME/"}"; fi
  fi
  if [[ $RA_SERVICE == AUTO ]]; then RA_SERVICE=$alias; fi
 fi
 for root in "$RA_LIB" "$RA_WALLET"; do
  [[ $root =~ ^(/[A-Za-z0-9_.-]+)+$ && $root/ != */../* && $root/ != */./* ]] || die "Invalid RA path"
 done
 [[ $RA_SERVICE =~ ^[A-Za-z0-9_./:-]+$ && $RA_SERVICE != AUTO ]] || die "Invalid credential alias"
 # Only shared, united-mode file wallets can be copied between the clusters.
 if grep -qx 'KEYMODE|ISOLATED' source.txt; then die "Isolated PDB keystores require a separate migration"; fi
 root=$(awk -F'|' '$1=="WALLET" && ($2=="0" || $2=="1") && $3=="AUTOLOGIN" && ($4=="OPEN" || $4=="OPEN_UNKNOWN_MASTER_KEY_STATUS"){print $5}' source.txt)
 root=${root%/}
 [[ $root =~ ^(/[A-Za-z0-9_.-]+)+$ && $(realpath "$root") == "$root" ]] || die "Expected an accessible standard auto-login DR1 wallet"
 for file in ewallet.p12 cwallet.sso; do
  [[ -f $root/$file && -s $root/$file && ! -L $root/$file ]] || die "Missing DR1 TDE file $file"
  hash=$(sha256sum < "$root/$file")
  printf 'TDEHASH|%s|%s\n' "$file" "${hash%% *}" >> source.txt
 done
 echo "Selected standby control file: $CF_HANDLE"
}
asm_local(){
 ORACLE_HOME="$GRID_HOME" ORACLE_SID="$ASM_SID" LD_LIBRARY_PATH="$GRID_HOME/lib" "$GRID_HOME/bin/asmcmd" "$@"
}
target_cluster(){
 local reserved
 "$ORACLE_HOME/bin/srvctl" config database > registered.txt
 for reserved in "$NEW_UNIQUE" "$PRIMARY_UNIQUE" "$SOURCE_UNIQUE"; do
  if grep -ixFq "$reserved" registered.txt; then die "Target cluster already hosts $reserved"; fi
 done
}
verify_tde(){
 local item want got
 for item in ewallet.p12 cwallet.sso; do
  want=$(awk -F'|' -v item="$item" '$1=="TDEHASH" && $2==item{print $3}' "$snapshot/source.txt")
  [[ -f $1/$item && ! -L $1/$item && -s $1/$item ]] || die "Missing regular TDE file $item"
  got=$(sha256sum < "$1/$item")
  [[ $want =~ ^[a-f0-9]{64}$ && ${got%% *} == "$want" ]] || die "DR1 TDE checksum mismatch: $item"
 done
}
install_new(){
 local src=$1 dst=$2 tmp
 [[ -f $src && ! -L $src && -s $src ]] || die "Missing input $src"
 if [[ -e $dst || -L $dst ]]; then
  [[ -f $dst && ! -L $dst ]] && cmp -s "$src" "$dst" || die "Refusing to replace $dst"
  return
 fi
 tmp=$(mktemp "$(dirname "$dst")/.standby.XXXXXXXX")
 install -m 600 -- "$src" "$tmp"
 cmp -s "$src" "$tmp" && ln -- "$tmp" "$dst" || die "Could not publish $dst"
 unlink "$tmp"
}
stage_credentials(){
 local input=$1 existing
 target_cluster
 [[ ! -e $base/restored ]] || die "Refusing staging after a completed restore"
 for existing in "$ORACLE_HOME/dbs/"{spfile$ORACLE_SID.ora,init$ORACLE_SID.ora,spfile.ora}; do
  [[ ! -e $existing && ! -L $existing ]] || die "Existing initialization file $existing"
 done
 [[ $input == /* && $(realpath "$input") == "$input" && -O $input && $(stat -c %a "$input") == 700 ]] || die "Use an absolute, Oracle-owned mode 700 input directory"
 [[ $(findmnt -rn -M /u05 -o FSTYPE) == acfs && $(realpath -m "$wallet/tde") == "$wallet/tde" ]] || die "Check /u05 ACFS and wallet path"
 verify_tde "$input"
 [[ -s $input/orapw && -f $input/orapw && ! -L $input/orapw ]] || die "Supply matching password file as orapw"
 mkdir -p "$wallet/tde"
 [[ $(findmnt -rn -T "$wallet/tde" -o TARGET) == /u05 && -O $wallet/tde && $(stat -c %a "$wallet/tde") == 700 ]] || die "Check protected ACFS directory"
 install_new "$input/ewallet.p12" "$wallet/tde/ewallet.p12"
 install_new "$input/cwallet.sso" "$wallet/tde/cwallet.sso"
 install_new "$input/orapw" "$ORACLE_HOME/dbs/orapw$ORACLE_SID"
 verify_tde "$wallet/tde"
 echo "Staged matching TDE wallet and local password file. Keep the ZDLRA credential wallet separate."
}
configure_rac(){
 local sp="$DATA/$NEW_UNIQUE/spfile$NEW_UNIQUE.ora" pw="$DATA/$NEW_UNIQUE/orapw$NEW_UNIQUE"
 local srv="$ORACLE_HOME/bin/srvctl" dir="$DATA/$NEW_UNIQUE" cfg
 check_marker
 target_cluster
 [[ -x $srv && -x $GRID_HOME/bin/asmcmd && -s $previous/rac.ora.review ]] || die "Missing RAC prerequisites"
 [[ $previous =~ ^/[a-zA-Z0-9_./-]+$ && -f $previous/rac.sha && ! -L $previous/rac.ora.review ]] || die "Invalid restore directory"
 (cd "$previous" && sha256sum -c rac.sha)
 [[ ! -e $ORACLE_HOME/dbs/spfile$ORACLE_SID.ora.pre-rac && ! -L $ORACLE_HOME/dbs/spfile$ORACLE_SID.ora.pre-rac ]] || die "Previous bootstrap file exists"
 [[ ! -e $previous/rac.started ]] || die "RAC transition already attempted. Inspect logs and resources before manual recovery."
 asm_local ls "$dir/" > asm-existing.txt
 if awk -v sp="${sp##*/}" -v pw="${pw##*/}" '{for(i=1;i<=NF;i++) if(toupper($i)==toupper(sp)||toupper($i)==toupper(pw)) found=1} END {exit !found}' asm-existing.txt; then die "ASM alias already exists"; fi
 verify_restore_sql | sql
 sql <<SQL > inherited-members.txt
$guard
select member from v\$logfile;
SQL
 local member
 while IFS= read -r member; do
  [[ -n $member ]] || continue
  [[ $member =~ ^\+[A-Za-z0-9_./-]+$ ]] || die "Unexpected ASM path"
  asm_local ls "$member" > member-check
  [[ -s member-check ]] || die "Missing ASM member $member"
 done < inherited-members.txt
 # Only add missing standby groups. Never drop, clear or reuse a log.
 add_srl_sql | sql
 printf '%s\n' "$run" > "$previous/rac.started"
 asm_local pwcopy "$ORACLE_HOME/dbs/orapw$ORACLE_SID" "$pw"
 asm_local ls "$pw"
 sql <<SQL
$guard
create spfile='$sp' from pfile='$previous/rac.ora.review';
SQL
 asm_local ls "$sp"
 sql <<SQL
$guard
shutdown immediate
SQL
 # Preserve the temporary SPFILE for recovery. Never start the peer.
 cfg="$ORACLE_HOME/dbs/spfile$ORACLE_SID.ora"
 [[ -f $cfg && ! -L $cfg && ! -e $cfg.pre-rac ]] || die "Review local SPFILE"
 mv -n -- "$cfg" "$cfg.pre-rac"
 [[ ! -e $cfg ]] || die "Local SPFILE still present"
 "$srv" add database -db "$NEW_UNIQUE" -dbname "$db" -oraclehome "$ORACLE_HOME" -dbtype RAC -role PHYSICAL_STANDBY -startoption MOUNT -policy MANUAL -spfile "$sp" -pwfile "$pw" -acfspath /u05
 "$srv" add instance -db "$NEW_UNIQUE" -instance "$ORACLE_SID" -node "$ACTIVE_NODE"
 "$srv" add instance -db "$NEW_UNIQUE" -instance "$PEER_SID" -node "$PEER_NODE"
 "$srv" start instance -db "$NEW_UNIQUE" -instance "$ORACLE_SID" -startoption MOUNT
 verify_layout
 echo "RAC mounted. Run finish for the final local checks."
}

# Shared SQL for the automated run and the manual runbook.
set_standby_guard(){
guard="declare n number;
begin
select count(*) into n from v\$database where dbid=$EXPECTED_DBID and upper(db_unique_name)='${NEW_UNIQUE^^}' and database_role='PHYSICAL STANDBY' and open_mode='MOUNTED';
if n<>1 then raise_application_error(-20001,'Unexpected target'); end if;
select count(*) into n from v\$instance where upper(instance_name)='${ORACLE_SID^^}';
if n<>1 then raise_application_error(-20011,'Wrong local instance'); end if;
end;
/"
}
verify_rac_sql(){
 cat <<SQL
$guard
declare n number;
begin
 select count(*) into n from gv\$instance;
 if n<>1 then raise_application_error(-20201,'Expected one running standby RAC instance'); end if;
 select count(*) into n from v\$instance where upper(instance_name)='${ORACLE_SID^^}' and parallel='YES';
 if n<>1 then raise_application_error(-20202,'Wrong SID or RAC disabled'); end if;
 select count(*) into n from v\$parameter where (name='cluster_database' and value='TRUE')
 or (name='spfile' and substr(value,1,1)='+');
 if n<>2 then raise_application_error(-20203,'Require RAC with shared ASM SPFILE'); end if;
end;
/
SQL
}
verify_storage_sql(){
 cat <<SQL
$guard
select name,status from v\$controlfile;
select group#,type,status,member from v\$logfile order by group#;
select thread#,count(*),min(bytes) from v\$standby_log group by thread#;
select con_id,status,wallet_type,wrl_parameter from v\$encryption_wallet;
declare
 n number;
 m number;
begin
 select count(*) into n from v\$controlfile;
 select count(distinct upper(substr(name,1,instr(name,'/')-1))) into m from v\$controlfile
 where upper(regexp_substr(name,'[^/]+',1,2))=upper('$NEW_UNIQUE')
 and upper(substr(name,1,instr(name,'/')-1)) in ('$DATA','$FRA') and status is null;
 if n<>2 or m<>2 then raise_application_error(-20101,'Control files must span DATA and RECO'); end if;
 select count(*) into n from v\$datafile_header where error is not null or name is null or instr(upper(name),upper('$DATA/$NEW_UNIQUE/'))<>1;
 if n>0 then raise_application_error(-20102,'Check restored datafiles'); end if;
 select count(*) into n from v\$encryption_wallet where con_id in (0,1) and status in ('OPEN','OPEN_UNKNOWN_MASTER_KEY_STATUS') and wallet_type='AUTOLOGIN';
 if n=0 then raise_application_error(-20103,'Check root TDE auto-login'); end if;
 select count(distinct thread#) into n from v\$log where thread#>0;
 if n<>2 then raise_application_error(-20104,'Expected two online threads'); end if;
 for t in (select thread# th,count(*) cnt,max(bytes) sz from v\$log group by thread#) loop
  select count(*) into n from v\$standby_log where thread#=t.th and bytes>=t.sz;
  if n<t.cnt+1 then raise_application_error(-20105,'Insufficient standby logs for thread '||t.th); end if;
 end loop;
 for g in (select group# id,'ONLINE' typ from v\$log union all select group#,'STANDBY' from v\$standby_log) loop
  select count(*),count(distinct case when status is null and
   (instr(upper(member),upper('$DATA/$NEW_UNIQUE/'))=1 or instr(upper(member),upper('$FRA/$NEW_UNIQUE/'))=1)
   then upper(substr(member,1,instr(member,'/')-1)) end)
   into n,m from v\$logfile where group#=g.id and type=g.typ;
  if n<>2 or m<>2 then raise_application_error(-20106,'Check both ASM members for group '||g.id); end if;
 end loop;
end;
/
SQL
}
verify_restore_sql(){
 cat <<SQL
$guard
declare n number;
begin
 select count(*) into n from v\$parameter where (name='cluster_database' and value='FALSE')
 or (name='spfile' and value='$ORACLE_HOME/dbs/spfile$ORACLE_SID.ora')
 or (name='standby_file_management' and value='MANUAL');
 if n<>3 then raise_application_error(-20211,'Expected exclusive restore instance'); end if;
 select count(*) into n from v\$logfile where status is not null or
   (instr(upper(member),upper('$DATA/$NEW_UNIQUE/'))<>1 and instr(upper(member),upper('$FRA/$NEW_UNIQUE/'))<>1);
 if n<>0 then raise_application_error(-20216,'Review inherited log members'); end if;
 select count(*) into n from v\$managed_standby where process like 'MRP%';
 if n<>0 then raise_application_error(-20212,'Recovery already active'); end if;
 select count(*) into n from v\$datafile_header where error is not null or name is null or instr(upper(name),upper('$DATA/$NEW_UNIQUE/'))<>1;
 if n<>0 then raise_application_error(-20213,'Review datafile paths'); end if;
 select count(distinct upper(regexp_substr(name,'[^/]+',1,1))) into n from v\$controlfile
 where instr(upper(name),upper('$DATA/$NEW_UNIQUE/'))=1 or instr(upper(name),upper('$FRA/$NEW_UNIQUE/'))=1;
 if n<>2 then raise_application_error(-20214,'Review control files'); end if;
 for g in (select group# id from v\$log union all select group# from v\$standby_log) loop
  select count(distinct upper(regexp_substr(member,'[^/]+',1,1))) into n from v\$logfile where group#=g.id and status is null
    and (instr(upper(member),upper('$DATA/$NEW_UNIQUE/'))=1 or instr(upper(member),upper('$FRA/$NEW_UNIQUE/'))=1);
  if n<>2 then raise_application_error(-20215,'Reconcile inherited redo group '||g.id||' before RAC'); end if;
 end loop;
end;
/
SQL
}
add_srl_sql(){
 cat <<SQL
$guard
declare n number;
begin
 for t in (select thread# th,count(*)+1 needed,max(bytes) sz,max(blocksize) bs from v\$log group by thread#) loop
  select count(*) into n from v\$standby_log where thread#=t.th and bytes>=t.sz and blocksize=t.bs;
  for i in 1..(t.needed-n) loop
   execute immediate 'alter database add standby logfile thread '||t.th||' (''$DATA'',''$FRA'') size '||t.sz||' blocksize '||t.bs;
  end loop;
 end loop;
end;
/
SQL
}

# Resolve mounted ASM namespaces before RMAN can switch an OMF name.
check_asm_roots(){
 local name
 for name in "$PRIMARY_UNIQUE" "$SOURCE_UNIQUE" "$NEW_UNIQUE"; do
  if awk -v n="$name/" '{for(i=1;i<=NF;i++) if(toupper($i)==toupper(n)) found=1} END {exit !found}' data-root.txt reco-root.txt; then
   die "Reserved database directory visible on target: $name"
  fi
 done
}
check_inherited_paths(){
 local dg dbdir rest
 awk -F'|' '$1=="FILE"{print $2}' mounted | sort -u > inherited-paths.txt
 [[ -s inherited-paths.txt ]] || die "No control file paths"
 while IFS=/ read -r dg dbdir rest; do
  [[ $dg =~ ^\+[a-zA-Z0-9_]+$ && $dbdir =~ ^[a-zA-Z0-9_]+$ && -n $rest ]] || die "Review non-OMF source path $dg/$dbdir"
  if [[ ${dbdir^^} == "${NEW_UNIQUE^^}" ]]; then die "Source path already uses target unique name"; fi
  if awk -v g="${dg#+}/" '$1=="MOUNTED" && toupper($NF)==toupper(g) {ok=1} END{exit !ok}' disk-groups.txt; then
   if [[ ! -s "root-${dg#+}.txt" ]]; then asm_local ls "$dg/" > "root-${dg#+}.txt"; fi
   if awk -v n="$dbdir/" '{for(i=1;i<=NF;i++) if(toupper($i)==toupper(n)) found=1} END{exit !found}' "root-${dg#+}.txt"; then
    die "Inherited ASM directory visible on DR2: $dg/$dbdir. Stop and verify isolation"
   fi
  fi
 done < inherited-paths.txt
}
capacity_report(){
 local data_mb redo_mb reco_mb value dg need
 read -r data_mb redo_mb < <(awk -F'|' '
  $1=="DF" {d+=$4}
  $1=="TF" {d+=$3}
  $1=="ORL" {r+=(2*$3+1)*$4}
  END{printf "%.0f %.0f\n",int((d+1048575)/1048576),int((r+1048575)/1048576)}' source.txt)
 reco_mb=$(( FRA_GB * 1024 + redo_mb ))
 for dg in "$DATA" "$FRA"; do
  if [[ $dg == "$DATA" ]]; then need=$((data_mb+redo_mb)); else need=$reco_mb; fi
  value=$(awk -v g="${dg#+}/" '{for(i=1;i<=NF;i++) if(toupper($i)=="USABLE_FILE_MB") c=i}
   $1=="MOUNTED" && toupper($NF)==g && c{print $c}' disk-groups.txt)
  echo "$dg estimated allocation $need MiB; reported usable ${value:-UNKNOWN} MiB"
  if [[ $value =~ ^-?[0-9]+$ ]] && (( value < need )); then die "Insufficient reported usable space in $dg"; fi
 done
 echo "Allow extra capacity for controls, metadata, growth and any additional groups. Verify unknown figures independently."
}
inspect_restored(){
 sql <<SQL
$guard
select name,status from v\$controlfile;
select con_id,status,wallet_type,wrl_parameter from v\$encryption_wallet;
select file#,name,error from v\$datafile_header where error is not null or instr(upper(name),upper('$DATA/$NEW_UNIQUE/'))<>1;
select file#,name from v\$tempfile;
select type,group#,status,member from v\$logfile order by type,group#;
select o.thread#, o.cnt+1 required, o.sz required_bytes,
 (select count(*) from v\$standby_log s where s.thread#=o.thread# and s.bytes>=o.sz) sized_groups
from (select thread#,count(*) cnt,max(bytes) sz from v\$log group by thread#) o;
select * from v\$archive_gap;
select min(checkpoint_change#) oldest_file_scn from v\$datafile_header;
SQL
 echo "Review all paths, headers, key coverage and both threads. Output is diagnostic only."
}
archive_range(){
 local thread=$1 first=$2 last=$3 action=$4 suffix ticket
 [[ $thread =~ ^[1-9][0-9]{0,3}$ && $first =~ ^[1-9][0-9]{0,9}$ && $last =~ ^[1-9][0-9]{0,9}$ ]] || die "Expected thread, first and last sequence"
 (( last >= first && last <= 4294967295 )) || die "Invalid inclusive sequence range"
 check_marker
 [[ -f $base/verified && $(cat "$base/verified") == "$previous" ]] || die "Finish must pass before archive restore"
 grep -q "^ORL|$thread|" "$previous/source-orl" || die "Thread absent from DR1"
 ticket="$previous/archive-$thread-$first-$last.preview"
 case $action in
  preview) suffix=' preview' ;;
  RESTORE-LOGS) [[ -s $ticket ]] || die "Preview this exact range first"; suffix='' ;;
  *) die "Use archives THREAD FIRST LAST preview or RESTORE-LOGS" ;;
 esac
 sql <<SQL
$guard
declare n number;
begin
 select count(*) into n from v\$managed_standby where process like 'MRP%';
 if n<>0 then raise_application_error(-20220,'Restore archives before starting apply'); end if;
end;
/
select space_limit,space_used,space_reclaimable from v\$recovery_file_dest;
SQL
 {
  echo 'run {'
  grep '^allocate channel ' "$previous/restore.rman"
  echo "restore archivelog from sequence $first until sequence $last thread $thread$suffix;"
  echo '}'
  echo 'exit;'
 } > archives.rman
 grep '^allocate channel ' "$previous/restore.rman" | cmp - <(grep '^allocate channel ' "$tool_dir/generated/restore.rman") || die "Channel configuration changed"
 rman target / nocatalog cmdfile=archives.rman
 if [[ $action == preview ]]; then printf '%s\n' "$run" > "$ticket"; fi
 echo "Review $run/engine.log for completeness. A successful RMAN exit does not prove every sequence exists."
}
