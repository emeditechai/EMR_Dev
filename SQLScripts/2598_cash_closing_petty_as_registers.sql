-- ============================================================================================================
-- Migration: 2598_cash_closing_petty_as_registers.sql
-- LAB / OPD / Pharmacy / IPD Day Closing: the expected cash in the till follows the Daily Collection Registers (2596 / 2597):
-- the petty cash counter's cash is in the same hands as the collection, so
--     Expected cash = opening float + cash receipts - cash refunds paid
--                     + float issued / replenished by the user - approved petty expenses entered by the user
--                     - float returned by the user
--   (was: - float issued / replenished + float returned, expenses not counted).
--   * fn_CashClosing_Txns: new kind PETTYEXP (approved Acc_PettyExpense of the user, Module PETTY), taken by one closing
--     like the floats (new table CashClosingPettyExpense).
--   * CashClosing: new PettyExpense, and PettyRule (1 = the old rule of the closings before this script, 2 = this rule)
--     so a closing submitted earlier still shows its own figures and signs (Index / Verify / Slip).
--   * CashClosingRule: the day the rule starts (the day this script runs); expenses dated earlier are not claimed.
--   * usp_CashClosing_Summary / _Submit: the new expected cash; _Pending / _Board: the open cash with the new signs;
--     _Get / _Board: the new columns.
-- Run after 2596. Idempotent (CREATE OR ALTER; columns / table only when missing).
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.CashClosing', 'PettyExpense') IS NULL
    ALTER TABLE dbo.CashClosing ADD PettyExpense DECIMAL(18, 2) NOT NULL CONSTRAINT DF_CashClosing_PettyExpense DEFAULT 0;
IF COL_LENGTH('dbo.CashClosing', 'PettyRule') IS NULL
    ALTER TABLE dbo.CashClosing ADD PettyRule TINYINT NOT NULL CONSTRAINT DF_CashClosing_PettyRule DEFAULT 1;
GO
IF OBJECT_ID('dbo.CashClosingPettyExpense', 'U') IS NULL
    CREATE TABLE dbo.CashClosingPettyExpense (
        ExpenseId     INT NOT NULL CONSTRAINT PK_CashClosingPettyExpense PRIMARY KEY,   -- an expense goes into one closing
        CashClosingId INT NOT NULL CONSTRAINT FK_CashClosingPettyExpense_Closing REFERENCES dbo.CashClosing (CashClosingId) ON DELETE CASCADE
    );
GO
-- the day this rule starts: petty expenses dated earlier were never part of a closing (the old rule left them out), so
-- they are not claimed now - else every earlier day would show "petty cash not closed"
IF OBJECT_ID('dbo.CashClosingRule', 'U') IS NULL
    CREATE TABLE dbo.CashClosingRule (RuleNo TINYINT NOT NULL CONSTRAINT PK_CashClosingRule PRIMARY KEY, StartsOn DATE NOT NULL, Note NVARCHAR(200) NULL);
GO
IF NOT EXISTS (SELECT 1 FROM dbo.CashClosingRule WHERE RuleNo = 2)
    INSERT INTO dbo.CashClosingRule (RuleNo, StartsOn, Note) VALUES (2, CAST(GETDATE() AS DATE), N'2598: petty expenses count in the day closing from this date');
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_CashClosingPettyExpense_Closing')
    CREATE INDEX IX_CashClosingPettyExpense_Closing ON dbo.CashClosingPettyExpense (CashClosingId);
