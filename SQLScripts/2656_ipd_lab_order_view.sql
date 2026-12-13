/* ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════
   2656  IPD Patient > LAB / Radiology: the view (eye) icon works on the LAB order (IPD bill no, e.g. IPD/HO2627000004)
         and the report prints by the B2C report rule (B2C Order List > Print Lab Report: approved tests only, the report
         the approved tests make - Lab Report first, then Microbiology Report).
         Web only: IpdLab/OrderResults and IpdLab/ReportPdf, both under the existing control IPD.PATIENT > LAB_REPORT
         (2637; no new control, no role is granted anything). Re-runnable.
   ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════ */
SET NOCOUNT ON;
DECLARE @co INT, @pp INT, @rep INT;
DECLARE cc CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT CompanyId FROM dbo.PageMaster WHERE Page_Code = N'IPD.PATIENT';
OPEN cc; FETCH NEXT FROM cc INTO @co;
WHILE @@FETCH_STATUS = 0
BEGIN
    SELECT @pp = Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.PATIENT' AND CompanyId = @co;
    SET @rep = NULL;
    SELECT @rep = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @pp AND Control_Code = 'LAB_REPORT';
    IF @rep IS NOT NULL
    BEGIN
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pp, @Control_ID = @rep, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdLab', @Action = N'OrderResults', @Source = 'SEED';
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pp, @Control_ID = @rep, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdLab', @Action = N'ReportPdf', @Source = 'SEED';
    END
    FETCH NEXT FROM cc INTO @co;
END
CLOSE cc; DEALLOCATE cc;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
