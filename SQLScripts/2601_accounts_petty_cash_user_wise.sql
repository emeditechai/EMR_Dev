-- ====================================================================================================
-- Migration: 2601_accounts_petty_cash_user_wise.sql
-- Accounts Settings > Petty Expense: "Petty cash without counters (user-wise)" - Acc_Settings.PettyCashNoCounter, default 0.
--   Off (0): nothing changes - counters, float, replenishment, closing and voucher posting as before.
--   On  (1): a new petty expense is entered on the same Petty Expense screen into the same tables, but
--            - with no counter (Acc_PettyExpense.CounterId NULL, IsUserMode = 1), for the user's branch;
--            - no counter balance, closing or replenishment checks;
--            - on approval (or auto-approval) it is posted as a PCV voucher in the name of the user who entered it:
--              Dr expense head(s) / GST Input Credit, Cr the Cash payment-mode ledger (Cash Account) - so the user's cash goes down.
--            The entry screen shows the user's own cash of the day (usp_Acc_PettyUserCash): cash collected from OPD, LAB,
--            Pharmacy (and IPD) from the ledger, refunds, and the user-wise expenses entered.
--   An expense keeps the mode it was entered in; cancelling an approved one reverses its voucher, as before.
--   The cashier / collection registers join the counter, so they are unchanged.
--   Safe to re-run.
-- ====================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.Acc_Settings', 'PettyCashNoCounter') IS NULL
    ALTER TABLE dbo.Acc_Settings ADD PettyCashNoCounter BIT NOT NULL CONSTRAINT DF_Acc_Settings_PettyNoCounter DEFAULT 0;
GO
IF COL_LENGTH('dbo.Acc_PettyExpense', 'IsUserMode') IS NULL
    ALTER TABLE dbo.Acc_PettyExpense ADD IsUserMode BIT NOT NULL CONSTRAINT DF_Acc_PettyExpense_UserMode DEFAULT 0;
GO
-- CounterId optional (a user-wise expense has none); the index on it is rebuilt around the change
IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.Acc_PettyExpense') AND name = 'CounterId' AND is_nullable = 0)
BEGIN
    IF EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.Acc_PettyExpense') AND name = 'IX_Acc_PettyExpense_Counter')
        DROP INDEX IX_Acc_PettyExpense_Counter ON dbo.Acc_PettyExpense;
    ALTER TABLE dbo.Acc_PettyExpense ALTER COLUMN CounterId INT NULL;
END
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.Acc_PettyExpense') AND name = 'IX_Acc_PettyExpense_Counter')
    CREATE INDEX IX_Acc_PettyExpense_Counter ON dbo.Acc_PettyExpense (CounterId, ExpenseDate, Status);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.Acc_PettyExpense') AND name = 'IX_Acc_PettyExpense_User')
    CREATE INDEX IX_Acc_PettyExpense_User ON dbo.Acc_PettyExpense (CreatedBy, ExpenseDate) WHERE IsUserMode = 1;
GO
IF NOT EXISTS (SELECT 1 FROM sys.extended_properties WHERE major_id = OBJECT_ID('dbo.Acc_Settings') AND minor_id = COLUMNPROPERTY(OBJECT_ID('dbo.Acc_Settings'), 'PettyCashNoCounter', 'ColumnId') AND name = 'MS_Description')
    EXEC sys.sp_addextendedproperty 'MS_Description', N'Petty cash without counters (user-wise): expenses are entered per user with no counter and posted Dr expense / Cr Cash Account in the user''s name. 0 = counters (default).', 'SCHEMA', 'dbo', 'TABLE', 'Acc_Settings', 'COLUMN', 'PettyCashNoCounter';
