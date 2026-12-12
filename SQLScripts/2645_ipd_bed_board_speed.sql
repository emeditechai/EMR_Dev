-- 2645 IPD: the Bed Board opens fast also on a cold plan cache (2026-12-12).
--   usp_Api_IpdBed_Board worked out the live bill of every occupied bed inside its bed list (fn_Ipd_LiveTotal -> fn_Ipd_BillLines and
--   fn_Ipd_PayerShare with the pre-auth deduction): ~3.2 s to compile, ~0.1 s to run. The Dev SQL Express server drops cached plans
--   within minutes, so users met the compile again and again ("Loading beds..."), and every board read also tried to expire reservations.
--   * usp_Api_IpdBed_Board (from 2575, patched from the live definition): no money in the bed list (compiles in ~0.15 s); reservations are
--     expired only when one is past its hold time (no write on an ordinary read); new columns for the bed tile: DischargeType,
--     PlannedDischargeAt, DischargeAdvisedAt (the open discharge advice). Sets 2-4 unchanged.
--   * usp_Api_IpdBed_BoardMoney (new): bill / advance / balance of the occupied beds, the 2636 way (the live bill once into a temp table;
--     the insurance payer share only when such a stay is in the set). The board draws the beds first and fetches this after them.
--     Same values as before: balance = live bill - payer share - net advance.
--   * IpdBeds/BoardMoney (WEB GET) goes with the Bed Board's VIEW control (no new control, no new grant).
-- Run after 2575 and 2636. Applied on Dev_EMR.
SET NOCOUNT ON;
GO

