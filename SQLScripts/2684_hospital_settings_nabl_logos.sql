-- ============================================================================================================
-- Migration: 2684_hospital_settings_nabl_logos.sql  (2026-12-16)
-- Hospital Settings > Hospital Identity: up to two NABL logos per branch, below the Hospital Logo.
-- The file is kept exactly as uploaded (no resize / re-encode) under wwwroot/uploads/logos; the path is stored here.
-- Hospital Settings "Copy from Head Office" copies these columns like LogoPath (it copies every column).
-- Safe to re-run.
-- ============================================================================================================
IF COL_LENGTH('dbo.HospitalSettings', 'NablLogoPath1') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD NablLogoPath1 NVARCHAR(500) NULL;
GO
IF COL_LENGTH('dbo.HospitalSettings', 'NablLogoPath2') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD NablLogoPath2 NVARCHAR(500) NULL;
GO
PRINT '2684 Hospital Settings NABL logos - done.';
GO
