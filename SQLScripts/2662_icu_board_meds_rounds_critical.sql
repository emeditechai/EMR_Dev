/* ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
   2658 · ICU Board, next items: medicines due / missed (eMAR), doctor round today, critical LAB values with
          "inform the under-care doctor", nurse on duty now (2657), last shift handover.
   - LAB critical value form (usp_LabCritical_GetPending RS2): for an IPD bill, the under-care (consultant) doctor of the
     admission is offered as a contact (Treating doctor), first in the list.
   - usp_Api_IpdLabCritical_Inform: record that the under-care doctor was informed of a critical value (same register
     as the LAB: LabCriticalCommunication, role TREATDOCTOR); with WhatsApp / e-mail the message is QUEUED and sent by
     the LAB's critical value sender.
   - usp_Api_IpdIcu_Board: set 1 gains MedsDue / MedsMissed, RoundToday / LastRoundAt / LastRoundBy, CriticalOpen /
     Criticals, CareDoctor*, NurseNow, LastHandoverAt / HandoverShift / HandoverPending; set 6 = open critical values.
   Safe to run again.
   ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════ */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO
-- ── LAB critical form: the under-care doctor of an IPD bill as a contact ─────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_LabCritical_GetPending
    @BranchId     INT,
    @LabOrderId   INT,
    @SampleIds    NVARCHAR(MAX) = NULL,
    @Context      VARCHAR(10)   = 'REGISTER',
    @UserId       INT           = NULL,
    @IsSuperAdmin BIT           = 0
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_LabReport_CheckAccess @BranchId, @UserId, @IsSuperAdmin;
    SET @Context = UPPER(ISNULL(NULLIF(LTRIM(RTRIM(@Context)), ''), 'REGISTER'));
    -- Hospital Settings > LAB > Critical Value Communication Required: off = nothing ever blocks a sign-off
    DECLARE @Enabled BIT = ISNULL((SELECT TOP 1 CriticalValueCommunicationRequired FROM dbo.HospitalSettings WHERE BranchID = @BranchId), 0);

    DECLARE @Ids TABLE (Id BIGINT PRIMARY KEY);
    IF NULLIF(LTRIM(RTRIM(@SampleIds)), '') IS NOT NULL
        INSERT INTO @Ids SELECT DISTINCT TRY_CAST(LTRIM(RTRIM(value)) AS BIGINT) FROM STRING_SPLIT(@SampleIds, ',')
        WHERE TRY_CAST(LTRIM(RTRIM(value)) AS BIGINT) IS NOT NULL;
    DECLARE @All BIT = CASE WHEN EXISTS (SELECT 1 FROM @Ids) THEN 0 ELSE 1 END;

    SELECT r.* INTO #R
    FROM dbo.ufn_LabCriticalOrderResults(@BranchId, @LabOrderId) r
    WHERE r.IsCritical = 1 AND (@All = 1 OR r.SampleId IN (SELECT Id FROM @Ids));

    -- final level? (sign-off: the pathologist's next level is the flow's last; Report Entry approval is always final)
    SELECT s.SamplecollectionID, CAST(CASE WHEN s.NextLevelNo IS NOT NULL AND s.NextLevelNo >= s.TotalLevels THEN 1 ELSE 0 END AS BIT) AS IsFinal,
           s.NextLevelNo, s.TotalLevels
    INTO #L
    FROM dbo.ufn_LabPathologistScope(@UserId, @BranchId) s
    WHERE @Context = 'SIGNOFF' AND s.LabOrderId = @LabOrderId;

    SELECT r.SampleId, r.LabEntryDetailId, r.InvestigationID, r.TestCode, r.TestName, r.ProfileName, r.TestValue, r.Unit,
           r.Severity, r.ThresholdDir, r.Threshold, r.SavedFlag, r.ReportStatusId, r.EnteredOn, r.ApprovedOn,
           CAST(CASE WHEN @Context = 'ENTRY' THEN 1 WHEN @Context = 'SIGNOFF' THEN ISNULL(l.IsFinal, 0) ELSE 0 END AS BIT) AS IsFinal,
           l.NextLevelNo, l.TotalLevels,
           CASE WHEN inf.CommunicationId IS NOT NULL THEN 'INFORMED' WHEN lst.CommunicationId IS NOT NULL THEN 'ATTEMPTED' ELSE 'NOTRECORDED' END AS CommunicationStatus,
           inf.CommunicationId AS InformedId, inf.InformedName, inf.InformedRole, inf.Mode AS InformedMode, inf.InformedOn, inf.ReadBack,
           CAST(CASE WHEN inf.CommunicationId IS NOT NULL AND inf.ResultValue <> r.TestValue THEN 1 ELSE 0 END AS BIT) AS ValueChangedSinceInformed,
           lst.Outcome AS LastOutcome, lst.InformedName AS LastName, lst.Mode AS LastMode, lst.InformedOn AS LastOn, lst.Remarks AS LastRemarks,
           lst.MessageStatus AS LastMessageStatus,
           (SELECT COUNT(1) FROM dbo.LabCriticalCommunication c WHERE c.SamplecollectionID = r.SampleId AND c.IsActive = 1) AS Attempts
    INTO #O
    FROM #R r
    LEFT JOIN #L l ON l.SamplecollectionID = r.SampleId
    OUTER APPLY (SELECT TOP 1 * FROM dbo.LabCriticalCommunication c
                  WHERE c.SamplecollectionID = r.SampleId AND c.IsActive = 1 AND c.Outcome = 'INFORMED' ORDER BY c.InformedOn, c.CommunicationId) inf
    OUTER APPLY (SELECT TOP 1 * FROM dbo.LabCriticalCommunication c
                  WHERE c.SamplecollectionID = r.SampleId AND c.IsActive = 1 ORDER BY c.InformedOn DESC, c.CommunicationId DESC) lst;

    -- RS1
    SELECT o.*, CAST(CASE WHEN @Enabled = 1 AND o.IsFinal = 1 AND o.CommunicationStatus = 'NOTRECORDED' AND o.ReportStatusId <> 5 THEN 1 ELSE 0 END AS BIT) AS BlocksSignoff
    FROM #O o ORDER BY CASE o.Severity WHEN 'PANIC' THEN 0 ELSE 1 END, o.TestName;

    -- RS2 contacts to prefill the form
    SELECT lo.LabOrderId, lo.BillNo, lo.TokenNo, CAST(ISNULL(lo.IsB2B, 0) AS BIT) AS IsB2B,
           LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           p.PatientCode, NULLIF(LTRIM(RTRIM(p.PhoneNumber)), '') AS PatientPhone, NULLIF(LTRIM(RTRIM(p.EmailId)), '') AS PatientEmail,
           COALESCE(NULLIF(LTRIM(RTRIM(ISNULL(d.NamePrefix + ' ', '') + d.FullName)), ''),
                    NULLIF(LTRIM(RTRIM(ISNULL(rd.Salutation, '') + ' ' + ISNULL(rd.DoctorName, ''))), '')) AS RefDoctorName,
           COALESCE(NULLIF(LTRIM(RTRIM(d.PhoneNumber)), ''), NULLIF(LTRIM(RTRIM(rd.PhoneNumber)), '')) AS RefDoctorPhone,
           COALESCE(NULLIF(LTRIM(RTRIM(d.EmailId)), ''), NULLIF(LTRIM(RTRIM(rd.EmailId)), '')) AS RefDoctorEmail,
           CASE lo.AgentType WHEN 'F' THEN f.Franchise_Name WHEN 'C' THEN c.Corporate_Name END AS PartnerName,
           CASE lo.AgentType WHEN 'F' THEN NULLIF(LTRIM(RTRIM(f.Mobile_No)), '') WHEN 'C' THEN NULLIF(LTRIM(RTRIM(c.Contact_No)), '') END AS PartnerPhone,
           CASE lo.AgentType WHEN 'F' THEN NULLIF(LTRIM(RTRIM(f.Email)), '') WHEN 'C' THEN NULLIF(LTRIM(RTRIM(c.Email)), '') END AS PartnerEmail,
           -- IPD bill: the under-care (consultant) doctor of the admission (2658)
           ipd.IpNo, ipd.CareDoctorName, ipd.CareDoctorPhone, ipd.CareDoctorEmail,
           ISNULL((SELECT TOP 1 hs.CriticalValueInformMinutes FROM dbo.HospitalSettings hs WHERE hs.BranchID = @BranchId), 30) AS TargetMinutes,
           @Enabled AS CommunicationEnabled
    FROM dbo.LabOrder lo
    INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = lo.RefDoctorId
    LEFT JOIN dbo.ReferralDoctorMaster rd ON rd.ReferralDoctorId = lo.ReferralDoctorId
    LEFT JOIN dbo.LabFranchiseMaster f ON lo.AgentType = 'F' AND f.Franchise_ID = lo.B2BAgentID
    LEFT JOIN dbo.CorporateMaster c ON lo.AgentType = 'C' AND c.Corporate_ID = lo.B2BAgentID
    OUTER APPLY (SELECT ad.IpNo, NULLIF(LTRIM(RTRIM(ISNULL(cdm.NamePrefix + ' ', '') + cdm.FullName)), '') AS CareDoctorName,
                        NULLIF(LTRIM(RTRIM(cdm.PhoneNumber)), '') AS CareDoctorPhone, NULLIF(LTRIM(RTRIM(cdm.EmailId)), '') AS CareDoctorEmail
                 FROM dbo.IpdAdmission ad LEFT JOIN dbo.DoctorMaster cdm ON cdm.DoctorId = ad.ConsultantDoctorId
                 WHERE ad.AdmissionId = lo.AdmissionId) ipd
    WHERE lo.LabOrderId = @LabOrderId;

    -- RS3 history of the records of these results (corrected ones included)
    SELECT c.CommunicationId, c.SamplecollectionID AS SampleId, c.Outcome, c.InformedName, c.InformedRole, c.ContactNo, c.Mode,
           c.InformedOn, c.ReadBack, c.Remarks, c.ResultValue, c.Source, c.IsActive, c.CorrectsId, c.MessageStatus, c.MessageError,
           ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username) AS RecordedBy, c.RecordedOn
    FROM dbo.LabCriticalCommunication c
    LEFT JOIN dbo.Users u ON u.Id = c.RecordedBy
    WHERE c.SamplecollectionID IN (SELECT SampleId FROM #O)
    ORDER BY c.SamplecollectionID, c.InformedOn, c.CommunicationId;

    DROP TABLE #O; DROP TABLE #L; DROP TABLE #R;
END;
GO
-- ── inform the under-care doctor of a critical LAB value (same register as the LAB) ───────────────────────────────
-- @Mode PHONE / WHATSAPP / SMS / EMAIL / INPERSON. @SendMessage = 1 with WHATSAPP / EMAIL queues the message (the web app
-- sends it through the LAB's critical value sender). A phone / WhatsApp / SMS needs the number, e-mail the address.
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdLabCritical_Inform
    @CompanyId INT, @BranchId INT, @UserId INT, @LabEntryDetailId INT, @Mode VARCHAR(10), @ContactNo NVARCHAR(60) = NULL,
    @InformedName NVARCHAR(200) = NULL, @ReadBack BIT = 0, @Remarks NVARCHAR(1000) = NULL, @SendMessage BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @adm INT, @sample BIGINT, @order INT, @sev VARCHAR(10), @val NVARCHAR(100), @unit NVARCHAR(50), @thr NVARCHAR(100), @entered DATETIME;
    SELECT TOP (1) @adm = c.AdmissionId, @sample = c.SampleId, @order = c.LabOrderId, @sev = c.Severity, @val = LEFT(c.TestValue, 100),
           @unit = NULLIF(c.Unit, ''), @thr = c.Threshold, @entered = c.EnteredOn
    FROM dbo.ufn_Ipd_LabCritical(@CompanyId, @BranchId) c WHERE c.LabEntryDetailId = @LabEntryDetailId;
    IF @adm IS NULL BEGIN SELECT CAST(0 AS BIT) AS Success, N'This result is no longer a critical value of an admitted patient.' AS Error; RETURN; END
    SET @Mode = UPPER(LTRIM(RTRIM(@Mode)));
    IF @Mode NOT IN ('PHONE', 'WHATSAPP', 'SMS', 'EMAIL', 'INPERSON') BEGIN SELECT CAST(0 AS BIT) AS Success, N'Choose how the doctor was informed.' AS Error; RETURN; END
    SET @ContactNo = NULLIF(LTRIM(RTRIM(@ContactNo)), N'');
    IF @Mode IN ('PHONE', 'WHATSAPP', 'SMS', 'EMAIL') AND @ContactNo IS NULL
    BEGIN SELECT CAST(0 AS BIT) AS Success, CASE WHEN @Mode = 'EMAIL' THEN N'Enter the e-mail address.' ELSE N'Enter the mobile number.' END AS Error; RETURN; END
    -- default name: the under-care doctor
    SELECT @InformedName = COALESCE(NULLIF(LTRIM(RTRIM(@InformedName)), N''), NULLIF(LTRIM(RTRIM(ISNULL(d.NamePrefix + ' ', '') + d.FullName)), N''), N'Under-care doctor')
    FROM dbo.IpdAdmission a LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = a.ConsultantDoctorId WHERE a.AdmissionId = @adm;
    DECLARE @inv INT, @labBranch INT;
    SELECT TOP (1) @inv = sc.InvestigationID, @labBranch = CASE WHEN sc.IsTransferred = 1 THEN sc.TargetBranchID ELSE sc.BranchID END
    FROM dbo.SampleCollection sc WHERE sc.samplecollectionID = @sample;
    DECLARE @now DATETIME = GETDATE(), @id BIGINT;
    INSERT dbo.LabCriticalCommunication (SamplecollectionID, LabEntryDetailId, LabOrderId, InvestigationID, BranchId, Severity, ResultValue, Unit, Threshold,
        Outcome, InformedName, InformedRole, ContactNo, Mode, InformedOn, ReadBack, Remarks, Source, RecordedBy, RecordedOn, IsActive, MessageStatus)
    VALUES (@sample, @LabEntryDetailId, @order, @inv, ISNULL(@labBranch, @BranchId), @sev, @val, @unit, @thr,
        'INFORMED', LEFT(@InformedName, 200), 'TREATDOCTOR', @ContactNo, @Mode, CASE WHEN @now < @entered THEN @entered ELSE @now END,
        CASE WHEN @Mode IN ('PHONE', 'INPERSON') THEN ISNULL(@ReadBack, 0) ELSE 0 END,
        NULLIF(LTRIM(RTRIM(CONCAT(N'From IPD / ICU. ', @Remarks))), N''), 'REGISTER', @UserId, @now, 1,
        CASE WHEN @SendMessage = 1 AND @Mode IN ('WHATSAPP', 'EMAIL') THEN 'QUEUED' END);
    SET @id = SCOPE_IDENTITY();
    INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
    VALUES (@adm, 'LAB_CRITICAL_INFORM', LEFT(CONCAT(N'Critical ', @val, N' ', ISNULL(@unit, N''), N': ', @InformedName, N' informed by ', LOWER(@Mode)), 1000), @UserId);
    SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @id AS CommunicationId,
           CAST(CASE WHEN @SendMessage = 1 AND @Mode IN ('WHATSAPP', 'EMAIL') THEN 1 ELSE 0 END AS BIT) AS Queued;
END;
GO

-- ── ICU board (2653 + 2658 medicines, rounds, critical values, nurse, handover): every patient in an ICU bed now, and returns within 48 h in the last 30 days ─────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdIcu_Board @CompanyId INT, @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE(), @today DATE = CAST(GETDATE() AS DATE);
    -- the ICU fluid day runs 08:00 to 08:00
    DECLARE @dayStart DATETIME = DATEADD(HOUR, 8, CAST(CAST(DATEADD(HOUR, -8, GETDATE()) AS DATE) AS DATETIME));

    SELECT a.AdmissionId INTO #pt
    FROM dbo.IpdAdmission a JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId AND b.IsICU = 1
    WHERE a.BranchId = @BranchId AND a.CompanyId = @CompanyId AND a.IsOpen = 1 AND a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED', 'BILL_FINAL');

    DECLARE @late INT = ISNULL((SELECT TOP (1) IpdMarLateMinutes FROM dbo.HospitalSettings WHERE BranchID = @BranchId), 60);
    -- critical LAB values of the ICU patients not yet acknowledged by a nurse, and whether the under-care doctor was told
    SELECT c.AdmissionId, c.LabEntryDetailId, c.SampleId, c.TestName, c.TestValue, c.Unit, c.Severity, c.EnteredOn,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.LabCriticalCommunication x WHERE x.SamplecollectionID = c.SampleId AND x.IsActive = 1
                                  AND x.Outcome = 'INFORMED' AND x.InformedRole = 'TREATDOCTOR' AND x.ResultValue = LEFT(c.TestValue, 100)) THEN 1 ELSE 0 END AS BIT) AS DoctorInformed,
           CAST(CASE WHEN c.AckAt IS NOT NULL THEN 1 ELSE 0 END AS BIT) AS NurseAcked
    INTO #crit
    -- only the lab orders of the ICU patients (the branch-wide ufn_Ipd_LabCritical reads every open admission: slow)
    FROM (SELECT t.AdmissionId, r.LabEntryDetailId, r.SampleId, r.TestName, r.TestValue, r.Unit, r.Severity, r.EnteredOn, ak.AckAt
          FROM #pt t
          JOIN dbo.LabOrder lo ON lo.AdmissionId = t.AdmissionId AND ISNULL(lo.IsActive, 1) = 1
          CROSS APPLY (SELECT DISTINCT CASE WHEN sc.IsTransferred = 1 THEN sc.TargetBranchID ELSE sc.BranchID END AS HoldBranch
                       FROM dbo.SampleCollection sc WHERE sc.Laborderid = lo.LabOrderId AND sc.Is_Active = 1 AND ISNULL(sc.Iscancelled, 0) = 0) hb
          CROSS APPLY dbo.ufn_LabCriticalOrderResults(hb.HoldBranch, lo.LabOrderId) r
          OUTER APPLY (SELECT TOP (1) k.AckAt FROM dbo.IpdLabCriticalAck k
                       WHERE k.LabEntryDetailId = r.LabEntryDetailId AND k.TestValue = LEFT(r.TestValue, 100) ORDER BY k.AckId DESC) ak
          WHERE r.IsCritical = 1 AND r.ReportStatusId IN (2, 3, 5)) c
    WHERE c.AckAt IS NULL OR c.AckAt >= @today;
    -- medicine doses of the last 24 hours and the next hour
    SELECT t.AdmissionId, d.DoseStatus INTO #dose
    FROM #pt t CROSS APPLY dbo.fn_Ipd_MarDoses(t.AdmissionId, DATEADD(HOUR, -24, @now), DATEADD(HOUR, 1, @now), @late) d
    WHERE d.DueAt IS NOT NULL;

    -- 1 patients
    SELECT a.AdmissionId, a.IpNo, p.PatientCode,
           LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           dbo.fn_Ipd_AgeText(p.DateOfBirth, @now) AS AgeText, p.Gender, a.ProvisionalDiagnosis,
           LTRIM(RTRIM(ISNULL(cd.NamePrefix + ' ', '') + cd.FullName)) AS ConsultantName,
           w.WardName, r.RoomNumber, b.BedNumber, it.IcuName,
           -- ICU time: from the move into the ICU bed (admission straight to ICU = admission time; transfer from a ward = transfer time)
           ISNULL(st.InAt, a.AdmissionAt) AS IcuInAt, st.IsReturn48h, DATEDIFF(MINUTE, ISNULL(st.InAt, a.AdmissionAt), @now) / 60.0 AS IcuHours,
           DATEDIFF(MINUTE, ISNULL(st.InAt, a.AdmissionAt), @now) AS IcuMinutes,
           o.ObservedAt AS LastObservedAt, DATEDIFF(MINUTE, o.ObservedAt, @now) AS MinutesSinceObs,
           o.Hr, o.Sbp, o.Dbp, o.Map, o.Rr, o.SpO2, o.TempC, o.Gcs, o.FiO2, o.VentMode,
           CAST(CASE WHEN dv.Vent = 1 THEN 1 ELSE 0 END AS BIT) AS OnVentilator,
           (SELECT COUNT(*) FROM dbo.IpdIcuInfusion i WHERE i.AdmissionId = a.AdmissionId AND i.Status = 'RUNNING') AS RunningInfusions,
           (SELECT STRING_AGG(i.Drug, N', ') FROM dbo.IpdIcuInfusion i WHERE i.AdmissionId = a.AdmissionId AND i.Status = 'RUNNING') AS InfusionDrugs,
           -- warning score now and at the reading before
           n1.Score AS News2, n1.Risk AS News2Risk, n0.Score AS PrevNews2,
           pv.Hr AS PrevHr, pv.Sbp AS PrevSbp, pv.SpO2 AS PrevSpO2, pv.Rr AS PrevRr, pv.TempC AS PrevTempC,
           -- safety flags
           NULLIF(LTRIM(RTRIM(p.KnownAllergies)), N'') AS Allergies, a.CodeStatus, a.IsolationType, a.IsolationReason,
           mf.RiskLevel AS FallRisk, br.RiskLevel AS SoreRisk,
           -- lines & tubes running: "Name|days since start" joined by ";"
           (SELECT STRING_AGG(CONCAT(d.HeadName, N'|', DATEDIFF(DAY, d.StartAt, @now) + 1, N'|', d.HeadCode), N';')
            FROM dbo.IpdIcuDevice d WHERE d.AdmissionId = a.AdmissionId AND d.Status = 'ACTIVE' AND d.StopAt IS NULL) AS Lines,
           -- daily care checks the running lines need, and the ones done today
           dv.NeedVap, dv.NeedClabsi, dv.NeedCauti,
           (SELECT STRING_AGG(CONCAT(cc.Bundle, N'|', cc.DoneCount, N'|', cc.TotalCount), N';')
            FROM (SELECT x.Bundle, x.DoneCount, x.TotalCount, ROW_NUMBER() OVER (PARTITION BY x.Bundle ORDER BY x.CheckedAt DESC, x.CheckId DESC) rn
                  FROM dbo.IpdIcuCareCheck x WHERE x.AdmissionId = a.AdmissionId AND x.Status = 'ACTIVE' AND x.CheckDate = @today) cc WHERE cc.rn = 1) AS ChecksToday,
           -- fluid in / out since 08:00
           io.InMl, io.UrineMl, io.OtherMl, u6.Urine6h, wt.WeightKg, @dayStart AS FluidDayStart,
           -- medicines (eMAR): due now / in the next hour, and missed (late and not charted) in the last 24 hours
           (SELECT COUNT(*) FROM #dose x WHERE x.AdmissionId = a.AdmissionId AND x.DoseStatus IN ('DUE', 'UPCOMING')) AS MedsDue,
           (SELECT COUNT(*) FROM #dose x WHERE x.AdmissionId = a.AdmissionId AND x.DoseStatus = 'OVERDUE') AS MedsMissed,
           -- doctor round today (a progress / round note not struck out)
           CAST(CASE WHEN rn.NoteAt >= @today THEN 1 ELSE 0 END AS BIT) AS RoundToday, rn.NoteAt AS LastRoundAt, rn.DoctorName AS LastRoundBy,
           -- critical LAB values
           (SELECT COUNT(*) FROM #crit x WHERE x.AdmissionId = a.AdmissionId AND x.NurseAcked = 0) AS CriticalOpen,
           (SELECT COUNT(*) FROM #crit x WHERE x.AdmissionId = a.AdmissionId AND x.DoctorInformed = 0) AS CriticalNotTold,
           -- the under-care doctor
           LTRIM(RTRIM(ISNULL(cd.NamePrefix + ' ', '') + cd.FullName)) AS CareDoctorName, NULLIF(LTRIM(RTRIM(cd.PhoneNumber)), '') AS CareDoctorPhone,
           NULLIF(LTRIM(RTRIM(cd.EmailId)), '') AS CareDoctorEmail,
           -- nurse on duty now (Nurse Assignment, 2657)
           (SELECT STRING_AGG(bn.NurseName, N', ') FROM dbo.fn_Ipd_BedNurses(@BranchId, @now) bn WHERE bn.BedId = a.CurrentBedId) AS NurseNow,
           -- last shift handover
           ho.HandoverAt AS LastHandoverAt, ho.Shift AS HandoverShift, CAST(CASE WHEN ho.HandoverId IS NOT NULL AND ho.ReceivedAt IS NULL THEN 1 ELSE 0 END AS BIT) AS HandoverPending
    FROM #pt t
    JOIN dbo.IpdAdmission a ON a.AdmissionId = t.AdmissionId
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
    LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    LEFT JOIN dbo.RoomMaster r ON r.RoomId = b.RoomId
    LEFT JOIN dbo.DoctorMaster cd ON cd.DoctorId = a.ConsultantDoctorId
    OUTER APPLY (SELECT TOP (1) s.InAt, s.IsReturn48h FROM dbo.fn_Ipd_IcuStays(a.AdmissionId) s WHERE s.OutAt IS NULL ORDER BY s.InAt DESC) st
    OUTER APPLY (SELECT TOP (1) x.IcuName FROM dbo.fn_Ipd_IcuTariff(a.BranchId, b.WardId, a.TariffCategoryId, CAST(@now AS DATE)) x) it
    OUTER APPLY (SELECT MAX(CASE WHEN d.HeadCode IN (N'VENT', N'NIV') THEN 1 ELSE 0 END) AS Vent,
                        MAX(CASE WHEN d.HeadCode IN (N'VENT', N'NIV', N'HFNO') THEN 1 ELSE 0 END) AS O2Support,
                        MAX(CASE WHEN d.HeadCode IN (N'VENT', N'ETT', N'TRACH') THEN 1 ELSE 0 END) AS NeedVap,
                        MAX(CASE WHEN d.HeadCode = N'CVC' THEN 1 ELSE 0 END) AS NeedClabsi,
                        MAX(CASE WHEN d.HeadCode = N'FOLEY' THEN 1 ELSE 0 END) AS NeedCauti
                 FROM dbo.IpdIcuDevice d WHERE d.AdmissionId = a.AdmissionId AND d.Status = 'ACTIVE' AND d.StopAt IS NULL) dv
    OUTER APPLY (SELECT TOP (1) * FROM dbo.IpdIcuObservation x WHERE x.AdmissionId = a.AdmissionId AND x.Status = 'ACTIVE' ORDER BY x.ObservedAt DESC, x.ObservationId DESC) o
    OUTER APPLY (SELECT x.* FROM dbo.IpdIcuObservation x WHERE x.AdmissionId = a.AdmissionId AND x.Status = 'ACTIVE'
                 ORDER BY x.ObservedAt DESC, x.ObservationId DESC OFFSET 1 ROWS FETCH NEXT 1 ROWS ONLY) pv
    OUTER APPLY dbo.fn_Ipd_News2(o.Rr, o.SpO2, CASE WHEN o.ObservationId IS NULL THEN NULL WHEN ISNULL(o.FiO2, 21) > 21 OR dv.O2Support = 1 THEN 1 ELSE 0 END,
                                 o.Sbp, o.Hr, CASE WHEN o.Gcs IS NULL THEN NULL WHEN o.Gcs >= 15 THEN 'A' ELSE 'V' END, o.TempC) n1
    OUTER APPLY dbo.fn_Ipd_News2(pv.Rr, pv.SpO2, CASE WHEN pv.ObservationId IS NULL THEN NULL WHEN ISNULL(pv.FiO2, 21) > 21 OR dv.O2Support = 1 THEN 1 ELSE 0 END,
                                 pv.Sbp, pv.Hr, CASE WHEN pv.Gcs IS NULL THEN NULL WHEN pv.Gcs >= 15 THEN 'A' ELSE 'V' END, pv.TempC) n0
    OUTER APPLY (SELECT TOP (1) RiskLevel FROM dbo.IpdRiskScore WHERE AdmissionId = a.AdmissionId AND Kind = 'MORSE' AND Status = 'ACTIVE' ORDER BY AssessedAt DESC) mf
    OUTER APPLY (SELECT TOP (1) RiskLevel FROM dbo.IpdRiskScore WHERE AdmissionId = a.AdmissionId AND Kind = 'BRADEN' AND Status = 'ACTIVE' ORDER BY AssessedAt DESC) br
    OUTER APPLY (SELECT SUM(ISNULL(x.IntakeMl, 0)) AS InMl, SUM(ISNULL(x.UrineMl, 0)) AS UrineMl, SUM(ISNULL(x.OtherOutputMl, 0)) AS OtherMl
                 FROM dbo.IpdIcuObservation x WHERE x.AdmissionId = a.AdmissionId AND x.Status = 'ACTIVE' AND x.ObservedAt >= @dayStart) io
    OUTER APPLY (SELECT SUM(x.UrineMl) AS Urine6h FROM dbo.IpdIcuObservation x
                 WHERE x.AdmissionId = a.AdmissionId AND x.Status = 'ACTIVE' AND x.ObservedAt >= DATEADD(HOUR, -6, @now) AND x.UrineMl IS NOT NULL) u6
    OUTER APPLY (SELECT TOP (1) v.WeightKg FROM dbo.IpdVital v WHERE v.AdmissionId = a.AdmissionId AND v.Status = 'ACTIVE' AND v.WeightKg > 0 ORDER BY v.ObservedAt DESC) wt
    OUTER APPLY (SELECT TOP (1) n.NoteAt, LTRIM(RTRIM(ISNULL(dd.NamePrefix + ' ', '') + dd.FullName)) AS DoctorName
                 FROM dbo.IpdProgressNote n LEFT JOIN dbo.DoctorMaster dd ON dd.DoctorId = n.DoctorId
                 WHERE n.AdmissionId = a.AdmissionId AND n.Status <> 'STRUCK' AND n.NoteType IN ('ROUND', 'PROGRESS') ORDER BY n.NoteAt DESC) rn
    OUTER APPLY (SELECT TOP (1) h.HandoverId, h.HandoverAt, h.Shift, h.ReceivedAt FROM dbo.IpdHandover h
                 WHERE h.AdmissionId = a.AdmissionId AND ISNULL(h.Status, '') <> 'STRUCK' ORDER BY h.HandoverAt DESC) ho
    ORDER BY w.WardName, b.BedNumber;

    -- 2 ICU beds of the branch: total / occupied
    SELECT COUNT(*) AS IcuBeds, SUM(CASE WHEN occ.x IS NOT NULL THEN 1 ELSE 0 END) AS Occupied
    FROM dbo.BedMaster b OUTER APPLY (SELECT TOP (1) 1 AS x FROM dbo.IpdBedMovement m WHERE m.BedId = b.BedId AND m.ToAt IS NULL) occ
    WHERE b.BranchId = @BranchId AND b.IsActive = 1 AND b.IsICU = 1;

    -- 3 returns to ICU within 48 h in the last 30 days (NABH)
    SELECT a.AdmissionId, a.IpNo, LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           s.StayNo, s.PrevOutAt, s.InAt, s.HoursSincePrev
    FROM dbo.IpdAdmission a JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    CROSS APPLY dbo.fn_Ipd_IcuStays(a.AdmissionId) s
    WHERE a.BranchId = @BranchId AND a.CompanyId = @CompanyId AND a.Status <> 'CANCELLED' AND s.IsReturn48h = 1 AND s.InAt >= DATEADD(DAY, -30, @now)
      AND EXISTS (SELECT 1 FROM dbo.IpdBedMovement mv JOIN dbo.BedMaster bb ON bb.BedId = mv.BedId WHERE mv.AdmissionId = a.AdmissionId AND bb.IsICU = 1)
    ORDER BY s.InAt DESC;

    -- 4 readings of the last 24 hours for the small graphs
    SELECT x.AdmissionId, x.ObservedAt, x.Hr, x.Sbp, x.SpO2
    FROM dbo.IpdIcuObservation x JOIN #pt t ON t.AdmissionId = x.AdmissionId
    WHERE x.Status = 'ACTIVE' AND x.ObservedAt >= DATEADD(HOUR, -24, @now)
    ORDER BY x.AdmissionId, x.ObservedAt;

    -- 5 NABH, last 30 days: device-days of each kind of line and the days it had a full care check
    ;WITH days AS (
        SELECT d.AdmissionId, d.HeadCode, CAST(DATEADD(DAY, n.n, CAST(d.StartAt AS DATE)) AS DATE) AS Dt
        FROM dbo.IpdIcuDevice d
        JOIN dbo.IpdAdmission a ON a.AdmissionId = d.AdmissionId AND a.BranchId = @BranchId AND a.CompanyId = @CompanyId
        CROSS APPLY (SELECT TOP (DATEDIFF(DAY, d.StartAt, ISNULL(d.StopAt, @now)) + 1) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1 AS n FROM sys.all_objects) n
        WHERE d.Status = 'ACTIVE' AND d.HeadCode IN (N'VENT', N'ETT', N'TRACH', N'CVC', N'FOLEY')
          AND ISNULL(d.StopAt, @now) >= DATEADD(DAY, -30, @now)
    ), b AS (
        SELECT DISTINCT AdmissionId, Dt, CASE WHEN HeadCode IN (N'VENT', N'ETT', N'TRACH') THEN 'VAP' WHEN HeadCode = N'CVC' THEN 'CLABSI' ELSE 'CAUTI' END AS Bundle
        FROM days WHERE Dt >= CAST(DATEADD(DAY, -30, @now) AS DATE) AND Dt <= @today
    )
    SELECT k.Bundle, COUNT(b.Dt) AS DeviceDays,
           SUM(CASE WHEN fc.AdmissionId IS NOT NULL THEN 1 ELSE 0 END) AS FullCheckDays
    FROM (VALUES ('VAP'), ('CLABSI'), ('CAUTI')) k (Bundle)
    LEFT JOIN b ON b.Bundle = k.Bundle
    LEFT JOIN (SELECT DISTINCT c.AdmissionId, c.Bundle, c.CheckDate FROM dbo.IpdIcuCareCheck c WHERE c.Status = 'ACTIVE' AND c.DoneCount = c.TotalCount) fc
           ON fc.AdmissionId = b.AdmissionId AND fc.Bundle = b.Bundle AND fc.CheckDate = b.Dt
    GROUP BY k.Bundle;

    -- 6 open critical LAB values of the ICU patients
    SELECT AdmissionId, LabEntryDetailId, TestName, TestValue, Unit, Severity, EnteredOn, DoctorInformed, NurseAcked
    FROM #crit ORDER BY AdmissionId, CASE Severity WHEN 'PANIC' THEN 0 ELSE 1 END, EnteredOn DESC;
END;
GO

-- ── IPD > ICU Board: right to inform the under-care doctor of a critical value ────────────────────────────────────
DECLARE @page INT = (SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.ICUBOARD' AND CompanyId = 1), @ctl INT;
IF @page IS NOT NULL
BEGIN
    EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'INFORM', @Title = N'Inform the under-care doctor of a critical LAB value', @Sort_Order = 20, @Control_ID = @ctl OUTPUT;
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'POST', @Controller = N'IpdIcu', @Action = N'InformDoctor', @Source = 'SEED';
END
GO
UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2658 ICU board: medicines, rounds, critical values, nurse, handover - done.';
GO

