-- ============================================================================================================
-- 2712 IPD verbal / telephone orders: skip the countersign, with a reason (2026-12-26)
--   A verbal / telephone order waits for the countersign of the doctor who gave it, and a pending one stops the discharge
--   summary from being signed (record gaps). When that doctor cannot countersign (left, unreachable), a user with the new
--   right IPD Patient > CLIN_COUNTERSIGN_SKIP (not granted to any role: give it in Role Permissions) skips it with a reason:
--   1. IpdOrder: CountersignSkippedAt, CountersignSkippedBy, CountersignSkipReason (who, when, why). The doctor can still
--      countersign it later; the skip stays on record.
--   2. A skipped order no longer counts as waiting, in: fn_Ipd_RecordGaps (summary sign, nursing clearance, Discharge Board),
--      usp_Api_IpdClinical_Data (orders: overdue flag + the skip columns), usp_Api_IpdNursing_Data (+ CountersignSkippedAt),
--      usp_Api_IpdNursingStation_Board (to countersign / overdue), fn_Ipd_VisitRxItems ("countersign skipped"),
--      usp_Api_IpdWorkflow_Get (+ SkipControl: the "Skip" of the step on the patient page). All patched from the live
--      definitions on Dev_EMR (2711 for the workflow).
--   3. usp_Api_IpdOrder_CountersignSkip: one order (@OrderId) or every pending one of the admission (@AdmissionId);
--      logged in IpdStatusLog (COUNTERSIGN_SKIP). Web: IpdClinical/SkipCountersign (POST) goes with the new control.
-- Run after 2711. Applied on Dev_EMR.
-- ============================================================================================================
SET NOCOUNT ON;
GO
-- ── 1. the skip columns ──
IF COL_LENGTH('dbo.IpdOrder', 'CountersignSkippedAt') IS NULL ALTER TABLE dbo.IpdOrder ADD CountersignSkippedAt DATETIME NULL;
IF COL_LENGTH('dbo.IpdOrder', 'CountersignSkippedBy') IS NULL ALTER TABLE dbo.IpdOrder ADD CountersignSkippedBy INT NULL;
IF COL_LENGTH('dbo.IpdOrder', 'CountersignSkipReason') IS NULL ALTER TABLE dbo.IpdOrder ADD CountersignSkipReason NVARCHAR(300) NULL;
GO

-- ── 2. a skipped order no longer waits ──
-- ── B8: what is missing in the record of an admission ────────────────────────────────────────────────────────
--   Owner DOCTOR (checked when the discharge summary is signed) / NURSING (checked at the nursing clearance)
CREATE OR ALTER FUNCTION dbo.fn_Ipd_RecordGaps (@AdmissionId INT)
RETURNS TABLE
AS RETURN
(
    SELECT 10 AS Sort, 'DOCTOR' AS Owner, CAST(N'The doctor''s initial assessment is not signed (Clinical tab).' AS NVARCHAR(300)) AS Message
    WHERE NOT EXISTS (SELECT 1 FROM dbo.IpdAssessment x WHERE x.AdmissionId = @AdmissionId AND x.Kind = 'DOCTOR' AND x.Status = 'SIGNED')
    UNION ALL
    SELECT 20, 'DOCTOR', CAST(CONCAT(COUNT(*), N' verbal / telephone order(s) are not countersigned by the doctor (Clinical tab).') AS NVARCHAR(300))
    FROM dbo.IpdOrder o WHERE o.AdmissionId = @AdmissionId AND o.Source IN ('VERBAL', 'TELEPHONE') AND o.CountersignedAt IS NULL AND o.CountersignSkippedAt IS NULL AND o.Status <> 'CANCELLED'
    HAVING COUNT(*) > 0
    UNION ALL
    SELECT 30, 'DOCTOR', CAST(CONCAT(COUNT(*), N' progress note(s) are saved as draft and not signed (Clinical tab).') AS NVARCHAR(300))
    FROM dbo.IpdProgressNote n WHERE n.AdmissionId = @AdmissionId AND n.Status = 'DRAFT' HAVING COUNT(*) > 0
    UNION ALL
    SELECT 40, 'DOCTOR', CAST(N'The admission medication reconciliation is not recorded (Clinical tab).' AS NVARCHAR(300))
    WHERE NOT EXISTS (SELECT 1 FROM dbo.IpdMedRecon r WHERE r.AdmissionId = @AdmissionId AND r.Stage = 'ADMISSION' AND r.Status = 'ACTIVE')
    UNION ALL
    SELECT 50, 'DOCTOR', CAST(CONCAT(COUNT(*), N' escalation(s) are not acknowledged by the doctor.') AS NVARCHAR(300))
    FROM dbo.IpdEscalation e WHERE e.AdmissionId = @AdmissionId AND e.Status = 'OPEN' HAVING COUNT(*) > 0
    UNION ALL
    SELECT 110, 'NURSING', CAST(N'The nursing initial assessment is not signed (Nursing tab).' AS NVARCHAR(300))
    WHERE NOT EXISTS (SELECT 1 FROM dbo.IpdAssessment x WHERE x.AdmissionId = @AdmissionId AND x.Kind = 'NURSING' AND x.Status = 'SIGNED')
    UNION ALL
    SELECT 120, 'NURSING', CAST(CONCAT(COUNT(*), N' infusion(s) are still running (ICU tab): stop them.') AS NVARCHAR(300))
    FROM dbo.IpdIcuInfusion i WHERE i.AdmissionId = @AdmissionId AND i.Status = 'RUNNING' HAVING COUNT(*) > 0
    UNION ALL
    SELECT 130, 'NURSING', CAST(N'A restraint is still applied: release it (Nursing tab).' AS NVARCHAR(300))
    WHERE EXISTS (SELECT 1 FROM dbo.IpdRestraint r WHERE r.AdmissionId = @AdmissionId AND r.Status = 'ACTIVE')
    UNION ALL
    SELECT 140, 'NURSING', CAST(N'A blood transfusion is ordered or running: complete, stop or cancel it (Nursing tab).' AS NVARCHAR(300))
    WHERE EXISTS (SELECT 1 FROM dbo.IpdTransfusion t WHERE t.AdmissionId = @AdmissionId AND t.Status IN ('ORDERED', 'CHECKED', 'STARTED'))
);
GO

