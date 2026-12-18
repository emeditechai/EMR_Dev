-- ============================================================================
-- Migration: 2689_agent_ip_commission.sql
-- Description: Agent IP commission - the commission of the B2C bill's "Com Agent" (LabOrder.AgentCommID, a franchise,
--   SQLScripts/2687), computed with the rates of its IP for Agent (Agent_IP_Hdr / Agent_IP_Dtl, SQLScripts/2682).
--   Same logic as the Doctor IP commission (2221, 2450, 2533, 2534), with the agent in place of the referral doctor:
--     * an item earns commission when the bill's branch has an active Agent IP for LabOrder.AgentCommID whose
--       effective period holds the order date, and the test / profile / package is listed in it;
--       basis = LabOrderItem.Price x commission %;
--     * B2C bills only (IsB2B = 0); omitted tests are left out; with Hospital Settings > LAB "include bills not fully
--       paid" = No (DoctorIpIncludeUnpaidBills), a bill waits until it is fully paid;
--     * each order item is computed once: LabOrderItem.is_AgentIPGenerated (separate from the doctor's is_IPGenerated,
--       so a bill can earn both a doctor IP and an agent IP);
--     * commission paid is marked per bill.
--   * Agent_IP_Commission_Hdr / _Dtl / _Omitted - same columns as the Doctor_IP_Commission_* tables.
--   * fn_AgentIpCommission_Candidates / _Eligible, usp_AgentIpCommission_GetPending / GetPendingTests / SetOmitted /
--     Calculate / GetList / GetDetail / SetPaid / GetDueSchedules. Result columns use the names of the Doctor IP
--     procedures (Doctor_ID = the franchise id, Doctor_Name = the franchise, Doctor_IP_Hdr_ID = Agent_IP_Hdr_ID) so the
--     API reads both with the same models.
--   * The scheduled run (Hospital Settings > LAB run mode Automatic / Both) computes agents with doctors, in the same
--     daily run per branch (Doctor_IP_Commission_RunLog).
--   * Authorization: hidden page MASTER.AGENTIP_COMMISSION (controller AgentIpCommission) under IPD Master, with
--     CALCULATE / DETAILS / OMIT / PAY. It opens with the Doctor IP access code (one unlock for all Doctor IP screens).
--   Run after 2687. Re-runnable.
-- ============================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- 1. Flag and tables ------------------------------------------------------------
IF COL_LENGTH('dbo.LabOrderItem', 'is_AgentIPGenerated') IS NULL
    ALTER TABLE dbo.LabOrderItem ADD is_AgentIPGenerated BIT NULL;   -- NULL / 0 = pending, 1 = agent commission computed
GO

