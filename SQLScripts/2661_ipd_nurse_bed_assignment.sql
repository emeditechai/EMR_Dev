/* ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
   2657 · IPD > Nurse Assignment: nurses (users) given one or many beds for a date or a date range, for a shift or the
          whole day. Later the ICU Board and the ward screens read "who is looking after this bed" from here.
   - IpdNurseAssignment: one row per nurse + bed + date range (+ shift, NULL = whole day). Ended early by setting ToDate;
     cancelled when entered by mistake (kept, Status CANCELLED, with a reason).
   - Nurses = active users of the branch marked "Nursing staff" (Users.IsNursingStaff) or holding the Nurse role;
     "all staff" lists every active user of the branch.
   - fn_Ipd_BedNurses(@BranchId, @At): nurses on each bed at a moment (shift times from ShiftMaster; a night shift
     runs past midnight).
   - Procedures: usp_Api_IpdNurse_Lookups, _Board, _List, _Assign, _End, _Cancel, _Copy.
   - Page IPD.NURSEASSIGN (VIEW, ASSIGN, CANCEL) under the IPD menu; no grants seeded (Role Permissions).
   - Also registers IpdIcu/CareCheck under IPD.PATIENT ICU_CHART (2653 left it out).
   Safe to run again.
   ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════ */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID('dbo.IpdNurseAssignment', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.IpdNurseAssignment (
        AssignmentId  INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_IpdNurseAssignment PRIMARY KEY,
        CompanyId     INT NOT NULL,
        BranchId      INT NOT NULL,
        NurseUserId   INT NOT NULL,
        BedId         INT NOT NULL,
        WardId        INT NULL,
        FromDate      DATE NOT NULL,
        ToDate        DATE NOT NULL,
        ShiftId       INT NULL,              -- ShiftMaster_ID; NULL = whole day
        Remarks       NVARCHAR(300) NULL,
        Status        VARCHAR(10) NOT NULL CONSTRAINT DF_IpdNurseAssignment_Status DEFAULT ('ACTIVE')
                      CONSTRAINT CK_IpdNurseAssignment_Status CHECK (Status IN ('ACTIVE', 'CANCELLED')),
        CancelReason  NVARCHAR(300) NULL,
        CreatedBy     INT NOT NULL,
        CreatedDate   DATETIME NOT NULL CONSTRAINT DF_IpdNurseAssignment_Created DEFAULT (GETDATE()),
        ModifiedBy    INT NULL,
        ModifiedDate  DATETIME NULL,
        CONSTRAINT CK_IpdNurseAssignment_Dates CHECK (ToDate >= FromDate)
    );
    CREATE INDEX IX_IpdNurseAssignment_Bed ON dbo.IpdNurseAssignment (BranchId, BedId, FromDate, ToDate) INCLUDE (NurseUserId, ShiftId, Status);
    CREATE INDEX IX_IpdNurseAssignment_Nurse ON dbo.IpdNurseAssignment (NurseUserId, FromDate, ToDate) INCLUDE (BedId, ShiftId, Status);
END;
GO

-- ── nurses on each bed at a moment ─────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER FUNCTION dbo.fn_Ipd_BedNurses (@BranchId INT, @At DATETIME)
RETURNS TABLE
AS
RETURN
    SELECT n.AssignmentId, n.BedId, n.NurseUserId, u.FullName AS NurseName, n.ShiftId, s.ShiftName
    FROM dbo.IpdNurseAssignment n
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

-- ── lookups: nurses, all staff, wards, shifts ──────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdNurse_Lookups @CompanyId INT, @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    -- 1 staff of the branch; IsNurse = nursing staff or the Nurse role
    SELECT u.Id AS UserId, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), N''), u.Username) AS Name, u.Username, ub.EmployeeCode,
           CAST(CASE WHEN u.IsNursingStaff = 1 OR u.Role = N'Nurse'
                          OR EXISTS (SELECT 1 FROM dbo.UserRoleMap m JOIN dbo.roles r ON r.Id = m.RoleId WHERE m.UserId = u.Id AND r.Name = N'Nurse')
                     THEN 1 ELSE 0 END AS BIT) AS IsNurse
    FROM dbo.Users u
    OUTER APPLY (SELECT TOP (1) b.EmployeeCode FROM dbo.UserBranches b WHERE b.UserId = u.Id AND b.BranchID = @BranchId AND b.IsActive = 1) ub
    WHERE u.IsActive = 1 AND ISNULL(u.IsLockedOut, 0) = 0
      AND (EXISTS (SELECT 1 FROM dbo.UserBranches b WHERE b.UserId = u.Id AND b.BranchID = @BranchId AND b.IsActive = 1)
           OR NOT EXISTS (SELECT 1 FROM dbo.UserBranches b WHERE b.UserId = u.Id))
    ORDER BY 2;
    -- 2 wards of the branch with beds
    SELECT w.WardId, w.WardName, w.WardType, COUNT(b.BedId) AS Beds
    FROM dbo.WardMaster w JOIN dbo.BedMaster b ON b.WardId = w.WardId AND b.IsActive = 1
    WHERE w.BranchId = @BranchId AND w.IsActive = 1
    GROUP BY w.WardId, w.WardName, w.WardType ORDER BY w.WardName;
    -- 3 shifts of the branch
    SELECT ShiftMaster_ID AS ShiftId, ShiftName, ShiftCode, StartTime, EndTime, IsNightShift
    FROM dbo.ShiftMaster WHERE Branch_ID = @BranchId AND Status = 1 ORDER BY StartTime;
