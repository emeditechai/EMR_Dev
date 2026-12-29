-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
-- 2722  EMR Investigation Master: "Pull LAB Investigations"
--   EmrInvestigationMaster.LabTestId -> LabInvestigationMaster.Test_ID (foreign key; deleting a LAB test only clears the
--   link). The LAB Investigation Master is only read, never changed.
--   usp_Api_EmrInvestigation_PullFromLab merges the company's active LAB tests by name:
--     same name in the EMR master -> linked; its own values are kept, an empty category / unit is filled from LAB
--     not in the EMR master       -> added and linked
--     already linked              -> left as it is (also when renamed or made inactive in the EMR master)
--   usp_Api_EmrInvestigation_GetList also returns the linked LAB test. Safe to re-run.
-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
IF COL_LENGTH('dbo.EmrInvestigationMaster', 'LabTestId') IS NULL
    ALTER TABLE dbo.EmrInvestigationMaster ADD LabTestId INT NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = 'FK_EmrInvestigationMaster_LabTest')
    ALTER TABLE dbo.EmrInvestigationMaster WITH CHECK ADD CONSTRAINT FK_EmrInvestigationMaster_LabTest
        FOREIGN KEY (LabTestId) REFERENCES dbo.LabInvestigationMaster (Test_ID) ON DELETE SET NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.EmrInvestigationMaster') AND name = 'IX_EmrInvestigationMaster_LabTestId')
    CREATE INDEX IX_EmrInvestigationMaster_LabTestId ON dbo.EmrInvestigationMaster (LabTestId);
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_EmrInvestigation_GetList
    @Search NVARCHAR(200) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT e.*, l.Test_Code AS LabTestCode, l.Test_Name AS LabTestName,
           CAST(CASE WHEN l.Status = 1 AND l.IsDeleted = 0 THEN 1 ELSE 0 END AS BIT) AS LabTestActive
      FROM dbo.EmrInvestigationMaster e
      LEFT JOIN dbo.LabInvestigationMaster l ON l.Test_ID = e.LabTestId
     WHERE (@Search IS NULL OR e.InvestigationName LIKE '%' + @Search + '%' OR e.Category LIKE '%' + @Search + '%'
            OR l.Test_Code LIKE '%' + @Search + '%')
     ORDER BY e.Category, e.InvestigationName;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_EmrInvestigation_PullFromLab
    @CompanyId INT,
    @UserId    INT = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @linked INT = 0, @added INT = 0, @already INT = 0, @total INT = 0, @dup INT = 0, @lock INT;

    BEGIN TRAN;
    -- two users (or a double click) at once: the second waits, then finds everything linked
    EXEC @lock = sp_getapplock @Resource = 'EmrInvestigationPullFromLab', @LockMode = 'Exclusive', @LockTimeout = 20000;
    IF @lock < 0
    BEGIN
        ROLLBACK;
        THROW 50001, 'The LAB investigations are being pulled by another user. Please try again.', 1;
    END;

    -- a link to a LAB test that was deleted there: free the row, so a new LAB test of the same name can take it
    UPDATE e SET LabTestId = NULL
      FROM dbo.EmrInvestigationMaster e JOIN dbo.LabInvestigationMaster l ON l.Test_ID = e.LabTestId
     WHERE e.CompanyId = @CompanyId AND l.IsDeleted = 1;

    -- active LAB tests, one per name. "|" separates the parts of a saved EMR list, so a name must not have it.
    SELECT x.*, ROW_NUMBER() OVER (PARTITION BY x.Name ORDER BY x.IsLinked DESC, x.Test_ID) AS rn
      INTO #lab
      FROM (SELECT l.Test_ID, n.Name,
                   LEFT(COALESCE(NULLIF(LTRIM(RTRIM(c.Category_Name)), ''), d.DeptName), 100) AS Category,
                   LEFT(COALESCE(NULLIF(LTRIM(RTRIM(u.Unit_Symbol)), ''), u.Unit_Name), 50) AS Unit,
                   CASE WHEN EXISTS (SELECT 1 FROM dbo.EmrInvestigationMaster e WHERE e.LabTestId = l.Test_ID AND e.CompanyId = @CompanyId) THEN 1 ELSE 0 END AS IsLinked
              FROM dbo.LabInvestigationMaster l
             CROSS APPLY (SELECT LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(REPLACE(l.Test_Name, '|', '/'), '  ', ' '), '  ', ' '), '  ', ' '))) AS Name) n
              LEFT JOIN dbo.LabTestCategoryMaster c ON c.Category_ID = l.Category_ID
              LEFT JOIN dbo.DepartmentMaster d ON d.DeptId = l.Department_ID
              LEFT JOIN dbo.LabUnitMaster u ON u.Unit_ID = l.Unit_ID
             WHERE l.CompanyId = @CompanyId AND l.Status = 1 AND l.IsDeleted = 0 AND n.Name <> '') x;

    SELECT @total = COUNT(*), @already = ISNULL(SUM(IsLinked), 0), @dup = ISNULL(SUM(CASE WHEN rn > 1 AND IsLinked = 0 THEN 1 ELSE 0 END), 0) FROM #lab;
    DELETE #lab WHERE rn > 1 OR IsLinked = 1;

    -- 1. same name: link (one EMR row per name)
    ;WITH e AS (
        SELECT m.*, ROW_NUMBER() OVER (PARTITION BY LTRIM(RTRIM(m.InvestigationName)) ORDER BY m.IsActive DESC, m.InvestigationId) AS rn
          FROM dbo.EmrInvestigationMaster m
         WHERE m.CompanyId = @CompanyId AND m.LabTestId IS NULL
    )
    UPDATE e SET LabTestId = l.Test_ID,
                 Category = COALESCE(NULLIF(LTRIM(RTRIM(e.Category)), ''), l.Category),
                 Unit = COALESCE(NULLIF(LTRIM(RTRIM(e.Unit)), ''), l.Unit),
                 ModifiedBy = @UserId, ModifiedDate = GETDATE()
      FROM e JOIN #lab l ON l.Name = LTRIM(RTRIM(e.InvestigationName))
     WHERE e.rn = 1;
    SET @linked = @@ROWCOUNT;

    -- 2. not there yet: add
    INSERT dbo.EmrInvestigationMaster (InvestigationName, Category, Unit, IsActive, CreatedBy, CreatedDate, CompanyId, LabTestId)
    SELECT l.Name, l.Category, l.Unit, 1, @UserId, GETDATE(), @CompanyId, l.Test_ID
      FROM #lab l
     WHERE NOT EXISTS (SELECT 1 FROM dbo.EmrInvestigationMaster e
                        WHERE e.CompanyId = @CompanyId AND (e.LabTestId = l.Test_ID OR LTRIM(RTRIM(e.InvestigationName)) = l.Name));
    SET @added = @@ROWCOUNT;
    COMMIT;

    SELECT @total AS LabTests, @added AS Added, @linked AS Linked, @already AS AlreadyLinked, @dup AS DuplicateNames;
END;
GO

-- the button is the page's ADD permission; no role is granted here
DECLARE @page INT, @add INT;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'MASTER.EMRINVESTIGATIONS';
OPEN c; FETCH NEXT FROM c INTO @page;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @add = NULL; SELECT @add = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'ADD';
    IF @add IS NOT NULL
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @add, @App = 'WEB', @Http_Method = 'POST', @Controller = N'EmrInvestigations', @Action = N'PullFromLab', @Source = 'SEED';
    FETCH NEXT FROM c INTO @page;
END
CLOSE c; DEALLOCATE c;
GO
UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2722 EMR investigations pulled from LAB - done.';
GO
