#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
die(){ echo "STOP: $*" >&2; exit 1; }
tool_dir=$(cd "$(dirname "$0")" && pwd)
# Linux Bash 4.4+ and standard GNU tools. Keep standby-site.sh beside this file.
# Edit standby-site.sh. As oracle on the active DR1 node run bash prepare-standby.sh collect
# Transfer the printed private archive to the target using a trusted channel.
# Extract into a clean private directory. Run bash build-standby.sh help inside the kit.
# Collect reads DR1 locally. No remote login or primary SQL execution.
engine=$(realpath "$0")
source "$tool_dir/standby-setup.sh"
mode=${1:-plan}
case $mode in collect|stage|plan|build|rac|finish|apply|status) ;; *) die "collect | stage | plan | build | rac | finish | apply | status";; esac
fingerprint=$(sha256sum < "${2:-$tool_dir/standby-site.sh}")
source "${2:-$tool_dir/standby-site.sh}"
unset TWO_TASK LOCAL ORACLE_PDB_SID SQLPATH ORACLE_PATH ORACLE_UNQNAME
export ORACLE_HOME ORACLE_SID PATH="$ORACLE_HOME/bin:/usr/bin:/bin" LD_LIBRARY_PATH="$ORACLE_HOME/lib"
export LC_ALL=C NLS_LANG=AMERICAN_AMERICA.AL32UTF8
[[ $ACTIVE_NODE =~ ^[a-zA-Z0-9_.-]+$ && $PEER_NODE =~ ^[a-zA-Z0-9_.-]+$ && $ACTIVE_NODE != "$PEER_NODE" && ${PEER_SID^^} != ${ORACLE_SID^^} ]] || die "Check RAC mapping"
for v in "$PEER_SID" "$SOURCE_SID" "$SOURCE_UNIQUE" "$ORACLE_SID" "$NEW_UNIQUE" "$PRIMARY_TNS" "$PRIMARY_UNIQUE" "$DR2_TNS"; do
 [[ $v =~ ^[A-Za-z][A-Za-z0-9_]{0,29}$ ]] || die "Invalid identifier $v"
