-- Confirmed hosted spelling, loaded before the complete portal fixture.
-- Disposable regression databases only; never rename a deployed enum value.
create type public.emergency_status_enum as enum (
  'Pending Acceptance','Waiting for Arrival','Vehicle Arrived','Resolved','Ignored/Missed'
);
