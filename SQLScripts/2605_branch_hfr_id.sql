-- ============================================================================================================
-- 2605  ABDM: Health Facility Registry (HFR) ID of each branch - its own page, Settings > ABDM Facility IDs
--       (page SETTINGS.ABDMFACILITY, VIEW / EDIT), apart from Branch Master. No role is granted: give the page to
--       the roles that should keep the IDs in Utility > Roles & Permissions (a super admin always has it).
--   Branchmaster.HfrId                   the branch's facility ID issued by ABDM's Health Facility Registry. Used by
--                                        Scan and Share (the desk QR code) and later to tag health records sent to ABDM.
--   CompanyMaster.HfrSameForAllBranches  1 = one HFR ID is used by every branch of the company: saving it on any branch
--                                        writes it to all of them, and a new branch gets it. 0 (default) = each branch
--                                        has its own.
--   Nothing changes for a company until an HFR ID is entered. Re-runnable.
-- ============================================================================================================
SET NOCOUNT ON;
GO
IF COL_LENGTH('dbo.Branchmaster', 'HfrId') IS NULL
    ALTER TABLE dbo.Branchmaster ADD HfrId NVARCHAR(30) NULL;
GO
IF COL_LENGTH('dbo.CompanyMaster', 'HfrSameForAllBranches') IS NULL
    ALTER TABLE dbo.CompanyMaster ADD HfrSameForAllBranches BIT NOT NULL
        CONSTRAINT DF_CompanyMaster_HfrSameForAllBranches DEFAULT (0);
GO

-- descriptions (picked up by the data dictionary)
DECLARE @d TABLE (t SYSNAME, c SYSNAME, v NVARCHAR(400));
INSERT @d VALUES
 (N'Branchmaster', N'HfrId', N'ABDM Health Facility Registry (HFR) ID of the branch, e.g. IN2710000123; used by ABHA Scan and Share and to tag records sent to ABDM.'),
 (N'CompanyMaster', N'HfrSameForAllBranches', N'1 = one HFR ID for every branch of the company (saving it on a branch updates all, new branches get it); 0 = each branch has its own.');
DECLARE @t SYSNAME, @c SYSNAME, @v NVARCHAR(400);
DECLARE dc CURSOR LOCAL FAST_FORWARD FOR SELECT t, c, v FROM @d;
OPEN dc;
FETCH NEXT FROM dc INTO @t, @c, @v;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF EXISTS (SELECT 1 FROM sys.extended_properties WHERE class = 1 AND major_id = OBJECT_ID(N'dbo.' + @t) AND name = N'MS_Description'
               AND minor_id = COLUMNPROPERTY(OBJECT_ID(N'dbo.' + @t), @c, 'ColumnId'))
        EXEC sys.sp_updateextendedproperty @name = N'MS_Description', @value = @v, @level0type = N'SCHEMA', @level0name = N'dbo',
             @level1type = N'TABLE', @level1name = @t, @level2type = N'COLUMN', @level2name = @c;
    ELSE
        EXEC sys.sp_addextendedproperty @name = N'MS_Description', @value = @v, @level0type = N'SCHEMA', @level0name = N'dbo',
             @level1type = N'TABLE', @level1name = @t, @level2type = N'COLUMN', @level2name = @c;
    FETCH NEXT FROM dc INTO @t, @c, @v;
END
CLOSE dc;
DEALLOCATE dc;
GO
-- ── menu: Settings > ABDM Facility IDs (just below Branch Master) ─────────────────────────────────────────
DECLARE @co INT, @settings INT, @page INT, @view INT, @edit INT;
DECLARE co CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT CompanyId FROM dbo.MenuMaster WHERE Menu_Code = 'SETTINGS';
OPEN co; FETCH NEXT FROM co INTO @co;
WHILE @@FETCH_STATUS = 0
BEGIN
    SELECT @settings = Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = 'SETTINGS' AND CompanyId = @co;
    SET @page = NULL;
    EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = @co, @Menu_ID = @settings, @Page_Code = N'SETTINGS.ABDMFACILITY',
         @Title = N'ABDM Facility IDs', @Controller = N'AbdmFacility', @Action = N'Index',
         @Show_In_Menu = 1, @Sort_Order = 25, @Icon = N'bi bi-hospital me-2', @Route_Values = NULL, @Link_Target = NULL, @UserId = NULL, @Page_ID = @page OUTPUT;
    SET @view = NULL; SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
    IF @view IS NULL EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'VIEW', @Title = N'Open page', @Sort_Order = 10, @Control_ID = @view OUTPUT;
    SET @edit = NULL; SELECT @edit = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'EDIT';
    IF @edit IS NULL EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'EDIT', @Title = N'Save HFR IDs', @Sort_Order = 20, @Control_ID = @edit OUTPUT;
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'AbdmFacility', @Action = N'Index', @Source = 'SEED';
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @edit, @App = 'WEB', @Http_Method = 'POST', @Controller = N'AbdmFacility', @Action = N'Save', @Source = 'SEED';
    FETCH NEXT FROM co INTO @co;
END
CLOSE co; DEALLOCATE co;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO

PRINT 'Script 2605 applied: ABDM facility (HFR) ID per branch, Settings > ABDM Facility IDs.';
GO
