/* ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
   2692 · IPD > Nurse Assignment: a nurse can be given a whole WARD, not only beds (follows 2661).
   - When the beds chosen include every active bed of a ward (Pick all / "+ all of <ward>"), the ward is saved as ONE
     assignment (BedId NULL, WardId set). It covers every bed of the ward, also beds added to the ward later.
     Beds chosen from part of a ward are saved bed by bed, as before.
   - IpdNurseAssignment.BedId may be NULL now (a ward row); a row has a bed or a ward.
   - fn_Ipd_BedNurses, usp_Api_IpdNurse_Board / _List / _Assign / _Copy read a ward row as "every bed of that ward"
     (IsWard = 1), so the ICU Board, the ward screens and the bed view show the nurse on each bed.
   - End / Cancel work on the assignment as before (for a ward row: the whole ward).
   Safe to run again.
   ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════ */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO

IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.IpdNurseAssignment') AND name = 'BedId' AND is_nullable = 0)
BEGIN
    DROP INDEX IF EXISTS IX_IpdNurseAssignment_Bed ON dbo.IpdNurseAssignment;
    DROP INDEX IF EXISTS IX_IpdNurseAssignment_Nurse ON dbo.IpdNurseAssignment;
    ALTER TABLE dbo.IpdNurseAssignment ALTER COLUMN BedId INT NULL;
END;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.IpdNurseAssignment') AND name = 'IX_IpdNurseAssignment_Bed')
    CREATE INDEX IX_IpdNurseAssignment_Bed ON dbo.IpdNurseAssignment (BranchId, BedId, FromDate, ToDate) INCLUDE (NurseUserId, ShiftId, Status, WardId);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.IpdNurseAssignment') AND name = 'IX_IpdNurseAssignment_Nurse')
    CREATE INDEX IX_IpdNurseAssignment_Nurse ON dbo.IpdNurseAssignment (NurseUserId, FromDate, ToDate) INCLUDE (BedId, WardId, ShiftId, Status);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID('dbo.IpdNurseAssignment') AND name = 'IX_IpdNurseAssignment_Ward')
    CREATE INDEX IX_IpdNurseAssignment_Ward ON dbo.IpdNurseAssignment (BranchId, WardId, FromDate, ToDate) INCLUDE (NurseUserId, ShiftId, Status, BedId);
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_IpdNurseAssignment_BedOrWard')
    ALTER TABLE dbo.IpdNurseAssignment ADD CONSTRAINT CK_IpdNurseAssignment_BedOrWard CHECK (BedId IS NOT NULL OR WardId IS NOT NULL);
GO

-- ── nurses on each bed at a moment (a ward row = every active bed of the ward) ─────────────────────────────────────
CREATE OR ALTER FUNCTION dbo.fn_Ipd_BedNurses (@BranchId INT, @At DATETIME)
RETURNS TABLE
AS
RETURN
    SELECT n.AssignmentId, bx.BedId, n.NurseUserId, u.FullName AS NurseName, n.ShiftId, s.ShiftName,
           CAST(CASE WHEN n.BedId IS NULL THEN 1 ELSE 0 END AS BIT) AS IsWard
    FROM dbo.IpdNurseAssignment n
    JOIN dbo.BedMaster bx ON bx.BedId = n.BedId
                          OR (n.BedId IS NULL AND bx.WardId = n.WardId AND bx.BranchId = n.BranchId AND bx.IsActive = 1)
    JOIN dbo.Users u ON u.Id = n.NurseUserId
    LEFT JOIN dbo.ShiftMaster s ON s.ShiftMaster_ID = n.ShiftId
    -- the duty date: a night shift that started yesterday evening still belongs to yesterday
    CROSS APPLY (SELECT CASE WHEN s.ShiftMaster_ID IS NOT NULL AND s.EndTime < s.StartTime AND CAST(@At AS TIME) < s.EndTime
                             THEN DATEADD(DAY, -1, CAST(@At AS DATE)) ELSE CAST(@At AS DATE) END AS DutyDate) d
    WHERE n.BranchId = @BranchId AND n.Status = 'ACTIVE' AND d.DutyDate BETWEEN n.FromDate AND n.ToDate
      AND (n.ShiftId IS NULL
           OR (s.EndTime > s.StartTime AND CAST(@At AS TIME) >= s.StartTime AND CAST(@At AS TIME) < s.EndTime)
           OR (s.EndTime < s.StartTime AND (CAST(@At AS TIME) >= s.StartTime OR CAST(@At AS TIME) < s.EndTime)));
