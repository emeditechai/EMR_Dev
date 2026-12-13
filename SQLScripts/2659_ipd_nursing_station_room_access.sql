/* ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════
   2659  IPD > Nursing Station: what a user sees follows the room-wise in-charge nurse allotment (Master > Nursing Stations, 2657/2658).
         - super admin, or a user holding the Administrator role in the branch (as EMR.Web AdministratorCheck): every station, as before.
         - any other user: only the patients in the rooms allotted to them (on an active station of the branch); the station list
           shows only their stations; a user with no room sees an empty board with the reason.
         - ward alerts of doctors' prescriptions: the list, the View popup and "mark seen" follow the same rule; the bell goes only to
           the room's in-charge nurse(s) and the super admin / Administrator users who may open the page.
         Re-runnable.
   ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════ */
SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

-- 1 = super admin, or the Administrator role in the branch (EMR.Web Services/AdministratorCheck.cs)
CREATE OR ALTER FUNCTION dbo.ufn_Ipd_SeesAllStations (@UserId INT, @BranchId INT)
RETURNS BIT
AS
BEGIN
    IF EXISTS (SELECT 1 FROM dbo.Users WHERE Id = @UserId AND ISNULL(IsSuperAdmin, 0) = 1) RETURN 1;
    IF EXISTS (SELECT 1 FROM dbo.Userroles ur JOIN dbo.roles r ON r.Id = ur.RoleId
               WHERE ur.UserId = @UserId AND ur.IsActive = 1 AND (ur.Branch_ID IS NULL OR ur.Branch_ID = @BranchId)
                 AND r.Name IN (N'Administrator', N'SuperAdmin', N'Super Admin')) RETURN 1;
    RETURN 0;
END
GO

