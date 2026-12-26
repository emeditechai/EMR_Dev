-- ============================================================================================================
-- Migration: 2710_lab_allergy_masters.sql  (2026-12-26)
-- Allergy testing, phase 1 (Docs/ePathoPlus Allergy Testing SRS.docx): the masters. No result entry yet (phase 2).
--   Tables     AllergyAllergen, AllergyConfigVersion (rule set, versioned), AllergyBand, AllergyPanel, AllergyPanelItem,
--              AllergyComment; LabSampleTypeMaster + Tube_Additive, Cap_Colour
--   Rules      a rule set goes Draft > Submitted > Approved > Retired; an approved version never changes (a change makes a
--              new version); bands are checked for gaps / overlaps; the approver may not be the person who prepared it;
--              a panel is active only with an approved rule set; one active panel per test
--   Setting    HospitalSettings.AllergyRuleApprovalRequired, one value for all branches of the company, default Yes.
--              No: saving a rule set checks it and puts it in force at once, with no approval step
--   Procedures usp_Api_LabAllergy*, usp_Lab_Allergy_LoadStarterKit (safe to run twice), usp_Company_CopyLabMasters
--   Pages      Allergen Master, Allergy Rule Set, Allergy Comments, Allergy Panel (Master > Lab). No grants are given:
--              tick them in Role Permissions.
-- Error numbers 58600-58699. Safe to re-run. Applied on Dev_EMR.
-- ============================================================================================================
SET NOCOUNT ON;
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ── tables ─────────────────────────────────────────────────────────────────────────────────────────────────────
IF OBJECT_ID('dbo.AllergyAllergen') IS NULL
CREATE TABLE dbo.AllergyAllergen
(
    Allergen_ID        INT IDENTITY(1,1) CONSTRAINT PK_AllergyAllergen PRIMARY KEY,
    CompanyId          INT NOT NULL,
    Allergen_Code      NVARCHAR(20) NOT NULL,          -- the kit maker's code, e.g. d1
    Allergen_Name      NVARCHAR(150) NOT NULL,
    Scientific_Name    NVARCHAR(150) NULL,
    Local_Name         NVARCHAR(150) NULL,
    Allergen_Group     NVARCHAR(20) NOT NULL,
    Antibody           NVARCHAR(10) NOT NULL CONSTRAINT DF_AllergyAllergen_Antibody DEFAULT 'IgE',
    Parent_Allergen_ID INT NULL CONSTRAINT FK_AllergyAllergen_Parent REFERENCES dbo.AllergyAllergen (Allergen_ID),
    Display_Order      INT NOT NULL CONSTRAINT DF_AllergyAllergen_Order DEFAULT 0,
    Status             BIT NOT NULL CONSTRAINT DF_AllergyAllergen_Status DEFAULT 1,
    IsDeleted          BIT NOT NULL CONSTRAINT DF_AllergyAllergen_Deleted DEFAULT 0,
    CreatedBy          INT NULL,
    CreatedDate        DATETIME NOT NULL CONSTRAINT DF_AllergyAllergen_Created DEFAULT GETDATE(),
    ModifiedBy         INT NULL,
    ModifiedDate       DATETIME NULL,
    CONSTRAINT CK_AllergyAllergen_Group CHECK (Allergen_Group IN (N'Mites', N'Pollens', N'Moulds', N'Animals', N'Foods', N'Insects', N'Drugs', N'Others')),
    CONSTRAINT CK_AllergyAllergen_Antibody CHECK (Antibody IN (N'IgE', N'IgG4'))
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_AllergyAllergen_Code')
    CREATE UNIQUE INDEX UX_AllergyAllergen_Code ON dbo.AllergyAllergen (CompanyId, Allergen_Code) WHERE IsDeleted = 0;
GO
IF OBJECT_ID('dbo.AllergyConfigVersion') IS NULL
CREATE TABLE dbo.AllergyConfigVersion
(
    Rule_Set_ID        INT IDENTITY(1,1) CONSTRAINT PK_AllergyConfigVersion PRIMARY KEY,   -- one row per version
    Root_ID            INT NULL CONSTRAINT FK_AllergyConfigVersion_Root REFERENCES dbo.AllergyConfigVersion (Rule_Set_ID), -- version 1 of the same rule set
    Version_No         INT NOT NULL CONSTRAINT DF_AllergyConfigVersion_No DEFAULT 1,
    CompanyId          INT NOT NULL,
    Rule_Set_Name      NVARCHAR(150) NOT NULL,
    Antibody           NVARCHAR(10) NOT NULL CONSTRAINT DF_AllergyConfigVersion_Antibody DEFAULT 'IgE',
    Technique          NVARCHAR(100) NULL,
    Kit_Name           NVARCHAR(150) NULL,
    Kit_Insert_Version NVARCHAR(50) NULL,
    Analyser           NVARCHAR(100) NULL,
    Unit_ID            INT NULL,
    Lowest_Reportable  DECIMAL(9,3) NULL,
    Highest_Reportable DECIMAL(9,3) NULL,
    Positive_Cutoff    DECIMAL(9,3) NULL,              -- separate from the class bands
    Decimals           TINYINT NOT NULL CONSTRAINT DF_AllergyConfigVersion_Dec DEFAULT 2,
    Print_Class        BIT NOT NULL CONSTRAINT DF_AllergyConfigVersion_Class DEFAULT 1,
    Version_Status     NVARCHAR(12) NOT NULL CONSTRAINT DF_AllergyConfigVersion_Status DEFAULT 'Draft',
    Prepared_By        INT NULL,                       -- the last person who changed the draft: may not approve it
    Submitted_By       INT NULL,
    Submitted_Date     DATETIME NULL,
    Approved_By        INT NULL,
    Approved_Date      DATETIME NULL,
    Retired_By         INT NULL,
    Retired_Date       DATETIME NULL,
    Review_Remarks     NVARCHAR(300) NULL,
    IsDeleted          BIT NOT NULL CONSTRAINT DF_AllergyConfigVersion_Deleted DEFAULT 0,
    CreatedBy          INT NULL,
    CreatedDate        DATETIME NOT NULL CONSTRAINT DF_AllergyConfigVersion_Created DEFAULT GETDATE(),
    ModifiedDate       DATETIME NULL,
    CONSTRAINT CK_AllergyConfigVersion_Status CHECK (Version_Status IN (N'Draft', N'Submitted', N'Approved', N'Retired')),
    CONSTRAINT CK_AllergyConfigVersion_Antibody CHECK (Antibody IN (N'IgE', N'IgG4')),
    CONSTRAINT CK_AllergyConfigVersion_Dec CHECK (Decimals <= 3)
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_AllergyConfigVersion_Approved')
    CREATE UNIQUE INDEX UX_AllergyConfigVersion_Approved ON dbo.AllergyConfigVersion (Root_ID) WHERE Version_Status = N'Approved' AND IsDeleted = 0;
GO
IF OBJECT_ID('dbo.AllergyBand') IS NULL
CREATE TABLE dbo.AllergyBand
(
    Band_ID        INT IDENTITY(1,1) CONSTRAINT PK_AllergyBand PRIMARY KEY,
    Rule_Set_ID    INT NOT NULL CONSTRAINT FK_AllergyBand_RuleSet REFERENCES dbo.AllergyConfigVersion (Rule_Set_ID),
    Class_Code     NVARCHAR(10) NOT NULL,
    Lower_Incl     DECIMAL(9,3) NOT NULL,              -- from this value
    Upper_Excl     DECIMAL(9,3) NULL,                  -- up to, not including; NULL = no upper limit
    Label          NVARCHAR(100) NULL,
    Display_Colour CHAR(7) NOT NULL CONSTRAINT DF_AllergyBand_Colour DEFAULT '#FFFFFF',
    Is_Positive    BIT NOT NULL CONSTRAINT DF_AllergyBand_Positive DEFAULT 0,
    CONSTRAINT UX_AllergyBand_Lower UNIQUE (Rule_Set_ID, Lower_Incl),
    CONSTRAINT CK_AllergyBand_Range CHECK (Lower_Incl >= 0 AND (Upper_Excl IS NULL OR Upper_Excl > Lower_Incl)),
    CONSTRAINT CK_AllergyBand_Colour CHECK (Display_Colour LIKE '#[0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F]')
);
GO
IF OBJECT_ID('dbo.AllergyPanel') IS NULL
CREATE TABLE dbo.AllergyPanel
(
    Panel_ID         INT IDENTITY(1,1) CONSTRAINT PK_AllergyPanel PRIMARY KEY,
    CompanyId        INT NOT NULL,
    Panel_Code       NVARCHAR(20) NOT NULL,
    Panel_Name       NVARCHAR(150) NOT NULL,
    Test_ID          INT NOT NULL,                     -- LabInvestigationMaster, reporting type Allergic
    Rule_Set_Root_ID INT NOT NULL CONSTRAINT FK_AllergyPanel_RuleSet REFERENCES dbo.AllergyConfigVersion (Rule_Set_ID),
    Report_Layout    NVARCHAR(20) NOT NULL CONSTRAINT DF_AllergyPanel_Layout DEFAULT 'Grouped',
    Disclaimer       NVARCHAR(500) NULL,               -- compulsory for an IgG4 panel
    Status           BIT NOT NULL CONSTRAINT DF_AllergyPanel_Status DEFAULT 0,
    IsDeleted        BIT NOT NULL CONSTRAINT DF_AllergyPanel_Deleted DEFAULT 0,
    CreatedBy        INT NULL,
    CreatedDate      DATETIME NOT NULL CONSTRAINT DF_AllergyPanel_Created DEFAULT GETDATE(),
    ModifiedBy       INT NULL,
    ModifiedDate     DATETIME NULL,
    CONSTRAINT CK_AllergyPanel_Layout CHECK (Report_Layout IN (N'Grouped', N'Simple'))
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_AllergyPanel_ActiveTest')
    CREATE UNIQUE INDEX UX_AllergyPanel_ActiveTest ON dbo.AllergyPanel (CompanyId, Test_ID) WHERE Status = 1 AND IsDeleted = 0;
GO
IF OBJECT_ID('dbo.AllergyPanelItem') IS NULL
CREATE TABLE dbo.AllergyPanelItem
(
    Panel_ID      INT NOT NULL CONSTRAINT FK_AllergyPanelItem_Panel REFERENCES dbo.AllergyPanel (Panel_ID),
    Allergen_ID   INT NOT NULL CONSTRAINT FK_AllergyPanelItem_Allergen REFERENCES dbo.AllergyAllergen (Allergen_ID),
    Display_Order INT NOT NULL,
    CONSTRAINT PK_AllergyPanelItem PRIMARY KEY (Panel_ID, Allergen_ID)
);
GO
IF OBJECT_ID('dbo.AllergyComment') IS NULL
CREATE TABLE dbo.AllergyComment
(
    Comment_ID    INT IDENTITY(1,1) CONSTRAINT PK_AllergyComment PRIMARY KEY,
    CompanyId     INT NOT NULL,
    Trigger_Code  VARCHAR(20) NOT NULL,
    Language_Name NVARCHAR(30) NOT NULL CONSTRAINT DF_AllergyComment_Lang DEFAULT 'English',
    Comment_Text  NVARCHAR(500) NOT NULL,
    Print_Order   INT NOT NULL CONSTRAINT DF_AllergyComment_Order DEFAULT 1,
    Is_Editable   BIT NOT NULL CONSTRAINT DF_AllergyComment_Edit DEFAULT 0,   -- may be changed on a report
    Status        BIT NOT NULL CONSTRAINT DF_AllergyComment_Status DEFAULT 0,
    IsDeleted     BIT NOT NULL CONSTRAINT DF_AllergyComment_Deleted DEFAULT 0,
    CreatedBy     INT NULL,
    CreatedDate   DATETIME NOT NULL CONSTRAINT DF_AllergyComment_Created DEFAULT GETDATE(),
    ModifiedBy    INT NULL,
    ModifiedDate  DATETIME NULL,
    CONSTRAINT CK_AllergyComment_Trigger CHECK (Trigger_Code IN ('ANY_POSITIVE', 'ALL_NEGATIVE', 'CLASS_PRINTED', 'FOOD_POSITIVE', 'IGG4', 'SKIN_CONTROL_FAILED', 'MANUAL'))
);
GO
IF COL_LENGTH('dbo.LabSampleTypeMaster', 'Tube_Additive') IS NULL ALTER TABLE dbo.LabSampleTypeMaster ADD Tube_Additive NVARCHAR(100) NULL;
GO
IF COL_LENGTH('dbo.LabSampleTypeMaster', 'Cap_Colour') IS NULL ALTER TABLE dbo.LabSampleTypeMaster ADD Cap_Colour NVARCHAR(50) NULL;
GO

-- ── checks ─────────────────────────────────────────────────────────────────────────────────────────────────────
-- What is wrong with a rule set, in words; NULL = ready to submit / approve.
IF COL_LENGTH('dbo.HospitalSettings', 'AllergyRuleApprovalRequired') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD AllergyRuleApprovalRequired BIT NOT NULL
        CONSTRAINT DF_HospitalSettings_AllergyRuleApprovalRequired DEFAULT 1;
GO
-- One setting for the company: the head office's row is read (Hospital Settings writes it to every branch). No row = Yes.
CREATE OR ALTER FUNCTION dbo.ufn_Lab_AllergyApprovalRequired (@CompanyId INT) RETURNS BIT
AS
BEGIN
    RETURN ISNULL((SELECT TOP 1 h.AllergyRuleApprovalRequired FROM dbo.HospitalSettings h JOIN dbo.Branchmaster b ON b.BranchID = h.BranchID
                    WHERE b.CompanyId = @CompanyId ORDER BY ISNULL(b.IsHOBranch, 0) DESC, h.IsActive DESC, h.Id), 1);
END
GO
CREATE OR ALTER FUNCTION dbo.ufn_Lab_AllergyRuleSetProblem (@Id INT) RETURNS NVARCHAR(400)
AS
BEGIN
    DECLARE @m NVARCHAR(400);
    SELECT @m = CASE
        WHEN NULLIF(Technique, N'') IS NULL THEN N'Enter the technique.'
        WHEN NULLIF(Kit_Name, N'') IS NULL THEN N'Enter the kit.'
        WHEN NULLIF(Kit_Insert_Version, N'') IS NULL THEN N'Enter the kit insert version: the limits must match it.'
        WHEN Unit_ID IS NULL THEN N'Choose the unit.'
        WHEN Lowest_Reportable IS NULL OR Highest_Reportable IS NULL THEN N'Enter the lowest and highest reportable values.'
        WHEN Highest_Reportable <= Lowest_Reportable THEN N'The highest reportable value must be more than the lowest.'
        WHEN Positive_Cutoff IS NULL THEN N'Enter the positive cut-off.'
        WHEN Positive_Cutoff < Lowest_Reportable OR Positive_Cutoff > Highest_Reportable THEN N'The positive cut-off must be within the reportable range.'
        END
      FROM dbo.AllergyConfigVersion WHERE Rule_Set_ID = @Id;
    IF @m IS NOT NULL RETURN @m;

    IF NOT EXISTS (SELECT 1 FROM dbo.AllergyBand WHERE Rule_Set_ID = @Id) RETURN N'Add the class bands.';
    SELECT TOP 1 @m = N'Class ' + Class_Code + N' has no label.' FROM dbo.AllergyBand WHERE Rule_Set_ID = @Id AND NULLIF(LTRIM(RTRIM(Label)), N'') IS NULL ORDER BY Lower_Incl;
    IF @m IS NOT NULL RETURN @m;
    SELECT TOP 1 @m = N'Class ' + Class_Code + N' is used twice.' FROM dbo.AllergyBand WHERE Rule_Set_ID = @Id GROUP BY Class_Code HAVING COUNT(*) > 1;
    IF @m IS NOT NULL RETURN @m;

    WITH b AS (SELECT Class_Code, Lower_Incl, Upper_Excl, LEAD(Lower_Incl) OVER (ORDER BY Lower_Incl) AS NextLow, LEAD(Class_Code) OVER (ORDER BY Lower_Incl) AS NextClass,
                      ROW_NUMBER() OVER (ORDER BY Lower_Incl) AS rn FROM dbo.AllergyBand WHERE Rule_Set_ID = @Id)
    SELECT TOP 1 @m = CASE
        WHEN rn = 1 AND Lower_Incl <> 0 THEN N'The first band must start at 0; it starts at ' + FORMAT(Lower_Incl, '0.###', 'en-US') + N'.'
        WHEN NextLow IS NULL THEN N'The last band (class ' + Class_Code + N') must have no upper limit.'
        WHEN Upper_Excl IS NULL THEN N'Class ' + Class_Code + N' has no upper limit but class ' + NextClass + N' follows it.'
        WHEN Upper_Excl < NextLow THEN N'There is a gap between ' + FORMAT(Upper_Excl, '0.###', 'en-US') + N' and ' + FORMAT(NextLow, '0.###', 'en-US') + N' (class ' + Class_Code + N' and class ' + NextClass + N').'
        ELSE N'Class ' + Class_Code + N' and class ' + NextClass + N' overlap between ' + FORMAT(NextLow, '0.###', 'en-US') + N' and ' + FORMAT(Upper_Excl, '0.###', 'en-US') + N'.' END
      FROM b
     WHERE (rn = 1 AND Lower_Incl <> 0) OR (NextLow IS NULL AND Upper_Excl IS NOT NULL) OR (NextLow IS NOT NULL AND (Upper_Excl IS NULL OR Upper_Excl <> NextLow))
     ORDER BY rn;
    RETURN @m;
END
GO
-- Why a panel cannot be active, in words; NULL = it can.
CREATE OR ALTER FUNCTION dbo.ufn_Lab_AllergyPanelProblem (@Id INT) RETURNS NVARCHAR(400)
AS
BEGIN
    DECLARE @m NVARCHAR(400), @co INT, @test INT, @root INT, @ab NVARCHAR(10), @disc NVARCHAR(500);
    SELECT @co = p.CompanyId, @test = p.Test_ID, @root = p.Rule_Set_Root_ID, @disc = p.Disclaimer FROM dbo.AllergyPanel p WHERE p.Panel_ID = @Id;
    SELECT @ab = Antibody FROM dbo.AllergyConfigVersion WHERE Rule_Set_ID = @root;
    IF NOT EXISTS (SELECT 1 FROM dbo.AllergyConfigVersion WHERE Root_ID = @root AND Version_Status = N'Approved' AND IsDeleted = 0)
        RETURN N'The rule set of this panel is not approved. A panel can be active only with an approved rule set.';
    IF NOT EXISTS (SELECT 1 FROM dbo.LabInvestigationMaster WHERE Test_ID = @test AND CompanyId = @co AND IsDeleted = 0 AND Reporting_Type = N'Allergic')
        RETURN N'The test of this panel must have the reporting type Allergic.';
    IF NOT EXISTS (SELECT 1 FROM dbo.AllergyPanelItem WHERE Panel_ID = @Id) RETURN N'Add at least one allergen.';
    SELECT TOP 1 @m = N'Allergen ' + a.Allergen_Code + N' ' + a.Allergen_Name + N' is inactive. Remove it or activate it first.'
      FROM dbo.AllergyPanelItem i JOIN dbo.AllergyAllergen a ON a.Allergen_ID = i.Allergen_ID WHERE i.Panel_ID = @Id AND (a.Status = 0 OR a.IsDeleted = 1) ORDER BY i.Display_Order;
    IF @m IS NOT NULL RETURN @m;
    SELECT TOP 1 @m = N'Allergen ' + a.Allergen_Code + N' is for ' + a.Antibody + N' but the rule set is for ' + @ab + N'.'
      FROM dbo.AllergyPanelItem i JOIN dbo.AllergyAllergen a ON a.Allergen_ID = i.Allergen_ID WHERE i.Panel_ID = @Id AND a.Antibody <> @ab ORDER BY i.Display_Order;
    IF @m IS NOT NULL RETURN @m;
    IF @ab = N'IgG4' AND NULLIF(LTRIM(RTRIM(@disc)), N'') IS NULL RETURN N'An IgG4 panel needs its own disclaimer.';
    SELECT TOP 1 @m = N'The test already has an active panel: ' + Panel_Name + N'.' FROM dbo.AllergyPanel WHERE CompanyId = @co AND Test_ID = @test AND Status = 1 AND IsDeleted = 0 AND Panel_ID <> @Id;
    RETURN @m;
END
GO

-- ── Allergen Master ────────────────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyAllergen_GetList @CompanyId INT, @Id INT = NULL, @Status BIT = NULL, @Group NVARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');
    SELECT a.Allergen_ID, a.Allergen_Code, a.Allergen_Name, a.Scientific_Name, a.Local_Name, a.Allergen_Group, a.Antibody, a.Parent_Allergen_ID,
           p.Allergen_Code + N' ' + p.Allergen_Name AS Parent_Name, a.Display_Order, a.Status,
           (SELECT COUNT(*) FROM dbo.AllergyPanelItem i JOIN dbo.AllergyPanel n ON n.Panel_ID = i.Panel_ID AND n.IsDeleted = 0 WHERE i.Allergen_ID = a.Allergen_ID) AS Panel_Count
      FROM dbo.AllergyAllergen a
      LEFT JOIN dbo.AllergyAllergen p ON p.Allergen_ID = a.Parent_Allergen_ID
     WHERE a.CompanyId = @CompanyId AND a.IsDeleted = 0
       AND (@Id IS NULL OR a.Allergen_ID = @Id) AND (@Status IS NULL OR a.Status = @Status)
       AND (NULLIF(@Group, N'') IS NULL OR a.Allergen_Group = @Group)
       AND (@Search IS NULL OR a.Allergen_Code = @Search OR a.Allergen_Name LIKE N'%' + @Search + N'%' OR a.Scientific_Name LIKE N'%' + @Search + N'%' OR a.Local_Name LIKE N'%' + @Search + N'%')
     ORDER BY CASE a.Allergen_Group WHEN N'Mites' THEN 1 WHEN N'Pollens' THEN 2 WHEN N'Moulds' THEN 3 WHEN N'Animals' THEN 4 WHEN N'Foods' THEN 5 WHEN N'Insects' THEN 6 WHEN N'Drugs' THEN 7 ELSE 8 END,
              ISNULL(p.Display_Order, a.Display_Order), ISNULL(p.Allergen_ID, a.Allergen_ID), CASE WHEN p.Allergen_ID IS NULL THEN 0 ELSE 1 END, a.Display_Order, a.Allergen_ID;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyAllergen_Save
    @CompanyId INT, @Id INT = NULL, @Code NVARCHAR(20), @Name NVARCHAR(150), @Scientific_Name NVARCHAR(150) = NULL, @Local_Name NVARCHAR(150) = NULL,
    @Group NVARCHAR(20), @Antibody NVARCHAR(10) = N'IgE', @Parent_ID INT = NULL, @Display_Order INT = 0, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SELECT @Id = NULLIF(@Id, 0), @Parent_ID = NULLIF(@Parent_ID, 0), @Code = LTRIM(RTRIM(@Code)), @Name = LTRIM(RTRIM(@Name)),
           @Scientific_Name = NULLIF(LTRIM(RTRIM(@Scientific_Name)), N''), @Local_Name = NULLIF(LTRIM(RTRIM(@Local_Name)), N'');
    DECLARE @m NVARCHAR(300);
    IF NULLIF(@Code, N'') IS NULL OR NULLIF(@Name, N'') IS NULL THROW 58600, 'Enter the allergen code and name.', 1;
    IF @Id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.AllergyAllergen WHERE Allergen_ID = @Id AND CompanyId = @CompanyId AND IsDeleted = 0) THROW 58601, 'Allergen not found.', 1;
    SELECT @m = N'Code ' + @Code + N' is already used by ' + Allergen_Name + N'.' FROM dbo.AllergyAllergen WHERE CompanyId = @CompanyId AND IsDeleted = 0 AND Allergen_Code = @Code AND Allergen_ID <> ISNULL(@Id, 0);
    IF @m IS NOT NULL THROW 58602, @m, 1;
    IF @Parent_ID IS NOT NULL
    BEGIN
        IF @Parent_ID = @Id THROW 58603, 'An allergen cannot be its own parent.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.AllergyAllergen WHERE Allergen_ID = @Parent_ID AND CompanyId = @CompanyId AND IsDeleted = 0) THROW 58604, 'Parent allergen not found.', 1;
        IF EXISTS (SELECT 1 FROM dbo.AllergyAllergen WHERE Allergen_ID = @Parent_ID AND Parent_Allergen_ID IS NOT NULL) THROW 58605, 'The parent is itself a component. Choose the whole allergen.', 1;
        IF EXISTS (SELECT 1 FROM dbo.AllergyAllergen WHERE Parent_Allergen_ID = @Id AND IsDeleted = 0) THROW 58606, 'This allergen has components, so it cannot be a component itself.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.AllergyAllergen WHERE Allergen_ID = @Parent_ID AND Antibody = @Antibody) THROW 58607, 'The parent must be for the same antibody (IgE / IgG4).', 1;
    END
    IF @Id IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.AllergyAllergen a WHERE a.Allergen_ID = @Id AND a.Antibody <> @Antibody
          AND (EXISTS (SELECT 1 FROM dbo.AllergyPanelItem i JOIN dbo.AllergyPanel p ON p.Panel_ID = i.Panel_ID AND p.IsDeleted = 0 WHERE i.Allergen_ID = @Id)
               OR EXISTS (SELECT 1 FROM dbo.AllergyAllergen k WHERE k.Parent_Allergen_ID = @Id AND k.IsDeleted = 0)))
        THROW 58608, 'The antibody cannot change: the allergen is in a panel or has components.', 1;
    IF @Id IS NULL
    BEGIN
        INSERT dbo.AllergyAllergen (CompanyId, Allergen_Code, Allergen_Name, Scientific_Name, Local_Name, Allergen_Group, Antibody, Parent_Allergen_ID, Display_Order, Status, CreatedBy)
        VALUES (@CompanyId, @Code, @Name, @Scientific_Name, @Local_Name, @Group, @Antibody, @Parent_ID, ISNULL(@Display_Order, 0), 1, @UserId);
        SET @Id = SCOPE_IDENTITY();
    END
    ELSE
        UPDATE dbo.AllergyAllergen SET Allergen_Code = @Code, Allergen_Name = @Name, Scientific_Name = @Scientific_Name, Local_Name = @Local_Name, Allergen_Group = @Group,
               Antibody = @Antibody, Parent_Allergen_ID = @Parent_ID, Display_Order = ISNULL(@Display_Order, 0), ModifiedBy = @UserId, ModifiedDate = GETDATE()
         WHERE Allergen_ID = @Id;
    SELECT @Id;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyAllergen_SetStatus @CompanyId INT, @Id INT, @Status BIT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @m NVARCHAR(300);
    IF @Status = 0
        SELECT TOP 1 @m = N'This allergen is in the active panel ' + p.Panel_Name + N'. Remove it from the panel first.'
          FROM dbo.AllergyPanelItem i JOIN dbo.AllergyPanel p ON p.Panel_ID = i.Panel_ID AND p.IsDeleted = 0 AND p.Status = 1 WHERE i.Allergen_ID = @Id AND p.CompanyId = @CompanyId;
    IF @m IS NOT NULL THROW 58609, @m, 1;
    UPDATE dbo.AllergyAllergen SET Status = @Status, ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE Allergen_ID = @Id AND CompanyId = @CompanyId AND IsDeleted = 0;
    IF @@ROWCOUNT = 0 THROW 58601, 'Allergen not found.', 1;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyAllergen_Delete @CompanyId INT, @Id INT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM dbo.AllergyPanelItem i JOIN dbo.AllergyPanel p ON p.Panel_ID = i.Panel_ID AND p.IsDeleted = 0 WHERE i.Allergen_ID = @Id)
        THROW 58610, 'The allergen is used in a panel. Make it inactive instead.', 1;
    IF EXISTS (SELECT 1 FROM dbo.AllergyAllergen WHERE Parent_Allergen_ID = @Id AND IsDeleted = 0) THROW 58611, 'The allergen has components. Delete them first.', 1;
    UPDATE dbo.AllergyAllergen SET IsDeleted = 1, ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE Allergen_ID = @Id AND CompanyId = @CompanyId AND IsDeleted = 0;
    IF @@ROWCOUNT = 0 THROW 58601, 'Allergen not found.', 1;
