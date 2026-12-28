-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
-- 2716  IPD medicine indent: the pharmacy changes the medicine (substitute)
--   Pharmacy > Sales > IPD Issue: any open indent line may be changed to another active medicine; the list offers the medicines
--   with saleable stock in the indent's store, those of the SAME GENERIC first (Item Master: generic = molecule + strength), with
--   a search. A reason is optional. The line keeps the medicine asked; the substitute is issued (FEFO batches) in its place.
--   Only what is issued is charged: the IP bill (and so IPD > Current Billing Estimation) shows the substitute, its batch and
--   price - never the medicine asked. The change can be undone while the line is open.
--   Ward: when a substitute is issued, the Nursing Station of the patient's ward gets an alert (IpdWardAlert PH_SUBST, urgent)
--   and the nurses who see the patient get it in the bell; the Medicines tab shows "changed by the pharmacy". The ward checks it
--   before giving it and marks it Not received when it must not be given (the pharmacy then takes it back, as before).
--     IpdPhIndentLine          + SubItemId, SubReason, SubRemarks, SubBy, SubAt
--     fn_Ipd_PhSubReason       reason text
--     fn_Ipd_PhSubstitutes     the medicines of the same generic (listed first, counted on the line)
--     usp_Api_IpdPhIndent_SubOptions / _Substitute / _SubstAlert      new
--     usp_Api_IpdPh_Issue, usp_Api_IpdPhIndent_Process / _Get / _List, usp_Api_IpdPh_List   changed (bodies as in 2437 / 2475)
--   Permission: PHARMACY.IPDISSUE - Substitutes (GET) under VIEW, Substitute (POST) under ISSUE; no role is granted.
--   Needs 2475 and 2627 (IpdWardAlert). Safe to re-run.
-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.IpdPhIndentLine', 'SubItemId') IS NULL
    ALTER TABLE dbo.IpdPhIndentLine ADD
        SubItemId  INT           NULL CONSTRAINT FK_IpdPhIndentLine_SubItem REFERENCES dbo.PhItem (ItemId),   -- the medicine issued in place of ItemId
        SubReason  VARCHAR(20)   NULL,
        SubRemarks NVARCHAR(300) NULL,
        SubBy      INT           NULL,
        SubAt      DATETIME      NULL;
GO

-- why the medicine was changed (fixed list; optional)
CREATE OR ALTER FUNCTION dbo.fn_Ipd_PhSubReason (@Code VARCHAR(20))
RETURNS NVARCHAR(60)
AS
BEGIN
    RETURN CASE @Code WHEN 'NO_STOCK' THEN N'Out of stock' WHEN 'NOT_STOCKED' THEN N'Not stocked' WHEN 'NEAR_EXPIRY' THEN N'Only short-expiry stock'
                      WHEN 'OTHER' THEN N'Other' END;
END;
GO

-- the other active medicines of the same generic (molecule + strength) as an item: listed first when the pharmacy changes a line
-- (any medicine may be chosen). An item without a generic has none.
CREATE OR ALTER FUNCTION dbo.fn_Ipd_PhSubstitutes (@CompanyId INT, @ItemId INT)
RETURNS TABLE
AS
RETURN
    SELECT c.ItemId
    FROM dbo.PhItem o
    JOIN dbo.PhItem c ON c.GenericId = o.GenericId AND c.CompanyId = o.CompanyId AND c.ItemId <> o.ItemId AND c.IsActive = 1
    WHERE o.ItemId = @ItemId AND o.CompanyId = @CompanyId AND o.GenericId IS NOT NULL;
GO

-- ── pharmacy: what can replace an indent line: 1 the line, 2 the active medicines with saleable stock in the indent's store
--    (not the medicine asked; @Search on name / code / generic; at most 100), same generic first, with the nearest expiry and the
--    patient's price per sale unit ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdPhIndent_SubOptions @CompanyId INT, @BranchId INT, @LineId INT, @Search NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @item INT, @gen INT, @store INT, @adm INT, @open DECIMAL(14,3);
    SELECT @item = l.ItemId, @gen = i.GenericId, @store = h.StoreId, @adm = h.AdmissionId, @open = l.ReqQty - l.IssuedQty - l.NotIssuedQty
    FROM dbo.IpdPhIndentLine l JOIN dbo.IpdPhIndent h ON h.IndentId = l.IndentId JOIN dbo.PhItem i ON i.ItemId = l.ItemId
    WHERE l.LineId = @LineId AND h.CompanyId = @CompanyId AND h.BranchId = @BranchId;
    IF @item IS NULL RETURN;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');
    DECLARE @like NVARCHAR(110) = N'%' + REPLACE(REPLACE(REPLACE(@Search, N'[', N'[[]'), N'%', N'[%]'), N'_', N'[_]') + N'%';
    DECLARE @shelf INT = ISNULL((SELECT TOP 1 PharmacyMinShelfLifeSaleDays FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC), 30);
    DECLARE @pt VARCHAR(20) = (SELECT PriceType FROM dbo.fn_Ipd_PhPriceType(@adm));

    SELECT l.LineId, l.ItemId, i.ItemName, i.ItemCode, g.GenericName, i.Strength, df.DosageFormName, su.UomCode AS SaleUom, @open AS OpenQty, l.Status,
           l.SubItemId, l.SubReason, l.SubRemarks, CAST(CASE WHEN i.GenericId IS NULL THEN 0 ELSE 1 END AS BIT) AS HasGeneric,
           (SELECT StoreName FROM dbo.PhStore WHERE StoreId = @store) AS StoreName
    FROM dbo.IpdPhIndentLine l JOIN dbo.PhItem i ON i.ItemId = l.ItemId
    LEFT JOIN dbo.PhGeneric g ON g.GenericId = i.GenericId LEFT JOIN dbo.PhDosageForm df ON df.DosageFormId = i.DosageFormId
    LEFT JOIN dbo.PhUom su ON su.UomId = i.SaleUomId
    WHERE l.LineId = @LineId;

    ;WITH sk AS (
        SELECT s.ItemId, SUM(s.QtyOnHand) AS Stock
        FROM dbo.PhStoreStock s JOIN dbo.PhBatch b ON b.BatchId = s.BatchId AND b.IsBlocked = 0 AND b.ExpiryDate > DATEADD(DAY, @shelf, CAST(GETDATE() AS DATE))
        WHERE s.StoreId = @store AND s.QtyOnHand > 0 AND s.ItemId <> @item
        GROUP BY s.ItemId)
    SELECT TOP (100) c.ItemId, c.ItemCode, c.ItemName, c.Strength, c.PackSize, m.ManufacturerName, gn.GenericName, c.ScheduleCode, c.IsHighAlert, c.IsLasa, c.IsColdChain,
           su.UomCode AS SaleUom, sk.Stock, fb.ExpiryDate AS NearestExpiry, pr.UnitPrice,
           CAST(CASE WHEN @gen IS NOT NULL AND c.GenericId = @gen THEN 1 ELSE 0 END AS BIT) AS SameGeneric
    FROM sk
    JOIN dbo.PhItem c ON c.ItemId = sk.ItemId AND c.CompanyId = @CompanyId AND c.IsActive = 1
    LEFT JOIN dbo.PhGeneric gn ON gn.GenericId = c.GenericId
    LEFT JOIN dbo.PhManufacturer m ON m.ManufacturerId = c.ManufacturerId
    LEFT JOIN dbo.PhUom su ON su.UomId = c.SaleUomId
    OUTER APPLY (SELECT TOP 1 b.BatchId, b.ExpiryDate FROM dbo.PhStoreStock s JOIN dbo.PhBatch b ON b.BatchId = s.BatchId AND b.IsBlocked = 0
                 AND b.ExpiryDate > DATEADD(DAY, @shelf, CAST(GETDATE() AS DATE)) WHERE s.ItemId = c.ItemId AND s.StoreId = @store AND s.QtyOnHand > 0
                 ORDER BY b.ExpiryDate, b.BatchId) fb
    OUTER APPLY dbo.fn_PhSaleUnitPrice(@CompanyId, c.ItemId, fb.BatchId, @pt) pr
    WHERE @Search IS NULL OR c.ItemName LIKE @like OR c.ItemCode LIKE @like OR gn.GenericName LIKE @like
    ORDER BY CASE WHEN @gen IS NOT NULL AND c.GenericId = @gen THEN 0 ELSE 1 END, CASE WHEN sk.Stock >= @open THEN 0 ELSE 1 END, c.ItemName;