IF OBJECT_ID('dbo.Agent_IP_Commission_Hdr', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.Agent_IP_Commission_Hdr
    (
        Commission_Hdr_ID      BIGINT IDENTITY(1,1) PRIMARY KEY,
        CompanyId              INT NOT NULL DEFAULT 1,
        Agent_Type             CHAR(1) NOT NULL DEFAULT 'F',
        Agent_ID               INT NOT NULL,              -- LabFranchiseMaster.Franchise_ID
        Branch_ID              INT NOT NULL,
        Agent_IP_Hdr_ID        INT NOT NULL,
        Frequency_Of_Disbursal VARCHAR(20) NULL,
        Period_From            DATE NOT NULL,
        Period_To              DATE NOT NULL,
        Total_Orders           INT NOT NULL DEFAULT 0,
        Total_Items            INT NOT NULL DEFAULT 0,
        Total_Billed_Amount    DECIMAL(18,2) NOT NULL DEFAULT 0,
        Total_Commission       DECIMAL(18,2) NOT NULL DEFAULT 0,
        Computed_Date          DATETIME NOT NULL DEFAULT GETDATE(),
        Computed_By            INT NULL,
        Source                 VARCHAR(10) NOT NULL DEFAULT 'MANUAL',   -- MANUAL / AUTO
        IsDeleted              BIT NOT NULL DEFAULT 0
    );
    CREATE INDEX IX_Agent_IP_Commission_Hdr_Agent ON dbo.Agent_IP_Commission_Hdr (Branch_ID, Agent_ID, Period_From, Period_To);
END
GO

IF OBJECT_ID('dbo.Agent_IP_Commission_Dtl', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.Agent_IP_Commission_Dtl
    (
        Commission_Dtl_ID BIGINT IDENTITY(1,1) PRIMARY KEY,
        Commission_Hdr_ID BIGINT NOT NULL REFERENCES dbo.Agent_IP_Commission_Hdr (Commission_Hdr_ID),
        LabOrderId        INT NOT NULL,
        LabOrderItemId    INT NOT NULL,
        Order_Date        DATETIME NOT NULL,
        PatientId         INT NOT NULL,
        Item_Type         VARCHAR(10) NOT NULL DEFAULT 'Test',
        Test_ID           BIGINT NOT NULL,
        Billed_Amount     DECIMAL(18,2) NOT NULL,
        Commission_Rate   DECIMAL(18,2) NOT NULL,
        Commission_Amount DECIMAL(18,2) NOT NULL,
        Is_Paid           BIT NOT NULL DEFAULT 0,
        Paid_Date         DATE NULL,
        Paid_Reference    NVARCHAR(100) NULL,
        Paid_Remarks      NVARCHAR(250) NULL,
        Paid_By           INT NULL,
        Paid_On           DATETIME NULL
    );
    CREATE UNIQUE INDEX UX_Agent_IP_Commission_Dtl_Item ON dbo.Agent_IP_Commission_Dtl (LabOrderItemId);
    CREATE INDEX IX_Agent_IP_Commission_Dtl_Hdr ON dbo.Agent_IP_Commission_Dtl (Commission_Hdr_ID, LabOrderId);
END
GO

IF OBJECT_ID('dbo.Agent_IP_Commission_Omitted', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.Agent_IP_Commission_Omitted
    (
        Omitted_ID        BIGINT IDENTITY(1,1) PRIMARY KEY,
        CompanyId         INT NOT NULL,
        Branch_ID         INT NOT NULL,
        Agent_Type        CHAR(1) NOT NULL DEFAULT 'F',
        Agent_ID          INT NOT NULL,
        Agent_IP_Hdr_ID   INT NOT NULL,
        LabOrderId        INT NOT NULL,
        LabOrderItemId    INT NOT NULL,
        Item_Type         VARCHAR(10) NOT NULL,
        Test_ID           BIGINT NOT NULL,
        Billed_Amount     DECIMAL(18,2) NOT NULL,
        Commission_Rate   DECIMAL(18,2) NOT NULL,
        Commission_Amount DECIMAL(18,2) NOT NULL,
        Reason            NVARCHAR(250) NULL,
        Omitted_By        INT NULL,
        Omitted_On        DATETIME NOT NULL DEFAULT GETDATE(),
        IsActive          BIT NOT NULL DEFAULT 1,
        Restored_By       INT NULL,
        Restored_On       DATETIME NULL
    );
    CREATE UNIQUE INDEX UX_Agent_IP_Commission_Omitted_Item ON dbo.Agent_IP_Commission_Omitted (LabOrderItemId) WHERE IsActive = 1;
END
GO

-- 2. Pending items ----------------------------------------------------------------
-- Every agent-commission item not yet computed, with Is_Omitted / payment status (as fn_DoctorIpCommission_Candidates).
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
    JOIN dbo.Agent_IP_Hdr h ON h.Agent_Type = 'F' AND h.Agent_ID = lo.AgentCommID AND h.Branch_ID = lo.BranchId
                           AND h.IsActive = 1 AND h.IsDeleted = 0
                           AND CAST(lo.OrderDate AS DATE) BETWEEN h.Effective_From AND h.Effective_To
    JOIN dbo.Agent_IP_Dtl d ON d.Agent_IP_Hdr_ID = h.Agent_IP_Hdr_ID AND d.Test_ID = loi.InvestigationId
                           AND ((loi.Type = 'P' AND d.Item_Type = 'Package') OR (loi.Type = 'I' AND d.Item_Type <> 'Package'))
    LEFT JOIN dbo.Agent_IP_Commission_Omitted x ON x.LabOrderItemId = loi.LabOrderItemId AND x.IsActive = 1
    OUTER APPLY (SELECT TOP 1 ph.BalanceDue FROM dbo.PaymentHeader ph
                 WHERE ph.ModuleCode = 'LAB' AND ph.ModuleRefId = lo.LabOrderId AND ph.IsActive = 1
                 ORDER BY ph.PaymentHeaderId DESC) pay
    OUTER APPLY (SELECT TOP 1 s.DoctorIpIncludeUnpaidBills FROM dbo.HospitalSettings s
                 WHERE s.BranchID = lo.BranchId AND s.IsActive = 1 ORDER BY s.Id) hs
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

-- Items that are computed by Calculate: not omitted, not waiting for payment.
CREATE OR ALTER FUNCTION dbo.fn_AgentIpCommission_Eligible
(
    @BranchId INT, @AgentId INT, @FromDate DATE, @ToDate DATE, @CompanyId INT
)
RETURNS TABLE
AS
RETURN
    SELECT c.Agent_IP_Hdr_ID, c.CompanyId, c.Agent_ID, c.Branch_ID, c.Frequency_Of_Disbursal,
           c.LabOrderId, c.Order_Date, c.PatientId, c.LabOrderItemId, c.Item_Type, c.Test_ID,
           c.Billed_Amount, c.Commission_Rate, c.Commission_Amount
    FROM dbo.fn_AgentIpCommission_Candidates(@BranchId, @AgentId, @FromDate, @ToDate, @CompanyId) c
    WHERE c.Is_Omitted = 0 AND c.Is_Waiting_Payment = 0;
GO

CREATE OR ALTER PROCEDURE dbo.usp_AgentIpCommission_GetPending
    @BranchId INT, @DoctorId INT = NULL, @FromDate DATE = NULL, @ToDate DATE = NULL, @CompanyId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;   -- @DoctorId = the franchise (same parameter names as usp_DoctorIpCommission_GetPending)
    SELECT c.Agent_ID AS Doctor_ID, f.Franchise_Name AS Doctor_Name, MAX(c.Frequency_Of_Disbursal) AS Frequency_Of_Disbursal,
           COUNT(DISTINCT CASE WHEN c.Is_Omitted = 0 AND c.Is_Waiting_Payment = 0 THEN c.LabOrderId END) AS Pending_Orders,
           SUM(CASE WHEN c.Is_Omitted = 0 AND c.Is_Waiting_Payment = 0 THEN 1 ELSE 0 END) AS Pending_Items,
           ISNULL(SUM(CASE WHEN c.Is_Omitted = 0 AND c.Is_Waiting_Payment = 0 THEN c.Billed_Amount END), 0) AS Pending_Amount,
           ISNULL(SUM(CASE WHEN c.Is_Omitted = 0 AND c.Is_Waiting_Payment = 0 THEN c.Commission_Amount END), 0) AS Estimated_Commission,
           SUM(CASE WHEN c.Is_Omitted = 1 THEN 1 ELSE 0 END) AS Omitted_Items,
           ISNULL(SUM(CASE WHEN c.Is_Omitted = 1 THEN c.Billed_Amount END), 0) AS Omitted_Amount,
           ISNULL(SUM(CASE WHEN c.Is_Omitted = 1 THEN c.Commission_Amount END), 0) AS Omitted_Commission,
           SUM(CASE WHEN c.Is_Omitted = 0 AND c.Is_Waiting_Payment = 1 THEN 1 ELSE 0 END) AS Waiting_Items,
           COUNT(DISTINCT CASE WHEN c.Is_Omitted = 0 AND c.Is_Waiting_Payment = 1 THEN c.LabOrderId END) AS Waiting_Orders,
           ISNULL(SUM(CASE WHEN c.Is_Omitted = 0 AND c.Is_Waiting_Payment = 1 THEN c.Commission_Amount END), 0) AS Waiting_Commission,
           MIN(c.Order_Date) AS First_Order_Date, MAX(c.Order_Date) AS Last_Order_Date
    FROM dbo.fn_AgentIpCommission_Candidates(@BranchId, @DoctorId, @FromDate, @ToDate, @CompanyId) c
    JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = c.Agent_ID
    GROUP BY c.Agent_ID, f.Franchise_Name
    ORDER BY f.Franchise_Name;
END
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
           x.Reason AS Omit_Reason, x.Omitted_On, u.FullName AS Omitted_By_Name
    FROM dbo.fn_AgentIpCommission_Candidates(@BranchId, @DoctorId, @FromDate, @ToDate, @CompanyId) c
    JOIN dbo.LabOrder lo ON lo.LabOrderId = c.LabOrderId
    LEFT JOIN dbo.PatientMaster p ON p.PatientId = c.PatientId
    LEFT JOIN dbo.vw_DoctorIp_Item i ON i.Item_ID = c.Test_ID AND i.IsPackage = CASE WHEN c.Item_Type = 'Package' THEN 1 ELSE 0 END
    LEFT JOIN dbo.Agent_IP_Commission_Omitted x ON x.Omitted_ID = c.Omitted_ID
    LEFT JOIN dbo.Users u ON u.Id = x.Omitted_By
    ORDER BY c.Order_Date, lo.BillNo, i.Item_Name;
END
GO

-- Omits (@OmitIds) and restores (@IncludeIds) pending items of an agent in the period; comma-separated LabOrderItemIds.
CREATE OR ALTER PROCEDURE dbo.usp_AgentIpCommission_SetOmitted
    @BranchId INT, @DoctorId INT, @FromDate DATE, @ToDate DATE, @CompanyId INT = NULL, @UserId INT = NULL,
    @OmitIds NVARCHAR(MAX) = NULL, @IncludeIds NVARCHAR(MAX) = NULL, @Reason NVARCHAR(250) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), '');
    DECLARE @Omit TABLE (Id INT PRIMARY KEY);
    DECLARE @Incl TABLE (Id INT PRIMARY KEY);
    INSERT @Omit SELECT DISTINCT TRY_CAST(value AS INT) FROM STRING_SPLIT(ISNULL(@OmitIds, ''), ',') WHERE TRY_CAST(value AS INT) IS NOT NULL;
    INSERT @Incl SELECT DISTINCT TRY_CAST(value AS INT) FROM STRING_SPLIT(ISNULL(@IncludeIds, ''), ',') WHERE TRY_CAST(value AS INT) IS NOT NULL
                  AND TRY_CAST(value AS INT) NOT IN (SELECT Id FROM @Omit);

    SELECT * INTO #C FROM dbo.fn_AgentIpCommission_Candidates(@BranchId, @DoctorId, @FromDate, @ToDate, @CompanyId);
    DECLARE @Restored INT = 0, @Omitted INT = 0;

    BEGIN TRANSACTION;
    UPDATE x SET IsActive = 0, Restored_By = @UserId, Restored_On = GETDATE()
      FROM dbo.Agent_IP_Commission_Omitted x
      JOIN #C c ON c.Omitted_ID = x.Omitted_ID
      JOIN @Incl i ON i.Id = c.LabOrderItemId
     WHERE x.IsActive = 1;
    SET @Restored = @@ROWCOUNT;

    INSERT dbo.Agent_IP_Commission_Omitted
        (CompanyId, Branch_ID, Agent_Type, Agent_ID, Agent_IP_Hdr_ID, LabOrderId, LabOrderItemId, Item_Type, Test_ID,
         Billed_Amount, Commission_Rate, Commission_Amount, Reason, Omitted_By)
    SELECT c.CompanyId, c.Branch_ID, 'F', c.Agent_ID, c.Agent_IP_Hdr_ID, c.LabOrderId, c.LabOrderItemId, c.Item_Type, c.Test_ID,
           c.Billed_Amount, c.Commission_Rate, c.Commission_Amount, @Reason, @UserId
      FROM #C c
      JOIN @Omit o ON o.Id = c.LabOrderItemId
     WHERE c.Is_Omitted = 0;
    SET @Omitted = @@ROWCOUNT;
    COMMIT TRANSACTION;

    SELECT @Omitted AS Omitted_Count, @Restored AS Restored_Count;
END
GO

-- 3. Calculation ----------------------------------------------------------------------
-- Computes commission for every eligible pending item in the period. Items already flagged is_AgentIPGenerated = 1
-- are ignored, so running it again for the same period is safe.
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
        Billed_Amount DECIMAL(18,2), Commission_Rate DECIMAL(18,2), Commission_Amount DECIMAL(18,2)
    );
    DECLARE @Hdr TABLE (Commission_Hdr_ID BIGINT, Agent_IP_Hdr_ID INT);

    BEGIN TRANSACTION;

    -- Claim the pending items first, so a manual run and the scheduled run cannot both take them.
    UPDATE loi SET is_AgentIPGenerated = 1
    OUTPUT e.Agent_IP_Hdr_ID, e.CompanyId, e.Agent_ID, e.Branch_ID, e.Frequency_Of_Disbursal, e.LabOrderId, e.Order_Date,
           e.PatientId, e.LabOrderItemId, e.Item_Type, e.Test_ID, e.Billed_Amount, e.Commission_Rate, e.Commission_Amount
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
        (Commission_Hdr_ID, LabOrderId, LabOrderItemId, Order_Date, PatientId, Item_Type, Test_ID, Billed_Amount, Commission_Rate, Commission_Amount)
    SELECT x.Commission_Hdr_ID, e.LabOrderId, e.LabOrderItemId, e.Order_Date, e.PatientId, e.Item_Type, e.Test_ID,
           e.Billed_Amount, e.Commission_Rate, e.Commission_Amount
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

