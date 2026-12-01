-- ====================================================================================================
-- Script: 2583_accounts_money_ledger_no_negative.sql
-- Description: A voucher may not pay out more than a cash or bank ledger holds.
--   When a manual voucher (Payment, Contra...) or a petty cash float issue / replenishment CREDITS a cash or bank
--   ledger, the balance of that ledger for the voucher's branch, at the end of the voucher date, must stay at zero or
--   above: "Cash Account has only ₹500.00 at Head Office on 30-Nov-2026: this entry pays out ₹2,000.00."
--   Debits, and credits to any other ledger (income, payables, capital...), are not restricted.
--   Two company settings in Accounts Settings, both OFF (0) by default = the check is on:
--     AllowCashBelowZero  - 1: a cash ledger may go below zero
--     AllowBankBelowZero  - 1: a bank ledger may go below zero (an overdraft facility)
--   The balance counts the ledger's opening balance (Ledgers screen) and every entry of the branch up to that date,
--   the Opening Balance voucher included. Billing (receipts, refunds) is not checked: only the Accounts screens.
--   1. Acc_Settings.AllowCashBelowZero / AllowBankBelowZero BIT NOT NULL DEFAULT 0.
--   2. usp_Acc_CheckMoneyBalance (the check) and usp_Acc_Settings_Save (saves the two settings).
--   3. usp_Acc_Voucher_Post (a manual voucher, on save or on approval) and usp_Acc_PettyCash_Float (issue /
--      replenishment) call the check, patched in place.
-- Needs scripts 2244 and 2582. Safe to re-run.
-- ====================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.Acc_Settings', 'AllowCashBelowZero') IS NULL
    ALTER TABLE dbo.Acc_Settings ADD AllowCashBelowZero BIT NOT NULL CONSTRAINT DF_Acc_Settings_CashBelowZero DEFAULT 0;
IF COL_LENGTH('dbo.Acc_Settings', 'AllowBankBelowZero') IS NULL
    ALTER TABLE dbo.Acc_Settings ADD AllowBankBelowZero BIT NOT NULL CONSTRAINT DF_Acc_Settings_BankBelowZero DEFAULT 0;
GO
IF NOT EXISTS (SELECT 1 FROM sys.extended_properties WHERE major_id = OBJECT_ID('dbo.Acc_Settings') AND name = 'MS_Description'
               AND minor_id = COLUMNPROPERTY(OBJECT_ID('dbo.Acc_Settings'), 'AllowCashBelowZero', 'ColumnId'))
    EXEC sys.sp_addextendedproperty @name = N'MS_Description',
         @value = N'1 = a voucher or float entry may take a cash ledger below zero; 0 (default) = refused when the cash ledger of the branch would go negative.',
         @level0type = N'SCHEMA', @level0name = N'dbo', @level1type = N'TABLE', @level1name = N'Acc_Settings', @level2type = N'COLUMN', @level2name = N'AllowCashBelowZero';
IF NOT EXISTS (SELECT 1 FROM sys.extended_properties WHERE major_id = OBJECT_ID('dbo.Acc_Settings') AND name = 'MS_Description'
               AND minor_id = COLUMNPROPERTY(OBJECT_ID('dbo.Acc_Settings'), 'AllowBankBelowZero', 'ColumnId'))
    EXEC sys.sp_addextendedproperty @name = N'MS_Description',
         @value = N'1 = a voucher or float entry may take a bank ledger below zero (overdraft); 0 (default) = refused when the bank ledger of the branch would go negative.',
         @level0type = N'SCHEMA', @level0name = N'dbo', @level1type = N'TABLE', @level1name = N'Acc_Settings', @level2type = N'COLUMN', @level2name = N'AllowBankBelowZero';
GO

