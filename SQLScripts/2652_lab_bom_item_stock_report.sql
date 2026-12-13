/* ============================================================================================================
   2652  Reports > LAB > BOM Item Stock Register (report key "bom-item-stock", page REPORTS.LABBOMITEMSTOCK)
   Current stock of every item used in a test BOM or a sample kit, at the stores of the current branch, as on today:
     usable (accepted, not expired) / near expiry / expired / held (quarantine, blocked, rejected), value, nearest expiry,
     reorder level, on order, BOM use of the last 30 days (auto-consumption) and how many days / runs the usable stock covers.
   Register shape of SQLScripts/2124: 1 summary, 2 groups, 3 rows (one per item), 4 options, 5 lines (lots per store).
   Units: stock and BOM quantities are in the item's consumption unit; reorder / min / max levels are in packs
   (purchase unit, PackSize consumption units each), as on the QC stock pages (SQLScripts/2499).
   Usable = lot ACCEPTED and not expired (same rule as stock issue). No role is granted (Settings > Security). Re-runnable.
   ============================================================================================================ */
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_BomItemStock
    @BranchId INT, @FromDate DATE, @ToDate DATE, @Search NVARCHAR(100) = NULL,
    @StockStatus VARCHAR(20) = NULL,      -- OUT | LOW | NEAREXP | EXPIRED | HELD | OK
    @Usage VARCHAR(20) = NULL,            -- NULL = items used in a BOM or kit | BOM | KIT | ALL (every active item)
    @CategoryId INT = NULL, @StoreId INT = NULL,
    @UserId INT = NULL, @IsAdmin BIT = 0, @IsSuperAdmin BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    DECLARE @CompanyId INT = dbo.ufn_Qc_BranchCompany(@BranchId);
    DECLARE @today DATE = CAST(GETDATE() AS DATE);
    DECLARE @near INT = ISNULL((SELECT NearExpiryDays FROM dbo.ufn_Inv_Settings(@CompanyId)), 60);
    DECLARE @useFrom DATETIME = DATEADD(DAY, -30, CAST(@today AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), ''); SET @StockStatus = NULLIF(UPPER(LTRIM(RTRIM(@StockStatus))), '');
    SET @Usage = NULLIF(UPPER(LTRIM(RTRIM(@Usage))), '');

    -- stores of this branch (one store when chosen)
    SELECT s.StoreId, s.StoreName INTO #S FROM dbo.InvStore s
     WHERE s.BranchId = @BranchId AND s.CompanyId = @CompanyId AND s.IsDeleted = 0 AND (@StoreId IS NULL OR s.StoreId = @StoreId);

    -- where each item is used: current test BOMs (any analyzer) and active sample kits
    SELECT i.ItemId,
           (SELECT COUNT(DISTINCT b.TestId) FROM dbo.BomTestLine l JOIN dbo.BomTest b ON b.BomId = l.BomId AND b.IsActive = 1 WHERE l.ItemId = i.ItemId) AS TestBoms,
           (SELECT COUNT(1) FROM dbo.BomSampleKit k WHERE k.ItemId = i.ItemId AND k.IsActive = 1 AND k.CompanyId = @CompanyId) AS Kits,
           (SELECT CAST(AVG(l.Qty) AS DECIMAL(18,4)) FROM dbo.BomTestLine l JOIN dbo.BomTest b ON b.BomId = l.BomId AND b.IsActive = 1 AND b.AnalyzerId IS NULL WHERE l.ItemId = i.ItemId) AS QtyPerRun,
           (SELECT STRING_AGG(CAST(x.Test_Name AS NVARCHAR(MAX)), N', ') WITHIN GROUP (ORDER BY x.Test_Name)
              FROM (SELECT DISTINCT TOP 4 m.Test_Name FROM dbo.BomTestLine l JOIN dbo.BomTest b ON b.BomId = l.BomId AND b.IsActive = 1
                    JOIN dbo.LabInvestigationMaster m ON m.Test_ID = b.TestId WHERE l.ItemId = i.ItemId ORDER BY m.Test_Name) x) AS UsedInTests
    INTO #U
    FROM dbo.InvItem i WHERE i.CompanyId = @CompanyId AND i.IsDeleted = 0 AND i.Status = 1;

    -- stock by lot at these stores
    SELECT b.StoreId, s.StoreName, b.ItemId, b.LotId, t.LotNo, t.ExpiryDate, t.Status AS LotStatus, b.Qty,
           CAST(b.Qty * COALESCE(t.UnitCost, dbo.ufn_Qc_ItemUnitCost(b.ItemId)) AS DECIMAL(18,2)) AS Value,
           CASE WHEN t.Status <> 'ACCEPTED' THEN 'HELD' WHEN t.ExpiryDate IS NOT NULL AND t.ExpiryDate < @today THEN 'EXPIRED'
                WHEN t.ExpiryDate IS NOT NULL AND t.ExpiryDate <= DATEADD(DAY, @near, @today) THEN 'NEAREXP' ELSE 'USABLE' END AS LotState
    INTO #B
    FROM dbo.InvStockBalance b JOIN #S s ON s.StoreId = b.StoreId JOIN dbo.InvLot t ON t.LotId = b.LotId
    WHERE b.Qty <> 0;

    -- one row per item
    SELECT i.ItemId, i.ItemCode, i.ItemName, i.CategoryId, c.CategoryName, cu.UnitName AS Unit, pu.UnitName AS PackUnit, i.PackSize,
           u.TestBoms, u.Kits, u.UsedInTests, u.QtyPerRun,
           CASE WHEN u.TestBoms > 0 AND u.Kits > 0 THEN 'BOTH' WHEN u.TestBoms > 0 THEN 'BOM' WHEN u.Kits > 0 THEN 'KIT' ELSE 'NONE' END AS Usage,
           ISNULL(g.OnHand, 0) AS OnHand,
           ISNULL(g.Usable, 0) AS Usable,                       -- accepted, not expired (near expiry included)
           ISNULL(g.NearExp, 0) AS NearExpQty,
           ISNULL(g.Expired, 0) AS ExpiredQty,
           ISNULL(g.Held, 0) AS HeldQty,
           ISNULL(g.Value, 0) AS StockValue,
           ISNULL(g.UsableValue, 0) AS UsableValue,
           g.NearestExpiry, ISNULL(g.Lots, 0) AS Lots,
           dbo.ufn_Qc_ItemUnitCost(i.ItemId) AS UnitCost,
           i.ReorderLevel, i.MinStock, i.MaxStock,
           CAST(ISNULL(g.Usable, 0) / NULLIF(i.PackSize, 0) AS DECIMAL(18,2)) AS UsablePacks,
           CAST(ISNULL(o.OnOrder, 0) AS DECIMAL(18,4)) AS OnOrder,
           CAST(ISNULL(w.Used30, 0) AS DECIMAL(18,4)) AS Used30,
           CAST(ISNULL(w.Used30, 0) / 30.0 AS DECIMAL(18,4)) AS PerDay,
           CAST(CASE WHEN ISNULL(w.Used30, 0) > 0 THEN ISNULL(g.Usable, 0) / (w.Used30 / 30.0) END AS DECIMAL(10,1)) AS CoverDays,
           CAST(CASE WHEN u.QtyPerRun > 0 THEN FLOOR(ISNULL(g.Usable, 0) / u.QtyPerRun) END AS INT) AS RunsCovered
    INTO #R
    FROM dbo.InvItem i
    JOIN #U u ON u.ItemId = i.ItemId
    JOIN dbo.InvItemCategory c ON c.CategoryId = i.CategoryId
    JOIN dbo.InvUnit cu ON cu.UnitId = i.ConsumptionUnitId
    JOIN dbo.InvUnit pu ON pu.UnitId = i.PurchaseUnitId
    OUTER APPLY (SELECT SUM(b.Qty) AS OnHand,
                        SUM(CASE WHEN b.LotState IN ('USABLE', 'NEAREXP') THEN b.Qty ELSE 0 END) AS Usable,
                        SUM(CASE WHEN b.LotState = 'NEAREXP' THEN b.Qty ELSE 0 END) AS NearExp,
                        SUM(CASE WHEN b.LotState = 'EXPIRED' THEN b.Qty ELSE 0 END) AS Expired,
                        SUM(CASE WHEN b.LotState = 'HELD' THEN b.Qty ELSE 0 END) AS Held,
                        SUM(b.Value) AS Value,
                        SUM(CASE WHEN b.LotState IN ('USABLE', 'NEAREXP') THEN b.Value ELSE 0 END) AS UsableValue,
                        MIN(CASE WHEN b.LotState IN ('USABLE', 'NEAREXP') AND b.Qty > 0 THEN b.ExpiryDate END) AS NearestExpiry,
                        COUNT(DISTINCT b.LotId) AS Lots
                   FROM #B b WHERE b.ItemId = i.ItemId) g
    OUTER APPLY (SELECT SUM(l.BaseQty - l.DoneBaseQty) AS OnOrder FROM dbo.InvDocLine l JOIN dbo.InvDoc d ON d.DocId = l.DocId
                  WHERE d.DocType = 'PO' AND d.BranchId = @BranchId AND d.CompanyId = @CompanyId AND d.Status IN ('SUBMITTED', 'APPROVED', 'PARTIAL')
                    AND l.ItemId = i.ItemId AND l.BaseQty > l.DoneBaseQty) o
    OUTER APPLY (SELECT SUM(l.Qty) AS Used30 FROM dbo.QcConsumptionLine l JOIN dbo.QcConsumption q ON q.ConsumptionId = l.ConsumptionId
                  WHERE q.BranchId = @BranchId AND q.Status = 'CONSUMED' AND q.ConsumedOn >= @useFrom AND l.ItemId = i.ItemId
                    AND (@StoreId IS NULL OR ISNULL(l.StoreId, q.StoreId) = @StoreId OR ISNULL(l.StoreId, q.StoreId) IS NULL)) w
    WHERE i.CompanyId = @CompanyId AND i.IsDeleted = 0 AND i.Status = 1
      AND (@CategoryId IS NULL OR i.CategoryId = @CategoryId)
      AND (CASE WHEN @Usage = 'ALL' THEN 1
                WHEN @Usage = 'BOM' THEN CASE WHEN u.TestBoms > 0 THEN 1 ELSE 0 END
                WHEN @Usage = 'KIT' THEN CASE WHEN u.Kits > 0 THEN 1 ELSE 0 END
                ELSE CASE WHEN u.TestBoms > 0 OR u.Kits > 0 THEN 1 ELSE 0 END END) = 1
      AND (@Search IS NULL OR i.ItemName LIKE '%' + @Search + '%' OR i.ItemCode LIKE '%' + @Search + '%' OR u.UsedInTests LIKE '%' + @Search + '%');

    -- the item's state, most urgent first: out of usable stock, at / below reorder level, near expiry, expired or held stock, fine
    ALTER TABLE #R ADD StockStatus VARCHAR(10) NULL, StatusLabel NVARCHAR(40) NULL, StatusOrder INT NULL, Pick BIT NULL;
    UPDATE #R SET StockStatus = CASE WHEN Usable <= 0 THEN 'OUT'
                                     WHEN ReorderLevel IS NOT NULL AND UsablePacks <= ReorderLevel THEN 'LOW'
                                     WHEN NearExpQty > 0 THEN 'NEAREXP'
                                     WHEN ExpiredQty > 0 THEN 'EXPIRED'
                                     WHEN HeldQty > 0 THEN 'HELD' ELSE 'OK' END;
    UPDATE #R SET StatusLabel = CASE StockStatus WHEN 'OUT' THEN N'Out of stock' WHEN 'LOW' THEN N'At / below reorder level' WHEN 'NEAREXP' THEN N'Near expiry'
                                                 WHEN 'EXPIRED' THEN N'Expired stock to remove' WHEN 'HELD' THEN N'Stock on hold' ELSE N'In stock' END,
                  StatusOrder = CASE StockStatus WHEN 'OUT' THEN 1 WHEN 'LOW' THEN 2 WHEN 'NEAREXP' THEN 3 WHEN 'EXPIRED' THEN 4 WHEN 'HELD' THEN 5 ELSE 6 END;
    -- the Stock filter: out / low / in stock by the item's state; near expiry, expired and on hold = the item has any such stock
    UPDATE #R SET Pick = CASE WHEN @StockStatus IS NULL THEN 1
                              WHEN @StockStatus = 'NEAREXP' THEN CASE WHEN NearExpQty > 0 THEN 1 ELSE 0 END
                              WHEN @StockStatus = 'EXPIRED' THEN CASE WHEN ExpiredQty > 0 THEN 1 ELSE 0 END
                              WHEN @StockStatus = 'HELD'    THEN CASE WHEN HeldQty > 0 THEN 1 ELSE 0 END
                              WHEN StockStatus = @StockStatus THEN 1 ELSE 0 END;

    -- 1 summary (before the status filter: the cards always show the whole picture)
    SELECT COUNT(1) AS Items,
           SUM(CASE WHEN Usable > 0 THEN 1 ELSE 0 END) AS InStock,
           SUM(CASE WHEN StockStatus = 'OUT' THEN 1 ELSE 0 END) AS OutItems,
           SUM(CASE WHEN StockStatus = 'OUT' AND TestBoms > 0 THEN 1 ELSE 0 END) AS OutBomItems,
           SUM(CASE WHEN StockStatus = 'LOW' THEN 1 ELSE 0 END) AS LowItems,
           SUM(CASE WHEN NearExpQty > 0 THEN 1 ELSE 0 END) AS NearExpItems,
           CAST(SUM(CASE WHEN NearExpQty > 0 THEN NearExpQty * UnitCost ELSE 0 END) AS DECIMAL(18,2)) AS NearExpValue,
           SUM(CASE WHEN ExpiredQty > 0 THEN 1 ELSE 0 END) AS ExpiredItems,
           CAST(SUM(ExpiredQty * UnitCost) AS DECIMAL(18,2)) AS ExpiredValue,
           SUM(CASE WHEN HeldQty > 0 THEN 1 ELSE 0 END) AS HeldItems,
           CAST(SUM(StockValue) AS DECIMAL(18,2)) AS StockValue,
           CAST(SUM(UsableValue) AS DECIMAL(18,2)) AS UsableValue,
           SUM(CASE WHEN CoverDays IS NOT NULL AND CoverDays < 7 AND Usable > 0 THEN 1 ELSE 0 END) AS UnderWeekCover,
           @near AS NearExpiryDays,
           (SELECT COUNT(1) FROM #S) AS Stores,
           (SELECT TOP 1 StoreName FROM #S ORDER BY StoreId) AS StoreName
    FROM #R;

    -- 2 groups
    SELECT 'byStatus' AS GroupKey, NULL AS GroupId, StatusLabel AS GroupName, MIN(StatusOrder) AS SortOrder, COUNT(1) AS Items,
           CAST(SUM(StockValue) AS DECIMAL(18,2)) AS StockValue, CAST(SUM(UsableValue) AS DECIMAL(18,2)) AS UsableValue,
           SUM(CASE WHEN StockStatus IN ('OUT', 'LOW') THEN 1 ELSE 0 END) AS NeedOrder
    FROM #R WHERE Pick = 1 GROUP BY StatusLabel
    UNION ALL
    SELECT 'byCategory', CategoryId, CategoryName, 1, COUNT(1), CAST(SUM(StockValue) AS DECIMAL(18,2)), CAST(SUM(UsableValue) AS DECIMAL(18,2)),
           SUM(CASE WHEN StockStatus IN ('OUT', 'LOW') THEN 1 ELSE 0 END)
    FROM #R WHERE Pick = 1 GROUP BY CategoryId, CategoryName
    UNION ALL
    SELECT 'byStore', b.StoreId, b.StoreName, 1, COUNT(DISTINCT b.ItemId), CAST(SUM(b.Value) AS DECIMAL(18,2)),
           CAST(SUM(CASE WHEN b.LotState IN ('USABLE', 'NEAREXP') THEN b.Value ELSE 0 END) AS DECIMAL(18,2)),
           COUNT(DISTINCT CASE WHEN r.StockStatus IN ('OUT', 'LOW') THEN b.ItemId END)
    FROM #B b JOIN #R r ON r.ItemId = b.ItemId WHERE r.Pick = 1 GROUP BY b.StoreId, b.StoreName
    ORDER BY GroupKey, SortOrder, GroupName;

    -- 3 rows
    SELECT * FROM #R WHERE Pick = 1
    ORDER BY StatusOrder, CASE WHEN CoverDays IS NULL THEN 1 ELSE 0 END, CoverDays, ItemName;

    -- 4 options
    SELECT 'categoryId' AS FilterKey, CAST(CategoryId AS VARCHAR(20)) AS Value, CategoryName AS Text FROM dbo.InvItemCategory WHERE IsActive = 1
    UNION ALL
    SELECT 'storeId', CAST(StoreId AS VARCHAR(20)), StoreName FROM dbo.InvStore WHERE BranchId = @BranchId AND CompanyId = @CompanyId AND IsDeleted = 0
    ORDER BY FilterKey, Text;

    -- 5 lines: the lots of each listed item, per store
    SELECT b.ItemId, b.StoreId, b.StoreName, b.LotId, b.LotNo, b.ExpiryDate, b.LotStatus, b.LotState,
           CASE b.LotState WHEN 'HELD' THEN LOWER(b.LotStatus) WHEN 'EXPIRED' THEN N'expired' WHEN 'NEAREXP' THEN N'near expiry' ELSE N'usable' END AS LotStateLabel,
           b.Qty, b.Value, CASE WHEN b.ExpiryDate IS NOT NULL THEN DATEDIFF(DAY, @today, b.ExpiryDate) END AS DaysToExpiry
    FROM #B b WHERE EXISTS (SELECT 1 FROM #R r WHERE r.ItemId = b.ItemId AND r.Pick = 1)
    ORDER BY b.ItemId, CASE WHEN b.ExpiryDate IS NULL THEN 1 ELSE 0 END, b.ExpiryDate, b.StoreName, b.LotNo;
END;
GO

-- Page under Reports > LAB, next to the BOM Consumption Register -------------------------------------------
DECLARE @co INT, @menu INT, @page INT, @view INT;
DECLARE cc CURSOR LOCAL FAST_FORWARD FOR SELECT CompanyId FROM dbo.CompanyMaster WHERE IsActive = 1;
OPEN cc; FETCH NEXT FROM cc INTO @co;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @menu = NULL;
    SELECT @menu = Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = 'REPORTS.LAB' AND CompanyId = @co;
    IF @menu IS NOT NULL
    BEGIN
        SET @page = NULL;
        EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = @co, @Menu_ID = @menu, @Page_Code = N'REPORTS.LABBOMITEMSTOCK', @Title = N'BOM Item Stock Register',
             @Controller = N'Reports', @Action = N'LabBomItemStock', @Show_In_Menu = 1, @Sort_Order = 299, @Icon = N'bi bi-box-seam me-2', @Page_ID = @page OUTPUT;
        SET @view = NULL;
        SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'Reports', @Action = N'LabBomItemStock', @Source = 'SEED';
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'Reports', @Action = N'GetLabReportData', @Source = 'SEED';
    END
    FETCH NEXT FROM cc INTO @co;
END
CLOSE cc; DEALLOCATE cc;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO

PRINT 'Script 2652 applied: Reports > LAB > BOM Item Stock Register (usp_Api_LabReport_BomItemStock).';
GO
