-- Restore archived vehicles using their original identity and native history.
-- Full static replacements preserve the deployed migration history.
create or replace function carcare_private.client_data_json(actor uuid,k text,l text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare link carcare_private.client_data_links%rowtype; j jsonb; v record; i record; s public.carcare_service_records%rowtype;
 vid text; gone boolean; meta jsonb;
begin
 select * into link from carcare_private.client_data_links where auth_id=actor and kind=k and local_id=l;
 if not found then return null; end if;
 select local_id into vid from carcare_private.client_data_links where auth_id=actor and kind='vehicle' and native_id=link.vehicle_id;
 if not exists(select 1 from carcare_private.portal_vehicles owned join carcare_private.user_links owner_link on owner_link.domain_id=owned."userID"
  where owned."vehicleID"=link.vehicle_id and owner_link.auth_id=actor) then
  return jsonb_build_object('kind',k,'id',l,'vehicleId',coalesce(vid,l),'remoteId',link.native_id,'data',null,'deleted',true,
   'version',md5(jsonb_build_object('data',null,'deleted',true,'native',link.native_id)::text));
 end if;
 gone:=link.deleted;
 if k='vehicle' then
  select * into v from carcare_private.portal_vehicles where "vehicleID"=link.native_id;
  gone:=gone or not found;
  if found then
   meta:=link.metadata;
   j:=jsonb_build_object('id',l,'plate',v."licensePlateNo",'make',v.make,'model',v.model,'year',v."modelYear",'mileage',v.mileage,
    'mileageFractionKm',case when v.mileage=coalesce((meta->>'mileage')::integer,v.mileage) then coalesce((meta->>'mileageFractionKm')::numeric,0) else 0 end,
    'mileageEstimated',case when v.mileage=coalesce((meta->>'mileage')::integer,v.mileage) then coalesce((meta->>'mileageEstimated')::boolean,false) else false end,
    'odometerRevision',coalesce((meta->>'odometerRevision')::bigint,0)+case when meta ? 'mileage' and v.mileage<>(meta->>'mileage')::integer then 1 else 0 end);
  end if;
 elsif k='interval' then
  select * into i from carcare_private.portal_service_intervals where "componentID"=link.native_id and "vehicleID"=link.vehicle_id;
  gone:=gone or not found;
  if not gone then
   j:=jsonb_build_object('id',l,'vehicleId',vid,'name',i."componentName",'kmInterval',i."mileageThreshold",'daysInterval',i."timeThreshold",
    'baselineMileage',i."lastServicedMileage",'baselineDate',i."lastServicedDate",'remarks',coalesce(link.metadata->>'remarks',''));
  end if;
 elsif k='serviceRecord' then
  select * into s from public.carcare_service_records where id=link.native_id and vehicle_id=link.vehicle_id;
  gone:=gone or not found;
  if not gone then
   j:=jsonb_build_object('id',l,'vehicleId',vid,'intervalId',coalesce(link.metadata->>'intervalId',s.component_id::text,''),
    'name',s.name,'mileage',s.mileage,'performedAt',s.performed_at,'notes',s.notes,'remarks',s.remarks);
  end if;
 end if;
 return jsonb_build_object('kind',k,'id',l,'vehicleId',coalesce(vid,l),'remoteId',link.native_id,'data',j,'deleted',gone,
  'version',md5(jsonb_build_object('data',j,'deleted',gone,'native',link.native_id)::text));
end $$;
revoke all on function carcare_private.client_data_json(uuid,text,text) from public,anon,authenticated;

create or replace function public.carcare_data_command(p_auth_id uuid,p_request_id uuid,p_record jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare d jsonb:=public.carcare_domain_user(p_auth_id); domain uuid:=(d->>'userID')::uuid;
 k text:=p_record->>'kind'; l text:=p_record->>'id'; vid text:=p_record->>'vehicleId'; body jsonb:=p_record->'data';
 gone boolean:=coalesce((p_record->>'deleted')::boolean,false); target uuid; vehicle uuid; plate text; existing jsonb; result jsonb;
 link carcare_private.client_data_links%rowtype; receipt record; fingerprint text:=md5(p_record::text);
 codes jsonb; observed timestamptz; last_seen timestamptz; merged jsonb; old_telemetry jsonb; severity integer; fault_description text; fault_code text;
begin
 if p_request_id is null or k is null or k not in('vehicle','interval','serviceRecord','telemetry','dtc') or l is null or vid is null or length(l) not between 1 and 256 or length(vid) not between 1 and 128 then raise exception 'invalid_data'; end if;
 if not gone and jsonb_typeof(body) is distinct from 'object' then raise exception 'invalid_data'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_auth_id::text,83));
 select * into receipt from carcare_private.client_data_receipts where auth_id=p_auth_id and request_id=p_request_id;
 if found then
  if receipt.fingerprint<>fingerprint then raise exception 'idempotency_conflict'; end if;
  return receipt.result;
 end if;
 if k='vehicle' then
  select vehicle_id into vehicle from carcare_private.vehicle_links where auth_id=p_auth_id and local_id=l;
  if vehicle is null and not gone then
   plate:=upper(regexp_replace(btrim(body->>'plate'),'\s+',' ','g'));
   perform pg_advisory_xact_lock(hashtextextended(plate,47));
   select "vehicleID" into vehicle from carcare_private.portal_vehicles where upper("licensePlateNo")=plate;
   if vehicle is not null then
  perform 1 from carcare_private.portal_vehicles where "vehicleID"=vehicle and "userID"=domain for update;
  if not found then raise exception 'vehicle_ownership_conflict'; end if;
 end if;
   if vehicle is not null then
    -- Creating a second local identity must never silently replace a portal row.
    raise exception 'data_conflict';
   end if;
  end if;
 else
  select vehicle_id into vehicle from carcare_private.vehicle_links where auth_id=p_auth_id and local_id=vid;
 end if;
 if vehicle is not null and not exists(select 1 from carcare_private.portal_vehicles where "vehicleID"=vehicle and "userID"=domain) then raise exception 'vehicle_ownership_conflict'; end if;
 if k='vehicle' and exists(select 1 from carcare_private.client_data_links where auth_id=p_auth_id and kind='vehicle' and native_id=vehicle and local_id<>l) then raise exception 'data_conflict'; end if;
 if k<>'vehicle' and (vehicle is null or exists(select 1 from carcare_private.client_data_links where auth_id=p_auth_id and kind='vehicle' and native_id=vehicle and deleted)) then raise exception 'vehicle_not_found'; end if;
 select * into link from carcare_private.client_data_links where auth_id=p_auth_id and kind=k and local_id=l;
 if found and (link.vehicle_id<>vehicle or k='vehicle' and link.native_id<>vehicle) then raise exception 'vehicle_ownership_conflict'; end if;
 if k in('vehicle','interval','serviceRecord') then
  -- Lock before computing the version; native portal writers use the same rows.
  if k='interval' and link.native_id is not null then
   perform 1 from carcare_private.portal_service_intervals where "componentID"=link.native_id and "vehicleID"=vehicle for update;
  end if;
  existing:=carcare_private.client_data_json(p_auth_id,k,l);
  if gone and existing is null then
   result:=jsonb_build_object('record',jsonb_build_object('kind',k,'id',l,'vehicleId',vid,'deleted',true,'version',md5('deleted:'||k||':'||l)));
   insert into carcare_private.client_data_receipts(auth_id,request_id,fingerprint,result) values(p_auth_id,p_request_id,fingerprint,result);
   return result;
  end if;
  if existing is not null and (p_record->>'expectedVersion') is distinct from (existing->>'version') then raise exception 'data_conflict'; end if;
  if existing is null and p_record->>'expectedVersion' is not null then raise exception 'data_conflict'; end if;
  if gone then
   if k='vehicle' then
    -- Archive: workshop appointments/checklists must retain their vehicle FK.
    update carcare_private.client_data_links set deleted=true where auth_id=p_auth_id and kind='vehicle' and local_id=l;
   elsif k='interval' then
    delete from carcare_private.portal_service_intervals where "componentID"=link.native_id and "vehicleID"=vehicle;
    update carcare_private.client_data_links set deleted=true where auth_id=p_auth_id and kind=k and local_id=l;
   else raise exception 'invalid_data'; end if;
  elsif k='vehicle' then
   plate:=upper(regexp_replace(btrim(body->>'plate'),'\s+',' ','g'));
   if length(plate) not between 1 and 32 or length(btrim(body->>'make')) not between 1 and 80 or length(btrim(body->>'model')) not between 1 and 80
    or (body->>'year')::integer not between 1886 and extract(year from clock_timestamp())::integer+1 or (body->>'mileage')::integer<0
    or coalesce((body->>'mileageFractionKm')::numeric,0) not between 0 and 0.9999999999999999 or coalesce((body->>'odometerRevision')::bigint,0)<0 then raise exception 'invalid_data'; end if;
   perform pg_advisory_xact_lock(hashtextextended(plate,47));
   if exists(select 1 from carcare_private.portal_vehicles where upper("licensePlateNo")=plate and "vehicleID" is distinct from vehicle) then raise exception 'vehicle_ownership_conflict'; end if;
   if vehicle is null then
    vehicle:=gen_random_uuid();
    insert into carcare_private.portal_vehicles("vehicleID","userID","licensePlateNo",make,model,"modelYear",mileage)
     values(vehicle,domain,plate,btrim(body->>'make'),btrim(body->>'model'),(body->>'year')::integer,(body->>'mileage')::integer);
    insert into carcare_private.vehicle_links values(p_auth_id,l,vehicle);
   else
    update carcare_private.portal_vehicles set "licensePlateNo"=plate,make=btrim(body->>'make'),model=btrim(body->>'model'),"modelYear"=(body->>'year')::integer,
     mileage=(body->>'mileage')::integer,"updatedAt"=clock_timestamp() where "vehicleID"=vehicle and "userID"=domain;
   end if;
   insert into carcare_private.client_data_links(auth_id,kind,local_id,native_id,vehicle_id,metadata)
    values(p_auth_id,k,l,vehicle,vehicle,jsonb_build_object('mileage',body->'mileage','mileageFractionKm',body->'mileageFractionKm','mileageEstimated',body->'mileageEstimated','odometerRevision',body->'odometerRevision'))
    on conflict(auth_id,kind,local_id) do update set metadata=excluded.metadata,deleted=false;
  elsif k='interval' then
   if length(btrim(body->>'name')) not between 1 and 160 or (body->>'kmInterval')::integer<0 or (body->>'daysInterval')::integer<0
    or (body->>'kmInterval')::integer+(body->>'daysInterval')::integer<=0 or (body->>'baselineMileage')::integer<0
    or (body->>'baselineDate')::timestamptz>clock_timestamp()+interval '1 minute' or length(coalesce(body->>'remarks',''))>4000
    or (body->>'baselineMileage')::integer>(select mileage from carcare_private.portal_vehicles where "vehicleID"=vehicle) then raise exception 'invalid_data'; end if;
   target:=coalesce(link.native_id,gen_random_uuid());
   if existing is null or (existing->>'deleted')::boolean then
    insert into carcare_private.portal_service_intervals("componentID","vehicleID","componentName","mileageThreshold","timeThreshold","lastServicedMileage","lastServicedDate")
     values(target,vehicle,btrim(body->>'name'),(body->>'kmInterval')::integer,(body->>'daysInterval')::integer,(body->>'baselineMileage')::integer,(body->>'baselineDate')::timestamptz);
   else
    update carcare_private.portal_service_intervals set "componentName"=btrim(body->>'name'),"mileageThreshold"=(body->>'kmInterval')::integer,"timeThreshold"=(body->>'daysInterval')::integer,
     "lastServicedMileage"=(body->>'baselineMileage')::integer,"lastServicedDate"=(body->>'baselineDate')::timestamptz,"updatedAt"=clock_timestamp() where "componentID"=target and "vehicleID"=vehicle;
   end if;
   insert into carcare_private.client_data_links(auth_id,kind,local_id,native_id,vehicle_id,metadata) values(p_auth_id,k,l,target,vehicle,jsonb_build_object('remarks',coalesce(body->>'remarks','')))
    on conflict(auth_id,kind,local_id) do update set metadata=excluded.metadata,deleted=false;
  else
   if existing is not null then raise exception 'data_conflict'; end if;
   if length(btrim(body->>'name')) not between 1 and 160 or (body->>'mileage')::integer<0 or (body->>'performedAt')::timestamptz>clock_timestamp()+interval '1 minute'
    or length(coalesce(body->>'notes',''))>4000 or length(coalesce(body->>'remarks',''))>4000
    or (body->>'mileage')::integer>(select mileage from carcare_private.portal_vehicles where "vehicleID"=vehicle) then raise exception 'invalid_data'; end if;
   select native_id into target from carcare_private.client_data_links where auth_id=p_auth_id and kind='interval' and local_id=body->>'intervalId' and vehicle_id=vehicle;
   insert into public.carcare_service_records(vehicle_id,component_id,name,mileage,performed_at,notes,remarks)
    values(vehicle,target,btrim(body->>'name'),(body->>'mileage')::integer,(body->>'performedAt')::timestamptz,coalesce(body->>'notes',''),coalesce(body->>'remarks','')) returning id into target;
   insert into carcare_private.client_data_links(auth_id,kind,local_id,native_id,vehicle_id,metadata) values(p_auth_id,k,l,target,vehicle,jsonb_build_object('intervalId',body->>'intervalId'));
  end if;
  result:=jsonb_build_object('record',carcare_private.client_data_json(p_auth_id,k,l));
 else
  if gone then raise exception 'invalid_data'; end if;
  observed:=(body->>'timestamp')::timestamptz;
  if observed is null or observed>clock_timestamp()+interval '1 minute' then raise exception 'invalid_data'; end if;
  if k='telemetry' then
   if length(body->>'metric') not between 1 and 80 or length(coalesce(body->>'unit',''))>40 or jsonb_typeof(body->'value')<>'number' then raise exception 'invalid_data'; end if;
   select telemetry into old_telemetry from carcare_private.portal_vehicles where "vehicleID"=vehicle for update;
   select coalesce(jsonb_agg(x.s order by x.s->>'metric'),'[]') into merged from (
    select distinct on (s->>'metric') s from jsonb_array_elements(
     (case when jsonb_typeof(old_telemetry->'samples')='array' then old_telemetry->'samples' else '[]' end)||jsonb_build_array(jsonb_build_object('metric',body->'metric','value',body->'value','unit',coalesce(body->>'unit',''),'timestamp',observed))) s
    order by s->>'metric',(s->>'timestamp')::timestamptz desc limit 64) x;
   update carcare_private.portal_vehicles set telemetry=coalesce(old_telemetry,'{}')||jsonb_build_object('samples',merged,'source','recorded_ecu'),"updatedAt"=clock_timestamp() where "vehicleID"=vehicle;
  else
   codes:=body->'codes';
   if jsonb_typeof(codes)<>'array' or jsonb_array_length(codes)>64 or exists(select 1 from jsonb_array_elements_text(codes) c where c !~ '^[PCBU][0-3][0-9A-F]{3}$') then raise exception 'invalid_data'; end if;
   select greatest((select observed_at from carcare_private.client_fault_observations where auth_id=p_auth_id and vehicle_id=vehicle),max("triggeredAt")) into last_seen
    from carcare_private.portal_diagnostic_trouble_codes where "vehicleID"=vehicle;
   if last_seen is null or observed>last_seen then
    update carcare_private.portal_diagnostic_trouble_codes set "isResolved"=true,"updatedAt"=clock_timestamp() where "vehicleID"=vehicle and not "isResolved" and not(codes ? code);
    for fault_code in select distinct jsonb_array_elements_text(codes) loop
     if not exists(select 1 from carcare_private.portal_diagnostic_trouble_codes c where c."vehicleID"=vehicle and c.code=fault_code and not c."isResolved") then
      select case lower(t.severity) when 'critical' then 3 when 'high' then 3 when 'severe' then 3 when 'low' then 1 else 2 end,t.description into severity,fault_description
       from carcare_private.portal_dtc_protocol_templates t where t."dtcCode"=fault_code;
      insert into carcare_private.portal_diagnostic_trouble_codes("vehicleID",code,"severityLevel",description,"triggeredAt") values(vehicle,fault_code,greatest(coalesce(severity,2),case when fault_code in('P0217','P0524') then 3 else 1 end),fault_description,observed);
     end if;
    end loop;
    insert into carcare_private.client_fault_observations values(p_auth_id,vehicle,observed)
     on conflict(auth_id,vehicle_id) do update set observed_at=excluded.observed_at;
   end if;
  end if;
  result:=jsonb_build_object('record',jsonb_build_object('kind',k,'id',l,'vehicleId',vid,'deleted',false));
 end if;
 insert into carcare_private.client_data_receipts(auth_id,request_id,fingerprint,result) values(p_auth_id,p_request_id,fingerprint,result);
 return result;
end $$;
revoke all on function public.carcare_data_command(uuid,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.carcare_data_command(uuid,uuid,jsonb) to service_role;

create function public.carcare_data_archived_read(p_auth_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare d jsonb:=public.carcare_domain_user(p_auth_id); result jsonb;
begin
 select coalesce(jsonb_agg(carcare_private.client_data_json(p_auth_id,l.kind,l.local_id) order by v."licensePlateNo"),'[]') into result
 from carcare_private.client_data_links l join carcare_private.portal_vehicles v on v."vehicleID"=l.native_id
 where l.auth_id=p_auth_id and l.kind='vehicle' and l.deleted and v."userID"=(d->>'userID')::uuid;
 return jsonb_build_object('records',result);
end $$;
revoke all on function public.carcare_data_archived_read(uuid) from public,anon,authenticated;
grant execute on function public.carcare_data_archived_read(uuid) to service_role;
