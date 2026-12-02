-- Migration: 2590_b2c_register_petty_counter_balance.sql
-- Reports > LAB > B2C Collection Register (usp_Api_LabReport_B2CCollectionRegister), result set 9 "petty cash counters":
--   the counter balance summed every ledger line of the counter's petty cash ledger, cancelled vouchers included
--   (IsActive = 0 / Status 'C'), so a counter could show a negative balance and a "to replenish" above its float.
--   Now only posted, active vouchers count - as the Petty Cash Counters screen and the Cash Book.
-- Patched in place (OBJECT_DEFINITION), idempotent.
SET NOCOUNT ON;
DECLARE @def NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID('dbo.usp_Api_LabReport_B2CCollectionRegister'));
DECLARE @old NVARCHAR(200) = N'WHERE d.LedgerId = c.LedgerId AND t.BranchId = c.BranchId) b';
DECLARE @new NVARCHAR(200) = N'WHERE d.LedgerId = c.LedgerId AND t.BranchId = c.BranchId AND t.IsActive = 1 AND t.Status = ''P'') b';
IF @def IS NOT NULL AND CHARINDEX(@old, @def) > 0
BEGIN
    SET @def = REPLACE(@def, @old, @new);
    DECLARE @p INT = PATINDEX(N'%CREATE%PROCEDURE%', @def);
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC sys.sp_executesql @def;
    PRINT 'Script 2590 applied: B2C Collection Register - petty counter balance counts posted vouchers only.';
END
ELSE
    PRINT 'Script 2590: already applied (or procedure not found).';