END
GO

-- ── Allergy Rule Set ───────────────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyRuleSet_GetList @CompanyId INT, @Id INT = NULL, @Version_Status NVARCHAR(12) = NULL, @Search NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');
    SELECT r.Rule_Set_ID, r.Root_ID, r.Version_No, r.Rule_Set_Name, r.Antibody, r.Technique, r.Kit_Name, r.Kit_Insert_Version, r.Analyser, r.Unit_ID,
           ISNULL(NULLIF(u.Unit_Symbol, N''), u.Unit_Name) AS Unit_Name, r.Lowest_Reportable, r.Highest_Reportable, r.Positive_Cutoff, r.Decimals, r.Print_Class,
           r.Version_Status, r.Review_Remarks, r.Prepared_By, r.Submitted_By, r.CreatedDate, r.Submitted_Date, r.Approved_Date, r.Retired_Date,
           ISNULL(NULLIF(up.FullName, N''), up.Username) AS Prepared_By_Name, ISNULL(NULLIF(us.FullName, N''), us.Username) AS Submitted_By_Name,
           ISNULL(NULLIF(ua.FullName, N''), ua.Username) AS Approved_By_Name, ISNULL(NULLIF(ur.FullName, N''), ur.Username) AS Retired_By_Name,
           (SELECT COUNT(*) FROM dbo.AllergyBand b WHERE b.Rule_Set_ID = r.Rule_Set_ID) AS Band_Count,
           (SELECT COUNT(*) FROM dbo.AllergyPanel p WHERE p.Rule_Set_Root_ID = r.Root_ID AND p.IsDeleted = 0) AS Panel_Count,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.AllergyConfigVersion x WHERE x.Root_ID = r.Root_ID AND x.IsDeleted = 0 AND x.Version_Status IN (N'Draft', N'Submitted')) THEN 1 ELSE 0 END AS BIT) AS Has_Open_Version,
           CASE WHEN r.Version_Status IN (N'Draft', N'Submitted') THEN dbo.ufn_Lab_AllergyRuleSetProblem(r.Rule_Set_ID) END AS Problem,
           dbo.ufn_Lab_AllergyApprovalRequired(@CompanyId) AS Approval_Required
      FROM dbo.AllergyConfigVersion r
      LEFT JOIN dbo.LabUnitMaster u ON u.Unit_ID = r.Unit_ID
      LEFT JOIN dbo.Users up ON up.Id = r.Prepared_By
      LEFT JOIN dbo.Users us ON us.Id = r.Submitted_By
      LEFT JOIN dbo.Users ua ON ua.Id = r.Approved_By
      LEFT JOIN dbo.Users ur ON ur.Id = r.Retired_By
     WHERE r.CompanyId = @CompanyId AND r.IsDeleted = 0 AND (@Id IS NULL OR r.Rule_Set_ID = @Id)
       AND (NULLIF(@Version_Status, N'') IS NULL OR r.Version_Status = @Version_Status)
       AND (@Search IS NULL OR r.Rule_Set_Name LIKE N'%' + @Search + N'%' OR r.Kit_Name LIKE N'%' + @Search + N'%' OR r.Technique LIKE N'%' + @Search + N'%')
     ORDER BY r.Rule_Set_Name, r.Root_ID, r.Version_No DESC;
    IF @Id IS NOT NULL
        SELECT b.Class_Code, b.Lower_Incl, b.Upper_Excl, b.Label, b.Display_Colour, b.Is_Positive
          FROM dbo.AllergyBand b JOIN dbo.AllergyConfigVersion r ON r.Rule_Set_ID = b.Rule_Set_ID AND r.CompanyId = @CompanyId WHERE b.Rule_Set_ID = @Id ORDER BY b.Lower_Incl;
END
GO
-- Makes a version the one in force; the version in force before it is retired. The caller has checked it and holds the transaction.
CREATE OR ALTER PROCEDURE dbo.usp_Lab_AllergyRuleSet_PutInForce @Id INT, @UserId INT
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE o SET Version_Status = N'Retired', Retired_By = @UserId, Retired_Date = GETDATE()
      FROM dbo.AllergyConfigVersion o JOIN dbo.AllergyConfigVersion n ON n.Rule_Set_ID = @Id AND n.Root_ID = o.Root_ID WHERE o.Version_Status = N'Approved' AND o.IsDeleted = 0;
    UPDATE dbo.AllergyConfigVersion SET Version_Status = N'Approved', Approved_By = @UserId, Approved_Date = GETDATE(), Review_Remarks = NULL WHERE Rule_Set_ID = @Id;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyRuleSet_Save
    @CompanyId INT, @Id INT = NULL, @Name NVARCHAR(150), @Antibody NVARCHAR(10), @Technique NVARCHAR(100) = NULL, @Kit_Name NVARCHAR(150) = NULL, @Kit_Insert_Version NVARCHAR(50) = NULL,
    @Analyser NVARCHAR(100) = NULL, @Unit_ID INT = NULL, @Lowest DECIMAL(9,3) = NULL, @Highest DECIMAL(9,3) = NULL, @Cutoff DECIMAL(9,3) = NULL, @Decimals TINYINT = 2,
    @Print_Class BIT = 1, @Bands NVARCHAR(MAX) = NULL, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SELECT @Id = NULLIF(@Id, 0), @Name = LTRIM(RTRIM(@Name));
    IF NULLIF(@Name, N'') IS NULL THROW 58620, 'Enter the rule set name.', 1;
    IF @UserId IS NULL THROW 58621, 'The user is not known. Sign in again.', 1;
    DECLARE @b TABLE (Class_Code NVARCHAR(10), Lower_Incl DECIMAL(9,3), Upper_Excl DECIMAL(9,3), Label NVARCHAR(100), Display_Colour CHAR(7), Is_Positive BIT);
    INSERT @b SELECT LTRIM(RTRIM(Class_Code)), Lower_Incl, Upper_Excl, NULLIF(LTRIM(RTRIM(Label)), N''), UPPER(ISNULL(Display_Colour, '#FFFFFF')), ISNULL(Is_Positive, 0)
      FROM OPENJSON(ISNULL(NULLIF(@Bands, N''), N'[]')) WITH (Class_Code NVARCHAR(10), Lower_Incl DECIMAL(9,3), Upper_Excl DECIMAL(9,3), Label NVARCHAR(100), Display_Colour CHAR(7), Is_Positive BIT);
    DECLARE @m NVARCHAR(300);
    IF EXISTS (SELECT 1 FROM @b WHERE NULLIF(Class_Code, N'') IS NULL OR Lower_Incl IS NULL) THROW 58622, 'Every band needs a class and a From value.', 1;
    SELECT TOP 1 @m = N'Class ' + Class_Code + N': the To value must be more than the From value.' FROM @b WHERE Lower_Incl < 0 OR Upper_Excl <= Lower_Incl;
    IF @m IS NOT NULL THROW 58623, @m, 1;
    IF EXISTS (SELECT 1 FROM @b GROUP BY Lower_Incl HAVING COUNT(*) > 1) THROW 58624, 'Two bands start at the same value.', 1;

    BEGIN TRAN;
    DECLARE @st NVARCHAR(12), @root INT;
    IF @Id IS NOT NULL
    BEGIN
        SELECT @st = Version_Status, @root = Root_ID FROM dbo.AllergyConfigVersion WITH (UPDLOCK) WHERE Rule_Set_ID = @Id AND CompanyId = @CompanyId AND IsDeleted = 0;
        IF @st IS NULL THROW 58625, 'Rule set not found.', 1;
        IF @st <> N'Draft' THROW 58626, 'Only a draft can be edited. Make a new version to change an approved rule set.', 1;
        IF EXISTS (SELECT 1 FROM dbo.AllergyConfigVersion WHERE Rule_Set_ID = @root AND Antibody <> @Antibody)
           AND (EXISTS (SELECT 1 FROM dbo.AllergyPanel WHERE Rule_Set_Root_ID = @root AND IsDeleted = 0) OR EXISTS (SELECT 1 FROM dbo.AllergyConfigVersion WHERE Root_ID = @root AND Rule_Set_ID <> @Id AND IsDeleted = 0))
            THROW 58627, 'The antibody cannot change: the rule set has a panel or other versions.', 1;
    END
    IF EXISTS (SELECT 1 FROM dbo.AllergyConfigVersion WHERE CompanyId = @CompanyId AND IsDeleted = 0 AND Rule_Set_Name = @Name AND Root_ID <> ISNULL(@root, 0))
        THROW 58628, 'Another rule set has this name.', 1;
    IF @Id IS NULL
    BEGIN
        INSERT dbo.AllergyConfigVersion (CompanyId, Rule_Set_Name, Antibody, Prepared_By, CreatedBy) VALUES (@CompanyId, @Name, @Antibody, @UserId, @UserId);
        SET @Id = SCOPE_IDENTITY();
        UPDATE dbo.AllergyConfigVersion SET Root_ID = @Id WHERE Rule_Set_ID = @Id;
    END
    UPDATE dbo.AllergyConfigVersion
       SET Rule_Set_Name = @Name, Antibody = @Antibody, Technique = NULLIF(LTRIM(RTRIM(@Technique)), N''), Kit_Name = NULLIF(LTRIM(RTRIM(@Kit_Name)), N''),
           Kit_Insert_Version = NULLIF(LTRIM(RTRIM(@Kit_Insert_Version)), N''), Analyser = NULLIF(LTRIM(RTRIM(@Analyser)), N''), Unit_ID = NULLIF(@Unit_ID, 0),
           Lowest_Reportable = @Lowest, Highest_Reportable = @Highest, Positive_Cutoff = @Cutoff, Decimals = @Decimals, Print_Class = @Print_Class,
           Prepared_By = @UserId, ModifiedDate = GETDATE()
     WHERE Rule_Set_ID = @Id;
    DELETE dbo.AllergyBand WHERE Rule_Set_ID = @Id;
    INSERT dbo.AllergyBand (Rule_Set_ID, Class_Code, Lower_Incl, Upper_Excl, Label, Display_Colour, Is_Positive)
    SELECT @Id, Class_Code, Lower_Incl, Upper_Excl, Label, Display_Colour, Is_Positive FROM @b;
    -- Hospital Settings > LAB: no approval needed, so a complete rule set is in force as soon as it is saved
    IF dbo.ufn_Lab_AllergyApprovalRequired(@CompanyId) = 0
    BEGIN
        DECLARE @p NVARCHAR(400) = dbo.ufn_Lab_AllergyRuleSetProblem(@Id);
        IF @p IS NOT NULL THROW 58631, @p, 1;
        EXEC dbo.usp_Lab_AllergyRuleSet_PutInForce @Id, @UserId;
    END
    COMMIT;
    SELECT @Id;
