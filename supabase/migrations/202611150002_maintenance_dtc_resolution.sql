-- Explicit service resolutions are separate from ECU scan observations.
-- Existing service_intervals and carcare_service_records store reset thresholds,
-- lastServicedMileage/date and the completed-service history without new columns.
create function public.carcare_resolve_dtc(
  p_auth_id uuid,p_request_id uuid,p_record jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  domain uuid := (public.carcare_domain_user(p_auth_id)->>'userID')::uuid;
  body jsonb := p_record->'data';
  vehicle uuid; receipt record; result jsonb;
  fingerprint text := md5(p_record::text);
  resolved_at timestamptz := (body->>'timestamp')::timestamptz;
  fault_at timestamptz := (body->>'faultTimestamp')::timestamptz;
begin
  if p_request_id is null or p_record->>'kind' is distinct from 'dtcResolution'
     or coalesce((p_record->>'deleted')::boolean,false)
     or p_record->>'id' is null or p_record->>'vehicleId' is null
     or length(p_record->>'id') not between 1 and 256
     or length(p_record->>'vehicleId') not between 1 and 128
     or jsonb_typeof(body) is distinct from 'object'
     or body->>'code' is null or body->>'code' !~ '^[PCBU][0-3][0-9A-F]{3}$'
     or jsonb_typeof(body->'ecuCleared') is distinct from 'boolean'
     or resolved_at is null or fault_at is null or fault_at>resolved_at
     or resolved_at>clock_timestamp()+interval '1 minute' then
    raise exception 'invalid_data';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_auth_id::text,83));
  select * into receipt from carcare_private.client_data_receipts
    where auth_id=p_auth_id and request_id=p_request_id;
  if found then
    if receipt.fingerprint<>fingerprint then raise exception 'idempotency_conflict'; end if;
    return receipt.result;
  end if;
  select vehicle_id into vehicle from carcare_private.vehicle_links
    where auth_id=p_auth_id and local_id=p_record->>'vehicleId';
  if vehicle is null then raise exception 'vehicle_not_found'; end if;
  if not exists(select 1 from carcare_private.portal_vehicles
      where "vehicleID"=vehicle and "userID"=domain)
      or exists(select 1 from carcare_private.client_data_links
        where auth_id=p_auth_id and kind='vehicle' and native_id=vehicle and deleted) then
    raise exception 'vehicle_ownership_conflict';
  end if;
  -- Resolve only this code's recorded occurrence. Never erase a newer recurrence
  -- or assume that other codes disappeared because an all-code clear was sent.
  update carcare_private.portal_diagnostic_trouble_codes
    set "isResolved"=true,"updatedAt"=clock_timestamp()
    where "vehicleID"=vehicle and code=body->>'code' and not "isResolved"
      and "triggeredAt"<=fault_at;
  insert into carcare_private.client_fault_observations(auth_id,vehicle_id,observed_at)
    values(p_auth_id,vehicle,resolved_at)
    on conflict(auth_id,vehicle_id) do update
      set observed_at=greatest(carcare_private.client_fault_observations.observed_at,excluded.observed_at);
  -- This is a system resolution timestamp, not proof of ECU repair. The ordinary
  -- snapshot returns the remaining unresolved rows; a subsequent scan can recur.
  result:=jsonb_build_object('record',jsonb_build_object(
    'kind','dtcResolution','id',p_record->>'id','vehicleId',p_record->>'vehicleId',
    'deleted',false,'version',md5(body::text)));
  insert into carcare_private.client_data_receipts(auth_id,request_id,fingerprint,result)
    values(p_auth_id,p_request_id,fingerprint,result);
  return result;
end $$;
revoke all on function public.carcare_resolve_dtc(uuid,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.carcare_resolve_dtc(uuid,uuid,jsonb) to service_role;
