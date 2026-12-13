/* ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════
   2658  Master > Nursing Stations: the in-charge nurse is allotted room-wise only (2657); the station-level
         "Responsible In-Charge Nurse" field is gone from the form.
         - NursingStationMaster.ResponsibleNurse is kept as a read-only summary of the station's room nurses
           ("Anj Por", "Anj Por +1"), refreshed on every save (usp_NsRoomNurse_Summary) - the station list, its Details
           and the Ward Details page keep showing it.
         - existing stations: a station-level nurse that is exactly one active nursing staff user becomes the in-charge
           nurse of every active room of the ward that has none yet (and is not looked after on another active station).
           A name that matches no user is left as it was on the station (shown, not used on the board).
         - usp_Api_IpdNursingStation_Board: InChargeNurse = the room's nurse only (no station fallback any more).
         Re-runnable.
   ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════ */
SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

-- the station's in-charge nurse(s) as one line, from its room allotment (rooms of its ward)
CREATE OR ALTER PROCEDURE dbo.usp_NsRoomNurse_Summary @NursingStationId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @n TABLE (Name NVARCHAR(200), Rooms INT);
    INSERT @n (Name, Rooms)
    SELECT dbo.ufn_NsNurseName(x.NurseUserId), COUNT(*)
    FROM dbo.NursingStationRoomNurse x
    JOIN dbo.NursingStationMaster s ON s.NursingStationId = x.NursingStationId
    JOIN dbo.RoomMaster r ON r.RoomId = x.RoomId AND r.WardId = s.WardId
    WHERE x.NursingStationId = @NursingStationId
    GROUP BY x.NurseUserId;
    DECLARE @cnt INT = (SELECT COUNT(*) FROM @n), @first NVARCHAR(200) = (SELECT TOP (1) Name FROM @n ORDER BY Rooms DESC, Name);
    UPDATE dbo.NursingStationMaster
       SET ResponsibleNurse = CASE WHEN @cnt = 0 THEN NULL WHEN @cnt = 1 THEN LEFT(@first, 150)
                                   ELSE LEFT(@first, 140) + N' +' + CAST(@cnt - 1 AS NVARCHAR(5)) END
     WHERE NursingStationId = @NursingStationId;
END
GO

-- (2658: also refreshes NursingStationMaster.ResponsibleNurse from the room nurses) replaces the station's room allotment; @Rooms = [{ "roomId": 1, "nurseUserId": 12 }] (a room left out = no in-charge nurse of its own)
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
        EXEC dbo.usp_NsRoomNurse_Summary @NursingStationId;   -- 2658: the station's in-charge nurse(s) = its room nurses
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

-- ── IPD > Nursing Station board (+ 2657/2658: RoomNumber, InChargeNurse of the room) ──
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
           rm.RoomNumber, inc.NurseName AS InChargeNurse,                                                      -- 2657/2658: the room's in-charge nurse
           CASE WHEN inc.NurseName IS NOT NULL THEN 'ROOM' END AS InChargeFrom,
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
    OUTER APPLY (SELECT TOP (1) ObservedAt, News2, News2Risk FROM dbo.IpdVital WHERE AdmissionId = x.AdmissionId AND Status = 'ACTIVE' ORDER BY ObservedAt DESC) v
    OUTER APPLY (SELECT TOP (1) RiskLevel FROM dbo.IpdRiskScore WHERE AdmissionId = x.AdmissionId AND Kind = 'MORSE' AND Status = 'ACTIVE' ORDER BY AssessedAt DESC) mf
    OUTER APPLY (SELECT TOP (1) RiskLevel FROM dbo.IpdRiskScore WHERE AdmissionId = x.AdmissionId AND Kind = 'BRADEN' AND Status = 'ACTIVE' ORDER BY AssessedAt DESC) br
    OUTER APPLY (SELECT SUM(CASE WHEN m.DoseStatus = 'DUE' OR (m.DoseStatus = 'UPCOMING' AND m.DueAt <= DATEADD(HOUR, 2, @now)) THEN 1 ELSE 0 END) AS DueNext,
                        SUM(CASE WHEN m.DoseStatus = 'OVERDUE' THEN 1 ELSE 0 END) AS Overdue
                 FROM dbo.fn_Ipd_MarDoses(x.AdmissionId, DATEADD(HOUR, -24, @now), DATEADD(HOUR, 2, @now), @late) m WHERE m.DueAt IS NOT NULL) md
    ORDER BY CASE v.News2Risk WHEN 'HIGH' THEN 0 WHEN 'MEDIUM' THEN 1 WHEN 'LOW_MEDIUM' THEN 2 ELSE 3 END, w.WardName, x.BedNumber;
END;
GO

-- ── existing stations: the station-level nurse becomes the room-wise in-charge nurse of the ward's free rooms ──
DECLARE @conv TABLE (NursingStationId INT PRIMARY KEY, NurseUserId INT);
INSERT @conv (NursingStationId, NurseUserId)
SELECT s.NursingStationId, MIN(u.Id)
FROM dbo.NursingStationMaster s
JOIN dbo.Users u ON u.CompanyId = s.CompanyId AND u.IsNursingStaff = 1 AND u.IsActive = 1
                AND dbo.ufn_NsNurseName(u.Id) = LTRIM(RTRIM(s.ResponsibleNurse))
WHERE NULLIF(LTRIM(RTRIM(s.ResponsibleNurse)), N'') IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM dbo.NursingStationRoomNurse x WHERE x.NursingStationId = s.NursingStationId)
GROUP BY s.NursingStationId
HAVING COUNT(*) = 1;

INSERT dbo.NursingStationRoomNurse (CompanyId, BranchId, NursingStationId, RoomId, NurseUserId, CreatedBy)
SELECT s.CompanyId, s.BranchId, s.NursingStationId, r.RoomId, c.NurseUserId, NULL
FROM @conv c
JOIN dbo.NursingStationMaster s ON s.NursingStationId = c.NursingStationId
JOIN dbo.RoomMaster r ON r.WardId = s.WardId AND r.IsActive = 1
WHERE NOT EXISTS (SELECT 1 FROM dbo.NursingStationRoomNurse x JOIN dbo.NursingStationMaster o ON o.NursingStationId = x.NursingStationId AND o.IsActive = 1
                  WHERE x.RoomId = r.RoomId)
  AND NOT EXISTS (SELECT 1 FROM dbo.NursingStationRoomNurse x WHERE x.NursingStationId = s.NursingStationId AND x.RoomId = r.RoomId);

-- the summary of every station that has a room allotment
DECLARE @id INT;
DECLARE sc CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT NursingStationId FROM dbo.NursingStationRoomNurse;
OPEN sc; FETCH NEXT FROM sc INTO @id;
WHILE @@FETCH_STATUS = 0 BEGIN EXEC dbo.usp_NsRoomNurse_Summary @id; FETCH NEXT FROM sc INTO @id; END
CLOSE sc; DEALLOCATE sc;

SELECT s.StationCode, s.ResponsibleNurse,
       (SELECT COUNT(*) FROM dbo.NursingStationRoomNurse x WHERE x.NursingStationId = s.NursingStationId) AS RoomsAllotted,
       CASE WHEN EXISTS (SELECT 1 FROM dbo.NursingStationRoomNurse x WHERE x.NursingStationId = s.NursingStationId) THEN 'room-wise' ELSE 'not converted' END AS State
FROM dbo.NursingStationMaster s ORDER BY s.StationCode;
GO
