/* ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════
   2654  LAB > B2C Order List: the LAB and radiology tests ordered from IPD Patient (LabOrder.IsIPD = 1, bills IPD/...)
         show in the list too, with a Source filter ALL (default) / B2C / IPD.
         usp_LabOrder_GetPagedList gains @Source ('ALL' | 'IPD' | 'B2C'; NULL = 'B2C' = counter bills only, as before, so the
         B2B list and every other caller are unchanged), IsIPD + IpNo on each row, IpdOrders in the stats, and the search
         also finds the IP No. An IPD bill is charged to the IP bill (its LAB payment row is settled, nothing due here).
         Re-runnable.
   ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════ */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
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
    @BookingOnly BIT = 0,                -- 2609: 1 = only bills with Booking enabled (LabOrder.IsBookingRequired)
    -- 2654: which bills - 'ALL' = counter bills and the LAB / radiology tests ordered from IPD Patient (LabOrder.IsIPD = 1, 2637);
    -- 'IPD' = only those; 'B2C' or NULL = counter bills only (as before: B2B list and every other caller unchanged)
    @Source VARCHAR(5) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET ANSI_NULLS ON;
    SET QUOTED_IDENTIFIER ON;

    IF @FromDate IS NULL SET @FromDate = CAST(GETDATE() AS DATE);
    IF @ToDate IS NULL SET @ToDate = CAST(GETDATE() AS DATE);
    IF @PageNumber < 1 SET @PageNumber = 1;
    IF @PageSize < 1 SET @PageSize = 10;
    SET @Source = CASE UPPER(LTRIM(RTRIM(ISNULL(@Source, '')))) WHEN 'ALL' THEN 'ALL' WHEN 'IPD' THEN 'IPD' ELSE 'B2C' END;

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
        ISNULL(SUM(CASE WHEN o.IsB2B = 1 THEN ISNULL(o.B2BTotal, 0.00) ELSE 0.00 END), 0.00) AS B2BTotalAmount,
        ISNULL(SUM(CASE WHEN ISNULL(o.IsIPD, 0) = 1 THEN 1 ELSE 0 END), 0) AS IpdOrders   -- 2654: of TotalOrders, ordered from IPD Patient
    FROM dbo.LabOrder o
    LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = o.LabOrderId AND ph.IsActive = 1
    WHERE (@BranchId IS NULL OR @BranchId = 0 OR o.BranchId = @BranchId)
      AND (@Source = 'ALL' OR (@Source = 'IPD' AND ISNULL(o.IsIPD, 0) = 1) OR (@Source = 'B2C' AND ISNULL(o.IsIPD, 0) = 0))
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
          OR (o.AdmissionId IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.IpdAdmission xa WHERE xa.AdmissionId = o.AdmissionId AND xa.IpNo LIKE '%' + @Search + '%'))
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
            CAST(ISNULL(o.IsIPD, 0) AS BIT) AS IsIPD,                                            -- 2654: ordered from IPD Patient
            (SELECT ia.IpNo FROM dbo.IpdAdmission ia WHERE ia.AdmissionId = o.AdmissionId) AS IpNo,
            ROW_NUMBER() OVER (ORDER BY o.LabOrderId DESC) AS RowNum,
            COUNT(1) OVER() AS TotalCount
        FROM dbo.LabOrder o
        INNER JOIN dbo.PatientMaster p ON p.PatientId = o.PatientId
        LEFT JOIN dbo.Users u ON u.Id = o.CreatedBy
        LEFT JOIN dbo.Users phleb ON phleb.Id = o.PhlebotomistId
        LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = o.LabOrderId AND ph.IsActive = 1
        LEFT JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = o.B2BAgentID AND o.AgentType = 'F'
        LEFT JOIN dbo.CorporateMaster corp ON corp.Corporate_ID = o.B2BAgentID AND o.AgentType = 'C'
        WHERE (@BranchId IS NULL OR @BranchId = 0 OR o.BranchId = @BranchId)
          AND (@Source = 'ALL' OR (@Source = 'IPD' AND ISNULL(o.IsIPD, 0) = 1) OR (@Source = 'B2C' AND ISNULL(o.IsIPD, 0) = 0))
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
          OR (o.AdmissionId IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.IpdAdmission xa WHERE xa.AdmissionId = o.AdmissionId AND xa.IpNo LIKE '%' + @Search + '%'))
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
        IsIPD,
        IpNo,
        TotalCount
    FROM PagedOrders
    WHERE RowNum BETWEEN ((@PageNumber - 1) * @PageSize + 1) AND (@PageNumber * @PageSize)
    ORDER BY LabOrderId DESC;
END;
GO
