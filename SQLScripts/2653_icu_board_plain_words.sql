/* ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════
   2653 · ICU Board in plain words: warning score (NEWS2) with trends, safety flags, lines & tubes with daily care checks
          (NABH VAP / CLABSI / CAUTI bundles, device-days), fluid in / out.
   - IpdIcuCareCheck: one row per daily care check of a line / tube (Bundle VAP = breathing tube or ventilator,
     CLABSI = central line, CAUTI = urinary catheter). Items = JSON array of the steps that were done.
   - usp_Api_IpdIcu_CareCheck: save a care check (ICU bed, admission open).
   - usp_Api_IpdIcu_Data: lines & tubes can always be recorded (they are never charged: only optional heads of the
     ICU tariff are billed, matched by code); set 9 = care checks of the last 7 days.
   - usp_Api_IpdIcu_Board: per patient NEWS2 (from the ICU flowsheet; on oxygen = FiO2 above 21 or breathing
     support running; alert = GCS 15), the previous reading for trend arrows, allergies, code status, isolation,
     fall / bed-sore risk, lines with days, care checks due today, fluid in / out since 08:00, urine in the last
     6 hours, weight; set 4 = last 24 h readings for the small graphs; set 5 = NABH device-days and care-check
     compliance of the last 30 days.
   Safe to run again.
   ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════════ */