-- 4. Computed runs ------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE dbo.usp_AgentIpCommission_GetList
    @BranchId INT = NULL, @DoctorId INT = NULL, @FromDate DATE = NULL, @ToDate DATE = NULL, @CompanyId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT ch.Commission_Hdr_ID, ch.Agent_ID AS Doctor_ID, f.Franchise_Name AS Doctor_Name, ch.Branch_ID, b.BranchName AS Branch_Name,
           ch.Agent_IP_Hdr_ID AS Doctor_IP_Hdr_ID, ch.Frequency_Of_Disbursal, ch.Period_From, ch.Period_To,
           ch.Total_Orders, ch.Total_Items, ch.Total_Billed_Amount, ch.Total_Commission,
           ch.Computed_Date, ch.Source, ISNULL(u.FullName, 'System') AS Computed_By_Name,
           pd.Paid_Bills, pd.Unpaid_Bills, pd.Paid_Commission, ch.Total_Commission - pd.Paid_Commission AS Unpaid_Commission
    FROM dbo.Agent_IP_Commission_Hdr ch
    JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = ch.Agent_ID
    LEFT JOIN dbo.Branchmaster b ON b.BranchID = ch.Branch_ID
    LEFT JOIN dbo.Users u ON u.Id = ch.Computed_By
    CROSS APPLY (SELECT COUNT(DISTINCT CASE WHEN d.Is_Paid = 1 THEN d.LabOrderId END) AS Paid_Bills,
                        COUNT(DISTINCT CASE WHEN d.Is_Paid = 0 THEN d.LabOrderId END) AS Unpaid_Bills,
                        ISNULL(SUM(CASE WHEN d.Is_Paid = 1 THEN d.Commission_Amount END), 0) AS Paid_Commission
                 FROM dbo.Agent_IP_Commission_Dtl d WHERE d.Commission_Hdr_ID = ch.Commission_Hdr_ID) pd
    WHERE ch.IsDeleted = 0
      AND (@BranchId IS NULL OR ch.Branch_ID = @BranchId)
      AND (@DoctorId IS NULL OR ch.Agent_ID = @DoctorId)
      AND (@CompanyId IS NULL OR ch.CompanyId = @CompanyId)
      AND (@FromDate IS NULL OR ch.Period_To >= @FromDate)
      AND (@ToDate IS NULL OR ch.Period_From <= @ToDate)
    ORDER BY ch.Computed_Date DESC, ch.Commission_Hdr_ID DESC;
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
           cd.Is_Paid, cd.Paid_Date, cd.Paid_Reference, cd.Paid_Remarks, cd.Paid_On, pu.FullName AS Paid_By_Name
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

