-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
-- 2724  EMR Investigation Master > Edit: "Linked LAB test"
--   For EMR investigations whose name differs from the LAB name ("Fasting Blood Glucose (FBG)" / "Fasting Blood Sugar (FBS)").
--   usp_Api_EmrInvestigation_LabTests    search of the active LAB tests, or one test (the linked one / by id)
--   usp_Api_EmrInvestigation_SetLabTest  sets or clears EmrInvestigationMaster.LabTestId (2722)
--   Several EMR investigations may point to one LAB test. The LAB Investigation Master is only read.
--   Page endpoint EmrInvestigations/LabTests (GET) under EDIT; no role is granted here. Needs 2722. Safe to re-run.
-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_EmrInvestigation_LabTests
    @CompanyId       INT,
    @Search          NVARCHAR(200) = NULL,
    @InvestigationId INT = NULL,     -- the test linked to this EMR investigation
    @LabTestId       INT = NULL      -- this test
AS
BEGIN
    SET NOCOUNT ON;
    IF @InvestigationId IS NOT NULL
        SELECT @LabTestId = ISNULL((SELECT LabTestId FROM dbo.EmrInvestigationMaster WHERE InvestigationId = @InvestigationId AND CompanyId = @CompanyId), 0);
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');

    SELECT TOP (30) l.Test_ID AS LabTestId, l.Test_Code AS TestCode, l.Test_Name AS TestName, c.Category_Name AS Category,
           CAST(CASE WHEN l.Status = 1 AND l.IsDeleted = 0 THEN 1 ELSE 0 END AS BIT) AS IsActive
      FROM dbo.LabInvestigationMaster l
      LEFT JOIN dbo.LabTestCategoryMaster c ON c.Category_ID = l.Category_ID
     WHERE l.CompanyId = @CompanyId
       AND ((@LabTestId IS NOT NULL AND l.Test_ID = @LabTestId)
            OR (@LabTestId IS NULL AND l.Status = 1 AND l.IsDeleted = 0
                AND (@Search IS NULL OR CHARINDEX(@Search, l.Test_Name) > 0 OR CHARINDEX(@Search, l.Test_Code) > 0)))
     ORDER BY CASE WHEN CHARINDEX(@Search, l.Test_Name) = 1 OR CHARINDEX(@Search, l.Test_Code) = 1 THEN 0 ELSE 1 END, l.Test_Name;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_EmrInvestigation_SetLabTest
    @CompanyId       INT,
    @InvestigationId INT,
    @LabTestId       INT = NULL,     -- NULL = no LAB test
    @UserId          INT = 0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now INT, @found BIT = 0;
    SELECT @now = LabTestId, @found = 1 FROM dbo.EmrInvestigationMaster WHERE InvestigationId = @InvestigationId AND CompanyId = @CompanyId;
    IF @found = 0 THROW 50001, 'The investigation was not found.', 1;
    IF ISNULL(@now, 0) = ISNULL(@LabTestId, 0) RETURN;     -- unchanged (also a linked test made inactive in LAB since)
    IF @LabTestId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.LabInvestigationMaster WHERE Test_ID = @LabTestId AND CompanyId = @CompanyId AND Status = 1 AND IsDeleted = 0)
        THROW 50001, 'The chosen LAB test is not active any more. Choose another one.', 1;
    UPDATE dbo.EmrInvestigationMaster SET LabTestId = @LabTestId, ModifiedBy = @UserId, ModifiedDate = GETDATE()
     WHERE InvestigationId = @InvestigationId AND CompanyId = @CompanyId;
END;
GO

DECLARE @page INT, @edit INT;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'MASTER.EMRINVESTIGATIONS';
OPEN c; FETCH NEXT FROM c INTO @page;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @edit = NULL; SELECT @edit = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'EDIT';
    IF @edit IS NOT NULL
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @edit, @App = 'WEB', @Http_Method = 'GET', @Controller = N'EmrInvestigations', @Action = N'LabTests', @Source = 'SEED';
    FETCH NEXT FROM c INTO @page;
END
CLOSE c; DEALLOCATE c;
GO
UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2724 EMR investigation: linked LAB test on Edit - done.';
GO