IF NOT EXISTS (SELECT 1 FROM sys.extended_properties WHERE major_id = OBJECT_ID('dbo.Acc_PettyExpense') AND minor_id = COLUMNPROPERTY(OBJECT_ID('dbo.Acc_PettyExpense'), 'IsUserMode', 'ColumnId') AND name = 'MS_Description')
    EXEC sys.sp_addextendedproperty 'MS_Description', N'1 = user-wise expense (entered with PettyCashNoCounter on): no counter; posted Dr expense / Cr Cash Account in the name of the user who entered it.', 'SCHEMA', 'dbo', 'TABLE', 'Acc_PettyExpense', 'COLUMN', 'IsUserMode';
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
    @PettyCashNoCounter        BIT = 0,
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
           PettyDailyClosingRequired = @PettyDailyClosingRequired, AllowCashBelowZero = @AllowCashBelowZero, AllowBankBelowZero = @AllowBankBelowZero, PettyCashNoCounter = @PettyCashNoCounter,
           ModifiedBy = @UserId, ModifiedDate = GETDATE()
    WHERE CompanyId = @CompanyId;
    IF @@ROWCOUNT = 0
        INSERT INTO dbo.Acc_Settings (CompanyId, PettyApprovalRequired, PettyAutoApproveLimit, PettyMaxPerVoucher, AllowPettyOverdraw, AllowSelfApproval,
                                      VoucherApprovalRequired, BackDateDays, FinancialYearStartMonth, PettyGstInputCredit, PettyDailyClosingRequired,
                                      AllowCashBelowZero, AllowBankBelowZero, PettyCashNoCounter, ModifiedBy, ModifiedDate)
        VALUES (@CompanyId, @PettyApprovalRequired, @PettyAutoApproveLimit, @PettyMaxPerVoucher, @AllowPettyOverdraw, @AllowSelfApproval,
                @VoucherApprovalRequired, @BackDateDays, @FinancialYearStartMonth, @PettyGstInputCredit, @PettyDailyClosingRequired,
                @AllowCashBelowZero, @AllowBankBelowZero, @PettyCashNoCounter, @UserId, GETDATE());
END
GO