-- ── the items of the visit prescriptions of an admission, each with its live status (Done / Active / Pending / Cancelled …);
--    one place for usp_Api_IpdVisitRx_Data (Doctor Visits) and usp_Api_IpdWardAlert_Detail (Nursing Station) ──
CREATE OR ALTER FUNCTION dbo.fn_Ipd_VisitRxItems (@AdmissionId INT)
RETURNS TABLE
AS
RETURN
(
    SELECT i.RxItemId, i.RxId, x.ChargeId, i.Kind, i.RefId, i.Summary, i.CreatedAt, u.FullName AS CreatedByName,
           CASE WHEN i.Kind IN ('MED', 'SERVICE', 'DIET', 'NURSING') THEN o.Status
                WHEN i.Kind IN ('LAB', 'RAD') THEN CASE WHEN lb.Active = 0 THEN 'CANCELLED' WHEN lb.Reported = lb.Active THEN 'REPORTED' WHEN lb.Collected > 0 THEN 'IN_PROCESS' ELSE 'ORDERED' END
                WHEN i.Kind = 'CONSULT' THEN cc.Status
                WHEN i.Kind = 'TRANSFER' THEN CASE WHEN tr.Status = 'CANCELLED' THEN 'CANCELLED' WHEN tdn.MovementId IS NOT NULL THEN 'DONE' ELSE 'REQUESTED' END END AS Status,
           CASE WHEN i.Kind IN ('MED', 'SERVICE', 'DIET', 'NURSING') THEN
                     CONCAT_WS(N' · ', CASE WHEN o.Source <> 'DIRECT' AND o.CountersignedAt IS NULL AND o.CountersignSkippedAt IS NULL AND o.Status <> 'CANCELLED' THEN N'verbal order, to countersign' END,
                            CASE WHEN o.Source <> 'DIRECT' AND o.CountersignedAt IS NULL AND o.CountersignSkippedAt IS NOT NULL THEN N'countersign skipped' END,
                            CASE WHEN i.Kind = 'SERVICE' AND o.DoneAt IS NOT NULL THEN N'done and charged' END,
                            CASE WHEN i.Kind = 'MED' AND o.IndentId IS NOT NULL THEN N'indent sent to the pharmacy' END,
                            CASE WHEN o.Status IN ('STOPPED', 'CANCELLED') AND o.StopReason IS NOT NULL THEN o.StopReason END)
                WHEN i.Kind IN ('LAB', 'RAD') THEN CONCAT(lb.Active, N' test(s) · bill ', lo.BillNo, CASE WHEN lb.Reported > 0 THEN CONCAT(N' · ', lb.Reported, N' reported') END)
                WHEN i.Kind = 'CONSULT' THEN cd.FullName
                WHEN i.Kind = 'TRANSFER' THEN CASE WHEN tdn.MovementId IS NOT NULL THEN CONCAT(N'moved to ', tdn.WardName, N' · ', tdn.BedNumber) WHEN tr.Status = 'CANCELLED' THEN tr.CancelReason END END AS StatusNote
    FROM dbo.IpdVisitRxItem i
    JOIN dbo.IpdVisitRx x ON x.RxId = i.RxId
    LEFT JOIN dbo.Users u ON u.Id = i.CreatedBy
    OUTER APPLY (SELECT oo.Status, oo.Source, oo.CountersignedAt, oo.CountersignSkippedAt, oo.DoneAt, oo.IndentId, oo.StopReason
                 FROM dbo.IpdOrder oo WHERE i.Kind IN ('MED', 'SERVICE', 'DIET', 'NURSING') AND oo.OrderId = i.RefId) o
    LEFT JOIN dbo.LabOrder lo ON i.Kind IN ('LAB', 'RAD') AND lo.LabOrderId = i.RefId
    OUTER APPLY (SELECT SUM(CASE WHEN li.IsActive = 1 THEN 1 ELSE 0 END) AS Active,
                        SUM(CASE WHEN li.IsActive = 1 AND s.ReportLevel = 3 THEN 1 ELSE 0 END) AS Reported,
                        SUM(CASE WHEN li.IsActive = 1 AND (s.Collected > 0 OR s.Entered > 0) THEN 1 ELSE 0 END) AS Collected
                 FROM dbo.LabOrderItem li OUTER APPLY dbo.fn_Ipd_LabItemStatus(li.LabOrderItemId) s
                 WHERE i.Kind IN ('LAB', 'RAD') AND li.LabOrderId = i.RefId) lb
    LEFT JOIN dbo.IpdCrossConsult cc ON i.Kind = 'CONSULT' AND cc.ConsultId = i.RefId
    LEFT JOIN dbo.DoctorMaster cd ON cd.DoctorId = cc.ToDoctorId
    LEFT JOIN dbo.IpdTransferReq tr ON i.Kind = 'TRANSFER' AND tr.ReqId = i.RefId
    OUTER APPLY (SELECT TOP (1) t.MovementId, t.WardName, t.BedNumber FROM dbo.fn_Ipd_TransferReqDone(tr.ReqId) t WHERE i.Kind = 'TRANSFER') tdn
    WHERE x.AdmissionId = @AdmissionId
);
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdClinical_Data @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE();
    IF NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId)
    BEGIN
        SELECT TOP (0) CAST(NULL AS INT) AS AdmissionId; RETURN;
    END
    DECLARE @dh INT, @nh INT, @ch INT, @auto BIT;
    SELECT TOP (1) @dh = IpdDoctorAssessHours, @nh = IpdNursingAssessHours, @ch = IpdCountersignHours, @auto = IpdAutoVisitCharge
    FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC;

    -- 0 state
    SELECT a.AdmissionId, a.Status, a.AdmissionAt, a.ConsultantDoctorId, cd.FullName AS ConsultantName, p.KnownAllergies,
           dbo.fn_Ipd_UserDoctor(@CompanyId, @UserId) AS MyDoctorId,
           (SELECT FullName FROM dbo.DoctorMaster WHERE DoctorId = dbo.fn_Ipd_UserDoctor(@CompanyId, @UserId)) AS MyDoctorName,
           DATEADD(HOUR, ISNULL(@dh, 24), a.AdmissionAt) AS DoctorAssessDueAt,
           DATEADD(HOUR, ISNULL(@nh, 24), a.AdmissionAt) AS NursingAssessDueAt,
           ISNULL(@ch, 24) AS CountersignHours, ISNULL(@auto, 1) AS AutoVisitCharge,
           CAST(CASE WHEN a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED', 'BILL_FINAL') THEN 1 ELSE 0 END AS BIT) AS ClinicalOpen,
           CAST(CASE WHEN a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED') AND a.BillId IS NULL THEN 1 ELSE 0 END AS BIT) AS BillOpen,
           @now AS ServerNow
    FROM dbo.IpdAdmission a
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT JOIN dbo.DoctorMaster cd ON cd.DoctorId = a.ConsultantDoctorId
    WHERE a.AdmissionId = @AdmissionId;

    -- 1 assessments (current and earlier versions)
    SELECT s.AssessmentId, s.Kind, s.Status, s.Version, s.Data, s.DoctorId, d.FullName AS DoctorName, s.SignedAt,
           ISNULL(NULLIF(LTRIM(RTRIM(su.FullName)), N''), su.Username) AS SignedByName, s.AmendReason, s.CreatedDate, s.ModifiedDate,
           ISNULL(NULLIF(LTRIM(RTRIM(cu.FullName)), N''), cu.Username) AS CreatedByName,
           s.SignedOnBehalf, s.OnBehalfReason   -- 2642
    FROM dbo.IpdAssessment s
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = s.DoctorId
    LEFT JOIN dbo.Users su ON su.Id = s.SignedBy
    LEFT JOIN dbo.Users cu ON cu.Id = s.CreatedBy
    WHERE s.AdmissionId = @AdmissionId
    ORDER BY s.Kind, s.Version DESC;

    -- 2 rounds / progress notes
    SELECT n.NoteId, n.NoteType, n.DoctorId, d.FullName AS DoctorName, n.NoteAt, n.Subjective, n.Objective, n.Assessment, n.PlanText, n.Status,
           n.SignedAt, n.ChargeId, c.Net AS ChargeAmount, n.ChargeNote, n.CrossConsultId, n.StruckReason,
           ISNULL(NULLIF(LTRIM(RTRIM(cu.FullName)), N''), cu.Username) AS CreatedByName, n.CreatedBy
    FROM dbo.IpdProgressNote n
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = n.DoctorId
    LEFT JOIN dbo.IpdCharge c ON c.ChargeId = n.ChargeId
    LEFT JOIN dbo.Users cu ON cu.Id = n.CreatedBy
    WHERE n.AdmissionId = @AdmissionId
    ORDER BY n.NoteAt DESC, n.NoteId DESC;

    -- 3 orders
    SELECT o.OrderId, o.OrderType, o.Priority, o.DoctorId, d.FullName AS DoctorName, o.OrderedAt, o.Source, o.ReadBack, o.CountersignDueAt,
           o.CountersignedAt, ISNULL(NULLIF(LTRIM(RTRIM(csu.FullName)), N''), csu.Username) AS CountersignedByName,
           o.CountersignSkippedAt, o.CountersignSkipReason, ISNULL(NULLIF(LTRIM(RTRIM(sku.FullName)), N''), sku.Username) AS CountersignSkippedByName,
           CAST(CASE WHEN o.Source <> 'DIRECT' AND o.CountersignedAt IS NULL AND o.CountersignSkippedAt IS NULL AND o.Status <> 'CANCELLED' AND o.CountersignDueAt < @now THEN 1 ELSE 0 END AS BIT) AS CountersignOverdue,
           o.Status, o.AckAt, ISNULL(NULLIF(LTRIM(RTRIM(au.FullName)), N''), au.Username) AS AckByName, o.StoppedAt, o.StopReason,
           o.ItemId, o.DrugName, o.Dose, o.Route, o.FrequencyCode, f.FrequencyName, f.Kind AS FrequencyKind, o.StartAt, o.EndAt, o.IsHighAlert, o.IndentId,
           o.ServiceKind, o.RefId, o.ServiceName, o.Qty, o.DoneAt, o.ChargeId, o.DietType, o.Details, o.VerifyStatus, o.VerifyNote, o.VerifiedAt, o.AllergyOverride, o.InteractionOverride,
           ISNULL(NULLIF(LTRIM(RTRIM(ou.FullName)), N''), ou.Username) AS OrderedByName
    FROM dbo.IpdOrder o
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = o.DoctorId
    LEFT JOIN dbo.IpdFrequency f ON f.FrequencyCode = o.FrequencyCode
    LEFT JOIN dbo.Users ou ON ou.Id = o.OrderedBy
    LEFT JOIN dbo.Users au ON au.Id = o.AckBy
    LEFT JOIN dbo.Users csu ON csu.Id = o.CountersignedBy
    LEFT JOIN dbo.Users sku ON sku.Id = o.CountersignSkippedBy
    WHERE o.AdmissionId = @AdmissionId
    ORDER BY CASE o.Status WHEN 'ACTIVE' THEN 0 ELSE 1 END, o.OrderedAt DESC, o.OrderId DESC;

    -- 4 cross-consultations
    SELECT x.ConsultId, x.FromDoctorId, fd.FullName AS FromDoctorName, x.ToDoctorId, td.FullName AS ToDoctorName, x.Urgency, x.Reason,
           x.RequestedAt, x.Status, x.SeenAt, x.NoteId, x.CancelReason,
           ISNULL(NULLIF(LTRIM(RTRIM(ru.FullName)), N''), ru.Username) AS RequestedByName
    FROM dbo.IpdCrossConsult x
    LEFT JOIN dbo.DoctorMaster fd ON fd.DoctorId = x.FromDoctorId
    LEFT JOIN dbo.DoctorMaster td ON td.DoctorId = x.ToDoctorId
    LEFT JOIN dbo.Users ru ON ru.Id = x.RequestedBy
    WHERE x.AdmissionId = @AdmissionId
    ORDER BY CASE x.Status WHEN 'REQUESTED' THEN 0 ELSE 1 END, x.RequestedAt DESC;

    -- 5 frequencies
    SELECT FrequencyCode, FrequencyName, Kind, TimesCsv FROM dbo.IpdFrequency WHERE IsActive = 1 ORDER BY SortOrder;

    -- 6 doctors of the company (pickers)
    SELECT DoctorId, FullName FROM dbo.DoctorMaster WHERE CompanyId = @CompanyId AND IsActive = 1 ORDER BY FullName;
END;
GO

-- ── Nursing tab data (live + 2573: verification columns) ──
-- ── Nursing tab ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdNursing_Data @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @FromAt DATETIME = NULL, @ToAt DATETIME = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId)
    BEGIN SELECT TOP (0) CAST(NULL AS INT) AS AdmissionId; RETURN; END
    DECLARE @now DATETIME = GETDATE();
    SET @FromAt = ISNULL(@FromAt, CAST(CAST(@now AS DATE) AS DATETIME));
    SET @ToAt = ISNULL(@ToAt, DATEADD(MINUTE, -1, DATEADD(DAY, 1, @FromAt)));
    IF DATEDIFF(DAY, @FromAt, @ToAt) > 7 SET @ToAt = DATEADD(DAY, 7, @FromAt);
    DECLARE @late INT = ISNULL((SELECT TOP (1) IpdMarLateMinutes FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC), 60),
            @nh INT = ISNULL((SELECT TOP (1) IpdNursingAssessHours FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC), 24);

    -- 0 state
    SELECT a.AdmissionId, a.Status, a.AdmissionAt, p.KnownAllergies, @late AS LateMinutes, @FromAt AS FromAt, @ToAt AS ToAt, @now AS ServerNow,
           CAST(CASE WHEN a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED', 'BILL_FINAL') THEN 1 ELSE 0 END AS BIT) AS ClinicalOpen,
           DATEADD(HOUR, @nh, a.AdmissionAt) AS NursingAssessDueAt,
           (SELECT TOP (1) Status FROM dbo.IpdAssessment WHERE AdmissionId = a.AdmissionId AND Kind = 'NURSING' AND Status <> 'SUPERSEDED') AS NursingAssessStatus,
           v.ObservedAt AS LastVitalsAt, v.News2 AS LastNews2, v.News2Risk AS LastNews2Risk,
           DATEADD(MINUTE, dbo.fn_Ipd_VitalsEveryMinutes(v.News2, v.News2Risk), ISNULL(v.ObservedAt, a.AdmissionAt)) AS VitalsDueAt,
           mf.Score AS MorseScore, mf.RiskLevel AS MorseRisk, mf.AssessedAt AS MorseAt,
           br.Score AS BradenScore, br.RiskLevel AS BradenRisk, br.AssessedAt AS BradenAt,
           dt.DietType AS CurrentDiet, dt.Details AS DietDetails
    FROM dbo.IpdAdmission a
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    OUTER APPLY (SELECT TOP (1) ObservedAt, News2, News2Risk FROM dbo.IpdVital WHERE AdmissionId = a.AdmissionId AND Status = 'ACTIVE' ORDER BY ObservedAt DESC) v
    OUTER APPLY (SELECT TOP (1) Score, RiskLevel, AssessedAt FROM dbo.IpdRiskScore WHERE AdmissionId = a.AdmissionId AND Kind = 'MORSE' AND Status = 'ACTIVE' ORDER BY AssessedAt DESC) mf
    OUTER APPLY (SELECT TOP (1) Score, RiskLevel, AssessedAt FROM dbo.IpdRiskScore WHERE AdmissionId = a.AdmissionId AND Kind = 'BRADEN' AND Status = 'ACTIVE' ORDER BY AssessedAt DESC) br
    OUTER APPLY (SELECT TOP (1) DietType, Details FROM dbo.IpdOrder WHERE AdmissionId = a.AdmissionId AND OrderType = 'DIET' AND Status = 'ACTIVE' ORDER BY OrderedAt DESC) dt
    WHERE a.AdmissionId = @AdmissionId;

    -- 1 medication orders of the window (eMAR rows)
    SELECT o.OrderId, o.DrugName, o.Dose, o.Route, o.FrequencyCode, f.FrequencyName, f.Kind AS FrequencyKind, o.StartAt, o.EndAt, o.Status, o.StoppedAt,
           o.StopReason, o.IsHighAlert, o.Priority, o.Source, o.CountersignedAt, o.CountersignSkippedAt, o.AckAt, o.Details AS Instructions, d.FullName AS DoctorName, o.VerifyStatus, o.VerifyNote
    FROM dbo.IpdOrder o
    LEFT JOIN dbo.IpdFrequency f ON f.FrequencyCode = o.FrequencyCode
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = o.DoctorId
    WHERE o.AdmissionId = @AdmissionId AND o.OrderType = 'MED' AND o.Status <> 'CANCELLED'
      AND o.StartAt <= @ToAt AND COALESCE(o.StoppedAt, o.EndAt, '9999-12-31') >= @FromAt
    ORDER BY CASE o.Status WHEN 'ACTIVE' THEN 0 ELSE 1 END, o.StartAt;

    -- 2 doses of the window
    SELECT x.OrderId, x.DueAt, x.MarId, x.Outcome, x.GivenAt, x.DoseGiven, x.Reason, x.WitnessName, x.DoseStatus,
           ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), N''), u.Username) AS RecordedByName
    FROM dbo.fn_Ipd_MarDoses(@AdmissionId, @FromAt, @ToAt, @late) x
    LEFT JOIN dbo.Users u ON u.Id = x.RecordedBy
    ORDER BY x.OrderId, ISNULL(x.DueAt, x.GivenAt);

    -- 3 vitals of the window
    SELECT v.VitalId, v.ObservedAt, v.Rr, v.SpO2, v.OnOxygen, v.O2Device, v.O2FlowLpm, v.Sbp, v.Dbp, v.Pulse, v.Consciousness, v.TempC, v.PainScore,
           v.Glucose, v.WeightKg, v.News2, v.News2Risk, v.Notes, v.Status, v.StruckReason,
           ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), N''), u.Username) AS RecordedByName
    FROM dbo.IpdVital v LEFT JOIN dbo.Users u ON u.Id = v.RecordedBy
    WHERE v.AdmissionId = @AdmissionId AND v.ObservedAt BETWEEN DATEADD(DAY, -2, @FromAt) AND @ToAt
    ORDER BY v.ObservedAt DESC;

    -- 4 intake / output of the window
    SELECT i.IoId, i.At, i.Direction, i.Category, i.VolumeMl, i.Notes, i.Status, i.StruckReason,
           ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), N''), u.Username) AS RecordedByName
    FROM dbo.IpdIntakeOutput i LEFT JOIN dbo.Users u ON u.Id = i.RecordedBy
    WHERE i.AdmissionId = @AdmissionId AND i.At BETWEEN @FromAt AND @ToAt
    ORDER BY i.At DESC;

    -- 5 nursing notes (last 3 days of the window)
    SELECT n.NoteId, n.NoteAt, n.Shift, n.Note, n.Status, n.StruckReason, ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), N''), u.Username) AS RecordedByName
    FROM dbo.IpdNursingNote n LEFT JOIN dbo.Users u ON u.Id = n.RecordedBy
    WHERE n.AdmissionId = @AdmissionId AND n.NoteAt BETWEEN DATEADD(DAY, -2, @FromAt) AND @ToAt
    ORDER BY n.NoteAt DESC;

    -- 6 risk scores (all)
    SELECT r.RiskId, r.Kind, r.AssessedAt, r.Answers, r.Score, r.RiskLevel, r.Interventions, r.Status, r.StruckReason,
           ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), N''), u.Username) AS RecordedByName
    FROM dbo.IpdRiskScore r LEFT JOIN dbo.Users u ON u.Id = r.RecordedBy
    WHERE r.AdmissionId = @AdmissionId ORDER BY r.AssessedAt DESC;

    -- 7 care plan
    SELECT c.PlanId, c.Problem, c.Goal, c.Interventions, c.Status, c.Evaluation, c.CreatedDate, c.ClosedAt,
           ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), N''), u.Username) AS CreatedByName
    FROM dbo.IpdCarePlan c LEFT JOIN dbo.Users u ON u.Id = c.CreatedBy
    WHERE c.AdmissionId = @AdmissionId AND c.Status <> 'STRUCK'
    ORDER BY CASE c.Status WHEN 'ACTIVE' THEN 0 ELSE 1 END, c.CreatedDate DESC;

    -- 8 handovers (latest 20)
    SELECT TOP (20) h.HandoverId, h.HandoverAt, h.Shift, h.Situation, h.Background, h.AssessmentText, h.Recommendation, h.ReceivedAt,
           ISNULL(NULLIF(LTRIM(RTRIM(g.FullName)), N''), g.Username) AS GivenByName, ISNULL(NULLIF(LTRIM(RTRIM(r.FullName)), N''), r.Username) AS ReceivedByName, h.GivenBy
    FROM dbo.IpdHandover h LEFT JOIN dbo.Users g ON g.Id = h.GivenBy LEFT JOIN dbo.Users r ON r.Id = h.ReceivedBy
    WHERE h.AdmissionId = @AdmissionId AND h.Status = 'ACTIVE' ORDER BY h.HandoverAt DESC;

    -- 9 incidents
    SELECT i.IncidentId, i.IncidentType, i.Severity, i.OccurredAt, i.Location, i.Description, i.ImmediateAction, i.DoctorInformed, i.Status, i.ClosedAt, i.Closure,
           ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), N''), u.Username) AS ReportedByName
    FROM dbo.IpdIncident i LEFT JOIN dbo.Users u ON u.Id = i.ReportedBy
    WHERE i.AdmissionId = @AdmissionId ORDER BY i.OccurredAt DESC;

    -- 10 active doctor instructions for the nurse (diet, nursing, services) with acknowledgement
    SELECT o.OrderId, o.OrderType, o.Priority, o.DietType, o.Details, o.ServiceName, o.Qty, o.OrderedAt, o.AckAt, o.Source, o.CountersignedAt, o.CountersignSkippedAt, d.FullName AS DoctorName
    FROM dbo.IpdOrder o LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = o.DoctorId
    WHERE o.AdmissionId = @AdmissionId AND o.Status = 'ACTIVE' AND o.OrderType IN ('DIET', 'NURSING', 'SERVICE')
    ORDER BY CASE o.Priority WHEN 'STAT' THEN 0 WHEN 'URGENT' THEN 1 ELSE 2 END, o.OrderedAt DESC;