-- ── the bed board ───────────────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdBed_Board @CompanyId INT, @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    -- 2645: the expiry writes only when a reservation is past its hold time
    IF EXISTS (SELECT 1 FROM dbo.IpdBedReservation WHERE BranchId = @BranchId AND Status = 'ACTIVE' AND ReservedUntil < GETDATE())
        EXEC dbo.usp_Ipd_ExpireReservations @BranchId = @BranchId;
    DECLARE @now DATETIME = GETDATE();
    -- 1 every active bed with its occupant / reservation / cleaning job (2645: the money comes from usp_Api_IpdBed_BoardMoney)
    SELECT b.BedId, b.BedNumber, b.BedCategoryId, bc.CategoryName AS BedCategoryName, r.RoomId, r.RoomNumber, r.RoomType,
           w.WardId, w.WardName, w.WardType, w.Gender AS WardGender, dep.DeptName AS WardDepartment, f.FloorId, f.FloorName, bl.BuildingId, bl.BuildingName,
           CAST(ISNULL(b.IsICU, 0) AS BIT) AS IsIcu, CAST(CASE WHEN b.IsIsolation = 1 OR r.IsIsolation = 1 THEN 1 ELSE 0 END AS BIT) AS IsIsolation,
           CAST(ISNULL(b.IsVentilatorCapable, 0) AS BIT) AS IsVentilator,
           CASE WHEN occ.AdmissionId IS NOT NULL THEN N'Occupied' ELSE b.BedStatus END AS Status,
           lg.Reason AS StatusReason, lg.CreatedDate AS StatusSince,
           occ.AdmissionId, occ.IpNo, occ.PatientId, occ.PatientCode, occ.PatientName, occ.Gender, occ.AgeText, occ.AdmissionAt, occ.OccupiedSince,
           occ.ConsultantName, occ.PayerType, occ.ExpectedDischargeAt, occ.KnownAllergies, occ.IsMlc, occ.AdmStatus, occ.IsolationType, occ.CodeStatus, occ.OpenEscalations,
           occ.DischargeType, occ.PlannedDischargeAt, occ.DischargeAdvisedAt,
           CASE WHEN occ.AdmissionId IS NULL THEN NULL ELSE DATEDIFF(DAY, occ.AdmissionAt, @now) + 1 END AS DayCount,
           res.ReservationId, res.PatientName AS ResPatientName, res.Phone AS ResPhone, res.PatientId AS ResPatientId, res.ExpectedAdmitAt, res.ReservedUntil,
           cl.CleaningTaskId, cl.Status AS CleaningStatus, cl.CleaningType, cl.RequestedAt AS CleaningRequestedAt, cl.StartedAt AS CleaningStartedAt,
           cl.SlaMinutes, cu.FullName AS CleaningStaff, DATEDIFF(MINUTE, cl.RequestedAt, @now) AS CleaningMinutes
    FROM dbo.BedMaster b
    JOIN dbo.RoomMaster r ON r.RoomId = b.RoomId
    JOIN dbo.WardMaster w ON w.WardId = b.WardId
    LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = w.DepartmentId
    LEFT JOIN dbo.FloorMaster f ON f.FloorId = r.FloorId
    LEFT JOIN dbo.BuildingMaster bl ON bl.BuildingId = b.BuildingId
    LEFT JOIN dbo.BedCategoryMaster bc ON bc.BedCategoryId = b.BedCategoryId
    OUTER APPLY (SELECT TOP 1 a.AdmissionId, a.IpNo, a.PatientId, p.PatientCode, a.AdmissionAt, m.FromAt AS OccupiedSince, a.PayerType, a.ExpectedDischargeAt, a.IsMlc, a.Status AS AdmStatus, a.IsolationType, a.CodeStatus,
                        (SELECT COUNT(*) FROM dbo.IpdEscalation e WHERE e.AdmissionId = a.AdmissionId AND e.Status = 'OPEN') AS OpenEscalations,
                        LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.Gender, p.KnownAllergies,
                        dbo.fn_Ipd_AgeText(p.DateOfBirth, CAST(@now AS DATE)) AS AgeText, d.FullName AS ConsultantName,
                        dx.DischargeType, dx.PlannedAt AS PlannedDischargeAt, dx.AdvisedAt AS DischargeAdvisedAt
                 FROM dbo.IpdBedMovement m JOIN dbo.IpdAdmission a ON a.AdmissionId = m.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
                 LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = a.ConsultantDoctorId
                 -- 2645: the open discharge advice (a patient still in the bed has no DISCHARGED row; UX_IpdDischarge_Live)
                 OUTER APPLY (SELECT TOP 1 x.DischargeType, x.PlannedAt, x.AdvisedAt FROM dbo.IpdDischarge x WHERE x.AdmissionId = a.AdmissionId AND x.Status <> 'CANCELLED') dx
                 WHERE m.BedId = b.BedId AND m.ToAt IS NULL) occ
    OUTER APPLY (SELECT TOP 1 Reason, CreatedDate FROM dbo.IpdBedStatusLog WHERE BedId = b.BedId ORDER BY LogId DESC) lg
    OUTER APPLY (SELECT TOP 1 * FROM dbo.IpdBedReservation x WHERE x.BedId = b.BedId AND x.Status = 'ACTIVE') res
    OUTER APPLY (SELECT TOP 1 * FROM dbo.IpdBedCleaning x WHERE x.BedId = b.BedId AND x.IsOpen = 1) cl
    LEFT JOIN dbo.Users cu ON cu.Id = cl.AssignedUserId
    WHERE b.IsActive = 1 AND b.BranchId = @BranchId AND w.IsActive = 1 AND r.IsActive = 1
    ORDER BY bl.BuildingName, f.FloorName, w.WardName, r.RoomNumber, b.BedNumber;
    -- 2 housekeeping staff of the branch (Master > Housekeeping > Staff)
    SELECT DISTINCT u.Id AS UserId, COALESCE(u.FullName, u.Username) AS Name
    FROM dbo.HKStaffMaster s JOIN dbo.Users u ON u.Id = s.Staff_ID AND u.IsActive = 1
    WHERE s.Branch_ID = @BranchId AND s.Status = 1 ORDER BY Name;
    -- 3 reservations of the last 7 days and the coming ones
    SELECT x.ReservationId, x.BedId, b.BedNumber, w.WardName, x.PatientId, x.PatientName, x.Phone, x.ExpectedAdmitAt, x.ReservedUntil, x.Status, x.Remarks,
           x.CloseReason, a.IpNo, d.FullName AS DoctorName, u.FullName AS CreatedByName, x.CreatedDate
    FROM dbo.IpdBedReservation x JOIN dbo.BedMaster b ON b.BedId = x.BedId JOIN dbo.WardMaster w ON w.WardId = b.WardId
    LEFT JOIN dbo.IpdAdmission a ON a.AdmissionId = x.AdmissionId LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = x.DoctorId LEFT JOIN dbo.Users u ON u.Id = x.CreatedBy
    WHERE x.BranchId = @BranchId AND (x.Status = 'ACTIVE' OR x.CreatedDate >= DATEADD(DAY, -7, @now))
    ORDER BY CASE WHEN x.Status = 'ACTIVE' THEN 0 ELSE 1 END, x.ExpectedAdmitAt DESC;
    -- 4 cleaning jobs: open ones and those finished today
    SELECT c.CleaningTaskId, c.BedId, b.BedNumber, w.WardName, r.RoomNumber, c.Reason, c.CleaningType, c.SlaMinutes, c.RequestedAt, c.StartedAt, c.CompletedAt, c.Status,
           u.FullName AS StaffName, cb.FullName AS CompletedByName, DATEDIFF(MINUTE, c.RequestedAt, ISNULL(c.CompletedAt, @now)) AS Minutes,
           CAST(CASE WHEN DATEDIFF(MINUTE, c.RequestedAt, ISNULL(c.CompletedAt, @now)) > c.SlaMinutes THEN 1 ELSE 0 END AS BIT) AS Overdue
    FROM dbo.IpdBedCleaning c JOIN dbo.BedMaster b ON b.BedId = c.BedId JOIN dbo.WardMaster w ON w.WardId = b.WardId JOIN dbo.RoomMaster r ON r.RoomId = b.RoomId
    LEFT JOIN dbo.Users u ON u.Id = c.AssignedUserId LEFT JOIN dbo.Users cb ON cb.Id = c.CompletedBy
    WHERE c.BranchId = @BranchId AND (c.IsOpen = 1 OR c.CompletedAt >= CAST(@now AS DATE))
    ORDER BY c.IsOpen DESC, c.RequestedAt;