END
GO
-- @Action: SUBMIT, APPROVE, SENDBACK, RETIRE, DELETE
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyRuleSet_Move @CompanyId INT, @Id INT, @Action VARCHAR(10), @Remarks NVARCHAR(300) = NULL, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @UserId IS NULL THROW 58621, 'The user is not known. Sign in again.', 1;
    DECLARE @st NVARCHAR(12), @root INT, @prep INT, @sub INT, @m NVARCHAR(400);
    BEGIN TRAN;
    SELECT @st = Version_Status, @root = Root_ID, @prep = Prepared_By, @sub = Submitted_By FROM dbo.AllergyConfigVersion WITH (UPDLOCK) WHERE Rule_Set_ID = @Id AND CompanyId = @CompanyId AND IsDeleted = 0;
    IF @st IS NULL THROW 58625, 'Rule set not found.', 1;

    IF @Action = 'SUBMIT'
    BEGIN
        IF @st <> N'Draft' THROW 58630, 'Only a draft can be submitted.', 1;
        SET @m = dbo.ufn_Lab_AllergyRuleSetProblem(@Id);
        IF @m IS NOT NULL THROW 58631, @m, 1;
        UPDATE dbo.AllergyConfigVersion SET Version_Status = N'Submitted', Submitted_By = @UserId, Submitted_Date = GETDATE(), Review_Remarks = NULL WHERE Rule_Set_ID = @Id;
    END
    ELSE IF @Action = 'APPROVE'
    BEGIN
        IF @st <> N'Submitted' THROW 58632, 'Only a submitted rule set can be approved.', 1;
        IF @UserId IN (@prep, @sub) AND dbo.ufn_Lab_AllergyApprovalRequired(@CompanyId) = 1 THROW 58633, 'You prepared or submitted this version, so another person must approve it.', 1;
        SET @m = dbo.ufn_Lab_AllergyRuleSetProblem(@Id);
        IF @m IS NOT NULL THROW 58631, @m, 1;
        EXEC dbo.usp_Lab_AllergyRuleSet_PutInForce @Id, @UserId;
    END
    ELSE IF @Action = 'SENDBACK'
    BEGIN
        IF @st <> N'Submitted' THROW 58634, 'Only a submitted rule set can be sent back.', 1;
        IF NULLIF(LTRIM(RTRIM(@Remarks)), N'') IS NULL THROW 58635, 'Write what needs to be corrected.', 1;
        UPDATE dbo.AllergyConfigVersion SET Version_Status = N'Draft', Submitted_By = NULL, Submitted_Date = NULL, Review_Remarks = LTRIM(RTRIM(@Remarks)) WHERE Rule_Set_ID = @Id;
    END
    ELSE IF @Action = 'RETIRE'
    BEGIN
        IF @st <> N'Approved' THROW 58636, 'Only an approved rule set can be retired.', 1;
        SELECT TOP 1 @m = N'The active panel ' + Panel_Name + N' uses this rule set. Make the panel inactive first.' FROM dbo.AllergyPanel WHERE Rule_Set_Root_ID = @root AND Status = 1 AND IsDeleted = 0;
        IF @m IS NOT NULL THROW 58637, @m, 1;
        UPDATE dbo.AllergyConfigVersion SET Version_Status = N'Retired', Retired_By = @UserId, Retired_Date = GETDATE() WHERE Rule_Set_ID = @Id;
    END
    ELSE IF @Action = 'DELETE'
    BEGIN
        IF @st <> N'Draft' THROW 58638, 'Only a draft can be deleted.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.AllergyConfigVersion WHERE Root_ID = @root AND Rule_Set_ID <> @Id AND IsDeleted = 0)
           AND EXISTS (SELECT 1 FROM dbo.AllergyPanel WHERE Rule_Set_Root_ID = @root AND IsDeleted = 0) THROW 58639, 'A panel uses this rule set.', 1;
        UPDATE dbo.AllergyConfigVersion SET IsDeleted = 1, ModifiedDate = GETDATE() WHERE Rule_Set_ID = @Id;
    END
    ELSE THROW 58640, 'Unknown action.', 1;
    COMMIT;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyRuleSet_NewVersion @CompanyId INT, @Id INT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @UserId IS NULL THROW 58621, 'The user is not known. Sign in again.', 1;
    DECLARE @st NVARCHAR(12), @root INT, @new INT;
    BEGIN TRAN;
    SELECT @st = Version_Status, @root = Root_ID FROM dbo.AllergyConfigVersion WHERE Rule_Set_ID = @Id AND CompanyId = @CompanyId AND IsDeleted = 0;
    IF @st IS NULL THROW 58625, 'Rule set not found.', 1;
    IF @st NOT IN (N'Approved', N'Retired') THROW 58641, 'This version is still open: edit it instead.', 1;
    DECLARE @lock INT = (SELECT COUNT(*) FROM dbo.AllergyConfigVersion WITH (UPDLOCK, HOLDLOCK) WHERE Rule_Set_ID = @root);
    IF EXISTS (SELECT 1 FROM dbo.AllergyConfigVersion WHERE Root_ID = @root AND IsDeleted = 0 AND Version_Status IN (N'Draft', N'Submitted')) THROW 58642, 'A new version of this rule set is already open.', 1;
    INSERT dbo.AllergyConfigVersion (Root_ID, Version_No, CompanyId, Rule_Set_Name, Antibody, Technique, Kit_Name, Kit_Insert_Version, Analyser, Unit_ID, Lowest_Reportable, Highest_Reportable, Positive_Cutoff, Decimals, Print_Class, Prepared_By, CreatedBy)
    SELECT @root, (SELECT MAX(Version_No) + 1 FROM dbo.AllergyConfigVersion WHERE Root_ID = @root), CompanyId, Rule_Set_Name, Antibody, Technique, Kit_Name, Kit_Insert_Version, Analyser, Unit_ID, Lowest_Reportable, Highest_Reportable, Positive_Cutoff, Decimals, Print_Class, @UserId, @UserId
      FROM dbo.AllergyConfigVersion WHERE Rule_Set_ID = @Id;
    SET @new = SCOPE_IDENTITY();
    INSERT dbo.AllergyBand (Rule_Set_ID, Class_Code, Lower_Incl, Upper_Excl, Label, Display_Colour, Is_Positive)
    SELECT @new, Class_Code, Lower_Incl, Upper_Excl, Label, Display_Colour, Is_Positive FROM dbo.AllergyBand WHERE Rule_Set_ID = @Id;
    COMMIT;
    SELECT @new;
END
GO

-- ── Allergy Comments ───────────────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyComment_GetList @CompanyId INT, @Id INT = NULL, @Status BIT = NULL, @Trigger VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');
    SELECT Comment_ID, Trigger_Code, Language_Name, Comment_Text, Print_Order, Is_Editable, Status
      FROM dbo.AllergyComment
     WHERE CompanyId = @CompanyId AND IsDeleted = 0 AND (@Id IS NULL OR Comment_ID = @Id) AND (@Status IS NULL OR Status = @Status)
       AND (NULLIF(@Trigger, '') IS NULL OR Trigger_Code = @Trigger) AND (@Search IS NULL OR Comment_Text LIKE N'%' + @Search + N'%')
     ORDER BY Print_Order, Trigger_Code, Language_Name, Comment_ID;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyComment_Save
    @CompanyId INT, @Id INT = NULL, @Trigger VARCHAR(20), @Language NVARCHAR(30), @Text NVARCHAR(500), @Print_Order INT = 1, @Is_Editable BIT = 0, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT @Id = NULLIF(@Id, 0), @Text = LTRIM(RTRIM(@Text));
    IF NULLIF(@Text, N'') IS NULL THROW 58650, 'Enter the comment.', 1;
    IF EXISTS (SELECT 1 FROM dbo.AllergyComment WHERE CompanyId = @CompanyId AND IsDeleted = 0 AND Trigger_Code = @Trigger AND Language_Name = @Language AND Comment_Text = @Text AND Comment_ID <> ISNULL(@Id, 0))
        THROW 58651, 'The same comment already exists.', 1;
    IF @Id IS NULL
    BEGIN
        INSERT dbo.AllergyComment (CompanyId, Trigger_Code, Language_Name, Comment_Text, Print_Order, Is_Editable, Status, CreatedBy) VALUES (@CompanyId, @Trigger, @Language, @Text, @Print_Order, @Is_Editable, 1, @UserId);
        SET @Id = SCOPE_IDENTITY();
    END
    ELSE
    BEGIN
        UPDATE dbo.AllergyComment SET Trigger_Code = @Trigger, Language_Name = @Language, Comment_Text = @Text, Print_Order = @Print_Order, Is_Editable = @Is_Editable, ModifiedBy = @UserId, ModifiedDate = GETDATE()
         WHERE Comment_ID = @Id AND CompanyId = @CompanyId AND IsDeleted = 0;
        IF @@ROWCOUNT = 0 THROW 58652, 'Comment not found.', 1;
    END
    SELECT @Id;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyComment_SetStatus @CompanyId INT, @Id INT, @Status BIT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.AllergyComment SET Status = @Status, ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE Comment_ID = @Id AND CompanyId = @CompanyId AND IsDeleted = 0;
    IF @@ROWCOUNT = 0 THROW 58652, 'Comment not found.', 1;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyComment_Delete @CompanyId INT, @Id INT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.AllergyComment SET IsDeleted = 1, ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE Comment_ID = @Id AND CompanyId = @CompanyId AND IsDeleted = 0;
    IF @@ROWCOUNT = 0 THROW 58652, 'Comment not found.', 1;
END
GO

-- ── Allergy Panel ──────────────────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyPanel_GetList @CompanyId INT, @Id INT = NULL, @Status BIT = NULL, @Search NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');
    SELECT p.Panel_ID, p.Panel_Code, p.Panel_Name, p.Test_ID, t.Test_Code, t.Test_Name, t.Status AS Test_Status, p.Rule_Set_Root_ID, r.Rule_Set_Name, r.Antibody,
           (SELECT Version_No FROM dbo.AllergyConfigVersion v WHERE v.Root_ID = p.Rule_Set_Root_ID AND v.Version_Status = N'Approved' AND v.IsDeleted = 0) AS Approved_Version,
           p.Report_Layout, p.Disclaimer, p.Status, (SELECT COUNT(*) FROM dbo.AllergyPanelItem i WHERE i.Panel_ID = p.Panel_ID) AS Allergen_Count
      FROM dbo.AllergyPanel p
      JOIN dbo.LabInvestigationMaster t ON t.Test_ID = p.Test_ID
      -- the name of the newest version
      CROSS APPLY (SELECT TOP 1 Rule_Set_Name, Antibody FROM dbo.AllergyConfigVersion v WHERE v.Root_ID = p.Rule_Set_Root_ID ORDER BY v.IsDeleted, v.Version_No DESC) r
     WHERE p.CompanyId = @CompanyId AND p.IsDeleted = 0 AND (@Id IS NULL OR p.Panel_ID = @Id) AND (@Status IS NULL OR p.Status = @Status)
       AND (@Search IS NULL OR p.Panel_Name LIKE N'%' + @Search + N'%' OR p.Panel_Code LIKE N'%' + @Search + N'%' OR t.Test_Name LIKE N'%' + @Search + N'%')
     ORDER BY p.Panel_Name;
    IF @Id IS NOT NULL
        SELECT a.Allergen_ID, a.Allergen_Code, a.Allergen_Name, a.Scientific_Name, a.Allergen_Group, a.Antibody, a.Status
          FROM dbo.AllergyPanelItem i JOIN dbo.AllergyPanel p ON p.Panel_ID = i.Panel_ID AND p.CompanyId = @CompanyId JOIN dbo.AllergyAllergen a ON a.Allergen_ID = i.Allergen_ID
         WHERE i.Panel_ID = @Id ORDER BY i.Display_Order;
END
GO
-- the choices of the panel form: tests of type Allergic, rule sets (by family), active allergens
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyPanel_Lookups @CompanyId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT Test_ID AS Id, Test_Name + N' (' + Test_Code + N')' + CASE WHEN Status = 0 THEN N' - inactive' ELSE N'' END AS Text FROM dbo.LabInvestigationMaster
     WHERE CompanyId = @CompanyId AND IsDeleted = 0 AND Reporting_Type = N'Allergic' ORDER BY Test_Name;
    SELECT r.Root_ID AS Id, r.Rule_Set_Name + N' [' + r.Antibody + N'] - ' + ISNULL(N'approved, version ' + CAST(ap.Version_No AS NVARCHAR(5)), LOWER(r.Version_Status)) AS Text, r.Antibody
      FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY Root_ID ORDER BY Version_No DESC) AS rn FROM dbo.AllergyConfigVersion WHERE CompanyId = @CompanyId AND IsDeleted = 0) r
      LEFT JOIN dbo.AllergyConfigVersion ap ON ap.Root_ID = r.Root_ID AND ap.Version_Status = N'Approved' AND ap.IsDeleted = 0
     WHERE r.rn = 1 ORDER BY r.Rule_Set_Name;
    SELECT Allergen_ID AS Id, Allergen_Code + N' - ' + Allergen_Name AS Text, Antibody, Allergen_Group FROM dbo.AllergyAllergen
     WHERE CompanyId = @CompanyId AND IsDeleted = 0 AND Status = 1 ORDER BY Allergen_Group, Display_Order, Allergen_ID;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyPanel_Save
    @CompanyId INT, @Id INT = NULL, @Name NVARCHAR(150), @Test_ID INT, @Rule_Set_Root_ID INT, @Report_Layout NVARCHAR(20) = N'Grouped', @Disclaimer NVARCHAR(500) = NULL,
    @Allergen_IDs NVARCHAR(MAX) = NULL, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SELECT @Id = NULLIF(@Id, 0), @Name = LTRIM(RTRIM(@Name));
    DECLARE @m NVARCHAR(400), @ab NVARCHAR(10), @code NVARCHAR(50), @on BIT = 0;
    IF NULLIF(@Name, N'') IS NULL THROW 58660, 'Enter the panel name.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.LabInvestigationMaster WHERE Test_ID = @Test_ID AND CompanyId = @CompanyId AND IsDeleted = 0 AND Reporting_Type = N'Allergic')
        THROW 58661, 'Choose a test with the reporting type Allergic.', 1;
    SELECT TOP 1 @ab = Antibody FROM dbo.AllergyConfigVersion WHERE Root_ID = @Rule_Set_Root_ID AND CompanyId = @CompanyId AND IsDeleted = 0;
    IF @ab IS NULL THROW 58662, 'Choose the rule set.', 1;
    IF EXISTS (SELECT 1 FROM dbo.AllergyPanel WHERE CompanyId = @CompanyId AND IsDeleted = 0 AND Panel_Name = @Name AND Panel_ID <> ISNULL(@Id, 0)) THROW 58663, 'Another panel has this name.', 1;

    DECLARE @a TABLE (Allergen_ID INT PRIMARY KEY, Ord INT);
    INSERT @a SELECT CAST(value AS INT), MIN(CAST([key] AS INT)) + 1 FROM OPENJSON(ISNULL(NULLIF(@Allergen_IDs, N''), N'[]')) GROUP BY CAST(value AS INT);
    IF EXISTS (SELECT 1 FROM @a x WHERE NOT EXISTS (SELECT 1 FROM dbo.AllergyAllergen a WHERE a.Allergen_ID = x.Allergen_ID AND a.CompanyId = @CompanyId AND a.IsDeleted = 0)) THROW 58664, 'An allergen was not found.', 1;
    -- an inactive allergen may stay in a panel that already has it, but cannot be added
    SELECT TOP 1 @m = N'Allergen ' + a.Allergen_Code + N' ' + a.Allergen_Name + N' is inactive and cannot be added.' FROM @a x JOIN dbo.AllergyAllergen a ON a.Allergen_ID = x.Allergen_ID AND a.Status = 0
     WHERE NOT EXISTS (SELECT 1 FROM dbo.AllergyPanelItem i WHERE i.Panel_ID = @Id AND i.Allergen_ID = x.Allergen_ID);
    IF @m IS NOT NULL THROW 58665, @m, 1;
    SELECT TOP 1 @m = N'Allergen ' + a.Allergen_Code + N' is for ' + a.Antibody + N' and cannot be added to an ' + @ab + N' panel.' FROM @a x JOIN dbo.AllergyAllergen a ON a.Allergen_ID = x.Allergen_ID AND a.Antibody <> @ab ORDER BY x.Ord;
    IF @m IS NOT NULL THROW 58666, @m, 1;

    BEGIN TRAN;
    IF @Id IS NULL
    BEGIN
        EXEC dbo.usp_Company_NextCode 'AllergyPanel', 'Panel_ID', 'Panel_Code', 'ALP', 4, @code OUTPUT;
        INSERT dbo.AllergyPanel (CompanyId, Panel_Code, Panel_Name, Test_ID, Rule_Set_Root_ID, CreatedBy) VALUES (@CompanyId, @code, @Name, @Test_ID, @Rule_Set_Root_ID, @UserId);
        SET @Id = SCOPE_IDENTITY();
    END
    ELSE
    BEGIN
        SELECT @on = Status FROM dbo.AllergyPanel WITH (UPDLOCK) WHERE Panel_ID = @Id AND CompanyId = @CompanyId AND IsDeleted = 0;
        IF @@ROWCOUNT = 0 THROW 58667, 'Panel not found.', 1;
        IF @on = 1 AND EXISTS (SELECT 1 FROM dbo.AllergyPanel WHERE CompanyId = @CompanyId AND Test_ID = @Test_ID AND Status = 1 AND IsDeleted = 0 AND Panel_ID <> @Id) THROW 58668, 'The test already has an active panel.', 1;
    END
    UPDATE dbo.AllergyPanel SET Panel_Name = @Name, Test_ID = @Test_ID, Rule_Set_Root_ID = @Rule_Set_Root_ID, Report_Layout = @Report_Layout, Disclaimer = NULLIF(LTRIM(RTRIM(@Disclaimer)), N''),
           ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE Panel_ID = @Id;
    DELETE dbo.AllergyPanelItem WHERE Panel_ID = @Id;
    INSERT dbo.AllergyPanelItem (Panel_ID, Allergen_ID, Display_Order) SELECT @Id, Allergen_ID, Ord FROM @a;
    IF @on = 1
    BEGIN
        SET @m = dbo.ufn_Lab_AllergyPanelProblem(@Id);
        IF @m IS NOT NULL THROW 58669, @m, 1;
    END
    COMMIT;
    SELECT @Id;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyPanel_SetStatus @CompanyId INT, @Id INT, @Status BIT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @m NVARCHAR(400);
    IF NOT EXISTS (SELECT 1 FROM dbo.AllergyPanel WHERE Panel_ID = @Id AND CompanyId = @CompanyId AND IsDeleted = 0) THROW 58667, 'Panel not found.', 1;
    IF @Status = 1 SET @m = dbo.ufn_Lab_AllergyPanelProblem(@Id);
    IF @m IS NOT NULL THROW 58669, @m, 1;
    UPDATE dbo.AllergyPanel SET Status = @Status, ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE Panel_ID = @Id;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabAllergyPanel_Delete @CompanyId INT, @Id INT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM dbo.AllergyPanel WHERE Panel_ID = @Id AND CompanyId = @CompanyId AND IsDeleted = 0 AND Status = 1) THROW 58670, 'Make the panel inactive before deleting it.', 1;
    UPDATE dbo.AllergyPanel SET IsDeleted = 1, ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE Panel_ID = @Id AND CompanyId = @CompanyId AND IsDeleted = 0;
    IF @@ROWCOUNT = 0 THROW 58667, 'Panel not found.', 1;
END
GO

