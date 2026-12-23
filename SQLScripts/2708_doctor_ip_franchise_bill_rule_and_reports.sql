-- ============================================================================
-- Migration: 2708_doctor_ip_franchise_bill_rule_and_reports.sql
-- Description: Doctor IP commission on a B2C bill that has both a Referral Doctor (LabOrder.RefDoctorId) and a
--   franchise (Com Agent, LabOrder.AgentCommID).
--   1. Hospital Settings > LAB (per branch): NoDoctorIpIfAgentIp "No Doctor Commission if Franchise Commission", default 0.
--        Yes: such a bill earns no Doctor IP commission, only the franchise's. The franchise being on the bill is enough.
--        No : both are calculated on the bill, as before.
--      Read when Doctor IP is calculated (screen and scheduled job); commission already calculated is not changed.
--      The franchise (Agent IP) calculation is the same in both cases.
--   2. fn_DoctorIpCommission_Candidates: the rule (pending list, Select tests, Calculate, scheduled job).
--   3. Doctor IP reports (Statement / Test-wise, Business, Pending, Unconfigured): FranchiseName of the bill and the
--      group byFranchise. Business: status FRANCHISE for bills stopped by the rule; Unconfigured leaves those out.
--   Replaces the rule of 2707, which stopped the doctor's commission only when the franchise had a rate on the bill
--   (fn_LabBill_FranchiseEarns, dropped here).
--   Run after 2707. Re-runnable.
-- ============================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
IF COL_LENGTH('dbo.HospitalSettings', 'NoDoctorIpIfAgentIp') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD NoDoctorIpIfAgentIp BIT NOT NULL
        CONSTRAINT DF_HospitalSettings_NoDoctorIpIfAgentIp DEFAULT 0;
GO

