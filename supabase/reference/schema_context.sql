-- USER-SUPPLIED SCHEMA CONTEXT ONLY. DO NOT EXECUTE THIS FILE.
-- The original export is not a migration. CamelCase names below describe the
-- intended columns; inspect the live catalog before applying integration SQL.
-- Enum members subsequently confirmed by the user:
-- account_status_enum: Pending / Active / Suspended
-- appointment_status_enum: Pending Approval / Confirmed / In Progress /
--   On Hold (Missing Parts) / Service Completed / Cancelled
-- emergency_status_enum: Pending Acceptance / Waiting for Arrival /
--   Vehicle Arrived / Resolved / Ignored Missed
-- service_task_status_enum: Pending / Completed / Missing Parts
-- Integer appointment status meanings remain unspecified; statusText is authoritative.

CREATE TABLE public.users (
  userID uuid NOT NULL DEFAULT gen_random_uuid(),
  email character varying NOT NULL UNIQUE,
  password character varying NOT NULL,
  name character varying NOT NULL DEFAULT 'CarCare Driver',
  phone character varying,
  status integer NOT NULL DEFAULT 1,
  createdAt timestamp with time zone NOT NULL DEFAULT now(),
  updatedAt timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT users_pkey PRIMARY KEY (userID)
);
CREATE TABLE public.vehicles (
  vehicleID uuid NOT NULL DEFAULT gen_random_uuid(), userID uuid NOT NULL,
  licensePlateNo character varying NOT NULL UNIQUE,
  make character varying NOT NULL, model character varying NOT NULL,
  modelYear integer NOT NULL, mileage integer NOT NULL DEFAULT 0,
  telemetry jsonb NOT NULL DEFAULT '{}',
  createdAt timestamp with time zone NOT NULL DEFAULT now(),
  updatedAt timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT vehicles_pkey PRIMARY KEY (vehicleID),
  CONSTRAINT vehicles_userID_fkey FOREIGN KEY (userID) REFERENCES public.users(userID)
);
CREATE TABLE public.service_intervals (
  componentID uuid NOT NULL DEFAULT gen_random_uuid(), vehicleID uuid NOT NULL,
  componentName character varying NOT NULL, mileageThreshold integer NOT NULL,
  timeThreshold integer NOT NULL, lastServicedMileage integer NOT NULL DEFAULT 0,
  lastServicedDate timestamp with time zone NOT NULL DEFAULT now(),
  createdAt timestamp with time zone NOT NULL DEFAULT now(),
  updatedAt timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT service_intervals_pkey PRIMARY KEY (componentID),
  CONSTRAINT service_intervals_vehicleID_fkey FOREIGN KEY (vehicleID) REFERENCES public.vehicles(vehicleID)
);
CREATE TABLE public.diagnostic_trouble_codes (
  dtcID uuid NOT NULL DEFAULT gen_random_uuid(), vehicleID uuid NOT NULL,
  code character varying NOT NULL, severityLevel integer NOT NULL DEFAULT 2,
  description text, isResolved boolean NOT NULL DEFAULT false,
  triggeredAt timestamp with time zone NOT NULL DEFAULT now(),
  createdAt timestamp with time zone NOT NULL DEFAULT now(),
  updatedAt timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT diagnostic_trouble_codes_pkey PRIMARY KEY (dtcID),
  CONSTRAINT diagnostic_trouble_codes_vehicleID_fkey FOREIGN KEY (vehicleID) REFERENCES public.vehicles(vehicleID)
);
CREATE TABLE public.workshop_profiles (
  workshopID uuid NOT NULL DEFAULT gen_random_uuid(), businessName character varying NOT NULL,
  regNumber character varying NOT NULL UNIQUE, email character varying NOT NULL,
  address text NOT NULL, accountStatus account_status_enum NOT NULL DEFAULT 'Pending',
  createdAt timestamp with time zone NOT NULL DEFAULT now(),
  updatedAt timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT workshop_profiles_pkey PRIMARY KEY (workshopID)
);
CREATE TABLE public.staff_accounts (
  staffID uuid NOT NULL DEFAULT gen_random_uuid(), workshopID uuid NOT NULL,
  name character varying NOT NULL, email character varying NOT NULL UNIQUE,
  password character varying NOT NULL, role staff_role_enum NOT NULL DEFAULT 'Mechanic',
  verificationToken character varying, tokenExpiry timestamp with time zone,
  createdAt timestamp with time zone NOT NULL DEFAULT now(),
  updatedAt timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT staff_accounts_pkey PRIMARY KEY (staffID),
  CONSTRAINT staff_accounts_workshopID_fkey FOREIGN KEY (workshopID) REFERENCES public.workshop_profiles(workshopID)
);
CREATE TABLE public.service_appointments (
  appointmentID uuid NOT NULL DEFAULT gen_random_uuid(), workshopID uuid NOT NULL,
  userID uuid NOT NULL, vehicleID uuid NOT NULL, assignedMechanicID uuid,
  dateTime timestamp with time zone NOT NULL, status integer NOT NULL DEFAULT 0,
  statusText appointment_status_enum NOT NULL DEFAULT 'Pending Approval', notes text,
  createdAt timestamp with time zone NOT NULL DEFAULT now(),
  updatedAt timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT service_appointments_pkey PRIMARY KEY (appointmentID),
  CONSTRAINT service_appointments_workshopID_fkey FOREIGN KEY (workshopID) REFERENCES public.workshop_profiles(workshopID),
  CONSTRAINT service_appointments_userID_fkey FOREIGN KEY (userID) REFERENCES public.users(userID),
  CONSTRAINT service_appointments_vehicleID_fkey FOREIGN KEY (vehicleID) REFERENCES public.vehicles(vehicleID),
  CONSTRAINT service_appointments_assignedMechanicID_fkey FOREIGN KEY (assignedMechanicID) REFERENCES public.staff_accounts(staffID)
);
CREATE TABLE public.emergency_appointments (
  appointmentID uuid NOT NULL, transportMethod character varying NOT NULL,
  customerETA timestamp with time zone NOT NULL, faultCode character varying,
  bayNumber character varying, emergencyStatus emergency_status_enum NOT NULL DEFAULT 'Pending Acceptance',
  createdAt timestamp with time zone NOT NULL DEFAULT now(),
  updatedAt timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT emergency_appointments_pkey PRIMARY KEY (appointmentID),
  CONSTRAINT emergency_appointments_appointmentID_fkey FOREIGN KEY (appointmentID) REFERENCES public.service_appointments(appointmentID)
);
CREATE TABLE public.diagnostic_checklists (
  checklistID uuid NOT NULL DEFAULT gen_random_uuid(), appointmentID uuid NOT NULL UNIQUE,
  completionStatus boolean NOT NULL DEFAULT false,
  createdAt timestamp with time zone NOT NULL DEFAULT now(),
  updatedAt timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT diagnostic_checklists_pkey PRIMARY KEY (checklistID),
  CONSTRAINT diagnostic_checklists_appointmentID_fkey FOREIGN KEY (appointmentID) REFERENCES public.service_appointments(appointmentID)
);
CREATE TABLE public.service_tasks (
  taskID uuid NOT NULL DEFAULT gen_random_uuid(), checklistID uuid NOT NULL,
  description text NOT NULL, status service_task_status_enum NOT NULL DEFAULT 'Pending',
  orderIndex integer NOT NULL DEFAULT 0,
  createdAt timestamp with time zone NOT NULL DEFAULT now(),
  updatedAt timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT service_tasks_pkey PRIMARY KEY (taskID),
  CONSTRAINT service_tasks_checklistID_fkey FOREIGN KEY (checklistID) REFERENCES public.diagnostic_checklists(checklistID)
);
CREATE TABLE public.dtc_protocol_templates (
  id uuid NOT NULL DEFAULT gen_random_uuid(), dtcCode character varying NOT NULL UNIQUE,
  description text NOT NULL, severity character varying NOT NULL DEFAULT 'Medium',
  systemCategory character varying NOT NULL, defaultTasks jsonb NOT NULL,
  createdAt timestamp with time zone NOT NULL DEFAULT now(),
  updatedAt timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT dtc_protocol_templates_pkey PRIMARY KEY (id)
);
