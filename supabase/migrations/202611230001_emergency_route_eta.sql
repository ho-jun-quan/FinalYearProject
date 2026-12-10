-- Routing can be unavailable, and a broadcast has no destination before claim.
-- Preserve the existing appointment, recipient, receipt and RLS structures.
do $$
declare eta_column text;
begin
  select column_name into eta_column from information_schema.columns
  where table_schema='public' and table_name='emergency_appointments'
    and lower(column_name)='customereta';
  if eta_column is null then raise exception 'Required emergency customerETA column is missing'; end if;
  execute format('alter table public.emergency_appointments alter column %I drop not null',eta_column);
end $$;
