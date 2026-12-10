-- ==============================================================================
-- CarCare Migration: Add Operating Hours & Slot Capacity to Workshop Profiles
-- ==============================================================================

ALTER TABLE workshop_profiles 
ADD COLUMN IF NOT EXISTS opening_time VARCHAR(10) NOT NULL DEFAULT '09:00',
ADD COLUMN IF NOT EXISTS closing_time VARCHAR(10) NOT NULL DEFAULT '18:00',
ADD COLUMN IF NOT EXISTS slot_capacity INT NOT NULL DEFAULT 2;

COMMENT ON COLUMN workshop_profiles.opening_time IS 'Workshop daily opening time in HH:mm format (e.g. 09:00)';
COMMENT ON COLUMN workshop_profiles.closing_time IS 'Workshop daily closing time in HH:mm format (e.g. 18:00)';
COMMENT ON COLUMN workshop_profiles.slot_capacity IS 'Maximum number of cars accepted per 1-hour timeslot';
