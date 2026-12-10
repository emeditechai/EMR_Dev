-- 2629 IPD > Nursing Station: View of a doctor's-prescription alert (2026-12-10). Each alert of the station gets a View button that
-- opens a popup: the patient (bed, ward, IP no, allergies), the doctor's visit, who sent it and when, the doctor's advice and every
-- item of the visit's prescription with its live status, the items sent with this alert first. Unseen alerts blink yellow (ipd.css).
--   fn_Ipd_VisitRxItems           items of the visit prescriptions of an admission with their live status (was inline in
--                                 usp_Api_IpdVisitRx_Data, 2627; that procedure now reads it)
--   usp_Api_IpdWardAlert_Detail   one alert + its prescription items
-- Run after 2627. Applied on Dev_EMR.
SET NOCOUNT ON;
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
                     CONCAT_WS(N' · ', CASE WHEN o.Source <> 'DIRECT' AND o.CountersignedAt IS NULL AND o.Status <> 'CANCELLED' THEN N'verbal order, to countersign' END,
                            CASE WHEN i.Kind = 'SERVICE' AND o.DoneAt IS NOT NULL THEN N'done and charged' END,
                            CASE WHEN i.Kind = 'MED' AND o.IndentId IS NOT NULL THEN N'indent sent to the pharmacy' END,
                            CASE WHEN o.Status IN ('STOPPED', 'CANCELLED') AND o.StopReason IS NOT NULL THEN o.StopReason END)
                WHEN i.Kind IN ('LAB', 'RAD') THEN CONCAT(lb.Active, N' test(s) · bill ', lo.BillNo, CASE WHEN lb.Reported > 0 THEN CONCAT(N' · ', lb.Reported, N' reported') END)
                WHEN i.Kind = 'CONSULT' THEN cd.FullName
                WHEN i.Kind = 'TRANSFER' THEN CASE WHEN tdn.MovementId IS NOT NULL THEN CONCAT(N'moved to ', tdn.WardName, N' · ', tdn.BedNumber) WHEN tr.Status = 'CANCELLED' THEN tr.CancelReason END END AS StatusNote
    FROM dbo.IpdVisitRxItem i
    JOIN dbo.IpdVisitRx x ON x.RxId = i.RxId
    LEFT JOIN dbo.Users u ON u.Id = i.CreatedBy
    OUTER APPLY (SELECT oo.Status, oo.Source, oo.CountersignedAt, oo.DoneAt, oo.IndentId, oo.StopReason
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

-- ── the prescriptions of the visits of an admission (2627; items from dbo.fn_Ipd_VisitRxItems since 2629) ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdVisitRx_Data @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId) RETURN;
    -- 1 prescriptions
    SELECT x.RxId, x.ChargeId, x.DoctorId, d.FullName AS DoctorName, x.VisitAt, x.VisitType, x.Advice, x.ModifiedAt,
           (SELECT COUNT(*) FROM dbo.IpdVisitRxItem i WHERE i.RxId = x.RxId) AS Items
    FROM dbo.IpdVisitRx x LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = x.DoctorId
    WHERE x.AdmissionId = @AdmissionId ORDER BY x.VisitAt DESC;
    -- 2 items with their live status (dbo.fn_Ipd_VisitRxItems, 2629)
    SELECT RxItemId, ChargeId, Kind, RefId, Summary, CreatedAt, CreatedByName, Status, StatusNote
    FROM dbo.fn_Ipd_VisitRxItems(@AdmissionId)
    ORDER BY ChargeId, RxItemId;
    -- 3 wards of the branch with free beds (transfer request)
    SELECT w.WardId AS Id, w.WardName AS Name, w.WardType,
           (SELECT COUNT(*) FROM dbo.BedMaster b WHERE b.WardId = w.WardId AND b.IsActive = 1 AND NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission a WHERE a.CurrentBedId = b.BedId AND a.IsOpen = 1)) AS FreeBeds
    FROM dbo.WardMaster w WHERE w.BranchId = @BranchId AND ISNULL(w.IsActive, 1) = 1 ORDER BY w.WardName;
    -- 4 bed categories
    SELECT bc.BedCategoryId AS Id, bc.CategoryName AS Name FROM dbo.BedCategoryMaster bc
    WHERE ISNULL(bc.IsActive, 1) = 1 AND (bc.BranchId = @BranchId OR bc.BranchId IS NULL) AND (bc.CompanyId = @CompanyId OR bc.CompanyId IS NULL) ORDER BY bc.CategoryName;
    -- 5 the doctor's visits of the admission (the visit's doctor and time for the dialog)
    SELECT c.ChargeId, c.RefId AS DoctorId, d.FullName AS DoctorName, c.ChargeAt, c.ItemCode AS VisitType, c.ItemName, c.Status
    FROM dbo.IpdCharge c LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = c.RefId
    WHERE c.AdmissionId = @AdmissionId AND c.Head = 'DOCTOR' ORDER BY c.ChargeAt DESC;
END;
GO

-- ── one ward alert for the Nursing Station's View: the alert, the patient, the doctor's visit and advice (set 1); every item of that
--    visit's prescription with its live status, InAlert = sent with this alert (made after the visit's previous alert) (set 2) ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdWardAlert_Detail @CompanyId INT, @BranchId INT, @AlertId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @adm INT, @rx INT, @at DATETIME, @prev DATETIME;
    SELECT @adm = AdmissionId, @rx = RefId, @at = CreatedAt FROM dbo.IpdWardAlert WHERE AlertId = @AlertId AND CompanyId = @CompanyId AND BranchId = @BranchId;
    IF @adm IS NULL RETURN;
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
