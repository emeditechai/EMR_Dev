/* ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════
   2657  Master > Nursing Stations: room-wise in-charge nurse allotment
         A nursing station looks after a ward; each IPD room of that ward (RoomMaster.WardId) can now have its own
         Responsible In-Charge Nurse (an active nursing staff user, Users.IsNursingStaff). A nurse can look after many
         rooms; a room has one in-charge nurse (on one active station). A room without one falls back to the station's
         Responsible In-Charge Nurse.
         - table NursingStationRoomNurse
         - usp_Api_NsRoomNurse_Get  (rooms of the ward with their allotment, the nurses to choose from)
         - usp_Api_NsRoomNurse_Save (replaces the station's allotment; rooms outside the station's ward are dropped)
         - usp_Api_NursingStation_GetList: RoomsInWard, RoomsAllotted
         - usp_Api_IpdNursingStation_Board: each patient's RoomNumber and InChargeNurse (room, else the station's)
         - Web endpoint NursingStations/RoomAllotment (the form's room grid, the Details page)
         Re-runnable.
   ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════ */
SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID('dbo.NursingStationRoomNurse', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.NursingStationRoomNurse
    (
        NsRoomNurseId     INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_NursingStationRoomNurse PRIMARY KEY,
        CompanyId         INT NOT NULL,
        BranchId          INT NULL,
        NursingStationId  INT NOT NULL CONSTRAINT FK_NsRoomNurse_Station REFERENCES dbo.NursingStationMaster (NursingStationId) ON DELETE CASCADE,
        RoomId            INT NOT NULL CONSTRAINT FK_NsRoomNurse_Room REFERENCES dbo.RoomMaster (RoomId) ON DELETE CASCADE,
        NurseUserId       INT NOT NULL CONSTRAINT FK_NsRoomNurse_User REFERENCES dbo.Users (Id),
        CreatedBy         INT NULL,
        CreatedDate       DATETIME NOT NULL CONSTRAINT DF_NsRoomNurse_Created DEFAULT (GETDATE()),
        ModifiedBy        INT NULL,
        ModifiedDate      DATETIME NULL,
        CONSTRAINT UQ_NsRoomNurse_StationRoom UNIQUE (NursingStationId, RoomId)
    );
    CREATE INDEX IX_NsRoomNurse_Room ON dbo.NursingStationRoomNurse (RoomId) INCLUDE (NursingStationId, NurseUserId);
END
GO
-- deleting a nursing station or a room (Master > Nursing Stations / Rooms > Delete) removes its room allotment with it
IF EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = 'FK_NsRoomNurse_Room' AND delete_referential_action = 0)
BEGIN
    ALTER TABLE dbo.NursingStationRoomNurse DROP CONSTRAINT FK_NsRoomNurse_Room;
    ALTER TABLE dbo.NursingStationRoomNurse ADD CONSTRAINT FK_NsRoomNurse_Room FOREIGN KEY (RoomId) REFERENCES dbo.RoomMaster (RoomId) ON DELETE CASCADE;
END
IF EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = 'FK_NsRoomNurse_Station' AND delete_referential_action = 0)
BEGIN
    ALTER TABLE dbo.NursingStationRoomNurse DROP CONSTRAINT FK_NsRoomNurse_Station;
    ALTER TABLE dbo.NursingStationRoomNurse ADD CONSTRAINT FK_NsRoomNurse_Station FOREIGN KEY (NursingStationId)
        REFERENCES dbo.NursingStationMaster (NursingStationId) ON DELETE CASCADE;
END
GO

-- display name of a user, as the nurse pickers show it
CREATE OR ALTER FUNCTION dbo.ufn_NsNurseName (@UserId INT)
RETURNS NVARCHAR(200)
AS
BEGIN
    RETURN (SELECT TOP (1) LTRIM(RTRIM(COALESCE(NULLIF(u.FullName, N''), NULLIF(LTRIM(RTRIM(CONCAT(u.FirstName, N' ', u.LastName))), N''), u.Username)))
            FROM dbo.Users u WHERE u.Id = @UserId);
END
GO

