/* ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════
   2663  Master > Wards: the Ward Type dropdown comes from the table dbo.WardType (was a fixed list in EMR.Web WardService).
         - dbo.WardType: WardTypeId, WardTypeName (unique), SortOrder, IsActive - one list for all companies, like the
           earlier fixed list.
         - seeded with the 13 types of the fixed list, in the same order and with the same names, plus any other type
           already saved on a ward (so no ward loses its type).
         - WardMaster.WardType stays the ward's type as text (the name): lists, filters, reports and the ICU / bed screens
           work as before. A type is switched off with IsActive = 0 (it leaves the dropdown; wards keep it).
         - dbo.usp_Api_WardType_List: the types for the dropdown and the ward list filter (EMR.Api GET api/ipd-masters/ward-types).
         Re-runnable.
   ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════ */
SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID('dbo.WardType', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.WardType (
        WardTypeId    INT IDENTITY(1, 1) NOT NULL CONSTRAINT PK_WardType PRIMARY KEY,
        WardTypeName  NVARCHAR(100) NOT NULL,
        SortOrder     INT           NOT NULL CONSTRAINT DF_WardType_SortOrder DEFAULT (0),
        IsActive      BIT           NOT NULL CONSTRAINT DF_WardType_IsActive DEFAULT (1),
        CreatedBy     INT           NULL,
        CreatedDate   DATETIME      NOT NULL CONSTRAINT DF_WardType_CreatedDate DEFAULT (GETDATE()),
        ModifiedBy    INT           NULL,
        ModifiedDate  DATETIME      NULL,
        CONSTRAINT UQ_WardType_Name UNIQUE (WardTypeName)
    );
END
GO

-- the list EMR.Web had in code, same names and order
;WITH s (WardTypeName, SortOrder) AS (
    SELECT N'General Ward', 10 UNION ALL SELECT N'Semi-Private Ward', 20 UNION ALL SELECT N'Private Room', 30
    UNION ALL SELECT N'Deluxe Ward', 40 UNION ALL SELECT N'ICU (Intensive Care)', 50 UNION ALL SELECT N'CCU (Coronary Care)', 60
    UNION ALL SELECT N'NICU (Neonatal ICU)', 70 UNION ALL SELECT N'PICU (Pediatric ICU)', 80 UNION ALL SELECT N'HDU (High Dependency)', 90
    UNION ALL SELECT N'Isolation Ward', 100 UNION ALL SELECT N'Post-Operative Recovery', 110 UNION ALL SELECT N'Day Care Ward', 120
    UNION ALL SELECT N'Emergency Observation', 130)
INSERT dbo.WardType (WardTypeName, SortOrder)
SELECT s.WardTypeName, s.SortOrder FROM s
WHERE NOT EXISTS (SELECT 1 FROM dbo.WardType t WHERE t.WardTypeName = s.WardTypeName);

-- any other type already saved on a ward
INSERT dbo.WardType (WardTypeName, SortOrder)
SELECT DISTINCT LTRIM(RTRIM(w.WardType)), 900
FROM dbo.WardMaster w
WHERE NULLIF(LTRIM(RTRIM(w.WardType)), N'') IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM dbo.WardType t WHERE t.WardTypeName = LTRIM(RTRIM(w.WardType)));
GO

-- ── the ward types (active ones; @IncludeInactive = 1 for all) ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_WardType_List @IncludeInactive BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    SELECT t.WardTypeId, t.WardTypeName, t.SortOrder, t.IsActive,
           (SELECT COUNT(*) FROM dbo.WardMaster w WHERE w.WardType = t.WardTypeName) AS Wards
    FROM dbo.WardType t
    WHERE @IncludeInactive = 1 OR t.IsActive = 1
    ORDER BY t.SortOrder, t.WardTypeName;
END
GO

SELECT WardTypeId, WardTypeName, SortOrder, IsActive FROM dbo.WardType ORDER BY SortOrder, WardTypeName;
GO