done
[[ ( $mode == collect && $EXPECTED_DBID == AUTO ) || $EXPECTED_DBID =~ ^[1-9][0-9]*$ ]] || die "Invalid DBID"
[[ ${SOURCE_UNIQUE^^} != ${NEW_UNIQUE^^} && ${PRIMARY_TNS^^} != ${DR2_TNS^^} ]] || die "Duplicate identity"
for key in SOURCE_HOME ORACLE_HOME RA_LIB RA_WALLET; do
 p=${!key}
 if [[ $mode == collect && $p == AUTO && $key == RA_* ]]; then continue; fi
 [[ $p =~ ^(/[A-Za-z0-9_.-]+)+$ && $p/ != */../* && $p/ != */./* ]] || die "Unsafe path $p"
done
[[ $DATA =~ ^\+[A-Z][A-Z0-9_]*$ && $FRA =~ ^\+[A-Z][A-Z0-9_]*$ && $DATA != "$FRA" ]] || die "Two different ASM groups required"
header='whenever oserror exit failure
whenever sqlerror exit failure
set define off
set pages 0 feedback off heading off verify off echo off lines 32767 trimspool on tab off'
check_rac(){
 local prefix=$1
 awk -v db="$2" -v active="$3" -v peer="${4:-}" -v host="${5:-}" -v other="${6:-}" '
 function clean(x){sub(/^[ \t]+/,"",x);sub(/[ \t\r]+$/,"",x);return toupper(x)}
 function fail(){print "Unexpected RAC configuration or placement; inspect SRVCTL reports" > "/dev/stderr";exit 1}
 NR==FNR {
   pos=index($0,":")
   if(pos){k=clean(substr($0,1,pos-1));if(k=="DATABASE TYPE") k="TYPE";v[k]=clean(substr($0,pos+1));seen[k]++}
   next
 }
 toupper($1)=="INSTANCE" {
   if(toupper($3)=="IS" && toupper($4)=="RUNNING" && toupper($5)=="ON" && toupper($6)=="NODE" && NF==7){
    running++;live=clean($2);node=clean($7)
   } else if(toupper($3)=="IS" && toupper($4)=="NOT" && toupper($5)=="RUNNING"){
    offline++;idle=clean($2)
   } else bad=1
 }
 END {
   if(bad || running!=1 || offline!=1 || live!=toupper(active) || idle==live || idle!~/^[A-Z][A-Z0-9_]*$/) fail()
   if(seen["DATABASE UNIQUE NAME"]!=1 || seen["DATABASE INSTANCES"]!=1 || seen["CONFIGURED NODES"]!=1 || seen["TYPE"]!=1 || seen["DATABASE ROLE"]!=1) fail()
   if(v["DATABASE UNIQUE NAME"]!=toupper(db) || v["TYPE"]!="RAC" || v["DATABASE ROLE"]!="PHYSICAL_STANDBY") fail()
   if(split(v["DATABASE INSTANCES"],a,",")!=2 || split(v["CONFIGURED NODES"],b,",")!=2) fail()
   for(i=1;i<=2;i++){inst[clean(a[i])]=1;nodes[clean(b[i])]=1}
   if(!inst[live] || !inst[idle] || !nodes[node] || clean(b[1])==clean(b[2]) || !clean(b[1]) || !clean(b[2])) fail()
   if(peer!="" && (idle!=toupper(peer) || node!=toupper(host) || !nodes[toupper(other)] || node==toupper(other))) fail()
   print idle
 }' "$prefix.config" "$prefix.status"
}
snapshot=$(realpath -m "${3:-$tool_dir/snapshot}")
[[ $TARGET_HOST =~ ^[A-Za-z0-9.-]+$ && $SOURCE_HOST != "$TARGET_HOST" ]] || die "Use a separate target FQDN"
[[ $TARGET_ADMIN =~ ^(/[A-Za-z0-9_-]+)+$ && $GRID_HOME =~ ^(/[A-Za-z0-9_.-]+)+$ && $ASM_SID =~ ^\+ASM[0-9]+$ ]] || die "Check admin path and Grid settings"

if [[ $mode == collect ]]; then
 [[ $(id -u) != 0 && $(hostname -f) == "$SOURCE_HOST" ]] || die "Run as Oracle owner on active DR1 node"
 target_home=$ORACLE_HOME; target_sid=$ORACLE_SID
 export ORACLE_HOME="$SOURCE_HOME" ORACLE_SID="$SOURCE_SID" LD_LIBRARY_PATH="$SOURCE_HOME/lib" PATH="$SOURCE_HOME/bin:/usr/bin:/bin"
 [[ $CF_HANDLE != REPLACE_ME && -n $CF_HANDLE ]] || die "Supply the ZDLRA standby control file handle"
 bundle=$(mktemp -d "$tool_dir/DR2-$NEW_UNIQUE.XXXXXXXX")
 snapshot="$bundle/snapshot"
 mkdir "$snapshot"
 cd "$snapshot"
 "$SOURCE_HOME/bin/sqlplus" -L -s / as sysdba > source.txt <<SQL
$header
declare n number;
begin
 select count(*) into n from v\$database d cross join v\$instance i
 where d.database_role='PHYSICAL STANDBY' and upper(d.db_unique_name)='${SOURCE_UNIQUE^^}'
 and upper(i.instance_name)='${SOURCE_SID^^}';
 if n<>1 then raise_application_error(-20010,'Discovery requires configured DR1 physical standby'); end if;
end;
/
select 'ID|'||dbid||'|'||name||'|'||upper(db_unique_name)||'|'||database_role||'|'||cdb||'|'||resetlogs_change# from v\$database;
select 'RUNNING|'||instance_name||'|'||host_name||'|'||instance_number from gv\$instance;
select 'RACPARAM|'||sid||'|'||name||'|'||value from v\$spparameter where isspecified='TRUE' and name in ('instance_number','thread','undo_tablespace');
select 'VERSION|'||version_full from v\$instance;
select 'P|'||name||'|'||value from v\$parameter where name in
('cluster_database','dg_broker_start','compatible','db_block_size','db_files','processes','sga_target','sga_max_size','pga_aggregate_target','pga_aggregate_limit','memory_target','memory_max_target','undo_tablespace','remote_login_passwordfile','db_domain','log_archive_config','db_cache_size','shared_pool_size','large_pool_size','java_pool_size','streams_pool_size','use_large_pages','open_cursors','audit_trail','parallel_max_servers','undo_retention','enable_pluggable_database');
select 'DF|'||file#||'|'||creation_change#||'|'||bytes from v\$datafile;
select 'TF|'||file#||'|'||bytes from v\$tempfile;
select 'RECOVERY|'||current_scn||'|'||controlfile_change# from v\$database;
select 'APPLIED|'||thread#||'|'||max(sequence#) from v\$archived_log where applied='YES' and resetlogs_change#=(select resetlogs_change# from v\$database) group by thread#;
select 'GAP|'||thread#||'|'||low_sequence#||'|'||high_sequence# from v\$archive_gap;
select 'FILE|'||name from v\$datafile union all select 'FILE|'||member from v\$logfile union all select 'FILE|'||name from v\$tempfile;
select 'DEST|'||dest_id||'|'||status||'|'||db_unique_name from v\$archive_dest where status<>'INACTIVE';
select 'ORL|'||thread#||'|'||count(*)||'|'||max(bytes) from v\$log group by thread#;
select 'SRL|'||thread#||'|'||count(*)||'|'||min(bytes) from v\$standby_log group by thread#;
select 'CONTROL|'||name from v\$controlfile;
select 'MEMBER|'||group#||'|'||type||'|'||member from v\$logfile;
select 'ONLINE|'||thread#||'|'||group#||'|'||bytes||'|'||blocksize from v\$log;
select 'STANDBY|'||thread#||'|'||group#||'|'||bytes||'|'||blocksize from v\$standby_log;
select distinct 'KEYMODE|'||keystore_mode from v\$encryption_wallet;
select 'RA|'||
 regexp_substr(value,'SBT_LIBRARY[[:space:]]*=[[:space:]]*(/[[:alnum:]_./-]+)',1,1,'i',1)||'|'||
 regexp_substr(value,'location=file:(/[[:alnum:]_./-]+)',1,1,'i',1)||'|'||
 regexp_substr(value,'credential_alias[[:space:]]*=[[:space:]]*([[:alnum:]_./:-]+)',1,1,'i',1)
 from v\$rman_configuration where upper(name) like '%CHANNEL%' and upper(value) like '%RA_WALLET%';
select 'SBYCF|'||to_char(p.completion_time,'YYYYMMDDHH24MISS')||'|'||p.handle
 from v\$backup_piece p join v\$backup_set b on b.set_stamp=p.set_stamp and b.set_count=p.set_count
 where b.controlfile_included='SBY' and b.pieces=1 and p.status='A' and p.deleted='NO'
 and p.device_type like 'SBT%' and p.handle is not null and p.completion_time is not null
 and exists (select 1 from v\$backup_datafile d where d.set_stamp=b.set_stamp and d.set_count=b.set_count
 and d.file#=0 and d.resetlogs_change#=(select resetlogs_change# from v\$database))
 order by p.completion_time desc,p.recid desc fetch first 10 rows only;
select 'WALLET|'||con_id||'|'||wallet_type||'|'||status||'|'||wrl_parameter from v\$encryption_wallet;
select 'STORAGE|'||name||'|'||value from v\$parameter where name in ('wallet_root','tde_configuration','db_create_file_dest','db_recovery_file_dest','db_recovery_file_dest_size','spfile');
select 'BYTES|'||sum(bytes) from v\$datafile;
prompt DONE
exit success
SQL
 sed -i 's/[[:space:]]*$//' source.txt
 grep -qx DONE source.txt || die "Incomplete discovery"
 ! grep -Eq 'ORA-|SP2-' source.txt || die "Discovery failed"
 grep -Fq "|PHYSICAL STANDBY|" source.txt || die "Wrong role"
 if [[ $EXPECTED_DBID == AUTO ]]; then EXPECTED_DBID=$(awk -F'|' '$1=="ID"{print $2}' source.txt); fi
 [[ $EXPECTED_DBID =~ ^[1-9][0-9]*$ ]] || die "Invalid discovered DBID"
 grep -q "^ID|$EXPECTED_DBID|" source.txt || die "Wrong DBID"
 for op in config status; do
  "$SOURCE_HOME/bin/srvctl" "$op" database -db "$SOURCE_UNIQUE" > "dr1.$op"
 done
 check_rac dr1 "$SOURCE_UNIQUE" "$SOURCE_SID"
 resolve_dr1_settings
 sha256sum source.txt dr1.config dr1.status > collected.sha256
 cp "$engine" "$bundle/standby-engine.sh"
 cp "$tool_dir/standby-setup.sh" "$bundle/"
 ORACLE_HOME=$target_home; ORACLE_SID=$target_sid
 export PATH=/usr/bin:/bin
 unset LD_LIBRARY_PATH
 # Export only known settings as literal Bash values. No profiles or secrets.
 for name in TARGET_HOST ACTIVE_NODE PEER_NODE PEER_SID SOURCE_HOST SOURCE_HOME SOURCE_SID SOURCE_UNIQUE ORACLE_HOME ORACLE_SID NEW_UNIQUE EXPECTED_DBID DATA FRA GRID_HOME ASM_SID FRA_GB PRIMARY_UNIQUE PRIMARY_TNS PRIMARY_DEST DR2_TNS RA_LIB RA_WALLET RA_SERVICE CF_HANDLE CHANNELS TARGET_ADMIN; do
  printf '%s=%q\n' "$name" "${!name}"
 done > "$bundle/standby-site.sh"
 fingerprint=$(sha256sum < "$bundle/standby-site.sh")
 mode=generate
fi
wallet="/u05/wallets/$NEW_UNIQUE"
if [[ $mode != status && $mode != generate && $mode != stage ]]; then
 [[ $(findmnt -rn -M /u05 -o FSTYPE) == acfs && $(findmnt -rn -T "$wallet/tde" -o TARGET) == /u05 && $(realpath "$wallet/tde") == "$wallet/tde" ]] || die "Expected ACFS wallet under /u05"
 for file in ewallet.p12 cwallet.sso; do
  [[ -r $wallet/tde/$file && -s $wallet/tde/$file && ! -L $wallet/tde/$file ]] || die "Provision TDE wallet first"
 done
 if [[ $mode == build || $mode == plan || $mode == rac ]]; then verify_tde "$wallet/tde"; fi
fi
[[ $RA_SERVICE =~ ^[a-zA-Z0-9_./:-]+$ && $CF_HANDLE =~ ^[a-zA-Z0-9_./:-]+$ && $CHANNELS =~ ^([1-9]|1[0-6])$ && $FRA_GB =~ ^[1-9][0-9]*$ ]] || die "Check RA and sizing"
if [[ $mode == generate ]]; then
 run="$bundle/generated"
 mkdir "$run"
else
[[ $(hostname -f) == "$TARGET_HOST" && $(id -u) != 0 ]] || die "Wrong host or root"
base="$HOME/.dr2-$ORACLE_SID"
mkdir -p "$base"
exec 9>"$base/lock"
flock -n 9 || die "Already running"
run=$(mktemp -d "$base/run.XXXXXXXX")
fi
echo "Artifacts: $run"
cd "$run"
if [[ $mode != generate ]]; then exec > >(tee -a engine.log) 2>&1; fi

sql(){ { echo "$header"; cat; echo 'exit success'; } | sqlplus -L -s / as sysdba; }
guard="declare n number;
begin
select count(*) into n from v\$database where dbid=$EXPECTED_DBID and upper(db_unique_name)='${NEW_UNIQUE^^}' and database_role='PHYSICAL STANDBY' and open_mode='MOUNTED';
if n<>1 then raise_application_error(-20001,'Unexpected target'); end if;
select count(*) into n from v\$instance where upper(instance_name)='${ORACLE_SID^^}';
if n<>1 then raise_application_error(-20011,'Wrong local instance'); end if;
end;
/"
check_target_rac(){
 "$ORACLE_HOME/bin/srvctl" config database -db "$NEW_UNIQUE" > target.config
 "$ORACLE_HOME/bin/srvctl" status database -db "$NEW_UNIQUE" > target.status
 cat target.status
 check_rac target "$NEW_UNIQUE" "$ORACLE_SID" "$PEER_SID" "$ACTIVE_NODE" "$PEER_NODE" > target.peer
}
verify_layout(){
 check_target_rac
 sql <<SQL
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
 sql <<SQL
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
 sql <<SQL > asm-files
$guard
select name from v\$controlfile union all select member from v\$logfile;
SQL
 sql <<SQL | sed '/^$/d;s/[[:space:]]*$//' | sort > target-orl
select 'ORL|'||thread#||'|'||count(*)||'|'||max(bytes) from v\$log group by thread#;
SQL
 cmp "$previous/source-orl" target-orl || die "Thread IDs, counts or sizes differ from DR1"
 [[ -s asm-files ]] || die "Empty ASM inventory"
 local f
 while IFS= read -r f; do
  [[ -n $f ]] || continue
  [[ $f =~ ^\+[A-Za-z0-9_./-]+$ ]] || die "Unexpected ASM name $f"
  ORACLE_HOME="$GRID_HOME" ORACLE_SID="$ASM_SID" LD_LIBRARY_PATH="$GRID_HOME/lib" "$GRID_HOME/bin/asmcmd" ls "$f" > asm-check || die "Missing ASM file $f"
  [[ -s asm-check ]] || die "Empty ASM result $f"
 done < asm-files
}
check_marker(){
 previous=""
 previous=$(cat "$base/restored")
 [[ $previous == "$base"/run.* && $(cat "$previous/config.sha") == "$fingerprint" ]] || die "Missing restore or changed configuration"
 cmp "$previous/collected.sha256" "$snapshot/collected.sha256" || die "Use original build snapshot"
 [[ $mode == apply ]] || cmp "$previous/source-orl" source-orl || die "Source thread layout changed"
}
finish_build(){
 check_marker
 verify_layout
 sql <<SQL
$guard
alter system set standby_file_management=AUTO scope=both sid='*';
SQL
echo "DR2 verified. Stop here for an unchanged primary. Optional DBA reference only."
cat > primary-dba-review.txt <<EOF
-- No primary work is performed. If transport already exists, skip all changes.
-- Optional future change only under separate DBA authorization.
-- Manual SQL*Plus session on $PRIMARY_UNIQUE as SYSDBA, CDB root if applicable.
-- whenever sqlerror exit failure
-- whenever oserror exit failure
-- set define off
-- select db_unique_name,database_role,dbid from v\$database;
-- select dest_id,status,destination,error from v\$archive_dest where status <> 'INACTIVE';
-- show parameter log_archive_config
-- declare
--   n number;
--   cfg varchar2(4000);
-- begin
--   select count(*) into n from v\$database where database_role='PRIMARY'
--     and open_mode='READ WRITE' and upper(db_unique_name)='${PRIMARY_UNIQUE^^}'
--     and dbid=$dbid and resetlogs_change#=$incarnation;
--   if n<>1 then raise_application_error(-20001,'Wrong primary or incarnation'); end if;
--   select count(*) into n from gv\$instance where status='OPEN';
--   if n<>2 then raise_application_error(-20005,'Need both primary RAC instances open'); end if;
--   select count(*) into n from gv\$parameter where
--     (name='dg_broker_start' and value='TRUE')
--     or (name='cluster_database' and value<>'TRUE')
--     or (name='log_archive_config' and (value is null or upper(replace(value,' ','')) not in ('$dg','DG_CONFIG=($members)')))
--     or (name='spfile' and value is null)
--     or (name='log_archive_dest_$PRIMARY_DEST' and value is not null)
--     or (name like 'log_archive_dest_%' and instr(upper(replace(value,' ','')),'DB_UNIQUE_NAME=${NEW_UNIQUE^^}')>0);
--   if n>0 then raise_application_error(-20002,'Check broker, RAC, SPFILE or existing destinations'); end if;
--   select count(*) into n from v\$spparameter where isspecified='TRUE'
--     and (name in ('log_archive_dest_$PRIMARY_DEST','log_archive_dest_state_$PRIMARY_DEST')
--          or (name='log_archive_config' and (sid<>'*' or upper(replace(value,' ','')) not in ('$dg','DG_CONFIG=($members)'))));
--   if n>0 then raise_application_error(-20003,'Destination slot reserved in SPFILE'); end if;
--   select upper(replace(value,' ','')) into cfg from v\$parameter where name='log_archive_config';
--   if cfg is null or cfg not in ('$dg', 'DG_CONFIG=($members)') then
--     raise_application_error(-20004,'Membership differs. Reconcile all members manually.');
--   end if;
-- end;
-- /
-- alter system set log_archive_config='DG_CONFIG=($members)' scope=both sid='*';
-- alter system set log_archive_dest_state_$PRIMARY_DEST=DEFER scope=both sid='*';
-- alter system set log_archive_dest_$PRIMARY_DEST='SERVICE=$DR2_TNS ASYNC NOAFFIRM VALID_FOR=(ONLINE_LOGFILE,PRIMARY_ROLE) DB_UNIQUE_NAME=$NEW_UNIQUE' scope=both sid='*';
-- alter system set log_archive_dest_state_$PRIMARY_DEST=ENABLE scope=both sid='*';
-- select inst_id,dest_id,status,db_unique_name,error from gv\$archive_dest where dest_id=$PRIMARY_DEST;
EOF
cat primary-dba-review.txt
printf '%s\n' "$previous" > "$base/verified"
echo "DBA reference: $run/primary-dba-review.txt"

}
if [[ $mode == apply && ${4:-} != TRANSPORT-READY ]]; then die "Supply TRANSPORT-READY only after verifying direct transport"; fi
if [[ $mode == apply || $mode == status ]]; then
 if [[ $mode == status ]]; then check_target_rac; fi
 if [[ $mode == apply ]]; then
  check_marker
  [[ -f $base/verified && $(cat "$base/verified") == "$previous" ]] || die "Run finish successfully for this restore first"
  verify_layout
  sql <<SQL
$guard
declare n number;
begin
select count(*) into n from v\$datafile_header where error is not null or checkpoint_change# is null;
if n>0 then raise_application_error(-20003,'Check datafiles'); end if;
select count(*) into n from v\$parameter where name='fal_server' and value is not null and upper(value)<>'${PRIMARY_TNS^^}';
if n<>0 then raise_application_error(-20012,'Unexpected FAL server'); end if;
select count(*) into n from v\$managed_standby where process like 'MRP%';
if n=0 then
 execute immediate 'alter system set fal_server=''$PRIMARY_TNS'' scope=both sid=''*''';
 execute immediate 'alter database recover managed standby database disconnect from session'; end if;
end;
/
SQL
 fi
 sql <<SQL
$guard
select db_unique_name,database_role,open_mode,current_scn from v\$database;
select process,status,thread#,sequence# from v\$managed_standby;
select * from v\$archive_gap;
select name,value,datum_time from v\$dataguard_stats;
select thread#,max(sequence#) last_applied from v\$archived_log where applied='YES' and resetlogs_change#=(select resetlogs_change# from v\$database) group by thread#;
SQL
 exit
fi
for f in source.txt dr1.config dr1.status collected.sha256; do
 [[ -s $snapshot/$f && ! -L $snapshot/$f ]] || die "Missing local snapshot file: $f"
 cp -- "$snapshot/$f" "$f"
done
sha256sum source.txt dr1.config dr1.status | cmp - collected.sha256 || die "Snapshot checksum failure"

sed -i 's/[[:space:]]*$//' source.txt
grep -qx DONE source.txt || die "Incomplete discovery"
! grep -Eq 'ORA-|SP2-' source.txt || die "Check source.txt"
get(){ awk -F'|' -v k="$1" '$1=="P" && $2==k {print $3}' source.txt; }
IFS='|' read -r tag dbid db src role cdb incarnation < <(grep '^ID|' source.txt)
[[ $(grep -c '^ORL|' source.txt) == 2 ]] || die "Expected two redo threads"
[[ $dbid == "$EXPECTED_DBID" && $src == "${SOURCE_UNIQUE^^}" && $role == 'PHYSICAL STANDBY' && $db =~ ^[A-Za-z][A-Za-z0-9_]*$ && $incarnation =~ ^[0-9]+$ ]] || die "Source identity"
[[ $(grep -c '^RUNNING|' source.txt) == 1 ]] || die "Expected one running DR1 RAC instance"
grep -qi "^RUNNING|$SOURCE_SID|" source.txt || die "Unexpected active DR1 SID"
grep -q '^VERSION|19\.' source.txt && [[ $(get cluster_database) == TRUE && $(get dg_broker_start) == FALSE ]] || die "Requires 19c RAC without broker"
source_peer=$(check_rac dr1 "$SOURCE_UNIQUE" "$SOURCE_SID")
cat dr1.status
echo "Planned DR2: $ORACLE_SID on $ACTIVE_NODE running, $PEER_SID on $PEER_NODE offline"
: > instance.ora
for key in instance_number thread undo_tablespace; do
 values=()
 for sid in "$SOURCE_SID" "$source_peer"; do
  val=$(awk -F'|' -v sid="$sid" -v key="$key" '$1=="RACPARAM" && toupper($2)==toupper(sid) && $3==key {print $4}' source.txt)
  if [[ $key == undo_tablespace ]]; then
   [[ $val =~ ^[a-zA-Z][a-zA-Z0-9_]*$ ]] || die "Check explicit $sid.$key in DR1 SPFILE"
  else
   [[ $val =~ ^[1-9][0-9]*$ ]] || die "Check explicit $sid.$key in DR1 SPFILE"
  fi
  values+=("$val")
 done
 [[ ${values[0]^^} != ${values[1]^^} ]] || die "Duplicate RAC $key"
 echo "$ORACLE_SID.$key='${values[0]}'" >> instance.ora
 echo "$PEER_SID.$key='${values[1]}'" >> instance.ora
done
cat > clusterware.review <<EOF
# DR2 only. Provision the named shared ASM aliases first. Review restart policy.
$ORACLE_HOME/bin/srvctl add database -db $NEW_UNIQUE -dbname $db -oraclehome $ORACLE_HOME -dbtype RAC -role PHYSICAL_STANDBY -startoption MOUNT -policy MANUAL -spfile $DATA/$NEW_UNIQUE/spfile$NEW_UNIQUE.ora -pwfile $DATA/$NEW_UNIQUE/orapw$NEW_UNIQUE -acfspath /u05
$ORACLE_HOME/bin/srvctl add instance -db $NEW_UNIQUE -instance $ORACLE_SID -node $ACTIVE_NODE
$ORACLE_HOME/bin/srvctl add instance -db $NEW_UNIQUE -instance $PEER_SID -node $PEER_NODE
$ORACLE_HOME/bin/srvctl start instance -db $NEW_UNIQUE -instance $ORACLE_SID -startoption MOUNT
$ORACLE_HOME/bin/srvctl status database -db $NEW_UNIQUE
EOF
dg=$(get log_archive_config | tr -d ' ' | tr a-z A-Z)
[[ $dg =~ ^DG_CONFIG=\(([A-Z0-9_,]+)\)$ ]] || die "Expected explicit DG_CONFIG"
members=${BASH_REMATCH[1]}
[[ $PRIMARY_DEST =~ ^([2-9]|10)$ && ${PRIMARY_UNIQUE^^} != "$src" && ${PRIMARY_UNIQUE^^} != "${NEW_UNIQUE^^}" && ,$members, == *",${PRIMARY_UNIQUE^^},"* ]] || die "Check primary identity and destination slot"
[[ ,$members, == *",$src,"* ]] || die "Source missing from DG_CONFIG"
[[ ,$members, == *",${NEW_UNIQUE^^},"* ]] || members+=",$NEW_UNIQUE"
grep '^DF|' source.txt > datafile-inventory.txt || die "Missing datafile inventory"
grep '^ORL|' source.txt | sort > source-orl
echo "$fingerprint" > config.sha
while IFS='|' read -r tag thread groups bytes; do
 [[ $thread =~ ^[1-9][0-9]*$ && $groups =~ ^[1-9][0-9]*$ && $bytes =~ ^[1-9][0-9]*$ ]] || die "Invalid redo discovery"
 echo "Thread $thread requires $groups online groups and at least $((groups+1)) standby groups."
 echo "Largest online size $bytes bytes. Each group needs one member in $DATA and one in $FRA."
 echo "Example for ONE missing standby group after DBA review only"
 echo "ALTER DATABASE ADD STANDBY LOGFILE THREAD $thread ('$DATA','$FRA') SIZE $bytes;"
done < source-orl > redo-plan.txt
cat redo-plan.txt
if [[ $mode == stage ]]; then stage_credentials "${4:-}"; exit; fi
if [[ $mode == rac ]]; then
 [[ ${4:-} == CONFIGURE-RAC ]] || die "Run rac CONFIGURE-RAC after reviewing DR2 paths"
 configure_rac
 exit
fi
if [[ $mode == finish ]]; then finish_build; exit; fi
if [[ $mode == build ]]; then
 [[ ! -e $base/restored ]] || die "Existing restore record. Review before attempting a fresh build."
 [[ ${4:-} == "BUILD-$NEW_UNIQUE-$dbid" && $CF_HANDLE != REPLACE_ME ]] || die "Need real handle and BUILD-$NEW_UNIQUE-$dbid"
 [[ -r $RA_LIB && -r $RA_WALLET/cwallet.sso && -s $ORACLE_HOME/dbs/orapw$ORACLE_SID ]] || die "Missing RA module, wallet or password file"
 for f in "$ORACLE_HOME/dbs/"{spfile$ORACLE_SID.ora,init$ORACLE_SID.ora,spfile.ora}; do
  [[ ! -e $f && ! -L $f ]] || die "Existing $f"
 done
 sql <<< 'select 1 from dual;' > probe 2>&1 && die "Instance running"
 grep -q 'ORA-01034' probe || die "Cannot confirm idle SID"
fi

cat > init.ora <<EOF
*.db_name='$db'
*.db_unique_name='$NEW_UNIQUE'
*.cluster_database=FALSE
*.db_create_file_dest='$DATA'
*.db_create_online_log_dest_1='$DATA'
*.db_create_online_log_dest_2='$FRA'
*.control_files='$DATA','$FRA'
*.wallet_root='$wallet'
*.tde_configuration='KEYSTORE_CONFIGURATION=FILE'
*.db_recovery_file_dest_size=${FRA_GB}G
*.db_recovery_file_dest='$FRA'
*.audit_file_dest='$TARGET_ADMIN/$NEW_UNIQUE/adump'
*.log_archive_config='DG_CONFIG=($members)'
*.log_archive_dest_1='LOCATION=USE_DB_RECOVERY_FILE_DEST VALID_FOR=(ALL_LOGFILES,ALL_ROLES) DB_UNIQUE_NAME=$NEW_UNIQUE'
*.standby_file_management='MANUAL'
*.dg_broker_start=FALSE
EOF
while IFS='|' read -r kind key val; do
 [[ $kind == P && -n $val ]] || continue
 case $key in cluster_database|dg_broker_start|log_archive_config) continue;; esac
 [[ $key =~ ^[a-z_0-9]+$ && $val =~ ^[A-Za-z0-9_.-]+$ ]] || die "Review $key"
 echo "*.$key='$val'" >> init.ora
done < source.txt
channel(){ echo "allocate channel ra$1 device type sbt_tape parms 'SBT_LIBRARY=$RA_LIB,ENV=(RA_WALLET=location=file:$RA_WALLET credential_alias=$RA_SERVICE)';"; }
cat > control.rman <<EOF
set dbid $dbid;
run {
$(channel 1)
restore standby controlfile from '$CF_HANDLE';
}
exit;
EOF
for action in preview restore; do
 {
 echo 'run {'
 for ((i=1;i<=CHANNELS;i++)); do channel "$i"; done
 if [[ $action == preview ]]; then echo 'restore database preview;'; else printf '%s\n' 'set newname for database to new;' 'restore database;' 'switch datafile all;' 'switch tempfile all;'; fi
 echo '}'
 echo 'exit;'
 } > "$action.rman"
done
if [[ $mode == generate ]]; then
 cat > handoff.txt <<EOF
Source $src ($SOURCE_HOST / $SOURCE_SID), DBID $dbid, resetlogs SCN $incarnation
Target $NEW_UNIQUE on $TARGET_HOST, active $ORACLE_SID and offline $PEER_SID
Shared ASM $DATA and $FRA. Shared TDE directory $wallet/tde
Review source.txt for wallet status, redo sizes, control paths and archive gaps.
Datafile bytes at snapshot: $(awk -F'|' '$1=="BYTES"{print $2}' source.txt)
Keep the archive private. No keys, password files or backup pieces are included.
Selected standby control file: $CF_HANDLE
Review SBT library $RA_LIB, RA wallet $RA_WALLET and service $RA_SERVICE.
Confirm the standby control file handle, SBT access, archive coverage and free space.
No primary endpoint is used by collect, plan, build or finish.
EOF
 cat > "$bundle/build-standby.sh" <<'RUNNER'
#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
cd "$(dirname "$0")"
sha256sum --check --quiet manifest.sha256
source ./standby-site.sh
case ${1:-help} in
 stage|rac) exec bash ./standby-engine.sh "$1" ./standby-site.sh ./snapshot "${2:-}" ;;
 apply)
  [[ ${2:-} == TRANSPORT-READY ]] || { echo "Stopped: direct transport must be confirmed first" >&2; exit 2; }
  exec bash ./standby-engine.sh apply ./standby-site.sh ./snapshot "$2" ;;
 plan|finish|status) exec bash ./standby-engine.sh "$1" ./standby-site.sh ./snapshot ;;
 build) exec bash ./standby-engine.sh build ./standby-site.sh ./snapshot "BUILD-$NEW_UNIQUE-$EXPECTED_DBID" ;;
 help) cat <<INFO
DR2 $NEW_UNIQUE on $TARGET_HOST, DBID $EXPECTED_DBID. Run as the Oracle owner.
1. Review generated/ and snapshot/. Confirm two free SIDs, matching homes, ASM space,
   new ASM namespace, correct backup, usable archived logs and shared ACFS on both nodes.
   bash build-standby.sh stage /absolute/protected/directory
   Provide DR1 ewallet.p12, cwallet.sso and orapw separately. Keep RA credentials local.
2. bash build-standby.sh plan
3. bash build-standby.sh build   (creates files and restores the database; do not repeat)
4. Review rac.ora.review, reconcile inherited redo paths and tempfiles. Leave the
   restored instance mounted. Run bash build-standby.sh rac CONFIGURE-RAC
   to add missing SRLs, create shared files, restart via Clusterware and verify.
5. bash build-standby.sh finish  (checks DR2 and prints commented DBA notes)
6. STOP for a build with no primary changes. Without existing direct transport,
   DR2 will not stay synchronized. No transport change is authorized by this kit.
7. Only after verifying transport, use bash build-standby.sh apply TRANSPORT-READY
   to enable gap requests and recovery on DR2. This can contact the primary.
8. bash build-standby.sh status
INFO
 ;;
 *) echo "Unknown action" >&2; exit 2 ;;
esac
RUNNER
 bash -n "$bundle/build-standby.sh"
 chmod 700 "$bundle/build-standby.sh"
 cd "$bundle"
 sha256sum standby-engine.sh standby-setup.sh standby-site.sh build-standby.sh snapshot/* generated/* > manifest.sha256
 cd "$tool_dir"
 tar -czf "$bundle.tar.gz" -- "${bundle##*/}"
 tar -tzf "$bundle.tar.gz" >/dev/null
 echo "Transfer only this protected build kit to DR2: $bundle.tar.gz"
 sha256sum "$bundle.tar.gz"
 exit 0
fi
for artifact in instance.ora init.ora control.rman preview.rman restore.rman clusterware.review redo-plan.txt; do
 cmp "$tool_dir/generated/$artifact" "$artifact" || die "Generated plan differs: $artifact"
done
echo "Review source.txt, init.ora, and *.rman"
[[ -x $GRID_HOME/bin/asmcmd && -n $ASM_SID ]] || die "Check ASM environment"
target_cluster
[[ -r $RA_LIB && -r $RA_WALLET/cwallet.sso && -s $ORACLE_HOME/dbs/orapw$ORACLE_SID ]] || die "Missing RA module, wallet or password file"
ORACLE_HOME="$GRID_HOME" ORACLE_SID="$ASM_SID" LD_LIBRARY_PATH="$GRID_HOME/lib" "$GRID_HOME/bin/asmcmd" lsdg > disk-groups.txt
cat disk-groups.txt
for group in "$DATA" "$FRA"; do
 awk -v g="${group#+}/" '$1=="MOUNTED" && toupper($NF)==g {ok=1} END {exit !ok}' disk-groups.txt || die "ASM diskgroup unavailable: $group"
done
[[ $mode == build ]] || exit 0
asm_local ls "$DATA/" > data-root.txt
asm_local ls "$FRA/" > reco-root.txt
if awk -v n="$NEW_UNIQUE/" '{for(i=1;i<=NF;i++) if(toupper($i)==toupper(n)) found=1} END {exit !found}' data-root.txt reco-root.txt; then die "Existing target ASM namespace"; fi
mkdir -p "$TARGET_ADMIN/$NEW_UNIQUE/adump"
[[ $run =~ ^/[a-zA-Z0-9_./-]+$ ]] || die "Unsafe HOME"
sql <<SQL
create spfile from pfile='$run/init.ora';
startup nomount
SQL
rman target / nocatalog cmdfile=control.rman
sql <<SQL
alter database mount standby database;
$guard
select name,resetlogs_change#,controlfile_type from v\$database;
SQL
sql > mounted <<SQL
select 'DF|'||file#||'|'||creation_change#||'|'||bytes from v\$datafile;
select 'MATCH' from v\$database where resetlogs_change#=$incarnation and controlfile_type='STANDBY';
select 'FILE|'||name from v\$datafile union all select 'FILE|'||member from v\$logfile union all select 'FILE|'||name from v\$tempfile;
SQL
grep -qx MATCH mounted || die "Wrong incarnation or controlfile type"
grep '^DF|' mounted | cut -d'|' -f1-3 | sort > mounted.files
grep '^DF|' source.txt | cut -d'|' -f1-3 | sort > source.files
cmp source.files mounted.files || die "Control file datafile inventory differs from DR1"
rman target / nocatalog cmdfile=preview.rman
rman target / nocatalog cmdfile=restore.rman
printf '%s\n' "$run" > "$base/restored"
sql <<SQL > controls.txt
$guard
select name from v\$controlfile order by name;
SQL
sed -i '/^$/d;s/[[:space:]]*$//' controls.txt
mapfile -t controls < controls.txt
[[ ${#controls[@]} == 2 ]] || die "Review actual control file names"
for f in "${controls[@]}"; do
 [[ $f =~ ^\+[A-Za-z0-9_./-]+$ ]] || die "Invalid control file name"
done
sed -e 's/^\*\.cluster_database=FALSE/*.cluster_database=TRUE/' -e '/^\*\.control_files=/d' -e '/^\*\.undo_tablespace=/d' init.ora > rac.ora.review
echo "*.control_files='${controls[0]}','${controls[1]}'" >> rac.ora.review
cat instance.ora >> rac.ora.review
grep '^RACPARAM|' source.txt | sed 's/^/# DR1 /' >> rac.ora.review || true
cat > shared-files.review <<EOF
# DBA only. Stop the temporary instance first. Confirm correct local SID, shared ASM
# directories, no conflicting aliases, and both audit directories before proceeding.
# In SQL*Plus on idle DR2 as SYSDBA after validating the reviewed parameter file
create spfile='$DATA/$NEW_UNIQUE/spfile$NEW_UNIQUE.ora' from pfile='$run/rac.ora.review';
# Use approved password-file provisioning for $DATA/$NEW_UNIQUE/orapw$NEW_UNIQUE
# Retire the temporary local SPFILE safely before starting via Clusterware.
# Then follow clusterware.review. Recheck placement and restart policy.
EOF
sha256sum rac.ora.review > rac.sha
echo "Review the generated RAC settings, check inherited redo paths, then run rac CONFIGURE-RAC."