-- the rooms of a ward with their in-charge nurse on this station (or on another station), and the nurses to choose from
CREATE OR ALTER PROCEDURE dbo.usp_Api_NsRoomNurse_Get
    @CompanyId INT, @BranchId INT, @WardId INT, @NursingStationId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @NursingStationId <= 0 SET @NursingStationId = NULL;

    -- 0 rooms of the ward (active rooms, and an inactive one still allotted on this station)
    SELECT r.RoomId, r.RoomNumber, r.RoomType, r.RoomCategory, r.BedCapacity, CAST(r.IsIsolation AS BIT) AS IsIsolation, CAST(r.IsActive AS BIT) AS IsActive,
           (SELECT COUNT(*) FROM dbo.BedMaster b JOIN dbo.IpdAdmission a ON a.CurrentBedId = b.BedId AND a.IsOpen = 1
             WHERE b.RoomId = r.RoomId AND a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED', 'BILL_FINAL')) AS Patients,
           mine.NurseUserId, dbo.ufn_NsNurseName(mine.NurseUserId) AS NurseName,
           oth.NursingStationId AS OtherStationId, oth.StationCode AS OtherStationCode, oth.StationName AS OtherStationName,
           dbo.ufn_NsNurseName(oth.NurseUserId) AS OtherNurseName
    FROM dbo.RoomMaster r
    LEFT JOIN dbo.NursingStationRoomNurse mine ON mine.RoomId = r.RoomId AND mine.NursingStationId = @NursingStationId
    OUTER APPLY (SELECT TOP (1) x.NursingStationId, s.StationCode, s.StationName, x.NurseUserId
                 FROM dbo.NursingStationRoomNurse x JOIN dbo.NursingStationMaster s ON s.NursingStationId = x.NursingStationId AND s.IsActive = 1
                 WHERE x.RoomId = r.RoomId AND (@NursingStationId IS NULL OR x.NursingStationId <> @NursingStationId)
                 ORDER BY x.NsRoomNurseId) oth
    WHERE r.WardId = @WardId AND r.CompanyId = @CompanyId AND (r.IsActive = 1 OR mine.NsRoomNurseId IS NOT NULL)
    ORDER BY r.RoomNumber;

    -- 1 nurses: active nursing staff of the branch, and any nurse still allotted on this station
    SELECT u.Id, dbo.ufn_NsNurseName(u.Id) +
               ISNULL(N' (' + (SELECT TOP (1) ub.EmployeeCode FROM dbo.UserBranches ub WHERE ub.UserId = u.Id AND ub.IsActive = 1 AND NULLIF(ub.EmployeeCode, N'') IS NOT NULL) + N')', N'') AS Name,
           CAST(CASE WHEN u.IsNursingStaff = 1 AND u.IsActive = 1 THEN 1 ELSE 0 END AS BIT) AS IsCurrent
    FROM dbo.Users u
    WHERE u.CompanyId = @CompanyId
      AND ((u.IsNursingStaff = 1 AND u.IsActive = 1
            AND EXISTS (SELECT 1 FROM dbo.UserBranches ub WHERE ub.UserId = u.Id AND ub.BranchId = @BranchId AND ub.IsActive = 1))
           OR EXISTS (SELECT 1 FROM dbo.NursingStationRoomNurse x WHERE x.NursingStationId = @NursingStationId AND x.NurseUserId = u.Id))
    ORDER BY Name;

    -- 2 the station (its ward and responsible in-charge nurse)
    SELECT s.NursingStationId, s.StationCode, s.StationName, s.WardId, s.ResponsibleNurse, w.WardName
    FROM dbo.NursingStationMaster s LEFT JOIN dbo.WardMaster w ON w.WardId = s.WardId
    WHERE s.NursingStationId = @NursingStationId AND s.CompanyId = @CompanyId;
END
GO

-- replaces the station's room allotment; @Rooms = [{ "roomId": 1, "nurseUserId": 12 }] (a room left out = no in-charge nurse of its own)
CREATE OR ALTER PROCEDURE dbo.usp_Api_NsRoomNurse_Save
    @CompanyId INT, @BranchId INT, @UserId INT, @NursingStationId INT, @Rooms NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @sp BIT = 0, @msg NVARCHAR(600), @ward INT, @stBranch INT, @stActive BIT;
    BEGIN TRY
        SELECT @ward = WardId, @stBranch = BranchId, @stActive = IsActive FROM dbo.NursingStationMaster WHERE NursingStationId = @NursingStationId AND CompanyId = @CompanyId;
        IF @ward IS NULL THROW 59940, 'The nursing station was not found.', 1;

        CREATE TABLE #r (n INT IDENTITY(1,1), RoomId INT, NurseUserId INT);
        IF NULLIF(LTRIM(RTRIM(@Rooms)), N'') IS NOT NULL
        BEGIN
            IF ISJSON(@Rooms) = 0 THROW 59941, 'The room allotment could not be read.', 1;
            INSERT #r (RoomId, NurseUserId)
            SELECT j.roomId, j.nurseUserId FROM OPENJSON(@Rooms) WITH (roomId INT, nurseUserId INT) j WHERE ISNULL(j.nurseUserId, 0) > 0;
        END

        SELECT TOP (1) @msg = N'Room ' + ISNULL(r.RoomNumber, CAST(x.RoomId AS NVARCHAR(10))) + N' is listed twice.'
        FROM #r x LEFT JOIN dbo.RoomMaster r ON r.RoomId = x.RoomId
        WHERE (SELECT COUNT(*) FROM #r y WHERE y.RoomId = x.RoomId) > 1 ORDER BY x.n;
        IF @msg IS NOT NULL THROW 59942, @msg, 1;

        SELECT TOP (1) @msg = CASE WHEN r.RoomId IS NULL THEN N'A room of the allotment was not found.'
                                   ELSE N'Room ' + r.RoomNumber + N' is not in the ward of this nursing station.' END
        FROM #r x LEFT JOIN dbo.RoomMaster r ON r.RoomId = x.RoomId AND r.CompanyId = @CompanyId
        WHERE r.RoomId IS NULL OR r.WardId <> @ward ORDER BY x.n;
        IF @msg IS NOT NULL THROW 59943, @msg, 1;

        -- a new or changed nurse must be active nursing staff (an unchanged allotment of a nurse who has left is kept)
        SELECT TOP (1) @msg = N'Room ' + r.RoomNumber + N': ' + ISNULL(dbo.ufn_NsNurseName(x.NurseUserId), N'the nurse chosen') + N' is not active nursing staff.'
        FROM #r x JOIN dbo.RoomMaster r ON r.RoomId = x.RoomId
        LEFT JOIN dbo.Users u ON u.Id = x.NurseUserId AND u.CompanyId = @CompanyId AND u.IsNursingStaff = 1 AND u.IsActive = 1
        WHERE u.Id IS NULL
          AND NOT EXISTS (SELECT 1 FROM dbo.NursingStationRoomNurse o WHERE o.NursingStationId = @NursingStationId AND o.RoomId = x.RoomId AND o.NurseUserId = x.NurseUserId)
        ORDER BY x.n;
        IF @msg IS NOT NULL THROW 59944, @msg, 1;

        -- one in-charge nurse a room: not already allotted on another active station
        IF @stActive = 1
        BEGIN
            SELECT TOP (1) @msg = N'Room ' + r.RoomNumber + N' already has its in-charge nurse on nursing station ' + s.StationCode + N' (' + s.StationName + N'). Remove it there first.'
            FROM #r x JOIN dbo.RoomMaster r ON r.RoomId = x.RoomId
            JOIN dbo.NursingStationRoomNurse o ON o.RoomId = x.RoomId AND o.NursingStationId <> @NursingStationId
            JOIN dbo.NursingStationMaster s ON s.NursingStationId = o.NursingStationId AND s.IsActive = 1
            ORDER BY x.n;
            IF @msg IS NOT NULL THROW 59945, @msg, 1;
        END

        IF @tc = 0 BEGIN TRAN ELSE BEGIN SAVE TRAN ns_room; SET @sp = 1; END
        DELETE o FROM dbo.NursingStationRoomNurse o
        WHERE o.NursingStationId = @NursingStationId AND NOT EXISTS (SELECT 1 FROM #r x WHERE x.RoomId = o.RoomId);
        UPDATE o SET NurseUserId = x.NurseUserId, ModifiedBy = @UserId, ModifiedDate = GETDATE()
        FROM dbo.NursingStationRoomNurse o JOIN #r x ON x.RoomId = o.RoomId
        WHERE o.NursingStationId = @NursingStationId AND o.NurseUserId <> x.NurseUserId;
        INSERT dbo.NursingStationRoomNurse (CompanyId, BranchId, NursingStationId, RoomId, NurseUserId, CreatedBy)
        SELECT @CompanyId, ISNULL(@stBranch, @BranchId), @NursingStationId, x.RoomId, x.NurseUserId, @UserId
        FROM #r x WHERE NOT EXISTS (SELECT 1 FROM dbo.NursingStationRoomNurse o WHERE o.NursingStationId = @NursingStationId AND o.RoomId = x.RoomId);
        IF @tc = 0 COMMIT;

        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @NursingStationId AS NursingStationId,
               (SELECT COUNT(*) FROM #r) AS Rooms, (SELECT COUNT(DISTINCT NurseUserId) FROM #r) AS Nurses;
    END TRY
    BEGIN CATCH
        IF @tc = 0 AND @@TRANCOUNT > 0 ROLLBACK;
        ELSE IF @tc > 0 AND @sp = 1 AND XACT_STATE() = 1 ROLLBACK TRAN ns_room;
        SELECT CAST(0 AS BIT) AS Success, CAST(ERROR_MESSAGE() AS NVARCHAR(600)) AS Error;
    END CATCH
END
GO

-- 3.2 Nursing Station Master List (+ 2657: rooms of the ward and how many have their own in-charge nurse)
CREATE OR ALTER PROCEDURE dbo.usp_Api_NursingStation_GetList
    @WardId INT = NULL,
    @CompanyId INT = NULL,
    @BranchId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT 
        ns.NursingStationId,
        ns.StationCode,
        ns.StationName,
        ns.WardId,
        w.WardName,
        w.WardCode,
        w.WardType,
        f.FloorName,
        ns.ResponsibleNurse,
        ns.Description,
        ns.IsActive,
        ns.CreatedDate,
        (SELECT COUNT(*) FROM dbo.RoomMaster r WHERE r.WardId = ns.WardId AND r.IsActive = 1) AS RoomsInWard,
        (SELECT COUNT(*) FROM dbo.NursingStationRoomNurse x JOIN dbo.RoomMaster r ON r.RoomId = x.RoomId AND r.WardId = ns.WardId
          WHERE x.NursingStationId = ns.NursingStationId) AS RoomsAllotted
    FROM NursingStationMaster ns
    INNER JOIN WardMaster w ON ns.WardId = w.WardId
    LEFT JOIN FloorMaster f ON w.FloorId = f.FloorId
    WHERE (@WardId IS NULL OR ns.WardId = @WardId)
      AND (@CompanyId IS NULL OR ns.CompanyId = @CompanyId)
      AND (@BranchId IS NULL OR ns.BranchId = @BranchId OR ns.BranchId IS NULL)
    ORDER BY w.WardCode, ns.StationCode;
END;
GO
-- ── IPD > Nursing Station board (+ 2657: RoomNumber, InChargeNurse of the room, else of the station) ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdNursingStation_Board @CompanyId INT, @BranchId INT, @UserId INT, @StationId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE();
    DECLARE @late INT = ISNULL((SELECT TOP (1) IpdMarLateMinutes FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC), 60),
            @nh INT = ISNULL((SELECT TOP (1) IpdNursingAssessHours FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC), 24),
            @dh INT = ISNULL((SELECT TOP (1) IpdDoctorAssessHours FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC), 24);
    DECLARE @ward INT = (SELECT WardId FROM dbo.NursingStationMaster WHERE NursingStationId = @StationId AND BranchId = @BranchId);

    -- 0 stations of the branch
    SELECT s.NursingStationId, s.StationName, s.WardId, w.WardName,
           (SELECT COUNT(*) FROM dbo.IpdAdmission a JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
            WHERE a.BranchId = @BranchId AND a.IsOpen = 1 AND a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED', 'BILL_FINAL') AND b.WardId = s.WardId) AS Patients
    FROM dbo.NursingStationMaster s LEFT JOIN dbo.WardMaster w ON w.WardId = s.WardId
    WHERE s.BranchId = @BranchId AND s.IsActive = 1 ORDER BY s.StationName;

    -- 1 patients with their tasks
    ;WITH adm AS (
        SELECT a.AdmissionId, a.IpNo, a.AdmissionAt, a.Status, a.ConsultantDoctorId, a.PatientId, b.BedNumber, b.WardId, b.RoomId
        FROM dbo.IpdAdmission a JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
        WHERE a.CompanyId = @CompanyId AND a.BranchId = @BranchId AND a.IsOpen = 1 AND a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED', 'BILL_FINAL')
          AND (@ward IS NULL OR b.WardId = @ward))
    SELECT x.AdmissionId, x.IpNo, x.BedNumber, w.WardName, x.Status, x.AdmissionAt,
           LTRIM(RTRIM(CONCAT(p.Salutation, N' ', p.FirstName, N' ', p.LastName))) AS PatientName, p.PatientCode, p.Gender, p.KnownAllergies,
           d.FullName AS ConsultantName,
           rm.RoomNumber, COALESCE(inc.NurseName, stn.ResponsibleNurse) AS InChargeNurse,                     -- 2657: room-wise in-charge nurse
           CASE WHEN inc.NurseName IS NOT NULL THEN 'ROOM' WHEN stn.ResponsibleNurse IS NOT NULL THEN 'STATION' END AS InChargeFrom,
           v.News2, v.News2Risk, v.ObservedAt AS LastVitalsAt,
           DATEADD(MINUTE, dbo.fn_Ipd_VitalsEveryMinutes(v.News2, v.News2Risk), ISNULL(v.ObservedAt, x.AdmissionAt)) AS VitalsDueAt,
           md.DueNext, md.Overdue,
           (SELECT COUNT(*) FROM dbo.IpdOrder o WHERE o.AdmissionId = x.AdmissionId AND o.Status = 'ACTIVE' AND o.AckAt IS NULL) AS NewOrders,
           (SELECT COUNT(*) FROM dbo.IpdOrder o WHERE o.AdmissionId = x.AdmissionId AND o.Source <> 'DIRECT' AND o.CountersignedAt IS NULL AND o.Status <> 'CANCELLED') AS ToCountersign,
           (SELECT COUNT(*) FROM dbo.IpdOrder o WHERE o.AdmissionId = x.AdmissionId AND o.Source <> 'DIRECT' AND o.CountersignedAt IS NULL AND o.Status <> 'CANCELLED' AND o.CountersignDueAt < @now) AS CountersignOverdue,
           (SELECT COUNT(*) FROM dbo.LabOrder lo JOIN dbo.SampleCollection sc ON sc.Laborderid = lo.LabOrderId
            WHERE lo.AdmissionId = x.AdmissionId AND ISNULL(lo.IsActive, 1) = 1 AND ISNULL(sc.Is_Active, 1) = 1 AND ISNULL(sc.Iscancelled, 0) = 0 AND sc.CollectionstatusID IN (1, 3)) AS PendingSamples,
           CAST(CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.IpdAssessment WHERE AdmissionId = x.AdmissionId AND Kind = 'NURSING' AND Status = 'SIGNED')
                      AND DATEADD(HOUR, @nh, x.AdmissionAt) < @now THEN 1 ELSE 0 END AS BIT) AS NursingAssessOverdue,
           CAST(CASE WHEN NOT EXISTS (SELECT 1 FROM dbo.IpdAssessment WHERE AdmissionId = x.AdmissionId AND Kind = 'DOCTOR' AND Status = 'SIGNED')
                      AND DATEADD(HOUR, @dh, x.AdmissionAt) < @now THEN 1 ELSE 0 END AS BIT) AS DoctorAssessOverdue,
           mf.RiskLevel AS FallRisk, br.RiskLevel AS PressureRisk,
           (SELECT COUNT(*) FROM dbo.IpdCrossConsult c WHERE c.AdmissionId = x.AdmissionId AND c.Status = 'REQUESTED') AS ConsultsWaiting,
           (SELECT COUNT(*) FROM dbo.IpdIncident i WHERE i.AdmissionId = x.AdmissionId AND i.Status = 'OPEN') AS OpenIncidents,
           (SELECT TOP (1) DietType FROM dbo.IpdOrder o WHERE o.AdmissionId = x.AdmissionId AND o.OrderType = 'DIET' AND o.Status = 'ACTIVE' ORDER BY o.OrderedAt DESC) AS Diet,
           @now AS ServerNow
    FROM adm x
    JOIN dbo.PatientMaster p ON p.PatientId = x.PatientId
    LEFT JOIN dbo.WardMaster w ON w.WardId = x.WardId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = x.ConsultantDoctorId
    LEFT JOIN dbo.RoomMaster rm ON rm.RoomId = x.RoomId
    OUTER APPLY (SELECT TOP (1) dbo.ufn_NsNurseName(rn.NurseUserId) AS NurseName
                 FROM dbo.NursingStationRoomNurse rn JOIN dbo.NursingStationMaster s ON s.NursingStationId = rn.NursingStationId AND s.IsActive = 1
                 WHERE rn.RoomId = x.RoomId ORDER BY CASE WHEN rn.NursingStationId = @StationId THEN 0 ELSE 1 END, rn.NsRoomNurseId) inc
    OUTER APPLY (SELECT TOP (1) NULLIF(LTRIM(RTRIM(s.ResponsibleNurse)), N'') AS ResponsibleNurse FROM dbo.NursingStationMaster s
                 WHERE s.WardId = x.WardId AND s.BranchId = @BranchId AND s.IsActive = 1
                 ORDER BY CASE WHEN s.NursingStationId = @StationId THEN 0 ELSE 1 END, s.NursingStationId) stn
    OUTER APPLY (SELECT TOP (1) ObservedAt, News2, News2Risk FROM dbo.IpdVital WHERE AdmissionId = x.AdmissionId AND Status = 'ACTIVE' ORDER BY ObservedAt DESC) v
    OUTER APPLY (SELECT TOP (1) RiskLevel FROM dbo.IpdRiskScore WHERE AdmissionId = x.AdmissionId AND Kind = 'MORSE' AND Status = 'ACTIVE' ORDER BY AssessedAt DESC) mf
    OUTER APPLY (SELECT TOP (1) RiskLevel FROM dbo.IpdRiskScore WHERE AdmissionId = x.AdmissionId AND Kind = 'BRADEN' AND Status = 'ACTIVE' ORDER BY AssessedAt DESC) br
    OUTER APPLY (SELECT SUM(CASE WHEN m.DoseStatus = 'DUE' OR (m.DoseStatus = 'UPCOMING' AND m.DueAt <= DATEADD(HOUR, 2, @now)) THEN 1 ELSE 0 END) AS DueNext,
                        SUM(CASE WHEN m.DoseStatus = 'OVERDUE' THEN 1 ELSE 0 END) AS Overdue
                 FROM dbo.fn_Ipd_MarDoses(x.AdmissionId, DATEADD(HOUR, -24, @now), DATEADD(HOUR, 2, @now), @late) m WHERE m.DueAt IS NOT NULL) md
    ORDER BY CASE v.News2Risk WHEN 'HIGH' THEN 0 WHEN 'MEDIUM' THEN 1 WHEN 'LOW_MEDIUM' THEN 2 ELSE 3 END, w.WardName, x.BedNumber;
END;
GO

-- ── Web endpoint: the room grid of the station form and the Details page (same controls as the pages' own) ──
DECLARE @co INT, @pg INT, @ctl INT;
DECLARE cc CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT CompanyId FROM dbo.PageMaster WHERE Page_Code IN (N'MASTER.NURSINGSTATIONS', N'MASTER.WARDS');
OPEN cc; FETCH NEXT FROM cc INTO @co;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @pg = NULL; SET @ctl = NULL;
    SELECT @pg = Page_ID FROM dbo.PageMaster WHERE Page_Code = N'MASTER.NURSINGSTATIONS' AND CompanyId = @co;
    SELECT @ctl = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @pg AND Control_Code = 'VIEW';
    IF @pg IS NOT NULL AND @ctl IS NOT NULL
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pg, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'GET', @Controller = N'NursingStations', @Action = N'RoomAllotment', @Source = 'SEED';
    SET @pg = NULL; SET @ctl = NULL;
    SELECT @pg = Page_ID FROM dbo.PageMaster WHERE Page_Code = N'MASTER.WARDS' AND CompanyId = @co;
    SELECT @ctl = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @pg AND Control_Code = 'NURSING_STATIONS';
    IF @pg IS NOT NULL AND @ctl IS NOT NULL
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pg, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'GET', @Controller = N'NursingStations', @Action = N'RoomAllotment', @Source = 'SEED';
    FETCH NEXT FROM cc INTO @co;
END
CLOSE cc; DEALLOCATE cc;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
