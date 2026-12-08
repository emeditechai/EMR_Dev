-- =====================================================================================================================
-- 2615  Hospital Settings > LAB: Print Conditions of Reporting (per branch)
--
--   LabReportConditionsPrintRequired  Yes = the lab report (Lab Report / Microbiology Report PDF - printed, e-mailed,
--                                     WhatsApp, patient app) ends with the "Conditions of Reporting" page.
--                                     No (default) = the page is left out; the report ends with its last test.
-- Safe to re-run.
-- =====================================================================================================================
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.HospitalSettings', 'LabReportConditionsPrintRequired') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD LabReportConditionsPrintRequired BIT NOT NULL
        CONSTRAINT DF_HospitalSettings_LabReportConditionsPrintRequired DEFAULT (0);
GO
