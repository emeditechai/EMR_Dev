-- ============================================================================================================
-- 2649  Phlebotomist app: Skip a visit, revisit a skipped / not-available patient, close the day, and the
--       LAB > Phlebotomist Visit Report. Run after 2374, 2380, 2416, 2424, 2561. Re-runnable.
--   Only one visit can be open (on the way / reached / in progress) at a time. A visit opened by mistake, or a
--   patient who is not ready, can now be skipped:
--     SKIPPED      from on the way / reached / in progress, reason optional. The next visit can be started.
--     revisit      a SKIPPED or UNAVAILABLE (patient not available) visit can be started again (back to on the way).
--   Day end - Punch Out is refused until the day is closed (in the app's Close your day list):
--     NOT_VISITED  a skipped visit closed with a reason. It goes back to the office: Home Collection Dispatch shows it
--                  under Needs action to reassign or reschedule.
--     CANCELLED    a not-available visit is cancelled ("Patient not available: <reason>"). The visit only - the bill
--                  stays; the office can book it again with Reschedule on Home Collection Dispatch, or cancel the bill
--                  in Bill Cancellation.
--   Page LAB.PHLEBOVISITREPORT (LAB menu). No role is granted here: give it from Settings > Security.
--   The procedures below are their live definitions with the new statuses added.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Phlebo_Visit_Event
    @UserId        INT,
    @VisitId       INT,
    @Status        VARCHAR(15),
    @ClientEventId NVARCHAR(64),
    @DeviceTime    DATETIME = NULL,
    @Latitude      DECIMAL(10, 8) = NULL,
    @Longitude     DECIMAL(11, 8) = NULL,
    @AccuracyM     DECIMAL(8, 2) = NULL,
    @IsMock        BIT = 0,
    @Reason        NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NULLIF(LTRIM(RTRIM(@ClientEventId)), N'') IS NULL BEGIN RAISERROR('ClientEventId is required.', 16, 1); RETURN; END
    IF EXISTS (SELECT 1 FROM dbo.LabHomeVisitEvent WHERE ClientEventId = @ClientEventId)
    BEGIN
        SELECT VisitId, Status, NeedsReview FROM dbo.LabHomeVisit WHERE VisitId = @VisitId;
        RETURN;
    END

    DECLARE @Cur VARCHAR(15), @Lat DECIMAL(10, 8), @Lng DECIMAL(11, 8), @Company INT, @OtpOk DATETIME, @Consent BIT, @Slot DATETIME;
    SELECT @Cur = Status, @Lat = Latitude, @Lng = Longitude, @Company = CompanyId, @OtpOk = OtpVerifiedOn, @Consent = ConsentTaken, @Slot = SlotAt
      FROM dbo.LabHomeVisit WHERE VisitId = @VisitId AND PhlebotomistId = @UserId;
    IF @Cur IS NULL BEGIN RAISERROR('This visit is not assigned to you.', 16, 1); RETURN; END

    IF NOT EXISTS (SELECT 1 FROM dbo.PhleboAttendance WHERE UserId = @UserId AND DutyDate = CAST(GETDATE() AS DATE) AND PunchOutAt IS NULL)
    BEGIN RAISERROR('Punch in before you start a visit.', 16, 1); RETURN; END

    -- 2414: a visit is started on its booked day, never before it; a visit of an earlier day (overdue) can still be started
    IF @Status = 'ON_THE_WAY' AND CAST(@Slot AS DATE) > CAST(GETDATE() AS DATE)
    BEGIN
        DECLARE @Early NVARCHAR(200) = CONCAT(N'This visit is booked for ', FORMAT(@Slot, 'd MMM', 'en-IN'), N'. You can start it on that day.');
        RAISERROR(@Early, 16, 1); RETURN;
    END

    DECLARE @AcceptOn BIT, @ArrRadius INT, @Outside VARCHAR(5), @OtpReq BIT, @OtpPoint VARCHAR(10);
    SELECT @AcceptOn = AcceptStepEnabled, @ArrRadius = ArrivalRadiusM, @Outside = OutsideRadiusAction, @OtpReq = OtpRequired, @OtpPoint = OtpPoint
      FROM dbo.PhleboSettings WHERE CompanyId = @Company;

    DECLARE @Ok BIT = CASE
        WHEN @Status = 'ACCEPTED'    AND @Cur = 'ASSIGNED' AND @AcceptOn = 1 THEN 1
        WHEN @Status = 'REJECTED'    AND @Cur = 'ASSIGNED' AND @AcceptOn = 1 THEN 1
        WHEN @Status = 'ON_THE_WAY'  AND (@Cur = 'ACCEPTED' OR (@Cur = 'ASSIGNED' AND @AcceptOn = 0)) THEN 1
        WHEN @Status = 'ON_THE_WAY'  AND @Cur IN ('SKIPPED', 'UNAVAILABLE') THEN 1                       -- 2649: revisit
        WHEN @Status = 'SKIPPED'     AND @Cur IN ('ON_THE_WAY', 'REACHED', 'IN_PROGRESS') THEN 1          -- 2649: skip for now
        WHEN @Status = 'NOT_VISITED' AND @Cur = 'SKIPPED' THEN 1                                          -- 2649: day end, back to the office
        WHEN @Status = 'CANCELLED'   AND @Cur = 'UNAVAILABLE' THEN 1                                      -- 2649: day end, patient not available
        WHEN @Status = 'REACHED'     AND @Cur = 'ON_THE_WAY' THEN 1
        WHEN @Status = 'IN_PROGRESS' AND @Cur = 'REACHED' THEN 1
        WHEN @Status IN ('UNAVAILABLE', 'RESCHEDULED') AND @Cur IN ('ASSIGNED', 'ACCEPTED', 'ON_THE_WAY', 'REACHED', 'IN_PROGRESS') THEN 1
        ELSE 0 END;
    IF @Ok = 0
    BEGIN
        DECLARE @Bad NVARCHAR(120) = CONCAT(N'A visit in status ', @Cur, N' cannot move to ', @Status, N'.');
        RAISERROR(@Bad, 16, 1);
        RETURN;
    END

    IF @Status IN ('REJECTED', 'UNAVAILABLE', 'RESCHEDULED', 'NOT_VISITED') AND NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL
    BEGIN RAISERROR('Give a reason.', 16, 1); RETURN; END

    IF @Status = 'ON_THE_WAY'
    BEGIN
        -- name the visit that is still open, so the phlebotomist can find it in My Jobs (2424)
        DECLARE @Open NVARCHAR(400);
        SELECT TOP 1 @Open = CONCAT(N'Finish your open visit first: ', o.BillNo,
                   ISNULL(N', ' + NULLIF(LTRIM(RTRIM(CONCAT(p.FirstName, N' ', p.LastName))), N''), N''),
                   N' (', CASE ov.Status WHEN 'ON_THE_WAY' THEN N'on the way' WHEN 'REACHED' THEN N'reached' ELSE N'in progress' END,
                   N'). Open it from My Jobs and collect the samples, mark the patient not available, or skip it for now.')
          FROM dbo.LabHomeVisit ov
          JOIN dbo.LabOrder o ON o.LabOrderId = ov.LabOrderId
          LEFT JOIN dbo.PatientMaster p ON p.PatientId = o.PatientId
         WHERE ov.PhlebotomistId = @UserId AND ov.VisitId <> @VisitId AND ov.Status IN ('ON_THE_WAY', 'REACHED', 'IN_PROGRESS')
         ORDER BY ov.VisitId;
        IF @Open IS NOT NULL BEGIN RAISERROR(@Open, 16, 1); RETURN; END
    END

    IF @Status = 'IN_PROGRESS'
    BEGIN
        IF @OtpReq = 1 AND @OtpPoint = 'ARRIVAL' AND @OtpOk IS NULL BEGIN RAISERROR('Verify the patient before you begin.', 16, 1); RETURN; END
        IF @Consent = 0 BEGIN RAISERROR('Take the patient''s consent before you begin.', 16, 1); RETURN; END
    END

    DECLARE @Dist FLOAT = dbo.ufn_Phlebo_DistanceM(@Latitude, @Longitude, @Lat, @Lng), @Flag BIT = 0;
    IF @Status = 'REACHED'
    BEGIN
        IF @Dist > @ArrRadius
        BEGIN
            IF @Outside = 'BLOCK' BEGIN RAISERROR('You are too far from the patient address.', 16, 1); RETURN; END
            IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL
            BEGIN
                DECLARE @Far NVARCHAR(120) = CONCAT(N'You are ', CAST(ROUND(@Dist, 0) AS INT), N' m from the address. Give a reason.');
                RAISERROR(@Far, 16, 1);
                RETURN;
            END
            SET @Flag = 1;
        END
        IF @Lat IS NULL SET @Flag = 1;   -- no pin on the patient: the phone's position is saved on the visit for a supervisor
    END
    IF @IsMock = 1 SET @Flag = 1;

    BEGIN TRANSACTION;
        INSERT dbo.LabHomeVisitEvent (VisitId, Status, ClientEventId, DeviceTime, Latitude, Longitude, AccuracyM, IsMock, DistanceM, Reason, CreatedBy)
        VALUES (@VisitId, @Status, @ClientEventId, @DeviceTime, @Latitude, @Longitude, @AccuracyM, @IsMock, @Dist, @Reason, @UserId);

        UPDATE dbo.LabHomeVisit
           SET Status = CASE WHEN @Status = 'REJECTED' THEN 'ASSIGNED' ELSE @Status END,
               Latitude = CASE WHEN @Status = 'REACHED' AND Latitude IS NULL THEN @Latitude ELSE Latitude END,
               Longitude = CASE WHEN @Status = 'REACHED' AND Longitude IS NULL THEN @Longitude ELSE Longitude END,
               OutcomeReason = CASE WHEN @Status IN ('REJECTED', 'UNAVAILABLE', 'RESCHEDULED', 'NOT_VISITED') THEN @Reason
                                    WHEN @Status = 'SKIPPED' THEN NULLIF(LTRIM(RTRIM(@Reason)), N'')
                                    WHEN @Status = 'CANCELLED' THEN LEFT(CONCAT(N'Patient not available: ', ISNULL(NULLIF(LTRIM(RTRIM(@Reason)), N''), OutcomeReason)), 500)
                                    WHEN @Status = 'ON_THE_WAY' AND @Cur IN ('SKIPPED', 'UNAVAILABLE') THEN NULL
                                    ELSE OutcomeReason END,
               NeedsReview = CASE WHEN @Flag = 1 THEN 1 ELSE NeedsReview END,
               ModifiedDate = GETDATE()
         WHERE VisitId = @VisitId;
    COMMIT;

    SELECT VisitId, Status, NeedsReview FROM dbo.LabHomeVisit WHERE VisitId = @VisitId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Phlebo_Visit_List
    @UserId INT,
    @Date   DATE = NULL
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_Phlebo_Visit_Sync @UserId = @UserId;
    SET @Date = ISNULL(@Date, CAST(GETDATE() AS DATE));

    SELECT v.VisitId, v.LabOrderId, o.BillNo, o.TokenNo, v.Status, v.SlotAt, v.AddressSnapshot, v.Latitude, v.Longitude, o.IsUrgent, v.ParentVisitId, v.OutcomeReason,
           LTRIM(RTRIM(CONCAT(p.Salutation, N' ', p.FirstName, N' ', p.LastName))) AS PatientName, p.Gender,
           CASE WHEN LEN(p.PhoneNumber) > 4 THEN REPLICATE('x', LEN(p.PhoneNumber) - 4) + RIGHT(p.PhoneNumber, 4) ELSE p.PhoneNumber END AS MaskedPhone,
           t.Tests, t.Fasting,
           CASE WHEN ISNULL(o.IsB2B, 0) = 1 THEN 0 ELSE ISNULL(ph.BalanceDue, dbo.ufn_Phlebo_BillAmount(o.LabOrderId)) END AS BalanceDue,
           ISNULL(o.IsB2B, 0) AS IsB2B,
           CASE WHEN v.Status IN ('ASSIGNED', 'ACCEPTED') THEN 'PENDING'
                WHEN v.Status IN ('ON_THE_WAY', 'REACHED', 'IN_PROGRESS') THEN 'CHECK_IN'
                WHEN v.Status IN ('SKIPPED', 'UNAVAILABLE') THEN 'SKIPPED'
                WHEN v.Status = 'COLLECTED' THEN 'COMPLETED'
                WHEN v.Status IN ('HANDED_OVER', 'RECEIVED') THEN 'BOOKING_COMPLETE'
                ELSE 'CLOSED' END AS Tab
      FROM dbo.LabHomeVisit v
      JOIN dbo.LabOrder o ON o.LabOrderId = v.LabOrderId
      JOIN dbo.PatientMaster p ON p.PatientId = v.PatientId
      LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = o.LabOrderId AND ph.IsActive = 1
     OUTER APPLY (SELECT COUNT(*) AS Tests, CAST(ISNULL(MAX(CAST(lim.Is_Fasting_Required AS INT)), 0) AS BIT) AS Fasting
                    FROM dbo.SampleCollection sc JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
                   WHERE sc.Laborderid = o.LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0) t
     WHERE v.PhlebotomistId = @UserId
       AND (CAST(v.SlotAt AS DATE) = @Date OR CAST(v.ModifiedDate AS DATE) = @Date
            OR (@Date = CAST(GETDATE() AS DATE) AND v.Status IN ('ASSIGNED', 'ACCEPTED', 'ON_THE_WAY', 'REACHED', 'IN_PROGRESS', 'COLLECTED', 'SKIPPED', 'UNAVAILABLE')))
     ORDER BY CASE WHEN v.Status IN ('ON_THE_WAY', 'REACHED', 'IN_PROGRESS') THEN 0 ELSE 1 END, o.IsUrgent DESC, v.SlotAt;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Phlebo_Attendance_Punch
    @UserId        INT,
    @CompanyId     INT,
    @BranchId      INT,
    @PunchType     VARCHAR(3),       -- IN / OUT
    @ClientEventId NVARCHAR(64),
    @DeviceId      NVARCHAR(100),
    @DeviceTime    DATETIME = NULL,
    @Latitude      DECIMAL(10, 8) = NULL,
    @Longitude     DECIMAL(11, 8) = NULL,
    @AccuracyM     DECIMAL(8, 2) = NULL,
    @IsMock        BIT = 0,
    @Temperature   DECIMAL(5, 2) = NULL,
    @FieldStart    BIT = 0,
    @Reason        NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @PunchType NOT IN ('IN', 'OUT') BEGIN RAISERROR('Punch type must be IN or OUT.', 16, 1); RETURN; END
    IF @Latitude IS NULL OR @Longitude IS NULL BEGIN RAISERROR('Your location is needed to punch. Turn on GPS and try again.', 16, 1); RETURN; END

    DECLARE @Today DATE = CAST(GETDATE() AS DATE), @Now DATETIME = GETDATE(), @AttId INT;

    -- a repeat of the same punch answers with the saved row
    SELECT @AttId = AttendanceId FROM dbo.PhleboAttendance
     WHERE UserId = @UserId AND (PunchInEventId = @ClientEventId OR PunchOutEventId = @ClientEventId);
    IF @AttId IS NOT NULL
    BEGIN
        SELECT AttendanceId, PunchInAt, PunchOutAt, DayStatus, ReviewStatus, ReviewReason FROM dbo.PhleboAttendance WHERE AttendanceId = @AttId;
        RETURN;
    END

    DECLARE @BranchRadius INT, @LateGrace INT, @FieldOk BIT, @RSelfie BIT, @RVehicle BIT, @RBag BIT, @RGun BIT, @RTemp BIT, @Retention INT;
    SELECT @BranchRadius = BranchRadiusM, @LateGrace = LateGraceMinutes, @FieldOk = FieldStartAllowed, @RSelfie = RequireSelfie,
           @RVehicle = RequireVehiclePhoto, @RBag = RequireBagPhoto, @RGun = RequireTempGunPhoto, @RTemp = RequireTemperature,
           @Retention = LocationRetentionDays
      FROM dbo.PhleboSettings WHERE CompanyId = @CompanyId;

    IF @PunchType = 'IN'
    BEGIN
        IF EXISTS (SELECT 1 FROM dbo.PhleboAttendance WHERE UserId = @UserId AND DutyDate = @Today)
        BEGIN RAISERROR('You have already punched in today.', 16, 1); RETURN; END
        IF @FieldStart = 1 AND @FieldOk = 0 BEGIN RAISERROR('Starting from the field is not allowed. Punch in at your branch.', 16, 1); RETURN; END
        IF @FieldStart = 1 AND NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL BEGIN RAISERROR('Give a reason for starting from the field.', 16, 1); RETURN; END
        IF @RTemp = 1 AND @Temperature IS NULL BEGIN RAISERROR('Enter the temperature reading.', 16, 1); RETURN; END

        DECLARE @Missing NVARCHAR(100) =
            STUFF(CONCAT(
                CASE WHEN @RSelfie = 1  AND NOT EXISTS (SELECT 1 FROM dbo.PhleboDocument WHERE UserId = @UserId AND DutyDate = @Today AND DocType = 'SELFIE')   THEN N', selfie' END,
                CASE WHEN @RVehicle = 1 AND NOT EXISTS (SELECT 1 FROM dbo.PhleboDocument WHERE UserId = @UserId AND DutyDate = @Today AND DocType = 'VEHICLE')  THEN N', vehicle' END,
                CASE WHEN @RBag = 1     AND NOT EXISTS (SELECT 1 FROM dbo.PhleboDocument WHERE UserId = @UserId AND DutyDate = @Today AND DocType = 'BAG')      THEN N', medical bag' END,
                CASE WHEN @RGun = 1     AND NOT EXISTS (SELECT 1 FROM dbo.PhleboDocument WHERE UserId = @UserId AND DutyDate = @Today AND DocType = 'TEMP_GUN') THEN N', temperature gun' END
            ), 1, 2, N'');
        IF @Missing IS NOT NULL
        BEGIN
            DECLARE @MissingMsg NVARCHAR(200) = N'Take these photos first: ' + @Missing + N'.';
            RAISERROR(@MissingMsg, 16, 1);
            RETURN;
        END

        -- nearest allowed start: the branch or a start point
        DECLARE @Dist FLOAT, @Radius INT;
        SELECT TOP 1 @Dist = d.M, @Radius = d.R FROM (
            SELECT dbo.ufn_Phlebo_DistanceM(@Latitude, @Longitude, b.Latitude, b.Longitude) AS M, ISNULL(b.GeofenceRadiusM, @BranchRadius) AS R
              FROM dbo.Branchmaster b WHERE b.BranchID = @BranchId AND b.Latitude IS NOT NULL
            UNION ALL
            SELECT dbo.ufn_Phlebo_DistanceM(@Latitude, @Longitude, p.Latitude, p.Longitude), p.RadiusM
              FROM dbo.PhleboStartPoint p WHERE p.CompanyId = @CompanyId AND p.IsActive = 1
        ) d ORDER BY d.M;

        DECLARE @ShiftId INT, @Start TIME(0);
        SELECT @ShiftId = u.ShiftSlotId, @Start = sm.StartTime
          FROM dbo.Users u LEFT JOIN dbo.ShiftMaster sm ON sm.ShiftMaster_ID = u.ShiftSlotId WHERE u.Id = @UserId;

        DECLARE @Day VARCHAR(15) =
            CASE WHEN @Start IS NOT NULL AND @Now > DATEADD(MINUTE, @LateGrace, CAST(@Today AS DATETIME) + CAST(@Start AS DATETIME)) THEN 'LATE' ELSE 'PRESENT' END;
        DECLARE @Review NVARCHAR(300) =
            CASE WHEN @IsMock = 1 THEN N'Mock location reported by the phone.'
                 WHEN @FieldStart = 1 THEN N'Field start.'
                 WHEN @Dist IS NULL THEN N'No branch or start point coordinates to check against.'
                 WHEN @Dist > @Radius THEN CONCAT(N'Punched in ', CAST(ROUND(@Dist, 0) AS INT), N' m from the start point.') END;

        INSERT dbo.PhleboAttendance (CompanyId, BranchId, UserId, DutyDate, ShiftId, PunchInAt, PunchInLat, PunchInLng, PunchInAccuracyM, PunchInDistanceM,
               PunchInIsMock, DeviceId, IsFieldStart, FieldStartReason, TemperatureReading, PunchInEventId, DayStatus, ReviewStatus, ReviewReason)
        VALUES (@CompanyId, @BranchId, @UserId, @Today, @ShiftId, @Now, @Latitude, @Longitude, @AccuracyM, @Dist,
               @IsMock, @DeviceId, @FieldStart, CASE WHEN @FieldStart = 1 THEN @Reason END, @Temperature, @ClientEventId, @Day,
               CASE WHEN @Review IS NULL THEN 'OK' ELSE 'NEEDS_REVIEW' END, @Review);
        SET @AttId = SCOPE_IDENTITY();

        UPDATE dbo.PhleboDocument SET AttendanceId = @AttId WHERE UserId = @UserId AND DutyDate = @Today AND AttendanceId IS NULL;
    END
    ELSE
    BEGIN
        SELECT @AttId = AttendanceId FROM dbo.PhleboAttendance WHERE UserId = @UserId AND DutyDate = @Today AND PunchOutAt IS NULL;
        IF @AttId IS NULL BEGIN RAISERROR('You are not punched in.', 16, 1); RETURN; END
        IF EXISTS (SELECT 1 FROM dbo.LabHomeVisit WHERE PhlebotomistId = @UserId AND Status IN ('ON_THE_WAY', 'REACHED', 'IN_PROGRESS'))
        BEGIN RAISERROR('Finish your open visit before you punch out.', 16, 1); RETURN; END
        IF EXISTS (SELECT 1 FROM dbo.LabHomeVisit WHERE PhlebotomistId = @UserId AND Status = 'COLLECTED')
        BEGIN RAISERROR('Hand over your collected samples before you punch out.', 16, 1); RETURN; END
        -- 2649: skipped visits get a reason (they go back to the office) and not-available visits are cancelled first
        DECLARE @Skipped INT, @NotHome INT;
        SELECT @Skipped = SUM(CASE WHEN Status = 'SKIPPED' THEN 1 ELSE 0 END), @NotHome = SUM(CASE WHEN Status = 'UNAVAILABLE' THEN 1 ELSE 0 END)
          FROM dbo.LabHomeVisit WHERE PhlebotomistId = @UserId AND Status IN ('SKIPPED', 'UNAVAILABLE');
        IF ISNULL(@Skipped, 0) + ISNULL(@NotHome, 0) > 0
        BEGIN
            DECLARE @CloseMsg NVARCHAR(300) = CONCAT(N'Close your day first: ',
                CASE WHEN @Skipped > 0 THEN CONCAT(@Skipped, N' skipped visit(s) need a reason') END,
                CASE WHEN @Skipped > 0 AND @NotHome > 0 THEN N' and ' END,
                CASE WHEN @NotHome > 0 THEN CONCAT(@NotHome, N' not-available visit(s) need to be cancelled') END, N'.');
            RAISERROR(@CloseMsg, 16, 1); RETURN;
        END

        UPDATE dbo.PhleboAttendance
           SET PunchOutAt = @Now, PunchOutLat = @Latitude, PunchOutLng = @Longitude, PunchOutIsMock = @IsMock, PunchOutEventId = @ClientEventId,
               ReviewStatus = CASE WHEN @IsMock = 1 THEN 'NEEDS_REVIEW' ELSE ReviewStatus END,
               ReviewReason = CASE WHEN @IsMock = 1 THEN N'Mock location reported by the phone.' ELSE ReviewReason END
         WHERE AttendanceId = @AttId;

        EXEC dbo.usp_Phlebo_Legs_Build @AttendanceId = @AttId;
        DELETE TOP (5000) FROM dbo.PhleboLocationPoint WHERE UserId = @UserId AND PointTime < DATEADD(DAY, -@Retention, @Now);
    END

    SELECT AttendanceId, PunchInAt, PunchOutAt, DayStatus, ReviewStatus, ReviewReason FROM dbo.PhleboAttendance WHERE AttendanceId = @AttId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Lab_HomeDispatch_Sync
    @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;

    UPDATE v SET Status = 'CANCELLED', OutcomeReason = N'Booking cancelled', ModifiedDate = GETDATE()
      FROM dbo.LabHomeVisit v JOIN dbo.LabOrder o ON o.LabOrderId = v.LabOrderId
     WHERE v.BranchId = @BranchId AND o.IsActive = 0
       AND v.Status IN ('ASSIGNED', 'ACCEPTED', 'ON_THE_WAY', 'REACHED', 'IN_PROGRESS', 'UNAVAILABLE', 'RESCHEDULED', 'SKIPPED', 'NOT_VISITED');

    -- the booking was given to someone else from the booking screen
    UPDATE v SET PhlebotomistId = o.PhlebotomistId, Status = 'ASSIGNED', ModifiedDate = GETDATE()
      FROM dbo.LabHomeVisit v JOIN dbo.LabOrder o ON o.LabOrderId = v.LabOrderId
     WHERE v.BranchId = @BranchId AND v.ParentVisitId IS NULL AND o.PhlebotomistId IS NOT NULL
       AND v.PhlebotomistId <> o.PhlebotomistId AND v.Status IN ('ASSIGNED', 'ACCEPTED');

    INSERT dbo.LabHomeVisit (CompanyId, BranchId, LabOrderId, PatientId, PhlebotomistId, SlotAt, AddressSnapshot, Latitude, Longitude)
    SELECT b.CompanyId, o.BranchId, o.LabOrderId, o.PatientId, o.PhlebotomistId, o.BookingDate,
           LEFT(COALESCE(NULLIF(p.HomeCollectionAddress, N''), p.Address), 500), p.Latitude, p.Longitude
      FROM dbo.LabOrder o
      JOIN dbo.PatientMaster p ON p.PatientId = o.PatientId
      JOIN dbo.Branchmaster b ON b.BranchID = o.BranchId
     WHERE o.BranchId = @BranchId AND o.CollectionType = 'Home Collection' AND o.IsActive = 1 AND o.PhlebotomistId IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM dbo.LabHomeVisit v WHERE v.LabOrderId = o.LabOrderId AND v.ParentVisitId IS NULL)
       AND EXISTS (SELECT 1 FROM dbo.SampleCollection sc
                    WHERE sc.Laborderid = o.LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0
                      AND ISNULL(sc.CollectionstatusID, 1) IN (1, 3));
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Lab_HomeDispatch_List
    @BranchId INT,
    @Date     DATE = NULL,
    @Search   NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_Lab_HomeDispatch_Sync @BranchId = @BranchId;

    SET @Date = ISNULL(@Date, CAST(GETDATE() AS DATE));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');

    SELECT v.VisitId, v.LabOrderId, o.BillNo, v.Status, v.SlotAt, v.AddressSnapshot, v.PhlebotomistId, v.ParentVisitId, v.NeedsReview, v.OutcomeReason,
           ISNULL(u.FullName, u.Username) AS PhlebotomistName, o.IsUrgent,
           LTRIM(RTRIM(CONCAT(p.Salutation, N' ', p.FirstName, N' ', p.LastName))) AS PatientName, p.PhoneNumber,
           (SELECT COUNT(*) FROM dbo.SampleCollection sc WHERE sc.Laborderid = o.LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0) AS Tests,
           CASE WHEN ISNULL(o.IsB2B, 0) = 1 THEN 0 ELSE ISNULL(ph.BalanceDue, dbo.ufn_Phlebo_BillAmount(o.LabOrderId)) END AS BalanceDue,
           CASE WHEN v.Status IN ('UNAVAILABLE', 'RESCHEDULED', 'NOT_VISITED') THEN 'ACTION'
                WHEN v.Status IN ('ASSIGNED', 'ACCEPTED') THEN 'WAITING'
                WHEN v.Status IN ('ON_THE_WAY', 'REACHED', 'IN_PROGRESS', 'SKIPPED') THEN 'FIELD'
                WHEN v.Status IN ('COLLECTED', 'HANDED_OVER') THEN 'COLLECTED'
                ELSE 'DONE' END AS Grp,
           CAST(CASE WHEN v.Status IN ('ASSIGNED', 'ACCEPTED') AND v.SlotAt < GETDATE() THEN 1 ELSE 0 END AS BIT) AS IsLate,
           CAST(CASE WHEN v.Status IN ('ASSIGNED', 'ACCEPTED', 'ON_THE_WAY', 'UNAVAILABLE', 'RESCHEDULED', 'SKIPPED', 'NOT_VISITED') THEN 1 ELSE 0 END AS BIT) AS CanChange,
           CAST(CASE WHEN v.Status IN ('ASSIGNED', 'ACCEPTED', 'ON_THE_WAY', 'UNAVAILABLE', 'RESCHEDULED', 'CLOSED', 'SKIPPED', 'NOT_VISITED')
                       OR (v.Status = 'CANCELLED' AND o.IsActive = 1) THEN 1 ELSE 0 END AS BIT) AS CanReschedule,
           CASE WHEN v.Status IN ('UNAVAILABLE', 'RESCHEDULED', 'NOT_VISITED') THEN 0 ELSE 1 END AS SortKey
      FROM dbo.LabHomeVisit v
      JOIN dbo.LabOrder o ON o.LabOrderId = v.LabOrderId
      JOIN dbo.PatientMaster p ON p.PatientId = v.PatientId
      LEFT JOIN dbo.Users u ON u.Id = v.PhlebotomistId
      LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = o.LabOrderId AND ph.IsActive = 1
     WHERE v.BranchId = @BranchId
       AND (CAST(v.SlotAt AS DATE) = @Date OR CAST(v.ModifiedDate AS DATE) = @Date
            OR v.Status IN ('ASSIGNED', 'ACCEPTED', 'ON_THE_WAY', 'REACHED', 'IN_PROGRESS', 'UNAVAILABLE', 'RESCHEDULED', 'COLLECTED', 'SKIPPED', 'NOT_VISITED'))
       AND (@Search IS NULL OR o.BillNo LIKE N'%' + @Search + N'%' OR p.FirstName LIKE N'%' + @Search + N'%' OR p.LastName LIKE N'%' + @Search + N'%' OR p.PhoneNumber LIKE N'%' + @Search + N'%')
    -- 2416: a home collection booked without a phlebotomist has no visit yet; it is listed as Not assigned (VisitId =
    -- minus the LabOrderId) so the office can assign it here; Assign then makes the visit
    UNION ALL
    SELECT -o.LabOrderId, o.LabOrderId, o.BillNo, 'UNASSIGNED', o.BookingDate, LEFT(COALESCE(NULLIF(p.HomeCollectionAddress, N''), p.Address), 500),
           NULL, NULL, CAST(0 AS BIT), NULL, N'Not assigned', o.IsUrgent,
           LTRIM(RTRIM(CONCAT(p.Salutation, N' ', p.FirstName, N' ', p.LastName))), p.PhoneNumber,
           (SELECT COUNT(*) FROM dbo.SampleCollection sc WHERE sc.Laborderid = o.LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0),
           CASE WHEN ISNULL(o.IsB2B, 0) = 1 THEN 0 ELSE ISNULL(ph.BalanceDue, dbo.ufn_Phlebo_BillAmount(o.LabOrderId)) END,
           'ACTION', CAST(CASE WHEN o.BookingDate < GETDATE() THEN 1 ELSE 0 END AS BIT), CAST(1 AS BIT), CAST(0 AS BIT), 0
      FROM dbo.LabOrder o
      JOIN dbo.PatientMaster p ON p.PatientId = o.PatientId
      LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = o.LabOrderId AND ph.IsActive = 1
     WHERE o.BranchId = @BranchId AND o.CollectionType = 'Home Collection' AND o.IsActive = 1 AND o.PhlebotomistId IS NULL
       AND NOT EXISTS (SELECT 1 FROM dbo.LabHomeVisit v WHERE v.LabOrderId = o.LabOrderId)
       AND EXISTS (SELECT 1 FROM dbo.SampleCollection sc WHERE sc.Laborderid = o.LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0
                      AND ISNULL(sc.CollectionstatusID, 1) IN (1, 3))
       AND (@Search IS NULL OR o.BillNo LIKE N'%' + @Search + N'%' OR p.FirstName LIKE N'%' + @Search + N'%' OR p.LastName LIKE N'%' + @Search + N'%' OR p.PhoneNumber LIKE N'%' + @Search + N'%')
     ORDER BY SortKey, IsUrgent DESC, SlotAt;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Lab_HomeDispatch_Assign
    @VisitId        INT,
    @BranchId       INT,
    @PhlebotomistId INT,
    @Reason         NVARCHAR(300) = NULL,
    @UserId         INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- 2416: a booking without a phlebotomist (listed with VisitId = minus its LabOrderId) gets one, and its visit is made
    IF @VisitId < 0
    BEGIN
        DECLARE @NewOrder INT = -@VisitId;
        IF NOT EXISTS (SELECT 1 FROM dbo.LabOrder WHERE LabOrderId = @NewOrder AND BranchId = @BranchId AND CollectionType = 'Home Collection' AND IsActive = 1)
        BEGIN RAISERROR('This booking is not an open home collection of your branch.', 16, 1); RETURN; END
        IF EXISTS (SELECT 1 FROM dbo.LabHomeVisit WHERE LabOrderId = @NewOrder) BEGIN RAISERROR('This booking already has a visit. Refresh the list.', 16, 1); RETURN; END
        IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL BEGIN RAISERROR('Give a reason.', 16, 1); RETURN; END
        IF NOT EXISTS (SELECT 1 FROM dbo.Users u JOIN dbo.UserBranches ub ON ub.UserId = u.Id AND ub.BranchID = @BranchId AND ub.IsActive = 1
                        WHERE u.Id = @PhlebotomistId AND u.IsPhlebotomist = 1 AND u.IsActive = 1)
        BEGIN RAISERROR('Choose an active phlebotomist of this branch.', 16, 1); RETURN; END

        BEGIN TRANSACTION;
            UPDATE dbo.LabOrder SET PhlebotomistId = @PhlebotomistId, ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE LabOrderId = @NewOrder;
            EXEC dbo.usp_Lab_HomeDispatch_Sync @BranchId = @BranchId;
            INSERT dbo.LabHomeVisitEvent (VisitId, Status, ClientEventId, Reason, CreatedBy)
            SELECT VisitId, 'REASSIGNED', CONCAT('WEB-', NEWID()), @Reason, @UserId FROM dbo.LabHomeVisit WHERE LabOrderId = @NewOrder AND ParentVisitId IS NULL;
        COMMIT;
        RETURN;
    END

    DECLARE @Cur VARCHAR(15), @Old INT, @Order INT, @Parent INT;
    SELECT @Cur = Status, @Old = PhlebotomistId, @Order = LabOrderId, @Parent = ParentVisitId
      FROM dbo.LabHomeVisit WITH (UPDLOCK) WHERE VisitId = @VisitId AND BranchId = @BranchId;

    IF @Cur IS NULL BEGIN RAISERROR('This visit is not of your branch.', 16, 1); RETURN; END
    IF @Cur NOT IN ('ASSIGNED', 'ACCEPTED', 'ON_THE_WAY', 'UNAVAILABLE', 'RESCHEDULED', 'SKIPPED', 'NOT_VISITED')
    BEGIN RAISERROR('This visit can no longer be reassigned.', 16, 1); RETURN; END
    IF @Old = @PhlebotomistId AND @Cur IN ('ASSIGNED', 'ACCEPTED') BEGIN RAISERROR('This phlebotomist already has the visit.', 16, 1); RETURN; END
    IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL BEGIN RAISERROR('Give a reason.', 16, 1); RETURN; END
    IF NOT EXISTS (SELECT 1 FROM dbo.Users u JOIN dbo.UserBranches ub ON ub.UserId = u.Id AND ub.BranchID = @BranchId AND ub.IsActive = 1
                    WHERE u.Id = @PhlebotomistId AND u.IsPhlebotomist = 1 AND u.IsActive = 1)
    BEGIN RAISERROR('Choose an active phlebotomist of this branch.', 16, 1); RETURN; END

    BEGIN TRANSACTION;
        UPDATE dbo.LabHomeVisit
           SET PhlebotomistId = @PhlebotomistId, Status = 'ASSIGNED', OutcomeReason = NULL, OtpHash = NULL, OtpExpiresOn = NULL, OtpVerifiedOn = NULL,
               VerifyMethod = NULL, ConsentTaken = 0, ModifiedDate = GETDATE()
         WHERE VisitId = @VisitId;
        IF @Parent IS NULL
            UPDATE dbo.LabOrder SET PhlebotomistId = @PhlebotomistId, ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE LabOrderId = @Order;
        INSERT dbo.LabHomeVisitEvent (VisitId, Status, ClientEventId, Reason, CreatedBy)
        VALUES (@VisitId, 'REASSIGNED', CONCAT('WEB-', NEWID()), @Reason, @UserId);
    COMMIT;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Lab_HomeDispatch_Reschedule
    @VisitId        INT,
    @BranchId       INT,
    @SlotAt         DATETIME,
    @PhlebotomistId INT = NULL,
    @Reason         NVARCHAR(300) = NULL,
    @UserId         INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Cur VARCHAR(15), @Order INT, @Parent INT;
    SELECT @Cur = Status, @Order = LabOrderId, @Parent = ParentVisitId
      FROM dbo.LabHomeVisit WITH (UPDLOCK) WHERE VisitId = @VisitId AND BranchId = @BranchId;

    IF @Cur IS NULL BEGIN RAISERROR('This visit is not of your branch.', 16, 1); RETURN; END
    -- 2649: a visit cancelled at day end (patient not available) can be booked again while the bill is active
    IF @Cur NOT IN ('ASSIGNED', 'ACCEPTED', 'ON_THE_WAY', 'UNAVAILABLE', 'RESCHEDULED', 'CLOSED', 'SKIPPED', 'NOT_VISITED')
       AND NOT (@Cur = 'CANCELLED' AND EXISTS (SELECT 1 FROM dbo.LabOrder WHERE LabOrderId = @Order AND IsActive = 1))
    BEGIN RAISERROR('This visit can no longer be rescheduled.', 16, 1); RETURN; END
    IF @SlotAt IS NULL OR @SlotAt < DATEADD(MINUTE, -5, GETDATE()) BEGIN RAISERROR('Choose a slot in the future.', 16, 1); RETURN; END
    IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL BEGIN RAISERROR('Give a reason.', 16, 1); RETURN; END
    IF @PhlebotomistId IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM dbo.Users u JOIN dbo.UserBranches ub ON ub.UserId = u.Id AND ub.BranchID = @BranchId AND ub.IsActive = 1
         WHERE u.Id = @PhlebotomistId AND u.IsPhlebotomist = 1 AND u.IsActive = 1)
    BEGIN RAISERROR('Choose an active phlebotomist of this branch.', 16, 1); RETURN; END

    BEGIN TRANSACTION;
        UPDATE dbo.LabHomeVisit
           SET SlotAt = @SlotAt, PhlebotomistId = ISNULL(@PhlebotomistId, PhlebotomistId), Status = 'ASSIGNED', OutcomeReason = NULL,
               OtpHash = NULL, OtpExpiresOn = NULL, OtpVerifiedOn = NULL, VerifyMethod = NULL, ConsentTaken = 0, ModifiedDate = GETDATE()
         WHERE VisitId = @VisitId;
        IF @PhlebotomistId IS NOT NULL AND @Parent IS NULL
            UPDATE dbo.LabOrder SET PhlebotomistId = @PhlebotomistId, ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE LabOrderId = @Order;
        INSERT dbo.LabHomeVisitEvent (VisitId, Status, ClientEventId, Reason, CreatedBy)
        VALUES (@VisitId, 'RESCHEDULED', CONCAT('WEB-', NEWID()), @Reason, @UserId);
    COMMIT;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Lab_HomeDispatch_Close
    @VisitId  INT,
    @BranchId INT,
    @Reason   NVARCHAR(300) = NULL,
    @UserId   INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Cur VARCHAR(15);
    SELECT @Cur = Status FROM dbo.LabHomeVisit WITH (UPDLOCK) WHERE VisitId = @VisitId AND BranchId = @BranchId;

    IF @Cur IS NULL BEGIN RAISERROR('This visit is not of your branch.', 16, 1); RETURN; END
    IF @Cur NOT IN ('ASSIGNED', 'ACCEPTED', 'ON_THE_WAY', 'UNAVAILABLE', 'RESCHEDULED', 'SKIPPED', 'NOT_VISITED')
    BEGIN RAISERROR('This visit can no longer be closed.', 16, 1); RETURN; END
    IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL BEGIN RAISERROR('Give a reason.', 16, 1); RETURN; END

    BEGIN TRANSACTION;
        UPDATE dbo.LabHomeVisit SET Status = 'CLOSED', OutcomeReason = @Reason, ModifiedDate = GETDATE() WHERE VisitId = @VisitId;
        INSERT dbo.LabHomeVisitEvent (VisitId, Status, ClientEventId, Reason, CreatedBy)
        VALUES (@VisitId, 'CLOSED', CONCAT('WEB-', NEWID()), @Reason, @UserId);
    COMMIT;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabOrder_Reschedule
    @LabOrderId         INT,
    @BranchId           INT,
    @UserId             INT,
    @NewBookingDate     DATETIME,
    @Reason             NVARCHAR(300),
    @ExpectedBookingDate DATETIME = NULL   -- the booking time the user saw: someone else's change in between is refused
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @now DATETIME = GETDATE(), @today DATE = CAST(GETDATE() AS DATE);
    SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
    SET @NewBookingDate = DATEADD(SECOND, -DATEPART(SECOND, @NewBookingDate), DATEADD(MILLISECOND, -DATEPART(MILLISECOND, @NewBookingDate), @NewBookingDate));

    IF @NewBookingDate IS NULL                         THROW 56605, 'Choose the new booking date and time.', 1;
    IF @NewBookingDate <= @now                         THROW 56605, 'The new booking date and time must be in the future.', 1;
    IF @NewBookingDate > DATEADD(DAY, 90, @now)        THROW 56607, 'A booking can be moved at most 90 days ahead.', 1;
    IF @Reason IS NULL                                 THROW 56608, 'Enter the reason for rescheduling.', 1;

    BEGIN TRANSACTION;

    DECLARE @old DATETIME, @isB2B BIT, @active BIT, @isBooking BIT, @token NVARCHAR(50), @collType NVARCHAR(50);
    SELECT @old = o.BookingDate, @isB2B = ISNULL(o.IsB2B, 0), @active = ISNULL(o.IsActive, 1), @isBooking = ISNULL(o.IsBookingRequired, 0),
           @token = o.TokenNo, @collType = o.CollectionType
      FROM dbo.LabOrder o WITH (UPDLOCK, HOLDLOCK)
     WHERE o.LabOrderId = @LabOrderId AND o.BranchId = @BranchId;

    IF @@ROWCOUNT = 0                                  THROW 56600, 'The bill was not found in this branch.', 1;
    IF @isB2B = 1                                      THROW 56601, 'Only a B2C booking can be rescheduled here.', 1;
    IF @active = 0                                     THROW 56602, 'The bill is cancelled: it cannot be rescheduled.', 1;
    IF @isBooking = 0 OR @old IS NULL                  THROW 56603, 'The bill is not a booking (Is Booking Req = No): it cannot be rescheduled.', 1;
    IF @ExpectedBookingDate IS NOT NULL AND ABS(DATEDIFF(SECOND, @ExpectedBookingDate, @old)) > 59
                                                       THROW 56611, 'The booking was changed by someone else just now. Reload the list and try again.', 1;
    IF CAST(@old AS DATE) < @today                     THROW 56604, 'The booking date has passed: a booking can be rescheduled only up to its booking date.', 1;
    IF DATEDIFF(MINUTE, @old, @NewBookingDate) = 0     THROW 56606, 'Choose a date or time different from the current booking.', 1;

    DECLARE @total INT, @entered INT, @collected INT;
    SELECT @total = COUNT(1),
           @entered = SUM(e.Entered),
           @collected = SUM(CASE WHEN sc.CollectionstatusID = 2 THEN 1 ELSE 0 END)
      FROM dbo.SampleCollection sc
     CROSS APPLY (SELECT CASE WHEN EXISTS (SELECT 1 FROM dbo.labentrydetails led
                                            WHERE led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1 AND led.ReportStatusId >= 1)
                              THEN 1 ELSE 0 END AS Entered) e
     WHERE sc.Laborderid = @LabOrderId AND ISNULL(sc.Is_Active, 1) = 1 AND ISNULL(sc.Iscancelled, 0) = 0;
    IF @total > 0 AND @entered >= @total               THROW 56609, 'The results of every test are entered: the booking cannot be rescheduled.', 1;

    -- home collection: the phlebotomist's open visit moves with the booking
    DECLARE @visit INT, @visitStatus VARCHAR(15);
    SELECT TOP 1 @visit = hv.VisitId, @visitStatus = hv.Status
      FROM dbo.LabHomeVisit hv WITH (UPDLOCK)
     WHERE hv.LabOrderId = @LabOrderId AND hv.ParentVisitId IS NULL
     ORDER BY hv.VisitId DESC;
    IF @visitStatus IN ('REACHED', 'IN_PROGRESS')      THROW 56610, 'The phlebotomist is at the patient now: the booking cannot be rescheduled.', 1;

    -- another day: a new token of that day (tokens are per booking day), unless a sample is already collected
    DECLARE @newToken NVARCHAR(50) = @token;
    IF @token IS NOT NULL AND CAST(@NewBookingDate AS DATE) <> CAST(@old AS DATE) AND ISNULL(@collected, 0) = 0
    BEGIN
        DECLARE @tokenDate DATE = CAST(@NewBookingDate AS DATE);
        EXEC dbo.usp_LAB_GetNextTokenNo @BranchId, @tokenDate, @newToken OUTPUT;
        IF @newToken IS NULL SET @newToken = @token;
    END

    UPDATE dbo.LabOrder
       SET BookingDate = @NewBookingDate, TokenNo = @newToken, ModifiedBy = @UserId, ModifiedDate = @now
     WHERE LabOrderId = @LabOrderId;

    UPDATE dbo.SampleCollection
       SET Bookingdatetime = @NewBookingDate,
           TokenNo = CASE WHEN @newToken IS NOT NULL THEN @newToken ELSE TokenNo END,
           ModifiedBy = @UserId, ModifiedDate = @now
     WHERE Laborderid = @LabOrderId;

    DECLARE @movedVisit INT = NULL;
    IF @visit IS NOT NULL AND @visitStatus IN ('ASSIGNED', 'ACCEPTED', 'ON_THE_WAY', 'UNAVAILABLE', 'RESCHEDULED', 'SKIPPED', 'NOT_VISITED')
    BEGIN
        UPDATE dbo.LabHomeVisit
           SET SlotAt = @NewBookingDate, Status = 'ASSIGNED', OutcomeReason = NULL,
               OtpHash = NULL, OtpExpiresOn = NULL, OtpVerifiedOn = NULL, VerifyMethod = NULL, ConsentTaken = 0, ModifiedDate = @now
         WHERE VisitId = @visit;
        INSERT dbo.LabHomeVisitEvent (VisitId, Status, ClientEventId, Reason, CreatedBy)
        VALUES (@visit, 'RESCHEDULED', CONCAT('WEB-', NEWID()), LEFT(N'Booking rescheduled: ' + @Reason, 300), @UserId);
        SET @movedVisit = @visit;
    END

    DECLARE @rid INT;
    INSERT dbo.LabOrderReschedule (LabOrderId, BranchId, OldBookingDate, NewBookingDate, OldTokenNo, NewTokenNo, HomeVisitId, Reason, CreatedBy)
    VALUES (@LabOrderId, @BranchId, @old, @NewBookingDate, @token, @newToken, @movedVisit, @Reason, @UserId);
    SET @rid = SCOPE_IDENTITY();

    COMMIT;

    -- what the screen and the patient message need
    SELECT @rid AS RescheduleId, o.LabOrderId, o.BillNo, o.BookingNo, o.TokenNo, @token AS OldTokenNo,
           @old AS OldBookingDate, o.BookingDate AS NewBookingDate, o.CollectionType, @movedVisit AS HomeVisitId,
           p.PatientId,
           LTRIM(RTRIM(REPLACE(CONCAT(ISNULL(p.Salutation, N''), N' ', ISNULL(p.FirstName, N''), N' ', ISNULL(p.MiddleName, N''), N' ', ISNULL(p.LastName, N'')), N'  ', N' '))) AS PatientName,
           p.PhoneNumber, p.EmailId,
           b.BranchName
      FROM dbo.LabOrder o
      JOIN dbo.PatientMaster p ON p.PatientId = o.PatientId
      LEFT JOIN dbo.BranchMaster b ON b.BranchID = o.BranchId
     WHERE o.LabOrderId = @LabOrderId;