-- Marks commission paid (or not paid) per bill. @LabOrderIdsJson: [123, 124]. All lines of each bill in the run change together.
CREATE OR ALTER PROCEDURE dbo.usp_AgentIpCommission_SetPaid
    @CommissionHdrId BIGINT, @LabOrderIdsJson NVARCHAR(MAX), @IsPaid BIT,
    @PaidDate DATE = NULL, @Reference NVARCHAR(100) = NULL, @Remarks NVARCHAR(250) = NULL, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.Agent_IP_Commission_Hdr WHERE Commission_Hdr_ID = @CommissionHdrId AND IsDeleted = 0)
    BEGIN RAISERROR('Commission record not found.', 16, 1); RETURN; END
    IF @LabOrderIdsJson IS NULL OR ISJSON(@LabOrderIdsJson) = 0
    BEGIN RAISERROR('Select at least one bill.', 16, 1); RETURN; END
    IF @IsPaid = 1 AND @PaidDate IS NULL
    BEGIN RAISERROR('Enter the date the commission was paid.', 16, 1); RETURN; END
    IF @IsPaid = 1 AND @PaidDate > CAST(GETDATE() AS DATE)
    BEGIN RAISERROR('The paid date cannot be in the future.', 16, 1); RETURN; END

    DECLARE @Bills TABLE (LabOrderId INT PRIMARY KEY);
    DECLARE @Done TABLE (LabOrderId INT, Commission_Amount DECIMAL(18,2));
    INSERT INTO @Bills SELECT DISTINCT TRY_CAST(value AS INT) FROM OPENJSON(@LabOrderIdsJson) WHERE TRY_CAST(value AS INT) IS NOT NULL;

    UPDATE d SET Is_Paid = @IsPaid,
                 Paid_Date = CASE WHEN @IsPaid = 1 THEN @PaidDate END,
                 Paid_Reference = CASE WHEN @IsPaid = 1 THEN NULLIF(LTRIM(RTRIM(@Reference)), '') END,
                 Paid_Remarks = CASE WHEN @IsPaid = 1 THEN NULLIF(LTRIM(RTRIM(@Remarks)), '') END,
                 Paid_By = CASE WHEN @IsPaid = 1 THEN @UserId END,
                 Paid_On = CASE WHEN @IsPaid = 1 THEN GETDATE() END
    OUTPUT inserted.LabOrderId, inserted.Commission_Amount INTO @Done
    FROM dbo.Agent_IP_Commission_Dtl d
    JOIN @Bills b ON b.LabOrderId = d.LabOrderId
    WHERE d.Commission_Hdr_ID = @CommissionHdrId AND d.Is_Paid <> @IsPaid;

    SELECT COUNT(DISTINCT LabOrderId) AS Updated_Bills, ISNULL(SUM(Commission_Amount), 0) AS Updated_Commission FROM @Done;