GO

-- ── board: set 2 lists a ward row once per bed of the ward ─────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdNurse_Board @CompanyId INT, @BranchId INT, @Date DATE, @WardId INT = NULL, @ShiftId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    -- 1 beds
    SELECT b.BedId, b.BedNumber, b.WardId, w.WardName, r.RoomNumber, CAST(ISNULL(b.IsICU, 0) AS BIT) AS IsIcu,
           a.AdmissionId, a.IpNo, LTRIM(RTRIM(ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName, p.Gender
    FROM dbo.BedMaster b
    LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    LEFT JOIN dbo.RoomMaster r ON r.RoomId = b.RoomId
    LEFT JOIN dbo.IpdAdmission a ON a.CurrentBedId = b.BedId AND a.IsOpen = 1 AND a.BranchId = @BranchId AND a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED', 'BILL_FINAL')
    LEFT JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    WHERE b.BranchId = @BranchId AND b.IsActive = 1 AND (@WardId IS NULL OR b.WardId = @WardId)
    ORDER BY w.WardName, r.RoomNumber, b.BedNumber;
    -- 2 assignments that cover the date (whole day, or the chosen shift, or every shift when none is chosen)
    SELECT n.AssignmentId, b.BedId, n.NurseUserId, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), N''), u.Username) AS NurseName,
           n.ShiftId, s.ShiftName, n.FromDate, n.ToDate, n.Remarks,
           CAST(CASE WHEN n.BedId IS NULL THEN 1 ELSE 0 END AS BIT) AS IsWard
    FROM dbo.IpdNurseAssignment n
    JOIN dbo.Users u ON u.Id = n.NurseUserId
    JOIN dbo.BedMaster b ON b.BedId = n.BedId
                         OR (n.BedId IS NULL AND b.WardId = n.WardId AND b.BranchId = n.BranchId AND b.IsActive = 1)
    LEFT JOIN dbo.ShiftMaster s ON s.ShiftMaster_ID = n.ShiftId
    WHERE n.BranchId = @BranchId AND n.Status = 'ACTIVE' AND @Date BETWEEN n.FromDate AND n.ToDate
      AND (@WardId IS NULL OR b.WardId = @WardId)
      AND (@ShiftId IS NULL OR n.ShiftId IS NULL OR n.ShiftId = @ShiftId)
    ORDER BY s.StartTime, NurseName;
END;
GO

-- ── list: a ward row shows "Whole ward" in place of the bed ────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdNurse_List
    @CompanyId INT, @BranchId INT, @FromDate DATE, @ToDate DATE, @NurseUserId INT = NULL, @WardId INT = NULL, @IncludeCancelled BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    SELECT n.AssignmentId, n.NurseUserId, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), N''), u.Username) AS NurseName,
           n.BedId, ISNULL(b.BedNumber, N'Whole ward') AS BedNumber, w.WardName, n.FromDate, n.ToDate, n.ShiftId,
           ISNULL(s.ShiftName, N'Whole day') AS ShiftName, n.Remarks, n.Status, n.CancelReason, cb.FullName AS CreatedByName, n.CreatedDate,
           CAST(CASE WHEN n.BedId IS NULL THEN 1 ELSE 0 END AS BIT) AS IsWard
    FROM dbo.IpdNurseAssignment n
    JOIN dbo.Users u ON u.Id = n.NurseUserId
    LEFT JOIN dbo.BedMaster b ON b.BedId = n.BedId
    LEFT JOIN dbo.WardMaster w ON w.WardId = ISNULL(b.WardId, n.WardId)
    LEFT JOIN dbo.ShiftMaster s ON s.ShiftMaster_ID = n.ShiftId
    LEFT JOIN dbo.Users cb ON cb.Id = n.CreatedBy
    WHERE n.BranchId = @BranchId AND n.FromDate <= @ToDate AND n.ToDate >= @FromDate
      AND (@NurseUserId IS NULL OR n.NurseUserId = @NurseUserId) AND (@WardId IS NULL OR ISNULL(b.WardId, n.WardId) = @WardId)
      AND (@IncludeCancelled = 1 OR n.Status = 'ACTIVE')
    ORDER BY n.FromDate DESC, NurseName, w.WardName, CASE WHEN n.BedId IS NULL THEN 0 ELSE 1 END, b.BedNumber;
