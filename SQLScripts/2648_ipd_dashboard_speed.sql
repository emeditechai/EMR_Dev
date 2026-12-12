-- 2648 IPD: the IPD Dashboard opens fast also on a cold plan cache, with more to show (2026-12-12).
--   usp_Api_Ipd_Dashboard worked out the live bill of every patient inside its patient list (fn_Ipd_LiveTotal -> fn_Ipd_BillLines and
--   fn_Ipd_PayerShare): ~4.3 s cold, ~3.7 s on the first warm call, 0.1 s once cached. The Dev SQL Express server drops cached plans
--   within minutes, so users met the slow load again and again. Same cure as the Bed Board (2645):
--   * usp_Api_Ipd_Dashboard (from 2423 / 2541, patched from the live definition): no money in the patient list.
--     Tiles: DischargeAdvised now counts the open discharge advice (IpdDischarge; the admission status DISCHARGE_ADVISED is never set),
--     new DueToday (planned / expected discharge today), BedsReserved, BedsCleaning, BedsBlocked (the old BedsOther split).
--     Wards: new Reserved, Cleaning, Blocked (Other kept = their sum).
--     Patients: new PatientId, ExpectedDischargeAt, DischargeType, PlannedDischargeAt, DischargeAdvisedAt, IsNewToday, KnownAllergies, IsMlc.
--   * usp_Api_Ipd_DashboardMoney (new): bill / advance / balance of the open admissions, the 2645 way (the live bill once into a temp
--     table; the insurance payer share only when such a stay is in the set). Same values as before:
--     balance = live bill - payer share - net advance. The dashboard draws first and fetches this after.
--   * IPD/DashboardMoney (WEB GET) goes with the IPD Dashboard's VIEW control (no new control, no new grant).
-- Run after 2423, 2541 and 2645. Applied on Dev_EMR.
SET NOCOUNT ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_Ipd_Dashboard @CompanyId INT, @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @today DATE = CAST(GETDATE() AS DATE), @now DATETIME = GETDATE();
    DECLARE @tomorrow DATE = DATEADD(DAY, 1, @today);
    -- every active bed of the branch with its state: Occupied > Cleaning > Reserved > Available > Blocked (any other bed status)
    DECLARE @beds TABLE (BedId INT PRIMARY KEY, WardId INT, Occupied BIT, Available BIT, Reserved BIT, Cleaning BIT, Blocked BIT);
    INSERT @beds
    SELECT b.BedId, b.WardId, s.Occ,
           CASE WHEN s.Occ = 0 AND s.Cln = 0 AND s.Res = 0 AND b.BedStatus = 'Available' THEN 1 ELSE 0 END,
           CASE WHEN s.Occ = 0 AND s.Cln = 0 AND s.Res = 1 THEN 1 ELSE 0 END,
           CASE WHEN s.Occ = 0 AND s.Cln = 1 THEN 1 ELSE 0 END,
           CASE WHEN s.Occ = 0 AND s.Cln = 0 AND s.Res = 0 AND b.BedStatus <> 'Available' THEN 1 ELSE 0 END
    FROM dbo.BedMaster b JOIN dbo.WardMaster w ON w.WardId = b.WardId AND w.IsActive = 1
    CROSS APPLY (SELECT CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.IpdBedMovement m WHERE m.BedId = b.BedId AND m.ToAt IS NULL) THEN 1 ELSE 0 END AS BIT) AS Occ,
                        CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.IpdBedCleaning c WHERE c.BedId = b.BedId AND c.IsOpen = 1) THEN 1 ELSE 0 END AS BIT) AS Cln,
                        CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.IpdBedReservation x WHERE x.BedId = b.BedId AND x.Status = 'ACTIVE') THEN 1 ELSE 0 END AS BIT) AS Res) s
    WHERE b.IsActive = 1 AND b.BranchId = @BranchId;

    -- the open admissions with their open discharge advice
    DECLARE @adm TABLE (AdmissionId INT PRIMARY KEY, AdvisedAt DATETIME NULL, PlannedAt DATETIME NULL, DischargeType NVARCHAR(40) NULL, ExpectedAt DATETIME NULL);
    INSERT @adm
    SELECT a.AdmissionId, dx.AdvisedAt, dx.PlannedAt, dx.DischargeType, a.ExpectedDischargeAt
    FROM dbo.IpdAdmission a
    OUTER APPLY (SELECT TOP 1 x.AdvisedAt, x.PlannedAt, x.DischargeType FROM dbo.IpdDischarge x WHERE x.AdmissionId = a.AdmissionId AND x.Status <> 'CANCELLED') dx
    WHERE a.BranchId = @BranchId AND a.CompanyId = @CompanyId AND a.IsOpen = 1;

    -- 1 tiles
    SELECT (SELECT COUNT(*) FROM @adm) AS InPatients,
           (SELECT COUNT(*) FROM dbo.IpdAdmission WHERE BranchId = @BranchId AND CompanyId = @CompanyId AND Status <> 'CANCELLED' AND AdmissionAt >= @today) AS AdmittedToday,
           (SELECT COUNT(*) FROM dbo.IpdAdmission WHERE BranchId = @BranchId AND CompanyId = @CompanyId AND Status = 'DISCHARGED' AND DischargeAt >= @today) AS DischargedToday,
           (SELECT COUNT(*) FROM @adm WHERE AdvisedAt IS NOT NULL) AS DischargeAdvised,
           (SELECT COUNT(*) FROM @adm WHERE COALESCE(PlannedAt, ExpectedAt) >= @today AND COALESCE(PlannedAt, ExpectedAt) < @tomorrow) AS DueToday,
           (SELECT COUNT(*) FROM @beds) AS BedsTotal, (SELECT COUNT(*) FROM @beds WHERE Occupied = 1) AS BedsOccupied,
           (SELECT COUNT(*) FROM @beds WHERE Available = 1) AS BedsAvailable, (SELECT COUNT(*) FROM @beds WHERE Occupied = 0 AND Available = 0) AS BedsOther,
           (SELECT COUNT(*) FROM @beds WHERE Reserved = 1) AS BedsReserved, (SELECT COUNT(*) FROM @beds WHERE Cleaning = 1) AS BedsCleaning,
           (SELECT COUNT(*) FROM @beds WHERE Blocked = 1) AS BedsBlocked,
           (SELECT ISNULL(SUM(v.Amount), 0) FROM dbo.IpdAdvance v JOIN dbo.IpdAdmission a ON a.AdmissionId = v.AdmissionId
             WHERE a.BranchId = @BranchId AND v.IsActive = 1 AND v.Kind = 'ADVANCE' AND v.CreatedDate >= @today) AS AdvanceToday,
           (SELECT ISNULL(SUM(v.Amount), 0) FROM dbo.IpdAdvance v JOIN dbo.IpdAdmission a ON a.AdmissionId = v.AdmissionId
             WHERE a.BranchId = @BranchId AND v.IsActive = 1 AND v.Kind = 'REFUND' AND v.CreatedDate >= @today) AS RefundToday;

    -- 2 ward occupancy
    SELECT w.WardId, w.WardName, w.WardType, COUNT(b.BedId) AS Total, ISNULL(SUM(CAST(b.Occupied AS INT)), 0) AS Occupied,
           ISNULL(SUM(CAST(b.Available AS INT)), 0) AS Available, ISNULL(SUM(CAST(b.Reserved AS INT)), 0) AS Reserved,
           ISNULL(SUM(CAST(b.Cleaning AS INT)), 0) AS Cleaning, ISNULL(SUM(CAST(b.Blocked AS INT)), 0) AS Blocked,
           COUNT(b.BedId) - ISNULL(SUM(CAST(b.Occupied AS INT)), 0) - ISNULL(SUM(CAST(b.Available AS INT)), 0) AS Other
    FROM dbo.WardMaster w JOIN @beds b ON b.WardId = w.WardId
    GROUP BY w.WardId, w.WardName, w.WardType ORDER BY w.WardName;

    -- 3 patients in the hospital now (2648: the money comes from usp_Api_Ipd_DashboardMoney)
    SELECT TOP 300 a.AdmissionId, a.IpNo, a.AdmissionAt, a.PayerType, a.Status, a.PatientId, p.PatientCode,
           LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.Gender,
           dbo.fn_Ipd_AgeText(p.DateOfBirth, @today) AS AgeText, b.BedNumber, r.RoomNumber, w.WardName, d.FullName AS ConsultantDoctorName,
           DATEDIFF(DAY, a.AdmissionAt, @now) + 1 AS DayCount, a.ExpectedDischargeAt, x.DischargeType, x.PlannedAt AS PlannedDischargeAt,
           x.AdvisedAt AS DischargeAdvisedAt, CAST(CASE WHEN a.AdmissionAt >= @today THEN 1 ELSE 0 END AS BIT) AS IsNewToday,
           p.KnownAllergies, CAST(ISNULL(a.IsMlc, 0) AS BIT) AS IsMlc
    FROM @adm x
    JOIN dbo.IpdAdmission a ON a.AdmissionId = x.AdmissionId
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
    LEFT JOIN dbo.RoomMaster r ON r.RoomId = b.RoomId
    LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = a.ConsultantDoctorId
    ORDER BY w.WardName, b.BedNumber;