END;
GO

-- ── board: every bed of a ward (or all) with its patient and its nurses on a date (and shift) ─────────────────────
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
    SELECT n.AssignmentId, n.BedId, n.NurseUserId, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), N''), u.Username) AS NurseName,
           n.ShiftId, s.ShiftName, n.FromDate, n.ToDate, n.Remarks
    FROM dbo.IpdNurseAssignment n
    JOIN dbo.Users u ON u.Id = n.NurseUserId
    JOIN dbo.BedMaster b ON b.BedId = n.BedId
    LEFT JOIN dbo.ShiftMaster s ON s.ShiftMaster_ID = n.ShiftId
    WHERE n.BranchId = @BranchId AND n.Status = 'ACTIVE' AND @Date BETWEEN n.FromDate AND n.ToDate
      AND (@WardId IS NULL OR b.WardId = @WardId)
      AND (@ShiftId IS NULL OR n.ShiftId IS NULL OR n.ShiftId = @ShiftId)
    ORDER BY s.StartTime, NurseName;
END;
GO

-- ── list of assignments in a period ────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdNurse_List
    @CompanyId INT, @BranchId INT, @FromDate DATE, @ToDate DATE, @NurseUserId INT = NULL, @WardId INT = NULL, @IncludeCancelled BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    SELECT n.AssignmentId, n.NurseUserId, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), N''), u.Username) AS NurseName,
           n.BedId, b.BedNumber, w.WardName, n.FromDate, n.ToDate, n.ShiftId, ISNULL(s.ShiftName, N'Whole day') AS ShiftName,
           n.Remarks, n.Status, n.CancelReason, cb.FullName AS CreatedByName, n.CreatedDate
    FROM dbo.IpdNurseAssignment n
    JOIN dbo.Users u ON u.Id = n.NurseUserId
    JOIN dbo.BedMaster b ON b.BedId = n.BedId
    LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    LEFT JOIN dbo.ShiftMaster s ON s.ShiftMaster_ID = n.ShiftId
    LEFT JOIN dbo.Users cb ON cb.Id = n.CreatedBy
    WHERE n.BranchId = @BranchId AND n.FromDate <= @ToDate AND n.ToDate >= @FromDate
      AND (@NurseUserId IS NULL OR n.NurseUserId = @NurseUserId) AND (@WardId IS NULL OR b.WardId = @WardId)
      AND (@IncludeCancelled = 1 OR n.Status = 'ACTIVE')
    ORDER BY n.FromDate DESC, NurseName, w.WardName, b.BedNumber;
