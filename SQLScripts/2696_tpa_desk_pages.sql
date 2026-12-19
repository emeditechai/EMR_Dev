-- ============================================================================================================
-- Migration: 2696_tpa_desk_pages.sql  (2026-12-19)
-- TPA cashless plan, phases 2-9 (simple form): pages, controls and endpoints. No grants are seeded: give them in
-- Role Permissions.
--   IPD > Insurance Desk (IPD.TPADESK): VIEW (worklist with status tiles, the case page); CASE (intimation, policy check,
--         consent, codes, investigation, notes / handover / visits / counselling / grievance, take the case, convert to
--         cash); ALL_BRANCHES (see every branch - the central claims team).
--   IPD > TPA Bulk Settlement (IPD.TPASETTLE): VIEW; SETTLE (one UTR for many claims).
--   IPD > TPA MIS (IPD.TPAMIS): VIEW (turnaround, deductions, pending, receivable); ALL_BRANCHES.
-- Needs 2542. Safe to re-run.
-- ============================================================================================================
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO
DROP PROCEDURE IF EXISTS #ipd_page;
GO
CREATE PROCEDURE #ipd_page
    @MenuCode NVARCHAR(60), @PageCode NVARCHAR(60), @Title NVARCHAR(150), @Controller NVARCHAR(60), @Action NVARCHAR(60), @Sort INT, @Icon NVARCHAR(60),
    @ViewGets NVARCHAR(400), @Controls NVARCHAR(MAX) = NULL, @ShowInMenu BIT = 1
AS
BEGIN
    DECLARE @nav INT = (SELECT Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = @MenuCode AND CompanyId = 1), @page INT, @view INT, @ctl INT, @a NVARCHAR(60);
    IF @nav IS NULL THROW 58290, 'A menu is missing (IPD / MASTER.IPD_MASTER).', 1;
    EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = 1, @Menu_ID = @nav, @Page_Code = @PageCode, @Title = @Title, @Controller = @Controller, @Action = @Action,
         @Show_In_Menu = @ShowInMenu, @Sort_Order = @Sort, @Icon = @Icon, @Route_Values = NULL, @Link_Target = NULL, @UserId = NULL, @Page_ID = @page OUTPUT;
    SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
    IF @view IS NULL EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'VIEW', @Title = N'Open page', @Sort_Order = 10, @Control_ID = @view OUTPUT;
    DECLARE v CURSOR LOCAL FAST_FORWARD FOR SELECT value FROM STRING_SPLIT(@ViewGets, ',') WHERE value <> N'';
    OPEN v; FETCH NEXT FROM v INTO @a;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = @Controller, @Action = @a, @Source = 'SEED';
        FETCH NEXT FROM v INTO @a;
    END
    CLOSE v; DEALLOCATE v;
    -- controls: "CODE|Title|Sort|Action1,Action2;CODE2|..."
    DECLARE @line NVARCHAR(MAX), @code NVARCHAR(30), @ct NVARCHAR(200), @cs INT, @acts NVARCHAR(400), @one NVARCHAR(60);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT value FROM STRING_SPLIT(ISNULL(@Controls, N''), ';') WHERE value <> N'';
    OPEN c; FETCH NEXT FROM c INTO @line;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SELECT @code = JSON_VALUE(j, '$[0]'), @ct = JSON_VALUE(j, '$[1]'), @cs = JSON_VALUE(j, '$[2]'), @acts = JSON_VALUE(j, '$[3]')
        FROM (SELECT N'["' + REPLACE(REPLACE(@line, N'"', N'\"'), N'|', N'","') + N'"]' AS j) x;
        SET @ctl = NULL;
        EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = @code, @Title = @ct, @Sort_Order = @cs, @Control_ID = @ctl OUTPUT;
        DECLARE e CURSOR LOCAL FAST_FORWARD FOR SELECT value FROM STRING_SPLIT(@acts, ',') WHERE value <> N'';
        OPEN e; FETCH NEXT FROM e INTO @one;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'POST', @Controller = @Controller, @Action = @one, @Source = 'SEED';
            FETCH NEXT FROM e INTO @one;
        END
        CLOSE e; DEALLOCATE e;
        FETCH NEXT FROM c INTO @line;
    END
    CLOSE c; DEALLOCATE c;
END
GO

EXEC #ipd_page @MenuCode = N'IPD', @PageCode = N'IPD.TPADESK', @Title = N'Insurance Desk', @Controller = N'IpdTpaDesk', @Action = N'Index',
     @Sort = 45, @Icon = N'bi bi-clipboard2-pulse me-2', @ViewGets = N'Index,DeskData,Case,CaseData',
     @Controls = N'CASE|Work the TPA case (intimation, policy check, consent, notes, convert to cash)|20|CaseSave,LogAdd,ConvertToCash;ALL_BRANCHES|See all branches (central claims team)|30|';
EXEC #ipd_page @MenuCode = N'IPD', @PageCode = N'IPD.TPASETTLE', @Title = N'TPA Bulk Settlement', @Controller = N'IpdTpaDesk', @Action = N'BulkSettle',
     @Sort = 49, @Icon = N'bi bi-cash-stack me-2', @ViewGets = N'BulkSettle,BulkData',
     @Controls = N'SETTLE|Settle many claims with one payment (UTR)|20|BulkSave';
EXEC #ipd_page @MenuCode = N'IPD', @PageCode = N'IPD.TPAMIS', @Title = N'TPA MIS', @Controller = N'IpdTpaDesk', @Action = N'Mis',
     @Sort = 50, @Icon = N'bi bi-graph-up me-2', @ViewGets = N'Mis,MisData',
     @Controls = N'ALL_BRANCHES|See all branches|20|';
GO
DROP PROCEDURE IF EXISTS #ipd_page;
GO
PRINT 'Script 2696 applied: TPA desk pages.';
GO
