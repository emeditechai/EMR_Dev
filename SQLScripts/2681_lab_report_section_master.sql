/* ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
   2681  Report section names (Descriptive Test Template)
   ───────────────────────────────────────────────────────────────────────────────────────────────────────────────────
   Until now the section names (Clinical History, Technique, Findings ...) were a fixed list written in the pages.
   - LabReportSectionMaster: the hospital's own list, per company. Filled with the 9 standard names and every name the
     templates already use (Specimen, Microscopy Findings ...).
   - usp_LabReportSection_List / usp_LabReportSection_Save. Renaming a section also renames it in every template of the
     company (LabDescriptiveTestTemplate.Section_Name), so the reports show the new name.
   - usp_Api_LabDescriptiveTestTemplate_Update: Template_ID = 0 now adds a new section to the test (Add Section on Edit).
   - Pages: LabDescriptiveTestTemplates/SectionNames (VIEW), SaveSectionName (EDIT).
   Safe to run again.
   ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════ */
SET NOCOUNT ON;
GO

IF OBJECT_ID('dbo.LabReportSectionMaster') IS NULL
BEGIN
    CREATE TABLE dbo.LabReportSectionMaster
    (
        SectionId     INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_LabReportSectionMaster PRIMARY KEY,
        CompanyId     INT           NOT NULL,
        SectionName   NVARCHAR(200) NOT NULL,
        SortOrder     INT           NOT NULL CONSTRAINT DF_LabReportSection_Sort DEFAULT (100),
        IsMandatory   BIT           NOT NULL CONSTRAINT DF_LabReportSection_Mand DEFAULT (0),   -- default for a new section
        IsActive      BIT           NOT NULL CONSTRAINT DF_LabReportSection_Active DEFAULT (1),
        CreatedBy     INT           NULL,
        CreatedDate   DATETIME      NOT NULL CONSTRAINT DF_LabReportSection_Created DEFAULT (GETDATE()),
        ModifiedBy    INT           NULL,
        ModifiedDate  DATETIME      NULL,
        CONSTRAINT UQ_LabReportSection_Name UNIQUE (CompanyId, SectionName)
    );
END
GO

-- standard names for every company, then any other name already used in a template
;WITH std(SectionName, SortOrder, IsMandatory) AS (
    SELECT N'Clinical History', 10, 1 UNION ALL SELECT N'Specimen', 15, 0 UNION ALL SELECT N'Technique', 20, 1
    UNION ALL SELECT N'Comparison', 30, 0 UNION ALL SELECT N'Findings', 40, 1 UNION ALL SELECT N'Microscopy Findings', 45, 0
    UNION ALL SELECT N'Measurements', 50, 0 UNION ALL SELECT N'Impression', 60, 1 UNION ALL SELECT N'Conclusion', 70, 0
    UNION ALL SELECT N'Recommendation', 80, 0 UNION ALL SELECT N'Addendum', 90, 0)
INSERT dbo.LabReportSectionMaster (CompanyId, SectionName, SortOrder, IsMandatory)
SELECT c.CompanyId, s.SectionName, s.SortOrder, s.IsMandatory
FROM dbo.CompanyMaster c CROSS JOIN std s
WHERE NOT EXISTS (SELECT 1 FROM dbo.LabReportSectionMaster m WHERE m.CompanyId = c.CompanyId AND m.SectionName = s.SectionName);

INSERT dbo.LabReportSectionMaster (CompanyId, SectionName, SortOrder)
SELECT DISTINCT t.CompanyId, LTRIM(RTRIM(t.Section_Name)), 100
FROM dbo.LabDescriptiveTestTemplate t
WHERE LTRIM(RTRIM(t.Section_Name)) <> N''
  AND NOT EXISTS (SELECT 1 FROM dbo.LabReportSectionMaster m WHERE m.CompanyId = t.CompanyId AND m.SectionName = LTRIM(RTRIM(t.Section_Name)));
