-- ====================================================================================================
-- Script: 2620_sample_collection_header_list_fast.sql
-- LAB > Sample Collection: the list loads fast again (it failed with "500 Internal Server Error").
-- dbo.usp_SampleCollection_GetHeaderList summed up EVERY test the branch ever had (two passes: counts and container
-- types, each joined to the test / category / sample type masters) and only then kept the chosen dates. That plan asked
-- for a 9 MB memory grant (6.6 MB at the least). On a database server with little free memory the whole query-memory pool
-- is ~8 MB and one query may take only a quarter of it, so the grant could never be met: the query sat in the
-- RESOURCE_SEMAPHORE queue for its full timeout (25 x its cost = ~67 s), the API's 30 s command timeout fired first
-- (HTTP 500) - and every other query of the application that needed memory waited behind it.
-- Same fix as 2614 (Lab Report Dispatch):
--   1. the bills of the chosen dates are picked first (Order Date on IX_LabOrder_OrderDate_Branch, Booking Date on the
--      new IX_LabOrder_Branch_BookingDate; a bill without a booking date is decided by its tests' booking time, as before);
--   2. their tests are staged once, narrow, and counted / their container types listed from that table;
--   3. the list is built from those few rows only - every step needs little or no memory.
-- Same parameters, same result sets, columns and numbers. Full definition (replaces 2418's). Safe to re-run.
-- ====================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID('dbo.fn_LabHomeCollectionHold') IS NULL
    THROW 55120, 'dbo.fn_LabHomeCollectionHold not found - run 2418_sample_collection_home_awaiting_handover.sql first.', 1;
GO

-- the bills booked in a date range (Filter By Date = Booking Date, the page's default)
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.LabOrder') AND name = 'IX_LabOrder_Branch_BookingDate')
    CREATE NONCLUSTERED INDEX IX_LabOrder_Branch_BookingDate
        ON dbo.LabOrder (BranchId, BookingDate)
        INCLUDE (IsActive);
GO

CREATE OR ALTER PROCEDURE dbo.usp_SampleCollection_GetHeaderList
    @BranchId        INT,
    @FromDate        DATETIME      = NULL,
    @ToDate          DATETIME      = NULL,
    @DateFilterType  VARCHAR(20)   = 'BookingDate',
    @StatusFilter    VARCHAR(50)   = 'All',
    @Search          NVARCHAR(100) = NULL,
    -- 2266: a franchise login (its user id): only the orders it created or that are for its franchise; NULL = all
    @CreatedBy       INT           = NULL,
    -- 2390: 'Lab' / 'Home Collection'; NULL or 'All' = every order
    @CollectionType  VARCHAR(30)   = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @FromDate IS NULL
        SET @FromDate = CAST(CAST(GETDATE() AS DATE) AS DATETIME);

    IF @ToDate IS NULL
        SET @ToDate = DATEADD(SECOND, 86399, CAST(CAST(GETDATE() AS DATE) AS DATETIME));
    ELSE IF CAST(@ToDate AS TIME) = '00:00:00'
        SET @ToDate = DATEADD(SECOND, 86399, CAST(CAST(@ToDate AS DATE) AS DATETIME));

    SET @DateFilterType = ISNULL(@DateFilterType, 'BookingDate');
    SET @CollectionType = NULLIF(NULLIF(@CollectionType, ''), 'All');

    -- 2266: the franchise of a franchise login (its orders count as its own)
    DECLARE @FranchiseId INT = NULL;
    IF @CreatedBy IS NOT NULL
        SELECT @FranchiseId = fu.ReferenceUserID FROM dbo.Users fu WHERE fu.Id = @CreatedBy AND fu.User_Type = 'F';

    -- ── 2620 step 1: the bills of the chosen dates ───────────────────────────
    CREATE TABLE #Cand (LabOrderId INT NOT NULL, BookingDate DATETIME NULL);

    IF @DateFilterType = 'OrderDate'
        INSERT INTO #Cand (LabOrderId, BookingDate)
        SELECT lo.LabOrderId, lo.BookingDate
        FROM dbo.LabOrder lo
        WHERE lo.OrderDate BETWEEN @FromDate AND @ToDate
          AND lo.BranchId = @BranchId
          AND lo.IsActive = 1;
    ELSE
    BEGIN
        INSERT INTO #Cand (LabOrderId, BookingDate)
        SELECT lo.LabOrderId, lo.BookingDate
        FROM dbo.LabOrder lo
        WHERE lo.BranchId = @BranchId
          AND lo.BookingDate BETWEEN @FromDate AND @ToDate
          AND lo.IsActive = 1;
        -- a bill without a booking date: its tests' first booking time decides (checked once they are staged)
        INSERT INTO #Cand (LabOrderId, BookingDate)
        SELECT lo.LabOrderId, NULL
        FROM dbo.LabOrder lo
        WHERE lo.BranchId = @BranchId
          AND lo.BookingDate IS NULL
          AND lo.IsActive = 1;
    END;

    -- franchise login / collection type (2266, 2390): a bill stays only where these conditions hold (NULLs never pass)
    IF @CreatedBy IS NOT NULL OR @CollectionType IS NOT NULL
        DELETE c
        FROM #Cand c
        WHERE NOT EXISTS (
            SELECT 1
            FROM dbo.LabOrder lo
            WHERE lo.LabOrderId = c.LabOrderId
              AND (@CreatedBy IS NULL OR lo.CreatedBy = @CreatedBy OR (lo.AgentType = 'F' AND lo.B2BAgentID = @FranchiseId))
              AND (@CollectionType IS NULL
                   OR (@CollectionType = 'Home Collection' AND ISNULL(lo.CollectionType, '') = 'Home Collection')
                   OR (@CollectionType <> 'Home Collection' AND ISNULL(lo.CollectionType, '') <> 'Home Collection')));

    -- ── step 2: their tests, once, narrow ───────────────────────────────────
    -- Only tests whose category needs a sample (Is_Sample_Collection_Required = 1 / not set), as before.
    SELECT
        sc.Laborderid                                                AS LabOrderId,
        ISNULL(sc.CollectionstatusID, 1)                             AS CollectionstatusID,
        sc.Bookingdatetime,
        ISNULL(NULLIF(stm.Container_Type, N''), N'Standard Tube')    AS Container_Type
    INTO #S
    FROM #Cand c
    INNER JOIN dbo.SampleCollection sc ON sc.Laborderid = c.LabOrderId
    LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
    LEFT JOIN dbo.LabTestCategoryMaster cat  ON cat.Category_ID = COALESCE(sc.TestcategoryID, lim.Category_ID)
    LEFT JOIN dbo.LabSampleTypeMaster stm    ON stm.Sample_Type_ID = lim.Sample_Type_ID
    WHERE sc.BranchID = @BranchId
      AND sc.Is_Active = 1
      AND sc.Iscancelled = 0
      AND ISNULL(cat.Is_Sample_Collection_Required, 1) = 1;

    SELECT
        s.LabOrderId,
        COUNT(1)                                                    AS TotalTests,
        SUM(CASE WHEN s.CollectionstatusID = 2 THEN 1 ELSE 0 END)   AS CollectedCount,
        SUM(CASE WHEN s.CollectionstatusID = 1 THEN 1 ELSE 0 END)   AS PendingCount,
        SUM(CASE WHEN s.CollectionstatusID = 3 THEN 1 ELSE 0 END)   AS ReCollectCount,
        SUM(CASE WHEN s.CollectionstatusID = 4 THEN 1 ELSE 0 END)   AS RejectedCount,
        -- (a test without a booking time is skipped, as MIN did - without the "Null value is eliminated" warning)
        NULLIF(MIN(ISNULL(s.Bookingdatetime, '99991231')), '99991231') AS MinBookingDateTime
    INTO #Agg
    FROM #S s
    GROUP BY s.LabOrderId;

    SELECT d.LabOrderId, STRING_AGG(d.Container_Type, N', ') AS ContainerTypes
    INTO #Cont
    FROM (SELECT DISTINCT s.LabOrderId, s.Container_Type FROM #S s) d
    GROUP BY d.LabOrderId;

    -- ── step 3: one row per bill (same columns as before) ───────────────────
    SELECT
        lo.LabOrderId,
        lo.BranchId,
        lo.PatientId,
        p.PatientCode,
        LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        CASE
            WHEN p.DateOfBirth IS NOT NULL THEN
                DATEDIFF(YEAR, p.DateOfBirth, GETDATE()) -
                CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, p.DateOfBirth, GETDATE()), p.DateOfBirth) > GETDATE() THEN 1 ELSE 0 END
            ELSE NULL
        END AS Age,
        p.Gender,
        p.PhoneNumber,
        lo.OrderDate,
        ISNULL(lo.BookingDate, agg.MinBookingDateTime) AS BookingDateTime,
        lo.BillNo,
        lo.TokenNo,
        -- urgent when the order or any of its tests is marked urgent
        CAST(CASE WHEN ISNULL(lo.IsUrgent, 0) = 1
                    OR EXISTS (SELECT 1 FROM dbo.LabOrderItem uli WHERE uli.LabOrderId = lo.LabOrderId AND uli.IsUrgent = 1)
                  THEN 1 ELSE 0 END AS BIT) AS IsUrgent,
        ISNULL(lo.CollectionType, 'Lab') AS CollectionType,
        lo.PhlebotomistId,
        phleb.FullName AS PhlebotomistName,
        hv.Status AS HomeVisitStatus,                                   -- 2390: latest home visit
        CAST(CASE WHEN hold.Msg IS NULL THEN 1 ELSE 0 END AS BIT) AS CanCollect,
        -- 2418: Home Collection with the Phlebotomist App - tubes the app collected are not collected here until handed over
        CASE WHEN hold.Msg IS NOT NULL THEN agg.CollectedCount ELSE 0 END AS WithPhlebotomistCount,
        CASE
            WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 'B'
            ELSE ISNULL(ph.PaymentStatus, 'U')
        END AS PaymentStatus,
        ISNULL(ph.TotalPaid, 0.00) AS TotalPaid,
        ISNULL(ph.BalanceDue, lo.TotalAmount) AS BalanceDue,
        lo.TotalAmount,
        ISNULL(ac.ContainerTypes, '—') AS ContainerTypes,
        agg.TotalTests,
        CASE WHEN hold.Msg IS NOT NULL THEN 0 ELSE agg.CollectedCount END AS CollectedCount,
        CASE WHEN hold.Msg IS NOT NULL THEN agg.PendingCount + agg.CollectedCount ELSE agg.PendingCount END AS PendingCount,
        agg.ReCollectCount,
        agg.RejectedCount,
        CASE
            WHEN hold.Msg IS NOT NULL AND agg.CollectedCount > 0 THEN 'Pending'
            WHEN agg.CollectedCount = agg.TotalTests AND agg.TotalTests > 0 THEN 'Collected'
            WHEN agg.CollectedCount > 0 AND agg.CollectedCount < agg.TotalTests THEN 'Partially Collected'
            WHEN agg.ReCollectCount > 0 THEN 'Re Collect'
            WHEN agg.RejectedCount = agg.TotalTests AND agg.TotalTests > 0 THEN 'Rejected'
            ELSE 'Pending'
        END AS OverallStatus,
        ISNULL(lo.IsB2B, 0) AS IsB2B,
        CASE
            WHEN lo.AgentType = 'F' THEN f.Franchise_Name
            WHEN lo.AgentType = 'C' THEN corp.Corporate_Name
            ELSE NULL
        END AS PartnerName
    INTO #FilteredOrders
    FROM #Agg agg
    INNER JOIN #Cand c             ON c.LabOrderId = agg.LabOrderId
    INNER JOIN dbo.LabOrder lo     ON lo.LabOrderId = agg.LabOrderId
    INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT JOIN dbo.Users phleb ON phleb.Id = lo.PhlebotomistId
    LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
    LEFT JOIN #Cont ac ON ac.LabOrderId = agg.LabOrderId
    LEFT JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = lo.B2BAgentID AND lo.AgentType = 'F'
    LEFT JOIN dbo.CorporateMaster corp ON corp.Corporate_ID = lo.B2BAgentID AND lo.AgentType = 'C'
    OUTER APPLY (SELECT TOP 1 v.Status FROM dbo.LabHomeVisit v WHERE v.LabOrderId = lo.LabOrderId ORDER BY v.VisitId DESC) hv
    OUTER APPLY (SELECT dbo.fn_LabHomeCollectionHold(lo.LabOrderId) AS Msg) hold
    WHERE (@DateFilterType = 'OrderDate'
           OR c.BookingDate IS NOT NULL                                              -- picked by its booking date
           OR agg.MinBookingDateTime BETWEEN @FromDate AND @ToDate)                  -- no booking date: its tests' time
      AND (
          @Search IS NULL OR LTRIM(RTRIM(@Search)) = ''
          OR lo.BillNo LIKE '%' + @Search + '%'
          OR lo.TokenNo LIKE '%' + @Search + '%'
          OR p.PatientCode LIKE '%' + @Search + '%'
          OR p.FirstName LIKE '%' + @Search + '%'
          OR p.LastName LIKE '%' + @Search + '%'
          OR p.PhoneNumber LIKE '%' + @Search + '%'
      );

    -- RS1: Summary Counters
    SELECT
        COUNT(1) AS TotalOrders,
        SUM(CASE WHEN OverallStatus = 'Pending' THEN 1 ELSE 0 END) AS PendingOrders,
        SUM(CASE WHEN OverallStatus = 'Partially Collected' THEN 1 ELSE 0 END) AS PartialOrders,
        SUM(CASE WHEN OverallStatus = 'Collected' THEN 1 ELSE 0 END) AS CollectedOrders
    FROM #FilteredOrders;

    -- RS2: Header Rows (filtered by status)
    DECLARE @NormalizedStatus VARCHAR(50) = UPPER(LTRIM(RTRIM(ISNULL(@StatusFilter, 'ALL'))));

    SELECT *
    FROM #FilteredOrders
    WHERE (
        @NormalizedStatus = 'ALL' OR @NormalizedStatus = ''
        OR (@NormalizedStatus = 'PENDING' AND OverallStatus = 'Pending')
        OR (@NormalizedStatus = 'COLLECTED' AND OverallStatus = 'Collected')
        OR (@NormalizedStatus IN ('PARTIAL', 'PARTIALLY COLLECTED', 'PARTIALLY') AND OverallStatus = 'Partially Collected')
        OR (@NormalizedStatus IN ('RE COLLECT', 'RECOLLECT', 'RE-COLLECT') AND OverallStatus = 'Re Collect')
        OR (@NormalizedStatus = 'REJECTED' AND OverallStatus = 'Rejected')
    )
    ORDER BY IsUrgent DESC, BookingDateTime DESC, LabOrderId DESC;   -- urgent orders always on top

    DROP TABLE #FilteredOrders;
END
GO

PRINT '2620: usp_SampleCollection_GetHeaderList - the chosen dates'' bills only, staged narrow (no large memory grant).';
GO
