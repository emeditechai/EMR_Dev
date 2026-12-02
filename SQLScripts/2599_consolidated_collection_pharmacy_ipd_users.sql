-- ============================================================================================================
-- Migration: 2599_consolidated_collection_pharmacy_ipd_users.sql
-- Reports > Consolidated Collection Register (2597), round 2:
--   * Entities: + Pharmacy Sale (PHR: PhSale receipts and refunds) and IPD Collection (advances / payments on the
--     admission; IPD refunds are the advance refunds) - the same money as the Day Closing (fn_CashClosing_Txns).
--   * User filter: an Administrator (or Super Admin) sees every user's collection (@CollectedBy NULL) or one user's;
--     anyone else only their own (forced in the procedure). Petty cash follows the same user filter, counted once.
--   * New sets "people" (the hand-over of each person) and "users" (the users an Administrator can choose).
-- Run after 2597. Idempotent (CREATE OR ALTER).
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_Report_ConsolidatedCollection
    @BranchId     INT,
    @UserId       INT,
    @FromDate     DATE,
    @ToDate       DATE,
    @Entities     NVARCHAR(400) = NULL,   -- entity codes, comma separated (OPD,LAB_B2C,LAB_B2B,PHR,IPD); NULL / empty = all
    @IsSuperAdmin BIT = 0,
    @IsAdmin      BIT = 0,                -- 2599: an Administrator chooses whose collection: @CollectedBy, NULL = every user
    @CollectedBy  INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF ISNULL(@BranchId, 0) <= 0 THROW 50010, 'A branch is required for this report.', 1;
    IF ISNULL(@UserId, 0) <= 0 THROW 50010, 'The signed-in user could not be identified.', 1;
    IF ISNULL(@IsSuperAdmin, 0) = 0
       AND NOT EXISTS (SELECT 1 FROM dbo.UserBranches ub WHERE ub.UserId = @UserId AND ub.BranchID = @BranchId AND ISNULL(ub.IsActive, 1) = 1)
        THROW 50011, 'You do not have access to this branch''s collection register.', 1;

    -- 2599: anyone else sees only their own collection, whatever is asked
    IF ISNULL(@IsAdmin, 0) = 0 AND ISNULL(@IsSuperAdmin, 0) = 0 SET @CollectedBy = @UserId;
    IF @CollectedBy <= 0 SET @CollectedBy = NULL;

    IF @ToDate < @FromDate BEGIN DECLARE @Swap DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @Swap; END
    DECLARE @From DATETIME = CAST(@FromDate AS DATETIME), @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));

    -- ── the billing entities of the register (add a module here) ──────────────────────────────────────────
    DECLARE @Ent TABLE (EntityCode VARCHAR(20) PRIMARY KEY, Title NVARCHAR(60), ModuleCode VARCHAR(10), Sort INT);
    INSERT @Ent VALUES ('OPD',     N'OPD Bill',              'OPD', 10),
                       ('LAB_B2C', N'LAB Bill (B2C)',        'LAB', 20),
                       ('LAB_B2B', N'LAB Bill (B2B direct)', 'LAB', 30),
                       ('PHR',     N'Pharmacy Sale',         'PHR', 40),    -- 2599
                       ('IPD',     N'IPD Collection',        'IPD', 50);    -- 2599: advances / payments on the admission
    --  a new module: a row here, its bill in #R / #F (the LEFT JOINs marked "add a module here") and its print in
    --  EMR.Web ReportsController.CollectionBillPrint

    DECLARE @Sel TABLE (EntityCode VARCHAR(20) PRIMARY KEY);
    INSERT @Sel SELECT DISTINCT e.EntityCode FROM STRING_SPLIT(ISNULL(@Entities, ''), ',') s
                INNER JOIN @Ent e ON e.EntityCode = UPPER(LTRIM(RTRIM(s.value)));
    IF NOT EXISTS (SELECT 1 FROM @Sel) INSERT @Sel SELECT EntityCode FROM @Ent;

    -- ── money receipts collected by the user (every entity: the entity totals show them all) ─────────────────
    SELECT pd.PaymentDetailId,
           pd.ReceiptNo,
           COALESCE(pd.PaymentDate, pd.CreatedDate)                         AS ReceiptDate,
           CAST(pd.PaidAmount AS DECIMAL(18, 2))                            AS PaidAmount,
           pd.PaymentMethodId,
           ISNULL(pm.MethodName, 'Other')                                   AS PaymentMode,
           CAST(CASE WHEN pm.MethodCode = 'CASH' THEN 1 ELSE 0 END AS BIT)  AS IsCash,
           NULLIF(LTRIM(RTRIM(COALESCE(NULLIF(pd.UPIRefNo, ''), NULLIF(pd.TransactionRef, ''), NULLIF(pd.ChequeNo, ''),
                  CASE WHEN ISNULL(pd.CardLast4, '') <> '' THEN 'XXXX ' + pd.CardLast4 END))), '') AS PaymentReference,
           en.EntityCode,
           ph.ModuleCode,
           ph.ModuleRefId,
           CASE WHEN ph.ModuleCode = 'IPD' THEN iv.AdvanceId ELSE ph.ModuleRefId END AS PrintRefId,   -- 2599: IPD prints the receipt
           COALESCE(pos.OPDBillNo, lo.BillNo, phs.SaleNo, ia.IpNo, '')      AS BillNo,
           COALESCE(pos.TokenNo, lo.TokenNo, iv.DocNo)                      AS TokenNo,
           COALESCE(pos.CreatedDate, lo.OrderDate, CAST(phs.SaleDate AS DATETIME), ph.CreatedDate) AS BillDate,
           p.PatientCode,
           COALESCE(NULLIF(LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))), ''),
                    NULLIF(phs.CustomerName, ''), N'Walk-in')             AS PatientName,
           p.PhoneNumber,
           CASE WHEN ph.ModuleCode = 'OPD' THEN ISNULL(d.NamePrefix + ' ', '') + d.FullName
                WHEN ph.ModuleCode = 'IPD' THEN ISNULL(idr.NamePrefix + ' ', '') + idr.FullName
                WHEN ph.ModuleCode = 'PHR' THEN NULLIF(phs.DoctorName, '') END AS DoctorName,
           CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN CASE lo.AgentType WHEN 'F' THEN fr.Franchise_Name WHEN 'C' THEN co.Corporate_Name END END AS PartnerName,
           CAST(ISNULL(ph.NetAmount, 0) AS DECIMAL(18, 2))                  AS BillNetAmount,
           CAST(ISNULL(ph.TotalPaid, 0) AS DECIMAL(18, 2))                  AS BillTotalPaid,
           CAST(ISNULL(ph.BalanceDue, 0) AS DECIMAL(18, 2))                 AS BillBalanceDue,
           ISNULL(ph.PaymentStatus, 'U')                                    AS PaymentStatus,
           CASE WHEN lo.IsActive = 0 OR cx.HasFull = 1 THEN 'FULL' WHEN cx.CancelCount > 0 THEN 'PARTIAL' END AS CancelState,
           pd.CreatedBy AS PersonId,
           ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), ISNULL(u.Username, 'Not recorded')) AS PersonName
    INTO #R
    FROM dbo.PaymentDetail pd
    INNER JOIN dbo.PaymentHeader ph ON ph.PaymentHeaderId = pd.PaymentHeaderId AND ph.IsActive = 1
    LEFT  JOIN dbo.PatientOPDService pos ON ph.ModuleCode = 'OPD' AND pos.OPDServiceId = COALESCE(ph.OPDServiceId, ph.ModuleRefId)
    LEFT  JOIN dbo.DoctorMaster d        ON d.DoctorId = pos.ConsultingDoctorId
    LEFT  JOIN dbo.LabOrder lo           ON ph.ModuleCode = 'LAB' AND lo.LabOrderId = ph.ModuleRefId
    LEFT  JOIN dbo.LabFranchiseMaster fr ON lo.AgentType = 'F' AND fr.Franchise_ID = lo.B2BAgentID
    LEFT  JOIN dbo.CorporateMaster co    ON lo.AgentType = 'C' AND co.Corporate_ID = lo.B2BAgentID
    -- add a module here: its bill for the bill no / patient / branch
    LEFT  JOIN dbo.PhSale phs            ON ph.ModuleCode = 'PHR' AND phs.SaleId = ph.ModuleRefId
    LEFT  JOIN dbo.IpdAdmission ia       ON ph.ModuleCode = 'IPD' AND ia.AdmissionId = ph.ModuleRefId
    LEFT  JOIN dbo.DoctorMaster idr      ON idr.DoctorId = ia.ConsultantDoctorId
    OUTER APPLY (SELECT TOP 1 v.AdvanceId, v.DocNo FROM dbo.IpdAdvance v WHERE ph.ModuleCode = 'IPD' AND v.PaymentHeaderId = ph.PaymentHeaderId ORDER BY v.AdvanceId) iv
    LEFT  JOIN dbo.PatientMaster p       ON p.PatientId = COALESCE(ph.PatientId, pos.PatientId, lo.PatientId, phs.PatientId, ia.PatientId)
    LEFT  JOIN dbo.PaymentMethodMaster pm ON pm.PaymentMethodId = pd.PaymentMethodId
    LEFT  JOIN dbo.Users u               ON u.Id = pd.CreatedBy
    CROSS APPLY (SELECT CASE ph.ModuleCode WHEN 'OPD' THEN 'OPD' WHEN 'PHR' THEN 'PHR' WHEN 'IPD' THEN 'IPD'
                                           WHEN 'LAB' THEN CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 'LAB_B2B' ELSE 'LAB_B2C' END
                        END AS EntityCode) en
    OUTER APPLY (SELECT COUNT(1) AS CancelCount, MAX(CASE WHEN bc.CancellationType LIKE 'F%' THEN 1 ELSE 0 END) AS HasFull
                 FROM dbo.BillCancellation bc WHERE bc.ModuleCode = ph.ModuleCode AND bc.ModuleRefId = ph.ModuleRefId AND bc.IsActive = 1) cx
    WHERE pd.IsActive = 1
      AND (@CollectedBy IS NULL OR pd.CreatedBy = @CollectedBy)
      AND pd.PaidAmount > 0
      AND COALESCE(pd.PaymentDate, pd.CreatedDate) >= @From AND COALESCE(pd.PaymentDate, pd.CreatedDate) < @To
      AND en.EntityCode IN (SELECT EntityCode FROM @Ent)
      AND COALESCE(lo.BranchId, phs.BranchId, ia.BranchId, ph.BranchId) = @BranchId
      AND ISNULL(pd.TransactionRef, '') NOT LIKE 'WALLET-DEBIT-%'   -- no money at the counter
      -- LAB B2B: only paid directly on the bill - not a partner's wallet deduction, not a credit settlement
      AND (ISNULL(lo.IsB2B, 0) = 0
           OR (ISNULL(pd.TransactionRef, '') NOT LIKE 'WALLET-DEBIT-%'
               AND NOT EXISTS (SELECT 1 FROM dbo.Acc_LedgerTransaction lt
                               WHERE lt.ReferenceType = 'B2B_SETTLEMENT' AND lt.Narration LIKE '%Receipt: ' + pd.ReceiptNo + ')%')));

    -- ── refunds paid out (BillRefund; IPD: advance refunds, as the day closing - fn_CashClosing_Txns) ─────────────
    SELECT r.RefundId,
           r.RefundDate,
           en.EntityCode,
           r.ModuleCode,
           r.ModuleRefId,
           r.ModuleRefId AS PrintRefId,
           COALESCE(pos.OPDBillNo, lo.BillNo, phs.SaleNo, '')               AS BillNo,
           p.PatientCode,
           COALESCE(NULLIF(LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))), ''),
                    NULLIF(phs.CustomerName, ''), N'Walk-in')             AS PatientName,
           ISNULL(NULLIF(LTRIM(RTRIM(r.RefundMode)), ''), 'Not recorded')   AS RefundMode,
           NULLIF(LTRIM(RTRIM(r.TransactionRef)), '')                       AS Reference,
           CAST(r.RefundAmount AS DECIMAL(18, 2))                           AS RefundAmount,
           CAST(CASE WHEN r.RefundMode LIKE '%cash%' THEN 1 ELSE 0 END AS BIT) AS IsCash,
           r.CreatedBy AS PersonId,
           ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), ISNULL(u.Username, 'Not recorded')) AS PersonName
    INTO #F
    FROM dbo.BillRefund r
    LEFT  JOIN dbo.PaymentHeader ph      ON ph.ModuleCode = r.ModuleCode AND ph.ModuleRefId = r.ModuleRefId AND ph.IsActive = 1
    LEFT  JOIN dbo.PatientOPDService pos ON r.ModuleCode = 'OPD' AND pos.OPDServiceId = r.ModuleRefId
    LEFT  JOIN dbo.LabOrder lo           ON r.ModuleCode = 'LAB' AND lo.LabOrderId = r.ModuleRefId
    LEFT  JOIN dbo.PhSale phs            ON r.ModuleCode = 'PHR' AND phs.SaleId = r.ModuleRefId
    -- add a module here
    LEFT  JOIN dbo.PatientMaster p       ON p.PatientId = COALESCE(ph.PatientId, pos.PatientId, lo.PatientId, phs.PatientId)
    LEFT  JOIN dbo.Users u               ON u.Id = r.CreatedBy
    CROSS APPLY (SELECT CASE r.ModuleCode WHEN 'OPD' THEN 'OPD' WHEN 'PHR' THEN 'PHR'
                                          WHEN 'LAB' THEN CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 'LAB_B2B' ELSE 'LAB_B2C' END
                        END AS EntityCode) en
    WHERE r.IsActive = 1 AND ISNULL(r.Status, 'P') = 'P' AND ISNULL(r.RefundAmount, 0) > 0
      AND (@CollectedBy IS NULL OR r.CreatedBy = @CollectedBy)
      AND r.RefundDate >= @From AND r.RefundDate < @To
      AND en.EntityCode IN (SELECT EntityCode FROM @Ent)
      AND COALESCE(lo.BranchId, pos.BranchId, phs.BranchId, ph.BranchId) = @BranchId
    UNION ALL
    SELECT v.AdvanceId, v.CreatedDate, 'IPD', 'IPD', v.AdmissionId, v.AdvanceId, a.IpNo,
           p.PatientCode,
           LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))),
           ISNULL(NULLIF(LTRIM(RTRIM(v.Mode)), ''), 'Not recorded'), NULLIF(LTRIM(RTRIM(v.RefNo)), ''),
           CAST(v.Amount AS DECIMAL(18, 2)), CAST(CASE WHEN v.Mode LIKE '%cash%' THEN 1 ELSE 0 END AS BIT),
           v.CreatedBy, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), ISNULL(u.Username, 'Not recorded'))
    FROM dbo.IpdAdvance v
    INNER JOIN dbo.IpdAdmission a ON a.AdmissionId = v.AdmissionId
    LEFT  JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT  JOIN dbo.Users u ON u.Id = v.CreatedBy
    WHERE v.Kind = 'REFUND' AND v.IsActive = 1 AND a.BranchId = @BranchId
      AND (@CollectedBy IS NULL OR v.CreatedBy = @CollectedBy)
      AND v.CreatedDate >= @From AND v.CreatedDate < @To;

    -- ── petty cash moved by the user (common to every entity) ──────────────────────────────────────────────
    SELECT f.FloatId AS RefId,
           CASE f.Kind WHEN 'ISSUE' THEN N'Float issued' WHEN 'REPLENISH' THEN N'Float replenished' ELSE N'Float returned' END AS Movement,
           f.Kind,
           CASE WHEN CAST(f.CreatedDate AS DATE) = f.TxnDate THEN f.CreatedDate ELSE CAST(f.TxnDate AS DATETIME) END AS TxnDate,
           c.CounterName, f.VoucherNo,
           CAST(f.Amount AS DECIMAL(18, 2)) AS Amount,
           CAST(CASE WHEN f.Kind = 'RETURN' THEN -f.Amount ELSE f.Amount END AS DECIMAL(18, 2)) AS CashEffect,
           CAST(NULL AS NVARCHAR(150)) AS PayeeName,
           NULLIF(LTRIM(RTRIM(ISNULL(NULLIF(f.Remarks, ''), f.ReferenceNo))), '') AS Detail,
           f.CreatedBy AS PersonId
    INTO #P
    FROM dbo.Acc_PettyCashFloat f
    INNER JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = f.CounterId
    INNER JOIN dbo.Acc_LedgerMaster src   ON src.LedgerId = f.SourceLedgerId AND src.LedgerType = 'CASH'
    WHERE c.BranchId = @BranchId AND (@CollectedBy IS NULL OR f.CreatedBy = @CollectedBy) AND f.TxnDate >= @FromDate AND f.TxnDate <= @ToDate
    UNION ALL
    SELECT e.ExpenseId, N'Petty expense', 'EXPENSE',
           CASE WHEN CAST(e.CreatedDate AS DATE) = e.ExpenseDate THEN e.CreatedDate ELSE CAST(e.ExpenseDate AS DATETIME) END,
           c.CounterName, e.VoucherNo,
           CAST(e.TotalAmount AS DECIMAL(18, 2)), CAST(-e.TotalAmount AS DECIMAL(18, 2)),
           NULLIF(LTRIM(RTRIM(e.PayeeName)), ''),
           (SELECT STRING_AGG(h.HeadName, ', ') FROM (SELECT DISTINCT eh.HeadName FROM dbo.Acc_PettyExpenseLine l
                   INNER JOIN dbo.Acc_ExpenseHead eh ON eh.ExpenseHeadId = l.ExpenseHeadId WHERE l.ExpenseId = e.ExpenseId) h),
           e.CreatedBy
    FROM dbo.Acc_PettyExpense e
    INNER JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = e.CounterId
    WHERE e.BranchId = @BranchId AND (@CollectedBy IS NULL OR e.CreatedBy = @CollectedBy) AND e.Status = 'A' AND e.ExpenseDate >= @FromDate AND e.ExpenseDate <= @ToDate;

    -- entities: every entity with the user's totals of the period, and whether it is chosen
    SELECT e.EntityCode, e.Title, e.ModuleCode, e.Sort,
           CAST(CASE WHEN s.EntityCode IS NULL THEN 0 ELSE 1 END AS BIT) AS IsSelected,
           ISNULL(r.Receipts, 0) AS Receipts, ISNULL(r.Amount, 0) AS Amount, ISNULL(r.CashAmount, 0) AS CashAmount,
           ISNULL(f.Refunds, 0) AS Refunds, ISNULL(f.CashRefunds, 0) AS CashRefunds
    FROM @Ent e
    LEFT JOIN @Sel s ON s.EntityCode = e.EntityCode
    OUTER APPLY (SELECT COUNT(1) AS Receipts, SUM(x.PaidAmount) AS Amount, SUM(CASE WHEN x.IsCash = 1 THEN x.PaidAmount ELSE 0 END) AS CashAmount
                 FROM #R x WHERE x.EntityCode = e.EntityCode) r
    OUTER APPLY (SELECT SUM(x.RefundAmount) AS Refunds, SUM(CASE WHEN x.IsCash = 1 THEN x.RefundAmount ELSE 0 END) AS CashRefunds
                 FROM #F x WHERE x.EntityCode = e.EntityCode) f
    ORDER BY e.Sort;

    -- receipts / refunds of the chosen entities
    SELECT x.*, e.Title AS EntityTitle FROM #R x INNER JOIN @Sel s ON s.EntityCode = x.EntityCode INNER JOIN @Ent e ON e.EntityCode = x.EntityCode
    ORDER BY x.ReceiptDate DESC, x.PaymentDetailId DESC;
    SELECT x.*, e.Title AS EntityTitle FROM #F x INNER JOIN @Sel s ON s.EntityCode = x.EntityCode INNER JOIN @Ent e ON e.EntityCode = x.EntityCode
    ORDER BY x.RefundDate DESC, x.RefundId DESC;

    -- petty cash movements (common)
    SELECT x.Movement, x.Kind, x.TxnDate, x.CounterName, x.VoucherNo, x.Amount, x.CashEffect, x.PayeeName, x.Detail, x.PersonId,
           ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), ISNULL(u.Username, 'Not recorded')) AS PersonName
    FROM #P x LEFT JOIN dbo.Users u ON u.Id = x.PersonId ORDER BY x.TxnDate DESC, x.RefId DESC;

    -- petty cash counters: the user's own (custodian) and those the user moved cash in; balance = posted vouchers (2590)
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
      AND (@CollectedBy IS NULL OR c.CustodianUserId = @CollectedBy OR c.CounterName IN (SELECT CounterName FROM #P))
    ORDER BY c.CounterName;

    -- hand-over by entity: the cash of each chosen entity
    SELECT e.EntityCode, e.Title, e.Sort,
           ISNULL((SELECT SUM(x.PaidAmount) FROM #R x WHERE x.EntityCode = e.EntityCode AND x.IsCash = 1), 0) AS CashCollected,
           ISNULL((SELECT SUM(x.RefundAmount) FROM #F x WHERE x.EntityCode = e.EntityCode AND x.IsCash = 1), 0) AS CashRefunds
    INTO #H
    FROM @Ent e INNER JOIN @Sel s ON s.EntityCode = e.EntityCode;
    SELECT EntityCode, Title, CashCollected, CashRefunds, CashCollected - CashRefunds AS NetCash FROM #H ORDER BY Sort;

    -- total: the entities' cash, then the petty cash once
    DECLARE @Rep DECIMAL(18, 2) = ISNULL((SELECT SUM(Amount) FROM #P WHERE Kind IN ('ISSUE', 'REPLENISH')), 0),
            @Exp DECIMAL(18, 2) = ISNULL((SELECT SUM(Amount) FROM #P WHERE Kind = 'EXPENSE'), 0),
            @Ret DECIMAL(18, 2) = ISNULL((SELECT SUM(Amount) FROM #P WHERE Kind = 'RETURN'), 0);
    SELECT ISNULL(SUM(CashCollected), 0) AS CashCollected, ISNULL(SUM(CashRefunds), 0) AS CashRefunds,
           @Rep AS PettyReplenished, @Exp AS PettyExpenses, @Ret AS FloatReturned,
           ISNULL(SUM(CashCollected), 0) - ISNULL(SUM(CashRefunds), 0) + @Rep - @Exp - @Ret AS NetCash
    FROM #H;

    -- people (2599): the hand-over of each person of the chosen entities, with their own petty cash
    ;WITH ids AS (SELECT PersonId FROM #R x INNER JOIN @Sel s ON s.EntityCode = x.EntityCode
                  UNION SELECT PersonId FROM #F x INNER JOIN @Sel s ON s.EntityCode = x.EntityCode
                  UNION SELECT PersonId FROM #P)
    SELECT i.PersonId, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), ISNULL(u.Username, 'Not recorded')) AS PersonName, g.*,
           g.CashCollected - g.CashRefunds + g.PettyReplenished - g.PettyExpenses - g.FloatReturned AS NetCash
    FROM ids i
    LEFT JOIN dbo.Users u ON u.Id = i.PersonId
    CROSS APPLY (SELECT
        ISNULL((SELECT SUM(x.PaidAmount) FROM #R x INNER JOIN @Sel s ON s.EntityCode = x.EntityCode WHERE x.IsCash = 1 AND ISNULL(x.PersonId, -1) = ISNULL(i.PersonId, -1)), 0) AS CashCollected,
        ISNULL((SELECT SUM(x.RefundAmount) FROM #F x INNER JOIN @Sel s ON s.EntityCode = x.EntityCode WHERE x.IsCash = 1 AND ISNULL(x.PersonId, -1) = ISNULL(i.PersonId, -1)), 0) AS CashRefunds,
        ISNULL((SELECT SUM(x.Amount) FROM #P x WHERE x.Kind IN ('ISSUE', 'REPLENISH') AND ISNULL(x.PersonId, -1) = ISNULL(i.PersonId, -1)), 0) AS PettyReplenished,
        ISNULL((SELECT SUM(x.Amount) FROM #P x WHERE x.Kind = 'EXPENSE' AND ISNULL(x.PersonId, -1) = ISNULL(i.PersonId, -1)), 0) AS PettyExpenses,
        ISNULL((SELECT SUM(x.Amount) FROM #P x WHERE x.Kind = 'RETURN' AND ISNULL(x.PersonId, -1) = ISNULL(i.PersonId, -1)), 0) AS FloatReturned) g
    ORDER BY g.CashCollected DESC, PersonName;

    -- users (2599): whom an Administrator can choose - the branch's active users (empty for anyone else)
    SELECT u.Id AS UserId, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username) AS UserName
    FROM dbo.Users u
    WHERE (ISNULL(@IsAdmin, 0) = 1 OR ISNULL(@IsSuperAdmin, 0) = 1) AND u.IsActive = 1
      AND EXISTS (SELECT 1 FROM dbo.UserBranches ub WHERE ub.UserId = u.Id AND ub.BranchID = @BranchId AND ISNULL(ub.IsActive, 1) = 1)
    ORDER BY UserName;

    -- meta: whose collection and where
    SELECT CASE WHEN @CollectedBy IS NULL THEN N'All users'
                ELSE (SELECT ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username) FROM dbo.Users u WHERE u.Id = @CollectedBy) END AS UserName,
           @CollectedBy AS CollectedBy,
           CAST(CASE WHEN ISNULL(@IsAdmin, 0) = 1 OR ISNULL(@IsSuperAdmin, 0) = 1 THEN 1 ELSE 0 END AS BIT) AS CanChooseUser,
           (SELECT TOP 1 BranchName FROM dbo.Branchmaster WHERE BranchID = @BranchId) AS BranchName,
           @FromDate AS FromDate, @ToDate AS ToDate;

    DROP TABLE #R; DROP TABLE #F; DROP TABLE #P; DROP TABLE #H;
END
GO

PRINT 'Script 2599 applied: Consolidated Collection Register - Pharmacy, IPD, user filter for Administrators.';
GO
