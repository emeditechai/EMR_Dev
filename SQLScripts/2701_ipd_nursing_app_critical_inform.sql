-- ============================================================================================================
-- Migration: 2701_ipd_nursing_app_critical_inform.sql   (application database)
-- Nursing Station mobile app (EMRNursingApp): a critical LAB value flashes on the nurse's phone, and the nurse informs
-- the under-care doctor - a WhatsApp message sent from the hospital's WhatsApp, a phone call or in person - exactly as
-- the ICU Board does (SQLScripts/2662, POST api/ipd/lab-critical/inform, usp_Api_IpdLabCritical_Inform).
--
--   1. usp_Api_IpdLabCritical_List (2660) also answers the under-care doctor (name, mobile, e-mail) and the state of the
--      latest message (QUEUED / SENT / FAILED with the error), so the app can fill in the doctor and show "sent".
--   2. IPD > Nursing Station gets the control INFORM ("Inform the doctor of a critical LAB value"); the API endpoint
--      IpdOtIcu.InformDoctor is opened to the app under it, and the Nurse role is granted it (as 2700).
--   3. usp_LabCritical_ClaimForSend: a QUEUED message is claimed (MessageRef 'SENDING') before it is sent, so the sender
--      of EMR.Web (right after a save on the web) and its new sweeper (messages queued from the app, which EMR.Web never
--      saw) never send the same message twice. A claim left by a crash is taken again after 10 minutes.
-- Safe to re-run.
-- ============================================================================================================
SET NOCOUNT ON;
GO

-- ── 1. the station's critical values, with the under-care doctor and the latest message ─────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdLabCritical_List @CompanyId INT, @BranchId INT, @UserId INT, @StationId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ward INT = (SELECT WardId FROM dbo.NursingStationMaster WHERE NursingStationId = @StationId AND (BranchId = @BranchId OR BranchId IS NULL));
    DECLARE @all BIT = dbo.ufn_Ipd_SeesAllStations(@UserId, @BranchId);
    DECLARE @today DATE = CAST(GETDATE() AS DATE);

    SELECT c.LabEntryDetailId, c.AdmissionId, c.LabOrderId, c.BillNo, c.TestCode, c.TestName, c.ProfileName, c.TestValue, c.Unit,
           c.Severity, c.ThresholdDir, c.Threshold, c.ReportStatusId,
           CASE c.ReportStatusId WHEN 5 THEN 'Approved' WHEN 3 THEN 'Validated' ELSE 'Entered, not validated yet' END AS LabStage,
           c.EnteredOn, c.ApprovedOn, c.AckAt, au.FullName AS AckByName, c.AckNote,
           b.BedNumber, rm.RoomNumber, w.WardName, ad.IpNo,
           LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName,
           li.InformedName AS LabInformedName, li.InformedRole AS LabInformedRole, li.Mode AS LabInformedMode, li.InformedOn AS LabInformedOn,
           li.Outcome AS LabInformedOutcome,
           -- 2701: the under-care doctor, and the latest message to a doctor (from the app / ICU Board / LAB)
           NULLIF(LTRIM(RTRIM(ISNULL(cd.NamePrefix + ' ', '') + cd.FullName)), '') AS CareDoctorName,
           NULLIF(LTRIM(RTRIM(cd.PhoneNumber)), '') AS CareDoctorPhone, NULLIF(LTRIM(RTRIM(cd.EmailId)), '') AS CareDoctorEmail,
           lm.CommunicationId AS LastMsgId, lm.Mode AS LastMsgMode, lm.InformedName AS LastMsgTo, lm.ContactNo AS LastMsgContact,
           lm.MessageStatus AS LastMsgStatus, lm.MessageError AS LastMsgError, lm.RecordedOn AS LastMsgAt, lmu.FullName AS LastMsgBy
    FROM dbo.ufn_Ipd_LabCritical(@CompanyId, @BranchId) c
    JOIN dbo.IpdAdmission ad ON ad.AdmissionId = c.AdmissionId
    JOIN dbo.PatientMaster p ON p.PatientId = ad.PatientId
    LEFT JOIN dbo.DoctorMaster cd ON cd.DoctorId = ad.ConsultantDoctorId
    LEFT JOIN dbo.BedMaster b ON b.BedId = ad.CurrentBedId
    LEFT JOIN dbo.RoomMaster rm ON rm.RoomId = b.RoomId
    LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    LEFT JOIN dbo.Users au ON au.Id = c.AckBy
    OUTER APPLY (SELECT TOP (1) x.InformedName, x.InformedRole, x.Mode, x.InformedOn, x.Outcome FROM dbo.LabCriticalCommunication x
                 WHERE x.SamplecollectionID = c.SampleId AND x.IsActive = 1
                   AND (x.LabEntryDetailId IS NULL OR x.LabEntryDetailId = c.LabEntryDetailId)
                 ORDER BY CASE WHEN x.Outcome = 'INFORMED' THEN 0 ELSE 1 END, x.InformedOn DESC) li
    OUTER APPLY (SELECT TOP (1) x.CommunicationId, x.Mode, x.InformedName, x.ContactNo, x.MessageStatus, x.MessageError, x.RecordedOn, x.RecordedBy
                 FROM dbo.LabCriticalCommunication x
                 WHERE x.SamplecollectionID = c.SampleId AND x.IsActive = 1 AND x.InformedRole IN ('TREATDOCTOR', 'REFDOCTOR')
                   AND (x.LabEntryDetailId IS NULL OR x.LabEntryDetailId = c.LabEntryDetailId)
                 ORDER BY x.RecordedOn DESC) lm
    LEFT JOIN dbo.Users lmu ON lmu.Id = lm.RecordedBy
    WHERE (@ward IS NULL OR b.WardId = @ward)
      AND (@all = 1 OR b.RoomId IN (SELECT RoomId FROM dbo.ufn_Ipd_MyRooms(@UserId, @BranchId)))
      AND (c.AckAt IS NULL OR c.AckAt >= @today)
    ORDER BY CASE WHEN c.AckAt IS NULL THEN 0 ELSE 1 END, CASE WHEN c.Severity = 'PANIC' THEN 0 ELSE 1 END, c.EnteredOn DESC;
