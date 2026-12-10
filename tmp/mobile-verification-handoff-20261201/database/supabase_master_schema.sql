-- ==============================================================================
-- CarCare Integrated Ecosystem - Master Supabase PostgreSQL Schema
-- Based on Master UML Class Diagram (Mobile Client + Workshop Portal)
-- ==============================================================================

-- 1. Enable Required Extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ------------------------------------------------------------------------------
-- 2. Drop existing tables if recreating (ordered by dependency)
-- ------------------------------------------------------------------------------
DROP TABLE IF EXISTS service_tasks CASCADE;
DROP TABLE IF EXISTS diagnostic_checklists CASCADE;
DROP TABLE IF EXISTS emergency_appointments CASCADE;
DROP TABLE IF EXISTS service_appointments CASCADE;
DROP TABLE IF EXISTS diagnostic_trouble_codes CASCADE;
DROP TABLE IF EXISTS service_intervals CASCADE;
DROP TABLE IF EXISTS vehicles CASCADE;
DROP TABLE IF EXISTS users CASCADE;
DROP TABLE IF EXISTS staff_accounts CASCADE;
DROP TABLE IF EXISTS workshop_profiles CASCADE;
DROP TABLE IF EXISTS dtc_protocol_templates CASCADE;

-- ------------------------------------------------------------------------------
-- 3. Custom Enum Types
-- ------------------------------------------------------------------------------
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'account_status_enum') THEN
        CREATE TYPE account_status_enum AS ENUM ('Pending', 'Active', 'Suspended');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'staff_role_enum') THEN
        CREATE TYPE staff_role_enum AS ENUM ('Admin', 'Foreman', 'Mechanic');
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'appointment_status_enum') THEN
        CREATE TYPE appointment_status_enum AS ENUM (
            'Pending Approval',
            'Confirmed',
            'In Progress',
            'On Hold (Missing Parts)',
            'Service Completed',
            'Cancelled'
        );
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'emergency_status_enum') THEN
        CREATE TYPE emergency_status_enum AS ENUM (
            'Pending Acceptance',
            'Waiting for Arrival',
            'Vehicle Arrived',
            'Resolved',
            'Ignored/Missed'
        );
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'service_task_status_enum') THEN
        CREATE TYPE service_task_status_enum AS ENUM ('Pending', 'Completed', 'Missing Parts');
    END IF;
END $$;

