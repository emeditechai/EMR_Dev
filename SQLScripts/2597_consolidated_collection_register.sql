-- ============================================================================================================
-- Migration: 2597_consolidated_collection_register.sql
-- Reports > Consolidated Collection Register (directly under Reports): one daily collection register for every
-- billing entity - OPD bill, LAB bill B2C, LAB bill B2B (paid directly at the counter) - for the SIGNED-IN USER ONLY
-- (whatever the role: the money receipts they collected, the refunds they paid, the petty cash they moved).
--   Entities: the catalogue @Ent below. Every module posts its money receipts to PaymentHeader / PaymentDetail
--   (ModuleCode OPD, LAB, PHR, IPD ...), so adding Pharmacy or IPD = one row in @Ent and its bill columns in #R /
--   #F (the LEFT JOINs marked "add a module here"); the page, the filters and the hand-over follow by themselves.
--   Receipts / refunds as the LAB register (2255 / 2270 / 2378) and the OPD register (2192 / 2274); LAB B2B: only
--   receipts paid directly on the bill (not a partner's wallet deduction or credit settlement).
--   Petty cash is common to all entities (one counter, one person): counted once, never split by entity, as 2596 -
--     Net cash to hand over = cash collected - cash refunds paid (of the entities chosen)
--                             + float issued / replenished by the user - approved petty expenses entered by the user
--                             - float returned by the user
-- Result sets (EMR.Api ReportsController "consolidated-collection", named): entities, receipts, refunds, petty,
-- counters, handover, total, meta.
-- Menu: Reports > Consolidated Collection Register (page REPORTS.CONSOLIDATEDCOLLECTION, VIEW). No role is granted:
-- give the page to the roles that should see it in Utility > Roles & Permissions.
-- Idempotent.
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
    @Entities     NVARCHAR(400) = NULL,   -- entity codes, comma separated (OPD,LAB_B2C,LAB_B2B); NULL / empty = all
    @IsSuperAdmin BIT = 0
AS
BEGIN
    SET NOCOUNT ON;

    IF ISNULL(@BranchId, 0) <= 0 THROW 50010, 'A branch is required for this report.', 1;
    IF ISNULL(@UserId, 0) <= 0 THROW 50010, 'The signed-in user could not be identified.', 1;
    IF ISNULL(@IsSuperAdmin, 0) = 0
       AND NOT EXISTS (SELECT 1 FROM dbo.UserBranches ub WHERE ub.UserId = @UserId AND ub.BranchID = @BranchId AND ISNULL(ub.IsActive, 1) = 1)
        THROW 50011, 'You do not have access to this branch''s collection register.', 1;

    IF @ToDate < @FromDate BEGIN DECLARE @Swap DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @Swap; END
    DECLARE @From DATETIME = CAST(@FromDate AS DATETIME), @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));

    -- ── the billing entities of the register (add a module here) ──────────────────────────────────────────
    DECLARE @Ent TABLE (EntityCode VARCHAR(20) PRIMARY KEY, Title NVARCHAR(60), ModuleCode VARCHAR(10), Sort INT);
    INSERT @Ent VALUES ('OPD',     N'OPD Bill',              'OPD', 10),
                       ('LAB_B2C', N'LAB Bill (B2C)',        'LAB', 20),
                       ('LAB_B2B', N'LAB Bill (B2B direct)', 'LAB', 30);
    --  e.g. ('PHR', N'Pharmacy Sale', 'PHR', 40), ('IPD', N'IPD Bill / Advance', 'IPD', 50) - with their columns in #R / #F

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
           COALESCE(pos.OPDBillNo, lo.BillNo, '')                           AS BillNo,
           COALESCE(pos.TokenNo, lo.TokenNo)                                AS TokenNo,
           COALESCE(pos.CreatedDate, lo.OrderDate, ph.CreatedDate)          AS BillDate,
           p.PatientCode,
           LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           p.PhoneNumber,
           CASE WHEN ph.ModuleCode = 'OPD' THEN ISNULL(d.NamePrefix + ' ', '') + d.FullName END AS DoctorName,
           CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN CASE lo.AgentType WHEN 'F' THEN fr.Franchise_Name WHEN 'C' THEN co.Corporate_Name END END AS PartnerName,
           CAST(ISNULL(ph.NetAmount, 0) AS DECIMAL(18, 2))                  AS BillNetAmount,
           CAST(ISNULL(ph.TotalPaid, 0) AS DECIMAL(18, 2))                  AS BillTotalPaid,
           CAST(ISNULL(ph.BalanceDue, 0) AS DECIMAL(18, 2))                 AS BillBalanceDue,
           ISNULL(ph.PaymentStatus, 'U')                                    AS PaymentStatus,
           CASE WHEN lo.IsActive = 0 OR cx.HasFull = 1 THEN 'FULL' WHEN cx.CancelCount > 0 THEN 'PARTIAL' END AS CancelState
    INTO #R
    FROM dbo.PaymentDetail pd
    INNER JOIN dbo.PaymentHeader ph ON ph.PaymentHeaderId = pd.PaymentHeaderId AND ph.IsActive = 1
    LEFT  JOIN dbo.PatientOPDService pos ON ph.ModuleCode = 'OPD' AND pos.OPDServiceId = COALESCE(ph.OPDServiceId, ph.ModuleRefId)
    LEFT  JOIN dbo.DoctorMaster d        ON d.DoctorId = pos.ConsultingDoctorId
    LEFT  JOIN dbo.LabOrder lo           ON ph.ModuleCode = 'LAB' AND lo.LabOrderId = ph.ModuleRefId
    LEFT  JOIN dbo.LabFranchiseMaster fr ON lo.AgentType = 'F' AND fr.Franchise_ID = lo.B2BAgentID
    LEFT  JOIN dbo.CorporateMaster co    ON lo.AgentType = 'C' AND co.Corporate_ID = lo.B2BAgentID
    -- add a module here: its bill (e.g. dbo.PhSale for PHR) for the bill no / patient / branch
    LEFT  JOIN dbo.PatientMaster p       ON p.PatientId = COALESCE(ph.PatientId, pos.PatientId, lo.PatientId)
    LEFT  JOIN dbo.PaymentMethodMaster pm ON pm.PaymentMethodId = pd.PaymentMethodId
    CROSS APPLY (SELECT CASE ph.ModuleCode WHEN 'OPD' THEN 'OPD'
                                           WHEN 'LAB' THEN CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 'LAB_B2B' ELSE 'LAB_B2C' END
                        END AS EntityCode) en
    OUTER APPLY (SELECT COUNT(1) AS CancelCount, MAX(CASE WHEN bc.CancellationType LIKE 'F%' THEN 1 ELSE 0 END) AS HasFull
                 FROM dbo.BillCancellation bc WHERE bc.ModuleCode = ph.ModuleCode AND bc.ModuleRefId = ph.ModuleRefId AND bc.IsActive = 1) cx
    WHERE pd.IsActive = 1
      AND pd.CreatedBy = @UserId
      AND pd.PaidAmount > 0
      AND COALESCE(pd.PaymentDate, pd.CreatedDate) >= @From AND COALESCE(pd.PaymentDate, pd.CreatedDate) < @To
      AND en.EntityCode IN (SELECT EntityCode FROM @Ent)
      AND COALESCE(lo.BranchId, ph.BranchId) = @BranchId
      -- LAB B2B: only paid directly on the bill - not a partner's wallet deduction, not a credit settlement
      AND (ISNULL(lo.IsB2B, 0) = 0
           OR (ISNULL(pd.TransactionRef, '') NOT LIKE 'WALLET-DEBIT-%'
               AND NOT EXISTS (SELECT 1 FROM dbo.Acc_LedgerTransaction lt
                               WHERE lt.ReferenceType = 'B2B_SETTLEMENT' AND lt.Narration LIKE '%Receipt: ' + pd.ReceiptNo + ')%')));

    -- ── refunds paid out by the user ────────────────────────────────────────────────────────────────────────
    SELECT r.RefundId,
           r.RefundDate,
           en.EntityCode,
           r.ModuleCode,
           r.ModuleRefId,
           COALESCE(pos.OPDBillNo, lo.BillNo, '')                           AS BillNo,
           p.PatientCode,
           LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           ISNULL(NULLIF(LTRIM(RTRIM(r.RefundMode)), ''), 'Not recorded')   AS RefundMode,
           NULLIF(LTRIM(RTRIM(r.TransactionRef)), '')                       AS Reference,
           CAST(r.RefundAmount AS DECIMAL(18, 2))                           AS RefundAmount,
           CAST(CASE WHEN r.RefundMode LIKE '%cash%' THEN 1 ELSE 0 END AS BIT) AS IsCash
    INTO #F
    FROM dbo.BillRefund r
    LEFT  JOIN dbo.PaymentHeader ph      ON ph.ModuleCode = r.ModuleCode AND ph.ModuleRefId = r.ModuleRefId AND ph.IsActive = 1
    LEFT  JOIN dbo.PatientOPDService pos ON r.ModuleCode = 'OPD' AND pos.OPDServiceId = r.ModuleRefId
    LEFT  JOIN dbo.LabOrder lo           ON r.ModuleCode = 'LAB' AND lo.LabOrderId = r.ModuleRefId
    -- add a module here
    LEFT  JOIN dbo.PatientMaster p       ON p.PatientId = COALESCE(ph.PatientId, pos.PatientId, lo.PatientId)
    CROSS APPLY (SELECT CASE r.ModuleCode WHEN 'OPD' THEN 'OPD'
                                          WHEN 'LAB' THEN CASE WHEN ISNULL(lo.IsB2B, 0) = 1 THEN 'LAB_B2B' ELSE 'LAB_B2C' END
                        END AS EntityCode) en
    WHERE r.IsActive = 1 AND ISNULL(r.Status, 'P') = 'P'
      AND r.CreatedBy = @UserId
      AND r.RefundDate >= @From AND r.RefundDate < @To
      AND en.EntityCode IN (SELECT EntityCode FROM @Ent)
      AND COALESCE(lo.BranchId, pos.BranchId, ph.BranchId) = @BranchId;

    -- ── petty cash moved by the user (common to every entity) ──────────────────────────────────────────────
    SELECT f.FloatId AS RefId,
           CASE f.Kind WHEN 'ISSUE' THEN N'Float issued' WHEN 'REPLENISH' THEN N'Float replenished' ELSE N'Float returned' END AS Movement,
           f.Kind,
           CASE WHEN CAST(f.CreatedDate AS DATE) = f.TxnDate THEN f.CreatedDate ELSE CAST(f.TxnDate AS DATETIME) END AS TxnDate,
           c.CounterName, f.VoucherNo,
           CAST(f.Amount AS DECIMAL(18, 2)) AS Amount,
           CAST(CASE WHEN f.Kind = 'RETURN' THEN -f.Amount ELSE f.Amount END AS DECIMAL(18, 2)) AS CashEffect,
           CAST(NULL AS NVARCHAR(150)) AS PayeeName,
           NULLIF(LTRIM(RTRIM(ISNULL(NULLIF(f.Remarks, ''), f.ReferenceNo))), '') AS Detail
    INTO #P
    FROM dbo.Acc_PettyCashFloat f
    INNER JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = f.CounterId
    INNER JOIN dbo.Acc_LedgerMaster src   ON src.LedgerId = f.SourceLedgerId AND src.LedgerType = 'CASH'
    WHERE c.BranchId = @BranchId AND f.CreatedBy = @UserId AND f.TxnDate >= @FromDate AND f.TxnDate <= @ToDate
    UNION ALL
    SELECT e.ExpenseId, N'Petty expense', 'EXPENSE',
           CASE WHEN CAST(e.CreatedDate AS DATE) = e.ExpenseDate THEN e.CreatedDate ELSE CAST(e.ExpenseDate AS DATETIME) END,
           c.CounterName, e.VoucherNo,
           CAST(e.TotalAmount AS DECIMAL(18, 2)), CAST(-e.TotalAmount AS DECIMAL(18, 2)),
           NULLIF(LTRIM(RTRIM(e.PayeeName)), ''),
           (SELECT STRING_AGG(h.HeadName, ', ') FROM (SELECT DISTINCT eh.HeadName FROM dbo.Acc_PettyExpenseLine l
                   INNER JOIN dbo.Acc_ExpenseHead eh ON eh.ExpenseHeadId = l.ExpenseHeadId WHERE l.ExpenseId = e.ExpenseId) h)
    FROM dbo.Acc_PettyExpense e
    INNER JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = e.CounterId
    WHERE e.BranchId = @BranchId AND e.CreatedBy = @UserId AND e.Status = 'A' AND e.ExpenseDate >= @FromDate AND e.ExpenseDate <= @ToDate;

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
    SELECT Movement, Kind, TxnDate, CounterName, VoucherNo, Amount, CashEffect, PayeeName, Detail FROM #P ORDER BY TxnDate DESC, RefId DESC;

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
      AND (c.CustodianUserId = @UserId OR c.CounterName IN (SELECT CounterName FROM #P))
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

    -- meta: who and where
    SELECT ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username) AS UserName,
           (SELECT TOP 1 BranchName FROM dbo.Branchmaster WHERE BranchID = @BranchId) AS BranchName,
           @FromDate AS FromDate, @ToDate AS ToDate
    FROM dbo.Users u WHERE u.Id = @UserId;

    DROP TABLE #R; DROP TABLE #F; DROP TABLE #P; DROP TABLE #H;
END
GO

-- ── menu: Reports > Consolidated Collection Register (directly under Reports, at the top) ──────────────────
DECLARE @co INT, @reports INT, @page INT, @view INT;
DECLARE co CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT CompanyId FROM dbo.MenuMaster WHERE Menu_Code = 'REPORTS';
OPEN co; FETCH NEXT FROM co INTO @co;
WHILE @@FETCH_STATUS = 0
BEGIN
    SELECT @reports = Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = 'REPORTS' AND CompanyId = @co;
    SET @page = NULL;
    EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = @co, @Menu_ID = @reports, @Page_Code = N'REPORTS.CONSOLIDATEDCOLLECTION',
         @Title = N'Consolidated Collection Register', @Controller = N'Reports', @Action = N'ConsolidatedCollection',
         @Show_In_Menu = 1, @Sort_Order = 5, @Icon = N'bi bi-collection me-2', @Route_Values = NULL, @Link_Target = NULL, @UserId = NULL, @Page_ID = @page OUTPUT;
    SET @view = NULL; SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'Reports', @Action = N'ConsolidatedCollection', @Source = 'SEED';
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'Reports', @Action = N'GetConsolidatedCollectionData', @Source = 'SEED';
    FETCH NEXT FROM co INTO @co;
END
CLOSE co; DEALLOCATE co;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO

PRINT 'Script 2597 applied: Reports > Consolidated Collection Register (OPD, LAB B2C, LAB B2B; self only; petty cash common).';
GO
