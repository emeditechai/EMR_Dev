-- ====================================================================================================
-- Migration: 2602_accounts_cash_handover.sql
-- Petty Expense screen (user-wise petty cash, 2601): "Hand Over Cash" - a user hands cash to another user.
--   Acc_CashHandover   one row per hand-over: from user, to user, amount, date, remarks, the two vouchers, cancel details.
--   Ledger: two Contra (CTR) vouchers (ReferenceType CASH_HANDOVER_OUT / CASH_HANDOVER_IN, ReferenceId = HandoverId) through the system ledger "Cash Hand-over (Clearing)" (group Cash In Hand),
--     in the giver's name:    Dr Cash Hand-over (Clearing)  Cr Cash Account
--     in the receiver's name: Dr Cash Account               Cr Cash Hand-over (Clearing)
--     so Cash Account does not change in total, the clearing ledger nets to zero, and each user's cash
--     (who entered the entry) moves from the giver to the receiver. Cancelling reverses both, each in its own user's name.
--   fn_Acc_UserCash     the user's cash of a day: receipts by module, refunds, user-wise petty expenses,
--                       cash handed over and received, and cash in hand (used by the screen and to check a hand-over).
--   usp_Acc_PettyUserCash returns it (2601 signature kept). Cashier Cash Statement gets a "Hand-over" column.
--   Safe to re-run.
-- ====================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- clearing ledger (system), in the group of Cash Account
IF NOT EXISTS (SELECT 1 FROM dbo.Acc_LedgerMaster WHERE LedgerCode = 'CASH_HANDOVER')
BEGIN
    DECLARE @grp INT = (SELECT LedgerGroupId FROM dbo.Acc_LedgerMaster WHERE LedgerName = N'Cash Account');
    IF @grp IS NULL SET @grp = (SELECT TOP 1 LedgerGroupId FROM dbo.Acc_LedgerGroup WHERE GroupName = N'Cash In Hand');
    INSERT INTO dbo.Acc_LedgerMaster (LedgerName, LedgerGroupId, OpeningBalance, OpeningBalanceType, IsActive, CreatedDate, LedgerCode, LedgerType, IsSystem, Remarks)
    VALUES (N'Cash Hand-over (Clearing)', @grp, 0, 'Dr', 1, GETDATE(), 'CASH_HANDOVER', 'GENERAL', 1,
            N'Cash handed from one user to another (Petty Expense > Hand Over Cash). Nets to zero.');
END
GO

