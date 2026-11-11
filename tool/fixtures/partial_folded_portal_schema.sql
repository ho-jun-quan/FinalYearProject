-- Legacy folded parents; missing children must reference their actual PKs.
create table public.users (
  userid uuid primary key default gen_random_uuid(), email varchar not null unique,
  password varchar not null, name varchar not null default 'CarCare Driver', phone varchar,
  status integer not null default 1, createdat timestamptz not null default now(),
  updatedat timestamptz not null default now()
);
create table public.vehicles (
  vehicleid uuid primary key default gen_random_uuid(), userid uuid not null references public.users,
  licenseplateno varchar not null unique, make varchar not null, model varchar not null,
  modelyear integer not null, mileage integer not null default 0, telemetry jsonb not null default '{}',
  createdat timestamptz not null default now(), updatedat timestamptz not null default now()
);
