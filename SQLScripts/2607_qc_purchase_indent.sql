-- ============================================================================================================
-- Migration: 2607_qc_purchase_indent.sql   (after 2498, 2499, 2500)
-- Quality & Compliance > Stock Management > Purchase Indents: a store asks for items to be BOUGHT (the existing Indents
-- page asks another store for stock). Document type PIN, number QPI/<branch>/<fy>/nnnnn.
--   Draft -> Submit -> Approve / Reject (another user; auto-approved when Stock settings do not require PO approval) ->
--   "Create purchase order" (Purchase Orders, against the indent: its pending quantities, one supplier per order - an indent
--   can be split over several orders) -> Part ordered -> fully ordered (closed by itself) / Close (the rest not needed).
--   InvDocLine.DoneBaseQty of a PIN line = quantity on its purchase orders that are not cancelled (usp_Inv_PinRecalc, run when
--   an order is saved or cancelled). An order cannot order more of an indent line than is still to be ordered. An indent
--   with an order against it cannot be cancelled - close it.
--   Replaces (from 2499 / 2498): ufn_Inv_DocTypeName, usp_Inv_NextNumber, usp_Api_QcInv_DocGet, usp_Api_QcInv_DocSave,
--   usp_Api_QcInv_DocAction. Goods receipt: the item's minimum shelf life is no longer enforced (user request; an expired lot
--   is still refused). Page QC.STOCK.PINDENT (ADD, SUBMIT, APPROVE, CANCEL, CLOSE); no role granted.
--   Errors 53621-53623, 53674. Safe to re-run.
-- ============================================================================================================
SET NOCOUNT ON;
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID(N'dbo.InvDoc', N'U') IS NULL
BEGIN
    RAISERROR('Script 2607 needs scripts 2498-2500 first. Nothing was changed.', 16, 1);
    SET NOEXEC ON;
END
GO

-- the new document type
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_InvDoc_Type' AND definition LIKE '%PIN%')
BEGIN
    IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_InvDoc_Type') ALTER TABLE dbo.InvDoc DROP CONSTRAINT CK_InvDoc_Type;
    ALTER TABLE dbo.InvDoc ADD CONSTRAINT CK_InvDoc_Type CHECK (DocType IN ('OPN', 'PO', 'GRN', 'PRET', 'IND', 'ISS', 'ADJ', 'CNT', 'PIN'));
END
GO

CREATE OR ALTER FUNCTION dbo.ufn_Inv_DocTypeName (@DocType VARCHAR(6))
RETURNS NVARCHAR(40)
AS
BEGIN
    RETURN CASE @DocType WHEN 'OPN' THEN N'Opening stock' WHEN 'PO' THEN N'Purchase order' WHEN 'GRN' THEN N'Goods receipt' WHEN 'PRET' THEN N'Purchase return'
        WHEN 'IND' THEN N'Indent' WHEN 'PIN' THEN N'Purchase indent' WHEN 'ISS' THEN N'Issue / transfer' WHEN 'ISSO' THEN N'Issue out' WHEN 'ISSI' THEN N'Issue received'
        WHEN 'ADJ' THEN N'Adjustment' WHEN 'CNT' THEN N'Stock count' WHEN 'CONS' THEN N'Test consumption' ELSE @DocType END;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Inv_NextNumber @BranchId INT, @DocType VARCHAR(6), @DocDate DATE, @DocNo NVARCHAR(40) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @y INT = CASE WHEN MONTH(@DocDate) >= 4 THEN YEAR(@DocDate) ELSE YEAR(@DocDate) - 1 END, @no INT;
    DECLARE @fy CHAR(4) = RIGHT(CAST(@y AS VARCHAR(4)), 2) + RIGHT(CAST(@y + 1 AS VARCHAR(4)), 2);
    DECLARE @prefix VARCHAR(4) = CASE @DocType WHEN 'OPN' THEN 'QOS' WHEN 'PO' THEN 'QPO' WHEN 'GRN' THEN 'QGR' WHEN 'PRET' THEN 'QPR'
                                              WHEN 'IND' THEN 'QIN' WHEN 'PIN' THEN 'QPI' WHEN 'ISS' THEN 'QIS' WHEN 'ADJ' THEN 'QAD' WHEN 'CNT' THEN 'QSC' END;
    IF @prefix IS NULL THROW 53500, 'Unknown stock document type.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.InvDocCounter WITH (UPDLOCK, HOLDLOCK) WHERE BranchId = @BranchId AND DocType = @DocType AND FinYear = @fy)
        INSERT dbo.InvDocCounter (BranchId, DocType, FinYear, LastNo) VALUES (@BranchId, @DocType, @fy, 0);
    UPDATE dbo.InvDocCounter SET @no = LastNo = LastNo + 1 WHERE BranchId = @BranchId AND DocType = @DocType AND FinYear = @fy;
    DECLARE @bc NVARCHAR(20) = ISNULL((SELECT NULLIF(LTRIM(RTRIM(BranchCode)), '') FROM dbo.Branchmaster WHERE BranchID = @BranchId), CAST(@BranchId AS NVARCHAR(10)));
    SET @DocNo = CONCAT(@prefix, '/', @bc, '/', @fy, '/', RIGHT('00000' + CAST(@no AS VARCHAR(12)), 5));
END;
GO