-- ------------------------------------------------------------------------------
-- 4. User Table (External Customer Client / Driver)
-- Class Diagram: User (+userID, +email, +password, +status)
-- ------------------------------------------------------------------------------
CREATE TABLE users (
    "userID" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "email" VARCHAR(255) NOT NULL UNIQUE,
    "password" VARCHAR(255) NOT NULL,
    "name" VARCHAR(255) NOT NULL DEFAULT 'CarCare Driver',
    "phone" VARCHAR(50),
    "status" INT NOT NULL DEFAULT 1, -- 1: Active, 0: Suspended / Inactive
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 5. Vehicle Table (Owned by User, generates DTC, has ServiceInterval)
-- Class Diagram: Vehicle (+vehicleID, +licensePlateNo, +make, +model, +modelYear, +mileage, +telemetry)
-- ------------------------------------------------------------------------------
CREATE TABLE vehicles (
    "vehicleID" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "userID" UUID NOT NULL REFERENCES users("userID") ON DELETE CASCADE,
    "licensePlateNo" VARCHAR(50) NOT NULL UNIQUE,
    "make" VARCHAR(100) NOT NULL,
    "model" VARCHAR(100) NOT NULL,
    "modelYear" INT NOT NULL,
    "mileage" INT NOT NULL DEFAULT 0,
    "telemetry" JSONB NOT NULL DEFAULT '{}'::jsonb, -- Map<String, dynamic> OBD2 PIDs & metrics
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 6. ServiceInterval Table (Vehicle Component Maintenance Tracking)
-- Class Diagram: ServiceInterval (+componentID, +componentName, +mileageThreshold, +timeThreshold)
-- ------------------------------------------------------------------------------
CREATE TABLE service_intervals (
    "componentID" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "vehicleID" UUID NOT NULL REFERENCES vehicles("vehicleID") ON DELETE CASCADE,
    "componentName" VARCHAR(150) NOT NULL,
    "mileageThreshold" INT NOT NULL,     -- Interval in kilometers (e.g., 10000 KM)
    "timeThreshold" INT NOT NULL,        -- Interval in days/months (e.g., 180 days)
    "lastServicedMileage" INT NOT NULL DEFAULT 0,
    "lastServicedDate" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 7. DiagnosticTroubleCode Table (Generated by Vehicle via OBD2 scanner)
-- Class Diagram: DiagnosticTroubleCode (+dtcID, +code, +severityLevel)
-- ------------------------------------------------------------------------------
CREATE TABLE diagnostic_trouble_codes (
    "dtcID" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "vehicleID" UUID NOT NULL REFERENCES vehicles("vehicleID") ON DELETE CASCADE,
    "code" VARCHAR(50) NOT NULL,
    "severityLevel" INT NOT NULL DEFAULT 2, -- 1: Low, 2: Medium, 3: High, 4: Critical
    "description" TEXT,
    "isResolved" BOOLEAN NOT NULL DEFAULT FALSE,
    "triggeredAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 8. WorkshopProfile Table (Workshop Business Entity)
-- Class Diagram: WorkshopProfile (+workshopID, +businessName, +regNumber, +email, +address, +accountStatus)
-- ------------------------------------------------------------------------------
CREATE TABLE workshop_profiles (
    "workshopID" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "businessName" VARCHAR(255) NOT NULL,
    "regNumber" VARCHAR(100) NOT NULL UNIQUE,
    "email" VARCHAR(255) NOT NULL,
    "address" TEXT NOT NULL,
    "accountStatus" account_status_enum NOT NULL DEFAULT 'Pending',
    "booking_enabled" BOOLEAN NOT NULL DEFAULT TRUE,
    "latitude" DOUBLE PRECISION,
    "longitude" DOUBLE PRECISION,
    "opening_time" VARCHAR(10) NOT NULL DEFAULT '09:00',
    "closing_time" VARCHAR(10) NOT NULL DEFAULT '18:00',
    "slot_capacity" INT NOT NULL DEFAULT 2,
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 9. StaffAccount Table (Workshop Personnel: Admin, Foreman, Mechanic)
-- Class Diagram: StaffAccount (+staffID, +name, +email, +password, +role, +verificationToken, +tokenExpiry)
-- ------------------------------------------------------------------------------
CREATE TABLE staff_accounts (
    "staffID" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "workshopID" UUID NOT NULL REFERENCES workshop_profiles("workshopID") ON DELETE CASCADE,
    "name" VARCHAR(255) NOT NULL,
    "email" VARCHAR(255) NOT NULL UNIQUE,
    "password" VARCHAR(255) NOT NULL, -- bcrypt hashed
    "role" staff_role_enum NOT NULL DEFAULT 'Mechanic',
    "verificationToken" VARCHAR(255),
    "tokenExpiry" TIMESTAMPTZ,
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 10. ServiceAppointment Table (Booked by User, assigned to Mechanic)
-- Class Diagram: ServiceAppointment (+appointmentID, +vehicle, +dateTime, +status)
-- ------------------------------------------------------------------------------
CREATE TABLE service_appointments (
    "appointmentID" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "workshopID" UUID NOT NULL REFERENCES workshop_profiles("workshopID") ON DELETE CASCADE,
    "userID" UUID NOT NULL REFERENCES users("userID") ON DELETE CASCADE,
    "vehicleID" UUID NOT NULL REFERENCES vehicles("vehicleID") ON DELETE CASCADE,
    "assignedMechanicID" UUID REFERENCES staff_accounts("staffID") ON DELETE SET NULL,
    "dateTime" TIMESTAMPTZ NOT NULL,
    "status" INT NOT NULL DEFAULT 0, -- 0: Pending Approval, 1: Confirmed, 2: In Progress, 3: On Hold, 4: Completed, 5: Cancelled
    "statusText" appointment_status_enum NOT NULL DEFAULT 'Pending Approval',
    "notes" TEXT,
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 11. EmergencyAppointment Table (Specialized ServiceAppointment Inheritance)
-- Class Diagram: EmergencyAppointment (+transportMethod, +customerETA)
-- ------------------------------------------------------------------------------
CREATE TABLE emergency_appointments (
    "appointmentID" UUID PRIMARY KEY REFERENCES service_appointments("appointmentID") ON DELETE CASCADE,
    "transportMethod" VARCHAR(100) NOT NULL,
    "customerETA" TIMESTAMPTZ NOT NULL,
    "faultCode" VARCHAR(50),
    "bayNumber" VARCHAR(50),
    "emergencyStatus" emergency_status_enum NOT NULL DEFAULT 'Pending Acceptance',
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 12. DiagnosticChecklist Table (1-to-1 with ServiceAppointment)
-- Class Diagram: DiagnosticChecklist (+checklistID, +completionStatus)
-- ------------------------------------------------------------------------------
CREATE TABLE diagnostic_checklists (
    "checklistID" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "appointmentID" UUID NOT NULL UNIQUE REFERENCES service_appointments("appointmentID") ON DELETE CASCADE,
    "completionStatus" BOOLEAN NOT NULL DEFAULT FALSE,
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 13. ServiceTask Table (Step-by-step checklist tasks)
-- Class Diagram: ServiceTask (+taskID, +description, +status)
-- ------------------------------------------------------------------------------
CREATE TABLE service_tasks (
    "taskID" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "checklistID" UUID NOT NULL REFERENCES diagnostic_checklists("checklistID") ON DELETE CASCADE,
    "description" TEXT NOT NULL,
    "status" service_task_status_enum NOT NULL DEFAULT 'Pending',
    "orderIndex" INT NOT NULL DEFAULT 0,
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 14. DtcProtocolTemplate Table (Diagnostic Synthesis Engine)
-- ------------------------------------------------------------------------------
CREATE TABLE dtc_protocol_templates (
    "id" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "dtcCode" VARCHAR(50) NOT NULL UNIQUE,
    "description" TEXT NOT NULL,
    "severity" VARCHAR(50) NOT NULL DEFAULT 'Medium',
    "systemCategory" VARCHAR(100) NOT NULL,
    "defaultTasks" JSONB NOT NULL,
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 15. Indexes for High Performance & Real-Time Lookups
-- ------------------------------------------------------------------------------
CREATE INDEX idx_vehicles_user ON vehicles("userID");
CREATE INDEX idx_vehicles_license ON vehicles("licensePlateNo");
CREATE INDEX idx_intervals_vehicle ON service_intervals("vehicleID");
CREATE INDEX idx_dtc_vehicle ON diagnostic_trouble_codes("vehicleID");
CREATE INDEX idx_dtc_code ON diagnostic_trouble_codes("code");
CREATE INDEX idx_staff_workshop ON staff_accounts("workshopID");
CREATE INDEX idx_staff_email ON staff_accounts("email");
CREATE INDEX idx_staff_role ON staff_accounts("role");
CREATE INDEX idx_appointments_workshop ON service_appointments("workshopID");
CREATE INDEX idx_appointments_user ON service_appointments("userID");
CREATE INDEX idx_appointments_vehicle ON service_appointments("vehicleID");
CREATE INDEX idx_appointments_mechanic ON service_appointments("assignedMechanicID");
CREATE INDEX idx_appointments_status ON service_appointments("statusText");
CREATE INDEX idx_emergency_status ON emergency_appointments("emergencyStatus");
CREATE INDEX idx_checklist_appt ON diagnostic_checklists("appointmentID");
CREATE INDEX idx_tasks_checklist ON service_tasks("checklistID");

-- ------------------------------------------------------------------------------
-- 16. Automated updatedAt Trigger
-- ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION update_updated_at_column()
RETURNS TRIGGER AS $$
BEGIN
    NEW."updatedAt" = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DO $$ 
DECLARE
    tbl text;
BEGIN
    FOR tbl IN 
        SELECT tablename FROM pg_tables 
        WHERE schemaname = 'public' 
        AND tablename IN (
            'users', 'vehicles', 'service_intervals', 'diagnostic_trouble_codes',
            'workshop_profiles', 'staff_accounts', 'service_appointments',
            'emergency_appointments', 'diagnostic_checklists', 'service_tasks',
            'dtc_protocol_templates'
        )
    LOOP
        EXECUTE format('DROP TRIGGER IF EXISTS trg_update_%I ON %I;', tbl, tbl);
        EXECUTE format('CREATE TRIGGER trg_update_%I BEFORE UPDATE ON %I FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();', tbl, tbl);
    END LOOP;
END $$;

-- ------------------------------------------------------------------------------
-- 17. Enable Supabase Realtime Broadcasting
-- ------------------------------------------------------------------------------
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE service_appointments;
        ALTER PUBLICATION supabase_realtime ADD TABLE emergency_appointments;
        ALTER PUBLICATION supabase_realtime ADD TABLE diagnostic_trouble_codes;
        ALTER PUBLICATION supabase_realtime ADD TABLE service_tasks;
    END IF;
EXCEPTION
    WHEN duplicate_object THEN NULL;
END $$;
