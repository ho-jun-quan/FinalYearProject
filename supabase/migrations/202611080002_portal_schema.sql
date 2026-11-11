-- Bootstrap the domain schema before the account/booking integration migrations.
-- Existing portal tables, enums, rows and grants are preserved. The supplied
-- reference/schema_context.sql is documentation, not an executable migration.
do $$
declare
  type_name text;
  labels jsonb;
  enum_values text;
begin
  for type_name, labels in select key, value from jsonb_each('{
    "account_status_enum": ["Pending", "Active", "Suspended"],
    "appointment_status_enum": ["Pending Approval", "Confirmed", "In Progress", "On Hold (Missing Parts)", "Service Completed", "Cancelled"],
    "emergency_status_enum": ["Pending Acceptance", "Waiting for Arrival", "Vehicle Arrived", "Resolved", "Ignored Missed"],
    "service_task_status_enum": ["Pending", "Completed", "Missing Parts"],
    "staff_role_enum": ["Mechanic"]
  }'::jsonb) loop
    -- Only Mechanic was specified for staff roles; retain all existing portal
    -- roles, and do not invent administrative privileges on a fresh database.
    if to_regtype('public.' || type_name) is null then
      select string_agg(quote_literal(label), ', ' order by position)
        into enum_values
        from jsonb_array_elements_text(labels) with ordinality as items(label, position);
      execute format('create type public.%I as enum (%s)', type_name, enum_values);
    end if;
  end loop;
end $$;

do $$
declare
  table_name text;
  definition text;
begin
  -- Dependency order is intentional. Foreign keys reference the parent primary
  -- key without spelling its columns, so missing children also work when an
  -- existing portal has folded lowercase identifiers rather than quoted ones.
  for table_name, definition in select * from (values
    ('users', $table$
      "userID" uuid primary key default gen_random_uuid(),
      email varchar not null unique,
      password varchar,
      name varchar not null default 'CarCare Driver',
      phone varchar,
      status integer not null default 1,
      "createdAt" timestamptz not null default now(),
      "updatedAt" timestamptz not null default now()
    $table$),
    ('vehicles', $table$
      "vehicleID" uuid primary key default gen_random_uuid(),
      "userID" uuid not null references public.users,
      "licensePlateNo" varchar not null unique,
      make varchar not null,
      model varchar not null,
      "modelYear" integer not null,
      mileage integer not null default 0,
      telemetry jsonb not null default '{}'::jsonb,
      "createdAt" timestamptz not null default now(),
      "updatedAt" timestamptz not null default now()
    $table$),
    ('service_intervals', $table$
      "componentID" uuid primary key default gen_random_uuid(),
      "vehicleID" uuid not null references public.vehicles,
      "componentName" varchar not null,
      "mileageThreshold" integer not null,
      "timeThreshold" integer not null,
      "lastServicedMileage" integer not null default 0,
      "lastServicedDate" timestamptz not null default now(),
      "createdAt" timestamptz not null default now(),
      "updatedAt" timestamptz not null default now()
    $table$),
    ('diagnostic_trouble_codes', $table$
      "dtcID" uuid primary key default gen_random_uuid(),
      "vehicleID" uuid not null references public.vehicles,
      code varchar not null,
      "severityLevel" integer not null default 2,
      description text,
      "isResolved" boolean not null default false,
      "triggeredAt" timestamptz not null default now(),
      "createdAt" timestamptz not null default now(),
      "updatedAt" timestamptz not null default now()
    $table$),
    ('workshop_profiles', $table$
      "workshopID" uuid primary key default gen_random_uuid(),
      "businessName" varchar not null,
      "regNumber" varchar not null unique,
      email varchar not null,
      address text not null,
      "accountStatus" public.account_status_enum not null default 'Pending',
      "createdAt" timestamptz not null default now(),
      "updatedAt" timestamptz not null default now()
    $table$),
    ('staff_accounts', $table$
      "staffID" uuid primary key default gen_random_uuid(),
      "workshopID" uuid not null references public.workshop_profiles,
      name varchar not null,
      email varchar not null unique,
      password varchar not null,
      role public.staff_role_enum not null default 'Mechanic',
      "verificationToken" varchar,
      "tokenExpiry" timestamptz,
      "createdAt" timestamptz not null default now(),
      "updatedAt" timestamptz not null default now()
    $table$),
    ('service_appointments', $table$
      "appointmentID" uuid primary key default gen_random_uuid(),
      "workshopID" uuid not null references public.workshop_profiles,
      "userID" uuid not null references public.users,
      "vehicleID" uuid not null references public.vehicles,
      "assignedMechanicID" uuid references public.staff_accounts,
      "dateTime" timestamptz not null,
      status integer not null default 0,
      "statusText" public.appointment_status_enum not null default 'Pending Approval',
      notes text,
      "createdAt" timestamptz not null default now(),
      "updatedAt" timestamptz not null default now()
    $table$),
    ('emergency_appointments', $table$
      "appointmentID" uuid primary key references public.service_appointments,
      "transportMethod" varchar not null,
      "customerETA" timestamptz not null,
      "faultCode" varchar,
      "bayNumber" varchar,
      "emergencyStatus" public.emergency_status_enum not null default 'Pending Acceptance',
      "createdAt" timestamptz not null default now(),
      "updatedAt" timestamptz not null default now()
    $table$),
    ('diagnostic_checklists', $table$
      "checklistID" uuid primary key default gen_random_uuid(),
      "appointmentID" uuid not null unique references public.service_appointments,
      "completionStatus" boolean not null default false,
      "createdAt" timestamptz not null default now(),
      "updatedAt" timestamptz not null default now()
    $table$),
    ('service_tasks', $table$
      "taskID" uuid primary key default gen_random_uuid(),
      "checklistID" uuid not null references public.diagnostic_checklists,
      description text not null,
      status public.service_task_status_enum not null default 'Pending',
      "orderIndex" integer not null default 0,
      "createdAt" timestamptz not null default now(),
      "updatedAt" timestamptz not null default now()
    $table$),
    ('dtc_protocol_templates', $table$
      id uuid primary key default gen_random_uuid(),
      "dtcCode" varchar not null unique,
      description text not null,
      severity varchar not null default 'Medium',
      "systemCategory" varchar not null,
      "defaultTasks" jsonb not null,
      "createdAt" timestamptz not null default now(),
      "updatedAt" timestamptz not null default now()
    $table$)
  ) as tables(name, columns) loop
    if to_regclass('public.' || table_name) is null then
      execute format('create table public.%I (%s)', table_name, definition);
      -- New databases use the service-only Edge APIs. Do not expose personal
      -- data or legacy password fields through Supabase's default table grants.
      execute format('alter table public.%I enable row level security', table_name);
      execute format('revoke all on public.%I from public, anon, authenticated', table_name);
      execute format('grant all on public.%I to service_role', table_name);
    end if;
  end loop;
end $$;
