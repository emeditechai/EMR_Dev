-- ====================================================================================================
-- Migration: 2600_accounts_cashier_cash_statement.sql
-- Reports > Accounts > Cashier Cash Statement, and the "Counter cash" panel of Utility > Accounts > Petty Cash Counters.
--   Read from the ledger only (Acc_LedgerTransaction / Detail), so every module that posts cash is in it:
--   OPD, LAB (B2C and B2B), IPD, Pharmacy, refunds, petty cash and manual vouchers.
--   Cancelled entries are left out: an inactive voucher, a voucher that was reversed, and the reversal itself.
--
--   usp_AccRpt_CashierStatement @CompanyId, @FromDate, @ToDate, @BranchId (NULL = all), @UserId (NULL = all users)
--     RS1  book: opening and closing of the CASH-type ledgers (the Cash Book), period debit / credit
--     RS2  one row per user (who entered the entry) on the CASH ledgers:
--          Opening (0 - a user's cash is handed over each day), OPD, LAB, IPD, Pharmacy (net cash received),
--          Refunds (cash paid back), ToPetty (float issued / replenished out of cash), FromPetty (float returned to cash),
--          Other (manual vouchers, membership, funds, supplier payments ...), Closing = cash to hand over
--     RS3  one row per petty cash counter (its PETTY ledger): Opening, Issued (issue + replenish), Expenses, Returned,
--          ShortExcess (closing difference), Other, Closing - the closing is what the custodian holds
--     RS4  every cash line of the period (details)
--   Safe to re-run.
-- ====================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_AccRpt_CashierStatement
    @CompanyId INT,
    @FromDate  DATE,
    @ToDate    DATE,
    @BranchId  INT = NULL,
    @UserId    INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @from DATETIME = @FromDate, @to DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));

    -- entries that count: active, not reversed, not a reversal
    DECLARE @tx TABLE (TransactionId BIGINT PRIMARY KEY, TransactionDate DATETIME, VoucherNo NVARCHAR(50), VoucherTypeId INT,
                       ReferenceType NVARCHAR(50), BranchId INT, CreatedBy INT, Narration NVARCHAR(500), InPeriod BIT);
    INSERT INTO @tx
    SELECT t.TransactionId, t.TransactionDate, t.VoucherNo, t.VoucherTypeId, t.ReferenceType, t.BranchId, t.CreatedBy, t.Narration,
           CASE WHEN t.TransactionDate >= @from THEN 1 ELSE 0 END
    FROM dbo.Acc_LedgerTransaction t
    WHERE t.IsActive = 1 AND t.TransactionDate < @to
      AND ISNULL(t.CompanyId, 1) = @CompanyId
      AND (@BranchId IS NULL OR t.BranchId = @BranchId)
      AND t.ReversalOfTransactionId IS NULL
      AND NOT EXISTS (SELECT 1 FROM dbo.Acc_LedgerTransaction r WHERE r.ReversalOfTransactionId = t.TransactionId AND r.IsActive = 1);

    -- cash lines with their source
    DECLARE @cash TABLE (TransactionId BIGINT, LedgerId INT, Dr DECIMAL(18,2), Cr DECIMAL(18,2), InPeriod BIT, CreatedBy INT, Src VARCHAR(10));
    INSERT INTO @cash
    SELECT d.TransactionId, d.LedgerId, d.DebitAmount, d.CreditAmount, t.InPeriod, t.CreatedBy,
           CASE
               WHEN t.ReferenceType = 'PETTY_FLOAT'                                         THEN 'PETTY'
               WHEN t.ReferenceType LIKE '%REFUND%' OR t.ReferenceType IN ('PH_SRET')       THEN 'REFUND'
               WHEN t.ReferenceType LIKE 'OPD[_]%'                                          THEN 'OPD'
               WHEN t.ReferenceType LIKE 'LAB[_]%' OR t.ReferenceType LIKE 'B2B[_]%'        THEN 'LAB'
               WHEN t.ReferenceType LIKE 'IPD[_]%'                                          THEN 'IPD'
               WHEN t.ReferenceType IN ('PH_RECEIPT', 'PH_SALE')                            THEN 'PHARMACY'
               ELSE 'OTHER'
           END
    FROM dbo.Acc_LedgerTransactionDetail d
    INNER JOIN @tx t ON t.TransactionId = d.TransactionId
    INNER JOIN dbo.Acc_LedgerMaster l ON l.LedgerId = d.LedgerId AND l.LedgerType = 'CASH';

    -- RS1: the book (company-wide ledger openings count only for all branches, as the Cash Book)
    DECLARE @open DECIMAL(18,2) =
        CASE WHEN @BranchId IS NULL THEN ISNULL((SELECT SUM(CASE WHEN OpeningBalanceType = 'Cr' THEN -OpeningBalance ELSE OpeningBalance END)
                                                 FROM dbo.Acc_LedgerMaster WHERE LedgerType = 'CASH'), 0) ELSE 0 END
        + ISNULL((SELECT SUM(Dr - Cr) FROM @cash WHERE InPeriod = 0), 0);
    SELECT @open AS BookOpening,
           ISNULL((SELECT SUM(Dr) FROM @cash WHERE InPeriod = 1), 0) AS PeriodDebit,
           ISNULL((SELECT SUM(Cr) FROM @cash WHERE InPeriod = 1), 0) AS PeriodCredit,
           @open + ISNULL((SELECT SUM(Dr - Cr) FROM @cash WHERE InPeriod = 1), 0) AS BookClosing;

    -- RS2: per user
    SELECT c.CreatedBy AS PersonId,
           ISNULL(ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username), N'(not recorded)') AS PersonName,
           CAST(0 AS DECIMAL(18,2)) AS Opening,
           SUM(CASE WHEN c.Src = 'OPD'      THEN c.Dr - c.Cr ELSE 0 END) AS Opd,
           SUM(CASE WHEN c.Src = 'LAB'      THEN c.Dr - c.Cr ELSE 0 END) AS Lab,
           SUM(CASE WHEN c.Src = 'IPD'      THEN c.Dr - c.Cr ELSE 0 END) AS Ipd,
           SUM(CASE WHEN c.Src = 'PHARMACY' THEN c.Dr - c.Cr ELSE 0 END) AS Pharmacy,
           SUM(CASE WHEN c.Src = 'REFUND'   THEN c.Cr - c.Dr ELSE 0 END) AS Refunds,
           SUM(CASE WHEN c.Src = 'PETTY'    THEN c.Cr ELSE 0 END)        AS ToPetty,
           SUM(CASE WHEN c.Src = 'PETTY'    THEN c.Dr ELSE 0 END)        AS FromPetty,
           SUM(CASE WHEN c.Src = 'OTHER'    THEN c.Dr - c.Cr ELSE 0 END) AS Other,
           SUM(c.Dr - c.Cr)                                              AS Closing
    FROM @cash c
    LEFT JOIN dbo.Users u ON u.Id = c.CreatedBy
    WHERE c.InPeriod = 1 AND (@UserId IS NULL OR c.CreatedBy = @UserId)
    GROUP BY c.CreatedBy, u.FullName, u.Username
    ORDER BY PersonName;

    -- RS3: petty cash counters (their PETTY ledger)
    SELECT pc.CounterId, pc.CounterName, b.BranchName,
           ISNULL(ISNULL(NULLIF(LTRIM(RTRIM(cu.FullName)), ''), cu.Username), N'') AS Custodian,
           CAST(pc.FloatAmount AS DECIMAL(18,2)) AS FloatAmount,
           ISNULL(x.Opening, 0) AS Opening, ISNULL(x.Issued, 0) AS Issued, ISNULL(x.Expenses, 0) AS Expenses,
           ISNULL(x.Returned, 0) AS Returned, ISNULL(x.ShortExcess, 0) AS ShortExcess, ISNULL(x.Other, 0) AS Other,
           ISNULL(x.Opening, 0) + ISNULL(x.Issued, 0) - ISNULL(x.Expenses, 0) - ISNULL(x.Returned, 0) + ISNULL(x.ShortExcess, 0) + ISNULL(x.Other, 0) AS Closing
    FROM dbo.Acc_PettyCashCounter pc
    LEFT JOIN dbo.Branchmaster b ON b.BranchID = pc.BranchId
    LEFT JOIN dbo.Users cu ON cu.Id = pc.CustodianUserId
    OUTER APPLY (
        SELECT SUM(CASE WHEN t.InPeriod = 0 THEN d.DebitAmount - d.CreditAmount ELSE 0 END) AS Opening,
               SUM(CASE WHEN t.InPeriod = 1 AND t.ReferenceType = 'PETTY_FLOAT' THEN d.DebitAmount ELSE 0 END) AS Issued,
               SUM(CASE WHEN t.InPeriod = 1 AND t.ReferenceType = 'PETTY_EXP'   THEN d.CreditAmount - d.DebitAmount ELSE 0 END) AS Expenses,
               SUM(CASE WHEN t.InPeriod = 1 AND t.ReferenceType = 'PETTY_FLOAT' THEN d.CreditAmount ELSE 0 END) AS Returned,
               SUM(CASE WHEN t.InPeriod = 1 AND t.ReferenceType = 'PETTY_CLOSE' THEN d.DebitAmount - d.CreditAmount ELSE 0 END) AS ShortExcess,
               SUM(CASE WHEN t.InPeriod = 1 AND ISNULL(t.ReferenceType, '') NOT IN ('PETTY_FLOAT', 'PETTY_EXP', 'PETTY_CLOSE') THEN d.DebitAmount - d.CreditAmount ELSE 0 END) AS Other
        FROM dbo.Acc_LedgerTransactionDetail d
        INNER JOIN @tx t ON t.TransactionId = d.TransactionId AND t.BranchId = pc.BranchId
        WHERE d.LedgerId = pc.LedgerId) x
    WHERE ISNULL(pc.CompanyId, 1) = @CompanyId AND (@BranchId IS NULL OR pc.BranchId = @BranchId)
      AND (pc.IsActive = 1 OR x.Opening <> 0 OR x.Issued <> 0 OR x.Returned <> 0)
    ORDER BY b.BranchName, pc.CounterName;

    -- RS4: details
    SELECT t.TransactionId, t.TransactionDate, t.VoucherNo, v.VoucherTypeName, c.Src AS Source, t.ReferenceType, l.LedgerName,
           c.Dr AS DebitAmount, c.Cr AS CreditAmount, t.Narration, b.BranchName, c.CreatedBy AS PersonId,
           ISNULL(ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username), N'(not recorded)') AS PersonName
    FROM @cash c
    INNER JOIN @tx t ON t.TransactionId = c.TransactionId
    INNER JOIN dbo.Acc_LedgerMaster l ON l.LedgerId = c.LedgerId
    LEFT JOIN dbo.Acc_VoucherType v ON v.VoucherTypeId = t.VoucherTypeId
    LEFT JOIN dbo.Branchmaster b ON b.BranchID = t.BranchId
    LEFT JOIN dbo.Users u ON u.Id = c.CreatedBy
    WHERE c.InPeriod = 1 AND (@UserId IS NULL OR c.CreatedBy = @UserId)
    ORDER BY PersonName, t.TransactionDate, t.TransactionId;
END
GO

PRINT 'Script 2600 applied: usp_AccRpt_CashierStatement (Cashier Cash Statement, Counter cash panel).';
