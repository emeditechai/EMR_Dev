-- ============================================================================================================
-- 2618: Investigation Master - "Dengue NS1 Antigen & IgM/IgG" becomes a profile of its three tests.
--   The old test was set up as one Numeric result (with a range of 11 - 22 mg/dL, removed by 2617) on an EDTA
--   sample under Clinical Biochemistry - a qualitative serology test cannot carry a numeric reference range.
--   It now works like CBC / LFT: billing the test (same name, same price) brings its three member tests to sample
--   collection and result entry, each reported against its own normal value:
--       Dengue NS1 Antigen   Negative (normal) / Positive (abnormal)
--       Dengue IgM Antibody  Negative (normal) / Positive (abnormal)
--       Dengue IgG Antibody  Negative (normal) / Positive (abnormal)
--   The test moves to the category, sub-category, department and sample type of the member tests (Microbiology &
--   Serology, Serum), as the members of a profile are placed under the profile's department.
--   Done only where the test is still a single Numeric test, has no active reference range and all three member
--   tests exist (2550 adds them); results already entered on the old test are not changed.
--   Settings at the top of the run:
--     @OnlyCompanyId  NULL = every active company; a CompanyId = only that company.
--     @PreviewOnly    1 = change nothing, only list what would change; 0 = apply.
-- Needs 2550 and 2617. Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

-- ════════ SETTINGS ════════
DECLARE @OnlyCompanyId INT = NULL;   -- NULL = every active company; e.g. 3 = only company 3
DECLARE @PreviewOnly   BIT = 0;      -- 1 = preview only (nothing is changed); 0 = apply
-- ══════════════════════════

DECLARE @Combo NVARCHAR(200) = N'Dengue NS1 Antigen & IgM/IgG';
DECLARE @M TABLE (Seq INT PRIMARY KEY, Name NVARCHAR(200));
INSERT @M VALUES (1, N'Dengue NS1 Antigen'), (2, N'Dengue IgM Antibody'), (3, N'Dengue IgG Antibody');

DECLARE @Log TABLE (Seq INT IDENTITY, CompanyId INT, Test_ID INT, Result NVARCHAR(400));
DECLARE @W NVARCHAR(20) = CASE WHEN @PreviewOnly = 1 THEN N'Would ' ELSE N'' END;

BEGIN TRAN;

DECLARE @co INT, @tid INT, @first INT, @pid INT, @found INT;
DECLARE cc CURSOR LOCAL FAST_FORWARD FOR
    SELECT CompanyId FROM dbo.CompanyMaster WHERE IsActive = 1 AND (@OnlyCompanyId IS NULL OR CompanyId = @OnlyCompanyId) ORDER BY CompanyId;
