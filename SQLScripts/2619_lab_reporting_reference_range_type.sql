-- ============================================================================================================
-- 2619: Lab Report Entry follows the Reference Range Type (SQLScripts 2616) of each test's matched range.
--   1 Quantitative (every range saved before 2616): the result is a number with Min / Max, H / L, Critical / Panic -
--     exactly as before.
--   2 Qualitative: the result is chosen from a dropdown of the range's Qualitative_Values (comma separated); the
--     reference printed is those values; no H / L flag is worked out.
--   3 Impression: the result is chosen from a dropdown of the range's Impression_Text (comma separated); the reference
--     printed is that text; no H / L flag is worked out.
--   Select (picklist) and Text tests that are not part of a Microbiology (Template) profile had no entry page: they
--   are now reported on Lab Report Entry and printed on the Lab report (Select from its Lab Parameter Options when it
--   has no Qualitative / Impression range, Text as a written report) - ufn_Lab_ReportingTypeKey routes them to the
--   Numeric (Lab) report for every reporting procedure (entry, lists, status, dispatch, sign-off, print).
--   Objects:
--     ufn_Lab_ReportingTypeKey                 select / text outside a Microbiology profile -> 'numeric'
--     usp_LabReporting_GetDetail               + ReferenceRangeType, QualitativeValues, ImpressionText; reference
--                                              text and flag by type; a qualitative / impression row shows only the
--                                              range's own unit
--     usp_Api_PathologistDashboard_GetDetail   reference text by type
--   Results already saved are not changed. Needs 2616. Re-runnable.
-- ============================================================================================================
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET NOCOUNT ON;
GO

CREATE OR ALTER FUNCTION dbo.ufn_Lab_ReportingTypeKey (@ReportingType NVARCHAR(50), @ProfileId INT)
RETURNS NVARCHAR(50)
AS
BEGIN
    -- lower-case key compared with LOWER(@ReportingType) by the reporting procedures
    RETURN CASE
        WHEN @ProfileId IS NOT NULL AND EXISTS (
                SELECT 1
                FROM dbo.LabInvestigationProfileHeader ph
                INNER JOIN dbo.LabInvestigationMaster plim ON plim.Test_ID = ph.Test_ID
                WHERE ph.Profile_ID = @ProfileId
                  AND LOWER(LTRIM(RTRIM(plim.Reporting_Type))) = N'template')
            THEN N'template'
        -- 2619: Select (picklist) and Text tests outside a Microbiology profile are reported on Lab Report Entry
        WHEN LOWER(LTRIM(RTRIM(ISNULL(@ReportingType, N'Numeric')))) IN (N'select', N'text')
            THEN N'numeric'
        ELSE LOWER(LTRIM(RTRIM(ISNULL(@ReportingType, N'Numeric'))))
    END;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_LabReporting_GetDetail
    @LabOrderId    INT,
    @BranchId      INT = NULL,     -- NULL = every sample of the order; otherwise only this branch's samples
    @ReportingType NVARCHAR(50) = 'Numeric' -- NULL = all; 'Numeric' / 'Image' / 'Template' = only that type (see ufn_Lab_ReportingTypeKey)
