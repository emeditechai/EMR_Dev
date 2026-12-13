/* ════════════════════════════════════════════════════════════════════════════════════════════════════════════
   2649  Pharmacy > Inventory > Opening Stock
   The stock a pharmacy already holds on the day it starts using the module (or a new store / branch starts).
   Same document as Stock Adjustment (PhAdjustment, Kind = 'OPENING'): draft -> submit -> approve (maker-checker),
   but each line brings a NEW batch (item, batch no, expiry, MRP, purchase rate, quantity) instead of picking one.
   On approval: the batch is found or created (same rule as a GRN: item + batch + MRP = one batch), stock comes in
   with ledger doc type 'OPEN' (reports already show it as "Opening stock"), and the books get
   Dr Pharmacy Inventory / Cr Opening Balance Difference.
   Re-runnable.
   ════════════════════════════════════════════════════════════════════════════════════════════════════════════ */
SET NOCOUNT ON;
GO

-- ── 1. lines can carry a batch that does not exist yet ─────────────────────────────────────────────────────
IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.PhAdjustmentDtl') AND name = 'BatchId' AND is_nullable = 0)
    ALTER TABLE dbo.PhAdjustmentDtl ALTER COLUMN BatchId INT NULL;
IF COL_LENGTH('dbo.PhAdjustmentDtl', 'BatchNo') IS NULL      ALTER TABLE dbo.PhAdjustmentDtl ADD BatchNo NVARCHAR(30) NULL;
IF COL_LENGTH('dbo.PhAdjustmentDtl', 'MfgDate') IS NULL      ALTER TABLE dbo.PhAdjustmentDtl ADD MfgDate DATE NULL;
IF COL_LENGTH('dbo.PhAdjustmentDtl', 'ExpiryDate') IS NULL   ALTER TABLE dbo.PhAdjustmentDtl ADD ExpiryDate DATE NULL;
IF COL_LENGTH('dbo.PhAdjustmentDtl', 'Mrp') IS NULL          ALTER TABLE dbo.PhAdjustmentDtl ADD Mrp DECIMAL(12,2) NULL;            -- per pack
IF COL_LENGTH('dbo.PhAdjustmentDtl', 'PurchaseRate') IS NULL ALTER TABLE dbo.PhAdjustmentDtl ADD PurchaseRate DECIMAL(12,4) NULL;   -- per pack, before GST
IF COL_LENGTH('dbo.PhAdjustmentDtl', 'GstPercent') IS NULL   ALTER TABLE dbo.PhAdjustmentDtl ADD GstPercent DECIMAL(5,2) NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.PhAdjustmentDtl') AND name = 'IX_PhAdjustmentDtl_Adjustment')
    CREATE INDEX IX_PhAdjustmentDtl_Adjustment ON dbo.PhAdjustmentDtl (AdjustmentId);
GO

-- ── 2. number series 'OPEN' for every branch that numbers pharmacy documents ───────────────────────────────
INSERT dbo.PhNumberSeries (CompanyId, BranchId, DocType, DocName, Prefix)
SELECT s.CompanyId, s.BranchId, 'OPEN', N'Opening Stock', 'OPS'
  FROM (SELECT DISTINCT CompanyId, BranchId FROM dbo.PhNumberSeries) s
 WHERE NOT EXISTS (SELECT 1 FROM dbo.PhNumberSeries x WHERE x.BranchId = s.BranchId AND x.DocType = 'OPEN');
GO