-- @LinesJson = [{"LedgerId":1,"Dr":0,"Cr":2000}, ...] - the lines about to be posted for @BranchId on @Date.
CREATE OR ALTER PROCEDURE dbo.usp_Acc_CheckMoneyBalance
    @CompanyId INT,
    @BranchId  INT,
    @Date      DATE,
    @LinesJson NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @cashOk BIT = 0, @bankOk BIT = 0;
    SELECT @cashOk = AllowCashBelowZero, @bankOk = AllowBankBelowZero FROM dbo.Acc_Settings WHERE CompanyId = @CompanyId;
    IF @cashOk = 1 AND @bankOk = 1 RETURN;

    DECLARE @upTo DATETIME = DATEADD(DAY, 1, CAST(@Date AS DATETIME));
    DECLARE @name NVARCHAR(200), @have DECIMAL(18,2), @out DECIMAL(18,2), @branch NVARCHAR(100), @msg NVARCHAR(400);

    -- the cash / bank ledgers this entry takes money out of, net of any money it puts back into the same ledger
    ;WITH pay AS (
        SELECT x.LedgerId, SUM(ISNULL(x.Cr, 0) - ISNULL(x.Dr, 0)) AS NetOut
        FROM OPENJSON(@LinesJson) WITH (LedgerId INT '$.LedgerId', Dr DECIMAL(18,2) '$.Dr', Cr DECIMAL(18,2) '$.Cr') x
        GROUP BY x.LedgerId)
    SELECT TOP 1 @name = l.LedgerName, @out = p.NetOut, @have = b.Balance
    FROM pay p
    JOIN dbo.Acc_LedgerMaster l ON l.LedgerId = p.LedgerId
    CROSS APPLY (SELECT CAST(CASE WHEN l.OpeningBalanceType = 'Cr' THEN -l.OpeningBalance ELSE l.OpeningBalance END
                            + ISNULL((SELECT SUM(d.DebitAmount - d.CreditAmount)
                                      FROM dbo.Acc_LedgerTransactionDetail d
                                      JOIN dbo.Acc_LedgerTransaction t ON t.TransactionId = d.TransactionId
                                      WHERE d.LedgerId = l.LedgerId AND t.IsActive = 1 AND t.BranchId = @BranchId AND t.TransactionDate < @upTo), 0)
                         AS DECIMAL(18,2)) AS Balance) b
    WHERE p.NetOut > 0
      AND ((l.LedgerType = 'CASH' AND @cashOk = 0) OR (l.LedgerType = 'BANK' AND @bankOk = 0))
      AND b.Balance - p.NetOut < 0
    ORDER BY l.LedgerName;

    IF @name IS NOT NULL
    BEGIN
        SELECT @branch = BranchName FROM dbo.Branchmaster WHERE BranchID = @BranchId;
        SET @msg = CONCAT(@name, N' has only ₹', FORMAT(CASE WHEN @have < 0 THEN 0 ELSE @have END, 'N2', 'en-IN'),
                          CASE WHEN @have < 0 THEN CONCAT(N' (it is already ₹', FORMAT(-@have, 'N2', 'en-IN'), ' below zero)') ELSE '' END,
                          ' at ', ISNULL(@branch, 'this branch'), ' on ', FORMAT(@Date, 'dd-MMM-yyyy'),
                          N': this entry pays out ₹', FORMAT(@out, 'N2', 'en-IN'), '.');
        THROW 53158, @msg, 1;
    END
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Acc_Settings_Save
    @CompanyId                 INT,
    @PettyApprovalRequired     BIT,
    @PettyAutoApproveLimit     DECIMAL(18,2),
    @PettyMaxPerVoucher        DECIMAL(18,2),
    @AllowPettyOverdraw        BIT,
    @AllowSelfApproval         BIT,
    @VoucherApprovalRequired   BIT,
    @BackDateDays              INT,
    @FinancialYearStartMonth   TINYINT,
    @PettyGstInputCredit       BIT = 0,
    @PettyDailyClosingRequired BIT = 0,
    @AllowCashBelowZero        BIT = 0,
    @AllowBankBelowZero        BIT = 0,
    @UserId                    INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @PettyAutoApproveLimit < 0 THROW 53090, 'Auto-approve limit cannot be negative.', 1;
    IF @PettyMaxPerVoucher <= 0 THROW 53091, 'Maximum per petty voucher must be greater than zero.', 1;
    IF @PettyAutoApproveLimit > @PettyMaxPerVoucher THROW 53092, 'Auto-approve limit cannot be more than the maximum per voucher.', 1;
    IF @BackDateDays < 0 OR @BackDateDays > 365 THROW 53093, 'Back-date days must be between 0 and 365.', 1;
    IF @FinancialYearStartMonth NOT BETWEEN 1 AND 12 THROW 53094, 'Financial year start month must be 1 to 12.', 1;

    UPDATE dbo.Acc_Settings SET PettyApprovalRequired = @PettyApprovalRequired, PettyAutoApproveLimit = @PettyAutoApproveLimit, PettyMaxPerVoucher = @PettyMaxPerVoucher,
           AllowPettyOverdraw = @AllowPettyOverdraw, AllowSelfApproval = @AllowSelfApproval, VoucherApprovalRequired = @VoucherApprovalRequired,
           BackDateDays = @BackDateDays, FinancialYearStartMonth = @FinancialYearStartMonth, PettyGstInputCredit = @PettyGstInputCredit,
           PettyDailyClosingRequired = @PettyDailyClosingRequired, AllowCashBelowZero = @AllowCashBelowZero, AllowBankBelowZero = @AllowBankBelowZero,
           ModifiedBy = @UserId, ModifiedDate = GETDATE()
    WHERE CompanyId = @CompanyId;
    IF @@ROWCOUNT = 0
        INSERT INTO dbo.Acc_Settings (CompanyId, PettyApprovalRequired, PettyAutoApproveLimit, PettyMaxPerVoucher, AllowPettyOverdraw, AllowSelfApproval,
                                      VoucherApprovalRequired, BackDateDays, FinancialYearStartMonth, PettyGstInputCredit, PettyDailyClosingRequired,
                                      AllowCashBelowZero, AllowBankBelowZero, ModifiedBy, ModifiedDate)
        VALUES (@CompanyId, @PettyApprovalRequired, @PettyAutoApproveLimit, @PettyMaxPerVoucher, @AllowPettyOverdraw, @AllowSelfApproval,
                @VoucherApprovalRequired, @BackDateDays, @FinancialYearStartMonth, @PettyGstInputCredit, @PettyDailyClosingRequired,
                @AllowCashBelowZero, @AllowBankBelowZero, @UserId, GETDATE());