-- the rooms allotted to a user on the active nursing stations of the branch (a room of the station's ward)
CREATE OR ALTER FUNCTION dbo.ufn_Ipd_MyRooms (@UserId INT, @BranchId INT)
RETURNS TABLE
AS RETURN
    SELECT x.RoomId, x.NursingStationId
    FROM dbo.NursingStationRoomNurse x
    JOIN dbo.NursingStationMaster s ON s.NursingStationId = x.NursingStationId AND s.IsActive = 1 AND (s.BranchId = @BranchId OR s.BranchId IS NULL)
    JOIN dbo.RoomMaster r ON r.RoomId = x.RoomId AND r.WardId = s.WardId
    WHERE x.NurseUserId = @UserId;
GO

-- 1 = the user may see this admission on the Nursing Station (all, or the patient's current room is theirs)
CREATE OR ALTER FUNCTION dbo.ufn_Ipd_StationSeesAdmission (@UserId INT, @BranchId INT, @AdmissionId INT)
RETURNS BIT
AS
BEGIN
    IF dbo.ufn_Ipd_SeesAllStations(@UserId, @BranchId) = 1 RETURN 1;
    IF EXISTS (SELECT 1 FROM dbo.IpdAdmission a JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
               JOIN dbo.ufn_Ipd_MyRooms(@UserId, @BranchId) m ON m.RoomId = b.RoomId
               WHERE a.AdmissionId = @AdmissionId) RETURN 1;
    RETURN 0;
END
GO

-- ── IPD > Nursing Station board (+ 2657/2658: RoomNumber, InChargeNurse of the room; 2659: a user who is not super admin /
--    Administrator sees only the rooms allotted to them; set 2 = what this user may see) ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdNursingStation_Board @CompanyId INT, @BranchId INT, @UserId INT, @StationId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE();
    DECLARE @late INT = ISNULL((SELECT TOP (1) IpdMarLateMinutes FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC), 60),
            @nh INT = ISNULL((SELECT TOP (1) IpdNursingAssessHours FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC), 24),
            @dh INT = ISNULL((SELECT TOP (1) IpdDoctorAssessHours FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC), 24);
    DECLARE @ward INT = (SELECT WardId FROM dbo.NursingStationMaster WHERE NursingStationId = @StationId AND BranchId = @BranchId);
    DECLARE @all BIT = dbo.ufn_Ipd_SeesAllStations(@UserId, @BranchId);
    DECLARE @mine TABLE (RoomId INT PRIMARY KEY, NursingStationId INT);       -- the rooms allotted to this user (2657)
    IF @all = 0
        INSERT @mine (RoomId, NursingStationId) SELECT RoomId, MIN(NursingStationId) FROM dbo.ufn_Ipd_MyRooms(@UserId, @BranchId) GROUP BY RoomId;

    -- 0 stations of the branch
    SELECT s.NursingStationId, s.StationName, s.WardId, w.WardName,
           (SELECT COUNT(*) FROM dbo.IpdAdmission a JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
            WHERE a.BranchId = @BranchId AND a.IsOpen = 1 AND a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED', 'BILL_FINAL') AND b.WardId = s.WardId
              AND (@all = 1 OR b.RoomId IN (SELECT RoomId FROM @mine WHERE NursingStationId = s.NursingStationId))) AS Patients
    FROM dbo.NursingStationMaster s LEFT JOIN dbo.WardMaster w ON w.WardId = s.WardId
    WHERE s.BranchId = @BranchId AND s.IsActive = 1
      AND (@all = 1 OR EXISTS (SELECT 1 FROM @mine m WHERE m.NursingStationId = s.NursingStationId))
    ORDER BY s.StationName;

    -- 1 patients with their tasks
    ;WITH adm AS (
        SELECT a.AdmissionId, a.IpNo, a.AdmissionAt, a.Status, a.ConsultantDoctorId, a.PatientId, b.BedNumber, b.WardId, b.RoomId
        FROM dbo.IpdAdmission a JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
        WHERE a.CompanyId = @CompanyId AND a.BranchId = @BranchId AND a.IsOpen = 1 AND a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED', 'BILL_FINAL')
          AND (@ward IS NULL OR b.WardId = @ward)
          AND (@all = 1 OR b.RoomId IN (SELECT RoomId FROM @mine)))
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

    -- 2 what this user may see (2659)
    SELECT @all AS SeesAll,
           (SELECT COUNT(*) FROM @mine) AS MyRooms,
           (SELECT STRING_AGG(r.RoomNumber, N', ') WITHIN GROUP (ORDER BY r.RoomNumber) FROM @mine m JOIN dbo.RoomMaster r ON r.RoomId = m.RoomId) AS MyRoomList,
           dbo.ufn_NsNurseName(@UserId) AS UserName;
END;
GO

-- 2659: + @UserId - only the alerts of patients this user may see
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdWardAlert_List @CompanyId INT, @BranchId INT, @StationId INT = NULL, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @all BIT = CASE WHEN @UserId IS NULL THEN 1 ELSE dbo.ufn_Ipd_SeesAllStations(@UserId, @BranchId) END;
    DECLARE @ward INT = (SELECT WardId FROM dbo.NursingStationMaster WHERE NursingStationId = @StationId AND (BranchId = @BranchId OR BranchId IS NULL));
    SELECT al.AlertId, al.AdmissionId, al.Kind, al.Severity, al.Title, al.Message, al.CreatedAt, cu.FullName AS CreatedByName, al.AckAt, au.FullName AS AckByName,
           w.WardName, b.BedNumber, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName
    FROM dbo.IpdWardAlert al
    JOIN dbo.IpdAdmission a ON a.AdmissionId = al.AdmissionId
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
    LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    LEFT JOIN dbo.Users cu ON cu.Id = al.CreatedBy
    LEFT JOIN dbo.Users au ON au.Id = al.AckBy
    WHERE al.CompanyId = @CompanyId AND al.BranchId = @BranchId AND a.IsOpen = 1
      AND (@ward IS NULL OR b.WardId = @ward OR al.WardId = @ward)
      AND (al.AckAt IS NULL OR al.AckAt >= CAST(GETDATE() AS DATE))
      AND (@all = 1 OR b.RoomId IN (SELECT RoomId FROM dbo.ufn_Ipd_MyRooms(@UserId, @BranchId)))
    ORDER BY CASE WHEN al.AckAt IS NULL THEN 0 ELSE 1 END, CASE WHEN al.Severity = 'WARNING' THEN 0 ELSE 1 END, al.CreatedAt DESC;
END;
GO

-- 2659: + @UserId - nothing for an alert of a patient this user may not see
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdWardAlert_Detail @CompanyId INT, @BranchId INT, @AlertId INT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @adm INT, @rx INT, @at DATETIME, @prev DATETIME;
    SELECT @adm = AdmissionId, @rx = RefId, @at = CreatedAt FROM dbo.IpdWardAlert WHERE AlertId = @AlertId AND CompanyId = @CompanyId AND BranchId = @BranchId;
    IF @adm IS NULL OR (@UserId IS NOT NULL AND dbo.ufn_Ipd_StationSeesAdmission(@UserId, @BranchId, @adm) = 0) RETURN;
    SET @prev = (SELECT MAX(p.CreatedAt) FROM dbo.IpdWardAlert p WHERE p.AdmissionId = @adm AND p.Kind = 'VISIT_RX' AND p.RefId = @rx AND p.AlertId <> @AlertId AND p.CreatedAt <= @at);
    -- 1 the alert
    SELECT al.AlertId, al.AdmissionId, al.Kind, al.Severity, al.Title, al.Message, al.CreatedAt, cu.FullName AS CreatedByName, al.AckAt, au.FullName AS AckByName,
           ISNULL(w.WardName, aw.WardName) AS WardName, b.BedNumber, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName,
           alg.Allergies, alg.Recorded AS AllergyRecorded, alg.IsNone AS NoKnownAllergy,
           x.RxId, d.FullName AS DoctorName, x.VisitAt, x.VisitType, vc.ItemName AS VisitName, x.Advice
    FROM dbo.IpdWardAlert al
    JOIN dbo.IpdAdmission a ON a.AdmissionId = al.AdmissionId
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    OUTER APPLY dbo.fn_Ipd_AllergyStatus(a.PatientId) alg
    LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
    LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    LEFT JOIN dbo.WardMaster aw ON aw.WardId = al.WardId
    LEFT JOIN dbo.Users cu ON cu.Id = al.CreatedBy
    LEFT JOIN dbo.Users au ON au.Id = al.AckBy
    LEFT JOIN dbo.IpdVisitRx x ON al.Kind = 'VISIT_RX' AND x.RxId = al.RefId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = x.DoctorId
    LEFT JOIN dbo.IpdCharge vc ON vc.ChargeId = x.ChargeId
    WHERE al.AlertId = @AlertId;
    -- 2 the items of the visit's prescription (this alert's first)
    SELECT i.RxItemId, i.Kind, i.RefId, i.Summary, i.CreatedAt, i.CreatedByName, i.Status, i.StatusNote,
           CAST(CASE WHEN i.CreatedAt <= @at AND (@prev IS NULL OR i.CreatedAt > @prev) THEN 1 ELSE 0 END AS BIT) AS InAlert
    FROM dbo.fn_Ipd_VisitRxItems(@adm) i
    WHERE i.RxId = @rx
    ORDER BY CASE WHEN i.CreatedAt <= @at AND (@prev IS NULL OR i.CreatedAt > @prev) THEN 0 ELSE 1 END, i.RxItemId;
END;
GO

-- 2659: only an alert of a patient this user may see
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdWardAlert_Ack @CompanyId INT, @BranchId INT, @UserId INT, @AlertId INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.IpdWardAlert WHERE AlertId = @AlertId AND CompanyId = @CompanyId AND BranchId = @BranchId
                   AND dbo.ufn_Ipd_StationSeesAdmission(@UserId, @BranchId, AdmissionId) = 1)
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'This patient''s room is not allotted to you on the Nursing Station.' AS Error; RETURN; END
    UPDATE dbo.IpdWardAlert SET AckBy = @UserId, AckAt = GETDATE()
    WHERE AlertId = @AlertId AND CompanyId = @CompanyId AND BranchId = @BranchId AND AckAt IS NULL;
    IF @@ROWCOUNT = 0 SELECT CAST(0 AS BIT) AS Success, N'The alert was not found or is already marked seen.' AS Error;
    ELSE SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @AlertId AS AlertId;