-- ── 3. save a draft opening stock document ─────────────────────────────────────────────────────────────────
-- @Lines: [{ "ItemId", "BatchNo", "MfgDate", "ExpiryDate", "Mrp" (per pack), "Rate" (per pack, before GST), "Qty" (sale units), "Remarks" }]
-- Answers Id, Error. Each problem names the line ("Line 3: ...").
CREATE OR ALTER PROCEDURE dbo.usp_Api_PhInv_SaveOpening
    @Id INT, @CompanyId INT, @BranchId INT, @UserId INT, @DocDate DATE, @Remarks NVARCHAR(4000) = NULL, @Lines NVARCHAR(MAX), @StoreId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @StoreId = ISNULL(@StoreId, dbo.fn_PhDefaultStore(@BranchId, 'RECEIVE'));
    IF @StoreId IS NULL OR dbo.fn_PhStoreOk(@BranchId, @StoreId, 'ANY') = 0 BEGIN SELECT 0 AS Id, N'Choose a store of this branch.' AS Error; RETURN; END;
    IF @DocDate IS NULL OR @DocDate > CAST(GETDATE() AS DATE) BEGIN SELECT 0 AS Id, N'The opening date cannot be in the future.' AS Error; RETURN; END;

    DECLARE @L TABLE (Seq INT PRIMARY KEY, ItemId INT, BatchNo NVARCHAR(60), MfgDate DATE, ExpiryDate DATE, Mrp DECIMAL(18,4), Rate DECIMAL(18,4), Qty DECIMAL(18,6), Remarks NVARCHAR(4000),
                      ItemOk BIT, ItemName NVARCHAR(300), Conv INT, Gst DECIMAL(5,2));
    INSERT @L (Seq, ItemId, BatchNo, MfgDate, ExpiryDate, Mrp, Rate, Qty, Remarks)
    SELECT CAST(j.[key] AS INT) + 1, TRY_CAST(JSON_VALUE(j.value, '$.ItemId') AS INT), NULLIF(UPPER(LTRIM(RTRIM(JSON_VALUE(j.value, '$.BatchNo')))), N''),
           TRY_CAST(JSON_VALUE(j.value, '$.MfgDate') AS DATE), TRY_CAST(JSON_VALUE(j.value, '$.ExpiryDate') AS DATE),
           TRY_CAST(JSON_VALUE(j.value, '$.Mrp') AS DECIMAL(18,4)), TRY_CAST(JSON_VALUE(j.value, '$.Rate') AS DECIMAL(18,4)), TRY_CAST(JSON_VALUE(j.value, '$.Qty') AS DECIMAL(18,6)),
           NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.Remarks'))), N'')
      FROM OPENJSON(@Lines) j;
    UPDATE l SET ItemOk = 1, ItemName = i.ItemName, Conv = CASE WHEN i.ConversionQty > 0 THEN i.ConversionQty ELSE 1 END, Gst = h.GstPercent
      FROM @L l JOIN dbo.PhItem i ON i.ItemId = l.ItemId AND i.CompanyId = @CompanyId AND i.IsActive = 1 LEFT JOIN dbo.PhHsn h ON h.HsnId = i.HsnId;

    IF NOT EXISTS (SELECT 1 FROM @L) BEGIN SELECT 0 AS Id, N'Add at least one item.' AS Error; RETURN; END;
    DECLARE @err NVARCHAR(500) = (SELECT TOP 1 CONCAT(N'Line ', Seq, N' (', ISNULL(ItemName, N'item'), N'): ',
            CASE WHEN ItemOk IS NULL THEN N'the item was not found or is inactive.'
                 WHEN BatchNo IS NULL THEN N'enter the batch number.'
                 WHEN LEN(BatchNo) > 30 THEN N'the batch number can have at most 30 characters.'
                 WHEN ExpiryDate IS NULL THEN N'enter the expiry date.'
                 WHEN MfgDate IS NOT NULL AND MfgDate >= ExpiryDate THEN N'the manufacturing date must be before the expiry date.'
                 WHEN MfgDate IS NOT NULL AND MfgDate > CAST(GETDATE() AS DATE) THEN N'the manufacturing date cannot be in the future.'
                 WHEN Mrp IS NULL OR Mrp <= 0 THEN N'enter the MRP.'
                 WHEN Mrp > 9999999999 THEN N'the MRP is too large.'
                 WHEN Rate IS NULL OR Rate < 0 THEN N'enter the purchase rate (0 or more).'
                 WHEN Rate > Mrp THEN N'the purchase rate is more than the MRP.'
                 WHEN Qty IS NULL OR Qty <= 0 THEN N'enter the quantity.'
                 WHEN Qty <> ROUND(Qty, 3) THEN N'the quantity can have at most 3 decimals.' END)
        FROM @L
       WHERE ItemOk IS NULL OR BatchNo IS NULL OR LEN(BatchNo) > 30 OR ExpiryDate IS NULL OR (MfgDate IS NOT NULL AND (MfgDate >= ExpiryDate OR MfgDate > CAST(GETDATE() AS DATE)))
          OR Mrp IS NULL OR Mrp <= 0 OR Mrp > 9999999999 OR Rate IS NULL OR Rate < 0 OR Rate > Mrp OR Qty IS NULL OR Qty <= 0 OR Qty <> ROUND(Qty, 3)
       ORDER BY Seq);
    IF @err IS NOT NULL BEGIN SELECT 0 AS Id, @err AS Error; RETURN; END;

    -- the same batch twice on this document
    SET @err = (SELECT TOP 1 CONCAT(N'Line ', b.Seq, N' (', b.ItemName, N'): batch ', b.BatchNo, N' with this MRP is already on line ', a.Seq, N'. Put the whole quantity on one line.')
                  FROM @L a JOIN @L b ON b.ItemId = a.ItemId AND b.BatchNo = a.BatchNo AND b.Mrp = a.Mrp AND b.Seq > a.Seq ORDER BY b.Seq);
    IF @err IS NOT NULL BEGIN SELECT 0 AS Id, @err AS Error; RETURN; END;
    -- a known batch must keep its expiry
    SET @err = (SELECT TOP 1 CONCAT(N'Line ', l.Seq, N' (', l.ItemName, N'): batch ', l.BatchNo, N' is already known with expiry ', FORMAT(b.ExpiryDate, 'MMM-yyyy'), N'. Check the batch number and expiry.')
                  FROM @L l JOIN dbo.PhBatch b ON b.ItemId = l.ItemId AND b.BatchNo = l.BatchNo AND b.Mrp = l.Mrp WHERE b.ExpiryDate <> l.ExpiryDate ORDER BY l.Seq);
    IF @err IS NOT NULL BEGIN SELECT 0 AS Id, @err AS Error; RETURN; END;
    -- a batch already in stock in this store is corrected with Stock Adjustment, not opening stock
    SET @err = (SELECT TOP 1 CONCAT(N'Line ', l.Seq, N' (', l.ItemName, N'): batch ', l.BatchNo, N' is already in stock in this store (', FORMAT(s.QtyOnHand, '0.##'),
                                    N'). Use Stock Adjustment to correct it.')
                  FROM @L l JOIN dbo.PhBatch b ON b.ItemId = l.ItemId AND b.BatchNo = l.BatchNo AND b.Mrp = l.Mrp
                  JOIN dbo.PhStoreStock s ON s.BatchId = b.BatchId AND s.StoreId = @StoreId WHERE s.QtyOnHand <> 0 ORDER BY l.Seq);
    IF @err IS NOT NULL BEGIN SELECT 0 AS Id, @err AS Error; RETURN; END;
    -- or already on another open opening document for this store
    SET @err = (SELECT TOP 1 CONCAT(N'Line ', l.Seq, N' (', l.ItemName, N'): batch ', l.BatchNo, N' is already on opening stock ', ISNULL(a.DocNo, CONCAT(N'draft #', a.AdjustmentId)), N'.')
                  FROM @L l JOIN dbo.PhAdjustmentDtl d ON d.ItemId = l.ItemId AND d.BatchNo = l.BatchNo AND d.Mrp = l.Mrp
                  JOIN dbo.PhAdjustment a ON a.AdjustmentId = d.AdjustmentId
                 WHERE a.Kind = 'OPENING' AND a.Status IN ('DRAFT', 'SUBMITTED') AND a.BranchId = @BranchId AND a.StoreId = @StoreId AND a.AdjustmentId <> ISNULL(@Id, 0) ORDER BY l.Seq);
    IF @err IS NOT NULL BEGIN SELECT 0 AS Id, @err AS Error; RETURN; END;

    BEGIN TRY
        BEGIN TRAN;
        IF @Id > 0
        BEGIN
            IF ISNULL((SELECT Status FROM dbo.PhAdjustment WITH (UPDLOCK) WHERE AdjustmentId = @Id AND CompanyId = @CompanyId AND BranchId = @BranchId AND Kind = 'OPENING'), '') <> 'DRAFT'
            BEGIN ROLLBACK; SELECT 0 AS Id, N'Only a draft can be changed.' AS Error; RETURN; END;
            UPDATE dbo.PhAdjustment SET DocDate = @DocDate, Remarks = LEFT(@Remarks, 300), StoreId = @StoreId, ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE AdjustmentId = @Id;
            DELETE dbo.PhAdjustmentDtl WHERE AdjustmentId = @Id;
        END
        ELSE
        BEGIN
            INSERT dbo.PhAdjustment (CompanyId, BranchId, Kind, DocDate, ReasonId, Remarks, StoreId, CreatedBy)
            VALUES (@CompanyId, @BranchId, 'OPENING', @DocDate, NULL, LEFT(@Remarks, 300), @StoreId, @UserId);
            SET @Id = CAST(SCOPE_IDENTITY() AS INT);
        END
        INSERT dbo.PhAdjustmentDtl (AdjustmentId, BatchId, ItemId, QtyChange, UnitCost, Remarks, BatchNo, MfgDate, ExpiryDate, Mrp, PurchaseRate, GstPercent)
        SELECT @Id, NULL, ItemId, Qty, ROUND(Rate / Conv, 4), LEFT(Remarks, 200), BatchNo, MfgDate, ExpiryDate, Mrp, Rate, Gst FROM @L ORDER BY Seq;
        COMMIT;
        SELECT @Id AS Id, CAST(NULL AS NVARCHAR(500)) AS Error;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        THROW;
    END CATCH
