-- ============================================================================
-- Migration: 2690_agent_ip_commission_after_discount_reports.sql
-- Description: Agent IP (franchise / Com Agent) commission - commission after discount, and the standard reports.
--   1. Hospital Settings > LAB (per branch): AgentIpCommissionAfterDiscount, default 0 = No.
--        No : commission on the item's rate (LabOrderItem.Price), as before.
--        Yes: the bill's discount is taken off each item's rate first, then the commission % is applied:
--             * overall discount in % (PaymentHeader.HeaderDiscountType 'P'): that % off the rate of each item
--               that carried the discount;
--             * overall discount in amount ('F'): converted to a % of the rates that carried the discount
--               (amount x 100 / their total), then that % off each of those items;
--             * department-wise discount ('D') or membership benefit ('M'): the discount stored on the item's
--               own bill line (PaymentLineItem.LineDiscountAmount);
--             * a bill with no payment record yet has no discount.
--      The setting of the bill's branch is read when commission is calculated; commission already calculated is
--      not changed.
--   2. Agent_IP_Commission_Dtl: Rate_Amount (the item's rate), Discount_Percent, Discount_Amount (taken off before
--      commission). Billed_Amount stays the amount the commission % is applied to (rate - discount).
--   3. fn_AgentIpCommission_Candidates / _Eligible, usp_AgentIpCommission_GetPendingTests / Calculate / GetDetail
--      return and store the three new values. Omitting tests (bill-wise / test-wise) is unchanged.
--   4. Reports > LAB > Franchise (Com Agent) commission, the same set as the Doctor IP reports (2222, 2533, 2534):
--        usp_Api_LabReport_AgentIpStatement     computed commission, bill-wise / test-wise (also the test-wise page)
--        usp_Api_LabReport_AgentIpBusiness      Com Agent business with commission computed / pending
--        usp_Api_LabReport_AgentIpPending       commission not yet computed
--        usp_Api_LabReport_AgentIpUnconfigured  Com Agent items that have no commission rate
--   5. Authorization: five pages under REPORTS.LAB (controller AgentIpCommission), granted to Administrator.
--   6. Franchise commission run, separate from Doctor IP (until now agents followed the Doctor IP mode and time and
--      ran inside the doctors' daily job):
--        HospitalSettings.AgentIpComputeMode  'Manual' (Agent IP Commission screen only) / 'Automatic' (scheduled job
--                                             only) / 'Both'; AgentIpAutoRunTime: time of day of the scheduled run.
--        When the columns are added, each branch starts with its current Doctor IP mode and time, so nothing changes
--        until the setting is changed.
--        Agent_IP_Commission_RunLog + usp_AgentIpCommission_GetDueBranches / StartRun / FinishRun: one scheduled run
--        per branch per day, as Doctor_IP_Commission_RunLog (2222).
--   7. The Agent IP Commission page (MASTER.AGENTIP_COMMISSION, 2689) was granted to no role, so only a Super Admin
--      could calculate franchise commission by hand: each role now gets on it the permission it has on the Doctor IP
--      Commission page (MASTER.DOCTORIP_COMMISSION), where it has none yet.
--   8. The Agent IP Commission page moves from IPD Master to the LAB menu group, still hidden from the menu: it opens
--      with Alt+Shift+A or its URL (/AgentIpCommission). Its controls and endpoints are unchanged.
--   Run after 2689. Re-runnable.
-- ============================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- 1. Setting and columns ---------------------------------------------------------
IF COL_LENGTH('dbo.HospitalSettings', 'AgentIpCommissionAfterDiscount') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD AgentIpCommissionAfterDiscount BIT NOT NULL
        CONSTRAINT DF_HospitalSettings_AgentIpCommissionAfterDiscount DEFAULT 0;
GO
IF COL_LENGTH('dbo.Agent_IP_Commission_Dtl', 'Rate_Amount') IS NULL
    ALTER TABLE dbo.Agent_IP_Commission_Dtl ADD Rate_Amount DECIMAL(18,2) NULL;        -- LabOrderItem.Price
GO
IF COL_LENGTH('dbo.Agent_IP_Commission_Dtl', 'Discount_Percent') IS NULL
    ALTER TABLE dbo.Agent_IP_Commission_Dtl ADD Discount_Percent DECIMAL(9,4) NULL;
GO
IF COL_LENGTH('dbo.Agent_IP_Commission_Dtl', 'Discount_Amount') IS NULL
    ALTER TABLE dbo.Agent_IP_Commission_Dtl ADD Discount_Amount DECIMAL(18,2) NULL;    -- taken off before commission
GO

-- 2. Pending items, with the discount ----------------------------------------------------
CREATE OR ALTER FUNCTION dbo.fn_AgentIpCommission_Candidates
(
    @BranchId INT, @AgentId INT, @FromDate DATE, @ToDate DATE, @CompanyId INT
)
RETURNS TABLE
AS
RETURN
    SELECT h.Agent_IP_Hdr_ID, h.CompanyId, h.Agent_ID, h.Branch_ID, h.Frequency_Of_Disbursal,
           lo.LabOrderId, lo.OrderDate AS Order_Date, lo.PatientId,
           loi.LabOrderItemId, d.Item_Type, CAST(loi.InvestigationId AS BIGINT) AS Test_ID,
           CAST(net.Basis AS DECIMAL(18,2)) AS Billed_Amount,
           d.Commission_Rate,
           CAST(ROUND(net.Basis * d.Commission_Rate / 100.0, 2) AS DECIMAL(18,2)) AS Commission_Amount,
           CAST(CASE WHEN x.Omitted_ID IS NULL THEN 0 ELSE 1 END AS BIT) AS Is_Omitted,
           x.Omitted_ID,
           CAST(CASE WHEN pay.BalanceDue IS NOT NULL AND pay.BalanceDue <= 0 THEN 1 ELSE 0 END AS BIT) AS Is_Bill_Paid,
           CAST(ISNULL(pay.BalanceDue, lo.TotalAmount) AS DECIMAL(18,2)) AS Bill_Balance_Due,
           CAST(CASE WHEN ISNULL(hs.DoctorIpIncludeUnpaidBills, 0) = 0 AND NOT (pay.BalanceDue IS NOT NULL AND pay.BalanceDue <= 0)
                     THEN 1 ELSE 0 END AS BIT) AS Is_Waiting_Payment,
           CAST(loi.Price AS DECIMAL(18,2)) AS Rate_Amount,
           CAST(dc.Pct AS DECIMAL(9,4)) AS Discount_Percent,
           CAST(net.Disc AS DECIMAL(18,2)) AS Discount_Amount
    FROM dbo.LabOrderItem loi
    JOIN dbo.LabOrder lo ON lo.LabOrderId = loi.LabOrderId
    JOIN dbo.Agent_IP_Hdr h ON h.Agent_Type = 'F' AND h.Agent_ID = lo.AgentCommID AND h.Branch_ID = lo.BranchId
                           AND h.IsActive = 1 AND h.IsDeleted = 0
                           AND CAST(lo.OrderDate AS DATE) BETWEEN h.Effective_From AND h.Effective_To
    JOIN dbo.Agent_IP_Dtl d ON d.Agent_IP_Hdr_ID = h.Agent_IP_Hdr_ID AND d.Test_ID = loi.InvestigationId
                           AND ((loi.Type = 'P' AND d.Item_Type = 'Package') OR (loi.Type = 'I' AND d.Item_Type <> 'Package'))
    LEFT JOIN dbo.Agent_IP_Commission_Omitted x ON x.LabOrderItemId = loi.LabOrderItemId AND x.IsActive = 1
    OUTER APPLY (SELECT TOP 1 ph.PaymentHeaderId, ph.BalanceDue, ph.HeaderDiscountType, ph.HeaderDiscountValue, ph.HeaderDiscountAmount
                 FROM dbo.PaymentHeader ph
                 WHERE ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
                 ORDER BY ph.PaymentHeaderId DESC) pay
    OUTER APPLY (SELECT TOP 1 s.DoctorIpIncludeUnpaidBills, s.AgentIpCommissionAfterDiscount FROM dbo.HospitalSettings s
                 WHERE s.BranchID = lo.BranchId AND s.IsActive = 1 ORDER BY s.Id) hs
    -- the item's own bill line (older bills keyed the line by the investigation id)
    OUTER APPLY (SELECT TOP 1 ISNULL(pli.LineDiscountAmount, 0) AS LineDisc, ISNULL(pli.MembershipDiscountAmount, 0) AS MemDisc
                 FROM dbo.PaymentLineItem pli
                 WHERE pli.PaymentHeaderId = pay.PaymentHeaderId AND pli.IsActive = 1 AND pli.LabOrderMiscChargeId IS NULL
                   AND (pli.ModuleLineRefId = loi.LabOrderItemId OR pli.ModuleLineRefId = loi.InvestigationId)
                 ORDER BY CASE WHEN pli.ModuleLineRefId = loi.LabOrderItemId THEN 0 ELSE 1 END, pli.PaymentLineItemId) li
    -- rates that carried the overall discount (their total is the base of an amount discount)
    OUTER APPLY (SELECT SUM(p2.OriginalAmount) AS DiscBase
                 FROM dbo.PaymentLineItem p2
                 WHERE p2.PaymentHeaderId = pay.PaymentHeaderId AND p2.IsActive = 1
                   AND ISNULL(p2.LineDiscountAmount, 0) - ISNULL(p2.MembershipDiscountAmount, 0) > 0) b
    CROSS APPLY (SELECT CASE
                     WHEN ISNULL(hs.AgentIpCommissionAfterDiscount, 0) = 0 OR li.LineDisc IS NULL OR ISNULL(loi.Price, 0) <= 0 THEN 0
                     WHEN pay.HeaderDiscountType = 'P' AND li.LineDisc - li.MemDisc > 0 THEN ISNULL(pay.HeaderDiscountValue, 0)
                     WHEN pay.HeaderDiscountType = 'F' AND li.LineDisc - li.MemDisc > 0 AND ISNULL(b.DiscBase, 0) > 0
                          THEN ISNULL(pay.HeaderDiscountAmount, 0) * 100.0 / b.DiscBase
                     ELSE li.LineDisc * 100.0 / loi.Price   -- department-wise / membership: the line's own discount
                 END AS Pct) dc0
    CROSS APPLY (SELECT CASE WHEN dc0.Pct < 0 THEN 0 WHEN dc0.Pct > 100 THEN 100 ELSE dc0.Pct END AS Pct) dc
    CROSS APPLY (SELECT ROUND(ISNULL(loi.Price, 0) * dc.Pct / 100.0, 2) AS Disc) dd
    CROSS APPLY (SELECT dd.Disc AS Disc, ISNULL(loi.Price, 0) - dd.Disc AS Basis) net
    WHERE ISNULL(loi.is_AgentIPGenerated, 0) = 0
      AND loi.IsActive = 1
      AND lo.IsActive = 1
      AND lo.AgentCommID IS NOT NULL
      AND ISNULL(lo.IsB2B, 0) = 0   -- the Com Agent is set on B2C bills only
      AND lo.BranchId = @BranchId
      AND (@AgentId IS NULL OR lo.AgentCommID = @AgentId)
      AND (@CompanyId IS NULL OR h.CompanyId = @CompanyId)
      AND (@FromDate IS NULL OR CAST(lo.OrderDate AS DATE) >= @FromDate)
      AND (@ToDate IS NULL OR CAST(lo.OrderDate AS DATE) <= @ToDate);
GO

CREATE OR ALTER FUNCTION dbo.fn_AgentIpCommission_Eligible
(
    @BranchId INT, @AgentId INT, @FromDate DATE, @ToDate DATE, @CompanyId INT
)
RETURNS TABLE
AS
RETURN
    SELECT c.Agent_IP_Hdr_ID, c.CompanyId, c.Agent_ID, c.Branch_ID, c.Frequency_Of_Disbursal,
           c.LabOrderId, c.Order_Date, c.PatientId, c.LabOrderItemId, c.Item_Type, c.Test_ID,
           c.Billed_Amount, c.Commission_Rate, c.Commission_Amount,
           c.Rate_Amount, c.Discount_Percent, c.Discount_Amount
    FROM dbo.fn_AgentIpCommission_Candidates(@BranchId, @AgentId, @FromDate, @ToDate, @CompanyId) c
    WHERE c.Is_Omitted = 0 AND c.Is_Waiting_Payment = 0;
GO

CREATE OR ALTER PROCEDURE dbo.usp_AgentIpCommission_GetPendingTests
    @BranchId INT, @DoctorId INT, @FromDate DATE, @ToDate DATE, @CompanyId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT c.LabOrderItemId, c.LabOrderId, lo.BillNo, c.Order_Date,
           LTRIM(RTRIM(ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS Patient_Name,
           c.Item_Type, c.Test_ID, i.Item_Code AS Test_Code, ISNULL(i.Item_Name, 'Unknown') AS Test_Name,
           c.Billed_Amount, c.Commission_Rate, c.Commission_Amount, c.Is_Omitted, c.Is_Bill_Paid, c.Bill_Balance_Due, c.Is_Waiting_Payment,
           x.Reason AS Omit_Reason, x.Omitted_On, u.FullName AS Omitted_By_Name,
           c.Rate_Amount, CAST(c.Discount_Percent AS DECIMAL(9,2)) AS Discount_Percent, c.Discount_Amount
    FROM dbo.fn_AgentIpCommission_Candidates(@BranchId, @DoctorId, @FromDate, @ToDate, @CompanyId) c
    JOIN dbo.LabOrder lo ON lo.LabOrderId = c.LabOrderId
    LEFT JOIN dbo.PatientMaster p ON p.PatientId = c.PatientId
    LEFT JOIN dbo.vw_DoctorIp_Item i ON i.Item_ID = c.Test_ID AND i.IsPackage = CASE WHEN c.Item_Type = 'Package' THEN 1 ELSE 0 END
    LEFT JOIN dbo.Agent_IP_Commission_Omitted x ON x.Omitted_ID = c.Omitted_ID
    LEFT JOIN dbo.Users u ON u.Id = x.Omitted_By
    ORDER BY c.Order_Date, lo.BillNo, i.Item_Name;
END
GO

-- 3. Calculation: same as 2689, storing the rate and the discount taken off --------------------
CREATE OR ALTER PROCEDURE dbo.usp_AgentIpCommission_Calculate
    @BranchId INT, @DoctorId INT = NULL, @FromDate DATE, @ToDate DATE,
    @CompanyId INT = NULL, @UserId INT = NULL, @Source VARCHAR(10) = 'MANUAL'
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @ToDate < @FromDate
    BEGIN
        RAISERROR('To Date must be on or after From Date.', 16, 1);
        RETURN;
    END

    CREATE TABLE #Eligible
    (
        Agent_IP_Hdr_ID INT, CompanyId INT, Agent_ID INT, Branch_ID INT, Frequency_Of_Disbursal VARCHAR(20),
        LabOrderId INT, Order_Date DATETIME, PatientId INT, LabOrderItemId INT PRIMARY KEY, Item_Type VARCHAR(10), Test_ID BIGINT,
        Billed_Amount DECIMAL(18,2), Commission_Rate DECIMAL(18,2), Commission_Amount DECIMAL(18,2),
        Rate_Amount DECIMAL(18,2), Discount_Percent DECIMAL(9,4), Discount_Amount DECIMAL(18,2)
    );
    DECLARE @Hdr TABLE (Commission_Hdr_ID BIGINT, Agent_IP_Hdr_ID INT);

    BEGIN TRANSACTION;

    -- Claim the pending items first, so a manual run and the scheduled run cannot both take them.
    UPDATE loi SET is_AgentIPGenerated = 1
    OUTPUT e.Agent_IP_Hdr_ID, e.CompanyId, e.Agent_ID, e.Branch_ID, e.Frequency_Of_Disbursal, e.LabOrderId, e.Order_Date,
           e.PatientId, e.LabOrderItemId, e.Item_Type, e.Test_ID, e.Billed_Amount, e.Commission_Rate, e.Commission_Amount,
           e.Rate_Amount, e.Discount_Percent, e.Discount_Amount
    INTO #Eligible
    FROM dbo.LabOrderItem loi
    JOIN dbo.fn_AgentIpCommission_Eligible(@BranchId, @DoctorId, @FromDate, @ToDate, @CompanyId) e ON e.LabOrderItemId = loi.LabOrderItemId
    WHERE ISNULL(loi.is_AgentIPGenerated, 0) = 0;

    INSERT INTO dbo.Agent_IP_Commission_Hdr
        (CompanyId, Agent_Type, Agent_ID, Branch_ID, Agent_IP_Hdr_ID, Frequency_Of_Disbursal, Period_From, Period_To,
         Total_Orders, Total_Items, Total_Billed_Amount, Total_Commission, Computed_By, Source)
    OUTPUT inserted.Commission_Hdr_ID, inserted.Agent_IP_Hdr_ID INTO @Hdr
    SELECT CompanyId, 'F', Agent_ID, Branch_ID, Agent_IP_Hdr_ID, MAX(Frequency_Of_Disbursal), @FromDate, @ToDate,
           COUNT(DISTINCT LabOrderId), COUNT(*), SUM(Billed_Amount), SUM(Commission_Amount), @UserId, @Source
    FROM #Eligible
    GROUP BY CompanyId, Agent_ID, Branch_ID, Agent_IP_Hdr_ID;

    INSERT INTO dbo.Agent_IP_Commission_Dtl
        (Commission_Hdr_ID, LabOrderId, LabOrderItemId, Order_Date, PatientId, Item_Type, Test_ID, Billed_Amount, Commission_Rate, Commission_Amount,
         Rate_Amount, Discount_Percent, Discount_Amount)
    SELECT x.Commission_Hdr_ID, e.LabOrderId, e.LabOrderItemId, e.Order_Date, e.PatientId, e.Item_Type, e.Test_ID,
           e.Billed_Amount, e.Commission_Rate, e.Commission_Amount, e.Rate_Amount, e.Discount_Percent, e.Discount_Amount
    FROM #Eligible e
    JOIN @Hdr x ON x.Agent_IP_Hdr_ID = e.Agent_IP_Hdr_ID;

    COMMIT TRANSACTION;

    SELECT e.Agent_ID AS Doctor_ID, f.Franchise_Name AS Doctor_Name, COUNT(DISTINCT e.LabOrderId) AS Orders_Computed,
           COUNT(*) AS Items_Computed, SUM(e.Commission_Amount) AS Total_Commission
    FROM #Eligible e
    JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = e.Agent_ID
    GROUP BY e.Agent_ID, f.Franchise_Name;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_AgentIpCommission_GetDetail
    @CommissionHdrId BIGINT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT ch.Commission_Hdr_ID, ch.Agent_ID AS Doctor_ID, f.Franchise_Name AS Doctor_Name, ch.Branch_ID, b.BranchName AS Branch_Name,
           ch.Agent_IP_Hdr_ID AS Doctor_IP_Hdr_ID, ch.Frequency_Of_Disbursal, ch.Period_From, ch.Period_To,
           ch.Total_Orders, ch.Total_Items, ch.Total_Billed_Amount, ch.Total_Commission,
           ch.Computed_Date, ch.Source, ISNULL(u.FullName, 'System') AS Computed_By_Name
    FROM dbo.Agent_IP_Commission_Hdr ch
    JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = ch.Agent_ID
    LEFT JOIN dbo.Branchmaster b ON b.BranchID = ch.Branch_ID
    LEFT JOIN dbo.Users u ON u.Id = ch.Computed_By
    WHERE ch.Commission_Hdr_ID = @CommissionHdrId AND ch.IsDeleted = 0;

    SELECT cd.Commission_Dtl_ID, cd.LabOrderId, lo.BillNo, cd.Order_Date,
           LTRIM(RTRIM(ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS Patient_Name,
           cd.Item_Type, cd.Test_ID, ISNULL(m.Test_Code, ph.Profile_Code) AS Test_Code,
           ISNULL(ISNULL(m.Test_Name, ph.Profile_Name), 'Unknown') AS Test_Name,
           cd.Billed_Amount, cd.Commission_Rate, cd.Commission_Amount,
           cd.Is_Paid, cd.Paid_Date, cd.Paid_Reference, cd.Paid_Remarks, cd.Paid_On, pu.FullName AS Paid_By_Name,
           ISNULL(cd.Rate_Amount, cd.Billed_Amount) AS Rate_Amount,
           CAST(ISNULL(cd.Discount_Percent, 0) AS DECIMAL(9,2)) AS Discount_Percent,
           ISNULL(cd.Discount_Amount, 0) AS Discount_Amount
    FROM dbo.Agent_IP_Commission_Dtl cd
    JOIN dbo.LabOrder lo ON lo.LabOrderId = cd.LabOrderId
    LEFT JOIN dbo.PatientMaster p ON p.PatientId = cd.PatientId
    LEFT JOIN dbo.LabInvestigationMaster m ON cd.Item_Type <> 'Package' AND m.Test_ID = cd.Test_ID
    LEFT JOIN dbo.LabInvestigationProfileHeader ph ON cd.Item_Type = 'Package' AND ph.Profile_ID = cd.Test_ID
    LEFT JOIN dbo.Users pu ON pu.Id = cd.Paid_By
    WHERE cd.Commission_Hdr_ID = @CommissionHdrId
    ORDER BY cd.Order_Date, cd.LabOrderId, ISNULL(m.Test_Name, ph.Profile_Name);
END
GO

-- 4. Reports (result shape of the Doctor IP reports: summary, groups, rows, filter options) -----------------
-- 4a. Commission statement: every order item whose franchise commission has been computed.
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_AgentIpStatement
    @BranchId INT, @FromDate DATE, @ToDate DATE,
    @AgentId INT = NULL, @ItemType VARCHAR(20) = NULL, @PaidStatus VARCHAR(10) = NULL,   -- PAID / UNPAID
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
           ch.Agent_ID AS AgentId, f.Franchise_Name AS AgentName,
           cd.LabOrderId, lo.BillNo, LTRIM(RTRIM(ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           cd.Item_Type AS ItemType, i.Item_Code AS ItemCode, ISNULL(i.Item_Name, 'Unknown') AS ItemName,
           ISNULL(i.Item_Code + ' - ', '') + ISNULL(i.Item_Name, 'Unknown') AS ItemLabel,
           ISNULL(i.Department_Name, 'Not mapped') AS DepartmentName,
           ISNULL(cd.Rate_Amount, cd.Billed_Amount) AS RateAmount,
           CAST(ISNULL(cd.Discount_Percent, 0) AS DECIMAL(9,2)) AS DiscountPercent,
           ISNULL(cd.Discount_Amount, 0) AS DiscountAmount,
           cd.Billed_Amount AS BilledAmount, cd.Commission_Rate AS CommissionRate, cd.Commission_Amount AS CommissionAmount,
           ch.Commission_Hdr_ID AS RunNo, ch.Computed_Date AS ComputedDate,
           CASE ch.Source WHEN 'AUTO' THEN 'Scheduled' ELSE 'Manual' END AS Source, ch.Frequency_Of_Disbursal AS Frequency,
           CASE WHEN cd.Is_Paid = 1 THEN 'Paid' ELSE 'Not paid' END AS PaidLabel, cd.Paid_Date AS PaidDate, cd.Paid_Reference AS PaidReference
    INTO #R
    FROM dbo.Agent_IP_Commission_Dtl cd
    JOIN dbo.Agent_IP_Commission_Hdr ch ON ch.Commission_Hdr_ID = cd.Commission_Hdr_ID AND ch.IsDeleted = 0
    JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = ch.Agent_ID
    JOIN dbo.LabOrder lo ON lo.LabOrderId = cd.LabOrderId
    LEFT JOIN dbo.PatientMaster p ON p.PatientId = cd.PatientId
    LEFT JOIN dbo.vw_DoctorIp_Item i ON i.Item_ID = cd.Test_ID AND i.IsPackage = CASE WHEN cd.Item_Type = 'Package' THEN 1 ELSE 0 END
    WHERE ch.Branch_ID = @BranchId AND cd.Order_Date >= @From AND cd.Order_Date < @To
      AND (@AgentId IS NULL OR ch.Agent_ID = @AgentId)
      AND (@ItemType IS NULL OR cd.Item_Type = @ItemType)
      AND (@PaidStatus IS NULL OR (@PaidStatus = 'PAID' AND cd.Is_Paid = 1) OR (@PaidStatus = 'UNPAID' AND cd.Is_Paid = 0))
      AND (@Search IS NULL OR lo.BillNo LIKE '%' + @Search + '%' OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%'
           OR i.Item_Name LIKE '%' + @Search + '%' OR i.Item_Code LIKE '%' + @Search + '%');

    SELECT COUNT(DISTINCT AgentId) AS AgentCount, COUNT(DISTINCT LabOrderId) AS BillCount, COUNT(1) AS ItemCount,
           ISNULL(SUM(RateAmount), 0) AS RateAmount, ISNULL(SUM(DiscountAmount), 0) AS DiscountAmount,
           ISNULL(SUM(BilledAmount), 0) AS BilledAmount, ISNULL(SUM(CommissionAmount), 0) AS CommissionAmount,
           CAST(CASE WHEN ISNULL(SUM(BilledAmount), 0) = 0 THEN 0 ELSE SUM(CommissionAmount) * 100.0 / SUM(BilledAmount) END AS DECIMAL(9,2)) AS EffectiveRate,
           ISNULL(SUM(CASE WHEN PaidLabel = 'Paid' THEN CommissionAmount END), 0) AS PaidAmount,
           ISNULL(SUM(CASE WHEN PaidLabel <> 'Paid' THEN CommissionAmount END), 0) AS UnpaidAmount
    FROM #R;

    SELECT g.GroupKey, g.GroupId, g.GroupName, 0 AS SortOrder, COUNT(DISTINCT g.LabOrderId) AS BillCount, COUNT(1) AS ItemCount,
           SUM(g.RateAmount) AS RateAmount, SUM(g.DiscountAmount) AS DiscountAmount,
           SUM(g.BilledAmount) AS BilledAmount, SUM(g.CommissionAmount) AS CommissionAmount,
           CAST(CASE WHEN SUM(g.BilledAmount) = 0 THEN 0 ELSE SUM(g.CommissionAmount) * 100.0 / SUM(g.BilledAmount) END AS DECIMAL(9,2)) AS EffectiveRate
    FROM (SELECT 'byAgent' AS GroupKey, AgentId AS GroupId, AgentName AS GroupName, LabOrderId, RateAmount, DiscountAmount, BilledAmount, CommissionAmount FROM #R
          UNION ALL SELECT 'byItem', NULL, ItemLabel, LabOrderId, RateAmount, DiscountAmount, BilledAmount, CommissionAmount FROM #R
          UNION ALL SELECT 'byDepartment', NULL, DepartmentName, LabOrderId, RateAmount, DiscountAmount, BilledAmount, CommissionAmount FROM #R
          UNION ALL SELECT 'byItemType', NULL, ItemType, LabOrderId, RateAmount, DiscountAmount, BilledAmount, CommissionAmount FROM #R
          UNION ALL SELECT 'byPaid', NULL, PaidLabel, LabOrderId, RateAmount, DiscountAmount, BilledAmount, CommissionAmount FROM #R
          UNION ALL SELECT 'byDate', NULL, OrderDay, LabOrderId, RateAmount, DiscountAmount, BilledAmount, CommissionAmount FROM #R
          UNION ALL SELECT 'byMonth', NULL, OrderMonth, LabOrderId, RateAmount, DiscountAmount, BilledAmount, CommissionAmount FROM #R) g
    GROUP BY g.GroupKey, g.GroupId, g.GroupName
    ORDER BY g.GroupKey, g.GroupName;

    SELECT * FROM #R ORDER BY AgentName, OrderDate, BillNo, ItemName;

    SELECT DISTINCT 'agentId' AS FilterKey, CAST(AgentId AS VARCHAR(10)) AS Value, AgentName AS Text FROM #R ORDER BY Text;
    DROP TABLE #R;
END
GO

-- 4b. Com Agent business: every B2C bill with a Com Agent, with franchise commission computed / pending.
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_AgentIpBusiness
    @BranchId INT, @FromDate DATE, @ToDate DATE,
    @AgentId INT = NULL, @CommissionStatus VARCHAR(20) = NULL,   -- COMPUTED / PENDING / PARTLY / WAITING / OMITTED / NONE
    @Search NVARCHAR(100) = NULL, @UserId INT = NULL, @IsAdmin BIT = 0, @IsSuperAdmin BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @CommissionStatus = NULLIF(UPPER(LTRIM(RTRIM(@CommissionStatus))), '');

    SELECT c.* INTO #C FROM dbo.fn_AgentIpCommission_Candidates(@BranchId, @AgentId, @FromDate, @ToDate, NULL) c;

    SELECT lo.LabOrderId, MAX(lo.OrderDate) AS OrderDate, MAX(lo.BillNo) AS BillNo, MAX(lo.PatientId) AS PatientId, MAX(lo.AgentCommID) AS AgentId,
           COUNT(1) AS ItemCount, SUM(CAST(loi.Price AS DECIMAL(18,2))) AS BilledAmount,
           SUM(CASE WHEN cd.LabOrderItemId IS NOT NULL THEN ISNULL(cd.Discount_Amount, 0)
                    WHEN c.LabOrderItemId IS NOT NULL AND c.Is_Omitted = 0 THEN c.Discount_Amount ELSE 0 END) AS DiscountAmount,
           SUM(CASE WHEN cd.LabOrderItemId IS NOT NULL THEN cd.Billed_Amount
                    WHEN c.LabOrderItemId IS NOT NULL AND c.Is_Omitted = 0 THEN c.Billed_Amount ELSE 0 END) AS EligibleAmount,
           ISNULL(SUM(cd.Commission_Amount), 0) AS CommissionComputed,
           ISNULL(SUM(CASE WHEN c.Is_Omitted = 0 THEN c.Commission_Amount END), 0) AS CommissionPending,
           COUNT(cd.LabOrderItemId) AS ComputedItems,
           COUNT(CASE WHEN c.Is_Omitted = 0 AND c.Is_Waiting_Payment = 0 THEN c.LabOrderItemId END) AS PendingItems,
           COUNT(CASE WHEN c.Is_Omitted = 0 AND c.Is_Waiting_Payment = 1 THEN c.LabOrderItemId END) AS WaitingItems,
           COUNT(CASE WHEN cd.LabOrderItemId IS NULL THEN x.LabOrderItemId END) AS OmittedItems
    INTO #B
    FROM (SELECT * FROM dbo.LabOrder WHERE ISNULL(IsIPD, 0) = 0) lo
    JOIN dbo.LabOrderItem loi ON loi.LabOrderId = lo.LabOrderId AND loi.IsActive = 1
    LEFT JOIN dbo.Agent_IP_Commission_Dtl cd ON cd.LabOrderItemId = loi.LabOrderItemId
    LEFT JOIN #C c ON c.LabOrderItemId = loi.LabOrderItemId
    LEFT JOIN dbo.Agent_IP_Commission_Omitted x ON x.LabOrderItemId = loi.LabOrderItemId AND x.IsActive = 1
    WHERE lo.BranchId = @BranchId AND lo.IsActive = 1 AND ISNULL(lo.IsB2B, 0) = 0 AND lo.AgentCommID IS NOT NULL
      AND lo.OrderDate >= @From AND lo.OrderDate < @To
      AND (@AgentId IS NULL OR lo.AgentCommID = @AgentId)
    GROUP BY lo.LabOrderId;

    SELECT b.LabOrderId, b.OrderDate, CONVERT(VARCHAR(10), CAST(b.OrderDate AS DATE), 23) AS OrderDay, CONVERT(VARCHAR(7), b.OrderDate, 126) AS OrderMonth,
           b.BillNo, b.PatientId, LTRIM(RTRIM(ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           b.AgentId, f.Franchise_Name AS AgentName,
           b.ItemCount, b.BilledAmount, b.DiscountAmount, b.EligibleAmount, b.CommissionComputed, b.CommissionPending,
           b.CommissionComputed + b.CommissionPending AS CommissionTotal,
           s.StatusCode,
           CASE s.StatusCode WHEN 'COMPUTED' THEN 'Computed' WHEN 'PENDING' THEN 'Pending' WHEN 'PARTLY' THEN 'Partly computed'
                             WHEN 'WAITING' THEN 'Waiting for bill payment' WHEN 'OMITTED' THEN 'Omitted from IP' ELSE 'No commission rate' END AS StatusLabel
    INTO #R
    FROM #B b
    JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = b.AgentId
    LEFT JOIN dbo.PatientMaster p ON p.PatientId = b.PatientId
    CROSS APPLY (SELECT CASE WHEN b.ComputedItems > 0 AND (b.PendingItems > 0 OR b.WaitingItems > 0) THEN 'PARTLY' WHEN b.ComputedItems > 0 THEN 'COMPUTED'
                             WHEN b.PendingItems > 0 THEN 'PENDING' WHEN b.WaitingItems > 0 THEN 'WAITING'
                             WHEN b.OmittedItems > 0 THEN 'OMITTED' ELSE 'NONE' END AS StatusCode) s
    WHERE (@CommissionStatus IS NULL OR s.StatusCode = @CommissionStatus)
      AND (@Search IS NULL OR b.BillNo LIKE '%' + @Search + '%' OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%');

    SELECT COUNT(DISTINCT AgentId) AS AgentCount, COUNT(1) AS BillCount, COUNT(DISTINCT PatientId) AS PatientCount,
           ISNULL(SUM(ItemCount), 0) AS ItemCount, ISNULL(SUM(BilledAmount), 0) AS BilledAmount, ISNULL(SUM(DiscountAmount), 0) AS DiscountAmount,
           ISNULL(SUM(EligibleAmount), 0) AS EligibleAmount,
           ISNULL(SUM(CommissionComputed), 0) AS CommissionComputed, ISNULL(SUM(CommissionPending), 0) AS CommissionPending
    FROM #R;

    SELECT g.GroupKey, g.GroupId, g.GroupName, 0 AS SortOrder, COUNT(1) AS BillCount, COUNT(DISTINCT g.PatientId) AS PatientCount,
           SUM(g.BilledAmount) AS BilledAmount, SUM(g.CommissionComputed) AS CommissionComputed, SUM(g.CommissionPending) AS CommissionPending,
           SUM(g.CommissionTotal) AS CommissionTotal
    FROM (SELECT 'byAgent' AS GroupKey, AgentId AS GroupId, AgentName AS GroupName, PatientId, BilledAmount, CommissionComputed, CommissionPending, CommissionTotal FROM #R
          UNION ALL SELECT 'byStatus', NULL, StatusLabel, PatientId, BilledAmount, CommissionComputed, CommissionPending, CommissionTotal FROM #R
          UNION ALL SELECT 'byDate', NULL, OrderDay, PatientId, BilledAmount, CommissionComputed, CommissionPending, CommissionTotal FROM #R
          UNION ALL SELECT 'byMonth', NULL, OrderMonth, PatientId, BilledAmount, CommissionComputed, CommissionPending, CommissionTotal FROM #R) g
    GROUP BY g.GroupKey, g.GroupId, g.GroupName
    ORDER BY g.GroupKey, g.GroupName;

    SELECT * FROM #R ORDER BY AgentName, OrderDate, BillNo;

    SELECT DISTINCT 'agentId' AS FilterKey, CAST(AgentId AS VARCHAR(10)) AS Value, AgentName AS Text FROM #R ORDER BY Text;
    DROP TABLE #R; DROP TABLE #B; DROP TABLE #C;
END
GO

-- 4c. Pending commission: Com Agent items that have a rate but are not computed yet (omitted items left out).
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_AgentIpPending
    @BranchId INT, @FromDate DATE, @ToDate DATE,
    @AgentId INT = NULL, @ItemType VARCHAR(20) = NULL, @Frequency VARCHAR(20) = NULL,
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
           e.Agent_ID AS AgentId, f.Franchise_Name AS AgentName, e.Frequency_Of_Disbursal AS Frequency,
           e.LabOrderId, lo.BillNo, LTRIM(RTRIM(ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           e.Item_Type AS ItemType, ISNULL(i.Item_Code + ' - ', '') + ISNULL(i.Item_Name, 'Unknown') AS ItemLabel,
           e.Rate_Amount AS RateAmount, CAST(e.Discount_Percent AS DECIMAL(9,2)) AS DiscountPercent, e.Discount_Amount AS DiscountAmount,
           e.Billed_Amount AS BilledAmount, e.Commission_Rate AS CommissionRate, e.Commission_Amount AS CommissionAmount,
           CASE WHEN e.Is_Waiting_Payment = 1 THEN 'WAITING' ELSE 'READY' END AS PaymentCode,
           CASE WHEN e.Is_Waiting_Payment = 1 THEN 'Waiting for bill payment' ELSE 'Ready to calculate' END AS PaymentLabel,
           e.Bill_Balance_Due AS BillBalanceDue
    INTO #R
    FROM dbo.fn_AgentIpCommission_Candidates(@BranchId, @AgentId, @FromDate, @ToDate, NULL) e
    JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = e.Agent_ID
    JOIN dbo.LabOrder lo ON lo.LabOrderId = e.LabOrderId
    LEFT JOIN dbo.PatientMaster p ON p.PatientId = e.PatientId
    LEFT JOIN dbo.vw_DoctorIp_Item i ON i.Item_ID = e.Test_ID AND i.IsPackage = CASE WHEN e.Item_Type = 'Package' THEN 1 ELSE 0 END
    WHERE e.Is_Omitted = 0
      AND (@ItemType IS NULL OR e.Item_Type = @ItemType)
      AND (@BillPayment IS NULL OR (@BillPayment = 'WAITING' AND e.Is_Waiting_Payment = 1) OR (@BillPayment = 'READY' AND e.Is_Waiting_Payment = 0))
      AND (@Frequency IS NULL OR e.Frequency_Of_Disbursal = @Frequency)
      AND (@Search IS NULL OR lo.BillNo LIKE '%' + @Search + '%' OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%'
           OR i.Item_Name LIKE '%' + @Search + '%' OR i.Item_Code LIKE '%' + @Search + '%');

    SELECT COUNT(DISTINCT AgentId) AS AgentCount, COUNT(DISTINCT LabOrderId) AS BillCount, COUNT(1) AS ItemCount,
           ISNULL(SUM(RateAmount), 0) AS RateAmount, ISNULL(SUM(DiscountAmount), 0) AS DiscountAmount,
           ISNULL(SUM(BilledAmount), 0) AS BilledAmount, ISNULL(SUM(CommissionAmount), 0) AS CommissionAmount,
           ISNULL(MAX(DaysPending), 0) AS OldestDays,
           COUNT(DISTINCT CASE WHEN PaymentCode = 'WAITING' THEN LabOrderId END) AS WaitingBills,
           ISNULL(SUM(CASE WHEN PaymentCode = 'WAITING' THEN CommissionAmount END), 0) AS WaitingCommission
    FROM #R;

    SELECT g.GroupKey, g.GroupId, g.GroupName, 0 AS SortOrder, COUNT(DISTINCT g.LabOrderId) AS BillCount, COUNT(1) AS ItemCount,
           SUM(g.BilledAmount) AS BilledAmount, SUM(g.CommissionAmount) AS CommissionAmount, MAX(g.DaysPending) AS OldestDays
    FROM (SELECT 'byAgent' AS GroupKey, AgentId AS GroupId, AgentName AS GroupName, LabOrderId, BilledAmount, CommissionAmount, DaysPending FROM #R
          UNION ALL SELECT 'byFrequency', NULL, ISNULL(Frequency, 'Not set'), LabOrderId, BilledAmount, CommissionAmount, DaysPending FROM #R
          UNION ALL SELECT 'byItemType', NULL, ItemType, LabOrderId, BilledAmount, CommissionAmount, DaysPending FROM #R
          UNION ALL SELECT 'byPayment', NULL, PaymentLabel, LabOrderId, BilledAmount, CommissionAmount, DaysPending FROM #R
          UNION ALL SELECT 'byDate', NULL, OrderDay, LabOrderId, BilledAmount, CommissionAmount, DaysPending FROM #R) g
    GROUP BY g.GroupKey, g.GroupId, g.GroupName
    ORDER BY g.GroupKey, g.GroupName;

    SELECT * FROM #R ORDER BY AgentName, OrderDate, BillNo, ItemLabel;

    SELECT DISTINCT 'agentId' AS FilterKey, CAST(AgentId AS VARCHAR(10)) AS Value, AgentName AS Text FROM #R ORDER BY Text;
    DROP TABLE #R;
END
GO

-- 4d. Com Agent order items that earn no franchise commission because no rate applies to them.
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_AgentIpUnconfigured
    @BranchId INT, @FromDate DATE, @ToDate DATE,
    @AgentId INT = NULL, @Reason VARCHAR(20) = NULL,   -- NO_SETUP / NO_PERIOD / NOT_LISTED
    @Search NVARCHAR(100) = NULL, @UserId INT = NULL, @IsAdmin BIT = 0, @IsSuperAdmin BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    IF @ToDate < @FromDate BEGIN DECLARE @s DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @s; END
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), '');
    SET @Reason = NULLIF(UPPER(LTRIM(RTRIM(@Reason))), '');

    SELECT loi.LabOrderItemId, lo.OrderDate, CONVERT(VARCHAR(10), CAST(lo.OrderDate AS DATE), 23) AS OrderDay,
           lo.AgentCommID AS AgentId, f.Franchise_Name AS AgentName,
           lo.LabOrderId, lo.BillNo, LTRIM(RTRIM(ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           ISNULL(i.Item_Type, CASE WHEN loi.Type = 'P' THEN 'Package' ELSE 'Test' END) AS ItemType,
           ISNULL(i.Item_Code + ' - ', '') + ISNULL(i.Item_Name, 'Unknown') AS ItemLabel,
           CAST(loi.Price AS DECIMAL(18,2)) AS BilledAmount,
           r.ReasonCode,
           CASE r.ReasonCode WHEN 'NO_SETUP' THEN 'Franchise has no IP for Agent' WHEN 'NO_PERIOD' THEN 'No active IP for Agent on the order date'
                             ELSE 'Item not in the IP for Agent' END AS ReasonLabel
    INTO #R
    FROM dbo.LabOrderItem loi
    JOIN dbo.LabOrder lo ON lo.LabOrderId = loi.LabOrderId
    JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = lo.AgentCommID
    LEFT JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT JOIN dbo.vw_DoctorIp_Item i ON i.Item_ID = loi.InvestigationId AND i.IsPackage = CASE WHEN loi.Type = 'P' THEN 1 ELSE 0 END
    CROSS APPLY (SELECT CASE
                     WHEN NOT EXISTS (SELECT 1 FROM dbo.Agent_IP_Hdr h WHERE h.Agent_Type = 'F' AND h.Agent_ID = lo.AgentCommID AND h.Branch_ID = lo.BranchId AND h.IsDeleted = 0) THEN 'NO_SETUP'
                     WHEN NOT EXISTS (SELECT 1 FROM dbo.Agent_IP_Hdr h WHERE h.Agent_Type = 'F' AND h.Agent_ID = lo.AgentCommID AND h.Branch_ID = lo.BranchId AND h.IsDeleted = 0 AND h.IsActive = 1
                                        AND CAST(lo.OrderDate AS DATE) BETWEEN h.Effective_From AND h.Effective_To) THEN 'NO_PERIOD'
                     ELSE 'NOT_LISTED' END AS ReasonCode) r
    WHERE lo.BranchId = @BranchId AND lo.IsActive = 1 AND ISNULL(lo.IsB2B, 0) = 0 AND loi.IsActive = 1 AND lo.AgentCommID IS NOT NULL
      AND lo.OrderDate >= @From AND lo.OrderDate < @To
      AND (@AgentId IS NULL OR lo.AgentCommID = @AgentId)
      AND NOT EXISTS (SELECT 1 FROM dbo.Agent_IP_Commission_Dtl cd WHERE cd.LabOrderItemId = loi.LabOrderItemId)
      AND NOT EXISTS (SELECT 1 FROM dbo.fn_AgentIpCommission_Candidates(@BranchId, @AgentId, @FromDate, @ToDate, NULL) c WHERE c.LabOrderItemId = loi.LabOrderItemId)
      AND (@Reason IS NULL OR r.ReasonCode = @Reason)
      AND (@Search IS NULL OR lo.BillNo LIKE '%' + @Search + '%' OR p.FirstName LIKE '%' + @Search + '%' OR p.LastName LIKE '%' + @Search + '%'
           OR i.Item_Name LIKE '%' + @Search + '%' OR i.Item_Code LIKE '%' + @Search + '%');

    SELECT COUNT(DISTINCT AgentId) AS AgentCount, COUNT(DISTINCT LabOrderId) AS BillCount, COUNT(1) AS ItemCount,
           ISNULL(SUM(BilledAmount), 0) AS BilledAmount,
           ISNULL(SUM(CASE WHEN ReasonCode = 'NO_SETUP' THEN BilledAmount END), 0) AS NoSetupAmount,
           ISNULL(SUM(CASE WHEN ReasonCode = 'NO_PERIOD' THEN BilledAmount END), 0) AS NoPeriodAmount,
           ISNULL(SUM(CASE WHEN ReasonCode = 'NOT_LISTED' THEN BilledAmount END), 0) AS NotListedAmount
    FROM #R;

    SELECT g.GroupKey, g.GroupId, g.GroupName, 0 AS SortOrder, COUNT(DISTINCT g.LabOrderId) AS BillCount, COUNT(1) AS ItemCount, SUM(g.BilledAmount) AS BilledAmount
    FROM (SELECT 'byAgent' AS GroupKey, AgentId AS GroupId, AgentName AS GroupName, LabOrderId, BilledAmount FROM #R
          UNION ALL SELECT 'byReason', NULL, ReasonLabel, LabOrderId, BilledAmount FROM #R
          UNION ALL SELECT 'byItem', NULL, ItemLabel, LabOrderId, BilledAmount FROM #R
          UNION ALL SELECT 'byDate', NULL, OrderDay, LabOrderId, BilledAmount FROM #R) g
    GROUP BY g.GroupKey, g.GroupId, g.GroupName
    ORDER BY g.GroupKey, g.GroupName;

    SELECT * FROM #R ORDER BY AgentName, OrderDate, BillNo, ItemLabel;

    SELECT DISTINCT 'agentId' AS FilterKey, CAST(AgentId AS VARCHAR(10)) AS Value, AgentName AS Text FROM #R ORDER BY Text;
    DROP TABLE #R;
END
GO

-- 5. Authorization: pages under Reports > LAB (controller AgentIpCommission; no access code, page permission only) -------
DECLARE @Pages TABLE (Code NVARCHAR(100), Title NVARCHAR(150), Action NVARCHAR(150), Sort INT, Icon NVARCHAR(100));
INSERT INTO @Pages VALUES
 (N'REPORTS.AGENTIPBUSINESS',     N'Franchise (Com Agent) Business',         N'ReportBusiness',     252, N'bi bi-shop me-2'),
 (N'REPORTS.AGENTIPSTATEMENT',    N'Franchise Commission Statement',         N'ReportStatement',    254, N'bi bi-receipt-cutoff me-2'),
 (N'REPORTS.AGENTIPITEMWISE',     N'Test-wise Franchise Commission',         N'ReportItemWise',     256, N'bi bi-clipboard2-pulse me-2'),
 (N'REPORTS.AGENTIPPENDING',      N'Franchise Commission Pending',           N'ReportPending',      258, N'bi bi-hourglass-split me-2'),
 (N'REPORTS.AGENTIPUNCONFIGURED', N'Com Agent Bills without Commission Rate', N'ReportUnconfigured', 260, N'bi bi-exclamation-diamond me-2');

DECLARE @co INT, @menu INT, @page INT, @view INT, @code NVARCHAR(100), @title NVARCHAR(150), @action NVARCHAR(150), @sort INT, @icon NVARCHAR(100);
DECLARE cc CURSOR LOCAL FAST_FORWARD FOR SELECT CompanyId FROM dbo.CompanyMaster WHERE IsActive = 1;
OPEN cc; FETCH NEXT FROM cc INTO @co;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @menu = NULL;
    SELECT @menu = Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = 'REPORTS.LAB' AND CompanyId = @co;
    IF @menu IS NOT NULL
    BEGIN
        DECLARE pg CURSOR LOCAL FAST_FORWARD FOR SELECT Code, Title, Action, Sort, Icon FROM @Pages;
        OPEN pg; FETCH NEXT FROM pg INTO @code, @title, @action, @sort, @icon;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = @co, @Menu_ID = @menu, @Page_Code = @code, @Title = @title,
                 @Controller = N'AgentIpCommission', @Action = @action, @Show_In_Menu = 1, @Sort_Order = @sort, @Icon = @icon, @Page_ID = @page OUTPUT;
            SET @view = NULL;
            SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
            EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET',
                 @Controller = N'AgentIpCommission', @Action = @action, @Source = 'SEED';
            EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET',
                 @Controller = N'AgentIpCommission', @Action = N'GetReportData', @Source = 'SEED';
            FETCH NEXT FROM pg INTO @code, @title, @action, @sort, @icon;
        END
        CLOSE pg; DEALLOCATE pg;
    END
    FETCH NEXT FROM cc INTO @co;
END
CLOSE cc; DEALLOCATE cc;
GO

-- Grant the reports to the Administrator role (Super Admin needs no grant).
DECLARE @role INT, @pageId INT, @companyId INT;
DECLARE gr CURSOR LOCAL FAST_FORWARD FOR
    SELECT r.Id, p.Page_ID, p.CompanyId
    FROM dbo.PageMaster p
    JOIN dbo.roles r ON r.Name = 'Administrator' AND ISNULL(r.CompanyId, p.CompanyId) = p.CompanyId
    WHERE p.Page_Code IN ('REPORTS.AGENTIPBUSINESS', 'REPORTS.AGENTIPSTATEMENT', 'REPORTS.AGENTIPITEMWISE',
                          'REPORTS.AGENTIPPENDING', 'REPORTS.AGENTIPUNCONFIGURED');
OPEN gr; FETCH NEXT FROM gr INTO @role, @pageId, @companyId;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.usp_Auth_RolePermission_Upsert @Role_ID = @role, @Page_ID = @pageId, @Permission = 'A', @CompanyId = @companyId,
         @Reason = N'Franchise commission reports granted to Administrator (script 2690)';
    FETCH NEXT FROM gr INTO @role, @pageId, @companyId;
END
CLOSE gr; DEALLOCATE gr;
GO

-- 6. Franchise commission run mode and scheduled time, own run log ---------------------------------------
IF COL_LENGTH('dbo.HospitalSettings', 'AgentIpComputeMode') IS NULL
BEGIN
    ALTER TABLE dbo.HospitalSettings ADD AgentIpComputeMode VARCHAR(10) NOT NULL
        CONSTRAINT DF_HospitalSettings_AgentIpComputeMode DEFAULT 'Manual'
        CONSTRAINT CK_HospitalSettings_AgentIpComputeMode CHECK (AgentIpComputeMode IN ('Manual', 'Automatic', 'Both'));
    -- start every branch with its Doctor IP mode: agents ran with the doctors until now
    EXEC (N'UPDATE dbo.HospitalSettings SET AgentIpComputeMode = ISNULL(DoctorIpComputeMode, ''Manual'');');
END
GO
IF COL_LENGTH('dbo.HospitalSettings', 'AgentIpAutoRunTime') IS NULL
BEGIN
    ALTER TABLE dbo.HospitalSettings ADD AgentIpAutoRunTime TIME(0) NULL;
    EXEC (N'UPDATE dbo.HospitalSettings SET AgentIpAutoRunTime = DoctorIpAutoRunTime;');
END
GO

IF OBJECT_ID('dbo.Agent_IP_Commission_RunLog', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.Agent_IP_Commission_RunLog
    (
        Run_ID           BIGINT IDENTITY(1,1) PRIMARY KEY,
        Branch_ID        INT NOT NULL,
        Run_Date         DATE NOT NULL,
        Started_On       DATETIME NOT NULL DEFAULT GETDATE(),
        Finished_On      DATETIME NULL,
        Schedules_Due    INT NOT NULL DEFAULT 0,
        Items_Computed   INT NOT NULL DEFAULT 0,
        Total_Commission DECIMAL(18,2) NOT NULL DEFAULT 0,
        Failed_Count     INT NOT NULL DEFAULT 0,
        Message          NVARCHAR(500) NULL
    );
    CREATE UNIQUE INDEX UX_Agent_IP_Commission_RunLog ON dbo.Agent_IP_Commission_RunLog (Branch_ID, Run_Date);
END
GO

-- Branches whose scheduled franchise run is due now: mode Automatic / Both, run time reached, not yet run today.
CREATE OR ALTER PROCEDURE dbo.usp_AgentIpCommission_GetDueBranches
    @Now DATETIME
AS
BEGIN
    SET NOCOUNT ON;
    SELECT hs.BranchID AS Branch_ID, hs.AgentIpComputeMode AS Compute_Mode, hs.AgentIpAutoRunTime AS Run_Time
    FROM dbo.HospitalSettings hs
    WHERE hs.IsActive = 1
      AND hs.AgentIpComputeMode IN ('Automatic', 'Both')
      AND hs.AgentIpAutoRunTime IS NOT NULL
      AND CAST(@Now AS TIME(0)) >= hs.AgentIpAutoRunTime
      AND NOT EXISTS (SELECT 1 FROM dbo.Agent_IP_Commission_RunLog l
                      WHERE l.Branch_ID = hs.BranchID AND l.Run_Date = CAST(@Now AS DATE));
END
GO

-- Claims today's franchise run for a branch. Returns Run_ID, or NULL when another instance already took it.
CREATE OR ALTER PROCEDURE dbo.usp_AgentIpCommission_StartRun
    @BranchId INT, @RunDate DATE
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        INSERT INTO dbo.Agent_IP_Commission_RunLog (Branch_ID, Run_Date) VALUES (@BranchId, @RunDate);
        SELECT CAST(SCOPE_IDENTITY() AS BIGINT) AS Run_ID;
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() IN (2601, 2627) SELECT CAST(NULL AS BIGINT) AS Run_ID; ELSE THROW;
    END CATCH
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_AgentIpCommission_FinishRun
    @RunId BIGINT, @SchedulesDue INT, @ItemsComputed INT, @TotalCommission DECIMAL(18,2), @FailedCount INT, @Message NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.Agent_IP_Commission_RunLog
       SET Finished_On = GETDATE(), Schedules_Due = @SchedulesDue, Items_Computed = @ItemsComputed,
           Total_Commission = @TotalCommission, Failed_Count = @FailedCount, Message = @Message
     WHERE Run_ID = @RunId;
END
GO

-- 7. Agent IP Commission page: same role permission as the Doctor IP Commission page ----------------------------
DECLARE @r INT, @pg INT, @perm CHAR(1), @cid INT;
DECLARE ag CURSOR LOCAL FAST_FORWARD FOR
    SELECT rp.Role_ID, a.Page_ID, rp.Permission, a.CompanyId
    FROM dbo.PageMaster d
    JOIN dbo.RolePermission rp ON rp.Page_ID = d.Page_ID AND rp.Control_ID IS NULL
    JOIN dbo.PageMaster a ON a.Page_Code = 'MASTER.AGENTIP_COMMISSION' AND a.CompanyId = d.CompanyId
    WHERE d.Page_Code = 'MASTER.DOCTORIP_COMMISSION'
      AND NOT EXISTS (SELECT 1 FROM dbo.RolePermission x WHERE x.Page_ID = a.Page_ID AND x.Role_ID = rp.Role_ID AND x.Control_ID IS NULL);
OPEN ag; FETCH NEXT FROM ag INTO @r, @pg, @perm, @cid;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.usp_Auth_RolePermission_Upsert @Role_ID = @r, @Page_ID = @pg, @Permission = @perm, @CompanyId = @cid,
         @Reason = N'Agent IP Commission: same permission as Doctor IP Commission (script 2690)';
    FETCH NEXT FROM ag INTO @r, @pg, @perm, @cid;
END
CLOSE ag; DEALLOCATE ag;
GO

-- 8. Agent IP Commission page: in the LAB menu ------------------------------------------------------------------
DECLARE @labMenu INT, @agPage INT;
SELECT @labMenu = Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = 'LAB' AND CompanyId = 1;
IF @labMenu IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.PageMaster WHERE Page_Code = 'MASTER.AGENTIP_COMMISSION' AND CompanyId = 1)
    EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = 1, @Menu_ID = @labMenu, @Page_Code = N'MASTER.AGENTIP_COMMISSION',
         @Title = N'Franchise (Agent IP) Commission', @Controller = N'AgentIpCommission', @Action = N'Index',
         @Show_In_Menu = 0, @Sort_Order = 130, @Icon = N'bi bi-shop me-2 text-primary', @Page_ID = @agPage OUTPUT;
GO

PRINT 'Script 2690 applied: Agent IP commission after discount, franchise commission reports, franchise run mode.';
GO