GO
-- ── 4. A user's cash-desk transactions at a branch, by business date ──────────────────────────────────────────
-- @Module OPD / LAB / PHR / IPD (NULL = all): the module's money receipts (not a franchise wallet deduction: no money at the
-- counter) and refunds paid; and always the petty cash floats against a CASH ledger (common to both modules) with the
-- closing that took each one (PettyClosingId, NULL = not closed yet). 2598: and the approved petty expenses entered by
-- the user (Kind PETTYEXP, paid from the cash in the same hands - as the Daily Collection Registers, 2596). CreatedAt (when it was entered) decides which
-- closing of the day covers a receipt or a refund.
CREATE OR ALTER FUNCTION dbo.fn_CashClosing_Txns (@UserId INT, @BranchId INT, @Module VARCHAR(10), @FromDate DATE, @ToDate DATE)
RETURNS TABLE
AS RETURN
(
    SELECT ph.BranchId, CAST(COALESCE(pd.PaymentDate, pd.CreatedDate) AS DATE) AS BusinessDate,
           'RECEIPT' AS Kind, CAST(ph.ModuleCode AS VARCHAR(10)) AS Module, pd.PaymentDetailId AS RefId, CAST(pd.ReceiptNo AS NVARCHAR(60)) AS RefNo,
           CAST(COALESCE(pos.OPDBillNo, lo.BillNo, phs.SaleNo, ia.IpNo) AS NVARCHAR(60)) AS BillNo,
           CAST(COALESCE(NULLIF(phs.CustomerName, ''), NULLIF(LTRIM(RTRIM(ISNULL(p.FirstName + ' ', '') + ISNULL(p.LastName, ''))), ''), N'Walk-in') AS NVARCHAR(250)) AS PartyName,
           CAST(ISNULL(pm.MethodName, 'Unknown') AS NVARCHAR(100)) AS ModeName,
           CAST(CASE WHEN pm.MethodCode = 'CASH' THEN 1 ELSE 0 END AS BIT) AS IsCash,
           CAST(pd.PaidAmount AS DECIMAL(18, 2)) AS Amount,
           COALESCE(pd.PaymentDate, pd.CreatedDate) AS TxnAt, pd.CreatedDate AS CreatedAt, CAST(NULL AS INT) AS PettyClosingId
    FROM dbo.PaymentDetail pd
    INNER JOIN dbo.PaymentHeader ph ON ph.PaymentHeaderId = pd.PaymentHeaderId AND ph.IsActive = 1
    LEFT  JOIN dbo.PaymentMethodMaster pm ON pm.PaymentMethodId = pd.PaymentMethodId
    LEFT  JOIN dbo.PatientMaster p ON p.PatientId = ph.PatientId
    LEFT  JOIN dbo.PatientOPDService pos ON ph.ModuleCode = 'OPD' AND pos.OPDServiceId = COALESCE(ph.OPDServiceId, ph.ModuleRefId)
    LEFT  JOIN dbo.LabOrder lo ON ph.ModuleCode = 'LAB' AND lo.LabOrderId = ph.ModuleRefId
    LEFT  JOIN dbo.PhSale phs ON ph.ModuleCode = 'PHR' AND phs.SaleId = ph.ModuleRefId
    LEFT  JOIN dbo.IpdAdmission ia ON ph.ModuleCode = 'IPD' AND ia.AdmissionId = ph.ModuleRefId
    WHERE pd.IsActive = 1 AND pd.CreatedBy = @UserId AND pd.PaidAmount > 0
      AND ph.ModuleCode IN ('OPD', 'LAB', 'PHR', 'IPD') AND (@Module IS NULL OR ph.ModuleCode = @Module)
      AND (@BranchId IS NULL OR ph.BranchId = @BranchId)
      AND ISNULL(pd.TransactionRef, '') NOT LIKE 'WALLET-DEBIT-%'
      AND COALESCE(pd.PaymentDate, pd.CreatedDate) >= @FromDate
      AND COALESCE(pd.PaymentDate, pd.CreatedDate) < DATEADD(DAY, 1, CAST(@ToDate AS DATETIME))

    UNION ALL

    SELECT COALESCE(ph.BranchId, pos.BranchId, lo.BranchId, phs.BranchId), CAST(r.RefundDate AS DATE),
           'REFUND', CAST(r.ModuleCode AS VARCHAR(10)), r.RefundId, CAST(bc.CancellationNo AS NVARCHAR(60)),
           CAST(COALESCE(pos.OPDBillNo, lo.BillNo, phs.SaleNo) AS NVARCHAR(60)),
           CAST(COALESCE(NULLIF(phs.CustomerName, ''), NULLIF(LTRIM(RTRIM(ISNULL(p.FirstName + ' ', '') + ISNULL(p.LastName, ''))), ''), N'Walk-in') AS NVARCHAR(250)),
           CAST(ISNULL(NULLIF(LTRIM(RTRIM(r.RefundMode)), ''), 'Not recorded') AS NVARCHAR(100)),
           CAST(CASE WHEN r.RefundMode LIKE '%cash%' THEN 1 ELSE 0 END AS BIT),
           CAST(r.RefundAmount AS DECIMAL(18, 2)), r.RefundDate, r.CreatedDate, NULL
    FROM dbo.BillRefund r
    LEFT  JOIN dbo.PaymentHeader ph ON ph.ModuleCode = r.ModuleCode AND ph.ModuleRefId = r.ModuleRefId AND ph.IsActive = 1
    LEFT  JOIN dbo.PatientOPDService pos ON r.ModuleCode = 'OPD' AND pos.OPDServiceId = r.ModuleRefId
    LEFT  JOIN dbo.LabOrder lo ON r.ModuleCode = 'LAB' AND lo.LabOrderId = r.ModuleRefId
    LEFT  JOIN dbo.PhSale phs ON r.ModuleCode = 'PHR' AND phs.SaleId = r.ModuleRefId
    LEFT  JOIN dbo.PatientMaster p ON p.PatientId = COALESCE(ph.PatientId, pos.PatientId, lo.PatientId)
    LEFT  JOIN dbo.BillCancellation bc ON bc.CancellationId = r.CancellationId
    WHERE r.IsActive = 1 AND ISNULL(r.Status, 'P') = 'P' AND r.CreatedBy = @UserId AND ISNULL(r.RefundAmount, 0) > 0
      AND r.ModuleCode IN ('OPD', 'LAB', 'PHR') AND (@Module IS NULL OR r.ModuleCode = @Module)
      AND (@BranchId IS NULL OR COALESCE(ph.BranchId, pos.BranchId, lo.BranchId, phs.BranchId) = @BranchId)
      AND r.RefundDate >= @FromDate AND r.RefundDate < DATEADD(DAY, 1, CAST(@ToDate AS DATETIME))

    UNION ALL

    -- IPD advance refunds (SQLScripts/2434): IpdAdvance REFUND rows (IPD does not use BillRefund)
    SELECT a.BranchId, CAST(v.CreatedDate AS DATE), 'REFUND', CAST('IPD' AS VARCHAR(10)), v.AdvanceId, CAST(v.DocNo AS NVARCHAR(60)),
           CAST(a.IpNo AS NVARCHAR(60)),
           CAST(NULLIF(LTRIM(RTRIM(ISNULL(p.FirstName + ' ', '') + ISNULL(p.LastName, ''))), '') AS NVARCHAR(250)),
           CAST(ISNULL(NULLIF(LTRIM(RTRIM(v.Mode)), ''), 'Not recorded') AS NVARCHAR(100)),
           CAST(CASE WHEN v.Mode LIKE '%cash%' THEN 1 ELSE 0 END AS BIT),
           CAST(v.Amount AS DECIMAL(18, 2)), v.CreatedDate, v.CreatedDate, NULL
    FROM dbo.IpdAdvance v
    JOIN dbo.IpdAdmission a ON a.AdmissionId = v.AdmissionId
    LEFT JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    WHERE v.Kind = 'REFUND' AND v.IsActive = 1 AND v.CreatedBy = @UserId AND (@Module IS NULL OR @Module = 'IPD')
      AND (@BranchId IS NULL OR a.BranchId = @BranchId)
      AND v.CreatedDate >= @FromDate AND v.CreatedDate < DATEADD(DAY, 1, CAST(@ToDate AS DATETIME))

    UNION ALL

    SELECT c.BranchId, f.TxnDate,
           CASE WHEN f.Kind = 'RETURN' THEN 'PETTYIN' ELSE 'PETTYOUT' END, 'PETTY', f.FloatId, CAST(f.VoucherNo AS NVARCHAR(60)), NULL,
           CAST(c.CounterName AS NVARCHAR(250)),
           CAST(CASE f.Kind WHEN 'ISSUE' THEN N'Float issued' WHEN 'REPLENISH' THEN N'Float replenished' ELSE N'Float returned' END AS NVARCHAR(100)),
           CAST(1 AS BIT), CAST(f.Amount AS DECIMAL(18, 2)),
           CASE WHEN CAST(f.CreatedDate AS DATE) = f.TxnDate THEN f.CreatedDate ELSE CAST(f.TxnDate AS DATETIME) END, f.CreatedDate,
           cp.CashClosingId
    FROM dbo.Acc_PettyCashFloat f
    INNER JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = f.CounterId
    INNER JOIN dbo.Acc_LedgerMaster src ON src.LedgerId = f.SourceLedgerId AND src.LedgerType = 'CASH'
    LEFT  JOIN dbo.CashClosingPetty cp ON cp.FloatId = f.FloatId
    WHERE f.CreatedBy = @UserId AND (@BranchId IS NULL OR c.BranchId = @BranchId)
      AND f.TxnDate >= @FromDate AND f.TxnDate <= @ToDate

    UNION ALL

    -- 2598: approved petty expenses entered by the user (CashClosingPettyExpense: the closing that took each one)
    SELECT c.BranchId, e.ExpenseDate, 'PETTYEXP', 'PETTY', e.ExpenseId, CAST(e.VoucherNo AS NVARCHAR(60)), NULL,
           CAST(c.CounterName AS NVARCHAR(250)), CAST(N'Petty expense' AS NVARCHAR(100)),
           CAST(1 AS BIT), CAST(e.TotalAmount AS DECIMAL(18, 2)),
           CASE WHEN CAST(e.CreatedDate AS DATE) = e.ExpenseDate THEN e.CreatedDate ELSE CAST(e.ExpenseDate AS DATETIME) END, e.CreatedDate,
           ce.CashClosingId
    FROM dbo.Acc_PettyExpense e
    INNER JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = e.CounterId
    LEFT  JOIN dbo.CashClosingPettyExpense ce ON ce.ExpenseId = e.ExpenseId
    WHERE e.CreatedBy = @UserId AND e.Status = 'A' AND (@BranchId IS NULL OR c.BranchId = @BranchId)
      AND e.ExpenseDate >= @FromDate AND e.ExpenseDate <= @ToDate
      AND e.ExpenseDate >= ISNULL((SELECT r.StartsOn FROM dbo.CashClosingRule r WHERE r.RuleNo = 2), '99991231')
);
GO

