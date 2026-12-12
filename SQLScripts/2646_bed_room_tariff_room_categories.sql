-- 2646 Master > IPD > Bed/Room Tariff: Bed Category comes from the chosen IPD Room (2026-12-12).
--   The tariff form asked for Ward, Room and Bed Category separately, from the full category list, so a rate could be saved for a
--   category that no bed of the room has. Billing (fn_Ipd_BedRate) matches the rate on the BED's category, so such a rate is never used.
--   * usp_Api_BedRoomTariff_RoomCategories (new): per active room of the branch, the bed categories it can be charged at -
--     the categories of its active beds (with the bed count), or the room's own category (RoomMaster.RoomCategory, by name)
--     when the room has no bed yet. The form fills Bed Category from it when a room is chosen, and the save checks against it.
--   No table change, no new page or control (the data comes with the Create / Edit page).
SET NOCOUNT ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_BedRoomTariff_RoomCategories @CompanyId INT = NULL, @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    ;WITH rooms AS (
        SELECT r.RoomId, r.WardId, r.RoomNumber, r.RoomType, r.RoomCategory
        FROM dbo.RoomMaster r
        JOIN dbo.WardMaster w ON w.WardId = r.WardId AND w.IsActive = 1
        WHERE r.IsActive = 1 AND r.BranchId = @BranchId
    ), beds AS (
        SELECT b.RoomId, b.BedCategoryId, COUNT(*) AS Beds
        FROM dbo.BedMaster b
        JOIN rooms r ON r.RoomId = b.RoomId
        WHERE b.IsActive = 1 AND b.BedCategoryId IS NOT NULL
        GROUP BY b.RoomId, b.BedCategoryId
    )
    -- the categories of the room's beds
    SELECT r.RoomId, r.WardId, r.RoomNumber, r.RoomType, r.RoomCategory, c.BedCategoryId, c.CategoryName, c.CategoryCode, bd.Beds,
           CAST(CASE WHEN c.CategoryName = r.RoomCategory THEN 1 ELSE 0 END AS BIT) AS IsRoomCategory
    FROM rooms r
    JOIN beds bd ON bd.RoomId = r.RoomId
    JOIN dbo.BedCategoryMaster c ON c.BedCategoryId = bd.BedCategoryId
    UNION ALL
    -- a room without a bed yet: its own category
    SELECT r.RoomId, r.WardId, r.RoomNumber, r.RoomType, r.RoomCategory, c.BedCategoryId, c.CategoryName, c.CategoryCode, 0, CAST(1 AS BIT)
    FROM rooms r
    CROSS APPLY (SELECT TOP 1 x.BedCategoryId, x.CategoryName, x.CategoryCode FROM dbo.BedCategoryMaster x
                 WHERE x.IsActive = 1 AND x.CategoryName = r.RoomCategory AND (x.BranchId IS NULL OR x.BranchId = @BranchId)
                 ORDER BY CASE WHEN x.BranchId = @BranchId THEN 0 ELSE 1 END, x.BedCategoryId) c
    WHERE NOT EXISTS (SELECT 1 FROM beds bd WHERE bd.RoomId = r.RoomId)
    ORDER BY RoomId, IsRoomCategory DESC, Beds DESC, CategoryName;
END;
GO

PRINT 'Script 2646 applied: Bed/Room Tariff - bed categories per room (usp_Api_BedRoomTariff_RoomCategories).';
