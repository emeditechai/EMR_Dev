-- ============================================================================================================
-- Migration: 2635_hospital_settings_lab_custom_print.sql  (2026-12-11)
-- Hospital Settings > LAB > Report Printing: "Custom Print on LAB Report Print Button"
-- (HospitalSettings.LabReportCustomPrint, per branch, default 1 = Yes).
--   Yes: LAB > Lab Report Dispatch > Action > Numeric Report Print opens the custom print picker (SQLScripts/2613) when the
--        bill has more than one test - Default Print, or only the ticked tests on the same page / Test Category-wise.
--   No:  the Print button prints the whole report straight away (the Default Print), no picker.
-- The same setting drives LAB > Lab Report Entry > Print Report: Yes = the same picker first (LabReporting/GetReportTestsJson,
-- PrintReportPdf tests= / samePage=); No = the print exactly as before. Microbiology Report Entry is not affected.
-- GetReportTestsJson goes with the existing report-print control of LabReporting/PrintReportPdf on every page that maps it -
-- no new control, no new grant.
-- The default keeps today's behaviour (the picker). Shown and edited on the LAB tab (view and edit). Safe to re-run.
-- ============================================================================================================
IF COL_LENGTH('dbo.HospitalSettings', 'LabReportCustomPrint') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD LabReportCustomPrint BIT NOT NULL
        CONSTRAINT DF_HospitalSettings_LabReportCustomPrint DEFAULT (1);
GO
-- LabReporting/GetReportTestsJson: the control of LabReporting/PrintReportPdf, page by page
DECLARE @page INT, @ctl INT;
DECLARE pc CURSOR LOCAL FAST_FORWARD FOR
    SELECT DISTINCT Page_ID, Control_ID FROM dbo.PageEndpointMap
    WHERE Controller = N'LabReporting' AND Action = N'PrintReportPdf' AND Control_ID IS NOT NULL;
OPEN pc; FETCH NEXT FROM pc INTO @page, @ctl;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'GET',
         @Controller = N'LabReporting', @Action = N'GetReportTestsJson', @Source = 'SEED';
    FETCH NEXT FROM pc INTO @page, @ctl;
END
CLOSE pc; DEALLOCATE pc;
GO
PRINT 'Script 2635 applied: Hospital Settings > Custom Print on LAB Report Print Button.';
GO
