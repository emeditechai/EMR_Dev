-- ============================================================================
-- Migration: 2728_authorization_lab_analyzer_interface_pages.sql
-- Description: LAB > Analyser Connections, Analyser Results (with the raw-message log) and Analyser Test Mapping
--   in the database navigation and the page catalogue, with their controls and every endpoint the screens call mapped.
--     LAB.ANALYZERCONNECTIONS  Sort 66  VIEW, ADD, EDIT, STATUS, COPY (copy to another branch), DELETE
--     LAB.ANALYZERRESULTS      Sort 67  VIEW, REJECT, REPROCESS, MESSAGES (raw message log)
--     LAB.ANALYZERMAPPINGS     Sort 68  VIEW, EDIT (add / edit a code), DELETE, BULK (bulk upload), COPY (copy from another connection)
--   No role or user grant is seeded: who may open the pages is set in Settings > Security > Role Permissions.
--   Run after 2727.
-- ============================================================================
USE [Dev_EMR];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

DECLARE @Pages TABLE (PageCode NVARCHAR(100), Title NVARCHAR(150), Ctrl NVARCHAR(150), InMenu BIT, Sort INT, Icon NVARCHAR(100));
INSERT INTO @Pages VALUES
    (N'LAB.ANALYZERCONNECTIONS', N'Analyser Connections', N'AnalyzerConnections', 1, 66, N'bi bi-ethernet me-2 text-info'),
    (N'LAB.ANALYZERRESULTS',     N'Analyser Results',     N'AnalyzerResults',     1, 67, N'bi bi-inboxes me-2 text-info'),
    (N'LAB.ANALYZERMAPPINGS',    N'Analyser Test Mapping', N'AnalyzerMappings',   1, 68, N'bi bi-list-check me-2 text-info');

DECLARE @Controls TABLE (PageCode NVARCHAR(100), Code VARCHAR(30), Title NVARCHAR(150), Sort INT);
INSERT INTO @Controls VALUES
    (N'LAB.ANALYZERCONNECTIONS', 'ADD',       N'Add connection', 20),
    (N'LAB.ANALYZERCONNECTIONS', 'EDIT',      N'Edit connection', 40),
    (N'LAB.ANALYZERCONNECTIONS', 'STATUS',    N'Activate / Deactivate', 50),
    (N'LAB.ANALYZERCONNECTIONS', 'DELETE',    N'Delete', 60),
    (N'LAB.ANALYZERCONNECTIONS', 'COPY',      N'Copy to another branch', 70),
    (N'LAB.ANALYZERRESULTS',     'REJECT',    N'Reject a result', 20),
    (N'LAB.ANALYZERRESULTS',     'REPROCESS', N'Reprocess unmapped / no-order results', 30),
    (N'LAB.ANALYZERRESULTS',     'MESSAGES',  N'Raw message log', 40),
    (N'LAB.ANALYZERMAPPINGS',    'EDIT',      N'Add / edit a test mapping', 20),
    (N'LAB.ANALYZERMAPPINGS',    'DELETE',    N'Delete a test mapping', 30),
    (N'LAB.ANALYZERMAPPINGS',    'BULK',      N'Bulk upload mapping', 40),
    (N'LAB.ANALYZERMAPPINGS',    'COPY',      N'Copy mapping from another connection', 50);

