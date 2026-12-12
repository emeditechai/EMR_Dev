-- ============================================================================================================
-- Migration: 2643_ipd_gatepass_stale_bill_setting.sql  (2026-12-11)
-- Hospital Settings > IPD > Discharge: "Bed Days After the Final Bill Stop the Gate Pass"
-- (HospitalSettings.IpdGatePassStaleBillCheck, per branch, default 1 = Yes = today's behaviour).
--   Yes: bed days that run after the final bill's "billed up to" time stop the gate pass (error 59680) - cancel the bill
--        and bill up to now, or a user allowed "Gate pass on an older bill" (GATEPASS_STALE_BILL) gives the reason.
--   No:  the final bill can be made earlier and the patient leave later: the gate pass goes on the final bill as made, the
--        later bed days are not charged, and no reason is asked. The admission log still records them (GATEPASS_OLD_BILL,
--        "not charged after the final bill (Hospital Settings > IPD)").
--   1. HospitalSettings.IpdGatePassStaleBillCheck BIT NOT NULL DEFAULT 1.
--   2. fn_Ipd_DischargeState: new column StaleBillCheck (the branch's setting) after StaleBillDays; StaleBillDays unchanged.
--      The Discharge tab reads it (usp_Api_IpdDischarge_Data set 0 is st.*) to hide the "Bill covers the stay" step.
--   3. usp_Api_IpdDischarge_GatePass: the 59680 check only when the setting is Yes; the log line as above when No.
--   Both patched from the live definitions (2575); nothing else changed. Shown and edited on the IPD tab (view and edit).
-- Run after 2642. Safe to re-run. Applied on Dev_EMR.
-- ============================================================================================================
SET NOCOUNT ON;
GO
IF COL_LENGTH('dbo.HospitalSettings', 'IpdGatePassStaleBillCheck') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD IpdGatePassStaleBillCheck BIT NOT NULL
        CONSTRAINT DF_HospitalSettings_IpdGatePassStaleBillCheck DEFAULT (1);
GO

CREATE OR ALTER FUNCTION dbo.fn_Ipd_DischargeState (@AdmissionId INT)
RETURNS TABLE
AS RETURN
(
    SELECT a.AdmissionId, d.DischargeId, d.DischargeType, d.Status AS DischargeStatus, d.AdvisedAt, d.PlannedAt, d.ClearedAt, d.GatePassAt,
           b.BillId, b.BillNo, b.BillAt,
           CAST(CASE WHEN b.BillId IS NULL THEN NULL ELSE (b.Net - b.PayerShare + b.PayerToPatient) + (SELECT AdjNet FROM dbo.fn_Ipd_PostBillAdj(a.AdmissionId)) - mo.NetAdvance END AS DECIMAL(18,2)) AS PatientBalance,
           (SELECT COUNT(*) FROM dbo.IpdPhIndent i WHERE i.AdmissionId = a.AdmissionId AND i.Status IN ('PENDING', 'PARTIAL')) AS OpenIndents,
           lab.LabNotCollected, lab.LabPending,
           (SELECT TOP 1 pa.Status FROM dbo.IpdPreAuth pa WHERE pa.AdmissionId = a.AdmissionId AND pa.IsLive = 1
              AND pa.Status IN ('REQUESTED', 'QUERY', 'ENHANCE_REQUESTED', 'FINAL_REQUESTED') ORDER BY pa.PreAuthId DESC) AS TpaWaiting,
           (SELECT COUNT(*) FROM dbo.IpdOtBooking o WHERE o.AdmissionId = a.AdmissionId AND o.Status IN ('SCHEDULED', 'IN_OT')) AS OpenOt,
           (SELECT COUNT(*) FROM dbo.IpdDischargeClearance c WHERE c.DischargeId = d.DischargeId AND c.Status = 'PENDING') AS ClearancesPending,
           s.SummaryId AS SignedSummaryId, s.SignedAt AS SummarySignedAt,
           (SELECT TOP 1 1 FROM dbo.IpdDischargeSummary x WHERE x.AdmissionId = a.AdmissionId AND x.Status = 'DRAFT') AS HasDraft,
           (SELECT TOP 1 l.LamaId FROM dbo.IpdLamaRecord l WHERE l.DischargeId = d.DischargeId AND l.IsActive = 1) AS LamaId,
           (SELECT TOP 1 r.DeathId FROM dbo.IpdDeathRecord r WHERE r.AdmissionId = a.AdmissionId AND r.IsActive = 1) AS DeathId,
           (SELECT MAX(v.CreatedDate) FROM dbo.IpdAdvance v WHERE v.AdmissionId = a.AdmissionId AND v.IsActive = 1 AND b.BillAt IS NOT NULL AND v.CreatedDate >= b.BillAt) AS LastPaymentAfterBill,
           (SELECT TOP 1 ISNULL(k.CompletedAt, k.RequestedAt) FROM dbo.IpdBedCleaning k WHERE k.AdmissionId = a.AdmissionId AND k.Reason = 'DISCHARGE' ORDER BY k.CleaningTaskId DESC) AS BedCleaningAt,
           (SELECT TOP 1 k.CompletedAt FROM dbo.IpdBedCleaning k WHERE k.AdmissionId = a.AdmissionId AND k.Reason = 'DISCHARGE' ORDER BY k.CleaningTaskId DESC) AS BedReadyAt,
           ISNULL((SELECT TOP 1 hs.IpdDischargeTatTargetMinutes FROM dbo.HospitalSettings hs WHERE hs.BranchID = a.BranchId ORDER BY hs.Id DESC), 180) AS TatTargetMinutes,
           a.BillUpToAt,   -- 2575 (A2) bed days run since the bill time; (B8) record gaps
           CAST(CASE WHEN b.BillId IS NOT NULL AND a.IsOpen = 1 AND a.BillUpToAt IS NOT NULL
                     THEN (SELECT COUNT(*) FROM dbo.fn_Ipd_BedDays(a.AdmissionId, GETDATE())) - (SELECT COUNT(*) FROM dbo.fn_Ipd_BedDays(a.AdmissionId, a.BillUpToAt)) ELSE 0 END AS INT) AS StaleBillDays,
           -- 2643: Hospital Settings > IPD > "Bed Days After the Final Bill Stop the Gate Pass" (1 = check, 0 = not charged)
           CAST(ISNULL((SELECT TOP 1 hs.IpdGatePassStaleBillCheck FROM dbo.HospitalSettings hs WHERE hs.BranchID = a.BranchId ORDER BY hs.Id DESC), 1) AS BIT) AS StaleBillCheck,
           (SELECT COUNT(*) FROM dbo.fn_Ipd_RecordGaps(a.AdmissionId) g WHERE g.Owner = 'DOCTOR') AS DoctorGaps,
           (SELECT COUNT(*) FROM dbo.fn_Ipd_RecordGaps(a.AdmissionId) g WHERE g.Owner = 'NURSING') AS NursingGaps
    FROM dbo.IpdAdmission a
    OUTER APPLY (SELECT TOP 1 * FROM dbo.IpdDischarge x WHERE x.AdmissionId = a.AdmissionId AND x.Status <> 'CANCELLED' ORDER BY x.DischargeId DESC) d
    LEFT JOIN dbo.IpdBill b ON b.BillId = a.BillId AND b.Status = 'FINAL'
    OUTER APPLY dbo.fn_Ipd_Money(a.AdmissionId) mo
    OUTER APPLY (SELECT TOP 1 x.SummaryId, x.SignedAt FROM dbo.IpdDischargeSummary x WHERE x.AdmissionId = a.AdmissionId AND x.Status = 'SIGNED') s
    OUTER APPLY (SELECT SUM(CASE WHEN ISNULL(st.Collected, 0) = 0 AND ISNULL(st.Entered, 0) = 0 THEN 1 ELSE 0 END) AS LabNotCollected,
                        SUM(CASE WHEN ISNULL(st.ReportLevel, 0) < 3 THEN 1 ELSE 0 END) AS LabPending
                 FROM dbo.LabOrder lo JOIN dbo.LabOrderItem li ON li.LabOrderId = lo.LabOrderId AND li.IsActive = 1
                 OUTER APPLY dbo.fn_Ipd_LabItemStatus(li.LabOrderItemId) st
                 WHERE lo.AdmissionId = a.AdmissionId) lab
    WHERE a.AdmissionId = @AdmissionId
);
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdDischarge_GatePass
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @HandedOverTo NVARCHAR(150) = NULL, @HandedOverRelation NVARCHAR(50) = NULL,
    @HandedOverPhone NVARCHAR(20) = NULL, @TransportMode NVARCHAR(40) = NULL, @Remarks NVARCHAR(500) = NULL,
    @Credit BIT = 0, @CreditReason NVARCHAR(300) = NULL, @CanCredit BIT = 0,
    @CanStaleBill BIT = 0, @StaleBillReason NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE();
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        DECLARE @open BIT, @status VARCHAR(20), @bed INT;
        SELECT @open = IsOpen, @status = Status, @bed = CurrentBedId FROM dbo.IpdAdmission WITH (UPDLOCK)
        WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId;
        IF @open IS NULL THROW 58400, 'The admission was not found in this branch.', 1;
        IF @open = 0 THROW 58500, 'The patient is already discharged.', 1;
        DECLARE @id INT, @type VARCHAR(12);
        SELECT @id = DischargeId, @type = DischargeType FROM dbo.IpdDischarge WITH (UPDLOCK) WHERE AdmissionId = @AdmissionId AND Status = 'ADVISED';
        IF @id IS NULL THROW 58501, 'Advise the discharge first.', 1;
        IF @status <> 'BILL_FINAL' THROW 58502, 'Make the final bill (Billing tab) before the gate pass.', 1;
        DECLARE @bal DECIMAL(18,2), @clr INT, @ot INT, @sum INT, @lama INT, @death INT;
        SELECT @bal = ISNULL(PatientBalance, 0), @clr = ClearancesPending, @ot = OpenOt, @sum = SignedSummaryId, @lama = LamaId, @death = DeathId
        FROM dbo.fn_Ipd_DischargeState(@AdmissionId);
        IF @clr > 0 THROW 58503, 'Some clearances are pending (pharmacy, LAB, nursing, TPA).', 1;
        IF @ot > 0 THROW 58504, 'An OT booking is scheduled or in progress: complete or cancel it first.', 1;
        IF @type IN ('NORMAL', 'TRANSFER', 'DEATH') AND @sum IS NULL
            THROW 58505, 'The discharge summary must be signed by the consultant before the gate pass.', 1;
        IF @type IN ('LAMA', 'DAMA') AND @lama IS NULL THROW 58506, 'Record the LAMA / DAMA form with the signatures before the gate pass.', 1;
        IF @type = 'DEATH' AND @death IS NULL THROW 58507, 'Record the death (cause of death, certifying doctor) before the gate pass.', 1;
        -- 2575 (A2): bed days still ran after the bill time
        --       2643: only when Hospital Settings > IPD has the check on (off = the final bill stands, the later days are not charged)
        DECLARE @stale INT, @upTo DATETIME, @gpMsg NVARCHAR(600), @staleCheck BIT;
        SELECT @stale = StaleBillDays, @upTo = BillUpToAt, @staleCheck = StaleBillCheck FROM dbo.fn_Ipd_DischargeState(@AdmissionId);
        SET @StaleBillReason = NULLIF(LTRIM(RTRIM(@StaleBillReason)), N'');
        IF @stale > 0 AND ISNULL(@staleCheck, 1) = 1 AND (ISNULL(@CanStaleBill, 0) = 0 OR @StaleBillReason IS NULL)
        BEGIN
            SET @gpMsg = CONCAT(N'The final bill is up to ', FORMAT(@upTo, 'dd-MMM HH:mm'), N' and ', @stale, N' more bed day(s) have run since: cancel the bill and bill up to now',
                                CASE WHEN ISNULL(@CanStaleBill, 0) = 1 THEN N', or enter the reason to discharge without charging them.' ELSE N' (or ask a user allowed "Gate pass on an older bill").' END);
            THROW 59680, @gpMsg, 1;
        END
        IF @bal < -0.5 THROW 58508, 'Excess advance is held: refund it (Billing tab) before the gate pass.', 1;
        SET @CreditReason = NULLIF(LTRIM(RTRIM(@CreditReason)), N'');
        IF @bal > 0.5 AND ISNULL(@Credit, 0) = 0 THROW 58509, 'The patient''s balance is not paid: collect it (Billing tab), or make a credit discharge.', 1;
        IF @bal > 0.5 AND ISNULL(@CanCredit, 0) = 0 THROW 58510, 'You are not allowed to discharge with a balance due (credit discharge).', 1;
        IF @bal > 0.5 AND @CreditReason IS NULL THROW 58511, 'Enter the reason for the credit discharge.', 1;
        SET @HandedOverTo = NULLIF(LTRIM(RTRIM(@HandedOverTo)), N'');
        IF @type NOT IN ('ABSCONDED') AND @HandedOverTo IS NULL
            THROW 58512, 'Enter to whom the patient (or the body) is handed over.', 1;

        DECLARE @no NVARCHAR(40);
        EXEC dbo.usp_Ipd_NextNumber @BranchId = @BranchId, @DocType = 'GP', @DocDate = @now, @DocNo = @no OUTPUT;
        UPDATE dbo.IpdDischarge SET Status = 'DISCHARGED', GatePassNo = @no, GatePassAt = @now, GatePassBy = @UserId, HandedOverTo = @HandedOverTo,
               HandedOverRelation = NULLIF(LTRIM(RTRIM(@HandedOverRelation)), N''), HandedOverPhone = NULLIF(LTRIM(RTRIM(@HandedOverPhone)), N''),
               TransportMode = NULLIF(LTRIM(RTRIM(@TransportMode)), N''), GatePassRemarks = NULLIF(LTRIM(RTRIM(@Remarks)), N''),
               IsCreditDischarge = CASE WHEN @bal > 0.5 THEN 1 ELSE 0 END, CreditReason = CASE WHEN @bal > 0.5 THEN @CreditReason END,
               CreditAmount = CASE WHEN @bal > 0.5 THEN @bal END, ModifiedBy = @UserId, ModifiedDate = @now
        WHERE DischargeId = @id;
        -- bed: end the movement with DISCHARGE and release it (housekeeping job, or Available per Hospital Settings > IPD)
        DECLARE @mv INT, @mbed INT;
        SELECT @mv = MovementId, @mbed = BedId FROM dbo.IpdBedMovement WITH (UPDLOCK) WHERE AdmissionId = @AdmissionId AND ToAt IS NULL;
        IF @mv IS NOT NULL
        BEGIN
            UPDATE dbo.IpdBedMovement SET ToAt = @now, EndType = 'DISCHARGE' WHERE MovementId = @mv;
            EXEC dbo.usp_Ipd_ReleaseBed @BedId = @mbed, @AdmissionId = @AdmissionId, @Reason = 'DISCHARGE', @UserId = @UserId;
        END
        -- 2575 (B9): what runs on the patient ends with the discharge
        UPDATE dbo.IpdOrder SET Status = 'STOPPED', StoppedAt = @now, StoppedBy = @UserId, StopReason = N'Patient discharged' WHERE AdmissionId = @AdmissionId AND Status = 'ACTIVE';
        UPDATE dbo.IpdIcuInfusion SET Status = 'STOPPED', StopAt = @now, StopReason = N'Patient discharged' WHERE AdmissionId = @AdmissionId AND Status = 'RUNNING';
        UPDATE dbo.IpdIcuDevice SET StopAt = @now, ModifiedBy = @UserId, ModifiedDate = @now WHERE AdmissionId = @AdmissionId AND Status = 'ACTIVE' AND StopAt IS NULL;
        UPDATE dbo.IpdCrossConsult SET Status = 'CANCELLED', CancelledBy = @UserId, CancelReason = N'Patient discharged' WHERE AdmissionId = @AdmissionId AND Status = 'REQUESTED';
        UPDATE dbo.IpdEscalation SET Status = 'CLOSED', ClosedBy = @UserId, ClosedAt = @now, CloseNote = N'Patient discharged' WHERE AdmissionId = @AdmissionId AND Status <> 'CLOSED';
        UPDATE dbo.IpdRestraint SET Status = 'ENDED', EndAt = @now, EndReason = N'Patient discharged', EndedBy = @UserId WHERE AdmissionId = @AdmissionId AND Status = 'ACTIVE';
        IF @stale > 0
            INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
            VALUES (@AdmissionId, 'GATEPASS_OLD_BILL', CONCAT(N'Gate pass on a bill up to ', FORMAT(@upTo, 'dd-MMM HH:mm'), N' (', @stale, N' bed day(s) not charged)',
                   CASE WHEN ISNULL(@staleCheck, 1) = 0 THEN N': not charged after the final bill (Hospital Settings > IPD)' ELSE N': ' + @StaleBillReason END), @UserId);
        UPDATE dbo.IpdAdmission SET Status = 'DISCHARGED', IsOpen = 0, DischargeAt = @now, ModifiedBy = @UserId, ModifiedDate = @now WHERE AdmissionId = @AdmissionId;
        UPDATE dbo.IpdDeathRecord SET BodyHandedTo = ISNULL(BodyHandedTo, @HandedOverTo), BodyHandedRelation = ISNULL(BodyHandedRelation, NULLIF(LTRIM(RTRIM(@HandedOverRelation)), N'')),
               BodyHandedAt = ISNULL(BodyHandedAt, @now) WHERE AdmissionId = @AdmissionId AND IsActive = 1;
        INSERT dbo.IpdStatusLog (AdmissionId, Action, FromStatus, ToStatus, Remarks, CreatedBy)
        VALUES (@AdmissionId, 'GATE_PASS', @status, 'DISCHARGED', CONCAT(N'Gate pass ', @no, N' (', @type, N')', CASE WHEN @HandedOverTo IS NOT NULL THEN N', handed over to ' + @HandedOverTo ELSE N'' END,
                CASE WHEN @bal > 0.5 THEN CONCAT(N', credit discharge ₹', FORMAT(@bal, 'N2', 'en-IN'), N': ', @CreditReason) ELSE N'' END), @UserId);
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @no AS GatePassNo;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO
PRINT 'Script 2643 applied: Hospital Settings > IPD > Bed Days After the Final Bill Stop the Gate Pass.';
GO
