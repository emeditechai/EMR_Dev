-- ============================================================================================================
-- 2644 IPD workflow guide (2026-12-12)
--   The IPD patient page shows the journey of the admission as one workflow - Admission > Care record > Discharge >
--   Billing > Exit - with the next step and a "Go" to the place where it is done, and every validation message
--   ("Not saved") offers the same "Go" to the step that blocks it.
--   1. usp_Api_IpdWorkflow_Get (@CompanyId, @BranchId, @AdmissionId): one row per step:
--        Seq, Stage (ADMISSION / CARE / DISCHARGE / BILLING / EXIT), StepKey, Title,
--        State  DONE = done (DoneAt) / TODO = can be done now / WAIT = waits for an earlier step / MISS = not done and
--               the admission is closed,
--        Detail (what is missing), DoneAt, Amount (balance / refund, formatted by the page), Tab (patient page tab),
--        Controls = the IPD Patient controls that allow the step (any one; "PAGE:CONTROL" for another page).
--      The web adds CanAct from the user's permissions: "Go" is offered only to a user allowed to do the step.
--      The steps follow the rules the procedures already enforce (record gaps 2570-2576, discharge 2558-2575,
--      final bill after the advice 2571, bed days after the bill 2643); nothing is enforced here.
--   2. IpdAdmission/Workflow (web, GET) goes with the IPD Patient page's VIEW control. No new control, no new grant.
-- Run after 2643. Read only. Applied on Dev_EMR.
-- ============================================================================================================
SET NOCOUNT ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdWorkflow_Get @CompanyId INT, @BranchId INT, @AdmissionId INT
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

    SELECT Seq, Stage, StepKey, Title, State, Detail, DoneAt, Amount, Tab, Controls FROM @s ORDER BY Seq;
END;
GO

-- IpdAdmission/Workflow goes with the IPD Patient page's VIEW control (no new control, no new grant)
DECLARE @pp INT = (SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.PATIENT' AND CompanyId = 1), @view INT;
IF @pp IS NULL THROW 51500, 'Page IPD.PATIENT is missing (SQLScripts/2424).', 1;
SET @view = (SELECT TOP 1 Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @pp AND Control_Code = 'VIEW');
IF @view IS NULL THROW 51501, 'The VIEW control of IPD.PATIENT is missing.', 1;
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pp, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdAdmission', @Action = N'Workflow', @Source = 'SEED';
GO
PRINT 'Script 2644 applied: IPD workflow guide (usp_Api_IpdWorkflow_Get, IpdAdmission/Workflow).';
GO