END
GO

-- ── 4. one opening stock document: 1 header (no row = not found), 2 lines ──────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_PhInv_GetOpening @CompanyId INT, @BranchId INT, @Id INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.PhAdjustment WHERE AdjustmentId = @Id AND CompanyId = @CompanyId AND BranchId = @BranchId AND Kind = 'OPENING') SET @Id = -1;
    SELECT a.AdjustmentId Id, a.StoreId, (SELECT StoreName FROM dbo.PhStore WHERE StoreId = a.StoreId) StoreName, a.Kind, a.DocNo, a.DocDate, a.Status, a.ReasonId,
           CAST(N'Opening stock' AS NVARCHAR(100)) ReasonName, a.Remarks, a.ActionRemarks, a.PlusValue, a.MinusValue, a.CreatedBy,
           (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = a.CreatedBy) CreatedByName, a.CreatedDate,
           (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = a.ApprovedBy) ApprovedByName, a.ApprovedDate
      FROM dbo.PhAdjustment a WHERE a.AdjustmentId = @Id;
    SELECT x.AdjustmentDtlId LineId, x.ItemId, i.ItemName, i.ItemCode, df.ShortName FormShort, su.UomCode SaleUom, pu.UomCode PurchaseUom,
           CASE WHEN i.ConversionQty > 0 THEN i.ConversionQty ELSE 1 END ConversionQty, i.PackSize,
           x.BatchId, ISNULL(x.BatchNo, b.BatchNo) BatchNo, x.MfgDate, ISNULL(x.ExpiryDate, b.ExpiryDate) ExpiryDate, ISNULL(x.Mrp, b.Mrp) Mrp,
           ISNULL(x.PurchaseRate, b.PurchaseRate) PurchaseRate, ISNULL(x.GstPercent, h.GstPercent) GstPercent, x.QtyChange Qty, x.UnitCost, x.Remarks
      FROM dbo.PhAdjustmentDtl x JOIN dbo.PhItem i ON i.ItemId = x.ItemId LEFT JOIN dbo.PhBatch b ON b.BatchId = x.BatchId
      JOIN dbo.PhUom su ON su.UomId = i.SaleUomId JOIN dbo.PhUom pu ON pu.UomId = i.PurchaseUomId LEFT JOIN dbo.PhDosageForm df ON df.DosageFormId = i.DosageFormId
      LEFT JOIN dbo.PhHsn h ON h.HsnId = i.HsnId
     WHERE x.AdjustmentId = @Id ORDER BY x.AdjustmentDtlId;
