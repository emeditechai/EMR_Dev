-- ====================================================================================================
-- Script: 2612_lab_report_dispatch_print_per_report.sql
-- LAB > Lab Report Dispatch: the Action menu shows a separate Report Print link for each report of the bill
-- (Numeric = Lab Report, Microbiology Report, Image / Descriptive Report) instead of the "Choose Report to Print" popup.
-- dbo.usp_LabReportDispatch_GetDashboard: the bill list (RS2) also returns, per bill, the validated / approved tests of
-- each report (NumericValidatedTests, NumericApprovedTests, TemplateValidatedTests, TemplateApprovedTests,
-- ImageValidatedTests, ImageApprovedTests) and OtherPrintTests (a reporting type without a print format).
-- Full definition = the live one (2090 + 2158 + 2259) plus these columns; every other column, card and filter unchanged.
-- Safe to re-run. Run after 2259 (and 2179 for dbo.ufn_Lab_ReportingTypeKey).
-- ====================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID('dbo.ufn_Lab_ReportingTypeKey') IS NULL
    THROW 55113, 'dbo.ufn_Lab_ReportingTypeKey not found - run 2179_lab_reporting_template_type.sql first.', 1;
GO

CREATE OR ALTER PROCEDURE dbo.usp_LabReportDispatch_GetDashboard
    @BranchId       INT,
    @FromDate       DATETIME      = NULL,
    @ToDate         DATETIME      = NULL,
    @DateBasis      VARCHAR(20)   = 'BillingDate',
    @Search         NVARCHAR(100) = NULL,
    @DispatchStatus VARCHAR(20)   = 'ALL',
    @ClientType     VARCHAR(10)   = 'ALL',
    -- 2259: only the bills created by this user (a franchise login's own bills); NULL = every bill
    @CreatedBy      INT           = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @FromDate IS NULL SET @FromDate = CAST(CAST(GETDATE() AS DATE) AS DATETIME);
    IF @ToDate   IS NULL SET @ToDate   = DATEADD(SECOND, 86399, CAST(CAST(GETDATE() AS DATE) AS DATETIME));
    ELSE IF CAST(@ToDate AS TIME) = '00:00:00'
        SET @ToDate = DATEADD(SECOND, 86399, CAST(CAST(@ToDate AS DATE) AS DATETIME));

    SET @DateBasis      = UPPER(LTRIM(RTRIM(ISNULL(@DateBasis, 'BILLINGDATE'))));
    SET @DispatchStatus = UPPER(LTRIM(RTRIM(ISNULL(@DispatchStatus, 'ALL'))));
    SET @ClientType     = UPPER(LTRIM(RTRIM(ISNULL(@ClientType, 'ALL'))));
    SET @Search         = NULLIF(LTRIM(RTRIM(@Search)), '');

    -- ── per-order test aggregates ───────────────────────────────────────────
    SELECT
        lo.LabOrderId,
        COUNT(sc.samplecollectionID)                                                                     AS TotalTests,
        SUM(CASE WHEN sc.CollectionstatusID = 2 THEN 1 ELSE 0 END)                                       AS CollectedTests,
        SUM(CASE WHEN sc.CollectionstatusID IN (3, 4) THEN 1 ELSE 0 END)                                 AS RecollectTests,
        SUM(CASE WHEN sc.CollectionstatusID = 2 AND LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> ''
                  AND led.ReportStatusId IN (1, 2, 3, 5) THEN 1 ELSE 0 END)                              AS EnteredTests,
        SUM(CASE WHEN sc.CollectionstatusID = 2 AND LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> ''
                  AND led.ReportStatusId = 3 THEN 1 ELSE 0 END)                                          AS ValidatedTests,
        SUM(CASE WHEN sc.CollectionstatusID = 2 AND LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> ''
                  AND led.ReportStatusId = 5 THEN 1 ELSE 0 END)                                          AS ApprovedTests,
        SUM(CASE WHEN sc.CollectionstatusID = 2 AND LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> ''
                  AND ISNULL(led.AbnormalFlag, '') = 'Critical' THEN 1 ELSE 0 END)                       AS CriticalTests,
        MAX(CASE WHEN led.ReportStatusId = 5 THEN led.Approved_Date END)                                 AS LastApprovedDate
    INTO #Agg
    FROM dbo.LabOrder lo
    INNER JOIN dbo.SampleCollection sc
            ON sc.Laborderid = lo.LabOrderId
           AND sc.Is_Active = 1
           AND sc.Iscancelled = 0
           AND ISNULL(sc.IsoutSource, 0) = 0
    LEFT JOIN dbo.labentrydetails led
           ON led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1
    WHERE lo.BranchId = @BranchId
      AND lo.IsActive = 1
    GROUP BY lo.LabOrderId;

    -- ── print log (final report printed after the last approval) ────────────
    SELECT
        lo.LabOrderId,
        COUNT(a.Id)          AS PrintCount,
        MAX(a.CreatedDate)   AS LastPrintedDate
    INTO #Prints
    FROM #Agg ag
    INNER JOIN dbo.LabOrder lo ON lo.LabOrderId = ag.LabOrderId
    INNER JOIN dbo.AuditLogs a ON a.ModuleCode = 'LAB'
                              AND a.ActionName = 'LAB.ReportPrinted'
                              AND a.ReferenceNo = lo.BillNo
    GROUP BY lo.LabOrderId;

    -- ── one row per bill ────────────────────────────────────────────────────
    SELECT
        lo.LabOrderId,
        lo.BillNo,
        lo.TokenNo,
        lo.IsUrgent,
        lo.OrderDate                                             AS BillingDate,
        ISNULL(lo.BookingDate, lo.OrderDate)                     AS BookingDateTime,
        p.PatientId,
        p.PatientCode,
        LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        CASE WHEN p.DateOfBirth IS NOT NULL
             THEN DATEDIFF(YEAR, p.DateOfBirth, GETDATE())
                  - CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, p.DateOfBirth, GETDATE()), p.DateOfBirth) > GETDATE() THEN 1 ELSE 0 END
             END                                                 AS Age,
        p.Gender,
        p.PhoneNumber,
        CASE WHEN lo.IsB2B = 1 THEN 'B2B' ELSE 'B2C' END         AS BillingType,
        CASE WHEN lo.IsB2B = 1 THEN CASE lo.AgentType WHEN 'F' THEN 'FRANCHISE' ELSE 'COMPANY' END END AS ClientType,
        CASE WHEN lo.IsB2B = 1 THEN CASE WHEN lo.AgentType = 'F' THEN f.Franchise_Code ELSE corp.Corporate_Code END END AS ClientCode,
        CASE WHEN lo.IsB2B = 1 THEN CASE WHEN lo.AgentType = 'F' THEN f.Franchise_Name ELSE corp.Corporate_Name END END AS ClientName,
        ISNULL(ph.PaymentStatus, 'U')                            AS PaymentStatus,
        ISNULL(ph.BalanceDue, lo.TotalAmount)                    AS BalanceDue,
        lo.TotalAmount,
        CASE WHEN lo.IsB2B = 1 AND lo.AgentType = 'F' THEN ISNULL(fc.Credit_Facility_Type, 1)
             WHEN lo.IsB2B = 1 AND lo.AgentType = 'C' THEN 2 END AS CreditFacilityType,
        CASE WHEN lo.IsB2B = 1 AND lo.AgentType = 'F' THEN
                 CASE ISNULL(fc.Credit_Facility_Type, 1)
                     WHEN 1 THEN 'Prepaid (Wallet)'
                     WHEN 2 THEN 'Postpaid (Credit)'
                     WHEN 3 THEN 'Hybrid'
                     ELSE 'Prepaid (Wallet)'
                 END
             WHEN lo.IsB2B = 1 AND lo.AgentType = 'C' THEN 'Postpaid (Credit)'
        END AS CreditFacilityTypeName,
        ag.TotalTests, ag.CollectedTests, ag.RecollectTests,
        ag.EnteredTests, ag.ValidatedTests, ag.ApprovedTests, ag.CriticalTests,
        ag.LastApprovedDate                                      AS ApprovedDate,
        CASE
            WHEN ag.TotalTests > 0 AND ag.ApprovedTests = ag.TotalTests THEN 'READY'
            WHEN ag.ApprovedTests > 0                                    THEN 'PARTIAL'
            WHEN ag.ValidatedTests > 0                                   THEN 'AWAITING'
            WHEN ag.EnteredTests > 0                                     THEN 'INPROGRESS'
            ELSE 'NOTSTARTED'
        END                                                      AS DispatchStatus,
        CAST(CASE WHEN ag.ValidatedTests + ag.ApprovedTests > 0 THEN 1 ELSE 0 END AS BIT) AS CanPrint,
        ISNULL(pr.PrintCount, 0)                                 AS PrintCount,
        pr.LastPrintedDate,
        CAST(CASE WHEN ag.TotalTests > 0 AND ag.ApprovedTests = ag.TotalTests
                   AND pr.LastPrintedDate IS NOT NULL AND pr.LastPrintedDate >= ag.LastApprovedDate
                  THEN 1 ELSE 0 END AS BIT)                      AS PrintedAfterApproval,
        CASE WHEN ag.TotalTests > 0 AND ag.ApprovedTests = ag.TotalTests AND ag.LastApprovedDate IS NOT NULL
             THEN DATEDIFF(MINUTE, ISNULL(lo.BookingDate, lo.OrderDate), ag.LastApprovedDate) END AS TatMinutes
    INTO #Bills
    FROM #Agg ag
    INNER JOIN dbo.LabOrder lo     ON lo.LabOrderId = ag.LabOrderId
    INNER JOIN dbo.PatientMaster p ON p.PatientId   = lo.PatientId
    LEFT  JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    LEFT  JOIN dbo.LabFranchiseMaster f    ON f.Franchise_ID    = lo.B2BAgentID AND lo.AgentType = 'F'
    LEFT  JOIN dbo.CorporateMaster    corp ON corp.Corporate_ID = lo.B2BAgentID AND lo.AgentType = 'C'
    LEFT  JOIN dbo.LabFranchiseCreditLimitMaster fc ON fc.Franchise_ID = f.Franchise_ID AND lo.AgentType = 'F'
    LEFT  JOIN #Prints pr ON pr.LabOrderId = lo.LabOrderId
    WHERE (
            (@DateBasis <> 'APPROVEDDATE' AND lo.OrderDate BETWEEN @FromDate AND @ToDate)
         OR (@DateBasis  = 'APPROVEDDATE' AND ag.LastApprovedDate BETWEEN @FromDate AND @ToDate)
          )
      AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND lo.IsB2B = 1) OR (@ClientType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0))
      AND (@CreatedBy IS NULL OR lo.CreatedBy = @CreatedBy OR (lo.AgentType = 'F' AND lo.B2BAgentID = (SELECT u.ReferenceUserID FROM dbo.Users u WHERE u.Id = @CreatedBy AND u.User_Type = 'F')))
      AND (
            @Search IS NULL
         OR lo.BillNo      LIKE '%' + @Search + '%'
         OR lo.TokenNo     LIKE '%' + @Search + '%'
         OR p.PatientCode  LIKE '%' + @Search + '%'
         OR p.PhoneNumber  LIKE '%' + @Search + '%'
         OR p.FirstName    LIKE '%' + @Search + '%'
         OR p.LastName     LIKE '%' + @Search + '%'
         OR (ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, '')) LIKE '%' + @Search + '%'
         OR f.Franchise_Name  LIKE '%' + @Search + '%' OR f.Franchise_Code  LIKE '%' + @Search + '%'
         OR corp.Corporate_Name LIKE '%' + @Search + '%' OR corp.Corporate_Code LIKE '%' + @Search + '%'
          );

    -- ── RS1: summary cards ──────────────────────────────────────────────────
    SELECT
        COUNT(1)                                                                                   AS TotalBills,
        ISNULL(SUM(CASE WHEN DispatchStatus = 'READY'      THEN 1 ELSE 0 END), 0)                             AS ReadyBills,
        ISNULL(SUM(CASE WHEN DispatchStatus = 'PARTIAL'    THEN 1 ELSE 0 END), 0)                             AS PartialBills,
        ISNULL(SUM(CASE WHEN DispatchStatus = 'AWAITING'   THEN 1 ELSE 0 END), 0)                             AS AwaitingBills,
        ISNULL(SUM(CASE WHEN DispatchStatus IN ('INPROGRESS', 'NOTSTARTED') THEN 1 ELSE 0 END), 0)            AS InProgressBills,
        ISNULL(SUM(CASE WHEN PrintedAfterApproval = 1      THEN 1 ELSE 0 END), 0)                             AS PrintedBills,
        ISNULL(SUM(CASE WHEN DispatchStatus = 'READY' AND PrintedAfterApproval = 0 THEN 1 ELSE 0 END), 0)     AS NotPrintedBills,
        ISNULL(SUM(CASE WHEN DispatchStatus = 'READY' AND PrintedAfterApproval = 0 AND BalanceDue > 0 THEN 1 ELSE 0 END), 0) AS ReadyPaymentDueBills,
        ISNULL(SUM(CASE WHEN IsUrgent = 1 AND DispatchStatus <> 'READY' THEN 1 ELSE 0 END), 0)                AS UrgentPendingBills,
        ISNULL(SUM(CASE WHEN CriticalTests > 0 THEN 1 ELSE 0 END), 0)                                         AS CriticalBills,
        ISNULL(SUM(CASE WHEN BillingType = 'B2B' THEN 1 ELSE 0 END), 0)                                       AS B2BBills,
        ISNULL(SUM(CASE WHEN BillingType = 'B2C' THEN 1 ELSE 0 END), 0)                                       AS B2CBills,
        ISNULL(SUM(ISNULL(TotalTests, 0)), 0)                                                                 AS TotalTests,
        ISNULL(SUM(ISNULL(ApprovedTests, 0)), 0)                                                              AS ApprovedTests,
        ISNULL(SUM(ISNULL(ValidatedTests, 0)), 0)                                                             AS ValidatedTests,
        CAST(AVG(CASE WHEN TatMinutes IS NOT NULL AND TatMinutes >= 0 THEN TatMinutes * 1.0 END) AS DECIMAL(12,1)) AS AvgTatMinutes
    FROM #Bills;

    -- ── 2612: what each report of the bill can print ──────────────────────────
    -- The Action menu shows one Report Print link per report: Numeric (Lab Report PDF), Template (Microbiology
    -- Report PDF) and Image (Image / Descriptive Report page). A test counts for its report the way the report
    -- itself picks it (usp_LabReporting_GetDetail: ufn_Lab_ReportingTypeKey; a profile with a Template test prints
    -- as Microbiology) and prints once it is validated (3) or approved (5) with a result - the rule of CanPrint.
    -- Worked out for the listed bills only.
    SELECT
        b.LabOrderId,
        SUM(CASE WHEN t.TypeKey = N'numeric'  AND led.ReportStatusId = 3 THEN 1 ELSE 0 END) AS NumericValidatedTests,
        SUM(CASE WHEN t.TypeKey = N'numeric'  AND led.ReportStatusId = 5 THEN 1 ELSE 0 END) AS NumericApprovedTests,
        SUM(CASE WHEN t.TypeKey = N'template' AND led.ReportStatusId = 3 THEN 1 ELSE 0 END) AS TemplateValidatedTests,
        SUM(CASE WHEN t.TypeKey = N'template' AND led.ReportStatusId = 5 THEN 1 ELSE 0 END) AS TemplateApprovedTests,
        SUM(CASE WHEN t.TypeKey = N'image'    AND led.ReportStatusId = 3 THEN 1 ELSE 0 END) AS ImageValidatedTests,
        SUM(CASE WHEN t.TypeKey = N'image'    AND led.ReportStatusId = 5 THEN 1 ELSE 0 END) AS ImageApprovedTests,
        SUM(CASE WHEN t.TypeKey NOT IN (N'numeric', N'template', N'image') THEN 1 ELSE 0 END) AS OtherPrintTests
    INTO #Types
    FROM #Bills b
    INNER JOIN dbo.SampleCollection sc
            ON sc.Laborderid = b.LabOrderId
           AND sc.Is_Active = 1
           AND ISNULL(sc.Iscancelled, 0) = 0
           AND ISNULL(sc.IsoutSource, 0) = 0
           AND sc.CollectionstatusID = 2
    INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
    INNER JOIN dbo.labentrydetails led
            ON led.SamplecollectionID = sc.samplecollectionID
           AND led.IsActive = 1
           AND led.ReportStatusId IN (3, 5)
           AND LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> ''
    CROSS APPLY (SELECT dbo.ufn_Lab_ReportingTypeKey(lim.Reporting_Type, sc.ProfileId) AS TypeKey) t
    GROUP BY b.LabOrderId;

    -- ── RS2: the bill list ──────────────────────────────────────────────────
    SELECT
        b.*,
        ISNULL(t.NumericValidatedTests, 0)  AS NumericValidatedTests,
        ISNULL(t.NumericApprovedTests, 0)   AS NumericApprovedTests,
        ISNULL(t.TemplateValidatedTests, 0) AS TemplateValidatedTests,
        ISNULL(t.TemplateApprovedTests, 0)  AS TemplateApprovedTests,
        ISNULL(t.ImageValidatedTests, 0)    AS ImageValidatedTests,
        ISNULL(t.ImageApprovedTests, 0)     AS ImageApprovedTests,
        ISNULL(t.OtherPrintTests, 0)        AS OtherPrintTests
    FROM #Bills b
    LEFT JOIN #Types t ON t.LabOrderId = b.LabOrderId
    WHERE @DispatchStatus = 'ALL'
       OR (@DispatchStatus IN ('READY', 'PARTIAL', 'AWAITING') AND b.DispatchStatus = @DispatchStatus)
       OR (@DispatchStatus = 'INPROGRESS' AND b.DispatchStatus IN ('INPROGRESS', 'NOTSTARTED'))
       OR (@DispatchStatus = 'NOTSTARTED' AND b.DispatchStatus = 'NOTSTARTED')
       OR (@DispatchStatus = 'PRINTED'    AND b.PrintedAfterApproval = 1)
       OR (@DispatchStatus = 'NOTPRINTED' AND b.DispatchStatus = 'READY' AND b.PrintedAfterApproval = 0)
    ORDER BY
        b.IsUrgent DESC,
        CASE WHEN @DateBasis = 'APPROVEDDATE' THEN b.ApprovedDate ELSE b.BillingDate END DESC,
        b.LabOrderId DESC;

    DROP TABLE #Types;
    DROP TABLE #Bills;
    DROP TABLE #Prints;
    DROP TABLE #Agg;
END;
GO
