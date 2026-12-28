-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
-- 2717  IPD > Current Billing Estimation: encrypted print address
--   The estimate prints are opened from the page with the "estimate till" date chosen there, so the page first asks
--   IpdEstimation/PrintLink for the encrypted Print address (CLAUDE.md: no plain query string in a page URL).
--   PrintLink (GET) is mapped under IPD.ESTIMATION / VIEW, as Print is. No role is granted. Needs 2424. Safe to re-run.
-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
SET NOCOUNT ON;
DECLARE @page INT, @view INT;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.ESTIMATION';
OPEN c; FETCH NEXT FROM c INTO @page;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @view = NULL; SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
    IF @view IS NOT NULL
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdEstimation', @Action = N'PrintLink', @Source = 'SEED';
    FETCH NEXT FROM c INTO @page;
END
CLOSE c; DEALLOCATE c;
GO
UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2717 IPD estimate print link - done.';
GO
