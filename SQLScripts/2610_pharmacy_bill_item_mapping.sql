-- ============================================================================================================
-- 2610  Pharmacy > Purchase Order / GRN > Read bill: item mapping confirmed by the user.
--   After a bill is read, the user reviews every bill line against the Item Master in a popup (confirms, changes or leaves
--   out the item) and saves the mapping. PhBillItemAlias (SQLScripts/2367) is that mapping table: the supplier, the item
--   name as printed on the bill, the Item Master item, how often it was confirmed and when last. The next bill of the
--   supplier is matched from it first (also when OCR reads the name slightly differently).
--   Adds who confirmed a mapping and when; usp_Api_PhBill_Learn takes the user. Re-runnable.
-- ============================================================================================================
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF COL_LENGTH('dbo.PhBillItemAlias', 'ConfirmedBy') IS NULL ALTER TABLE dbo.PhBillItemAlias ADD ConfirmedBy INT NULL;
IF COL_LENGTH('dbo.PhBillItemAlias', 'ConfirmedOn') IS NULL ALTER TABLE dbo.PhBillItemAlias ADD ConfirmedOn DATETIME NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.extended_properties WHERE class = 1 AND major_id = OBJECT_ID('dbo.PhBillItemAlias') AND minor_id = 0 AND name = 'MS_Description')
    EXEC sys.sp_addextendedproperty @name = N'MS_Description',
         @value = N'Read bill item mapping: how a supplier prints an item (BillText, upper case) -> the Item Master item, confirmed by users (Hits = times confirmed). SupplierId 0 = any supplier.',
         @level0type = N'SCHEMA', @level0name = N'dbo', @level1type = N'TABLE', @level1name = N'PhBillItemAlias';
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_PhBill_Learn @CompanyId INT, @SupplierId INT = NULL, @Pairs NVARCHAR(MAX), @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @P TABLE (BillText NVARCHAR(200), ItemId INT);
    INSERT @P SELECT DISTINCT UPPER(LTRIM(RTRIM(LEFT(JSON_VALUE(value, '$.BillText'), 200)))), JSON_VALUE(value, '$.ItemId') FROM OPENJSON(@Pairs);
    DELETE p FROM @P p WHERE ISNULL(p.BillText, N'') = N'' OR NOT EXISTS (SELECT 1 FROM dbo.PhItem i WHERE i.ItemId = p.ItemId AND i.CompanyId = @CompanyId);
    DECLARE @S TABLE (SupplierId INT);
    INSERT @S VALUES (0);
    IF ISNULL(@SupplierId, 0) > 0 AND EXISTS (SELECT 1 FROM dbo.PhSupplier WHERE SupplierId = @SupplierId AND CompanyId = @CompanyId) INSERT @S VALUES (@SupplierId);
    MERGE dbo.PhBillItemAlias AS t
    USING (SELECT s.SupplierId, p.BillText, p.ItemId FROM @P p CROSS JOIN @S s) AS x
       ON t.CompanyId = @CompanyId AND t.SupplierId = x.SupplierId AND t.BillText = x.BillText
    WHEN MATCHED THEN UPDATE SET ItemId = x.ItemId, Hits = CASE WHEN t.ItemId = x.ItemId THEN t.Hits + 1 ELSE 1 END, LastUsed = GETDATE(),
                                 ConfirmedBy = ISNULL(@UserId, t.ConfirmedBy), ConfirmedOn = GETDATE()
    WHEN NOT MATCHED THEN INSERT (CompanyId, SupplierId, BillText, ItemId, ConfirmedBy, ConfirmedOn) VALUES (@CompanyId, x.SupplierId, x.BillText, x.ItemId, @UserId, GETDATE());
    SELECT @@ROWCOUNT AS Saved;
END
GO
PRINT 'Script 2610 applied: Read bill item mapping confirmed by the user (PhBillItemAlias ConfirmedBy / ConfirmedOn).';
GO