IF OBJECT_ID('dbo.Acc_CashHandover', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.Acc_CashHandover
    (
        HandoverId      INT IDENTITY(1,1) CONSTRAINT PK_Acc_CashHandover PRIMARY KEY,
        CompanyId       INT NOT NULL,
        BranchId        INT NOT NULL,
        HandoverDate    DATE NOT NULL,
        Amount          DECIMAL(18,2) NOT NULL CONSTRAINT CK_Acc_CashHandover_Amount CHECK (Amount > 0),
        FromUserId      INT NOT NULL,
        ToUserId        INT NOT NULL,
        Remarks         NVARCHAR(300) NULL,
        Status          CHAR(1) NOT NULL CONSTRAINT DF_Acc_CashHandover_Status DEFAULT 'P'
                        CONSTRAINT CK_Acc_CashHandover_Status CHECK (Status IN ('P', 'C')),   -- Posted, Cancelled
        FromTransactionId BIGINT NULL,
        FromVoucherNo   NVARCHAR(50) NULL,
        ToTransactionId BIGINT NULL,
        ToVoucherNo     NVARCHAR(50) NULL,
        CreatedBy       INT NULL,
        CreatedDate     DATETIME NOT NULL CONSTRAINT DF_Acc_CashHandover_Created DEFAULT GETDATE(),
        CancelledBy     INT NULL,
        CancelledDate   DATETIME NULL,
        CancelReason    NVARCHAR(300) NULL,
        CONSTRAINT CK_Acc_CashHandover_Users CHECK (FromUserId <> ToUserId)
    );
    CREATE INDEX IX_Acc_CashHandover_From ON dbo.Acc_CashHandover (FromUserId, HandoverDate);
    CREATE INDEX IX_Acc_CashHandover_To ON dbo.Acc_CashHandover (ToUserId, HandoverDate);
END
GO
IF NOT EXISTS (SELECT 1 FROM sys.extended_properties WHERE major_id = OBJECT_ID('dbo.Acc_CashHandover') AND minor_id = 0 AND name = 'MS_Description')
    EXEC sys.sp_addextendedproperty 'MS_Description', N'Cash handed over from one user to another (Petty Expense > Hand Over Cash). Posted as two Contra vouchers through Cash Hand-over (Clearing), one in each user''s name.', 'SCHEMA', 'dbo', 'TABLE', 'Acc_CashHandover';
GO

-- The user's cash of a day, from the ledger (cash-type ledgers, entries in the user's name, cancelled entries and reversals left out).
CREATE OR ALTER FUNCTION dbo.fn_Acc_UserCash (@CompanyId INT, @BranchId INT, @UserId INT, @Date DATE)
RETURNS TABLE
AS
RETURN
    WITH tx AS (
        SELECT t.TransactionId, t.ReferenceType
        FROM dbo.Acc_LedgerTransaction t
        WHERE t.IsActive = 1 AND t.TransactionDate >= CAST(@Date AS DATETIME) AND t.TransactionDate < DATEADD(DAY, 1, CAST(@Date AS DATETIME))
          AND t.CreatedBy = @UserId AND ISNULL(t.CompanyId, 1) = @CompanyId AND (@BranchId IS NULL OR t.BranchId = @BranchId)
          AND t.ReversalOfTransactionId IS NULL
          AND NOT EXISTS (SELECT 1 FROM dbo.Acc_LedgerTransaction r WHERE r.ReversalOfTransactionId = t.TransactionId AND r.IsActive = 1)),
    cash AS (
        SELECT d.DebitAmount AS Dr, d.CreditAmount AS Cr,
               CASE WHEN x.ReferenceType LIKE 'CASH[_]HANDOVER%' THEN 'HANDOVER'
                    WHEN x.ReferenceType = 'PETTY_EXP' THEN 'PETTYEXP'
                    WHEN x.ReferenceType LIKE '%REFUND%' OR x.ReferenceType = 'PH_SRET' THEN 'REFUND'
                    WHEN x.ReferenceType LIKE 'OPD[_]%' THEN 'OPD'
                    WHEN x.ReferenceType LIKE 'LAB[_]%' OR x.ReferenceType LIKE 'B2B[_]%' THEN 'LAB'
                    WHEN x.ReferenceType IN ('PH_RECEIPT', 'PH_SALE') THEN 'PHARMACY'
                    WHEN x.ReferenceType LIKE 'IPD[_]%' THEN 'IPD'
                    ELSE 'OTHER' END AS Src
        FROM tx x
        JOIN dbo.Acc_LedgerTransactionDetail d ON d.TransactionId = x.TransactionId
        JOIN dbo.Acc_LedgerMaster l ON l.LedgerId = d.LedgerId AND l.LedgerType = 'CASH'),
    s AS (
        SELECT CAST(ISNULL(SUM(CASE WHEN Src = 'OPD' THEN Dr - Cr END), 0) AS DECIMAL(18,2)) AS Opd,
               CAST(ISNULL(SUM(CASE WHEN Src = 'LAB' THEN Dr - Cr END), 0) AS DECIMAL(18,2)) AS Lab,
               CAST(ISNULL(SUM(CASE WHEN Src = 'PHARMACY' THEN Dr - Cr END), 0) AS DECIMAL(18,2)) AS Pharmacy,
               CAST(ISNULL(SUM(CASE WHEN Src = 'IPD' THEN Dr - Cr END), 0) AS DECIMAL(18,2)) AS Ipd,
               CAST(ISNULL(SUM(CASE WHEN Src = 'REFUND' THEN Cr - Dr END), 0) AS DECIMAL(18,2)) AS Refunds,
               CAST(ISNULL(SUM(CASE WHEN Src = 'OTHER' THEN Dr - Cr END), 0) AS DECIMAL(18,2)) AS Other,
               CAST(ISNULL(SUM(CASE WHEN Src = 'HANDOVER' THEN Cr END), 0) AS DECIMAL(18,2)) AS HandedOver,
               CAST(ISNULL(SUM(CASE WHEN Src = 'HANDOVER' THEN Dr END), 0) AS DECIMAL(18,2)) AS Received
        FROM cash),
    e AS (
        SELECT CAST(ISNULL(SUM(CASE WHEN Status = 'A' THEN TotalAmount END), 0) AS DECIMAL(18,2)) AS ExpensesApproved,
               CAST(ISNULL(SUM(CASE WHEN Status = 'S' THEN TotalAmount END), 0) AS DECIMAL(18,2)) AS ExpensesPending
        FROM dbo.Acc_PettyExpense
        WHERE CompanyId = @CompanyId AND IsUserMode = 1 AND CreatedBy = @UserId AND ExpenseDate = @Date AND (@BranchId IS NULL OR BranchId = @BranchId))
    SELECT s.Opd, s.Lab, s.Pharmacy, s.Ipd, s.Refunds, s.Other, e.ExpensesApproved, e.ExpensesPending, s.HandedOver, s.Received,
           CAST(s.Opd + s.Lab + s.Pharmacy + s.Ipd - s.Refunds - e.ExpensesApproved - s.HandedOver + s.Received AS DECIMAL(18,2)) AS CashInHand
    FROM s CROSS JOIN e;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Acc_PettyUserCash
    @CompanyId INT,
    @BranchId  INT = NULL,
    @UserId    INT,
    @Date      DATE
