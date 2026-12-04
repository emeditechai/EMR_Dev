-- ====================================================================================================
-- Migration: 2603_collection_registers_user_wise_petty.sql
-- User-wise petty expenses (2601: no counter, paid from the user's own cash, Dr expense / Cr Cash Account in the user's name)
-- in the cash hand-over of the collection registers. They read petty expenses through an INNER JOIN to the counter, so an
-- expense with no counter was left out. Now it is read too (LEFT JOIN), with "User-wise (no counter)" as its counter, and
-- comes off the hand-over of the user who entered it, like any petty expense:
--   usp_Api_Report_ConsolidatedCollection   Reports > Consolidated Collection Register
--   usp_Api_LabReport_B2CCollectionRegister Reports > LAB > B2C Collection Register
--   usp_Api_LabReport_CashierClosing        Reports > LAB > Cashier Day-end Closing
--   usp_Api_Report_DailyCollectionRegister  Reports > OPD > Daily Collection Register
-- The expenses are filtered by their own branch already. Patched in place; safe to re-run.
-- ====================================================================================================
SET NOCOUNT ON;
DECLARE @p SYSNAME, @x NVARCHAR(400), @def NVARCHAR(MAX);
DECLARE @t TABLE (ProcName SYSNAME, Piece NVARCHAR(400));
INSERT INTO @t VALUES
    (N'usp_Api_Report_ConsolidatedCollection', N'c.CounterName, e.VoucherNo,'),
    (N'usp_Api_LabReport_B2CCollectionRegister', N'CAST(e.ExpenseDate AS DATETIME), c.CounterName, e.VoucherNo,'),
    (N'usp_Api_LabReport_CashierClosing', N'e.VoucherNo, NULL, NULL, c.CounterName, NULLIF(LTRIM(RTRIM(e.PayeeName)), ''''),'),
    (N'usp_Api_Report_DailyCollectionRegister', N'NULL, NULL, NULL, NULL, c.CounterName, NULL, NULLIF(LTRIM(RTRIM(e.PayeeName)), ''''),');

DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT ProcName, Piece FROM @t;
OPEN c;
FETCH NEXT FROM c INTO @p, @x;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @def = OBJECT_DEFINITION(OBJECT_ID(N'dbo.' + @p));
    IF @def IS NOT NULL AND CHARINDEX(N'User-wise (no counter)', @def) = 0
       AND CHARINDEX(N'INNER JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = e.CounterId', @def) > 0 AND CHARINDEX(@x, @def) > 0
    BEGIN
        SET @def = REPLACE(@def, N'INNER JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = e.CounterId',
                                 N'LEFT JOIN dbo.Acc_PettyCashCounter c ON c.CounterId = e.CounterId   -- 2603: user-wise expenses have no counter');
        SET @def = REPLACE(@def, @x, REPLACE(@x, N'c.CounterName', N'ISNULL(c.CounterName, N''User-wise (no counter)'')'));
        SET @def = STUFF(@def, PATINDEX(N'%CREATE%PROCEDURE%', @def), 6, N'ALTER');
        EXEC sys.sp_executesql @def;
        PRINT CONCAT('2603: ', @p, ' patched.');
    END
    FETCH NEXT FROM c INTO @p, @x;
END
CLOSE c; DEALLOCATE c;
PRINT 'Script 2603 applied: user-wise petty expenses in the collection registers.';