END
GO

-- ── 5. has this branch started? (banner "start with opening stock") ────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_PhInv_OpeningStatus @CompanyId INT, @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.PhStock WHERE BranchId = @BranchId AND QtyOnHand <> 0) THEN 1 ELSE 0 END AS BIT) HasStock,
           (SELECT COUNT(*) FROM dbo.PhAdjustment WHERE CompanyId = @CompanyId AND BranchId = @BranchId AND Kind = 'OPENING' AND Status = 'APPROVED') Approved,
           (SELECT COUNT(*) FROM dbo.PhAdjustment WHERE CompanyId = @CompanyId AND BranchId = @BranchId AND Kind = 'OPENING' AND Status IN ('DRAFT', 'SUBMITTED')) Pending,
           ISNULL((SELECT SUM(PlusValue) FROM dbo.PhAdjustment WHERE CompanyId = @CompanyId AND BranchId = @BranchId AND Kind = 'OPENING' AND Status = 'APPROVED'), 0) ApprovedValue;
END
GO

-- ── 6. items by code / barcode, for a file of opening stock (Excel / CSV) ──────────────────────────────────
-- @Codes: ["ITM001", "8901234567890", ...]. One row per code that matches an active stocked item (code first, then barcode).
CREATE OR ALTER PROCEDURE dbo.usp_Api_PhInv_OpeningItems @CompanyId INT, @BranchId INT, @Codes NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @C TABLE (Code NVARCHAR(100) PRIMARY KEY);
    INSERT @C SELECT DISTINCT LEFT(LTRIM(RTRIM(value)), 100) FROM OPENJSON(@Codes) WHERE LTRIM(RTRIM(ISNULL(value, N''))) <> N'';
    SELECT c.Code, f.ItemId, f.ItemCode, f.ItemName, f.FormShort, f.PackSize, f.PurchaseUom, f.SaleUom, f.ConversionQty, f.GstPercent, f.LastRate, f.LastMrp
      FROM @C c
     CROSS APPLY (SELECT TOP 1 t.* FROM dbo.fn_PhTxnItemInfo(@CompanyId, @BranchId) t
                   WHERE t.IsActive = 1 AND (t.ItemCode = c.Code OR t.Barcode = c.Code) ORDER BY CASE WHEN t.ItemCode = c.Code THEN 0 ELSE 1 END, t.ItemId) f;
END
GO

