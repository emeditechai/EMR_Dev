-- 2647 Master > IPD > Bed/Room Tariff: put existing rates right (2026-12-12; goes with 2646).
--   Before 2646 the form let a rate be saved for any bed category and any ward, so some rates name a category no bed of their room has
--   (fn_Ipd_BedRate charges a bed at the BED's category: such a rate never applies to its own room) or a ward the room is not in.
--   Rules (by data, not by id, so the same script fits every database):
--     1. Ward: the rate takes the ward of its room.
--     2. Category: a rate whose category no active bed of the room has takes
--          - the room's only bed category, when all its beds share one category;
--          - the room's own category (RoomMaster.RoomCategory, by name), when the room has no bed yet;
--        a room with beds of several categories is left as it is (reported: choose the category on the Edit page).
--     3. A change that would overlap another active rate of the same room / category / tariff category is skipped (reported).
--     4. Today's prices stay (user's choice 2026-12-12): a bed with no rate of its own borrows a rate of its category from another room
--        (fn_Ipd_BedRate), and a corrected rate can become the one borrowed. For every bed whose daily rate would change, the room gets
--        its own rate, a copy of the one the bed used before (same charges, dates and tariff category). Beds that had no rate at all
--        get the corrected one.
--   Every change is written to BedRoomTariffHistory (UPDATED / CREATED). Run 2646 first. Safe to run again (nothing left to do).
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

BEGIN TRAN;

-- 4. the rate each active bed is charged at today, per tariff category, before the fix
IF OBJECT_ID('tempdb..#before') IS NOT NULL DROP TABLE #before;
SELECT b.BedId, b.BranchId, b.WardId, b.RoomId, b.BedCategoryId, tc.TariffCategoryId AS AskedCategoryId, x.BedRateId
INTO #before
FROM dbo.BedMaster b CROSS JOIN dbo.TariffCategoryMaster tc
CROSS APPLY dbo.fn_Ipd_BedRate(b.BranchId, b.BedId, tc.TariffCategoryId, CAST(GETDATE() AS DATE)) x
WHERE b.IsActive = 1 AND tc.IsActive = 1;

IF OBJECT_ID('tempdb..#fix') IS NOT NULL DROP TABLE #fix;
;WITH bc AS (   -- bed categories of each room's active beds
    SELECT b.RoomId, b.BedCategoryId, COUNT(*) AS Beds
    FROM dbo.BedMaster b WHERE b.IsActive = 1 AND b.BedCategoryId IS NOT NULL
    GROUP BY b.RoomId, b.BedCategoryId
), one AS (     -- rooms whose beds share one category
    SELECT RoomId, MIN(BedCategoryId) AS BedCategoryId FROM bc GROUP BY RoomId HAVING COUNT(*) = 1
)
SELECT t.BedRateId, t.BranchId, t.RoomId, t.TariffCategoryId, t.EffectiveFrom, t.EffectiveTo,
       t.WardId AS OldWardId, r.WardId AS NewWardId,
       t.BedCategoryId AS OldCategoryId,
       CASE WHEN EXISTS (SELECT 1 FROM bc WHERE bc.RoomId = t.RoomId AND bc.BedCategoryId = t.BedCategoryId) THEN t.BedCategoryId
            WHEN o.BedCategoryId IS NOT NULL THEN o.BedCategoryId
            WHEN NOT EXISTS (SELECT 1 FROM bc WHERE bc.RoomId = t.RoomId) THEN ISNULL(rc.BedCategoryId, t.BedCategoryId)
            ELSE t.BedCategoryId END AS NewCategoryId,
       CAST(CASE WHEN NOT EXISTS (SELECT 1 FROM bc WHERE bc.RoomId = t.RoomId AND bc.BedCategoryId = t.BedCategoryId)
                  AND o.BedCategoryId IS NULL AND EXISTS (SELECT 1 FROM bc WHERE bc.RoomId = t.RoomId) THEN 1 ELSE 0 END AS BIT) AS MixedRoom,
       CAST(0 AS BIT) AS Skipped