END;
GO

-- 2659: + set 2, the users who may see this patient (the web app notifies set 1 ∩ set 2)
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdVisitRx_Alert
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @ChargeId BIGINT, @ItemIds NVARCHAR(MAX) = NULL, @AdviceChanged BIT = 0, @Urgent BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @rx INT, @doc NVARCHAR(200), @visit NVARCHAR(500), @advice NVARCHAR(2000);
    SELECT @rx = x.RxId, @doc = d.FullName, @visit = c.ItemName, @advice = x.Advice
    FROM dbo.IpdVisitRx x JOIN dbo.IpdAdmission a ON a.AdmissionId = x.AdmissionId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = x.DoctorId LEFT JOIN dbo.IpdCharge c ON c.ChargeId = x.ChargeId
    WHERE x.ChargeId = @ChargeId AND x.AdmissionId = @AdmissionId AND a.CompanyId = @CompanyId AND a.BranchId = @BranchId;
    IF @rx IS NULL BEGIN SELECT CAST(0 AS BIT) AS Success, N'The visit has no prescription.' AS Error; RETURN; END

    DECLARE @items TABLE (Kind VARCHAR(10), Summary NVARCHAR(500), Seq INT);
    INSERT @items SELECT i.Kind, i.Summary, i.RxItemId FROM dbo.IpdVisitRxItem i
    WHERE i.RxId = @rx AND ISJSON(@ItemIds) = 1 AND i.RxItemId IN (SELECT TRY_CAST(value AS INT) FROM OPENJSON(@ItemIds));
    IF NOT EXISTS (SELECT 1 FROM @items) AND ISNULL(@AdviceChanged, 0) = 0 BEGIN SELECT CAST(0 AS BIT) AS Success, N'Nothing new to tell the ward.' AS Error; RETURN; END

    DECLARE @ward INT, @wardName NVARCHAR(150), @bed NVARCHAR(50), @patient NVARCHAR(300), @ip NVARCHAR(40), @station INT, @stationName NVARCHAR(150);
    SELECT @ward = b.WardId, @wardName = w.WardName, @bed = b.BedNumber, @ip = a.IpNo,
           @patient = LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName)))
    FROM dbo.IpdAdmission a JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    WHERE a.AdmissionId = @AdmissionId;
    SELECT TOP (1) @station = s.NursingStationId, @stationName = s.StationName FROM dbo.NursingStationMaster s
    WHERE s.WardId = @ward AND s.IsActive = 1 AND (s.BranchId = @BranchId OR s.BranchId IS NULL) ORDER BY s.NursingStationId;

    -- "2 Medicine, 1 LAB test, Transfer: …" then the lines
    DECLARE @label TABLE (Kind VARCHAR(10), Name NVARCHAR(40));
    INSERT @label VALUES ('MED', N'medicine'), ('LAB', N'LAB test'), ('RAD', N'radiology'), ('SERVICE', N'procedure / service'), ('DIET', N'diet'),
                         ('NURSING', N'nursing instruction'), ('CONSULT', N'cross-consultation'), ('TRANSFER', N'bed / ward transfer');
    DECLARE @counts NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(n.Cnt, N' ', l.Name), N', ') FROM (SELECT Kind, COUNT(*) AS Cnt FROM @items GROUP BY Kind) n JOIN @label l ON l.Kind = n.Kind);
    DECLARE @lines NVARCHAR(MAX) = (SELECT STRING_AGG(CONCAT(l.Name, N': ', i.Summary), N'; ') WITHIN GROUP (ORDER BY i.Seq) FROM @items i JOIN @label l ON l.Kind = i.Kind);
    DECLARE @title NVARCHAR(200) = LEFT(CONCAT(CASE WHEN @Urgent = 1 THEN N'URGENT · ' END, N'Doctor''s orders · ', ISNULL(@bed + N' ', N''), @patient), 200);
    DECLARE @msg NVARCHAR(1000) = LEFT(CONCAT(N'Dr ', @doc, N' (', @visit, N'): ', ISNULL(@counts, N''),
                                              CASE WHEN @AdviceChanged = 1 THEN CASE WHEN @counts IS NULL THEN N'advice' ELSE N' + advice' END END,
                                              CASE WHEN @lines IS NOT NULL THEN N'. ' + @lines END,
                                              CASE WHEN @AdviceChanged = 1 AND @advice IS NOT NULL THEN N'. Advice: ' + @advice END), 1000);

    INSERT dbo.IpdWardAlert (CompanyId, BranchId, WardId, AdmissionId, Kind, RefId, Severity, Title, Message, CreatedBy)
    VALUES (@CompanyId, @BranchId, @ward, @AdmissionId, 'VISIT_RX', @rx, CASE WHEN @Urgent = 1 THEN 'WARNING' ELSE 'INFO' END, @title, @msg, @UserId);
    DECLARE @alert INT = SCOPE_IDENTITY();

    SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @alert AS AlertId, CASE WHEN @Urgent = 1 THEN 'WARNING' ELSE 'INFO' END AS Severity,
           @title AS Title, @msg AS Message, @ward AS WardId, @wardName AS WardName, @station AS NursingStationId, @stationName AS StationName, @ip AS IpNo;
    -- the recipients (the web app leaves out the sender; a nested INSERT-EXEC is not allowed, so returned as it is)
    EXEC dbo.usp_Ipd_NursingStationUsers @CompanyId, @BranchId;
    -- 2 (2659) who of them may see this patient: super admin / Administrator, and the in-charge nurse(s) of the patient's room
    SELECT DISTINCT u.Id AS UserId
    FROM dbo.Users u
    WHERE u.IsActive = 1
      AND (dbo.ufn_Ipd_SeesAllStations(u.Id, @BranchId) = 1
           OR EXISTS (SELECT 1 FROM dbo.IpdAdmission a JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
                      JOIN dbo.NursingStationRoomNurse x ON x.RoomId = b.RoomId AND x.NurseUserId = u.Id
                      JOIN dbo.NursingStationMaster s ON s.NursingStationId = x.NursingStationId AND s.IsActive = 1
                      WHERE a.AdmissionId = @AdmissionId))
      AND (ISNULL(u.IsSuperAdmin, 0) = 1 OR u.CompanyId = @CompanyId);
END;
GO