-- Save (new, or a Submitted / Rejected one being corrected).
-- @LinesJson = [{"ExpenseHeadId":1,"Amount":118,"GstAmount":18,"Remarks":"..."}]: Amount is what was paid (GST included);
-- GstAmount, the GST inside it, counts only when the company claims GST input credit on petty bills and needs a bill number.
-- 2601: with Acc_Settings.PettyCashNoCounter on, a NEW expense is user-wise: no counter (@BranchId = the user's branch),
--   no counter balance / closing checks, and no ledger posting on approval (IsUserMode = 1). An existing expense keeps its own mode.
-- At or below the company's auto-approve limit (or when approval is not required) it is approved and posted at once.
CREATE OR ALTER PROCEDURE dbo.usp_Acc_PettyExpense_Save
    @ExpenseId   INT,
    @CompanyId   INT,
    @CounterId   INT,
    @ExpenseDate DATE,
    @PayeeName   NVARCHAR(150) = NULL,
    @BillNo      NVARCHAR(50) = NULL,
    @BillDate    DATE = NULL,
    @Narration   NVARCHAR(500) = NULL,
    @LinesJson   NVARCHAR(MAX),
    @UserId      INT,
    @BranchId    INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @br INT, @ledger INT, @active BIT, @msg NVARCHAR(300), @userMode BIT;
    -- 2601: the mode - an existing expense keeps its own; a new one follows the setting
    IF ISNULL(@ExpenseId, 0) > 0
        SELECT @userMode = IsUserMode FROM dbo.Acc_PettyExpense WHERE ExpenseId = @ExpenseId AND CompanyId = @CompanyId;
    ELSE
        SELECT @userMode = ISNULL(PettyCashNoCounter, 0) FROM dbo.Acc_Settings WHERE CompanyId = @CompanyId;
    SET @userMode = ISNULL(@userMode, 0);

    IF @userMode = 1
    BEGIN
        SET @CounterId = NULL;
        IF ISNULL(@ExpenseId, 0) > 0 AND @BranchId IS NULL
            SELECT @BranchId = BranchId FROM dbo.Acc_PettyExpense WHERE ExpenseId = @ExpenseId;
        SET @br = @BranchId;
        IF @br IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.Branchmaster WHERE BranchID = @br AND ISNULL(CompanyId, 1) = @CompanyId)
            THROW 53160, 'Select the branch of the expense.', 1;
        EXEC dbo.usp_Acc_CheckEntryDate @CompanyId = @CompanyId, @BranchId = @br, @Date = @ExpenseDate;
    END
    ELSE
    BEGIN
        SELECT @br = BranchId, @ledger = LedgerId, @active = IsActive FROM dbo.Acc_PettyCashCounter WHERE CounterId = @CounterId AND CompanyId = @CompanyId;
        IF @ledger IS NULL THROW 53120, 'Select the petty cash counter.', 1;
        IF @active = 0 THROW 53101, 'This counter is inactive.', 1;
        EXEC dbo.usp_Acc_CheckEntryDate @CompanyId = @CompanyId, @BranchId = @br, @Date = @ExpenseDate;
        EXEC dbo.usp_Acc_CheckPettyDailyClosing @CompanyId = @CompanyId, @CounterId = @CounterId, @Date = @ExpenseDate;
        IF EXISTS (SELECT 1 FROM dbo.Acc_PettyCashClosing WHERE CounterId = @CounterId AND ClosingDate >= @ExpenseDate)
            THROW 53105, 'This counter is already closed for that date.', 1;
    END
    IF @BillDate IS NOT NULL AND @BillDate > @ExpenseDate THROW 53121, 'Bill date cannot be after the expense date.', 1;

    DECLARE @gstOn BIT = 0;
    SELECT @gstOn = PettyGstInputCredit FROM dbo.Acc_Settings WHERE CompanyId = @CompanyId;
    DECLARE @lines TABLE (ExpenseHeadId INT, Amount DECIMAL(18,2), GstAmount DECIMAL(18,2), Remarks NVARCHAR(200));
    INSERT INTO @lines
    SELECT ExpenseHeadId, Amount, CASE WHEN @gstOn = 1 THEN ISNULL(GstAmount, 0) ELSE 0 END, NULLIF(LTRIM(RTRIM(Remarks)), '')
    FROM OPENJSON(@LinesJson) WITH (ExpenseHeadId INT '$.ExpenseHeadId', Amount DECIMAL(18,2) '$.Amount', GstAmount DECIMAL(18,2) '$.GstAmount', Remarks NVARCHAR(200) '$.Remarks');
    IF NOT EXISTS (SELECT 1 FROM @lines) THROW 53122, 'Add at least one expense head with an amount.', 1;
    IF EXISTS (SELECT 1 FROM @lines WHERE ISNULL(Amount, 0) <= 0) THROW 53123, 'Every expense line needs an amount greater than zero.', 1;
    IF EXISTS (SELECT 1 FROM @lines WHERE GstAmount < 0 OR GstAmount >= Amount) THROW 53118, 'GST on a line must be less than the amount paid (the amount includes the GST).', 1;
    IF EXISTS (SELECT 1 FROM @lines WHERE GstAmount > 0) AND NULLIF(LTRIM(RTRIM(@BillNo)), '') IS NULL
        THROW 53119, 'Bill number is required to claim GST input credit.', 1;
    IF EXISTS (SELECT 1 FROM @lines x LEFT JOIN dbo.Acc_ExpenseHead h ON h.ExpenseHeadId = x.ExpenseHeadId AND h.CompanyId = @CompanyId AND h.IsActive = 1 WHERE h.ExpenseHeadId IS NULL)
        THROW 53124, 'An expense head on the voucher is missing or inactive.', 1;

    DECLARE @total DECIMAL(18,2) = (SELECT SUM(Amount) FROM @lines);
    DECLARE @apprReq BIT = 1, @auto DECIMAL(18,2) = 0, @max DECIMAL(18,2) = 5000, @overdraw BIT = 0;
    SELECT @apprReq = PettyApprovalRequired, @auto = PettyAutoApproveLimit, @max = PettyMaxPerVoucher, @overdraw = AllowPettyOverdraw FROM dbo.Acc_Settings WHERE CompanyId = @CompanyId;
    IF @total > @max
    BEGIN
        SET @msg = CONCAT('A petty voucher can be at most ', FORMAT(@max, 'N2'), '. Use a Payment voucher for a larger amount.');
        THROW 53125, @msg, 1;
    END

    DECLARE @head NVARCHAR(100), @limit DECIMAL(18,2);
    SELECT TOP 1 @head = h.HeadName, @limit = h.MaxPerVoucher
    FROM (SELECT ExpenseHeadId, SUM(Amount) AS Amount FROM @lines GROUP BY ExpenseHeadId) x JOIN dbo.Acc_ExpenseHead h ON h.ExpenseHeadId = x.ExpenseHeadId
    WHERE h.MaxPerVoucher IS NOT NULL AND x.Amount > h.MaxPerVoucher;
    IF @head IS NOT NULL
    BEGIN
        SET @msg = CONCAT(@head, ' is limited to ', FORMAT(@limit, 'N2'), ' per voucher.');
        THROW 53126, @msg, 1;
    END
    SET @head = NULL;
    SELECT TOP 1 @head = h.HeadName, @limit = h.BillRequiredAbove
    FROM (SELECT ExpenseHeadId, SUM(Amount) AS Amount FROM @lines GROUP BY ExpenseHeadId) x JOIN dbo.Acc_ExpenseHead h ON h.ExpenseHeadId = x.ExpenseHeadId
    WHERE h.BillRequiredAbove IS NOT NULL AND x.Amount > h.BillRequiredAbove;
    IF @head IS NOT NULL AND NULLIF(LTRIM(RTRIM(@BillNo)), '') IS NULL
    BEGIN
        SET @msg = CONCAT('Bill number is required for ', @head, ' above ', FORMAT(@limit, 'N2'), '.');
        THROW 53127, @msg, 1;
    END

    -- money in the counter not yet promised to another waiting expense
    DECLARE @available DECIMAL(18,2) = dbo.fn_Acc_LedgerBalance(@ledger, NULL)
        - ISNULL((SELECT SUM(TotalAmount) FROM dbo.Acc_PettyExpense WHERE CounterId = @CounterId AND Status = 'S' AND ExpenseId <> ISNULL(@ExpenseId, 0)), 0);
    IF @userMode = 0 AND @overdraw = 0 AND @total > @available
    BEGIN
        SET @msg = CONCAT('Only ', FORMAT(@available, 'N2'), ' is available in this counter. Ask for a replenishment.');
        THROW 53128, @msg, 1;
    END

    BEGIN TRY
        BEGIN TRANSACTION;
        IF ISNULL(@ExpenseId, 0) = 0
        BEGIN
            INSERT INTO dbo.Acc_PettyExpense (CompanyId, BranchId, CounterId, ExpenseDate, PayeeName, BillNo, BillDate, TotalAmount, Narration, Status, CreatedBy, IsUserMode)
            VALUES (@CompanyId, @br, @CounterId, @ExpenseDate, NULLIF(LTRIM(RTRIM(@PayeeName)), ''), NULLIF(LTRIM(RTRIM(@BillNo)), ''), @BillDate, @total,
                    NULLIF(LTRIM(RTRIM(@Narration)), ''), 'S', @UserId, @userMode);
            SET @ExpenseId = SCOPE_IDENTITY();
        END
        ELSE
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM dbo.Acc_PettyExpense WHERE ExpenseId = @ExpenseId AND CompanyId = @CompanyId AND Status IN ('S', 'R'))
                THROW 53129, 'Only an expense waiting for approval or a rejected one can be changed.', 1;
            UPDATE dbo.Acc_PettyExpense SET BranchId = @br, CounterId = @CounterId, ExpenseDate = @ExpenseDate, PayeeName = NULLIF(LTRIM(RTRIM(@PayeeName)), ''),
                   BillNo = NULLIF(LTRIM(RTRIM(@BillNo)), ''), BillDate = @BillDate, TotalAmount = @total, Narration = NULLIF(LTRIM(RTRIM(@Narration)), ''),
                   Status = 'S', ModifiedBy = @UserId, ModifiedDate = GETDATE()
            WHERE ExpenseId = @ExpenseId;
            DELETE FROM dbo.Acc_PettyExpenseLine WHERE ExpenseId = @ExpenseId;
        END
        INSERT INTO dbo.Acc_PettyExpenseLine (ExpenseId, ExpenseHeadId, Amount, GstAmount, Remarks) SELECT @ExpenseId, ExpenseHeadId, Amount, GstAmount, Remarks FROM @lines;

        IF @apprReq = 0 OR @total <= @auto
            EXEC dbo.usp_Acc_PettyExpense_Post @ExpenseId = @ExpenseId, @UserId = @UserId, @IsAuto = 1;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH

    SELECT ExpenseId, Status, VoucherNo FROM dbo.Acc_PettyExpense WHERE ExpenseId = @ExpenseId;