-- ── 5. Days a user still has to close (earlier than today) ────────────────────────────────────────────────────
-- Per module: cash receipts / refunds entered after the last closing of that module and day (or no closing at all),
-- or a closing sent back. Module PETTY: petty cash floats no closing has taken yet (close them in OPD or LAB).
-- Days before the branch's DayClosingStartDate never count; 45 days back at most.
CREATE OR ALTER PROCEDURE dbo.usp_CashClosing_Pending
    @UserId   INT,
    @BranchId INT = NULL,          -- NULL = every branch of the user
    @Module   VARCHAR(10) = NULL   -- OPD / LAB: that module and petty cash; NULL = everything
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @today DATE = CAST(GETDATE() AS DATE);
    DECLARE @from DATE = DATEADD(DAY, -45, @today), @to DATE = DATEADD(DAY, -1, @today);

    SELECT t.BranchId, t.BusinessDate, t.Module, t.Kind, t.IsCash, t.Amount, t.CreatedAt, t.PettyClosingId
    INTO #T
    FROM dbo.fn_CashClosing_Txns(@UserId, @BranchId, @Module, @from, @to) t
    WHERE t.IsCash = 1;

    SELECT t.BranchId, t.BusinessDate, t.Module, COUNT(1) AS OpenTxns,
           SUM(CASE WHEN t.Kind IN ('RECEIPT', 'PETTYOUT') THEN t.Amount ELSE -t.Amount END) AS OpenCash,
           CAST(MAX(CASE WHEN cut.LastCutoff IS NULL THEN 0 ELSE 1 END) AS BIT) AS HasClosing
    INTO #D
    FROM #T t
    OUTER APPLY (SELECT MAX(cc.CutoffAt) AS LastCutoff FROM dbo.CashClosing cc
                 WHERE t.Module <> 'PETTY' AND cc.UserId = @UserId AND cc.BranchId = t.BranchId AND cc.Module = t.Module AND cc.BusinessDate = t.BusinessDate) cut
    WHERE (t.Module = 'PETTY' AND t.PettyClosingId IS NULL)
       OR (t.Module <> 'PETTY' AND t.CreatedAt > ISNULL(cut.LastCutoff, '19000101'))
    GROUP BY t.BranchId, t.BusinessDate, t.Module;

    INSERT INTO #D (BranchId, BusinessDate, Module, OpenTxns, OpenCash, HasClosing)
    SELECT cc.BranchId, cc.BusinessDate, cc.Module, 0, 0, 1 FROM dbo.CashClosing cc
    WHERE cc.UserId = @UserId AND cc.Status = 'B' AND cc.BusinessDate < @today
      AND (@BranchId IS NULL OR cc.BranchId = @BranchId) AND (@Module IS NULL OR cc.Module = @Module)
      AND NOT EXISTS (SELECT 1 FROM #D d WHERE d.BranchId = cc.BranchId AND d.BusinessDate = cc.BusinessDate AND d.Module = cc.Module);

    SELECT d.BranchId, b.BranchName, d.Module, d.BusinessDate,
           CASE WHEN EXISTS (SELECT 1 FROM dbo.CashClosing x WHERE x.UserId = @UserId AND x.BranchId = d.BranchId AND x.Module = d.Module
                                                              AND x.BusinessDate = d.BusinessDate AND x.Status = 'B') THEN 'SENT_BACK'
                WHEN d.Module = 'PETTY' THEN 'PETTY_OPEN'
                WHEN d.HasClosing = 0 THEN 'NOT_CLOSED' ELSE 'LATE_CASH' END AS Reason,
           d.OpenTxns, d.OpenCash
    FROM #D d
    INNER JOIN dbo.Branchmaster b ON b.BranchID = d.BranchId
    OUTER APPLY (SELECT TOP 1 COALESCE(hs.DayClosingStartDate, CAST(hs.CreatedDate AS DATE)) AS StartDate
                 FROM dbo.HospitalSettings hs WHERE hs.BranchId = d.BranchId ORDER BY hs.IsActive DESC, hs.Id DESC) st
    WHERE d.BusinessDate >= ISNULL(st.StartDate, @today)
    ORDER BY d.BusinessDate, b.BranchName, d.Module;

    DROP TABLE #T; DROP TABLE #D;
END;
GO

-- ── 11. Lists ─────────────────────────────────────────────────────────────────────────────────────────────────
-- The verification board of a branch, module and date: every closing, and the users with cash not closed yet.
CREATE OR ALTER PROCEDURE dbo.usp_CashClosing_Board
    @BranchId     INT,
    @Module       VARCHAR(10),
    @BusinessDate DATE
AS
BEGIN
    SET NOCOUNT ON;
    -- RS1 closings
    SELECT cc.CashClosingId, cc.ClosingNo, cc.Module, cc.UserId, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username) AS UserName, cc.SeqNo, cc.CutoffAt,
           cc.OpeningFloat, cc.CashReceipts, cc.CashRefunds, cc.PettyOut, cc.PettyIn, cc.PettyExpense, cc.PettyRule, cc.ExpectedCash, cc.NonCashTotal, cc.CountedCash, cc.Difference,
           cc.HandoverMode, ISNULL(NULLIF(LTRIM(RTRIM(h.FullName)), ''), h.Username) AS HandedToName, cc.HandedAmount, cc.RetainedFloat, cc.BankReference,
           cc.Remarks, cc.Status, cc.SubmittedOn, ISNULL(NULLIF(LTRIM(RTRIM(v.FullName)), ''), v.Username) AS VerifiedByName, cc.VerifiedOn, cc.VerifyRemarks,
           lt.VoucherNo
    FROM dbo.CashClosing cc
    LEFT JOIN dbo.Users u ON u.Id = cc.UserId
    LEFT JOIN dbo.Users h ON h.Id = cc.HandedToUserId
    LEFT JOIN dbo.Users v ON v.Id = cc.VerifiedBy
    LEFT JOIN dbo.Acc_LedgerTransaction lt ON lt.TransactionId = cc.TransactionId
    WHERE cc.BranchId = @BranchId AND cc.Module = @Module AND cc.BusinessDate = @BusinessDate
    ORDER BY UserName, cc.SeqNo;

    -- RS2 cash not closed yet: per user who handled the module's cash at the branch that day (petty floats not taken
    -- by any closing count too)
    SELECT x.UserId INTO #U FROM (
        SELECT pd.CreatedBy AS UserId FROM dbo.PaymentDetail pd INNER JOIN dbo.PaymentHeader ph ON ph.PaymentHeaderId = pd.PaymentHeaderId AND ph.IsActive = 1
        WHERE pd.IsActive = 1 AND ph.BranchId = @BranchId AND ph.ModuleCode = @Module AND COALESCE(pd.PaymentDate, pd.CreatedDate) >= @BusinessDate
          AND COALESCE(pd.PaymentDate, pd.CreatedDate) < DATEADD(DAY, 1, CAST(@BusinessDate AS DATETIME))
        UNION SELECT r.CreatedBy FROM dbo.BillRefund r WHERE r.IsActive = 1 AND r.ModuleCode = @Module
              AND r.RefundDate >= @BusinessDate AND r.RefundDate < DATEADD(DAY, 1, CAST(@BusinessDate AS DATETIME))
        UNION SELECT f.CreatedBy FROM dbo.Acc_PettyCashFloat f INNER JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = f.CounterId
              WHERE c.BranchId = @BranchId AND f.TxnDate = @BusinessDate) x
    WHERE x.UserId IS NOT NULL;

    SELECT u.Id AS UserId, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username) AS UserName,
           COUNT(1) AS OpenTxns,
           SUM(CASE WHEN t.Kind IN ('RECEIPT', 'PETTYOUT') THEN t.Amount ELSE -t.Amount END) AS OpenCash,
           MAX(cut.LastCutoff) AS LastCutoff
    FROM #U x
    INNER JOIN dbo.Users u ON u.Id = x.UserId
    OUTER APPLY (SELECT MAX(cc.CutoffAt) AS LastCutoff FROM dbo.CashClosing cc
                 WHERE cc.UserId = x.UserId AND cc.BranchId = @BranchId AND cc.Module = @Module AND cc.BusinessDate = @BusinessDate) cut
    CROSS APPLY dbo.fn_CashClosing_Txns(x.UserId, @BranchId, @Module, @BusinessDate, @BusinessDate) t
    WHERE t.IsCash = 1
      AND ((t.Module = 'PETTY' AND t.PettyClosingId IS NULL) OR (t.Module <> 'PETTY' AND t.CreatedAt > ISNULL(cut.LastCutoff, '19000101')))
    GROUP BY u.Id, u.FullName, u.Username
    ORDER BY UserName;

    DROP TABLE #U;