-- ── 7. submit / approve / reject / cancel: opening stock creates its batches on approval ──────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_PhInv_AdjustmentAction @CompanyId INT, @BranchId INT, @UserId INT, @Id INT, @Action VARCHAR(10), @Remarks NVARCHAR(4000) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRAN;
        DECLARE @status VARCHAR(10), @kind VARCHAR(10), @maker INT, @method NVARCHAR(100), @ddate DATE, @w1 NVARCHAR(100), @no NVARCHAR(40);
        SELECT @status = Status, @kind = Kind, @maker = CreatedBy, @method = DisposalMethod, @ddate = DisposalDate, @w1 = Witness1
          FROM dbo.PhAdjustment WITH (UPDLOCK) WHERE AdjustmentId = @Id AND CompanyId = @CompanyId AND BranchId = @BranchId;
        IF @status IS NULL BEGIN ROLLBACK; SELECT N'Not found.' AS Error; RETURN; END;
        IF @Action = 'submit'
        BEGIN
            IF @status <> 'DRAFT' BEGIN ROLLBACK; SELECT N'Only a draft can be submitted.' AS Error; RETURN; END;
            IF NOT EXISTS (SELECT 1 FROM dbo.PhAdjustmentDtl WHERE AdjustmentId = @Id) BEGIN ROLLBACK; SELECT N'The document has no lines.' AS Error; RETURN; END;
            IF @kind = 'WRITEOFF' AND (LTRIM(RTRIM(ISNULL(@method, N''))) = N'' OR @ddate IS NULL OR LTRIM(RTRIM(ISNULL(@w1, N''))) = N'')
            BEGIN ROLLBACK; SELECT N'Enter how and when the stock is destroyed and at least one witness before submitting.' AS Error; RETURN; END;
            DECLARE @dt VARCHAR(10) = CASE @kind WHEN 'WRITEOFF' THEN 'WOF' WHEN 'OPENING' THEN 'OPEN' ELSE 'ADJ' END;
            IF @dt = 'OPEN' AND NOT EXISTS (SELECT 1 FROM dbo.PhNumberSeries WHERE BranchId = @BranchId AND DocType = 'OPEN')
                INSERT dbo.PhNumberSeries (CompanyId, BranchId, DocType, DocName, Prefix) VALUES (@CompanyId, @BranchId, 'OPEN', N'Opening Stock', 'OPS');
            DECLARE @tdy DATE = CAST(GETDATE() AS DATE);
            EXEC dbo.usp_Ph_NextNumber @BranchId = @BranchId, @DocType = @dt, @DocDate = @tdy, @DocNo = @no OUTPUT;
            UPDATE dbo.PhAdjustment SET Status = 'SUBMITTED', DocNo = @no, SubmittedBy = @UserId, SubmittedDate = GETDATE() WHERE AdjustmentId = @Id;
        END
        ELSE IF @Action = 'approve'
        BEGIN
            IF @status <> 'SUBMITTED' BEGIN ROLLBACK; SELECT N'Only a submitted document can be approved.' AS Error; RETURN; END;
            IF @maker = @UserId BEGIN ROLLBACK; SELECT N'You made this document; another user must approve it.' AS Error; RETURN; END;
            SET @no = (SELECT DocNo FROM dbo.PhAdjustment WHERE AdjustmentId = @Id);
            DECLARE @store INT = (SELECT StoreId FROM dbo.PhAdjustment WHERE AdjustmentId = @Id);
            DECLARE @mt VARCHAR(10) = CASE @kind WHEN 'WRITEOFF' THEN 'WOF' WHEN 'OPENING' THEN 'OPEN' ELSE 'ADJ' END;
            IF @kind = 'OPENING'
            BEGIN
                SET @store = ISNULL(@store, dbo.fn_PhDefaultStore(@BranchId, 'RECEIVE'));
                -- checks again: things may have changed since the draft was saved
                DECLARE @oerr NVARCHAR(500) = (SELECT TOP 1 CONCAT(i.ItemName, N' batch ', d.BatchNo, N' is already known with expiry ', FORMAT(b.ExpiryDate, 'MMM-yyyy'), N'. Reject it and correct the expiry.')
                      FROM dbo.PhAdjustmentDtl d JOIN dbo.PhItem i ON i.ItemId = d.ItemId JOIN dbo.PhBatch b ON b.ItemId = d.ItemId AND b.BatchNo = d.BatchNo AND b.Mrp = d.Mrp
                     WHERE d.AdjustmentId = @Id AND b.ExpiryDate <> d.ExpiryDate ORDER BY d.AdjustmentDtlId);
                IF @oerr IS NULL
                    SET @oerr = (SELECT TOP 1 CONCAT(i.ItemName, N' batch ', d.BatchNo, N' is now in stock in this store. Reject this line and use Stock Adjustment.')
                      FROM dbo.PhAdjustmentDtl d JOIN dbo.PhItem i ON i.ItemId = d.ItemId JOIN dbo.PhBatch b ON b.ItemId = d.ItemId AND b.BatchNo = d.BatchNo AND b.Mrp = d.Mrp
                      JOIN dbo.PhStoreStock s ON s.BatchId = b.BatchId AND s.StoreId = @store WHERE d.AdjustmentId = @Id AND s.QtyOnHand <> 0 ORDER BY d.AdjustmentDtlId);
                IF @oerr IS NOT NULL BEGIN ROLLBACK; SELECT @oerr AS Error; RETURN; END;
                -- batches: same item + batch + MRP is the same batch (as on a GRN)
                INSERT dbo.PhBatch (CompanyId, ItemId, BatchNo, MfgDate, ExpiryDate, Mrp, PurchaseRate, LandedCost, GstPercent, SupplierId, CreatedBy)
                SELECT @CompanyId, d.ItemId, d.BatchNo, d.MfgDate, d.ExpiryDate, d.Mrp, d.PurchaseRate, d.UnitCost, ISNULL(d.GstPercent, 0), NULL, @UserId
                  FROM dbo.PhAdjustmentDtl d
                 WHERE d.AdjustmentId = @Id AND NOT EXISTS (SELECT 1 FROM dbo.PhBatch b WHERE b.ItemId = d.ItemId AND b.BatchNo = d.BatchNo AND b.Mrp = d.Mrp);
                UPDATE d SET BatchId = b.BatchId FROM dbo.PhAdjustmentDtl d JOIN dbo.PhBatch b ON b.ItemId = d.ItemId AND b.BatchNo = d.BatchNo AND b.Mrp = d.Mrp WHERE d.AdjustmentId = @Id;
                UPDATE b SET LandedCost = d.UnitCost                            -- cost of this stock for valuation, as a GRN does
                  FROM dbo.PhBatch b JOIN dbo.PhAdjustmentDtl d ON d.BatchId = b.BatchId WHERE d.AdjustmentId = @Id;
            END
            DECLARE @A TABLE (Rn INT IDENTITY PRIMARY KEY, BatchId INT, Qty DECIMAL(14,3), Cost DECIMAL(12,4));
            INSERT @A (BatchId, Qty, Cost) SELECT BatchId, QtyChange, UnitCost FROM dbo.PhAdjustmentDtl WHERE AdjustmentId = @Id ORDER BY AdjustmentDtlId;
            DECLARE @rn INT = (SELECT MIN(Rn) FROM @A), @b INT, @q DECIMAL(14,3);
            WHILE @rn IS NOT NULL
            BEGIN
                SELECT @b = BatchId, @q = Qty FROM @A WHERE Rn = @rn;
                EXEC dbo.usp_PhStock_Move @BranchId = @BranchId, @BatchId = @b, @Qty = @q, @DocType = @mt, @DocId = @Id, @DocNo = @no, @UserId = @UserId, @AllowNegative = 0,
                     @StoreId = @store;
                SET @rn = (SELECT MIN(Rn) FROM @A WHERE Rn > @rn);
            END
            UPDATE dbo.PhAdjustment SET Status = 'APPROVED', ApprovedBy = @UserId, ApprovedDate = GETDATE(), ActionRemarks = @Remarks, StoreId = ISNULL(StoreId, @store),
                   PlusValue = ISNULL((SELECT ROUND(SUM(CAST(Qty AS DECIMAL(38,18)) * Cost), 2) FROM @A WHERE Qty > 0), 0),
                   MinusValue = ISNULL((SELECT ROUND(-SUM(CAST(Qty AS DECIMAL(38,18)) * Cost), 2) FROM @A WHERE Qty < 0), 0)
             WHERE AdjustmentId = @Id;
            EXEC dbo.usp_Ph_PostInventoryLedger @Kind = 'ADJ', @RefId = @Id, @UserId = @UserId;
        END
        ELSE IF @Action = 'reject'
        BEGIN
            IF @status <> 'SUBMITTED' BEGIN ROLLBACK; SELECT N'Only a submitted document can be rejected.' AS Error; RETURN; END;
            IF @maker = @UserId BEGIN ROLLBACK; SELECT N'You made this document; another user must decide on it.' AS Error; RETURN; END;
            IF LTRIM(RTRIM(ISNULL(@Remarks, N''))) = N'' BEGIN ROLLBACK; SELECT N'Give the reason for rejecting.' AS Error; RETURN; END;
            UPDATE dbo.PhAdjustment SET Status = 'REJECTED', ApprovedBy = @UserId, ApprovedDate = GETDATE(), ActionRemarks = @Remarks WHERE AdjustmentId = @Id;
        END
        ELSE IF @Action = 'cancel'
        BEGIN
            IF @status NOT IN ('DRAFT', 'SUBMITTED') BEGIN ROLLBACK; SELECT N'Only a draft or submitted document can be cancelled.' AS Error; RETURN; END;
            UPDATE dbo.PhAdjustment SET Status = 'CANCELLED', ActionRemarks = ISNULL(@Remarks, ActionRemarks), ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE AdjustmentId = @Id;
        END
        ELSE BEGIN ROLLBACK; SELECT N'Unknown action.' AS Error; RETURN; END;
        COMMIT;
        SELECT CAST(NULL AS NVARCHAR(500)) AS Error;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        IF ERROR_NUMBER() BETWEEN 51000 AND 54999 BEGIN SELECT ERROR_MESSAGE() AS Error; RETURN; END;
        THROW;
    END CATCH