-- ── starter kit ────────────────────────────────────────────────────────────────────────────────────────────────
-- Real data for a new company: allergens (codes and names of the ImmunoCAP list, Thermo Fisher 2023-11), the usual 0-6 class
-- bands as a DRAFT rule set, the standard comments (inactive until reviewed) and three draft panels with their tests
-- (inactive, no price). Rows that exist - also edited or deleted ones - are never changed, so it may be run again.
CREATE OR ALTER PROCEDURE dbo.usp_Lab_Allergy_LoadStarterKit @CompanyId INT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.CompanyMaster WHERE CompanyId = @CompanyId) THROW 58680, 'Company not found.', 1;
    DECLARE @nA INT, @nC INT, @nR INT = 0, @nP INT = 0, @unit INT, @rs INT, @code NVARCHAR(50);
    DECLARE @a TABLE (Ord INT, Code NVARCHAR(20) PRIMARY KEY, Nm NVARCHAR(150), Sci NVARCHAR(150), Loc NVARCHAR(150), Grp NVARCHAR(20), Par NVARCHAR(20));
    INSERT @a VALUES
 (10, N'd1', N'House dust mite (D. pteronyssinus)', N'Dermatophagoides pteronyssinus', N'धूल का घुन', N'Mites', NULL),
 (20, N'd2', N'House dust mite (D. farinae)', N'Dermatophagoides farinae', N'धूल का घुन', N'Mites', NULL),
 (30, N'd201', N'Tropical mite (Blomia)', N'Blomia tropicalis', NULL, N'Mites', NULL),
 (40, N'd72', N'Storage mite (Tyrophagus)', N'Tyrophagus putrescentiae', NULL, N'Mites', NULL),
 (50, N'd70', N'Storage mite (Acarus)', N'Acarus siro', NULL, N'Mites', NULL),
 (60, N'd202', N'Der p 1', NULL, NULL, N'Mites', N'd1'),
 (70, N'd203', N'Der p 2', NULL, NULL, N'Mites', N'd1'),
 (80, N'd209', N'Der p 23', NULL, NULL, N'Mites', N'd1'),
 (90, N'g2', N'Bermuda grass', N'Cynodon dactylon', N'दूब घास', N'Pollens', NULL),
 (100, N'g10', N'Johnson grass', N'Sorghum halepense', NULL, N'Pollens', NULL),
 (110, N'g6', N'Timothy grass', N'Phleum pratense', NULL, N'Pollens', NULL),
 (120, N'g202', N'Maize pollen', N'Zea mays', N'मक्का का पराग', N'Pollens', NULL),
 (130, N'g8', N'Meadow grass', N'Poa pratensis', NULL, N'Pollens', NULL),
 (140, N'w1', N'Common ragweed', N'Ambrosia artemisiifolia', NULL, N'Pollens', NULL),
 (150, N'w6', N'Mugwort', N'Artemisia vulgaris', NULL, N'Pollens', NULL),
 (160, N'w10', N'Goosefoot', N'Chenopodium album', N'बथुआ', N'Pollens', NULL),
 (170, N'w14', N'Common pigweed', N'Amaranthus retroflexus', N'चौलाई', N'Pollens', NULL),
 (180, N'w13', N'Cocklebur', N'Xanthium commune', NULL, N'Pollens', NULL),
 (190, N'w204', N'Sunflower pollen', N'Helianthus annuus', N'सूरजमुखी', N'Pollens', NULL),
 (200, N't20', N'Mesquite', N'Prosopis juliflora', N'विलायती कीकर', N'Pollens', NULL),
 (210, N't19', N'Acacia', N'Acacia longifolia', NULL, N'Pollens', NULL),
 (220, N't18', N'Eucalyptus', N'Eucalyptus spp.', N'नीलगिरी', N'Pollens', NULL),
 (230, N't70', N'White mulberry', N'Morus alba', N'शहतूत', N'Pollens', NULL),
 (240, N't3', N'Birch', N'Betula verrucosa', NULL, N'Pollens', NULL),
 (250, N'g216', N'Cyn d 1', NULL, NULL, N'Pollens', N'g2'),
 (260, N'm3', N'Aspergillus fumigatus', N'Aspergillus fumigatus', NULL, N'Moulds', NULL),
 (270, N'm207', N'Aspergillus niger', N'Aspergillus niger', NULL, N'Moulds', NULL),
 (280, N'm6', N'Alternaria alternata', N'Alternaria alternata', NULL, N'Moulds', NULL),
 (290, N'm2', N'Cladosporium herbarum', N'Cladosporium herbarum', NULL, N'Moulds', NULL),
 (300, N'm1', N'Penicillium chrysogenum', N'Penicillium chrysogenum', NULL, N'Moulds', NULL),
 (310, N'm16', N'Curvularia lunata', N'Curvularia lunata', NULL, N'Moulds', NULL),
 (320, N'm11', N'Rhizopus nigricans', N'Rhizopus nigricans', NULL, N'Moulds', NULL),
 (330, N'm5', N'Candida albicans', N'Candida albicans', NULL, N'Moulds', NULL),
 (340, N'm218', N'Asp f 1', NULL, NULL, N'Moulds', N'm3'),
 (350, N'm229', N'Alt a 1', NULL, NULL, N'Moulds', N'm6'),
 (360, N'e1', N'Cat dander', N'Felis domesticus', N'बिल्ली की रूसी', N'Animals', NULL),
 (370, N'e5', N'Dog dander', N'Canis familiaris', N'कुत्ते की रूसी', N'Animals', NULL),
 (380, N'e4', N'Cow dander', N'Bos taurus', N'गाय की रूसी', N'Animals', NULL),
 (390, N'e3', N'Horse dander', N'Equus caballus', N'घोड़े की रूसी', N'Animals', NULL),
 (400, N'e85', N'Chicken feathers', N'Gallus domesticus', N'मुर्गी के पंख', N'Animals', NULL),
 (410, N'e215', N'Pigeon feathers', N'Columba spp.', N'कबूतर के पंख', N'Animals', NULL),
 (420, N'e94', N'Fel d 1', NULL, NULL, N'Animals', N'e1'),
 (430, N'e101', N'Can f 1', NULL, NULL, N'Animals', N'e5'),
 (440, N'e102', N'Can f 2', NULL, NULL, N'Animals', N'e5'),
 (450, N'f1', N'Egg white', N'Gallus domesticus', N'अंडे की सफेदी', N'Foods', NULL),
 (460, N'f75', N'Egg yolk', N'Gallus domesticus', N'अंडे की जर्दी', N'Foods', NULL),
 (470, N'f2', N'Cow''s milk', N'Bos taurus', N'गाय का दूध', N'Foods', NULL),
 (480, N'f13', N'Peanut', N'Arachis hypogaea', N'मूंगफली', N'Foods', NULL),
 (490, N'f4', N'Wheat', N'Triticum aestivum', N'गेहूं', N'Foods', NULL),
 (500, N'f14', N'Soybean', N'Glycine max', N'सोयाबीन', N'Foods', NULL),
 (510, N'f9', N'Rice', N'Oryza sativa', N'चावल', N'Foods', NULL),
 (520, N'f8', N'Maize (corn)', N'Zea mays', N'मक्का', N'Foods', NULL),
 (530, N'f7', N'Oat', N'Avena sativa', N'जई', N'Foods', NULL),
 (540, N'f309', N'Chickpea', N'Cicer arietinum', N'चना', N'Foods', NULL),
 (550, N'f235', N'Lentil', N'Lens culinaris', N'मसूर', N'Foods', NULL),
 (560, N'f12', N'Pea', N'Pisum sativum', N'मटर', N'Foods', NULL),
 (570, N'f10', N'Sesame seed', N'Sesamum indicum', N'तिल', N'Foods', NULL),
 (580, N'f89', N'Mustard', N'Sinapis spp.', N'सरसों', N'Foods', NULL),
 (590, N'f202', N'Cashew nut', N'Anacardium occidentale', N'काजू', N'Foods', NULL),
 (600, N'f20', N'Almond', N'Prunus dulcis', N'बादाम', N'Foods', NULL),
 (610, N'f256', N'Walnut', N'Juglans spp.', N'अखरोट', N'Foods', NULL),
 (620, N'f203', N'Pistachio', N'Pistacia vera', N'पिस्ता', N'Foods', NULL),
 (630, N'f17', N'Hazelnut', N'Corylus avellana', NULL, N'Foods', NULL),
 (640, N'f36', N'Coconut', N'Cocos nucifera', N'नारियल', N'Foods', NULL),
 (650, N'f3', N'Codfish', N'Gadus morhua', N'कॉड मछली', N'Foods', NULL),
 (660, N'f40', N'Tuna', N'Thunnus albacares', N'टूना मछली', N'Foods', NULL),
 (670, N'f41', N'Salmon', N'Salmo salar', N'सैल्मन मछली', N'Foods', NULL),
 (680, N'f24', N'Shrimp / prawn', N'Penaeus and Pandalus spp.', N'झींगा', N'Foods', NULL),
 (690, N'f23', N'Crab', N'Cancer pagurus', N'केकड़ा', N'Foods', NULL),
 (700, N'f83', N'Chicken meat', N'Gallus domesticus', N'चिकन', N'Foods', NULL),
 (710, N'f88', N'Mutton', N'Ovis aries', N'मटन', N'Foods', NULL),
 (720, N'f262', N'Brinjal (aubergine)', N'Solanum melongena', N'बैंगन', N'Foods', NULL),
 (730, N'f25', N'Tomato', N'Solanum lycopersicum', N'टमाटर', N'Foods', NULL),
 (740, N'f35', N'Potato', N'Solanum tuberosum', N'आलू', N'Foods', NULL),
 (750, N'f31', N'Carrot', N'Daucus carota', N'गाजर', N'Foods', NULL),
 (760, N'f48', N'Onion', N'Allium cepa', N'प्याज', N'Foods', NULL),
 (770, N'f47', N'Garlic', N'Allium sativum', N'लहसुन', N'Foods', NULL),
 (780, N'f92', N'Banana', N'Musa spp.', N'केला', N'Foods', NULL),
 (790, N'f91', N'Mango', N'Mangifera indica', N'आम', N'Foods', NULL),
 (800, N'f49', N'Apple', N'Malus domestica', N'सेब', N'Foods', NULL),
 (810, N'f33', N'Orange', N'Citrus sinensis', N'संतरा', N'Foods', NULL),
 (820, N'f84', N'Kiwi', N'Actinidia deliciosa', N'कीवी', N'Foods', NULL),
 (830, N'f45', N'Baker''s yeast', N'Saccharomyces cerevisiae', N'खमीर', N'Foods', NULL),
 (840, N'f93', N'Cocoa', N'Theobroma cacao', N'कोको', N'Foods', NULL),
 (850, N'f79', N'Gluten', NULL, NULL, N'Foods', NULL),
 (860, N'f233', N'Gal d 1 (ovomucoid)', NULL, NULL, N'Foods', N'f1'),
 (870, N'f232', N'Gal d 2 (ovalbumin)', NULL, NULL, N'Foods', N'f1'),
 (880, N'f76', N'Bos d 4 (alpha-lactalbumin)', NULL, NULL, N'Foods', N'f2'),
 (890, N'f77', N'Bos d 5 (beta-lactoglobulin)', NULL, NULL, N'Foods', N'f2'),
 (900, N'f78', N'Bos d 8 (casein)', NULL, NULL, N'Foods', N'f2'),
 (910, N'f422', N'Ara h 1', NULL, NULL, N'Foods', N'f13'),
 (920, N'f423', N'Ara h 2', NULL, NULL, N'Foods', N'f13'),
 (930, N'f424', N'Ara h 3', NULL, NULL, N'Foods', N'f13'),
 (940, N'f447', N'Ara h 6', NULL, NULL, N'Foods', N'f13'),
 (950, N'f352', N'Ara h 8', NULL, NULL, N'Foods', N'f13'),
 (960, N'f427', N'Ara h 9', NULL, NULL, N'Foods', N'f13'),
 (970, N'f416', N'Tri a 19 (omega-5 gliadin)', NULL, NULL, N'Foods', N'f4'),
 (980, N'f431', N'Gly m 5', NULL, NULL, N'Foods', N'f14'),
 (990, N'f432', N'Gly m 6', NULL, NULL, N'Foods', N'f14'),
 (1000, N'f449', N'Ses i 1', NULL, NULL, N'Foods', N'f10'),
 (1010, N'f443', N'Ana o 3', NULL, NULL, N'Foods', N'f202'),
 (1020, N'f441', N'Jug r 1', NULL, NULL, N'Foods', N'f256'),
 (1030, N'f351', N'Pen a 1 (tropomyosin)', NULL, NULL, N'Foods', N'f24'),
 (1040, N'i6', N'German cockroach', N'Blattella germanica', N'तिलचट्टा', N'Insects', NULL),
 (1050, N'i206', N'American cockroach', N'Periplaneta americana', N'तिलचट्टा', N'Insects', NULL),
 (1060, N'i71', N'Mosquito', N'Aedes communis', N'मच्छर', N'Insects', NULL),
 (1070, N'i1', N'Honey bee venom', N'Apis mellifera', N'मधुमक्खी का विष', N'Insects', NULL),
 (1080, N'i3', N'Wasp venom', N'Vespula spp.', N'ततैया का विष', N'Insects', NULL),
 (1090, N'i4', N'Paper wasp venom', N'Polistes spp.', NULL, N'Insects', NULL),
 (1100, N'i70', N'Fire ant', N'Solenopsis invicta', NULL, N'Insects', NULL),
 (1110, N'i208', N'Api m 1', NULL, NULL, N'Insects', N'i1'),
 (1120, N'i209', N'Ves v 5', NULL, NULL, N'Insects', N'i3'),
 (1130, N'c1', N'Penicilloyl G', NULL, NULL, N'Drugs', NULL),
 (1140, N'c2', N'Penicilloyl V', NULL, NULL, N'Drugs', NULL),
 (1150, N'c5', N'Ampicilloyl', NULL, NULL, N'Drugs', NULL),
 (1160, N'c6', N'Amoxicilloyl', NULL, NULL, N'Drugs', NULL),
 (1170, N'c7', N'Cefaclor', NULL, NULL, N'Drugs', NULL),
 (1180, N'c8', N'Chlorhexidine', NULL, NULL, N'Drugs', NULL),
 (1190, N'c73', N'Insulin (human)', NULL, NULL, N'Drugs', NULL),
 (1200, N'c74', N'Gelatin', NULL, NULL, N'Drugs', NULL),
 (1210, N'k82', N'Latex', N'Hevea brasiliensis', NULL, N'Others', NULL),
 (1220, N'k72', N'Ispaghula (isabgol)', N'Plantago ovata', N'ईसबगोल', N'Others', NULL),
 (1230, N'o215', N'Alpha-gal', NULL, NULL, N'Others', NULL),
 (1240, N'p1', N'Ascaris', N'Ascaris spp.', NULL, N'Others', NULL);

    BEGIN TRAN;
    -- units (the Unit Master is shared by all companies)
    IF NOT EXISTS (SELECT 1 FROM dbo.LabUnitMaster WHERE IsDeleted = 0 AND Unit_Symbol = N'kUA/L')
    BEGIN
        EXEC dbo.usp_Company_NextCode 'LabUnitMaster', 'Unit_ID', 'Unit_Code', 'UNT', 4, @code OUTPUT;
        INSERT dbo.LabUnitMaster (CompanyId, Unit_Name, Unit_Code, Unit_Symbol, Display_Order, Status, CreatedBy, CreatedDate, IsDeleted) VALUES (@CompanyId, N'Kilounits of Allergen-specific Antibody per Liter', @code, N'kUA/L', 100, 1, @UserId, GETDATE(), 0);
    END
    IF NOT EXISTS (SELECT 1 FROM dbo.LabUnitMaster WHERE IsDeleted = 0 AND Unit_Symbol = N'kU/L')
    BEGIN
        EXEC dbo.usp_Company_NextCode 'LabUnitMaster', 'Unit_ID', 'Unit_Code', 'UNT', 4, @code OUTPUT;
        INSERT dbo.LabUnitMaster (CompanyId, Unit_Name, Unit_Code, Unit_Symbol, Display_Order, Status, CreatedBy, CreatedDate, IsDeleted) VALUES (@CompanyId, N'Kilounits per Liter', @code, N'kU/L', 101, 1, @UserId, GETDATE(), 0);
    END
    SELECT TOP 1 @unit = Unit_ID FROM dbo.LabUnitMaster WHERE IsDeleted = 0 AND Unit_Symbol = N'kUA/L' ORDER BY Unit_ID;

    -- allergens: whole allergens first, then the components under their parent
    INSERT dbo.AllergyAllergen (CompanyId, Allergen_Code, Allergen_Name, Scientific_Name, Local_Name, Allergen_Group, Display_Order, CreatedBy)
    SELECT @CompanyId, Code, Nm, Sci, Loc, Grp, Ord, @UserId FROM @a a WHERE Par IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.AllergyAllergen x WHERE x.CompanyId = @CompanyId AND x.Allergen_Code = a.Code) ORDER BY Ord;
    SET @nA = @@ROWCOUNT;
    INSERT dbo.AllergyAllergen (CompanyId, Allergen_Code, Allergen_Name, Allergen_Group, Parent_Allergen_ID, Display_Order, CreatedBy)
    SELECT @CompanyId, a.Code, a.Nm, a.Grp, p.Allergen_ID, a.Ord, @UserId
      FROM @a a JOIN dbo.AllergyAllergen p ON p.CompanyId = @CompanyId AND p.Allergen_Code = a.Par AND p.IsDeleted = 0 AND p.Parent_Allergen_ID IS NULL
     WHERE NOT EXISTS (SELECT 1 FROM dbo.AllergyAllergen x WHERE x.CompanyId = @CompanyId AND x.Allergen_Code = a.Code) ORDER BY a.Ord;
    SET @nA += @@ROWCOUNT;

    -- rule set: draft; the kit insert version is left blank on purpose, so the lab must check the limits against its own kit
    SELECT TOP 1 @rs = Root_ID FROM dbo.AllergyConfigVersion WHERE CompanyId = @CompanyId AND Rule_Set_Name = N'Specific IgE - class 0 to 6' ORDER BY IsDeleted, Rule_Set_ID;
    IF @rs IS NULL
    BEGIN
        INSERT dbo.AllergyConfigVersion (CompanyId, Rule_Set_Name, Antibody, Technique, Kit_Name, Unit_ID, Lowest_Reportable, Highest_Reportable, Positive_Cutoff, Decimals, Print_Class, Prepared_By, CreatedBy)
        VALUES (@CompanyId, N'Specific IgE - class 0 to 6', N'IgE', N'Fluorescence Enzyme Immunoassay (FEIA)', N'ImmunoCAP Specific IgE', @unit, 0.10, 100, 0.35, 2, 1, @UserId, @UserId);
        SET @rs = SCOPE_IDENTITY();
        UPDATE dbo.AllergyConfigVersion SET Root_ID = @rs WHERE Rule_Set_ID = @rs;
        INSERT dbo.AllergyBand (Rule_Set_ID, Class_Code, Lower_Incl, Upper_Excl, Label, Display_Colour, Is_Positive) VALUES
         (@rs, N'0', 0, 0.35, N'Not detected or very low', '#FFFFFF', 0), (@rs, N'1', 0.35, 0.70, N'Low', '#EDE9FE', 1), (@rs, N'2', 0.70, 3.50, N'Moderate', '#DDD6FE', 1),
         (@rs, N'3', 3.50, 17.5, N'High', '#C4B5FD', 1), (@rs, N'4', 17.5, 50, N'Very high', '#A78BFA', 1), (@rs, N'5', 50, 100, N'Very high', '#8B5CF6', 1), (@rs, N'6', 100, NULL, N'Extremely high', '#6D28D9', 1);
        SET @nR = 1;
    END

    -- the other methods, also drafts. A value is filled only where the maker or a standard publishes it; what is blank must come
    -- from the lab's own kit insert, and until then the draft cannot be submitted:
    --   IMMULITE 3gAllergy: 0.10-100 kU/L, class 5 starts at 52.5 (not 50)   EUROLINE: EAST classes, limits not published -> blank
    --   IgG4: no accepted cut-off -> blank   Total IgE: 2-5000 kU/L, adult upper limit 114   Skin prick: wheal of 3 mm or more
    IF NOT EXISTS (SELECT 1 FROM dbo.LabUnitMaster WHERE IsDeleted = 0 AND Unit_Symbol = N'mgA/L')
    BEGIN
        EXEC dbo.usp_Company_NextCode 'LabUnitMaster', 'Unit_ID', 'Unit_Code', 'UNT', 4, @code OUTPUT;
        INSERT dbo.LabUnitMaster (CompanyId, Unit_Name, Unit_Code, Unit_Symbol, Display_Order, Status, CreatedBy, CreatedDate, IsDeleted) VALUES (@CompanyId, N'Milligrams of Allergen-specific Antibody per Liter', @code, N'mgA/L', 102, 1, @UserId, GETDATE(), 0);
    END
    DECLARE @r TABLE (Nm NVARCHAR(150), Ab NVARCHAR(10), Tech NVARCHAR(100), Kit NVARCHAR(150), An NVARCHAR(100), Un NVARCHAR(20), Lo DECIMAL(9,3), Hi DECIMAL(9,3), Cut DECIMAL(9,3), Dc TINYINT, Pc BIT);
    INSERT @r VALUES
     (N'Specific IgE - IMMULITE 3gAllergy', N'IgE', N'Chemiluminescence Immunoassay (CLIA)', N'IMMULITE 2000 3gAllergy Specific IgE', N'IMMULITE 2000', N'kU/L', 0.10, 100, 0.35, 2, 1),
     (N'Specific IgE - EUROLINE strip', N'IgE', N'Immunoblot (multiplex strip)', N'EUROLINE (EUROIMMUN)', N'EUROLineScan', N'kU/L', NULL, NULL, NULL, 2, 1),
     (N'Specific IgG4', N'IgG4', N'Fluorescence Enzyme Immunoassay (FEIA)', N'ImmunoCAP Specific IgG4', NULL, N'mgA/L', NULL, NULL, NULL, 2, 0),
     (N'Total IgE - adult', N'IgE', N'Fluorescence Enzyme Immunoassay (FEIA)', N'ImmunoCAP Total IgE', NULL, N'kU/L', 2, 5000, 114, 0, 0),
     (N'Skin prick test - wheal size', N'IgE', N'Skin Prick Test', NULL, NULL, N'mm', 0, NULL, 3, 0, 0);
    DECLARE @n1 TABLE (Id INT, Nm NVARCHAR(150));
    INSERT dbo.AllergyConfigVersion (CompanyId, Rule_Set_Name, Antibody, Technique, Kit_Name, Analyser, Unit_ID, Lowest_Reportable, Highest_Reportable, Positive_Cutoff, Decimals, Print_Class, Prepared_By, CreatedBy)
    OUTPUT inserted.Rule_Set_ID, inserted.Rule_Set_Name INTO @n1
    SELECT @CompanyId, r.Nm, r.Ab, r.Tech, r.Kit, r.An, (SELECT TOP 1 Unit_ID FROM dbo.LabUnitMaster u WHERE u.IsDeleted = 0 AND u.Unit_Symbol = r.Un ORDER BY Unit_ID), r.Lo, r.Hi, r.Cut, r.Dc, r.Pc, @UserId, @UserId
      FROM @r r WHERE NOT EXISTS (SELECT 1 FROM dbo.AllergyConfigVersion x WHERE x.CompanyId = @CompanyId AND x.Rule_Set_Name = r.Nm);
    SET @nR += @@ROWCOUNT;
    UPDATE v SET Root_ID = v.Rule_Set_ID FROM dbo.AllergyConfigVersion v JOIN @n1 n ON n.Id = v.Rule_Set_ID;
    INSERT dbo.AllergyBand (Rule_Set_ID, Class_Code, Lower_Incl, Upper_Excl, Label, Display_Colour, Is_Positive)
    SELECT n.Id, b.Cl, b.Lo, b.Up, b.Lb, b.Co, b.Po FROM @n1 n JOIN (VALUES
         (N'Specific IgE - IMMULITE 3gAllergy', N'0', 0, 0.35, N'Absent or very low', '#FFFFFF', 0), (N'Specific IgE - IMMULITE 3gAllergy', N'1', 0.35, 0.70, N'Low', '#EDE9FE', 1),
         (N'Specific IgE - IMMULITE 3gAllergy', N'2', 0.70, 3.50, N'Moderate', '#DDD6FE', 1), (N'Specific IgE - IMMULITE 3gAllergy', N'3', 3.50, 17.5, N'High', '#C4B5FD', 1),
         (N'Specific IgE - IMMULITE 3gAllergy', N'4', 17.5, 52.5, N'Very high', '#A78BFA', 1), (N'Specific IgE - IMMULITE 3gAllergy', N'5', 52.5, 100, N'Very high', '#8B5CF6', 1),
         (N'Specific IgE - IMMULITE 3gAllergy', N'6', 100, NULL, N'Very high', '#6D28D9', 1),
         (N'Total IgE - adult', N'0', 0, 114, N'Within the adult limit', '#FFFFFF', 0), (N'Total IgE - adult', N'1', 114, NULL, N'Raised', '#C4B5FD', 1),
         (N'Skin prick test - wheal size', N'0', 0, 3, N'Negative', '#FFFFFF', 0), (N'Skin prick test - wheal size', N'1', 3, NULL, N'Positive', '#C4B5FD', 1)) b(Nm, Cl, Lo, Up, Lb, Co, Po) ON b.Nm = n.Nm;

    -- comments: one per trigger, inactive until a pathologist has read them
    INSERT dbo.AllergyComment (CompanyId, Trigger_Code, Language_Name, Comment_Text, Print_Order, Is_Editable, Status, CreatedBy)
    SELECT @CompanyId, v.T, N'English', v.X, v.O, 0, 0, @UserId
      FROM (VALUES (1, 'ANY_POSITIVE', N'This shows sensitisation, not proof of allergy. Please interpret with the patient’s symptoms and history.'),
                   (2, 'CLASS_PRINTED', N'Class reflects the amount of IgE antibody. It does not predict how severe a reaction may be.'),
                   (3, 'ALL_NEGATIVE', N'A negative result does not rule out allergy. Consider further evaluation if symptoms suggest it.'),
                   (4, 'FOOD_POSITIVE', N'Do not start or stop foods based on this report alone. Please consult your doctor.'),
                   (5, 'SKIN_CONTROL_FAILED', N'Test not interpretable because the control reaction was outside limits. Please repeat.')) v(O, T, X)
     WHERE NOT EXISTS (SELECT 1 FROM dbo.AllergyComment x WHERE x.CompanyId = @CompanyId AND x.Trigger_Code = v.T AND x.Language_Name = N'English');
    SET @nC = @@ROWCOUNT;

    -- panels: a test (inactive, no price: a result cannot be entered before phase 2) and a draft panel each
    DECLARE @cat INT, @dep INT, @sub INT, @smp INT, @test INT, @pan INT, @pn NVARCHAR(150), @list NVARCHAR(400);
    SELECT TOP 1 @cat = Category_ID, @dep = Department_ID FROM dbo.LabTestCategoryMaster WHERE CompanyId = @CompanyId AND IsDeleted = 0 AND Category_Name = N'Clinical Immunology' ORDER BY Category_ID;
    SELECT TOP 1 @sub = SubCategory_ID FROM dbo.LabTestSubCategoryMaster WHERE Category_ID = @cat AND IsDeleted = 0 AND SubCategory_Name = N'Allergy & Immunoglobulins' ORDER BY SubCategory_ID;
    SELECT TOP 1 @smp = Sample_Type_ID FROM dbo.LabSampleTypeMaster WHERE CompanyId = @CompanyId AND IsDeleted = 0 AND Sample_Name = N'Serum' ORDER BY Sample_Type_ID;
    IF @cat IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.AllergyConfigVersion WHERE Root_ID = @rs AND IsDeleted = 0)
    BEGIN
        DECLARE p CURSOR LOCAL STATIC FOR SELECT n, l FROM (VALUES
            (N'Specific IgE Panel - Inhalant', N'd1,d2,d201,i6,g2,g10,w10,w14,w6,t20,t19,t18,m3,m6,m2,m1,e1,e5,e4,e215'),
            (N'Specific IgE Panel - Food',     N'f1,f2,f13,f4,f14,f9,f309,f235,f10,f89,f202,f20,f36,f3,f24,f23,f83,f262,f25,f92'),
            (N'Specific IgE Panel - Paediatric', N'f1,f2,f13,f4,f14,f3,f202,f24,d1,d2,i6,e1,e5,g2,m6')) v(n, l);
        OPEN p; FETCH NEXT FROM p INTO @pn, @list;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM dbo.AllergyPanel WHERE CompanyId = @CompanyId AND Panel_Name = @pn)
               AND NOT EXISTS (SELECT 1 FROM dbo.LabInvestigationMaster WHERE CompanyId = @CompanyId AND Test_Name = @pn)
            BEGIN
                EXEC dbo.usp_Company_NextCode 'LabInvestigationMaster', 'Test_ID', 'Test_Code', 'LAB-', 5, @code OUTPUT;
                INSERT dbo.LabInvestigationMaster (CompanyId, Test_Code, Test_Name, Reporting_Name, Department_ID, Category_ID, SubCategory_ID, Sample_Type_ID, Unit_ID, Reporting_Type, TAT_Hours, MRP, Status, CreatedBy)
                VALUES (@CompanyId, @code, @pn, @pn, @dep, @cat, @sub, @smp, @unit, N'Allergic', 72, 0, 0, @UserId);
                SET @test = SCOPE_IDENTITY();
                EXEC dbo.usp_Company_NextCode 'AllergyPanel', 'Panel_ID', 'Panel_Code', 'ALP', 4, @code OUTPUT;
                INSERT dbo.AllergyPanel (CompanyId, Panel_Code, Panel_Name, Test_ID, Rule_Set_Root_ID, CreatedBy) VALUES (@CompanyId, @code, @pn, @test, @rs, @UserId);
                SET @pan = SCOPE_IDENTITY();
                INSERT dbo.AllergyPanelItem (Panel_ID, Allergen_ID, Display_Order)
                SELECT @pan, a.Allergen_ID, s.ordinal FROM STRING_SPLIT(@list, N',', 1) s JOIN dbo.AllergyAllergen a ON a.CompanyId = @CompanyId AND a.Allergen_Code = s.value AND a.IsDeleted = 0 AND a.Status = 1 AND a.Antibody = N'IgE';
                SET @nP += 1;
            END
            FETCH NEXT FROM p INTO @pn, @list;
        END
        CLOSE p; DEALLOCATE p;
    END
    COMMIT;
    SELECT @nA AS Allergens, @nR AS Rule_Sets, @nC AS Comments, @nP AS Panels;
