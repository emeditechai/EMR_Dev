-- ============================================================================================================
-- Migration: 2678_hospital_settings_doctor_email_phone_mandatory.sql  (2026-12-16)
-- Hospital Settings > LAB > Doctor Master: "Doctor Email & Phone Mandatory"
-- (HospitalSettings.DoctorEmailPhoneMandatory, per branch, default 1 = Yes).
--   Yes: Master > Doctor (Add / Edit) and the Doctor bulk upload require Email ID and Phone Number, as before.
--   No:  both are optional. A doctor without an e-mail is saved with an empty Email ID / Phone Number
--        (DoctorMaster columns stay NOT NULL) and cannot have a login - the "Is Login Required" switch stays disabled
--        until an e-mail is entered (the login signs in with the e-mail, SQLScripts/2307).
-- The branch signed in to decides. The default keeps today's behaviour. Shown and edited on the LAB tab. Safe to re-run.
-- ============================================================================================================
IF COL_LENGTH('dbo.HospitalSettings', 'DoctorEmailPhoneMandatory') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD DoctorEmailPhoneMandatory BIT NOT NULL
        CONSTRAINT DF_HospitalSettings_DoctorEmailPhoneMandatory DEFAULT (1);
GO
PRINT 'Script 2678 applied: Hospital Settings > Doctor Email & Phone Mandatory.';
GO