END;
GO

-- ── assign: every active bed of a ward chosen = one ward row; other beds bed by bed ────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdNurse_Assign
    @CompanyId INT, @BranchId INT, @UserId INT, @NurseUserId INT, @BedIds NVARCHAR(MAX), @FromDate DATE, @ToDate DATE,
    @ShiftId INT = NULL, @Remarks NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT;
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        IF NOT EXISTS (SELECT 1 FROM dbo.Users WHERE Id = @NurseUserId AND IsActive = 1) THROW 57401, 'Choose an active staff member.', 1;
        IF @FromDate IS NULL OR @ToDate IS NULL THROW 57402, 'Choose the dates.', 1;
        IF @ToDate < @FromDate THROW 57403, 'The "to" date cannot be before the "from" date.', 1;
        IF DATEDIFF(DAY, @FromDate, @ToDate) > 92 THROW 57404, 'Assign at most 3 months at a time.', 1;
        IF @FromDate < DATEADD(DAY, -7, CAST(GETDATE() AS DATE)) THROW 57405, 'The "from" date can be at most 7 days back.', 1;
        IF @ShiftId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.ShiftMaster WHERE ShiftMaster_ID = @ShiftId AND Branch_ID = @BranchId AND Status = 1)
            THROW 57406, 'The shift was not found in this branch.', 1;
        DECLARE @beds TABLE (BedId INT PRIMARY KEY, WardId INT, BedNumber NVARCHAR(50));
        INSERT @beds SELECT DISTINCT b.BedId, b.WardId, b.BedNumber
        FROM STRING_SPLIT(@BedIds, ',') x JOIN dbo.BedMaster b ON b.BedId = TRY_CAST(x.value AS INT)
        WHERE b.BranchId = @BranchId AND b.IsActive = 1;
        IF NOT EXISTS (SELECT 1 FROM @beds) THROW 57407, 'Choose at least one bed.', 1;

        -- wards whose every active bed was chosen
        DECLARE @wards TABLE (WardId INT PRIMARY KEY, WardName NVARCHAR(200));
        INSERT @wards
        SELECT bd.WardId, MAX(w.WardName) FROM @beds bd LEFT JOIN dbo.WardMaster w ON w.WardId = bd.WardId
        WHERE bd.WardId IS NOT NULL
        GROUP BY bd.WardId
        HAVING COUNT(*) = (SELECT COUNT(*) FROM dbo.BedMaster b WHERE b.WardId = bd.WardId AND b.BranchId = @BranchId AND b.IsActive = 1);

        -- the nurse already has this ward for an overlapping period and shift: skip it
        DECLARE @skipWard TABLE (WardId INT);
        INSERT @skipWard SELECT wd.WardId FROM @wards wd
        WHERE EXISTS (SELECT 1 FROM dbo.IpdNurseAssignment n WITH (UPDLOCK, HOLDLOCK)
                      WHERE n.NurseUserId = @NurseUserId AND n.BedId IS NULL AND n.WardId = wd.WardId AND n.Status = 'ACTIVE'
                        AND n.FromDate <= @ToDate AND n.ToDate >= @FromDate
                        AND (n.ShiftId IS NULL OR @ShiftId IS NULL OR n.ShiftId = @ShiftId));
        INSERT dbo.IpdNurseAssignment (CompanyId, BranchId, NurseUserId, BedId, WardId, FromDate, ToDate, ShiftId, Remarks, CreatedBy)
        SELECT @CompanyId, @BranchId, @NurseUserId, NULL, wd.WardId, @FromDate, @ToDate, @ShiftId, NULLIF(LTRIM(RTRIM(@Remarks)), N''), @UserId
        FROM @wards wd WHERE NOT EXISTS (SELECT 1 FROM @skipWard s WHERE s.WardId = wd.WardId);
        DECLARE @savedWards INT = @@ROWCOUNT;

        -- the remaining beds; a bed is skipped when the nurse already has it, or already has its whole ward
        DECLARE @skip TABLE (BedId INT);
        INSERT @skip SELECT bd.BedId FROM @beds bd
        WHERE NOT EXISTS (SELECT 1 FROM @wards wd WHERE wd.WardId = bd.WardId)
          AND EXISTS (SELECT 1 FROM dbo.IpdNurseAssignment n WITH (UPDLOCK, HOLDLOCK)
                      WHERE n.NurseUserId = @NurseUserId AND n.Status = 'ACTIVE'
                        AND (n.BedId = bd.BedId OR (n.BedId IS NULL AND n.WardId = bd.WardId))
                        AND n.FromDate <= @ToDate AND n.ToDate >= @FromDate
                        AND (n.ShiftId IS NULL OR @ShiftId IS NULL OR n.ShiftId = @ShiftId));
        INSERT dbo.IpdNurseAssignment (CompanyId, BranchId, NurseUserId, BedId, WardId, FromDate, ToDate, ShiftId, Remarks, CreatedBy)
        SELECT @CompanyId, @BranchId, @NurseUserId, bd.BedId, bd.WardId, @FromDate, @ToDate, @ShiftId, NULLIF(LTRIM(RTRIM(@Remarks)), N''), @UserId
        FROM @beds bd
        WHERE NOT EXISTS (SELECT 1 FROM @wards wd WHERE wd.WardId = bd.WardId)
          AND NOT EXISTS (SELECT 1 FROM @skip s WHERE s.BedId = bd.BedId);
        DECLARE @saved INT = @@ROWCOUNT;
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @saved AS Saved,
               (SELECT STRING_AGG(bd.BedNumber, N', ') FROM @beds bd JOIN @skip s ON s.BedId = bd.BedId) AS SkippedBeds,
               @savedWards AS SavedWards,
               (SELECT STRING_AGG(wd.WardName, N', ') FROM @wards wd WHERE NOT EXISTS (SELECT 1 FROM @skipWard s WHERE s.WardId = wd.WardId)) AS WardNames,
               (SELECT STRING_AGG(wd.WardName, N', ') FROM @wards wd JOIN @skipWard s ON s.WardId = wd.WardId) AS SkippedWards;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- ── copy a day: ward rows are copied as ward rows ──────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdNurse_Copy
    @CompanyId INT, @BranchId INT, @UserId INT, @SourceDate DATE, @FromDate DATE, @ToDate DATE, @WardId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT;
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        IF @ToDate < @FromDate THROW 57411, 'The "to" date cannot be before the "from" date.', 1;
        IF DATEDIFF(DAY, @FromDate, @ToDate) > 31 THROW 57412, 'Copy at most 31 days at a time.', 1;
        IF @SourceDate BETWEEN @FromDate AND @ToDate THROW 57413, 'Copy to days other than the day you copy from.', 1;
        INSERT dbo.IpdNurseAssignment (CompanyId, BranchId, NurseUserId, BedId, WardId, FromDate, ToDate, ShiftId, Remarks, CreatedBy)
        SELECT DISTINCT @CompanyId, @BranchId, n.NurseUserId, n.BedId, n.WardId, @FromDate, @ToDate, n.ShiftId, N'Copied from ' + FORMAT(@SourceDate, 'dd-MMM-yyyy'), @UserId
        FROM dbo.IpdNurseAssignment n JOIN dbo.Users u ON u.Id = n.NurseUserId AND u.IsActive = 1
        LEFT JOIN dbo.BedMaster b ON b.BedId = n.BedId
        WHERE n.BranchId = @BranchId AND n.Status = 'ACTIVE' AND @SourceDate BETWEEN n.FromDate AND n.ToDate
          AND (n.BedId IS NULL OR b.IsActive = 1)
          AND (@WardId IS NULL OR ISNULL(b.WardId, n.WardId) = @WardId)
          AND NOT EXISTS (SELECT 1 FROM dbo.IpdNurseAssignment x WHERE x.NurseUserId = n.NurseUserId AND x.Status = 'ACTIVE'
                          AND ((n.BedId IS NOT NULL AND x.BedId = n.BedId) OR (n.BedId IS NULL AND x.BedId IS NULL AND x.WardId = n.WardId))
                          AND x.FromDate <= @ToDate AND x.ToDate >= @FromDate AND (x.ShiftId IS NULL OR n.ShiftId IS NULL OR x.ShiftId = n.ShiftId));
        DECLARE @n INT = @@ROWCOUNT;
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @n AS Saved;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO
PRINT '2692 IPD nurse ward assignment - done.';
GO