INTO #fix
FROM dbo.BedRoomTariffMaster t
JOIN dbo.RoomMaster r ON r.RoomId = t.RoomId
LEFT JOIN one o ON o.RoomId = t.RoomId
OUTER APPLY (SELECT TOP 1 x.BedCategoryId FROM dbo.BedCategoryMaster x
             WHERE x.IsActive = 1 AND x.CategoryName = r.RoomCategory AND (x.BranchId IS NULL OR x.BranchId = t.BranchId)
             ORDER BY CASE WHEN x.BranchId = t.BranchId THEN 0 ELSE 1 END, x.BedCategoryId) rc;

DELETE FROM #fix WHERE OldWardId = NewWardId AND OldCategoryId = NewCategoryId AND MixedRoom = 0;

-- 3. no overlap with another active rate of the same room / category / tariff category
UPDATE f SET Skipped = 1
FROM #fix f
WHERE f.MixedRoom = 0 AND EXISTS (
    SELECT 1 FROM dbo.BedRoomTariffMaster o
    WHERE o.BedRateId <> f.BedRateId AND o.IsActive = 1 AND o.BranchId = f.BranchId AND o.RoomId = f.RoomId
      AND o.BedCategoryId = f.NewCategoryId AND o.TariffCategoryId = f.TariffCategoryId
      AND o.EffectiveFrom <= ISNULL(f.EffectiveTo, '9999-12-31') AND ISNULL(o.EffectiveTo, '9999-12-31') >= f.EffectiveFrom);

UPDATE t SET t.WardId = f.NewWardId, t.BedCategoryId = f.NewCategoryId, t.ModifiedDate = GETDATE()
FROM dbo.BedRoomTariffMaster t JOIN #fix f ON f.BedRateId = t.BedRateId
WHERE f.Skipped = 0 AND (f.OldWardId <> f.NewWardId OR f.OldCategoryId <> f.NewCategoryId);

INSERT INTO dbo.BedRoomTariffHistory (BedRateId, CompanyId, BranchId, WardId, RoomId, BedCategoryId, TariffCategoryId, EffectiveFrom, EffectiveTo,
       RoomCharge, BedCharge, NursingCharge, RmoCharge, AttendantCharge, IsolationCharge, GstPercentage, IsActive, ChangeAction, ChangeReason, ChangedBy, ChangedDate)
SELECT t.BedRateId, t.CompanyId, t.BranchId, t.WardId, t.RoomId, t.BedCategoryId, t.TariffCategoryId, t.EffectiveFrom, t.EffectiveTo,
       t.RoomCharge, t.BedCharge, t.NursingCharge, t.RmoCharge, t.AttendantCharge, t.IsolationCharge, t.GstPercentage, t.IsActive, 'UPDATED',
       LEFT(CONCAT('SQLScripts/2647: put right to match the room',
            CASE WHEN f.OldWardId <> f.NewWardId THEN CONCAT(' - ward ', ow.WardName, ' -> ', nw.WardName) END,
            CASE WHEN f.OldCategoryId <> f.NewCategoryId THEN CONCAT(' - bed category ', oc.CategoryName, ' -> ', nc.CategoryName, ' (the category of the room''s beds)') END), 500),
       NULL, GETDATE()
FROM #fix f
JOIN dbo.BedRoomTariffMaster t ON t.BedRateId = f.BedRateId
LEFT JOIN dbo.WardMaster ow ON ow.WardId = f.OldWardId LEFT JOIN dbo.WardMaster nw ON nw.WardId = f.NewWardId
LEFT JOIN dbo.BedCategoryMaster oc ON oc.BedCategoryId = f.OldCategoryId LEFT JOIN dbo.BedCategoryMaster nc ON nc.BedCategoryId = f.NewCategoryId
WHERE f.Skipped = 0 AND (f.OldWardId <> f.NewWardId OR f.OldCategoryId <> f.NewCategoryId);