END
GO

-- ── LAB > Phlebotomist Visit Report ─────────────────────────────────────────────────────────────────────────
-- Visits of the branches asked for (@BranchIds, comma separated; the page sends only branches the user may see)
-- booked in the period or worked on in it (any event), one row each, with what happened
-- (skips, not available, revisits, reasons), and a summary per phlebotomist (visits, collected, skipped, not visited,
-- not available, cancelled, days on duty, payable km).
CREATE OR ALTER PROCEDURE dbo.usp_Lab_PhleboVisitReport
    @BranchIds      NVARCHAR(MAX),
    @FromDate       DATE,
    @ToDate         DATE,
    @PhlebotomistId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @ToDate < @FromDate BEGIN DECLARE @t DATE = @FromDate; SET @FromDate = @ToDate; SET @ToDate = @t; END
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));

    SELECT v.VisitId INTO #v
      FROM dbo.LabHomeVisit v
     WHERE v.BranchId IN (SELECT TRY_CAST(value AS INT) FROM STRING_SPLIT(@BranchIds, ','))
       AND (@PhlebotomistId IS NULL OR v.PhlebotomistId = @PhlebotomistId)
       AND ((v.SlotAt >= @From AND v.SlotAt < @To)
            OR EXISTS (SELECT 1 FROM dbo.LabHomeVisitEvent e WHERE e.VisitId = v.VisitId AND e.ServerTime >= @From AND e.ServerTime < @To));

    SELECT v.VisitId, v.BranchId, b.BranchName, v.PhlebotomistId, ISNULL(u.FullName, u.Username) AS PhlebotomistName, v.SlotAt, o.BillNo,
           LTRIM(RTRIM(CONCAT(p.Salutation, N' ', p.FirstName, N' ', p.LastName))) AS PatientName,
           v.Status, v.OutcomeReason, v.NeedsReview, v.ParentVisitId,
           ev.StartedAt, ev.ReachedAt, ev.CollectedAt, ev.Skips, ev.NotAvailable, ev.Revisits,
           ev.Reasons
      INTO #d
      FROM #v x
      JOIN dbo.LabHomeVisit v ON v.VisitId = x.VisitId
      JOIN dbo.LabOrder o ON o.LabOrderId = v.LabOrderId
      JOIN dbo.PatientMaster p ON p.PatientId = v.PatientId
      LEFT JOIN dbo.Users u ON u.Id = v.PhlebotomistId
      LEFT JOIN dbo.Branchmaster b ON b.BranchID = v.BranchId
     OUTER APPLY (
        SELECT MIN(CASE WHEN e.Status = 'ON_THE_WAY' THEN e.ServerTime END) AS StartedAt,
               MAX(CASE WHEN e.Status = 'REACHED' THEN e.ServerTime END) AS ReachedAt,
               MAX(CASE WHEN e.Status = 'COLLECTED' THEN e.ServerTime END) AS CollectedAt,
               SUM(CASE WHEN e.Status = 'SKIPPED' THEN 1 ELSE 0 END) AS Skips,
               SUM(CASE WHEN e.Status = 'UNAVAILABLE' THEN 1 ELSE 0 END) AS NotAvailable,
               (SELECT CASE WHEN COUNT(*) > 1 THEN COUNT(*) - 1 ELSE 0 END FROM dbo.LabHomeVisitEvent e2 WHERE e2.VisitId = v.VisitId AND e2.Status = 'ON_THE_WAY') AS Revisits,
               (SELECT STRING_AGG(CONCAT(FORMAT(e3.ServerTime, 'dd-MMM HH:mm'), N' ',
                        CASE e3.Status WHEN 'SKIPPED' THEN N'Skipped' WHEN 'UNAVAILABLE' THEN N'Not available' WHEN 'NOT_VISITED' THEN N'Not visited'
                                       WHEN 'CANCELLED' THEN N'Cancelled' WHEN 'RESCHEDULED' THEN N'Reschedule asked' WHEN 'REJECTED' THEN N'Rejected'
                                       ELSE e3.Status END,
                        CASE WHEN NULLIF(LTRIM(RTRIM(e3.Reason)), N'') IS NOT NULL THEN N': ' + e3.Reason END), N' | ')
                         WITHIN GROUP (ORDER BY e3.ServerTime)
                  FROM dbo.LabHomeVisitEvent e3
                 WHERE e3.VisitId = v.VisitId AND e3.Status IN ('SKIPPED', 'UNAVAILABLE', 'NOT_VISITED', 'CANCELLED', 'RESCHEDULED', 'REJECTED')) AS Reasons
          FROM dbo.LabHomeVisitEvent e WHERE e.VisitId = v.VisitId) ev;

    -- summary per phlebotomist
    SELECT d.PhlebotomistId, MAX(d.PhlebotomistName) AS PhlebotomistName,
           COUNT(*) AS Visits,
           SUM(CASE WHEN d.Status IN ('COLLECTED', 'HANDED_OVER', 'RECEIVED') THEN 1 ELSE 0 END) AS Collected,
           SUM(CASE WHEN d.Skips > 0 THEN 1 ELSE 0 END) AS Skipped,
           SUM(CASE WHEN d.Status = 'NOT_VISITED' THEN 1 ELSE 0 END) AS NotVisited,
           SUM(CASE WHEN d.NotAvailable > 0 THEN 1 ELSE 0 END) AS NotAvailable,
           SUM(CASE WHEN d.Status = 'CANCELLED' THEN 1 ELSE 0 END) AS Cancelled,
           SUM(CASE WHEN d.Status = 'RESCHEDULED' THEN 1 ELSE 0 END) AS RescheduleAsked,
           SUM(CASE WHEN d.Status IN ('ASSIGNED', 'ACCEPTED', 'ON_THE_WAY', 'REACHED', 'IN_PROGRESS', 'SKIPPED', 'UNAVAILABLE') THEN 1 ELSE 0 END) AS StillOpen,
           SUM(CASE WHEN d.Revisits > 0 THEN 1 ELSE 0 END) AS Revisited,
           SUM(CASE WHEN d.NeedsReview = 1 THEN 1 ELSE 0 END) AS NeedsReview,
           (SELECT COUNT(*) FROM dbo.PhleboAttendance a WHERE a.UserId = d.PhlebotomistId AND a.DutyDate BETWEEN @FromDate AND @ToDate) AS DaysOnDuty,
           (SELECT ISNULL(SUM(l.PayableKm), 0) FROM dbo.PhleboTravelLeg l JOIN dbo.PhleboAttendance a ON a.AttendanceId = l.AttendanceId
             WHERE a.UserId = d.PhlebotomistId AND a.DutyDate BETWEEN @FromDate AND @ToDate) AS PayableKm
      FROM #d d
     GROUP BY d.PhlebotomistId
     ORDER BY MAX(d.PhlebotomistName);

    SELECT * FROM #d ORDER BY PhlebotomistName, SlotAt, VisitId;