END;
GO

-- ── pharmacy: change an open indent line to a substitute (@SubItemId), or back to the medicine asked (@SubItemId NULL) ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdPhIndent_Substitute
    @CompanyId INT, @BranchId INT, @UserId INT, @LineId INT, @SubItemId INT = NULL, @Reason VARCHAR(20) = NULL, @Remarks NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT;
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN sub_sp;
        DECLARE @item INT, @cur INT, @st VARCHAR(15), @adm INT, @no NVARCHAR(40), @canIssue BIT, @orig NVARCHAR(250), @msg NVARCHAR(1000);
        SELECT @item = l.ItemId, @cur = l.SubItemId, @st = l.Status, @adm = h.AdmissionId, @no = h.IndentNo, @orig = i.ItemName,
               @canIssue = CASE WHEN a.IsOpen = 1 AND a.BillId IS NULL AND a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED') THEN 1 ELSE 0 END
        FROM dbo.IpdPhIndentLine l WITH (UPDLOCK)
        JOIN dbo.IpdPhIndent h ON h.IndentId = l.IndentId JOIN dbo.IpdAdmission a ON a.AdmissionId = h.AdmissionId JOIN dbo.PhItem i ON i.ItemId = l.ItemId
        WHERE l.LineId = @LineId AND h.CompanyId = @CompanyId AND h.BranchId = @BranchId;
        IF @item IS NULL THROW 55601, 'The indent line was not found in this branch.', 1;
        IF @st NOT IN ('PENDING', 'PARTIAL') THROW 55602, 'This line is already closed: the medicine cannot be changed.', 1;
        IF @canIssue = 0 THROW 55603, 'The patient is no longer admitted or the final bill is made: the medicine cannot be changed.', 1;
        SET @Remarks = NULLIF(LTRIM(RTRIM(@Remarks)), N'');
        IF @SubItemId IS NULL
        BEGIN
            IF @cur IS NULL THROW 55604, 'The line has no change to undo.', 1;
            SET @msg = CONCAT(N'Indent ', @no, N': back to ', @orig, N' (change to ', (SELECT ItemName FROM dbo.PhItem WHERE ItemId = @cur), N' undone by the pharmacy)');
            UPDATE dbo.IpdPhIndentLine SET SubItemId = NULL, SubReason = NULL, SubRemarks = NULL, SubBy = NULL, SubAt = NULL WHERE LineId = @LineId;
        END
        ELSE
        BEGIN
            IF @SubItemId = @item THROW 55605, 'Choose a different medicine, or undo the change.', 1;
            -- any active medicine of the company (the list offers those in stock); the reason is optional
            IF NOT EXISTS (SELECT 1 FROM dbo.PhItem WHERE ItemId = @SubItemId AND CompanyId = @CompanyId AND IsActive = 1)
                THROW 55606, 'The medicine chosen was not found or is inactive.', 1;
            SET @Reason = UPPER(NULLIF(LTRIM(RTRIM(@Reason)), ''));
            IF @Reason IS NOT NULL AND dbo.fn_Ipd_PhSubReason(@Reason) IS NULL THROW 55607, 'Unknown reason for the change.', 1;
            DECLARE @why NVARCHAR(400) = NULLIF(CONCAT(dbo.fn_Ipd_PhSubReason(@Reason), CASE WHEN @Remarks IS NOT NULL THEN CASE WHEN @Reason IS NOT NULL THEN N': ' ELSE N'' END + @Remarks END), N'');
            SET @msg = CONCAT(N'Indent ', @no, N': ', @orig, N' changed to ', (SELECT ItemName FROM dbo.PhItem WHERE ItemId = @SubItemId), N' by the pharmacy',
                              CASE WHEN @why IS NOT NULL THEN N' (' + @why + N')' END);
            UPDATE dbo.IpdPhIndentLine SET SubItemId = @SubItemId, SubReason = @Reason, SubRemarks = @Remarks, SubBy = @UserId, SubAt = GETDATE() WHERE LineId = @LineId;
        END
        INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy) VALUES (@adm, 'PH_SUBSTITUTE', LEFT(@msg, 1000), @UserId);
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @SubItemId AS SubItemId, @no AS IndentNo;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN sub_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdPh_Issue
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @Lines NVARCHAR(MAX), @Head VARCHAR(20) = 'PHARMACY',
    @StoreId INT = NULL, @DoctorId INT = NULL, @Remarks NVARCHAR(300) = NULL, @IndentId INT = NULL, @Ok BIT = NULL OUTPUT,
    @IssueIdOut INT = NULL OUTPUT   -- 2716: the issue made (for a caller procedure)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    SET @Ok = 0;
    DECLARE @tc INT = @@TRANCOUNT, @msg NVARCHAR(600), @now DATETIME = GETDATE();
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        DECLARE @open BIT, @status VARCHAR(20), @bill INT, @ip NVARCHAR(40);
        SELECT @open = IsOpen, @status = Status, @bill = BillId, @ip = IpNo FROM dbo.IpdAdmission WITH (UPDLOCK)
        WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId;
        IF @open IS NULL THROW 55101, 'The admission was not found in this branch.', 1;
        IF @open = 0 OR @bill IS NOT NULL OR @status NOT IN ('ADMITTED', 'DISCHARGE_ADVISED') THROW 55102, 'Medicines can be issued only to an admitted patient before the final bill.', 1;
        SET @Head = ISNULL(NULLIF(UPPER(@Head), ''), 'PHARMACY');
        IF @Head NOT IN ('PHARMACY', 'CONSUMABLE', 'OT') /* 2492 OT */ THROW 55103, 'Choose medicine or consumable.', 1;
        IF @StoreId IS NULL OR dbo.fn_PhStoreOk(@BranchId, @StoreId, 'SELL') = 0 SET @StoreId = dbo.fn_PhDefaultStore(@BranchId, 'SELL');
        IF @StoreId IS NULL THROW 55104, 'This branch has no selling pharmacy store (Master > Pharmacy Master > Store / Godown).', 1;
        DECLARE @pt VARCHAR(20) = (SELECT PriceType FROM dbo.fn_Ipd_PhPriceType(@AdmissionId));
        DECLARE @exempt BIT = ISNULL((SELECT TOP 1 PharmacyIpdGstExempt FROM dbo.HospitalSettings WHERE BranchID = @BranchId ORDER BY IsActive DESC), 1);
        DECLARE @shelf INT = ISNULL((SELECT TOP 1 PharmacyMinShelfLifeSaleDays FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC), 30);

        DECLARE @L TABLE (Seq INT IDENTITY(1,1), ItemId INT, BatchId INT, Qty DECIMAL(14,3), UnitPrice DECIMAL(12,4), Gst DECIMAL(5,2), Cost DECIMAL(12,4),
                          ItemName NVARCHAR(250), ItemCode NVARCHAR(50), BatchNo NVARCHAR(50), Expiry DATE, Blocked BIT, LineId INT NULL, IndentLineId INT NULL);
        IF ISJSON(@Lines) = 1
            INSERT @L (ItemId, BatchId, Qty, IndentLineId) SELECT j.ItemId, j.BatchId, j.Qty, j.IndentLineId FROM OPENJSON(@Lines) WITH (ItemId INT, BatchId INT, Qty DECIMAL(14,3), IndentLineId INT) j;
        IF NOT EXISTS (SELECT 1 FROM @L) THROW 55105, 'Add at least one item.', 1;
        IF EXISTS (SELECT 1 FROM @L WHERE ISNULL(Qty, 0) <= 0) THROW 55106, 'Every quantity must be more than zero.', 1;
        IF EXISTS (SELECT BatchId FROM @L GROUP BY BatchId, ISNULL(IndentLineId, 0) HAVING COUNT(*) > 1) THROW 55107, 'The same batch is added twice: change the quantity instead.', 1;
        -- indent: every line belongs to the indent (the item asked, or the substitute the pharmacy chose - 2716; still open)
        -- and nothing is issued above what is asked
        IF @IndentId IS NOT NULL
        BEGIN
            IF EXISTS (SELECT 1 FROM @L l LEFT JOIN dbo.IpdPhIndentLine il WITH (UPDLOCK) ON il.LineId = l.IndentLineId AND il.IndentId = @IndentId
                                                                                         AND l.ItemId IN (il.ItemId, il.SubItemId)
                       WHERE il.LineId IS NULL OR il.Status IN ('ISSUED', 'NOT_ISSUED', 'SHORT_CLOSED', 'CANCELLED'))
                THROW 55141, 'An indent line was not found, does not match the medicine asked (or its substitute), or is already closed.', 1;
            SET @msg = (SELECT TOP 1 CONCAT(i.ItemName, N': at most ', FORMAT(il.ReqQty - il.IssuedQty - il.NotIssuedQty, '0.###'), N' can be issued on this indent')
                        FROM (SELECT IndentLineId, SUM(Qty) AS Qty FROM @L GROUP BY IndentLineId) x JOIN dbo.IpdPhIndentLine il ON il.LineId = x.IndentLineId
                        JOIN dbo.PhItem i ON i.ItemId = il.ItemId WHERE x.Qty > il.ReqQty - il.IssuedQty - il.NotIssuedQty);
            IF @msg IS NOT NULL THROW 55142, @msg, 1;
        END
        ELSE UPDATE @L SET IndentLineId = NULL;
        UPDATE l SET ItemName = i.ItemName, ItemCode = i.ItemCode, BatchNo = b.BatchNo, Expiry = b.ExpiryDate, Blocked = b.IsBlocked, Gst = b.GstPercent, Cost = b.LandedCost,   -- per sale unit, as the pharmacy sale takes it
               UnitPrice = pr.UnitPrice
        FROM @L l JOIN dbo.PhBatch b ON b.BatchId = l.BatchId AND b.ItemId = l.ItemId
        JOIN dbo.PhItem i ON i.ItemId = b.ItemId AND i.CompanyId = @CompanyId
        OUTER APPLY dbo.fn_PhSaleUnitPrice(@CompanyId, l.ItemId, l.BatchId, @pt) pr;
        IF EXISTS (SELECT 1 FROM @L WHERE ItemName IS NULL) THROW 55108, 'An item or batch was not found.', 1;
        SET @msg = (SELECT TOP 1 ItemName + N' batch ' + BatchNo FROM @L WHERE Blocked = 1 OR Expiry <= DATEADD(DAY, @shelf, CAST(@now AS DATE)));
        IF @msg IS NOT NULL BEGIN SET @msg = @msg + N' is blocked, expired or too near expiry: choose another batch.'; THROW 55109, @msg, 1; END
        IF EXISTS (SELECT 1 FROM @L WHERE ISNULL(UnitPrice, 0) <= 0) THROW 55110, 'An item has no price (batch MRP): it cannot be issued.', 1;
        IF @DoctorId IS NULL AND EXISTS (SELECT 1 FROM @L l JOIN dbo.PhItem i ON i.ItemId = l.ItemId JOIN dbo.PhDrugSchedule sc ON sc.ScheduleCode = i.ScheduleCode AND sc.RegisterRequired = 1)
            THROW 55111, 'A scheduled drug (register) is issued: choose the prescribing doctor.', 1;

        DECLARE @no NVARCHAR(40);
        EXEC dbo.usp_Ipd_NextNumber @BranchId = @BranchId, @DocType = 'IPI', @DocDate = @now, @DocNo = @no OUTPUT;
        INSERT dbo.IpdPhIssue (CompanyId, BranchId, AdmissionId, Kind, IssueNo, IssueAt, StoreId, Head, DoctorId, PriceType, Total, CostTotal, Remarks, CreatedBy, IndentId)
        VALUES (@CompanyId, @BranchId, @AdmissionId, 'ISSUE', @no, @now, @StoreId, @Head, @DoctorId, @pt, 0, 0, NULLIF(LTRIM(RTRIM(@Remarks)), N''), @UserId, @IndentId);
        DECLARE @issue INT = CAST(SCOPE_IDENTITY() AS INT);

        DECLARE @s INT = 1, @n INT = (SELECT COUNT(*) FROM @L), @item INT, @batch INT, @qty DECIMAL(14,3), @price DECIMAL(12,4), @g DECIMAL(5,2), @cost DECIMAL(12,4),
                @name NVARCHAR(250), @code NVARCHAR(50), @line INT, @amt DECIMAL(18,2), @rate DECIMAL(18,2), @gp DECIMAL(5,2), @cid BIGINT, @negQty DECIMAL(14,3), @il INT;
        WHILE @s <= @n
        BEGIN
            SELECT @item = ItemId, @batch = BatchId, @qty = Qty, @price = UnitPrice, @g = Gst, @cost = Cost, @name = LEFT(ItemName + N' (' + BatchNo + N')', 250), @code = ItemCode,
                   @il = IndentLineId
            FROM @L WHERE Seq = @s;
            SET @amt = ROUND(@qty * @price, 2);
            INSERT dbo.IpdPhIssueLine (IssueId, ItemId, BatchId, Qty, UnitPrice, GstPercent, Amount, UnitCost, IndentLineId, ReceiveStatus)
            VALUES (@issue, @item, @batch, @qty, @price, CASE WHEN @exempt = 1 THEN 0 ELSE @g END, @amt, ISNULL(@cost, 0), @il, CASE WHEN @il IS NOT NULL THEN 'PENDING' END);
            SET @line = CAST(SCOPE_IDENTITY() AS INT);
            IF @il IS NOT NULL UPDATE dbo.IpdPhIndentLine SET IssuedQty = IssuedQty + @qty WHERE LineId = @il;
            SET @negQty = -@qty;
            EXEC dbo.usp_PhStock_Move @BranchId = @BranchId, @BatchId = @batch, @Qty = @negQty, @DocType = 'IPI', @DocId = @issue, @DocNo = @no, @UserId = @UserId, @AllowNegative = 0, @StoreId = @StoreId;
            -- the IP bill: GST exempt = the price as it is; otherwise the price is split into taxable + GST
            SET @gp = CASE WHEN @exempt = 1 THEN 0 ELSE @g END;
            SET @rate = ROUND(@price / (1 + @gp / 100), 2);
            EXEC dbo.usp_Ipd_PostCharge @AdmissionId = @AdmissionId, @UserId = @UserId, @Head = @Head, @ItemCode = @code, @ItemName = @name, @SourceModule = 'PHR',
                 @SourceId = @line, @SourceNo = @no, @DoctorId = @DoctorId, @ChargeAt = @now, @Qty = @qty, @Rate = @rate, @Discount = 0, @GstPercent = @gp,
                 @MasterRate = @rate, @RefKind = 'PHR', @RefId = @issue, @ChargeId = @cid OUTPUT;
            UPDATE dbo.IpdPhIssueLine SET ChargeId = @cid WHERE LineId = @line;
            SET @s += 1;
        END
        IF @IndentId IS NOT NULL EXEC dbo.usp_Ipd_PhIndentRefresh @IndentId = @IndentId;
        DECLARE @total DECIMAL(18,2) = (SELECT SUM(Amount) FROM dbo.IpdPhIssueLine WHERE IssueId = @issue),
                @costTotal DECIMAL(18,2) = (SELECT ROUND(SUM(Qty * UnitCost), 2) FROM dbo.IpdPhIssueLine WHERE IssueId = @issue);
        UPDATE dbo.IpdPhIssue SET Total = @total, CostTotal = @costTotal WHERE IssueId = @issue;
        EXEC dbo.usp_Ipd_PostPharmacyLedger @IssueId = @issue, @UserId = @UserId;
        EXEC dbo.usp_Ipd_PhRegister @IssueId = @issue, @UserId = @UserId;
        INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
        SELECT @AdmissionId, 'PH_ISSUE', LEFT(CONCAT(CASE WHEN @Head = 'CONSUMABLE' THEN N'Consumables issued ' WHEN @Head = 'OT' THEN N'OT items issued ' ELSE N'Medicines issued ' END, @no,
               CASE WHEN @IndentId IS NOT NULL THEN N' against indent ' + (SELECT IndentNo FROM dbo.IpdPhIndent WHERE IndentId = @IndentId) ELSE N'' END,
               N' (', (SELECT TOP 1 Symbol FROM dbo.vw_CompanyCurrency WHERE CompanyId = @CompanyId), FORMAT(@total, 'N2'), N'): ',   -- 2716: the company's currency
               STRING_AGG(CAST(CONCAT(ItemName, N' x ', FORMAT(Qty, '0.###')) AS NVARCHAR(MAX)), N', ')), 1000), @UserId FROM @L;
        IF @tc = 0 COMMIT;
        SET @Ok = 1;
        SET @IssueIdOut = @issue;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @issue AS IssueId, @no AS IssueNo, @total AS Total;
    END TRY
    BEGIN CATCH
        SET @Ok = 0;
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- 2475 + 2716: issue lines take their item from the batch (the substitute when one is chosen); ward alert PH_SUBST for a substitute issued
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdPhIndent_Process
    @CompanyId INT, @BranchId INT, @UserId INT, @IndentId INT, @Issue NVARCHAR(MAX) = NULL, @NotIssue NVARCHAR(MAX) = NULL, @StoreId INT = NULL, @Remarks NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @msg NVARCHAR(600), @now DATETIME = GETDATE();
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ind_sp;
        DECLARE @adm INT, @no NVARCHAR(40), @hs VARCHAR(15), @doc INT, @store INT;
        SELECT @adm = AdmissionId, @no = IndentNo, @hs = Status, @doc = DoctorId, @store = StoreId FROM dbo.IpdPhIndent WITH (UPDLOCK)
        WHERE IndentId = @IndentId AND CompanyId = @CompanyId AND BranchId = @BranchId;
        IF @adm IS NULL THROW 55191, 'The indent was not found in this branch.', 1;
        IF @hs IN ('COMPLETED', 'CANCELLED') THROW 55192, 'The indent is already closed.', 1;

        DECLARE @I TABLE (IndentLineId INT, BatchId INT, Qty DECIMAL(14,3));
        DECLARE @N TABLE (IndentLineId INT, Reason VARCHAR(20), Remarks NVARCHAR(300));
        IF ISJSON(@Issue) = 1 INSERT @I SELECT j.IndentLineId, j.BatchId, j.Qty FROM OPENJSON(@Issue) WITH (IndentLineId INT, BatchId INT, Qty DECIMAL(14,3)) j WHERE ISNULL(j.Qty, 0) > 0;
        IF ISJSON(@NotIssue) = 1 INSERT @N SELECT j.IndentLineId, UPPER(j.Reason), NULLIF(LTRIM(RTRIM(j.Remarks)), N'') FROM OPENJSON(@NotIssue) WITH (IndentLineId INT, Reason VARCHAR(20), Remarks NVARCHAR(300)) j;
        IF NOT EXISTS (SELECT 1 FROM @I) AND NOT EXISTS (SELECT 1 FROM @N) THROW 55193, 'Enter a quantity to issue, or mark a line not issued.', 1;
        IF EXISTS (SELECT IndentLineId FROM @N GROUP BY IndentLineId HAVING COUNT(*) > 1) THROW 55194, 'A line is marked not issued twice.', 1;
        IF EXISTS (SELECT 1 FROM @N n LEFT JOIN dbo.IpdPhIndentLine l ON l.LineId = n.IndentLineId AND l.IndentId = @IndentId AND l.Status IN ('PENDING', 'PARTIAL') WHERE l.LineId IS NULL)
            THROW 55195, 'A line to mark not issued was not found or is already closed.', 1;
        IF EXISTS (SELECT 1 FROM @N WHERE Reason IS NULL OR Reason = 'WARD_CANCELLED' OR dbo.fn_Ipd_PhNotIssueReason(Reason) IS NULL) THROW 55196, 'Choose the reason for every line not issued.', 1;
        IF EXISTS (SELECT 1 FROM @N WHERE Reason = 'OTHER' AND Remarks IS NULL) THROW 55197, 'Write the reason when "Other" is chosen.', 1;
        -- a line fully issued now leaves nothing to mark not issued
        SET @msg = (SELECT TOP 1 i.ItemName FROM @N n JOIN dbo.IpdPhIndentLine l ON l.LineId = n.IndentLineId JOIN dbo.PhItem i ON i.ItemId = l.ItemId
                    WHERE l.ReqQty - l.IssuedQty - l.NotIssuedQty - ISNULL((SELECT SUM(Qty) FROM @I x WHERE x.IndentLineId = n.IndentLineId), 0) <= 0);
        IF @msg IS NOT NULL BEGIN SET @msg = @msg + N' is issued in full: nothing is left to mark not issued.'; THROW 55198, @msg, 1; END

        -- not issued (first: the issue below, when there is one, sends the response)
        UPDATE l SET NotIssuedQty = l.ReqQty - l.IssuedQty - l.NotIssuedQty - ISNULL((SELECT SUM(Qty) FROM @I x WHERE x.IndentLineId = l.LineId), 0),
                     NotIssueReason = n.Reason, NotIssueRemarks = n.Remarks, NotIssuedBy = @UserId, NotIssuedAt = @now
        FROM dbo.IpdPhIndentLine l JOIN @N n ON n.IndentLineId = l.LineId;
        IF EXISTS (SELECT 1 FROM @N)
            INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
            SELECT @adm, 'PH_NOT_ISSUED', LEFT(CONCAT(N'Indent ', @no, N' - not issued by the pharmacy: ',
                   STRING_AGG(CAST(CONCAT(i.ItemName, N' (', dbo.fn_Ipd_PhNotIssueReason(n.Reason), CASE WHEN n.Remarks IS NOT NULL THEN N': ' + n.Remarks END, N')') AS NVARCHAR(MAX)), N', ')), 1000), @UserId
            FROM @N n JOIN dbo.IpdPhIndentLine l ON l.LineId = n.IndentLineId JOIN dbo.PhItem i ON i.ItemId = l.ItemId;

        IF EXISTS (SELECT 1 FROM @I)
        BEGIN
            -- 2716: the item of each issue line is its batch's item: the medicine asked, or the substitute chosen on the line
            DECLARE @lines NVARCHAR(MAX) = (SELECT b.ItemId, x.BatchId, x.Qty, x.IndentLineId FROM @I x JOIN dbo.IpdPhIndentLine l ON l.LineId = x.IndentLineId
                                            LEFT JOIN dbo.PhBatch b ON b.BatchId = x.BatchId FOR JSON PATH);
            -- substitutes issued now: the ward is alerted after the issue (IpdWardAlert PH_SUBST)
            DECLARE @sub TABLE (LineId INT, OrigName NVARCHAR(250), SubName NVARCHAR(250), Qty DECIMAL(14,3), Uom NVARCHAR(20), Reason NVARCHAR(400), SameGen BIT);
            INSERT @sub
            SELECT l.LineId, oi.ItemName, si.ItemName, SUM(x.Qty), MAX(u.UomCode),
                   MAX(CONCAT(dbo.fn_Ipd_PhSubReason(l.SubReason), CASE WHEN l.SubRemarks IS NOT NULL THEN CASE WHEN l.SubReason IS NOT NULL THEN N': ' ELSE N'' END + l.SubRemarks END)),
                   CASE WHEN oi.GenericId IS NOT NULL AND si.GenericId = oi.GenericId THEN 1 ELSE 0 END
            FROM @I x JOIN dbo.IpdPhIndentLine l ON l.LineId = x.IndentLineId JOIN dbo.PhBatch b ON b.BatchId = x.BatchId
            JOIN dbo.PhItem oi ON oi.ItemId = l.ItemId JOIN dbo.PhItem si ON si.ItemId = b.ItemId LEFT JOIN dbo.PhUom u ON u.UomId = si.SaleUomId
            WHERE b.ItemId <> l.ItemId
            GROUP BY l.LineId, oi.ItemName, si.ItemName, oi.GenericId, si.GenericId;
            DECLARE @ok BIT, @rem NVARCHAR(300) = LEFT(CONCAT(N'Indent ', @no, CASE WHEN NULLIF(LTRIM(RTRIM(@Remarks)), N'') IS NOT NULL THEN N' - ' + LTRIM(RTRIM(@Remarks)) END), 300);
            SET @StoreId = ISNULL(@StoreId, @store);
            -- stock, bill, ledger, register and the indent quantities (2437 issue): its result row is the answer
            DECLARE @issueId INT;
            EXEC dbo.usp_Api_IpdPh_Issue @CompanyId = @CompanyId, @BranchId = @BranchId, @UserId = @UserId, @AdmissionId = @adm, @Lines = @lines, @Head = 'PHARMACY',
                 @StoreId = @StoreId, @DoctorId = @doc, @Remarks = @rem, @IndentId = @IndentId, @Ok = @ok OUTPUT, @IssueIdOut = @issueId OUTPUT;
            IF ISNULL(@ok, 0) = 0
            BEGIN
                IF @tc = 0 AND XACT_STATE() <> 0 ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ind_sp;
                RETURN;
            END
            -- 2716: a substitute was issued - the Nursing Station of the patient's ward gets an alert (the web app pushes the bell,
            -- usp_Api_IpdPhIndent_SubstAlert). The ward checks it before giving it and marks it Not received when it must not be given.
            IF EXISTS (SELECT 1 FROM @sub)
            BEGIN
                DECLARE @ward INT, @bed NVARCHAR(50), @patient NVARCHAR(300), @issueNo NVARCHAR(40) = (SELECT IssueNo FROM dbo.IpdPhIssue WHERE IssueId = @issueId);
                SELECT @ward = b.WardId, @bed = b.BedNumber, @patient = LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName)))
                FROM dbo.IpdAdmission a JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
                WHERE a.AdmissionId = @adm;
                INSERT dbo.IpdWardAlert (CompanyId, BranchId, WardId, AdmissionId, Kind, RefId, Severity, Title, Message, CreatedBy)
                SELECT @CompanyId, @BranchId, @ward, @adm, 'PH_SUBST', @issueId, 'WARNING',
                       LEFT(CONCAT(N'Medicine changed by pharmacy · ', ISNULL(@bed + N' ', N''), @patient), 200),
                       LEFT(CONCAT(N'Indent ', @no, N', issue ', @issueNo, N': ',
                                   STRING_AGG(CAST(CONCAT(s.OrigName, N' → ', s.SubName, N' x ', FORMAT(s.Qty, '0.###'), CASE WHEN s.Uom IS NOT NULL THEN N' ' + s.Uom END,
                                                          N' (', CASE WHEN s.SameGen = 1 THEN N'same generic' ELSE N'different medicine, check with the doctor' END,
                                                          CASE WHEN NULLIF(s.Reason, N'') IS NOT NULL THEN N'; ' + s.Reason END, N')') AS NVARCHAR(MAX)), N'; '),
                                   N'. Check it before giving; mark it Not received if it must not be given.'), 1000), @UserId
                FROM @sub s;
            END
            IF @tc = 0 COMMIT;
            RETURN;
        END
        EXEC dbo.usp_Ipd_PhIndentRefresh @IndentId = @IndentId;
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, CAST(NULL AS INT) AS IssueId, CAST(NULL AS NVARCHAR(40)) AS IssueNo, CAST(0 AS DECIMAL(18,2)) AS Total;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ind_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- ── the ward alert of a substitute issued (made by usp_Api_IpdPhIndent_Process) for the bell: 1 the alert (AlertId NULL = none),
--    2 the users who may open IPD > Nursing Station, 3 who of them may see this patient (the web app notifies 2 ∩ 3, as 2627 / 2659) ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdPhIndent_SubstAlert @CompanyId INT, @BranchId INT, @IssueId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @alert INT, @adm INT, @ward INT;
    SELECT TOP (1) @alert = AlertId, @adm = AdmissionId, @ward = WardId FROM dbo.IpdWardAlert
    WHERE Kind = 'PH_SUBST' AND RefId = @IssueId AND CompanyId = @CompanyId AND BranchId = @BranchId ORDER BY AlertId DESC;
    IF @alert IS NULL BEGIN SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, CAST(NULL AS INT) AS AlertId; RETURN; END
    DECLARE @station INT, @stationName NVARCHAR(150);
    SELECT TOP (1) @station = s.NursingStationId, @stationName = s.StationName FROM dbo.NursingStationMaster s
    WHERE s.WardId = @ward AND s.IsActive = 1 AND (s.BranchId = @BranchId OR s.BranchId IS NULL) ORDER BY s.NursingStationId;
    SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, al.AlertId, al.Severity, al.Title, al.Message, al.WardId, w.WardName,
           @station AS NursingStationId, @stationName AS StationName
    FROM dbo.IpdWardAlert al LEFT JOIN dbo.WardMaster w ON w.WardId = al.WardId
    WHERE al.AlertId = @alert;
    EXEC dbo.usp_Ipd_NursingStationUsers @CompanyId, @BranchId;
    SELECT DISTINCT u.Id AS UserId
    FROM dbo.Users u
    WHERE u.IsActive = 1
      AND (dbo.ufn_Ipd_SeesAllStations(u.Id, @BranchId) = 1
           OR EXISTS (SELECT 1 FROM dbo.IpdAdmission a JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
                      JOIN dbo.NursingStationRoomNurse x ON x.RoomId = b.RoomId AND x.NurseUserId = u.Id
                      JOIN dbo.NursingStationMaster s ON s.NursingStationId = x.NursingStationId AND s.IsActive = 1
                      WHERE a.AdmissionId = @adm))
      AND (ISNULL(u.IsSuperAdmin, 0) = 1 OR u.CompanyId = @CompanyId);