END;
GO

-- ── assign a nurse to one or many beds for a date range ────────────────────────────────────────────────────────────
-- @BedIds: comma-separated. A bed the nurse already has for an overlapping period and the same shift (or the whole day)
-- is skipped and reported; the rest are saved.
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
        -- already given to this nurse for an overlapping period and shift
        DECLARE @skip TABLE (BedId INT);
        INSERT @skip SELECT bd.BedId FROM @beds bd
        WHERE EXISTS (SELECT 1 FROM dbo.IpdNurseAssignment n WITH (UPDLOCK, HOLDLOCK)
                      WHERE n.NurseUserId = @NurseUserId AND n.BedId = bd.BedId AND n.Status = 'ACTIVE'
                        AND n.FromDate <= @ToDate AND n.ToDate >= @FromDate
                        AND (n.ShiftId IS NULL OR @ShiftId IS NULL OR n.ShiftId = @ShiftId));
        INSERT dbo.IpdNurseAssignment (CompanyId, BranchId, NurseUserId, BedId, WardId, FromDate, ToDate, ShiftId, Remarks, CreatedBy)
        SELECT @CompanyId, @BranchId, @NurseUserId, bd.BedId, bd.WardId, @FromDate, @ToDate, @ShiftId, NULLIF(LTRIM(RTRIM(@Remarks)), N''), @UserId
        FROM @beds bd WHERE NOT EXISTS (SELECT 1 FROM @skip s WHERE s.BedId = bd.BedId);
        DECLARE @saved INT = @@ROWCOUNT;
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @saved AS Saved,
               (SELECT STRING_AGG(bd.BedNumber, N', ') FROM @beds bd JOIN @skip s ON s.BedId = bd.BedId) AS SkippedBeds;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- ── end an assignment early (last day = @EndDate) ──────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdNurse_End @CompanyId INT, @BranchId INT, @UserId INT, @AssignmentId INT, @EndDate DATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @from DATE, @to DATE;
    SELECT @from = FromDate, @to = ToDate FROM dbo.IpdNurseAssignment WHERE AssignmentId = @AssignmentId AND BranchId = @BranchId AND Status = 'ACTIVE';
    IF @from IS NULL BEGIN SELECT CAST(0 AS BIT) AS Success, N'The assignment was not found.' AS Error; RETURN; END
    IF @EndDate < @from OR @EndDate > @to BEGIN SELECT CAST(0 AS BIT) AS Success, CONCAT(N'The last day must be between ', FORMAT(@from, 'dd-MMM-yyyy'), N' and ', FORMAT(@to, 'dd-MMM-yyyy'), N'.') AS Error; RETURN; END
    UPDATE dbo.IpdNurseAssignment SET ToDate = @EndDate, ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE AssignmentId = @AssignmentId;
    SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @AssignmentId AS AssignmentId;
END;
GO

-- ── cancel an assignment entered by mistake (kept, with a reason) ──────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdNurse_Cancel @CompanyId INT, @BranchId INT, @UserId INT, @AssignmentId INT, @Reason NVARCHAR(300)
AS
BEGIN
    SET NOCOUNT ON;
    IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL BEGIN SELECT CAST(0 AS BIT) AS Success, N'Give the reason.' AS Error; RETURN; END
    UPDATE dbo.IpdNurseAssignment SET Status = 'CANCELLED', CancelReason = LTRIM(RTRIM(@Reason)), ModifiedBy = @UserId, ModifiedDate = GETDATE()
    WHERE AssignmentId = @AssignmentId AND BranchId = @BranchId AND Status = 'ACTIVE';
    IF @@ROWCOUNT = 0 BEGIN SELECT CAST(0 AS BIT) AS Success, N'The assignment was not found.' AS Error; RETURN; END
    SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @AssignmentId AS AssignmentId;
