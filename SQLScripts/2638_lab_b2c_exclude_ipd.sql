-- ============================================================================================================
-- 2638 IPD LAB bills are not LAB counter (B2C / B2B) bills (2026-12-11)
--   An IPD LAB / radiology order (LabOrder.IsIPD = 1, SQLScripts/2637) is ordered and printed on the IPD Patient page and
--   charged to the IP bill. It is left out of the LAB billing screens and the LAB billing / revenue reports, where it used
--   to count as a B2C bill:
--     Lab order list, Modify Bill (list + open), bill search / cancellation list, LAB dashboard, Lab Report Dispatch,
--     and the LAB reports B2C Collection Register, Billing Register, Discount Register, Outstanding Dues, Cancellation &
--     Refund, Revenue Trend, Test Revenue, Monthly Growth, Owner MIS, Ref. Doctor Billing, Marketing Business, Patient
--     Orders, Patient Analytics, Doctor IP Business.
--   Each reads dbo.LabOrder as (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) - the only change (61 references in
--   21 procedures, patched from the live definitions). The LAB work screens (sample collection, worksheets, result
--   entry, approval) keep the IPD orders; Lab / Image / Microbiology Reporting have the IPD filter (2637).
--   Not changed: the daily collection register and cashier closing (payments - an IPD LAB bill has none).
-- Run after 2637. Applied on Dev_EMR.
-- ============================================================================================================
SET NOCOUNT ON;
GO
IF COL_LENGTH('dbo.LabOrder', 'IsIPD') IS NULL THROW 51501, 'Run SQLScripts/2637 first (LabOrder.IsIPD).', 1;
GO

-- usp_LabOrder_GetPagedList: 2 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_LabOrder_GetPagedList
    @BranchId INT = NULL,
    @FromDate DATE = NULL,
    @ToDate DATE = NULL,
    @Search NVARCHAR(100) = NULL,
    @PageNumber INT = 1,
    @PageSize INT = 10,
    @IsB2B BIT = NULL,
    -- which date the From / To range applies to: 'B' = booking date (falls back to the order date), 'C' = bill /
    -- created date; NULL = the order date, as before (B2B list and every other caller unchanged)
    @DateType CHAR(1) = NULL,
    -- 2233: payment / cancellation filter of the order list: NULL = all; DUE = nothing received yet; PARTIAL = part
    -- received; PAID = fully covered; PCAN = some tests cancelled; FCAN = the whole bill cancelled
    @PaymentFilter VARCHAR(10) = NULL,
    -- 2234: B2B order list - partner type ('F' franchise / 'C' company) and one partner of that type; NULL = all
    @AgentType VARCHAR(5) = NULL,
    @AgentId INT = NULL,
    -- 2258: only the bills created by this user (a franchise login's own bills); NULL = everyone's
    @CreatedBy INT = NULL,
    @BookingOnly BIT = 0                 -- 2609: 1 = only bills with Booking enabled (LabOrder.IsBookingRequired)
AS
BEGIN
    SET NOCOUNT ON;
    SET ANSI_NULLS ON;
    SET QUOTED_IDENTIFIER ON;

    IF @FromDate IS NULL SET @FromDate = CAST(GETDATE() AS DATE);
    IF @ToDate IS NULL SET @ToDate = CAST(GETDATE() AS DATE);
    IF @PageNumber < 1 SET @PageNumber = 1;
    IF @PageSize < 1 SET @PageSize = 10;

    -- Stats
    SELECT
        COUNT(1) AS TotalOrders,
        ISNULL(SUM(o.TotalAmount + ISNULL(o.MiscAmount, 0) + ISNULL(o.MiscGstAmount, 0)), 0.00) AS TotalAmount,
        ISNULL(SUM(CASE
            WHEN o.IsB2B = 1 AND ISNULL(ph.TotalPaid, 0) >= ISNULL(o.B2BTotal, o.TotalAmount) THEN 1
            WHEN ISNULL(o.IsB2B, 0) = 0 AND ph.PaymentStatus = 'P' THEN 1
            ELSE 0
        END), 0) AS PaidCount,
        ISNULL(SUM(CASE
            WHEN o.IsB2B = 1 AND ISNULL(ph.TotalPaid, 0) < ISNULL(o.B2BTotal, o.TotalAmount) THEN 1
            WHEN ISNULL(o.IsB2B, 0) = 0 AND ISNULL(ph.PaymentStatus, 'U') <> 'P' THEN 1
            ELSE 0
        END), 0) AS UnpaidCount,
        ISNULL(SUM(CASE WHEN o.IsB2B = 1 THEN ISNULL(o.B2BTotal, 0.00) ELSE 0.00 END), 0.00) AS B2BTotalAmount
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) o
    LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = o.LabOrderId AND ph.IsActive = 1
    WHERE (@BranchId IS NULL OR @BranchId = 0 OR o.BranchId = @BranchId)
      AND CAST(CASE @DateType WHEN 'B' THEN ISNULL(o.BookingDate, o.OrderDate) WHEN 'C' THEN o.CreatedDate ELSE o.OrderDate END AS DATE) BETWEEN @FromDate AND @ToDate
      AND (@IsB2B IS NULL OR (@IsB2B = 1 AND o.IsB2B = 1) OR (@IsB2B = 0 AND ISNULL(o.IsB2B, 0) = 0))
      AND (@AgentType IS NULL OR o.AgentType = @AgentType)
      AND (@AgentId IS NULL OR o.B2BAgentID = @AgentId)
      AND (@CreatedBy IS NULL OR o.CreatedBy = @CreatedBy OR (o.AgentType = 'F' AND o.B2BAgentID = (SELECT u.ReferenceUserID FROM dbo.Users u WHERE u.Id = @CreatedBy AND u.User_Type = 'F')))
      AND (ISNULL(@BookingOnly, 0) = 0 OR ISNULL(o.IsBookingRequired, 0) = 1)
      AND (@PaymentFilter IS NULL
           OR (@PaymentFilter = 'FCAN' AND ISNULL(o.IsActive, 0) = 0)
           OR (@PaymentFilter = 'PCAN' AND ISNULL(o.IsActive, 0) = 1
               AND EXISTS (SELECT 1 FROM dbo.LabOrderItem xi WHERE xi.LabOrderId = o.LabOrderId AND ISNULL(xi.IsActive, 0) = 0))
           OR (@PaymentFilter IN ('DUE', 'PARTIAL', 'PAID') AND ISNULL(o.IsActive, 0) = 1
               AND (CASE WHEN o.IsB2B = 1 AND ISNULL(ph.TotalPaid, 0) >= ISNULL(o.B2BTotal, o.TotalAmount) THEN 'P'
                         WHEN o.IsB2B = 1 AND ISNULL(ph.TotalPaid, 0) > 0 THEN 'R'
                         WHEN o.IsB2B = 1 THEN 'U'
                         ELSE ISNULL(ph.PaymentStatus, 'U') END)
                   = CASE @PaymentFilter WHEN 'DUE' THEN 'U' WHEN 'PARTIAL' THEN 'R' ELSE 'P' END))
      AND (
          @Search IS NULL
          OR o.BillNo LIKE '%' + @Search + '%'
          OR o.TokenNo LIKE '%' + @Search + '%' OR o.BookingNo LIKE '%' + @Search + '%'
          OR EXISTS (
              SELECT 1 FROM dbo.PatientMaster p
              WHERE p.PatientId = o.PatientId
                AND (p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%' OR p.PhoneNumber LIKE '%' + @Search + '%' OR p.PatientCode LIKE '%' + @Search + '%')
          )
      );

    -- Paged Items
    WITH PagedOrders AS (
        SELECT
            o.LabOrderId,
            o.PatientId,
            o.BranchId,
            o.OrderDate,
            o.BillNo,
            o.TokenNo,
            o.BookingNo,                                         -- 2384
            CAST(ISNULL(o.IsBookingRequired, 0) AS BIT) AS IsBookingRequired,
            o.TotalAmount,
            o.CollectionType,
            o.PhlebotomistId,
            o.IsUrgent,
            phleb.FullName AS PhlebotomistName,
            o.BookingDate,
            o.IsActive,
            o.CreatedDate,
            o.CreatedBy,
            o.IsB2B,
            o.B2BAgentID,
            o.AgentType,
            o.B2BTotal,
            CASE
                WHEN o.AgentType = 'F' THEN f.Franchise_Name
                WHEN o.AgentType = 'C' THEN corp.Corporate_Name
                ELSE NULL
            END AS AgentName,
            CASE
                WHEN o.AgentType = 'F' THEN f.Franchise_Code
                WHEN o.AgentType = 'C' THEN corp.Corporate_Code
                ELSE NULL
            END AS AgentCode,
            p.PatientCode,
            LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.MiddleName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
            p.PhoneNumber,
            p.Gender,
            CASE
                WHEN p.DateOfBirth IS NOT NULL THEN DATEDIFF(YEAR, p.DateOfBirth, GETDATE())
                ELSE NULL
            END AS Age,
            ph.PaymentHeaderId,
            CASE
                WHEN o.IsB2B = 1 AND ISNULL(ph.TotalPaid, 0) >= ISNULL(o.B2BTotal, o.TotalAmount) THEN 'P'
                WHEN o.IsB2B = 1 AND ISNULL(ph.TotalPaid, 0) > 0 THEN 'R'
                WHEN o.IsB2B = 1 THEN 'U'
                ELSE ISNULL(ph.PaymentStatus, 'U')
            END AS PaymentStatus,
            ISNULL(ph.TotalPaid, 0.00) AS TotalPaid,
            CASE
                WHEN o.IsB2B = 1 THEN
                    CASE WHEN ISNULL(o.B2BTotal, o.TotalAmount) - ISNULL(ph.TotalPaid, 0.00) < 0 THEN 0.00
                         ELSE ISNULL(o.B2BTotal, o.TotalAmount) - ISNULL(ph.TotalPaid, 0.00) END
                ELSE ISNULL(ph.BalanceDue, o.TotalAmount)
            END AS BalanceDue,
            ISNULL(NULLIF(u.FullName, ''), u.Username) AS CreatedByName,
            u.Username AS CreatedByUsername,
            (
                SELECT COUNT(1)
                FROM dbo.LabOrderItem loi
                WHERE loi.LabOrderId = o.LabOrderId AND loi.IsActive = 1
            ) AS ItemCount,
            (
                SELECT STRING_AGG(
                    CASE
                        WHEN loi.Type = 'P' THEN ISNULL(pkg.Profile_Name, 'Package #' + CAST(loi.InvestigationId AS VARCHAR(10)))
                        ELSE ISNULL(lim.Test_Name, 'Test #' + CAST(loi.InvestigationId AS VARCHAR(10)))
                    END, ', ')
                FROM dbo.LabOrderItem loi
                LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = loi.InvestigationId AND (loi.Type = 'I' OR loi.Type IS NULL)
                LEFT JOIN dbo.LabInvestigationProfileHeader pkg ON pkg.Profile_ID = loi.InvestigationId AND loi.Type = 'P'
                WHERE loi.LabOrderId = o.LabOrderId AND loi.IsActive = 1
            ) AS TestNamesSummary,
            -- Tests already signed off (ReportStatusId = 5 "Report Approve"); >0 means the report can be
            -- printed even if not every test on the order is approved yet (partial approval allowed).
            (
                SELECT COUNT(1)
                FROM dbo.SampleCollection sc
                INNER JOIN dbo.labentrydetails led ON led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1
                WHERE sc.Laborderid = o.LabOrderId AND led.ReportStatusId = 5
            ) AS ApprovedTestCount,
            ROW_NUMBER() OVER (ORDER BY o.LabOrderId DESC) AS RowNum,
            COUNT(1) OVER() AS TotalCount
        FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) o
        INNER JOIN dbo.PatientMaster p ON p.PatientId = o.PatientId
        LEFT JOIN dbo.Users u ON u.Id = o.CreatedBy
        LEFT JOIN dbo.Users phleb ON phleb.Id = o.PhlebotomistId
        LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = o.LabOrderId AND ph.IsActive = 1
        LEFT JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = o.B2BAgentID AND o.AgentType = 'F'
        LEFT JOIN dbo.CorporateMaster corp ON corp.Corporate_ID = o.B2BAgentID AND o.AgentType = 'C'
        WHERE (@BranchId IS NULL OR @BranchId = 0 OR o.BranchId = @BranchId)
          AND CAST(CASE @DateType WHEN 'B' THEN ISNULL(o.BookingDate, o.OrderDate) WHEN 'C' THEN o.CreatedDate ELSE o.OrderDate END AS DATE) BETWEEN @FromDate AND @ToDate
          AND (@IsB2B IS NULL OR (@IsB2B = 1 AND o.IsB2B = 1) OR (@IsB2B = 0 AND ISNULL(o.IsB2B, 0) = 0))
      AND (@AgentType IS NULL OR o.AgentType = @AgentType)
      AND (@AgentId IS NULL OR o.B2BAgentID = @AgentId)
      AND (@CreatedBy IS NULL OR o.CreatedBy = @CreatedBy OR (o.AgentType = 'F' AND o.B2BAgentID = (SELECT u.ReferenceUserID FROM dbo.Users u WHERE u.Id = @CreatedBy AND u.User_Type = 'F')))
      AND (ISNULL(@BookingOnly, 0) = 0 OR ISNULL(o.IsBookingRequired, 0) = 1)
      AND (@PaymentFilter IS NULL
           OR (@PaymentFilter = 'FCAN' AND ISNULL(o.IsActive, 0) = 0)
           OR (@PaymentFilter = 'PCAN' AND ISNULL(o.IsActive, 0) = 1
               AND EXISTS (SELECT 1 FROM dbo.LabOrderItem xi WHERE xi.LabOrderId = o.LabOrderId AND ISNULL(xi.IsActive, 0) = 0))
           OR (@PaymentFilter IN ('DUE', 'PARTIAL', 'PAID') AND ISNULL(o.IsActive, 0) = 1
               AND (CASE WHEN o.IsB2B = 1 AND ISNULL(ph.TotalPaid, 0) >= ISNULL(o.B2BTotal, o.TotalAmount) THEN 'P'
                         WHEN o.IsB2B = 1 AND ISNULL(ph.TotalPaid, 0) > 0 THEN 'R'
                         WHEN o.IsB2B = 1 THEN 'U'
                         ELSE ISNULL(ph.PaymentStatus, 'U') END)
                   = CASE @PaymentFilter WHEN 'DUE' THEN 'U' WHEN 'PARTIAL' THEN 'R' ELSE 'P' END))
          AND (
              @Search IS NULL
              OR o.BillNo LIKE '%' + @Search + '%'
              OR o.TokenNo LIKE '%' + @Search + '%' OR o.BookingNo LIKE '%' + @Search + '%'
              OR EXISTS (
              SELECT 1 FROM dbo.PatientMaster p
              WHERE p.PatientId = o.PatientId
                AND (p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%' OR p.PhoneNumber LIKE '%' + @Search + '%' OR p.PatientCode LIKE '%' + @Search + '%')
          )
      )
    )
    SELECT
        LabOrderId,
        PatientId,
        BranchId,
        OrderDate,
        BillNo,
        TokenNo,
        BookingNo,
        IsBookingRequired,
        TotalAmount,
        CollectionType,
        PhlebotomistId,
        IsUrgent,
        PhlebotomistName,
        BookingDate,
        IsActive,
        CreatedDate,
        CreatedBy,
        IsB2B,
        B2BAgentID,
        AgentType,
        B2BTotal,
        AgentName,
        AgentCode,
        PatientCode,
        PatientName,
        PhoneNumber,
        Gender,
        Age,
        PaymentHeaderId,
        PaymentStatus,
        TotalPaid,
        BalanceDue,
        CreatedByName,
        CreatedByUsername,
        ItemCount,
        TestNamesSummary,
        ApprovedTestCount,
        TotalCount
    FROM PagedOrders
    WHERE RowNum BETWEEN ((@PageNumber - 1) * @PageSize + 1) AND (@PageNumber * @PageSize)
    ORDER BY LabOrderId DESC;
END;
GO

-- usp_Api_LabModifyBill_List: 1 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabModifyBill_List
    @CompanyId INT, @BranchId INT, @FromDate DATE, @ToDate DATE, @Search NVARCHAR(100) = NULL, @RefDoctorId INT = NULL, @State VARCHAR(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @FromDate IS NULL OR @ToDate IS NULL THROW 52640, 'Choose the from and to dates.', 1;
    IF @ToDate < @FromDate THROW 52641, 'The to date is before the from date.', 1;
    IF DATEDIFF(DAY, @FromDate, @ToDate) > 366 THROW 52642, 'Choose a period of one year or less.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.Branchmaster b WHERE b.BranchID = @BranchId AND ISNULL(b.CompanyId, @CompanyId) = @CompanyId)
        THROW 52643, 'The branch does not belong to your company.', 1;
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');
    SET @State = ISNULL(NULLIF(UPPER(LTRIM(RTRIM(@State))), ''), 'ALL');
    DECLARE @like NVARCHAR(110) = N'%' + REPLACE(REPLACE(REPLACE(@Search, N'[', N'[[]'), N'%', N'[%]'), N'_', N'[_]') + N'%';

    SELECT TOP (500) x.*
    FROM (
        SELECT o.LabOrderId, o.BillNo, COALESCE(o.OrderDate, o.CreatedDate) AS BillDate, o.TotalAmount, o.IsB2B,
               p.PatientId, p.PatientCode AS Uhid,
               LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', NULLIF(p.MiddleName, '') + ' ', p.LastName))) AS PatientName,
               p.PhoneNumber AS Mobile,
               o.RefDoctorId, dbo.ufn_Lab_DoctorName(o.RefDoctorId) AS RefDoctorName,
               dbo.ufn_Lab_BillCommissioned(o.LabOrderId) AS IsCommissioned,
               (SELECT COUNT(1) FROM dbo.LabBillModifyLog l WHERE l.LabOrderId = o.LabOrderId) AS Changes
        FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) o
        INNER JOIN dbo.PatientMaster p ON p.PatientId = o.PatientId
        WHERE o.BranchId = @BranchId AND o.IsActive = 1
          AND COALESCE(o.OrderDate, o.CreatedDate) >= @From AND COALESCE(o.OrderDate, o.CreatedDate) < @To
          AND (@RefDoctorId IS NULL OR o.RefDoctorId = @RefDoctorId OR (@RefDoctorId = 0 AND o.RefDoctorId IS NULL))
          AND (@Search IS NULL OR o.BillNo LIKE @like OR p.PatientCode LIKE @like OR p.PhoneNumber LIKE @like
               OR CONCAT(p.FirstName, ' ', NULLIF(p.MiddleName, '') + ' ', p.LastName) LIKE @like OR CONCAT(p.FirstName, ' ', p.LastName) LIKE @like
               OR dbo.ufn_Lab_DoctorName(o.RefDoctorId) LIKE @like)
    ) x
    WHERE @State = 'ALL' OR (@State = 'OPEN' AND x.IsCommissioned = 0) OR (@State = 'LOCKED' AND x.IsCommissioned = 1)
    ORDER BY x.BillDate DESC, x.LabOrderId DESC;
END;
GO

-- usp_Api_LabModifyBill_Get: 2 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabModifyBill_Get
    @CompanyId INT, @BranchId INT, @LabOrderId INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) o JOIN dbo.Branchmaster b ON b.BranchID = o.BranchId
                   WHERE o.LabOrderId = @LabOrderId AND o.BranchId = @BranchId AND ISNULL(b.CompanyId, @CompanyId) = @CompanyId)
        THROW 52644, 'The LAB bill was not found in this branch.', 1;

    SELECT o.LabOrderId, o.BillNo, COALESCE(o.OrderDate, o.CreatedDate) AS BillDate, o.TotalAmount, o.IsB2B, o.IsActive,
           p.PatientId, p.PatientCode AS Uhid,
           LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', NULLIF(p.MiddleName, '') + ' ', p.LastName))) AS PatientName,
           p.Gender, p.PhoneNumber AS Mobile,
           o.RefDoctorId, dbo.ufn_Lab_DoctorName(o.RefDoctorId) AS RefDoctorName,
           dbo.ufn_Lab_BillCommissioned(o.LabOrderId) AS IsCommissioned,
           (SELECT MAX(h.Computed_Date) FROM dbo.Doctor_IP_Commission_Dtl d JOIN dbo.Doctor_IP_Commission_Hdr h ON h.Commission_Hdr_ID = d.Commission_Hdr_ID
             WHERE d.LabOrderId = o.LabOrderId AND ISNULL(h.IsDeleted, 0) = 0) AS CommissionedOn,
           (SELECT TOP 1 dbo.ufn_Lab_DoctorName(h.Doctor_ID) FROM dbo.Doctor_IP_Commission_Dtl d JOIN dbo.Doctor_IP_Commission_Hdr h ON h.Commission_Hdr_ID = d.Commission_Hdr_ID
             WHERE d.LabOrderId = o.LabOrderId AND ISNULL(h.IsDeleted, 0) = 0 ORDER BY h.Computed_Date DESC) AS CommissionDoctor
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) o
    INNER JOIN dbo.PatientMaster p ON p.PatientId = o.PatientId
    WHERE o.LabOrderId = @LabOrderId;

    SELECT i.LabOrderItemId, i.InvestigationId, ISNULL(i.Type, 'I') AS ItemType,
           COALESCE(t.Test_Name, pk.Profile_Name, CONCAT(N'#', i.InvestigationId)) AS TestName, i.Price, i.IsActive,
           CAST(ISNULL(i.is_IPGenerated, 0) AS BIT) AS IsCommissioned
    FROM dbo.LabOrderItem i
    LEFT JOIN dbo.LabInvestigationMaster t ON t.Test_ID = i.InvestigationId AND ISNULL(i.Type, 'I') = 'I'
    LEFT JOIN dbo.LabInvestigationProfileHeader pk ON pk.Profile_ID = i.InvestigationId AND i.Type = 'P'
    WHERE i.LabOrderId = @LabOrderId
    ORDER BY i.LabOrderItemId;

    SELECT l.LogId, l.FieldCode, l.OldValueText, l.NewValueText, l.Reason, l.CreatedOn,
           ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username) AS ChangedBy
    FROM dbo.LabBillModifyLog l LEFT JOIN dbo.Users u ON u.Id = l.CreatedBy
    WHERE l.LabOrderId = @LabOrderId
    ORDER BY l.CreatedOn DESC, l.LogId DESC;
END;
GO

-- usp_BillSearch: 1 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_BillSearch
    @ModuleCode CHAR(3),
    @BranchId   INT,
    @SearchTerm NVARCHAR(200)
AS
BEGIN
    SET NOCOUNT ON;

    IF @ModuleCode = 'LAB'
    BEGIN
        SELECT TOP 20
            lo.LabOrderId         AS ModuleRefId,
            'LAB'                 AS ModuleCode,
            lo.BillNo,
            lo.OrderDate          AS BillDate,
            lo.TotalAmount,
            p.PatientId,
            p.PatientCode,
            LTRIM(RTRIM(ISNULL(p.Salutation,'') + ' ' + p.FirstName + ' ' + ISNULL(p.LastName,''))) AS PatientName,
            p.PhoneNumber,
            p.Gender,
            CASE WHEN p.DateOfBirth IS NOT NULL
                 THEN DATEDIFF(YEAR, p.DateOfBirth, GETDATE()) END AS Age,
            ISNULL(ph.PaymentStatus, 'U') AS PaymentStatus,
            ISNULL(ph.TotalPaid, 0)       AS TotalPaid,
            ISNULL(ph.BalanceDue, lo.TotalAmount) AS BalanceDue,
            ISNULL(ph.NetAmount, lo.TotalAmount)  AS NetAmount,
            CASE WHEN EXISTS (SELECT 1 FROM dbo.BillCancellation bc
                              WHERE bc.ModuleCode = 'LAB' AND bc.ModuleRefId = lo.LabOrderId AND bc.IsActive = 1)
                 THEN 1 ELSE 0 END AS HasCancellation,
            (SELECT SUM(bc2.CancelledAmount) FROM dbo.BillCancellation bc2
             WHERE bc2.ModuleCode = 'LAB' AND bc2.ModuleRefId = lo.LabOrderId AND bc2.IsActive = 1) AS TotalCancelled
        FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo  -- NO IsActive filter — show cancelled bills too
        INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
        LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
        WHERE lo.BranchId = @BranchId
          AND (
              lo.BillNo LIKE '%' + @SearchTerm + '%'
              OR CAST(p.PatientId AS NVARCHAR(20)) LIKE '%' + @SearchTerm + '%'
              OR p.PhoneNumber LIKE '%' + @SearchTerm + '%'
              OR (p.FirstName + ' ' + ISNULL(p.LastName, '')) LIKE '%' + @SearchTerm + '%'
              OR p.PatientCode LIKE '%' + @SearchTerm + '%'
          )
        ORDER BY lo.LabOrderId DESC;
    END

    IF @ModuleCode = 'OPD'
    BEGIN
        SELECT TOP 20
            os.OPDServiceId       AS ModuleRefId,
            'OPD'                 AS ModuleCode,
            os.OPDBillNo          AS BillNo,
            os.VisitDate          AS BillDate,
            os.TotalAmount,
            p.PatientId,
            p.PatientCode,
            LTRIM(RTRIM(ISNULL(p.Salutation,'') + ' ' + p.FirstName + ' ' + ISNULL(p.LastName,''))) AS PatientName,
            p.PhoneNumber,
            p.Gender,
            CASE WHEN p.DateOfBirth IS NOT NULL
                 THEN DATEDIFF(YEAR, p.DateOfBirth, GETDATE()) END AS Age,
            ISNULL(ph.PaymentStatus, 'U') AS PaymentStatus,
            ISNULL(ph.TotalPaid, 0)       AS TotalPaid,
            ISNULL(ph.BalanceDue, os.TotalAmount) AS BalanceDue,
            ISNULL(ph.NetAmount, os.TotalAmount)  AS NetAmount,
            CASE WHEN EXISTS (SELECT 1 FROM dbo.BillCancellation bc
                              WHERE bc.ModuleCode = 'OPD' AND bc.ModuleRefId = os.OPDServiceId AND bc.IsActive = 1)
                 THEN 1 ELSE 0 END AS HasCancellation,
            (SELECT SUM(bc2.CancelledAmount) FROM dbo.BillCancellation bc2
             WHERE bc2.ModuleCode = 'OPD' AND bc2.ModuleRefId = os.OPDServiceId AND bc2.IsActive = 1) AS TotalCancelled
        FROM dbo.PatientOPDService os  -- NO IsActive filter
        INNER JOIN dbo.PatientMaster p ON p.PatientId = os.PatientId
        LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'OPD' AND ph.ModuleRefId = os.OPDServiceId AND ph.IsActive = 1
        WHERE os.BranchId = @BranchId
          AND (
              os.OPDBillNo LIKE '%' + @SearchTerm + '%'
              OR CAST(p.PatientId AS NVARCHAR(20)) LIKE '%' + @SearchTerm + '%'
              OR p.PhoneNumber LIKE '%' + @SearchTerm + '%'
              OR (p.FirstName + ' ' + ISNULL(p.LastName, '')) LIKE '%' + @SearchTerm + '%'
              OR p.PatientCode LIKE '%' + @SearchTerm + '%'
          )
        ORDER BY os.OPDServiceId DESC;
    END
END
GO

-- usp_BillCancellation_GetList: 1 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_BillCancellation_GetList
    @ModuleCode CHAR(3),
    @BranchId   INT,
    @FromDate   DATE,
    @ToDate     DATE
AS
BEGIN
    SET NOCOUNT ON;

    IF @ModuleCode = 'LAB'
    BEGIN
        SELECT DISTINCT
            lo.LabOrderId         AS ModuleRefId,
            'LAB'                 AS ModuleCode,
            lo.BillNo,
            lo.OrderDate          AS BillDate,
            lo.TotalAmount,
            p.PatientId,
            p.PatientCode,
            LTRIM(RTRIM(ISNULL(p.Salutation,'') + ' ' + p.FirstName + ' ' + ISNULL(p.LastName,''))) AS PatientName,
            p.PhoneNumber,
            p.Gender,
            CASE WHEN p.DateOfBirth IS NOT NULL
                 THEN DATEDIFF(YEAR, p.DateOfBirth, GETDATE()) END AS Age,
            ISNULL(ph.PaymentStatus, 'U') AS PaymentStatus,
            ISNULL(ph.TotalPaid, 0)       AS TotalPaid,
            ISNULL(ph.BalanceDue, lo.TotalAmount) AS BalanceDue,
            ISNULL(ph.NetAmount, lo.TotalAmount)  AS NetAmount,
            1 AS HasCancellation,
            (SELECT SUM(bc2.CancelledAmount) FROM dbo.BillCancellation bc2
             WHERE bc2.ModuleCode = 'LAB' AND bc2.ModuleRefId = lo.LabOrderId AND bc2.IsActive = 1) AS TotalCancelled
        FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
        INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
        LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
        INNER JOIN dbo.BillCancellation bc ON bc.ModuleRefId = lo.LabOrderId AND bc.ModuleCode = 'LAB' AND bc.IsActive = 1
        WHERE lo.BranchId = @BranchId
          AND CAST(bc.CancellationDate AS DATE) BETWEEN @FromDate AND @ToDate
        ORDER BY lo.LabOrderId DESC;
    END

    IF @ModuleCode = 'OPD'
    BEGIN
        SELECT DISTINCT
            os.OPDServiceId       AS ModuleRefId,
            'OPD'                 AS ModuleCode,
            os.OPDBillNo          AS BillNo,
            os.VisitDate          AS BillDate,
            os.TotalAmount,
            p.PatientId,
            p.PatientCode,
            LTRIM(RTRIM(ISNULL(p.Salutation,'') + ' ' + p.FirstName + ' ' + ISNULL(p.LastName,''))) AS PatientName,
            p.PhoneNumber,
            p.Gender,
            CASE WHEN p.DateOfBirth IS NOT NULL
                 THEN DATEDIFF(YEAR, p.DateOfBirth, GETDATE()) END AS Age,
            ISNULL(ph.PaymentStatus, 'U') AS PaymentStatus,
            ISNULL(ph.TotalPaid, 0)       AS TotalPaid,
            ISNULL(ph.BalanceDue, os.TotalAmount) AS BalanceDue,
            ISNULL(ph.NetAmount, os.TotalAmount)  AS NetAmount,
            1 AS HasCancellation,
            (SELECT SUM(bc2.CancelledAmount) FROM dbo.BillCancellation bc2
             WHERE bc2.ModuleCode = 'OPD' AND bc2.ModuleRefId = os.OPDServiceId AND bc2.IsActive = 1) AS TotalCancelled
        FROM dbo.PatientOPDService os
        INNER JOIN dbo.PatientMaster p ON p.PatientId = os.PatientId
        LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'OPD' AND ph.ModuleRefId = os.OPDServiceId AND ph.IsActive = 1
        INNER JOIN dbo.BillCancellation bc ON bc.ModuleRefId = os.OPDServiceId AND bc.ModuleCode = 'OPD' AND bc.IsActive = 1
        WHERE os.BranchId = @BranchId
          AND CAST(bc.CancellationDate AS DATE) BETWEEN @FromDate AND @ToDate
        ORDER BY os.OPDServiceId DESC;
    END
END
GO

-- usp_Api_LAB_Dashboard_GetStats: 15 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LAB_Dashboard_GetStats
    @BranchId INT,
    @Date     DATE = NULL,
    @ClientType VARCHAR(10) = 'ALL'    -- ALL | B2C | B2B : drives every result set