END
GO

-- the check goes into the two procedures that pay money out of a cash / bank ledger from the Accounts screens
DECLARE @sql NVARCHAR(MAX), @anchor NVARCHAR(400), @call NVARCHAR(400), @p INT, @c INT;

-- a manual voucher: just before it is posted (on save, or on approval when vouchers need approval)
SET @sql = OBJECT_DEFINITION(OBJECT_ID('dbo.usp_Acc_Voucher_Post'));
IF @sql IS NULL THROW 53159, 'usp_Acc_Voucher_Post not found: run script 2244 first.', 1;
IF CHARINDEX(N'usp_Acc_CheckMoneyBalance', @sql) = 0
BEGIN
    SET @anchor = N'SET @when = CASE WHEN @date = CAST(GETDATE() AS DATE) THEN GETDATE() ELSE CAST(@date AS DATETIME) END;';
    IF CHARINDEX(@anchor, @sql) = 0 THROW 53160, 'usp_Acc_Voucher_Post has changed: the balance check could not be placed.', 1;
    SET @call = NCHAR(13) + NCHAR(10) + N'    EXEC dbo.usp_Acc_CheckMoneyBalance @CompanyId = @co, @BranchId = @br, @Date = @date, @LinesJson = @lines;';
    SET @sql = REPLACE(@sql, @anchor, @anchor + @call);
    -- the stored text starts "CREATE   PROCEDURE" (SQL Server keeps CREATE OR ALTER that way): run it as ALTER
    SET @p = CHARINDEX(N'PROCEDURE dbo.usp_Acc_Voucher_Post', @sql);
    SET @c = @p - 20 + CHARINDEX(N'CREATE', SUBSTRING(@sql, @p - 20, 20)) - 1;
    IF @p = 0 OR @c < @p - 20 THROW 53160, 'usp_Acc_Voucher_Post: its CREATE statement was not found.', 1;
    SET @sql = STUFF(@sql, @c, @p - @c, N'ALTER ');
    EXEC sys.sp_executesql @sql;
END

-- a float issue / replenishment takes the money out of the chosen cash or bank ledger (a return puts it back: not checked)
SET @sql = OBJECT_DEFINITION(OBJECT_ID('dbo.usp_Acc_PettyCash_Float'));
IF @sql IS NULL THROW 53159, 'usp_Acc_PettyCash_Float not found: run script 2244 first.', 1;
IF CHARINDEX(N'usp_Acc_CheckMoneyBalance', @sql) = 0
BEGIN
    SET @anchor = N'INSERT INTO dbo.Acc_PettyCashFloat (CounterId, Kind, TxnDate, Amount, SourceLedgerId, ReferenceNo, Remarks, CreatedBy)';
    IF CHARINDEX(@anchor, @sql) = 0 THROW 53160, 'usp_Acc_PettyCash_Float has changed: the balance check could not be placed.', 1;
    SET @call = N'IF @Kind <> ''RETURN'' EXEC dbo.usp_Acc_CheckMoneyBalance @CompanyId = @co, @BranchId = @br, @Date = @TxnDate, @LinesJson = @lines;'
                + NCHAR(13) + NCHAR(10) + N'        ';
    SET @sql = REPLACE(@sql, @anchor, @call + @anchor);
    SET @p = CHARINDEX(N'PROCEDURE dbo.usp_Acc_PettyCash_Float', @sql);
    SET @c = @p - 20 + CHARINDEX(N'CREATE', SUBSTRING(@sql, @p - 20, 20)) - 1;
    IF @p = 0 OR @c < @p - 20 THROW 53160, 'usp_Acc_PettyCash_Float: its CREATE statement was not found.', 1;
    SET @sql = STUFF(@sql, @c, @p - @c, N'ALTER ');
    EXEC sys.sp_executesql @sql;
END
GO

PRINT 'Script 2583 applied: cash and bank ledgers cannot be paid below zero from the Accounts screens (two settings, default off).';
GO