END;
GO

-- One closing with its lines (detail, print).
CREATE OR ALTER PROCEDURE dbo.usp_CashClosing_Get
    @CashClosingId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT cc.*, b.BranchName, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username) AS UserName,
           ISNULL(NULLIF(LTRIM(RTRIM(h.FullName)), ''), h.Username) AS HandedToName,
           ISNULL(NULLIF(LTRIM(RTRIM(v.FullName)), ''), v.Username) AS VerifiedByName, lt.VoucherNo
    FROM dbo.CashClosing cc
    LEFT JOIN dbo.Branchmaster b ON b.BranchID = cc.BranchId
    LEFT JOIN dbo.Users u ON u.Id = cc.UserId
    LEFT JOIN dbo.Users h ON h.Id = cc.HandedToUserId
    LEFT JOIN dbo.Users v ON v.Id = cc.VerifiedBy
    LEFT JOIN dbo.Acc_LedgerTransaction lt ON lt.TransactionId = cc.TransactionId
    WHERE cc.CashClosingId = @CashClosingId;

    SELECT Kind, Module, ModeName, IsCash, Cnt, Amount FROM dbo.CashClosingLine WHERE CashClosingId = @CashClosingId
    ORDER BY CASE Kind WHEN 'RECEIPT' THEN 1 WHEN 'REFUND' THEN 2 WHEN 'PETTYOUT' THEN 3 WHEN 'PETTYEXP' THEN 4 ELSE 5 END, IsCash DESC, Module, ModeName;