AS
BEGIN
    SET @ClientType = UPPER(LTRIM(RTRIM(ISNULL(@ClientType, 'ALL'))));
    IF @ClientType NOT IN ('ALL', 'B2C', 'B2B') SET @ClientType = 'ALL';

    SET NOCOUNT ON;

    IF @Date IS NULL
        SET @Date = CAST(GETDATE() AS DATE);

    -- ─────────────────────────────────────────────────────────────
    -- 1. Summary KPI Statistics
    -- ─────────────────────────────────────────────────────────────
    SELECT 
        COUNT(DISTINCT o.LabOrderId) AS TotalOrdersToday,
        ISNULL(SUM(o.TotalAmount + ISNULL(o.MiscAmount, 0) + ISNULL(o.MiscGstAmount, 0)), 0) AS TotalRevenueToday,
        ISNULL(SUM(CASE WHEN o.IsUrgent = 1 THEN 1 ELSE 0 END), 0) AS UrgentOrdersToday,
        ISNULL(SUM(CASE WHEN o.CollectionType = 'Home' OR o.CollectionType = 'Home Collection' THEN 1 ELSE 0 END), 0) AS HomeCollectionOrders,
        ISNULL(SUM(CASE WHEN o.CollectionType = 'Lab' OR o.CollectionType IS NULL THEN 1 ELSE 0 END), 0) AS InLabOrders,
        ISNULL((
            SELECT COUNT(1) 
            FROM dbo.SampleCollection sc
            INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = sc.Laborderid
            WHERE lo.BranchId = @BranchId
              AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@ClientType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0)) 
              AND (CAST(lo.OrderDate AS DATE) = @Date OR CAST(lo.BookingDate AS DATE) = @Date)
              AND sc.CollectionstatusID = 1
              AND sc.Is_Active = 1
        ), 0) AS PendingCollectionsToday,
        ISNULL((
            SELECT COUNT(1) 
            FROM dbo.SampleCollection sc
            INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = sc.Laborderid
            WHERE lo.BranchId = @BranchId
              AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@ClientType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0)) 
              AND (CAST(lo.OrderDate AS DATE) = @Date OR CAST(lo.BookingDate AS DATE) = @Date)
              AND sc.CollectionstatusID = 2
              AND sc.Is_Active = 1
        ), 0) AS CompletedCollectionsToday,
        ISNULL((
            SELECT COUNT(1) 
            FROM dbo.SampleCollection sc
            INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = sc.Laborderid
            WHERE lo.BranchId = @BranchId
              AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@ClientType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0)) 
              AND (CAST(lo.OrderDate AS DATE) = @Date OR CAST(lo.BookingDate AS DATE) = @Date)
              AND sc.CollectionstatusID = 3
              AND sc.Is_Active = 1
        ), 0) AS RecollectSamplesToday,
        ISNULL((
            SELECT COUNT(1) 
            FROM dbo.SampleCollection sc
            INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = sc.Laborderid
            WHERE lo.BranchId = @BranchId
              AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@ClientType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0)) 
              AND (CAST(lo.OrderDate AS DATE) = @Date OR CAST(lo.BookingDate AS DATE) = @Date)
              AND sc.CollectionstatusID = 4
              AND sc.Is_Active = 1
        ), 0) AS RejectedSamplesToday,
        ISNULL((
            SELECT COUNT(1) 
            FROM dbo.LabOrderItem loi
            INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = loi.LabOrderId
            WHERE lo.BranchId = @BranchId
              AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@ClientType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0)) 
              AND (CAST(lo.OrderDate AS DATE) = @Date OR CAST(lo.BookingDate AS DATE) = @Date)
              AND loi.IsActive = 1
        ), 0) AS TotalTestsBookedToday
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) o
    WHERE o.BranchId = @BranchId
              AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND ISNULL(o.IsB2B, 0) = 1) OR (@ClientType = 'B2C' AND ISNULL(o.IsB2B, 0) = 0))
      AND (CAST(o.OrderDate AS DATE) = @Date OR CAST(o.BookingDate AS DATE) = @Date)
      AND o.IsActive = 1;

    -- ─────────────────────────────────────────────────────────────
    -- 2. Collection Status Breakdown
    -- ─────────────────────────────────────────────────────────────
    SELECT 
        scs.StatusID,
        scs.StatusCode,
        scs.StatusName,
        scs.BadgeClass,
        ISNULL(cnt.TotalCount, 0) AS TotalCount
    FROM dbo.SampleCollectionStatus scs
    LEFT JOIN (
        SELECT sc.CollectionstatusID, COUNT(1) AS TotalCount
        FROM dbo.SampleCollection sc
        INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = sc.Laborderid
        WHERE lo.BranchId = @BranchId
              AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@ClientType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0))
          AND (CAST(lo.OrderDate AS DATE) = @Date OR CAST(lo.BookingDate AS DATE) = @Date)
          AND sc.Is_Active = 1
        GROUP BY sc.CollectionstatusID
    ) cnt ON cnt.CollectionstatusID = scs.StatusID
    WHERE scs.IsActive = 1
    ORDER BY scs.DisplayOrder;

    -- ─────────────────────────────────────────────────────────────
    -- 3. Top Investigations / Profiles Booked
    -- ─────────────────────────────────────────────────────────────
    SELECT TOP 6
        CASE 
            WHEN loi.Type = 'P' THEN ISNULL(p.Profile_Name, 'Profile #' + CAST(loi.InvestigationId AS VARCHAR(10)))
            ELSE ISNULL(lim.Test_Name, 'Test #' + CAST(loi.InvestigationId AS VARCHAR(10)))
        END AS ItemName,
        ISNULL(loi.Type, 'I') AS ItemType,
        ISNULL(cat.Category_Name, 'General Investigation') AS CategoryName,
        COUNT(1) AS OrderCount,
        SUM(ISNULL(loi.Price, 0)) AS TotalRevenue
    FROM dbo.LabOrderItem loi
    INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = loi.LabOrderId
    LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = loi.InvestigationId AND (loi.Type = 'I' OR loi.Type IS NULL)
    LEFT JOIN dbo.LabInvestigationProfileHeader p ON p.Profile_ID = loi.InvestigationId AND loi.Type = 'P'
    LEFT JOIN dbo.LabTestCategoryMaster cat ON cat.Category_ID = lim.Category_ID
    WHERE lo.BranchId = @BranchId
              AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@ClientType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0))
      AND (CAST(lo.OrderDate AS DATE) = @Date OR CAST(lo.BookingDate AS DATE) = @Date)
      AND loi.IsActive = 1
    GROUP BY 
        loi.Type,
        CASE 
            WHEN loi.Type = 'P' THEN ISNULL(p.Profile_Name, 'Profile #' + CAST(loi.InvestigationId AS VARCHAR(10)))
            ELSE ISNULL(lim.Test_Name, 'Test #' + CAST(loi.InvestigationId AS VARCHAR(10)))
        END,
        cat.Category_Name
    ORDER BY OrderCount DESC, TotalRevenue DESC;

    -- ─────────────────────────────────────────────────────────────
    -- 4. Category Distribution
    -- ─────────────────────────────────────────────────────────────
    SELECT TOP 6
        ISNULL(cat.Category_Name, 'Profile / Package') AS CategoryName,
        COUNT(1) AS TestCount
    FROM dbo.SampleCollection sc
    INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = sc.Laborderid
    LEFT JOIN dbo.LabTestCategoryMaster cat ON cat.Category_ID = sc.TestcategoryID
    WHERE lo.BranchId = @BranchId
              AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@ClientType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0))
      AND (CAST(lo.OrderDate AS DATE) = @Date OR CAST(lo.BookingDate AS DATE) = @Date)
      AND sc.Is_Active = 1
    GROUP BY cat.Category_Name
    ORDER BY TestCount DESC;

    -- ─────────────────────────────────────────────────────────────
    -- 5. Today's Patient / Lab Order Queue
    -- ─────────────────────────────────────────────────────────────
    SELECT 
        o.LabOrderId,
        o.BillNo,
        o.TokenNo,
        o.OrderDate,
        ISNULL(o.BookingDate, o.OrderDate) AS BookingDate,
        o.PatientId,
        p.PatientCode,
        LTRIM(RTRIM(ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        p.PhoneNumber,
        p.Gender,
        CASE 
            WHEN p.DateOfBirth IS NOT NULL THEN DATEDIFF(YEAR, p.DateOfBirth, GETDATE())
            ELSE NULL 
        END AS Age,
        o.TotalAmount,
        ISNULL(o.IsUrgent, 0) AS IsUrgent,
        ISNULL(o.CollectionType, 'Lab') AS CollectionType,
        ISNULL(ph.PaymentStatus, 'U') AS PaymentStatus,
        ISNULL(ph.TotalPaid, 0.00) AS TotalPaid,
        ISNULL(ph.BalanceDue, o.TotalAmount) AS BalanceDue,
        ISNULL((
            SELECT COUNT(1) 
            FROM dbo.LabOrderItem loi 
            WHERE loi.LabOrderId = o.LabOrderId AND loi.IsActive = 1
        ), 0) AS TotalItems,
        ISNULL((
            SELECT COUNT(1) 
            FROM dbo.SampleCollection sc 
            WHERE sc.Laborderid = o.LabOrderId AND sc.CollectionstatusID = 1 AND sc.Is_Active = 1
        ), 0) AS PendingCount,
        ISNULL((
            SELECT COUNT(1) 
            FROM dbo.SampleCollection sc 
            WHERE sc.Laborderid = o.LabOrderId AND sc.CollectionstatusID = 2 AND sc.Is_Active = 1
        ), 0) AS CollectedCount,
        ISNULL((
            SELECT COUNT(1) 
            FROM dbo.SampleCollection sc 
            WHERE sc.Laborderid = o.LabOrderId AND (sc.CollectionstatusID = 3 OR sc.CollectionstatusID = 4) AND sc.Is_Active = 1
        ), 0) AS AlertCount,
        CASE 
            WHEN NOT EXISTS (SELECT 1 FROM dbo.SampleCollection sc WHERE sc.Laborderid = o.LabOrderId AND sc.Is_Active = 1) THEN 'Unassigned'
            WHEN NOT EXISTS (SELECT 1 FROM dbo.SampleCollection sc WHERE sc.Laborderid = o.LabOrderId AND sc.CollectionstatusID != 2 AND sc.Is_Active = 1) THEN 'Collected'
            WHEN NOT EXISTS (SELECT 1 FROM dbo.SampleCollection sc WHERE sc.Laborderid = o.LabOrderId AND sc.CollectionstatusID != 1 AND sc.Is_Active = 1) THEN 'Pending'
            ELSE 'Partially Collected'
        END AS OverallSampleStatus,
        (
            SELECT STRING_AGG(
                CASE 
                    WHEN loi.Type = 'P' THEN ISNULL(pr.Profile_Name, 'Profile #' + CAST(loi.InvestigationId AS VARCHAR(10)))
                    ELSE ISNULL(lim.Test_Name, 'Test #' + CAST(loi.InvestigationId AS VARCHAR(10)))
                END, ', ')
            FROM dbo.LabOrderItem loi
            LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = loi.InvestigationId AND (loi.Type = 'I' OR loi.Type IS NULL)
            LEFT JOIN dbo.LabInvestigationProfileHeader pr ON pr.Profile_ID = loi.InvestigationId AND loi.Type = 'P'
            WHERE loi.LabOrderId = o.LabOrderId AND loi.IsActive = 1
        ) AS TestSummary
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) o
    INNER JOIN dbo.PatientMaster p ON p.PatientId = o.PatientId
    LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = o.LabOrderId AND ph.IsActive = 1
    WHERE o.BranchId = @BranchId
              AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND ISNULL(o.IsB2B, 0) = 1) OR (@ClientType = 'B2C' AND ISNULL(o.IsB2B, 0) = 0))
      AND (CAST(o.OrderDate AS DATE) = @Date OR CAST(o.BookingDate AS DATE) = @Date)
      AND o.IsActive = 1
    ORDER BY 
        o.IsUrgent DESC,
        ISNULL(o.BookingDate, o.OrderDate) DESC,
        o.LabOrderId DESC;

    -- ─────────────────────────────────────────────────────────────
    -- 6. Reporting pipeline (entry -> validation -> approval)
    -- ─────────────────────────────────────────────────────────────
    SELECT
        SUM(CASE WHEN sc.CollectionstatusID = 2 AND LTRIM(RTRIM(ISNULL(led.TestValue, ''))) = '' THEN 1 ELSE 0 END) AS PendingEntry,
        SUM(CASE WHEN LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> '' AND led.ReportStatusId IN (1, 2) THEN 1 ELSE 0 END) AS Entered,
        SUM(CASE WHEN led.ReportStatusId = 3 THEN 1 ELSE 0 END)                     AS Validated,
        SUM(CASE WHEN led.ReportStatusId = 5 THEN 1 ELSE 0 END)                     AS Approved,
        SUM(CASE WHEN ISNULL(led.AbnormalFlag, '') IN ('H', 'L') THEN 1 ELSE 0 END) AS AbnormalResults,
        SUM(CASE WHEN ISNULL(led.AbnormalFlag, '') = 'Critical' THEN 1 ELSE 0 END)  AS CriticalResults,
        CAST(AVG(CASE WHEN led.ReportStatusId = 5 AND led.Approved_Date IS NOT NULL
                      THEN DATEDIFF(MINUTE, ISNULL(o.BookingDate, o.OrderDate), led.Approved_Date) * 1.0 END) AS DECIMAL(12,1)) AS AvgTatMinutes
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) o
    INNER JOIN dbo.SampleCollection sc ON sc.Laborderid = o.LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0
    LEFT  JOIN dbo.labentrydetails led ON led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1
    WHERE o.BranchId = @BranchId
      AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND ISNULL(o.IsB2B, 0) = 1) OR (@ClientType = 'B2C' AND ISNULL(o.IsB2B, 0) = 0))
      AND CAST(ISNULL(o.BookingDate, o.OrderDate) AS DATE) = @Date
      AND o.IsActive = 1;

    -- ─────────────────────────────────────────────────────────────
    -- 7. Billing and money collected
    -- ─────────────────────────────────────────────────────────────
    SELECT
        ISNULL(SUM(o.TotalAmount + ISNULL(o.MiscAmount, 0) + ISNULL(o.MiscGstAmount, 0)), 0)                                                  AS GrossAmount,
        ISNULL(SUM(ISNULL(ph.TotalPaid, 0)), 0)                                        AS CollectedAmount,
        ISNULL(SUM(ISNULL(ph.BalanceDue, o.TotalAmount)), 0)                           AS OutstandingAmount,
        SUM(CASE WHEN ISNULL(ph.BalanceDue, o.TotalAmount) > 0 THEN 1 ELSE 0 END)      AS BillsWithDue,
        SUM(CASE WHEN ISNULL(o.IsB2B, 0) = 1 THEN 1 ELSE 0 END)                        AS B2BOrders,
        SUM(CASE WHEN ISNULL(o.IsB2B, 0) = 0 THEN 1 ELSE 0 END)                        AS B2COrders,
        ISNULL(SUM(CASE WHEN ISNULL(o.IsB2B, 0) = 1 THEN o.TotalAmount ELSE 0 END), 0) AS B2BAmount,
        ISNULL(SUM(CASE WHEN ISNULL(o.IsB2B, 0) = 0 THEN o.TotalAmount ELSE 0 END), 0) AS B2CAmount,
        CAST(ISNULL(AVG(NULLIF(o.TotalAmount, 0)), 0) AS DECIMAL(12,2))                AS AvgBillValue
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) o
    LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = o.LabOrderId AND ph.IsActive = 1
    WHERE o.BranchId = @BranchId
      AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND ISNULL(o.IsB2B, 0) = 1) OR (@ClientType = 'B2C' AND ISNULL(o.IsB2B, 0) = 0))
      AND CAST(ISNULL(o.BookingDate, o.OrderDate) AS DATE) = @Date
      AND o.IsActive = 1;

    -- ─────────────────────────────────────────────────────────────
    -- 8. Bookings by hour
    -- ─────────────────────────────────────────────────────────────
    SELECT
        DATEPART(HOUR, ISNULL(o.BookingDate, o.OrderDate)) AS HourOfDay,
        COUNT(1)                                           AS OrderCount,
        ISNULL(SUM(o.TotalAmount + ISNULL(o.MiscAmount, 0) + ISNULL(o.MiscGstAmount, 0)), 0)                      AS Amount
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) o
    WHERE o.BranchId = @BranchId
      AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND ISNULL(o.IsB2B, 0) = 1) OR (@ClientType = 'B2C' AND ISNULL(o.IsB2B, 0) = 0))
      AND CAST(ISNULL(o.BookingDate, o.OrderDate) AS DATE) = @Date
      AND o.IsActive = 1
    GROUP BY DATEPART(HOUR, ISNULL(o.BookingDate, o.OrderDate))
    ORDER BY HourOfDay;

    -- ─────────────────────────────────────────────────────────────
    -- 9. Department workload
    -- ─────────────────────────────────────────────────────────────
    SELECT TOP 8
        ISNULL(d.DeptName, 'Unassigned')                           AS DepartmentName,
        COUNT(1)                                                   AS TestCount,
        SUM(CASE WHEN sc.CollectionstatusID = 2 THEN 1 ELSE 0 END) AS CollectedCount,
        SUM(CASE WHEN led.ReportStatusId = 5 THEN 1 ELSE 0 END)    AS ApprovedCount
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) o
    INNER JOIN dbo.SampleCollection sc ON sc.Laborderid = o.LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0
    INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
    LEFT  JOIN dbo.DepartmentMaster d ON d.DeptId = COALESCE(NULLIF(sc.DepartmentID, 0), lim.Department_ID)
    LEFT  JOIN dbo.labentrydetails led ON led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1
    WHERE o.BranchId = @BranchId
      AND (@ClientType = 'ALL' OR (@ClientType = 'B2B' AND ISNULL(o.IsB2B, 0) = 1) OR (@ClientType = 'B2C' AND ISNULL(o.IsB2B, 0) = 0))
      AND CAST(ISNULL(o.BookingDate, o.OrderDate) AS DATE) = @Date
      AND o.IsActive = 1
    GROUP BY ISNULL(d.DeptName, 'Unassigned')
    ORDER BY TestCount DESC;

    -- ─────────────────────────────────────────────────────────────
    -- 10. Top B2B clients (franchise / company)
    -- ─────────────────────────────────────────────────────────────
    SELECT TOP 6
        CASE o.AgentType WHEN 'F' THEN 'FRANCHISE' ELSE 'COMPANY' END                  AS ClientType,
        CASE WHEN o.AgentType = 'F' THEN f.Franchise_Name ELSE corp.Corporate_Name END AS ClientName,
        CASE WHEN o.AgentType = 'F' THEN f.Franchise_Code ELSE corp.Corporate_Code END AS ClientCode,
        COUNT(1)                                                                       AS OrderCount,
        ISNULL(SUM(o.TotalAmount + ISNULL(o.MiscAmount, 0) + ISNULL(o.MiscGstAmount, 0)), 0)                                                  AS Amount
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) o
    LEFT JOIN dbo.LabFranchiseMaster f    ON f.Franchise_ID    = o.B2BAgentID AND o.AgentType = 'F'
    LEFT JOIN dbo.CorporateMaster    corp ON corp.Corporate_ID = o.B2BAgentID AND o.AgentType = 'C'
    WHERE o.BranchId = @BranchId
      AND ISNULL(o.IsB2B, 0) = 1
      AND @ClientType <> 'B2C'
      AND CAST(ISNULL(o.BookingDate, o.OrderDate) AS DATE) = @Date
      AND o.IsActive = 1
    GROUP BY o.AgentType,
             CASE WHEN o.AgentType = 'F' THEN f.Franchise_Name ELSE corp.Corporate_Name END,
             CASE WHEN o.AgentType = 'F' THEN f.Franchise_Code ELSE corp.Corporate_Code END
    ORDER BY OrderCount DESC, Amount DESC;
END;
GO