OPEN cc; FETCH NEXT FROM cc INTO @co;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @tid = (SELECT TOP 1 Test_ID FROM dbo.LabInvestigationMaster
                WHERE CompanyId = @co AND IsDeleted = 0 AND LTRIM(RTRIM(Test_Name)) = @Combo ORDER BY Test_ID);

    DECLARE @Mem TABLE (Seq INT PRIMARY KEY, Test_ID INT);
    DELETE @Mem;
    INSERT @Mem SELECT m.Seq, x.Test_ID FROM @M m
    CROSS APPLY (SELECT TOP 1 Test_ID FROM dbo.LabInvestigationMaster i
                 WHERE i.CompanyId = @co AND i.IsDeleted = 0 AND i.Reporting_Type = 'Select' AND ISNULL(i.Is_Profile_Test, 0) = 0
                   AND LTRIM(RTRIM(i.Test_Name)) = m.Name ORDER BY i.Test_ID) x;
    SET @found = (SELECT COUNT(*) FROM @Mem);
    SET @first = (SELECT Test_ID FROM @Mem WHERE Seq = 1);

    IF @tid IS NULL
        INSERT @Log VALUES (@co, NULL, N'No "' + @Combo + N'" test - nothing to do');
    ELSE IF EXISTS (SELECT 1 FROM dbo.LabInvestigationProfileHeader WHERE Test_ID = @tid AND IsDeleted = 0)
        INSERT @Log VALUES (@co, @tid, N'Already a profile - nothing to do');
    ELSE IF EXISTS (SELECT 1 FROM dbo.LabInvestigationMaster WHERE Test_ID = @tid AND (ISNULL(Is_Profile_Test, 0) = 1 OR Reporting_Type <> 'Numeric'))
        INSERT @Log VALUES (@co, @tid, N'Skipped: the test was changed by hand (not a single Numeric test)');
    ELSE IF EXISTS (SELECT 1 FROM dbo.LabReferenceRangeMaster WHERE Test_ID = @tid AND IsDeleted = 0)
        INSERT @Log VALUES (@co, @tid, N'Skipped: the test has a reference range of its own (run 2617 first, or it was set by hand)');
    ELSE IF @found < 3
        INSERT @Log VALUES (@co, @tid, N'Skipped: only ' + CAST(@found AS NVARCHAR(2)) + N' of the 3 member tests exist (run 2550 first)');
    ELSE
    BEGIN
        -- the test: a profile, placed where its member tests are
        UPDATE i SET Is_Profile_Test = 1, Unit_ID = NULL,
               Category_ID = m.Category_ID, SubCategory_ID = m.SubCategory_ID, Department_ID = m.Department_ID,
               Sample_Type_ID = m.Sample_Type_ID, ModifiedDate = GETDATE()
        FROM dbo.LabInvestigationMaster i
        CROSS JOIN (SELECT Category_ID, SubCategory_ID, Department_ID, Sample_Type_ID FROM dbo.LabInvestigationMaster WHERE Test_ID = @first) m
        WHERE i.Test_ID = @tid;

        INSERT dbo.LabInvestigationProfileHeader (CompanyId, Profile_Code, Profile_Name, Profile_Type, Test_ID, MRP, Discount_Pct,
               Applicable_Gender, Profile_TAT_Hours, Profile_NABL_Accredited, Report_Print_Sequence, Status, IsDeleted, CreatedDate)
        SELECT @co,
               'PRF' + RIGHT('0000' + CAST(ISNULL((SELECT MAX(TRY_CAST(RIGHT(Profile_Code, 4) AS INT)) FROM dbo.LabInvestigationProfileHeader WITH (UPDLOCK, HOLDLOCK) WHERE Profile_Code LIKE 'PRF%'), 0) + 1 AS VARCHAR(10)), 4),
               i.Test_Name, 1, i.Test_ID, ISNULL(i.MRP, 0), 0,
               'All', ISNULL(i.TAT_Hours, 24), 0,
               ISNULL((SELECT MAX(Report_Print_Sequence) FROM dbo.LabInvestigationProfileHeader WHERE CompanyId = @co AND IsDeleted = 0), 0) + 1,
               1, 0, GETDATE()
        FROM dbo.LabInvestigationMaster i WHERE i.Test_ID = @tid;
        SET @pid = SCOPE_IDENTITY();

        INSERT dbo.LabInvestigationProfileDetail (Profile_ID, Test_ID, Sequence, IsDeleted, CreatedDate)
        SELECT @pid, Test_ID, Seq, 0, GETDATE() FROM @Mem;

        INSERT @Log VALUES (@co, @tid, @W + N'make it a profile of Dengue NS1 Antigen / IgM / IgG (Test_IDs '
               + (SELECT STRING_AGG(CAST(Test_ID AS NVARCHAR(10)), N', ') WITHIN GROUP (ORDER BY Seq) FROM @Mem)
               + N'), under Microbiology & Serology, Serum');
    END

    FETCH NEXT FROM cc INTO @co;
END
CLOSE cc; DEALLOCATE cc;

IF @PreviewOnly = 1 ROLLBACK TRAN; ELSE COMMIT TRAN;

SELECT CompanyId, Test_ID, Result FROM @Log ORDER BY Seq;
PRINT CASE WHEN @PreviewOnly = 1 THEN 'Script 2618 preview: nothing was changed.' ELSE 'Script 2618 applied: Dengue NS1 Antigen & IgM/IgG is a profile.' END;
GO