END
GO

-- ── 8. books: opening stock is Dr Pharmacy Inventory / Cr Opening Balance Difference ──────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Ph_PostInventoryLedger
    @Kind   VARCHAR(10),     -- ADJ (PhAdjustment, any kind incl. OPENING) | TRFLOSS (PhTransfer)
    @RefId  INT,
    @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @inv INT = (SELECT TOP 1 LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerName = 'Pharmacy Inventory'),
            @adj INT = (SELECT TOP 1 LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerName = 'Pharmacy Stock Adjustment'),
            @wof INT = (SELECT TOP 1 LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerName = 'Pharmacy Expiry & Damage Write-off'),
            @obd INT = (SELECT TOP 1 LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerName = 'Opening Balance Difference');
    IF @inv IS NULL OR @adj IS NULL OR @wof IS NULL THROW 51300, 'Accounts ledgers for pharmacy inventory are missing (run SQLScripts/2349).', 1;
    DECLARE @co INT, @br INT, @date DATETIME, @no NVARCHAR(40), @kindDoc VARCHAR(10), @plus DECIMAL(18,2), @minus DECIMAL(18,2), @lines NVARCHAR(MAX), @narr NVARCHAR(400),
            @tid BIGINT, @vno NVARCHAR(50), @other INT, @ref NVARCHAR(50);
    IF @Kind = 'ADJ'
    BEGIN
        SELECT @co = CompanyId, @br = BranchId, @date = ISNULL(ApprovedDate, GETDATE()), @no = DocNo, @kindDoc = Kind, @plus = PlusValue, @minus = MinusValue
        FROM dbo.PhAdjustment WHERE AdjustmentId = @RefId AND Status = 'APPROVED';
        IF @co IS NULL OR (@plus = 0 AND @minus = 0) RETURN;
        IF @kindDoc = 'OPENING' AND @obd IS NULL THROW 51301, 'The accounts ledger "Opening Balance Difference" is missing (run SQLScripts/2322).', 1;
        SET @other = CASE @kindDoc WHEN 'WRITEOFF' THEN @wof WHEN 'OPENING' THEN @obd ELSE @adj END;
        SET @ref = CASE @kindDoc WHEN 'WRITEOFF' THEN 'PH_WRITEOFF' WHEN 'PHYSICAL' THEN 'PH_PHYSICAL' WHEN 'OPENING' THEN 'PH_OPENING' ELSE 'PH_ADJUST' END;
        SET @narr = CONCAT(CASE @kindDoc WHEN 'WRITEOFF' THEN N'Pharmacy expiry / damage write-off ' WHEN 'PHYSICAL' THEN N'Pharmacy physical stock difference '
                                         WHEN 'OPENING' THEN N'Pharmacy opening stock ' ELSE N'Pharmacy stock adjustment ' END, @no);
        SET @lines = (SELECT * FROM (VALUES
                (@inv, @plus, @minus, N'Stock at cost'),
                (@other, @minus, @plus, CASE @kindDoc WHEN 'WRITEOFF' THEN N'Written off' WHEN 'OPENING' THEN N'Opening stock brought in' ELSE N'Found excess / short' END)) v (LedgerId, Dr, Cr, Narration)
            WHERE v.Dr > 0 OR v.Cr > 0 FOR JSON PATH);
        -- one ledger may carry both directions: net them per ledger
        SET @lines = (SELECT LedgerId, CASE WHEN SUM(Dr - Cr) > 0 THEN SUM(Dr - Cr) ELSE 0 END Dr, CASE WHEN SUM(Dr - Cr) < 0 THEN -SUM(Dr - Cr) ELSE 0 END Cr, MIN(Narration) Narration
                      FROM OPENJSON(@lines) WITH (LedgerId INT, Dr DECIMAL(18,2), Cr DECIMAL(18,2), Narration NVARCHAR(300)) GROUP BY LedgerId HAVING SUM(Dr - Cr) <> 0 FOR JSON PATH);
        IF @lines IS NULL RETURN;
        EXEC dbo.usp_Acc_PostVoucher @VoucherTypeCode = 'JRN', @TransactionDate = @date, @CompanyId = @co, @BranchId = @br, @ReferenceType = @ref, @ReferenceId = @RefId,
             @Narration = @narr, @LinesJson = @lines, @IsManual = 0, @UserId = @UserId, @TransactionId = @tid OUTPUT, @VoucherNo = @vno OUTPUT;
    END
    ELSE IF @Kind = 'TRFLOSS'
    BEGIN
        SELECT @co = CompanyId, @br = ToBranchId, @date = ReceiveDate, @no = TransferNo, @minus = VarianceValue FROM dbo.PhTransfer WHERE TransferId = @RefId AND Status = 'RECEIVED';
        IF @co IS NULL OR @minus = 0 RETURN;
        SET @narr = CONCAT(N'Pharmacy transfer ', @no, N': short received in transit');
        SET @lines = (SELECT * FROM (VALUES (@adj, CASE WHEN @minus > 0 THEN @minus ELSE 0 END, CASE WHEN @minus < 0 THEN -@minus ELSE 0 END, N'Transit difference'),
                                            (@inv, CASE WHEN @minus < 0 THEN -@minus ELSE 0 END, CASE WHEN @minus > 0 THEN @minus ELSE 0 END, N'Stock at cost')) v (LedgerId, Dr, Cr, Narration) FOR JSON PATH);
        EXEC dbo.usp_Acc_PostVoucher @VoucherTypeCode = 'JRN', @TransactionDate = @date, @CompanyId = @co, @BranchId = @br, @ReferenceType = 'PH_TRFLOSS', @ReferenceId = @RefId,
             @Narration = @narr, @LinesJson = @lines, @IsManual = 0, @UserId = @UserId, @TransactionId = @tid OUTPUT, @VoucherNo = @vno OUTPUT;
    END
