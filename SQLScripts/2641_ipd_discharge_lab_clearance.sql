-- ============================================================================================================
-- 2641 IPD Discharge: LAB clearance bound to report completion + faster patient open (2026-12-11)
--   1. usp_Api_IpdDischarge_Clear, LAB: every LAB / radiology test reported -> cleared as usual. Any test not reported
--      (no sample, or the result not entered / approved) -> cleared only with a remark (at least 5 characters) on how the
--      reports will reach the patient; the remark is saved with the count, e.g. "[5 test(s) not reported, 5 without a
--      sample] collected at follow-up". Before, a test without a sample blocked the LAB clearance outright.
--   2. usp_Api_IpdAdmission_Get: the bill lines (fn_Ipd_BillLines) are read once and both the live total and the amount
--      outside a package are summed from them (they were read - and compiled - twice for a package stay). Same results.
--   Both patched from the live definitions; nothing else changed.
-- Run after 2636. Applied on Dev_EMR.
-- ============================================================================================================
SET NOCOUNT ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdDischarge_Clear
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @Dept VARCHAR(10), @Action VARCHAR(6) = 'CLEAR',
    @Checklist NVARCHAR(MAX) = NULL, @Remarks NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE();
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        DECLARE @id INT, @cid INT, @cstatus VARCHAR(10);
        IF NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId)
            THROW 58400, 'The admission was not found in this branch.', 1;
        SELECT @id = DischargeId FROM dbo.IpdDischarge WITH (UPDLOCK) WHERE AdmissionId = @AdmissionId AND Status = 'ADVISED';
        IF @id IS NULL THROW 58420, 'Advise the discharge first.', 1;
        SET @Dept = UPPER(@Dept);
        SELECT @cid = ClearanceId, @cstatus = Status FROM dbo.IpdDischargeClearance WITH (UPDLOCK) WHERE DischargeId = @id AND Dept = @Dept;
        IF @cid IS NULL THROW 58421, 'Unknown clearance.', 1;
        SET @Remarks = NULLIF(LTRIM(RTRIM(@Remarks)), N'');
        IF @Action = 'REOPEN'
        BEGIN
            IF @cstatus = 'PENDING' THROW 58422, 'The clearance is still pending.', 1;
            IF @Remarks IS NULL THROW 58423, 'Enter the reason for reopening.', 1;
            UPDATE dbo.IpdDischargeClearance SET Status = 'PENDING', Remarks = @Remarks, ClearedBy = NULL, ClearedAt = NULL, ModifiedDate = @now WHERE ClearanceId = @cid;
            UPDATE dbo.IpdDischarge SET ClearedAt = NULL WHERE DischargeId = @id;
            INSERT dbo.IpdStatusLog (AdmissionId, Action, FromStatus, ToStatus, Remarks, CreatedBy)
            SELECT @AdmissionId, 'CLEARANCE_REOPEN', Status, Status, CONCAT(@Dept, N' clearance reopened: ', @Remarks), @UserId FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId;
        END
        ELSE
        BEGIN
            IF @cstatus <> 'PENDING' THROW 58424, 'The clearance is already done.', 1;
            DECLARE @st TABLE (OpenIndents INT, LabNotCollected INT, LabPending INT, TpaWaiting VARCHAR(20));
            INSERT @st SELECT OpenIndents, ISNULL(LabNotCollected, 0), ISNULL(LabPending, 0), TpaWaiting FROM dbo.fn_Ipd_DischargeState(@AdmissionId);
            IF @Dept = 'PHARMACY'
            BEGIN
                DECLARE @block BIT = ISNULL((SELECT TOP 1 PharmacyBlockDischargeOnPendingIndent FROM dbo.HospitalSettings WHERE BranchID = @BranchId ORDER BY Id DESC), 1);
                IF (SELECT OpenIndents FROM @st) > 0 AND @block = 1 THROW 58425, 'Medicine indents are still open: issue or cancel them (Medicines tab) before the pharmacy clearance.', 1;
                IF (SELECT OpenIndents FROM @st) > 0 AND @Remarks IS NULL THROW 58426, 'Medicine indents are still open: enter a remark.', 1;
            END
            IF @Dept = 'LAB'
            BEGIN
                -- 2641: bound to report completion - a test not reported (no sample, or result not entered / approved) needs a remark
                DECLARE @labOpen INT = (SELECT LabPending FROM @st), @labNoSample INT = (SELECT LabNotCollected FROM @st);
                IF @labOpen > 0 AND (@Remarks IS NULL OR LEN(@Remarks) < 5)
                BEGIN
                    DECLARE @lm NVARCHAR(600) = CONCAT(@labOpen, N' LAB / radiology test(s) are not reported', CASE WHEN @labNoSample > 0 THEN CONCAT(N' (', @labNoSample, N' without a sample)') ELSE N'' END,
                        N': enter a remark (at least 5 characters) on how the reports will reach the patient, e.g. collected at follow-up, sent on WhatsApp, test not needed.');
                    THROW 58428, @lm, 1;
                END
                IF @labOpen > 0
                    SET @Remarks = LEFT(CONCAT(N'[', @labOpen, N' test(s) not reported', CASE WHEN @labNoSample > 0 THEN CONCAT(N', ', @labNoSample, N' without a sample') ELSE N'' END, N'] ', @Remarks), 500);
            END
            IF @Dept = 'TPA' AND (SELECT TpaWaiting FROM @st) IS NOT NULL
                THROW 58429, 'The pre-authorisation still waits for the TPA: record the TPA''s answer (Insurance / TPA tab) before the TPA clearance.', 1;
            -- 2573 (B8): the nursing part of the record is complete before the nursing clearance
            IF @Dept = 'NURSING'
            BEGIN
                DECLARE @ngap NVARCHAR(300) = (SELECT TOP 1 g.Message FROM dbo.fn_Ipd_RecordGaps(@AdmissionId) g WHERE g.Owner = 'NURSING' ORDER BY g.Sort);
                IF @ngap IS NOT NULL BEGIN SET @ngap = N'Before the nursing clearance: ' + @ngap; THROW 59751, @ngap, 1; END
            END
            IF @Checklist IS NOT NULL AND ISJSON(@Checklist) = 0 THROW 58430, 'The checklist could not be read.', 1;
            IF @Checklist IS NOT NULL AND EXISTS (SELECT 1 FROM OPENJSON(@Checklist) WITH (answer NVARCHAR(10) '$.answer') WHERE ISNULL(answer, N'') NOT IN (N'DONE', N'NA'))
                THROW 58431, 'Answer every item of the checklist (Done or N/A).', 1;
            UPDATE dbo.IpdDischargeClearance SET Status = 'CLEARED', Checklist = @Checklist, Remarks = @Remarks, ClearedBy = @UserId, ClearedAt = @now, ModifiedDate = @now WHERE ClearanceId = @cid;
            IF NOT EXISTS (SELECT 1 FROM dbo.IpdDischargeClearance WHERE DischargeId = @id AND Status = 'PENDING')
                UPDATE dbo.IpdDischarge SET ClearedAt = @now WHERE DischargeId = @id;
            INSERT dbo.IpdStatusLog (AdmissionId, Action, FromStatus, ToStatus, Remarks, CreatedBy)
            SELECT @AdmissionId, 'CLEARANCE', Status, Status, CONCAT(@Dept, N' clearance done', CASE WHEN @Remarks IS NOT NULL THEN N': ' + @Remarks ELSE N'' END), @UserId
            FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId;
        END
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdAdmission_Get @CompanyId INT, @AdmissionId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE();
    -- 2636: the money first, into #mny. The live bill is read once (it was read three times: bill, payer share, outside the
    -- package); the payer share of an insurance stay with no final bill and the amount outside a package are worked out only
    -- for such a stay - a statement on a temp table of the procedure is compiled only when it runs, which keeps the first open
    -- of a patient fast when the server has dropped the cached plan.
    CREATE TABLE #mny (AdmissionId INT PRIMARY KEY, Net DECIMAL(18,2) NULL, Days BIGINT NULL, NoTariff BIT NULL, PayerShare DECIMAL(18,2) NULL,
                       Approved DECIMAL(18,2) NULL, Insured BIT NOT NULL, HasPackage BIT NOT NULL, OutsideAmount DECIMAL(18,2) NULL, OutsideLines INT NULL);
    -- 2641: the bill lines are read once (fn_Ipd_BillLines, the costly one to compile) and both the live total
    -- (= fn_Ipd_LiveTotal) and the amount outside a package (= fn_Ipd_OutsidePackage) are summed from them
    SELECT l.Net, l.DayNo, l.NoTariff, l.IsPackageItem, l.Head
    INTO #ln
    FROM dbo.IpdAdmission a
    CROSS APPLY dbo.fn_Ipd_BillLines(a.AdmissionId, @now) l
    WHERE a.AdmissionId = @AdmissionId AND a.CompanyId = @CompanyId;
    INSERT #mny (AdmissionId, Net, Days, NoTariff, PayerShare, Approved, Insured, HasPackage)
    SELECT a.AdmissionId, lt.Net, lt.Days, lt.NoTariff,
           CAST(ISNULL(CASE WHEN bl.BillId IS NOT NULL THEN bl.PayerShare - bl.PayerToPatient END, 0) AS DECIMAL(18,2)),   -- = fn_Ipd_PayerShare unless Insured
           pa.Authorised, CASE WHEN a.PayerType = 'INSURANCE' AND a.BillId IS NULL THEN 1 ELSE 0 END, CASE WHEN a.PackageId IS NOT NULL THEN 1 ELSE 0 END
    FROM dbo.IpdAdmission a
    CROSS APPLY (SELECT CAST(ISNULL(SUM(Net), 0) AS DECIMAL(18,2)) AS Net, ISNULL(MAX(DayNo), 0) AS Days,
                        CAST(ISNULL(MAX(CAST(NoTariff AS INT)), 0) AS BIT) AS NoTariff FROM #ln) lt
    LEFT JOIN dbo.IpdBill bl ON bl.BillId = a.BillId AND bl.Status = 'FINAL'
    OUTER APPLY (SELECT TOP 1 Authorised FROM dbo.fn_Ipd_PreAuthAuthorised(a.AdmissionId)) pa
    WHERE a.AdmissionId = @AdmissionId AND a.CompanyId = @CompanyId;
    IF EXISTS (SELECT 1 FROM #mny WHERE Insured = 1)
        UPDATE m SET PayerShare = ps.PayerShare FROM #mny m CROSS APPLY dbo.fn_Ipd_PayerShare(m.AdmissionId, m.Net) ps WHERE m.Insured = 1;
    IF EXISTS (SELECT 1 FROM #mny WHERE HasPackage = 1)
        UPDATE m SET OutsideAmount = op.OutsideAmount, OutsideLines = op.OutsideLines
        FROM #mny m
        CROSS APPLY (SELECT CAST(ISNULL(SUM(l.Net), 0) AS DECIMAL(18,2)) AS OutsideAmount, COUNT(l.Head) AS OutsideLines
                     FROM #ln l WHERE ISNULL(l.IsPackageItem, 0) = 0 AND l.Head NOT IN ('PACKAGE', 'ADJUST') AND ISNULL(l.Net, 0) > 0) op
        WHERE m.HasPackage = 1;

    -- 1 header + live money
    SELECT h.*, m.Net AS BillNow, m.Days AS BedDays, m.NoTariff, mo.AdvanceTotal, mo.RefundTotal, mo.NetAdvance,
           CAST(m.Net - m.PayerShare - mo.NetAdvance AS DECIMAL(18,2)) AS BalanceDue, m.PayerShare AS PayerShareNow, m.Approved AS PayerApproved,
           CAST(CASE WHEN h.IsOpen = 1 AND h.PayerType = 'CASH' AND (m.Net > mo.NetAdvance OR (mo.NetAdvance > 0 AND m.Net >= mo.NetAdvance * h.DepositAlertPercent / 100.0)) THEN 1 ELSE 0 END AS BIT) AS DepositAlert,
           DATEDIFF(DAY, h.AdmissionAt, ISNULL(h.DischargeAt, @now)) + 1 AS DayCount,
           -- 2575: alerts of the banner
           pa.PreAuthAlert, pa.PreAuthUsedPercent, pa.PreAuthApproved, pa.PreAuthOverBy,
           x.CodeStatus, x.IsolationType, x.IsolationReason, x.IsolationSince, x.ReadmitDays, rd.IpNo AS ReadmitOfIpNo,
           CAST(CASE WHEN pd.PatientId IS NULL THEN 0 ELSE 1 END AS BIT) AS IsDeceased,
           CAST(CASE WHEN x.IsMlc = 1 AND (NULLIF(LTRIM(RTRIM(ml.PoliceStation)), N'') IS NULL OR ml.InformedAt IS NULL) THEN 1 ELSE 0 END AS BIT) AS MlcPoliceDue,
           CAST(CASE WHEN x.AdmissionType = 'DAYCARE' AND h.IsOpen = 1 AND DATEDIFF(HOUR, h.AdmissionAt, @now) > gs.DaycareMaxHours THEN 1 ELSE 0 END AS BIT) AS DaycareOverstay,
           CAST(CASE WHEN pkd.Days > 0 AND m.Days > pkd.Days THEN m.Days - pkd.Days ELSE 0 END AS INT) AS PackageOverstayDays, pkd.Days AS PackageDays,
           (SELECT COUNT(*) FROM dbo.IpdEscalation e WHERE e.AdmissionId = h.AdmissionId AND e.Status = 'OPEN') AS OpenEscalations,
           (SELECT COUNT(*) FROM dbo.IpdOrder o WHERE o.AdmissionId = h.AdmissionId AND o.OrderType = 'MED' AND o.Status = 'ACTIVE' AND ISNULL(o.VerifyStatus, '') <> 'VERIFIED') AS UnverifiedOrders,
           (SELECT COUNT(*) FROM dbo.IpdOrder o WHERE o.AdmissionId = h.AdmissionId AND o.OrderType = 'MED' AND o.Status = 'ACTIVE' AND o.VerifyStatus = 'QUERY') AS PharmacistQueries,
           al.Recorded AS AllergyRecorded, mo2.IpNo AS MotherIpNo, adj.SuppNet, adj.CreditNet, gs.MarScanRequired, gs.MarNeedsVerify,
           CAST(m.Net - m.PayerShare - mo.NetAdvance + adj.AdjNet AS DECIMAL(18,2)) AS BalanceAfterAdjustments,
           m.OutsideAmount AS OutsidePackageAmount, m.OutsideLines AS OutsidePackageLines, ap.RateSource AS PackageRateSource, ap.Amount AS PackageAmount   -- 2577
    FROM dbo.fn_Ipd_AdmissionHeader(@CompanyId, @AdmissionId) h
    JOIN #mny m ON m.AdmissionId = h.AdmissionId
    CROSS APPLY dbo.fn_Ipd_Money(h.AdmissionId) mo
    CROSS APPLY dbo.fn_Ipd_PreAuthAlert(h.AdmissionId, m.Net) pa
    CROSS APPLY dbo.fn_Ipd_GapSettings(h.BranchId) gs
    CROSS APPLY dbo.fn_Ipd_PostBillAdj(h.AdmissionId) adj
    CROSS APPLY dbo.fn_Ipd_AllergyStatus(h.PatientId) al
    JOIN dbo.IpdAdmission x ON x.AdmissionId = h.AdmissionId
    LEFT JOIN dbo.IpdAdmission rd ON rd.AdmissionId = x.ReadmitOfAdmissionId
    LEFT JOIN dbo.IpdAdmission mo2 ON mo2.AdmissionId = x.MotherAdmissionId
    LEFT JOIN dbo.PatientDeceased pd ON pd.PatientId = h.PatientId
    LEFT JOIN dbo.IpdMlc ml ON ml.AdmissionId = h.AdmissionId
    OUTER APPLY (SELECT MAX(c.Days) AS Days FROM dbo.fn_Ipd_PackageCover(x.PackageId) c WHERE c.Head = 'BED') pkd
    OUTER APPLY (SELECT Amount, RateSource FROM dbo.fn_Ipd_AdmissionPackage(h.AdmissionId)) ap;   -- 2541
    IF @@ROWCOUNT = 0 RETURN;
    -- 2 payers
    SELECT py.PayerId, py.Seq, py.PayerType, py.InsuranceTpaId, py.CorporateId, py.SchemeId, COALESCE(ins.Name, corp.Corporate_Name, sch.SchemeName) AS PayerName,
           py.PolicyNo, py.MemberId, py.CardHolderName, py.RelationToHolder, py.PolicyValidTo, py.EmployeeId, py.CardFilePath, py.Remarks
    FROM dbo.IpdAdmissionPayer py
    LEFT JOIN dbo.InsuranceTPAMaster ins ON ins.InsuranceTPA_ID = py.InsuranceTpaId
    LEFT JOIN dbo.CorporateMaster corp ON corp.Corporate_ID = py.CorporateId
    LEFT JOIN dbo.GovernmentSchemeMaster sch ON sch.Scheme_ID = py.SchemeId
    WHERE py.AdmissionId = @AdmissionId ORDER BY py.Seq;
    -- 3 attendants
    SELECT a.AttendantId, a.Name, a.Relation, a.Phone, a.Address, a.IdTypeId, it.IdentificationTypeName AS IdTypeName, a.IdNumber, a.IsPrimary, a.PassNo
    FROM dbo.IpdAttendant a LEFT JOIN dbo.IdentificationTypeMaster it ON it.IdentificationTypeId = a.IdTypeId
    WHERE a.AdmissionId = @AdmissionId ORDER BY a.IsPrimary DESC, a.AttendantId;
    -- 4 MLC
    SELECT m.* FROM dbo.IpdMlc m WHERE m.AdmissionId = @AdmissionId;
    -- 5 consents (text read separately for print)
    SELECT c.AdmissionConsentId, c.ConsentId, c.ConsentType, c.Language, c.Version, c.SignedByName, c.SignedByRelation, c.WitnessName, c.SignaturePath,
           c.WitnessSignaturePath, c.SignedAt, u.FullName AS CapturedByName
    FROM dbo.IpdAdmissionConsent c LEFT JOIN dbo.Users u ON u.Id = c.CreatedBy
    WHERE c.AdmissionId = @AdmissionId ORDER BY c.SignedAt;
    -- 6 bed movements
    SELECT m.MovementId, m.MoveType, m.EndType, m.FromAt, m.ToAt, m.BedId, b.BedNumber, r.RoomNumber, w.WardName, bc.CategoryName AS BedCategoryName, m.Reason,
           u.FullName AS CreatedByName
    FROM dbo.IpdBedMovement m
    JOIN dbo.BedMaster b ON b.BedId = m.BedId
    LEFT JOIN dbo.RoomMaster r ON r.RoomId = m.RoomId
    LEFT JOIN dbo.WardMaster w ON w.WardId = m.WardId
    LEFT JOIN dbo.BedCategoryMaster bc ON bc.BedCategoryId = m.BedCategoryId
    LEFT JOIN dbo.Users u ON u.Id = m.CreatedBy
    WHERE m.AdmissionId = @AdmissionId ORDER BY m.FromAt, m.MovementId;
    -- 7 advances and refunds (with the modes of each receipt)
    SELECT v.AdvanceId, v.Kind, v.Amount, v.DocNo, v.Mode, v.RefNo, v.Remarks, v.CreatedDate, u.FullName AS CreatedByName,
           CASE WHEN v.Kind IN ('ADVANCE', 'SETTLE') THEN
                STUFF((SELECT N', ' + pm.MethodName + N' ₹' + FORMAT(pd.PaidAmount, 'N2', 'en-IN')
                       FROM dbo.PaymentDetail pd JOIN dbo.PaymentMethodMaster pm ON pm.PaymentMethodId = pd.PaymentMethodId
                       WHERE pd.PaymentHeaderId = v.PaymentHeaderId AND pd.IsActive = 1 FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, N'')
                ELSE v.Mode END AS Modes
    FROM dbo.IpdAdvance v LEFT JOIN dbo.Users u ON u.Id = v.CreatedBy
    WHERE v.AdmissionId = @AdmissionId AND v.IsActive = 1 ORDER BY v.CreatedDate, v.AdvanceId;
    -- 8 documents
    SELECT d.DocumentId, d.DocType, d.Title, d.FilePath, d.Remarks, d.CreatedDate, u.FullName AS CreatedByName
    FROM dbo.IpdDocument d LEFT JOIN dbo.Users u ON u.Id = d.CreatedBy
    WHERE d.AdmissionId = @AdmissionId AND d.IsActive = 1 ORDER BY d.CreatedDate DESC;
    -- 9 activity log
    SELECT l.LogId, l.Action, l.FromStatus, l.ToStatus, l.Remarks, l.CreatedDate, u.FullName AS CreatedByName
    FROM dbo.IpdStatusLog l LEFT JOIN dbo.Users u ON u.Id = l.CreatedBy
    WHERE l.AdmissionId = @AdmissionId ORDER BY l.LogId DESC;
END;
GO