CREATE OR ALTER FUNCTION dbo.fn_DoctorIpCommission_Candidates
(
    @BranchId INT, @DoctorId INT, @FromDate DATE, @ToDate DATE, @CompanyId INT
)
RETURNS TABLE
AS
RETURN
    SELECT h.Doctor_IP_Hdr_ID, h.CompanyId, h.Doctor_ID, h.Branch_ID, h.Frequency_Of_Disbursal,
           lo.LabOrderId, lo.OrderDate AS Order_Date, lo.PatientId,
           loi.LabOrderItemId, d.Item_Type, CAST(loi.InvestigationId AS BIGINT) AS Test_ID,
           CAST(loi.Price AS DECIMAL(18,2)) AS Billed_Amount,
           d.Commission_Rate,
           CAST(ROUND(loi.Price * d.Commission_Rate / 100.0, 2) AS DECIMAL(18,2)) AS Commission_Amount,
           CAST(CASE WHEN x.Omitted_ID IS NULL THEN 0 ELSE 1 END AS BIT) AS Is_Omitted,
           x.Omitted_ID,
           CAST(CASE WHEN pay.BalanceDue IS NOT NULL AND pay.BalanceDue <= 0 THEN 1 ELSE 0 END AS BIT) AS Is_Bill_Paid,
           CAST(ISNULL(pay.BalanceDue, lo.TotalAmount) AS DECIMAL(18,2)) AS Bill_Balance_Due,
           -- Hospital Settings > LAB: unless bills not fully paid are included, they wait for the next cycle after payment.
           CAST(CASE WHEN ISNULL(hs.DoctorIpIncludeUnpaidBills, 0) = 0 AND NOT (pay.BalanceDue IS NOT NULL AND pay.BalanceDue <= 0)
                     THEN 1 ELSE 0 END AS BIT) AS Is_Waiting_Payment
    FROM dbo.LabOrderItem loi
    JOIN dbo.LabOrder lo ON lo.LabOrderId = loi.LabOrderId
    JOIN dbo.Doctor_IP_Hdr h ON h.Doctor_ID = lo.RefDoctorId AND h.Branch_ID = lo.BranchId
                            AND h.IsActive = 1 AND h.IsDeleted = 0
                            AND CAST(lo.OrderDate AS DATE) BETWEEN h.Effective_From AND h.Effective_To
    JOIN dbo.Doctor_IP_Dtl d ON d.Doctor_IP_Hdr_ID = h.Doctor_IP_Hdr_ID AND d.Test_ID = loi.InvestigationId
                            AND ((loi.Type = 'P' AND d.Item_Type = 'Package') OR (loi.Type = 'I' AND d.Item_Type <> 'Package'))
    LEFT JOIN dbo.Doctor_IP_Commission_Omitted x ON x.LabOrderItemId = loi.LabOrderItemId AND x.IsActive = 1
    OUTER APPLY (SELECT TOP 1 ph.BalanceDue FROM dbo.PaymentHeader ph
                 WHERE ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
                 ORDER BY ph.PaymentHeaderId DESC) pay
    OUTER APPLY (SELECT TOP 1 s.DoctorIpIncludeUnpaidBills, s.NoDoctorIpIfAgentIp FROM dbo.HospitalSettings s
                 WHERE s.BranchID = lo.BranchId AND s.IsActive = 1 ORDER BY s.Id) hs
    WHERE ISNULL(loi.is_IPGenerated, 0) = 0
      AND loi.IsActive = 1
      AND lo.IsActive = 1
      AND ISNULL(lo.IsB2B, 0) = 0   -- B2B (partner / franchise) bills earn no Doctor IP commission
      AND NOT (ISNULL(hs.NoDoctorIpIfAgentIp, 0) = 1 AND lo.AgentCommID IS NOT NULL)   -- 2708: a bill with a franchise pays the franchise only
      AND lo.BranchId = @BranchId
      AND (@DoctorId IS NULL OR lo.RefDoctorId = @DoctorId)
      AND (@CompanyId IS NULL OR h.CompanyId = @CompanyId)
      AND (@FromDate IS NULL OR CAST(lo.OrderDate AS DATE) >= @FromDate)
      AND (@ToDate IS NULL OR CAST(lo.OrderDate AS DATE) <= @ToDate);
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_DoctorIpStatement
    @BranchId INT, @FromDate DATE, @ToDate DATE,
    @DoctorId INT = NULL, @ItemType VARCHAR(20) = NULL, @PaidStatus VARCHAR(10) = NULL,   -- PAID / UNPAID
    @Search NVARCHAR(100) = NULL, @UserId INT = NULL, @IsAdmin BIT = 0, @IsSuperAdmin BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @ItemType = NULLIF(LTRIM(RTRIM(@ItemType)), '');
    SET @PaidStatus = NULLIF(UPPER(LTRIM(RTRIM(@PaidStatus))), '');

    SELECT cd.Commission_Dtl_ID AS CommissionDtlId, cd.Order_Date AS OrderDate,
           CONVERT(VARCHAR(10), CAST(cd.Order_Date AS DATE), 23) AS OrderDay, CONVERT(VARCHAR(7), cd.Order_Date, 126) AS OrderMonth,
           ch.Doctor_ID AS DoctorId, ISNULL(dm.NamePrefix + ' ', '') + dm.FullName AS DoctorName,
           cd.LabOrderId, lo.BillNo, LTRIM(RTRIM(ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           cd.Item_Type AS ItemType, i.Item_Code AS ItemCode, ISNULL(i.Item_Name, 'Unknown') AS ItemName,
           ISNULL(i.Item_Code + ' - ', '') + ISNULL(i.Item_Name, 'Unknown') AS ItemLabel,
           ISNULL(i.Department_Name, 'Not mapped') AS DepartmentName,
           cd.Billed_Amount AS BilledAmount, cd.Commission_Rate AS CommissionRate, cd.Commission_Amount AS CommissionAmount,
           ch.Commission_Hdr_ID AS RunNo, ch.Computed_Date AS ComputedDate,
           CASE ch.Source WHEN 'AUTO' THEN 'Scheduled' ELSE 'Manual' END AS Source, ch.Frequency_Of_Disbursal AS Frequency,
           CASE WHEN cd.Is_Paid = 1 THEN 'Paid' ELSE 'Not paid' END AS PaidLabel, cd.Paid_Date AS PaidDate, cd.Paid_Reference AS PaidReference,
           fr.Franchise_Name AS FranchiseName, ISNULL(fr.Franchise_Name, 'No franchise') AS FranchiseLabel
    INTO #R
    FROM dbo.Doctor_IP_Commission_Dtl cd
    JOIN dbo.Doctor_IP_Commission_Hdr ch ON ch.Commission_Hdr_ID = cd.Commission_Hdr_ID AND ch.IsDeleted = 0
    JOIN dbo.DoctorMaster dm ON dm.DoctorId = ch.Doctor_ID
    JOIN dbo.LabOrder lo ON lo.LabOrderId = cd.LabOrderId
    LEFT JOIN dbo.LabFranchiseMaster fr ON fr.Franchise_ID = lo.AgentCommID AND ISNULL(lo.IsB2B, 0) = 0   -- 2708: the bill's franchise
    LEFT JOIN dbo.PatientMaster p ON p.PatientId = cd.PatientId
    LEFT JOIN dbo.vw_DoctorIp_Item i ON i.Item_ID = cd.Test_ID AND i.IsPackage = CASE WHEN cd.Item_Type = 'Package' THEN 1 ELSE 0 END
    WHERE ch.Branch_ID = @BranchId AND cd.Order_Date >= @From AND cd.Order_Date < @To
      AND (@DoctorId IS NULL OR ch.Doctor_ID = @DoctorId)
      AND (@ItemType IS NULL OR cd.Item_Type = @ItemType)
      AND (@PaidStatus IS NULL OR (@PaidStatus = 'PAID' AND cd.Is_Paid = 1) OR (@PaidStatus = 'UNPAID' AND cd.Is_Paid = 0))
      AND (@Search IS NULL OR lo.BillNo LIKE '%' + @Search + '%' OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%'
           OR i.Item_Name LIKE '%' + @Search + '%' OR i.Item_Code LIKE '%' + @Search + '%');

    SELECT COUNT(DISTINCT DoctorId) AS DoctorCount, COUNT(DISTINCT LabOrderId) AS BillCount, COUNT(1) AS ItemCount,
           ISNULL(SUM(BilledAmount), 0) AS BilledAmount, ISNULL(SUM(CommissionAmount), 0) AS CommissionAmount,
           CAST(CASE WHEN ISNULL(SUM(BilledAmount), 0) = 0 THEN 0 ELSE SUM(CommissionAmount) * 100.0 / SUM(BilledAmount) END AS DECIMAL(9,2)) AS EffectiveRate,
           ISNULL(SUM(CASE WHEN PaidLabel = 'Paid' THEN CommissionAmount END), 0) AS PaidAmount,
           ISNULL(SUM(CASE WHEN PaidLabel <> 'Paid' THEN CommissionAmount END), 0) AS UnpaidAmount
    FROM #R;

    SELECT g.GroupKey, g.GroupId, g.GroupName, 0 AS SortOrder, COUNT(DISTINCT g.LabOrderId) AS BillCount, COUNT(1) AS ItemCount,
           SUM(g.BilledAmount) AS BilledAmount, SUM(g.CommissionAmount) AS CommissionAmount,
           CAST(CASE WHEN SUM(g.BilledAmount) = 0 THEN 0 ELSE SUM(g.CommissionAmount) * 100.0 / SUM(g.BilledAmount) END AS DECIMAL(9,2)) AS EffectiveRate
    FROM (SELECT 'byDoctor' AS GroupKey, DoctorId AS GroupId, DoctorName AS GroupName, LabOrderId, BilledAmount, CommissionAmount FROM #R
          UNION ALL SELECT 'byItem', NULL, ItemLabel, LabOrderId, BilledAmount, CommissionAmount FROM #R
          UNION ALL SELECT 'byDepartment', NULL, DepartmentName, LabOrderId, BilledAmount, CommissionAmount FROM #R
          UNION ALL SELECT 'byItemType', NULL, ItemType, LabOrderId, BilledAmount, CommissionAmount FROM #R
          UNION ALL SELECT 'byPaid', NULL, PaidLabel, LabOrderId, BilledAmount, CommissionAmount FROM #R
          UNION ALL SELECT 'byDate', NULL, OrderDay, LabOrderId, BilledAmount, CommissionAmount FROM #R
          UNION ALL SELECT 'byMonth', NULL, OrderMonth, LabOrderId, BilledAmount, CommissionAmount FROM #R
          UNION ALL SELECT 'byFranchise', NULL, FranchiseLabel, LabOrderId, BilledAmount, CommissionAmount FROM #R) g
    GROUP BY g.GroupKey, g.GroupId, g.GroupName
    ORDER BY g.GroupKey, g.GroupName;

    SELECT * FROM #R ORDER BY DoctorName, OrderDate, BillNo, ItemName;

    SELECT DISTINCT 'doctorId' AS FilterKey, CAST(DoctorId AS VARCHAR(10)) AS Value, DoctorName AS Text FROM #R ORDER BY Text;
    DROP TABLE #R;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_DoctorIpBusiness
    @BranchId INT, @FromDate DATE, @ToDate DATE,
    @DoctorId INT = NULL, @CommissionStatus VARCHAR(20) = NULL,   -- COMPUTED / PENDING / PARTLY / OMITTED / FRANCHISE / NONE
    @Search NVARCHAR(100) = NULL, @UserId INT = NULL, @IsAdmin BIT = 0, @IsSuperAdmin BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @CommissionStatus = NULLIF(UPPER(LTRIM(RTRIM(@CommissionStatus))), '');

    -- 2708: Hospital Settings > LAB "No Doctor Commission if Franchise Commission"
    DECLARE @NoDoctorIfFranchise BIT = ISNULL((SELECT TOP 1 s.NoDoctorIpIfAgentIp FROM dbo.HospitalSettings s WHERE s.BranchID = @BranchId AND s.IsActive = 1 ORDER BY s.Id), 0);

    SELECT lo.LabOrderId, MAX(lo.OrderDate) AS OrderDate, MAX(lo.BillNo) AS BillNo, MAX(lo.PatientId) AS PatientId, MAX(lo.RefDoctorId) AS DoctorId, MAX(lo.AgentCommID) AS FranchiseId,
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
           CASE x.StatusCode WHEN 'COMPUTED' THEN 'Computed' WHEN 'PENDING' THEN 'Pending' WHEN 'PARTLY' THEN 'Partly computed' WHEN 'OMITTED' THEN 'Omitted from IP'
                             WHEN 'FRANCHISE' THEN 'Franchise bill - no Doctor IP' ELSE 'No commission rate' END AS StatusLabel,
           fr.Franchise_Name AS FranchiseName, ISNULL(fr.Franchise_Name, 'No franchise') AS FranchiseLabel
    INTO #R
    FROM #B b
    JOIN dbo.DoctorMaster dm ON dm.DoctorId = b.DoctorId
    LEFT JOIN dbo.LabFranchiseMaster fr ON fr.Franchise_ID = b.FranchiseId   -- 2708: the bill's franchise
    LEFT JOIN dbo.PatientMaster p ON p.PatientId = b.PatientId
    CROSS APPLY (SELECT CASE WHEN b.ComputedItems > 0 AND b.PendingItems > 0 THEN 'PARTLY' WHEN b.ComputedItems > 0 THEN 'COMPUTED'
                             WHEN b.PendingItems > 0 THEN 'PENDING'
                             WHEN @NoDoctorIfFranchise = 1 AND b.FranchiseId IS NOT NULL THEN 'FRANCHISE' WHEN b.OmittedItems > 0 THEN 'OMITTED' ELSE 'NONE' END AS StatusCode) x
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
          UNION ALL SELECT 'byMonth', NULL, OrderMonth, PatientId, BilledAmount, CommissionComputed, CommissionPending, CommissionTotal FROM #R
          UNION ALL SELECT 'byFranchise', NULL, FranchiseLabel, PatientId, BilledAmount, CommissionComputed, CommissionPending, CommissionTotal FROM #R) g
    GROUP BY g.GroupKey, g.GroupId, g.GroupName
    ORDER BY g.GroupKey, g.GroupName;

    SELECT * FROM #R ORDER BY DoctorName, OrderDate, BillNo;

    SELECT DISTINCT 'doctorId' AS FilterKey, CAST(DoctorId AS VARCHAR(10)) AS Value, DoctorName AS Text FROM #R ORDER BY Text;
    DROP TABLE #R; DROP TABLE #B;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_DoctorIpPending
    @BranchId INT, @FromDate DATE, @ToDate DATE,
    @DoctorId INT = NULL, @ItemType VARCHAR(20) = NULL, @Frequency VARCHAR(20) = NULL,
    @BillPayment VARCHAR(20) = NULL,   -- READY / WAITING
    @Search NVARCHAR(100) = NULL, @UserId INT = NULL, @IsAdmin BIT = 0, @IsSuperAdmin BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @ItemType = NULLIF(LTRIM(RTRIM(@ItemType)), '');
    SET @Frequency = NULLIF(LTRIM(RTRIM(@Frequency)), '');
    SET @BillPayment = NULLIF(UPPER(LTRIM(RTRIM(@BillPayment))), '');

    SELECT e.LabOrderItemId, e.Order_Date AS OrderDate, CONVERT(VARCHAR(10), CAST(e.Order_Date AS DATE), 23) AS OrderDay,
           DATEDIFF(DAY, e.Order_Date, GETDATE()) AS DaysPending,
           e.Doctor_ID AS DoctorId, ISNULL(dm.NamePrefix + ' ', '') + dm.FullName AS DoctorName, e.Frequency_Of_Disbursal AS Frequency,
           e.LabOrderId, lo.BillNo, LTRIM(RTRIM(ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           e.Item_Type AS ItemType, ISNULL(i.Item_Code + ' - ', '') + ISNULL(i.Item_Name, 'Unknown') AS ItemLabel,
           e.Billed_Amount AS BilledAmount, e.Commission_Rate AS CommissionRate, e.Commission_Amount AS CommissionAmount,
           CASE WHEN e.Is_Waiting_Payment = 1 THEN 'WAITING' ELSE 'READY' END AS PaymentCode,
           CASE WHEN e.Is_Waiting_Payment = 1 THEN 'Waiting for bill payment' ELSE 'Ready to calculate' END AS PaymentLabel,
           e.Bill_Balance_Due AS BillBalanceDue,
           fr.Franchise_Name AS FranchiseName, ISNULL(fr.Franchise_Name, 'No franchise') AS FranchiseLabel
    INTO #R
    FROM dbo.fn_DoctorIpCommission_Candidates(@BranchId, @DoctorId, @FromDate, @ToDate, NULL) e
    JOIN dbo.DoctorMaster dm ON dm.DoctorId = e.Doctor_ID
    JOIN dbo.LabOrder lo ON lo.LabOrderId = e.LabOrderId
    LEFT JOIN dbo.LabFranchiseMaster fr ON fr.Franchise_ID = lo.AgentCommID AND ISNULL(lo.IsB2B, 0) = 0   -- 2708: the bill's franchise
    LEFT JOIN dbo.PatientMaster p ON p.PatientId = e.PatientId
    LEFT JOIN dbo.vw_DoctorIp_Item i ON i.Item_ID = e.Test_ID AND i.IsPackage = CASE WHEN e.Item_Type = 'Package' THEN 1 ELSE 0 END
    WHERE e.Is_Omitted = 0
      AND (@ItemType IS NULL OR e.Item_Type = @ItemType)
      AND (@BillPayment IS NULL OR (@BillPayment = 'WAITING' AND e.Is_Waiting_Payment = 1) OR (@BillPayment = 'READY' AND e.Is_Waiting_Payment = 0))
      AND (@Frequency IS NULL OR e.Frequency_Of_Disbursal = @Frequency)
      AND (@Search IS NULL OR lo.BillNo LIKE '%' + @Search + '%' OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%'
           OR i.Item_Name LIKE '%' + @Search + '%' OR i.Item_Code LIKE '%' + @Search + '%');

    SELECT COUNT(DISTINCT DoctorId) AS DoctorCount, COUNT(DISTINCT LabOrderId) AS BillCount, COUNT(1) AS ItemCount,
           ISNULL(SUM(BilledAmount), 0) AS BilledAmount, ISNULL(SUM(CommissionAmount), 0) AS CommissionAmount,
           ISNULL(MAX(DaysPending), 0) AS OldestDays,
           COUNT(DISTINCT CASE WHEN PaymentCode = 'WAITING' THEN LabOrderId END) AS WaitingBills,
           ISNULL(SUM(CASE WHEN PaymentCode = 'WAITING' THEN CommissionAmount END), 0) AS WaitingCommission
    FROM #R;

    SELECT g.GroupKey, g.GroupId, g.GroupName, 0 AS SortOrder, COUNT(DISTINCT g.LabOrderId) AS BillCount, COUNT(1) AS ItemCount,
           SUM(g.BilledAmount) AS BilledAmount, SUM(g.CommissionAmount) AS CommissionAmount, MAX(g.DaysPending) AS OldestDays
    FROM (SELECT 'byDoctor' AS GroupKey, DoctorId AS GroupId, DoctorName AS GroupName, LabOrderId, BilledAmount, CommissionAmount, DaysPending FROM #R
          UNION ALL SELECT 'byFrequency', NULL, ISNULL(Frequency, 'Not set'), LabOrderId, BilledAmount, CommissionAmount, DaysPending FROM #R
          UNION ALL SELECT 'byItemType', NULL, ItemType, LabOrderId, BilledAmount, CommissionAmount, DaysPending FROM #R
          UNION ALL SELECT 'byPayment', NULL, PaymentLabel, LabOrderId, BilledAmount, CommissionAmount, DaysPending FROM #R
          UNION ALL SELECT 'byDate', NULL, OrderDay, LabOrderId, BilledAmount, CommissionAmount, DaysPending FROM #R
          UNION ALL SELECT 'byFranchise', NULL, FranchiseLabel, LabOrderId, BilledAmount, CommissionAmount, DaysPending FROM #R) g
    GROUP BY g.GroupKey, g.GroupId, g.GroupName
    ORDER BY g.GroupKey, g.GroupName;

    SELECT * FROM #R ORDER BY DoctorName, OrderDate, BillNo, ItemLabel;

    SELECT DISTINCT 'doctorId' AS FilterKey, CAST(DoctorId AS VARCHAR(10)) AS Value, DoctorName AS Text FROM #R ORDER BY Text;
    DROP TABLE #R;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_DoctorIpUnconfigured
    @BranchId INT, @FromDate DATE, @ToDate DATE,
    @DoctorId INT = NULL, @Reason VARCHAR(20) = NULL,   -- NO_SETUP / NO_PERIOD / NOT_LISTED
    @Search NVARCHAR(100) = NULL, @UserId INT = NULL, @IsAdmin BIT = 0, @IsSuperAdmin BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @Reason = NULLIF(UPPER(LTRIM(RTRIM(@Reason))), '');

    -- 2708: Hospital Settings > LAB "No Doctor Commission if Franchise Commission"
    DECLARE @NoDoctorIfFranchise BIT = ISNULL((SELECT TOP 1 s.NoDoctorIpIfAgentIp FROM dbo.HospitalSettings s WHERE s.BranchID = @BranchId AND s.IsActive = 1 ORDER BY s.Id), 0);

    SELECT loi.LabOrderItemId, lo.OrderDate, CONVERT(VARCHAR(10), CAST(lo.OrderDate AS DATE), 23) AS OrderDay,
           lo.RefDoctorId AS DoctorId, ISNULL(dm.NamePrefix + ' ', '') + dm.FullName AS DoctorName,
           lo.LabOrderId, lo.BillNo, LTRIM(RTRIM(ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           ISNULL(i.Item_Type, CASE WHEN loi.Type = 'P' THEN 'Package' ELSE 'Test' END) AS ItemType,
           ISNULL(i.Item_Code + ' - ', '') + ISNULL(i.Item_Name, 'Unknown') AS ItemLabel,
           CAST(loi.Price AS DECIMAL(18,2)) AS BilledAmount,
           r.ReasonCode,
           CASE r.ReasonCode WHEN 'NO_SETUP' THEN 'Doctor has no Doctor IP' WHEN 'NO_PERIOD' THEN 'No active Doctor IP on the order date'
                             ELSE 'Item not in the Doctor IP' END AS ReasonLabel,
           fr.Franchise_Name AS FranchiseName, ISNULL(fr.Franchise_Name, 'No franchise') AS FranchiseLabel
    INTO #R
    FROM dbo.LabOrderItem loi
    JOIN dbo.LabOrder lo ON lo.LabOrderId = loi.LabOrderId
    JOIN dbo.DoctorMaster dm ON dm.DoctorId = lo.RefDoctorId
    LEFT JOIN dbo.LabFranchiseMaster fr ON fr.Franchise_ID = lo.AgentCommID AND ISNULL(lo.IsB2B, 0) = 0   -- 2708: the bill's franchise
    LEFT JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT JOIN dbo.vw_DoctorIp_Item i ON i.Item_ID = loi.InvestigationId AND i.IsPackage = CASE WHEN loi.Type = 'P' THEN 1 ELSE 0 END
    CROSS APPLY (SELECT CASE
                     WHEN NOT EXISTS (SELECT 1 FROM dbo.Doctor_IP_Hdr h WHERE h.Doctor_ID = lo.RefDoctorId AND h.Branch_ID = lo.BranchId AND h.IsDeleted = 0) THEN 'NO_SETUP'
                     WHEN NOT EXISTS (SELECT 1 FROM dbo.Doctor_IP_Hdr h WHERE h.Doctor_ID = lo.RefDoctorId AND h.Branch_ID = lo.BranchId AND h.IsDeleted = 0 AND h.IsActive = 1
                                        AND CAST(lo.OrderDate AS DATE) BETWEEN h.Effective_From AND h.Effective_To) THEN 'NO_PERIOD'
                     ELSE 'NOT_LISTED' END AS ReasonCode) r
    WHERE lo.BranchId = @BranchId AND lo.IsActive = 1 AND ISNULL(lo.IsB2B, 0) = 0 AND loi.IsActive = 1 AND lo.RefDoctorId IS NOT NULL
      AND lo.OrderDate >= @From AND lo.OrderDate < @To
      AND (@DoctorId IS NULL OR lo.RefDoctorId = @DoctorId)
      AND NOT EXISTS (SELECT 1 FROM dbo.Doctor_IP_Commission_Dtl cd WHERE cd.LabOrderItemId = loi.LabOrderItemId)
      AND NOT EXISTS (SELECT 1 FROM dbo.fn_DoctorIpCommission_Eligible(@BranchId, @DoctorId, @FromDate, @ToDate, NULL) e WHERE e.LabOrderItemId = loi.LabOrderItemId)
      AND NOT EXISTS (SELECT 1 FROM dbo.Doctor_IP_Commission_Omitted x WHERE x.LabOrderItemId = loi.LabOrderItemId AND x.IsActive = 1)
      AND (@NoDoctorIfFranchise = 0 OR lo.AgentCommID IS NULL)   -- 2708: no doctor commission by rule, not a missing rate
      AND (@Reason IS NULL OR r.ReasonCode = @Reason)
      AND (@Search IS NULL OR lo.BillNo LIKE '%' + @Search + '%' OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%'
           OR i.Item_Name LIKE '%' + @Search + '%' OR i.Item_Code LIKE '%' + @Search + '%');

    SELECT COUNT(DISTINCT DoctorId) AS DoctorCount, COUNT(DISTINCT LabOrderId) AS BillCount, COUNT(1) AS ItemCount,
           ISNULL(SUM(BilledAmount), 0) AS BilledAmount,
           ISNULL(SUM(CASE WHEN ReasonCode = 'NO_SETUP' THEN BilledAmount END), 0) AS NoSetupAmount,
           ISNULL(SUM(CASE WHEN ReasonCode = 'NO_PERIOD' THEN BilledAmount END), 0) AS NoPeriodAmount,
           ISNULL(SUM(CASE WHEN ReasonCode = 'NOT_LISTED' THEN BilledAmount END), 0) AS NotListedAmount
    FROM #R;

    SELECT g.GroupKey, g.GroupId, g.GroupName, 0 AS SortOrder, COUNT(DISTINCT g.LabOrderId) AS BillCount, COUNT(1) AS ItemCount, SUM(g.BilledAmount) AS BilledAmount
    FROM (SELECT 'byDoctor' AS GroupKey, DoctorId AS GroupId, DoctorName AS GroupName, LabOrderId, BilledAmount FROM #R
          UNION ALL SELECT 'byReason', NULL, ReasonLabel, LabOrderId, BilledAmount FROM #R
          UNION ALL SELECT 'byItem', NULL, ItemLabel, LabOrderId, BilledAmount FROM #R
          UNION ALL SELECT 'byDate', NULL, OrderDay, LabOrderId, BilledAmount FROM #R
          UNION ALL SELECT 'byFranchise', NULL, FranchiseLabel, LabOrderId, BilledAmount FROM #R) g
    GROUP BY g.GroupKey, g.GroupId, g.GroupName
    ORDER BY g.GroupKey, g.GroupName;

    SELECT * FROM #R ORDER BY DoctorName, OrderDate, BillNo, ItemLabel;

    SELECT DISTINCT 'doctorId' AS FilterKey, CAST(DoctorId AS VARCHAR(10)) AS Value, DoctorName AS Text FROM #R ORDER BY Text;
    DROP TABLE #R;
END
GO

DROP FUNCTION IF EXISTS dbo.fn_LabBill_FranchiseEarns;
GO

PRINT 'Script 2708 applied: no doctor commission if franchise commission; franchise shown on the Doctor IP reports.';
GO