END
GO

-- ── Sample Type Master: tube additive and cap colour (live definitions + the two columns) ─────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabSampleTypeMaster_GetList
    @ContainerType   NVARCHAR(100) = NULL,
    @Status          BIT = NULL,
    @Search          NVARCHAR(100) = NULL,
    @CompanyId       INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SELECT 
        st.Sample_Type_ID,
        st.CompanyId,
        st.Sample_Name,
        st.Sample_Code,
        st.Container_Type,
        st.Tube_Additive,
        st.Cap_Colour,
        st.Volume_Value,
        st.Unit_ID,
        st.Volume_Unit,
        u.Unit_Name,
        u.Unit_Symbol,
        st.Volume_Required,
        st.Storage_Temperature,
        st.Rejection_Criteria,
        st.Display_Order,
        st.Status,
        st.CreatedBy,
        st.CreatedDate,
        st.ModifiedBy,
        st.ModifiedDate
    FROM dbo.LabSampleTypeMaster st
    LEFT JOIN dbo.LabUnitMaster u ON st.Unit_ID = u.Unit_ID
    WHERE st.IsDeleted = 0
      AND (@ContainerType IS NULL OR LTRIM(RTRIM(@ContainerType)) = '' OR st.Container_Type = @ContainerType)
      AND (@Status IS NULL OR st.Status = @Status)
      AND (@CompanyId IS NULL OR st.CompanyId = @CompanyId)
      AND (@Search IS NULL OR LTRIM(RTRIM(@Search)) = '' OR 
           st.Sample_Name LIKE '%' + LTRIM(RTRIM(@Search)) + '%' OR 
           st.Sample_Code LIKE '%' + LTRIM(RTRIM(@Search)) + '%' OR
           st.Container_Type LIKE '%' + LTRIM(RTRIM(@Search)) + '%' OR
           st.Volume_Unit LIKE '%' + LTRIM(RTRIM(@Search)) + '%')
    ORDER BY st.Display_Order ASC, st.Sample_Name ASC;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabSampleTypeMaster_GetById
    @Sample_Type_ID INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT 
        st.Sample_Type_ID,
        st.CompanyId,
        st.Sample_Name,
        st.Sample_Code,
        st.Container_Type,
        st.Tube_Additive,
        st.Cap_Colour,
        st.Volume_Value,
        st.Unit_ID,
        st.Volume_Unit,
        u.Unit_Name,
        u.Unit_Symbol,
        st.Volume_Required,
        st.Storage_Temperature,
        st.Rejection_Criteria,
        st.Display_Order,
        st.Status,
        st.CreatedBy,
        st.CreatedDate,
        st.ModifiedBy,
        st.ModifiedDate
    FROM dbo.LabSampleTypeMaster st
    LEFT JOIN dbo.LabUnitMaster u ON st.Unit_ID = u.Unit_ID
    WHERE st.Sample_Type_ID = @Sample_Type_ID AND st.IsDeleted = 0;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabSampleTypeMaster_Create
    @Sample_Name         NVARCHAR(150),
    @Container_Type      NVARCHAR(100),
    @Volume_Value        DECIMAL(10, 2),
    @Unit_ID             INT = NULL,
    @Volume_Unit         NVARCHAR(50) = NULL,
    @Storage_Temperature NVARCHAR(50) = NULL,
    @Rejection_Criteria  NVARCHAR(500) = NULL,
    @Display_Order       INT = 1,
    @CompanyId           INT = 1,
    @UserId              INT = NULL,
    @Tube_Additive       NVARCHAR(100) = NULL,
    @Cap_Colour          NVARCHAR(50) = NULL,
    @NewId               INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    IF @Sample_Name IS NULL OR LTRIM(RTRIM(@Sample_Name)) = ''
    BEGIN
        RAISERROR('Sample Name is required.', 16, 1);
        RETURN;
    END

    IF @Container_Type IS NULL OR LTRIM(RTRIM(@Container_Type)) = ''
    BEGIN
        RAISERROR('Container Type is required.', 16, 1);
        RETURN;
    END

    IF @Volume_Value IS NULL OR @Volume_Value <= 0
    BEGIN
        RAISERROR('Volume Value must be greater than zero.', 16, 1);
        RETURN;
    END

    IF @Unit_ID IS NOT NULL AND @Unit_ID > 0
    BEGIN
        SELECT @Volume_Unit = ISNULL(NULLIF(LTRIM(RTRIM(Unit_Symbol)), ''), Unit_Name)
        FROM dbo.LabUnitMaster
        WHERE Unit_ID = @Unit_ID;
    END

    IF @Volume_Unit IS NULL OR LTRIM(RTRIM(@Volume_Unit)) = ''
    BEGIN
        SET @Volume_Unit = 'mL';
    END

    SET @Sample_Name = LTRIM(RTRIM(@Sample_Name));
    SET @Container_Type = LTRIM(RTRIM(@Container_Type));
    SET @Volume_Unit = LTRIM(RTRIM(@Volume_Unit));
    SET @Storage_Temperature = LTRIM(RTRIM(@Storage_Temperature));
    SET @Rejection_Criteria = LTRIM(RTRIM(@Rejection_Criteria));

    DECLARE @Volume_Required NVARCHAR(50) = CAST(CAST(@Volume_Value AS FLOAT) AS NVARCHAR(20)) + ' ' + @Volume_Unit;

    IF EXISTS (
        SELECT 1 FROM dbo.LabSampleTypeMaster 
        WHERE CompanyId = @CompanyId AND LOWER(Sample_Name) = LOWER(@Sample_Name)
          AND LOWER(Container_Type) = LOWER(@Container_Type)
          AND Volume_Value = @Volume_Value
          AND LOWER(Volume_Unit) = LOWER(@Volume_Unit)
          AND IsDeleted = 0
    )
    BEGIN
        RAISERROR('A Sample Type with the same Name, Container Type, and Volume already exists.', 16, 1);
        RETURN;
    END

    DECLARE @NextNum INT;
    DECLARE @GeneratedCode NVARCHAR(50);

    SELECT @NextNum = ISNULL(MAX(Sample_Type_ID), 0) + 1 FROM dbo.LabSampleTypeMaster;
    SET @GeneratedCode = 'SMP' + RIGHT('0000' + CAST(@NextNum AS NVARCHAR(10)), 4);

    WHILE EXISTS (SELECT 1 FROM dbo.LabSampleTypeMaster WHERE Sample_Code = @GeneratedCode)
    BEGIN
        SET @NextNum = @NextNum + 1;
        SET @GeneratedCode = 'SMP' + RIGHT('0000' + CAST(@NextNum AS NVARCHAR(10)), 4);
    END

    INSERT INTO dbo.LabSampleTypeMaster
    (
        CompanyId,
        Sample_Name,
        Sample_Code,
        Container_Type,
        Tube_Additive,
        Cap_Colour,
        Volume_Value,
        Unit_ID,
        Volume_Unit,
        Volume_Required,
        Storage_Temperature,
        Rejection_Criteria,
        Display_Order,
        Status,
        CreatedBy,
        CreatedDate
    )
    VALUES
    (
        @CompanyId,
        @Sample_Name,
        @GeneratedCode,
        @Container_Type,
        NULLIF(LTRIM(RTRIM(@Tube_Additive)), N''),
        NULLIF(LTRIM(RTRIM(@Cap_Colour)), N''),
        @Volume_Value,
        @Unit_ID,
        @Volume_Unit,
        @Volume_Required,
        @Storage_Temperature,
        @Rejection_Criteria,
        ISNULL(@Display_Order, 1),
        1,
        @UserId,
        GETDATE()
    );

    SET @NewId = SCOPE_IDENTITY();
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabSampleTypeMaster_Update
    @Sample_Type_ID      INT,
    @Sample_Name         NVARCHAR(150),
    @Container_Type      NVARCHAR(100),
    @Volume_Value        DECIMAL(10, 2),
    @Unit_ID             INT = NULL,
    @Volume_Unit         NVARCHAR(50) = NULL,
    @Storage_Temperature NVARCHAR(50) = NULL,
    @Rejection_Criteria  NVARCHAR(500) = NULL,
    @Display_Order       INT = 1,
    @Status              BIT = 1,
    @UserId              INT = NULL,
    @Tube_Additive       NVARCHAR(100) = NULL,      -- NULL = not sent (kept), empty = cleared
    @Cap_Colour          NVARCHAR(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.LabSampleTypeMaster WHERE Sample_Type_ID = @Sample_Type_ID AND IsDeleted = 0)
    BEGIN
        RAISERROR('Lab Sample Type record not found.', 16, 1);
        RETURN;
    END

    IF @Sample_Name IS NULL OR LTRIM(RTRIM(@Sample_Name)) = ''
    BEGIN
        RAISERROR('Sample Name is required.', 16, 1);
        RETURN;
    END

    IF @Container_Type IS NULL OR LTRIM(RTRIM(@Container_Type)) = ''
    BEGIN
        RAISERROR('Container Type is required.', 16, 1);
        RETURN;
    END

    IF @Volume_Value IS NULL OR @Volume_Value <= 0
    BEGIN
        RAISERROR('Volume Value must be greater than zero.', 16, 1);
        RETURN;
    END

    IF @Unit_ID IS NOT NULL AND @Unit_ID > 0
    BEGIN
        SELECT @Volume_Unit = ISNULL(NULLIF(LTRIM(RTRIM(Unit_Symbol)), ''), Unit_Name)
        FROM dbo.LabUnitMaster
        WHERE Unit_ID = @Unit_ID;
    END

    IF @Volume_Unit IS NULL OR LTRIM(RTRIM(@Volume_Unit)) = ''
    BEGIN
        SET @Volume_Unit = 'mL';
    END

    SET @Sample_Name = LTRIM(RTRIM(@Sample_Name));
    SET @Container_Type = LTRIM(RTRIM(@Container_Type));
    SET @Volume_Unit = LTRIM(RTRIM(@Volume_Unit));
    SET @Storage_Temperature = LTRIM(RTRIM(@Storage_Temperature));
    SET @Rejection_Criteria = LTRIM(RTRIM(@Rejection_Criteria));

    DECLARE @Volume_Required NVARCHAR(50) = CAST(CAST(@Volume_Value AS FLOAT) AS NVARCHAR(20)) + ' ' + @Volume_Unit;

    IF EXISTS (
        SELECT 1 FROM dbo.LabSampleTypeMaster 
        WHERE CompanyId = (SELECT CompanyId FROM dbo.LabSampleTypeMaster WHERE Sample_Type_ID = @Sample_Type_ID) AND LOWER(Sample_Name) = LOWER(@Sample_Name)
          AND LOWER(Container_Type) = LOWER(@Container_Type)
          AND Volume_Value = @Volume_Value
          AND LOWER(Volume_Unit) = LOWER(@Volume_Unit)
          AND Sample_Type_ID <> @Sample_Type_ID
          AND IsDeleted = 0
    )
    BEGIN
        RAISERROR('A Sample Type with the same Name, Container Type, and Volume already exists.', 16, 1);
        RETURN;
    END

    UPDATE dbo.LabSampleTypeMaster
    SET Sample_Name         = @Sample_Name,
        Container_Type      = @Container_Type,
        Tube_Additive       = CASE WHEN @Tube_Additive IS NULL THEN Tube_Additive ELSE NULLIF(LTRIM(RTRIM(@Tube_Additive)), N'') END,
        Cap_Colour          = CASE WHEN @Cap_Colour IS NULL THEN Cap_Colour ELSE NULLIF(LTRIM(RTRIM(@Cap_Colour)), N'') END,
        Volume_Value        = @Volume_Value,
        Unit_ID             = @Unit_ID,
        Volume_Unit         = @Volume_Unit,
        Volume_Required     = @Volume_Required,
        Storage_Temperature = @Storage_Temperature,
        Rejection_Criteria  = @Rejection_Criteria,
        Display_Order       = ISNULL(@Display_Order, 1),
        Status              = @Status,
        ModifiedBy          = @UserId,
        ModifiedDate        = GETDATE()
    WHERE Sample_Type_ID = @Sample_Type_ID;
END
GO
-- the additive and colour that the container type itself names (blank ones only; a plain red tube is with or without clot
-- activator, so its additive stays blank for the lab to fill)
UPDATE s SET Tube_Additive = ISNULL(s.Tube_Additive, v.A), Cap_Colour = ISNULL(s.Cap_Colour, v.C)
  FROM dbo.LabSampleTypeMaster s
  JOIN (VALUES (N'Purple Top (EDTA)', N'EDTA', N'Purple'), (N'Yellow Top (SST)', N'Clot activator and separator gel', N'Yellow'), (N'Red Top Vial', NULL, N'Red'),
               (N'Blue Top (Sodium Citrate)', N'Sodium citrate', N'Blue'), (N'Grey Top (Sodium Fluoride)', N'Sodium fluoride', N'Grey'), (N'Green Top (Heparin)', N'Heparin', N'Green')) v(T, A, C)
    ON v.T = s.Container_Type
 WHERE s.Tube_Additive IS NULL AND s.Cap_Colour IS NULL;