END;
GO

-- ── 9. Reports > Pharmacy > adjustments: name opening stock, read draft batch data ────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_PhRpt_Adjustments
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(10) = NULL, @Kind VARCHAR(10) = NULL, @CategoryId INT = NULL, @ManufacturerId INT = NULL,
    @Schedule VARCHAR(10) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL, @SupplierId INT = NULL, @StoreId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%';
    SELECT ROW_NUMBER() OVER (ORDER BY a.DocDate, a.AdjustmentId, d.AdjustmentDtlId) AS Rn, a.AdjustmentId, br.BranchCode, (SELECT StoreName FROM dbo.PhStore WHERE StoreId = a.StoreId) AS StoreName, a.DocNo, a.DocDate,
           CASE a.Kind WHEN 'WRITEOFF' THEN N'Write-off' WHEN 'PHYSICAL' THEN N'Physical count' WHEN 'OPENING' THEN N'Opening stock' ELSE N'Adjustment' END AS KindName,
           CASE WHEN a.Kind = 'OPENING' THEN N'Opening stock' ELSE rs.ReasonName END AS ReasonName,
           i.ItemName, b.BatchNo, b.ExpiryDate, d.QtyChange, d.UnitCost, ROUND(d.QtyChange * d.UnitCost, 2) AS Value, d.Remarks,
           a.DisposalMethod, (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = a.CreatedBy) AS MadeBy,
           (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = a.ApprovedBy) AS ApprovedBy, CAST(a.ApprovedDate AS DATE) AS ApprovedDate
      INTO #R
      FROM dbo.PhAdjustmentDtl d JOIN dbo.PhAdjustment a ON a.AdjustmentId = d.AdjustmentId JOIN dbo.PhItem i ON i.ItemId = d.ItemId
      JOIN dbo.PhBatch b ON b.BatchId = d.BatchId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId LEFT JOIN dbo.PhReason rs ON rs.ReasonId = a.ReasonId
     WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId) AND a.Status = 'APPROVED' AND a.DocDate BETWEEN @From AND @To AND (@StoreId IS NULL OR a.StoreId = @StoreId)
       AND (@Option IS NULL OR a.Kind = @Option)
       AND (@Search IS NULL OR a.DocNo LIKE @like OR i.ItemName LIKE @like OR b.BatchNo LIKE @like OR rs.ReasonName LIKE @like);

    SELECT COUNT(DISTINCT AdjustmentId) AS Docs, COUNT(*) AS Lines, ISNULL(SUM(CASE WHEN Value > 0 THEN Value END), 0) AS PlusValue,
           ISNULL(SUM(CASE WHEN Value < 0 THEN -Value END), 0) AS MinusValue, ISNULL(SUM(Value), 0) AS NetValue
      FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(QtyChange) AS QtyChange, SUM(Value) AS Value FROM #R;