END;
GO

-- ── money of the open admissions (fetched by the dashboard after it has drawn) ──────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_Ipd_DashboardMoney @CompanyId INT, @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE();
    -- a statement on a temp table of the procedure is compiled only when it runs (2636): the bill once, the payer share only when needed
    CREATE TABLE #m (AdmissionId INT PRIMARY KEY, BillNow DECIMAL(18,2) NULL, NetAdvance DECIMAL(18,2) NULL, PayerShare DECIMAL(18,2) NULL,
                     Insured BIT NOT NULL DEFAULT 0);
    INSERT #m (AdmissionId)
    SELECT TOP 300 a.AdmissionId FROM dbo.IpdAdmission a
    WHERE a.BranchId = @BranchId AND a.CompanyId = @CompanyId AND a.IsOpen = 1;
    IF NOT EXISTS (SELECT 1 FROM #m)
    BEGIN
        SELECT CAST(NULL AS INT) AS AdmissionId, CAST(NULL AS DECIMAL(18,2)) AS BillNow, CAST(NULL AS DECIMAL(18,2)) AS NetAdvance,
               CAST(NULL AS DECIMAL(18,2)) AS PayerShare, CAST(NULL AS DECIMAL(18,2)) AS BalanceDue WHERE 1 = 0;
        RETURN;
    END
    UPDATE m SET BillNow = lt.Net FROM #m m OUTER APPLY (SELECT Net FROM dbo.fn_Ipd_LiveTotal(m.AdmissionId, @now)) lt;
    UPDATE m SET NetAdvance = mo.NetAdvance,
                 PayerShare = CAST(ISNULL(CASE WHEN bl.BillId IS NOT NULL THEN bl.PayerShare - bl.PayerToPatient END, 0) AS DECIMAL(18,2)),   -- = fn_Ipd_PayerShare unless Insured
                 Insured = CASE WHEN a.PayerType = 'INSURANCE' AND a.BillId IS NULL THEN 1 ELSE 0 END
    FROM #m m JOIN dbo.IpdAdmission a ON a.AdmissionId = m.AdmissionId CROSS APPLY dbo.fn_Ipd_Money(m.AdmissionId) mo
    LEFT JOIN dbo.IpdBill bl ON bl.BillId = a.BillId AND bl.Status = 'FINAL';
    IF EXISTS (SELECT 1 FROM #m WHERE Insured = 1)
        UPDATE m SET PayerShare = ps.PayerShare FROM #m m CROSS APPLY dbo.fn_Ipd_PayerShare(m.AdmissionId, m.BillNow) ps WHERE m.Insured = 1;
    SELECT AdmissionId, BillNow, NetAdvance, PayerShare,
           CAST(ISNULL(BillNow, 0) - ISNULL(PayerShare, 0) - ISNULL(NetAdvance, 0) AS DECIMAL(18,2)) AS BalanceDue
    FROM #m;
END;
GO

-- IPD/DashboardMoney goes with the IPD Dashboard's VIEW control (no new control, no new grant)
DECLARE @pg INT = (SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.INDEX' AND CompanyId = 1), @view INT;
IF @pg IS NULL THROW 51520, 'Page IPD.INDEX is missing.', 1;
SET @view = (SELECT TOP 1 Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @pg AND Control_Code = 'VIEW');
IF @view IS NULL THROW 51521, 'The VIEW control of IPD.INDEX is missing.', 1;
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pg, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IPD', @Action = N'DashboardMoney', @Source = 'SEED';
GO
PRINT 'Script 2648 applied: IPD Dashboard speed (usp_Api_Ipd_Dashboard without money, usp_Api_Ipd_DashboardMoney, IPD/DashboardMoney).';
GO