-- 4. keep today's prices: a room rate copied from the rate a bed used before, where the fix would change it
IF OBJECT_ID('tempdb..#keep') IS NOT NULL DROP TABLE #keep;
SELECT DISTINCT bf.BranchId, bf.WardId, bf.RoomId, bf.BedCategoryId, o.TariffCategoryId, bf.BedRateId AS FromRateId
INTO #keep
FROM #before bf
JOIN dbo.BedRoomTariffMaster o ON o.BedRateId = bf.BedRateId
OUTER APPLY dbo.fn_Ipd_BedRate(bf.BranchId, bf.BedId, bf.AskedCategoryId, CAST(GETDATE() AS DATE)) x
WHERE ISNULL(x.BedRateId, 0) <> bf.BedRateId
  AND (x.BedRateId IS NULL OR x.RoomCharge + x.BedCharge + x.NursingCharge + x.RmoCharge + x.AttendantCharge + x.IsolationCharge
       <> o.RoomCharge + o.BedCharge + o.NursingCharge + o.RmoCharge + o.AttendantCharge + o.IsolationCharge OR x.GstPercentage <> o.GstPercentage);

-- one copy per room / category / tariff category; two different old rates for the same room / category / tariff category or an
-- overlapping rate of the room: no copy (reported)
IF OBJECT_ID('tempdb..#copy') IS NOT NULL DROP TABLE #copy;
SELECT k.BranchId, k.WardId, k.RoomId, k.BedCategoryId, k.TariffCategoryId, MIN(k.FromRateId) AS FromRateId,
       CAST(CASE WHEN COUNT(DISTINCT k.FromRateId) > 1 THEN 1 ELSE 0 END AS BIT) AS Conflict, CAST(0 AS BIT) AS OwnRate, CAST(NULL AS INT) AS NewRateId
INTO #copy
FROM #keep k GROUP BY k.BranchId, k.WardId, k.RoomId, k.BedCategoryId, k.TariffCategoryId;
-- the room's own rate, just put right above, applies now: that is the price entered for this room (no copy)
UPDATE c SET OwnRate = 1
FROM #copy c
WHERE EXISTS (SELECT 1 FROM dbo.BedRoomTariffMaster o JOIN #fix f ON f.BedRateId = o.BedRateId AND f.Skipped = 0
              WHERE o.IsActive = 1 AND o.RoomId = c.RoomId AND o.BedCategoryId = c.BedCategoryId AND o.TariffCategoryId = c.TariffCategoryId);
UPDATE c SET Conflict = 1
FROM #copy c JOIN dbo.BedRoomTariffMaster s ON s.BedRateId = c.FromRateId
WHERE c.OwnRate = 0 AND EXISTS (SELECT 1 FROM dbo.BedRoomTariffMaster o
              WHERE o.IsActive = 1 AND o.BranchId = c.BranchId AND o.RoomId = c.RoomId AND o.BedCategoryId = c.BedCategoryId AND o.TariffCategoryId = c.TariffCategoryId
                AND o.EffectiveFrom <= ISNULL(s.EffectiveTo, '9999-12-31') AND ISNULL(o.EffectiveTo, '9999-12-31') >= s.EffectiveFrom);

DECLARE @ids TABLE (BedRateId INT, RoomId INT, BedCategoryId INT, TariffCategoryId INT);
INSERT INTO dbo.BedRoomTariffMaster (CompanyId, BranchId, WardId, RoomId, BedCategoryId, TariffCategoryId, EffectiveFrom, EffectiveTo,
       RoomCharge, BedCharge, NursingCharge, RmoCharge, AttendantCharge, IsolationCharge, GstPercentage, IsActive, CreatedDate)
OUTPUT inserted.BedRateId, inserted.RoomId, inserted.BedCategoryId, inserted.TariffCategoryId INTO @ids
SELECT s.CompanyId, c.BranchId, c.WardId, c.RoomId, c.BedCategoryId, c.TariffCategoryId, s.EffectiveFrom, s.EffectiveTo,
       s.RoomCharge, s.BedCharge, s.NursingCharge, s.RmoCharge, s.AttendantCharge, s.IsolationCharge, s.GstPercentage, 1, GETDATE()