DECLARE @Map TABLE (PageCode NVARCHAR(100), Method VARCHAR(10), Ctrl NVARCHAR(150), Action NVARCHAR(150), Control VARCHAR(30));
INSERT INTO @Map VALUES
 (N'LAB.ANALYZERCONNECTIONS', 'GET',  'AnalyzerConnections', 'Index',        'VIEW'),
 (N'LAB.ANALYZERCONNECTIONS', 'GET',  'AnalyzerConnections', 'Create',       'ADD'),
 (N'LAB.ANALYZERCONNECTIONS', 'POST', 'AnalyzerConnections', 'Create',       'ADD'),
 (N'LAB.ANALYZERCONNECTIONS', 'GET',  'AnalyzerConnections', 'Edit',         'EDIT'),
 (N'LAB.ANALYZERCONNECTIONS', 'POST', 'AnalyzerConnections', 'Edit',         'EDIT'),
 (N'LAB.ANALYZERCONNECTIONS', 'POST', 'AnalyzerConnections', 'ToggleStatus', 'STATUS'),
 (N'LAB.ANALYZERCONNECTIONS', 'POST', 'AnalyzerConnections', 'Delete',       'DELETE'),
 (N'LAB.ANALYZERCONNECTIONS', 'POST', 'AnalyzerConnections', 'CopyToBranch', 'COPY'),
 (N'LAB.ANALYZERRESULTS',     'GET',  'AnalyzerResults',     'Index',          'VIEW'),
 (N'LAB.ANALYZERRESULTS',     'GET',  'AnalyzerResults',     'Details',        'VIEW'),
 (N'LAB.ANALYZERRESULTS',     'POST', 'AnalyzerResults',     'Reject',         'REJECT'),
 (N'LAB.ANALYZERRESULTS',     'POST', 'AnalyzerResults',     'Reprocess',      'REPROCESS'),
 (N'LAB.ANALYZERRESULTS',     'GET',  'AnalyzerResults',     'Messages',       'MESSAGES'),
 (N'LAB.ANALYZERRESULTS',     'GET',  'AnalyzerResults',     'MessageDetails', 'MESSAGES'),
 (N'LAB.ANALYZERMAPPINGS',    'GET',  'AnalyzerMappings',    'Index',               'VIEW'),
 (N'LAB.ANALYZERMAPPINGS',    'POST', 'AnalyzerMappings',    'SearchInvestigations','VIEW'),
 (N'LAB.ANALYZERMAPPINGS',    'POST', 'AnalyzerMappings',    'Save',                'EDIT'),
 (N'LAB.ANALYZERMAPPINGS',    'POST', 'AnalyzerMappings',    'Delete',              'DELETE'),
 (N'LAB.ANALYZERMAPPINGS',    'GET',  'AnalyzerMappings',    'Bulk',                'BULK'),
 (N'LAB.ANALYZERMAPPINGS',    'POST', 'AnalyzerMappings',    'Bulk',                'BULK'),
 (N'LAB.ANALYZERMAPPINGS',    'GET',  'AnalyzerMappings',    'BulkTemplate',        'BULK'),
 (N'LAB.ANALYZERMAPPINGS',    'POST', 'AnalyzerMappings',    'CopyFrom',            'COPY');

DECLARE @co INT, @menu INT, @page INT, @ctl INT;
DECLARE @pc NVARCHAR(100), @pt NVARCHAR(150), @pk NVARCHAR(150), @pm BIT, @ps INT, @pi NVARCHAR(100);
DECLARE @c VARCHAR(30), @t NVARCHAR(150), @s INT;
DECLARE @m VARCHAR(10), @k1 NVARCHAR(150), @a NVARCHAR(150), @k VARCHAR(30);

DECLARE cc CURSOR LOCAL FAST_FORWARD FOR SELECT CompanyId FROM dbo.CompanyMaster WHERE IsActive = 1;
OPEN cc; FETCH NEXT FROM cc INTO @co;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @menu = NULL;
    SELECT @menu = Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = 'LAB' AND CompanyId = @co;
    IF @menu IS NOT NULL
    BEGIN
        DECLARE pg CURSOR LOCAL FAST_FORWARD FOR SELECT PageCode, Title, Ctrl, InMenu, Sort, Icon FROM @Pages;
        OPEN pg; FETCH NEXT FROM pg INTO @pc, @pt, @pk, @pm, @ps, @pi;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = @co, @Menu_ID = @menu, @Page_Code = @pc, @Title = @pt,
                 @Controller = @pk, @Action = N'Index', @Show_In_Menu = @pm, @Sort_Order = @ps, @Icon = @pi,
                 @Route_Values = NULL, @Link_Target = NULL, @UserId = NULL, @Page_ID = @page OUTPUT;

            DECLARE ctl CURSOR LOCAL FAST_FORWARD FOR SELECT Code, Title, Sort FROM @Controls WHERE PageCode = @pc;
            OPEN ctl; FETCH NEXT FROM ctl INTO @c, @t, @s;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = @c, @Title = @t, @Sort_Order = @s, @Control_ID = @ctl OUTPUT;
                FETCH NEXT FROM ctl INTO @c, @t, @s;
            END
            CLOSE ctl; DEALLOCATE ctl;

            DECLARE mp CURSOR LOCAL FAST_FORWARD FOR SELECT Method, Ctrl, Action, Control FROM @Map WHERE PageCode = @pc;
            OPEN mp; FETCH NEXT FROM mp INTO @m, @k1, @a, @k;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                SET @ctl = NULL;
                SELECT @ctl = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = @k;
                EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = @m,
                     @Controller = @k1, @Action = @a, @Source = 'SEED';
                FETCH NEXT FROM mp INTO @m, @k1, @a, @k;
            END
            CLOSE mp; DEALLOCATE mp;

            FETCH NEXT FROM pg INTO @pc, @pt, @pk, @pm, @ps, @pi;
        END
        CLOSE pg; DEALLOCATE pg;
    END
    FETCH NEXT FROM cc INTO @co;
END
CLOSE cc; DEALLOCATE cc;
GO

PRINT 'Script 2728 applied: LAB > Analyser Connections / Results / Test Mapping page catalogue.';
GO
