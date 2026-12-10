-- ==============================================================================
-- CarCare Online Workshop Portal - Initial Database Schema Migration
-- Migration: 001_initial_schema.sql
-- Target DB: PostgreSQL 14+ / Supabase
-- ==============================================================================

-- Enable UUID extension if not already enabled
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ------------------------------------------------------------------------------
-- 1. Custom Enum Types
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
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'dtc_severity_enum') THEN
        CREATE TYPE dtc_severity_enum AS ENUM ('Low', 'Medium', 'High', 'Critical');
    END IF;
END $$;

-- ------------------------------------------------------------------------------
-- 2. WorkshopProfile Table
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS workshop_profiles (
    "workshopID" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "businessName" VARCHAR(255) NOT NULL,
    "regNumber" VARCHAR(100) NOT NULL UNIQUE,
    "contactEmail" VARCHAR(255) NOT NULL,
    "address" TEXT NOT NULL,
    "accountStatus" account_status_enum NOT NULL DEFAULT 'Pending',
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 3. StaffAccount Table
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS staff_accounts (
    "staffID" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "workshopID" UUID NOT NULL REFERENCES workshop_profiles("workshopID") ON DELETE CASCADE,
    "name" VARCHAR(255) NOT NULL,
    "email" VARCHAR(255) NOT NULL UNIQUE,
    "passwordHash" VARCHAR(255) NOT NULL,
    "role" staff_role_enum NOT NULL DEFAULT 'Mechanic',
    "verificationToken" VARCHAR(255),
    "tokenExpiry" TIMESTAMPTZ,
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 4. ServiceAppointment Table
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS service_appointments (
    "appointmentID" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "workshopID" UUID NOT NULL REFERENCES workshop_profiles("workshopID") ON DELETE CASCADE,
    "customerID" UUID NOT NULL,
    "vehicleID" UUID NOT NULL,
    "dateTime" TIMESTAMPTZ NOT NULL,
    "status" appointment_status_enum NOT NULL DEFAULT 'Pending Approval',
    "assignedMechanicID" UUID REFERENCES staff_accounts("staffID") ON DELETE SET NULL,
    "notes" TEXT,
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 5. EmergencyAppointment Table (Specialized ServiceAppointment)
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS emergency_appointments (
    "appointmentID" UUID PRIMARY KEY REFERENCES service_appointments("appointmentID") ON DELETE CASCADE,
    "customerETA" TIMESTAMPTZ NOT NULL,
    "transportMethod" VARCHAR(100) NOT NULL,
    "faultCode" VARCHAR(50) NOT NULL,
    "emergencyStatus" emergency_status_enum NOT NULL DEFAULT 'Pending Acceptance',
    "bayNumber" VARCHAR(50),
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 6. DiagnosticChecklist Table
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS diagnostic_checklists (
    "checklistID" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "appointmentID" UUID NOT NULL UNIQUE REFERENCES service_appointments("appointmentID") ON DELETE CASCADE,
    "completionStatus" BOOLEAN NOT NULL DEFAULT FALSE,
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 7. ServiceTask Table
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS service_tasks (
    "taskID" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "checklistID" UUID NOT NULL REFERENCES diagnostic_checklists("checklistID") ON DELETE CASCADE,
    "description" TEXT NOT NULL,
    "status" service_task_status_enum NOT NULL DEFAULT 'Pending',
    "orderIndex" INTEGER NOT NULL DEFAULT 0,
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 8. DtcProtocolTemplate Table (DTC Catalog & Automated Checklist Generator)
-- ------------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS dtc_protocol_templates (
    "id" UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    "dtcCode" VARCHAR(50) NOT NULL UNIQUE,
    "description" TEXT NOT NULL,
    "severity" dtc_severity_enum NOT NULL DEFAULT 'Medium',
    "systemCategory" VARCHAR(100) NOT NULL,
    "defaultTasks" JSONB NOT NULL,
    "createdAt" TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    "updatedAt" TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ------------------------------------------------------------------------------
-- 9. Performance Indexes
-- ------------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_staff_workshop ON staff_accounts("workshopID");
CREATE INDEX IF NOT EXISTS idx_staff_email ON staff_accounts("email");
CREATE INDEX IF NOT EXISTS idx_staff_role ON staff_accounts("role");
CREATE INDEX IF NOT EXISTS idx_appointment_workshop ON service_appointments("workshopID");
CREATE INDEX IF NOT EXISTS idx_appointment_status ON service_appointments("status");
CREATE INDEX IF NOT EXISTS idx_appointment_assigned ON service_appointments("assignedMechanicID");
CREATE INDEX IF NOT EXISTS idx_appointment_customer ON service_appointments("customerID");
CREATE INDEX IF NOT EXISTS idx_emergency_status ON emergency_appointments("emergencyStatus");
CREATE INDEX IF NOT EXISTS idx_emergency_fault_code ON emergency_appointments("faultCode");
CREATE INDEX IF NOT EXISTS idx_checklist_appointment ON diagnostic_checklists("appointmentID");
CREATE INDEX IF NOT EXISTS idx_tasks_checklist ON service_tasks("checklistID");
CREATE INDEX IF NOT EXISTS idx_dtc_template_code ON dtc_protocol_templates("dtcCode");

-- ------------------------------------------------------------------------------
-- 10. Automated updated_at Trigger
-- ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION update_updated_at_column()
RETURNS TRIGGER AS $$
BEGIN
    NEW."updatedAt" = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_update_workshop_profiles ON workshop_profiles;
CREATE TRIGGER trg_update_workshop_profiles
    BEFORE UPDATE ON workshop_profiles
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

DROP TRIGGER IF EXISTS trg_update_staff_accounts ON staff_accounts;
CREATE TRIGGER trg_update_staff_accounts
    BEFORE UPDATE ON staff_accounts
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

DROP TRIGGER IF EXISTS trg_update_service_appointments ON service_appointments;
CREATE TRIGGER trg_update_service_appointments
    BEFORE UPDATE ON service_appointments
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

DROP TRIGGER IF EXISTS trg_update_emergency_appointments ON emergency_appointments;
CREATE TRIGGER trg_update_emergency_appointments
    BEFORE UPDATE ON emergency_appointments
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

DROP TRIGGER IF EXISTS trg_update_diagnostic_checklists ON diagnostic_checklists;
CREATE TRIGGER trg_update_diagnostic_checklists
    BEFORE UPDATE ON diagnostic_checklists
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

DROP TRIGGER IF EXISTS trg_update_service_tasks ON service_tasks;
CREATE TRIGGER trg_update_service_tasks
    BEFORE UPDATE ON service_tasks
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

DROP TRIGGER IF EXISTS trg_update_dtc_protocol_templates ON dtc_protocol_templates;
CREATE TRIGGER trg_update_dtc_protocol_templates
    BEFORE UPDATE ON dtc_protocol_templates
    FOR EACH ROW EXECUTE FUNCTION update_updated_at_column();

-- ------------------------------------------------------------------------------
-- 11. Supabase Realtime Publication Setup
-- ------------------------------------------------------------------------------
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE service_appointments;
        ALTER PUBLICATION supabase_realtime ADD TABLE emergency_appointments;
        ALTER PUBLICATION supabase_realtime ADD TABLE service_tasks;
    END IF;
EXCEPTION
    WHEN duplicate_object THEN NULL;
END $$;