GO

CREATE OR ALTER PROCEDURE dbo.usp_LabReportSection_List
    @CompanyId  INT,
    @ActiveOnly BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    SELECT m.SectionId, m.SectionName, m.SortOrder, m.IsMandatory, m.IsActive,
           (SELECT COUNT(*) FROM dbo.LabDescriptiveTestTemplate t WHERE t.CompanyId = m.CompanyId AND t.Section_Name = m.SectionName) AS UsedIn
    FROM dbo.LabReportSectionMaster m
    WHERE m.CompanyId = @CompanyId AND (@ActiveOnly = 0 OR m.IsActive = 1)
    ORDER BY m.SortOrder, m.SectionName;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_LabReportSection_Save
    @CompanyId   INT,
    @SectionId   INT = 0,          -- 0 = new
    @SectionName NVARCHAR(200),
    @SortOrder   INT = 100,
    @IsMandatory BIT = 0,
    @IsActive    BIT = 1,
    @UserId      INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SectionName = LTRIM(RTRIM(ISNULL(@SectionName, N'')));
    IF @SectionName = N'' THROW 51201, 'Enter the section name.', 1;
    IF EXISTS (SELECT 1 FROM dbo.LabReportSectionMaster WHERE CompanyId = @CompanyId AND SectionName = @SectionName AND SectionId <> ISNULL(@SectionId, 0))
        THROW 51202, 'A section with this name already exists.', 1;

    DECLARE @old NVARCHAR(200), @renamed INT = 0;
    BEGIN TRAN;
    IF ISNULL(@SectionId, 0) = 0
    BEGIN
        INSERT dbo.LabReportSectionMaster (CompanyId, SectionName, SortOrder, IsMandatory, IsActive, CreatedBy)
        VALUES (@CompanyId, @SectionName, ISNULL(@SortOrder, 100), ISNULL(@IsMandatory, 0), ISNULL(@IsActive, 1), @UserId);
        SET @SectionId = SCOPE_IDENTITY();
    END
    ELSE
    BEGIN
        SELECT @old = SectionName FROM dbo.LabReportSectionMaster WHERE SectionId = @SectionId AND CompanyId = @CompanyId;
        IF @old IS NULL THROW 51203, 'Section not found.', 1;
        -- a test cannot hold the same section twice: refuse a rename that would merge two sections of one test
        IF @old <> @SectionName AND EXISTS (
            SELECT 1 FROM dbo.LabDescriptiveTestTemplate a JOIN dbo.LabDescriptiveTestTemplate b ON b.Test_ID = a.Test_ID
            WHERE a.CompanyId = @CompanyId AND a.Section_Name = @old AND b.Section_Name = @SectionName AND b.IsActive = 1 AND a.IsActive = 1)
            THROW 51204, 'Some tests already have a section with the new name, so the two would clash. Rename it to another name.', 1;

        UPDATE dbo.LabReportSectionMaster
        SET SectionName = @SectionName, SortOrder = ISNULL(@SortOrder, SortOrder), IsMandatory = ISNULL(@IsMandatory, IsMandatory),
            IsActive = ISNULL(@IsActive, IsActive), ModifiedBy = @UserId, ModifiedDate = GETDATE()
        WHERE SectionId = @SectionId;

        IF @old <> @SectionName
        BEGIN
            UPDATE dbo.LabDescriptiveTestTemplate
            SET Section_Name = @SectionName, ModifiedBy = @UserId, ModifiedDate = GETDATE()
            WHERE CompanyId = @CompanyId AND Section_Name = @old;
            SET @renamed = @@ROWCOUNT;
        END
    END
    COMMIT;
    SELECT @SectionId AS SectionId, @renamed AS TemplatesRenamed;
END
GO