-- usp_LabReportDispatch_GetDashboard: 4 reference(s)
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

    -- ── 2614 step 1: the bills of the chosen dates ───────────────────────────
    -- Approved Date: every bill with an approval in the range (its LAST approval is checked below, as before).
    CREATE TABLE #Cand (LabOrderId INT NOT NULL PRIMARY KEY);
    IF @DateBasis = 'APPROVEDDATE'
        INSERT INTO #Cand (LabOrderId)
        SELECT DISTINCT lo.LabOrderId
        FROM dbo.labentrydetails led
        INNER JOIN dbo.SampleCollection sc ON sc.samplecollectionID = led.SamplecollectionID
        INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo         ON lo.LabOrderId = sc.Laborderid
        WHERE led.Approved_Date BETWEEN @FromDate AND @ToDate
          AND led.ReportStatusId = 5
          AND led.IsActive = 1
          AND lo.BranchId = @BranchId
          AND lo.IsActive = 1;
    ELSE
        INSERT INTO #Cand (LabOrderId)
        SELECT lo.LabOrderId
        FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
        WHERE lo.OrderDate BETWEEN @FromDate AND @ToDate
          AND lo.BranchId = @BranchId
          AND lo.IsActive = 1;

    -- ── step 2: their tests, once, narrow ───────────────────────────────────
    -- 2a. the samples of those bills (narrow keys only)
    SELECT
        sc.Laborderid AS LabOrderId,
        sc.samplecollectionID,
        sc.CollectionstatusID,
        sc.InvestigationID,
        sc.ProfileId
    INTO #SC
    FROM #Cand c
    INNER JOIN dbo.SampleCollection sc
            ON sc.Laborderid = c.LabOrderId
           AND sc.Is_Active = 1
           AND sc.Iscancelled = 0
           AND ISNULL(sc.IsoutSource, 0) = 0;

    -- 2b. their result rows, read by sample: the NVARCHAR(MAX) result is turned into a has-value bit right where it is read,
    --     so no join or aggregate ever holds it in memory (the narrow #SC is the side kept, if a hash is chosen)
    SELECT
        led.SamplecollectionID,
        led.ReportStatusId,
        CAST(CASE WHEN LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> '' THEN 1 ELSE 0 END AS BIT)  AS HasValue,
        CAST(CASE WHEN ISNULL(led.AbnormalFlag, '') = 'Critical' THEN 1 ELSE 0 END AS BIT)       AS IsCritical,
        led.Approved_Date
    INTO #E
    FROM #SC sc
    INNER JOIN dbo.labentrydetails led ON led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1;

    -- 2c. one narrow row per test (and per active result row, exactly as the counts always were)
    SELECT
        sc.LabOrderId,
        sc.CollectionstatusID,
        lim.Reporting_Type,
        sc.ProfileId,
        e.ReportStatusId,
        ISNULL(e.HasValue, 0)   AS HasValue,
        ISNULL(e.IsCritical, 0) AS IsCritical,
        e.Approved_Date
    INTO #S
    FROM #SC sc
    LEFT JOIN #E e ON e.SamplecollectionID = sc.samplecollectionID
    LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID;

    -- ── per-order test aggregates (same rules as before) ─────────────────────
    SELECT
        s.LabOrderId,
        COUNT(1)                                                                                        AS TotalTests,
        SUM(CASE WHEN s.CollectionstatusID = 2 THEN 1 ELSE 0 END)                                       AS CollectedTests,
        SUM(CASE WHEN s.CollectionstatusID IN (3, 4) THEN 1 ELSE 0 END)                                 AS RecollectTests,
        SUM(CASE WHEN s.CollectionstatusID = 2 AND s.HasValue = 1 AND s.ReportStatusId IN (1, 2, 3, 5) THEN 1 ELSE 0 END) AS EnteredTests,
        SUM(CASE WHEN s.CollectionstatusID = 2 AND s.HasValue = 1 AND s.ReportStatusId = 3 THEN 1 ELSE 0 END)              AS ValidatedTests,
        SUM(CASE WHEN s.CollectionstatusID = 2 AND s.HasValue = 1 AND s.ReportStatusId = 5 THEN 1 ELSE 0 END)              AS ApprovedTests,
        SUM(CASE WHEN s.CollectionstatusID = 2 AND s.HasValue = 1 AND s.IsCritical = 1 THEN 1 ELSE 0 END)                  AS CriticalTests,
        MAX(CASE WHEN s.ReportStatusId = 5 THEN s.Approved_Date END)                                    AS LastApprovedDate
    INTO #Agg
    FROM #S s
    GROUP BY s.LabOrderId;

    -- ── print log (final report printed after the last approval) ────────────
    SELECT
        lo.LabOrderId,
        COUNT(a.Id)          AS PrintCount,
        MAX(a.CreatedDate)   AS LastPrintedDate
    INTO #Prints
    FROM #Agg ag
    INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = ag.LabOrderId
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
    INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo     ON lo.LabOrderId = ag.LabOrderId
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

    -- ── 2612: what each report of the bill can print (from the staged tests) ─
    -- One Report Print link per report: Numeric (Lab Report PDF), Template (Microbiology Report PDF), Image (Image /
    -- Descriptive page). A test counts for its report the way the report picks it (ufn_Lab_ReportingTypeKey: a profile
    -- with a Template test prints as Microbiology) once it is validated (3) or approved (5) with a result.
    SELECT
        s.LabOrderId,
        SUM(CASE WHEN t.TypeKey = N'numeric'  AND s.ReportStatusId = 3 THEN 1 ELSE 0 END) AS NumericValidatedTests,
        SUM(CASE WHEN t.TypeKey = N'numeric'  AND s.ReportStatusId = 5 THEN 1 ELSE 0 END) AS NumericApprovedTests,
        SUM(CASE WHEN t.TypeKey = N'template' AND s.ReportStatusId = 3 THEN 1 ELSE 0 END) AS TemplateValidatedTests,
        SUM(CASE WHEN t.TypeKey = N'template' AND s.ReportStatusId = 5 THEN 1 ELSE 0 END) AS TemplateApprovedTests,
        SUM(CASE WHEN t.TypeKey = N'image'    AND s.ReportStatusId = 3 THEN 1 ELSE 0 END) AS ImageValidatedTests,
        SUM(CASE WHEN t.TypeKey = N'image'    AND s.ReportStatusId = 5 THEN 1 ELSE 0 END) AS ImageApprovedTests,
        SUM(CASE WHEN t.TypeKey NOT IN (N'numeric', N'template', N'image') THEN 1 ELSE 0 END) AS OtherPrintTests
    INTO #Types
    FROM #S s
    INNER JOIN #Bills b ON b.LabOrderId = s.LabOrderId
    CROSS APPLY (SELECT dbo.ufn_Lab_ReportingTypeKey(s.Reporting_Type, s.ProfileId) AS TypeKey) t
    WHERE s.CollectionstatusID = 2
      AND s.HasValue = 1
      AND s.ReportStatusId IN (3, 5)
    GROUP BY s.LabOrderId;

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
    DROP TABLE #S;
    DROP TABLE #E;
    DROP TABLE #SC;
    DROP TABLE #Cand;
END;
GO

-- usp_Api_LabReport_B2CCollectionRegister: 3 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_B2CCollectionRegister
    @BranchId        INT,
    @FromDate        DATE,
    @ToDate          DATE,
    @PaymentMethodId INT           = NULL,
    @CollectedBy     INT           = NULL,
    @Search          NVARCHAR(100) = NULL,
    @UserId          INT           = NULL,
    @IsAdmin         BIT           = 0,
    @IsSuperAdmin    BIT           = 0,
    @BillingType     VARCHAR(5)    = NULL     -- 2253: B2C | B2B | NULL = all
AS
BEGIN
    SET NOCOUNT ON;

    IF ISNULL(@BranchId, 0) <= 0
        THROW 50010, 'A branch is required for this report.', 1;
    IF ISNULL(@IsSuperAdmin, 0) = 0
    BEGIN
        IF ISNULL(@UserId, 0) <= 0
            THROW 50010, 'The signed-in user could not be identified.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.UserBranches ub
                        WHERE ub.UserId = @UserId AND ub.BranchID = @BranchId AND ISNULL(ub.IsActive, 1) = 1)
            THROW 50011, 'You do not have access to this branch''s collection register.', 1;
    END
    -- a non-administrator sees only the money receipts they collected
    IF ISNULL(@IsAdmin, 0) = 0 AND ISNULL(@IsSuperAdmin, 0) = 0
        SET @CollectedBy = @UserId;

    IF @ToDate < @FromDate
    BEGIN
        DECLARE @Swap DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @Swap;
    END

    DECLARE @From DATETIME = CAST(@FromDate AS DATETIME);
    DECLARE @To   DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));   -- exclusive upper bound
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @BillingType = NULLIF(UPPER(LTRIM(RTRIM(@BillingType))), '');

    SELECT
        pd.PaymentDetailId,
        pd.ReceiptNo,
        pd.PaymentDate                                   AS ReceiptDate,
        pd.PaidAmount,
        pd.PaymentMethodId,
        ISNULL(pm.MethodName, 'Other')                   AS PaymentMode,
        NULLIF(LTRIM(RTRIM(COALESCE(NULLIF(pd.UPIRefNo, ''), NULLIF(pd.TransactionRef, ''),
               NULLIF(pd.ChequeNo, ''), CASE WHEN ISNULL(pd.CardLast4, '') <> '' THEN 'XXXX ' + pd.CardLast4 END))), '') AS PaymentReference,
        NULLIF(LTRIM(RTRIM(pd.BankName)), '')            AS BankName,
        lo.LabOrderId,
        lo.BillNo,
        lo.TokenNo,
        lo.OrderDate                                     AS BillDate,
        p.PatientCode,
        LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        p.PhoneNumber,
        ISNULL(ph.NetAmount, lo.TotalAmount)             AS BillNetAmount,
        ISNULL(ph.SubTotal, lo.TotalAmount)              AS BillGrossAmount,      -- 2271
        CAST(CASE WHEN ISNULL(ph.HeaderDiscountAmount, 0) > ISNULL(ph.LineDiscountTotal, 0) THEN ph.HeaderDiscountAmount ELSE ISNULL(ph.LineDiscountTotal, 0) END
             AS DECIMAL(18, 2)) AS BillDiscountAmount,   -- 2353: membership is already in the line discounts   -- 2271
        -- 2378: cancellations on the bill (net of the discount taken back), round off and refunds, so that
        --   Gross - Discount - Cancelled + Round off = Net   and   Collected on the bill - Refunded = Bill paid
        CAST(ISNULL(cx.CancelledNet, 0) AS DECIMAL(18, 2))   AS BillCancelledAmount,
        CAST(ISNULL(ph.RoundOffAmount, 0) AS DECIMAL(18, 2)) AS BillRoundOff,
        CAST(ISNULL(rx.Refunded, 0) AS DECIMAL(18, 2))       AS BillRefundedAmount,
        CASE WHEN lo.IsActive = 0 OR cx.HasFull = 1 THEN 'FULL' WHEN cx.CancelCount > 0 THEN 'PARTIAL' END AS CancelState,
        ISNULL(ph.TotalPaid, 0)                          AS BillTotalPaid,
        ISNULL(ph.BalanceDue, 0)                         AS BillBalanceDue,
        ISNULL(ph.PaymentStatus, 'U')                    AS PaymentStatus,
        CAST(lo.IsActive AS BIT)                         AS IsBillActive,
        pd.CreatedBy                                     AS CollectedById,
        ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), ISNULL(u.Username, 'System')) AS CollectedBy,
        -- 2253: B2B bills paid directly at the counter are part of the day's collection
        CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 'B2B' ELSE 'B2C' END AS BillingType,
        CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN CASE lo.AgentType WHEN 'F' THEN fr.Franchise_Name WHEN 'C' THEN co.Corporate_Name END END AS PartnerName
    INTO #R
    FROM dbo.PaymentDetail pd
    INNER JOIN dbo.PaymentHeader ph ON ph.PaymentHeaderId = pd.PaymentHeaderId AND ph.ModuleCode = 'LAB'
    INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo      ON lo.LabOrderId = ph.ModuleRefId
    INNER JOIN dbo.PatientMaster p  ON p.PatientId = lo.PatientId
    LEFT  JOIN dbo.PaymentMethodMaster pm ON pm.PaymentMethodId = pd.PaymentMethodId
    LEFT  JOIN dbo.Users u          ON u.Id = pd.CreatedBy
    LEFT  JOIN dbo.LabFranchiseMaster fr ON lo.AgentType = 'F' AND fr.Franchise_ID = lo.B2BAgentID
    LEFT  JOIN dbo.CorporateMaster co    ON lo.AgentType = 'C' AND co.Corporate_ID = lo.B2BAgentID
    OUTER APPLY (SELECT SUM(ISNULL(bc.CancelledAmount, 0) - ISNULL(bc.DiscountAdjusted, 0)) AS CancelledNet, COUNT(1) AS CancelCount,
                        MAX(CASE WHEN bc.CancellationType LIKE 'F%' THEN 1 ELSE 0 END) AS HasFull
                 FROM dbo.BillCancellation bc WHERE bc.ModuleCode = 'LAB' AND bc.ModuleRefId = lo.LabOrderId AND bc.IsActive = 1) cx   -- 2378
    OUTER APPLY (SELECT SUM(rf.RefundAmount) AS Refunded FROM dbo.BillRefund rf
                 WHERE rf.ModuleCode = 'LAB' AND rf.ModuleRefId = lo.LabOrderId AND rf.IsActive = 1 AND ISNULL(rf.Status, 'P') = 'P') rx   -- 2378
    WHERE pd.IsActive = 1
      AND ph.IsActive = 1
      -- 2253: B2C receipts, and B2B receipts paid directly on the bill. Not a partner's franchise-wallet deduction and not
      -- a settlement of partner credit (B2B Multi-Bill Settlement: its ledger entry names the receipt)
      AND (ISNULL(lo.IsB2B, 0) = 0
           OR (ISNULL(pd.TransactionRef, '') NOT LIKE 'WALLET-DEBIT-%'
               AND NOT EXISTS (SELECT 1 FROM dbo.Acc_LedgerTransaction lt
                               WHERE lt.ReferenceType = 'B2B_SETTLEMENT' AND lt.Narration LIKE '%Receipt: ' + pd.ReceiptNo + ')%')))
      AND (@BillingType IS NULL OR (@BillingType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@BillingType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0))
      AND lo.BranchId = @BranchId
      AND pd.PaidAmount > 0
      AND pd.PaymentDate >= @From AND pd.PaymentDate < @To
      AND (@PaymentMethodId IS NULL OR pd.PaymentMethodId = @PaymentMethodId)
      AND (@CollectedBy IS NULL OR pd.CreatedBy = @CollectedBy)
      AND (@Search IS NULL
           OR pd.ReceiptNo  LIKE '%' + @Search + '%'
           OR lo.BillNo     LIKE '%' + @Search + '%'
           OR lo.TokenNo    LIKE '%' + @Search + '%'
           OR p.PatientCode LIKE '%' + @Search + '%'
           OR p.PhoneNumber LIKE '%' + @Search + '%'
           OR p.FirstName   LIKE '%' + @Search + '%'
           OR p.LastName    LIKE '%' + @Search + '%'
           OR fr.Franchise_Name LIKE '%' + @Search + '%'
           OR co.Corporate_Name LIKE '%' + @Search + '%');

    -- RS1: summary
    SELECT
        COUNT(1)                                        AS ReceiptCount,
        ISNULL(SUM(PaidAmount), 0)                      AS TotalCollection,
        COUNT(DISTINCT LabOrderId)                      AS BillCount,
        COUNT(DISTINCT PatientCode)                     AS PatientCount,
        CAST(CASE WHEN COUNT(1) > 0 THEN SUM(PaidAmount) / COUNT(1) ELSE 0 END AS DECIMAL(18, 2)) AS AvgPerReceipt,
        ISNULL(MAX(PaidAmount), 0)                      AS HighestReceipt,
        ISNULL(SUM(CASE WHEN IsBillActive = 0 THEN PaidAmount END), 0) AS CancelledBillCollection,
        SUM(CASE WHEN IsBillActive = 0 THEN 1 ELSE 0 END)              AS CancelledBillReceipts,
        ISNULL(SUM(CASE WHEN BillingType = 'B2C' THEN PaidAmount END), 0) AS B2CCollection,
        ISNULL(SUM(CASE WHEN BillingType = 'B2B' THEN PaidAmount END), 0) AS B2BCollection,
        SUM(CASE WHEN BillingType = 'B2C' THEN 1 ELSE 0 END)              AS B2CReceipts,
        SUM(CASE WHEN BillingType = 'B2B' THEN 1 ELSE 0 END)              AS B2BReceipts
    FROM #R;

    -- RS2: by payment mode
    SELECT PaymentMethodId, PaymentMode, COUNT(1) AS ReceiptCount, SUM(PaidAmount) AS Amount
    FROM #R GROUP BY PaymentMethodId, PaymentMode ORDER BY SUM(PaidAmount) DESC;

    -- RS3: by day
    SELECT CAST(ReceiptDate AS DATE) AS CollectionDate, COUNT(1) AS ReceiptCount, SUM(PaidAmount) AS Amount
    FROM #R GROUP BY CAST(ReceiptDate AS DATE) ORDER BY CollectionDate;

    -- RS4: by collector
    SELECT CollectedById, CollectedBy, COUNT(1) AS ReceiptCount, SUM(PaidAmount) AS Amount
    FROM #R GROUP BY CollectedById, CollectedBy ORDER BY SUM(PaidAmount) DESC;

    -- RS5: receipts
    SELECT * FROM #R ORDER BY ReceiptDate DESC, PaymentDetailId DESC;

    -- RS6: payment methods (filter list)
    SELECT PaymentMethodId, MethodName FROM dbo.PaymentMethodMaster WHERE IsActive = 1 ORDER BY DisplayOrder, MethodName;

    -- 2269: cash hand-over (receipts above stay the gross collection) ─────────────────────────────────
    -- cash-mode receipts of this register
    SELECT r.CollectedById AS PersonId, SUM(r.PaidAmount) AS Amount
    INTO #CashIn
    FROM #R r INNER JOIN dbo.PaymentMethodMaster pm ON pm.PaymentMethodId = r.PaymentMethodId
    WHERE pm.MethodCode = 'CASH'
    GROUP BY r.CollectedById;

    -- LAB refunds paid in cash (as LR-03 Cashier Closing)
    SELECT r.CreatedBy AS PersonId, SUM(r.RefundAmount) AS Amount
    INTO #CashRefund
    FROM dbo.BillRefund r
    INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = r.ModuleRefId
    WHERE r.ModuleCode = 'LAB' AND r.IsActive = 1 AND ISNULL(r.Status, 'P') = 'P' AND lo.BranchId = @BranchId
      AND r.RefundMode LIKE '%cash%'
      AND r.RefundDate >= @From AND r.RefundDate < @To
      AND (@CollectedBy IS NULL OR r.CreatedBy = @CollectedBy)
    GROUP BY r.CreatedBy;

    -- petty cash of the period: float movements against a CASH ledger, and approved expenses. 2596: the petty cash is
    -- cash in the same hands as the collection - a float issued / replenished adds to the cash the person hands over,
    -- an expense paid and a float returned take from it (CashEffect = the effect on the cash to hand over)
    SELECT f.FloatId AS RefId, CASE f.Kind WHEN 'ISSUE' THEN 'Float issued' WHEN 'REPLENISH' THEN 'Float replenished' ELSE 'Float returned' END AS Movement,
           f.Kind, CAST(f.TxnDate AS DATETIME) AS TxnDate, c.CounterName, f.VoucherNo,
           CAST(f.Amount AS DECIMAL(18, 2)) AS Amount,
           CAST(CASE WHEN f.Kind = 'RETURN' THEN -f.Amount ELSE f.Amount END AS DECIMAL(18, 2)) AS CashEffect,
           CAST(NULL AS NVARCHAR(150)) AS PayeeName, ISNULL(NULLIF(f.Remarks, ''), f.ReferenceNo) AS Detail, f.CreatedBy AS PersonId
    INTO #Petty
    FROM dbo.Acc_PettyCashFloat f
    INNER JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = f.CounterId
    INNER JOIN dbo.Acc_LedgerMaster src ON src.LedgerId = f.SourceLedgerId AND src.LedgerType = 'CASH'
    WHERE c.BranchId = @BranchId AND f.TxnDate >= @FromDate AND f.TxnDate <= @ToDate
      AND (@CollectedBy IS NULL OR f.CreatedBy = @CollectedBy)
    UNION ALL
    SELECT e.ExpenseId, 'Petty expense', 'EXPENSE', CAST(e.ExpenseDate AS DATETIME), ISNULL(c.CounterName, N'User-wise (no counter)'), e.VoucherNo,
           CAST(e.TotalAmount AS DECIMAL(18, 2)), CAST(-e.TotalAmount AS DECIMAL(18, 2)), e.PayeeName,
           (SELECT STRING_AGG(h.HeadName, ', ') FROM (SELECT DISTINCT eh.HeadName FROM dbo.Acc_PettyExpenseLine l
                   INNER JOIN dbo.Acc_ExpenseHead eh ON eh.ExpenseHeadId = l.ExpenseHeadId WHERE l.ExpenseId = e.ExpenseId) h),
           e.CreatedBy
    FROM dbo.Acc_PettyExpense e
    LEFT JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = e.CounterId   -- 2603: user-wise expenses have no counter
    WHERE e.BranchId = @BranchId AND e.Status = 'A' AND e.ExpenseDate >= @FromDate AND e.ExpenseDate <= @ToDate
      AND (@CollectedBy IS NULL OR e.CreatedBy = @CollectedBy);

    -- RS7: cash hand-over per person (2596): cash collected - cash refunds + float issued / replenished by the person
    --      - petty expenses entered by the person - float returned by the person
    ;WITH people AS (SELECT PersonId FROM #CashIn UNION SELECT PersonId FROM #CashRefund UNION SELECT PersonId FROM #Petty),
    pt AS (SELECT PersonId,
                  SUM(CASE WHEN Kind IN ('ISSUE', 'REPLENISH') THEN Amount ELSE 0 END) AS ToPetty,
                  SUM(CASE WHEN Kind = 'EXPENSE' THEN Amount ELSE 0 END) AS Expenses,
                  SUM(CASE WHEN Kind = 'RETURN' THEN Amount ELSE 0 END) AS FromPetty
           FROM #Petty GROUP BY PersonId)
    SELECT p.PersonId, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), ISNULL(u.Username, 'Not recorded')) AS PersonName,
           ISNULL(ci.Amount, 0) AS CashCollected,
           ISNULL(cr.Amount, 0) AS CashRefunds,
           ISNULL(x.ToPetty, 0) AS ToPettyCash,
           ISNULL(x.Expenses, 0) AS PettyExpenses,
           ISNULL(x.FromPetty, 0) AS FromPettyCash,
           ISNULL(ci.Amount, 0) - ISNULL(cr.Amount, 0) + ISNULL(x.ToPetty, 0) - ISNULL(x.Expenses, 0) - ISNULL(x.FromPetty, 0) AS NetCash
    FROM people p
    LEFT JOIN #CashIn ci ON ISNULL(ci.PersonId, -1) = ISNULL(p.PersonId, -1)
    LEFT JOIN #CashRefund cr ON ISNULL(cr.PersonId, -1) = ISNULL(p.PersonId, -1)
    LEFT JOIN pt x ON ISNULL(x.PersonId, -1) = ISNULL(p.PersonId, -1)
    LEFT JOIN dbo.Users u ON u.Id = p.PersonId
    ORDER BY ISNULL(ci.Amount, 0) DESC, PersonName;

    -- RS8: petty cash movements of the period, with their effect on the cash to hand over
    SELECT pt.Movement, pt.Kind, pt.TxnDate, pt.CounterName, pt.VoucherNo, pt.Amount, pt.CashEffect, pt.PayeeName, pt.Detail,
           pt.PersonId, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), ISNULL(u.Username, 'Not recorded')) AS PersonName
    FROM #Petty pt LEFT JOIN dbo.Users u ON u.Id = pt.PersonId
    ORDER BY pt.TxnDate DESC, pt.Kind, pt.RefId DESC;

    -- RS9: petty cash counters of the branch: float, balance now (counter ledger), to replenish
    SELECT c.CounterId, c.CounterName, CAST(c.FloatAmount AS DECIMAL(18, 2)) AS FloatAmount,
           CAST(ISNULL(b.Balance, 0) AS DECIMAL(18, 2)) AS Balance,
           CAST(CASE WHEN c.FloatAmount - ISNULL(b.Balance, 0) > 0 THEN c.FloatAmount - ISNULL(b.Balance, 0) ELSE 0 END AS DECIMAL(18, 2)) AS ToReplenish,
           CAST(CASE WHEN c.LowBalanceAlert IS NOT NULL AND ISNULL(b.Balance, 0) <= c.LowBalanceAlert THEN 1 ELSE 0 END AS BIT) AS IsLow
    FROM dbo.Acc_PettyCashCounter c
    OUTER APPLY (SELECT SUM(d.DebitAmount - d.CreditAmount) AS Balance
                 FROM dbo.Acc_LedgerTransactionDetail d
                 INNER JOIN dbo.Acc_LedgerTransaction t ON t.TransactionId = d.TransactionId
                 WHERE d.LedgerId = c.LedgerId AND t.BranchId = c.BranchId AND t.IsActive = 1 AND t.Status = 'P') b
    WHERE c.BranchId = @BranchId AND c.IsActive = 1
    ORDER BY c.CounterName;

    -- RS10: cancellations and refunds (2270) - cancellations of the period, and refunds of the period
    SELECT bc.CancellationId, bc.CancellationNo, bc.CancellationDate,
           CASE WHEN bc.CancellationType LIKE 'F%' THEN 'Full' ELSE 'Partial' END AS CancellationType,
           bc.CancelledAmount, ISNULL(bc.DiscountAdjusted, 0) AS DiscountAdjusted, NULLIF(LTRIM(RTRIM(bc.Reason)), '') AS Reason, bc.CreatedBy AS CancelledById,
           ISNULL(NULLIF(LTRIM(RTRIM(uc.FullName)), ''), ISNULL(uc.Username, 'Not recorded')) AS CancelledBy,
           lo.LabOrderId, lo.BillNo, lo.TokenNo,
           CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 'B2B' ELSE 'B2C' END AS BillingType,
           p.PatientCode, LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           (SELECT STRING_AGG(CONVERT(NVARCHAR(400), COALESCE(CASE WHEN li.[Type] = 'P' THEN h.Profile_Name END, m.Test_Name, 'Item')), ', ')
            FROM dbo.BillCancellationItem ci
            LEFT JOIN dbo.LabOrderItem li ON li.LabOrderItemId = ci.LineRefId
            LEFT JOIN dbo.LabInvestigationMaster m ON li.[Type] <> 'P' AND m.Test_ID = li.InvestigationId
            LEFT JOIN dbo.LabInvestigationProfileHeader h ON li.[Type] = 'P' AND h.Profile_ID = li.InvestigationId
            WHERE ci.CancellationId = bc.CancellationId AND ISNULL(ci.IsActive, 1) = 1) AS ItemsCancelled,
           rf.RefundId, rf.RefundAmount, NULLIF(LTRIM(RTRIM(rf.RefundMode)), '') AS RefundMode, rf.RefundDate,
           rf.CreatedBy AS RefundedById,
           ISNULL(NULLIF(LTRIM(RTRIM(ur.FullName)), ''), ur.Username) AS RefundedBy,
           CAST(CASE WHEN rf.RefundMode LIKE '%cash%' THEN 1 ELSE 0 END AS BIT) AS IsCashRefund,
           CAST(CASE WHEN rf.RefundDate >= @From AND rf.RefundDate < @To THEN 1 ELSE 0 END AS BIT) AS RefundInPeriod,
           CASE WHEN rf.RefundId IS NULL THEN 'Refund pending' WHEN rf.RefundDate >= @From AND rf.RefundDate < @To THEN 'Refunded' ELSE 'Refunded earlier' END AS RefundStatus
    FROM dbo.BillCancellation bc
    INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = bc.ModuleRefId
    INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT  JOIN dbo.BillRefund rf ON rf.CancellationId = bc.CancellationId AND rf.ModuleCode = 'LAB' AND rf.IsActive = 1 AND ISNULL(rf.Status, 'P') = 'P'
    LEFT  JOIN dbo.Users uc ON uc.Id = bc.CreatedBy
    LEFT  JOIN dbo.Users ur ON ur.Id = rf.CreatedBy
    WHERE bc.ModuleCode = 'LAB' AND ISNULL(bc.IsActive, 1) = 1 AND lo.BranchId = @BranchId
      AND ((bc.CancellationDate >= @From AND bc.CancellationDate < @To) OR (rf.RefundDate >= @From AND rf.RefundDate < @To))
      AND (@BillingType IS NULL OR (@BillingType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@BillingType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0))
      AND (@CollectedBy IS NULL OR bc.CreatedBy = @CollectedBy OR rf.CreatedBy = @CollectedBy)
      AND (@Search IS NULL OR bc.CancellationNo LIKE '%' + @Search + '%' OR lo.BillNo LIKE '%' + @Search + '%'
           OR lo.TokenNo LIKE '%' + @Search + '%' OR p.PatientCode LIKE '%' + @Search + '%' OR p.PhoneNumber LIKE '%' + @Search + '%'
           OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%')
    ORDER BY COALESCE(rf.RefundDate, bc.CancellationDate) DESC, bc.CancellationId DESC;

    DROP TABLE #CashIn; DROP TABLE #CashRefund; DROP TABLE #Petty;
    DROP TABLE #R;
END;
GO

-- usp_Api_LabReport_BillingRegister: 1 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_BillingRegister
    @BranchId      INT,
    @FromDate      DATE,
    @ToDate        DATE,
    @BillingType   VARCHAR(3)    = NULL,   -- B2C / B2B
    @PaymentStatus VARCHAR(10)   = NULL,   -- PAID / PARTIAL / UNPAID / CANCELLED
    @CreatedBy     INT           = NULL,
    @Search        NVARCHAR(100) = NULL,
    @UserId        INT           = NULL,
    @IsAdmin       BIT           = 0,
    @IsSuperAdmin  BIT           = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    IF ISNULL(@IsAdmin, 0) = 0 AND ISNULL(@IsSuperAdmin, 0) = 0 SET @CreatedBy = @UserId;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @BillingType = NULLIF(UPPER(LTRIM(RTRIM(@BillingType))), '');
    SET @PaymentStatus = NULLIF(UPPER(LTRIM(RTRIM(@PaymentStatus))), '');

    SELECT
        lo.LabOrderId, lo.BillNo, lo.TokenNo, lo.BookingNo /* 2384 */, lo.OrderDate AS BillDate,
        CONVERT(VARCHAR(10), CAST(lo.OrderDate AS DATE), 23) AS BillDay,
        CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 'B2B' ELSE 'B2C' END AS BillingType,
        CASE WHEN lo.AgentType = 'F' THEN f.Franchise_Name WHEN lo.AgentType = 'C' THEN corp.Corporate_Name END AS PartnerName,
        p.PatientId, p.PatientCode,
        LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        p.PhoneNumber,
        COALESCE(NULLIF(LTRIM(RTRIM(ISNULL(rdoc.NamePrefix + ' ', '') + rdoc.FullName)), ''), NULLIF(LTRIM(RTRIM(ISNULL(rd.Salutation, '') + ' ' + ISNULL(rd.DoctorName, ''))), '')) AS ReferralDoctor,
        items.TestCount, items.TestNames,
        CAST(lo.TotalAmount + ISNULL(lo.MiscAmount, 0) + ISNULL(lo.MiscGstAmount, 0) AS DECIMAL(18, 2)) AS GrossAmount /* 2240: + misc charges with GST */,
        CAST(CASE WHEN ISNULL(ph.HeaderDiscountAmount, 0) > 0 THEN ph.HeaderDiscountAmount ELSE ISNULL(ph.LineDiscountTotal, 0) END AS DECIMAL(18, 2)) AS DiscountAmount,
        -- 2374: round off of the bill (B2C; a B2B bill is not rounded here)
        CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 0 ELSE ISNULL(ph.RoundOffAmount, 0) END AS DECIMAL(18, 2)) AS RoundOffAmount,
        CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN ISNULL(lo.B2BTotal, lo.TotalAmount) ELSE ISNULL(ph.NetAmount, lo.TotalAmount) END AS DECIMAL(18, 2)) AS NetAmount,
        CAST(ISNULL(ph.TotalPaid, 0) AS DECIMAL(18, 2)) AS PaidAmount,
        CAST(CASE WHEN lo.IsActive = 0 THEN 0
                  WHEN ISNULL(lo.IsB2B, 0) = 1 THEN CASE WHEN ISNULL(lo.B2BTotal, lo.TotalAmount) - ISNULL(ph.TotalPaid, 0) < 0 THEN 0 ELSE ISNULL(lo.B2BTotal, lo.TotalAmount) - ISNULL(ph.TotalPaid, 0) END
                  ELSE CASE WHEN ISNULL(ph.NetAmount, lo.TotalAmount) - ISNULL(ph.TotalPaid, 0) < 0 THEN 0 ELSE ISNULL(ph.NetAmount, lo.TotalAmount) - ISNULL(ph.TotalPaid, 0) END END AS DECIMAL(18, 2)) AS DueAmount,
        CASE WHEN lo.IsActive = 0 THEN 'CANCELLED'
             WHEN ISNULL(lo.IsB2B, 0) = 1 AND ISNULL(ph.TotalPaid, 0) >= ISNULL(lo.B2BTotal, lo.TotalAmount) THEN 'PAID'
             WHEN ISNULL(lo.IsB2B, 0) = 0 AND ph.PaymentStatus = 'P' THEN 'PAID'
             WHEN ISNULL(ph.TotalPaid, 0) > 0 THEN 'PARTIAL'
             ELSE 'UNPAID' END AS PaymentStatus,
        CAST(CASE WHEN lo.IsActive = 0 THEN 1 ELSE 0 END AS BIT) AS IsCancelled,
        CAST(ISNULL(canc.CancelledAmount, 0) AS DECIMAL(18, 2)) AS CancelledAmount,
        lo.CreatedBy AS CreatedById,
        ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), ISNULL(u.Username, 'System')) AS CreatedBy
    INTO #R
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
    INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT  JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    LEFT  JOIN dbo.Users u ON u.Id = lo.CreatedBy
    LEFT  JOIN dbo.ReferralDoctorMaster rd ON rd.ReferralDoctorId = lo.ReferralDoctorId
    LEFT  JOIN dbo.DoctorMaster rdoc ON rdoc.DoctorId = lo.RefDoctorId
    LEFT  JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = lo.B2BAgentID AND lo.AgentType = 'F'
    LEFT  JOIN dbo.CorporateMaster corp ON corp.Corporate_ID = lo.B2BAgentID AND lo.AgentType = 'C'
    OUTER APPLY (SELECT COUNT(1) AS TestCount,
                        STRING_AGG(CAST(ISNULL(pkg.Profile_Name, lim.Test_Name) AS NVARCHAR(MAX)), ', ') AS TestNames
                   FROM dbo.LabOrderItem loi
                   LEFT JOIN dbo.LabInvestigationProfileHeader pkg ON pkg.Profile_ID = loi.InvestigationId AND loi.Type = 'P'
                   LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = loi.InvestigationId AND ISNULL(loi.Type, 'I') <> 'P'
                  WHERE loi.LabOrderId = lo.LabOrderId AND (loi.IsActive = 1 OR lo.IsActive = 0)) items
    OUTER APPLY (SELECT SUM(bc.CancelledAmount) AS CancelledAmount FROM dbo.BillCancellation bc
                  WHERE bc.ModuleCode = 'LAB' AND bc.ModuleRefId = lo.LabOrderId AND bc.IsActive = 1) canc
    WHERE lo.BranchId = @BranchId
      AND lo.OrderDate >= @From AND lo.OrderDate < @To
      AND (@BillingType IS NULL OR (@BillingType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@BillingType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0))
      AND (@CreatedBy IS NULL OR lo.CreatedBy = @CreatedBy)
      AND (@Search IS NULL OR lo.BillNo LIKE '%' + @Search + '%' OR lo.TokenNo LIKE '%' + @Search + '%' OR lo.BookingNo LIKE '%' + @Search + '%'
           OR p.PatientCode LIKE '%' + @Search + '%' OR p.PhoneNumber LIKE '%' + @Search + '%'
           OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%');

    IF @PaymentStatus IS NOT NULL DELETE FROM #R WHERE PaymentStatus <> @PaymentStatus;

    -- RS1 summary
    SELECT COUNT(1) AS BillCount,
           SUM(CASE WHEN IsCancelled = 0 THEN 1 ELSE 0 END) AS ActiveBills,
           SUM(CASE WHEN IsCancelled = 1 THEN 1 ELSE 0 END) AS CancelledBills,
           SUM(CASE WHEN BillingType = 'B2C' THEN 1 ELSE 0 END) AS B2CBills,
           SUM(CASE WHEN BillingType = 'B2B' THEN 1 ELSE 0 END) AS B2BBills,
           ISNULL(SUM(TestCount), 0) AS TestCount,
           ISNULL(SUM(GrossAmount), 0) AS GrossAmount, ISNULL(SUM(DiscountAmount), 0) AS DiscountAmount, ISNULL(SUM(RoundOffAmount), 0) AS RoundOffAmount,
           ISNULL(SUM(NetAmount), 0) AS NetAmount, ISNULL(SUM(PaidAmount), 0) AS PaidAmount, ISNULL(SUM(DueAmount), 0) AS DueAmount,
           COUNT(DISTINCT PatientId) AS PatientCount
    FROM #R;

    -- RS2 groups
    SELECT 'byDate' AS GroupKey, NULL AS GroupId, BillDay AS GroupName, 0 AS SortOrder,
           COUNT(1) AS BillCount, SUM(TestCount) AS TestCount, SUM(GrossAmount) AS GrossAmount, SUM(DiscountAmount) AS DiscountAmount, SUM(RoundOffAmount) AS RoundOffAmount,
           SUM(NetAmount) AS NetAmount, SUM(PaidAmount) AS PaidAmount, SUM(DueAmount) AS DueAmount
    FROM #R GROUP BY BillDay
    UNION ALL
    SELECT 'byCreatedBy', CreatedById, CreatedBy, 0, COUNT(1), SUM(TestCount), SUM(GrossAmount), SUM(DiscountAmount), SUM(RoundOffAmount), SUM(NetAmount), SUM(PaidAmount), SUM(DueAmount)
    FROM #R GROUP BY CreatedById, CreatedBy
    UNION ALL
    SELECT 'byBillingType', NULL, BillingType, 0, COUNT(1), SUM(TestCount), SUM(GrossAmount), SUM(DiscountAmount), SUM(RoundOffAmount), SUM(NetAmount), SUM(PaidAmount), SUM(DueAmount)
    FROM #R GROUP BY BillingType
    UNION ALL
    SELECT 'byPaymentStatus', NULL, PaymentStatus,
           CASE PaymentStatus WHEN 'PAID' THEN 1 WHEN 'PARTIAL' THEN 2 WHEN 'UNPAID' THEN 3 ELSE 4 END,
           COUNT(1), SUM(TestCount), SUM(GrossAmount), SUM(DiscountAmount), SUM(RoundOffAmount), SUM(NetAmount), SUM(PaidAmount), SUM(DueAmount)
    FROM #R GROUP BY PaymentStatus
    ORDER BY GroupKey, SortOrder, GroupName;

    -- RS3 rows
    SELECT * FROM #R ORDER BY BillDate DESC, LabOrderId DESC;

    -- RS4 filter options
    SELECT DISTINCT 'createdBy' AS FilterKey, CAST(CreatedById AS VARCHAR(20)) AS Value, CreatedBy AS Text FROM #R WHERE CreatedById IS NOT NULL;

    -- RS5 lines (2385): every test / profile / package of the bills (cancelled ones marked) and every misc charge,
    -- with the rate billed, its discount and net
    SELECT x.LabOrderId, ROW_NUMBER() OVER (PARTITION BY x.LabOrderId ORDER BY x.Kind, x.ItemId) AS LineSeq,
           x.Kind AS LineKind, x.TestCode, x.TestName, x.ItemType, x.Department, x.Rate, x.Discount, x.Gst, x.NetAmount, x.IsCancelled
      FROM (
    SELECT loi.LabOrderId, 0 AS Kind, loi.LabOrderItemId AS ItemId,
           CASE WHEN loi.Type = 'P' THEN pkg.Profile_Code ELSE lim.Test_Code END AS TestCode,
           ISNULL(CASE WHEN loi.Type = 'P' THEN pkg.Profile_Name ELSE lim.Test_Name END, 'Unknown test') AS TestName,
           CASE WHEN loi.Type = 'P' THEN 'Package' WHEN ISNULL(lim.Is_Profile_Test, 0) = 1 THEN 'Profile' ELSE 'Test' END AS ItemType,
           dm.DeptName AS Department,
           CAST(CASE WHEN r.BillingType = 'B2B' THEN ISNULL(loi.B2BRate, ISNULL(loi.Price, 0)) ELSE ISNULL(loi.Price, 0) END AS DECIMAL(18, 2)) AS Rate,
           CAST(CASE WHEN r.BillingType = 'B2B' THEN 0 ELSE ISNULL(pli.LineDiscountAmount, 0) END AS DECIMAL(18, 2)) AS Discount,
           CAST(0 AS DECIMAL(18, 2)) AS Gst,
           CAST(CASE WHEN r.BillingType = 'B2B' THEN ISNULL(loi.B2BRate, ISNULL(loi.Price, 0))
                     ELSE ISNULL(pli.NetLineAmount, ISNULL(loi.Price, 0) - ISNULL(pli.LineDiscountAmount, 0)) END AS DECIMAL(18, 2)) AS NetAmount,
           CAST(CASE WHEN loi.IsActive = 0 THEN 1 ELSE 0 END AS BIT) AS IsCancelled
      FROM #R r
      JOIN dbo.LabOrderItem loi ON loi.LabOrderId = r.LabOrderId
      LEFT JOIN dbo.LabInvestigationProfileHeader pkg ON pkg.Profile_ID = loi.InvestigationId AND loi.Type = 'P'
      LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = loi.InvestigationId AND ISNULL(loi.Type, 'I') <> 'P'
      LEFT JOIN dbo.DepartmentMaster dm ON dm.DeptId = lim.Department_ID
      OUTER APPLY (SELECT TOP 1 x.LineDiscountAmount, x.NetLineAmount FROM dbo.PaymentLineItem x
                    JOIN dbo.PaymentHeader h ON h.PaymentHeaderId = x.PaymentHeaderId AND h.ModuleCode = 'LAB' AND h.ModuleRefId = r.LabOrderId AND h.IsActive = 1
                   WHERE x.ModuleLineRefId = loi.LabOrderItemId AND ISNULL(x.LabOrderMiscChargeId, 0) = 0
                   ORDER BY x.IsActive DESC) pli
    UNION ALL
    SELECT mc.LabOrderId, 1, mc.LabOrderMiscChargeId, 'MISC', mc.ChargeName, 'Misc charge', ISNULL(mc.ChargeType, 'Misc'),
           CAST(ISNULL(mc.Amount, 0) AS DECIMAL(18, 2)), CAST(ISNULL(mc.DiscountAmount, 0) AS DECIMAL(18, 2)), CAST(ISNULL(mc.GstAmount, 0) AS DECIMAL(18, 2)),
           CAST(ISNULL(mc.NetAmount, mc.Amount) AS DECIMAL(18, 2)), CAST(CASE WHEN mc.IsActive = 0 THEN 1 ELSE 0 END AS BIT)
      FROM #R r
      JOIN dbo.LabOrderMiscCharge mc ON mc.LabOrderId = r.LabOrderId
      ) x
     ORDER BY x.LabOrderId, LineSeq;

    DROP TABLE #R;
END;
GO

-- usp_Api_LabReport_CancellationRefund: 5 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_CancellationRefund
    @BranchId         INT,
    @FromDate         DATE,
    @ToDate           DATE,
    @CancellationType CHAR(1)       = NULL,   -- F / P
    @RefundStatus     VARCHAR(10)   = NULL,   -- REFUNDED / PENDING / NOTDUE
    @CancelledBy      INT           = NULL,
    @Search           NVARCHAR(100) = NULL,
    @UserId           INT           = NULL,
    @IsAdmin          BIT           = 0,
    @IsSuperAdmin     BIT           = 0,
    @BillingType      VARCHAR(5)    = NULL    -- B2C / B2B (2235); NULL = both
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    DECLARE @OwnOnly BIT = CASE WHEN ISNULL(@IsAdmin, 0) = 0 AND ISNULL(@IsSuperAdmin, 0) = 0 THEN 1 ELSE 0 END;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @RefundStatus = NULLIF(UPPER(LTRIM(RTRIM(@RefundStatus))), '');
    SET @CancellationType = NULLIF(UPPER(LTRIM(RTRIM(@CancellationType))), '');
    SET @BillingType = NULLIF(UPPER(LTRIM(RTRIM(@BillingType))), '');

    -- every active LAB cancellation of the branch's bills, with its net amount and what was refunded against it
    ;WITH c AS (
        SELECT bc.CancellationId, bc.ModuleRefId AS LabOrderId, bc.CancellationDate,
               CAST(bc.CancelledAmount - ISNULL(bc.DiscountAdjusted, 0) AS DECIMAL(18, 2)) AS NetCancelled,
               CAST(ISNULL((SELECT SUM(r.RefundAmount) FROM dbo.BillRefund r WHERE r.CancellationId = bc.CancellationId AND r.IsActive = 1), 0) AS DECIMAL(18, 2)) AS Refunded
        FROM dbo.BillCancellation bc
        INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = bc.ModuleRefId
        WHERE bc.ModuleCode = 'LAB' AND bc.IsActive = 1 AND lo.BranchId = @BranchId),
    -- what each bill still has to give back: received (receipts - refunds) over the bill as it stands now
    b AS (
        SELECT x.LabOrderId,
               CASE WHEN x.Received - x.BillNow > 0 THEN x.Received - x.BillNow ELSE 0 END AS Refundable
        FROM (SELECT lo.LabOrderId,
                     ISNULL(ph.NetAmount, 0) AS BillNow,
                     ISNULL((SELECT SUM(d.PaidAmount) FROM dbo.PaymentDetail d WHERE d.PaymentHeaderId = ph.PaymentHeaderId AND d.IsActive = 1), 0)
                   - ISNULL((SELECT SUM(r.RefundAmount) FROM dbo.BillRefund r WHERE r.ModuleCode = 'LAB' AND r.ModuleRefId = lo.LabOrderId AND r.IsActive = 1), 0) AS Received
              FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
              INNER JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
              WHERE lo.LabOrderId IN (SELECT LabOrderId FROM c)) x),
    -- shared out over the bill's cancellations, oldest first, each up to what it can still take back
    a AS (
        SELECT c.CancellationId,
               CASE WHEN c.NetCancelled - c.Refunded > 0 THEN c.NetCancelled - c.Refunded ELSE 0 END AS Capacity,
               ISNULL(b.Refundable, 0) AS BillRefundable,
               SUM(CASE WHEN c.NetCancelled - c.Refunded > 0 THEN c.NetCancelled - c.Refunded ELSE 0 END)
                   OVER (PARTITION BY c.LabOrderId ORDER BY c.CancellationDate, c.CancellationId ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS Before
        FROM c LEFT JOIN b ON b.LabOrderId = c.LabOrderId)
    SELECT
        bc.CancellationId, bc.CancellationNo, bc.CancellationDate,
        CONVERT(VARCHAR(10), CAST(bc.CancellationDate AS DATE), 23) AS CancellationDay,
        CASE bc.CancellationType WHEN 'F' THEN 'Full' ELSE 'Partial' END AS CancellationType,
        CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 'B2B' ELSE 'B2C' END AS BillingType,
        -- partner of a B2B bill only (a B2C bill can carry an agent type from its booking screen)
        CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN CASE WHEN lo.AgentType = 'F' THEN 'Franchise' WHEN lo.AgentType = 'C' THEN 'Company' END END AS PartnerType,
        CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN CASE WHEN lo.AgentType = 'F' THEN f.Franchise_Name WHEN lo.AgentType = 'C' THEN corp.Corporate_Name END END AS PartnerName,
        CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN CASE WHEN lo.AgentType = 'F' THEN f.Franchise_Code WHEN lo.AgentType = 'C' THEN corp.Corporate_Code END END AS PartnerCode,
        lo.LabOrderId, lo.BillNo, lo.OrderDate AS BillDate,
        p.PatientCode,
        LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        p.PhoneNumber,
        itm.ItemCount, itm.ItemNames, CAST(ISNULL(itm.MrpTotal, 0) AS DECIMAL(18, 2)) AS MrpTotal,
        CAST(bc.CancelledAmount AS DECIMAL(18, 2)) AS CancelledAmount,
        CAST(ISNULL(bc.DiscountAdjusted, 0) AS DECIMAL(18, 2)) AS DiscountAdjusted,
        CAST(bc.CancelledAmount - ISNULL(bc.DiscountAdjusted, 0) AS DECIMAL(18, 2)) AS NetCancelled,
        CAST(ISNULL(ph.TotalPaid, 0) AS DECIMAL(18, 2)) AS PaidOnBill,
        CAST(ISNULL(ph.NetAmount, 0) AS DECIMAL(18, 2)) AS BillNow,
        CAST(ISNULL(rf.RefundedAmount, 0) AS DECIMAL(18, 2)) AS RefundedAmount,
        rf.RefundModes, rf.LastRefundDate, rf.RefundedBy,
        CAST(CASE WHEN ISNULL(a.BillRefundable, 0) - ISNULL(a.Before, 0) <= 0 THEN 0
                  WHEN ISNULL(a.BillRefundable, 0) - ISNULL(a.Before, 0) < ISNULL(a.Capacity, 0) THEN ISNULL(a.BillRefundable, 0) - ISNULL(a.Before, 0)
                  ELSE ISNULL(a.Capacity, 0) END AS DECIMAL(18, 2)) AS PendingRefund,
        NULLIF(LTRIM(RTRIM(bc.Reason)), '') AS Reason,
        bc.CreatedBy AS CancelledById,
        ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), ISNULL(u.Username, 'System')) AS CancelledBy,
        rf.RefundUserIds
    INTO #R
    FROM dbo.BillCancellation bc
    INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo     ON lo.LabOrderId = bc.ModuleRefId
    INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT  JOIN a ON a.CancellationId = bc.CancellationId
    LEFT  JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    LEFT  JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = lo.B2BAgentID AND lo.AgentType = 'F'
    LEFT  JOIN dbo.CorporateMaster corp ON corp.Corporate_ID = lo.B2BAgentID AND lo.AgentType = 'C'
    LEFT  JOIN dbo.Users u ON u.Id = bc.CreatedBy
    OUTER APPLY (SELECT COUNT(1) AS ItemCount, SUM(ISNULL(loi.Price, 0)) AS MrpTotal,
                        STRING_AGG(CAST(ISNULL(pkg.Profile_Name, lim.Test_Name) AS NVARCHAR(MAX)), ', ') AS ItemNames
                   FROM dbo.BillCancellationItem bci
                   INNER JOIN dbo.LabOrderItem loi ON loi.LabOrderItemId = bci.LineRefId
                   LEFT JOIN dbo.LabInvestigationProfileHeader pkg ON pkg.Profile_ID = loi.InvestigationId AND loi.Type = 'P'
                   LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = loi.InvestigationId AND ISNULL(loi.Type, 'I') <> 'P'
                  WHERE bci.CancellationId = bc.CancellationId AND bci.IsActive = 1) itm
    OUTER APPLY (SELECT SUM(r.RefundAmount) AS RefundedAmount,
                        STRING_AGG(CAST(r.RefundMode AS NVARCHAR(MAX)), ', ') AS RefundModes,
                        MAX(r.RefundDate) AS LastRefundDate,
                        STRING_AGG(CAST(ISNULL(NULLIF(LTRIM(RTRIM(ru.FullName)), ''), ru.Username) AS NVARCHAR(MAX)), ', ') AS RefundedBy,
                        ',' + STRING_AGG(CAST(r.CreatedBy AS VARCHAR(MAX)), ',') + ',' AS RefundUserIds
                   FROM dbo.BillRefund r
                   LEFT JOIN dbo.Users ru ON ru.Id = r.CreatedBy
                  WHERE r.CancellationId = bc.CancellationId AND r.IsActive = 1) rf
    WHERE bc.ModuleCode = 'LAB'
      AND bc.IsActive = 1
      AND lo.BranchId = @BranchId
      AND bc.CancellationDate >= @From AND bc.CancellationDate < @To
      AND (@BillingType IS NULL OR (@BillingType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@BillingType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0))
      AND (@CancellationType IS NULL OR bc.CancellationType = @CancellationType)
      AND (@CancelledBy IS NULL OR bc.CreatedBy = @CancelledBy)
      AND (@Search IS NULL OR bc.CancellationNo LIKE '%' + @Search + '%' OR lo.BillNo LIKE '%' + @Search + '%'
           OR p.PatientCode LIKE '%' + @Search + '%' OR p.PhoneNumber LIKE '%' + @Search + '%'
           OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%' OR bc.Reason LIKE '%' + @Search + '%'
           OR f.Franchise_Name LIKE '%' + @Search + '%' OR corp.Corporate_Name LIKE '%' + @Search + '%');

    -- own data: cancellations they made, or refunds they processed
    IF @OwnOnly = 1
        DELETE FROM #R WHERE ISNULL(CancelledById, 0) <> @UserId
                         AND ISNULL(RefundUserIds, '') NOT LIKE '%,' + CAST(@UserId AS VARCHAR(20)) + ',%';
    IF @RefundStatus = 'REFUNDED' DELETE FROM #R WHERE NOT (RefundedAmount > 0 AND PendingRefund = 0);
    IF @RefundStatus = 'PENDING'  DELETE FROM #R WHERE PendingRefund <= 0;
    IF @RefundStatus = 'NOTDUE'   DELETE FROM #R WHERE NOT (RefundedAmount = 0 AND PendingRefund = 0);

    -- RS1 summary
    SELECT COUNT(1) AS CancellationCount,
           SUM(CASE WHEN CancellationType = 'Full' THEN 1 ELSE 0 END) AS FullCount,
           SUM(CASE WHEN CancellationType = 'Partial' THEN 1 ELSE 0 END) AS PartialCount,
           COUNT(DISTINCT LabOrderId) AS BillCount,
           ISNULL(SUM(ItemCount), 0) AS ItemCount,
           ISNULL(SUM(MrpTotal), 0) AS MrpTotal,
           ISNULL(SUM(CancelledAmount), 0) AS CancelledAmount, ISNULL(SUM(NetCancelled), 0) AS NetCancelled,
           ISNULL(SUM(RefundedAmount), 0) AS RefundedAmount, ISNULL(SUM(PendingRefund), 0) AS PendingRefund,
           SUM(CASE WHEN PendingRefund > 0 THEN 1 ELSE 0 END) AS PendingRefundCount
    FROM #R;

    -- RS2 groups
    SELECT 'byReason' AS GroupKey, NULL AS GroupId, ISNULL(Reason, 'Not recorded') AS GroupName, 0 AS SortOrder,
           COUNT(1) AS CancellationCount, SUM(ItemCount) AS ItemCount, SUM(NetCancelled) AS NetCancelled,
           SUM(RefundedAmount) AS RefundedAmount, SUM(PendingRefund) AS PendingRefund
    FROM #R GROUP BY Reason
    UNION ALL
    SELECT 'byCancelledBy', CancelledById, CancelledBy, 0, COUNT(1), SUM(ItemCount), SUM(NetCancelled), SUM(RefundedAmount), SUM(PendingRefund)
    FROM #R GROUP BY CancelledById, CancelledBy
    UNION ALL
    SELECT 'byType', NULL, CancellationType, 0, COUNT(1), SUM(ItemCount), SUM(NetCancelled), SUM(RefundedAmount), SUM(PendingRefund)
    FROM #R GROUP BY CancellationType
    UNION ALL
    SELECT 'byDate', NULL, CancellationDay, 0, COUNT(1), SUM(ItemCount), SUM(NetCancelled), SUM(RefundedAmount), SUM(PendingRefund)
    FROM #R GROUP BY CancellationDay
    UNION ALL
    SELECT 'byPartner', NULL, ISNULL(PartnerName + ISNULL(' (' + PartnerCode + ')', ''), 'Walk-in (B2C)'), 0,
           COUNT(1), SUM(ItemCount), SUM(NetCancelled), SUM(RefundedAmount), SUM(PendingRefund)
    FROM #R GROUP BY PartnerName, PartnerCode
    ORDER BY GroupKey, SortOrder, GroupName;

    -- RS3 rows
    SELECT CancellationId, CancellationNo, CancellationDate, CancellationDay, CancellationType, BillingType, PartnerType, PartnerName, PartnerCode,
           ISNULL(PartnerName + ISNULL(' (' + PartnerCode + ')', ''), 'Walk-in (B2C)') AS PartnerLabel,
           LabOrderId, BillNo, BillDate, PatientCode, PatientName, PhoneNumber, ItemCount, ItemNames, MrpTotal, CancelledAmount, DiscountAdjusted,
           NetCancelled, PaidOnBill, BillNow, RefundedAmount, RefundModes, LastRefundDate, RefundedBy, PendingRefund,
           ISNULL(Reason, 'Not recorded') AS Reason, CancelledById, CancelledBy
    FROM #R ORDER BY CancellationDate DESC, CancellationId DESC;

    -- RS4 filter options
    SELECT DISTINCT 'cancelledBy' AS FilterKey, CAST(CancelledById AS VARCHAR(20)) AS Value, CancelledBy AS Text FROM #R WHERE CancelledById IS NOT NULL;

    -- RS5 test-wise: every test of the listed cancellations
    SELECT bci.CancellationId, bci.LineRefId AS LabOrderItemId,
           ISNULL(pkg.Profile_Name, lim.Test_Name) AS TestName,
           ISNULL(pkg.Profile_Code, lim.Test_Code) AS TestCode,
           CASE WHEN loi.Type = 'P' THEN 'Package' WHEN lim.Is_Profile_Test = 1 THEN 'Profile' ELSE 'Test' END AS ItemType,
           CASE WHEN loi.Type = 'P' THEN 'Packages' ELSE dm.DeptName END AS Department,
           CAST(ISNULL(loi.Price, 0) AS DECIMAL(18, 2)) AS Mrp,
           CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN ISNULL(loi.B2BRate, loi.Price) END AS DECIMAL(18, 2)) AS ContractRate,
           CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 0 ELSE ISNULL(pli.LineDiscountAmount, 0) END AS DECIMAL(18, 2)) AS LineDiscount,
           CAST(bci.CancelledAmount AS DECIMAL(18, 2)) AS CancelledAmount,
           CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN bci.CancelledAmount
                     ELSE bci.CancelledAmount - ISNULL(pli.LineDiscountAmount, 0) END AS DECIMAL(18, 2)) AS NetAmount,
           bci.LineRefId AS LineSortId
    FROM dbo.BillCancellationItem bci
    INNER JOIN #R r ON r.CancellationId = bci.CancellationId
    INNER JOIN dbo.LabOrderItem loi ON loi.LabOrderItemId = bci.LineRefId
    INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = loi.LabOrderId
    LEFT JOIN dbo.LabInvestigationProfileHeader pkg ON pkg.Profile_ID = loi.InvestigationId AND loi.Type = 'P'
    LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = loi.InvestigationId AND ISNULL(loi.Type, 'I') <> 'P'
    LEFT JOIN dbo.DepartmentMaster dm ON dm.DeptId = lim.Department_ID
    LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    LEFT JOIN dbo.PaymentLineItem pli ON pli.PaymentHeaderId = ph.PaymentHeaderId AND pli.IsActive = 1
                                     AND (pli.ModuleLineRefId = loi.LabOrderItemId)
    WHERE bci.IsActive = 1
    -- 2240: cancelled misc charges (LineRefId = - misc line id), at what they were billed (amount + GST)
    UNION ALL
    SELECT bci.CancellationId, bci.LineRefId,
           m.ChargeName + CASE WHEN m.Quantity > 1 THEN ' x ' + CAST(m.Quantity AS NVARCHAR(5)) ELSE '' END
               + CASE WHEN m.IsGstRequired = 1 THEN ' (incl. GST ' + FORMAT(m.GstPercentage, '0.##') + '%)' ELSE '' END,
           CASE WHEN m.ChargeType = 'Home Collection' THEN 'HOME-COLL' ELSE 'MISC' END,
           'Misc Charge', 'Misc Charges',
           CAST(m.Amount + m.GstAmount AS DECIMAL(18, 2)),
           CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN m.Amount + m.GstAmount END AS DECIMAL(18, 2)),
           CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 0 ELSE m.DiscountAmount END AS DECIMAL(18, 2)),
           CAST(bci.CancelledAmount AS DECIMAL(18, 2)),
           CAST(bci.CancelledAmount - CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 0 ELSE m.DiscountAmount END AS DECIMAL(18, 2)),
           1000000 + m.LabOrderMiscChargeId
    FROM dbo.BillCancellationItem bci
    INNER JOIN #R r ON r.CancellationId = bci.CancellationId
    INNER JOIN dbo.LabOrderMiscCharge m ON m.LabOrderMiscChargeId = -bci.LineRefId
    INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = m.LabOrderId
    WHERE bci.IsActive = 1 AND bci.LineRefId < 0
    ORDER BY CancellationId, LineSortId;

    DROP TABLE #R;
END;
GO

-- usp_Api_LabReport_DiscountRegister: 1 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_DiscountRegister
    @BranchId      INT,
    @FromDate      DATE,
    @ToDate        DATE,
    @BillingType   VARCHAR(3)    = NULL,   -- NULL / 'B2C' / 'B2B'
    @ApprovedBy    INT           = NULL,
    @EnteredBy     INT           = NULL,
    @Search        NVARCHAR(100) = NULL,
    @UserId        INT           = NULL,
    @IsAdmin       BIT           = 0,
    @IsSuperAdmin  BIT           = 0