END
GO

-- Posts an expense: Dr the ledger of each head (net of the GST claimed), Dr GST Input Credit (the GST claimed),
-- Cr the counter (what was paid). Called on approval (and on save when auto-approved).
CREATE OR ALTER PROCEDURE dbo.usp_Acc_PettyExpense_Post
    @ExpenseId INT,
    @UserId    INT,
    @IsAuto    BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    -- 2601: a user-wise expense (no counter) is posted as a PCV voucher in the name of the user who entered it:
    --   Dr each expense head (net of GST claimed), Dr GST Input Credit, Cr the cash ledger of the CASH payment mode (Cash Account).
    IF EXISTS (SELECT 1 FROM dbo.Acc_PettyExpense WHERE ExpenseId = @ExpenseId AND IsUserMode = 1)
    BEGIN
        DECLARE @uco INT, @ubr INT, @utotal DECIMAL(18,2), @udate DATE, @upayee NVARCHAR(150), @unarr NVARCHAR(500), @ubill NVARCHAR(50), @uby INT,
                @ucash INT, @ugst DECIMAL(18,2), @ugstLedger INT, @ulines NVARCHAR(MAX), @utx BIGINT, @uno NVARCHAR(50), @uwhen DATETIME;
        SELECT @uco = CompanyId, @ubr = BranchId, @utotal = TotalAmount, @udate = ExpenseDate, @upayee = PayeeName, @unarr = Narration, @ubill = BillNo, @uby = CreatedBy
        FROM dbo.Acc_PettyExpense WHERE ExpenseId = @ExpenseId;
        SELECT TOP 1 @ucash = m.LedgerId FROM dbo.Acc_PaymentModeLedger m JOIN dbo.Acc_LedgerMaster l ON l.LedgerId = m.LedgerId AND l.IsActive = 1
        WHERE m.CompanyId = @uco AND m.MethodCode = 'CASH' AND (m.BranchId = @ubr OR m.BranchId IS NULL) ORDER BY CASE WHEN m.BranchId IS NULL THEN 1 ELSE 0 END;
        IF @ucash IS NULL SELECT TOP 1 @ucash = LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerName = N'Cash Account' AND IsActive = 1;
        IF @ucash IS NULL THROW 53161, 'No cash ledger is set for the Cash payment mode (Accounts Settings > Payment Mode Ledgers).', 1;

        SET @ugst = ISNULL((SELECT SUM(GstAmount) FROM dbo.Acc_PettyExpenseLine WHERE ExpenseId = @ExpenseId), 0);
        IF @ugst > 0
        BEGIN
            SELECT @ugstLedger = LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerCode = 'GST_INPUT' AND IsActive = 1;
            IF @ugstLedger IS NULL THROW 53112, 'Ledger GST Input Credit is missing or inactive.', 1;
        END
        SELECT @ulines = (SELECT x.LedgerId, x.Dr, x.Cr, x.Narration FROM (
                            SELECT h.LedgerId, SUM(l.Amount - l.GstAmount) AS Dr, CAST(0 AS DECIMAL(18,2)) AS Cr, MAX(h.HeadName) AS Narration, 0 AS Ord
                            FROM dbo.Acc_PettyExpenseLine l JOIN dbo.Acc_ExpenseHead h ON h.ExpenseHeadId = l.ExpenseHeadId
                            WHERE l.ExpenseId = @ExpenseId GROUP BY h.LedgerId
                            UNION ALL
                            SELECT @ugstLedger, @ugst, 0, N'GST input credit', 1 WHERE @ugst > 0
                            UNION ALL
                            SELECT @ucash, 0, @utotal, NULL, 2) x ORDER BY x.Ord FOR JSON PATH);
        SET @uwhen = CASE WHEN @udate = CAST(GETDATE() AS DATE) THEN GETDATE() ELSE CAST(@udate AS DATETIME) END;
        SET @unarr = CONCAT('Petty expense (user-wise)', CASE WHEN @upayee IS NULL THEN '' ELSE ' paid to ' + @upayee END, CASE WHEN @ubill IS NULL THEN '' ELSE ', bill ' + @ubill END,
                            CASE WHEN @unarr IS NULL THEN '' ELSE ' - ' + @unarr END);

        EXEC dbo.usp_Acc_PostVoucher @VoucherTypeCode = 'PCV', @TransactionDate = @uwhen, @CompanyId = @uco, @BranchId = @ubr, @ReferenceType = 'PETTY_EXP',
             @ReferenceId = @ExpenseId, @Narration = @unarr, @PayeeName = @upayee, @PaymentMode = N'Cash', @LinesJson = @ulines, @UserId = @uby,
             @TransactionId = @utx OUTPUT, @VoucherNo = @uno OUTPUT;

        UPDATE dbo.Acc_PettyExpense SET Status = 'A', TransactionId = @utx, VoucherNo = @uno, ApprovedBy = @UserId, ApprovedDate = GETDATE(), IsAutoApproved = @IsAuto,
               RejectedBy = NULL, RejectedDate = NULL, RejectReason = NULL
        WHERE ExpenseId = @ExpenseId;
        RETURN;
    END
    DECLARE @co INT, @br INT, @counter INT, @ledger INT, @total DECIMAL(18,2), @date DATE, @payee NVARCHAR(150), @narr NVARCHAR(500), @bill NVARCHAR(50),
            @overdraw BIT = 0, @msg NVARCHAR(300), @lines NVARCHAR(MAX), @tx BIGINT, @no NVARCHAR(50), @when DATETIME;
    SELECT @co = e.CompanyId, @br = e.BranchId, @counter = e.CounterId, @ledger = c.LedgerId, @total = e.TotalAmount, @date = e.ExpenseDate, @payee = e.PayeeName,
           @narr = e.Narration, @bill = e.BillNo
    FROM dbo.Acc_PettyExpense e JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = e.CounterId WHERE e.ExpenseId = @ExpenseId;
    SELECT @overdraw = AllowPettyOverdraw FROM dbo.Acc_Settings WHERE CompanyId = @co;

    IF EXISTS (SELECT 1 FROM dbo.Acc_PettyCashClosing WHERE CounterId = @counter AND ClosingDate >= @date)
        THROW 53110, 'The counter is already closed for the expense date. Reject it and enter it on an open date.', 1;
    DECLARE @bal DECIMAL(18,2) = dbo.fn_Acc_LedgerBalance(@ledger, NULL);
    IF @overdraw = 0 AND @total > @bal
    BEGIN
        SET @msg = CONCAT('The counter has only ', FORMAT(@bal, 'N2'), '. Replenish it before this expense of ', FORMAT(@total, 'N2'), ' is approved.');
        THROW 53111, @msg, 1;
    END

    DECLARE @gst DECIMAL(18,2) = ISNULL((SELECT SUM(GstAmount) FROM dbo.Acc_PettyExpenseLine WHERE ExpenseId = @ExpenseId), 0), @gstLedger INT;
    IF @gst > 0
    BEGIN
        SELECT @gstLedger = LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerCode = 'GST_INPUT' AND IsActive = 1;
        IF @gstLedger IS NULL THROW 53112, 'Ledger GST Input Credit is missing or inactive.', 1;
    END

    SELECT @lines = (SELECT x.LedgerId, x.Dr, x.Cr, x.Narration FROM (
                        SELECT h.LedgerId, SUM(l.Amount - l.GstAmount) AS Dr, CAST(0 AS DECIMAL(18,2)) AS Cr, MAX(h.HeadName) AS Narration, 0 AS Ord
                        FROM dbo.Acc_PettyExpenseLine l JOIN dbo.Acc_ExpenseHead h ON h.ExpenseHeadId = l.ExpenseHeadId
                        WHERE l.ExpenseId = @ExpenseId GROUP BY h.LedgerId
                        UNION ALL
                        SELECT @gstLedger, @gst, 0, N'GST input credit', 1 WHERE @gst > 0
                        UNION ALL
                        SELECT @ledger, 0, @total, NULL, 2) x ORDER BY x.Ord FOR JSON PATH);
    SET @when = CASE WHEN @date = CAST(GETDATE() AS DATE) THEN GETDATE() ELSE CAST(@date AS DATETIME) END;
    SET @narr = CONCAT('Petty expense', CASE WHEN @payee IS NULL THEN '' ELSE ' paid to ' + @payee END, CASE WHEN @bill IS NULL THEN '' ELSE ', bill ' + @bill END,
                       CASE WHEN @narr IS NULL THEN '' ELSE ' - ' + @narr END);

    EXEC dbo.usp_Acc_PostVoucher @VoucherTypeCode = 'PCV', @TransactionDate = @when, @CompanyId = @co, @BranchId = @br, @ReferenceType = 'PETTY_EXP',
         @ReferenceId = @ExpenseId, @Narration = @narr, @PayeeName = @payee, @PaymentMode = N'Cash', @LinesJson = @lines, @UserId = @UserId,
         @TransactionId = @tx OUTPUT, @VoucherNo = @no OUTPUT;

    UPDATE dbo.Acc_PettyExpense SET Status = 'A', TransactionId = @tx, VoucherNo = @no, ApprovedBy = @UserId, ApprovedDate = GETDATE(), IsAutoApproved = @IsAuto,
           RejectedBy = NULL, RejectedDate = NULL, RejectReason = NULL
    WHERE ExpenseId = @ExpenseId;