END;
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
           (SELECT COUNT(*) FROM dbo.IpdOrder o WHERE o.AdmissionId = x.AdmissionId AND o.Source <> 'DIRECT' AND o.CountersignedAt IS NULL AND o.CountersignSkippedAt IS NULL AND o.Status <> 'CANCELLED') AS ToCountersign,
           (SELECT COUNT(*) FROM dbo.IpdOrder o WHERE o.AdmissionId = x.AdmissionId AND o.Source <> 'DIRECT' AND o.CountersignedAt IS NULL AND o.CountersignSkippedAt IS NULL AND o.Status <> 'CANCELLED' AND o.CountersignDueAt < @now) AS CountersignOverdue,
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

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdWorkflow_Get @CompanyId INT, @BranchId INT, @AdmissionId INT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @s TABLE (Seq INT NOT NULL, Stage VARCHAR(12) NOT NULL, StepKey VARCHAR(24) NOT NULL, Title NVARCHAR(150) NOT NULL, State VARCHAR(6) NOT NULL,
                      Detail NVARCHAR(400) NULL, DoneAt DATETIME NULL, Amount DECIMAL(18,2) NULL, Tab VARCHAR(20) NULL, Controls VARCHAR(200) NULL);
    DECLARE @status VARCHAR(20), @open BIT, @admAt DATETIME, @patient INT;
    SELECT @status = Status, @open = IsOpen, @admAt = AdmissionAt, @patient = PatientId
    FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId;
    IF @status IS NULL OR @status = 'CANCELLED' BEGIN SELECT * FROM @s; RETURN; END

    DECLARE @needAdvice BIT, @allergyReq BIT, @consentReq BIT;
    SELECT @needAdvice = FinalBillNeedsAdvice, @allergyReq = AllergyStatusRequired FROM dbo.fn_Ipd_GapSettings(@BranchId);
    SET @consentReq = ISNULL((SELECT TOP 1 IpdConsentRequired FROM dbo.HospitalSettings WHERE BranchID = @BranchId ORDER BY Id DESC), 0);

    -- the discharge state, read once
    DECLARE @dis INT, @dtype VARCHAR(12), @dstat VARCHAR(12), @advAt DATETIME, @gpAt DATETIME, @bill INT, @billAt DATETIME, @bal DECIMAL(18,2),
            @sumAt DATETIME, @lama INT, @death INT, @readyAt DATETIME, @stale INT, @staleChk BIT, @ot INT;
    SELECT @dis = DischargeId, @dtype = DischargeType, @dstat = DischargeStatus, @advAt = AdvisedAt, @gpAt = GatePassAt, @bill = BillId, @billAt = BillAt,
           @bal = ISNULL(PatientBalance, 0), @sumAt = SummarySignedAt, @lama = LamaId, @death = DeathId, @readyAt = BedReadyAt,
           @stale = StaleBillDays, @staleChk = StaleBillCheck, @ot = OpenOt
    FROM dbo.fn_Ipd_DischargeState(@AdmissionId);
    DECLARE @advised BIT = CASE WHEN @dstat IN ('ADVISED', 'DISCHARGED') THEN 1 ELSE 0 END,
            @gone BIT = CASE WHEN @status = 'DISCHARGED' THEN 1 ELSE 0 END;
    DECLARE @todo VARCHAR(6) = CASE WHEN @open = 1 THEN 'TODO' ELSE 'MISS' END;

    -- the record gaps (same list as the summary sign and the nursing clearance check), read once
    DECLARE @g TABLE (Sort INT, Owner VARCHAR(10), Message NVARCHAR(300));
    INSERT @g SELECT Sort, Owner, Message FROM dbo.fn_Ipd_RecordGaps(@AdmissionId);
    DECLARE @docGaps INT = (SELECT COUNT(*) FROM @g WHERE Owner = 'DOCTOR'), @nurGaps INT = (SELECT COUNT(*) FROM @g WHERE Owner = 'NURSING');

    -- ── Admission ──
    INSERT @s VALUES (10, 'ADMISSION', 'ADMIT', N'Admitted', 'DONE', NULL, @admAt, NULL, 'overview', NULL);
    DECLARE @consAt DATETIME, @consOk BIT = 0;
    SELECT TOP 1 @consAt = ISNULL(SignedAt, CreatedDate), @consOk = 1 FROM dbo.IpdAdmissionConsent
    WHERE AdmissionId = @AdmissionId AND OtBookingId IS NULL AND ConsentType = N'General Admission Consent' ORDER BY AdmissionConsentId;
    IF @consentReq = 1 OR @consOk = 1
        INSERT @s VALUES (20, 'ADMISSION', 'CONSENT', N'General consent signed', CASE WHEN @consOk = 1 THEN 'DONE' ELSE @todo END,
                          CASE WHEN @consOk = 0 THEN N'Required at admission (Hospital Settings > IPD).' END, @consAt, NULL, 'documents', 'CONSENT');
    DECLARE @allergyOk BIT = ISNULL((SELECT TOP 1 Recorded FROM dbo.fn_Ipd_AllergyStatus(@patient)), 0);
    IF @allergyReq = 1 OR @allergyOk = 1
        INSERT @s VALUES (30, 'ADMISSION', 'ALLERGY', N'Allergy status recorded', CASE WHEN @allergyOk = 1 THEN 'DONE' ELSE @todo END,
                          CASE WHEN @allergyOk = 0 THEN N'Needed before the first medicine order: banner > Allergies ("No known allergies" if none).' END, NULL, NULL, 'overview', 'ALLERGY');

    -- ── Care record ──
    INSERT @s VALUES (110, 'CARE', 'DOC_ASSESS', N'Doctor''s initial assessment signed', CASE WHEN EXISTS (SELECT 1 FROM @g WHERE Sort = 10) THEN @todo ELSE 'DONE' END, NULL,
                      (SELECT MAX(SignedAt) FROM dbo.IpdAssessment WHERE AdmissionId = @AdmissionId AND Kind = 'DOCTOR' AND Status = 'SIGNED'), NULL, 'clinical', 'CLIN_ASSESS,CLIN_ASSESS_ONBEHALF');
    INSERT @s VALUES (120, 'CARE', 'NURS_ASSESS', N'Nursing initial assessment signed', CASE WHEN EXISTS (SELECT 1 FROM @g WHERE Sort = 110) THEN @todo ELSE 'DONE' END, NULL,
                      (SELECT MAX(SignedAt) FROM dbo.IpdAssessment WHERE AdmissionId = @AdmissionId AND Kind = 'NURSING' AND Status = 'SIGNED'), NULL, 'nursing', 'NURS_ASSESS');
    INSERT @s VALUES (130, 'CARE', 'MED_RECON', N'Admission medication reconciliation', CASE WHEN EXISTS (SELECT 1 FROM @g WHERE Sort = 40) THEN @todo ELSE 'DONE' END, NULL,
                      (SELECT MAX(DoneAt) FROM dbo.IpdMedRecon WHERE AdmissionId = @AdmissionId AND Stage = 'ADMISSION' AND Status = 'ACTIVE'), NULL, 'clinical', 'MED_RECON');
    -- the other record items appear only while something is open
    INSERT @s SELECT m.Seq, 'CARE', m.StepKey, m.Title, @todo, g.Message, NULL, NULL, m.Tab, m.Controls
    FROM @g g
    JOIN (VALUES (20, 140, 'COUNTERSIGN', N'Verbal / telephone orders countersigned', 'clinical', 'CLIN_COUNTERSIGN'),
                 (30, 150, 'DRAFT_NOTES', N'Draft progress notes signed', 'clinical', 'CLIN_NOTE'),
                 (50, 160, 'ESCALATION', N'Escalations acknowledged by the doctor', 'clinical', 'ESCALATION_ACK'),
                 (120, 170, 'INFUSION', N'Running infusions stopped', 'icu', 'ICU_CHART'),
                 (130, 180, 'RESTRAINT', N'Restraint released', 'nursing', 'RESTRAINT'),
                 (140, 190, 'TRANSFUSION', N'Blood transfusion completed', 'nursing', 'TRANSFUSION')) m (Sort, Seq, StepKey, Title, Tab, Controls) ON m.Sort = g.Sort;

    -- ── Discharge ──
    INSERT @s VALUES (210, 'DISCHARGE', 'ADVICE', N'Discharge advised', CASE WHEN @advised = 1 THEN 'DONE' ELSE @todo END,
                      CASE WHEN @advised = 1 THEN @dtype END, @advAt, NULL, 'discharge', 'DISCHARGE_ADVISE');
    IF @advised = 1
        INSERT @s SELECT 220 + CASE c.Dept WHEN 'PHARMACY' THEN 0 WHEN 'LAB' THEN 1 WHEN 'NURSING' THEN 2 ELSE 3 END, 'DISCHARGE', 'CLEAR_' + c.Dept,
               CASE c.Dept WHEN 'PHARMACY' THEN N'Pharmacy clearance' WHEN 'LAB' THEN N'LAB / Radiology clearance' WHEN 'NURSING' THEN N'Nursing clearance' ELSE N'TPA / insurance clearance' END,
               CASE WHEN c.Status = 'PENDING' THEN @todo ELSE 'DONE' END,
               CASE WHEN c.Status = 'PENDING' AND c.Dept = 'NURSING' AND @nurGaps > 0 THEN CONCAT(N'First complete the nursing record: ', @nurGaps, N' item(s) in Care record.') END,
               c.ClearedAt, NULL, 'discharge', 'CLEAR_' + c.Dept
        FROM dbo.IpdDischargeClearance c WHERE c.DischargeId = @dis AND c.Status IN ('PENDING', 'CLEARED');
    ELSE
        INSERT @s VALUES (220, 'DISCHARGE', 'CLEARANCES', N'Department clearances', CASE WHEN @open = 1 THEN 'WAIT' ELSE 'MISS' END, N'After the discharge advice.', NULL, NULL, 'discharge', NULL);
    IF @advised = 0
        INSERT @s VALUES (260, 'DISCHARGE', 'SUMMARY', N'Discharge summary signed', CASE WHEN @open = 1 THEN 'WAIT' ELSE 'MISS' END, N'After the discharge advice.', NULL, NULL, 'discharge', NULL);
    ELSE IF @dtype IN ('LAMA', 'DAMA')
        INSERT @s VALUES (260, 'DISCHARGE', 'LAMA', N'LAMA / DAMA form recorded', CASE WHEN @lama IS NOT NULL THEN 'DONE' ELSE @todo END, NULL,
                          (SELECT RecordedAt FROM dbo.IpdLamaRecord WHERE LamaId = @lama), NULL, 'discharge', 'DISCHARGE_LAMA');
    ELSE IF @dtype IN ('NORMAL', 'TRANSFER', 'DEATH')
        INSERT @s VALUES (260, 'DISCHARGE', 'SUMMARY', N'Discharge summary signed by the consultant', CASE WHEN @sumAt IS NOT NULL THEN 'DONE' ELSE @todo END,
                          CASE WHEN @sumAt IS NULL AND @docGaps > 0 THEN CONCAT(N'First complete the doctor''s record: ', @docGaps, N' item(s) in Care record.') END,
                          @sumAt, NULL, 'discharge', 'DISCHARGE_SUMMARY,DISCHARGE_SUMMARY_SIGN,DISCHARGE_SUMMARY_ONBEHALF');
    IF @advised = 1 AND @dtype = 'DEATH'
        INSERT @s VALUES (265, 'DISCHARGE', 'DEATH', N'Death recorded (cause, certifying doctor)', CASE WHEN @death IS NOT NULL THEN 'DONE' ELSE @todo END, NULL,
                          (SELECT CreatedDate FROM dbo.IpdDeathRecord WHERE DeathId = @death), NULL, 'discharge', 'DEATH_RECORD');

    -- ── Billing ──
    INSERT @s VALUES (310, 'BILLING', 'FINAL_BILL', N'Final bill made',
        CASE WHEN @gone = 1 THEN 'DONE'
             WHEN @bill IS NOT NULL AND @open = 1 AND @staleChk = 1 AND @stale > 0 THEN 'TODO'
             WHEN @bill IS NOT NULL THEN 'DONE'
             WHEN @open = 0 THEN 'MISS'
             WHEN @needAdvice = 1 AND @advised = 0 THEN 'WAIT' ELSE 'TODO' END,
        CASE WHEN @bill IS NULL AND @open = 1 AND @needAdvice = 1 AND @advised = 0 THEN N'After the discharge advice (Hospital Settings > IPD). During the stay, print an interim bill.'
             WHEN @bill IS NOT NULL AND @open = 1 AND @staleChk = 1 AND @stale > 0 THEN CONCAT(@stale, N' bed day(s) ran after the bill time: cancel the bill and bill up to now.') END,
        @billAt, NULL, 'billing', CASE WHEN @bill IS NOT NULL THEN 'BILL_CANCEL,FINAL_BILL' ELSE 'FINAL_BILL' END);
    INSERT @s VALUES (320, 'BILLING', 'SETTLE', N'Patient share settled',
        CASE WHEN @gone = 1 THEN 'DONE' WHEN @bill IS NULL THEN CASE WHEN @open = 1 THEN 'WAIT' ELSE 'MISS' END WHEN ABS(@bal) <= 0.5 THEN 'DONE' ELSE 'TODO' END,
        CASE WHEN @gone = 1 AND (SELECT IsCreditDischarge FROM dbo.IpdDischarge WHERE DischargeId = @dis) = 1 THEN N'Credit discharge'
             WHEN @gone = 0 AND @bill IS NOT NULL AND @bal > 0.5 THEN N'Balance due: collect it, or make a credit discharge at the gate pass.'
             WHEN @gone = 0 AND @bill IS NOT NULL AND @bal < -0.5 THEN N'Excess advance held: refund it before the gate pass.'
             WHEN @bill IS NULL AND @open = 1 THEN N'After the final bill.' END,
        NULL, CASE WHEN @gone = 0 AND @bill IS NOT NULL AND ABS(@bal) > 0.5 THEN ABS(@bal) END, 'billing',
        CASE WHEN @bal < -0.5 THEN 'REFUND' ELSE 'ADVANCE,GATEPASS_CREDIT' END);

    -- ── Exit ──  (a balance due does not hold the gate pass: a credit discharge is possible there)
    DECLARE @left INT = (SELECT COUNT(*) FROM @s WHERE State IN ('TODO', 'WAIT') AND Stage IN ('DISCHARGE', 'BILLING') AND NOT (StepKey = 'SETTLE' AND @bal > 0.5));
    INSERT @s VALUES (410, 'EXIT', 'GATEPASS', N'Gate pass issued',
        CASE WHEN @gone = 1 THEN 'DONE' WHEN @open = 0 THEN 'MISS' WHEN @advised = 0 OR @left > 0 OR @ot > 0 THEN 'WAIT' ELSE 'TODO' END,
        CASE WHEN @gone = 0 AND @open = 1 AND @advised = 1 AND (@left > 0 OR @ot > 0)
             THEN CONCAT(N'Waits for ', @left, N' step(s) above', CASE WHEN @ot > 0 THEN N' and the open OT booking' ELSE N'' END, N'.')
             WHEN @gone = 0 AND @open = 1 AND @advised = 0 THEN N'After the discharge steps.' END,
        @gpAt, NULL, 'discharge', 'GATEPASS');
    DECLARE @hkOpen BIT = CASE WHEN EXISTS (SELECT 1 FROM dbo.IpdBedCleaning WHERE AdmissionId = @AdmissionId AND Reason = 'DISCHARGE' AND IsOpen = 1) THEN 1 ELSE 0 END;
    INSERT @s VALUES (420, 'EXIT', 'BED_READY', N'Bed cleaned and ready for the next patient',
        CASE WHEN @gone = 0 THEN CASE WHEN @open = 1 THEN 'WAIT' ELSE 'MISS' END WHEN @hkOpen = 1 THEN 'TODO' ELSE 'DONE' END,
        CASE WHEN @gone = 1 AND @hkOpen = 1 THEN N'The bed is with housekeeping: IPD > Bed Board > Housekeeping > Cleaning done.' WHEN @gone = 0 AND @open = 1 THEN N'After the gate pass.' END,
        CASE WHEN @gone = 1 AND @hkOpen = 0 THEN ISNULL(@readyAt, @gpAt) END, NULL, NULL, 'IPD.BEDBOARD:HOUSEKEEPING');

    -- ── who must do it (2711) ──  a step only certain people can do: Actors names them, ActorIsMe says whether this login is
    -- one of them (NULL = anyone holding the step's controls, or the login is not known). COUNTERSIGN: only the doctor who gave
    -- a verbal / telephone order countersigns it, with the login linked to that doctor (usp_Api_IpdOrder_Action).
    DECLARE @csDocs NVARCHAR(400), @csMine BIT;
    IF EXISTS (SELECT 1 FROM @s WHERE StepKey = 'COUNTERSIGN')
    BEGIN
        DECLARE @me INT = CASE WHEN @UserId IS NOT NULL THEN dbo.fn_Ipd_UserDoctor(@CompanyId, @UserId) END;
        DECLARE @cs TABLE (DoctorId INT PRIMARY KEY);
        INSERT @cs SELECT DISTINCT o.DoctorId FROM dbo.IpdOrder o
        WHERE o.AdmissionId = @AdmissionId AND o.Source IN ('VERBAL', 'TELEPHONE') AND o.CountersignedAt IS NULL AND o.CountersignSkippedAt IS NULL AND o.Status <> 'CANCELLED';
        SELECT @csDocs = LEFT(STRING_AGG(CONVERT(NVARCHAR(MAX), CASE WHEN LTRIM(d.FullName) LIKE N'Dr[ .]%' THEN LTRIM(d.FullName) ELSE N'Dr ' + LTRIM(d.FullName) END), N', ')
                              WITHIN GROUP (ORDER BY d.FullName), 400)
        FROM @cs c JOIN dbo.DoctorMaster d ON d.DoctorId = c.DoctorId;
        SET @csMine = CASE WHEN @UserId IS NULL THEN NULL WHEN @me IS NOT NULL AND EXISTS (SELECT 1 FROM @cs WHERE DoctorId = @me) THEN 1 ELSE 0 END;
    END

    SELECT Seq, Stage, StepKey, Title, State, Detail, DoneAt, Amount, Tab, Controls,
           CASE WHEN StepKey = 'COUNTERSIGN' THEN @csDocs END AS Actors,
           CASE WHEN StepKey = 'COUNTERSIGN' THEN @csMine END AS ActorIsMe,
           CASE WHEN StepKey = 'COUNTERSIGN' AND State = 'TODO' THEN 'CLIN_COUNTERSIGN_SKIP' END AS SkipControl   -- 2712: the control that may skip the step (with a reason)
    FROM @s ORDER BY Seq;
END;
GO

-- ── 3. skip the countersign of one verbal / telephone order, or of every pending one of the admission (@OrderId NULL) ──
--   Needs a reason; recorded on the order (who, when, why) and in the status log. The doctor can still countersign it later.
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdOrder_CountersignSkip
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT = NULL, @OrderId INT = NULL, @Reason NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE();
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
        IF @Reason IS NULL OR LEN(@Reason) < 5 THROW 59291, 'Enter the reason for skipping the countersign (at least 5 characters).', 1;
        IF @OrderId IS NOT NULL
            SELECT @AdmissionId = AdmissionId FROM dbo.IpdOrder WHERE OrderId = @OrderId;
        IF @AdmissionId IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId)
            THROW 59292, 'The order was not found in this branch.', 1;
        DECLARE @admAt DATETIME, @st VARCHAR(20);
        EXEC dbo.usp_Ipd_ClinicalCheck @CompanyId, @BranchId, @AdmissionId, @admAt OUTPUT, @st OUTPUT;
        IF @OrderId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.IpdOrder WITH (UPDLOCK) WHERE OrderId = @OrderId AND Source IN ('VERBAL', 'TELEPHONE')
                                                AND CountersignedAt IS NULL AND CountersignSkippedAt IS NULL AND Status <> 'CANCELLED')
            THROW 59293, 'This order does not wait for a countersign (already countersigned or skipped, cancelled, or not a verbal / telephone order).', 1;
        DECLARE @done TABLE (OrderId INT);
        UPDATE dbo.IpdOrder SET CountersignSkippedAt = @now, CountersignSkippedBy = @UserId, CountersignSkipReason = @Reason
        OUTPUT inserted.OrderId INTO @done
        WHERE AdmissionId = @AdmissionId AND (@OrderId IS NULL OR OrderId = @OrderId) AND Source IN ('VERBAL', 'TELEPHONE')
          AND CountersignedAt IS NULL AND CountersignSkippedAt IS NULL AND Status <> 'CANCELLED';
        DECLARE @n INT = (SELECT COUNT(*) FROM @done);
        IF @n = 0 THROW 59294, 'No verbal / telephone order waits for a countersign.', 1;
        INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
        VALUES (@AdmissionId, 'COUNTERSIGN_SKIP', LEFT(CONCAT(N'Countersign skipped for ', @n, N' verbal / telephone order(s): ', @Reason), 500), @UserId);
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @AdmissionId AS AdmissionId, @n AS Skipped;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- ── 4. IPD Patient page: CLIN_COUNTERSIGN_SKIP (new, not granted to any role) with its endpoint ──
DECLARE @pp INT = (SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.PATIENT' AND CompanyId = 1), @c INT;
IF @pp IS NULL THROW 51500, 'Page IPD.PATIENT is missing (SQLScripts/2424).', 1;
EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @pp, @Control_Code = 'CLIN_COUNTERSIGN_SKIP', @Title = N'Skip the countersign of a verbal / telephone order (with a reason)', @Sort_Order = 170, @Control_ID = @c OUTPUT;
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pp, @Control_ID = @c, @App = 'WEB', @Http_Method = 'POST', @Controller = N'IpdClinical', @Action = N'SkipCountersign', @Source = 'SEED';
GO
UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT 'Script 2712 applied: skip the countersign of a verbal / telephone order with a reason (CLIN_COUNTERSIGN_SKIP).';
GO