AS
BEGIN
    SET NOCOUNT ON;

    IF ISNULL(@BranchId, 0) <= 0
        THROW 50010, 'A branch is required for this report.', 1;
    IF ISNULL(@IsSuperAdmin, 0) = 0
    BEGIN
        IF ISNULL(@UserId, 0) <= 0
            THROW 50010, 'The signed-in user could not be identified.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.UserBranches ub
                        WHERE ub.UserId = @UserId AND ub.BranchID = @BranchId AND ISNULL(ub.IsActive, 1) = 1)
            THROW 50011, 'You do not have access to this branch''s discount register.', 1;
    END
    IF ISNULL(@IsAdmin, 0) = 0 AND ISNULL(@IsSuperAdmin, 0) = 0
        SET @EnteredBy = @UserId;   -- a non-administrator sees only the discounts they entered

    IF @ToDate < @FromDate
    BEGIN
        DECLARE @Swap DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @Swap;
    END
    DECLARE @From DATETIME = CAST(@FromDate AS DATETIME);
    DECLARE @To   DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @BillingType = NULLIF(UPPER(LTRIM(RTRIM(@BillingType))), '');

    SELECT
        lo.LabOrderId,
        lo.BillNo,
        lo.TokenNo,
        lo.OrderDate                                   AS BillDate,
        CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 'B2B' ELSE 'B2C' END AS BillingType,
        p.PatientCode,
        LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        p.PhoneNumber,
        ISNULL(ph.SubTotal, lo.TotalAmount)            AS GrossAmount,
        ph.HeaderDiscountType                          AS DiscountType,
        ph.HeaderDiscountValue                         AS DiscountValue,
        CAST(CASE WHEN ISNULL(ph.HeaderDiscountAmount, 0) > 0 THEN ph.HeaderDiscountAmount ELSE ISNULL(ph.LineDiscountTotal, 0) END AS DECIMAL(18, 2)) AS DiscountAmount,
        ISNULL(ph.NetAmount, 0)                        AS NetAmount,
        ISNULL(ph.TotalPaid, 0)                        AS PaidAmount,
        ISNULL(ph.BalanceDue, 0)                       AS BalanceDue,
        ISNULL(ph.PaymentStatus, 'U')                  AS PaymentStatus,
        CAST(lo.IsActive AS BIT)                       AS IsBillActive,
        NULLIF(LTRIM(RTRIM(ph.DiscountReason)), '')    AS DiscountReason,
        ph.DiscountApprovedBy                          AS ApprovedById,
        ISNULL(NULLIF(LTRIM(RTRIM(ua.FullName)), ''), ua.Username) AS ApprovedBy,
        ph.DiscountApprovedDate                        AS ApprovedDate,
        COALESCE(ph.DiscountEnteredBy, ph.CreatedBy)   AS EnteredById,
        ISNULL(NULLIF(LTRIM(RTRIM(ue.FullName)), ''), ISNULL(ue.Username, 'System')) AS EnteredBy
    INTO #D
    FROM dbo.PaymentHeader ph
    INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo     ON lo.LabOrderId = ph.ModuleRefId
    INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT  JOIN dbo.Users ua        ON ua.Id = ph.DiscountApprovedBy
    LEFT  JOIN dbo.Users ue        ON ue.Id = COALESCE(ph.DiscountEnteredBy, ph.CreatedBy)
    WHERE ph.ModuleCode = 'LAB'
      AND ph.IsActive = 1
      AND lo.BranchId = @BranchId
      AND lo.OrderDate >= @From AND lo.OrderDate < @To
      AND (ISNULL(ph.HeaderDiscountAmount, 0) > 0 OR ISNULL(ph.LineDiscountTotal, 0) > 0)
      AND (@BillingType IS NULL OR (@BillingType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@BillingType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0))
      AND (@ApprovedBy IS NULL OR ph.DiscountApprovedBy = @ApprovedBy)
      AND (@EnteredBy IS NULL OR COALESCE(ph.DiscountEnteredBy, ph.CreatedBy) = @EnteredBy)
      AND (@Search IS NULL
           OR lo.BillNo LIKE '%' + @Search + '%' OR lo.TokenNo LIKE '%' + @Search + '%'
           OR p.PatientCode LIKE '%' + @Search + '%' OR p.PhoneNumber LIKE '%' + @Search + '%'
           OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%'
           OR ph.DiscountReason LIKE '%' + @Search + '%');

    -- RS1: summary
    SELECT
        COUNT(1)                                    AS BillCount,
        ISNULL(SUM(DiscountAmount), 0)              AS TotalDiscount,
        ISNULL(SUM(GrossAmount), 0)                 AS GrossOfDiscountedBills,
        CAST(CASE WHEN SUM(GrossAmount) > 0 THEN SUM(DiscountAmount) * 100.0 / SUM(GrossAmount) ELSE 0 END AS DECIMAL(9, 2)) AS DiscountPercent,
        ISNULL(MAX(DiscountAmount), 0)              AS HighestDiscount,
        SUM(CASE WHEN DiscountReason IS NULL THEN 1 ELSE 0 END) AS WithoutReasonCount,
        ISNULL(SUM(CASE WHEN DiscountReason IS NULL THEN DiscountAmount END), 0) AS WithoutReasonAmount
    FROM #D;

    -- RS2: by approver
    SELECT ApprovedById, ISNULL(ApprovedBy, 'Not recorded') AS GroupName, COUNT(1) AS BillCount,
           SUM(DiscountAmount) AS DiscountAmount, SUM(GrossAmount) AS GrossAmount
    FROM #D GROUP BY ApprovedById, ApprovedBy ORDER BY SUM(DiscountAmount) DESC;

    -- RS3: by reason
    SELECT ISNULL(DiscountReason, 'Not recorded') AS GroupName, COUNT(1) AS BillCount,
           SUM(DiscountAmount) AS DiscountAmount, SUM(GrossAmount) AS GrossAmount
    FROM #D GROUP BY DiscountReason ORDER BY SUM(DiscountAmount) DESC;

    -- RS4: by entered-by user
    SELECT EnteredById, EnteredBy AS GroupName, COUNT(1) AS BillCount,
           SUM(DiscountAmount) AS DiscountAmount, SUM(GrossAmount) AS GrossAmount
    FROM #D GROUP BY EnteredById, EnteredBy ORDER BY SUM(DiscountAmount) DESC;

    -- RS5: by bill date
    SELECT CONVERT(VARCHAR(10), CAST(BillDate AS DATE), 23) AS GroupName, COUNT(1) AS BillCount,
           SUM(DiscountAmount) AS DiscountAmount, SUM(GrossAmount) AS GrossAmount
    FROM #D GROUP BY CAST(BillDate AS DATE) ORDER BY CAST(BillDate AS DATE);

    -- RS6: discounted bills
    SELECT *,
           CAST(CASE WHEN GrossAmount > 0 THEN DiscountAmount * 100.0 / GrossAmount ELSE 0 END AS DECIMAL(9, 2)) AS DiscountPercent
    FROM #D ORDER BY BillDate DESC, LabOrderId DESC;

    -- RS7: test-wise discount of those bills (2223): each billed test with its head - its department, or Packages -
    -- and the discount stored on its line (a department-wise % / ₹, or its share of an overall bill discount)
    SELECT d.LabOrderId,
           loi.LabOrderItemId,
           CASE WHEN loi.Type = 'P' THEN ISNULL(pkg.Profile_Name, '(Package)') ELSE ISNULL(lim.Test_Name, '(Test)') END AS ItemName,
           CASE WHEN loi.Type = 'P' THEN 'Package' WHEN lim.Is_Profile_Test = 1 THEN 'Profile' ELSE 'Test' END AS ItemType,
           CASE WHEN loi.Type = 'P' THEN 'Packages' ELSE ISNULL(dm.DeptName, 'Other') END AS HeadName,
           CAST(ISNULL(loi.Price, 0) AS DECIMAL(18, 2)) AS Mrp,
           li.LineDiscountType,
           li.LineDiscountValue,
           CAST(ISNULL(li.LineDiscountAmount, 0) AS DECIMAL(18, 2)) AS DiscountAmount,
           CAST(ISNULL(li.NetLineAmount, ISNULL(loi.Price, 0) - ISNULL(li.LineDiscountAmount, 0)) AS DECIMAL(18, 2)) AS NetAmount,
           CAST(ISNULL(loi.IsActive, 1) AS BIT) AS IsActive,
           0 AS LineSort, loi.LabOrderItemId AS LineSortId
    FROM #D d
    INNER JOIN dbo.LabOrderItem loi ON loi.LabOrderId = d.LabOrderId
    LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = loi.InvestigationId AND ISNULL(loi.Type, 'I') <> 'P'
    LEFT JOIN dbo.LabInvestigationProfileHeader pkg ON pkg.Profile_ID = loi.InvestigationId AND loi.Type = 'P'
    LEFT JOIN dbo.DepartmentMaster dm ON dm.DeptId = lim.Department_ID
    OUTER APPLY (
        SELECT TOP 1 pli.LineDiscountType, pli.LineDiscountValue, pli.LineDiscountAmount, pli.NetLineAmount
        FROM dbo.PaymentHeader ph
        INNER JOIN dbo.PaymentLineItem pli ON pli.PaymentHeaderId = ph.PaymentHeaderId AND pli.IsActive = 1
        WHERE ph.ModuleCode = 'LAB' AND ph.ModuleRefId = d.LabOrderId AND ph.IsActive = 1
          AND (pli.ModuleLineRefId = loi.LabOrderItemId OR pli.ModuleLineRefId = loi.InvestigationId)
        ORDER BY CASE WHEN pli.ModuleLineRefId = loi.LabOrderItemId THEN 0 ELSE 1 END, pli.PaymentLineItemId) li
    -- 2240: misc charges of those bills (LabOrderItemId = - misc line id), with the discount they took
    UNION ALL
    SELECT d.LabOrderId, -m.LabOrderMiscChargeId,
           m.ChargeName + CASE WHEN m.Quantity > 1 THEN ' x ' + CAST(m.Quantity AS NVARCHAR(5)) ELSE '' END,
           'Misc Charge', 'Misc Charges',
           CAST(m.Amount AS DECIMAL(18, 2)),
           CASE WHEN m.DiscountAmount > 0 THEN 'F' END, CAST(m.DiscountAmount AS DECIMAL(18, 2)),
           CAST(m.DiscountAmount AS DECIMAL(18, 2)), CAST(m.Amount - m.DiscountAmount AS DECIMAL(18, 2)),
           m.IsActive, 1, m.LabOrderMiscChargeId
    FROM #D d
    INNER JOIN dbo.LabOrderMiscCharge m ON m.LabOrderId = d.LabOrderId
    ORDER BY LabOrderId, LineSort, LineSortId;

    DROP TABLE #D;
END;
GO