-- Template_ID = 0 adds a new section to the test (Add Section on the Edit page)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabDescriptiveTestTemplate_Update
    @Template_ID               INT,
    @Test_ID                   INT,
    @Section_Name              NVARCHAR(200),
    @Section_Sequence          INT = 1,
    @Is_Mandatory              BIT = 0,
    @Default_Content_Html      NVARCHAR(MAX) = NULL,
    @Placeholder_Tags          NVARCHAR(500) = NULL,
    @Modality                  NVARCHAR(50) = NULL,
    @Body_Part                 NVARCHAR(100) = NULL,
    @Laterality                NVARCHAR(20) = NULL,
    @Contrast_Required         BIT = 0,
    @Contrast_Agent            NVARCHAR(100) = NULL,
    @Views_Projections         NVARCHAR(200) = NULL,
    @Preparation_Instructions  NVARCHAR(1000) = NULL,
    @IsActive                  BIT = 1,
    @UserId                    INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF EXISTS (SELECT 1 FROM LabDescriptiveTestTemplate WHERE Test_ID = @Test_ID AND Section_Name = @Section_Name AND IsActive = 1 AND Template_ID <> ISNULL(@Template_ID, 0))
    BEGIN
        RAISERROR('A template section with the same name already exists for this test.', 16, 1);
        RETURN;
    END

    IF ISNULL(@Template_ID, 0) = 0
    BEGIN
        DECLARE @co INT = (SELECT TOP (1) CompanyId FROM LabDescriptiveTestTemplate WHERE Test_ID = @Test_ID);
        IF @co IS NULL BEGIN RAISERROR('The test has no template yet.', 16, 1); RETURN; END
        INSERT LabDescriptiveTestTemplate (Test_ID, Section_Name, Section_Sequence, Is_Mandatory, Default_Content_Html, Placeholder_Tags,
               Modality, Body_Part, Laterality, Contrast_Required, Contrast_Agent, Views_Projections, Preparation_Instructions,
               IsActive, CompanyId, CreatedBy, CreatedDate)
        VALUES (@Test_ID, @Section_Name, @Section_Sequence, @Is_Mandatory, @Default_Content_Html, @Placeholder_Tags,
               @Modality, @Body_Part, @Laterality, @Contrast_Required, @Contrast_Agent, @Views_Projections, @Preparation_Instructions,
               @IsActive, @co, @UserId, GETDATE());
        RETURN;
    END

    UPDATE LabDescriptiveTestTemplate
    SET Test_ID                   = @Test_ID,
        Section_Name              = @Section_Name,
        Section_Sequence          = @Section_Sequence,
        Is_Mandatory              = @Is_Mandatory,
        Default_Content_Html      = @Default_Content_Html,
        Placeholder_Tags          = @Placeholder_Tags,
        Modality                  = @Modality,
        Body_Part                 = @Body_Part,
        Laterality                = @Laterality,
        Contrast_Required         = @Contrast_Required,
        Contrast_Agent            = @Contrast_Agent,
        Views_Projections         = @Views_Projections,
        Preparation_Instructions  = @Preparation_Instructions,
        IsActive                  = @IsActive,
        ModifiedBy                = @UserId,
        ModifiedDate              = GETDATE()
    WHERE Template_ID = @Template_ID;
END
GO

-- page permissions: the list opens with VIEW, saving needs EDIT
DECLARE @page INT = (SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'MASTER.LABDESCRIPTIVETESTTEMPLATES' AND CompanyId = 1),
        @view INT, @edit INT;
IF @page IS NOT NULL
BEGIN
    SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
    SELECT @edit = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'EDIT';
    IF @view IS NOT NULL EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET',  @Controller = N'LabDescriptiveTestTemplates', @Action = N'SectionNames', @Source = 'SEED';
    IF @edit IS NOT NULL EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @edit, @App = 'WEB', @Http_Method = 'POST', @Controller = N'LabDescriptiveTestTemplates', @Action = N'SaveSectionName', @Source = 'SEED';
END
UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2681 report section names - done.';
GO