-- ═════ A purchase indent's ordered quantities and status (inside the caller's transaction) ═══════════════════
CREATE OR ALTER PROCEDURE dbo.usp_Inv_PinRecalc @PinId INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.InvDoc WHERE DocId = @PinId AND DocType = 'PIN') RETURN;
    UPDATE l SET DoneBaseQty = ISNULL((SELECT SUM(pl.BaseQty) FROM dbo.InvDocLine pl JOIN dbo.InvDoc p ON p.DocId = pl.DocId
                                      WHERE pl.RefLineId = l.LineId AND p.DocType = 'PO' AND p.RefDocId = @PinId AND p.Status <> 'CANCELLED'), 0)
    FROM dbo.InvDocLine l WHERE l.DocId = @PinId;
    -- the status follows the orders, unless a user closed the indent (ClosedBy set)
    UPDATE d SET
        Status = CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.InvDocLine l WHERE l.DocId = d.DocId AND l.DoneBaseQty + 0.0001 < l.BaseQty) THEN 'CLOSED'
                      WHEN EXISTS (SELECT 1 FROM dbo.InvDocLine l WHERE l.DocId = d.DocId AND l.DoneBaseQty > 0) THEN 'PARTIAL' ELSE 'APPROVED' END,
        ClosedOn = CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.InvDocLine l WHERE l.DocId = d.DocId AND l.DoneBaseQty + 0.0001 < l.BaseQty) THEN ISNULL(d.ClosedOn, GETDATE()) END
    FROM dbo.InvDoc d
    WHERE d.DocId = @PinId AND (d.Status IN ('APPROVED', 'PARTIAL') OR (d.Status = 'CLOSED' AND d.ClosedBy IS NULL));
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_QcInv_DocGet @CompanyId INT, @BranchId INT, @DocId INT, @DocType VARCHAR(6) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    -- the screen's own document type only (a document of another type reads as not found)
    IF @DocType IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.InvDoc WHERE DocId = @DocId AND DocType = @DocType) SET @DocId = -1;
    SELECT d.*, s.StoreName, s.StoreCode, sb.BranchName AS StoreBranch, sb.Address AS BranchAddress, ts.StoreName AS ToStoreName, tb.BranchName AS ToBranchName,
           sp.SupplierName, sp.SupplierCode, sp.Gstin AS SupplierGstin, sp.Address AS SupplierAddress, sp.Phone AS SupplierPhone, sp.Email AS SupplierEmail,
           sp.IsApproved AS SupplierApproved, r.DocNo AS RefDocNo, r.DocType AS RefDocType, ar.ReasonName, c.CategoryName,
           dbo.ufn_Inv_DocTypeName(d.DocType) AS DocTypeName,
           dbo.ufn_Inv_UserName(d.CreatedBy) AS CreatedByName, dbo.ufn_Inv_UserName(d.SubmittedBy) AS SubmittedByName,
           dbo.ufn_Inv_UserName(d.ApprovedBy) AS ApprovedByName, dbo.ufn_Inv_UserName(d.RejectedBy) AS RejectedByName,
           dbo.ufn_Inv_UserName(d.PostedBy) AS PostedByName, dbo.ufn_Inv_UserName(d.ReceivedBy) AS ReceivedByName,
           dbo.ufn_Inv_UserName(d.CancelledBy) AS CancelledByName, dbo.ufn_Inv_UserName(d.ClosedBy) AS ClosedByName,
           CAST(CASE WHEN d.BranchId = @BranchId THEN 1 ELSE 0 END AS BIT) AS IsMine,
           CAST(CASE WHEN ts.BranchId = @BranchId THEN 1 ELSE 0 END AS BIT) AS IsToMine,
           cm.CompanyName
    FROM dbo.InvDoc d
    JOIN dbo.InvStore s ON s.StoreId = d.StoreId
    LEFT JOIN dbo.Branchmaster sb ON sb.BranchID = s.BranchId
    LEFT JOIN dbo.InvStore ts ON ts.StoreId = d.ToStoreId
    LEFT JOIN dbo.Branchmaster tb ON tb.BranchID = ts.BranchId
    LEFT JOIN dbo.InvSupplier sp ON sp.SupplierId = d.SupplierId
    LEFT JOIN dbo.InvDoc r ON r.DocId = d.RefDocId
    LEFT JOIN dbo.InvAdjReason ar ON ar.ReasonCode = d.ReasonCode
    LEFT JOIN dbo.InvItemCategory c ON c.CategoryId = d.CategoryId
    LEFT JOIN dbo.CompanyMaster cm ON cm.CompanyId = d.CompanyId
    WHERE d.DocId = @DocId AND d.CompanyId = @CompanyId AND (d.BranchId = @BranchId OR ts.BranchId = @BranchId);

    SELECT l.*, i.ItemCode, i.ItemName, i.PackSize, pu.UnitName AS PurchaseUnit, cu.UnitName AS ConsumptionUnit, i.HsnCode,
           i.IsLotTracked, i.IsExpiryTracked, ISNULL(lt.LotNo, l.LotNo) AS LotLabel, ISNULL(lt.ExpiryDate, l.ExpiryDate) AS LotExpiry, lt.Status AS LotStatus,
           ISNULL(b.Qty, 0) AS AvailableQty,
           CASE WHEN d.DocType IN ('PO', 'IND', 'PIN') THEN CASE WHEN l.BaseQty - l.DoneBaseQty > 0 THEN l.BaseQty - l.DoneBaseQty ELSE 0 END END AS PendingBaseQty,
           CASE WHEN d.DocType = 'CNT' AND l.CountedBaseQty IS NOT NULL THEN l.CountedBaseQty - ISNULL(l.SystemBaseQty, 0) END AS DiffBaseQty,
           CASE WHEN d.DocType = 'CNT' AND l.CountedBaseQty IS NOT NULL
                THEN CAST(ROUND((l.CountedBaseQty - ISNULL(l.SystemBaseQty, 0)) * dbo.ufn_Qc_ItemUnitCost(l.ItemId), 2) AS DECIMAL(18,2)) END AS DiffValue
    FROM dbo.InvDocLine l
    JOIN dbo.InvDoc d ON d.DocId = l.DocId
    JOIN dbo.InvItem i ON i.ItemId = l.ItemId
    JOIN dbo.InvUnit pu ON pu.UnitId = i.PurchaseUnitId JOIN dbo.InvUnit cu ON cu.UnitId = i.ConsumptionUnitId
    LEFT JOIN dbo.InvLot lt ON lt.LotId = l.LotId
    LEFT JOIN dbo.InvStockBalance b ON b.StoreId = d.StoreId AND b.LotId = l.LotId
    WHERE l.DocId = @DocId AND d.CompanyId = @CompanyId
    ORDER BY l.SeqNo, l.LineId;

    -- related documents (receipts of a PO, issues of an indent, the PO of a GRN ...)
    SELECT x.DocId, x.DocType, dbo.ufn_Inv_DocTypeName(x.DocType) AS DocTypeName, x.DocNo, x.DocDate, x.Status, x.NetAmount
    FROM dbo.InvDoc x
    WHERE x.CompanyId = @CompanyId AND (x.RefDocId = @DocId OR x.DocId = (SELECT RefDocId FROM dbo.InvDoc WHERE DocId = @DocId))
    ORDER BY x.DocDate, x.DocId;

    -- stock movements made by the document
    SELECT g.TxnOn, g.DocType, dbo.ufn_Inv_DocTypeName(g.DocType) AS MoveName, st.StoreName, i.ItemName, lt.LotNo, g.QtyIn, g.QtyOut, g.UnitCost, g.Value
    FROM dbo.InvStockLedger g JOIN dbo.InvStore st ON st.StoreId = g.StoreId JOIN dbo.InvItem i ON i.ItemId = g.ItemId JOIN dbo.InvLot lt ON lt.LotId = g.LotId
    WHERE g.DocId = @DocId AND g.DocType IN (SELECT DocType FROM dbo.InvDoc WHERE DocId = @DocId UNION ALL SELECT 'ISSO' UNION ALL SELECT 'ISSI')
      AND g.CompanyId = @CompanyId AND (g.DocType <> 'CONS')
    ORDER BY g.LedgerId;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_QcInv_DocSave
    @CompanyId INT, @BranchId INT, @UserId INT, @DocId INT = NULL, @DocType VARCHAR(6), @DocDate DATE = NULL,
    @StoreId INT, @ToStoreId INT = NULL, @SupplierId INT = NULL, @RefDocId INT = NULL, @SupplierInvNo NVARCHAR(50) = NULL,
    @SupplierInvDate DATE = NULL, @ExpectedDate DATE = NULL, @IsInterState BIT = 0, @ReasonCode VARCHAR(12) = NULL,
    @Priority VARCHAR(10) = NULL, @Terms NVARCHAR(1000) = NULL, @OtherCharges DECIMAL(18,2) = 0, @Remarks NVARCHAR(1000) = NULL,
    @Lines NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        DECLARE @msg NVARCHAR(500), @today DATE = CAST(GETDATE() AS DATE), @no NVARCHAR(40), @dir SMALLINT;
        SET @DocDate = ISNULL(@DocDate, @today);
        SET @OtherCharges = CASE WHEN @DocType = 'GRN' THEN ISNULL(@OtherCharges, 0) ELSE 0 END;
        IF @DocType NOT IN ('OPN', 'PO', 'GRN', 'PRET', 'IND', 'ISS', 'ADJ', 'PIN') THROW 53600, 'This document type cannot be saved here.', 1;
        IF @DocDate > @today THROW 53601, 'The document date cannot be in the future.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.InvStore WHERE StoreId = @StoreId AND CompanyId = @CompanyId AND BranchId = @BranchId AND IsDeleted = 0 AND Status = 1)
            THROW 53602, 'Select an active store of this branch.', 1;
        IF @DocType IN ('IND', 'ISS')
        BEGIN
            IF @ToStoreId IS NULL OR @ToStoreId = @StoreId THROW 53603, 'Select a different store to move the stock to / from.', 1;
            IF NOT EXISTS (SELECT 1 FROM dbo.InvStore WHERE StoreId = @ToStoreId AND CompanyId = @CompanyId AND IsDeleted = 0 AND Status = 1)
                THROW 53604, 'The other store is not active.', 1;
        END
        ELSE SET @ToStoreId = NULL;
        IF @DocType IN ('PO', 'GRN', 'PRET')
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM dbo.InvSupplier WHERE SupplierId = @SupplierId AND CompanyId = @CompanyId AND IsDeleted = 0 AND Status = 1)
                THROW 53605, 'Select an active supplier.', 1;
        END
        ELSE IF @DocType = 'PIN'
        BEGIN
            -- 2607: a purchase indent may name a preferred supplier (optional)
            IF @SupplierId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.InvSupplier WHERE SupplierId = @SupplierId AND CompanyId = @CompanyId AND IsDeleted = 0 AND Status = 1)
                THROW 53605, 'The preferred supplier is not active.', 1;
        END
        ELSE SET @SupplierId = NULL;
        IF @DocType = 'ADJ'
        BEGIN
            SELECT @dir = Direction FROM dbo.InvAdjReason WHERE ReasonCode = @ReasonCode AND IsActive = 1;
            IF @dir IS NULL THROW 53606, 'Select the reason for the adjustment.', 1;
        END
        ELSE IF @DocType <> 'PRET' SET @ReasonCode = NULL;

        -- reference document
        IF @RefDocId IS NOT NULL
        BEGIN
            IF @DocType = 'GRN' AND NOT EXISTS (SELECT 1 FROM dbo.InvDoc WHERE DocId = @RefDocId AND CompanyId = @CompanyId AND DocType = 'PO'
                                                 AND BranchId = @BranchId AND SupplierId = @SupplierId AND Status IN ('APPROVED', 'PARTIAL'))
                THROW 53607, 'The purchase order is not open for receipt (approved, same supplier, this branch).', 1;
            IF @DocType = 'PRET' AND NOT EXISTS (SELECT 1 FROM dbo.InvDoc WHERE DocId = @RefDocId AND CompanyId = @CompanyId AND DocType = 'GRN'
                                                  AND SupplierId = @SupplierId AND Status = 'POSTED')
                THROW 53608, 'The goods receipt is not a posted receipt of this supplier.', 1;
            IF @DocType = 'ISS' AND NOT EXISTS (SELECT 1 FROM dbo.InvDoc WHERE DocId = @RefDocId AND CompanyId = @CompanyId AND DocType = 'IND'
                                                 AND ToStoreId = @StoreId AND StoreId = @ToStoreId AND Status IN ('SUBMITTED', 'PARTIAL'))
                THROW 53609, 'The indent is not open, or was not raised on this store.', 1;
            -- 2607: a purchase order raised against an approved purchase indent of this branch (a draft of that order keeps its indent
            -- even when the indent is now fully ordered)
            IF @DocType = 'PO' AND NOT EXISTS (SELECT 1 FROM dbo.InvDoc p WHERE p.DocId = @RefDocId AND p.CompanyId = @CompanyId AND p.DocType = 'PIN' AND p.BranchId = @BranchId
                                                AND (p.Status IN ('APPROVED', 'PARTIAL')
                                                     OR (p.Status = 'CLOSED' AND p.ClosedBy IS NULL AND EXISTS (SELECT 1 FROM dbo.InvDoc x WHERE x.DocId = @DocId AND x.RefDocId = @RefDocId))))
                THROW 53621, 'The purchase indent is not open for ordering (approved, not fully ordered, this branch).', 1;
            IF @DocType NOT IN ('GRN', 'PRET', 'ISS', 'PO') SET @RefDocId = NULL;
        END

        -- lines
        CREATE TABLE #L (Seq INT IDENTITY(1,1), ItemId INT, LotId INT, LotNo NVARCHAR(50), ExpiryDate DATE, MfgDate DATE, UnitMode CHAR(1), Qty DECIMAL(18,4),
                         FreeQty DECIMAL(18,4), Rate DECIMAL(18,4), DiscPct DECIMAL(9,4), GstPct DECIMAL(9,4), RefLineId INT, Remarks NVARCHAR(300),
                         Factor DECIMAL(18,4), BaseQty DECIMAL(18,4), BaseFree DECIMAL(18,4), Gross DECIMAL(18,2), Disc DECIMAL(18,2), Taxable DECIMAL(18,2),
                         Gst DECIMAL(18,2), Amount DECIMAL(18,2));
        INSERT #L (ItemId, LotId, LotNo, ExpiryDate, MfgDate, UnitMode, Qty, FreeQty, Rate, DiscPct, GstPct, RefLineId, Remarks)
        SELECT j.ItemId, j.LotId, NULLIF(LTRIM(RTRIM(j.LotNo)), ''), j.ExpiryDate, j.MfgDate,
               CASE WHEN @DocType IN ('PO', 'GRN', 'PIN') THEN 'P' WHEN j.UnitMode = 'P' THEN 'P' ELSE 'C' END,
               ISNULL(j.Qty, 0), CASE WHEN @DocType = 'GRN' THEN ISNULL(j.FreeQty, 0) ELSE 0 END,
               CASE WHEN @DocType IN ('PO', 'GRN', 'PRET', 'OPN', 'PIN') THEN ISNULL(j.Rate, 0) ELSE 0 END,
               CASE WHEN @DocType IN ('PO', 'GRN', 'PRET') THEN ISNULL(j.DiscPct, 0) ELSE 0 END,
               CASE WHEN @DocType IN ('PO', 'GRN', 'PRET') THEN ISNULL(j.GstPct, 0) ELSE 0 END,
               j.RefLineId, NULLIF(LTRIM(RTRIM(j.Remarks)), '')
        FROM OPENJSON(@Lines) WITH (ItemId INT '$.ItemId', LotId INT '$.LotId', LotNo NVARCHAR(50) '$.LotNo', ExpiryDate DATE '$.ExpiryDate', MfgDate DATE '$.MfgDate',
                                   UnitMode CHAR(1) '$.UnitMode', Qty DECIMAL(18,4) '$.Qty', FreeQty DECIMAL(18,4) '$.FreeQty', Rate DECIMAL(18,4) '$.Rate',
                                   DiscPct DECIMAL(9,4) '$.DiscPct', GstPct DECIMAL(9,4) '$.GstPct', RefLineId INT '$.RefLineId', Remarks NVARCHAR(300) '$.Remarks') j;
        IF NOT EXISTS (SELECT 1 FROM #L) THROW 53610, 'Add at least one item.', 1;
        IF EXISTS (SELECT 1 FROM #L l LEFT JOIN dbo.InvItem i ON i.ItemId = l.ItemId AND i.CompanyId = @CompanyId AND i.IsDeleted = 0 WHERE i.ItemId IS NULL)
            THROW 53611, 'A line has an item that is not in the Item Master.', 1;
        IF EXISTS (SELECT 1 FROM #L WHERE Qty < 0 OR FreeQty < 0 OR Rate < 0 OR DiscPct < 0 OR DiscPct > 100 OR GstPct < 0 OR GstPct > 40)
            THROW 53612, 'Quantities, rates, discount and GST cannot be negative (discount up to 100 %, GST up to 40 %).', 1;
        IF EXISTS (SELECT 1 FROM #L WHERE Qty = 0 AND NOT (@DocType = 'GRN' AND FreeQty > 0))
            THROW 53613, 'Every line needs a quantity.', 1;

        UPDATE l SET Factor = CASE WHEN l.UnitMode = 'P' THEN i.PackSize ELSE 1 END FROM #L l JOIN dbo.InvItem i ON i.ItemId = l.ItemId;
        UPDATE #L SET BaseQty = Qty * Factor, BaseFree = FreeQty * Factor,
                      Gross = ROUND(Qty * Rate, 2);
        UPDATE #L SET Disc = ROUND(Gross * DiscPct / 100, 2);
        UPDATE #L SET Taxable = Gross - Disc;
        UPDATE #L SET Gst = ROUND(Taxable * GstPct / 100, 2);
        UPDATE #L SET Amount = Taxable + Gst;

        -- lot rules
        IF @DocType IN ('OPN', 'GRN')
        BEGIN
            UPDATE #L SET LotId = NULL;
            -- a goods receipt (supplier bill) needs the batch number and expiry of every line, whatever the item's tracking flags
            SELECT TOP 1 @msg = CASE
                WHEN (i.IsLotTracked = 1 OR @DocType = 'GRN') AND l.LotNo IS NULL THEN CONCAT(i.ItemName, N': the batch / lot number is required.')
                WHEN (i.IsExpiryTracked = 1 OR @DocType = 'GRN') AND l.ExpiryDate IS NULL THEN CONCAT(i.ItemName, N': the expiry date is required.')
                WHEN l.ExpiryDate IS NOT NULL AND l.ExpiryDate < @today THEN CONCAT(i.ItemName, N': this lot has already expired.')
                WHEN l.MfgDate IS NOT NULL AND l.MfgDate > @today THEN CONCAT(i.ItemName, N': the manufacturing date is in the future.')
                WHEN l.MfgDate IS NOT NULL AND l.ExpiryDate IS NOT NULL AND l.MfgDate >= l.ExpiryDate THEN CONCAT(i.ItemName, N': the manufacturing date must be before the expiry.')
                END
            FROM #L l JOIN dbo.InvItem i ON i.ItemId = l.ItemId
            WHERE ((i.IsLotTracked = 1 OR @DocType = 'GRN') AND l.LotNo IS NULL) OR ((i.IsExpiryTracked = 1 OR @DocType = 'GRN') AND l.ExpiryDate IS NULL)
               OR (l.ExpiryDate IS NOT NULL AND l.ExpiryDate < @today)
               OR (l.MfgDate IS NOT NULL AND (l.MfgDate > @today OR (l.ExpiryDate IS NOT NULL AND l.MfgDate >= l.ExpiryDate)));
            IF @msg IS NOT NULL THROW 53614, @msg, 1;
            UPDATE l SET LotNo = CASE WHEN i.IsLotTracked = 1 OR @DocType = 'GRN' THEN UPPER(l.LotNo) ELSE N'NA' END,
                         ExpiryDate = CASE WHEN i.IsExpiryTracked = 1 OR i.IsLotTracked = 1 OR @DocType = 'GRN' THEN l.ExpiryDate END
            FROM #L l JOIN dbo.InvItem i ON i.ItemId = l.ItemId;
        END
        ELSE IF @DocType IN ('PRET', 'ISS', 'ADJ')
        BEGIN
            IF EXISTS (SELECT 1 FROM #L l LEFT JOIN dbo.InvLot t ON t.LotId = l.LotId AND t.ItemId = l.ItemId AND t.CompanyId = @CompanyId WHERE t.LotId IS NULL)
                THROW 53615, 'Select the lot of every line.', 1;
            UPDATE l SET LotNo = t.LotNo, ExpiryDate = t.ExpiryDate FROM #L l JOIN dbo.InvLot t ON t.LotId = l.LotId;
            IF @DocType IN ('ISS', 'PRET') AND EXISTS (SELECT 1 FROM #L GROUP BY LotId HAVING COUNT(1) > 1)
                THROW 53616, 'A lot appears on two lines; enter it once.', 1;
        END
        ELSE UPDATE #L SET LotId = NULL, LotNo = NULL, ExpiryDate = NULL, MfgDate = NULL;

        -- reference lines
        IF @DocType = 'GRN'
        BEGIN
            IF @RefDocId IS NULL UPDATE #L SET RefLineId = NULL;
            ELSE IF EXISTS (SELECT 1 FROM #L l LEFT JOIN dbo.InvDocLine p ON p.LineId = l.RefLineId AND p.DocId = @RefDocId AND p.ItemId = l.ItemId
                            WHERE l.RefLineId IS NOT NULL AND p.LineId IS NULL)
                THROW 53617, 'A line does not match an item of the purchase order.', 1;
        END
        ELSE IF @DocType = 'ISS'
        BEGIN
            IF @RefDocId IS NULL UPDATE #L SET RefLineId = NULL;
            ELSE UPDATE l SET RefLineId = (SELECT TOP 1 p.LineId FROM dbo.InvDocLine p WHERE p.DocId = @RefDocId AND p.ItemId = l.ItemId ORDER BY p.SeqNo)
                 FROM #L l WHERE l.RefLineId IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.InvDocLine p WHERE p.LineId = l.RefLineId AND p.DocId = @RefDocId AND p.ItemId = l.ItemId);
        END
        ELSE IF @DocType = 'PO'
        BEGIN
            -- 2607: lines from a purchase indent point at its lines; extra items (no RefLineId) may be added; an indent line is not ordered beyond its quantity
            IF @RefDocId IS NULL UPDATE #L SET RefLineId = NULL;
            ELSE
            BEGIN
                IF EXISTS (SELECT 1 FROM #L l LEFT JOIN dbo.InvDocLine p ON p.LineId = l.RefLineId AND p.DocId = @RefDocId AND p.ItemId = l.ItemId
                           WHERE l.RefLineId IS NOT NULL AND p.LineId IS NULL)
                    THROW 53622, 'A line does not match an item of the purchase indent.', 1;
                SELECT TOP 1 @msg = CONCAT(i.ItemName, N': ordering ', CAST(CAST(x.Want / p.Factor AS DECIMAL(18,3)) AS NVARCHAR(30)), N' ', pu.UnitName,
                                           N' here, but only ', CAST(CAST(CASE WHEN p.BaseQty - x.Other > 0 THEN (p.BaseQty - x.Other) / p.Factor ELSE 0 END AS DECIMAL(18,3)) AS NVARCHAR(30)),
                                           N' is still to be ordered on the purchase indent.')
                FROM (SELECT l.RefLineId, SUM(l.BaseQty) AS Want,
                             ISNULL((SELECT SUM(ol.BaseQty) FROM dbo.InvDocLine ol JOIN dbo.InvDoc od ON od.DocId = ol.DocId
                                     WHERE ol.RefLineId = l.RefLineId AND od.DocType = 'PO' AND od.Status <> 'CANCELLED' AND od.DocId <> ISNULL(@DocId, 0)), 0) AS Other
                      FROM #L l WHERE l.RefLineId IS NOT NULL GROUP BY l.RefLineId) x
                JOIN dbo.InvDocLine p ON p.LineId = x.RefLineId JOIN dbo.InvItem i ON i.ItemId = p.ItemId JOIN dbo.InvUnit pu ON pu.UnitId = i.PurchaseUnitId
                WHERE x.Want + x.Other > p.BaseQty + 0.0001;
                IF @msg IS NOT NULL THROW 53623, @msg, 1;
            END
        END
        ELSE UPDATE #L SET RefLineId = NULL;

        DECLARE @taxable DECIMAL(18,2), @gst DECIMAL(18,2), @gross DECIMAL(18,2), @disc DECIMAL(18,2), @total DECIMAL(18,2), @net DECIMAL(18,2);
        SELECT @gross = ISNULL(SUM(Gross), 0), @disc = ISNULL(SUM(Disc), 0), @taxable = ISNULL(SUM(Taxable), 0), @gst = ISNULL(SUM(Gst), 0) FROM #L;
        SET @total = @taxable + @gst + @OtherCharges;
        SET @net = CASE WHEN @DocType IN ('PO', 'GRN', 'PRET') THEN ROUND(@total, 0) ELSE @total END;

        DECLARE @oldRef INT;
        BEGIN TRANSACTION;
        IF @DocId IS NULL OR @DocId = 0
        BEGIN
            EXEC dbo.usp_Inv_NextNumber @BranchId, @DocType, @DocDate, @no OUTPUT;
            INSERT dbo.InvDoc (CompanyId, BranchId, DocType, DocNo, DocDate, Status, StoreId, ToStoreId, SupplierId, RefDocId, SupplierInvNo, SupplierInvDate,
                               ExpectedDate, IsInterState, ReasonCode, Priority, Terms, GrossAmount, DiscountAmount, TaxableAmount, GstAmount, OtherCharges,
                               RoundOff, NetAmount, Remarks, CreatedBy)
            VALUES (@CompanyId, @BranchId, @DocType, @no, @DocDate, 'DRAFT', @StoreId, @ToStoreId, @SupplierId, @RefDocId, NULLIF(LTRIM(RTRIM(@SupplierInvNo)), ''),
                    @SupplierInvDate, @ExpectedDate, ISNULL(@IsInterState, 0), @ReasonCode, CASE WHEN @DocType IN ('IND', 'PIN') THEN ISNULL(NULLIF(@Priority, ''), 'Normal') END,
                    NULLIF(LTRIM(RTRIM(@Terms)), ''), @gross, @disc, @taxable, @gst, @OtherCharges, @net - @total, @net, NULLIF(LTRIM(RTRIM(@Remarks)), ''), @UserId);
            SET @DocId = SCOPE_IDENTITY();
        END
        ELSE
        BEGIN
            DECLARE @st VARCHAR(12), @ty VARCHAR(6), @br INT;
            SELECT @st = Status, @ty = DocType, @br = BranchId, @no = DocNo, @oldRef = RefDocId FROM dbo.InvDoc WITH (UPDLOCK) WHERE DocId = @DocId AND CompanyId = @CompanyId;
            IF @st IS NULL OR @br <> @BranchId THROW 53618, 'The document was not found in this branch.', 1;
            IF @ty <> @DocType THROW 53619, 'The document type cannot change.', 1;
            IF @st NOT IN ('DRAFT', 'REJECTED') THROW 53620, 'Only a draft (or a rejected document) can be edited.', 1;
            UPDATE dbo.InvDoc SET DocDate = @DocDate, Status = 'DRAFT', StoreId = @StoreId, ToStoreId = @ToStoreId, SupplierId = @SupplierId, RefDocId = @RefDocId,
                   SupplierInvNo = NULLIF(LTRIM(RTRIM(@SupplierInvNo)), ''), SupplierInvDate = @SupplierInvDate, ExpectedDate = @ExpectedDate,
                   IsInterState = ISNULL(@IsInterState, 0), ReasonCode = @ReasonCode,
                   Priority = CASE WHEN @DocType IN ('IND', 'PIN') THEN ISNULL(NULLIF(@Priority, ''), 'Normal') END, Terms = NULLIF(LTRIM(RTRIM(@Terms)), ''),
                   GrossAmount = @gross, DiscountAmount = @disc, TaxableAmount = @taxable, GstAmount = @gst, OtherCharges = @OtherCharges,
                   RoundOff = @net - @total, NetAmount = @net, Remarks = NULLIF(LTRIM(RTRIM(@Remarks)), ''),
                   SubmittedBy = NULL, SubmittedOn = NULL, RejectedBy = NULL, RejectedOn = NULL, ModifiedBy = @UserId, ModifiedOn = GETDATE()
            WHERE DocId = @DocId;
            DELETE FROM dbo.InvDocLine WHERE DocId = @DocId;
        END
        INSERT dbo.InvDocLine (DocId, SeqNo, ItemId, LotId, LotNo, ExpiryDate, MfgDate, UnitMode, Factor, Qty, FreeQty, BaseQty, BaseFreeQty, Sign, Rate, DiscPct, GstPct,
                               GrossAmount, DiscountAmount, TaxableAmount, GstAmount, LineAmount, RefLineId, Remarks)
        SELECT @DocId, Seq, ItemId, LotId, LotNo, ExpiryDate, MfgDate, UnitMode, Factor, Qty, FreeQty, BaseQty, BaseFree, CASE WHEN @DocType = 'ADJ' THEN @dir ELSE 1 END,
               Rate, DiscPct, GstPct, Gross, Disc, Taxable, Gst, Amount, RefLineId, Remarks
        FROM #L ORDER BY Seq;
        -- 2607: the purchase indent(s) this order draws on: ordered quantities and status
        IF @DocType = 'PO'
        BEGIN
            IF @RefDocId IS NOT NULL EXEC dbo.usp_Inv_PinRecalc @RefDocId;
            IF @oldRef IS NOT NULL AND @oldRef <> ISNULL(@RefDocId, 0) EXEC dbo.usp_Inv_PinRecalc @oldRef;
        END
        COMMIT TRANSACTION;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @DocId AS DocId, @no AS DocNo, 'DRAFT' AS Status;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, CAST(ERROR_MESSAGE() AS NVARCHAR(600)) AS Error; ELSE THROW;
    END CATCH
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_QcInv_DocAction
    @CompanyId INT, @BranchId INT, @UserId INT, @IsSuperAdmin BIT = 0, @DocId INT, @Action VARCHAR(20), @Remarks NVARCHAR(500) = NULL, @Data NVARCHAR(MAX) = NULL,
    @DocType VARCHAR(6) = NULL   -- the screen's document type: a document of another type is refused
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        DECLARE @type VARCHAR(6), @st VARCHAR(12), @br INT, @toBr INT, @maker INT, @needApproval BIT, @now DATETIME = GETDATE(), @msg NVARCHAR(500), @ref INT;
        SET @Action = UPPER(LTRIM(RTRIM(@Action)));
        SET @Remarks = NULLIF(LTRIM(RTRIM(@Remarks)), '');
        BEGIN TRANSACTION;
        SELECT @type = d.DocType, @st = d.Status, @br = d.BranchId, @toBr = ts.BranchId, @maker = ISNULL(d.SubmittedBy, d.CreatedBy), @ref = d.RefDocId
        FROM dbo.InvDoc d WITH (UPDLOCK, HOLDLOCK) LEFT JOIN dbo.InvStore ts ON ts.StoreId = d.ToStoreId
        WHERE d.DocId = @DocId AND d.CompanyId = @CompanyId;
        IF @type IS NULL OR (@DocType IS NOT NULL AND @type <> @DocType) THROW 53650, 'The document was not found.', 1;

        -- who may act: the document's own branch; receiving an issue / answering an indent: the other store's branch
        IF @Action = 'RECEIVE' OR (@type = 'IND' AND @Action IN ('REJECT', 'CLOSE'))
        BEGIN
            IF ISNULL(@toBr, -1) <> @BranchId THROW 53651, 'Switch to the receiving / supplying branch to do this.', 1;
        END
        ELSE IF @br <> @BranchId THROW 53651, 'Switch to the document''s branch to do this.', 1;

        SELECT @needApproval = CASE @type WHEN 'PO' THEN PoApprovalRequired WHEN 'PIN' THEN PoApprovalRequired WHEN 'ADJ' THEN AdjApprovalRequired WHEN 'CNT' THEN CountApprovalRequired ELSE 0 END
        FROM dbo.ufn_Inv_Settings(@CompanyId);

        IF @Action = 'COUNTS'
        BEGIN
            IF @type <> 'CNT' OR @st <> 'DRAFT' THROW 53652, 'Counts can be entered only on a draft stock count.', 1;
            UPDATE l SET CountedBaseQty = j.CountedQty, Remarks = NULLIF(LTRIM(RTRIM(ISNULL(j.Remarks, l.Remarks))), '')
            FROM dbo.InvDocLine l
            JOIN OPENJSON(ISNULL(@Data, '[]')) WITH (LineId INT '$.LineId', CountedQty DECIMAL(18,4) '$.CountedQty', Remarks NVARCHAR(300) '$.Remarks') j ON j.LineId = l.LineId
            WHERE l.DocId = @DocId;
            IF EXISTS (SELECT 1 FROM dbo.InvDocLine WHERE DocId = @DocId AND CountedBaseQty < 0) THROW 53653, 'A counted quantity cannot be negative.', 1;
            -- lots found that were not on the sheet
            INSERT dbo.InvDocLine (DocId, SeqNo, ItemId, LotId, LotNo, ExpiryDate, UnitMode, Factor, Qty, BaseQty, SystemBaseQty, CountedBaseQty, Remarks)
            SELECT @DocId, ISNULL((SELECT MAX(SeqNo) FROM dbo.InvDocLine WHERE DocId = @DocId), 0) + ROW_NUMBER() OVER (ORDER BY j.LotId),
                   t.ItemId, t.LotId, t.LotNo, t.ExpiryDate, 'C', 1, 0, 0,
                   ISNULL((SELECT b.Qty FROM dbo.InvStockBalance b JOIN dbo.InvDoc d ON d.StoreId = b.StoreId WHERE d.DocId = @DocId AND b.LotId = t.LotId), 0),
                   j.CountedQty, N'Added during count'
            FROM OPENJSON(ISNULL(@Data, '[]')) WITH (LineId INT '$.LineId', LotId INT '$.LotId', CountedQty DECIMAL(18,4) '$.CountedQty') j
            JOIN dbo.InvLot t ON t.LotId = j.LotId AND t.CompanyId = @CompanyId
            WHERE j.LineId IS NULL AND j.CountedQty IS NOT NULL AND j.CountedQty >= 0
              AND NOT EXISTS (SELECT 1 FROM dbo.InvDocLine x WHERE x.DocId = @DocId AND x.LotId = j.LotId);
            UPDATE dbo.InvDoc SET ModifiedBy = @UserId, ModifiedOn = @now, Remarks = ISNULL(@Remarks, Remarks) WHERE DocId = @DocId;
        END
        ELSE IF @Action = 'SUBMIT'
        BEGIN
            IF @type NOT IN ('PO', 'IND', 'ADJ', 'CNT', 'PIN') THROW 53654, 'This document is not submitted for approval; post it instead.', 1;
            IF @st NOT IN ('DRAFT', 'REJECTED') THROW 53655, 'Only a draft can be submitted.', 1;
            IF @type = 'CNT' AND NOT EXISTS (SELECT 1 FROM dbo.InvDocLine WHERE DocId = @DocId AND CountedBaseQty IS NOT NULL)
                THROW 53656, 'Enter the counted quantity of at least one line.', 1;
            UPDATE dbo.InvDoc SET Status = 'SUBMITTED', SubmittedBy = @UserId, SubmittedOn = @now, RejectedBy = NULL, RejectedOn = NULL, RejectReason = NULL WHERE DocId = @DocId;
            IF @needApproval = 0 AND @type IN ('PO', 'ADJ', 'CNT', 'PIN')
            BEGIN
                UPDATE dbo.InvDoc SET Status = 'APPROVED', ApprovedBy = @UserId, ApprovedOn = @now WHERE DocId = @DocId;
                IF @type IN ('ADJ', 'CNT') EXEC dbo.usp_Inv_DocPost @DocId, @UserId;
            END
        END
        ELSE IF @Action IN ('APPROVE', 'REJECT') AND @type <> 'IND'
        BEGIN
            IF @type NOT IN ('PO', 'ADJ', 'CNT', 'PIN') THROW 53657, 'This document has no approval step.', 1;
            IF @st <> 'SUBMITTED' THROW 53658, 'Only a submitted document can be approved or rejected.', 1;
            IF @maker = @UserId AND ISNULL(@IsSuperAdmin, 0) = 0 THROW 53659, 'You raised this document; another user must approve or reject it.', 1;
            IF @Action = 'REJECT'
            BEGIN
                IF @Remarks IS NULL THROW 53660, 'Give the reason for rejecting.', 1;
                UPDATE dbo.InvDoc SET Status = 'REJECTED', RejectedBy = @UserId, RejectedOn = @now, RejectReason = @Remarks WHERE DocId = @DocId;
            END
            ELSE
            BEGIN
                UPDATE dbo.InvDoc SET Status = 'APPROVED', ApprovedBy = @UserId, ApprovedOn = @now WHERE DocId = @DocId;
                IF @type IN ('ADJ', 'CNT') EXEC dbo.usp_Inv_DocPost @DocId, @UserId;
            END
        END
        ELSE IF @Action = 'REJECT' AND @type = 'IND'
        BEGIN
            IF @st <> 'SUBMITTED' THROW 53661, 'Only an indent not yet issued against can be rejected; close it instead.', 1;
            IF @Remarks IS NULL THROW 53660, 'Give the reason for rejecting.', 1;
            UPDATE dbo.InvDoc SET Status = 'REJECTED', RejectedBy = @UserId, RejectedOn = @now, RejectReason = @Remarks WHERE DocId = @DocId;
        END
        ELSE IF @Action = 'POST'
        BEGIN
            IF @type NOT IN ('OPN', 'GRN', 'PRET') THROW 53662, 'This document is not posted directly.', 1;
            IF @st <> 'DRAFT' THROW 53663, 'Only a draft can be posted.', 1;
            EXEC dbo.usp_Inv_DocPost @DocId, @UserId;
        END
        ELSE IF @Action IN ('DISPATCH', 'DISPATCH_RECEIVE')
        BEGIN
            IF @type <> 'ISS' OR @st <> 'DRAFT' THROW 53664, 'Only a draft issue can be dispatched.', 1;
            IF @ref IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.InvDoc WITH (UPDLOCK) WHERE DocId = @ref AND Status IN ('SUBMITTED', 'PARTIAL'))
                THROW 53665, 'The indent of this issue is no longer open.', 1;
            EXEC dbo.usp_Inv_DocDispatch @DocId, @UserId;
            IF @Action = 'DISPATCH_RECEIVE'
            BEGIN
                IF ISNULL(@toBr, -1) <> @BranchId THROW 53666, 'Receive at once is only for a store of this branch; the other branch receives it.', 1;
                EXEC dbo.usp_Inv_DocReceive @DocId, @UserId, NULL;
            END
        END
        ELSE IF @Action = 'RECEIVE'
        BEGIN
            IF @type <> 'ISS' OR @st <> 'INTRANSIT' THROW 53667, 'Only an issue in transit can be received.', 1;
            EXEC dbo.usp_Inv_DocReceive @DocId, @UserId, @Data;
        END
        ELSE IF @Action = 'CANCEL'
        BEGIN
            IF @type = 'PIN' AND EXISTS (SELECT 1 FROM dbo.InvDoc WHERE RefDocId = @DocId AND DocType = 'PO' AND Status <> 'CANCELLED')
                THROW 53674, 'A purchase order was already raised against this indent; close the indent instead (or cancel that order first).', 1;
            IF @st NOT IN ('DRAFT', 'SUBMITTED', 'REJECTED', 'APPROVED') THROW 53668, 'A posted, dispatched or partly received document cannot be cancelled.', 1;
            IF @st = 'APPROVED' AND @type NOT IN ('PO', 'PIN') THROW 53668, 'A posted, dispatched or partly received document cannot be cancelled.', 1;
            IF @type = 'PO' AND EXISTS (SELECT 1 FROM dbo.InvDoc WHERE RefDocId = @DocId AND DocType = 'GRN' AND Status = 'POSTED')
                THROW 53669, 'Goods were already received against this purchase order; close it instead.', 1;
            IF @Remarks IS NULL AND @st <> 'DRAFT' THROW 53670, 'Give the reason for cancelling.', 1;
            UPDATE dbo.InvDoc SET Status = 'CANCELLED', CancelledBy = @UserId, CancelledOn = @now, CancelReason = @Remarks WHERE DocId = @DocId;
            -- 2607: a cancelled order frees its purchase indent's quantities again
            IF @type = 'PO' AND @ref IS NOT NULL EXEC dbo.usp_Inv_PinRecalc @ref;
        END
        ELSE IF @Action = 'CLOSE'
        BEGIN
            IF NOT ((@type = 'PO' AND @st IN ('APPROVED', 'PARTIAL')) OR (@type = 'IND' AND @st IN ('SUBMITTED', 'PARTIAL'))
                    OR (@type = 'PIN' AND @st IN ('APPROVED', 'PARTIAL')))
                THROW 53671, 'Only an open purchase order or indent can be closed.', 1;
            IF EXISTS (SELECT 1 FROM dbo.InvDoc WHERE RefDocId = @DocId AND Status = 'DRAFT')
                THROW 53672, 'A draft receipt / issue / purchase order is still open against it; post, submit or cancel that first.', 1;
            UPDATE dbo.InvDoc SET Status = 'CLOSED', ClosedBy = @UserId, ClosedOn = @now, Remarks = CASE WHEN @Remarks IS NULL THEN Remarks ELSE CONCAT(Remarks, CASE WHEN Remarks IS NULL THEN N'' ELSE N' | ' END, N'Closed: ', @Remarks) END
            WHERE DocId = @DocId;
        END
        ELSE THROW 53673, 'Unknown action.', 1;

        COMMIT TRANSACTION;

        -- stock came in: settle the test consumption that was waiting for these items in that branch (after the commit:
        -- it can never undo the document; anything still short simply stays PENDING)
        DECLARE @newSt VARCHAR(12) = (SELECT Status FROM dbo.InvDoc WHERE DocId = @DocId);
        IF (@type IN ('OPN', 'GRN', 'ADJ', 'CNT') AND @newSt = 'POSTED') OR (@type = 'ISS' AND @newSt = 'RECEIVED')
        BEGIN
            BEGIN TRY
                DECLARE @inBr INT = CASE WHEN @type = 'ISS' THEN @toBr ELSE @br END;
                DECLARE @waiting NVARCHAR(MAX) = (SELECT STRING_AGG(CAST(l.ConsumptionLineId AS VARCHAR(12)), ',')
                    FROM dbo.QcConsumptionLine l JOIN dbo.QcConsumption c ON c.ConsumptionId = l.ConsumptionId
                    WHERE c.CompanyId = @CompanyId AND c.BranchId = @inBr AND l.StockStatus = 'PENDING'
                      AND l.ItemId IN (SELECT ItemId FROM dbo.InvDocLine WHERE DocId = @DocId));
                IF @waiting IS NOT NULL EXEC dbo.usp_Inv_ConsumeLines @LabOrderId = NULL, @LineIds = @waiting, @UserId = @UserId;
            END TRY
            BEGIN CATCH
                IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
                BEGIN TRY
                    INSERT INTO dbo.QcConsumptionLog (LabOrderId, ErrorNumber, ErrorMessage) VALUES (NULL, ERROR_NUMBER(), LEFT(N'Stock: pending settle after ' + @type + N' ' + CAST(@DocId AS NVARCHAR(12)) + N': ' + ERROR_MESSAGE(), 2000));
                END TRY
                BEGIN CATCH
                END CATCH
            END CATCH
        END

        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, d.DocId, d.DocNo, d.Status, d.VoucherNo
        FROM dbo.InvDoc d WHERE d.DocId = @DocId;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, CAST(ERROR_MESSAGE() AS NVARCHAR(600)) AS Error; ELSE THROW;
    END CATCH
END;
GO

-- ═════ Menu: Stock Management > Purchase Indents (between Opening Stock and Purchase Orders) ═══════════════════
DECLARE @menu INT = (SELECT Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = N'QUALITY.STOCK' AND CompanyId = 1), @page INT, @ctl INT;
IF @menu IS NULL THROW 53690, 'Menu QUALITY.STOCK is missing (SQLScripts/2500).', 1;
EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = 1, @Menu_ID = @menu, @Page_Code = N'QC.STOCK.PINDENT', @Title = N'Purchase Indents',
     @Controller = N'QcPurchaseIndents', @Action = N'Index', @Show_In_Menu = 1, @Sort_Order = 35, @Icon = N'bi bi-cart-plus me-2', @Page_ID = @page OUTPUT;
DECLARE @k TABLE (Code VARCHAR(30), Title NVARCHAR(150), Sort INT);
INSERT @k VALUES ('ADD', N'Add / edit draft', 20), ('SUBMIT', N'Submit indent', 30), ('APPROVE', N'Approve / reject', 40), ('CANCEL', N'Cancel', 50), ('CLOSE', N'Close (rest not needed)', 60);
DECLARE @c VARCHAR(30), @t NVARCHAR(150), @s INT;
DECLARE k CURSOR LOCAL FAST_FORWARD FOR SELECT Code, Title, Sort FROM @k;
OPEN k; FETCH NEXT FROM k INTO @c, @t, @s;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @ctl = NULL;
    EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = @c, @Title = @t, @Sort_Order = @s, @Control_ID = @ctl OUTPUT;
    FETCH NEXT FROM k INTO @c, @t, @s;
END
CLOSE k; DEALLOCATE k;

DECLARE @ep TABLE (Ctrl NVARCHAR(100), Method VARCHAR(10), Action NVARCHAR(100), Code VARCHAR(30));
INSERT @ep VALUES
 (N'QcPurchaseIndents', 'GET', N'Index', 'VIEW'), (N'QcPurchaseIndents', 'GET', N'List', 'VIEW'), (N'QcPurchaseIndents', 'GET', N'Get', 'VIEW'),
 (N'QcPurchaseIndents', 'GET', N'Print', 'VIEW'), (N'QcPurchaseIndents', 'GET', N'Lots', 'VIEW'), (N'QcPurchaseIndents', 'GET', N'Reorder', 'VIEW'),
 (N'QcPurchaseIndents', 'POST', N'Save', 'ADD'), (N'QcPurchaseIndents', 'POST', N'Submit', 'SUBMIT'), (N'QcPurchaseIndents', 'POST', N'Approve', 'APPROVE'),
 (N'QcPurchaseIndents', 'POST', N'Reject', 'APPROVE'), (N'QcPurchaseIndents', 'POST', N'Cancel', 'CANCEL'), (N'QcPurchaseIndents', 'POST', N'Close', 'CLOSE'),
 -- on Purchase Orders: the approved indents to order against
 (N'QcPurchaseOrders', 'GET', N'OpenIndents', 'VIEW'), (N'QcPurchaseOrders', 'GET', N'Indent', 'VIEW');
DECLARE @ec NVARCHAR(100), @em VARCHAR(10), @ea NVARCHAR(100), @code VARCHAR(30), @pg INT;
DECLARE e CURSOR LOCAL FAST_FORWARD FOR SELECT Ctrl, Method, Action, Code FROM @ep;
OPEN e; FETCH NEXT FROM e INTO @ec, @em, @ea, @code;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @pg = (SELECT TOP 1 Page_ID FROM dbo.PageMaster WHERE Controller = @ec AND Action = N'Index' AND CompanyId = 1 ORDER BY Page_ID);
    SET @ctl = (SELECT Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @pg AND Control_Code = @code);
    IF @pg IS NOT NULL
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pg, @Control_ID = @ctl, @App = 'WEB', @Http_Method = @em, @Controller = @ec, @Action = @ea, @Source = 'SEED';
    FETCH NEXT FROM e INTO @ec, @em, @ea, @code;
END
CLOSE e; DEALLOCATE e;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT 'Script 2607 applied: Quality & Compliance > Stock Management > Purchase Indents (PIN) and purchase orders against them.';
GO