-- usp_Api_LabReport_DoctorIpBusiness: 1 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_DoctorIpBusiness
    @BranchId INT, @FromDate DATE, @ToDate DATE,
    @DoctorId INT = NULL, @CommissionStatus VARCHAR(20) = NULL,   -- COMPUTED / PENDING / PARTLY / OMITTED / NONE
    @Search NVARCHAR(100) = NULL, @UserId INT = NULL, @IsAdmin BIT = 0, @IsSuperAdmin BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @CommissionStatus = NULLIF(UPPER(LTRIM(RTRIM(@CommissionStatus))), '');

    SELECT lo.LabOrderId, MAX(lo.OrderDate) AS OrderDate, MAX(lo.BillNo) AS BillNo, MAX(lo.PatientId) AS PatientId, MAX(lo.RefDoctorId) AS DoctorId,
           COUNT(1) AS ItemCount, SUM(CAST(loi.Price AS DECIMAL(18,2))) AS BilledAmount,
           SUM(CASE WHEN cd.LabOrderItemId IS NOT NULL OR e.LabOrderItemId IS NOT NULL THEN CAST(loi.Price AS DECIMAL(18,2)) ELSE 0 END) AS EligibleAmount,
           ISNULL(SUM(cd.Commission_Amount), 0) AS CommissionComputed, ISNULL(SUM(e.Commission_Amount), 0) AS CommissionPending,
           COUNT(cd.LabOrderItemId) AS ComputedItems, COUNT(e.LabOrderItemId) AS PendingItems,
           COUNT(CASE WHEN cd.LabOrderItemId IS NULL THEN x.LabOrderItemId END) AS OmittedItems
    INTO #B
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
    JOIN dbo.LabOrderItem loi ON loi.LabOrderId = lo.LabOrderId AND loi.IsActive = 1
    LEFT JOIN dbo.Doctor_IP_Commission_Dtl cd ON cd.LabOrderItemId = loi.LabOrderItemId
    LEFT JOIN dbo.fn_DoctorIpCommission_Eligible(@BranchId, @DoctorId, @FromDate, @ToDate, NULL) e ON e.LabOrderItemId = loi.LabOrderItemId
    LEFT JOIN dbo.Doctor_IP_Commission_Omitted x ON x.LabOrderItemId = loi.LabOrderItemId AND x.IsActive = 1
    WHERE lo.BranchId = @BranchId AND lo.IsActive = 1 AND ISNULL(lo.IsB2B, 0) = 0 AND lo.RefDoctorId IS NOT NULL
      AND lo.OrderDate >= @From AND lo.OrderDate < @To
      AND (@DoctorId IS NULL OR lo.RefDoctorId = @DoctorId)
    GROUP BY lo.LabOrderId;

    SELECT b.LabOrderId, b.OrderDate, CONVERT(VARCHAR(10), CAST(b.OrderDate AS DATE), 23) AS OrderDay, CONVERT(VARCHAR(7), b.OrderDate, 126) AS OrderMonth,
           b.BillNo, b.PatientId, LTRIM(RTRIM(ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           b.DoctorId, ISNULL(dm.NamePrefix + ' ', '') + dm.FullName AS DoctorName,
           b.ItemCount, b.BilledAmount, b.EligibleAmount, b.CommissionComputed, b.CommissionPending,
           b.CommissionComputed + b.CommissionPending AS CommissionTotal,
           x.StatusCode,
           CASE x.StatusCode WHEN 'COMPUTED' THEN 'Computed' WHEN 'PENDING' THEN 'Pending' WHEN 'PARTLY' THEN 'Partly computed' WHEN 'OMITTED' THEN 'Omitted from IP' ELSE 'No commission rate' END AS StatusLabel
    INTO #R
    FROM #B b
    JOIN dbo.DoctorMaster dm ON dm.DoctorId = b.DoctorId
    LEFT JOIN dbo.PatientMaster p ON p.PatientId = b.PatientId
    CROSS APPLY (SELECT CASE WHEN b.ComputedItems > 0 AND b.PendingItems > 0 THEN 'PARTLY' WHEN b.ComputedItems > 0 THEN 'COMPUTED'
                             WHEN b.PendingItems > 0 THEN 'PENDING' WHEN b.OmittedItems > 0 THEN 'OMITTED' ELSE 'NONE' END AS StatusCode) x
    WHERE (@CommissionStatus IS NULL OR x.StatusCode = @CommissionStatus)
      AND (@Search IS NULL OR b.BillNo LIKE '%' + @Search + '%' OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%');

    SELECT COUNT(DISTINCT DoctorId) AS DoctorCount, COUNT(1) AS BillCount, COUNT(DISTINCT PatientId) AS PatientCount,
           ISNULL(SUM(ItemCount), 0) AS ItemCount, ISNULL(SUM(BilledAmount), 0) AS BilledAmount, ISNULL(SUM(EligibleAmount), 0) AS EligibleAmount,
           ISNULL(SUM(CommissionComputed), 0) AS CommissionComputed, ISNULL(SUM(CommissionPending), 0) AS CommissionPending
    FROM #R;

    SELECT g.GroupKey, g.GroupId, g.GroupName, 0 AS SortOrder, COUNT(1) AS BillCount, COUNT(DISTINCT g.PatientId) AS PatientCount,
           SUM(g.BilledAmount) AS BilledAmount, SUM(g.CommissionComputed) AS CommissionComputed, SUM(g.CommissionPending) AS CommissionPending,
           SUM(g.CommissionTotal) AS CommissionTotal
    FROM (SELECT 'byDoctor' AS GroupKey, DoctorId AS GroupId, DoctorName AS GroupName, PatientId, BilledAmount, CommissionComputed, CommissionPending, CommissionTotal FROM #R
          UNION ALL SELECT 'byStatus', NULL, StatusLabel, PatientId, BilledAmount, CommissionComputed, CommissionPending, CommissionTotal FROM #R
          UNION ALL SELECT 'byDate', NULL, OrderDay, PatientId, BilledAmount, CommissionComputed, CommissionPending, CommissionTotal FROM #R
          UNION ALL SELECT 'byMonth', NULL, OrderMonth, PatientId, BilledAmount, CommissionComputed, CommissionPending, CommissionTotal FROM #R) g
    GROUP BY g.GroupKey, g.GroupId, g.GroupName
    ORDER BY g.GroupKey, g.GroupName;

    SELECT * FROM #R ORDER BY DoctorName, OrderDate, BillNo;

    SELECT DISTINCT 'doctorId' AS FilterKey, CAST(DoctorId AS VARCHAR(10)) AS Value, DoctorName AS Text FROM #R ORDER BY Text;
    DROP TABLE #R; DROP TABLE #B;
END
GO

-- usp_Api_LabReport_MarketingBusiness: 1 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_MarketingBusiness
    @BranchId      INT,
    @FromDate      DATE,
    @ToDate        DATE,
    @ExecutiveIds  VARCHAR(1000) = NULL,   -- E<ExecutiveId> / NONE, comma separated; NULL = all
    @ExecType      VARCHAR(5)    = NULL,   -- OPD / LAB / IPD / MED
    @BillingType   VARCHAR(3)    = NULL,   -- B2C / B2B
    @Search        NVARCHAR(100) = NULL,
    @UserId        INT           = NULL,
    @IsAdmin       BIT           = 0,
    @IsSuperAdmin  BIT           = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    DECLARE @CreatedBy INT = CASE WHEN ISNULL(@IsAdmin, 0) = 0 AND ISNULL(@IsSuperAdmin, 0) = 0 THEN @UserId END;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    DECLARE @Months DECIMAL(9, 4) = (DATEDIFF(DAY, @FromDate, @ToDate) + 1) / 30.44;
    DECLARE @Company INT = (SELECT CompanyId FROM dbo.Branchmaster WHERE BranchID = @BranchId);
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @BillingType = NULLIF(UPPER(LTRIM(RTRIM(@BillingType))), '');
    SET @ExecType = NULL;   -- this LAB report covers LAB marketing executives only (param kept for the caller)

    DECLARE @Ex TABLE (ExecKey VARCHAR(20) PRIMARY KEY);
    INSERT @Ex SELECT DISTINCT UPPER(LTRIM(RTRIM(value))) FROM STRING_SPLIT(ISNULL(@ExecutiveIds, ''), ',') WHERE LTRIM(RTRIM(value)) <> '';
    DECLARE @AnyEx BIT = CASE WHEN EXISTS (SELECT 1 FROM @Ex) THEN 0 ELSE 1 END;

    SELECT
        lo.LabOrderId, lo.BillNo, lo.TokenNo, lo.OrderDate AS BillDate,
        CONVERT(VARCHAR(10), CAST(lo.OrderDate AS DATE), 23) AS BillDay,
        CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 'B2B' ELSE 'B2C' END AS BillingType,
        CASE WHEN lo.AgentType = 'F' THEN f.Franchise_Name WHEN lo.AgentType = 'C' THEN corp.Corporate_Name END AS PartnerName,
        CASE WHEN me.ExecutiveId IS NULL THEN 'NONE' ELSE 'E' + CAST(me.ExecutiveId AS VARCHAR(10)) END AS ExecKey,
        ISNULL(me.ExecutiveName, 'Not tagged') AS ExecutiveName, me.ExecutiveCode, me.ExecutiveType,
        dk.DoctorKey, ISNULL(dk.DoctorName, 'Self / Direct') AS RefDoctorName,
        p.PatientCode,
        LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        p.PhoneNumber, NULLIF(LTRIM(RTRIM(p.Gender)), '') AS Gender,
        ISNULL(items.TestCount, 0) AS TestCount,
        CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN ISNULL(lo.B2BTotal, lo.TotalAmount + ISNULL(lo.MiscAmount, 0) + ISNULL(lo.MiscGstAmount, 0))
                  ELSE lo.TotalAmount + ISNULL(lo.MiscAmount, 0) + ISNULL(lo.MiscGstAmount, 0) END AS DECIMAL(18, 2)) AS BillAmount,
        CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 0
                  WHEN ISNULL(ph.HeaderDiscountAmount, 0) > ISNULL(ph.LineDiscountTotal, 0) THEN ph.HeaderDiscountAmount
                  ELSE ISNULL(ph.LineDiscountTotal, 0) END AS DECIMAL(18, 2)) AS DiscountAmount,
        CAST(ISNULL(canc.CancelledAmount, 0) AS DECIMAL(18, 2)) AS CancelledAmount,
        CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN CASE WHEN lo.IsActive = 0 THEN 0 ELSE ISNULL(lo.B2BTotal, lo.TotalAmount) END
                  ELSE ISNULL(ph.NetAmount, lo.TotalAmount) END AS DECIMAL(18, 2)) AS NetAmount,
        CAST(ISNULL(ph.TotalPaid, 0) AS DECIMAL(18, 2)) AS PaidAmount,
        CAST(0 AS DECIMAL(18, 2)) AS DueAmount,
        CASE WHEN lo.IsActive = 0 THEN 'CANCELLED'
             WHEN ISNULL(lo.IsB2B, 0) = 1 AND ISNULL(ph.TotalPaid, 0) >= ISNULL(lo.B2BTotal, lo.TotalAmount) THEN 'PAID'
             WHEN ISNULL(lo.IsB2B, 0) = 0 AND ph.PaymentStatus = 'P' THEN 'PAID'
             WHEN ISNULL(ph.TotalPaid, 0) > 0 THEN 'PARTIAL'
             ELSE 'UNPAID' END AS PaymentStatus,
        CAST(CASE WHEN lo.IsActive = 0 THEN 1 ELSE 0 END AS BIT) AS IsCancelled
    INTO #R
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
    INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT  JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    LEFT  JOIN dbo.ReferralDoctorMaster rd ON rd.ReferralDoctorId = lo.ReferralDoctorId
    LEFT  JOIN dbo.DoctorMaster rdoc ON rdoc.DoctorId = lo.RefDoctorId
    LEFT  JOIN dbo.MarketingExecutive me ON me.ExecutiveId = lo.MarketingExecutiveId /* 2445 */ AND me.IsDeleted = 0 AND me.ExecutiveType = 'LAB'
    LEFT  JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = lo.B2BAgentID AND lo.AgentType = 'F'
    LEFT  JOIN dbo.CorporateMaster corp ON corp.Corporate_ID = lo.B2BAgentID AND lo.AgentType = 'C'
    CROSS APPLY (SELECT
        CASE WHEN rdoc.DoctorId IS NOT NULL THEN 'D' + CAST(rdoc.DoctorId AS VARCHAR(10))
             WHEN rd.ReferralDoctorId IS NOT NULL THEN 'R' + CAST(rd.ReferralDoctorId AS VARCHAR(10)) ELSE 'SELF' END AS DoctorKey,
        COALESCE(NULLIF(LTRIM(RTRIM(ISNULL(rdoc.NamePrefix + ' ', '') + rdoc.FullName)), ''),
                 NULLIF(LTRIM(RTRIM(ISNULL(rd.Salutation, '') + ' ' + ISNULL(rd.DoctorName, ''))), '')) AS DoctorName) dk
    OUTER APPLY (SELECT COUNT(1) AS TestCount FROM dbo.LabOrderItem loi WHERE loi.LabOrderId = lo.LabOrderId AND (loi.IsActive = 1 OR lo.IsActive = 0)) items
    OUTER APPLY (SELECT SUM(ISNULL(bc.CancelledAmount, 0) - ISNULL(bc.DiscountAdjusted, 0)) AS CancelledAmount FROM dbo.BillCancellation bc
                  WHERE bc.ModuleCode = 'LAB' AND bc.ModuleRefId = lo.LabOrderId AND bc.IsActive = 1) canc
    WHERE lo.BranchId = @BranchId
      AND lo.OrderDate >= @From AND lo.OrderDate < @To
      AND (@BillingType IS NULL OR (@BillingType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@BillingType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0))
      AND (@CreatedBy IS NULL OR lo.CreatedBy = @CreatedBy)
      AND (@Search IS NULL OR lo.BillNo LIKE '%' + @Search + '%' OR lo.TokenNo LIKE '%' + @Search + '%'
           OR p.PatientCode LIKE '%' + @Search + '%' OR p.PhoneNumber LIKE '%' + @Search + '%'
           OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%'
           OR me.ExecutiveName LIKE '%' + @Search + '%' OR rdoc.FullName LIKE '%' + @Search + '%');
    DELETE FROM #R WHERE NOT (@AnyEx = 1 OR ExecKey IN (SELECT ExecKey FROM @Ex));
    IF @ExecType IS NOT NULL DELETE FROM #R WHERE ISNULL(ExecutiveType, '') <> @ExecType;
    UPDATE #R SET DueAmount = CASE WHEN IsCancelled = 0 AND NetAmount - PaidAmount > 0 THEN NetAmount - PaidAmount ELSE 0 END;

    -- the executives of the scope (with or without business in the period)
    SELECT 'E' + CAST(e.ExecutiveId AS VARCHAR(10)) AS ExecKey, e.ExecutiveName, e.ExecutiveCode, e.ExecutiveType, e.MonthlyTarget, e.IsActive,
           CAST(0 AS DECIMAL(18, 2)) AS PeriodTarget, CAST(0 AS DECIMAL(18, 1)) AS VisitTarget, 0 AS VisitCount, CAST(NULL AS VARCHAR(10)) AS Frequency
    INTO #E
    FROM dbo.MarketingExecutive e
    WHERE e.CompanyId = @Company AND e.IsDeleted = 0 AND e.ExecutiveType = 'LAB'
      AND (@ExecType IS NULL OR e.ExecutiveType = @ExecType)
      AND (@AnyEx = 1 OR 'E' + CAST(e.ExecutiveId AS VARCHAR(10)) IN (SELECT ExecKey FROM @Ex))
      AND (e.IsActive = 1 OR EXISTS (SELECT 1 FROM #R r WHERE r.ExecKey = 'E' + CAST(e.ExecutiveId AS VARCHAR(10))));

    -- 2446: targets from LAB > Marketing Executive Sales Target (this branch): each bucket pro-rated by the days of the period inside it
    UPDATE x SET PeriodTarget = ISNULL(t.Sales, 0), VisitTarget = ISNULL(t.Visit, 0), Frequency = t.Frequency,
                 VisitCount = (SELECT COUNT(1) FROM dbo.fn_Mkt_TargetVisits(@From, @To) tv   -- 2482
                               WHERE tv.BranchId = @BranchId AND 'E' + CAST(tv.ExecutiveId AS VARCHAR(10)) = x.ExecKey)
    FROM #E x
    OUTER APPLY (SELECT SUM(b.SalesTarget * o.Days / (DATEDIFF(DAY, b.FromDate, b.ToDate) + 1.0)) AS Sales,
                        SUM(b.VisitTarget * o.Days / (DATEDIFF(DAY, b.FromDate, b.ToDate) + 1.0)) AS Visit,
                        MAX(mt.Frequency) AS Frequency
                 FROM dbo.MarketingTarget mt
                 JOIN dbo.MarketingTargetBucket b ON b.TargetId = mt.TargetId
                 CROSS APPLY (SELECT DATEDIFF(DAY, CASE WHEN b.FromDate > @FromDate THEN b.FromDate ELSE @FromDate END,
                                                   CASE WHEN b.ToDate < @ToDate THEN b.ToDate ELSE @ToDate END) + 1 AS Days) o
                 WHERE mt.BranchId = @BranchId AND 'E' + CAST(mt.ExecutiveId AS VARCHAR(10)) = x.ExecKey
                   AND b.FromDate <= @ToDate AND b.ToDate >= @FromDate) t;

    -- RS1 summary
    SELECT COUNT(1) AS BillCount, COUNT(DISTINCT PatientCode) AS PatientCount, COUNT(DISTINCT CASE WHEN DoctorKey <> 'SELF' THEN DoctorKey END) AS DoctorCount,
           (SELECT COUNT(1) FROM #E) AS ExecutiveCount, COUNT(DISTINCT CASE WHEN ExecKey <> 'NONE' THEN ExecKey END) AS ExecutivesWithBusiness,
           SUM(CASE WHEN ExecKey = 'NONE' THEN 1 ELSE 0 END) AS UntaggedBills,
           ISNULL(SUM(TestCount), 0) AS TestCount, ISNULL(SUM(BillAmount), 0) AS BillAmount, ISNULL(SUM(DiscountAmount), 0) AS DiscountAmount,
           ISNULL(SUM(CancelledAmount), 0) AS CancelledAmount, ISNULL(SUM(NetAmount), 0) AS NetAmount, ISNULL(SUM(PaidAmount), 0) AS PaidAmount,
           ISNULL(SUM(DueAmount), 0) AS DueAmount,
           ISNULL(SUM(CASE WHEN ExecKey <> 'NONE' THEN NetAmount END), 0) AS TaggedNetAmount,
           CAST(ISNULL((SELECT SUM(PeriodTarget) FROM #E), 0) AS DECIMAL(18, 2)) AS PeriodTarget,
           CAST(ISNULL((SELECT SUM(VisitTarget) FROM #E), 0) AS DECIMAL(18, 1)) AS VisitTarget, ISNULL((SELECT SUM(VisitCount) FROM #E), 0) AS VisitCount,
           CAST(@Months AS DECIMAL(9, 2)) AS PeriodMonths
    FROM #R;

    -- RS2 groups: byExecutive (every executive of the scope + Not tagged) and byDoctor (executive -> doctor)
    SELECT 'byExecutive' AS GroupKey, x.ExecKey, x.ExecutiveName, x.ExecutiveCode, x.ExecutiveType, x.MonthlyTarget, x.IsActive,
           x.PeriodTarget,
           CAST(NULL AS VARCHAR(20)) AS DoctorKey, CAST(NULL AS NVARCHAR(200)) AS DoctorName,
           ISNULL(b.DoctorCount, 0) AS DoctorCount, ISNULL(b.BillCount, 0) AS BillCount, ISNULL(b.PatientCount, 0) AS PatientCount, ISNULL(b.TestCount, 0) AS TestCount,
           ISNULL(b.BillAmount, 0) AS BillAmount, ISNULL(b.DiscountAmount, 0) AS DiscountAmount, ISNULL(b.CancelledAmount, 0) AS CancelledAmount,
           ISNULL(b.NetAmount, 0) AS NetAmount, ISNULL(b.PaidAmount, 0) AS PaidAmount, ISNULL(b.DueAmount, 0) AS DueAmount,
           CAST(CASE WHEN x.PeriodTarget > 0 THEN ISNULL(b.NetAmount, 0) * 100 / x.PeriodTarget END AS DECIMAL(9, 1)) AS AchievementPct,
           CASE WHEN x.ExecKey = 'NONE' THEN 1 ELSE 0 END AS SortOrder,
           x.VisitTarget, x.VisitCount, CAST(CASE WHEN x.VisitTarget > 0 THEN x.VisitCount * 100.0 / x.VisitTarget END AS DECIMAL(9, 1)) AS VisitAchievementPct, x.Frequency
    FROM (SELECT ExecKey, ExecutiveName, ExecutiveCode, ExecutiveType, MonthlyTarget, IsActive, PeriodTarget, VisitTarget, VisitCount, Frequency FROM #E
          UNION ALL
          SELECT 'NONE', 'Not tagged', NULL, NULL, 0, CAST(1 AS BIT), 0, 0, 0, NULL WHERE @ExecType IS NULL AND (@AnyEx = 1 OR EXISTS (SELECT 1 FROM @Ex WHERE ExecKey = 'NONE'))) x
    OUTER APPLY (SELECT COUNT(DISTINCT CASE WHEN r.DoctorKey <> 'SELF' THEN r.DoctorKey END) AS DoctorCount, COUNT(1) AS BillCount, COUNT(DISTINCT r.PatientCode) AS PatientCount,
                        SUM(r.TestCount) AS TestCount, SUM(r.BillAmount) AS BillAmount, SUM(r.DiscountAmount) AS DiscountAmount, SUM(r.CancelledAmount) AS CancelledAmount,
                        SUM(r.NetAmount) AS NetAmount, SUM(r.PaidAmount) AS PaidAmount, SUM(r.DueAmount) AS DueAmount
                 FROM #R r WHERE r.ExecKey = x.ExecKey) b
    UNION ALL
    SELECT 'byDoctor', r.ExecKey, MAX(r.ExecutiveName), MAX(r.ExecutiveCode), MAX(r.ExecutiveType), NULL, NULL, NULL,
           r.DoctorKey, MAX(r.RefDoctorName), 1, COUNT(1), COUNT(DISTINCT r.PatientCode), SUM(r.TestCount),
           SUM(r.BillAmount), SUM(r.DiscountAmount), SUM(r.CancelledAmount), SUM(r.NetAmount), SUM(r.PaidAmount), SUM(r.DueAmount), NULL,
           CASE WHEN r.ExecKey = 'NONE' THEN 1 ELSE 0 END, NULL, NULL, NULL, NULL
    FROM #R r GROUP BY r.ExecKey, r.DoctorKey
    ORDER BY GroupKey DESC, SortOrder, NetAmount DESC, ExecutiveName;

    -- RS3 bills (executive, doctor, date)
    SELECT * FROM #R ORDER BY CASE WHEN ExecKey = 'NONE' THEN 1 ELSE 0 END, ExecutiveName, RefDoctorName, BillDate, LabOrderId;

    -- RS4 options: the company's executives, and Not tagged
    SELECT 'executive' AS FilterKey, 'E' + CAST(e.ExecutiveId AS VARCHAR(10)) AS Value,
           e.ExecutiveName + N' — ' + CASE e.ExecutiveType WHEN 'MED' THEN N'MED (Pharmacy)' ELSE e.ExecutiveType END + N' (' + e.ExecutiveCode + N')'
               + CASE WHEN e.IsActive = 0 THEN N' · inactive' ELSE N'' END AS Text
    FROM dbo.MarketingExecutive e WHERE e.CompanyId = @Company AND e.IsDeleted = 0 AND e.ExecutiveType = 'LAB'
    UNION ALL SELECT 'executive', 'NONE', N'Not tagged'
    ORDER BY 3;

    -- RS5 lines of the bills (tests / profiles / packages, cancelled ones marked, misc charges)
    SELECT x.LabOrderId, ROW_NUMBER() OVER (PARTITION BY x.LabOrderId ORDER BY x.Kind, x.ItemId) AS LineSeq, x.TestCode, x.TestName, x.ItemType, x.Rate, x.IsCancelled
      FROM (
    SELECT loi.LabOrderId, 0 AS Kind, loi.LabOrderItemId AS ItemId,
           CASE WHEN loi.Type = 'P' THEN pkg.Profile_Code ELSE lim.Test_Code END AS TestCode,
           ISNULL(CASE WHEN loi.Type = 'P' THEN pkg.Profile_Name ELSE lim.Test_Name END, 'Unknown test') AS TestName,
           CASE WHEN loi.Type = 'P' THEN 'Package' WHEN ISNULL(lim.Is_Profile_Test, 0) = 1 THEN 'Profile' ELSE 'Test' END AS ItemType,
           CAST(CASE WHEN r.BillingType = 'B2B' THEN ISNULL(loi.B2BRate, ISNULL(loi.Price, 0)) ELSE ISNULL(loi.Price, 0) END AS DECIMAL(18, 2)) AS Rate,
           CAST(CASE WHEN loi.IsActive = 0 THEN 1 ELSE 0 END AS BIT) AS IsCancelled
      FROM #R r JOIN dbo.LabOrderItem loi ON loi.LabOrderId = r.LabOrderId
      LEFT JOIN dbo.LabInvestigationProfileHeader pkg ON pkg.Profile_ID = loi.InvestigationId AND loi.Type = 'P'
      LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = loi.InvestigationId AND ISNULL(loi.Type, 'I') <> 'P'
    UNION ALL
    SELECT mc.LabOrderId, 1, mc.LabOrderMiscChargeId, 'MISC', mc.ChargeName, 'Misc', CAST(ISNULL(mc.NetAmount, mc.Amount) AS DECIMAL(18, 2)),
           CAST(CASE WHEN mc.IsActive = 0 THEN 1 ELSE 0 END AS BIT)
      FROM #R r JOIN dbo.LabOrderMiscCharge mc ON mc.LabOrderId = r.LabOrderId
      ) x
     ORDER BY x.LabOrderId, LineSeq;

    DROP TABLE #R; DROP TABLE #E;
END;
GO

-- usp_Api_LabReport_MonthlyGrowth: 4 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_MonthlyGrowth
    @BranchId     INT,
    @FromMonth    DATE,          -- any day of the first month
    @ToMonth      DATE,          -- any day of the last month
    @AllBranches  BIT = 0,
    @UserId       INT = NULL,
    @IsSuperAdmin BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;

    SET @FromMonth = DATEFROMPARTS(YEAR(@FromMonth), MONTH(@FromMonth), 1);
    SET @ToMonth   = DATEFROMPARTS(YEAR(@ToMonth), MONTH(@ToMonth), 1);
    IF @ToMonth < @FromMonth BEGIN DECLARE @sw DATE = @FromMonth; SET @FromMonth = @ToMonth; SET @ToMonth = @sw; END
    IF DATEDIFF(MONTH, @FromMonth, @ToMonth) > 23
        THROW 50020, 'Please select up to 24 months.', 1;

    DECLARE @LoadFrom DATETIME = DATEADD(MONTH, -12, @FromMonth);           -- same month last year
    DECLARE @To       DATETIME = DATEADD(MONTH, 1, @ToMonth);

    -- ── branches in scope ────────────────────────────────────────────────────
    DECLARE @Br TABLE (BranchId INT PRIMARY KEY, BranchName NVARCHAR(200));
    IF ISNULL(@AllBranches, 0) = 1
        INSERT INTO @Br
        SELECT b.BranchID, b.BranchName
        FROM dbo.Branchmaster b
        WHERE b.IsActive = 1
          AND b.CompanyId = (SELECT CompanyId FROM dbo.Branchmaster WHERE BranchID = @BranchId)
          AND (ISNULL(@IsSuperAdmin, 0) = 1
               OR EXISTS (SELECT 1 FROM dbo.UserBranches ub WHERE ub.UserId = @UserId AND ub.BranchID = b.BranchID AND ISNULL(ub.IsActive, 1) = 1));
    ELSE
        INSERT INTO @Br SELECT BranchID, BranchName FROM dbo.Branchmaster WHERE BranchID = @BranchId;

    -- ── the months (range + 12 before it) ────────────────────────────────────
    CREATE TABLE #M (MonthStart DATE PRIMARY KEY, InRange BIT);
    DECLARE @m DATE = CAST(@LoadFrom AS DATE);
    WHILE @m <= @ToMonth
    BEGIN
        INSERT #M VALUES (@m, CASE WHEN @m >= @FromMonth THEN 1 ELSE 0 END);
        SET @m = DATEADD(MONTH, 1, @m);
    END

    -- ── bills ────────────────────────────────────────────────────────────────
    SELECT lo.LabOrderId, lo.BranchId, lo.PatientId,
           DATEFROMPARTS(YEAR(lo.OrderDate), MONTH(lo.OrderDate), 1) AS MonthStart,
           CAST(ISNULL(lo.IsB2B, 0) AS BIT) AS IsB2B, CAST(lo.IsActive AS BIT) AS IsActive,
           CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN ISNULL(lo.B2BTotal, lo.TotalAmount) ELSE ISNULL(ph.NetAmount, lo.TotalAmount) END AS DECIMAL(18, 2)) AS NetAmount,
           CAST(ISNULL(ph.TotalPaid, 0) AS DECIMAL(18, 2)) AS PaidAmount,
           ph.PaymentHeaderId,
           lo.AgentType, lo.B2BAgentID, lo.RefDoctorId, lo.ReferralDoctorId, lo.MarketingExecutiveId
    INTO #O
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
    INNER JOIN @Br br ON br.BranchId = lo.BranchId
    LEFT  JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    WHERE lo.OrderDate >= @LoadFrom AND lo.OrderDate < @To;
    CREATE CLUSTERED INDEX IX_O ON #O (LabOrderId);

    -- bill lines: MRP and the line's share of the bill's net (as Owner MIS)
    SELECT o.LabOrderId, li.LabOrderItemId, li.InvestigationId AS TestId, CAST(CASE WHEN li.[Type] = 'P' THEN 1 ELSE 0 END AS BIT) AS IsPackage,
           o.MonthStart, o.IsB2B,
           CASE WHEN li.[Type] = 'P' THEN 'Packages' ELSE ISNULL(dm.DeptName, 'Not set') END AS Department,
           CAST(li.Price AS DECIMAL(18, 2)) AS Mrp,
           CAST(CASE WHEN o.IsB2B = 1 THEN ISNULL(li.B2BRate, li.Price) ELSE COALESCE(pli.NetLineAmount, li.Price) END AS DECIMAL(18, 4)) AS Basis,
           o.NetAmount AS BillNet
    INTO #L
    FROM #O o
    INNER JOIN dbo.LabOrderItem li ON li.LabOrderId = o.LabOrderId AND li.IsActive = 1
    LEFT  JOIN dbo.LabInvestigationMaster lim ON li.[Type] <> 'P' AND lim.Test_ID = li.InvestigationId
    LEFT  JOIN dbo.DepartmentMaster dm ON dm.DeptId = lim.Department_ID
    LEFT  JOIN dbo.PaymentLineItem pli ON pli.PaymentHeaderId = o.PaymentHeaderId AND pli.ModuleLineRefId = li.LabOrderItemId AND pli.IsActive = 1
    WHERE o.IsActive = 1;

    ALTER TABLE #L ADD NetLine DECIMAL(18, 2);
    ;WITH s AS (SELECT LabOrderId, SUM(Basis) AS SumBasis FROM #L GROUP BY LabOrderId)
    UPDATE l SET NetLine = CAST(CASE WHEN s.SumBasis > 0 THEN l.Basis * l.BillNet / s.SumBasis ELSE 0 END AS DECIMAL(18, 2))
    FROM #L l INNER JOIN s ON s.LabOrderId = l.LabOrderId;

    -- cost of the tests billed (same rules as Owner MIS, SQLScripts/2250 / 2449):
    --   actual    = consumption runs recorded for the line on its own bill (re-runs included);
    --   estimated = an in-house test billed but not run yet, at its current BOM cost; outsourced tests have no BOM cost;
    --   kits      = one collection kit per sample type collected in-house (estimated).
    SELECT l.LabOrderItemId, l.LabOrderId, CASE WHEN l.IsPackage = 1 THEN pd.Test_ID ELSE l.TestId END AS UnitTestId,
           CASE WHEN l.IsPackage = 1 THEN l.TestId END AS PackageId
    INTO #LU
    FROM #L l
    LEFT JOIN dbo.LabInvestigationProfileDetail pd ON l.IsPackage = 1 AND pd.Profile_ID = l.TestId AND ISNULL(pd.IsDeleted, 0) = 0
    WHERE l.IsPackage = 0 OR pd.Test_ID IS NOT NULL;

    ALTER TABLE #LU ADD ActualCost DECIMAL(18, 2), Runs INT, Outsourced BIT, EstCost DECIMAL(18, 2);
    UPDATE u SET ActualCost = ISNULL(x.Cost, 0), Runs = ISNULL(x.Runs, 0),
                 Outsourced = CASE WHEN ISNULL(m.Is_Outsourced, 0) = 1
                                     OR EXISTS (SELECT 1 FROM dbo.SampleCollection sc
                                                LEFT JOIN dbo.LabInvestigationProfileHeader ph ON ph.Profile_ID = sc.ProfileId
                                                WHERE sc.Laborderid = u.LabOrderId AND ISNULL(sc.IsoutSource, 0) = 1
                                                  AND (sc.InvestigationID = u.UnitTestId OR ph.Test_ID = u.UnitTestId)) THEN 1 ELSE 0 END,
                 EstCost = dbo.ufn_Qc_TestMaterialCost(u.UnitTestId, NULL)
    FROM #LU u
    LEFT JOIN dbo.LabInvestigationMaster m ON m.Test_ID = u.UnitTestId
    OUTER APPLY (SELECT SUM(c.MaterialCost) AS Cost, COUNT(1) AS Runs
                 FROM dbo.QcConsumption c
                 WHERE c.LabOrderId = u.LabOrderId AND c.TestId = u.UnitTestId AND ISNULL(c.PackageId, 0) = ISNULL(u.PackageId, 0)) x;

    -- per bill: tests, MRP, material (actual + not run yet) and kits
    ALTER TABLE #O ADD Tests INT NOT NULL DEFAULT 0, Mrp DECIMAL(18, 2) NOT NULL DEFAULT 0,
                       ActualCost DECIMAL(18, 2) NOT NULL DEFAULT 0, PendingCost DECIMAL(18, 2) NOT NULL DEFAULT 0, KitCost DECIMAL(18, 2) NOT NULL DEFAULT 0;
    UPDATE o SET Tests = x.Tests, Mrp = x.Mrp
    FROM #O o INNER JOIN (SELECT LabOrderId, COUNT(1) AS Tests, SUM(Mrp) AS Mrp FROM #L GROUP BY LabOrderId) x ON x.LabOrderId = o.LabOrderId;
    UPDATE o SET ActualCost = x.ActualCost, PendingCost = x.PendingCost
    FROM #O o INNER JOIN (SELECT LabOrderId, SUM(ActualCost) AS ActualCost,
                                 SUM(CASE WHEN Runs = 0 AND Outsourced = 0 THEN ISNULL(EstCost, 0) ELSE 0 END) AS PendingCost
                          FROM #LU GROUP BY LabOrderId) x ON x.LabOrderId = o.LabOrderId;
    UPDATE o SET KitCost = ISNULL((SELECT SUM(ISNULL(dbo.ufn_Qc_SampleKitCost(s.SampleTypeId), 0))
                                   FROM (SELECT DISTINCT m.Sample_Type_ID AS SampleTypeId
                                         FROM dbo.SampleCollection sc
                                         INNER JOIN dbo.LabInvestigationMaster m ON m.Test_ID = sc.InvestigationID
                                         WHERE sc.Laborderid = o.LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0
                                           AND ISNULL(sc.IsoutSource, 0) = 0 AND m.Sample_Type_ID IS NOT NULL) s), 0)
    FROM #O o WHERE o.IsActive = 1;

    -- new patients: the month of the patient's first active LAB bill ever (any branch)
    SELECT f.PatientId, DATEFROMPARTS(YEAR(f.FirstBill), MONTH(f.FirstBill), 1) AS FirstMonth
    INTO #NP
    FROM (SELECT lo.PatientId, MIN(lo.OrderDate) AS FirstBill FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
          WHERE lo.IsActive = 1 AND lo.PatientId IN (SELECT PatientId FROM #O WHERE IsActive = 1)
          GROUP BY lo.PatientId) f;

    -- receipts (receipt date); wallet deductions apart
    SELECT DATEFROMPARTS(YEAR(COALESCE(pd.PaymentDate, pd.CreatedDate)), MONTH(COALESCE(pd.PaymentDate, pd.CreatedDate)), 1) AS MonthStart,
           pd.PaidAmount,
           CAST(CASE WHEN ISNULL(pd.TransactionRef, '') LIKE 'WALLET-DEBIT-%' THEN 1 ELSE 0 END AS BIT) AS FromWallet
    INTO #P
    FROM dbo.PaymentDetail pd
    INNER JOIN dbo.PaymentHeader ph ON ph.PaymentHeaderId = pd.PaymentHeaderId AND ph.ModuleCode = 'LAB' AND ph.IsActive = 1
    INNER JOIN @Br br ON br.BranchId = ph.BranchId
    WHERE pd.IsActive = 1 AND COALESCE(pd.PaymentDate, pd.CreatedDate) >= @LoadFrom AND COALESCE(pd.PaymentDate, pd.CreatedDate) < @To;

    -- RS1 months
    SELECT CONVERT(VARCHAR(7), m.MonthStart, 23) AS Month, m.InRange,
           ISNULL(b.Bills, 0) AS Bills, ISNULL(b.B2CBills, 0) AS B2CBills, ISNULL(b.B2BBills, 0) AS B2BBills,
           ISNULL(b.CancelledBills, 0) AS CancelledBills,
           ISNULL(b.Patients, 0) AS Patients,
           ISNULL((SELECT COUNT(1) FROM #NP np WHERE np.FirstMonth = m.MonthStart), 0) AS NewPatients,
           ISNULL(b.Tests, 0) AS Tests,
           ISNULL(b.Mrp, 0) AS Mrp,
           ISNULL(b.Discount, 0) AS Discount, ISNULL(b.PartnerMargin, 0) AS PartnerMargin,
           ISNULL(b.Net, 0) AS NetRevenue, ISNULL(b.B2CNet, 0) AS B2CRevenue, ISNULL(b.B2BNet, 0) AS B2BRevenue,
           ISNULL(b.ActualCost, 0) AS MaterialActual, ISNULL(b.PendingCost, 0) AS MaterialPending, ISNULL(b.KitCost, 0) AS KitCost,
           ISNULL(b.ActualCost, 0) + ISNULL(b.PendingCost, 0) + ISNULL(b.KitCost, 0) AS MaterialCost,
           ISNULL(b.Net, 0) - ISNULL(b.ActualCost, 0) - ISNULL(b.PendingCost, 0) - ISNULL(b.KitCost, 0) AS GrossProfit,
           ISNULL(b.Due, 0) AS DueOnBills,
           ISNULL((SELECT SUM(p.PaidAmount) FROM #P p WHERE p.MonthStart = m.MonthStart AND p.FromWallet = 0), 0) AS Collected,
           ISNULL((SELECT SUM(p.PaidAmount) FROM #P p WHERE p.MonthStart = m.MonthStart AND p.FromWallet = 1), 0) AS PaidFromWallet,
           ISNULL((SELECT SUM(r.RefundAmount) FROM dbo.BillRefund r
                   INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = r.ModuleRefId
                   INNER JOIN @Br br ON br.BranchId = lo.BranchId
                   WHERE r.ModuleCode = 'LAB' AND r.IsActive = 1 AND ISNULL(r.Status, 'P') = 'P'
                     AND r.RefundDate >= m.MonthStart AND r.RefundDate < DATEADD(MONTH, 1, m.MonthStart)), 0) AS Refunds,
           ISNULL((SELECT SUM(bc.CancelledAmount) FROM dbo.BillCancellation bc
                   INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = bc.ModuleRefId
                   INNER JOIN @Br br ON br.BranchId = lo.BranchId
                   WHERE bc.ModuleCode = 'LAB' AND bc.IsActive = 1
                     AND bc.CancellationDate >= m.MonthStart AND bc.CancellationDate < DATEADD(MONTH, 1, m.MonthStart)), 0) AS CancelledAmount,
           DAY(EOMONTH(m.MonthStart)) AS DaysInMonth,
           CASE WHEN m.MonthStart = DATEFROMPARTS(YEAR(GETDATE()), MONTH(GETDATE()), 1) THEN DAY(GETDATE())
                WHEN m.MonthStart > CAST(GETDATE() AS DATE) THEN 0 ELSE DAY(EOMONTH(m.MonthStart)) END AS DaysElapsed
    FROM #M m
    OUTER APPLY (SELECT SUM(CASE WHEN o.IsActive = 1 THEN 1 ELSE 0 END) AS Bills,
                        SUM(CASE WHEN o.IsActive = 1 AND o.IsB2B = 0 THEN 1 ELSE 0 END) AS B2CBills,
                        SUM(CASE WHEN o.IsActive = 1 AND o.IsB2B = 1 THEN 1 ELSE 0 END) AS B2BBills,
                        SUM(CASE WHEN o.IsActive = 0 THEN 1 ELSE 0 END) AS CancelledBills,
                        COUNT(DISTINCT CASE WHEN o.IsActive = 1 THEN o.PatientId END) AS Patients,
                        SUM(CASE WHEN o.IsActive = 1 THEN o.Tests END) AS Tests,
                        SUM(CASE WHEN o.IsActive = 1 THEN o.Mrp END) AS Mrp,
                        SUM(CASE WHEN o.IsActive = 1 AND o.IsB2B = 0 AND o.Mrp > o.NetAmount THEN o.Mrp - o.NetAmount ELSE 0 END) AS Discount,
                        SUM(CASE WHEN o.IsActive = 1 AND o.IsB2B = 1 AND o.Mrp > o.NetAmount THEN o.Mrp - o.NetAmount ELSE 0 END) AS PartnerMargin,
                        SUM(CASE WHEN o.IsActive = 1 THEN o.NetAmount END) AS Net,
                        SUM(CASE WHEN o.IsActive = 1 AND o.IsB2B = 0 THEN o.NetAmount END) AS B2CNet,
                        SUM(CASE WHEN o.IsActive = 1 AND o.IsB2B = 1 THEN o.NetAmount END) AS B2BNet,
                        SUM(CASE WHEN o.IsActive = 1 THEN o.ActualCost END) AS ActualCost,
                        SUM(CASE WHEN o.IsActive = 1 THEN o.PendingCost END) AS PendingCost,
                        SUM(CASE WHEN o.IsActive = 1 THEN o.KitCost END) AS KitCost,
                        SUM(CASE WHEN o.IsActive = 1 AND o.NetAmount > o.PaidAmount THEN o.NetAmount - o.PaidAmount ELSE 0 END) AS Due
                 FROM #O o WHERE o.MonthStart = m.MonthStart) b
    ORDER BY m.MonthStart;

    -- RS2 departments by month (range months only)
    SELECT CONVERT(VARCHAR(7), l.MonthStart, 23) AS Month, l.Department, COUNT(1) AS Tests, SUM(l.NetLine) AS Net
    FROM #L l WHERE l.MonthStart >= @FromMonth
    GROUP BY l.MonthStart, l.Department
    ORDER BY l.MonthStart, Net DESC;

    -- RS3 branches by month (range months only)
    SELECT CONVERT(VARCHAR(7), o.MonthStart, 23) AS Month, br.BranchName AS Branch,
           COUNT(1) AS Bills, SUM(o.NetAmount) AS Net
    FROM #O o INNER JOIN @Br br ON br.BranchId = o.BranchId
    WHERE o.IsActive = 1 AND o.MonthStart >= @FromMonth
    GROUP BY o.MonthStart, br.BranchName
    ORDER BY o.MonthStart, Net DESC;

    -- RS4 referring doctor by month (as Owner MIS "By referring doctor")
    SELECT CONVERT(VARCHAR(7), o.MonthStart, 23) AS Month,
           ISNULL(COALESCE(NULLIF(LTRIM(RTRIM(ISNULL(d.NamePrefix, '') + ' ' + ISNULL(d.FullName, ''))), ''),
                           NULLIF(LTRIM(RTRIM(ISNULL(rd.Salutation, '') + ' ' + ISNULL(rd.DoctorName, ''))), '')), 'Self / walk-in') AS Doctor,
           COUNT(1) AS Bills, SUM(o.NetAmount) AS Net
    FROM #O o
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = o.RefDoctorId
    LEFT JOIN dbo.ReferralDoctorMaster rd ON rd.ReferralDoctorId = o.ReferralDoctorId
    WHERE o.IsActive = 1 AND o.MonthStart >= @FromMonth
    GROUP BY o.MonthStart, o.RefDoctorId, o.ReferralDoctorId, d.NamePrefix, d.FullName, rd.Salutation, rd.DoctorName
    ORDER BY o.MonthStart, Net DESC;

    -- RS5 B2B partner by month (as Owner MIS "By B2B partner")
    SELECT CONVERT(VARCHAR(7), o.MonthStart, 23) AS Month,
           ISNULL(CASE o.AgentType WHEN 'F' THEN f.Franchise_Name ELSE c.Corporate_Name END, 'Unknown partner')
             + CASE o.AgentType WHEN 'F' THEN ' (Franchise)' WHEN 'C' THEN ' (Corporate)' ELSE '' END AS Partner,
           COUNT(1) AS Bills, SUM(o.NetAmount) AS Net
    FROM #O o
    LEFT JOIN dbo.LabFranchiseMaster f ON o.AgentType = 'F' AND f.Franchise_ID = o.B2BAgentID
    LEFT JOIN dbo.CorporateMaster c ON o.AgentType = 'C' AND c.Corporate_ID = o.B2BAgentID
    WHERE o.IsActive = 1 AND o.IsB2B = 1 AND o.MonthStart >= @FromMonth
    GROUP BY o.MonthStart, o.AgentType, o.B2BAgentID, f.Franchise_Name, c.Corporate_Name
    ORDER BY o.MonthStart, Net DESC;

    -- RS6 LAB marketing executive by month (executive stored on the bill, as Owner MIS "By marketing executive")
    SELECT CONVERT(VARCHAR(7), o.MonthStart, 23) AS Month,
           ISNULL(e.ExecutiveName, N'Not tagged') AS Executive,
           COUNT(1) AS Bills, SUM(o.NetAmount) AS Net
    FROM #O o
    LEFT JOIN dbo.MarketingExecutive e ON e.ExecutiveId = o.MarketingExecutiveId AND e.IsDeleted = 0 AND e.ExecutiveType = 'LAB'
    WHERE o.IsActive = 1 AND o.MonthStart >= @FromMonth
    GROUP BY o.MonthStart, e.ExecutiveId, e.ExecutiveName
    ORDER BY o.MonthStart, Net DESC;

    -- RS7 meta
    SELECT (SELECT COUNT(1) FROM @Br) AS BranchCount,
           CONVERT(VARCHAR(7), @FromMonth, 23) AS FromMonth, CONVERT(VARCHAR(7), @ToMonth, 23) AS ToMonth;

    DROP TABLE #M; DROP TABLE #O; DROP TABLE #L; DROP TABLE #LU; DROP TABLE #NP; DROP TABLE #P;
END;
GO

-- usp_Api_LabReport_OutstandingDues: 1 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_OutstandingDues
    @BranchId      INT,
    @FromDate      DATE,
    @ToDate        DATE,
    @AgeBucket     VARCHAR(10)   = NULL,   -- 0-2 / 3-7 / 8-30 / 30+
    @CreatedBy     INT           = NULL,
    @Search        NVARCHAR(100) = NULL,
    @UserId        INT           = NULL,
    @IsAdmin       BIT           = 0,
    @IsSuperAdmin  BIT           = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    IF ISNULL(@IsAdmin, 0) = 0 AND ISNULL(@IsSuperAdmin, 0) = 0 SET @CreatedBy = @UserId;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @AgeBucket = NULLIF(LTRIM(RTRIM(@AgeBucket)), '');

    SELECT
        lo.LabOrderId, lo.BillNo, lo.TokenNo, lo.OrderDate AS BillDate,
        CONVERT(VARCHAR(10), CAST(lo.OrderDate AS DATE), 23) AS BillDay,
        DATEDIFF(DAY, lo.OrderDate, GETDATE()) AS AgeDays,
        CASE WHEN DATEDIFF(DAY, lo.OrderDate, GETDATE()) <= 2 THEN '0-2'
             WHEN DATEDIFF(DAY, lo.OrderDate, GETDATE()) <= 7 THEN '3-7'
             WHEN DATEDIFF(DAY, lo.OrderDate, GETDATE()) <= 30 THEN '8-30'
             ELSE '30+' END AS AgeBucket,
        p.PatientId, p.PatientCode,
        LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        p.PhoneNumber,
        CAST(ISNULL(ph.NetAmount, lo.TotalAmount) AS DECIMAL(18, 2)) AS NetAmount,
        CAST(ISNULL(ph.TotalPaid, 0) AS DECIMAL(18, 2)) AS PaidAmount,
        -- due = net - paid (the stored BalanceDue is not always updated after a cancellation)
        CAST(ISNULL(ph.NetAmount, lo.TotalAmount) - ISNULL(ph.TotalPaid, 0) AS DECIMAL(18, 2)) AS DueAmount,
        pay.LastPaymentDate,
        rep.TotalTests, rep.ApprovedTests,
        CAST(CASE WHEN rep.ApprovedTests > 0 THEN 1 ELSE 0 END AS BIT) AS ReportHeld,   -- approved result waiting on the due
        lo.CreatedBy AS CreatedById,
        ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), ISNULL(u.Username, 'System')) AS CreatedBy
    INTO #R
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
    INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT  JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    LEFT  JOIN dbo.Users u ON u.Id = lo.CreatedBy
    OUTER APPLY (SELECT MAX(pd.PaymentDate) AS LastPaymentDate FROM dbo.PaymentDetail pd
                  WHERE pd.PaymentHeaderId = ph.PaymentHeaderId AND pd.IsActive = 1) pay
    OUTER APPLY (SELECT COUNT(1) AS TotalTests,
                        SUM(CASE WHEN led.ReportStatusId = 5 THEN 1 ELSE 0 END) AS ApprovedTests
                   FROM dbo.SampleCollection sc
                   LEFT JOIN dbo.labentrydetails led ON led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1
                  WHERE sc.Laborderid = lo.LabOrderId AND sc.Is_Active = 1 AND ISNULL(sc.Iscancelled, 0) = 0) rep
    WHERE lo.BranchId = @BranchId
      AND lo.IsActive = 1
      AND ISNULL(lo.IsB2B, 0) = 0
      AND lo.OrderDate >= @From AND lo.OrderDate < @To
      AND ISNULL(ph.NetAmount, lo.TotalAmount) - ISNULL(ph.TotalPaid, 0) > 0
      AND (@CreatedBy IS NULL OR lo.CreatedBy = @CreatedBy)
      AND (@Search IS NULL OR lo.BillNo LIKE '%' + @Search + '%' OR lo.TokenNo LIKE '%' + @Search + '%'
           OR p.PatientCode LIKE '%' + @Search + '%' OR p.PhoneNumber LIKE '%' + @Search + '%'
           OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%');

    IF @AgeBucket IS NOT NULL DELETE FROM #R WHERE AgeBucket <> @AgeBucket;

    -- RS1 summary
    SELECT COUNT(1) AS BillCount, COUNT(DISTINCT PatientId) AS PatientCount,
           ISNULL(SUM(DueAmount), 0) AS DueAmount, ISNULL(SUM(NetAmount), 0) AS NetAmount, ISNULL(SUM(PaidAmount), 0) AS PaidAmount,
           ISNULL(SUM(CASE WHEN AgeBucket = '0-2'  THEN DueAmount END), 0) AS Due0to2,
           ISNULL(SUM(CASE WHEN AgeBucket = '3-7'  THEN DueAmount END), 0) AS Due3to7,
           ISNULL(SUM(CASE WHEN AgeBucket = '8-30' THEN DueAmount END), 0) AS Due8to30,
           ISNULL(SUM(CASE WHEN AgeBucket = '30+'  THEN DueAmount END), 0) AS Due30Plus,
           SUM(CASE WHEN ReportHeld = 1 THEN 1 ELSE 0 END) AS ReportsHeld,
           ISNULL(MAX(AgeDays), 0) AS OldestDays
    FROM #R;

    -- RS2 groups
    SELECT 'byAgeBucket' AS GroupKey, NULL AS GroupId, AgeBucket AS GroupName,
           CASE AgeBucket WHEN '0-2' THEN 1 WHEN '3-7' THEN 2 WHEN '8-30' THEN 3 ELSE 4 END AS SortOrder,
           COUNT(1) AS BillCount, SUM(NetAmount) AS NetAmount, SUM(PaidAmount) AS PaidAmount, SUM(DueAmount) AS DueAmount, MAX(AgeDays) AS OldestDays
    FROM #R GROUP BY AgeBucket
    UNION ALL
    SELECT 'byPatient', PatientId, PatientName + ' (' + ISNULL(PatientCode, '') + ')', 0,
           COUNT(1), SUM(NetAmount), SUM(PaidAmount), SUM(DueAmount), MAX(AgeDays)
    FROM #R GROUP BY PatientId, PatientName, PatientCode
    UNION ALL
    SELECT 'byCreatedBy', CreatedById, CreatedBy, 0, COUNT(1), SUM(NetAmount), SUM(PaidAmount), SUM(DueAmount), MAX(AgeDays)
    FROM #R GROUP BY CreatedById, CreatedBy
    UNION ALL
    SELECT 'byDate', NULL, BillDay, 0, COUNT(1), SUM(NetAmount), SUM(PaidAmount), SUM(DueAmount), MAX(AgeDays)
    FROM #R GROUP BY BillDay
    ORDER BY GroupKey, SortOrder, GroupName;

    -- RS3 rows (oldest first: that is what gets followed up)
    SELECT * FROM #R ORDER BY AgeDays DESC, DueAmount DESC;

    -- RS4 filter options
    SELECT DISTINCT 'createdBy' AS FilterKey, CAST(CreatedById AS VARCHAR(20)) AS Value, CreatedBy AS Text FROM #R WHERE CreatedById IS NOT NULL;

    DROP TABLE #R;
END;
GO

-- usp_Api_LabReport_OwnerMis: 5 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_OwnerMis
    @BranchId     INT,
    @FromDate     DATE,
    @ToDate       DATE,
    @AllBranches  BIT = 0,
    @UserId       INT = NULL,
    @IsSuperAdmin BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    IF @ToDate < @FromDate BEGIN DECLARE @sw DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @sw; END
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    DECLARE @Days INT = DATEDIFF(DAY, @FromDate, @ToDate) + 1;
    DECLARE @PrevFrom DATETIME = DATEADD(DAY, -@Days, @From), @PrevTo DATETIME = @From;
    DECLARE @ByMonth BIT = CASE WHEN @Days > 62 THEN 1 ELSE 0 END;

    -- ── branches in scope ────────────────────────────────────────────────────
    DECLARE @Br TABLE (BranchId INT PRIMARY KEY, BranchName NVARCHAR(200));
    IF ISNULL(@AllBranches, 0) = 1
        INSERT INTO @Br
        SELECT b.BranchID, b.BranchName
        FROM dbo.Branchmaster b
        WHERE b.IsActive = 1
          AND b.CompanyId = (SELECT CompanyId FROM dbo.Branchmaster WHERE BranchID = @BranchId)
          AND (ISNULL(@IsSuperAdmin, 0) = 1
               OR EXISTS (SELECT 1 FROM dbo.UserBranches ub WHERE ub.UserId = @UserId AND ub.BranchID = b.BranchID AND ISNULL(ub.IsActive, 1) = 1));
    ELSE
        INSERT INTO @Br SELECT BranchID, BranchName FROM dbo.Branchmaster WHERE BranchID = @BranchId;

    -- ── bills of the period (and of the previous period, for growth) ─────────
    SELECT lo.LabOrderId, lo.BranchId, lo.OrderDate, lo.PatientId,
           CAST(ISNULL(lo.IsB2B, 0) AS BIT) AS IsB2B, lo.AgentType, lo.B2BAgentID, lo.RefDoctorId, lo.ReferralDoctorId, lo.MarketingExecutiveId /* 2449 */,
           CAST(lo.IsActive AS BIT) AS IsActive,
           CAST(CASE WHEN lo.OrderDate >= @From THEN 1 ELSE 0 END AS BIT) AS InPeriod,
           CAST(lo.TotalAmount + ISNULL(lo.MiscAmount, 0) + ISNULL(lo.MiscGstAmount, 0) AS DECIMAL(18, 2)) AS GrossAmount /* 2240: + misc charges with GST */,
           CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN ISNULL(lo.B2BTotal, lo.TotalAmount) ELSE ISNULL(ph.NetAmount, lo.TotalAmount) END AS DECIMAL(18, 2)) AS NetAmount,
           CAST(ISNULL(ph.TotalPaid, 0) AS DECIMAL(18, 2)) AS PaidAmount,
           ph.PaymentHeaderId
    INTO #O
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
    INNER JOIN @Br br ON br.BranchId = lo.BranchId
    LEFT  JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    WHERE lo.OrderDate >= @PrevFrom AND lo.OrderDate < @To;

    ALTER TABLE #O ADD DueAmount DECIMAL(18, 2);
    UPDATE #O SET DueAmount = CASE WHEN IsActive = 0 OR NetAmount - PaidAmount < 0 THEN 0 ELSE NetAmount - PaidAmount END;

    -- ── bill lines of the period: revenue per test (lines of a bill add up to the bill's net) ──
    SELECT o.LabOrderId, o.BranchId, o.IsB2B, li.LabOrderItemId,
           CASE WHEN li.[Type] = 'P' THEN 'Package' WHEN ISNULL(lim.Is_Profile_Test, 0) = 1 THEN 'Profile' ELSE 'Test' END AS Kind,
           COALESCE(CASE WHEN li.[Type] = 'P' THEN h.Profile_Code END, lim.Test_Code, '') AS TestCode,
           COALESCE(CASE WHEN li.[Type] = 'P' THEN h.Profile_Name END, lim.Test_Name, 'Item ' + CAST(li.InvestigationId AS VARCHAR(20))) AS TestName,
           CASE WHEN li.[Type] = 'P' THEN 'Packages' ELSE ISNULL(dm.DeptName, 'Not set') END AS Department,
           CAST(li.Price AS DECIMAL(18, 2)) AS Mrp,
           CAST(CASE WHEN o.IsB2B = 1 THEN ISNULL(li.B2BRate, li.Price) ELSE COALESCE(pli.NetLineAmount, li.Price) END AS DECIMAL(18, 4)) AS Basis,
           o.NetAmount AS BillNet
    INTO #L
    FROM #O o
    INNER JOIN dbo.LabOrderItem li ON li.LabOrderId = o.LabOrderId AND li.IsActive = 1
    LEFT  JOIN dbo.LabInvestigationMaster lim ON li.[Type] <> 'P' AND lim.Test_ID = li.InvestigationId
    LEFT  JOIN dbo.LabInvestigationProfileHeader h ON li.[Type] = 'P' AND h.Profile_ID = li.InvestigationId
    LEFT  JOIN dbo.DepartmentMaster dm ON dm.DeptId = lim.Department_ID
    LEFT  JOIN dbo.PaymentLineItem pli ON pli.PaymentHeaderId = o.PaymentHeaderId AND pli.ModuleLineRefId = li.LabOrderItemId AND pli.IsActive = 1
    WHERE o.InPeriod = 1 AND o.IsActive = 1;

    ALTER TABLE #L ADD NetLine DECIMAL(18, 2), Discount DECIMAL(18, 2), PartnerMargin DECIMAL(18, 2);
    ;WITH s AS (SELECT LabOrderId, SUM(Basis) AS SumBasis FROM #L GROUP BY LabOrderId)
    UPDATE l SET NetLine = CAST(CASE WHEN s.SumBasis > 0 THEN l.Basis * l.BillNet / s.SumBasis ELSE 0 END AS DECIMAL(18, 2))
    FROM #L l INNER JOIN s ON s.LabOrderId = l.LabOrderId;
    UPDATE #L SET Discount = CASE WHEN IsB2B = 0 THEN Mrp - NetLine ELSE 0 END,
                  PartnerMargin = CASE WHEN IsB2B = 1 THEN Mrp - NetLine ELSE 0 END;

    -- ── 2250: cost of the tests billed in the period (BOM consumption, SQLScripts/2249) ──
    -- actual    = the consumption runs recorded for the line on its own bill (re-runs included, at the cost of each run),
    --             wherever and whenever the test was run (cost follows the bill, as revenue does);
    -- estimated = an in-house test billed but not run yet, at its current BOM cost (shown apart as "not run yet").
    -- A package line is its member tests / profile tests; an outsourced test has no BOM cost.
    ALTER TABLE #L ADD TestId INT, IsPackage BIT NOT NULL DEFAULT 0, ActualCost DECIMAL(18, 2) NOT NULL DEFAULT 0,
                       PendingCost DECIMAL(18, 2) NOT NULL DEFAULT 0, Runs INT NOT NULL DEFAULT 0, Reruns INT NOT NULL DEFAULT 0,
                       PendingTests INT NOT NULL DEFAULT 0, NoBomTests INT NOT NULL DEFAULT 0;
    UPDATE l SET TestId = li.InvestigationId, IsPackage = CASE WHEN li.[Type] = 'P' THEN 1 ELSE 0 END
    FROM #L l INNER JOIN dbo.LabOrderItem li ON li.LabOrderItemId = l.LabOrderItemId;

    SELECT l.LabOrderItemId, l.LabOrderId, CASE WHEN l.IsPackage = 1 THEN pd.Test_ID ELSE l.TestId END AS UnitTestId,
           CASE WHEN l.IsPackage = 1 THEN l.TestId END AS PackageId
    INTO #LU
    FROM #L l
    LEFT JOIN dbo.LabInvestigationProfileDetail pd ON l.IsPackage = 1 AND pd.Profile_ID = l.TestId AND ISNULL(pd.IsDeleted, 0) = 0
    WHERE l.IsPackage = 0 OR pd.Test_ID IS NOT NULL;

    ALTER TABLE #LU ADD ActualCost DECIMAL(18, 2), Runs INT, Reruns INT, NoBomRuns INT, Outsourced BIT, EstCost DECIMAL(18, 2);
    UPDATE u SET ActualCost = ISNULL(x.Cost, 0), Runs = ISNULL(x.Runs, 0), Reruns = ISNULL(x.Reruns, 0), NoBomRuns = ISNULL(x.NoBom, 0),
                 Outsourced = CASE WHEN ISNULL(m.Is_Outsourced, 0) = 1
                                     OR EXISTS (SELECT 1 FROM dbo.SampleCollection sc
                                                LEFT JOIN dbo.LabInvestigationProfileHeader ph ON ph.Profile_ID = sc.ProfileId
                                                WHERE sc.Laborderid = u.LabOrderId AND ISNULL(sc.IsoutSource, 0) = 1
                                                  AND (sc.InvestigationID = u.UnitTestId OR ph.Test_ID = u.UnitTestId)) THEN 1 ELSE 0 END,
                 EstCost = dbo.ufn_Qc_TestMaterialCost(u.UnitTestId, NULL)
    FROM #LU u
    LEFT JOIN dbo.LabInvestigationMaster m ON m.Test_ID = u.UnitTestId
    OUTER APPLY (SELECT SUM(c.MaterialCost) AS Cost, COUNT(1) AS Runs, SUM(CASE WHEN c.RunNo > 1 THEN 1 ELSE 0 END) AS Reruns,
                        SUM(CASE WHEN c.Status = 'NO_BOM' THEN 1 ELSE 0 END) AS NoBom
                 FROM dbo.QcConsumption c
                 WHERE c.LabOrderId = u.LabOrderId AND c.TestId = u.UnitTestId AND ISNULL(c.PackageId, 0) = ISNULL(u.PackageId, 0)) x;

    UPDATE l SET ActualCost = x.ActualCost, PendingCost = x.PendingCost, Runs = x.Runs, Reruns = x.Reruns,
                 PendingTests = x.PendingTests, NoBomTests = x.NoBomTests
    FROM #L l
    INNER JOIN (SELECT LabOrderItemId, SUM(ActualCost) AS ActualCost,
                       SUM(CASE WHEN Runs = 0 AND Outsourced = 0 THEN ISNULL(EstCost, 0) ELSE 0 END) AS PendingCost,
                       SUM(Runs) AS Runs, SUM(Reruns) AS Reruns,
                       SUM(CASE WHEN Runs = 0 AND Outsourced = 0 AND EstCost IS NOT NULL THEN 1 ELSE 0 END) AS PendingTests,
                       SUM(CASE WHEN Outsourced = 0 AND ((Runs > 0 AND NoBomRuns = Runs) OR (Runs = 0 AND EstCost IS NULL)) THEN 1 ELSE 0 END) AS NoBomTests
                FROM #LU GROUP BY LabOrderItemId) x ON x.LabOrderItemId = l.LabOrderItemId;

    -- per bill: tests, MRP and partner margin of its lines (for the doctor and partner tables)
    ALTER TABLE #O ADD Tests INT NOT NULL DEFAULT 0, LineMrp DECIMAL(18, 2) NOT NULL DEFAULT 0, LineMargin DECIMAL(18, 2) NOT NULL DEFAULT 0;
    UPDATE o SET Tests = x.Tests, LineMrp = x.Mrp, LineMargin = x.Margin
    FROM #O o INNER JOIN (SELECT LabOrderId, COUNT(1) AS Tests, SUM(Mrp) AS Mrp, SUM(PartnerMargin) AS Margin FROM #L GROUP BY LabOrderId) x
         ON x.LabOrderId = o.LabOrderId;

    -- 2250: cost per bill = BOM material of its lines + collection kits (estimated: one kit per sample type collected in-house)
    ALTER TABLE #O ADD MaterialCost DECIMAL(18, 2) NOT NULL DEFAULT 0, KitCost DECIMAL(18, 2) NOT NULL DEFAULT 0;
    UPDATE o SET MaterialCost = ISNULL((SELECT SUM(l.ActualCost + l.PendingCost) FROM #L l WHERE l.LabOrderId = o.LabOrderId), 0),
                 KitCost = ISNULL((SELECT SUM(ISNULL(dbo.ufn_Qc_SampleKitCost(s.SampleTypeId), 0))
                                   FROM (SELECT DISTINCT m.Sample_Type_ID AS SampleTypeId
                                         FROM dbo.SampleCollection sc
                                         INNER JOIN dbo.LabInvestigationMaster m ON m.Test_ID = sc.InvestigationID
                                         WHERE sc.Laborderid = o.LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0
                                           AND ISNULL(sc.IsoutSource, 0) = 0 AND m.Sample_Type_ID IS NOT NULL) s), 0)
    FROM #O o WHERE o.InPeriod = 1 AND o.IsActive = 1;

    -- ── tests approved in the period: lab TAT (received at lab -> approval) against the TAT hours (dbo.ufn_LabReport_TatUnits) ──
    SELECT ISNULL(dm.DeptName, 'Not set') AS Department, t.LabHours AS Hours,
           CAST(CASE WHEN t.TatStatus IN ('ONTIME', 'BREACH') THEN 1 ELSE 0 END AS BIT) AS HasTarget,
           CAST(CASE WHEN t.TatStatus = 'ONTIME' THEN 1 ELSE 0 END AS BIT) AS Within
    INTO #T
    FROM dbo.ufn_LabReport_TatUnits(@From, @To) t
    INNER JOIN @Br br ON br.BranchId = t.HolderBranchId
    LEFT  JOIN dbo.DepartmentMaster dm ON dm.DeptId = t.DepartmentId;

    -- ── quality: specimens collected / rejected / sent for re-collection (as LR-11), retests ──
    SELECT l.ToStatusId, l.RejectionReasonId, l.RejectionReason,
           COALESCE(l.BarcodeNo, CASE WHEN l.ProfileId IS NOT NULL THEN CONCAT('P', l.LabOrderId, '-', l.ProfileId) ELSE CONCAT('S', l.SampleCollectionId) END) AS SpecimenKey
    INTO #Q
    FROM dbo.LabSampleStatusLog l
    INNER JOIN @Br br ON br.BranchId = l.BranchId
    WHERE l.ToStatusId IN (2, 3, 4) AND l.ChangedOn >= @From AND l.ChangedOn < @To;

    DECLARE @Specimens INT = (SELECT COUNT(DISTINCT SpecimenKey) FROM #Q WHERE ToStatusId = 2);
    DECLARE @Rejected INT = (SELECT COUNT(DISTINCT SpecimenKey) FROM #Q WHERE ToStatusId = 4);
    DECLARE @Recollect INT = (SELECT COUNT(DISTINCT SpecimenKey) FROM #Q WHERE ToStatusId = 3);
    DECLARE @Retests INT = (SELECT COUNT(1) FROM dbo.LabReportUnapproval u
                            INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = u.LabOrderId
                            INNER JOIN @Br br ON br.BranchId = lo.BranchId
                            WHERE u.Action = 'RETEST' AND u.UnapprovedDate >= @From AND u.UnapprovedDate < @To);

    -- ── money received in the period (receipt date); wallet deductions are shown apart (paid earlier as top-ups) ──
    SELECT pd.PaidAmount, ISNULL(pm.MethodName, 'Unknown') AS Mode,
           CAST(CASE WHEN ISNULL(pd.TransactionRef, '') LIKE 'WALLET-DEBIT-%' THEN 1 ELSE 0 END AS BIT) AS FromWallet,
           CAST(CASE WHEN COALESCE(pd.PaymentDate, pd.CreatedDate) >= @From THEN 1 ELSE 0 END AS BIT) AS InPeriod,
           ph.BranchId, COALESCE(pd.PaymentDate, pd.CreatedDate) AS PaidOn
    INTO #P
    FROM dbo.PaymentDetail pd
    INNER JOIN dbo.PaymentHeader ph ON ph.PaymentHeaderId = pd.PaymentHeaderId AND ph.ModuleCode = 'LAB' AND ph.IsActive = 1
    INNER JOIN @Br br ON br.BranchId = ph.BranchId
    LEFT  JOIN dbo.PaymentMethodMaster pm ON pm.PaymentMethodId = pd.PaymentMethodId
    WHERE pd.IsActive = 1 AND COALESCE(pd.PaymentDate, pd.CreatedDate) >= @PrevFrom AND COALESCE(pd.PaymentDate, pd.CreatedDate) < @To;

    DECLARE @Refunds DECIMAL(18, 2) = (SELECT ISNULL(SUM(r.RefundAmount), 0) FROM dbo.BillRefund r
                                       INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = r.ModuleRefId
                                       INNER JOIN @Br br ON br.BranchId = lo.BranchId
                                       WHERE r.ModuleCode = 'LAB' AND r.IsActive = 1 AND ISNULL(r.Status, 'P') = 'P'
                                         AND r.RefundDate >= @From AND r.RefundDate < @To);

    DECLARE @CancelledAmount DECIMAL(18, 2) = (SELECT ISNULL(SUM(bc.CancelledAmount), 0) FROM dbo.BillCancellation bc
                                               INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = bc.ModuleRefId
                                               INNER JOIN @Br br ON br.BranchId = lo.BranchId
                                               WHERE bc.ModuleCode = 'LAB' AND bc.IsActive = 1 AND bc.CancellationDate >= @From AND bc.CancellationDate < @To);

    -- ── outstanding today (all open bills of the branches), for ageing ───────
    SELECT CAST(ISNULL(lo.IsB2B, 0) AS BIT) AS IsB2B, DATEDIFF(DAY, lo.OrderDate, GETDATE()) AS AgeDays,
           CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN ISNULL(lo.B2BTotal, lo.TotalAmount) ELSE ISNULL(ph.NetAmount, lo.TotalAmount) END
                - ISNULL(ph.TotalPaid, 0) AS DECIMAL(18, 2)) AS Due
    INTO #D
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
    INNER JOIN @Br br ON br.BranchId = lo.BranchId
    LEFT  JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    WHERE lo.IsActive = 1;
    DELETE FROM #D WHERE Due <= 0;

    -- RS1 summary
    SELECT
        (SELECT COUNT(1) FROM @Br) AS BranchCount,
        SUM(CASE WHEN InPeriod = 1 AND IsActive = 1 THEN 1 ELSE 0 END) AS BillCount,
        SUM(CASE WHEN InPeriod = 1 AND IsActive = 1 AND IsB2B = 0 THEN 1 ELSE 0 END) AS B2CBills,
        SUM(CASE WHEN InPeriod = 1 AND IsActive = 1 AND IsB2B = 1 THEN 1 ELSE 0 END) AS B2BBills,
        SUM(CASE WHEN InPeriod = 1 AND IsActive = 0 THEN 1 ELSE 0 END) AS CancelledBills,
        @CancelledAmount AS CancelledAmount,
        COUNT(DISTINCT CASE WHEN InPeriod = 1 AND IsActive = 1 THEN PatientId END) AS PatientCount,
        (SELECT COUNT(1) FROM #L) AS TestCount,
        (SELECT ISNULL(SUM(Mrp), 0) FROM #L) AS GrossAmount,
        (SELECT ISNULL(SUM(Discount), 0) FROM #L) AS DiscountAmount,
        (SELECT ISNULL(SUM(PartnerMargin), 0) FROM #L) AS PartnerMargin,
        ISNULL(SUM(CASE WHEN InPeriod = 1 AND IsActive = 1 THEN NetAmount END), 0) AS NetRevenue,
        ISNULL(SUM(CASE WHEN InPeriod = 1 AND IsActive = 1 AND IsB2B = 0 THEN NetAmount END), 0) AS B2CRevenue,
        ISNULL(SUM(CASE WHEN InPeriod = 1 AND IsActive = 1 AND IsB2B = 1 THEN NetAmount END), 0) AS B2BRevenue,
        ISNULL(SUM(CASE WHEN InPeriod = 1 AND IsActive = 1 THEN PaidAmount END), 0) AS CollectedOnPeriodBills,
        ISNULL(SUM(CASE WHEN InPeriod = 1 AND IsActive = 1 THEN DueAmount END), 0) AS PeriodBillsDue,
        (SELECT ISNULL(SUM(PaidAmount), 0) FROM #P WHERE InPeriod = 1 AND FromWallet = 0) AS Collected,
        (SELECT ISNULL(SUM(PaidAmount), 0) FROM #P WHERE InPeriod = 1 AND FromWallet = 1) AS PaidFromWallet,
        @Refunds AS Refunds,
        (SELECT ISNULL(SUM(Due), 0) FROM #D) AS OutstandingNow,
        -- previous period of the same length, for growth
        SUM(CASE WHEN InPeriod = 0 AND IsActive = 1 THEN 1 ELSE 0 END) AS PrevBillCount,
        ISNULL(SUM(CASE WHEN InPeriod = 0 AND IsActive = 1 THEN NetAmount END), 0) AS PrevNetRevenue,
        COUNT(DISTINCT CASE WHEN InPeriod = 0 AND IsActive = 1 THEN PatientId END) AS PrevPatientCount,
        (SELECT ISNULL(SUM(PaidAmount), 0) FROM #P WHERE InPeriod = 0 AND FromWallet = 0) AS PrevCollected,
        (SELECT COUNT(1) FROM #T) AS ReportsApproved,
        (SELECT COUNT(1) FROM #T WHERE HasTarget = 1) AS TatTests,
        (SELECT COUNT(1) FROM #T WHERE Within = 1) AS TatWithin,
        (SELECT CAST(AVG(Hours) AS DECIMAL(10, 1)) FROM #T WHERE Hours IS NOT NULL) AS TatAvgHours,
        @Specimens AS SpecimensCollected, @Rejected AS SpecimensRejected, @Recollect AS SpecimensRecollect, @Retests AS Retests,
        -- 2250: cost and gross profit of the tests billed in the period
        (SELECT ISNULL(SUM(ActualCost), 0) FROM #L) AS MaterialActual,
        (SELECT ISNULL(SUM(PendingCost), 0) FROM #L) AS MaterialPending,
        ISNULL(SUM(CASE WHEN InPeriod = 1 AND IsActive = 1 THEN KitCost END), 0) AS KitCost,
        (SELECT ISNULL(SUM(Runs), 0) FROM #L) AS TestRuns, (SELECT ISNULL(SUM(Reruns), 0) FROM #L) AS Reruns,
        (SELECT ISNULL(SUM(PendingTests), 0) FROM #L) AS PendingTests, (SELECT ISNULL(SUM(NoBomTests), 0) FROM #L) AS NoBomTests,
        (SELECT ISNULL(SUM(c.MaterialCost), 0) FROM dbo.QcConsumption c INNER JOIN @Br br ON br.BranchId = c.BranchId
          WHERE c.ConsumedOn >= @From AND c.ConsumedOn < @To) AS ConsumedInPeriod,
        @Days AS PeriodDays,
        CONVERT(VARCHAR(10), CAST(@PrevFrom AS DATE), 23) AS PrevFrom,
        CONVERT(VARCHAR(10), DATEADD(DAY, -1, CAST(@PrevTo AS DATE)), 23) AS PrevTo
    FROM #O;

    -- RS2 trend: billed / collected per day (per month for long periods)
    ;WITH b AS (
        SELECT CASE WHEN @ByMonth = 1 THEN CONVERT(VARCHAR(7), OrderDate, 23) ELSE CONVERT(VARCHAR(10), OrderDate, 23) END AS Bucket,
               COUNT(1) AS Bills, SUM(NetAmount) AS Billed
        FROM #O WHERE InPeriod = 1 AND IsActive = 1
        GROUP BY CASE WHEN @ByMonth = 1 THEN CONVERT(VARCHAR(7), OrderDate, 23) ELSE CONVERT(VARCHAR(10), OrderDate, 23) END),
    c AS (
        SELECT CASE WHEN @ByMonth = 1 THEN CONVERT(VARCHAR(7), PaidOn, 23) ELSE CONVERT(VARCHAR(10), PaidOn, 23) END AS Bucket,
               SUM(PaidAmount) AS Collected
        FROM #P WHERE InPeriod = 1 AND FromWallet = 0
        GROUP BY CASE WHEN @ByMonth = 1 THEN CONVERT(VARCHAR(7), PaidOn, 23) ELSE CONVERT(VARCHAR(10), PaidOn, 23) END)
    SELECT COALESCE(b.Bucket, c.Bucket) AS Bucket, ISNULL(b.Bills, 0) AS Bills, ISNULL(b.Billed, 0) AS Billed, ISNULL(c.Collected, 0) AS Collected,
           CAST(@ByMonth AS BIT) AS ByMonth
    FROM b FULL OUTER JOIN c ON c.Bucket = b.Bucket
    ORDER BY Bucket;

    -- RS3 revenue by test
    SELECT Kind, TestCode, TestName, Department,
           COUNT(1) AS Tests, SUM(CASE WHEN IsB2B = 0 THEN 1 ELSE 0 END) AS B2CTests, SUM(CASE WHEN IsB2B = 1 THEN 1 ELSE 0 END) AS B2BTests,
           SUM(Mrp) AS Gross, SUM(Discount) AS Discount, SUM(PartnerMargin) AS PartnerMargin, SUM(NetLine) AS Net,
           CAST(SUM(NetLine) / NULLIF(COUNT(1), 0) AS DECIMAL(18, 2)) AS AvgRealised,
           SUM(ActualCost) AS ActualCost, SUM(PendingCost) AS PendingCost, SUM(ActualCost + PendingCost) AS MaterialCost,
           SUM(NetLine) - SUM(ActualCost + PendingCost) AS Profit, SUM(PendingTests) AS PendingTests, SUM(Reruns) AS Reruns, SUM(NoBomTests) AS NoBomTests
    FROM #L GROUP BY Kind, TestCode, TestName, Department
    ORDER BY Net DESC;

    -- RS4 by department: revenue and TAT compliance
    ;WITH r AS (SELECT Department, COUNT(1) AS Tests, SUM(Mrp) AS Gross, SUM(Discount) AS Discount, SUM(PartnerMargin) AS PartnerMargin, SUM(NetLine) AS Net, SUM(ActualCost + PendingCost) AS Cost
                FROM #L GROUP BY Department),
    t AS (SELECT Department, COUNT(1) AS Reported, SUM(CASE WHEN HasTarget = 1 THEN 1 ELSE 0 END) AS TatTests,
                 SUM(CASE WHEN Within = 1 THEN 1 ELSE 0 END) AS TatWithin, CAST(AVG(Hours) AS DECIMAL(10, 1)) AS AvgHours
          FROM #T GROUP BY Department)
    SELECT COALESCE(r.Department, t.Department) AS Department, ISNULL(r.Tests, 0) AS Tests, ISNULL(r.Gross, 0) AS Gross,
           ISNULL(r.Discount, 0) AS Discount, ISNULL(r.PartnerMargin, 0) AS PartnerMargin, ISNULL(r.Net, 0) AS Net,
           ISNULL(r.Cost, 0) AS MaterialCost, ISNULL(r.Net, 0) - ISNULL(r.Cost, 0) AS Profit,
           ISNULL(t.Reported, 0) AS Reported, ISNULL(t.TatTests, 0) AS TatTests, ISNULL(t.TatWithin, 0) AS TatWithin, t.AvgHours
    FROM r FULL OUTER JOIN t ON t.Department = r.Department
    ORDER BY ISNULL(r.Net, 0) DESC;

    -- RS5 by referring doctor
    SELECT COALESCE(NULLIF(LTRIM(RTRIM(ISNULL(d.NamePrefix + ' ', '') + d.FullName)), ''),
                    NULLIF(LTRIM(RTRIM(ISNULL(rd.Salutation, '') + ' ' + ISNULL(rd.DoctorName, ''))), ''), 'Self / walk-in') AS Doctor,
           COUNT(1) AS Bills, COUNT(DISTINCT o.PatientId) AS Patients, SUM(o.Tests) AS Tests,
           SUM(CASE WHEN o.IsB2B = 0 THEN 1 ELSE 0 END) AS B2CBills, SUM(CASE WHEN o.IsB2B = 1 THEN 1 ELSE 0 END) AS B2BBills,
           SUM(o.NetAmount) AS Net, SUM(o.DueAmount) AS Due,
           SUM(o.MaterialCost + o.KitCost) AS Cost, SUM(o.NetAmount) - SUM(o.MaterialCost + o.KitCost) AS Profit
    FROM #O o
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = o.RefDoctorId
    LEFT JOIN dbo.ReferralDoctorMaster rd ON rd.ReferralDoctorId = o.ReferralDoctorId
    WHERE o.InPeriod = 1 AND o.IsActive = 1
    GROUP BY o.RefDoctorId, o.ReferralDoctorId, d.NamePrefix, d.FullName, rd.Salutation, rd.DoctorName
    ORDER BY Net DESC;

    -- RS6 by B2B partner
    SELECT CASE o.AgentType WHEN 'F' THEN 'Franchise' WHEN 'C' THEN 'Corporate' ELSE 'Other' END AS PartnerType,
           CASE o.AgentType WHEN 'F' THEN f.Franchise_Code ELSE c.Corporate_Code END AS PartnerCode,
           ISNULL(CASE o.AgentType WHEN 'F' THEN f.Franchise_Name ELSE c.Corporate_Name END, 'Unknown partner') AS Partner,
           COUNT(1) AS Bills, SUM(o.Tests) AS Tests, SUM(o.LineMrp) AS Mrp, SUM(o.NetAmount) AS Billed, SUM(o.LineMargin) AS MarginGiven,
           SUM(o.PaidAmount) AS Collected, SUM(o.DueAmount) AS Due,
           SUM(o.MaterialCost + o.KitCost) AS Cost, SUM(o.NetAmount) - SUM(o.MaterialCost + o.KitCost) AS Profit
    FROM #O o
    LEFT JOIN dbo.LabFranchiseMaster f ON o.AgentType = 'F' AND f.Franchise_ID = o.B2BAgentID
    LEFT JOIN dbo.CorporateMaster c ON o.AgentType = 'C' AND c.Corporate_ID = o.B2BAgentID
    WHERE o.InPeriod = 1 AND o.IsActive = 1 AND o.IsB2B = 1
    GROUP BY o.AgentType, o.B2BAgentID, f.Franchise_Code, f.Franchise_Name, c.Corporate_Code, c.Corporate_Name
    ORDER BY Billed DESC;

    -- RS7 quality: rejection / re-collection reasons
    SELECT ISNULL(NULLIF(LTRIM(RTRIM(COALESCE(rr.Reason_Text, q.RejectionReason))), ''), 'Not recorded') AS Reason,
           COUNT(DISTINCT CASE WHEN q.ToStatusId = 4 THEN q.SpecimenKey END) AS Rejected,
           COUNT(DISTINCT CASE WHEN q.ToStatusId = 3 THEN q.SpecimenKey END) AS Recollect
    FROM #Q q
    LEFT JOIN dbo.LabSampleRejectionReasonMaster rr ON rr.Reason_ID = q.RejectionReasonId
    WHERE q.ToStatusId IN (3, 4)
    GROUP BY ISNULL(NULLIF(LTRIM(RTRIM(COALESCE(rr.Reason_Text, q.RejectionReason))), ''), 'Not recorded')
    ORDER BY COUNT(DISTINCT q.SpecimenKey) DESC;

    -- RS8 outstanding ageing today (B2C buckets as Outstanding Dues, B2B as B2B Outstanding)
    SELECT Segment, Bucket, SortOrder, COUNT(1) AS Bills, SUM(Due) AS Due
    FROM (SELECT CASE WHEN IsB2B = 1 THEN 'B2B' ELSE 'B2C' END AS Segment,
                 CASE WHEN IsB2B = 0 THEN CASE WHEN AgeDays <= 2 THEN '0-2' WHEN AgeDays <= 7 THEN '3-7' WHEN AgeDays <= 30 THEN '8-30' ELSE '30+' END
                      ELSE CASE WHEN AgeDays <= 30 THEN '0-30' WHEN AgeDays <= 60 THEN '31-60' WHEN AgeDays <= 90 THEN '61-90' ELSE '90+' END END AS Bucket,
                 CASE WHEN IsB2B = 0 THEN CASE WHEN AgeDays <= 2 THEN 1 WHEN AgeDays <= 7 THEN 2 WHEN AgeDays <= 30 THEN 3 ELSE 4 END
                      ELSE CASE WHEN AgeDays <= 30 THEN 1 WHEN AgeDays <= 60 THEN 2 WHEN AgeDays <= 90 THEN 3 ELSE 4 END END AS SortOrder,
                 Due
          FROM #D) x
    GROUP BY Segment, Bucket, SortOrder
    ORDER BY Segment, SortOrder;

    -- RS9 collection by payment mode (receipts of the period)
    SELECT CASE WHEN FromWallet = 1 THEN 'Franchise wallet' ELSE Mode END AS Mode, COUNT(1) AS Receipts, SUM(PaidAmount) AS Amount
    FROM #P WHERE InPeriod = 1
    GROUP BY CASE WHEN FromWallet = 1 THEN 'Franchise wallet' ELSE Mode END
    ORDER BY Amount DESC;

    -- RS10 by branch
    SELECT br.BranchName AS Branch,
           (SELECT COUNT(1) FROM #O o WHERE o.BranchId = br.BranchId AND o.InPeriod = 1 AND o.IsActive = 1) AS Bills,
           (SELECT ISNULL(SUM(o.NetAmount), 0) FROM #O o WHERE o.BranchId = br.BranchId AND o.InPeriod = 1 AND o.IsActive = 1) AS Net,
           (SELECT ISNULL(SUM(p.PaidAmount), 0) FROM #P p WHERE p.BranchId = br.BranchId AND p.InPeriod = 1 AND p.FromWallet = 0) AS Collected,
           (SELECT ISNULL(SUM(o.DueAmount), 0) FROM #O o WHERE o.BranchId = br.BranchId AND o.InPeriod = 1 AND o.IsActive = 1) AS Due,
           (SELECT ISNULL(SUM(o.MaterialCost + o.KitCost), 0) FROM #O o WHERE o.BranchId = br.BranchId AND o.InPeriod = 1 AND o.IsActive = 1) AS Cost,
           (SELECT ISNULL(SUM(o.NetAmount - o.MaterialCost - o.KitCost), 0) FROM #O o WHERE o.BranchId = br.BranchId AND o.InPeriod = 1 AND o.IsActive = 1) AS Profit
    FROM @Br br
    ORDER BY Net DESC;

    -- RS11 2250: items consumed for the tests billed in the period (actual BOM consumption of their runs)
    SELECT i.ItemCode, i.ItemName, cat.CategoryName AS Category, cu.UnitName AS Unit, COUNT(DISTINCT c.ConsumptionId) AS Runs,
           CAST(SUM(cl.Qty) AS DECIMAL(18, 4)) AS Qty, CAST(SUM(cl.LineCost) AS DECIMAL(18, 2)) AS Cost
    FROM dbo.QcConsumption c
    INNER JOIN (SELECT DISTINCT LabOrderId FROM #L) b ON b.LabOrderId = c.LabOrderId
    INNER JOIN dbo.QcConsumptionLine cl ON cl.ConsumptionId = c.ConsumptionId
    INNER JOIN dbo.InvItem i ON i.ItemId = cl.ItemId
    INNER JOIN dbo.InvItemCategory cat ON cat.CategoryId = i.CategoryId
    INNER JOIN dbo.InvUnit cu ON cu.UnitId = i.ConsumptionUnitId
    GROUP BY i.ItemCode, i.ItemName, cat.CategoryName, cu.UnitName
    ORDER BY Cost DESC;

    -- RS12 2449: by LAB marketing executive (the executive stored on the bill, SQLScripts/2445). Every LAB executive of the
    -- company (active, or with business in the period) and "Not tagged". Sales / visit targets of the branches in scope from
    -- LAB > Marketing Executive Sales Target (SQLScripts/2447), each bucket pro-rated by the days of the period inside it;
    -- visits = Doctor Visit Log + Marketing Executive App.
    DECLARE @Co INT = (SELECT CompanyId FROM dbo.Branchmaster WHERE BranchID = @BranchId);
    ;WITH b AS (
        SELECT o.MarketingExecutiveId AS ExecutiveId, COUNT(1) AS Bills, SUM(CASE WHEN o.IsB2B = 0 THEN 1 ELSE 0 END) AS B2CBills,
               SUM(CASE WHEN o.IsB2B = 1 THEN 1 ELSE 0 END) AS B2BBills, COUNT(DISTINCT o.PatientId) AS Patients, SUM(o.Tests) AS Tests,
               COUNT(DISTINCT COALESCE('D' + CAST(o.RefDoctorId AS VARCHAR(10)), 'R' + CAST(o.ReferralDoctorId AS VARCHAR(10)))) AS Doctors,
               SUM(o.LineMrp) AS Mrp, SUM(o.NetAmount) AS Net, SUM(o.PaidAmount) AS Collected, SUM(o.DueAmount) AS Due,
               SUM(o.MaterialCost + o.KitCost) AS Cost
        FROM #O o WHERE o.InPeriod = 1 AND o.IsActive = 1 GROUP BY o.MarketingExecutiveId),
    pv AS (SELECT o.MarketingExecutiveId AS ExecutiveId, SUM(o.NetAmount) AS PrevNet FROM #O o WHERE o.InPeriod = 0 AND o.IsActive = 1 GROUP BY o.MarketingExecutiveId),
    x AS (
        SELECT e.ExecutiveId, e.ExecutiveCode, e.ExecutiveName, e.IsActive FROM dbo.MarketingExecutive e
        WHERE e.CompanyId = @Co AND e.IsDeleted = 0 AND e.ExecutiveType = 'LAB'
          AND (e.IsActive = 1 OR EXISTS (SELECT 1 FROM b WHERE b.ExecutiveId = e.ExecutiveId))
        UNION ALL SELECT NULL, NULL, N'Not tagged', CAST(1 AS BIT) WHERE EXISTS (SELECT 1 FROM b WHERE b.ExecutiveId IS NULL))
    SELECT ISNULL(x.ExecutiveCode, '—') AS ExecutiveCode, x.ExecutiveName AS Executive,
           CASE WHEN x.ExecutiveId IS NULL THEN 'Not tagged' WHEN x.IsActive = 1 THEN 'Active' ELSE 'Inactive' END AS Status,
           (SELECT COUNT(1) FROM dbo.DoctorMaster d WHERE d.MarketingExecutiveId = x.ExecutiveId AND d.IsActive = 1) AS TaggedDoctors,
           ISNULL(b.Doctors, 0) AS Doctors, ISNULL(b.Bills, 0) AS Bills, ISNULL(b.B2CBills, 0) AS B2CBills, ISNULL(b.B2BBills, 0) AS B2BBills,
           ISNULL(b.Patients, 0) AS Patients, ISNULL(b.Tests, 0) AS Tests, ISNULL(b.Mrp, 0) AS Mrp, ISNULL(b.Net, 0) AS Net,
           ISNULL(b.Collected, 0) AS Collected, ISNULL(b.Due, 0) AS Due, ISNULL(b.Cost, 0) AS Cost, ISNULL(b.Net, 0) - ISNULL(b.Cost, 0) AS Profit,
           ISNULL(pv.PrevNet, 0) AS PrevNet,
           CAST(t.Sales AS DECIMAL(18, 2)) AS Target, CAST(t.Visit AS DECIMAL(18, 1)) AS VisitTarget,
           CASE WHEN x.ExecutiveId IS NULL THEN NULL ELSE
               (SELECT COUNT(1) FROM dbo.fn_Mkt_TargetVisits(@From, @To) tv INNER JOIN @Br br ON br.BranchId = tv.BranchId   -- 2482
                 WHERE tv.ExecutiveId = x.ExecutiveId) END AS Visits
    FROM x
    LEFT JOIN b ON (b.ExecutiveId = x.ExecutiveId OR (b.ExecutiveId IS NULL AND x.ExecutiveId IS NULL))
    LEFT JOIN pv ON (pv.ExecutiveId = x.ExecutiveId OR (pv.ExecutiveId IS NULL AND x.ExecutiveId IS NULL))
    OUTER APPLY (SELECT SUM(bk.SalesTarget * o.Days / (DATEDIFF(DAY, bk.FromDate, bk.ToDate) + 1.0)) AS Sales,
                        SUM(bk.VisitTarget * o.Days / (DATEDIFF(DAY, bk.FromDate, bk.ToDate) + 1.0)) AS Visit
                 FROM dbo.MarketingTarget mt
                 INNER JOIN @Br br ON br.BranchId = mt.BranchId
                 INNER JOIN dbo.MarketingTargetBucket bk ON bk.TargetId = mt.TargetId
                 CROSS APPLY (SELECT DATEDIFF(DAY, CASE WHEN bk.FromDate > @FromDate THEN bk.FromDate ELSE @FromDate END,
                                                   CASE WHEN bk.ToDate < @ToDate THEN bk.ToDate ELSE @ToDate END) + 1 AS Days) o
                 WHERE mt.ExecutiveId = x.ExecutiveId AND bk.FromDate <= @ToDate AND bk.ToDate >= @FromDate) t
    ORDER BY CASE WHEN x.ExecutiveId IS NULL THEN 1 ELSE 0 END, ISNULL(b.Net, 0) DESC, x.ExecutiveName;

    DROP TABLE #LU; DROP TABLE #O; DROP TABLE #L; DROP TABLE #T; DROP TABLE #Q; DROP TABLE #P; DROP TABLE #D;
END;
GO

-- usp_Api_LabReport_PatientAnalytics: 4 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_PatientAnalytics
    @BranchId      INT,
    @FromDate      DATE,
    @ToDate        DATE,
    @PatientType   VARCHAR(10)   = NULL,   -- NEW / RETURNING
    @AgeBand       VARCHAR(10)   = NULL,   -- 0-12 / 13-17 / 18-30 / 31-45 / 46-60 / 61+ / UNKNOWN
    @Gender        VARCHAR(10)   = NULL,   -- MALE / FEMALE / OTHER
    @CreatedBy     INT           = NULL,
    @Search        NVARCHAR(100) = NULL,
    @UserId        INT           = NULL,
    @IsAdmin       BIT           = 0,
    @IsSuperAdmin  BIT           = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    DECLARE @OwnOnly BIT = CASE WHEN ISNULL(@IsAdmin, 0) = 0 AND ISNULL(@IsSuperAdmin, 0) = 0 THEN 1 ELSE 0 END;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    IF @OwnOnly = 1 SET @CreatedBy = @UserId;
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @PatientType = NULLIF(UPPER(LTRIM(RTRIM(@PatientType))), '');
    SET @AgeBand = NULLIF(UPPER(LTRIM(RTRIM(@AgeBand))), '');
    SET @Gender = NULLIF(UPPER(LTRIM(RTRIM(@Gender))), '');

    SELECT lo.LabOrderId, lo.PatientId, lo.OrderDate,
           CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN ISNULL(lo.B2BTotal, lo.TotalAmount) ELSE ISNULL(ph.NetAmount, lo.TotalAmount) END AS DECIMAL(18, 2)) AS NetAmount
    INTO #B
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
    LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    WHERE lo.BranchId = @BranchId AND lo.IsActive = 1 AND lo.OrderDate >= @From AND lo.OrderDate < @To
      AND (@CreatedBy IS NULL OR lo.CreatedBy = @CreatedBy);

    -- bill lines: what was done (package / profile / test name)
    SELECT b.PatientId, b.LabOrderId,
           COALESCE(CASE WHEN li.[Type] = 'P' THEN h.Profile_Name END, lim.Test_Name, 'Item ' + CAST(li.InvestigationId AS VARCHAR(20))) AS TestName
    INTO #L
    FROM #B b
    INNER JOIN dbo.LabOrderItem li ON li.LabOrderId = b.LabOrderId AND li.IsActive = 1
    LEFT  JOIN dbo.LabInvestigationMaster lim ON li.[Type] <> 'P' AND lim.Test_ID = li.InvestigationId
    LEFT  JOIN dbo.LabInvestigationProfileHeader h ON li.[Type] = 'P' AND h.Profile_ID = li.InvestigationId;

    SELECT p.PatientId, p.PatientCode,
           LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           p.PhoneNumber,
           CASE WHEN UPPER(LTRIM(RTRIM(ISNULL(p.Gender, '')))) IN ('MALE', 'M') THEN 'MALE'
                WHEN UPPER(LTRIM(RTRIM(ISNULL(p.Gender, '')))) IN ('FEMALE', 'F') THEN 'FEMALE' ELSE 'OTHER' END AS Gender,
           x.Visits, x.Spent, x.FirstInPeriod, x.LastInPeriod,
           (SELECT COUNT(1) FROM #L l WHERE l.PatientId = p.PatientId) AS Tests,
           fv.FirstEver, fv.VisitsEver,
           (SELECT MAX(lo2.OrderDate) FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo2 WHERE lo2.PatientId = p.PatientId AND lo2.BranchId = @BranchId AND lo2.IsActive = 1 AND lo2.OrderDate < @From) AS PreviousVisit,
           CASE WHEN p.DateOfBirth IS NULL THEN NULL
                ELSE DATEDIFF(YEAR, p.DateOfBirth, x.LastInPeriod) - CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, p.DateOfBirth, x.LastInPeriod), p.DateOfBirth) > x.LastInPeriod THEN 1 ELSE 0 END END AS AgeYears,
           (SELECT STRING_AGG(t.TestName, ', ') WITHIN GROUP (ORDER BY t.n DESC, t.TestName)
              FROM (SELECT TOP 3 l.TestName, COUNT(1) AS n FROM #L l WHERE l.PatientId = p.PatientId GROUP BY l.TestName ORDER BY COUNT(1) DESC, l.TestName) t) AS TopTests
    INTO #R
    FROM (SELECT PatientId, COUNT(1) AS Visits, SUM(NetAmount) AS Spent, MIN(OrderDate) AS FirstInPeriod, MAX(OrderDate) AS LastInPeriod
          FROM #B GROUP BY PatientId) x
    INNER JOIN dbo.PatientMaster p ON p.PatientId = x.PatientId
    OUTER APPLY (SELECT MIN(lo1.OrderDate) AS FirstEver, COUNT(1) AS VisitsEver FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo1
                  WHERE lo1.PatientId = p.PatientId AND lo1.BranchId = @BranchId AND lo1.IsActive = 1 AND lo1.OrderDate < @To) fv;

    ALTER TABLE #R ADD PatientType VARCHAR(10), AgeBand VARCHAR(10), AgeBandOrder INT, VisitBand VARCHAR(5), DaysSincePrevious INT;
    UPDATE #R SET PatientType = CASE WHEN FirstEver >= @From THEN 'NEW' ELSE 'RETURNING' END,
                  AgeBand = CASE WHEN AgeYears IS NULL OR AgeYears < 0 THEN 'UNKNOWN' WHEN AgeYears <= 12 THEN '0-12' WHEN AgeYears <= 17 THEN '13-17'
                                 WHEN AgeYears <= 30 THEN '18-30' WHEN AgeYears <= 45 THEN '31-45' WHEN AgeYears <= 60 THEN '46-60' ELSE '61+' END,
                  VisitBand = CASE WHEN Visits >= 3 THEN '3+' ELSE CAST(Visits AS VARCHAR(2)) END,
                  DaysSincePrevious = CASE WHEN PreviousVisit IS NOT NULL THEN DATEDIFF(DAY, PreviousVisit, FirstInPeriod) END;
    UPDATE #R SET AgeBandOrder = CASE AgeBand WHEN '0-12' THEN 1 WHEN '13-17' THEN 2 WHEN '18-30' THEN 3 WHEN '31-45' THEN 4 WHEN '46-60' THEN 5 WHEN '61+' THEN 6 ELSE 7 END;

    IF @PatientType IS NOT NULL DELETE FROM #R WHERE PatientType <> @PatientType;
    IF @AgeBand IS NOT NULL DELETE FROM #R WHERE AgeBand <> @AgeBand;
    IF @Gender IS NOT NULL DELETE FROM #R WHERE Gender <> @Gender;
    IF @Search IS NOT NULL DELETE FROM #R WHERE NOT (PatientCode LIKE '%' + @Search + '%' OR PatientName LIKE '%' + @Search + '%' OR PhoneNumber LIKE '%' + @Search + '%');
    DELETE l FROM #L l WHERE NOT EXISTS (SELECT 1 FROM #R r WHERE r.PatientId = l.PatientId);

    -- RS1 summary
    SELECT COUNT(1) AS Patients,
           SUM(CASE WHEN PatientType = 'NEW' THEN 1 ELSE 0 END) AS NewPatients,
           SUM(CASE WHEN PatientType = 'RETURNING' THEN 1 ELSE 0 END) AS Returning,
           CAST(CASE WHEN COUNT(1) > 0 THEN SUM(CASE WHEN PatientType = 'RETURNING' THEN 1 ELSE 0 END) * 100.0 / COUNT(1) END AS DECIMAL(10, 1)) AS ReturningPct,
           SUM(CASE WHEN Visits >= 2 THEN 1 ELSE 0 END) AS RepeatInPeriod,
           ISNULL(SUM(Visits), 0) AS Visits,
           CAST(AVG(Visits * 1.0) AS DECIMAL(10, 2)) AS AvgVisits,
           ISNULL(SUM(Tests), 0) AS Tests,
           ISNULL(SUM(Spent), 0) AS Revenue,
           CAST(CASE WHEN COUNT(1) > 0 THEN SUM(Spent) / COUNT(1) END AS DECIMAL(18, 2)) AS RevenuePerPatient,
           SUM(CASE WHEN Gender = 'MALE' THEN 1 ELSE 0 END) AS Male,
           SUM(CASE WHEN Gender = 'FEMALE' THEN 1 ELSE 0 END) AS Female,
           SUM(CASE WHEN Gender = 'OTHER' THEN 1 ELSE 0 END) AS OtherGender,
           CAST(AVG(AgeYears * 1.0) AS DECIMAL(10, 1)) AS AvgAge,
           CAST(AVG(DaysSincePrevious * 1.0) AS DECIMAL(10, 1)) AS AvgDaysBetweenVisits,
           (SELECT TOP 1 AgeBand FROM #R WHERE AgeBand <> 'UNKNOWN' GROUP BY AgeBand ORDER BY COUNT(1) DESC, AgeBand) AS TopAgeBand,
           (SELECT TOP 1 TestName FROM #L GROUP BY TestName ORDER BY COUNT(1) DESC, TestName) AS TopTest
    FROM #R;

    -- RS2 groups, each with the top 3 tests of its patients
    ;WITH g AS (
        SELECT 'byType' AS GroupKey, PatientType AS GroupName, CASE PatientType WHEN 'NEW' THEN 0 ELSE 1 END AS SortOrder, PatientId FROM #R
        UNION ALL SELECT 'byAgeBand', AgeBand, AgeBandOrder, PatientId FROM #R
        UNION ALL SELECT 'byGender', Gender, CASE Gender WHEN 'MALE' THEN 0 WHEN 'FEMALE' THEN 1 ELSE 2 END, PatientId FROM #R
        UNION ALL SELECT 'byVisits', VisitBand, CASE VisitBand WHEN '1' THEN 1 WHEN '2' THEN 2 ELSE 3 END, PatientId FROM #R),
    gt AS (
        SELECT g.GroupKey, g.GroupName, l.TestName, COUNT(1) AS n,
               ROW_NUMBER() OVER (PARTITION BY g.GroupKey, g.GroupName ORDER BY COUNT(1) DESC, l.TestName) AS rn
        FROM g INNER JOIN #L l ON l.PatientId = g.PatientId
        GROUP BY g.GroupKey, g.GroupName, l.TestName)
    SELECT g.GroupKey, CAST(NULL AS INT) AS GroupId, CAST(g.GroupName AS NVARCHAR(400)) AS GroupName, MIN(g.SortOrder) AS SortOrder,
           COUNT(1) AS Patients,
           SUM(CASE WHEN r.PatientType = 'NEW' THEN 1 ELSE 0 END) AS NewPatients,
           SUM(CASE WHEN r.PatientType = 'RETURNING' THEN 1 ELSE 0 END) AS Returning,
           SUM(r.Visits) AS Visits, CAST(AVG(r.Visits * 1.0) AS DECIMAL(10, 2)) AS AvgVisits,
           SUM(r.Tests) AS Tests, CAST(SUM(r.Spent) AS DECIMAL(18, 2)) AS Revenue,
           CAST(SUM(r.Spent) / COUNT(1) AS DECIMAL(18, 2)) AS RevenuePerPatient,
           CAST((SELECT STRING_AGG(gt.TestName, ', ') WITHIN GROUP (ORDER BY gt.rn) FROM gt
             WHERE gt.GroupKey = g.GroupKey AND gt.GroupName = g.GroupName AND gt.rn <= 3) AS NVARCHAR(MAX)) AS TopTests
    INTO #G
    FROM g INNER JOIN #R r ON r.PatientId = g.PatientId
    GROUP BY g.GroupKey, g.GroupName;

    -- for the charts of the page (not "Group by" choices): the 10 tests taken by most patients, and patients by day
    -- (new = their first bill at the branch was that day)
    INSERT INTO #G (GroupKey, GroupId, GroupName, SortOrder, Patients, NewPatients, Returning, Visits, AvgVisits, Tests, Revenue, RevenuePerPatient, TopTests)
    SELECT TOP 10 'tests', NULL, l.TestName, 0, COUNT(DISTINCT l.PatientId), NULL, NULL, COUNT(DISTINCT l.LabOrderId), NULL, COUNT(1), NULL, NULL, NULL
    FROM #L l GROUP BY l.TestName ORDER BY COUNT(DISTINCT l.PatientId) DESC, COUNT(1) DESC, l.TestName;

    INSERT INTO #G (GroupKey, GroupId, GroupName, SortOrder, Patients, NewPatients, Returning, Visits, AvgVisits, Tests, Revenue, RevenuePerPatient, TopTests)
    SELECT 'trend', NULL, CONVERT(VARCHAR(10), CAST(b.OrderDate AS DATE), 23), 0,
           COUNT(DISTINCT b.PatientId),
           COUNT(DISTINCT CASE WHEN CAST(r.FirstEver AS DATE) = CAST(b.OrderDate AS DATE) THEN b.PatientId END),
           COUNT(DISTINCT CASE WHEN CAST(r.FirstEver AS DATE) <> CAST(b.OrderDate AS DATE) THEN b.PatientId END),
           COUNT(1), NULL, NULL, SUM(b.NetAmount), NULL, NULL
    FROM #B b INNER JOIN #R r ON r.PatientId = b.PatientId
    GROUP BY CAST(b.OrderDate AS DATE);

    SELECT * FROM #G ORDER BY GroupKey, SortOrder, CASE WHEN GroupKey = 'tests' THEN Patients END DESC, GroupName;

    -- RS3 rows: one per patient, most visits first
    SELECT * FROM #R ORDER BY Visits DESC, Spent DESC, PatientName;

    -- RS4 filter options
    SELECT DISTINCT 'createdBy' AS FilterKey, CAST(u.Id AS VARCHAR(20)) AS Value, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username) AS Text
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo INNER JOIN dbo.Users u ON u.Id = lo.CreatedBy
    WHERE lo.BranchId = @BranchId AND lo.OrderDate >= @From AND lo.OrderDate < @To;

    DROP TABLE #G; DROP TABLE #R; DROP TABLE #L; DROP TABLE #B;
END;
GO

-- usp_Api_LabReport_PatientOrders: 1 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_PatientOrders
    @BranchId      INT,
    @FromDate      DATE,
    @ToDate        DATE,
    @ReportStatus  VARCHAR(10)   = NULL,   -- APPROVED / PARTIAL / INPROGRESS / PENDING / CANCELLED
    @CreatedBy     INT           = NULL,
    @Search        NVARCHAR(100) = NULL,
    @UserId        INT           = NULL,
    @IsAdmin       BIT           = 0,
    @IsSuperAdmin  BIT           = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    IF ISNULL(@IsAdmin, 0) = 0 AND ISNULL(@IsSuperAdmin, 0) = 0 SET @CreatedBy = @UserId;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @ReportStatus = NULLIF(UPPER(LTRIM(RTRIM(@ReportStatus))), '');

    SELECT
        lo.LabOrderId, lo.BillNo, lo.TokenNo, lo.OrderDate AS BillDate,
        CONVERT(VARCHAR(10), CAST(lo.OrderDate AS DATE), 23) AS BillDay,
        CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 'B2B' ELSE 'B2C' END AS BillingType,
        p.PatientId, p.PatientCode,
        LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        p.PhoneNumber, p.Gender,
        COALESCE(NULLIF(LTRIM(RTRIM(ISNULL(rdoc.NamePrefix + ' ', '') + rdoc.FullName)), ''), NULLIF(LTRIM(RTRIM(ISNULL(rd.Salutation, '') + ' ' + ISNULL(rd.DoctorName, ''))), '')) AS ReferralDoctor,
        items.TestNames,
        ISNULL(rep.TotalTests, 0) AS TestCount,
        ISNULL(rep.ApprovedTests, 0) AS ApprovedTests,
        CASE WHEN lo.IsActive = 0 THEN 'CANCELLED'
             WHEN ISNULL(rep.TotalTests, 0) > 0 AND rep.ApprovedTests = rep.TotalTests THEN 'APPROVED'
             WHEN ISNULL(rep.ApprovedTests, 0) > 0 THEN 'PARTIAL'
             WHEN ISNULL(rep.EnteredTests, 0) > 0 THEN 'INPROGRESS'
             ELSE 'PENDING' END AS ReportStatus,
        CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN ISNULL(lo.B2BTotal, lo.TotalAmount) ELSE ISNULL(ph.NetAmount, lo.TotalAmount) END AS DECIMAL(18, 2)) AS NetAmount,
        CAST(ISNULL(ph.TotalPaid, 0) AS DECIMAL(18, 2)) AS PaidAmount,
        CAST(CASE WHEN lo.IsActive = 0 THEN 0
                  WHEN ISNULL(lo.IsB2B, 0) = 1 THEN CASE WHEN ISNULL(lo.B2BTotal, lo.TotalAmount) - ISNULL(ph.TotalPaid, 0) < 0 THEN 0 ELSE ISNULL(lo.B2BTotal, lo.TotalAmount) - ISNULL(ph.TotalPaid, 0) END
                  ELSE CASE WHEN ISNULL(ph.NetAmount, lo.TotalAmount) - ISNULL(ph.TotalPaid, 0) < 0 THEN 0 ELSE ISNULL(ph.NetAmount, lo.TotalAmount) - ISNULL(ph.TotalPaid, 0) END END AS DECIMAL(18, 2)) AS DueAmount,
        ISNULL(prn.PrintCount, 0) AS PrintCount,
        CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.LabReportEmailLog el WHERE el.LabOrderId = lo.LabOrderId AND el.Status = 'Sent') THEN 1 ELSE 0 END AS BIT) AS Emailed,
        lo.CreatedBy AS CreatedById,
        ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), ISNULL(u.Username, 'System')) AS CreatedBy
    INTO #R
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
    INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT  JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    LEFT  JOIN dbo.Users u ON u.Id = lo.CreatedBy
    LEFT  JOIN dbo.ReferralDoctorMaster rd ON rd.ReferralDoctorId = lo.ReferralDoctorId
    LEFT  JOIN dbo.DoctorMaster rdoc ON rdoc.DoctorId = lo.RefDoctorId
    OUTER APPLY (SELECT STRING_AGG(CAST(ISNULL(pkg.Profile_Name, lim.Test_Name) AS NVARCHAR(MAX)), ', ') AS TestNames
                   FROM dbo.LabOrderItem loi
                   LEFT JOIN dbo.LabInvestigationProfileHeader pkg ON pkg.Profile_ID = loi.InvestigationId AND loi.Type = 'P'
                   LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = loi.InvestigationId AND ISNULL(loi.Type, 'I') <> 'P'
                  WHERE loi.LabOrderId = lo.LabOrderId AND (loi.IsActive = 1 OR lo.IsActive = 0)) items
    OUTER APPLY (SELECT COUNT(1) AS TotalTests,
                        SUM(CASE WHEN led.ReportStatusId = 5 THEN 1 ELSE 0 END) AS ApprovedTests,
                        SUM(CASE WHEN LTRIM(RTRIM(ISNULL(led.TestValue, ''))) <> '' THEN 1 ELSE 0 END) AS EnteredTests
                   FROM dbo.SampleCollection sc
                   LEFT JOIN dbo.labentrydetails led ON led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1
                  WHERE sc.Laborderid = lo.LabOrderId AND sc.Is_Active = 1 AND ISNULL(sc.Iscancelled, 0) = 0
                    AND ISNULL(sc.IsoutSource, 0) = 0 AND sc.CollectionstatusID <> 4) rep
    OUTER APPLY (SELECT COUNT(1) AS PrintCount FROM dbo.AuditLogs a
                  WHERE a.ModuleCode = 'LAB' AND a.ActionName = 'LAB.ReportPrinted' AND a.ReferenceId = lo.LabOrderId) prn
    WHERE lo.BranchId = @BranchId
      AND lo.OrderDate >= @From AND lo.OrderDate < @To
      AND (@CreatedBy IS NULL OR lo.CreatedBy = @CreatedBy)
      AND (@Search IS NULL OR lo.BillNo LIKE '%' + @Search + '%' OR lo.TokenNo LIKE '%' + @Search + '%'
           OR p.PatientCode LIKE '%' + @Search + '%' OR p.PhoneNumber LIKE '%' + @Search + '%'
           OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%');

    IF @ReportStatus IS NOT NULL DELETE FROM #R WHERE ReportStatus <> @ReportStatus;

    -- RS1 summary
    SELECT COUNT(DISTINCT PatientId) AS PatientCount, COUNT(1) AS OrderCount,
           ISNULL(SUM(TestCount), 0) AS TestCount, ISNULL(SUM(ApprovedTests), 0) AS ApprovedTests,
           SUM(CASE WHEN ReportStatus = 'APPROVED' THEN 1 ELSE 0 END) AS OrdersApproved,
           SUM(CASE WHEN ReportStatus IN ('PARTIAL', 'INPROGRESS', 'PENDING') THEN 1 ELSE 0 END) AS OrdersOpen,
           ISNULL(SUM(NetAmount), 0) AS NetAmount, ISNULL(SUM(PaidAmount), 0) AS PaidAmount, ISNULL(SUM(DueAmount), 0) AS DueAmount
    FROM #R;

    -- RS2 groups
    SELECT 'byPatient' AS GroupKey, PatientId AS GroupId, PatientName + ' (' + ISNULL(PatientCode, '') + ')' AS GroupName, 0 AS SortOrder,
           COUNT(1) AS OrderCount, SUM(TestCount) AS TestCount, SUM(ApprovedTests) AS ApprovedTests,
           SUM(CASE WHEN ReportStatus IN ('PARTIAL', 'INPROGRESS', 'PENDING') THEN 1 ELSE 0 END) AS OpenOrders,
           SUM(NetAmount) AS NetAmount, SUM(PaidAmount) AS PaidAmount, SUM(DueAmount) AS DueAmount, MAX(BillDate) AS LastVisit
    FROM #R GROUP BY PatientId, PatientName, PatientCode
    UNION ALL
    SELECT 'byReportStatus', NULL, ReportStatus,
           CASE ReportStatus WHEN 'PENDING' THEN 1 WHEN 'INPROGRESS' THEN 2 WHEN 'PARTIAL' THEN 3 WHEN 'APPROVED' THEN 4 ELSE 5 END,
           COUNT(1), SUM(TestCount), SUM(ApprovedTests),
           SUM(CASE WHEN ReportStatus IN ('PARTIAL', 'INPROGRESS', 'PENDING') THEN 1 ELSE 0 END),
           SUM(NetAmount), SUM(PaidAmount), SUM(DueAmount), MAX(BillDate)
    FROM #R GROUP BY ReportStatus
    UNION ALL
    SELECT 'byDate', NULL, BillDay, 0, COUNT(1), SUM(TestCount), SUM(ApprovedTests),
           SUM(CASE WHEN ReportStatus IN ('PARTIAL', 'INPROGRESS', 'PENDING') THEN 1 ELSE 0 END),
           SUM(NetAmount), SUM(PaidAmount), SUM(DueAmount), MAX(BillDate)
    FROM #R GROUP BY BillDay
    ORDER BY GroupKey, SortOrder, GroupName;

    -- RS3 rows
    SELECT * FROM #R ORDER BY PatientName, BillDate DESC;

    -- RS4 filter options
    SELECT DISTINCT 'createdBy' AS FilterKey, CAST(CreatedById AS VARCHAR(20)) AS Value, CreatedBy AS Text FROM #R WHERE CreatedById IS NOT NULL;

    DROP TABLE #R;
END;
GO

-- usp_Api_LabReport_RefDoctorBilling: 3 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_RefDoctorBilling
    @BranchId      INT,
    @FromDate      DATE,
    @ToDate        DATE,
    @DoctorIds     VARCHAR(1000) = NULL,   -- D<DoctorId> / R<ReferralDoctorId> / SELF, comma separated; NULL = all
    @BillingType   VARCHAR(3)    = NULL,   -- B2C / B2B
    @PaymentStatus VARCHAR(10)   = NULL,   -- PAID / PARTIAL / UNPAID / CANCELLED
    @Search        NVARCHAR(100) = NULL,
    @UserId        INT           = NULL,
    @IsAdmin       BIT           = 0,
    @IsSuperAdmin  BIT           = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    DECLARE @CreatedBy INT = CASE WHEN ISNULL(@IsAdmin, 0) = 0 AND ISNULL(@IsSuperAdmin, 0) = 0 THEN @UserId END;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @BillingType = NULLIF(UPPER(LTRIM(RTRIM(@BillingType))), '');
    SET @PaymentStatus = NULLIF(UPPER(LTRIM(RTRIM(@PaymentStatus))), '');

    DECLARE @Docs TABLE (DoctorKey VARCHAR(20) PRIMARY KEY);
    INSERT INTO @Docs (DoctorKey)
    SELECT DISTINCT UPPER(LTRIM(RTRIM(value))) FROM STRING_SPLIT(ISNULL(@DoctorIds, ''), ',') WHERE LTRIM(RTRIM(value)) <> '';
    DECLARE @AnyDoc BIT = CASE WHEN EXISTS (SELECT 1 FROM @Docs) THEN 0 ELSE 1 END;

    SELECT
        lo.LabOrderId, lo.BillNo, lo.TokenNo, lo.OrderDate AS BillDate,
        CONVERT(VARCHAR(10), CAST(lo.OrderDate AS DATE), 23) AS BillDay,
        CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 'B2B' ELSE 'B2C' END AS BillingType,
        CASE WHEN lo.AgentType = 'F' THEN f.Franchise_Name WHEN lo.AgentType = 'C' THEN corp.Corporate_Name END AS PartnerName,
        dk.DoctorKey,
        ISNULL(dk.DoctorName, 'Self / Direct') AS RefDoctorName,
        p.PatientCode,
        LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        p.PhoneNumber,
        NULLIF(LTRIM(RTRIM(p.Gender)), '') AS Gender,
        CASE WHEN p.DateOfBirth IS NULL THEN NULL
             WHEN ag.Y > 0 THEN CAST(ag.Y AS VARCHAR(5)) + 'Y'
             WHEN DATEDIFF(DAY, p.DateOfBirth, lo.OrderDate) >= 31 THEN CAST(DATEDIFF(MONTH, p.DateOfBirth, lo.OrderDate) - CASE WHEN DAY(p.DateOfBirth) > DAY(lo.OrderDate) THEN 1 ELSE 0 END AS VARCHAR(5)) + 'M'
             ELSE CAST(DATEDIFF(DAY, p.DateOfBirth, lo.OrderDate) AS VARCHAR(5)) + 'D' END AS PatientAge,
        ISNULL(items.TestCount, 0) AS TestCount,
        -- bill amount as billed: B2C at its price + misc charges with GST; B2B at the partner total (misc already in it)
        CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN ISNULL(lo.B2BTotal, lo.TotalAmount + ISNULL(lo.MiscAmount, 0) + ISNULL(lo.MiscGstAmount, 0))
                  ELSE lo.TotalAmount + ISNULL(lo.MiscAmount, 0) + ISNULL(lo.MiscGstAmount, 0) END AS DECIMAL(18, 2)) AS BillAmount,
        CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 0
                  WHEN ISNULL(ph.HeaderDiscountAmount, 0) > ISNULL(ph.LineDiscountTotal, 0) THEN ph.HeaderDiscountAmount
                  ELSE ISNULL(ph.LineDiscountTotal, 0) END AS DECIMAL(18, 2)) AS DiscountAmount,
        CAST(ISNULL(canc.CancelledAmount, 0) AS DECIMAL(18, 2)) AS CancelledAmount,
        CAST(ISNULL(rf.RefundAmount, 0) AS DECIMAL(18, 2)) AS RefundAmount,
        CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN CASE WHEN lo.IsActive = 0 THEN 0 ELSE ISNULL(lo.B2BTotal, lo.TotalAmount) END
                  ELSE ISNULL(ph.NetAmount, lo.TotalAmount) END AS DECIMAL(18, 2)) AS NetAmount,
        CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 0 ELSE ISNULL(ph.RoundOffAmount, 0) END AS DECIMAL(18, 2)) AS RoundOffAmount,
        CAST(ISNULL(ph.TotalPaid, 0) AS DECIMAL(18, 2)) AS PaidAmount,
        CAST(0 AS DECIMAL(18, 2)) AS DueAmount,
        CASE WHEN lo.IsActive = 0 THEN 'CANCELLED'
             WHEN ISNULL(lo.IsB2B, 0) = 1 AND ISNULL(ph.TotalPaid, 0) >= ISNULL(lo.B2BTotal, lo.TotalAmount) THEN 'PAID'
             WHEN ISNULL(lo.IsB2B, 0) = 0 AND ph.PaymentStatus = 'P' THEN 'PAID'
             WHEN ISNULL(ph.TotalPaid, 0) > 0 THEN 'PARTIAL'
             ELSE 'UNPAID' END AS PaymentStatus,
        CAST(CASE WHEN lo.IsActive = 0 THEN 1 ELSE 0 END AS BIT) AS IsCancelled,
        CAST(CASE WHEN canc.CancelledAmount > 0 AND lo.IsActive = 1 THEN 1 ELSE 0 END AS BIT) AS IsPartlyCancelled,
        ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), ISNULL(u.Username, 'System')) AS CreatedBy
    INTO #R
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
    INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT  JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    LEFT  JOIN dbo.Users u ON u.Id = lo.CreatedBy
    LEFT  JOIN dbo.ReferralDoctorMaster rd ON rd.ReferralDoctorId = lo.ReferralDoctorId
    LEFT  JOIN dbo.DoctorMaster rdoc ON rdoc.DoctorId = lo.RefDoctorId
    LEFT  JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = lo.B2BAgentID AND lo.AgentType = 'F'
    LEFT  JOIN dbo.CorporateMaster corp ON corp.Corporate_ID = lo.B2BAgentID AND lo.AgentType = 'C'
    CROSS APPLY (SELECT
        CASE WHEN rdoc.DoctorId IS NOT NULL THEN 'D' + CAST(rdoc.DoctorId AS VARCHAR(10))
             WHEN rd.ReferralDoctorId IS NOT NULL THEN 'R' + CAST(rd.ReferralDoctorId AS VARCHAR(10)) ELSE 'SELF' END AS DoctorKey,
        COALESCE(NULLIF(LTRIM(RTRIM(ISNULL(rdoc.NamePrefix + ' ', '') + rdoc.FullName)), ''),
                 NULLIF(LTRIM(RTRIM(ISNULL(rd.Salutation, '') + ' ' + ISNULL(rd.DoctorName, ''))), '')) AS DoctorName) dk
    CROSS APPLY (SELECT DATEDIFF(YEAR, p.DateOfBirth, lo.OrderDate)
                        - CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, p.DateOfBirth, lo.OrderDate), p.DateOfBirth) > lo.OrderDate THEN 1 ELSE 0 END AS Y) ag
    OUTER APPLY (SELECT COUNT(1) AS TestCount FROM dbo.LabOrderItem loi
                  WHERE loi.LabOrderId = lo.LabOrderId AND (loi.IsActive = 1 OR lo.IsActive = 0)) items
    -- cancelled tests net of the discount taken back, so Bill - Discount - Cancelled (+ round off) = Net
    OUTER APPLY (SELECT SUM(ISNULL(bc.CancelledAmount, 0) - ISNULL(bc.DiscountAdjusted, 0)) AS CancelledAmount FROM dbo.BillCancellation bc
                  WHERE bc.ModuleCode = 'LAB' AND bc.ModuleRefId = lo.LabOrderId AND bc.IsActive = 1) canc
    OUTER APPLY (SELECT SUM(r.RefundAmount) AS RefundAmount FROM dbo.BillRefund r
                  WHERE r.ModuleCode = 'LAB' AND r.ModuleRefId = lo.LabOrderId AND r.IsActive = 1 AND ISNULL(r.Status, 'P') = 'P') rf
    WHERE lo.BranchId = @BranchId
      AND lo.OrderDate >= @From AND lo.OrderDate < @To
      AND (@AnyDoc = 1 OR dk.DoctorKey IN (SELECT DoctorKey FROM @Docs))
      AND (@BillingType IS NULL OR (@BillingType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@BillingType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0))
      AND (@CreatedBy IS NULL OR lo.CreatedBy = @CreatedBy)
      AND (@Search IS NULL OR lo.BillNo LIKE '%' + @Search + '%' OR lo.TokenNo LIKE '%' + @Search + '%'
           OR p.PatientCode LIKE '%' + @Search + '%' OR p.PhoneNumber LIKE '%' + @Search + '%'
           OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%');

    IF @PaymentStatus IS NOT NULL DELETE FROM #R WHERE PaymentStatus <> @PaymentStatus;
    UPDATE #R SET DueAmount = CASE WHEN IsCancelled = 0 AND NetAmount - PaidAmount > 0 THEN NetAmount - PaidAmount ELSE 0 END;

    -- RS1 summary
    SELECT COUNT(1) AS BillCount, COUNT(DISTINCT DoctorKey) AS DoctorCount, COUNT(DISTINCT PatientCode) AS PatientCount,
           SUM(CASE WHEN BillingType = 'B2C' THEN 1 ELSE 0 END) AS B2CBills, SUM(CASE WHEN BillingType = 'B2B' THEN 1 ELSE 0 END) AS B2BBills,
           ISNULL(SUM(TestCount), 0) AS TestCount,
           ISNULL(SUM(BillAmount), 0) AS BillAmount, ISNULL(SUM(DiscountAmount), 0) AS DiscountAmount,
           ISNULL(SUM(CancelledAmount), 0) AS CancelledAmount, ISNULL(SUM(RefundAmount), 0) AS RefundAmount,
           ISNULL(SUM(NetAmount), 0) AS NetAmount, ISNULL(SUM(PaidAmount), 0) AS PaidAmount, ISNULL(SUM(DueAmount), 0) AS DueAmount,
           SUM(CASE WHEN DoctorKey = 'SELF' THEN 1 ELSE 0 END) AS SelfBills
    FROM #R;

    -- RS2 groups
    SELECT 'byDoctor' AS GroupKey, NULL AS GroupId, RefDoctorName AS GroupName, CASE WHEN DoctorKey = 'SELF' THEN 1 ELSE 0 END AS SortOrder,
           COUNT(1) AS BillCount, SUM(TestCount) AS TestCount, SUM(BillAmount) AS BillAmount, SUM(DiscountAmount) AS DiscountAmount,
           SUM(CancelledAmount) AS CancelledAmount, SUM(RefundAmount) AS RefundAmount, SUM(NetAmount) AS NetAmount, SUM(PaidAmount) AS PaidAmount, SUM(DueAmount) AS DueAmount
    FROM #R GROUP BY DoctorKey, RefDoctorName
    UNION ALL
    SELECT 'byBillingType', NULL, BillingType, 0, COUNT(1), SUM(TestCount), SUM(BillAmount), SUM(DiscountAmount), SUM(CancelledAmount), SUM(RefundAmount), SUM(NetAmount), SUM(PaidAmount), SUM(DueAmount)
    FROM #R GROUP BY BillingType
    UNION ALL
    SELECT 'byDate', NULL, BillDay, 0, COUNT(1), SUM(TestCount), SUM(BillAmount), SUM(DiscountAmount), SUM(CancelledAmount), SUM(RefundAmount), SUM(NetAmount), SUM(PaidAmount), SUM(DueAmount)
    FROM #R GROUP BY BillDay
    ORDER BY GroupKey, SortOrder, BillAmount DESC;

    -- RS3 rows (doctor, then bill date)
    SELECT * FROM #R ORDER BY CASE WHEN DoctorKey = 'SELF' THEN 1 ELSE 0 END, RefDoctorName, BillDate, LabOrderId;

    -- RS4 options: referral doctors of the branch's LAB bills (any date), and Self / Direct
    SELECT DISTINCT 'doctor' AS FilterKey, 'D' + CAST(d.DoctorId AS VARCHAR(10)) AS Value,
           LTRIM(RTRIM(ISNULL(d.NamePrefix + ' ', '') + d.FullName)) AS Text
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo JOIN dbo.DoctorMaster d ON d.DoctorId = lo.RefDoctorId
    WHERE lo.BranchId = @BranchId
    UNION
    SELECT DISTINCT 'doctor', 'R' + CAST(rd.ReferralDoctorId AS VARCHAR(10)), LTRIM(RTRIM(ISNULL(rd.Salutation, '') + ' ' + ISNULL(rd.DoctorName, '')))
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo JOIN dbo.ReferralDoctorMaster rd ON rd.ReferralDoctorId = lo.ReferralDoctorId
    WHERE lo.BranchId = @BranchId AND lo.RefDoctorId IS NULL
    UNION
    SELECT 'doctor', 'SELF', 'Self / Direct'
    ORDER BY 3;

    -- RS5 lines: every test / profile / package of the bills (cancelled ones marked) and misc charges
    SELECT x.LabOrderId, ROW_NUMBER() OVER (PARTITION BY x.LabOrderId ORDER BY x.Kind, x.ItemId) AS LineSeq,
           x.TestCode, x.TestName, x.ItemType, x.Department, x.Rate, x.Discount, x.NetAmount, x.IsCancelled
      FROM (
    SELECT loi.LabOrderId, 0 AS Kind, loi.LabOrderItemId AS ItemId,
           CASE WHEN loi.Type = 'P' THEN pkg.Profile_Code ELSE lim.Test_Code END AS TestCode,
           ISNULL(CASE WHEN loi.Type = 'P' THEN pkg.Profile_Name ELSE lim.Test_Name END, 'Unknown test') AS TestName,
           CASE WHEN loi.Type = 'P' THEN 'Package' WHEN ISNULL(lim.Is_Profile_Test, 0) = 1 THEN 'Profile' ELSE 'Test' END AS ItemType,
           dm.DeptName AS Department,
           CAST(CASE WHEN r.BillingType = 'B2B' THEN ISNULL(loi.B2BRate, ISNULL(loi.Price, 0)) ELSE ISNULL(loi.Price, 0) END AS DECIMAL(18, 2)) AS Rate,
           CAST(CASE WHEN r.BillingType = 'B2B' THEN 0 ELSE ISNULL(pli.LineDiscountAmount, 0) END AS DECIMAL(18, 2)) AS Discount,
           CAST(CASE WHEN r.BillingType = 'B2B' THEN ISNULL(loi.B2BRate, ISNULL(loi.Price, 0))
                     ELSE ISNULL(pli.NetLineAmount, ISNULL(loi.Price, 0) - ISNULL(pli.LineDiscountAmount, 0)) END AS DECIMAL(18, 2)) AS NetAmount,
           CAST(CASE WHEN loi.IsActive = 0 THEN 1 ELSE 0 END AS BIT) AS IsCancelled
      FROM #R r
      JOIN dbo.LabOrderItem loi ON loi.LabOrderId = r.LabOrderId
      LEFT JOIN dbo.LabInvestigationProfileHeader pkg ON pkg.Profile_ID = loi.InvestigationId AND loi.Type = 'P'
      LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = loi.InvestigationId AND ISNULL(loi.Type, 'I') <> 'P'
      LEFT JOIN dbo.DepartmentMaster dm ON dm.DeptId = lim.Department_ID
      OUTER APPLY (SELECT TOP 1 x.LineDiscountAmount, x.NetLineAmount FROM dbo.PaymentLineItem x
                    JOIN dbo.PaymentHeader h ON h.PaymentHeaderId = x.PaymentHeaderId AND h.ModuleCode = 'LAB' AND h.ModuleRefId = r.LabOrderId AND h.IsActive = 1
                   WHERE x.ModuleLineRefId = loi.LabOrderItemId AND ISNULL(x.LabOrderMiscChargeId, 0) = 0
                   ORDER BY x.IsActive DESC) pli
    UNION ALL
    SELECT mc.LabOrderId, 1, mc.LabOrderMiscChargeId, 'MISC', mc.ChargeName, 'Misc', ISNULL(mc.ChargeType, 'Misc Charge'),
           CAST(ISNULL(mc.Amount, 0) + ISNULL(mc.GstAmount, 0) AS DECIMAL(18, 2)), CAST(ISNULL(mc.DiscountAmount, 0) AS DECIMAL(18, 2)),
           CAST(ISNULL(mc.NetAmount, mc.Amount) AS DECIMAL(18, 2)), CAST(CASE WHEN mc.IsActive = 0 THEN 1 ELSE 0 END AS BIT)
      FROM #R r
      JOIN dbo.LabOrderMiscCharge mc ON mc.LabOrderId = r.LabOrderId
      ) x
     ORDER BY x.LabOrderId, LineSeq;

    DROP TABLE #R;
END;
GO

-- usp_Api_LabReport_RevenueTrend: 3 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_RevenueTrend
    @BranchId      INT,
    @FromDate      DATE,
    @ToDate        DATE,
    @BillingType   VARCHAR(10)   = NULL,   -- B2C / B2B
    @CreatedBy     INT           = NULL,
    @Search        NVARCHAR(100) = NULL,   -- not used: a trend has no record to search
    @UserId        INT           = NULL,
    @IsAdmin       BIT           = 0,
    @IsSuperAdmin  BIT           = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    DECLARE @OwnOnly BIT = CASE WHEN ISNULL(@IsAdmin, 0) = 0 AND ISNULL(@IsSuperAdmin, 0) = 0 THEN 1 ELSE 0 END;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    IF @OwnOnly = 1 SET @CreatedBy = @UserId;
    SET @BillingType = NULLIF(UPPER(LTRIM(RTRIM(@BillingType))), '');
    DECLARE @Days INT = DATEDIFF(DAY, @FromDate, @ToDate) + 1;
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    DECLARE @PrevFrom DATETIME = DATEADD(DAY, -@Days, @From);
    -- month-on-month needs the month before the first month of the range
    DECLARE @MonthFrom DATETIME = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@FromDate), MONTH(@FromDate), 1));
    DECLARE @LoadFrom DATETIME = CASE WHEN @MonthFrom < @PrevFrom THEN @MonthFrom ELSE @PrevFrom END;

    SELECT lo.LabOrderId, lo.OrderDate, CAST(lo.OrderDate AS DATE) AS BillDay, lo.PatientId,
           CAST(ISNULL(lo.IsB2B, 0) AS BIT) AS IsB2B,
           CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN ISNULL(lo.B2BTotal, lo.TotalAmount) ELSE ISNULL(ph.NetAmount, lo.TotalAmount) END AS DECIMAL(18, 2)) AS NetAmount,
           (SELECT COUNT(1) FROM dbo.LabOrderItem li WHERE li.LabOrderId = lo.LabOrderId AND li.IsActive = 1) AS Tests,
           CAST(CASE WHEN lo.OrderDate >= @From AND lo.OrderDate < @To THEN 1 ELSE 0 END AS BIT) AS InPeriod,
           CAST(CASE WHEN lo.OrderDate >= @PrevFrom AND lo.OrderDate < @From THEN 1 ELSE 0 END AS BIT) AS InPrev,
           (DATEDIFF(DAY, '19000101', CAST(lo.OrderDate AS DATE)) % 7) + 1 AS WeekdayNo,   -- 1 = Monday
           DATEPART(HOUR, lo.OrderDate) AS HourNo
    INTO #O
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
    LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    WHERE lo.BranchId = @BranchId AND lo.IsActive = 1 AND lo.OrderDate >= @LoadFrom AND lo.OrderDate < @To
      AND (@CreatedBy IS NULL OR lo.CreatedBy = @CreatedBy)
      AND (@BillingType IS NULL OR (@BillingType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@BillingType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0));

    -- money received at the branch by receipt date (wallet deductions are not money at the counter)
    SELECT CAST(COALESCE(pd.PaymentDate, pd.CreatedDate) AS DATE) AS PaidDay, pd.PaidAmount,
           CAST(CASE WHEN COALESCE(pd.PaymentDate, pd.CreatedDate) >= @From THEN 1 ELSE 0 END AS BIT) AS InPeriod
    INTO #P
    FROM dbo.PaymentDetail pd
    INNER JOIN dbo.PaymentHeader ph ON ph.PaymentHeaderId = pd.PaymentHeaderId AND ph.ModuleCode = 'LAB' AND ph.IsActive = 1
    INNER JOIN (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo ON lo.LabOrderId = ph.ModuleRefId
    WHERE ph.BranchId = @BranchId AND pd.IsActive = 1
      AND ISNULL(pd.TransactionRef, '') NOT LIKE 'WALLET-DEBIT-%'
      AND COALESCE(pd.PaymentDate, pd.CreatedDate) >= @PrevFrom AND COALESCE(pd.PaymentDate, pd.CreatedDate) < @To
      AND (@CreatedBy IS NULL OR pd.CreatedBy = @CreatedBy)
      AND (@BillingType IS NULL OR (@BillingType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@BillingType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0));

    -- one row per calendar day of the period, days without bills included
    ;WITH n AS (SELECT TOP (@Days) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1 AS i FROM sys.all_objects a CROSS JOIN sys.all_objects b)
    SELECT DATEADD(DAY, n.i, @FromDate) AS DayDate INTO #D FROM n;

    SELECT CONVERT(VARCHAR(10), d.DayDate, 23) AS Day, DATENAME(WEEKDAY, d.DayDate) AS WeekdayName,
           (DATEDIFF(DAY, '19000101', d.DayDate) % 7) + 1 AS WeekdayNo,
           CONVERT(VARCHAR(7), d.DayDate, 23) AS Month,
           ISNULL(o.Bills, 0) AS Bills, ISNULL(o.B2CBills, 0) AS B2CBills, ISNULL(o.B2BBills, 0) AS B2BBills,
           ISNULL(o.Patients, 0) AS Patients, ISNULL(o.Tests, 0) AS Tests,
           ISNULL(o.Revenue, 0) AS Revenue, ISNULL(o.B2CRevenue, 0) AS B2CRevenue, ISNULL(o.B2BRevenue, 0) AS B2BRevenue,
           ISNULL(p.Collected, 0) AS Collected,
           CAST(CASE WHEN ISNULL(o.Bills, 0) > 0 THEN o.Revenue / o.Bills END AS DECIMAL(18, 2)) AS AvgBillValue
    INTO #R
    FROM #D d
    LEFT JOIN (SELECT BillDay, COUNT(1) AS Bills, SUM(CASE WHEN IsB2B = 0 THEN 1 ELSE 0 END) AS B2CBills, SUM(CASE WHEN IsB2B = 1 THEN 1 ELSE 0 END) AS B2BBills,
                      COUNT(DISTINCT PatientId) AS Patients, SUM(Tests) AS Tests, SUM(NetAmount) AS Revenue,
                      SUM(CASE WHEN IsB2B = 0 THEN NetAmount ELSE 0 END) AS B2CRevenue, SUM(CASE WHEN IsB2B = 1 THEN NetAmount ELSE 0 END) AS B2BRevenue
               FROM #O WHERE InPeriod = 1 GROUP BY BillDay) o ON o.BillDay = d.DayDate
    LEFT JOIN (SELECT PaidDay, SUM(PaidAmount) AS Collected FROM #P WHERE InPeriod = 1 GROUP BY PaidDay) p ON p.PaidDay = d.DayDate;

    DECLARE @Rev DECIMAL(18, 2) = (SELECT ISNULL(SUM(NetAmount), 0) FROM #O WHERE InPeriod = 1);
    DECLARE @PrevRev DECIMAL(18, 2) = (SELECT ISNULL(SUM(NetAmount), 0) FROM #O WHERE InPrev = 1);
    DECLARE @Bills INT = (SELECT COUNT(1) FROM #O WHERE InPeriod = 1);
    DECLARE @PrevBills INT = (SELECT COUNT(1) FROM #O WHERE InPrev = 1);
    DECLARE @Pat INT = (SELECT COUNT(DISTINCT PatientId) FROM #O WHERE InPeriod = 1);
    DECLARE @PrevPat INT = (SELECT COUNT(DISTINCT PatientId) FROM #O WHERE InPrev = 1);

    -- RS1 summary
    SELECT @Rev AS Revenue, @Bills AS Bills, @Pat AS Patients,
           (SELECT ISNULL(SUM(Tests), 0) FROM #O WHERE InPeriod = 1) AS Tests,
           (SELECT ISNULL(SUM(PaidAmount), 0) FROM #P WHERE InPeriod = 1) AS Collected,
           (SELECT ISNULL(SUM(NetAmount), 0) FROM #O WHERE InPeriod = 1 AND IsB2B = 0) AS B2CRevenue,
           (SELECT ISNULL(SUM(NetAmount), 0) FROM #O WHERE InPeriod = 1 AND IsB2B = 1) AS B2BRevenue,
           CAST(CASE WHEN @Bills > 0 THEN @Rev / @Bills END AS DECIMAL(18, 2)) AS AvgBillValue,
           CAST(@Rev / @Days AS DECIMAL(18, 2)) AS AvgDailyRevenue,
           CAST(@Bills * 1.0 / @Days AS DECIMAL(10, 1)) AS AvgDailyBills,
           @Days AS Days, @PrevRev AS PrevRevenue, @PrevBills AS PrevBills, @PrevPat AS PrevPatients,
           CAST(CASE WHEN @PrevRev > 0 THEN (@Rev - @PrevRev) * 100.0 / @PrevRev END AS DECIMAL(10, 1)) AS RevenueGrowthPct,
           CAST(CASE WHEN @PrevBills > 0 THEN (@Bills - @PrevBills) * 100.0 / @PrevBills END AS DECIMAL(10, 1)) AS BillsGrowthPct,
           CAST(CASE WHEN @PrevPat > 0 THEN (@Pat - @PrevPat) * 100.0 / @PrevPat END AS DECIMAL(10, 1)) AS PatientsGrowthPct,
           CONVERT(VARCHAR(10), CAST(@PrevFrom AS DATE), 23) AS PrevFrom, CONVERT(VARCHAR(10), DATEADD(DAY, -1, CAST(@From AS DATE)), 23) AS PrevTo,
           (SELECT TOP 1 Day FROM #R WHERE Revenue > 0 ORDER BY Revenue DESC, Day) AS PeakDay,
           (SELECT MAX(Revenue) FROM #R) AS PeakDayRevenue,
           (SELECT TOP 1 DATENAME(WEEKDAY, DATEADD(DAY, WeekdayNo - 1, '19000101')) FROM #O WHERE InPeriod = 1 GROUP BY WeekdayNo ORDER BY COUNT(1) DESC, WeekdayNo) AS BusiestWeekday,
           (SELECT TOP 1 HourNo FROM #O WHERE InPeriod = 1 GROUP BY HourNo ORDER BY COUNT(1) DESC, HourNo) AS BusiestHour;

    -- RS2 groups
    -- month-on-month: each month against the calendar month before it (the month before the range included)
    SELECT CONVERT(VARCHAR(7), BillDay, 23) AS Month, COUNT(1) AS Bills, COUNT(DISTINCT PatientId) AS Patients, SUM(Tests) AS Tests,
           SUM(NetAmount) AS Revenue, SUM(CASE WHEN IsB2B = 0 THEN NetAmount ELSE 0 END) AS B2CRevenue,
           SUM(CASE WHEN IsB2B = 1 THEN NetAmount ELSE 0 END) AS B2BRevenue
    INTO #M FROM #O GROUP BY CONVERT(VARCHAR(7), BillDay, 23);

    DECLARE @WeekdayCount TABLE (WeekdayNo INT, DayCount INT);
    INSERT INTO @WeekdayCount SELECT WeekdayNo, COUNT(1) FROM #R GROUP BY WeekdayNo;

    SELECT 'byDay' AS GroupKey, NULL AS GroupId, Day AS GroupName, 0 AS SortOrder,
           Bills, Patients, Tests, Revenue, B2CRevenue, B2BRevenue, Collected, AvgBillValue,
           CAST(NULL AS DECIMAL(18, 2)) AS PrevRevenue, CAST(NULL AS DECIMAL(10, 1)) AS GrowthPct, CAST(NULL AS DECIMAL(10, 1)) AS BillsPerDay
    FROM #R
    UNION ALL
    SELECT 'byMonth', NULL, m.Month, 0, m.Bills, m.Patients, m.Tests, m.Revenue, m.B2CRevenue, m.B2BRevenue,
           (SELECT ISNULL(SUM(Collected), 0) FROM #R r WHERE r.Month = m.Month),
           CAST(CASE WHEN m.Bills > 0 THEN m.Revenue / m.Bills END AS DECIMAL(18, 2)),
           pm.Revenue,
           CAST(CASE WHEN pm.Revenue > 0 THEN (m.Revenue - pm.Revenue) * 100.0 / pm.Revenue END AS DECIMAL(10, 1)),
           NULL
    FROM #M m
    LEFT JOIN #M pm ON pm.Month = CONVERT(VARCHAR(7), DATEADD(MONTH, -1, CAST(m.Month + '-01' AS DATE)), 23)
    WHERE m.Month >= CONVERT(VARCHAR(7), @FromDate, 23)
    UNION ALL
    SELECT 'byWeekday', w.WeekdayNo, DATENAME(WEEKDAY, DATEADD(DAY, w.WeekdayNo - 1, '19000101')), w.WeekdayNo,
           ISNULL(x.Bills, 0), ISNULL(x.Patients, 0), ISNULL(x.Tests, 0), ISNULL(x.Revenue, 0), ISNULL(x.B2CRevenue, 0), ISNULL(x.B2BRevenue, 0),
           (SELECT ISNULL(SUM(Collected), 0) FROM #R r WHERE r.WeekdayNo = w.WeekdayNo),
           CAST(CASE WHEN x.Bills > 0 THEN x.Revenue / x.Bills END AS DECIMAL(18, 2)), NULL, NULL,
           CAST(ISNULL(x.Bills, 0) * 1.0 / NULLIF(w.DayCount, 0) AS DECIMAL(10, 1))
    FROM @WeekdayCount w
    LEFT JOIN (SELECT WeekdayNo, COUNT(1) AS Bills, COUNT(DISTINCT PatientId) AS Patients, SUM(Tests) AS Tests, SUM(NetAmount) AS Revenue,
                      SUM(CASE WHEN IsB2B = 0 THEN NetAmount ELSE 0 END) AS B2CRevenue, SUM(CASE WHEN IsB2B = 1 THEN NetAmount ELSE 0 END) AS B2BRevenue
               FROM #O WHERE InPeriod = 1 GROUP BY WeekdayNo) x ON x.WeekdayNo = w.WeekdayNo
    UNION ALL
    SELECT 'byHour', HourNo, RIGHT('0' + CAST(HourNo AS VARCHAR(2)), 2) + ':00 - ' + RIGHT('0' + CAST(HourNo AS VARCHAR(2)), 2) + ':59', HourNo,
           COUNT(1), COUNT(DISTINCT PatientId), SUM(Tests), SUM(NetAmount),
           SUM(CASE WHEN IsB2B = 0 THEN NetAmount ELSE 0 END), SUM(CASE WHEN IsB2B = 1 THEN NetAmount ELSE 0 END), NULL,
           CAST(SUM(NetAmount) / COUNT(1) AS DECIMAL(18, 2)), NULL, NULL, CAST(COUNT(1) * 1.0 / @Days AS DECIMAL(10, 1))
    FROM #O WHERE InPeriod = 1 GROUP BY HourNo
    UNION ALL
    SELECT 'byBillingType', NULL, CASE WHEN IsB2B = 1 THEN 'B2B' ELSE 'B2C' END, CAST(IsB2B AS INT),
           COUNT(1), COUNT(DISTINCT PatientId), SUM(Tests), SUM(NetAmount),
           SUM(CASE WHEN IsB2B = 0 THEN NetAmount ELSE 0 END), SUM(CASE WHEN IsB2B = 1 THEN NetAmount ELSE 0 END), NULL,
           CAST(SUM(NetAmount) / COUNT(1) AS DECIMAL(18, 2)), NULL, NULL, NULL
    FROM #O WHERE InPeriod = 1 GROUP BY IsB2B
    UNION ALL
    -- staffing heatmap: bills by day of week x hour (GroupId = weekday * 100 + hour); drawn by the page, not a "Group by"
    SELECT 'heat', WeekdayNo * 100 + HourNo, LEFT(DATENAME(WEEKDAY, DATEADD(DAY, WeekdayNo - 1, '19000101')), 3) + ' ' + RIGHT('0' + CAST(HourNo AS VARCHAR(2)), 2) + ':00',
           WeekdayNo * 100 + HourNo, COUNT(1), COUNT(DISTINCT PatientId), SUM(Tests), SUM(NetAmount), NULL, NULL, NULL, NULL, NULL, NULL, NULL
    FROM #O WHERE InPeriod = 1 GROUP BY WeekdayNo, HourNo
    ORDER BY GroupKey, SortOrder, GroupName;

    -- RS3 rows: one per day of the period, latest first
    SELECT * FROM #R ORDER BY Day DESC;

    -- RS4 filter options: who created bills of the branch
    SELECT DISTINCT 'createdBy' AS FilterKey, CAST(u.Id AS VARCHAR(20)) AS Value, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username) AS Text
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo INNER JOIN dbo.Users u ON u.Id = lo.CreatedBy
    WHERE lo.BranchId = @BranchId AND lo.OrderDate >= @From AND lo.OrderDate < @To;

    DROP TABLE #O; DROP TABLE #P; DROP TABLE #D; DROP TABLE #R; DROP TABLE #M;
END;
GO

-- usp_Api_LabReport_TestRevenue: 2 reference(s)
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_TestRevenue
    @BranchId      INT,
    @FromDate      DATE,
    @ToDate        DATE,
    @Kind          VARCHAR(10)   = NULL,   -- Test / Profile / Package
    @BillingType   VARCHAR(10)   = NULL,   -- B2C / B2B
    @DepartmentId  INT           = NULL,
    @CreatedBy     INT           = NULL,
    @Search        NVARCHAR(100) = NULL,   -- test name / code, bill no, patient
    @UserId        INT           = NULL,
    @IsAdmin       BIT           = 0,
    @IsSuperAdmin  BIT           = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    DECLARE @OwnOnly BIT = CASE WHEN ISNULL(@IsAdmin, 0) = 0 AND ISNULL(@IsSuperAdmin, 0) = 0 THEN 1 ELSE 0 END;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    IF @OwnOnly = 1 SET @CreatedBy = @UserId;
    SET @Kind = NULLIF(LTRIM(RTRIM(@Kind)), '');
    SET @BillingType = NULLIF(UPPER(LTRIM(RTRIM(@BillingType))), '');
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    DECLARE @Days INT = DATEDIFF(DAY, @FromDate, @ToDate) + 1;
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    DECLARE @PrevFrom DATETIME = DATEADD(DAY, -@Days, @From);

    -- ── bills of the period and of the previous period of the same length ───────────────────────────────────
    SELECT lo.LabOrderId, lo.BillNo, lo.OrderDate, lo.PatientId, lo.CreatedBy,
           CAST(ISNULL(lo.IsB2B, 0) AS BIT) AS IsB2B, lo.AgentType, lo.B2BAgentID,
           CAST(CASE WHEN lo.OrderDate >= @From THEN 1 ELSE 0 END AS BIT) AS InPeriod,
           CAST(CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN ISNULL(lo.B2BTotal, lo.TotalAmount) ELSE ISNULL(ph.NetAmount, lo.TotalAmount) END AS DECIMAL(18, 2)) AS NetAmount,
           ph.PaymentHeaderId
    INTO #O
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo
    LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    WHERE lo.BranchId = @BranchId AND lo.IsActive = 1 AND lo.OrderDate >= @PrevFrom AND lo.OrderDate < @To
      AND (@CreatedBy IS NULL OR lo.CreatedBy = @CreatedBy)
      AND (@BillingType IS NULL OR (@BillingType = 'B2B' AND ISNULL(lo.IsB2B, 0) = 1) OR (@BillingType = 'B2C' AND ISNULL(lo.IsB2B, 0) = 0));

    -- ── bill lines: revenue per line = its share of the bill's net (the Owner MIS split) ───────────────────
    SELECT o.LabOrderId, o.InPeriod, o.IsB2B, li.LabOrderItemId,
           CASE WHEN li.[Type] = 'P' THEN 'Package' WHEN ISNULL(lim.Is_Profile_Test, 0) = 1 THEN 'Profile' ELSE 'Test' END AS Kind,
           CASE WHEN li.[Type] = 'P' THEN 'P-' ELSE 'T-' END + CAST(li.InvestigationId AS VARCHAR(20)) AS ItemKey,
           COALESCE(CASE WHEN li.[Type] = 'P' THEN h.Profile_Code END, lim.Test_Code, '') AS TestCode,
           COALESCE(CASE WHEN li.[Type] = 'P' THEN h.Profile_Name END, lim.Test_Name, 'Item ' + CAST(li.InvestigationId AS VARCHAR(20))) AS TestName,
           CASE WHEN li.[Type] = 'P' THEN NULL ELSE lim.Department_ID END AS DepartmentId,
           CASE WHEN li.[Type] = 'P' THEN 'Packages' ELSE ISNULL(dm.DeptName, 'Not set') END AS Department,
           CAST(li.Price AS DECIMAL(18, 2)) AS Mrp,
           CAST(CASE WHEN o.IsB2B = 1 THEN ISNULL(li.B2BRate, li.Price) ELSE COALESCE(pli.NetLineAmount, li.Price) END AS DECIMAL(18, 4)) AS Basis,
           o.NetAmount AS BillNet
    INTO #L
    FROM #O o
    INNER JOIN dbo.LabOrderItem li ON li.LabOrderId = o.LabOrderId AND li.IsActive = 1
    LEFT  JOIN dbo.LabInvestigationMaster lim ON li.[Type] <> 'P' AND lim.Test_ID = li.InvestigationId
    LEFT  JOIN dbo.LabInvestigationProfileHeader h ON li.[Type] = 'P' AND h.Profile_ID = li.InvestigationId
    LEFT  JOIN dbo.DepartmentMaster dm ON dm.DeptId = lim.Department_ID
    LEFT  JOIN dbo.PaymentLineItem pli ON pli.PaymentHeaderId = o.PaymentHeaderId AND pli.ModuleLineRefId = li.LabOrderItemId AND pli.IsActive = 1;

    ALTER TABLE #L ADD Revenue DECIMAL(18, 2), Discount DECIMAL(18, 2), PartnerMargin DECIMAL(18, 2);
    ;WITH s AS (SELECT LabOrderId, SUM(Basis) AS SumBasis FROM #L GROUP BY LabOrderId)
    UPDATE l SET Revenue = CAST(CASE WHEN s.SumBasis > 0 THEN l.Basis * l.BillNet / s.SumBasis ELSE 0 END AS DECIMAL(18, 2))
    FROM #L l INNER JOIN s ON s.LabOrderId = l.LabOrderId;
    UPDATE #L SET Discount = CASE WHEN IsB2B = 0 THEN Mrp - Revenue ELSE 0 END,
                  PartnerMargin = CASE WHEN IsB2B = 1 THEN Mrp - Revenue ELSE 0 END;

    -- the page's own filters apply to the lines (a bill keeps its other lines out of the totals)
    DELETE FROM #L
    WHERE (@Kind IS NOT NULL AND Kind <> @Kind)
       OR (@DepartmentId IS NOT NULL AND ISNULL(DepartmentId, -1) <> @DepartmentId);
    IF @Search IS NOT NULL
        DELETE l FROM #L l
        INNER JOIN #O o ON o.LabOrderId = l.LabOrderId
        LEFT  JOIN dbo.PatientMaster p ON p.PatientId = o.PatientId
        WHERE NOT (l.TestName LIKE '%' + @Search + '%' OR l.TestCode LIKE '%' + @Search + '%' OR o.BillNo LIKE '%' + @Search + '%'
                   OR p.PatientCode LIKE '%' + @Search + '%' OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%');

    -- ── BOM cost of the period's lines (the Owner MIS 2252 method) ─────────────────────────────────────────────
    ALTER TABLE #L ADD TestId INT, IsPackage BIT NOT NULL DEFAULT 0, ActualCost DECIMAL(18, 2) NOT NULL DEFAULT 0,
                       PendingCost DECIMAL(18, 2) NOT NULL DEFAULT 0, Runs INT NOT NULL DEFAULT 0,
                       PendingTests INT NOT NULL DEFAULT 0, NoBomTests INT NOT NULL DEFAULT 0, OutsourcedTests INT NOT NULL DEFAULT 0;
    UPDATE l SET TestId = li.InvestigationId, IsPackage = CASE WHEN li.[Type] = 'P' THEN 1 ELSE 0 END
    FROM #L l INNER JOIN dbo.LabOrderItem li ON li.LabOrderItemId = l.LabOrderItemId;

    SELECT l.LabOrderItemId, l.LabOrderId, CASE WHEN l.IsPackage = 1 THEN pd.Test_ID ELSE l.TestId END AS UnitTestId,
           CASE WHEN l.IsPackage = 1 THEN l.TestId END AS PackageId
    INTO #LU
    FROM #L l
    LEFT JOIN dbo.LabInvestigationProfileDetail pd ON l.IsPackage = 1 AND pd.Profile_ID = l.TestId AND ISNULL(pd.IsDeleted, 0) = 0
    WHERE l.InPeriod = 1 AND (l.IsPackage = 0 OR pd.Test_ID IS NOT NULL);

    ALTER TABLE #LU ADD ActualCost DECIMAL(18, 2), Runs INT, NoBomRuns INT, Outsourced BIT, EstCost DECIMAL(18, 2);
    UPDATE u SET ActualCost = ISNULL(x.Cost, 0), Runs = ISNULL(x.Runs, 0), NoBomRuns = ISNULL(x.NoBom, 0),
                 Outsourced = CASE WHEN ISNULL(m.Is_Outsourced, 0) = 1
                                     OR EXISTS (SELECT 1 FROM dbo.SampleCollection sc
                                                LEFT JOIN dbo.LabInvestigationProfileHeader ph ON ph.Profile_ID = sc.ProfileId
                                                WHERE sc.Laborderid = u.LabOrderId AND ISNULL(sc.IsoutSource, 0) = 1
                                                  AND (sc.InvestigationID = u.UnitTestId OR ph.Test_ID = u.UnitTestId)) THEN 1 ELSE 0 END,
                 EstCost = dbo.ufn_Qc_TestMaterialCost(u.UnitTestId, NULL)
    FROM #LU u
    LEFT JOIN dbo.LabInvestigationMaster m ON m.Test_ID = u.UnitTestId
    OUTER APPLY (SELECT SUM(c.MaterialCost) AS Cost, COUNT(1) AS Runs, SUM(CASE WHEN c.Status = 'NO_BOM' THEN 1 ELSE 0 END) AS NoBom
                 FROM dbo.QcConsumption c
                 WHERE c.LabOrderId = u.LabOrderId AND c.TestId = u.UnitTestId AND ISNULL(c.PackageId, 0) = ISNULL(u.PackageId, 0)) x;

    UPDATE l SET ActualCost = x.ActualCost, PendingCost = x.PendingCost, Runs = x.Runs,
                 PendingTests = x.PendingTests, NoBomTests = x.NoBomTests, OutsourcedTests = x.OutsourcedTests
    FROM #L l
    INNER JOIN (SELECT LabOrderItemId, SUM(ActualCost) AS ActualCost,
                       SUM(CASE WHEN Runs = 0 AND Outsourced = 0 THEN ISNULL(EstCost, 0) ELSE 0 END) AS PendingCost,
                       SUM(Runs) AS Runs,
                       SUM(CASE WHEN Runs = 0 AND Outsourced = 0 AND EstCost IS NOT NULL THEN 1 ELSE 0 END) AS PendingTests,
                       SUM(CASE WHEN Outsourced = 0 AND ((Runs > 0 AND NoBomRuns = Runs) OR (Runs = 0 AND EstCost IS NULL)) THEN 1 ELSE 0 END) AS NoBomTests,
                       SUM(CASE WHEN Outsourced = 1 THEN 1 ELSE 0 END) AS OutsourcedTests
                FROM #LU GROUP BY LabOrderItemId) x ON x.LabOrderItemId = l.LabOrderItemId;

    -- ── one line per test / profile / package: this period, the previous one, ranks ────────────────────────
    SELECT ItemKey, MAX(Kind) AS Kind, MAX(TestCode) AS TestCode, MAX(TestName) AS TestName, MAX(Department) AS Department,
           SUM(CASE WHEN InPeriod = 1 THEN 1 ELSE 0 END) AS Tests,
           COUNT(DISTINCT CASE WHEN InPeriod = 1 THEN LabOrderId END) AS Bills,
           SUM(CASE WHEN InPeriod = 1 THEN Mrp ELSE 0 END) AS Mrp,
           SUM(CASE WHEN InPeriod = 1 THEN Discount ELSE 0 END) AS Discount,
           SUM(CASE WHEN InPeriod = 1 THEN PartnerMargin ELSE 0 END) AS PartnerMargin,
           SUM(CASE WHEN InPeriod = 1 THEN Revenue ELSE 0 END) AS Revenue,
           SUM(CASE WHEN InPeriod = 1 AND IsB2B = 0 THEN Revenue ELSE 0 END) AS B2CRevenue,
           SUM(CASE WHEN InPeriod = 1 AND IsB2B = 1 THEN Revenue ELSE 0 END) AS B2BRevenue,
           SUM(CASE WHEN InPeriod = 0 THEN 1 ELSE 0 END) AS PrevTests,
           SUM(CASE WHEN InPeriod = 0 THEN Revenue ELSE 0 END) AS PrevRevenue,
           SUM(CASE WHEN InPeriod = 1 THEN ActualCost + PendingCost ELSE 0 END) AS MaterialCost,
           SUM(CASE WHEN InPeriod = 1 THEN PendingCost ELSE 0 END) AS PendingCost,
           SUM(CASE WHEN InPeriod = 1 THEN NoBomTests ELSE 0 END) AS NoBomTests
    INTO #T FROM #L GROUP BY ItemKey;

    ALTER TABLE #T ADD RankRevenue INT, RankCount INT;
    ;WITH r AS (SELECT ItemKey,
                       ROW_NUMBER() OVER (ORDER BY Revenue DESC, Tests DESC, TestName) AS rr,
                       ROW_NUMBER() OVER (ORDER BY Tests DESC, Revenue DESC, TestName) AS rc
                FROM #T WHERE Tests > 0)
    UPDATE t SET RankRevenue = r.rr, RankCount = r.rc FROM #T t INNER JOIN r ON r.ItemKey = t.ItemKey;

    DECLARE @Rev DECIMAL(18, 2) = (SELECT ISNULL(SUM(Revenue), 0) FROM #L WHERE InPeriod = 1);
    DECLARE @PrevRev DECIMAL(18, 2) = (SELECT ISNULL(SUM(Revenue), 0) FROM #L WHERE InPeriod = 0);
    DECLARE @Lines INT = (SELECT COUNT(1) FROM #L WHERE InPeriod = 1);
    DECLARE @PrevLines INT = (SELECT COUNT(1) FROM #L WHERE InPeriod = 0);

    -- RS1 summary
    SELECT @Rev AS Revenue, @Lines AS Tests,
           (SELECT COUNT(DISTINCT LabOrderId) FROM #L WHERE InPeriod = 1) AS Bills,
           (SELECT COUNT(1) FROM #T WHERE Tests > 0) AS DistinctItems,
           (SELECT ISNULL(SUM(Mrp), 0) FROM #L WHERE InPeriod = 1) AS Mrp,
           (SELECT ISNULL(SUM(Discount), 0) FROM #L WHERE InPeriod = 1) AS Discount,
           (SELECT ISNULL(SUM(PartnerMargin), 0) FROM #L WHERE InPeriod = 1) AS PartnerMargin,
           (SELECT ISNULL(SUM(Revenue), 0) FROM #L WHERE InPeriod = 1 AND Kind = 'Test') AS TestRevenue,
           (SELECT ISNULL(SUM(Revenue), 0) FROM #L WHERE InPeriod = 1 AND Kind = 'Profile') AS ProfileRevenue,
           (SELECT ISNULL(SUM(Revenue), 0) FROM #L WHERE InPeriod = 1 AND Kind = 'Package') AS PackageRevenue,
           (SELECT COUNT(1) FROM #L WHERE InPeriod = 1 AND Kind = 'Test') AS TestCount,
           (SELECT COUNT(1) FROM #L WHERE InPeriod = 1 AND Kind = 'Profile') AS ProfileCount,
           (SELECT COUNT(1) FROM #L WHERE InPeriod = 1 AND Kind = 'Package') AS PackageCount,
           @PrevRev AS PrevRevenue, @PrevLines AS PrevTests,
           CAST(CASE WHEN @PrevRev > 0 THEN (@Rev - @PrevRev) * 100.0 / @PrevRev END AS DECIMAL(10, 1)) AS RevenueGrowthPct,
           CAST(CASE WHEN @PrevLines > 0 THEN (@Lines - @PrevLines) * 100.0 / @PrevLines END AS DECIMAL(10, 1)) AS TestsGrowthPct,
           CONVERT(VARCHAR(10), CAST(@PrevFrom AS DATE), 23) AS PrevFrom, CONVERT(VARCHAR(10), DATEADD(DAY, -1, @FromDate), 23) AS PrevTo,
           (SELECT TestName FROM #T WHERE RankRevenue = 1) AS TopByRevenue,
           (SELECT Revenue FROM #T WHERE RankRevenue = 1) AS TopByRevenueAmount,
           (SELECT TestName FROM #T WHERE RankCount = 1) AS TopByCount,
           (SELECT Tests FROM #T WHERE RankCount = 1) AS TopByCountTests,
           (SELECT TOP 1 Department FROM #L WHERE InPeriod = 1 GROUP BY Department ORDER BY SUM(Revenue) DESC, Department) AS TopDepartment,
           CAST((SELECT TOP 1 SUM(Revenue) FROM #L WHERE InPeriod = 1 GROUP BY Department ORDER BY SUM(Revenue) DESC) * 100.0 / NULLIF(@Rev, 0) AS DECIMAL(10, 1)) AS TopDepartmentSharePct,
           (SELECT ISNULL(SUM(Revenue), 0) FROM #T WHERE RankRevenue <= 20) AS Top20Revenue,
           (SELECT ISNULL(SUM(ActualCost + PendingCost), 0) FROM #L WHERE InPeriod = 1) AS MaterialCost,
           (SELECT ISNULL(SUM(ActualCost), 0) FROM #L WHERE InPeriod = 1) AS MaterialActual,
           (SELECT ISNULL(SUM(PendingCost), 0) FROM #L WHERE InPeriod = 1) AS MaterialPending,
           @Rev - (SELECT ISNULL(SUM(ActualCost + PendingCost), 0) FROM #L WHERE InPeriod = 1) AS Profit,
           CAST(CASE WHEN @Rev > 0 THEN (@Rev - (SELECT ISNULL(SUM(ActualCost + PendingCost), 0) FROM #L WHERE InPeriod = 1)) * 100.0 / @Rev END AS DECIMAL(10, 1)) AS MarginPct,
           (SELECT ISNULL(SUM(NoBomTests), 0) FROM #L WHERE InPeriod = 1) AS NoBomTests,
           (SELECT ISNULL(SUM(PendingTests), 0) FROM #L WHERE InPeriod = 1) AS PendingTests,
           (SELECT ISNULL(SUM(OutsourcedTests), 0) FROM #L WHERE InPeriod = 1) AS OutsourcedTests,
           (SELECT TOP 1 TestName FROM #T WHERE Tests > 0 AND MaterialCost > 0 ORDER BY Revenue - MaterialCost DESC, TestName) AS TopByProfit,
           (SELECT TOP 1 Revenue - MaterialCost FROM #T WHERE Tests > 0 AND MaterialCost > 0 ORDER BY Revenue - MaterialCost DESC, TestName) AS TopByProfitAmount;

    -- RS2 groups (SortOrder = rank by revenue, so the Summary opens on the best sellers)
    SELECT 'byTest' AS GroupKey, ItemKey AS GroupId, TestName AS GroupName, RankRevenue AS SortOrder,
           Kind + CASE WHEN Kind = 'Package' THEN '' ELSE ' · ' + Department END + CASE WHEN TestCode <> '' THEN ' · ' + TestCode ELSE '' END AS Detail,
           Tests, Bills, Mrp, Discount, PartnerMargin, Revenue, B2CRevenue, B2BRevenue,
           CAST(CASE WHEN Tests > 0 THEN Revenue / Tests END AS DECIMAL(18, 2)) AS AvgRevenue,
           PrevTests, PrevRevenue,
           CAST(CASE WHEN PrevRevenue > 0 THEN (Revenue - PrevRevenue) * 100.0 / PrevRevenue END AS DECIMAL(10, 1)) AS GrowthPct,
           RankRevenue, RankCount,
           MaterialCost, Revenue - MaterialCost AS Profit,
           CAST(CASE WHEN Revenue > 0 THEN (Revenue - MaterialCost) * 100.0 / Revenue END AS DECIMAL(10, 1)) AS MarginPct,
           PendingCost, NoBomTests
    FROM #T WHERE Tests > 0
    UNION ALL
    SELECT 'byKind', Kind, Kind, CASE Kind WHEN 'Test' THEN 1 WHEN 'Profile' THEN 2 ELSE 3 END, NULL,
           SUM(CASE WHEN InPeriod = 1 THEN 1 ELSE 0 END), COUNT(DISTINCT CASE WHEN InPeriod = 1 THEN LabOrderId END),
           SUM(CASE WHEN InPeriod = 1 THEN Mrp ELSE 0 END), SUM(CASE WHEN InPeriod = 1 THEN Discount ELSE 0 END),
           SUM(CASE WHEN InPeriod = 1 THEN PartnerMargin ELSE 0 END), SUM(CASE WHEN InPeriod = 1 THEN Revenue ELSE 0 END),
           SUM(CASE WHEN InPeriod = 1 AND IsB2B = 0 THEN Revenue ELSE 0 END), SUM(CASE WHEN InPeriod = 1 AND IsB2B = 1 THEN Revenue ELSE 0 END),
           CAST(SUM(CASE WHEN InPeriod = 1 THEN Revenue ELSE 0 END) / NULLIF(SUM(CASE WHEN InPeriod = 1 THEN 1 ELSE 0 END), 0) AS DECIMAL(18, 2)),
           SUM(CASE WHEN InPeriod = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN InPeriod = 0 THEN Revenue ELSE 0 END),
           CAST(CASE WHEN SUM(CASE WHEN InPeriod = 0 THEN Revenue ELSE 0 END) > 0
                     THEN (SUM(CASE WHEN InPeriod = 1 THEN Revenue ELSE 0 END) - SUM(CASE WHEN InPeriod = 0 THEN Revenue ELSE 0 END)) * 100.0
                          / SUM(CASE WHEN InPeriod = 0 THEN Revenue ELSE 0 END) END AS DECIMAL(10, 1)),
NULL, NULL,
           SUM(CASE WHEN InPeriod = 1 THEN ActualCost + PendingCost ELSE 0 END),
           SUM(CASE WHEN InPeriod = 1 THEN Revenue - ActualCost - PendingCost ELSE 0 END),
           CAST(SUM(CASE WHEN InPeriod = 1 THEN Revenue - ActualCost - PendingCost ELSE 0 END) * 100.0
                / NULLIF(SUM(CASE WHEN InPeriod = 1 THEN Revenue ELSE 0 END), 0) AS DECIMAL(10, 1)),
           SUM(CASE WHEN InPeriod = 1 THEN PendingCost ELSE 0 END), SUM(CASE WHEN InPeriod = 1 THEN NoBomTests ELSE 0 END)
    FROM #L GROUP BY Kind HAVING SUM(CASE WHEN InPeriod = 1 THEN 1 ELSE 0 END) > 0
    UNION ALL
    SELECT 'byDepartment', Department, Department, 0, NULL,
           SUM(CASE WHEN InPeriod = 1 THEN 1 ELSE 0 END), COUNT(DISTINCT CASE WHEN InPeriod = 1 THEN LabOrderId END),
           SUM(CASE WHEN InPeriod = 1 THEN Mrp ELSE 0 END), SUM(CASE WHEN InPeriod = 1 THEN Discount ELSE 0 END),
           SUM(CASE WHEN InPeriod = 1 THEN PartnerMargin ELSE 0 END), SUM(CASE WHEN InPeriod = 1 THEN Revenue ELSE 0 END),
           SUM(CASE WHEN InPeriod = 1 AND IsB2B = 0 THEN Revenue ELSE 0 END), SUM(CASE WHEN InPeriod = 1 AND IsB2B = 1 THEN Revenue ELSE 0 END),
           CAST(SUM(CASE WHEN InPeriod = 1 THEN Revenue ELSE 0 END) / NULLIF(SUM(CASE WHEN InPeriod = 1 THEN 1 ELSE 0 END), 0) AS DECIMAL(18, 2)),
           SUM(CASE WHEN InPeriod = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN InPeriod = 0 THEN Revenue ELSE 0 END),
           CAST(CASE WHEN SUM(CASE WHEN InPeriod = 0 THEN Revenue ELSE 0 END) > 0
                     THEN (SUM(CASE WHEN InPeriod = 1 THEN Revenue ELSE 0 END) - SUM(CASE WHEN InPeriod = 0 THEN Revenue ELSE 0 END)) * 100.0
                          / SUM(CASE WHEN InPeriod = 0 THEN Revenue ELSE 0 END) END AS DECIMAL(10, 1)),
NULL, NULL,
           SUM(CASE WHEN InPeriod = 1 THEN ActualCost + PendingCost ELSE 0 END),
           SUM(CASE WHEN InPeriod = 1 THEN Revenue - ActualCost - PendingCost ELSE 0 END),
           CAST(SUM(CASE WHEN InPeriod = 1 THEN Revenue - ActualCost - PendingCost ELSE 0 END) * 100.0
                / NULLIF(SUM(CASE WHEN InPeriod = 1 THEN Revenue ELSE 0 END), 0) AS DECIMAL(10, 1)),
           SUM(CASE WHEN InPeriod = 1 THEN PendingCost ELSE 0 END), SUM(CASE WHEN InPeriod = 1 THEN NoBomTests ELSE 0 END)
    FROM #L GROUP BY Department HAVING SUM(CASE WHEN InPeriod = 1 THEN 1 ELSE 0 END) > 0
    UNION ALL
    SELECT 'byBillingType', CASE WHEN IsB2B = 1 THEN 'B2B' ELSE 'B2C' END, CASE WHEN IsB2B = 1 THEN 'B2B' ELSE 'B2C' END, CAST(IsB2B AS INT), NULL,
           SUM(CASE WHEN InPeriod = 1 THEN 1 ELSE 0 END), COUNT(DISTINCT CASE WHEN InPeriod = 1 THEN LabOrderId END),
           SUM(CASE WHEN InPeriod = 1 THEN Mrp ELSE 0 END), SUM(CASE WHEN InPeriod = 1 THEN Discount ELSE 0 END),
           SUM(CASE WHEN InPeriod = 1 THEN PartnerMargin ELSE 0 END), SUM(CASE WHEN InPeriod = 1 THEN Revenue ELSE 0 END),
           SUM(CASE WHEN InPeriod = 1 AND IsB2B = 0 THEN Revenue ELSE 0 END), SUM(CASE WHEN InPeriod = 1 AND IsB2B = 1 THEN Revenue ELSE 0 END),
           CAST(SUM(CASE WHEN InPeriod = 1 THEN Revenue ELSE 0 END) / NULLIF(SUM(CASE WHEN InPeriod = 1 THEN 1 ELSE 0 END), 0) AS DECIMAL(18, 2)),
           SUM(CASE WHEN InPeriod = 0 THEN 1 ELSE 0 END), SUM(CASE WHEN InPeriod = 0 THEN Revenue ELSE 0 END),
           CAST(CASE WHEN SUM(CASE WHEN InPeriod = 0 THEN Revenue ELSE 0 END) > 0
                     THEN (SUM(CASE WHEN InPeriod = 1 THEN Revenue ELSE 0 END) - SUM(CASE WHEN InPeriod = 0 THEN Revenue ELSE 0 END)) * 100.0
                          / SUM(CASE WHEN InPeriod = 0 THEN Revenue ELSE 0 END) END AS DECIMAL(10, 1)),
NULL, NULL,
           SUM(CASE WHEN InPeriod = 1 THEN ActualCost + PendingCost ELSE 0 END),
           SUM(CASE WHEN InPeriod = 1 THEN Revenue - ActualCost - PendingCost ELSE 0 END),
           CAST(SUM(CASE WHEN InPeriod = 1 THEN Revenue - ActualCost - PendingCost ELSE 0 END) * 100.0
                / NULLIF(SUM(CASE WHEN InPeriod = 1 THEN Revenue ELSE 0 END), 0) AS DECIMAL(10, 1)),
           SUM(CASE WHEN InPeriod = 1 THEN PendingCost ELSE 0 END), SUM(CASE WHEN InPeriod = 1 THEN NoBomTests ELSE 0 END)
    FROM #L GROUP BY IsB2B HAVING SUM(CASE WHEN InPeriod = 1 THEN 1 ELSE 0 END) > 0
    ORDER BY GroupKey, SortOrder, Revenue DESC, GroupName;

    -- RS3 rows: one per bill line of the period (the bills containing each test), latest first
    SELECT l.LabOrderItemId, l.LabOrderId, o.BillNo, o.OrderDate AS BillDate, l.ItemKey, l.Kind, l.TestCode, l.TestName, l.Department,
           CASE WHEN l.IsB2B = 1 THEN 'B2B' ELSE 'B2C' END AS BillingType,
           CASE WHEN o.AgentType = 'F' THEN f.Franchise_Name WHEN o.AgentType = 'C' THEN c.Corporate_Name END AS PartnerName,
           p.PatientCode, LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           l.Mrp, l.Discount, l.PartnerMargin, l.Revenue,
           l.ActualCost + l.PendingCost AS MaterialCost, l.Revenue - l.ActualCost - l.PendingCost AS Profit,
           CASE WHEN l.OutsourcedTests > 0 AND l.ActualCost + l.PendingCost = 0 THEN 'Outsourced'
                WHEN l.NoBomTests > 0 AND l.ActualCost + l.PendingCost = 0 THEN 'No BOM'
                WHEN l.PendingCost > 0 AND l.ActualCost = 0 THEN 'Estimate (not run yet)'
                WHEN l.PendingCost > 0 THEN 'Actual + estimate'
                WHEN l.Runs > 0 THEN 'Actual'
                ELSE 'No BOM' END AS CostBasis,
           ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username) AS BilledBy
    FROM #L l
    INNER JOIN #O o ON o.LabOrderId = l.LabOrderId
    LEFT  JOIN dbo.PatientMaster p ON p.PatientId = o.PatientId
    LEFT  JOIN dbo.LabFranchiseMaster f ON o.AgentType = 'F' AND f.Franchise_ID = o.B2BAgentID
    LEFT  JOIN dbo.CorporateMaster c ON o.AgentType = 'C' AND c.Corporate_ID = o.B2BAgentID
    LEFT  JOIN dbo.Users u ON u.Id = o.CreatedBy
    WHERE l.InPeriod = 1
    ORDER BY o.OrderDate DESC, o.LabOrderId DESC, l.LabOrderItemId;

    -- RS4 filter options: LAB departments, and who created bills of the branch in the period
    SELECT 'departmentId' AS FilterKey, CAST(d.DeptId AS VARCHAR(20)) AS Value, d.DeptName AS Text
    FROM dbo.DepartmentMaster d
    WHERE ISNULL(d.IsActive, 1) = 1 AND EXISTS (SELECT 1 FROM dbo.LabInvestigationMaster m WHERE m.Department_ID = d.DeptId)
    UNION ALL
    SELECT DISTINCT 'createdBy', CAST(u.Id AS VARCHAR(20)), ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username)
    FROM (SELECT * FROM dbo.LabOrder WHERE IsIPD = 0) lo INNER JOIN dbo.Users u ON u.Id = lo.CreatedBy
    WHERE lo.BranchId = @BranchId AND lo.OrderDate >= @From AND lo.OrderDate < @To
    ORDER BY FilterKey, Text;

    DROP TABLE #O; DROP TABLE #L; DROP TABLE #T; DROP TABLE #LU;
END;
GO
PRINT 'Script 2638 applied: IPD LAB bills left out of the LAB B2C / B2B screens and reports.';
GO
