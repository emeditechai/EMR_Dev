-- ============================================================================================================
-- 2719  Lab: Allergy Report Entry - open, enter, submit, validate, approve (phase 2, database part)
-- Needs 2710. Safe to run again.
--
--   1 Open      EXEC usp_LabReporting_GetHeaderList @BranchId, @ReportingType = 'Allergic'   (existing list, unchanged)
--               EXEC usp_LabAllergyReport_Get       @LabOrderId, @BranchId, @SampleId
--   2 Enter     EXEC usp_LabAllergyReport_Save      ... @StatusId = 1   (draft; blanks allowed)
--   3 Submit    EXEC usp_LabAllergyReport_Save      ... @StatusId = 2   (every value, or Interim)
--   4 Validate  EXEC usp_LabAllergyReport_Save      ... @StatusId = 3   (quality control, values under review)
--   5 Approve   EXEC usp_LabAllergyReport_Approve                       (branch with Pathologist Approval = No)
--               EXEC usp_Api_PathologistDashboard_Approve               (branch with Pathologist Approval = Yes)
-- ============================================================================================================
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
-- ── settings (Hospital Settings > LAB, per branch) ────────────────────────────────────────────────────────────
IF COL_LENGTH('dbo.HospitalSettings', 'AllergyQcNotRun') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD
        AllergyQcNotRun     VARCHAR(5) NOT NULL CONSTRAINT DF_HospitalSettings_AllergyQcNotRun DEFAULT 'WARN'
                            CONSTRAINT CK_HospitalSettings_AllergyQcNotRun CHECK (AllergyQcNotRun IN ('NONE', 'WARN', 'BLOCK')),
        AllergyQcValidHours INT NOT NULL CONSTRAINT DF_HospitalSettings_AllergyQcValidHours DEFAULT 24
                            CONSTRAINT CK_HospitalSettings_AllergyQcValidHours CHECK (AllergyQcValidHours BETWEEN 1 AND 720);
