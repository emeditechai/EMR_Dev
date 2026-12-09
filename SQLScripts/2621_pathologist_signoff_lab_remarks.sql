-- ====================================================================================================
-- Script: 2621_pathologist_signoff_lab_remarks.sql
-- LAB > Pathologist Dashboard (sign-off): the doctor sees the Lab Remarks written on Lab Report Entry.
-- dbo.usp_Api_PathologistDashboard_GetDetail (RS2, one row per test) gains two columns:
--   LabRemarks        - the "Lab Remarks" box of the test / profile on Report Entry, exactly as that page shows it:
--                       the profile's remark (GroupKey PRF_<profile id>), else the test's own (INV_<investigation id>),
--                       else, for an entry saved before 2611, the copy on the result row (labentrydetails.LabRemarks);
--   LabRemarksPrinted - 1 when that remark prints on the lab report ("Print on Report", 2611), 0 = for the lab only.
-- The test's own notes (the "Lab Remarks / Notes" column, labentrydetails.Remarks) were already returned as Remarks.
-- Everything else is unchanged (full definition, replaces 2619's). Safe to re-run. Run after 2611 and 2619.
-- ====================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.LabReportTestRemarks', 'PrintOnReport') IS NULL
    THROW 55121, 'LabReportTestRemarks.PrintOnReport not found - run 2611_lab_remarks_print_on_report.sql first.', 1;
GO
IF COL_LENGTH('dbo.LabReferenceRangeMaster', 'ReferenceRangeType') IS NULL
    THROW 55122, 'LabReferenceRangeMaster.ReferenceRangeType not found - run 2616_lab_reference_range_type.sql first.', 1;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_PathologistDashboard_GetDetail
    @LabOrderId INT,
    @UserId     INT,
    @BranchId   INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT * INTO #S FROM dbo.ufn_LabPathologistScope(@UserId, @BranchId) WHERE LabOrderId = @LabOrderId;

    -- patient gender / age and company: the reference range is matched exactly as on Report Entry (usp_LabReporting_GetDetail)
    DECLARE @PatientGender VARCHAR(20) = NULL, @PatientAge DECIMAL(6,2) = NULL, @CompanyId INT = 1;
    SELECT @PatientGender = p.Gender,
           @CompanyId = ISNULL(bm.CompanyId, 1),
           @PatientAge = CASE WHEN p.DateOfBirth IS NOT NULL THEN
                DATEDIFF(YEAR, p.DateOfBirth, GETDATE())
                - CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, p.DateOfBirth, GETDATE()), p.DateOfBirth) > GETDATE() THEN 1 ELSE 0 END END
      FROM dbo.LabOrder lo
      INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
      LEFT  JOIN dbo.Branchmaster bm ON bm.BranchID = lo.BranchId
     WHERE lo.LabOrderId = @LabOrderId;

    -- RS1: bill / patient header
    SELECT
        lo.LabOrderId, lo.BillNo, lo.TokenNo, lo.IsUrgent,
        lo.OrderDate AS BillingDate, ISNULL(lo.BookingDate, lo.OrderDate) AS BookingDateTime,
        p.PatientCode,
        LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        CASE WHEN p.DateOfBirth IS NOT NULL
             THEN DATEDIFF(YEAR, p.DateOfBirth, GETDATE())
                  - CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, p.DateOfBirth, GETDATE()), p.DateOfBirth) > GETDATE() THEN 1 ELSE 0 END
             END AS Age,
        p.Gender, p.PhoneNumber, p.EmailId,
        CASE WHEN lo.IsB2B = 1 THEN 'B2B' ELSE 'B2C' END AS BillingType,
        CASE WHEN lo.IsB2B = 1 THEN CASE WHEN lo.AgentType = 'F' THEN f.Franchise_Name ELSE corp.Corporate_Name END END AS ClientName,
        (SELECT COUNT(1) FROM #S)                                     AS ScopeTests,
        (SELECT COUNT(1) FROM #S WHERE CanApproveNow = 1)             AS AwaitingMeTests,
        (SELECT COUNT(1) FROM #S WHERE IsApproved = 1)                AS ApprovedTests
    FROM dbo.LabOrder lo
    INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT  JOIN dbo.LabFranchiseMaster f    ON f.Franchise_ID    = lo.B2BAgentID AND lo.AgentType = 'F'
    LEFT  JOIN dbo.CorporateMaster    corp ON corp.Corporate_ID = lo.B2BAgentID AND lo.AgentType = 'C'
    WHERE lo.LabOrderId = @LabOrderId;

    -- RS2: the tests this pathologist may see, with the result and the level state
    SELECT
        s.SamplecollectionID, s.InvestigationID,
        lim.Test_Code AS TestCode, lim.Test_Name AS TestName,
        COALESCE(NULLIF(NULLIF(NULLIF(LTRIM(RTRIM(sc.ProfileName)), ''), N'—'), N'-'),
                 NULLIF(NULLIF(NULLIF(LTRIM(RTRIM(sc.PackageName)), ''), N'—'), N'-'),
                 NULLIF(NULLIF(NULLIF(LTRIM(RTRIM(sc.ProfilePackageName)), ''), N'—'), N'-')) AS GroupName,
        sc.ProfileId,
        ISNULL(d.DeptName, '')        AS DepartmentName,
        ISNULL(c.Category_Name, '')   AS CategoryName,
        sc.BarcodeNo,
        led.TestValue, led.AbnormalFlag, led.Remarks, led.Reporting_Type AS ReportingType,
        -- 2621: the Lab Remarks of Report Entry, as that page shows them: the profile's remark, else the test's own,
        -- else (an entry saved before 2611) the copy on the result row - and whether it prints on the report (2611)
        NULLIF(LTRIM(RTRIM(COALESCE(rem_prof.LabRemarks, rem_inv.LabRemarks, led.LabRemarks))), '') AS LabRemarks,
        CAST(CASE WHEN rem_prof.RemarkId IS NOT NULL THEN ISNULL(rem_prof.PrintOnReport, 0)
                  WHEN rem_inv.RemarkId  IS NOT NULL THEN ISNULL(rem_inv.PrintOnReport, 0)
                  WHEN NULLIF(LTRIM(RTRIM(led.LabRemarks)), '') IS NOT NULL THEN 1   -- remarks saved earlier keep printing
                  ELSE 0 END AS BIT) AS LabRemarksPrinted,
        CASE WHEN ISNULL(ref.ReferenceRangeType, 1) IN (2, 3) THEN NULL ELSE ISNULL(u_unit.Unit_Symbol, u_unit.Unit_Name) END AS UnitName,   -- 2619
        led.Validated_date AS ValidatedDate, led.Approved_Date AS ApprovedDate,
        ISNULL(NULLIF(LTRIM(RTRIM(uv.FullName)), ''), uv.Username) AS ValidatedByName,
        s.ReportStatusId, s.Flow_ID, s.Flow_Name, s.TotalLevels, s.LevelsDone, s.NextLevelNo,
        s.CanApproveNow, s.IsApproved,
        -- Prior result for delta check
        prev.PreviousTestValue,
        prev.PreviousOrderDate,
        prev.PreviousUnitSymbol,
        -- reference range (SQLScripts/2309), formatted as on Report Entry
        CASE
            WHEN ref.ReferenceRangeType = 2 THEN NULLIF(LTRIM(RTRIM(ref.Qualitative_Values)), '')   -- 2619
            WHEN ref.ReferenceRangeType = 3 THEN NULLIF(LTRIM(RTRIM(ref.Impression_Text)), '')      -- 2619
            WHEN ref.Low_Value IS NOT NULL AND ref.High_Value IS NOT NULL AND ref.Low_Value > 0 THEN
                CONCAT(CAST(CAST(ref.Low_Value AS FLOAT) AS VARCHAR(30)), ' – ', CAST(CAST(ref.High_Value AS FLOAT) AS VARCHAR(30)))
            WHEN ISNULL(ref.Low_Value, 0) = 0 AND ref.High_Value IS NOT NULL THEN
                CONCAT('< ', CAST(CAST(ref.High_Value AS FLOAT) AS VARCHAR(30)))
            WHEN ref.Low_Value IS NOT NULL AND ref.High_Value IS NULL THEN
                CONCAT('> ', CAST(CAST(ref.Low_Value AS FLOAT) AS VARCHAR(30)))
        END AS ReferenceRange,
        -- who is expected to sign the next level
        STUFF((SELECT DISTINCT ', ' + ISNULL(NULLIF(LTRIM(RTRIM(un.FullName)), ''), un.Username)
               FROM dbo.LabApprovalFlowLevel l
               JOIN dbo.LabApprovalFlowApprover ap ON ap.Level_ID = l.Level_ID
               JOIN dbo.Users un ON un.Id = ap.UserId
               WHERE l.Flow_ID = s.Flow_ID AND l.Level_No = s.NextLevelNo
               FOR XML PATH('')), 1, 2, '') AS NextLevelApprovers,
        (SELECT l.Level_Title FROM dbo.LabApprovalFlowLevel l
          WHERE l.Flow_ID = s.Flow_ID AND l.Level_No = s.NextLevelNo)  AS NextLevelTitle
    FROM #S s
    INNER JOIN dbo.SampleCollection sc ON sc.samplecollectionID = s.SamplecollectionID
    INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
    LEFT  JOIN dbo.labentrydetails led ON led.SamplecollectionID = s.SamplecollectionID AND led.IsActive = 1
    -- 2621: Lab Remarks saved on Report Entry (same GroupKey scheme: PRF_<profile id> / INV_<investigation id>)
    LEFT  JOIN dbo.LabReportTestRemarks rem_prof ON rem_prof.LabOrderId = sc.Laborderid
                                              AND sc.ProfileId IS NOT NULL
                                              AND rem_prof.GroupKey = 'PRF_' + CAST(sc.ProfileId AS VARCHAR(20))
                                              AND rem_prof.IsActive = 1
    LEFT  JOIN dbo.LabReportTestRemarks rem_inv  ON rem_inv.LabOrderId = sc.Laborderid
                                              AND rem_inv.GroupKey = 'INV_' + CAST(sc.InvestigationID AS VARCHAR(20))
                                              AND rem_inv.IsActive = 1
    LEFT  JOIN dbo.DepartmentMaster d ON d.DeptId = s.DepartmentId
    LEFT  JOIN dbo.LabTestCategoryMaster c ON c.Category_ID = s.CategoryId
    LEFT  JOIN dbo.LabUnitMaster u_unit ON u_unit.Unit_ID = lim.Unit_ID
    LEFT  JOIN dbo.Users uv ON uv.Id = led.ModifiedBy
    OUTER APPLY (
        SELECT TOP 1
            prev_led.TestValue AS PreviousTestValue,
            prev_lo.OrderDate AS PreviousOrderDate,
            COALESCE(NULLIF(prev_u.Unit_Symbol, ''), prev_u.Unit_Name, '') AS PreviousUnitSymbol
        FROM dbo.labentrydetails prev_led
        INNER JOIN dbo.LabOrder prev_lo ON prev_lo.LabOrderId = prev_led.LabOrderId
        LEFT JOIN dbo.LabInvestigationMaster prev_lim ON prev_lim.Test_ID = prev_led.InvestigationID
        LEFT JOIN dbo.LabUnitMaster prev_u ON prev_u.Unit_ID = prev_lim.Unit_ID
        WHERE prev_led.PatientId = sc.PatientID
          AND prev_led.InvestigationID = sc.InvestigationID
          AND prev_led.LabOrderId != @LabOrderId
          AND prev_led.IsActive = 1
          AND prev_led.TestValue IS NOT NULL
          AND LTRIM(RTRIM(prev_led.TestValue)) <> ''
        ORDER BY prev_lo.OrderDate DESC, prev_led.LabEntryDetailId DESC
    ) prev
    OUTER APPLY (
        SELECT TOP 1 r.Low_Value, r.High_Value, r.ReferenceRangeType, r.Qualitative_Values, r.Impression_Text   -- 2619
        FROM dbo.LabReferenceRangeMaster r
        WHERE r.Test_ID = sc.InvestigationID
          AND r.IsDeleted = 0
          AND r.Status = 1
          AND (r.CompanyId = @CompanyId OR r.CompanyId = 1)
          AND r.Effective_From <= CAST(GETDATE() AS DATE)
          AND (r.Effective_To IS NULL OR r.Effective_To >= CAST(GETDATE() AS DATE))
          AND (
              (@PatientAge IS NULL)
              OR (r.Age_Unit = 'Years' AND @PatientAge >= r.Age_From AND @PatientAge <= r.Age_To)
              OR (r.Age_Unit = 'Months' AND (@PatientAge * 12.0) >= r.Age_From AND (@PatientAge * 12.0) <= r.Age_To)
              OR (r.Age_Unit = 'Days' AND (@PatientAge * 365.25) >= r.Age_From AND (@PatientAge * 365.25) <= r.Age_To)
              OR r.Is_Common_For_All = 1
          )
          AND (r.Is_Common_For_All = 1 OR r.Gender = 'All' OR LOWER(r.Gender) = LOWER(ISNULL(@PatientGender, '')))
        ORDER BY
          CASE WHEN LOWER(r.Gender) = LOWER(ISNULL(@PatientGender, '')) THEN 1 ELSE 2 END ASC,
          CASE WHEN r.Is_Common_For_All = 0 THEN 1 ELSE 2 END ASC,
          r.RefRange_ID DESC
    ) ref
    ORDER BY ISNULL(d.DeptName, ''), COALESCE(sc.ProfileName, ''), lim.Test_Name;

    -- RS3: the sign-off history of this bill (every level already signed)
    SELECT a.SamplecollectionID, a.Level_No, a.TotalLevels, a.IsFinalLevel,
           a.ApprovedDate, a.Remarks,
           ISNULL(NULLIF(LTRIM(RTRIM(ua.FullName)), ''), ua.Username) AS ApprovedByName,
           lim.Test_Name AS TestName,
           (SELECT l.Level_Title FROM dbo.LabApprovalFlowLevel l
             WHERE l.Flow_ID = a.Flow_ID AND l.Level_No = a.Level_No) AS LevelTitle
    FROM dbo.LabReportApproval a
    INNER JOIN dbo.SampleCollection sc ON sc.samplecollectionID = a.SamplecollectionID
    INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
    LEFT  JOIN dbo.Users ua ON ua.Id = a.ApprovedBy
    WHERE a.LabOrderId = @LabOrderId
    ORDER BY a.ApprovedDate DESC, a.Level_No DESC;

    DROP TABLE #S;
END;
GO

PRINT '2621: Pathologist Dashboard sign-off shows the Lab Remarks of Report Entry.';
GO