AS
BEGIN
    SET NOCOUNT ON;

    -- Check if any sample was transferred for this order
    DECLARE @IsTransferred BIT = 0;
    DECLARE @SourceBranchId INT = NULL;
    DECLARE @SourceBranchName NVARCHAR(150) = NULL;
    DECLARE @TransferredDate DATETIME = NULL;
    DECLARE @TransferRemarks NVARCHAR(500) = NULL;
    DECLARE @IsReceived BIT = 0;
    DECLARE @ReceivedDate DATETIME = NULL;

    SELECT TOP 1
        @IsTransferred = 1,
        @SourceBranchId = sc.SourceBranchID,
        @SourceBranchName = bm.BranchName,
        @TransferredDate = sc.TransferredDate,
        @TransferRemarks = sc.TransferRemarks,
        @IsReceived = ISNULL(sc.IsReceived, 0),
        @ReceivedDate = sc.ReceivedDate
    FROM dbo.SampleCollection sc
    LEFT JOIN dbo.Branchmaster bm ON bm.BranchID = sc.SourceBranchID
    WHERE sc.Laborderid = @LabOrderId 
      AND sc.IsTransferred = 1
      AND (@BranchId IS NULL
           OR (sc.TargetBranchID = @BranchId AND ISNULL(sc.IsReceived, 0) = 1));

    -- Patient Demographic variables for reference range and delta check matching
    DECLARE @PatientId INT = NULL;
    DECLARE @PatientGender VARCHAR(20) = NULL;
    DECLARE @PatientAge DECIMAL(6,2) = NULL;
    DECLARE @CompanyId INT = 1;

    SELECT 
        @PatientId = lo.PatientId,
        @PatientGender = p.Gender,
        @CompanyId = ISNULL(bm.CompanyId, 1),
        @PatientAge = CASE 
            WHEN p.DateOfBirth IS NOT NULL THEN 
                DATEDIFF(YEAR, p.DateOfBirth, GETDATE()) - 
                CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, p.DateOfBirth, GETDATE()), p.DateOfBirth) > GETDATE() THEN 1 ELSE 0 END
            ELSE NULL 
        END
    FROM dbo.LabOrder lo
    INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT JOIN dbo.Branchmaster bm ON bm.BranchID = lo.BranchId
    WHERE lo.LabOrderId = @LabOrderId;

    -- Compute Overall Order Status based on entered test results / template html
    DECLARE @OverallStatusId INT = 0;
    DECLARE @OverallStatusCode VARCHAR(30) = 'PENDING';
    DECLARE @OverallStatusName NVARCHAR(100) = 'Pending Entry';
    DECLARE @OverallBadgeClass NVARCHAR(200) = 'bg-secondary-subtle text-secondary border border-secondary-subtle';
    DECLARE @DraftedDate DATETIME = NULL;
    DECLARE @SubmittedDate DATETIME = NULL;
    DECLARE @ValidatedDate DATETIME = NULL;
    DECLARE @ApprovedDate DATETIME = NULL;

    DECLARE @TotalItems INT = 0;
    DECLARE @FilledItems INT = 0;
    DECLARE @MinStatusId INT = 0;
    DECLARE @MaxStatusId INT = 0;

    SELECT 
        @TotalItems = COUNT(*),
        @FilledItems = COUNT(CASE WHEN sc.CollectionstatusID = 2 AND (LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> '' OR LTRIM(RTRIM(ISNULL(led.Template_Html, ''))) <> '') THEN 1 ELSE NULL END),
        @MinStatusId = ISNULL(MIN(CASE WHEN sc.CollectionstatusID = 2 AND (LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> '' OR LTRIM(RTRIM(ISNULL(led.Template_Html, ''))) <> '') THEN ISNULL(led.ReportStatusId, 0) ELSE 0 END), 0),
        @MaxStatusId = ISNULL(MAX(CASE WHEN sc.CollectionstatusID = 2 AND (LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> '' OR LTRIM(RTRIM(ISNULL(led.Template_Html, ''))) <> '') THEN ISNULL(led.ReportStatusId, 0) ELSE 0 END), 0),
        @DraftedDate = MAX(CASE WHEN sc.CollectionstatusID = 2 AND (LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> '' OR LTRIM(RTRIM(ISNULL(led.Template_Html, ''))) <> '') THEN led.Drafted_Date ELSE NULL END),
        @SubmittedDate = MAX(CASE WHEN sc.CollectionstatusID = 2 AND (LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> '' OR LTRIM(RTRIM(ISNULL(led.Template_Html, ''))) <> '') THEN led.Submitted_Date ELSE NULL END),
        @ValidatedDate = MAX(CASE WHEN sc.CollectionstatusID = 2 AND (LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> '' OR LTRIM(RTRIM(ISNULL(led.Template_Html, ''))) <> '') THEN led.Validated_date ELSE NULL END),
        @ApprovedDate = MAX(CASE WHEN sc.CollectionstatusID = 2 AND (LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> '' OR LTRIM(RTRIM(ISNULL(led.Template_Html, ''))) <> '') THEN led.Approved_Date ELSE NULL END)
    FROM dbo.SampleCollection sc
    INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
    LEFT JOIN dbo.labentrydetails led ON led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1
    WHERE sc.Laborderid = @LabOrderId
      AND sc.Is_Active = 1 AND ISNULL(sc.Iscancelled, 0) = 0
      AND sc.CollectionstatusID IN (2, 3, 4)
      AND ISNULL(sc.IsoutSource, 0) = 0
      AND (@ReportingType IS NULL OR dbo.ufn_Lab_ReportingTypeKey(lim.Reporting_Type, sc.ProfileId) = LOWER(LTRIM(RTRIM(@ReportingType))))
      AND (@BranchId IS NULL
           OR (ISNULL(sc.IsTransferred, 0) = 0 AND sc.BranchID = @BranchId)
           OR (sc.IsTransferred = 1 AND sc.TargetBranchID = @BranchId AND ISNULL(sc.IsReceived, 0) = 1)
           OR (sc.IsTransferred = 1 AND sc.SourceBranchID = @BranchId
               AND EXISTS (SELECT 1 FROM dbo.labentrydetails l_ap
                           WHERE l_ap.SamplecollectionID = sc.samplecollectionID
                             AND l_ap.IsActive = 1 AND l_ap.ReportStatusId = 5)));

    IF @FilledItems > 0
    BEGIN
        SET @OverallStatusId = @MaxStatusId;
    END
    ELSE
    BEGIN
        SET @OverallStatusId = 0; -- Pending Entry
    END

    IF @OverallStatusId > 0
    BEGIN
        SELECT 
            @OverallStatusCode = StatusCode,
            @OverallStatusName = StatusName,
            @OverallBadgeClass = BadgeClass
        FROM dbo.Reportentrystatus
        WHERE ReportStatusId = @OverallStatusId;
    END

    -- RS 1: Order and Patient Header Details
    SELECT 
        lo.LabOrderId,
        lo.BranchId,
        ISNULL(bm.BranchName, 'Main Branch') AS BranchName,
        lo.PatientId,
        p.PatientCode,
        LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        @PatientAge AS Age,
        p.Gender, lo.LmpDate /* 2453 */,
        p.PhoneNumber,
        p.EmailId,
        p.Address,
        lo.OrderDate,
        lo.BookingDate AS BookingDateTime,
        lo.BillNo,
        lo.TokenNo,
        lo.IsUrgent,
        ISNULL(lo.CollectionType, 'Lab') AS CollectionType,
        lo.PhlebotomistId,
        phleb.FullName AS PhlebotomistName,
        ISNULL(lo.RefDoctorId, lo.ReferralDoctorId) AS ReferralDoctorId,
        COALESCE(NULLIF(LTRIM(RTRIM(ISNULL(rdoc.NamePrefix + ' ', '') + rdoc.FullName)), ''), NULLIF(LTRIM(RTRIM(ISNULL(rd.Salutation, '') + ' ' + ISNULL(rd.DoctorName, ''))), '')) AS ReferralDoctorName,
        ISNULL(ph.PaymentStatus, 'U') AS PaymentStatus,
        ISNULL(ph.TotalPaid, 0.00) AS TotalPaid,
        ISNULL(ph.BalanceDue, lo.TotalAmount) AS BalanceDue,
        lo.TotalAmount,
        CAST(ISNULL(lo.IsB2B, 0) AS BIT) AS IsB2B,
        -- Transfer information
        ISNULL(@IsTransferred, 0) AS IsTransferred,
        @SourceBranchId AS SourceBranchId,
        @SourceBranchName AS SourceBranchName,
        @TransferredDate AS TransferredDate,
        @TransferRemarks AS TransferRemarks,
        ISNULL(@IsReceived, 0) AS IsReceived,
        @ReceivedDate AS ReceivedDate,
        -- Overall Report Status Information
        @OverallStatusId AS ReportStatusId,
        @OverallStatusCode AS StatusCode,
        @OverallStatusName AS ReportStatusName,
        @OverallBadgeClass AS ReportBadgeClass,
        @DraftedDate AS DraftedDate,
        @SubmittedDate AS SubmittedDate,
        @ValidatedDate AS ValidatedDate,
        @ApprovedDate AS ApprovedDate
    FROM dbo.LabOrder lo
    INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT JOIN dbo.Branchmaster bm ON bm.BranchID = lo.BranchId
    LEFT JOIN dbo.Users phleb ON phleb.Id = lo.PhlebotomistId
    LEFT JOIN dbo.ReferralDoctorMaster rd ON rd.ReferralDoctorId = lo.ReferralDoctorId
    LEFT JOIN dbo.DoctorMaster rdoc ON rdoc.DoctorId = lo.RefDoctorId
    LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    WHERE lo.LabOrderId = @LabOrderId;

    -- RS 2: Eligible Investigation Items for this Order
    SELECT 
        sc.samplecollectionID,
        sc.Laborderid,
        sc.InvestigationID,
        lim.Test_Code AS TestCode,
        lim.Test_Name AS TestName,
        sc.DepartmentID,
        ISNULL(ldm.DeptName, '') AS DepartmentName,
        COALESCE(NULLIF(m_ref.Method_Name, ''), NULLIF(m_inv.Method_Name, ''), '') AS MethodName,
        lim.Sample_Type_ID AS SampleTypeId,
        ISNULL(stm.Sample_Name, 'Standard Sample') AS SampleTypeName,
        ISNULL(NULLIF(stm.Container_Type, ''), 'Standard Tube') AS ContainerType,
        CASE WHEN ISNULL(ref.ReferenceRangeType, 1) IN (2, 3) THEN ISNULL(NULLIF(ref.UnitSymbol, ''), '')   -- 2619: qualitative / impression: the range's own unit only
             ELSE COALESCE(NULLIF(ref.UnitSymbol, ''), NULLIF(u_inv.Unit_Symbol, ''), u_inv.Unit_Name, '') END AS UnitName,
        ISNULL(lim.Reporting_Type, 'Numeric') AS ReportingType,
        sc.BarcodeNo,
        sc.Samplecollectiondate,
        sc.Samplecollectiontime,
        sc.ProfileId,
        sc.ProfileName,
        sc.PackageId,
        sc.PackageName,
        COALESCE(sc.ProfileName, sc.PackageName, sc.ProfilePackageName, '—') AS ProfilePackageName,
        ISNULL(sc.CollectionstatusID, 2) AS CollectionstatusID,
        ISNULL(scs.StatusName, 'Collected') AS SampleCollectionStatus,
        ISNULL(scs.StatusCode, 'COLLECTED') AS SampleCollectionStatusCode,
        sc.RejectionReasonId,
        sc.RejectionReason,
        led.LabEntryDetailId,
        CASE WHEN sc.CollectionstatusID IN (3, 4) THEN NULL ELSE led.TestValue END AS TestValue,
        led.Template_Html AS TemplateHtml,
        COALESCE(NULLIF(led.Remarks, ''), ref.Special_Remarks, '') AS Remarks,
        ref.Special_Remarks AS SpecialRemarks,
        COALESCE(rem_prof.LabRemarks, rem_inv.LabRemarks, led.LabRemarks, '') AS GroupLabRemarks,

        -- Reference Range Values
        ref.RefRange_ID AS RefRangeId,
        -- 2619: Reference Range Type of the matched range (1 Quantitative, 2 Qualitative, 3 Impression) and its answers
        ISNULL(ref.ReferenceRangeType, 1) AS ReferenceRangeType,
        ref.Qualitative_Values AS QualitativeValues,
        ref.Impression_Text AS ImpressionText,
        ref.Low_Value AS LowValue,
        ref.High_Value AS HighValue,
        CASE WHEN ref.Tier IN ('Critical Value', 'Panic Value') THEN ref.Tier END AS RangeTier,
        CASE WHEN ref.Tier IN ('Critical Value', 'Panic Value') THEN ref.Low_Threshold END AS LowThreshold,
        CASE WHEN ref.Tier IN ('Critical Value', 'Panic Value') THEN ref.High_Threshold END AS HighThreshold,
        CASE 
            WHEN ref.ReferenceRangeType = 2 THEN ISNULL(NULLIF(LTRIM(RTRIM(ref.Qualitative_Values)), ''), '—')   -- 2619
            WHEN ref.ReferenceRangeType = 3 THEN ISNULL(NULLIF(LTRIM(RTRIM(ref.Impression_Text)), ''), '—')      -- 2619
            WHEN ref.Low_Value IS NOT NULL AND ref.High_Value IS NOT NULL AND ref.Low_Value > 0 THEN
                CONCAT(
                    CAST(CAST(ref.Low_Value AS FLOAT) AS VARCHAR(30)), 
                    ' — ', 
                    CAST(CAST(ref.High_Value AS FLOAT) AS VARCHAR(30))
                )
            WHEN ref.Low_Value = 0 AND ref.High_Value IS NOT NULL THEN
                CONCAT('< ', CAST(CAST(ref.High_Value AS FLOAT) AS VARCHAR(30)))
            WHEN ref.Low_Value IS NULL AND ref.High_Value IS NOT NULL THEN
                CONCAT('< ', CAST(CAST(ref.High_Value AS FLOAT) AS VARCHAR(30)))
            WHEN ref.Low_Value IS NOT NULL AND ref.High_Value IS NULL THEN
                CONCAT('> ', CAST(CAST(ref.Low_Value AS FLOAT) AS VARCHAR(30)))
            ELSE '—'
        END AS ReferenceRange,
        -- AbnormalFlag
        CASE 
            WHEN sc.CollectionstatusID IN (3, 4) THEN NULL
            ELSE COALESCE(led.AbnormalFlag, 
                CASE 
                    WHEN ISNULL(ref.ReferenceRangeType, 1) <> 1 THEN NULL   -- 2619: a qualitative / impression answer has no H / L
                    WHEN ISNUMERIC(led.TestValue) = 1 AND ref.Tier IN ('Critical Value', 'Panic Value')
                         AND ((ref.Low_Threshold IS NOT NULL AND CAST(led.TestValue AS DECIMAL(18,4)) < ref.Low_Threshold)
                           OR (ref.High_Threshold IS NOT NULL AND CAST(led.TestValue AS DECIMAL(18,4)) > ref.High_Threshold))
                         THEN CASE ref.Tier WHEN 'Panic Value' THEN 'Panic' ELSE 'Critical' END
                    WHEN ISNUMERIC(led.TestValue) = 1 AND ref.Low_Value IS NOT NULL AND CAST(led.TestValue AS DECIMAL(18,4)) < ref.Low_Value THEN 'L'
                    WHEN ISNUMERIC(led.TestValue) = 1 AND ref.High_Value IS NOT NULL AND CAST(led.TestValue AS DECIMAL(18,4)) > ref.High_Value THEN 'H'
                    WHEN ISNUMERIC(led.TestValue) = 1 AND (ref.Low_Value IS NOT NULL OR ref.High_Value IS NOT NULL) THEN 'Normal'
                    ELSE NULL
                END
            )
        END AS AbnormalFlag,
        ISNULL(lim.TAT_Hours, 24) AS TATHours,
        prev.PreviousTestValue,
        prev.PreviousOrderDate,
        prev.PreviousUnitSymbol,
        -- Status Details: Strictly guard empty results
        CASE 
            WHEN sc.CollectionstatusID IN (3, 4) THEN 0
            WHEN LTRIM(RTRIM(ISNULL(led.TestValue, ''))) = '' AND LTRIM(RTRIM(ISNULL(led.Template_Html, ''))) = '' THEN 0
            ELSE ISNULL(led.ReportStatusId, 0)
        END AS ReportStatusId,
        CASE 
            WHEN sc.CollectionstatusID IN (3, 4) THEN 'Pending Entry'
            WHEN LTRIM(RTRIM(ISNULL(led.TestValue, ''))) = '' AND LTRIM(RTRIM(ISNULL(led.Template_Html, ''))) = '' THEN 'Pending Entry'
            ELSE ISNULL(res.StatusName, 'Pending Entry')
        END AS ReportStatusName,
        CASE 
            WHEN sc.CollectionstatusID IN (3, 4) THEN 'bg-secondary-subtle text-secondary border border-secondary-subtle'
            WHEN LTRIM(RTRIM(ISNULL(led.TestValue, ''))) = '' AND LTRIM(RTRIM(ISNULL(led.Template_Html, ''))) = '' THEN 'bg-secondary-subtle text-secondary border border-secondary-subtle'
            ELSE ISNULL(res.BadgeClass, 'bg-secondary-subtle text-secondary border border-secondary-subtle')
        END AS ReportBadgeClass,
        CASE WHEN sc.CollectionstatusID = 2 AND (LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> '' OR LTRIM(RTRIM(ISNULL(led.Template_Html, ''))) <> '') THEN led.Drafted_Date ELSE NULL END AS DraftedDate,
        CASE WHEN sc.CollectionstatusID = 2 AND (LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> '' OR LTRIM(RTRIM(ISNULL(led.Template_Html, ''))) <> '') THEN led.Submitted_Date ELSE NULL END AS SubmittedDate,
        CASE WHEN sc.CollectionstatusID = 2 AND (LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> '' OR LTRIM(RTRIM(ISNULL(led.Template_Html, ''))) <> '') THEN led.Validated_date ELSE NULL END AS ValidatedDate,
        CASE WHEN sc.CollectionstatusID = 2 AND (LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> '' OR LTRIM(RTRIM(ISNULL(led.Template_Html, ''))) <> '') THEN led.Approved_Date ELSE NULL END AS ApprovedDate,
        led.ModifiedDate AS LastSavedDate,
        -- Sample transfer fields
        ISNULL(sc.IsTransferred, 0) AS IsTransferred,
        sc.SourceBranchID           AS SourceBranchId,
        srcB.BranchName             AS SourceBranchName,
        sc.TargetBranchID           AS TargetBranchId,
        CAST(CASE WHEN @BranchId IS NOT NULL
                   AND sc.IsTransferred = 1
                   AND sc.SourceBranchID = @BranchId
                   AND ISNULL(sc.TargetBranchID, 0) <> @BranchId
                  THEN 1 ELSE 0 END AS BIT) AS IsReadOnlyForBranch,
        tgtB.BranchName             AS TargetBranchName,
        sc.TransferredDate,
        sc.TransferRemarks,
        ISNULL(sc.IsReceived, 0)    AS IsReceived,
        sc.ReceivedDate,
        sc.ReceiveRemarks
    FROM dbo.SampleCollection sc
    INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
    LEFT JOIN dbo.DepartmentMaster ldm ON ldm.DeptId = sc.DepartmentID
    LEFT JOIN dbo.LabTestMethodMaster m_inv ON m_inv.Method_ID = lim.Method_ID
    LEFT JOIN dbo.LabSampleTypeMaster stm ON stm.Sample_Type_ID = lim.Sample_Type_ID
    LEFT JOIN dbo.LabUnitMaster u_inv ON u_inv.Unit_ID = lim.Unit_ID
    LEFT JOIN dbo.Branchmaster srcB ON srcB.BranchID = sc.SourceBranchID
    LEFT JOIN dbo.Branchmaster tgtB ON tgtB.BranchID = sc.TargetBranchID
    LEFT JOIN dbo.labentrydetails led ON led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1
    LEFT JOIN dbo.Reportentrystatus res ON res.ReportStatusId = led.ReportStatusId
    LEFT JOIN dbo.SampleCollectionStatus scs ON scs.StatusID = sc.CollectionstatusID

    -- Join Group-level remarks if saved
    LEFT JOIN dbo.LabReportTestRemarks rem_prof ON rem_prof.LabOrderId = sc.Laborderid 
                                                AND rem_prof.GroupKey = 'PRF_' + CAST(sc.ProfileId AS VARCHAR(20))
                                                AND sc.ProfileId IS NOT NULL
                                                AND rem_prof.IsActive = 1
    LEFT JOIN dbo.LabReportTestRemarks rem_inv ON rem_inv.LabOrderId = sc.Laborderid 
                                              AND rem_inv.GroupKey = 'INV_' + CAST(sc.InvestigationID AS VARCHAR(20))
                                              AND rem_inv.IsActive = 1

    -- Match best Reference Range for patient's Gender & Age
    OUTER APPLY (
        SELECT TOP 1 
            r.RefRange_ID,
            r.Method_ID AS RefMethodId,
            r.Unit_ID,
            r.Low_Value,
            r.High_Value,
            r.Special_Remarks,
            r.Tier,
            r.Low_Threshold,
            r.High_Threshold,
            r.Age_From,
            r.Age_To,
            r.Gender AS RangeGender,
            r.ReferenceRangeType,                  -- 2619
            r.Qualitative_Values,
            r.Impression_Text,
            u.Unit_Name,
            COALESCE(NULLIF(u.Unit_Symbol, ''), u.Unit_Name, '') AS UnitSymbol
        FROM dbo.LabReferenceRangeMaster r
        LEFT JOIN dbo.LabUnitMaster u ON u.Unit_ID = r.Unit_ID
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
          AND (
              r.Is_Common_For_All = 1
              OR r.Gender = 'All'
              OR LOWER(r.Gender) = LOWER(ISNULL(@PatientGender, ''))
          )
        ORDER BY 
          CASE WHEN LOWER(r.Gender) = LOWER(ISNULL(@PatientGender, '')) THEN 1 ELSE 2 END ASC,
          CASE WHEN r.Is_Common_For_All = 0 THEN 1 ELSE 2 END ASC,
          r.RefRange_ID DESC
    ) ref

    LEFT JOIN dbo.LabTestMethodMaster m_ref ON m_ref.Method_ID = ref.RefMethodId

    -- Previous Historical Result for Delta Check
    OUTER APPLY (
        SELECT TOP 1 
            prev_led.TestValue AS PreviousTestValue,
            prev_lo.OrderDate AS PreviousOrderDate,
            COALESCE(NULLIF(prev_u.Unit_Symbol, ''), prev_u.Unit_Name, '') AS PreviousUnitSymbol
        FROM dbo.labentrydetails prev_led
        INNER JOIN dbo.LabOrder prev_lo ON prev_lo.LabOrderId = prev_led.LabOrderId
        LEFT JOIN dbo.LabInvestigationMaster prev_lim ON prev_lim.Test_ID = prev_led.InvestigationID
        LEFT JOIN dbo.LabUnitMaster prev_u ON prev_u.Unit_ID = prev_lim.Unit_ID
        WHERE prev_led.PatientId = @PatientId
          AND prev_led.InvestigationID = sc.InvestigationID
          AND prev_led.LabOrderId != @LabOrderId
          AND prev_led.IsActive = 1
          AND prev_led.TestValue IS NOT NULL
          AND LTRIM(RTRIM(prev_led.TestValue)) <> ''
        ORDER BY prev_lo.OrderDate DESC, prev_led.LabEntryDetailId DESC
    ) prev

    WHERE sc.Laborderid = @LabOrderId
      AND sc.Is_Active = 1 AND ISNULL(sc.Iscancelled, 0) = 0
      AND sc.CollectionstatusID IN (2, 3, 4)
      AND ISNULL(sc.IsoutSource, 0) = 0
      AND (@ReportingType IS NULL OR dbo.ufn_Lab_ReportingTypeKey(lim.Reporting_Type, sc.ProfileId) = LOWER(LTRIM(RTRIM(@ReportingType))))
      AND (@BranchId IS NULL
           OR (ISNULL(sc.IsTransferred, 0) = 0 AND sc.BranchID = @BranchId)
           OR (sc.IsTransferred = 1 AND sc.TargetBranchID = @BranchId AND ISNULL(sc.IsReceived, 0) = 1)
           OR (sc.IsTransferred = 1 AND sc.SourceBranchID = @BranchId
               AND EXISTS (SELECT 1 FROM dbo.labentrydetails l_ap
                           WHERE l_ap.SamplecollectionID = sc.samplecollectionID
                             AND l_ap.IsActive = 1 AND l_ap.ReportStatusId = 5)))
    ORDER BY sc.samplecollectionID ASC;

    -- RS 3: Header-Level Lab Remarks
    SELECT 
        GroupKey,
        HeaderName,
        ProfileId,
        InvestigationId,
        LabRemarks,
        PrintOnReport                       -- 2611: printed on the lab report
    FROM dbo.LabReportTestRemarks
    WHERE LabOrderId = @LabOrderId AND IsActive = 1;
END;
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

PRINT '2619: Lab Report Entry follows the Reference Range Type.';
GO