END;
GO

-- ── copy the assignments of one day to another day / range (e.g. yesterday to today) ──────────────────────────────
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
        JOIN dbo.BedMaster b ON b.BedId = n.BedId AND b.IsActive = 1
        WHERE n.BranchId = @BranchId AND n.Status = 'ACTIVE' AND @SourceDate BETWEEN n.FromDate AND n.ToDate
          AND (@WardId IS NULL OR b.WardId = @WardId)
          AND NOT EXISTS (SELECT 1 FROM dbo.IpdNurseAssignment x WHERE x.NurseUserId = n.NurseUserId AND x.BedId = n.BedId AND x.Status = 'ACTIVE'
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

-- ── page IPD > Nurse Assignment ────────────────────────────────────────────────────────────────────────────────────
DECLARE @co INT = 1, @nav INT, @page INT, @view INT, @ctl INT, @a NVARCHAR(60);
SELECT @nav = Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = N'IPD' AND CompanyId = 1;
IF @nav IS NULL THROW 51501, 'Menu IPD is missing (SQLScripts/2424).', 1;
EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = @co, @Menu_ID = @nav, @Page_Code = N'IPD.NURSEASSIGN', @Title = N'Nurse Assignment', @Controller = N'IpdNurse', @Action = N'Index',
     @Show_In_Menu = 1, @Sort_Order = 29, @Icon = N'bi bi-person-badge me-2', @Route_Values = NULL, @Link_Target = NULL, @UserId = NULL, @Page_ID = @page OUTPUT;
SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
IF @view IS NULL EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'VIEW', @Title = N'Open page', @Sort_Order = 10, @Control_ID = @view OUTPUT;
DECLARE v CURSOR LOCAL FAST_FORWARD FOR SELECT value FROM STRING_SPLIT(N'Index,Lookups,Board,List', ',');
OPEN v; FETCH NEXT FROM v INTO @a;
WHILE @@FETCH_STATUS = 0 BEGIN EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdNurse', @Action = @a, @Source = 'SEED'; FETCH NEXT FROM v INTO @a; END
CLOSE v; DEALLOCATE v;
SET @ctl = NULL;
EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'ASSIGN', @Title = N'Assign nurses to beds, end an assignment early, copy a day', @Sort_Order = 20, @Control_ID = @ctl OUTPUT;
DECLARE w CURSOR LOCAL FAST_FORWARD FOR SELECT value FROM STRING_SPLIT(N'Assign,End,Copy', ',');
OPEN w; FETCH NEXT FROM w INTO @a;
WHILE @@FETCH_STATUS = 0 BEGIN EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'POST', @Controller = N'IpdNurse', @Action = @a, @Source = 'SEED'; FETCH NEXT FROM w INTO @a; END
CLOSE w; DEALLOCATE w;
SET @ctl = NULL;
EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'CANCEL', @Title = N'Cancel an assignment entered by mistake (with a reason)', @Sort_Order = 30, @Control_ID = @ctl OUTPUT;
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'POST', @Controller = N'IpdNurse', @Action = N'Cancel', @Source = 'SEED';
GO

-- ── ICU care check (2653) under IPD.PATIENT ICU_CHART ──────────────────────────────────────────────────────────────
DECLARE @pp INT = (SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.PATIENT' AND CompanyId = 1), @ic INT;
SELECT @ic = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @pp AND Control_Code = 'ICU_CHART';
IF @ic IS NOT NULL
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pp, @Control_ID = @ic, @App = 'WEB', @Http_Method = 'POST', @Controller = N'IpdIcu', @Action = N'CareCheck', @Source = 'SEED';
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2657 IPD nurse assignment - done.';
GO