END
GO

-- 5. Scheduled run: agent IPs whose disbursal cycle has just closed (as usp_DoctorIpCommission_GetDueSchedules) ---------
CREATE OR ALTER PROCEDURE dbo.usp_AgentIpCommission_GetDueSchedules
    @Today DATE, @BranchId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @MonthStart DATE = DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1);
    DECLARE @IsMonday BIT = CASE WHEN DATEDIFF(DAY, '19000101', @Today) % 7 = 0 THEN 1 ELSE 0 END; -- 1900-01-01 was a Monday

    -- Period_From reaches back to the Agent IP start: bills of earlier cycles that were waiting for payment
    -- (or were otherwise left pending) are computed in the first run after they qualify.
    SELECT h.Agent_IP_Hdr_ID AS Doctor_IP_Hdr_ID, h.CompanyId, h.Agent_ID AS Doctor_ID, h.Branch_ID, h.Frequency_Of_Disbursal,
           h.Effective_From AS Period_From, p.Period_To, p.Period_From AS Cycle_From
    FROM dbo.Agent_IP_Hdr h
    CROSS APPLY (SELECT CASE h.Frequency_Of_Disbursal
                            WHEN 'Daily'     THEN DATEADD(DAY, -1, @Today)
                            WHEN 'Weekly'    THEN DATEADD(DAY, -7, @Today)
                            WHEN 'Monthly'   THEN DATEADD(MONTH, -1, @MonthStart)
                            WHEN 'Quarterly' THEN DATEADD(MONTH, -3, @MonthStart)
                            WHEN 'Annually'  THEN DATEADD(YEAR, -1, @MonthStart)
                        END AS Period_From,
                        DATEADD(DAY, -1, @Today) AS Period_To) p
    WHERE h.Agent_Type = 'F' AND h.IsActive = 1 AND h.IsDeleted = 0
      AND (@BranchId IS NULL OR h.Branch_ID = @BranchId)
      AND h.Effective_From <= p.Period_To AND h.Effective_To >= p.Period_From
      AND (   h.Frequency_Of_Disbursal = 'Daily'
           OR (h.Frequency_Of_Disbursal = 'Weekly'    AND @IsMonday = 1)
           OR (h.Frequency_Of_Disbursal = 'Monthly'   AND DAY(@Today) = 1)
           OR (h.Frequency_Of_Disbursal = 'Quarterly' AND DAY(@Today) = 1 AND MONTH(@Today) IN (1, 4, 7, 10))
           OR (h.Frequency_Of_Disbursal = 'Annually'  AND DAY(@Today) = 1 AND MONTH(@Today) = 1));