GO

-- ── Company copy: allergy masters and the two sample type columns (live definition, changes marked 2710) ───────
CREATE OR ALTER PROCEDURE dbo.usp_Company_CopyLabMasters
    @SourceCompanyId INT,
    @TargetCompanyId INT,
    @Entities        NVARCHAR(400),      -- comma separated keys
    @Preview         BIT = 1,
    @UserId          INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @SourceCompanyId = @TargetCompanyId
    BEGIN RAISERROR('Choose a source company other than this company.', 16, 1); RETURN; END
    IF NOT EXISTS (SELECT 1 FROM dbo.CompanyMaster WHERE CompanyId = @SourceCompanyId)
       OR NOT EXISTS (SELECT 1 FROM dbo.CompanyMaster WHERE CompanyId = @TargetCompanyId)
    BEGIN RAISERROR('Company not found.', 16, 1); RETURN; END

    -- selected entities plus the parents they need
    DECLARE @sel TABLE (K VARCHAR(20) PRIMARY KEY);
    INSERT @sel SELECT DISTINCT UPPER(LTRIM(RTRIM(value))) FROM STRING_SPLIT(ISNULL(@Entities, ''), ',') WHERE LTRIM(RTRIM(value)) <> '';
    -- 2710: an allergy panel brings its test, allergens and rule set
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'ALLERGYPANEL')
        INSERT @sel SELECT x FROM (VALUES ('INVESTIGATION'), ('ALLERGEN'), ('ALLERGYRULE')) v(x) WHERE x NOT IN (SELECT K FROM @sel);
    IF EXISTS (SELECT 1 FROM @sel WHERE K IN ('PROFILE', 'REFRANGE', 'DESCRIPTIVE')) AND NOT EXISTS (SELECT 1 FROM @sel WHERE K = 'INVESTIGATION') INSERT @sel VALUES ('INVESTIGATION');
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'REFRANGE') AND NOT EXISTS (SELECT 1 FROM @sel WHERE K = 'METHOD') INSERT @sel VALUES ('METHOD');
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'INVESTIGATION')
    BEGIN
        INSERT @sel SELECT x FROM (VALUES ('CATEGORY'), ('SUBCATEGORY'), ('SAMPLETYPE'), ('METHOD')) v(x) WHERE x NOT IN (SELECT K FROM @sel);
    END
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'SUBCATEGORY') AND NOT EXISTS (SELECT 1 FROM @sel WHERE K = 'CATEGORY') INSERT @sel VALUES ('CATEGORY');
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'PANEL')
        INSERT @sel SELECT x FROM (VALUES ('ANTIBIOTIC'), ('SAMPLETYPE')) v(x) WHERE x NOT IN (SELECT K FROM @sel);
    IF NOT EXISTS (SELECT 1 FROM @sel) BEGIN RAISERROR('Choose at least one master to copy.', 16, 1); RETURN; END

    DECLARE @S INT = @SourceCompanyId, @T INT = @TargetCompanyId, @now DATETIME = GETDATE();
    -- a table variable: its rows survive the rollback of a preview
    DECLARE @res TABLE (Seq INT, EntityKey VARCHAR(20), Entity NVARCHAR(60), InSource INT DEFAULT 0, Existing INT DEFAULT 0, Copied INT DEFAULT 0, Skipped INT DEFAULT 0, Auto BIT DEFAULT 0);
    CREATE TABLE #map (Ent VARCHAR(20), Src INT, Tgt INT, IsNew BIT, PRIMARY KEY (Ent, Src));
    DECLARE @id INT, @new INT, @code NVARCHAR(50);

    BEGIN TRY
    BEGIN TRANSACTION;

    -- ── 1. Test Category (department + name) ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'CATEGORY')
    BEGIN
        INSERT #map SELECT 'CAT', s.Category_ID, t.Category_ID, 0
          FROM dbo.LabTestCategoryMaster s
         CROSS APPLY (SELECT TOP 1 Category_ID FROM dbo.LabTestCategoryMaster x WHERE x.CompanyId = @T AND x.IsDeleted = 0
                        AND x.Department_ID = s.Department_ID AND LOWER(x.Category_Name) = LOWER(s.Category_Name) ORDER BY x.Category_ID) t
         WHERE s.CompanyId = @S AND s.IsDeleted = 0;
        DECLARE c CURSOR LOCAL STATIC FOR
            SELECT Category_ID FROM dbo.LabTestCategoryMaster WHERE CompanyId = @S AND IsDeleted = 0
               AND Category_ID NOT IN (SELECT Src FROM #map WHERE Ent = 'CAT') ORDER BY Category_ID;
        OPEN c; FETCH NEXT FROM c INTO @id;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Company_NextCode 'LabTestCategoryMaster', 'Category_ID', 'Category_Code', 'LCAT', 4, @code OUTPUT;
            INSERT dbo.LabTestCategoryMaster (CompanyId, Department_ID, Category_Name, Category_Code, Display_Order, Status, CreatedBy, CreatedDate, IsDeleted, Is_Barcode_Required, Is_Sample_Collection_Required)
            SELECT @T, Department_ID, Category_Name, @code, Display_Order, Status, @UserId, @now, 0, Is_Barcode_Required, Is_Sample_Collection_Required
              FROM dbo.LabTestCategoryMaster WHERE Category_ID = @id;
            INSERT #map VALUES ('CAT', @id, SCOPE_IDENTITY(), 1);
            FETCH NEXT FROM c INTO @id;
        END
        CLOSE c; DEALLOCATE c;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied)
        SELECT 1, 'CATEGORY', N'Test Categories', COUNT(*), SUM(CASE WHEN IsNew = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN IsNew = 1 THEN 1 ELSE 0 END) FROM #map WHERE Ent = 'CAT';
    END

    -- ── 2. Test Sub-Category (category + name) ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'SUBCATEGORY')
    BEGIN
        INSERT #map SELECT 'SUB', s.SubCategory_ID, t.SubCategory_ID, 0
          FROM dbo.LabTestSubCategoryMaster s
          JOIN #map mc ON mc.Ent = 'CAT' AND mc.Src = s.Category_ID
         CROSS APPLY (SELECT TOP 1 SubCategory_ID FROM dbo.LabTestSubCategoryMaster x WHERE x.CompanyId = @T AND x.IsDeleted = 0
                        AND x.Category_ID = mc.Tgt AND LOWER(x.SubCategory_Name) = LOWER(s.SubCategory_Name) ORDER BY x.SubCategory_ID) t
         WHERE s.CompanyId = @S AND s.IsDeleted = 0;
        DECLARE c CURSOR LOCAL STATIC FOR
            SELECT s.SubCategory_ID FROM dbo.LabTestSubCategoryMaster s JOIN #map mc ON mc.Ent = 'CAT' AND mc.Src = s.Category_ID
             WHERE s.CompanyId = @S AND s.IsDeleted = 0 AND s.SubCategory_ID NOT IN (SELECT Src FROM #map WHERE Ent = 'SUB') ORDER BY s.SubCategory_ID;
        OPEN c; FETCH NEXT FROM c INTO @id;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Company_NextCode 'LabTestSubCategoryMaster', 'SubCategory_ID', 'SubCategory_Code', 'LSUBCAT', 4, @code OUTPUT;
            INSERT dbo.LabTestSubCategoryMaster (CompanyId, Category_ID, SubCategory_Name, SubCategory_Code, Display_Order, Status, CreatedBy, CreatedDate, IsDeleted)
            SELECT @T, mc.Tgt, s.SubCategory_Name, @code, s.Display_Order, s.Status, @UserId, @now, 0
              FROM dbo.LabTestSubCategoryMaster s JOIN #map mc ON mc.Ent = 'CAT' AND mc.Src = s.Category_ID WHERE s.SubCategory_ID = @id;
            INSERT #map VALUES ('SUB', @id, SCOPE_IDENTITY(), 1);
            FETCH NEXT FROM c INTO @id;
        END
        CLOSE c; DEALLOCATE c;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied, Skipped)
        SELECT 2, 'SUBCATEGORY', N'Test Sub-Categories',
               (SELECT COUNT(*) FROM dbo.LabTestSubCategoryMaster WHERE CompanyId = @S AND IsDeleted = 0),
               SUM(CASE WHEN IsNew = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN IsNew = 1 THEN 1 ELSE 0 END),
               (SELECT COUNT(*) FROM dbo.LabTestSubCategoryMaster WHERE CompanyId = @S AND IsDeleted = 0) - COUNT(*)
          FROM #map WHERE Ent = 'SUB';
    END

    -- ── 3. Sample Type (name + container + volume) ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'SAMPLETYPE')
    BEGIN
        INSERT #map SELECT 'SMP', s.Sample_Type_ID, t.Sample_Type_ID, 0
          FROM dbo.LabSampleTypeMaster s
         CROSS APPLY (SELECT TOP 1 Sample_Type_ID FROM dbo.LabSampleTypeMaster x WHERE x.CompanyId = @T AND x.IsDeleted = 0
                        AND LOWER(x.Sample_Name) = LOWER(s.Sample_Name) AND ISNULL(x.Container_Type, '') = ISNULL(s.Container_Type, '')
                        AND x.Volume_Value = s.Volume_Value AND ISNULL(x.Volume_Unit, '') = ISNULL(s.Volume_Unit, '') ORDER BY x.Sample_Type_ID) t
         WHERE s.CompanyId = @S AND s.IsDeleted = 0;
        DECLARE c CURSOR LOCAL STATIC FOR
            SELECT Sample_Type_ID FROM dbo.LabSampleTypeMaster WHERE CompanyId = @S AND IsDeleted = 0
               AND Sample_Type_ID NOT IN (SELECT Src FROM #map WHERE Ent = 'SMP') ORDER BY Sample_Type_ID;
        OPEN c; FETCH NEXT FROM c INTO @id;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Company_NextCode 'LabSampleTypeMaster', 'Sample_Type_ID', 'Sample_Code', 'SMP', 4, @code OUTPUT;
            INSERT dbo.LabSampleTypeMaster (CompanyId, Sample_Name, Sample_Code, Container_Type, Volume_Value, Volume_Unit, Volume_Required, Storage_Temperature, Rejection_Criteria, Display_Order, Status, CreatedBy, CreatedDate, Unit_ID, IsDeleted, Tube_Additive, Cap_Colour)
            SELECT @T, Sample_Name, @code, Container_Type, Volume_Value, Volume_Unit, Volume_Required, Storage_Temperature, Rejection_Criteria, Display_Order, Status, @UserId, @now, Unit_ID, 0, Tube_Additive, Cap_Colour
              FROM dbo.LabSampleTypeMaster WHERE Sample_Type_ID = @id;
            INSERT #map VALUES ('SMP', @id, SCOPE_IDENTITY(), 1);
            FETCH NEXT FROM c INTO @id;
        END
        CLOSE c; DEALLOCATE c;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied)
        SELECT 3, 'SAMPLETYPE', N'Sample Types', COUNT(*), SUM(CASE WHEN IsNew = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN IsNew = 1 THEN 1 ELSE 0 END) FROM #map WHERE Ent = 'SMP';
    END

    -- ── 4. Test Method (department + name) ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'METHOD')
    BEGIN
        INSERT #map SELECT 'MTH', s.Method_ID, t.Method_ID, 0
          FROM dbo.LabTestMethodMaster s
         CROSS APPLY (SELECT TOP 1 Method_ID FROM dbo.LabTestMethodMaster x WHERE x.CompanyId = @T AND x.IsDeleted = 0
                        AND x.Department_ID = s.Department_ID AND LOWER(x.Method_Name) = LOWER(s.Method_Name) ORDER BY x.Method_ID) t
         WHERE s.CompanyId = @S AND s.IsDeleted = 0;
        DECLARE c CURSOR LOCAL STATIC FOR
            SELECT Method_ID FROM dbo.LabTestMethodMaster WHERE CompanyId = @S AND IsDeleted = 0
               AND Method_ID NOT IN (SELECT Src FROM #map WHERE Ent = 'MTH') ORDER BY Method_ID;
        OPEN c; FETCH NEXT FROM c INTO @id;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Company_NextCode 'LabTestMethodMaster', 'Method_ID', 'Method_Code', 'MTH', 4, @code OUTPUT;
            INSERT dbo.LabTestMethodMaster (CompanyId, Department_ID, Method_Name, Method_Code, Display_Order, Status, CreatedBy, CreatedDate, IsDeleted)
            SELECT @T, Department_ID, Method_Name, @code, Display_Order, Status, @UserId, @now, 0 FROM dbo.LabTestMethodMaster WHERE Method_ID = @id;
            INSERT #map VALUES ('MTH', @id, SCOPE_IDENTITY(), 1);
            FETCH NEXT FROM c INTO @id;
        END
        CLOSE c; DEALLOCATE c;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied)
        SELECT 4, 'METHOD', N'Test Methods', COUNT(*), SUM(CASE WHEN IsNew = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN IsNew = 1 THEN 1 ELSE 0 END) FROM #map WHERE Ent = 'MTH';
    END

    -- ── 5. Investigation (department + name), with its parameter options and formula ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'INVESTIGATION')
    BEGIN
        INSERT #map SELECT 'INV', s.Test_ID, t.Test_ID, 0
          FROM dbo.LabInvestigationMaster s
         CROSS APPLY (SELECT TOP 1 Test_ID FROM dbo.LabInvestigationMaster x WHERE x.CompanyId = @T AND x.IsDeleted = 0
                        AND x.Department_ID = s.Department_ID AND LOWER(x.Test_Name) = LOWER(s.Test_Name) ORDER BY x.Test_ID) t
         WHERE s.CompanyId = @S AND s.IsDeleted = 0;
        DECLARE c CURSOR LOCAL STATIC FOR
            SELECT s.Test_ID FROM dbo.LabInvestigationMaster s JOIN #map mc ON mc.Ent = 'CAT' AND mc.Src = s.Category_ID
             WHERE s.CompanyId = @S AND s.IsDeleted = 0 AND s.Test_ID NOT IN (SELECT Src FROM #map WHERE Ent = 'INV') ORDER BY s.Test_ID;
        OPEN c; FETCH NEXT FROM c INTO @id;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Company_NextCode 'LabInvestigationMaster', 'Test_ID', 'Test_Code', 'LAB-', 5, @code OUTPUT;
            INSERT dbo.LabInvestigationMaster (CompanyId, Test_Code, Test_Name, Department_ID, Category_ID, SubCategory_ID, Sample_Type_ID, Method_ID, Unit_ID,
                   Reporting_Type, TAT_Hours, NABL_Accredited, NABL_Scope_No, Is_Outsourced, MRP, Status, CreatedBy, CreatedDate, IsDeleted, Is_Profile_Test,
                   Applicable_Gender, Is_Billable, Age_Operator, Applicable_Age, Is_Fasting_Required, Sample_Quantity, Sample_Quantity_Unit_ID,
                   Reported_Duration_Value, Reported_Duration_Unit, Is_Consent_Required, OVD_Document, Prescription_Required, Reporting_Name, Has_External_Document, Is_LMP_Date_Required)
            SELECT @T, @code, s.Test_Name, s.Department_ID, mc.Tgt, ms.Tgt, mp.Tgt, mm.Tgt, s.Unit_ID,
                   s.Reporting_Type, s.TAT_Hours, s.NABL_Accredited, s.NABL_Scope_No, s.Is_Outsourced, s.MRP, s.Status, @UserId, @now, 0, s.Is_Profile_Test,
                   s.Applicable_Gender, s.Is_Billable, s.Age_Operator, s.Applicable_Age, s.Is_Fasting_Required, s.Sample_Quantity, s.Sample_Quantity_Unit_ID,
                   s.Reported_Duration_Value, s.Reported_Duration_Unit, s.Is_Consent_Required, s.OVD_Document, s.Prescription_Required, s.Reporting_Name, s.Has_External_Document, s.Is_LMP_Date_Required
              FROM dbo.LabInvestigationMaster s
              JOIN #map mc ON mc.Ent = 'CAT' AND mc.Src = s.Category_ID
              LEFT JOIN #map ms ON ms.Ent = 'SUB' AND ms.Src = s.SubCategory_ID
              LEFT JOIN #map mp ON mp.Ent = 'SMP' AND mp.Src = s.Sample_Type_ID
              LEFT JOIN #map mm ON mm.Ent = 'MTH' AND mm.Src = s.Method_ID
             WHERE s.Test_ID = @id;
            INSERT #map VALUES ('INV', @id, SCOPE_IDENTITY(), 1);
            FETCH NEXT FROM c INTO @id;
        END
        CLOSE c; DEALLOCATE c;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied, Skipped)
        SELECT 5, 'INVESTIGATION', N'Investigations',
               (SELECT COUNT(*) FROM dbo.LabInvestigationMaster WHERE CompanyId = @S AND IsDeleted = 0),
               SUM(CASE WHEN IsNew = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN IsNew = 1 THEN 1 ELSE 0 END),
               (SELECT COUNT(*) FROM dbo.LabInvestigationMaster WHERE CompanyId = @S AND IsDeleted = 0) - COUNT(*)
          FROM #map WHERE Ent = 'INV';

        -- parameter options: for a target test that has none
        DECLARE @optCopied INT = 0;
        DECLARE @hadOpt TABLE (Test_ID INT PRIMARY KEY);
        INSERT @hadOpt SELECT DISTINCT Test_ID FROM dbo.LabParameterOptionMaster WHERE CompanyId = @T AND IsDeleted = 0;
        DECLARE c CURSOR LOCAL STATIC FOR
            SELECT o.Option_ID FROM dbo.LabParameterOptionMaster o JOIN #map mi ON mi.Ent = 'INV' AND mi.Src = o.Test_ID
             WHERE o.CompanyId = @S AND o.IsDeleted = 0
               AND mi.Tgt NOT IN (SELECT Test_ID FROM @hadOpt)
             ORDER BY o.Option_ID;
        OPEN c; FETCH NEXT FROM c INTO @id;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Company_NextCode 'LabParameterOptionMaster', 'Option_ID', 'Option_Code', 'OPT', 4, @code OUTPUT;
            INSERT dbo.LabParameterOptionMaster (CompanyId, Option_Code, Test_ID, Option_Text, Display_Order, Is_Abnormal, Is_Default, Status, IsDeleted, CreatedBy, CreatedDate)
            SELECT @T, @code, mi.Tgt, o.Option_Text, o.Display_Order, o.Is_Abnormal, o.Is_Default, o.Status, 0, @UserId, @now
              FROM dbo.LabParameterOptionMaster o JOIN #map mi ON mi.Ent = 'INV' AND mi.Src = o.Test_ID WHERE o.Option_ID = @id;
            SET @optCopied += 1;
            FETCH NEXT FROM c INTO @id;
        END
        CLOSE c; DEALLOCATE c;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied, Auto)
        SELECT 6, 'OPTIONS', N'Parameter Options (with investigations)',
               (SELECT COUNT(*) FROM dbo.LabParameterOptionMaster WHERE CompanyId = @S AND IsDeleted = 0),
               (SELECT COUNT(*) FROM dbo.LabParameterOptionMaster WHERE CompanyId = @S AND IsDeleted = 0) - @optCopied, @optCopied, 1;

        -- formula: for a target test that has none, re-pointed to the target's test codes
        DECLARE @fs TABLE (Test_ID INT, Tgt INT, Expr NVARCHAR(MAX), Rnd INT, Cond NVARCHAR(MAX), Active BIT);
        INSERT @fs SELECT f.Test_ID, mi.Tgt, f.Formula_Expression, f.Rounding_Precision, f.Validity_Condition, f.IsActive
          FROM dbo.LabFormulaParameterMaster f JOIN #map mi ON mi.Ent = 'INV' AND mi.Src = f.Test_ID
         WHERE f.CompanyId = @S AND NOT EXISTS (SELECT 1 FROM dbo.LabFormulaParameterMaster x WHERE x.Test_ID = mi.Tgt AND x.CompanyId = @T);
        UPDATE f SET Expr = REPLACE(f.Expr, '[' + src.Test_Code + ']', '[' + tgt.Test_Code + ']')
          FROM @fs f
          CROSS JOIN #map mi
          JOIN dbo.LabInvestigationMaster src ON src.Test_ID = mi.Src
          JOIN dbo.LabInvestigationMaster tgt ON tgt.Test_ID = mi.Tgt
         WHERE mi.Ent = 'INV' AND CHARINDEX('[' + src.Test_Code + ']', f.Expr) > 0;
        -- (a formula may use several tests: repeat until no source code is left)
        DECLARE @pass INT = 0;
        WHILE @pass < 10 AND EXISTS (SELECT 1 FROM @fs f CROSS JOIN #map mi JOIN dbo.LabInvestigationMaster src ON src.Test_ID = mi.Src
                                      JOIN dbo.LabInvestigationMaster tgt ON tgt.Test_ID = mi.Tgt
                                     WHERE mi.Ent = 'INV' AND src.Test_Code <> tgt.Test_Code AND CHARINDEX('[' + src.Test_Code + ']', f.Expr) > 0)
        BEGIN
            UPDATE f SET Expr = REPLACE(f.Expr, '[' + src.Test_Code + ']', '[' + tgt.Test_Code + ']')
              FROM @fs f CROSS JOIN #map mi JOIN dbo.LabInvestigationMaster src ON src.Test_ID = mi.Src JOIN dbo.LabInvestigationMaster tgt ON tgt.Test_ID = mi.Tgt
             WHERE mi.Ent = 'INV' AND src.Test_Code <> tgt.Test_Code AND CHARINDEX('[' + src.Test_Code + ']', f.Expr) > 0;
            SET @pass += 1;
        END
        INSERT dbo.LabFormulaParameterMaster (Test_ID, Formula_Expression, Rounding_Precision, Validity_Condition, IsActive, CompanyId, CreatedBy, CreatedDate)
        SELECT Tgt, Expr, Rnd, Cond, Active, @T, @UserId, @now FROM @fs;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied, Auto)
        SELECT 7, 'FORMULA', N'Formulas (with investigations)',
               (SELECT COUNT(*) FROM dbo.LabFormulaParameterMaster WHERE CompanyId = @S),
               (SELECT COUNT(*) FROM dbo.LabFormulaParameterMaster WHERE CompanyId = @S) - (SELECT COUNT(*) FROM @fs), (SELECT COUNT(*) FROM @fs), 1;
    END

    -- ── 8. Investigation Profile (name; profiles only - not packages), with its tests ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'PROFILE')
    BEGIN
        INSERT #map SELECT 'PRF', s.Profile_ID, t.Profile_ID, 0
          FROM dbo.LabInvestigationProfileHeader s
         CROSS APPLY (SELECT TOP 1 Profile_ID FROM dbo.LabInvestigationProfileHeader x WHERE x.CompanyId = @T AND x.IsDeleted = 0
                        AND LOWER(x.Profile_Name) = LOWER(s.Profile_Name) ORDER BY x.Profile_ID) t
         WHERE s.CompanyId = @S AND s.IsDeleted = 0 AND s.Profile_Type = 1;
        DECLARE c CURSOR LOCAL STATIC FOR
            SELECT Profile_ID FROM dbo.LabInvestigationProfileHeader WHERE CompanyId = @S AND IsDeleted = 0 AND Profile_Type = 1
               AND Profile_ID NOT IN (SELECT Src FROM #map WHERE Ent = 'PRF') ORDER BY Profile_ID;
        OPEN c; FETCH NEXT FROM c INTO @id;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Company_NextCode 'LabInvestigationProfileHeader', 'Profile_ID', 'Profile_Code', 'PRF', 4, @code OUTPUT;
            INSERT dbo.LabInvestigationProfileHeader (CompanyId, Profile_Code, Profile_Name, MRP, Discount_Pct, Age_Operator, Applicable_Age, Applicable_Gender,
                   Profile_TAT_Hours, Profile_NABL_Accredited, Report_Print_Sequence, Status, IsDeleted, CreatedBy, CreatedDate, Test_ID,
                   Effective_Start_Date, Effective_End_Date, Profile_Type)
            SELECT @T, @code, s.Profile_Name, s.MRP, s.Discount_Pct, s.Age_Operator, s.Applicable_Age, s.Applicable_Gender,
                   s.Profile_TAT_Hours, s.Profile_NABL_Accredited, s.Report_Print_Sequence, s.Status, 0, @UserId, @now, mt.Tgt,
                   s.Effective_Start_Date, s.Effective_End_Date, s.Profile_Type
              FROM dbo.LabInvestigationProfileHeader s LEFT JOIN #map mt ON mt.Ent = 'INV' AND mt.Src = s.Test_ID WHERE s.Profile_ID = @id;
            SET @new = SCOPE_IDENTITY();
            INSERT #map VALUES ('PRF', @id, @new, 1);
            INSERT dbo.LabInvestigationProfileDetail (Profile_ID, Test_ID, Sequence, IsDeleted, CreatedBy, CreatedDate)
            SELECT @new, mt.Tgt, d.Sequence, 0, @UserId, @now
              FROM dbo.LabInvestigationProfileDetail d JOIN #map mt ON mt.Ent = 'INV' AND mt.Src = d.Test_ID
             WHERE d.Profile_ID = @id AND d.IsDeleted = 0;
            FETCH NEXT FROM c INTO @id;
        END
        CLOSE c; DEALLOCATE c;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied)
        SELECT 8, 'PROFILE', N'Investigation Profiles', COUNT(*), SUM(CASE WHEN IsNew = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN IsNew = 1 THEN 1 ELSE 0 END) FROM #map WHERE Ent = 'PRF';
    END

    -- ── 9. Reference Range: for a target test that has none ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'REFRANGE')
    BEGIN
        DECLARE @rrSrc INT = (SELECT COUNT(*) FROM dbo.LabReferenceRangeMaster WHERE CompanyId = @S AND IsDeleted = 0);
        INSERT dbo.LabReferenceRangeMaster (CompanyId, Test_ID, Method_ID, Unit_ID, Age_From, Age_To, Age_Unit, Gender, Pregnancy_Trimester, Low_Value, High_Value,
               Range_Source, Effective_From, Effective_To, Status, IsDeleted, CreatedBy, CreatedDate, Special_Remarks, Is_Common_For_All,
               Notification_Required, Acknowledgement_Required, Tier, Low_Threshold, High_Threshold)
        SELECT @T, mi.Tgt, mm.Tgt, r.Unit_ID, r.Age_From, r.Age_To, r.Age_Unit, r.Gender, r.Pregnancy_Trimester, r.Low_Value, r.High_Value,
               r.Range_Source, r.Effective_From, r.Effective_To, r.Status, 0, @UserId, @now, r.Special_Remarks, r.Is_Common_For_All,
               r.Notification_Required, r.Acknowledgement_Required, r.Tier, r.Low_Threshold, r.High_Threshold
          FROM dbo.LabReferenceRangeMaster r
          JOIN #map mi ON mi.Ent = 'INV' AND mi.Src = r.Test_ID
          LEFT JOIN #map mm ON mm.Ent = 'MTH' AND mm.Src = r.Method_ID
         WHERE r.CompanyId = @S AND r.IsDeleted = 0
           AND NOT EXISTS (SELECT 1 FROM dbo.LabReferenceRangeMaster x WHERE x.Test_ID = mi.Tgt AND x.CompanyId = @T AND x.IsDeleted = 0);
        DECLARE @rrCopied INT = @@ROWCOUNT;
        -- ranges of a test that is not copied (e.g. a deleted test) are skipped
        DECLARE @rrSkip INT = (SELECT COUNT(*) FROM dbo.LabReferenceRangeMaster r WHERE r.CompanyId = @S AND r.IsDeleted = 0
                                  AND NOT EXISTS (SELECT 1 FROM #map mi WHERE mi.Ent = 'INV' AND mi.Src = r.Test_ID));
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied, Skipped) VALUES (9, 'REFRANGE', N'Reference Ranges', @rrSrc, @rrSrc - @rrCopied - @rrSkip, @rrCopied, @rrSkip);
    END

    -- ── 10. Descriptive Test Template: for a target test that has none ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'DESCRIPTIVE')
    BEGIN
        DECLARE @dtSrc INT = (SELECT COUNT(*) FROM dbo.LabDescriptiveTestTemplate WHERE CompanyId = @S);
        INSERT dbo.LabDescriptiveTestTemplate (Test_ID, Template_Name /* 2704 */, Section_Name, Section_Sequence, Is_Mandatory, Default_Content_Html, Placeholder_Tags, IsActive, CompanyId,
               CreatedBy, CreatedDate, Modality, Body_Part, Laterality, Contrast_Required, Contrast_Agent, Views_Projections, Preparation_Instructions)
        SELECT mi.Tgt, d.Template_Name, d.Section_Name, d.Section_Sequence, d.Is_Mandatory, d.Default_Content_Html, d.Placeholder_Tags, d.IsActive, @T,
               @UserId, @now, d.Modality, d.Body_Part, d.Laterality, d.Contrast_Required, d.Contrast_Agent, d.Views_Projections, d.Preparation_Instructions
          FROM dbo.LabDescriptiveTestTemplate d
          JOIN #map mi ON mi.Ent = 'INV' AND mi.Src = d.Test_ID
         WHERE d.CompanyId = @S
           AND NOT EXISTS (SELECT 1 FROM dbo.LabDescriptiveTestTemplate x WHERE x.Test_ID = mi.Tgt AND x.CompanyId = @T);
        DECLARE @dtCopied INT = @@ROWCOUNT;
        DECLARE @dtSkip INT = (SELECT COUNT(*) FROM dbo.LabDescriptiveTestTemplate d WHERE d.CompanyId = @S
                                  AND NOT EXISTS (SELECT 1 FROM #map mi WHERE mi.Ent = 'INV' AND mi.Src = d.Test_ID));
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied, Skipped) VALUES (10, 'DESCRIPTIVE', N'Descriptive Test Templates', @dtSrc, @dtSrc - @dtCopied - @dtSkip, @dtCopied, @dtSkip);
    END

    -- ── 11. Organism (name) ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'ORGANISM')
    BEGIN
        INSERT #map SELECT 'ORG', s.Organism_ID, t.Organism_ID, 0
          FROM dbo.LabOrganismMaster s
         CROSS APPLY (SELECT TOP 1 Organism_ID FROM dbo.LabOrganismMaster x WHERE x.CompanyId = @T AND x.IsDeleted = 0 AND LOWER(x.Organism_Name) = LOWER(s.Organism_Name) ORDER BY x.Organism_ID) t
         WHERE s.CompanyId = @S AND s.IsDeleted = 0;
        DECLARE c CURSOR LOCAL STATIC FOR
            SELECT Organism_ID FROM dbo.LabOrganismMaster WHERE CompanyId = @S AND IsDeleted = 0 AND Organism_ID NOT IN (SELECT Src FROM #map WHERE Ent = 'ORG') ORDER BY Organism_ID;
        OPEN c; FETCH NEXT FROM c INTO @id;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Company_NextCode 'LabOrganismMaster', 'Organism_ID', 'Organism_Code', 'ORG', 4, @code OUTPUT;
            INSERT dbo.LabOrganismMaster (CompanyId, Organism_Code, Organism_Name, Gram_Type, Organism_Type, Organism_Category, Description, Status, IsDeleted, CreatedBy, CreatedDate, WHONET_Code)
            SELECT @T, @code, Organism_Name, Gram_Type, Organism_Type, Organism_Category, Description, Status, 0, @UserId, @now, WHONET_Code FROM dbo.LabOrganismMaster WHERE Organism_ID = @id;
            INSERT #map VALUES ('ORG', @id, SCOPE_IDENTITY(), 1);
            FETCH NEXT FROM c INTO @id;
        END
        CLOSE c; DEALLOCATE c;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied)
        SELECT 11, 'ORGANISM', N'Organisms', COUNT(*), SUM(CASE WHEN IsNew = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN IsNew = 1 THEN 1 ELSE 0 END) FROM #map WHERE Ent = 'ORG';
    END

    -- ── 12. Antibiotic (name) ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'ANTIBIOTIC')
    BEGIN
        INSERT #map SELECT 'ABX', s.Antibiotic_ID, t.Antibiotic_ID, 0
          FROM dbo.LabAntibioticMaster s
         CROSS APPLY (SELECT TOP 1 Antibiotic_ID FROM dbo.LabAntibioticMaster x WHERE x.CompanyId = @T AND x.IsDeleted = 0 AND LOWER(x.Antibiotic_Name) = LOWER(s.Antibiotic_Name) ORDER BY x.Antibiotic_ID) t
         WHERE s.CompanyId = @S AND s.IsDeleted = 0;
        DECLARE c CURSOR LOCAL STATIC FOR
            SELECT Antibiotic_ID FROM dbo.LabAntibioticMaster WHERE CompanyId = @S AND IsDeleted = 0 AND Antibiotic_ID NOT IN (SELECT Src FROM #map WHERE Ent = 'ABX') ORDER BY Antibiotic_ID;
        OPEN c; FETCH NEXT FROM c INTO @id;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Company_NextCode 'LabAntibioticMaster', 'Antibiotic_ID', 'Antibiotic_Code', 'ABX', 4, @code OUTPUT;
            INSERT dbo.LabAntibioticMaster (CompanyId, Antibiotic_Code, Antibiotic_Name, Abbreviation, Antibiotic_Class, Route, Description, Status, IsDeleted, CreatedBy, CreatedDate, WHONET_Code)
            SELECT @T, @code, Antibiotic_Name, Abbreviation, Antibiotic_Class, Route, Description, Status, 0, @UserId, @now, WHONET_Code FROM dbo.LabAntibioticMaster WHERE Antibiotic_ID = @id;
            INSERT #map VALUES ('ABX', @id, SCOPE_IDENTITY(), 1);
            FETCH NEXT FROM c INTO @id;
        END
        CLOSE c; DEALLOCATE c;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied)
        SELECT 12, 'ANTIBIOTIC', N'Antibiotics', COUNT(*), SUM(CASE WHEN IsNew = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN IsNew = 1 THEN 1 ELSE 0 END) FROM #map WHERE Ent = 'ABX';
    END

    -- ── 13. Antibiotic Panel (name), with its antibiotics ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'PANEL')
    BEGIN
        INSERT #map SELECT 'ABP', s.Panel_ID, t.Panel_ID, 0
          FROM dbo.LabAntibioticPanelMaster s
         CROSS APPLY (SELECT TOP 1 Panel_ID FROM dbo.LabAntibioticPanelMaster x WHERE x.CompanyId = @T AND x.IsDeleted = 0 AND LOWER(x.Panel_Name) = LOWER(s.Panel_Name) ORDER BY x.Panel_ID) t
         WHERE s.CompanyId = @S AND s.IsDeleted = 0;
        DECLARE c CURSOR LOCAL STATIC FOR
            SELECT Panel_ID FROM dbo.LabAntibioticPanelMaster WHERE CompanyId = @S AND IsDeleted = 0 AND Panel_ID NOT IN (SELECT Src FROM #map WHERE Ent = 'ABP') ORDER BY Panel_ID;
        OPEN c; FETCH NEXT FROM c INTO @id;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Company_NextCode 'LabAntibioticPanelMaster', 'Panel_ID', 'Panel_Code', 'ABP', 4, @code OUTPUT;
            INSERT dbo.LabAntibioticPanelMaster (CompanyId, Panel_Code, Panel_Name, Gram_Type, Organism_Category, Description, Status, IsDeleted, CreatedBy, CreatedDate, Sample_Type_ID)
            SELECT @T, @code, s.Panel_Name, s.Gram_Type, s.Organism_Category, s.Description, s.Status, 0, @UserId, @now, mp.Tgt
              FROM dbo.LabAntibioticPanelMaster s LEFT JOIN #map mp ON mp.Ent = 'SMP' AND mp.Src = s.Sample_Type_ID WHERE s.Panel_ID = @id;
            SET @new = SCOPE_IDENTITY();
            INSERT #map VALUES ('ABP', @id, @new, 1);
            INSERT dbo.LabAntibioticPanelDetail (Panel_ID, Antibiotic_ID, Display_Order, Tier)
            SELECT @new, ma.Tgt, d.Display_Order, d.Tier
              FROM dbo.LabAntibioticPanelDetail d JOIN #map ma ON ma.Ent = 'ABX' AND ma.Src = d.Antibiotic_ID WHERE d.Panel_ID = @id;
            FETCH NEXT FROM c INTO @id;
        END
        CLOSE c; DEALLOCATE c;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied)
        SELECT 13, 'PANEL', N'Antibiotic Panels', COUNT(*), SUM(CASE WHEN IsNew = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN IsNew = 1 THEN 1 ELSE 0 END) FROM #map WHERE Ent = 'ABP';
    END

    -- ══ 2336: masters outside LAB ══
    -- the Head Office of each company (SMTP / Video settings come from the source's Head Office; a copied shift or SMTP
    -- setting goes to the target's Head Office)
    DECLARE @SHO INT = (SELECT TOP 1 BranchID FROM dbo.Branchmaster WHERE CompanyId = @S AND IsActive = 1 AND IsHOBranch = 1 ORDER BY BranchID);
    DECLARE @THO INT = (SELECT TOP 1 BranchID FROM dbo.Branchmaster WHERE CompanyId = @T AND IsActive = 1 AND IsHOBranch = 1 ORDER BY BranchID);

    -- ── 14. Shift (code, else name) - copied to the target's Head Office ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'SHIFT')
    BEGIN
        INSERT #map SELECT 'SHF', s.ShiftMaster_ID, t.ShiftMaster_ID, 0
          FROM dbo.ShiftMaster s
         CROSS APPLY (SELECT TOP 1 ShiftMaster_ID FROM dbo.ShiftMaster x WHERE x.CompanyId = @T
                        AND (LOWER(x.ShiftCode) = LOWER(s.ShiftCode) OR LOWER(x.ShiftName) = LOWER(s.ShiftName)) ORDER BY x.ShiftMaster_ID) t
         WHERE s.CompanyId = @S;
        IF @THO IS NOT NULL
        BEGIN
            DECLARE c CURSOR LOCAL STATIC FOR
                SELECT ShiftMaster_ID FROM dbo.ShiftMaster WHERE CompanyId = @S AND ShiftMaster_ID NOT IN (SELECT Src FROM #map WHERE Ent = 'SHF') ORDER BY ShiftMaster_ID;
            OPEN c; FETCH NEXT FROM c INTO @id;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                INSERT dbo.ShiftMaster (CompanyId, Branch_ID, ShiftCode, ShiftName, StartTime, EndTime, GraceTimeMinutes, BreakDurationMinutes, IsNightShift, Status, CreatedBy, CreatedDate)
                SELECT @T, @THO, s.ShiftCode, s.ShiftName, s.StartTime, s.EndTime, s.GraceTimeMinutes, s.BreakDurationMinutes, s.IsNightShift, s.Status, @UserId, @now
                  FROM dbo.ShiftMaster s WHERE s.ShiftMaster_ID = @id;
                INSERT #map VALUES ('SHF', @id, SCOPE_IDENTITY(), 1);
                FETCH NEXT FROM c INTO @id;
            END
            CLOSE c; DEALLOCATE c;
        END
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied, Skipped)
        SELECT 14, 'SHIFT', N'Shifts', (SELECT COUNT(*) FROM dbo.ShiftMaster WHERE CompanyId = @S),
               SUM(CASE WHEN IsNew = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN IsNew = 1 THEN 1 ELSE 0 END),
               (SELECT COUNT(*) FROM dbo.ShiftMaster WHERE CompanyId = @S) - COUNT(*)   -- no Head Office in this company
          FROM #map WHERE Ent = 'SHF';
    END

    -- ── 15. EMR Template (name), with its sections, fields and specialities ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'EMRTEMPLATE')
    BEGIN
        INSERT #map SELECT 'EMT', s.TemplateId, t.TemplateId, 0
          FROM dbo.EmrTemplates s
         CROSS APPLY (SELECT TOP 1 TemplateId FROM dbo.EmrTemplates x WHERE x.CompanyId = @T AND LOWER(x.TemplateName) = LOWER(s.TemplateName) ORDER BY x.TemplateId) t
         WHERE s.CompanyId = @S;
        DECLARE c CURSOR LOCAL STATIC FOR
            SELECT TemplateId FROM dbo.EmrTemplates WHERE CompanyId = @S AND TemplateId NOT IN (SELECT Src FROM #map WHERE Ent = 'EMT') ORDER BY TemplateId;
        OPEN c; FETCH NEXT FROM c INTO @id;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            INSERT dbo.EmrTemplates (TemplateName, Description, IsActive, CreatedBy, CreatedDate, CompanyId)
            SELECT s.TemplateName, s.Description, s.IsActive, @UserId, @now, @T FROM dbo.EmrTemplates s WHERE s.TemplateId = @id;
            SET @new = SCOPE_IDENTITY();
            INSERT #map VALUES ('EMT', @id, @new, 1);
            -- sections, then their fields (section ids mapped through MERGE ... OUTPUT)
            DECLARE @secMap TABLE (OldId INT, NewId INT);
            DELETE FROM @secMap;
            MERGE dbo.EmrTemplateSections AS tg
            USING (SELECT * FROM dbo.EmrTemplateSections WHERE TemplateId = @id) AS sc ON 1 = 0
            WHEN NOT MATCHED THEN
                INSERT (TemplateId, SectionName, DisplayOrder, IsActive, CreatedBy, CreatedDate, CompanyId)
                VALUES (@new, sc.SectionName, sc.DisplayOrder, sc.IsActive, @UserId, @now, @T)
            OUTPUT sc.SectionId, inserted.SectionId INTO @secMap (OldId, NewId);
            INSERT dbo.EmrTemplateFields (SectionId, FieldName, FieldType, OptionsJson, IsRequired, DisplayOrder, IsActive, CreatedBy, CreatedDate, CompanyId)
            SELECT sm.NewId, f.FieldName, f.FieldType, f.OptionsJson, f.IsRequired, f.DisplayOrder, f.IsActive, @UserId, @now, @T
              FROM dbo.EmrTemplateFields f JOIN @secMap sm ON sm.OldId = f.SectionId;
            -- specialities are shared by all companies: the same speciality
            INSERT dbo.EmrTemplateSpecialityMap (TemplateId, SpecialityId, IsActive, CreatedBy, CreatedDate, CompanyId)
            SELECT @new, m.SpecialityId, m.IsActive, @UserId, @now, @T FROM dbo.EmrTemplateSpecialityMap m WHERE m.TemplateId = @id;
            FETCH NEXT FROM c INTO @id;
        END
        CLOSE c; DEALLOCATE c;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied)
        SELECT 15, 'EMRTEMPLATE', N'EMR Templates', COUNT(*), SUM(CASE WHEN IsNew = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN IsNew = 1 THEN 1 ELSE 0 END) FROM #map WHERE Ent = 'EMT';
    END

    -- ── 16. SMTP Email setting: the source Head Office's settings, to the target Head Office when it has none ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'SMTP')
    BEGIN
        DECLARE @smtpSrc INT = (SELECT COUNT(*) FROM dbo.SmtpEmailConfiguration WHERE BranchId = @SHO AND IsActive = 1);
        DECLARE @smtpHave BIT = CASE WHEN EXISTS (SELECT 1 FROM dbo.SmtpEmailConfiguration WHERE BranchId = @THO) THEN 1 ELSE 0 END;
        DECLARE @smtpCopied INT = 0;
        IF @THO IS NOT NULL AND @smtpHave = 0
        BEGIN
            -- the password stays encrypted with the application's key (shared by every company)
            INSERT dbo.SmtpEmailConfiguration (BranchId, ConfigName, ProviderType, SmtpHost, SmtpPort, UseSsl, UseStartTls, SenderEmail, SenderDisplayName,
                                               Username, PasswordEncrypted, IsDefault, IsActive, CreatedBy, CreatedDate, CompanyId, ApplicationBaseUrl)
            SELECT @THO, s.ConfigName, s.ProviderType, s.SmtpHost, s.SmtpPort, s.UseSsl, s.UseStartTls, s.SenderEmail, s.SenderDisplayName,
                   s.Username, s.PasswordEncrypted, s.IsDefault, s.IsActive, @UserId, @now, @T, s.ApplicationBaseUrl
              FROM dbo.SmtpEmailConfiguration s WHERE s.BranchId = @SHO AND s.IsActive = 1;
            SET @smtpCopied = @@ROWCOUNT;
        END
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied, Skipped)
        VALUES (16, 'SMTP', N'SMTP Email Settings (Head Office)', @smtpSrc,
                CASE WHEN @smtpHave = 1 THEN @smtpSrc ELSE 0 END, @smtpCopied,
                CASE WHEN @THO IS NULL THEN @smtpSrc ELSE 0 END);
    END

    -- ── 17. Video consultation settings (per key) ──
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'VIDEO')
    BEGIN
        DECLARE @vidSrc INT = (SELECT COUNT(*) FROM dbo.tbl_VideoSystemConfig WHERE CompanyId = @S);
        INSERT dbo.tbl_VideoSystemConfig (ConfigKey, ConfigValue, MeetingCreationUrl, IsActive, CreatedDate, ModifiedBy, CompanyId)
        SELECT s.ConfigKey, s.ConfigValue, s.MeetingCreationUrl, s.IsActive, @now, CAST(@UserId AS NVARCHAR(50)), @T
          FROM dbo.tbl_VideoSystemConfig s
         WHERE s.CompanyId = @S AND NOT EXISTS (SELECT 1 FROM dbo.tbl_VideoSystemConfig x WHERE x.CompanyId = @T AND x.ConfigKey = s.ConfigKey);
        DECLARE @vidCopied INT = @@ROWCOUNT;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied)
        VALUES (17, 'VIDEO', N'Video Consultation Settings', @vidSrc, @vidSrc - @vidCopied, @vidCopied);
    END

    -- ══ 2710: allergy masters ══ (matched by code / name; existing rows are not changed)
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'ALLERGEN')
    BEGIN
        INSERT #map SELECT 'ALG', s.Allergen_ID, t.Allergen_ID, 0 FROM dbo.AllergyAllergen s JOIN dbo.AllergyAllergen t ON t.CompanyId = @T AND t.IsDeleted = 0 AND t.Allergen_Code = s.Allergen_Code
         WHERE s.CompanyId = @S AND s.IsDeleted = 0;
        DECLARE @alg TABLE (Src INT, Tgt INT);
        MERGE dbo.AllergyAllergen AS d USING (SELECT * FROM dbo.AllergyAllergen WHERE CompanyId = @S AND IsDeleted = 0 AND Allergen_ID NOT IN (SELECT Src FROM #map WHERE Ent = 'ALG')) AS s ON 1 = 0
         WHEN NOT MATCHED THEN INSERT (CompanyId, Allergen_Code, Allergen_Name, Scientific_Name, Local_Name, Allergen_Group, Antibody, Display_Order, Status, CreatedBy)
              VALUES (@T, s.Allergen_Code, s.Allergen_Name, s.Scientific_Name, s.Local_Name, s.Allergen_Group, s.Antibody, s.Display_Order, s.Status, @UserId)
         OUTPUT s.Allergen_ID, inserted.Allergen_ID INTO @alg;
        INSERT #map SELECT 'ALG', Src, Tgt, 1 FROM @alg;
        UPDATE n SET Parent_Allergen_ID = mp.Tgt
          FROM dbo.AllergyAllergen n JOIN @alg a ON a.Tgt = n.Allergen_ID JOIN dbo.AllergyAllergen s ON s.Allergen_ID = a.Src JOIN #map mp ON mp.Ent = 'ALG' AND mp.Src = s.Parent_Allergen_ID;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied)
        SELECT 18, 'ALLERGEN', N'Allergens', COUNT(*), SUM(CASE WHEN IsNew = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN IsNew = 1 THEN 1 ELSE 0 END) FROM #map WHERE Ent = 'ALG';
    END

    -- the approved version of each rule set (else the newest), as a draft: the new company approves its own
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'ALLERGYRULE')
    BEGIN
        DECLARE @ars TABLE (Root INT, Ver INT, Nm NVARCHAR(150));
        INSERT @ars SELECT Root_ID, Rule_Set_ID, Rule_Set_Name FROM (SELECT Root_ID, Rule_Set_ID, Rule_Set_Name, ROW_NUMBER() OVER (PARTITION BY Root_ID ORDER BY CASE WHEN Version_Status = N'Approved' THEN 0 ELSE 1 END, Version_No DESC) AS rn
               FROM dbo.AllergyConfigVersion WHERE CompanyId = @S AND IsDeleted = 0) x WHERE rn = 1;
        INSERT #map SELECT 'ARS', a.Root, t.Root_ID, 0 FROM @ars a CROSS APPLY (SELECT TOP 1 Root_ID FROM dbo.AllergyConfigVersion x WHERE x.CompanyId = @T AND x.IsDeleted = 0 AND x.Rule_Set_Name = a.Nm ORDER BY x.Rule_Set_ID) t;
        DECLARE @ver INT;
        DECLARE c CURSOR LOCAL STATIC FOR SELECT Root, Ver FROM @ars WHERE Root NOT IN (SELECT Src FROM #map WHERE Ent = 'ARS') ORDER BY Root;
        OPEN c; FETCH NEXT FROM c INTO @id, @ver;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            INSERT dbo.AllergyConfigVersion (CompanyId, Rule_Set_Name, Antibody, Technique, Kit_Name, Kit_Insert_Version, Analyser, Unit_ID, Lowest_Reportable, Highest_Reportable, Positive_Cutoff, Decimals, Print_Class, Prepared_By, CreatedBy)
            SELECT @T, r.Rule_Set_Name, r.Antibody, r.Technique, r.Kit_Name, r.Kit_Insert_Version, r.Analyser, r.Unit_ID,
                   r.Lowest_Reportable, r.Highest_Reportable, r.Positive_Cutoff, r.Decimals, r.Print_Class, @UserId, @UserId FROM dbo.AllergyConfigVersion r WHERE r.Rule_Set_ID = @ver;
            SET @new = SCOPE_IDENTITY();
            UPDATE dbo.AllergyConfigVersion SET Root_ID = @new WHERE Rule_Set_ID = @new;
            INSERT dbo.AllergyBand (Rule_Set_ID, Class_Code, Lower_Incl, Upper_Excl, Label, Display_Colour, Is_Positive)
            SELECT @new, Class_Code, Lower_Incl, Upper_Excl, Label, Display_Colour, Is_Positive FROM dbo.AllergyBand WHERE Rule_Set_ID = @ver;
            INSERT #map VALUES ('ARS', @id, @new, 1);
            FETCH NEXT FROM c INTO @id, @ver;
        END
        CLOSE c; DEALLOCATE c;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied)
        SELECT 19, 'ALLERGYRULE', N'Allergy Rule Sets (as drafts)', COUNT(*), SUM(CASE WHEN IsNew = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN IsNew = 1 THEN 1 ELSE 0 END) FROM #map WHERE Ent = 'ARS';
    END

    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'ALLERGYCOMMENT')
    BEGIN
        DECLARE @acS INT = (SELECT COUNT(*) FROM dbo.AllergyComment WHERE CompanyId = @S AND IsDeleted = 0);
        INSERT dbo.AllergyComment (CompanyId, Trigger_Code, Language_Name, Comment_Text, Print_Order, Is_Editable, Status, CreatedBy)
        SELECT @T, s.Trigger_Code, s.Language_Name, s.Comment_Text, s.Print_Order, s.Is_Editable, s.Status, @UserId FROM dbo.AllergyComment s WHERE s.CompanyId = @S AND s.IsDeleted = 0
           AND NOT EXISTS (SELECT 1 FROM dbo.AllergyComment x WHERE x.CompanyId = @T AND x.IsDeleted = 0 AND x.Trigger_Code = s.Trigger_Code AND x.Language_Name = s.Language_Name AND x.Comment_Text = s.Comment_Text);
        DECLARE @acC INT = @@ROWCOUNT;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied) VALUES (20, 'ALLERGYCOMMENT', N'Allergy Comments', @acS, @acS - @acC, @acC);
    END

    -- panels arrive inactive: their rule set is a draft
    IF EXISTS (SELECT 1 FROM @sel WHERE K = 'ALLERGYPANEL')
    BEGIN
        INSERT #map SELECT 'ALP', s.Panel_ID, t.Panel_ID, 0 FROM dbo.AllergyPanel s CROSS APPLY (SELECT TOP 1 Panel_ID FROM dbo.AllergyPanel x WHERE x.CompanyId = @T AND x.IsDeleted = 0 AND x.Panel_Name = s.Panel_Name ORDER BY x.Panel_ID) t
         WHERE s.CompanyId = @S AND s.IsDeleted = 0;
        DECLARE c CURSOR LOCAL STATIC FOR SELECT s.Panel_ID FROM dbo.AllergyPanel s JOIN #map mi ON mi.Ent = 'INV' AND mi.Src = s.Test_ID JOIN #map mr ON mr.Ent = 'ARS' AND mr.Src = s.Rule_Set_Root_ID
             WHERE s.CompanyId = @S AND s.IsDeleted = 0 AND s.Panel_ID NOT IN (SELECT Src FROM #map WHERE Ent = 'ALP') ORDER BY s.Panel_ID;
        OPEN c; FETCH NEXT FROM c INTO @id;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Company_NextCode 'AllergyPanel', 'Panel_ID', 'Panel_Code', 'ALP', 4, @code OUTPUT;
            INSERT dbo.AllergyPanel (CompanyId, Panel_Code, Panel_Name, Test_ID, Rule_Set_Root_ID, Report_Layout, Disclaimer, Status, CreatedBy)
            SELECT @T, @code, s.Panel_Name, mi.Tgt, mr.Tgt, s.Report_Layout, s.Disclaimer, 0, @UserId
              FROM dbo.AllergyPanel s JOIN #map mi ON mi.Ent = 'INV' AND mi.Src = s.Test_ID JOIN #map mr ON mr.Ent = 'ARS' AND mr.Src = s.Rule_Set_Root_ID WHERE s.Panel_ID = @id;
            SET @new = SCOPE_IDENTITY();
            INSERT #map VALUES ('ALP', @id, @new, 1);
            INSERT dbo.AllergyPanelItem (Panel_ID, Allergen_ID, Display_Order) SELECT @new, ma.Tgt, i.Display_Order FROM dbo.AllergyPanelItem i JOIN #map ma ON ma.Ent = 'ALG' AND ma.Src = i.Allergen_ID WHERE i.Panel_ID = @id;
            FETCH NEXT FROM c INTO @id;
        END
        CLOSE c; DEALLOCATE c;
        INSERT @res (Seq, EntityKey, Entity, InSource, Existing, Copied, Skipped)
        SELECT 21, 'ALLERGYPANEL', N'Allergy Panels (inactive)', (SELECT COUNT(*) FROM dbo.AllergyPanel WHERE CompanyId = @S AND IsDeleted = 0), ISNULL(SUM(CASE WHEN IsNew = 0 THEN 1 ELSE 0 END), 0), ISNULL(SUM(CASE WHEN IsNew = 1 THEN 1 ELSE 0 END), 0),
               (SELECT COUNT(*) FROM dbo.AllergyPanel WHERE CompanyId = @S AND IsDeleted = 0) - COUNT(*) FROM #map WHERE Ent = 'ALP';
    END

    -- entities the user did not tick but that came with the ones they did
    UPDATE r SET Auto = 1 FROM @res r
     WHERE r.EntityKey NOT IN (SELECT UPPER(LTRIM(RTRIM(value))) FROM STRING_SPLIT(ISNULL(@Entities, ''), ','))
       AND r.EntityKey NOT IN ('OPTIONS', 'FORMULA');

    IF @Preview = 1 ROLLBACK TRANSACTION; ELSE COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT EntityKey, Entity, InSource, ISNULL(Existing, 0) AS Existing, ISNULL(Copied, 0) AS Copied, ISNULL(Skipped, 0) AS Skipped, Auto
      FROM @res ORDER BY Seq;
END
GO

-- ── pages, controls and endpoints (no grants) ──────────────────────────────────────────────────────────────────
DECLARE @menu INT = (SELECT TOP 1 Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = N'MASTER.LAB_MASTER' ORDER BY CompanyId), @page INT, @ctl INT;
IF @menu IS NULL THROW 58690, 'The menu MASTER.LAB_MASTER is missing.', 1;
DECLARE @pg TABLE (Seq INT IDENTITY, Pc NVARCHAR(60), Ti NVARCHAR(100), Cn NVARCHAR(60), So INT, Ic NVARCHAR(60));
INSERT @pg (Pc, Ti, Cn, So, Ic) VALUES
 (N'MASTER.LABALLERGENS',        N'Allergen Master',   N'LabAllergens',        240, N'bi bi-flower1 me-2'),
 (N'MASTER.LABALLERGYRULESETS',  N'Allergy Rule Set',  N'LabAllergyRuleSets',  250, N'bi bi-bar-chart-steps me-2'),
 (N'MASTER.LABALLERGYCOMMENTS',  N'Allergy Comments',  N'LabAllergyComments',  260, N'bi bi-chat-left-text me-2'),
 (N'MASTER.LABALLERGYPANELS',    N'Allergy Panel',     N'LabAllergyPanels',    270, N'bi bi-ui-checks-grid me-2');
DECLARE @e TABLE (Seq INT IDENTITY, Pc NVARCHAR(60), Cc VARCHAR(30), Ct NVARCHAR(150), Cs INT, Acts NVARCHAR(200));
INSERT @e (Pc, Cc, Ct, Cs, Acts)
SELECT Pc, 'VIEW', N'Open page', 10, N'GET:Index' FROM @pg UNION ALL SELECT Pc, 'ADD', N'Add', 20, N'GET:Create,POST:Create' FROM @pg
UNION ALL SELECT Pc, 'EDIT', N'Edit', 40, N'GET:Edit,POST:Edit' + CASE WHEN Pc = N'MASTER.LABALLERGYRULESETS' THEN N',POST:NewVersion' ELSE N'' END FROM @pg
UNION ALL SELECT Pc, 'DELETE', N'Delete', 60, N'POST:Delete' FROM @pg
UNION ALL SELECT Pc, 'STATUS', N'Activate / Deactivate', 50, N'POST:ToggleStatus' FROM @pg WHERE Pc <> N'MASTER.LABALLERGYRULESETS'
UNION ALL SELECT Pc, 'DETAILS', N'View details', 30, N'GET:Details' FROM @pg WHERE Pc IN (N'MASTER.LABALLERGYRULESETS', N'MASTER.LABALLERGYPANELS')
UNION ALL SELECT N'MASTER.LABALLERGENS', 'STARTERKIT', N'Load starter kit', 70, N'POST:LoadStarterKit'
UNION ALL SELECT N'MASTER.LABALLERGYRULESETS', 'SUBMIT', N'Submit for approval', 70, N'POST:Submit'
UNION ALL SELECT N'MASTER.LABALLERGYRULESETS', 'APPROVE', N'Approve, send back, retire', 80, N'POST:Approve,POST:SendBack,POST:Retire';
DECLARE @s INT = 1, @k INT, @pc NVARCHAR(60), @ti NVARCHAR(100), @cn NVARCHAR(60), @so INT, @ic NVARCHAR(60), @cc VARCHAR(30), @ct NVARCHAR(150), @cs INT, @acts NVARCHAR(200), @x NVARCHAR(100), @mt VARCHAR(10), @ac NVARCHAR(60);
WHILE @s <= (SELECT COUNT(*) FROM @pg)
BEGIN
    SELECT @pc = Pc, @ti = Ti, @cn = Cn, @so = So, @ic = Ic FROM @pg WHERE Seq = @s;
    EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = 1, @Menu_ID = @menu, @Page_Code = @pc, @Title = @ti, @Controller = @cn, @Action = N'Index', @Show_In_Menu = 1, @Sort_Order = @so, @Icon = @ic, @Page_ID = @page OUTPUT;
    DECLARE k CURSOR LOCAL STATIC FOR SELECT Cc, Ct, Cs, Acts FROM @e WHERE Pc = @pc ORDER BY Cs;
    OPEN k; FETCH NEXT FROM k INTO @cc, @ct, @cs, @acts;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @ctl = NULL;
        EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = @cc, @Title = @ct, @Sort_Order = @cs, @Control_ID = @ctl OUTPUT;
        DECLARE a CURSOR LOCAL STATIC FOR SELECT value FROM STRING_SPLIT(@acts, N',');
        OPEN a; FETCH NEXT FROM a INTO @x;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SELECT @mt = LEFT(@x, CHARINDEX(N':', @x) - 1), @ac = STUFF(@x, 1, CHARINDEX(N':', @x), N'');
            EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = @mt, @Controller = @cn, @Action = @ac, @Source = 'SEED';
            FETCH NEXT FROM a INTO @x;
        END
        CLOSE a; DEALLOCATE a;
        FETCH NEXT FROM k INTO @cc, @ct, @cs, @acts;
    END
    CLOSE k; DEALLOCATE k;
    SET @s += 1;
END
GO
UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT 'Script 2710 applied: allergy masters (phase 1).';
GO