END;
GO

-- 2475 + 2716: substitute columns on the lines, "substitute for" on the issues
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdPhIndent_Get @CompanyId INT, @BranchId INT, @IndentId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @store INT = (SELECT StoreId FROM dbo.IpdPhIndent WHERE IndentId = @IndentId AND CompanyId = @CompanyId AND BranchId = @BranchId);
    DECLARE @shelf INT = ISNULL((SELECT TOP 1 PharmacyMinShelfLifeSaleDays FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC), 30);
    SELECT h.IndentId, h.IndentNo, h.IndentAt, h.Priority, h.Status, h.Remarks, h.StoreId, st.StoreName, h.DoctorId, d.FullName AS DoctorName, u.FullName AS RaisedBy,
           a.AdmissionId, a.IpNo, a.Status AS AdmissionStatus, a.IsOpen, CAST(CASE WHEN a.BillId IS NULL THEN 0 ELSE 1 END AS BIT) AS Billed, a.PayerType,
           LTRIM(RTRIM(CONCAT(p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, p.Gender, dbo.fn_Ipd_AgeText(p.DateOfBirth, CAST(GETDATE() AS DATE)) AS AgeText,
           b.BedNumber, w.WardName, dc.FullName AS ConsultantName,
           CAST(CASE WHEN a.IsOpen = 1 AND a.BillId IS NULL AND a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED') THEN 1 ELSE 0 END AS BIT) AS CanIssue
    FROM dbo.IpdPhIndent h
    JOIN dbo.IpdAdmission a ON a.AdmissionId = h.AdmissionId
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    LEFT JOIN dbo.PhStore st ON st.StoreId = h.StoreId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = h.DoctorId
    LEFT JOIN dbo.DoctorMaster dc ON dc.DoctorId = a.ConsultantDoctorId
    LEFT JOIN dbo.Users u ON u.Id = h.CreatedBy
    WHERE h.IndentId = @IndentId AND h.CompanyId = @CompanyId AND h.BranchId = @BranchId;

    SELECT l.LineId, l.ItemId, i.ItemName, i.ItemCode, i.PackSize, i.ScheduleCode, i.IsHighAlert, i.IsLasa, i.IsColdChain,
           l.ReqQty, l.IssuedQty, l.NotIssuedQty, l.ReqQty - l.IssuedQty - l.NotIssuedQty AS OpenQty, l.Status, l.Remarks,
           l.NotIssueReason, dbo.fn_Ipd_PhNotIssueReason(l.NotIssueReason) AS NotIssueReasonText, l.NotIssueRemarks, un.FullName AS NotIssuedBy, l.NotIssuedAt,
           l.CancelReason, ISNULL(sk.Stock, 0) AS Stock, ro.IndentNo AS ReIndentOfNo,
           l.QtyMode, l.QtyIn, su.UomCode AS SaleUom, pu.UomCode AS PurchaseUom, i.ConversionQty,
           -- 2716: the substitute chosen by the pharmacy, its stock and unit, whether it is the same generic, and how many medicines of the
           -- same generic are in stock
           l.SubItemId, si.ItemName AS SubItemName, si.ItemCode AS SubItemCode, si.PackSize AS SubPackSize, si.ScheduleCode AS SubScheduleCode,
           si.IsHighAlert AS SubIsHighAlert, si.IsLasa AS SubIsLasa, si.IsColdChain AS SubIsColdChain, l.SubReason, dbo.fn_Ipd_PhSubReason(l.SubReason) AS SubReasonText,
           l.SubRemarks, us.FullName AS SubBy, l.SubAt, ISNULL(ssk.Stock, 0) AS SubStock, ssu.UomCode AS SubSaleUom,
           CAST(CASE WHEN i.GenericId IS NOT NULL AND si.GenericId = i.GenericId THEN 1 ELSE 0 END AS BIT) AS SubSameGeneric,
           CASE WHEN l.Status IN ('PENDING', 'PARTIAL') THEN
               (SELECT COUNT(*) FROM dbo.fn_Ipd_PhSubstitutes(@CompanyId, l.ItemId) x
                WHERE EXISTS (SELECT 1 FROM dbo.PhStoreStock s JOIN dbo.PhBatch b ON b.BatchId = s.BatchId AND b.IsBlocked = 0
                              AND b.ExpiryDate > DATEADD(DAY, @shelf, CAST(GETDATE() AS DATE)) WHERE s.ItemId = x.ItemId AND s.StoreId = @store AND s.QtyOnHand > 0))
           ELSE 0 END AS SubInStock
    FROM dbo.IpdPhIndentLine l
    JOIN dbo.PhItem i ON i.ItemId = l.ItemId
    LEFT JOIN dbo.PhItem si ON si.ItemId = l.SubItemId LEFT JOIN dbo.PhUom ssu ON ssu.UomId = si.SaleUomId
    LEFT JOIN dbo.Users us ON us.Id = l.SubBy
    LEFT JOIN dbo.PhUom su ON su.UomId = i.SaleUomId LEFT JOIN dbo.PhUom pu ON pu.UomId = i.PurchaseUomId
    LEFT JOIN dbo.Users un ON un.Id = l.NotIssuedBy
    LEFT JOIN dbo.IpdPhIndentLine rl ON rl.LineId = l.ReIndentOfLineId LEFT JOIN dbo.IpdPhIndent ro ON ro.IndentId = rl.IndentId
    OUTER APPLY (SELECT SUM(s.QtyOnHand) AS Stock FROM dbo.PhStoreStock s JOIN dbo.PhBatch b ON b.BatchId = s.BatchId AND b.IsBlocked = 0
                 AND b.ExpiryDate > DATEADD(DAY, @shelf, CAST(GETDATE() AS DATE)) WHERE s.ItemId = l.ItemId AND s.StoreId = @store AND s.QtyOnHand > 0) sk
    OUTER APPLY (SELECT SUM(s.QtyOnHand) AS Stock FROM dbo.PhStoreStock s JOIN dbo.PhBatch b ON b.BatchId = s.BatchId AND b.IsBlocked = 0
                 AND b.ExpiryDate > DATEADD(DAY, @shelf, CAST(GETDATE() AS DATE)) WHERE l.SubItemId IS NOT NULL AND s.ItemId = l.SubItemId AND s.StoreId = @store AND s.QtyOnHand > 0) ssk
    WHERE l.IndentId = @IndentId AND @store IS NOT NULL
    ORDER BY l.LineId;

    SELECT s.IssueId, s.IssueNo, s.IssueAt, uu.FullName AS IssuedBy, l.LineId, l.IndentLineId, i.ItemName, bt.BatchNo, bt.ExpiryDate, l.Qty, l.ReturnedQty, l.UnitPrice,
           CASE WHEN il.ItemId <> l.ItemId THEN oi.ItemName END AS SubstituteFor,   -- 2716
           l.Amount, l.ReceiveStatus, ur.FullName AS ReceivedBy, l.ReceivedAt, l.ReceiveRemarks,
           CAST(CASE WHEN l.ReceiveStatus = 'NOT_RECEIVED' AND a.IsOpen = 1 AND a.BillId IS NULL AND l.Qty - l.ReturnedQty > 0 THEN 1 ELSE 0 END AS BIT) AS CanTakeBack
    FROM dbo.IpdPhIssue s
    JOIN dbo.IpdAdmission a ON a.AdmissionId = s.AdmissionId
    JOIN dbo.IpdPhIssueLine l ON l.IssueId = s.IssueId
    JOIN dbo.PhItem i ON i.ItemId = l.ItemId JOIN dbo.PhBatch bt ON bt.BatchId = l.BatchId
    LEFT JOIN dbo.IpdPhIndentLine il ON il.LineId = l.IndentLineId LEFT JOIN dbo.PhItem oi ON oi.ItemId = il.ItemId
    LEFT JOIN dbo.Users uu ON uu.Id = s.CreatedBy LEFT JOIN dbo.Users ur ON ur.Id = l.ReceivedBy
    WHERE s.IndentId = @IndentId AND s.Kind = 'ISSUE' AND @store IS NOT NULL
    ORDER BY s.IssueAt, l.LineId;
END;
GO

-- 2475 + 2716: the substitute chosen by the pharmacy
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdPhIndent_List @CompanyId INT, @AdmissionId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT h.IndentId, h.IndentNo, h.IndentAt, h.Priority, h.Status AS IndentStatus, h.Remarks AS IndentRemarks, st.StoreName, d.FullName AS DoctorName, u.FullName AS RaisedBy,
           l.LineId, l.ItemId, i.ItemName, i.ItemCode, i.ScheduleCode, l.ReqQty, l.IssuedQty, l.NotIssuedQty, l.ReqQty - l.IssuedQty - l.NotIssuedQty AS OpenQty,
           l.Status, l.Remarks, l.NotIssueReason, dbo.fn_Ipd_PhNotIssueReason(l.NotIssueReason) AS NotIssueReasonText, l.NotIssueRemarks, un.FullName AS NotIssuedBy, l.NotIssuedAt,
           l.CancelReason, l.CancelledAt, ro.IndentNo AS ReIndentOfNo,
           l.QtyMode, l.QtyIn, su.UomCode AS SaleUom, pu.UomCode AS PurchaseUom, i.ConversionQty, i.AllowLooseSale,
           si.ItemName AS SubItemName, dbo.fn_Ipd_PhSubReason(l.SubReason) AS SubReasonText, l.SubRemarks, us.FullName AS SubBy, l.SubAt,   -- 2716
           CAST(CASE WHEN l.Status IN ('PENDING', 'PARTIAL') AND a.IsOpen = 1 THEN 1 ELSE 0 END AS BIT) AS CanCancel,
           CAST(CASE WHEN l.Status IN ('NOT_ISSUED', 'SHORT_CLOSED') AND a.IsOpen = 1 AND a.BillId IS NULL
                      AND NOT EXISTS (SELECT 1 FROM dbo.IpdPhIndentLine r WHERE r.ReIndentOfLineId = l.LineId AND r.Status <> 'CANCELLED') THEN 1 ELSE 0 END AS BIT) AS CanReIndent
    FROM dbo.IpdPhIndent h
    JOIN dbo.IpdAdmission a ON a.AdmissionId = h.AdmissionId AND a.CompanyId = @CompanyId
    JOIN dbo.IpdPhIndentLine l ON l.IndentId = h.IndentId
    JOIN dbo.PhItem i ON i.ItemId = l.ItemId
    LEFT JOIN dbo.PhItem si ON si.ItemId = l.SubItemId LEFT JOIN dbo.Users us ON us.Id = l.SubBy
    LEFT JOIN dbo.PhStore st ON st.StoreId = h.StoreId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = h.DoctorId
    LEFT JOIN dbo.Users u ON u.Id = h.CreatedBy
    LEFT JOIN dbo.Users un ON un.Id = l.NotIssuedBy
    LEFT JOIN dbo.IpdPhIndentLine rl ON rl.LineId = l.ReIndentOfLineId LEFT JOIN dbo.IpdPhIndent ro ON ro.IndentId = rl.IndentId
    LEFT JOIN dbo.PhUom su ON su.UomId = i.SaleUomId LEFT JOIN dbo.PhUom pu ON pu.UomId = i.PurchaseUomId
    WHERE h.AdmissionId = @AdmissionId
    ORDER BY h.IndentAt DESC, h.IndentId DESC, l.LineId;
END;
GO

-- 2437 / 2475 + 2716: "substitute for" on an issue line
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdPh_List @CompanyId INT, @AdmissionId INT, @Head VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Head = NULLIF(@Head, '');
    SELECT s.IssueId, s.IssueNo, s.IssueAt, s.Head, st.StoreName, d.FullName AS DoctorName, u.FullName AS IssuedBy, s.Remarks,
           l.LineId, l.ItemId, i.ItemName, i.ItemCode, i.ScheduleCode, b.BatchNo, b.ExpiryDate, l.Qty, l.ReturnedQty, l.Qty - l.ReturnedQty AS KeptQty,
           l.UnitPrice, l.GstPercent, l.Amount, CAST(ROUND((l.Qty - l.ReturnedQty) * l.UnitPrice, 2) AS DECIMAL(18,2)) AS KeptAmount, i.IsReturnable,
           CAST(CASE WHEN a.BillId IS NULL AND a.IsOpen = 1 AND l.Qty - l.ReturnedQty > 0 AND i.IsReturnable = 1 AND ISNULL(l.ReceiveStatus, '') NOT IN ('NOT_RECEIVED', 'TAKEN_BACK') THEN 1 ELSE 0 END AS BIT) AS CanReturn,
           ind.IndentNo, l.IndentLineId, l.ReceiveStatus, ur.FullName AS ReceivedBy, l.ReceivedAt, l.ReceiveRemarks,
           CAST(CASE WHEN l.ReceiveStatus IN ('PENDING', 'NOT_RECEIVED') AND a.IsOpen = 1 AND l.Qty - l.ReturnedQty > 0 THEN 1 ELSE 0 END AS BIT) AS CanReceive,
           CAST(CASE WHEN l.ReceiveStatus IN ('NOT_RECEIVED', 'TAKEN_BACK') AND a.IsOpen = 1 AND a.BillId IS NULL
                      AND NOT EXISTS (SELECT 1 FROM dbo.IpdPhIndentLine r WHERE r.ReIndentOfIssueLineId = l.LineId AND r.Status <> 'CANCELLED') THEN 1 ELSE 0 END AS BIT) AS CanReIndent,
           (SELECT UomCode FROM dbo.PhUom WHERE UomId = i.SaleUomId) AS SaleUom,
           CASE WHEN il.ItemId <> l.ItemId THEN oi.ItemName END AS SubstituteFor   -- 2716: issued in place of the medicine asked
    FROM dbo.IpdPhIssue s
    JOIN dbo.IpdAdmission a ON a.AdmissionId = s.AdmissionId AND a.CompanyId = @CompanyId
    JOIN dbo.IpdPhIssueLine l ON l.IssueId = s.IssueId
    JOIN dbo.PhItem i ON i.ItemId = l.ItemId JOIN dbo.PhBatch b ON b.BatchId = l.BatchId
    LEFT JOIN dbo.PhStore st ON st.StoreId = s.StoreId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = s.DoctorId
    LEFT JOIN dbo.Users u ON u.Id = s.CreatedBy
    LEFT JOIN dbo.Users ur ON ur.Id = l.ReceivedBy
    LEFT JOIN dbo.IpdPhIndent ind ON ind.IndentId = s.IndentId
    LEFT JOIN dbo.IpdPhIndentLine il ON il.LineId = l.IndentLineId LEFT JOIN dbo.PhItem oi ON oi.ItemId = il.ItemId
    WHERE s.AdmissionId = @AdmissionId AND s.Kind = 'ISSUE' AND (@Head IS NULL OR s.Head = @Head)
    ORDER BY s.IssueAt DESC, s.IssueId DESC, l.LineId;
    -- returns
    SELECT s.IssueNo, s.IssueAt, s.Head, s.Remarks, u.FullName AS ReturnedBy, i.ItemName, b.BatchNo, l.Qty, l.Amount, src.IssueNo AS FromIssueNo
    FROM dbo.IpdPhIssue s
    JOIN dbo.IpdPhIssueLine l ON l.IssueId = s.IssueId
    JOIN dbo.IpdPhIssueLine ol ON ol.LineId = l.IssueLineId JOIN dbo.IpdPhIssue src ON src.IssueId = ol.IssueId
    JOIN dbo.PhItem i ON i.ItemId = l.ItemId JOIN dbo.PhBatch b ON b.BatchId = l.BatchId
    LEFT JOIN dbo.Users u ON u.Id = s.CreatedBy
    WHERE s.AdmissionId = @AdmissionId AND s.Kind = 'RETURN' AND (@Head IS NULL OR s.Head = @Head)
    ORDER BY s.IssueAt DESC;
END;
GO

-- ── endpoints of the change (PHARMACY.IPDISSUE): the list under VIEW, the change / undo under ISSUE (as issuing) ──
DECLARE @page INT, @view INT, @ctl INT;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'PHARMACY.IPDISSUE';
OPEN c; FETCH NEXT FROM c INTO @page;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @view = NULL; SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
    SET @ctl = NULL;  SELECT @ctl = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'ISSUE';
    IF @view IS NOT NULL
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'PhIpdIssue', @Action = N'Substitutes', @Source = 'SEED';
    IF @ctl IS NOT NULL
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'POST', @Controller = N'PhIpdIssue', @Action = N'Substitute', @Source = 'SEED';
    FETCH NEXT FROM c INTO @page;
END
CLOSE c; DEALLOCATE c;
GO
UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2716 IPD indent substitute - done.';
GO
