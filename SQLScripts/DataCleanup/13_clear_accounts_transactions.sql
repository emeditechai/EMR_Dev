-- ============================================================================
-- DataCleanup / 13_clear_accounts_transactions.sql
-- Company-wise clean-up of the Accounts transactions only
-- ----------------------------------------------------------------------------
--   For the chosen company and all its branches:
--     Accounts menu   petty expenses (with bill scans), petty cash floats issued / replenished / returned,
--                     petty cash closings, Voucher Entry (manual payment / receipt / contra / journal vouchers, bill scans)
--     Day Closing     OPD / LAB / Pharmacy cash day closings (count, hand-over, verification, petty floats taken)
--     Counters        the petty cash counters themselves and each counter's own "Petty Cash - ..." ledger
--                     (set @RemoveCounters = 0 to keep the counters)
--     Openings        the ledger Opening Balances voucher (Accounts > Opening Balances); each fund's opening balance
--                     (set to 0) and its top-ups (Utility > Accounts > Fund Master)
--     their ledger vouchers (day closing difference, petty expense / float / closing, manual vouchers, opening balances,
--     fund opening, fund top-up); voucher numbers of a type and year with no voucher left restart from 1.
--
--   KEPT: every voucher posted by OPD / LAB / Pharmacy / IPD / Membership / Quality bills and doctor settlements (the books
--   keep matching the bills that remain); fund payouts of doctor settlements (a fund's balance becomes what they leave -
--   put money back with Fund Master > Top-up); all other masters: ledgers and groups, expense heads, payees,
--   funds and banks, payment-mode ledgers, accounts settings; books locked up to a date (reported).
--   IPD day closings are IPD transactions: clear them with 12_clear_ipd_transactions.sql.
--
--   HOW TO RUN
--     1. Select the database, and run 00_install_cleanup_procedures.sql (it installs / updates the procedures).
--     2. Set @CompanyId below and run this script as it is (@Execute = 0): a DRY RUN. Every delete is performed and
--        then rolled back; the result grid lists each table and how many rows WOULD go.
--     3. Take a full database backup.
--     4. Set @Execute = 1 and @Confirm = 'CLEAR <database name>' (for example 'CLEAR EMR_Live') and run again.
--     5. Remove the files listed in the last grid (bill scans) from the server's App_Data/accounts folder, if any.
--   Any error rolls the whole run back: either everything listed is cleared, or nothing is.
-- ============================================================================
SET NOCOUNT ON;

DECLARE @CompanyId INT           = NULL;   -- required: Company Master > CompanyId
DECLARE @RemoveCounters BIT      = 1;      -- 1 = also delete the petty cash counters (and their own ledgers)

DECLARE @Execute BIT             = 0;      -- 0 = dry run (nothing is changed)   1 = delete for real
DECLARE @Confirm NVARCHAR(200)   = N'';    -- with @Execute = 1: 'CLEAR ' + the database name

IF @CompanyId IS NULL THROW 50131, 'Set @CompanyId: this script clears the Accounts transactions of one company.', 1;
IF NOT EXISTS (SELECT 1 FROM dbo.CompanyMaster WHERE CompanyId = @CompanyId) THROW 50132, 'No company with this @CompanyId.', 1;
IF OBJECT_ID('cleanup.usp_ClearPettyCounters', 'P') IS NULL
    THROW 50133, 'Run 00_install_cleanup_procedures.sql first (this script needs its 2026-11-30 version).', 1;

-- before: what the company has now
SELECT 'Before' AS [When], b.BranchName,
       (SELECT COUNT(*) FROM dbo.Acc_PettyCashCounter x WHERE x.BranchId = b.BranchID) AS PettyCounters,
       (SELECT COUNT(*) FROM dbo.Acc_PettyExpense x WHERE x.BranchId = b.BranchID) AS PettyExpenses,
       (SELECT COUNT(*) FROM dbo.Acc_PettyCashFloat x INNER JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = x.CounterId WHERE c.BranchId = b.BranchID) AS PettyFloats,
       (SELECT COUNT(*) FROM dbo.Acc_PettyCashClosing x INNER JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = x.CounterId WHERE c.BranchId = b.BranchID) AS PettyClosings,
       (SELECT COUNT(*) FROM dbo.Acc_Voucher x WHERE x.BranchId = b.BranchID) AS ManualVouchers,
       (SELECT COUNT(*) FROM dbo.CashClosing x WHERE x.BranchId = b.BranchID) AS DayClosings,
       (SELECT COUNT(*) FROM dbo.Acc_LedgerTransaction x WHERE x.BranchId = b.BranchID) AS LedgerVouchers
FROM dbo.BranchMaster b WHERE b.CompanyId = @CompanyId ORDER BY b.BranchName;
SELECT 'Before' AS [When], f.FundName, f.OpeningBalance, f.CurrentBalance,
       (SELECT COUNT(*) FROM dbo.FundTransaction x WHERE x.FundId = f.FundId) AS Movements
FROM dbo.Fund f WHERE f.CompanyId = @CompanyId ORDER BY f.FundName;

DECLARE @Areas NVARCHAR(100) = N'ACCOUNTS,ACC_OPENINGS' + CASE WHEN @RemoveCounters = 1 THEN N',ACC_COUNTERS' ELSE N'' END;
EXEC cleanup.usp_Run @Areas = @Areas, @CompanyId = @CompanyId, @Execute = @Execute, @Confirm = @Confirm;

-- after: on a dry run this shows the data as it still is (everything was rolled back)
SELECT CASE WHEN @Execute = 1 THEN 'After' ELSE 'After (dry run: unchanged)' END AS [When], b.BranchName,
       (SELECT COUNT(*) FROM dbo.Acc_PettyCashCounter x WHERE x.BranchId = b.BranchID) AS PettyCounters,
       (SELECT COUNT(*) FROM dbo.Acc_PettyExpense x WHERE x.BranchId = b.BranchID) AS PettyExpenses,
       (SELECT COUNT(*) FROM dbo.Acc_Voucher x WHERE x.BranchId = b.BranchID) AS ManualVouchers,
       (SELECT COUNT(*) FROM dbo.CashClosing x WHERE x.BranchId = b.BranchID) AS DayClosings,
       (SELECT COUNT(*) FROM dbo.Acc_LedgerTransaction x WHERE x.BranchId = b.BranchID) AS LedgerVouchers
FROM dbo.BranchMaster b WHERE b.CompanyId = @CompanyId ORDER BY b.BranchName;
SELECT CASE WHEN @Execute = 1 THEN 'After' ELSE 'After (dry run: unchanged)' END AS [When], f.FundName, f.OpeningBalance, f.CurrentBalance
FROM dbo.Fund f WHERE f.CompanyId = @CompanyId ORDER BY f.FundName;
