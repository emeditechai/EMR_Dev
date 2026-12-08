-- ====================================================================================================
-- Script: 2613_lab_report_dispatch_numeric_test_picker.sql
-- LAB > Lab Report Dispatch > Action > Numeric Report Print: a bill with more than one test opens a test picker -
-- "Default Print" prints the whole report as before (every Test Category on a new page); "Print Selected on Same Page"
-- prints only the ticked tests, one after another on the same page (PrintReportPdf tests= / samePage=).
-- The picker reads the tests from the new web endpoint LabReportDispatch/GetReportTestsJson, which goes with the page's
-- existing report-print permission (the control of PrintReportPdf) - no new control, no new grant.
-- The data comes from the existing reporting API (usp_LabReporting_GetDetail / print meta); no table or procedure changes.
-- Safe to re-run.
-- ====================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

DECLARE @page INT, @ctl INT;
DECLARE pc CURSOR LOCAL FAST_FORWARD FOR SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'LAB.LABREPORTDISPATCH';
OPEN pc; FETCH NEXT FROM pc INTO @page;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @ctl = (SELECT TOP 1 Control_ID FROM dbo.PageEndpointMap WHERE Page_ID = @page AND Controller = N'LabReportDispatch' AND Action = N'PrintReportPdf');
    IF @ctl IS NOT NULL
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'GET',
             @Controller = N'LabReportDispatch', @Action = N'GetReportTestsJson', @Source = 'SEED';
    FETCH NEXT FROM pc INTO @page;
END
CLOSE pc; DEALLOCATE pc;
GO