END
GO

-- ── 9b. document list: opening stock shows its store where the others show the reason ─────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_PhInv_Adjustments @CompanyId INT, @BranchId INT, @Kind VARCHAR(10), @Status VARCHAR(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP 500 a.AdjustmentId Id, a.DocNo, a.DocDate, a.Status,
           CASE WHEN a.Kind = 'OPENING' THEN (SELECT StoreName FROM dbo.PhStore WHERE StoreId = a.StoreId) ELSE r.ReasonName END Party, a.Remarks Ref,
           (SELECT COUNT(*) FROM dbo.PhAdjustmentDtl d WHERE d.AdjustmentId = a.AdjustmentId) Lines,
           ISNULL((SELECT SUM(d.QtyChange * d.UnitCost) FROM dbo.PhAdjustmentDtl d WHERE d.AdjustmentId = a.AdjustmentId), 0) Value,
           a.CreatedBy, (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = a.CreatedBy) CreatedByName
      FROM dbo.PhAdjustment a LEFT JOIN dbo.PhReason r ON r.ReasonId = a.ReasonId
     WHERE a.CompanyId = @CompanyId AND a.BranchId = @BranchId AND a.Kind = @Kind AND (@Status IS NULL OR a.Status = @Status) ORDER BY a.AdjustmentId DESC;
END
GO

-- ── 10. Approval Matrix module and the page Pharmacy > Inventory > Opening Stock ──────────────────────────
MERGE dbo.ApprovalModule AS t
USING (VALUES ('PHARMACY.OPENINGSTOCK', N'Pharmacy Opening Stock', 105)) s (Code, Name, Sort)
ON t.Module_Code = s.Code
WHEN NOT MATCHED THEN INSERT (Module_Code, Module_Name, Sort_Order, IsActive) VALUES (s.Code, s.Name, s.Sort, 1);
GO

DECLARE @co INT, @menu INT, @page INT, @view INT, @ctl INT, @act NVARCHAR(60), @cc VARCHAR(30), @ct NVARCHAR(150), @cs INT, @ca NVARCHAR(200);
SELECT @menu = Menu_ID, @co = CompanyId FROM dbo.MenuMaster WHERE Menu_Code = 'PHARMACY.INVENTORY';
IF @menu IS NULL THROW 51990, 'Menu PHARMACY.INVENTORY is missing (run SQLScripts/2349 first).', 1;
EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = @co, @Menu_ID = @menu, @Page_Code = N'PHARMACY.OPENINGSTOCK', @Title = N'Opening Stock', @Controller = N'PhOpeningStock', @Action = N'Index',
     @Show_In_Menu = 1, @Sort_Order = 35, @Icon = N'bi bi-box-arrow-in-down me-2', @Route_Values = NULL, @Link_Target = NULL, @UserId = NULL, @Page_ID = @page OUTPUT;
SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
DECLARE a CURSOR LOCAL FAST_FORWARD FOR SELECT value FROM STRING_SPLIT(N'Index,Form,Print,ItemSearch', ',');
OPEN a; FETCH NEXT FROM a INTO @act;
WHILE @@FETCH_STATUS = 0 BEGIN EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'PhOpeningStock', @Action = @act, @Source = 'SEED'; FETCH NEXT FROM a INTO @act; END
CLOSE a; DEALLOCATE a;
DECLARE @controls TABLE (Control VARCHAR(30), Title NVARCHAR(150), Sort INT, Acts NVARCHAR(200));
INSERT @controls VALUES
 ('SAVE',    N'Enter / edit a draft opening stock (and read a file of it)', 20, N'Save,Resolve'),
 ('SUBMIT',  N'Submit for approval', 30, N'Submit'),
 ('APPROVE', N'Approve (batches created, stock in, posted to the books)', 40, N'Approve'),
 ('REJECT',  N'Reject', 50, N'Reject'),
 ('CANCEL',  N'Cancel a draft / submitted opening stock', 60, N'Cancel');
DECLARE k CURSOR LOCAL FAST_FORWARD FOR SELECT Control, Title, Sort, Acts FROM @controls;
OPEN k; FETCH NEXT FROM k INTO @cc, @ct, @cs, @ca;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @ctl = NULL;
    EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = @cc, @Title = @ct, @Sort_Order = @cs, @Control_ID = @ctl OUTPUT;
    DECLARE a CURSOR LOCAL FAST_FORWARD FOR SELECT value FROM STRING_SPLIT(@ca, ',');
    OPEN a; FETCH NEXT FROM a INTO @act;
    WHILE @@FETCH_STATUS = 0 BEGIN EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'POST', @Controller = N'PhOpeningStock', @Action = @act, @Source = 'SEED'; FETCH NEXT FROM a INTO @act; END
    CLOSE a; DEALLOCATE a;
    FETCH NEXT FROM k INTO @cc, @ct, @cs, @ca;
END
CLOSE k; DEALLOCATE k;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO

PRINT 'Script 2649 applied: Pharmacy > Inventory > Opening Stock (new batches on approval, ledger OPEN, Dr Pharmacy Inventory / Cr Opening Balance Difference).';
GO