END
GO

-- ── 2. Nursing Station > INFORM, the app endpoint and the Nurse role's grant ────────────────────────────────────────
DECLARE @page INT, @ctl INT;
SELECT @page = Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.NURSINGSTATION' AND CompanyId = 1;
IF @page IS NULL THROW 52710, 'Page IPD.NURSINGSTATION is missing (SQLScripts/2565).', 1;
SELECT @ctl = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'INFORM';
IF @ctl IS NULL
    EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'INFORM',
         @Title = N'Inform the doctor of a critical LAB value (WhatsApp / phone)', @Sort_Order = 20, @Control_ID = @ctl OUTPUT;
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'API', @Http_Method = 'POST',
     @Controller = N'IpdOtIcu', @Action = N'InformDoctor', @Source = 'SEED';

DECLARE @role INT, @co INT;
DECLARE gg CURSOR LOCAL FAST_FORWARD FOR
    SELECT r.Id, r.CompanyId FROM dbo.Roles r
     WHERE r.Name = N'Nurse' AND r.CompanyId = 1
       AND NOT EXISTS (SELECT 1 FROM dbo.RolePermission rp WHERE rp.Role_ID = r.Id AND rp.Page_ID = @page AND rp.Control_ID = @ctl AND rp.Branch_ID IS NULL);
OPEN gg; FETCH NEXT FROM gg INTO @role, @co;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.usp_Auth_RolePermission_Upsert @Role_ID = @role, @Page_ID = @page, @Control_ID = @ctl, @Permission = 'A', @CompanyId = @co,
         @Reason = N'Nursing Station app (2701)', @ChangedBy = 1;
    FETCH NEXT FROM gg INTO @role, @co;
END
CLOSE gg; DEALLOCATE gg;
GO

-- ── 3. claim a queued message before sending it ─────────────────────────────────────────────────────────────────────
-- @CommunicationIds: claim these (the web sends right after a save). NULL: the sweeper - every message queued at least
-- @OlderThanSeconds ago (from the app, or left by a restart). Answers the ids claimed; only those are sent.
CREATE OR ALTER PROCEDURE dbo.usp_LabCritical_ClaimForSend
    @CommunicationIds NVARCHAR(MAX) = NULL,
    @OlderThanSeconds INT = 15,
    @Take             INT = 50
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE();
    UPDATE TOP (@Take) c
       SET MessageRef = 'SENDING', MessageOn = @now
    OUTPUT inserted.CommunicationId
    FROM dbo.LabCriticalCommunication c WITH (ROWLOCK, READPAST)
    WHERE c.MessageStatus = 'QUEUED' AND c.IsActive = 1
      AND (c.MessageRef IS NULL OR (c.MessageRef = 'SENDING' AND c.MessageOn < DATEADD(MINUTE, -10, @now)))
      AND (   (@CommunicationIds IS NOT NULL AND c.CommunicationId IN (SELECT TRY_CAST(value AS BIGINT) FROM STRING_SPLIT(@CommunicationIds, ',')))
           OR (@CommunicationIds IS NULL AND c.RecordedOn < DATEADD(SECOND, -ISNULL(@OlderThanSeconds, 15), @now)));
END;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO

PRINT 'Script 2701 applied: Nursing Station app - critical value inform (WhatsApp to the doctor).';
GO