END
GO

-- 6. Authorization: hidden page under IPD Master (same access code as Doctor IP) ----------------------------------
DECLARE @co INT, @menu INT, @page INT, @ctl INT;
DECLARE @Controls TABLE (Code VARCHAR(30), Title NVARCHAR(150), Sort INT);
INSERT INTO @Controls VALUES ('CALCULATE', 'Calculate commission', 20), ('OMIT', 'Omit tests from commission', 25),
                             ('DETAILS', 'View details', 35), ('PAY', 'Mark commission paid', 40);
DECLARE @Map TABLE (Method VARCHAR(10), Action NVARCHAR(150), Control VARCHAR(30));
INSERT INTO @Map VALUES ('GET', 'Index', 'VIEW'), ('GET', 'PendingTests', 'VIEW'), ('POST', 'Calculate', 'CALCULATE'),
                        ('POST', 'SaveOmitted', 'OMIT'), ('GET', 'Details', 'DETAILS'), ('POST', 'MarkPaid', 'PAY');

DECLARE cc CURSOR LOCAL FAST_FORWARD FOR SELECT CompanyId FROM dbo.CompanyMaster WHERE IsActive = 1;
OPEN cc; FETCH NEXT FROM cc INTO @co;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @menu = NULL;
    SELECT @menu = Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = 'MASTER.IPD_MASTER' AND CompanyId = @co;
    IF @menu IS NOT NULL
    BEGIN
        EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = @co, @Menu_ID = @menu, @Page_Code = N'MASTER.AGENTIP_COMMISSION', @Title = N'Agent IP Commission',
             @Controller = N'AgentIpCommission', @Action = N'Index', @Show_In_Menu = 0, @Sort_Order = 915, @Icon = N'bi bi-calculator me-2', @Page_ID = @page OUTPUT;

        DECLARE @c VARCHAR(30), @t NVARCHAR(150), @s INT;
        DECLARE ctl CURSOR LOCAL FAST_FORWARD FOR SELECT Code, Title, Sort FROM @Controls;
        OPEN ctl; FETCH NEXT FROM ctl INTO @c, @t, @s;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = @c, @Title = @t, @Sort_Order = @s, @Control_ID = @ctl OUTPUT;
            FETCH NEXT FROM ctl INTO @c, @t, @s;
        END
        CLOSE ctl; DEALLOCATE ctl;

        DECLARE @m VARCHAR(10), @a NVARCHAR(150), @k VARCHAR(30);
        DECLARE mp CURSOR LOCAL FAST_FORWARD FOR SELECT Method, Action, Control FROM @Map;
        OPEN mp; FETCH NEXT FROM mp INTO @m, @a, @k;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @ctl = NULL;
            SELECT @ctl = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = @k;
            EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = @m,
                 @Controller = N'AgentIpCommission', @Action = @a, @Source = 'SEED';
            FETCH NEXT FROM mp INTO @m, @a, @k;
        END
        CLOSE mp; DEALLOCATE mp;
    END
    FETCH NEXT FROM cc INTO @co;
END
CLOSE cc; DEALLOCATE cc;
GO

PRINT 'Script 2689 applied: Agent IP commission.';
GO
