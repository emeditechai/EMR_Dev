-- ====================================================================================================
-- Script: 2582_accounts_petty_daily_closing_setting.sql
-- Description: Accounts Settings > "Daily closing required" for petty cash - an optional parameter, OFF (0) by default.
--   Off: closing a counter for the day is optional, as before.
--   On : an entry dated D on a counter (petty expense, float issue / replenishment / return) is refused while an
--        EARLIER day with entries on that counter (expense waiting or approved, float movement) is still not closed:
--        "Daily closing is required: close this counter for dd-MMM-yyyy before entering for a later date."
--   In both cases, once a counter is closed for a date nothing can be entered for that date or an earlier one
--   (already enforced by the existing procedures, unchanged here).
--   Approval stays as configured (Approval required / auto-approve limit); this setting does not change it.
--   1. Acc_Settings.PettyDailyClosingRequired BIT NOT NULL DEFAULT 0 (existing rows stay 0).
--   2. usp_Acc_CheckPettyDailyClosing (the check) and usp_Acc_Settings_Save (saves the new column).
--   3. usp_Acc_PettyExpense_Save and usp_Acc_PettyCash_Float call the check, patched in place.
-- Needs script 2244. Safe to re-run.
-- ====================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.Acc_Settings', 'PettyDailyClosingRequired') IS NULL
    ALTER TABLE dbo.Acc_Settings ADD PettyDailyClosingRequired BIT NOT NULL CONSTRAINT DF_Acc_Settings_DailyClosing DEFAULT 0;
GO
IF NOT EXISTS (SELECT 1 FROM sys.extended_properties WHERE major_id = OBJECT_ID('dbo.Acc_Settings') AND name = 'MS_Description'
               AND minor_id = COLUMNPROPERTY(OBJECT_ID('dbo.Acc_Settings'), 'PettyDailyClosingRequired', 'ColumnId'))
    EXEC sys.sp_addextendedproperty @name = N'MS_Description',
         @value = N'1 = a petty cash counter must be closed for every earlier day with entries before anything is entered on it for a later day; 0 (default) = closing is optional.',
         @level0type = N'SCHEMA', @level0name = N'dbo', @level1type = N'TABLE', @level1name = N'Acc_Settings', @level2type = N'COLUMN', @level2name = N'PettyDailyClosingRequired';
GO

CREATE OR ALTER PROCEDURE dbo.usp_Acc_CheckPettyDailyClosing
    @CompanyId INT,
    @CounterId INT,
    @Date      DATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.Acc_Settings WHERE CompanyId = @CompanyId AND PettyDailyClosingRequired = 1) RETURN;

    -- a closing locks its own date and every earlier one, so only entries after the last closing can be unclosed
    DECLARE @lastClosed DATE = (SELECT MAX(ClosingDate) FROM dbo.Acc_PettyCashClosing WHERE CounterId = @CounterId);
    DECLARE @open DATE, @msg NVARCHAR(300);
    SELECT @open = MIN(x.d) FROM (
        SELECT ExpenseDate AS d FROM dbo.Acc_PettyExpense
        WHERE CounterId = @CounterId AND Status IN ('S', 'A') AND ExpenseDate < @Date AND (@lastClosed IS NULL OR ExpenseDate > @lastClosed)
        UNION ALL
        SELECT TxnDate FROM dbo.Acc_PettyCashFloat
        WHERE CounterId = @CounterId AND TxnDate < @Date AND (@lastClosed IS NULL OR TxnDate > @lastClosed)) x;
    IF @open IS NOT NULL
    BEGIN
        SET @msg = CONCAT('Daily closing is required: close this counter for ', FORMAT(@open, 'dd-MMM-yyyy'), ' before entering for a later date.');
        THROW 53147, @msg, 1;
    END
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Acc_Settings_Save
    @CompanyId                INT,
    @PettyApprovalRequired    BIT,
    @PettyAutoApproveLimit    DECIMAL(18,2),
    @PettyMaxPerVoucher       DECIMAL(18,2),
    @AllowPettyOverdraw       BIT,
    @AllowSelfApproval        BIT,
    @VoucherApprovalRequired  BIT,
    @BackDateDays             INT,
    @FinancialYearStartMonth  TINYINT,
    @PettyGstInputCredit      BIT = 0,
    @PettyDailyClosingRequired BIT = 0,
    @UserId                   INT = NULL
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
           PettyDailyClosingRequired = @PettyDailyClosingRequired, ModifiedBy = @UserId, ModifiedDate = GETDATE()
    WHERE CompanyId = @CompanyId;
    IF @@ROWCOUNT = 0
        INSERT INTO dbo.Acc_Settings (CompanyId, PettyApprovalRequired, PettyAutoApproveLimit, PettyMaxPerVoucher, AllowPettyOverdraw, AllowSelfApproval,
                                      VoucherApprovalRequired, BackDateDays, FinancialYearStartMonth, PettyGstInputCredit, PettyDailyClosingRequired, ModifiedBy, ModifiedDate)
        VALUES (@CompanyId, @PettyApprovalRequired, @PettyAutoApproveLimit, @PettyMaxPerVoucher, @AllowPettyOverdraw, @AllowSelfApproval,
                @VoucherApprovalRequired, @BackDateDays, @FinancialYearStartMonth, @PettyGstInputCredit, @PettyDailyClosingRequired, @UserId, GETDATE());