FROM #copy c JOIN dbo.BedRoomTariffMaster s ON s.BedRateId = c.FromRateId
WHERE c.Conflict = 0 AND c.OwnRate = 0;
UPDATE c SET NewRateId = i.BedRateId
FROM #copy c JOIN @ids i ON i.RoomId = c.RoomId AND i.BedCategoryId = c.BedCategoryId AND i.TariffCategoryId = c.TariffCategoryId
WHERE c.Conflict = 0 AND c.OwnRate = 0;

INSERT INTO dbo.BedRoomTariffHistory (BedRateId, CompanyId, BranchId, WardId, RoomId, BedCategoryId, TariffCategoryId, EffectiveFrom, EffectiveTo,
       RoomCharge, BedCharge, NursingCharge, RmoCharge, AttendantCharge, IsolationCharge, GstPercentage, IsActive, ChangeAction, ChangeReason, ChangedBy, ChangedDate)
SELECT t.BedRateId, t.CompanyId, t.BranchId, t.WardId, t.RoomId, t.BedCategoryId, t.TariffCategoryId, t.EffectiveFrom, t.EffectiveTo,
       t.RoomCharge, t.BedCharge, t.NursingCharge, t.RmoCharge, t.AttendantCharge, t.IsolationCharge, t.GstPercentage, t.IsActive, 'CREATED',
       CONCAT('SQLScripts/2647: room rate copied from rate #', c.FromRateId, ' so the beds of this room keep the price they were charged before the tariff fix'),
       NULL, GETDATE()
FROM #copy c JOIN dbo.BedRoomTariffMaster t ON t.BedRateId = c.NewRateId;

-- report
SELECT c.NewRateId, c.FromRateId, r.RoomNumber, bc.CategoryName, tc.Name AS TariffCategory,
       CASE WHEN c.OwnRate = 1 THEN 'ROOM''S OWN RATE APPLIES NOW (the price entered for this room, under the right category)'
            WHEN c.Conflict = 1 THEN 'NOT COPIED: two old rates or an overlapping rate - set the room rate on the page' ELSE 'ROOM RATE ADDED (price kept)' END AS Result
FROM #copy c JOIN dbo.RoomMaster r ON r.RoomId = c.RoomId
LEFT JOIN dbo.BedCategoryMaster bc ON bc.BedCategoryId = c.BedCategoryId LEFT JOIN dbo.TariffCategoryMaster tc ON tc.TariffCategoryId = c.TariffCategoryId
ORDER BY r.RoomNumber;

SELECT f.BedRateId, r.RoomNumber, ow.WardName AS OldWard, nw.WardName AS NewWard, oc.CategoryName AS OldCategory, nc.CategoryName AS NewCategory,
       CASE WHEN f.Skipped = 1 THEN 'SKIPPED: another active rate of this room / category / tariff category overlaps - fix on the Edit page'
            WHEN f.MixedRoom = 1 AND f.OldWardId = f.NewWardId THEN 'LEFT: the room has beds of several categories - choose one on the Edit page'
            WHEN f.MixedRoom = 1 THEN 'WARD FIXED; category left: the room has beds of several categories - choose one on the Edit page'
            ELSE 'FIXED' END AS Result
FROM #fix f
JOIN dbo.RoomMaster r ON r.RoomId = f.RoomId
LEFT JOIN dbo.WardMaster ow ON ow.WardId = f.OldWardId LEFT JOIN dbo.WardMaster nw ON nw.WardId = f.NewWardId
LEFT JOIN dbo.BedCategoryMaster oc ON oc.BedCategoryId = f.OldCategoryId LEFT JOIN dbo.BedCategoryMaster nc ON nc.BedCategoryId = f.NewCategoryId
ORDER BY f.BedRateId;

COMMIT;
GO
PRINT 'Script 2647 applied: existing Bed/Room tariff rates matched to their room (ward, bed category).';