SET NOCOUNT ON;
GO
IF OBJECT_ID('dbo.IpdIcuCareCheck', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.IpdIcuCareCheck (
        CheckId     INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_IpdIcuCareCheck PRIMARY KEY,
        AdmissionId INT NOT NULL,
        Bundle      VARCHAR(10) NOT NULL CONSTRAINT CK_IpdIcuCareCheck_Bundle CHECK (Bundle IN ('VAP', 'CLABSI', 'CAUTI')),
        CheckDate   DATE NOT NULL,
        CheckedAt   DATETIME NOT NULL,
        Items       NVARCHAR(1000) NULL,
        DoneCount   TINYINT NOT NULL,
        TotalCount  TINYINT NOT NULL,
        Remarks     NVARCHAR(300) NULL,
        Status      VARCHAR(10) NOT NULL CONSTRAINT DF_IpdIcuCareCheck_Status DEFAULT ('ACTIVE'),
        CheckedBy   INT NOT NULL,
        CreatedDate DATETIME NOT NULL CONSTRAINT DF_IpdIcuCareCheck_Created DEFAULT (GETDATE())
    );
    CREATE INDEX IX_IpdIcuCareCheck_Adm ON dbo.IpdIcuCareCheck (AdmissionId, CheckDate) INCLUDE (Bundle, DoneCount, TotalCount);
END;
GO

-- ── save a daily care check ─────────────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdIcu_CareCheck
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @Bundle VARCHAR(10), @Items NVARCHAR(1000) = NULL,
    @DoneCount INT, @TotalCount INT, @At DATETIME = NULL, @Remarks NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE(), @id INT;
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        DECLARE @st VARCHAR(20), @open BIT, @bed INT;
        SELECT @st = Status, @open = IsOpen, @bed = CurrentBedId FROM dbo.IpdAdmission WITH (UPDLOCK)
        WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId;
        IF @st IS NULL THROW 57381, 'The admission was not found in this branch.', 1;
        IF @open = 0 OR @st NOT IN ('ADMITTED', 'DISCHARGE_ADVISED', 'BILL_FINAL') THROW 57382, 'Care checks can be recorded only while the patient is admitted.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.BedMaster WHERE BedId = @bed AND IsICU = 1) THROW 57383, 'The patient is not in an ICU bed.', 1;
        IF @Bundle NOT IN ('VAP', 'CLABSI', 'CAUTI') THROW 57384, 'Choose the care check.', 1;
        IF @TotalCount < 1 OR @TotalCount > 20 OR @DoneCount < 0 OR @DoneCount > @TotalCount THROW 57385, 'The steps of the check are not valid.', 1;
        SET @At = ISNULL(@At, @now);
        IF @At > DATEADD(MINUTE, 5, @now) OR @At < DATEADD(DAY, -1, @now) THROW 57386, 'The time must be within the last 24 hours and not in the future.', 1;
        INSERT dbo.IpdIcuCareCheck (AdmissionId, Bundle, CheckDate, CheckedAt, Items, DoneCount, TotalCount, Remarks, CheckedBy)
        VALUES (@AdmissionId, @Bundle, CAST(@At AS DATE), @At, NULLIF(LTRIM(RTRIM(@Items)), N''), @DoneCount, @TotalCount, NULLIF(LTRIM(RTRIM(@Remarks)), N''), @UserId);
        SET @id = CAST(SCOPE_IDENTITY() AS INT);
        INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
        VALUES (@AdmissionId, 'ICU_CARECHECK', LEFT(CONCAT(@Bundle, N' care check ', @DoneCount, N'/', @TotalCount, N' at ', FORMAT(@At, 'dd-MMM HH:mm')), 1000), @UserId);
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @id AS CheckId, @AdmissionId AS AdmissionId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- ── ICU chart data (2653: lines & tubes always offered; set 9 care checks) ──────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdIcu_Data @CompanyId INT, @BranchId INT, @AdmissionId INT, @FromAt DATETIME = NULL, @ToAt DATETIME = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @adm INT, @bed INT, @tc INT, @now DATETIME = GETDATE();
    SELECT @adm = AdmissionId, @bed = CurrentBedId, @tc = TariffCategoryId FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId;
    SET @ToAt = ISNULL(@ToAt, @now); SET @FromAt = ISNULL(@FromAt, DATEADD(HOUR, -24, @ToAt));
    -- 1 state: in an ICU bed now, the ICU tariff and the current stay
    SELECT CAST(ISNULL(b.IsICU, 0) AS BIT) AS InIcuNow, b.BedNumber, w.WardName, it.IcuTariffId, it.IcuName, it.UsedFallback AS TariffFallback,
           (SELECT TOP (1) InAt FROM dbo.fn_Ipd_IcuStays(@adm) WHERE OutAt IS NULL ORDER BY InAt DESC) AS CurrentStayInAt,
           (SELECT MAX(ObservedAt) FROM dbo.IpdIcuObservation WHERE AdmissionId = @adm AND Status = 'ACTIVE') AS LastObservedAt,
           @FromAt AS FromAt, @ToAt AS ToAt
    FROM (SELECT 1 AS x) one
    LEFT JOIN dbo.BedMaster b ON b.BedId = @bed
    LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    OUTER APPLY (SELECT x.IcuTariffId, x.IcuName, x.UsedFallback FROM dbo.fn_Ipd_IcuTariff(@BranchId, b.WardId, @tc, CAST(@now AS DATE)) x WHERE ISNULL(b.IsICU, 0) = 1) it
    WHERE @adm IS NOT NULL;
    -- 2 ICU stays
    SELECT StayNo, InAt, OutAt, PrevOutAt, HoursSincePrev, IsReturn48h, Hours FROM dbo.fn_Ipd_IcuStays(@adm) ORDER BY StayNo;
    -- 3 observations of the window (struck ones too, marked)
    SELECT o.*, u.FullName AS RecordedByName, us.FullName AS StruckByName
    FROM dbo.IpdIcuObservation o LEFT JOIN dbo.Users u ON u.Id = o.RecordedBy LEFT JOIN dbo.Users us ON us.Id = o.StruckBy
    WHERE o.AdmissionId = @adm AND o.ObservedAt >= @FromAt AND o.ObservedAt <= @ToAt
    ORDER BY o.ObservedAt, o.ObservationId;
    -- 4 infusions running in the window or started in it
    SELECT i.InfusionId, i.Drug, i.Concentration, i.RateMlHr, i.Dose, i.Route, i.StartAt, i.StopAt, i.Status, i.StopReason, i.Remarks, u.FullName AS CreatedByName
    FROM dbo.IpdIcuInfusion i LEFT JOIN dbo.Users u ON u.Id = i.CreatedBy
    WHERE i.AdmissionId = @adm AND i.Status <> 'STRUCK' AND i.StartAt <= @ToAt AND (i.StopAt IS NULL OR i.StopAt >= @FromAt)
    ORDER BY CASE i.Status WHEN 'RUNNING' THEN 0 ELSE 1 END, i.StartAt DESC;
    -- 5 infusion events
    SELECT e.EventId, e.InfusionId, e.EventType, e.RateMlHr, e.Dose, e.EventAt, e.Remarks, u.FullName AS CreatedByName
    FROM dbo.IpdIcuInfusionEvent e JOIN dbo.IpdIcuInfusion i ON i.InfusionId = e.InfusionId LEFT JOIN dbo.Users u ON u.Id = e.CreatedBy
    WHERE i.AdmissionId = @adm ORDER BY e.EventAt, e.EventId;
    -- 6 device use (all of the admission)
    SELECT d.DeviceId, d.HeadCode, d.HeadName, d.StartAt, d.StopAt, d.Status, d.Remarks, d.StruckReason,
           DATEDIFF(MINUTE, d.StartAt, ISNULL(d.StopAt, @now)) / 60.0 AS Hours, u.FullName AS CreatedByName
    FROM dbo.IpdIcuDevice d LEFT JOIN dbo.Users u ON u.Id = d.CreatedBy
    WHERE d.AdmissionId = @adm ORDER BY CASE WHEN d.StopAt IS NULL AND d.Status = 'ACTIVE' THEN 0 ELSE 1 END, d.StartAt DESC;
    -- 7 device heads that can be recorded: the optional heads of the patient's ICU tariff, else the common ICU devices
    SELECT DISTINCT dt.RateHeadCode AS Code, dt.RateHeadName AS Name, dt.RateAmount AS Rate, dt.BillingFrequency
    FROM dbo.BedMaster b
    CROSS APPLY dbo.fn_Ipd_IcuTariff(@BranchId, b.WardId, @tc, CAST(@now AS DATE)) it
    JOIN dbo.IcuTariffDetail dt ON dt.IcuTariffId = it.IcuTariffId AND dt.IsMandatory = 0
    WHERE b.BedId = @bed AND ISNULL(b.IsICU, 0) = 1
    UNION
    SELECT v.Code, v.Name, CAST(NULL AS DECIMAL(18,2)), CAST(NULL AS NVARCHAR(50))
    FROM (VALUES (N'VENT', N'Mechanical ventilator'), (N'NIV', N'Non-invasive ventilation (BiPAP / CPAP)'), (N'INF', N'Infusion pump'),
                 (N'SYR', N'Syringe pump'), (N'HFNO', N'High-flow nasal oxygen')) v (Code, Name)
    WHERE NOT EXISTS (SELECT 1 FROM dbo.BedMaster b CROSS APPLY dbo.fn_Ipd_IcuTariff(@BranchId, b.WardId, @tc, CAST(@now AS DATE)) it
                      JOIN dbo.IcuTariffDetail dt ON dt.IcuTariffId = it.IcuTariffId AND dt.IsMandatory = 0 WHERE b.BedId = @bed AND ISNULL(b.IsICU, 0) = 1)
    -- lines & tubes: always offered, never charged (only optional heads of the ICU tariff are billed, matched by code)
    UNION
    SELECT v.Code, v.Name, CAST(NULL AS DECIMAL(18,2)), CAST(N'LINE' AS NVARCHAR(50))
    FROM (VALUES (N'CVC', N'Central line (neck / chest vein)'), (N'ART', N'Arterial line (BP line)'), (N'FOLEY', N'Urinary catheter'),
                 (N'ETT', N'Breathing tube (ET tube)'), (N'TRACH', N'Tracheostomy tube'), (N'RT', N'Feeding tube (Ryle''s tube)')) v (Code, Name)
    WHERE NOT EXISTS (SELECT 1 FROM dbo.BedMaster b CROSS APPLY dbo.fn_Ipd_IcuTariff(@BranchId, b.WardId, @tc, CAST(@now AS DATE)) it
                      JOIN dbo.IcuTariffDetail dt ON dt.IcuTariffId = it.IcuTariffId AND dt.IsMandatory = 0 AND dt.RateHeadCode = v.Code
                      WHERE b.BedId = @bed AND ISNULL(b.IsICU, 0) = 1);
    -- 8 intake / output by 24 h period (08:00 to 08:00) over the last 7 days
    SELECT CAST(DATEADD(HOUR, -8, o.ObservedAt) AS DATE) AS Day, SUM(ISNULL(o.IntakeMl, 0)) AS IntakeMl, SUM(ISNULL(o.UrineMl, 0)) AS UrineMl,
           SUM(ISNULL(o.OtherOutputMl, 0)) AS OtherOutputMl, SUM(ISNULL(o.IntakeMl, 0)) - SUM(ISNULL(o.UrineMl, 0)) - SUM(ISNULL(o.OtherOutputMl, 0)) AS BalanceMl
    FROM dbo.IpdIcuObservation o
    WHERE o.AdmissionId = @adm AND o.Status = 'ACTIVE' AND o.ObservedAt >= DATEADD(DAY, -7, @now)
    GROUP BY CAST(DATEADD(HOUR, -8, o.ObservedAt) AS DATE) ORDER BY 1 DESC;
    -- 9 daily care checks of the lines & tubes, last 7 days (2653)
    SELECT k.CheckId, k.Bundle, k.CheckDate, k.CheckedAt, k.Items, k.DoneCount, k.TotalCount, k.Remarks, u.FullName AS CheckedByName
    FROM dbo.IpdIcuCareCheck k LEFT JOIN dbo.Users u ON u.Id = k.CheckedBy
    WHERE k.AdmissionId = @adm AND k.Status = 'ACTIVE' AND k.CheckDate >= DATEADD(DAY, -7, CAST(@now AS DATE))
    ORDER BY k.CheckedAt DESC, k.CheckId DESC;
END;
GO

-- ── ICU board: every patient in an ICU bed now, and returns within 48 h in the last 30 days ─────────────────────────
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

    -- 1 patients
    SELECT a.AdmissionId, a.IpNo, p.PatientCode,
           LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
           dbo.fn_Ipd_AgeText(p.DateOfBirth, @now) AS AgeText, p.Gender, a.ProvisionalDiagnosis,
           LTRIM(RTRIM(ISNULL(cd.NamePrefix + ' ', '') + cd.FullName)) AS ConsultantName,
           w.WardName, r.RoomNumber, b.BedNumber, it.IcuName,
           st.InAt AS IcuInAt, st.IsReturn48h, DATEDIFF(MINUTE, st.InAt, @now) / 60.0 AS IcuHours,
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
           io.InMl, io.UrineMl, io.OtherMl, u6.Urine6h, wt.WeightKg, @dayStart AS FluidDayStart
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
END;
GO