END;
GO

-- ── money of the occupied beds (fetched by the board after it has drawn the beds) ──────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdBed_BoardMoney @CompanyId INT, @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE();
    -- a statement on a temp table of the procedure is compiled only when it runs (2636): the bill once, the payer share only when needed
    CREATE TABLE #m (AdmissionId INT PRIMARY KEY, BillNow DECIMAL(18,2) NULL, NetAdvance DECIMAL(18,2) NULL, PayerShare DECIMAL(18,2) NULL,
                     Insured BIT NOT NULL DEFAULT 0);
    INSERT #m (AdmissionId)
    SELECT DISTINCT m.AdmissionId
    FROM dbo.IpdBedMovement m JOIN dbo.BedMaster b ON b.BedId = m.BedId JOIN dbo.IpdAdmission a ON a.AdmissionId = m.AdmissionId
    WHERE m.ToAt IS NULL AND b.BranchId = @BranchId AND b.IsActive = 1 AND a.CompanyId = @CompanyId;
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

-- IpdBeds/BoardMoney goes with the Bed Board's VIEW control (no new control, no new grant)
DECLARE @pg INT = (SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.BEDBOARD' AND CompanyId = 1), @view INT;
IF @pg IS NULL THROW 51510, 'Page IPD.BEDBOARD is missing (SQLScripts/2431).', 1;
SET @view = (SELECT TOP 1 Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @pg AND Control_Code = 'VIEW');
IF @view IS NULL THROW 51511, 'The VIEW control of IPD.BEDBOARD is missing.', 1;
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pg, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdBeds', @Action = N'BoardMoney', @Source = 'SEED';
GO
PRINT 'Script 2645 applied: Bed Board speed (usp_Api_IpdBed_Board without money, usp_Api_IpdBed_BoardMoney, IpdBeds/BoardMoney).';
GO