END
GO

-- The user's own cash for a day (user-wise petty cash screen): receipts and refunds from the ledger (cash-type ledgers, entries the
-- user made, cancelled entries left out), and the user-wise petty expenses the user entered that day (each posted Cr Cash Account).
CREATE OR ALTER PROCEDURE dbo.usp_Acc_PettyUserCash
    @CompanyId INT,
    @BranchId  INT = NULL,
    @UserId    INT,
    @Date      DATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @from DATETIME = @Date, @to DATETIME = DATEADD(DAY, 1, CAST(@Date AS DATETIME));

    ;WITH tx AS (
        SELECT t.TransactionId, t.ReferenceType
        FROM dbo.Acc_LedgerTransaction t
        WHERE t.IsActive = 1 AND t.TransactionDate >= @from AND t.TransactionDate < @to AND t.CreatedBy = @UserId
          AND ISNULL(t.CompanyId, 1) = @CompanyId AND (@BranchId IS NULL OR t.BranchId = @BranchId)
          AND ISNULL(t.ReferenceType, '') <> 'PETTY_EXP'          -- petty expenses are shown on their own line below
          AND t.ReversalOfTransactionId IS NULL
          AND NOT EXISTS (SELECT 1 FROM dbo.Acc_LedgerTransaction r WHERE r.ReversalOfTransactionId = t.TransactionId AND r.IsActive = 1)),
    cash AS (
        SELECT d.DebitAmount AS Dr, d.CreditAmount AS Cr,
               CASE WHEN x.ReferenceType LIKE '%REFUND%' OR x.ReferenceType = 'PH_SRET' THEN 'REFUND'
                    WHEN x.ReferenceType LIKE 'OPD[_]%' THEN 'OPD'
                    WHEN x.ReferenceType LIKE 'LAB[_]%' OR x.ReferenceType LIKE 'B2B[_]%' THEN 'LAB'
                    WHEN x.ReferenceType IN ('PH_RECEIPT', 'PH_SALE') THEN 'PHARMACY'
                    WHEN x.ReferenceType LIKE 'IPD[_]%' THEN 'IPD'
                    ELSE 'OTHER' END AS Src
        FROM tx x
        JOIN dbo.Acc_LedgerTransactionDetail d ON d.TransactionId = x.TransactionId
        JOIN dbo.Acc_LedgerMaster l ON l.LedgerId = d.LedgerId AND l.LedgerType = 'CASH')
    SELECT CAST(ISNULL(SUM(CASE WHEN Src = 'OPD' THEN Dr - Cr END), 0) AS DECIMAL(18,2)) AS Opd,
           CAST(ISNULL(SUM(CASE WHEN Src = 'LAB' THEN Dr - Cr END), 0) AS DECIMAL(18,2)) AS Lab,
           CAST(ISNULL(SUM(CASE WHEN Src = 'PHARMACY' THEN Dr - Cr END), 0) AS DECIMAL(18,2)) AS Pharmacy,
           CAST(ISNULL(SUM(CASE WHEN Src = 'IPD' THEN Dr - Cr END), 0) AS DECIMAL(18,2)) AS Ipd,
           CAST(ISNULL(SUM(CASE WHEN Src = 'REFUND' THEN Cr - Dr END), 0) AS DECIMAL(18,2)) AS Refunds,
           CAST(ISNULL(SUM(CASE WHEN Src = 'OTHER' THEN Dr - Cr END), 0) AS DECIMAL(18,2)) AS Other,
           CAST(ISNULL((SELECT SUM(TotalAmount) FROM dbo.Acc_PettyExpense WHERE CompanyId = @CompanyId AND IsUserMode = 1 AND CreatedBy = @UserId
                         AND ExpenseDate = @Date AND Status = 'A' AND (@BranchId IS NULL OR BranchId = @BranchId)), 0) AS DECIMAL(18,2)) AS ExpensesApproved,
           CAST(ISNULL((SELECT SUM(TotalAmount) FROM dbo.Acc_PettyExpense WHERE CompanyId = @CompanyId AND IsUserMode = 1 AND CreatedBy = @UserId
                         AND ExpenseDate = @Date AND Status = 'S' AND (@BranchId IS NULL OR BranchId = @BranchId)), 0) AS DECIMAL(18,2)) AS ExpensesPending
    FROM cash;