END
GO

-- the two entry procedures call the check just before their "already closed for that date" test
DECLARE @sql NVARCHAR(MAX), @anchor NVARCHAR(400), @call NVARCHAR(400), @p INT, @c INT;
SET @sql = OBJECT_DEFINITION(OBJECT_ID('dbo.usp_Acc_PettyCash_Float'));
IF @sql IS NULL THROW 53148, 'usp_Acc_PettyCash_Float not found: run script 2244 first.', 1;
IF CHARINDEX(N'usp_Acc_CheckPettyDailyClosing', @sql) = 0
BEGIN
    SET @anchor = N'IF EXISTS (SELECT 1 FROM dbo.Acc_PettyCashClosing WHERE CounterId = @CounterId AND ClosingDate >= @TxnDate)';
    IF CHARINDEX(@anchor, @sql) = 0 THROW 53149, 'usp_Acc_PettyCash_Float has changed: the closing check could not be placed.', 1;
    SET @call = N'EXEC dbo.usp_Acc_CheckPettyDailyClosing @CompanyId = @co, @CounterId = @CounterId, @Date = @TxnDate;' + NCHAR(13) + NCHAR(10) + N'    ';
    SET @sql = REPLACE(@sql, @anchor, @call + @anchor);
    -- the stored text starts "CREATE   PROCEDURE" (SQL Server keeps CREATE OR ALTER that way): run it as ALTER
    SET @p = CHARINDEX(N'PROCEDURE dbo.usp_Acc_PettyCash_Float', @sql);
    SET @c = @p - 20 + CHARINDEX(N'CREATE', SUBSTRING(@sql, @p - 20, 20)) - 1;
    IF @p = 0 OR @c < @p - 20 THROW 53149, 'usp_Acc_PettyCash_Float: its CREATE statement was not found.', 1;
    SET @sql = STUFF(@sql, @c, @p - @c, N'ALTER ');
    EXEC sys.sp_executesql @sql;
END

SET @sql = OBJECT_DEFINITION(OBJECT_ID('dbo.usp_Acc_PettyExpense_Save'));
IF @sql IS NULL THROW 53148, 'usp_Acc_PettyExpense_Save not found: run script 2244 first.', 1;
IF CHARINDEX(N'usp_Acc_CheckPettyDailyClosing', @sql) = 0
BEGIN
    SET @anchor = N'IF EXISTS (SELECT 1 FROM dbo.Acc_PettyCashClosing WHERE CounterId = @CounterId AND ClosingDate >= @ExpenseDate)';
    IF CHARINDEX(@anchor, @sql) = 0 THROW 53149, 'usp_Acc_PettyExpense_Save has changed: the closing check could not be placed.', 1;
    SET @call = N'EXEC dbo.usp_Acc_CheckPettyDailyClosing @CompanyId = @CompanyId, @CounterId = @CounterId, @Date = @ExpenseDate;' + NCHAR(13) + NCHAR(10) + N'    ';
    SET @sql = REPLACE(@sql, @anchor, @call + @anchor);
    -- the stored text starts "CREATE   PROCEDURE" (SQL Server keeps CREATE OR ALTER that way): run it as ALTER
    SET @p = CHARINDEX(N'PROCEDURE dbo.usp_Acc_PettyExpense_Save', @sql);
    SET @c = @p - 20 + CHARINDEX(N'CREATE', SUBSTRING(@sql, @p - 20, 20)) - 1;
    IF @p = 0 OR @c < @p - 20 THROW 53149, 'usp_Acc_PettyExpense_Save: its CREATE statement was not found.', 1;
    SET @sql = STUFF(@sql, @c, @p - @c, N'ALTER ');
    EXEC sys.sp_executesql @sql;
END
GO

PRINT 'Script 2582 applied: petty cash daily closing is an optional Accounts Setting (default off).';
GO