GO
-- ── tables ────────────────────────────────────────────────────────────────────────────────────────────────────
-- one row per allergy sample: which panel and which rule set version its result uses
IF OBJECT_ID(N'dbo.LabAllergyReport', N'U') IS NULL
CREATE TABLE dbo.LabAllergyReport
(
    SamplecollectionID BIGINT NOT NULL CONSTRAINT PK_LabAllergyReport PRIMARY KEY
                       CONSTRAINT FK_LabAllergyReport_Sample REFERENCES dbo.SampleCollection (samplecollectionID),
    LabOrderId         INT NOT NULL,
    BranchId           INT NOT NULL,
    Panel_ID           INT NOT NULL CONSTRAINT FK_LabAllergyReport_Panel REFERENCES dbo.AllergyPanel (Panel_ID),
    Rule_Set_ID        INT NOT NULL CONSTRAINT FK_LabAllergyReport_RuleSet REFERENCES dbo.AllergyConfigVersion (Rule_Set_ID),
    Is_Interim         BIT NOT NULL CONSTRAINT DF_LabAllergyReport_Interim DEFAULT 0,
    Interim_Due_Date   DATE NULL,
    Pathologist_Note   NVARCHAR(1000) NULL,
    Results_Date       DATETIME NOT NULL,              -- when the values were last entered: the time quality control is checked against
    Qc_Warning_By      INT NULL,                       -- who went on although no quality control was run
    Qc_Warning_Date    DATETIME NULL,
    CreatedBy          INT NULL,
    CreatedDate        DATETIME NOT NULL CONSTRAINT DF_LabAllergyReport_Created DEFAULT GETDATE(),
    ModifiedBy         INT NULL,
    ModifiedDate       DATETIME NULL,
    Row_Ver            ROWVERSION NOT NULL,            -- a second user's save is refused
    CONSTRAINT CK_LabAllergyReport_Interim CHECK (Is_Interim = 1 OR Interim_Due_Date IS NULL)
);
GO
-- one row per allergen; code, name, group and class are kept as reported, so later master changes do not alter it
IF OBJECT_ID(N'dbo.LabAllergyResult', N'U') IS NULL
CREATE TABLE dbo.LabAllergyResult
(
    Result_ID          BIGINT IDENTITY(1,1) CONSTRAINT PK_LabAllergyResult PRIMARY KEY,
    SamplecollectionID BIGINT NOT NULL CONSTRAINT FK_LabAllergyResult_Report REFERENCES dbo.LabAllergyReport (SamplecollectionID),
    Allergen_ID        INT NOT NULL CONSTRAINT FK_LabAllergyResult_Allergen REFERENCES dbo.AllergyAllergen (Allergen_ID),
    Allergen_Code      NVARCHAR(20) NOT NULL,
    Allergen_Name      NVARCHAR(150) NOT NULL,
    Allergen_Group     NVARCHAR(20) NOT NULL,
    Display_Order      INT NOT NULL,
    Value_Sign         CHAR(1) NULL,                   -- = < >  (NULL = no value yet)
    Measured_Value     DECIMAL(9,3) NULL,              -- as read
    Dilution_Factor    DECIMAL(9,3) NOT NULL CONSTRAINT DF_LabAllergyResult_Dilution DEFAULT 1,
    Final_Value        DECIMAL(18,3) NULL,             -- measured x dilution
    Class_Code         NVARCHAR(10) NULL,
    Class_Label        NVARCHAR(100) NULL,
    Display_Colour     CHAR(7) NULL,
    Is_Positive        BIT NULL,
    Needs_Review       BIT NOT NULL CONSTRAINT DF_LabAllergyResult_Review DEFAULT 0,  -- the value may fall in more than one class
    Review_Note        NVARCHAR(300) NULL,
    Reviewed_By        INT NULL,
    Reviewed_Date      DATETIME NULL,
    CONSTRAINT UX_LabAllergyResult UNIQUE (SamplecollectionID, Allergen_ID),
    CONSTRAINT CK_LabAllergyResult_Value CHECK ((Value_Sign IS NULL AND Measured_Value IS NULL AND Final_Value IS NULL)
                                             OR (Value_Sign IN ('=', '<', '>') AND Measured_Value >= 0 AND Final_Value >= 0)),
    CONSTRAINT CK_LabAllergyResult_Dilution CHECK (Dilution_Factor >= 1)
);
GO
IF OBJECT_ID(N'dbo.LabAllergyResultAudit', N'U') IS NULL
CREATE TABLE dbo.LabAllergyResultAudit
(
    Audit_ID           BIGINT IDENTITY(1,1) CONSTRAINT PK_LabAllergyResultAudit PRIMARY KEY,
    SamplecollectionID BIGINT NOT NULL,
    Allergen_ID        INT NOT NULL,
    Allergen_Name      NVARCHAR(150) NOT NULL,
    Old_Result         NVARCHAR(100) NULL,             -- value and class in words, e.g. 18.2 (class 4)
    New_Result         NVARCHAR(100) NULL,
    Old_Status_ID      INT NULL,
    Reason             NVARCHAR(300) NULL,
    ChangedBy          INT NOT NULL,
    ChangedDate        DATETIME NOT NULL CONSTRAINT DF_LabAllergyResultAudit_Date DEFAULT GETDATE()
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_LabAllergyResultAudit_Sample' AND object_id = OBJECT_ID(N'dbo.LabAllergyResultAudit'))
    CREATE INDEX IX_LabAllergyResultAudit_Sample ON dbo.LabAllergyResultAudit (SamplecollectionID, Allergen_ID);
GO
-- ── functions ─────────────────────────────────────────────────────────────────────────────────────────────────
-- The class of one value. Always one row.
--   =  the band the value lies in: from Lower_Incl up to, not including, Upper_Excl
--   <  a class only if it fits wholly in the lowest band    (<0.35 = class 0, <0.50 = review)
--   >  a class only if it fits wholly in the highest band   (>100 = class 6,  >50 = review)
-- Positive is decided by the cut-off of the rule set, not by the class.
CREATE OR ALTER FUNCTION dbo.ufn_Lab_AllergyClass (@Rule_Set_ID INT, @Sign CHAR(1), @Value DECIMAL(18,3)) RETURNS TABLE
AS RETURN
    SELECT CASE WHEN x.Undecided = 1 THEN NULL ELSE b.Class_Code END AS Class_Code,
           CASE WHEN x.Undecided = 1 THEN NULL ELSE b.Label END AS Class_Label,
           CASE WHEN x.Undecided = 1 THEN NULL ELSE b.Display_Colour END AS Display_Colour,
           CASE WHEN x.Undecided = 1 THEN NULL ELSE x.Pos END AS Is_Positive,
           CAST(x.Undecided AS BIT) AS Needs_Review
      FROM dbo.AllergyConfigVersion r
      OUTER APPLY (SELECT TOP 1 b.Class_Code, b.Label, b.Display_Colour, b.Is_Positive FROM dbo.AllergyBand b
                    WHERE b.Rule_Set_ID = r.Rule_Set_ID
                      AND (   (@Sign = '=' AND @Value >= b.Lower_Incl AND (b.Upper_Excl IS NULL OR @Value < b.Upper_Excl))
                           OR (@Sign = '<' AND b.Lower_Incl = 0 AND (b.Upper_Excl IS NULL OR @Value <= b.Upper_Excl))
                           OR (@Sign = '>' AND b.Upper_Excl IS NULL AND @Value >= b.Lower_Incl))) b
      CROSS APPLY (SELECT CASE WHEN r.Positive_Cutoff IS NULL THEN b.Is_Positive
                               WHEN @Sign = '=' THEN CASE WHEN @Value >= r.Positive_Cutoff THEN 1 ELSE 0 END
                               WHEN @Sign = '<' AND @Value <= r.Positive_Cutoff THEN 0
                               WHEN @Sign = '>' AND @Value >= r.Positive_Cutoff THEN 1 END AS Pos) p
      CROSS APPLY (SELECT p.Pos, CASE WHEN @Value IS NOT NULL AND (b.Class_Code IS NULL OR p.Pos IS NULL) THEN 1 ELSE 0 END AS Undecided) x
     WHERE r.Rule_Set_ID = @Rule_Set_ID;
GO
-- the branch that reports a sample: the target branch once a transferred sample is received
CREATE OR ALTER FUNCTION dbo.ufn_Lab_SampleReportingBranch (@SampleId BIGINT) RETURNS INT
AS
BEGIN
    RETURN (SELECT CASE WHEN ISNULL(IsTransferred, 0) = 0 THEN BranchID WHEN IsReceived = 1 THEN TargetBranchID END
              FROM dbo.SampleCollection WHERE samplecollectionID = @SampleId);
END
GO
-- Quality control not run for this allergy sample, in words; NULL = it was run, or the branch does not check.
-- Any analyser of the branch counts: the result does not record which one was used.
CREATE OR ALTER FUNCTION dbo.ufn_Lab_AllergyQcNotRun (@SampleId BIGINT) RETURNS NVARCHAR(300)
AS
BEGIN
    DECLARE @branch INT = dbo.ufn_Lab_SampleReportingBranch(@SampleId), @mode VARCHAR(5), @hours INT, @test INT, @at DATETIME, @name NVARCHAR(300);
    SELECT TOP 1 @mode = AllergyQcNotRun, @hours = AllergyQcValidHours FROM dbo.HospitalSettings WHERE BranchID = @branch ORDER BY IsActive DESC, Id;
    IF ISNULL(@mode, 'WARN') = 'NONE' RETURN NULL;
    SELECT @hours = ISNULL(@hours, 24);
    SELECT @test = sc.InvestigationID, @name = t.Test_Name, @at = ISNULL(r.Results_Date, GETDATE())
      FROM dbo.SampleCollection sc JOIN dbo.LabInvestigationMaster t ON t.Test_ID = sc.InvestigationID
      LEFT JOIN dbo.LabAllergyReport r ON r.SamplecollectionID = sc.samplecollectionID
     WHERE sc.samplecollectionID = @SampleId;
    IF EXISTS (SELECT 1 FROM dbo.IqcRun WHERE BranchId = @branch AND TestId = @test AND RunAt > DATEADD(HOUR, -@hours, @at) AND RunAt <= @at) RETURN NULL;
    RETURN N'No quality control was run for ' + @name + N' in the ' + CAST(@hours AS NVARCHAR(5)) + N' hours before the result was entered.';
END
GO
-- Why the allergy samples in this list cannot be approved, in words; NULL = they can. Other samples are ignored.
-- Used by both approval routes. A rejected quality control run is checked by usp_Iqc_BlockMessage, as for every test.
CREATE OR ALTER FUNCTION dbo.ufn_Lab_AllergyApprovalProblem (@LabOrderId INT, @SampleIds NVARCHAR(MAX)) RETURNS NVARCHAR(400)
AS
BEGIN
    DECLARE @m NVARCHAR(400);
    SELECT TOP 1 @m = t.Test_Name + N': ' + p.Problem
      FROM dbo.SampleCollection sc
      JOIN dbo.LabInvestigationMaster t ON t.Test_ID = sc.InvestigationID
      LEFT JOIN dbo.LabAllergyReport r ON r.SamplecollectionID = sc.samplecollectionID
      LEFT JOIN dbo.labentrydetails led ON led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1
      OUTER APPLY (SELECT COUNT(*) AS Total, SUM(CASE WHEN Value_Sign IS NULL THEN 1 ELSE 0 END) AS Blank,
                          SUM(CASE WHEN Needs_Review = 1 AND Reviewed_By IS NULL THEN 1 ELSE 0 END) AS Open_Review
                     FROM dbo.LabAllergyResult a WHERE a.SamplecollectionID = sc.samplecollectionID) n
      CROSS APPLY (SELECT CASE
             WHEN r.SamplecollectionID IS NULL OR ISNULL(n.Total, 0) = 0 THEN N'no allergy result has been entered.'
             WHEN ISNULL(led.ReportStatusId, 0) <> 3 THEN N'validate the result first.'
             WHEN n.Open_Review > 0 THEN CAST(n.Open_Review AS NVARCHAR(5)) + N' value(s) could be more than one class. Choose the class and write a note first.'
             WHEN n.Blank > 0 AND r.Is_Interim = 0 THEN CAST(n.Blank AS NVARCHAR(5)) + N' value(s) are missing. Enter them or mark the report as Interim.'
             WHEN (SELECT TOP 1 h.AllergyQcNotRun FROM dbo.HospitalSettings h WHERE h.BranchID = dbo.ufn_Lab_SampleReportingBranch(sc.samplecollectionID) ORDER BY h.IsActive DESC, h.Id) = 'BLOCK'
                  THEN dbo.ufn_Lab_AllergyQcNotRun(sc.samplecollectionID) END AS Problem) p
     WHERE sc.Laborderid = @LabOrderId AND t.Reporting_Type = N'Allergic' AND p.Problem IS NOT NULL
       AND sc.samplecollectionID IN (SELECT TRY_CAST(LTRIM(RTRIM(value)) AS BIGINT) FROM STRING_SPLIT(@SampleIds, ','));
    RETURN @m;
END
GO
-- ── 1. open ───────────────────────────────────────────────────────────────────────────────────────────────────
-- Result sets: 1 allergy samples of the bill, 2 the opened sample, 3 its allergens, 4 class bands (for the preview while typing)
CREATE OR ALTER PROCEDURE dbo.usp_LabAllergyReport_Get @LabOrderId INT, @BranchId INT, @SampleId BIGINT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT sc.samplecollectionID AS SampleId, sc.InvestigationID AS Test_ID, t.Test_Code, t.Test_Name, sc.BarcodeNo, sc.DepartmentID, sc.CollectionstatusID,
           sc.Samplecollectiondate, sc.Samplecollectiontime, led.ReportStatusId, led.TestValue AS Summary
      INTO #s
      FROM dbo.SampleCollection sc
      JOIN dbo.LabInvestigationMaster t ON t.Test_ID = sc.InvestigationID AND t.Reporting_Type = N'Allergic'
      LEFT JOIN dbo.labentrydetails led ON led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1
     WHERE sc.Laborderid = @LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0 AND ISNULL(sc.IsoutSource, 0) = 0 AND sc.CollectionstatusID = 2
       AND dbo.ufn_Lab_SampleReportingBranch(sc.samplecollectionID) = @BranchId;
    IF @SampleId IS NULL SELECT TOP 1 @SampleId = SampleId FROM #s ORDER BY SampleId;
    IF NOT EXISTS (SELECT 1 FROM #s WHERE SampleId = @SampleId) THROW 58700, 'No collected allergy sample was found for this bill at this branch.', 1;

    SELECT * FROM #s ORDER BY SampleId;

    DECLARE @panel INT, @rule INT, @saved BIT = 0, @patient INT, @co INT, @test INT;
    SELECT @patient = o.PatientId FROM dbo.LabOrder o WHERE o.LabOrderId = @LabOrderId;
    SELECT @co = t.CompanyId, @test = t.Test_ID FROM #s s JOIN dbo.LabInvestigationMaster t ON t.Test_ID = s.Test_ID WHERE s.SampleId = @SampleId;
    -- a rejected or re-collected sample has no report status any more: its old values are not shown
    SELECT @panel = r.Panel_ID, @rule = r.Rule_Set_ID, @saved = 1
      FROM dbo.LabAllergyReport r JOIN #s s ON s.SampleId = r.SamplecollectionID WHERE r.SamplecollectionID = @SampleId AND s.ReportStatusId IS NOT NULL;
    IF @saved = 0
        SELECT @panel = p.Panel_ID, @rule = v.Rule_Set_ID
          FROM dbo.AllergyPanel p LEFT JOIN dbo.AllergyConfigVersion v ON v.Root_ID = p.Rule_Set_Root_ID AND v.Version_Status = N'Approved' AND v.IsDeleted = 0
         WHERE p.CompanyId = @co AND p.Test_ID = @test AND p.Status = 1 AND p.IsDeleted = 0;
    IF @panel IS NULL THROW 58701, 'This test has no active allergy panel. Activate it in Allergy Panel.', 1;
    IF @rule IS NULL THROW 58702, 'The rule set of this panel is not approved.', 1;

    SELECT @SampleId AS SampleId, p.Panel_ID, p.Panel_Name, p.Report_Layout, p.Disclaimer, v.Rule_Set_ID, v.Rule_Set_Name, v.Version_No, v.Antibody, v.Technique, v.Kit_Name,
           v.Kit_Insert_Version, v.Analyser, u.Unit_Name, v.Lowest_Reportable, v.Highest_Reportable, v.Positive_Cutoff, v.Decimals, v.Print_Class,
           ISNULL(r.Is_Interim, 0) AS Is_Interim, r.Interim_Due_Date, r.Pathologist_Note, r.Row_Ver, dbo.ufn_Lab_AllergyQcNotRun(@SampleId) AS Qc_Warning
      FROM dbo.AllergyPanel p JOIN dbo.AllergyConfigVersion v ON v.Rule_Set_ID = @rule
      LEFT JOIN dbo.LabUnitMaster u ON u.Unit_ID = v.Unit_ID
      LEFT JOIN dbo.LabAllergyReport r ON r.SamplecollectionID = @SampleId AND @saved = 1
     WHERE p.Panel_ID = @panel;

    WITH a AS (
        SELECT x.Allergen_ID, x.Allergen_Code, x.Allergen_Name, x.Allergen_Group, x.Display_Order, x.Value_Sign, x.Measured_Value, x.Dilution_Factor, x.Final_Value,
               x.Class_Code, x.Class_Label, x.Display_Colour, x.Is_Positive, x.Needs_Review, x.Review_Note, x.Reviewed_By
          FROM dbo.LabAllergyResult x WHERE @saved = 1 AND x.SamplecollectionID = @SampleId
        UNION ALL
        SELECT m.Allergen_ID, m.Allergen_Code, m.Allergen_Name, m.Allergen_Group, i.Display_Order, NULL, NULL, 1, NULL, NULL, NULL, NULL, NULL, 0, NULL, NULL
          FROM dbo.AllergyPanelItem i JOIN dbo.AllergyAllergen m ON m.Allergen_ID = i.Allergen_ID WHERE @saved = 0 AND i.Panel_ID = @panel)
    SELECT a.*, prev.Value_Sign AS Prev_Sign, prev.Final_Value AS Prev_Value, prev.Class_Code AS Prev_Class, prev.Approved_Date AS Prev_Date
      FROM a
      -- the patient's last approved result of the same allergen
      OUTER APPLY (SELECT TOP 1 x.Value_Sign, x.Final_Value, x.Class_Code, l.Approved_Date
                     FROM dbo.LabAllergyResult x JOIN dbo.labentrydetails l ON l.SamplecollectionID = x.SamplecollectionID AND l.IsActive = 1 AND l.ReportStatusId = 5
                    WHERE l.PatientId = @patient AND x.Allergen_ID = a.Allergen_ID AND x.SamplecollectionID <> @SampleId AND x.Value_Sign IS NOT NULL
                    ORDER BY l.Approved_Date DESC) prev
     ORDER BY MIN(a.Display_Order) OVER (PARTITION BY a.Allergen_Group), a.Allergen_Group, a.Display_Order;

    SELECT Class_Code, Lower_Incl, Upper_Excl, Label, Display_Colour, Is_Positive FROM dbo.AllergyBand WHERE Rule_Set_ID = @rule ORDER BY Lower_Incl;
END
GO
-- ── 2-4. draft, submit, validate ──────────────────────────────────────────────────────────────────────────────
-- @Entries: [{"allergenId":7447,"value":"<0.35","dilution":1,"reviewClass":"0","reviewNote":"..."}, ...] - every allergen of the panel, value "" = blank.
-- The class is always calculated here; reviewClass and reviewNote are read only for a value that could be more than one class.
CREATE OR ALTER PROCEDURE dbo.usp_LabAllergyReport_Save
    @SampleId BIGINT, @BranchId INT, @UserId INT, @StatusId INT, @Entries NVARCHAR(MAX), @RowVer BINARY(8) = NULL,
    @IsInterim BIT = 0, @InterimDue DATE = NULL, @Reason NVARCHAR(300) = NULL, @AcceptQcWarning BIT = 0
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @StatusId IS NULL OR @StatusId NOT IN (1, 2, 3) THROW 58710, 'Choose Draft, Submit or Validate.', 1;
    IF @UserId IS NULL THROW 58711, 'The user is not known. Sign in again.', 1;

    DECLARE @m NVARCHAR(1000), @now DATETIME = GETDATE(), @order INT, @test INT, @type NVARCHAR(50), @co INT, @st INT, @led BIGINT, @panel INT, @rule INT, @ver BINARY(8), @new INT;
    BEGIN TRAN;
    -- the sample row is locked first, so two saves of one sample run one after the other
    SELECT @order = sc.Laborderid, @test = sc.InvestigationID, @type = t.Reporting_Type, @co = t.CompanyId
      FROM dbo.SampleCollection sc WITH (UPDLOCK, HOLDLOCK) JOIN dbo.LabInvestigationMaster t ON t.Test_ID = sc.InvestigationID
     WHERE sc.samplecollectionID = @SampleId AND sc.Is_Active = 1 AND sc.Iscancelled = 0 AND ISNULL(sc.IsoutSource, 0) = 0 AND sc.CollectionstatusID = 2;
    IF @order IS NULL OR ISNULL(dbo.ufn_Lab_SampleReportingBranch(@SampleId), 0) <> @BranchId THROW 58712, 'The sample is not collected, or it is not at this branch.', 1;
    IF @type <> N'Allergic' THROW 58713, 'This is not an allergy test.', 1;
    SET @m = dbo.fn_LabHomeCollectionHold(@order);
    IF @m IS NOT NULL THROW 58714, @m, 1;

    SELECT TOP 1 @led = LabEntryDetailId, @st = ReportStatusId FROM dbo.labentrydetails WHERE SamplecollectionID = @SampleId ORDER BY IsActive DESC, LabEntryDetailId DESC;
    IF @st = 5 THROW 58715, 'The report is approved. Un-authorise it before changing a value.', 1;
    SELECT @panel = Panel_ID, @rule = Rule_Set_ID, @ver = Row_Ver FROM dbo.LabAllergyReport WHERE SamplecollectionID = @SampleId;

    -- rejected or re-collected since the last entry: the old values go to the history and entry starts again
    IF @panel IS NOT NULL AND @st IS NULL
    BEGIN
        INSERT dbo.LabAllergyResultAudit (SamplecollectionID, Allergen_ID, Allergen_Name, Old_Result, New_Result, Reason, ChangedBy, ChangedDate)
        SELECT SamplecollectionID, Allergen_ID, Allergen_Name, CONCAT(NULLIF(Value_Sign, '='), FORMAT(Final_Value, '0.###', 'en-US'), N' (class ' + Class_Code + N')'), NULL, N'Sample rejected or re-collected', @UserId, @now
          FROM dbo.LabAllergyResult WHERE SamplecollectionID = @SampleId AND Value_Sign IS NOT NULL;
        DELETE dbo.LabAllergyResult WHERE SamplecollectionID = @SampleId;
        DELETE dbo.LabAllergyReport WHERE SamplecollectionID = @SampleId;
        SELECT @panel = NULL, @rule = NULL, @ver = NULL;
    END
    IF ISNULL(@ver, 0x) <> ISNULL(@RowVer, 0x) THROW 58716, 'Another user has changed this result. Open it again.', 1;

    IF @panel IS NULL
        -- first entry: the approved rule set version in force now stays with this result
        SELECT @panel = p.Panel_ID, @rule = v.Rule_Set_ID
          FROM dbo.AllergyPanel p JOIN dbo.AllergyConfigVersion v ON v.Root_ID = p.Rule_Set_Root_ID AND v.Version_Status = N'Approved' AND v.IsDeleted = 0
         WHERE p.CompanyId = @co AND p.Test_ID = @test AND p.Status = 1 AND p.IsDeleted = 0;
    IF @panel IS NULL THROW 58701, 'This test has no active allergy panel with an approved rule set.', 1;

    -- the allergens of this result: the saved ones, or those of the panel at first entry
    DECLARE @r TABLE (Allergen_ID INT PRIMARY KEY, Code NVARCHAR(20), Name NVARCHAR(150), Grp NVARCHAR(20), Ord INT, Txt NVARCHAR(50), Dil DECIMAL(9,3), RevClass NVARCHAR(10), RevNote NVARCHAR(300),
                      Sgn CHAR(1), Num NVARCHAR(50), Val DECIMAL(9,3), Fin DECIMAL(18,3), Cls NVARCHAR(10), Lbl NVARCHAR(100), Col CHAR(7), Pos BIT, Rev BIT DEFAULT 0, RevBy INT, RevAt DATETIME, Changed BIT DEFAULT 0);
    INSERT @r (Allergen_ID, Code, Name, Grp, Ord) SELECT Allergen_ID, Allergen_Code, Allergen_Name, Allergen_Group, Display_Order FROM dbo.LabAllergyResult WHERE SamplecollectionID = @SampleId;
    IF @@ROWCOUNT = 0
        INSERT @r (Allergen_ID, Code, Name, Grp, Ord) SELECT m.Allergen_ID, m.Allergen_Code, m.Allergen_Name, m.Allergen_Group, i.Display_Order
          FROM dbo.AllergyPanelItem i JOIN dbo.AllergyAllergen m ON m.Allergen_ID = i.Allergen_ID WHERE i.Panel_ID = @panel;

    IF ISJSON(@Entries) IS NULL OR ISJSON(@Entries) = 0 THROW 58717, 'The values could not be read.', 1;
    DECLARE @e TABLE (Allergen_ID INT, Txt NVARCHAR(50), Dil NVARCHAR(20), RevClass NVARCHAR(10), RevNote NVARCHAR(300));
    INSERT @e SELECT allergenId, LTRIM(RTRIM(ISNULL(value, N''))), dilution, NULLIF(LTRIM(RTRIM(reviewClass)), N''), NULLIF(LTRIM(RTRIM(reviewNote)), N'')
      FROM OPENJSON(@Entries) WITH (allergenId INT, value NVARCHAR(50), dilution NVARCHAR(20), reviewClass NVARCHAR(10), reviewNote NVARCHAR(300));
    IF (SELECT COUNT(*) FROM @e) <> (SELECT COUNT(*) FROM @r) OR EXISTS (SELECT Allergen_ID FROM @r EXCEPT SELECT Allergen_ID FROM @e)
        THROW 58718, 'The allergens sent do not match the panel. Open the result again.', 1;
    IF EXISTS (SELECT 1 FROM @e WHERE NULLIF(Dil, N'') IS NOT NULL AND ISNULL(TRY_CONVERT(DECIMAL(9,3), Dil), 0) < 1) THROW 58719, 'The dilution factor must be 1 or more.', 1;
    UPDATE r SET Txt = e.Txt, Dil = ISNULL(TRY_CONVERT(DECIMAL(9,3), NULLIF(e.Dil, N'')), 1), RevClass = e.RevClass, RevNote = e.RevNote FROM @r r JOIN @e e ON e.Allergen_ID = r.Allergen_ID;

    -- sign and number apart
    UPDATE @r SET Sgn = CASE WHEN LEFT(Txt, 1) IN ('<', '>') THEN LEFT(Txt, 1) ELSE '=' END,
                  Num = LTRIM(CASE WHEN LEFT(Txt, 1) IN ('<', '>') THEN STUFF(Txt, 1, 1, N'') ELSE Txt END) WHERE Txt <> N'';
    DECLARE @dec TINYINT, @low DECIMAL(9,3), @high DECIMAL(9,3);
    SELECT @dec = Decimals, @low = Lowest_Reportable, @high = Highest_Reportable FROM dbo.AllergyConfigVersion WHERE Rule_Set_ID = @rule;
    SELECT TOP 1 @m = Name + N': enter a number, or < or > and a number.' FROM @r
     WHERE Txt <> N'' AND (Num = N'' OR Num LIKE N'%[^0-9.]%' OR Num LIKE N'%.%.%' OR Num NOT LIKE N'%[0-9]%' OR TRY_CONVERT(DECIMAL(9,3), Num) IS NULL) ORDER BY Ord;
    IF @m IS NOT NULL THROW 58720, @m, 1;
    SELECT TOP 1 @m = CONCAT(Name, N': use at most ', @dec, N' decimals.') FROM @r WHERE CHARINDEX(N'.', Num) > 0 AND LEN(Num) - CHARINDEX(N'.', Num) > @dec ORDER BY Ord;
    IF @m IS NOT NULL THROW 58721, @m, 1;
    UPDATE @r SET Val = CONVERT(DECIMAL(9,3), Num) WHERE Txt <> N'';
    SELECT TOP 1 @m = CASE WHEN Val < @low THEN CONCAT(Name, N': ', Num, N' is below the reportable range. Enter <', FORMAT(@low, '0.###', 'en-US'), N'.')
                           ELSE CONCAT(Name, N': ', Num, N' is above the reportable range. Enter >', FORMAT(@high, '0.###', 'en-US'), N' or the value of a diluted rerun.') END
      FROM @r WHERE Sgn = '=' AND (Val < @low OR Val > @high) ORDER BY Ord;
    IF @m IS NOT NULL THROW 58722, @m, 1;
    UPDATE @r SET Fin = CAST(Val * Dil AS DECIMAL(18,3)) WHERE Txt <> N'';

    -- class, on the server only
    UPDATE r SET Cls = k.Class_Code, Lbl = k.Class_Label, Col = k.Display_Colour, Pos = k.Is_Positive, Rev = k.Needs_Review
      FROM @r r CROSS APPLY dbo.ufn_Lab_AllergyClass(@rule, r.Sgn, r.Fin) k WHERE r.Txt <> N'';
    -- a value that could be more than one class: a person decides and says why
    SELECT TOP 1 @m = Name + N': choose the class and write a note.' FROM @r r
     WHERE Rev = 1 AND (RevClass IS NOT NULL OR RevNote IS NOT NULL)
       AND (RevClass IS NULL OR RevNote IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.AllergyBand b WHERE b.Rule_Set_ID = @rule AND b.Class_Code = r.RevClass)) ORDER BY Ord;
    IF @m IS NOT NULL THROW 58723, @m, 1;
    UPDATE r SET Cls = b.Class_Code, Lbl = b.Label, Col = b.Display_Colour, Pos = b.Is_Positive, RevBy = @UserId, RevAt = @now
      FROM @r r JOIN dbo.AllergyBand b ON b.Rule_Set_ID = @rule AND b.Class_Code = r.RevClass WHERE r.Rev = 1;
    UPDATE @r SET RevNote = NULL WHERE Rev = 0;

    -- what changed since the last save
    UPDATE r SET Changed = CASE WHEN EXISTS (SELECT r.Sgn, r.Val, r.Dil, r.Cls, r.RevNote EXCEPT SELECT x.Value_Sign, x.Measured_Value, x.Dilution_Factor, x.Class_Code, x.Review_Note) THEN 1 ELSE 0 END
      FROM @r r LEFT JOIN dbo.LabAllergyResult x ON x.SamplecollectionID = @SampleId AND x.Allergen_ID = r.Allergen_ID;
    -- an unchanged decision keeps the person who made it
    UPDATE r SET RevBy = x.Reviewed_By, RevAt = x.Reviewed_Date FROM @r r JOIN dbo.LabAllergyResult x ON x.SamplecollectionID = @SampleId AND x.Allergen_ID = r.Allergen_ID
     WHERE r.Rev = 1 AND r.Changed = 0;
    DECLARE @changed BIT = CASE WHEN EXISTS (SELECT 1 FROM @r WHERE Changed = 1)
                                  OR EXISTS (SELECT 1 FROM dbo.LabAllergyReport WHERE SamplecollectionID = @SampleId AND Is_Interim <> @IsInterim) THEN 1 ELSE 0 END;

    IF NOT EXISTS (SELECT 1 FROM @r WHERE Sgn IS NOT NULL) THROW 58724, 'Enter at least one value.', 1;
    IF @StatusId = 3 AND (@changed = 1 OR ISNULL(@st, 0) < 2) THROW 58725, 'Submit the values first, then validate.', 1;
    -- a validated result that changes goes back to Report Entry; an unchanged one keeps its status
    SET @new = CASE WHEN @st = 3 AND @changed = 1 THEN 2 WHEN @changed = 0 AND @st > @StatusId THEN @st ELSE @StatusId END;

    IF @new >= 2 AND @IsInterim = 0 AND EXISTS (SELECT 1 FROM @r WHERE Sgn IS NULL)
    BEGIN
        SELECT @m = CONCAT(COUNT(*), N' value(s) are missing. Enter them or mark the report as Interim.') FROM @r WHERE Sgn IS NULL;
        THROW 58726, @m, 1;
    END
    IF @new >= 2 AND @IsInterim = 1 AND NOT EXISTS (SELECT 1 FROM @r WHERE Sgn IS NULL) THROW 58727, 'Every value is entered: remove the Interim mark.', 1;
    IF @new >= 2 AND @IsInterim = 1 AND @InterimDue IS NULL THROW 58728, 'Enter when the full report is due.', 1;

    IF @StatusId = 3
    BEGIN
        IF EXISTS (SELECT 1 FROM @r WHERE Rev = 1 AND RevBy IS NULL)
        BEGIN
            SELECT TOP 1 @m = Name + N' (' + Txt + N') could be more than one class. Choose the class and write a note first.' FROM @r WHERE Rev = 1 AND RevBy IS NULL ORDER BY Ord;
            THROW 58729, @m, 1;
        END
        DECLARE @ids NVARCHAR(30) = CAST(@SampleId AS NVARCHAR(30));
        EXEC dbo.usp_Iqc_BlockMessage @order, @ids, @m OUTPUT;                 -- a rejected run without corrective action
        IF @m IS NOT NULL THROW 55050, @m, 1;
        SET @m = dbo.ufn_Lab_AllergyQcNotRun(@SampleId);                      -- no run at all
        IF @m IS NOT NULL
        BEGIN
            IF (SELECT TOP 1 AllergyQcNotRun FROM dbo.HospitalSettings WHERE BranchID = @BranchId ORDER BY IsActive DESC, Id) = 'BLOCK' THROW 58730, @m, 1;
            IF @AcceptQcWarning = 0 THROW 58731, @m, 1;                       -- the screen asks "Continue?" and sends @AcceptQcWarning = 1
        END
    END

    -- history of every value that was there before
    INSERT dbo.LabAllergyResultAudit (SamplecollectionID, Allergen_ID, Allergen_Name, Old_Result, New_Result, Old_Status_ID, Reason, ChangedBy, ChangedDate)
    SELECT @SampleId, r.Allergen_ID, r.Name, CONCAT(NULLIF(x.Value_Sign, '='), FORMAT(x.Final_Value, '0.###', 'en-US'), N' (class ' + x.Class_Code + N')'),
           NULLIF(CONCAT(NULLIF(r.Sgn, '='), FORMAT(r.Fin, '0.###', 'en-US'), N' (class ' + r.Cls + N')'), N''), @st, NULLIF(LTRIM(RTRIM(@Reason)), N''), @UserId, @now
      FROM @r r JOIN dbo.LabAllergyResult x ON x.SamplecollectionID = @SampleId AND x.Allergen_ID = r.Allergen_ID WHERE r.Changed = 1 AND x.Value_Sign IS NOT NULL;

    IF @ver IS NULL
        INSERT dbo.LabAllergyReport (SamplecollectionID, LabOrderId, BranchId, Panel_ID, Rule_Set_ID, Is_Interim, Interim_Due_Date, Results_Date, CreatedBy, CreatedDate)
        VALUES (@SampleId, @order, @BranchId, @panel, @rule, @IsInterim, CASE WHEN @IsInterim = 1 THEN @InterimDue END, @now, @UserId, @now);
    ELSE
        UPDATE dbo.LabAllergyReport
           SET Is_Interim = @IsInterim, Interim_Due_Date = CASE WHEN @IsInterim = 1 THEN @InterimDue END, ModifiedBy = @UserId, ModifiedDate = @now,
               Results_Date = CASE WHEN @changed = 1 THEN @now ELSE Results_Date END,
               Qc_Warning_By = CASE WHEN @changed = 1 THEN NULL WHEN @StatusId = 3 AND @m IS NOT NULL THEN @UserId ELSE Qc_Warning_By END,
               Qc_Warning_Date = CASE WHEN @changed = 1 THEN NULL WHEN @StatusId = 3 AND @m IS NOT NULL THEN @now ELSE Qc_Warning_Date END
         WHERE SamplecollectionID = @SampleId;

    UPDATE x SET Value_Sign = r.Sgn, Measured_Value = r.Val, Dilution_Factor = r.Dil, Final_Value = r.Fin, Class_Code = r.Cls, Class_Label = r.Lbl, Display_Colour = r.Col, Is_Positive = r.Pos,
                 Needs_Review = r.Rev, Review_Note = r.RevNote, Reviewed_By = r.RevBy, Reviewed_Date = r.RevAt
      FROM dbo.LabAllergyResult x JOIN @r r ON r.Allergen_ID = x.Allergen_ID WHERE x.SamplecollectionID = @SampleId AND r.Changed = 1;
    INSERT dbo.LabAllergyResult (SamplecollectionID, Allergen_ID, Allergen_Code, Allergen_Name, Allergen_Group, Display_Order, Value_Sign, Measured_Value, Dilution_Factor, Final_Value,
                                 Class_Code, Class_Label, Display_Colour, Is_Positive, Needs_Review, Review_Note, Reviewed_By, Reviewed_Date)
    SELECT @SampleId, Allergen_ID, Code, Name, Grp, Ord, Sgn, Val, Dil, Fin, Cls, Lbl, Col, Pos, Rev, RevNote, RevBy, RevAt FROM @r r
     WHERE NOT EXISTS (SELECT 1 FROM dbo.LabAllergyResult x WHERE x.SamplecollectionID = @SampleId AND x.Allergen_ID = r.Allergen_ID);

    -- the normal lab entry row: a short summary, so the lists, the dashboard and dispatch work as for every test
    DECLARE @sum NVARCHAR(200), @flag VARCHAR(20);
    SELECT @sum = CONCAT(SUM(CASE WHEN Pos = 1 THEN 1 ELSE 0 END), N' of ', COUNT(*), N' positive', CASE WHEN @IsInterim = 1 THEN N' (interim)' END),
           @flag = CASE WHEN SUM(CASE WHEN Pos = 1 THEN 1 ELSE 0 END) > 0 THEN 'Abnormal' ELSE 'Normal' END FROM @r;
    IF @led IS NULL
        INSERT dbo.labentrydetails (SamplecollectionID, LabOrderId, PatientId, InvestigationID, TestValue, AbnormalFlag, ReportStatusId, Reporting_Type, Drafted_Date, Submitted_Date, CreatedBy, CreatedDate, IsActive)
        SELECT @SampleId, @order, o.PatientId, @test, @sum, @flag, @new, N'Allergic', CASE WHEN @new = 1 THEN @now END, CASE WHEN @new = 2 THEN @now END, @UserId, @now, 1
          FROM dbo.LabOrder o WHERE o.LabOrderId = @order;
    ELSE
        UPDATE dbo.labentrydetails
           SET TestValue = @sum, AbnormalFlag = @flag, ReportStatusId = @new, Reporting_Type = N'Allergic', IsActive = 1, ModifiedBy = @UserId, ModifiedDate = @now,
               Drafted_Date   = CASE WHEN @new = 1 THEN @now ELSE Drafted_Date END,
               Submitted_Date = CASE WHEN @new = 1 THEN NULL WHEN @new = 2 AND (@changed = 1 OR ISNULL(@st, 0) < 2) THEN @now ELSE Submitted_Date END,
               Validated_date = CASE WHEN @new < 3 THEN NULL WHEN ISNULL(@st, 0) < 3 THEN @now ELSE Validated_date END,
               RejectionReasonId = NULL, RejectionReason = NULL
         WHERE LabEntryDetailId = @led;
    -- a first level signature does not cover a changed value
    IF @changed = 1 DELETE dbo.LabReportApproval WHERE SamplecollectionID = @SampleId;
    COMMIT;

    -- reagent use, as in usp_LabReporting_SaveEntry: it never stops the result from being saved
    BEGIN TRY
        EXEC dbo.usp_Qc_Consume_Sync @LabOrderId = @order, @UserId = @UserId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK;
        BEGIN TRY INSERT dbo.QcConsumptionLog (LabOrderId, ErrorNumber, ErrorMessage) VALUES (@order, ERROR_NUMBER(), LEFT(ERROR_MESSAGE(), 2000)); END TRY BEGIN CATCH END CATCH
    END CATCH

    SELECT @new AS ReportStatusId, @sum AS Summary, Row_Ver FROM dbo.LabAllergyReport WHERE SamplecollectionID = @SampleId;
END
GO
-- ── 5. approve on the entry screen (branch with Pathologist Approval Required = No) ───────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_LabAllergyReport_Approve @SampleId BIGINT, @BranchId INT, @UserId INT, @RowVer BINARY(8), @Note NVARCHAR(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @UserId IS NULL THROW 58711, 'The user is not known. Sign in again.', 1;
    IF EXISTS (SELECT 1 FROM dbo.HospitalSettings WHERE BranchID = @BranchId AND IsActive = 1 AND PathologistApprovalRequired = 1)
        THROW 58740, 'This branch approves on the Report Approval Dashboard.', 1;
    DECLARE @order INT, @m NVARCHAR(1000), @ids NVARCHAR(30) = CAST(@SampleId AS NVARCHAR(30)), @now DATETIME = GETDATE();
    BEGIN TRAN;
    SELECT @order = Laborderid FROM dbo.SampleCollection WITH (UPDLOCK, HOLDLOCK) WHERE samplecollectionID = @SampleId AND Is_Active = 1 AND Iscancelled = 0 AND CollectionstatusID = 2;
    IF @order IS NULL OR ISNULL(dbo.ufn_Lab_SampleReportingBranch(@SampleId), 0) <> @BranchId THROW 58712, 'The sample is not collected, or it is not at this branch.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.LabAllergyReport WHERE SamplecollectionID = @SampleId AND Row_Ver = @RowVer) THROW 58716, 'Another user has changed this result. Open it again.', 1;
    SET @m = dbo.fn_LabHomeCollectionHold(@order);
    IF @m IS NOT NULL THROW 58714, @m, 1;
    SET @m = dbo.ufn_Lab_AllergyApprovalProblem(@order, @ids);
    IF @m IS NOT NULL THROW 58741, @m, 1;
    EXEC dbo.usp_Iqc_BlockMessage @order, @ids, @m OUTPUT;
    IF @m IS NOT NULL THROW 55050, @m, 1;

    UPDATE dbo.LabAllergyReport SET Pathologist_Note = NULLIF(LTRIM(RTRIM(@Note)), N''), ModifiedBy = @UserId, ModifiedDate = @now WHERE SamplecollectionID = @SampleId;
    UPDATE dbo.labentrydetails SET ReportStatusId = 5, Approved_Date = @now, ModifiedBy = @UserId, ModifiedDate = @now WHERE SamplecollectionID = @SampleId AND IsActive = 1;
    DECLARE @n TABLE (n INT);
    INSERT @n EXEC dbo.usp_Api_LabReport_RecordEntryApproval @LabOrderId = @order, @SamplecollectionIds = @ids, @UserId = @UserId, @BranchId = @BranchId;
    COMMIT;
    SELECT 5 AS ReportStatusId, Row_Ver FROM dbo.LabAllergyReport WHERE SamplecollectionID = @SampleId;
END
GO
-- ── 5. approve on the Report Approval Dashboard: the same allergy checks (the rest is unchanged) ──────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_PathologistDashboard_Approve
    @LabOrderId          INT,
    @SamplecollectionIds NVARCHAR(MAX),
    @UserId              INT,
    @BranchId            INT,
    @Remarks             NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @LabOrderId IS NULL OR @LabOrderId <= 0
    BEGIN RAISERROR('Valid LabOrderId is required.', 16, 1); RETURN; END

    DECLARE @Ids TABLE (Id BIGINT PRIMARY KEY);
    INSERT @Ids (Id)
    SELECT DISTINCT TRY_CAST(LTRIM(RTRIM(value)) AS BIGINT)
    FROM STRING_SPLIT(ISNULL(@SamplecollectionIds, ''), ',')
    WHERE TRY_CAST(LTRIM(RTRIM(value)) AS BIGINT) IS NOT NULL;

    IF NOT EXISTS (SELECT 1 FROM @Ids)
    BEGIN RAISERROR('Select at least one test to approve.', 16, 1); RETURN; END

    -- the caller's own scope decides what may be signed; nothing else is trusted
    SELECT s.* INTO #Can
    FROM dbo.ufn_LabPathologistScope(@UserId, @BranchId) s
    INNER JOIN @Ids i ON i.Id = s.SamplecollectionID
    WHERE s.LabOrderId = @LabOrderId AND s.CanApproveNow = 1;

    IF (SELECT COUNT(1) FROM #Can) <> (SELECT COUNT(1) FROM @Ids)
    BEGIN
        DROP TABLE #Can;
        RAISERROR('One or more selected tests are not awaiting your signature (wrong level, out of your department / category access, or already approved). Refresh and try again.', 16, 1);
        RETURN;
    END

    -- 2252: a parameter whose internal QC is rejected (no corrective action yet) cannot be approved
    DECLARE @IqcMsg NVARCHAR(1000);
    EXEC dbo.usp_Iqc_BlockMessage @LabOrderId, @SamplecollectionIds, @IqcMsg OUTPUT;
    IF @IqcMsg IS NOT NULL BEGIN DROP TABLE #Can; RAISERROR(@IqcMsg, 16, 1); RETURN; END

    -- 2719: allergy samples - unclear values decided, complete or interim, quality control (other tests are not affected)
    DECLARE @AllergyMsg NVARCHAR(400) = dbo.ufn_Lab_AllergyApprovalProblem(@LabOrderId, @SamplecollectionIds);
    IF @AllergyMsg IS NOT NULL BEGIN DROP TABLE #Can; RAISERROR(N'%s', 16, 1, @AllergyMsg); RETURN; END

    DECLARE @Now DATETIME = GETDATE();

    BEGIN TRAN;

    INSERT dbo.LabReportApproval
        (LabOrderId, SamplecollectionID, InvestigationID, Flow_ID, Level_No, TotalLevels, IsFinalLevel, ApprovedBy, ApprovedDate, Remarks, BranchId)
    SELECT @LabOrderId, c.SamplecollectionID, c.InvestigationID, c.Flow_ID, c.NextLevelNo, c.TotalLevels,
           CASE WHEN c.NextLevelNo >= c.TotalLevels THEN 1 ELSE 0 END,
           @UserId, @Now, NULLIF(LTRIM(RTRIM(@Remarks)), ''), @BranchId
    FROM #Can c;

    -- the test becomes Approved only when the LAST level has signed
    UPDATE led
    SET led.ReportStatusId = 5,
        led.Approved_Date  = @Now,
        led.ModifiedBy     = @UserId,
        led.ModifiedDate   = @Now
    FROM dbo.labentrydetails led
    INNER JOIN #Can c ON c.SamplecollectionID = led.SamplecollectionID
    WHERE c.NextLevelNo >= c.TotalLevels
      AND led.IsActive = 1;

    DECLARE @Signed INT = (SELECT COUNT(1) FROM #Can);
    DECLARE @Final  INT = (SELECT COUNT(1) FROM #Can WHERE NextLevelNo >= TotalLevels);

    COMMIT;

    DROP TABLE #Can;

    SELECT @Signed AS SignedCount, @Final AS FinalApprovedCount;
END;
GO