END
GO

-- Ledger Posting Audit: user-wise expenses are posted like any other, so they are checked too
-- (an earlier draft of this script left them out - put it back)
DECLARE @def NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID('dbo.usp_AccRpt_PostingAudit'));
IF @def IS NOT NULL AND CHARINDEX(N' AND e.IsUserMode = 0', @def) > 0
BEGIN
    SET @def = REPLACE(@def, N' AND e.IsUserMode = 0', N'');
    SET @def = STUFF(@def, PATINDEX(N'%CREATE%PROCEDURE%', @def), 6, N'ALTER');
    EXEC sys.sp_executesql @def;
END
GO

-- Cashier Cash Statement (2600): petty expenses paid from the user's cash (user-wise, Cr Cash Account) get their own column
DECLARE @cs NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID('dbo.usp_AccRpt_CashierStatement'));
IF @cs IS NOT NULL AND CHARINDEX(N'AS PettyExpense', @cs) = 0
BEGIN
    SET @cs = REPLACE(@cs, N'WHEN t.ReferenceType = ''PETTY_FLOAT''                                         THEN ''PETTY''',
                           N'WHEN t.ReferenceType = ''PETTY_FLOAT''                                         THEN ''PETTY''
               WHEN t.ReferenceType = ''PETTY_EXP''                                           THEN ''PETTYEXP''');
    SET @cs = REPLACE(@cs, N'SUM(CASE WHEN c.Src = ''OTHER''    THEN c.Dr - c.Cr ELSE 0 END) AS Other,',
                           N'SUM(CASE WHEN c.Src = ''PETTYEXP'' THEN c.Cr - c.Dr ELSE 0 END) AS PettyExpense,
           SUM(CASE WHEN c.Src = ''OTHER''    THEN c.Dr - c.Cr ELSE 0 END) AS Other,');
    SET @cs = STUFF(@cs, PATINDEX(N'%CREATE%PROCEDURE%', @cs), 6, N'ALTER');
    EXEC sys.sp_executesql @cs;
END
GO

PRINT 'Script 2601 applied: petty cash without counters (user-wise).';