AS
BEGIN
    SET NOCOUNT ON;
    SELECT * FROM dbo.fn_Acc_UserCash(@CompanyId, @BranchId, @UserId, @Date);
END
GO

-- Hand over: posts the two vouchers and the row. Checks the giver holds the cash (today's cash in hand).
CREATE OR ALTER PROCEDURE dbo.usp_Acc_CashHandover_Save
    @CompanyId  INT,
    @BranchId   INT,
    @FromUserId INT,
    @ToUserId   INT,
    @Amount     DECIMAL(18,2),
    @Remarks    NVARCHAR(300) = NULL,
    @UserId     INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @now DATETIME = GETDATE(), @date DATE = CAST(GETDATE() AS DATE), @msg NVARCHAR(300), @inHand DECIMAL(18,2), @clear INT, @cash INT,
            @fromName NVARCHAR(200), @toName NVARCHAR(200), @narr NVARCHAR(500), @lines NVARCHAR(MAX),
            @tx1 BIGINT, @no1 NVARCHAR(50), @tx2 BIGINT, @no2 NVARCHAR(50), @id INT;

    IF ISNULL(@Amount, 0) <= 0 THROW 53170, 'Enter the amount handed over.', 1;
    IF @ToUserId IS NULL OR @ToUserId = @FromUserId THROW 53171, 'Select the person who receives the cash.', 1;
    -- the receiver: an active staff user (User_Type U) - not a franchise / doctor login, not a marketing executive
    SELECT @toName = ISNULL(NULLIF(LTRIM(RTRIM(FullName)), ''), Username) FROM dbo.Users
    WHERE Id = @ToUserId AND IsActive = 1 AND ISNULL(CompanyId, 1) = @CompanyId AND ISNULL(User_Type, 'U') = 'U' AND ISNULL(Is_MarketingExecutive, 0) = 0;
    IF @toName IS NULL THROW 53172, 'Cash can be handed over only to an active staff user (not a franchise, doctor or marketing executive).', 1;
    SELECT @fromName = ISNULL(NULLIF(LTRIM(RTRIM(FullName)), ''), Username) FROM dbo.Users WHERE Id = @FromUserId;
    EXEC dbo.usp_Acc_CheckEntryDate @CompanyId = @CompanyId, @BranchId = @BranchId, @Date = @date;

    SELECT @inHand = CashInHand FROM dbo.fn_Acc_UserCash(@CompanyId, @BranchId, @FromUserId, @date);
    IF @Amount > ISNULL(@inHand, 0)
    BEGIN
        SET @msg = CONCAT(N'You hold only ₹', FORMAT(ISNULL(@inHand, 0), 'N2', 'en-IN'), N' today: the hand-over cannot be more.');
        THROW 53173, @msg, 1;
    END

    SELECT @clear = LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerCode = 'CASH_HANDOVER' AND IsActive = 1;
    IF @clear IS NULL THROW 53174, 'Ledger Cash Hand-over (Clearing) is missing or inactive.', 1;
    SELECT TOP 1 @cash = m.LedgerId FROM dbo.Acc_PaymentModeLedger m JOIN dbo.Acc_LedgerMaster l ON l.LedgerId = m.LedgerId AND l.IsActive = 1
    WHERE m.CompanyId = @CompanyId AND m.MethodCode = 'CASH' AND (m.BranchId = @BranchId OR m.BranchId IS NULL) ORDER BY CASE WHEN m.BranchId IS NULL THEN 1 ELSE 0 END;
    IF @cash IS NULL SELECT TOP 1 @cash = LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerName = N'Cash Account' AND IsActive = 1;
    IF @cash IS NULL THROW 53161, 'No cash ledger is set for the Cash payment mode (Accounts Settings > Payment Mode Ledgers).', 1;

    SET @narr = CONCAT(N'Cash handed over by ', @fromName, N' to ', @toName, CASE WHEN NULLIF(LTRIM(RTRIM(@Remarks)), '') IS NULL THEN N'' ELSE N' - ' + LTRIM(RTRIM(@Remarks)) END);

    BEGIN TRY
        BEGIN TRANSACTION;
        INSERT INTO dbo.Acc_CashHandover (CompanyId, BranchId, HandoverDate, Amount, FromUserId, ToUserId, Remarks, Status, CreatedBy)
        VALUES (@CompanyId, @BranchId, @date, @Amount, @FromUserId, @ToUserId, NULLIF(LTRIM(RTRIM(@Remarks)), ''), 'P', @UserId);
        SET @id = SCOPE_IDENTITY();

        -- giver: cash goes out
        SET @lines = CONCAT('[{"LedgerId":', @clear, ',"Dr":', @Amount, ',"Cr":0},{"LedgerId":', @cash, ',"Dr":0,"Cr":', @Amount, '}]');
        EXEC dbo.usp_Acc_PostVoucher @VoucherTypeCode = 'CTR', @TransactionDate = @now, @CompanyId = @CompanyId, @BranchId = @BranchId, @ReferenceType = 'CASH_HANDOVER_OUT',
             @ReferenceId = @id, @Narration = @narr, @PaymentMode = N'Cash', @LinesJson = @lines, @UserId = @FromUserId,
             @TransactionId = @tx1 OUTPUT, @VoucherNo = @no1 OUTPUT;
        -- receiver: cash comes in
        SET @lines = CONCAT('[{"LedgerId":', @cash, ',"Dr":', @Amount, ',"Cr":0},{"LedgerId":', @clear, ',"Dr":0,"Cr":', @Amount, '}]');
        EXEC dbo.usp_Acc_PostVoucher @VoucherTypeCode = 'CTR', @TransactionDate = @now, @CompanyId = @CompanyId, @BranchId = @BranchId, @ReferenceType = 'CASH_HANDOVER_IN',
             @ReferenceId = @id, @Narration = @narr, @PaymentMode = N'Cash', @LinesJson = @lines, @UserId = @ToUserId,
             @TransactionId = @tx2 OUTPUT, @VoucherNo = @no2 OUTPUT;

        UPDATE dbo.Acc_CashHandover SET FromTransactionId = @tx1, FromVoucherNo = @no1, ToTransactionId = @tx2, ToVoucherNo = @no2 WHERE HandoverId = @id;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
    SELECT HandoverId, FromVoucherNo, ToVoucherNo FROM dbo.Acc_CashHandover WHERE HandoverId = @id;
END
GO

-- Cancel: reverses both vouchers, each in its own user's name. Only on the day it was made; the receiver must still hold the cash.
CREATE OR ALTER PROCEDURE dbo.usp_Acc_CashHandover_Cancel
    @HandoverId INT,
    @CompanyId  INT,
    @Reason     NVARCHAR(300),
    @UserId     INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @status CHAR(1), @date DATE, @amt DECIMAL(18,2), @from INT, @to INT, @br INT, @tx1 BIGINT, @tx2 BIGINT, @inHand DECIMAL(18,2), @msg NVARCHAR(300);
    SELECT @status = Status, @date = HandoverDate, @amt = Amount, @from = FromUserId, @to = ToUserId, @br = BranchId, @tx1 = FromTransactionId, @tx2 = ToTransactionId
    FROM dbo.Acc_CashHandover WHERE HandoverId = @HandoverId AND CompanyId = @CompanyId;
    IF @status IS NULL THROW 53175, 'Hand-over not found.', 1;
    IF @status = 'C' THROW 53176, 'This hand-over is already cancelled.', 1;
    IF NULLIF(LTRIM(RTRIM(@Reason)), '') IS NULL THROW 53023, 'Enter the reason for cancellation.', 1;
    IF @date <> CAST(GETDATE() AS DATE) THROW 53177, 'A hand-over can be cancelled only on the day it was made.', 1;
    IF @UserId NOT IN (@from, @to) THROW 53178, 'Only the person who handed over or received the cash can cancel it.', 1;
    SELECT @inHand = CashInHand FROM dbo.fn_Acc_UserCash(@CompanyId, @br, @to, @date);
    IF @amt > ISNULL(@inHand, 0)
    BEGIN
        SET @msg = CONCAT(N'The receiver now holds only ₹', FORMAT(ISNULL(@inHand, 0), 'N2', 'en-IN'), N': the hand-over cannot be cancelled.');
        THROW 53179, @msg, 1;
    END

    BEGIN TRY
        BEGIN TRANSACTION;
        IF @tx2 IS NOT NULL EXEC dbo.usp_Acc_CancelVoucher @TransactionId = @tx2, @Reason = @Reason, @UserId = @to;
        IF @tx1 IS NOT NULL EXEC dbo.usp_Acc_CancelVoucher @TransactionId = @tx1, @Reason = @Reason, @UserId = @from;
        UPDATE dbo.Acc_CashHandover SET Status = 'C', CancelledBy = @UserId, CancelledDate = GETDATE(), CancelReason = LTRIM(RTRIM(@Reason)) WHERE HandoverId = @HandoverId;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

-- Cashier Cash Statement (2600 / 2601): hand-overs get their own column (given out negative, received positive)
DECLARE @cs NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID('dbo.usp_AccRpt_CashierStatement'));
IF @cs IS NOT NULL AND CHARINDEX(N'AS HandOver', @cs) = 0
BEGIN
    SET @cs = REPLACE(@cs, N'WHEN t.ReferenceType = ''PETTY_FLOAT''                                         THEN ''PETTY''',
                           N'WHEN t.ReferenceType = ''PETTY_FLOAT''                                         THEN ''PETTY''
               WHEN t.ReferenceType LIKE ''CASH[_]HANDOVER%''                                 THEN ''HANDOVER''');
    SET @cs = REPLACE(@cs, N'SUM(CASE WHEN c.Src = ''OTHER''    THEN c.Dr - c.Cr ELSE 0 END) AS Other,',
                           N'SUM(CASE WHEN c.Src = ''HANDOVER'' THEN c.Dr - c.Cr ELSE 0 END) AS HandOver,
           SUM(CASE WHEN c.Src = ''OTHER''    THEN c.Dr - c.Cr ELSE 0 END) AS Other,');
    SET @cs = STUFF(@cs, PATINDEX(N'%CREATE%PROCEDURE%', @cs), 6, N'ALTER');
    EXEC sys.sp_executesql @cs;
END
GO

-- a database patched by an earlier draft of this script: match both hand-over reference types
DECLARE @cs2 NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID('dbo.usp_AccRpt_CashierStatement'));
IF CHARINDEX(N'WHEN t.ReferenceType = ''CASH_HANDOVER''', @cs2) > 0
BEGIN
    SET @cs2 = REPLACE(@cs2, N'WHEN t.ReferenceType = ''CASH_HANDOVER''                                       THEN', N'WHEN t.ReferenceType LIKE ''CASH[_]HANDOVER%''                                 THEN');
    SET @cs2 = STUFF(@cs2, PATINDEX(N'%CREATE%PROCEDURE%', @cs2), 6, N'ALTER');
    EXEC sys.sp_executesql @cs2;
END
GO

PRINT 'Script 2602 applied: cash hand-over between users.';