END
GO

-- phlebotomists of the branches, for the report's filter
CREATE OR ALTER PROCEDURE dbo.usp_Lab_PhleboVisitReport_Phlebotomists
    @BranchIds NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT DISTINCT u.Id, ISNULL(u.FullName, u.Username) AS Name
      FROM dbo.Users u JOIN dbo.UserBranches ub ON ub.UserId = u.Id AND ub.IsActive = 1
     WHERE u.IsPhlebotomist = 1 AND ub.BranchID IN (SELECT TRY_CAST(value AS INT) FROM STRING_SPLIT(@BranchIds, ','))
     ORDER BY Name;
END
GO

-- ── page and endpoints ──────────────────────────────────────────────────────────────────────────────
DECLARE @co INT, @lab INT, @page INT;
DECLARE cc CURSOR LOCAL FAST_FORWARD FOR SELECT CompanyId FROM dbo.CompanyMaster WHERE IsActive = 1;
OPEN cc; FETCH NEXT FROM cc INTO @co;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @lab = NULL;
    SELECT @lab = Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = 'LAB' AND CompanyId = @co;
    IF @lab IS NOT NULL
    BEGIN
        SET @page = NULL;
        EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = @co, @Menu_ID = @lab, @Page_Code = N'LAB.PHLEBOVISITREPORT', @Title = N'Phlebotomist Visit Report',
             @Controller = N'LabPhleboVisitReport', @Action = N'Index', @Show_In_Menu = 1, @Sort_Order = 37, @Icon = N'bi bi-clipboard-data me-2 text-primary',
             @Route_Values = NULL, @Link_Target = NULL, @UserId = NULL, @Page_ID = @page OUTPUT;
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = NULL, @App = 'WEB', @Http_Method = 'GET', @Controller = N'LabPhleboVisitReport', @Action = N'Index', @Source = 'SEED';
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = NULL, @App = 'WEB', @Http_Method = 'GET', @Controller = N'LabPhleboVisitReport', @Action = N'Data',  @Source = 'SEED';
    END
    FETCH NEXT FROM cc INTO @co;
END
CLOSE cc; DEALLOCATE cc;
GO

PRINT 'Script 2649 applied: phlebotomist Skip / revisit / day end, Phlebotomist Visit Report (LAB.PHLEBOVISITREPORT).';
GO