END;
GO

-- ── 7. What a closing would cover: the figures, the lines, the transactions ─────────────────────────────────
-- @CashClosingId given (or a closing of the day sent back): that closing. Otherwise the next closing of the day.
CREATE OR ALTER PROCEDURE dbo.usp_CashClosing_Summary
    @BranchId      INT,
    @UserId        INT,
    @Module        VARCHAR(10),
    @BusinessDate  DATE,
    @CashClosingId INT = NULL,
    @IncludePetty  BIT = 1
AS
BEGIN
    SET NOCOUNT ON;
    IF @Module NOT IN ('OPD', 'LAB', 'PHR', 'IPD') THROW 54030, 'Unknown module.', 1;
    DECLARE @seq TINYINT, @after DATETIME, @upto DATETIME = GETDATE(), @opening DECIMAL(18, 2), @sentBack INT, @status CHAR(1);

    IF @CashClosingId IS NULL
        SELECT TOP 1 @sentBack = CashClosingId FROM dbo.CashClosing
        WHERE BranchId = @BranchId AND UserId = @UserId AND Module = @Module AND BusinessDate = @BusinessDate AND Status = 'B' ORDER BY SeqNo;
    SET @CashClosingId = COALESCE(@CashClosingId, @sentBack);

    IF @CashClosingId IS NOT NULL
        SELECT @seq = SeqNo, @after = WindowFrom, @upto = CutoffAt, @status = Status, @BusinessDate = BusinessDate
        FROM dbo.CashClosing WHERE CashClosingId = @CashClosingId AND BranchId = @BranchId AND UserId = @UserId AND Module = @Module;
    IF @CashClosingId IS NOT NULL AND @seq IS NULL SET @CashClosingId = NULL;
    IF @CashClosingId IS NULL
        SELECT @seq = ISNULL(MAX(SeqNo), 0) + 1, @after = MAX(CutoffAt)
        FROM dbo.CashClosing WHERE BranchId = @BranchId AND UserId = @UserId AND Module = @Module AND BusinessDate = @BusinessDate;

    -- opening float: kept back at the user's previous closing of the module at this branch
    SELECT TOP 1 @opening = RetainedFloat FROM dbo.CashClosing
    WHERE BranchId = @BranchId AND UserId = @UserId AND Module = @Module
      AND (BusinessDate < @BusinessDate OR (BusinessDate = @BusinessDate AND SeqNo < @seq))
    ORDER BY BusinessDate DESC, SeqNo DESC;
    SET @opening = ISNULL(@opening, 0);

    CREATE TABLE #W (Kind VARCHAR(10), Module VARCHAR(10), RefId INT, RefNo NVARCHAR(60), BillNo NVARCHAR(60), PartyName NVARCHAR(250),
                     ModeName NVARCHAR(100), IsCash BIT, Amount DECIMAL(18, 2), TxnAt DATETIME, CreatedAt DATETIME);
    EXEC dbo.usp_CashClosing_Window @BranchId, @UserId, @Module, @BusinessDate, @CashClosingId, @after, @upto, @IncludePetty;

    -- petty floats of the day no closing has taken yet (shown so the cashier can include them or leave them)
    DECLARE @pettyOpen INT = (SELECT COUNT(1) FROM dbo.fn_CashClosing_Txns(@UserId, @BranchId, @Module, @BusinessDate, @BusinessDate) t
                              WHERE t.Module = 'PETTY' AND t.PettyClosingId IS NULL AND t.CreatedAt <= @upto);

    DECLARE @rc DECIMAL(18, 2), @rf DECIMAL(18, 2), @po DECIMAL(18, 2), @pi DECIMAL(18, 2), @pe DECIMAL(18, 2), @nc DECIMAL(18, 2);
    SELECT @rc = ISNULL(SUM(CASE WHEN Kind = 'RECEIPT' AND IsCash = 1 THEN Amount END), 0),
           @rf = ISNULL(SUM(CASE WHEN Kind = 'REFUND' AND IsCash = 1 THEN Amount END), 0),
           @po = ISNULL(SUM(CASE WHEN Kind = 'PETTYOUT' THEN Amount END), 0),
           @pi = ISNULL(SUM(CASE WHEN Kind = 'PETTYIN' THEN Amount END), 0),
           @pe = ISNULL(SUM(CASE WHEN Kind = 'PETTYEXP' THEN Amount END), 0),
           @nc = ISNULL(SUM(CASE WHEN Kind = 'RECEIPT' AND IsCash = 0 THEN Amount END), 0)
    FROM #W;

    -- RS1 header
    SELECT @BranchId AS BranchId, b.BranchName, @UserId AS UserId, @Module AS Module,
           ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username) AS UserName,
           @BusinessDate AS BusinessDate, @seq AS SeqNo, @CashClosingId AS CashClosingId, @status AS Status,
           @after AS WindowFrom, @upto AS WindowTo,
           @opening AS OpeningFloat, @rc AS CashReceipts, @rf AS CashRefunds, @po AS PettyOut, @pi AS PettyIn, @pe AS PettyExpense,
           -- 2598: as the Daily Collection Registers - the petty cash is in the same hands as the collection
           @opening + @rc - @rf + @po - @pe - @pi AS ExpectedCash, @nc AS NonCashTotal,
           (SELECT COUNT(1) FROM #W) AS TxnCount, (SELECT COUNT(1) FROM #W WHERE IsCash = 1) AS CashTxnCount,
           @pettyOpen AS PettyOpenCount, CAST(ISNULL(@IncludePetty, 1) AS BIT) AS IncludePetty,
           CAST(ISNULL((SELECT TOP 1 hs.DayClosingBlockBilling FROM dbo.HospitalSettings hs WHERE hs.BranchId = @BranchId ORDER BY hs.IsActive DESC, hs.Id DESC), 0) AS BIT) AS BlockBilling
    FROM dbo.Branchmaster b CROSS JOIN dbo.Users u
    WHERE b.BranchID = @BranchId AND u.Id = @UserId;

    -- RS2 lines: kind x module x mode
    SELECT Kind, Module, ModeName, IsCash, COUNT(1) AS Cnt, SUM(Amount) AS Amount
    FROM #W GROUP BY Kind, Module, ModeName, IsCash
    ORDER BY CASE Kind WHEN 'RECEIPT' THEN 1 WHEN 'REFUND' THEN 2 WHEN 'PETTYOUT' THEN 3 WHEN 'PETTYEXP' THEN 4 ELSE 5 END, IsCash DESC, Module, ModeName;

    -- RS3 the transactions
    SELECT Kind, Module, RefNo, BillNo, PartyName, ModeName, IsCash, Amount, TxnAt, CreatedAt FROM #W ORDER BY TxnAt, CreatedAt;

    -- RS4 the user's closings of the module and day
    SELECT cc.CashClosingId, cc.ClosingNo, cc.SeqNo, cc.CutoffAt, cc.ExpectedCash, cc.CountedCash, cc.Difference, cc.HandedAmount,
           cc.RetainedFloat, cc.Status, cc.VerifyRemarks, ISNULL(NULLIF(LTRIM(RTRIM(v.FullName)), ''), v.Username) AS VerifiedByName, cc.VerifiedOn
    FROM dbo.CashClosing cc LEFT JOIN dbo.Users v ON v.Id = cc.VerifiedBy
    WHERE cc.BranchId = @BranchId AND cc.UserId = @UserId AND cc.Module = @Module AND cc.BusinessDate = @BusinessDate
    ORDER BY cc.SeqNo;

    DROP TABLE #W;
END;
GO

-- ── 8. Submit (new, or a closing sent back) ───────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_CashClosing_Submit
    @BranchId         INT,
    @UserId           INT,
    @Module           VARCHAR(10),
    @BusinessDate     DATE,
    @CashClosingId    INT = NULL,          -- resubmit a closing sent back
    @CountedCash      DECIMAL(18, 2),
    @DenominationJson NVARCHAR(1000) = NULL,
    @HandoverMode     VARCHAR(10) = 'PERSON',
    @HandedToUserId   INT = NULL,
    @HandedAmount     DECIMAL(18, 2) = 0,
    @RetainedFloat    DECIMAL(18, 2) = 0,
    @BankReference    NVARCHAR(100) = NULL,
    @Remarks          NVARCHAR(500) = NULL,
    @IncludePetty     BIT = 1
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @today DATE = CAST(GETDATE() AS DATE), @msg NVARCHAR(400);

    IF @Module NOT IN ('OPD', 'LAB', 'PHR', 'IPD') THROW 54030, 'Unknown module.', 1;
    IF @BusinessDate IS NULL OR @BusinessDate > @today THROW 54001, 'The closing date cannot be in the future.', 1;
    IF ISNULL(@CountedCash, -1) < 0 THROW 54002, 'Enter the cash counted.', 1;
    IF ISNULL(@HandedAmount, -1) < 0 OR ISNULL(@RetainedFloat, -1) < 0 THROW 54003, 'The amounts cannot be negative.', 1;
    IF @HandedAmount + @RetainedFloat <> @CountedCash
    BEGIN
        SET @msg = CONCAT('Handed over (', FORMAT(@HandedAmount, 'N2'), ') + float kept (', FORMAT(@RetainedFloat, 'N2'),
                          ') must equal the cash counted (', FORMAT(@CountedCash, 'N2'), ').');
        THROW 54004, @msg, 1;
    END
    SET @HandoverMode = UPPER(ISNULL(NULLIF(LTRIM(RTRIM(@HandoverMode)), ''), 'PERSON'));
    IF @HandoverMode NOT IN ('PERSON', 'BANK') THROW 54005, 'Choose how the cash is handed over.', 1;
    IF @HandedAmount > 0 AND @HandoverMode = 'PERSON'
    BEGIN
        IF @HandedToUserId IS NULL THROW 54006, 'Select the person receiving the cash.', 1;
        IF @HandedToUserId = @UserId THROW 54007, 'The cash cannot be handed over to yourself.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE Id = @HandedToUserId AND IsActive = 1) THROW 54008, 'The person receiving the cash is not an active user.', 1;
    END
    IF @HandoverMode = 'BANK' SET @HandedToUserId = NULL;
    IF @HandedAmount > 0 AND @HandoverMode = 'BANK' AND NULLIF(LTRIM(RTRIM(@BankReference)), '') IS NULL
        THROW 54009, 'Enter the bank deposit reference (slip number).', 1;

    -- earlier days of the module first: the opening float of a day is what was kept back the day before
    IF @CashClosingId IS NULL
    BEGIN
        CREATE TABLE #P (BranchId INT, BranchName NVARCHAR(200), Module VARCHAR(10), BusinessDate DATE, Reason VARCHAR(20), OpenTxns INT, OpenCash DECIMAL(18, 2));
        INSERT INTO #P EXEC dbo.usp_CashClosing_Pending @UserId = @UserId, @BranchId = @BranchId, @Module = @Module;
        DECLARE @first DATE = (SELECT MIN(BusinessDate) FROM #P WHERE BusinessDate < @BusinessDate AND Module = @Module);
        IF @first IS NOT NULL
        BEGIN
            SET @msg = CONCAT('Close ', @Module, ' cash of ', FORMAT(@first, 'dd-MMM-yyyy'), ' first: earlier days are closed in order.');
            THROW 54010, @msg, 1;
        END
    END

    DECLARE @co INT = (SELECT CompanyId FROM dbo.Branchmaster WHERE BranchID = @BranchId);
    DECLARE @seq TINYINT, @after DATETIME, @upto DATETIME = GETDATE(), @opening DECIMAL(18, 2), @id INT = @CashClosingId, @no NVARCHAR(40);
    CREATE TABLE #W (Kind VARCHAR(10), Module VARCHAR(10), RefId INT, RefNo NVARCHAR(60), BillNo NVARCHAR(60), PartyName NVARCHAR(250),
                     ModeName NVARCHAR(100), IsCash BIT, Amount DECIMAL(18, 2), TxnAt DATETIME, CreatedAt DATETIME);

    BEGIN TRY
        BEGIN TRANSACTION;

        IF @id IS NOT NULL
        BEGIN
            SELECT @seq = SeqNo, @after = WindowFrom, @upto = CutoffAt, @BusinessDate = BusinessDate
            FROM dbo.CashClosing WITH (UPDLOCK, HOLDLOCK)
            WHERE CashClosingId = @id AND BranchId = @BranchId AND UserId = @UserId AND Module = @Module AND Status = 'B';
            IF @seq IS NULL THROW 54011, 'This closing cannot be changed: only a closing sent back can be submitted again.', 1;
        END
        ELSE
        BEGIN
            IF EXISTS (SELECT 1 FROM dbo.CashClosing WITH (UPDLOCK, HOLDLOCK)
                       WHERE BranchId = @BranchId AND UserId = @UserId AND Module = @Module AND BusinessDate = @BusinessDate AND Status = 'B')
                THROW 54012, 'A closing of this day was sent back: correct and submit that one first.', 1;
            SELECT @seq = ISNULL(MAX(SeqNo), 0) + 1, @after = MAX(CutoffAt)
            FROM dbo.CashClosing WITH (UPDLOCK, HOLDLOCK)
            WHERE BranchId = @BranchId AND UserId = @UserId AND Module = @Module AND BusinessDate = @BusinessDate;
        END

        SELECT TOP 1 @opening = RetainedFloat FROM dbo.CashClosing
        WHERE BranchId = @BranchId AND UserId = @UserId AND Module = @Module
          AND (BusinessDate < @BusinessDate OR (BusinessDate = @BusinessDate AND SeqNo < @seq))
        ORDER BY BusinessDate DESC, SeqNo DESC;
        SET @opening = ISNULL(@opening, 0);

        EXEC dbo.usp_CashClosing_Window @BranchId, @UserId, @Module, @BusinessDate, @id, @after, @upto, @IncludePetty;

        DECLARE @rc DECIMAL(18, 2), @rf DECIMAL(18, 2), @po DECIMAL(18, 2), @pi DECIMAL(18, 2), @pe DECIMAL(18, 2), @nc DECIMAL(18, 2), @n INT;
        SELECT @rc = ISNULL(SUM(CASE WHEN Kind = 'RECEIPT' AND IsCash = 1 THEN Amount END), 0),
               @rf = ISNULL(SUM(CASE WHEN Kind = 'REFUND' AND IsCash = 1 THEN Amount END), 0),
               @po = ISNULL(SUM(CASE WHEN Kind = 'PETTYOUT' THEN Amount END), 0),
               @pi = ISNULL(SUM(CASE WHEN Kind = 'PETTYIN' THEN Amount END), 0),
               @pe = ISNULL(SUM(CASE WHEN Kind = 'PETTYEXP' THEN Amount END), 0),
               @nc = ISNULL(SUM(CASE WHEN Kind = 'RECEIPT' AND IsCash = 0 THEN Amount END), 0),
               @n = COUNT(1)
        FROM #W;
        IF @id IS NULL AND @n = 0
            THROW 54013, 'Nothing to close: no transaction since your last closing of this day.', 1;

        -- 2598: as the Daily Collection Registers - float issued / replenished adds, petty expenses and float returned take away
        DECLARE @expected DECIMAL(18, 2) = @opening + @rc - @rf + @po - @pe - @pi;
        DECLARE @diff DECIMAL(18, 2) = @CountedCash - @expected;
        IF @diff <> 0 AND NULLIF(LTRIM(RTRIM(@Remarks)), '') IS NULL
            THROW 54014, 'The cash counted differs from the expected cash: enter a remark explaining the difference.', 1;

        IF @id IS NULL
        BEGIN
            SET @no = CONCAT('DC/', @Module, '/', ISNULL((SELECT NULLIF(BranchCode, '') FROM dbo.Branchmaster WHERE BranchID = @BranchId), CAST(@BranchId AS NVARCHAR(10))),
                             '/', FORMAT(@BusinessDate, 'yyyyMMdd'), '/', @UserId, '-', @seq);
            INSERT INTO dbo.CashClosing (CompanyId, BranchId, UserId, Module, BusinessDate, SeqNo, ClosingNo, WindowFrom, CutoffAt, OpeningFloat, CashReceipts, CashRefunds,
                                         PettyOut, PettyIn, PettyExpense, PettyRule, ExpectedCash, NonCashTotal, CountedCash, Difference, DenominationJson, HandoverMode, HandedToUserId,
                                         HandedAmount, RetainedFloat, BankReference, Remarks, Status, SubmittedOn, CreatedBy)
            VALUES (@co, @BranchId, @UserId, @Module, @BusinessDate, @seq, @no, @after, @upto, @opening, @rc, @rf, @po, @pi, @pe, 2, @expected, @nc, @CountedCash, @diff,
                    @DenominationJson, @HandoverMode, @HandedToUserId, @HandedAmount, @RetainedFloat, NULLIF(LTRIM(RTRIM(@BankReference)), ''),
                    NULLIF(LTRIM(RTRIM(@Remarks)), ''), 'S', GETDATE(), @UserId);
            SET @id = SCOPE_IDENTITY();
            -- the petty floats now belong to this closing: they no longer show in the other module
            INSERT INTO dbo.CashClosingPetty (CashClosingId, FloatId)
            SELECT @id, w.RefId FROM #W w WHERE w.Module = 'PETTY' AND w.Kind IN ('PETTYOUT', 'PETTYIN')
              AND NOT EXISTS (SELECT 1 FROM dbo.CashClosingPetty x WHERE x.FloatId = w.RefId);
            -- 2598: and the petty expenses
            INSERT INTO dbo.CashClosingPettyExpense (CashClosingId, ExpenseId)
            SELECT @id, w.RefId FROM #W w WHERE w.Module = 'PETTY' AND w.Kind = 'PETTYEXP'
              AND NOT EXISTS (SELECT 1 FROM dbo.CashClosingPettyExpense x WHERE x.ExpenseId = w.RefId);
        END
        ELSE
        BEGIN
            UPDATE dbo.CashClosing
            SET OpeningFloat = @opening, CashReceipts = @rc, CashRefunds = @rf, PettyOut = @po, PettyIn = @pi, PettyExpense = @pe, PettyRule = 2, ExpectedCash = @expected, NonCashTotal = @nc,
                CountedCash = @CountedCash, Difference = @diff, DenominationJson = @DenominationJson, HandoverMode = @HandoverMode, HandedToUserId = @HandedToUserId,
                HandedAmount = @HandedAmount, RetainedFloat = @RetainedFloat, BankReference = NULLIF(LTRIM(RTRIM(@BankReference)), ''),
                Remarks = NULLIF(LTRIM(RTRIM(@Remarks)), ''), Status = 'S', SubmittedOn = GETDATE(), ModifiedDate = GETDATE()
            WHERE CashClosingId = @id;
            DELETE FROM dbo.CashClosingLine WHERE CashClosingId = @id;
        END

        INSERT INTO dbo.CashClosingLine (CashClosingId, Kind, Module, ModeName, IsCash, Cnt, Amount)
        SELECT @id, Kind, ISNULL(Module, ''), ModeName, IsCash, COUNT(1), SUM(Amount) FROM #W GROUP BY Kind, Module, ModeName, IsCash;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    DROP TABLE #W;
    SELECT CashClosingId, ClosingNo, ExpectedCash, CountedCash, Difference FROM dbo.CashClosing WHERE CashClosingId = @id;
END;
GO

PRINT 'Script 2598 applied: Day Closing expected cash as the Daily Collection Registers (petty cash replenished +, petty expenses -, float returned -).';
GO
