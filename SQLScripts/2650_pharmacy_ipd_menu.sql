/* 2650  Pharmacy menu: new sub-menu "IPD" (Pharmacy > IPD) and the page IPD Issue (Medicine Indents) moves into it from
   Pharmacy > Sales. Page code, controls, endpoint maps and role grants stay as they are (only the menu changes). Re-runnable. */
SET NOCOUNT ON;
GO
DECLARE @co INT, @nav INT, @menu INT;
SELECT @nav = Menu_ID, @co = CompanyId FROM dbo.MenuMaster WHERE Menu_Code = 'PHARMACY';
IF @nav IS NULL THROW 51990, 'Menu PHARMACY is missing (run SQLScripts/2344 first).', 1;
SELECT @menu = Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = 'PHARMACY.IPD';
EXEC dbo.usp_Auth_MenuMaster_Upsert @CompanyId = @co, @Parent_Menu_ID = @nav, @Menu_Type = 'MENU', @Menu_Code = N'PHARMACY.IPD',
     @Title = N'IPD', @Icon = N'bi bi-hospital me-2', @Sort_Order = 25, @UserId = NULL, @Menu_ID = @menu OUTPUT;
UPDATE dbo.PageMaster SET Menu_ID = @menu, Sort_Order = 10 WHERE Page_Code = N'PHARMACY.IPDISSUE';
GO
UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT 'Script 2650 applied: Pharmacy > IPD > IPD Issue (Medicine Indents).';
GO
