-- ============================================================================================================
-- Migration: 2695_tpa_desk_patches.sql  (2026-12-19)
-- TPA cashless plan, phases 3 / 6 / 8 (simple form): the existing procedures patched from their live definitions.
--   1. usp_Api_IpdPreAuth_Event: REQUEST is refused (58350) until the Insurance Desk case has the intimation, policy
--      check and consent (and the MLC no. for an MLC admission) - when Hospital Settings > IPD > TPA "checks before the
--      pre-auth request" is on (default on).
--   2. usp_Api_IpdClaim_Submit: new @RedFlagReason. With red flags (fn_Ipd_TpaRedFlags) and the setting on, the claim
--      goes only with a reason (58351), kept on the case log (REDFLAG_OVERRIDE).
--   3. usp_Api_IpdClaim_Settle: new @DeductionCode (reason of the disallowed part, 58352), @BatchRef, @Quiet / @ErrOut
--      (for the bulk settlement). Nothing else changed.
--   4. usp_Api_IpdClaim_BulkSettle (new): one UTR settles many claims of one payer, all or nothing.
-- Needs 2693. Safe to re-run. Applied on Dev_EMR.
-- ============================================================================================================
SET NOCOUNT ON;
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ── a step of the pre-auth: REQUEST QUERY QUERY_REPLY APPROVAL REJECTION ENHANCE_REQUEST FINAL_REQUEST FINAL_APPROVAL CANCEL NOTE
--    @EventAt = when it happened (the IRDAI clock uses it): not in the future, not before the admission or the previous step
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdPreAuth_Event
    @CompanyId INT, @BranchId INT, @UserId INT, @PreAuthId INT, @EventType VARCHAR(20), @EventAt DATETIME = NULL, @Amount DECIMAL(18,2) = NULL,
    @RefNo NVARCHAR(60) = NULL, @Remarks NVARCHAR(500) = NULL, @DocumentId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE(), @msg NVARCHAR(600);
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        SET @EventType = UPPER(LTRIM(RTRIM(@EventType)));
        SET @Remarks = NULLIF(LTRIM(RTRIM(@Remarks)), N''); SET @RefNo = NULLIF(LTRIM(RTRIM(@RefNo)), N'');
        DECLARE @st VARCHAR(20), @prev VARCHAR(20), @adm INT, @approved DECIMAL(18,2), @no NVARCHAR(40), @admAt DATETIME, @admStatus VARCHAR(20);
        SELECT @st = p.Status, @prev = p.PrevStatus, @adm = p.AdmissionId, @approved = p.ApprovedAmount, @no = p.PreAuthNo, @admAt = a.AdmissionAt, @admStatus = a.Status
        FROM dbo.IpdPreAuth p WITH (UPDLOCK) JOIN dbo.IpdAdmission a ON a.AdmissionId = p.AdmissionId
        WHERE p.PreAuthId = @PreAuthId AND p.CompanyId = @CompanyId AND p.BranchId = @BranchId;
        IF @st IS NULL THROW 58030, 'The pre-authorisation was not found in this branch.', 1;
        IF @EventType NOT IN ('REQUEST', 'QUERY', 'QUERY_REPLY', 'APPROVAL', 'REJECTION', 'ENHANCE_REQUEST', 'FINAL_REQUEST', 'FINAL_APPROVAL', 'CANCEL', 'NOTE')
            THROW 58031, 'Unknown pre-authorisation step.', 1;
        IF @st IN ('REJECTED', 'CANCELLED') AND @EventType <> 'NOTE' THROW 58032, 'The pre-authorisation is closed (rejected / cancelled): start a new one if needed.', 1;
        IF @EventType <> 'NOTE' AND EXISTS (SELECT 1 FROM dbo.IpdBill WHERE PreAuthId = @PreAuthId AND Status = 'FINAL')
            THROW 58033, 'The final bill is already made on this pre-authorisation: cancel the bill to change it (only notes can be added now).', 1;
        SET @EventAt = ISNULL(@EventAt, @now);
        IF @EventAt > DATEADD(MINUTE, 5, @now) THROW 58034, 'The time cannot be in the future.', 1;
        IF @EventAt < DATEADD(DAY, -2, @admAt) THROW 58035, 'The time cannot be before the admission.', 1;
        DECLARE @last DATETIME = (SELECT MAX(EventAt) FROM dbo.IpdPreAuthEvent WHERE PreAuthId = @PreAuthId AND EventType <> 'NOTE');
        IF @EventType <> 'NOTE' AND @last IS NOT NULL AND @EventAt < @last THROW 58036, 'The time cannot be before the previous step of the pre-authorisation.', 1;
        IF @EventType IN ('REQUEST', 'APPROVAL', 'ENHANCE_REQUEST', 'FINAL_REQUEST', 'FINAL_APPROVAL') AND ISNULL(@Amount, 0) <= 0
            THROW 58037, 'Enter the amount.', 1;
        IF @Amount IS NOT NULL AND (@Amount < 0 OR @Amount > 100000000) THROW 58038, 'The amount is not valid.', 1;
        IF @EventType IN ('QUERY', 'REJECTION', 'CANCEL') AND @Remarks IS NULL THROW 58039, 'Enter the remarks (the TPA''s query / reason).', 1;

        -- 2695: Hospital Settings > IPD > TPA: the request needs intimation, policy check, consent (MLC no. for MLC cases)
        IF @EventType = 'REQUEST' AND EXISTS (SELECT 1 FROM dbo.IpdAdmission a CROSS APPLY dbo.fn_Ipd_TpaSettings(a.BranchId, NULL) s WHERE a.AdmissionId = @adm AND s.PreAuthChecks = 1)
        BEGIN
            DECLARE @gaps NVARCHAR(400) = (SELECT Gaps FROM dbo.fn_Ipd_TpaPreAuthGaps(@adm));
            IF @gaps IS NOT NULL
            BEGIN
                SET @msg = LEFT(N'Before the pre-auth request, record on the Insurance Desk case: ' + LEFT(@gaps, LEN(@gaps) - 1) + N'.', 600);
                THROW 58350, @msg, 1;
            END
        END

        -- the step decides the next status
        DECLARE @to VARCHAR(20) = @st, @stage VARCHAR(20) = CASE WHEN @st = 'QUERY' THEN @prev ELSE @st END;
        IF @EventType = 'REQUEST'
        BEGIN
            IF @st <> 'DRAFT' THROW 58040, 'The request is already sent.', 1;
            SET @to = 'REQUESTED';
            UPDATE dbo.IpdPreAuth SET RequestedAmount = @Amount, RequestedAt = @EventAt WHERE PreAuthId = @PreAuthId;
        END
        ELSE IF @EventType = 'QUERY'
        BEGIN
            IF @st NOT IN ('REQUESTED', 'ENHANCE_REQUESTED', 'FINAL_REQUESTED') THROW 58041, 'A query can come only on a request that waits for the TPA.', 1;
            SET @to = 'QUERY';
            UPDATE dbo.IpdPreAuth SET PrevStatus = @st WHERE PreAuthId = @PreAuthId;
        END
        ELSE IF @EventType = 'QUERY_REPLY'
        BEGIN
            IF @st <> 'QUERY' THROW 58042, 'There is no open query to reply to.', 1;
            SET @to = ISNULL(@prev, 'REQUESTED');
            UPDATE dbo.IpdPreAuth SET PrevStatus = NULL WHERE PreAuthId = @PreAuthId;
        END
        ELSE IF @EventType = 'APPROVAL'
        BEGIN
            IF @stage NOT IN ('REQUESTED', 'ENHANCE_REQUESTED') THROW 58043, 'Approval (initial or enhancement) is recorded on a request that waits for the TPA.', 1;
            SET @to = 'APPROVED';
            UPDATE dbo.IpdPreAuth SET ApprovedAmount = @Amount, DecisionAt = ISNULL(DecisionAt, @EventAt), PrevStatus = NULL, EnhancementRequested = NULL,
                   TpaRefNo = ISNULL(TpaRefNo, @RefNo) WHERE PreAuthId = @PreAuthId;
        END
        ELSE IF @EventType = 'REJECTION'
        BEGIN
            IF @stage NOT IN ('REQUESTED', 'ENHANCE_REQUESTED', 'FINAL_REQUESTED') THROW 58044, 'A rejection is recorded on a request that waits for the TPA.', 1;
            -- an enhancement turned down keeps the approval; anything else closes the pre-auth (the patient pays, or claims reimbursement)
            SET @to = CASE WHEN @stage = 'ENHANCE_REQUESTED' AND @approved > 0 THEN 'APPROVED' ELSE 'REJECTED' END;
            UPDATE dbo.IpdPreAuth SET PrevStatus = NULL, EnhancementRequested = NULL,
                   DecisionAt = CASE WHEN @stage = 'REQUESTED' THEN ISNULL(DecisionAt, @EventAt) ELSE DecisionAt END,
                   FinalDecisionAt = CASE WHEN @stage = 'FINAL_REQUESTED' THEN @EventAt ELSE FinalDecisionAt END,
                   IsLive = CASE WHEN @to = 'REJECTED' THEN 0 ELSE 1 END WHERE PreAuthId = @PreAuthId;
        END
        ELSE IF @EventType = 'ENHANCE_REQUEST'
        BEGIN
            IF @st <> 'APPROVED' THROW 58045, 'An enhancement is asked after the first approval.', 1;
            IF @Amount <= @approved
            BEGIN
                SET @msg = CONCAT(N'The enhancement asks for a new total above the approved ₹', FORMAT(@approved, 'N2', 'en-IN'), N'.');
                THROW 58046, @msg, 1;
            END;
            SET @to = 'ENHANCE_REQUESTED';
            UPDATE dbo.IpdPreAuth SET EnhancementRequested = @Amount WHERE PreAuthId = @PreAuthId;
        END
        ELSE IF @EventType = 'FINAL_REQUEST'
        BEGIN
            IF @st NOT IN ('APPROVED', 'ENHANCE_REQUESTED') THROW 58047, 'Final authorisation is asked after the pre-authorisation is approved.', 1;
            SET @to = 'FINAL_REQUESTED';
            UPDATE dbo.IpdPreAuth SET FinalRequestedAmount = @Amount, FinalRequestedAt = @EventAt, EnhancementRequested = NULL WHERE PreAuthId = @PreAuthId;
        END
        ELSE IF @EventType = 'FINAL_APPROVAL'
        BEGIN
            IF @stage <> 'FINAL_REQUESTED' THROW 58048, 'Final authorisation is recorded after it is asked for (Final request).', 1;
            SET @to = 'FINAL_APPROVED';
            UPDATE dbo.IpdPreAuth SET FinalApprovedAmount = @Amount, FinalDecisionAt = @EventAt, PrevStatus = NULL WHERE PreAuthId = @PreAuthId;
        END
        ELSE IF @EventType = 'CANCEL'
        BEGIN
            SET @to = 'CANCELLED';
            UPDATE dbo.IpdPreAuth SET IsLive = 0, CancelReason = @Remarks, PrevStatus = NULL WHERE PreAuthId = @PreAuthId;
        END
        IF @RefNo IS NOT NULL AND @EventType IN ('APPROVAL', 'FINAL_APPROVAL', 'REQUEST')
            UPDATE dbo.IpdPreAuth SET TpaRefNo = ISNULL(TpaRefNo, @RefNo) WHERE PreAuthId = @PreAuthId;
        IF @DocumentId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.IpdDocument WHERE DocumentId = @DocumentId AND AdmissionId = @adm) SET @DocumentId = NULL;

        UPDATE dbo.IpdPreAuth SET Status = @to, ModifiedBy = @UserId, ModifiedDate = @now WHERE PreAuthId = @PreAuthId;
        INSERT dbo.IpdPreAuthEvent (PreAuthId, EventType, EventAt, Amount, RefNo, Remarks, FromStatus, ToStatus, DocumentId, CreatedBy)
        VALUES (@PreAuthId, @EventType, @EventAt, @Amount, @RefNo, @Remarks, @st, @to, @DocumentId, @UserId);
        IF @EventType <> 'NOTE'
            INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
            VALUES (@adm, 'PREAUTH', CONCAT(N'Pre-auth ', @no, N': ', LOWER(REPLACE(@EventType, '_', ' ')), CASE WHEN @Amount IS NOT NULL THEN N' ₹' + FORMAT(@Amount, 'N2', 'en-IN') ELSE N'' END,
                    ISNULL(N' - ' + LEFT(@Remarks, 200), N'')), @UserId);
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @PreAuthId AS PreAuthId, @to AS Status, @no AS PreAuthNo, @adm AS AdmissionId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO

-- submission: every mandatory document ticked; OPEN -> SUBMITTED
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdClaim_Submit
    @CompanyId INT, @BranchId INT, @UserId INT, @ClaimId INT, @SubmittedAt DATETIME = NULL, @Mode VARCHAR(20), @SubmissionRef NVARCHAR(100) = NULL, @Remarks NVARCHAR(500) = NULL,
    @RedFlagReason NVARCHAR(500) = NULL   -- 2695: needed when a red flag is found (Hospital Settings > IPD > TPA)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE(), @msg NVARCHAR(600);
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        DECLARE @st VARCHAR(20), @billAt DATETIME, @no NVARCHAR(40), @adm INT;
        SELECT @st = c.Status, @billAt = b.BillAt, @no = c.ClaimNo, @adm = c.AdmissionId FROM dbo.IpdClaim c WITH (UPDLOCK) JOIN dbo.IpdBill b ON b.BillId = c.BillId
        WHERE c.ClaimId = @ClaimId AND c.CompanyId = @CompanyId AND c.BranchId = @BranchId;
        IF @st IS NULL THROW 58060, 'The claim was not found in this branch.', 1;
        IF @st <> 'OPEN' THROW 58061, 'The claim is already submitted.', 1;
        SET @Mode = UPPER(LTRIM(RTRIM(@Mode)));
        IF @Mode NOT IN ('PORTAL', 'COURIER', 'EMAIL', 'HAND') THROW 58062, 'Choose how the claim is sent (portal, courier, e-mail or by hand).', 1;
        SET @SubmittedAt = ISNULL(@SubmittedAt, @now);
        IF @SubmittedAt > DATEADD(MINUTE, 5, @now) OR @SubmittedAt < DATEADD(DAY, -1, @billAt) THROW 58063, 'The submission date must be between the bill date and now.', 1;
        DECLARE @missing NVARCHAR(MAX) = (SELECT STRING_AGG(t.Name, N'; ') FROM dbo.IpdTpaChecklist k JOIN dbo.IpdTpaDocType t ON t.DocTypeId = k.DocTypeId
                                          WHERE k.ClaimId = @ClaimId AND t.IsMandatory = 1 AND k.IsDone = 0);
        IF @missing IS NOT NULL
        BEGIN
            SET @msg = LEFT(N'Tick or upload the mandatory documents first: ' + @missing, 600);
            THROW 58064, @msg, 1;
        END;
        -- 2695: red flags (short stay, re-admission, MLC, new policy, over approval, investigation, summary) need a reason
        SET @RedFlagReason = NULLIF(LTRIM(RTRIM(@RedFlagReason)), N'');
        DECLARE @flags NVARCHAR(MAX) = (SELECT STRING_AGG(Label, N'; ') FROM dbo.fn_Ipd_TpaRedFlags(@adm));
        IF @flags IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.fn_Ipd_TpaSettings(@BranchId, NULL) WHERE RedFlagCheck = 1)
        BEGIN
            IF @RedFlagReason IS NULL
            BEGIN
                SET @msg = LEFT(N'Red flags on this claim: ' + @flags + N'. Enter the reason to send it anyway.', 600);
                THROW 58351, @msg, 1;
            END
            INSERT dbo.IpdTpaCaseLog (AdmissionId, Kind, EventAt, Remarks, Extra, CreatedBy)
            VALUES (@adm, 'REDFLAG_OVERRIDE', @now, @RedFlagReason, LEFT(@flags, 400), @UserId);
        END
        UPDATE dbo.IpdClaim SET Status = 'SUBMITTED', SubmittedAt = @SubmittedAt, SubmissionMode = @Mode, SubmissionRef = NULLIF(LTRIM(RTRIM(@SubmissionRef)), N''),
               ModifiedBy = @UserId, ModifiedDate = @now WHERE ClaimId = @ClaimId;
        INSERT dbo.IpdClaimEvent (ClaimId, EventType, EventAt, RefNo, Remarks, CreatedBy)
        VALUES (@ClaimId, 'SUBMITTED', @SubmittedAt, NULLIF(LTRIM(RTRIM(@SubmissionRef)), N''), CONCAT(N'Sent by ', LOWER(@Mode), ISNULL(N' - ' + NULLIF(LTRIM(RTRIM(@Remarks)), N''), N'')), @UserId);
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @ClaimId AS ClaimId, @no AS ClaimNo;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO

-- settlement: amount received + TDS + disallowance (PATIENT = now payable by the patient, WRITEOFF = needs approval)
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdClaim_Settle
    @CompanyId INT, @BranchId INT, @UserId INT, @ClaimId INT, @SettledOn DATE, @Mode NVARCHAR(30) = NULL, @UtrNo NVARCHAR(60) = NULL,
    @Amount DECIMAL(18,2) = 0, @TdsAmount DECIMAL(18,2) = 0, @DisallowedAmount DECIMAL(18,2) = 0, @DisallowReason NVARCHAR(300) = NULL,
    @DisallowAction VARCHAR(10) = NULL, @Remarks NVARCHAR(300) = NULL,
    @DeductionCode VARCHAR(20) = NULL, @BatchRef NVARCHAR(60) = NULL, @Quiet BIT = 0, @ErrOut NVARCHAR(600) = NULL OUTPUT   -- 2695
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE(), @msg NVARCHAR(600);
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        DECLARE @st VARCHAR(20), @out DECIMAL(18,2), @billAt DATETIME, @claimNo NVARCHAR(40), @adm INT;
        SELECT @st = c.Status, @out = c.ClaimAmount - c.SettledAmount - c.TdsAmount - c.DisallowedAmount, @billAt = b.BillAt, @claimNo = c.ClaimNo, @adm = c.AdmissionId
        FROM dbo.IpdClaim c WITH (UPDLOCK) JOIN dbo.IpdBill b ON b.BillId = c.BillId
        WHERE c.ClaimId = @ClaimId AND c.CompanyId = @CompanyId AND c.BranchId = @BranchId;
        IF @st IS NULL THROW 58070, 'The claim was not found in this branch.', 1;
        IF @st NOT IN ('SUBMITTED', 'QUERY', 'PART_SETTLED') THROW 58071, 'Settlements are entered on a submitted claim (submit it first).', 1;
        SET @Amount = ISNULL(@Amount, 0); SET @TdsAmount = ISNULL(@TdsAmount, 0); SET @DisallowedAmount = ISNULL(@DisallowedAmount, 0);
        IF @Amount < 0 OR @TdsAmount < 0 OR @DisallowedAmount < 0 THROW 58072, 'Amounts cannot be negative.', 1;
        IF @Amount + @TdsAmount + @DisallowedAmount <= 0 THROW 58073, 'Enter the amount received, TDS or the disallowed amount.', 1;
        IF @Amount <> ROUND(@Amount, 2) OR @TdsAmount <> ROUND(@TdsAmount, 2) OR @DisallowedAmount <> ROUND(@DisallowedAmount, 2) THROW 58074, 'Amounts can have at most two decimals.', 1;
        IF @Amount + @TdsAmount + @DisallowedAmount > @out
        BEGIN
            SET @msg = CONCAT(N'Received + TDS + disallowed (₹', FORMAT(@Amount + @TdsAmount + @DisallowedAmount, 'N2', 'en-IN'), N') is more than the claim outstanding ₹', FORMAT(@out, 'N2', 'en-IN'), N'.');
            THROW 58075, @msg, 1;
        END;
        IF @SettledOn IS NULL OR @SettledOn > CAST(@now AS DATE) OR @SettledOn < CAST(@billAt AS DATE) THROW 58076, 'The settlement date must be between the bill date and today.', 1;
        DECLARE @modeName NVARCHAR(100) = NULL;
        IF @Amount > 0
        BEGIN
            SET @modeName = (SELECT TOP 1 MethodName FROM dbo.PaymentMethodMaster WHERE IsActive = 1 AND (UPPER(MethodCode) = UPPER(@Mode) OR MethodName = @Mode) AND UPPER(MethodCode) NOT IN ('POINTS', 'WALLET'));
            IF @modeName IS NULL THROW 58077, 'Choose how the money came (NEFT, RTGS, cheque ...).', 1;
            IF NULLIF(LTRIM(RTRIM(@UtrNo)), N'') IS NULL THROW 58078, 'Enter the UTR / cheque number of the payment.', 1;
        END;
        SET @DisallowAction = NULLIF(UPPER(LTRIM(RTRIM(@DisallowAction))), '');
        IF @DisallowedAmount > 0 AND (@DisallowAction IS NULL OR @DisallowAction NOT IN ('PATIENT', 'WRITEOFF'))
            THROW 58079, 'Choose what happens to the disallowed amount: collect from the patient, or write off (needs approval).', 1;
        IF @DisallowedAmount > 0 AND NULLIF(LTRIM(RTRIM(@DisallowReason)), N'') IS NULL THROW 58080, 'Enter the TPA''s reason for the disallowance.', 1;
        IF @DisallowedAmount = 0 SET @DisallowAction = NULL;
        -- 2695: reason of the deduction
        SET @DeductionCode = NULLIF(UPPER(LTRIM(RTRIM(@DeductionCode))), '');
        IF @DisallowedAmount > 0 AND (@DeductionCode IS NULL OR @DeductionCode NOT IN ('NONPAYABLE', 'ROOM', 'PACKAGE', 'COPAY', 'MOU', 'NOTNECESSARY', 'OTHER'))
            THROW 58352, 'Choose the reason of the deduction (non-payable, room / proportionate, package, co-pay, MoU discount, not necessary, other).', 1;
        IF @DisallowedAmount = 0 SET @DeductionCode = NULL;
        DECLARE @no NVARCHAR(40);
        EXEC dbo.usp_Ipd_NextNumber @BranchId = @BranchId, @DocType = 'TPS', @DocDate = @now, @DocNo = @no OUTPUT;
        INSERT dbo.IpdClaimSettlement (ClaimId, SettlementNo, SettledOn, Mode, UtrNo, Amount, TdsAmount, DisallowedAmount, DisallowReason, DisallowAction, Remarks, CreatedBy)
        VALUES (@ClaimId, @no, @SettledOn, @modeName, NULLIF(LTRIM(RTRIM(@UtrNo)), N''), @Amount, @TdsAmount, @DisallowedAmount, NULLIF(LTRIM(RTRIM(@DisallowReason)), N''),
                @DisallowAction, NULLIF(LTRIM(RTRIM(@Remarks)), N''), @UserId);
        DECLARE @sid INT = CAST(SCOPE_IDENTITY() AS INT), @t1 BIGINT, @t2 BIGINT, @wo INT = NULL;
        IF @Amount + @TdsAmount > 0 EXEC dbo.usp_Ipd_PostTpaLedger @Kind = 'SETTLE', @RefId = @sid, @UserId = @UserId, @TransactionId = @t1 OUTPUT;
        IF @DisallowAction = 'PATIENT' EXEC dbo.usp_Ipd_PostTpaLedger @Kind = 'TOPATIENT', @RefId = @sid, @UserId = @UserId, @TransactionId = @t2 OUTPUT;
        IF @DisallowAction = 'WRITEOFF'
        BEGIN
            INSERT dbo.IpdClaimWriteOff (ClaimId, SettlementId, Amount, Reason, RequestedBy) VALUES (@ClaimId, @sid, @DisallowedAmount, LTRIM(RTRIM(@DisallowReason)), @UserId);
            SET @wo = CAST(SCOPE_IDENTITY() AS INT);
            INSERT dbo.IpdClaimEvent (ClaimId, EventType, EventAt, Amount, Remarks, CreatedBy)
            VALUES (@ClaimId, 'WRITEOFF_REQUEST', @now, @DisallowedAmount, CONCAT(N'Write-off asked: ', LTRIM(RTRIM(@DisallowReason))), @UserId);
        END
        UPDATE dbo.IpdClaimSettlement SET ReceiptTxnId = @t1, PatientTxnId = @t2, WriteOffId = @wo, DeductionCode = @DeductionCode, BatchRef = NULLIF(LTRIM(RTRIM(@BatchRef)), N'') WHERE SettlementId = @sid;
        INSERT dbo.IpdClaimEvent (ClaimId, EventType, EventAt, Amount, RefNo, Remarks, CreatedBy)
        VALUES (@ClaimId, 'SETTLEMENT', CAST(@SettledOn AS DATETIME), @Amount, NULLIF(LTRIM(RTRIM(@UtrNo)), N''),
                CONCAT(N'Settlement ', @no, N': received ₹', FORMAT(@Amount, 'N2', 'en-IN'), N', TDS ₹', FORMAT(@TdsAmount, 'N2', 'en-IN'),
                       CASE WHEN @DisallowedAmount > 0 THEN CONCAT(N', disallowed ₹', FORMAT(@DisallowedAmount, 'N2', 'en-IN'),
                                 CASE @DisallowAction WHEN 'PATIENT' THEN N' (to the patient)' ELSE N' (write-off asked)' END) ELSE N'' END), @UserId);
        EXEC dbo.usp_Ipd_ClaimRefresh @ClaimId = @ClaimId;
        INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
        VALUES (@adm, 'TPA_SETTLE', CONCAT(N'Claim ', @claimNo, N' settlement ', @no, N' ₹', FORMAT(@Amount, 'N2', 'en-IN'),
                CASE WHEN @DisallowAction = 'PATIENT' THEN CONCAT(N'; ₹', FORMAT(@DisallowedAmount, 'N2', 'en-IN'), N' disallowed now payable by the patient') ELSE N'' END), @UserId);
        IF @tc = 0 COMMIT;
        IF @Quiet = 1 RETURN;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @sid AS SettlementId, @no AS SettlementNo, @wo AS WriteOffId,
               (SELECT Status FROM dbo.IpdClaim WHERE ClaimId = @ClaimId) AS ClaimStatus;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 AND @Quiet = 1 BEGIN SET @ErrOut = ERROR_MESSAGE(); RETURN; END;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO

-- 2695: bulk settlement - one payment (UTR) for many claims, all or nothing.
-- @Lines JSON: [{"ClaimId":1,"Amount":100,"Tds":10,"Disallowed":0,"DeductionCode":null,"Reason":null,"Action":null}, ...]
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdClaim_BulkSettle
    @CompanyId INT, @BranchId INT, @UserId INT, @SettledOn DATE, @Mode NVARCHAR(30), @UtrNo NVARCHAR(60), @Lines NVARCHAR(MAX), @Remarks NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @msg NVARCHAR(600);
    BEGIN TRY
        IF ISJSON(@Lines) <> 1 THROW 58360, 'The claim lines are not valid.', 1;
        IF NULLIF(LTRIM(RTRIM(@UtrNo)), N'') IS NULL THROW 58361, 'Enter the UTR / cheque number of the payment.', 1;
        DECLARE @L TABLE (Seq INT IDENTITY(1,1), ClaimId INT, Amount DECIMAL(18,2), Tds DECIMAL(18,2), Disallowed DECIMAL(18,2), DeductionCode VARCHAR(20), Reason NVARCHAR(300), Action VARCHAR(10));
        INSERT @L (ClaimId, Amount, Tds, Disallowed, DeductionCode, Reason, Action)
        SELECT ClaimId, ISNULL(Amount, 0), ISNULL(Tds, 0), ISNULL(Disallowed, 0), DeductionCode, Reason, Action
        FROM OPENJSON(@Lines) WITH (ClaimId INT, Amount DECIMAL(18,2), Tds DECIMAL(18,2), Disallowed DECIMAL(18,2), DeductionCode VARCHAR(20), Reason NVARCHAR(300), Action VARCHAR(10))
        WHERE ISNULL(Amount, 0) + ISNULL(Tds, 0) + ISNULL(Disallowed, 0) > 0;
        IF NOT EXISTS (SELECT 1 FROM @L) THROW 58362, 'Enter an amount on at least one claim.', 1;
        IF EXISTS (SELECT ClaimId FROM @L GROUP BY ClaimId HAVING COUNT(*) > 1) THROW 58363, 'A claim is listed twice.', 1;
        IF EXISTS (SELECT 1 FROM @L l LEFT JOIN dbo.IpdClaim k ON k.ClaimId = l.ClaimId AND k.CompanyId = @CompanyId AND k.BranchId = @BranchId WHERE k.ClaimId IS NULL)
            THROW 58366, 'A claim was not found in this branch.', 1;
        IF (SELECT COUNT(DISTINCT k.InsuranceTpaId) FROM @L l JOIN dbo.IpdClaim k ON k.ClaimId = l.ClaimId) > 1 THROW 58364, 'One payment settles the claims of one payer: pick claims of the same TPA / insurer.', 1;
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN bulk_sp;
        DECLARE @i INT = 1, @n INT = (SELECT MAX(Seq) FROM @L), @cid INT, @a DECIMAL(18,2), @t DECIMAL(18,2), @d DECIMAL(18,2), @dc VARCHAR(20), @r NVARCHAR(300), @ac VARCHAR(10), @err NVARCHAR(600);
        WHILE @i <= @n
        BEGIN
            SELECT @cid = ClaimId, @a = Amount, @t = Tds, @d = Disallowed, @dc = DeductionCode, @r = Reason, @ac = Action FROM @L WHERE Seq = @i;
            SET @err = NULL;
            EXEC dbo.usp_Api_IpdClaim_Settle @CompanyId = @CompanyId, @BranchId = @BranchId, @UserId = @UserId, @ClaimId = @cid, @SettledOn = @SettledOn,
                 @Mode = @Mode, @UtrNo = @UtrNo, @Amount = @a, @TdsAmount = @t, @DisallowedAmount = @d, @DisallowReason = @r, @DisallowAction = @ac,
                 @Remarks = @Remarks, @DeductionCode = @dc, @BatchRef = @UtrNo, @Quiet = 1, @ErrOut = @err OUTPUT;
            IF @err IS NOT NULL
            BEGIN
                SET @msg = LEFT(CONCAT(N'Claim ', (SELECT ClaimNo FROM dbo.IpdClaim WHERE ClaimId = @cid), N': ', @err), 600);
                THROW 58365, @msg, 1;
            END
            SET @i += 1;
        END
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @n AS Claims, (SELECT SUM(Amount) FROM @L) AS Received;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN bulk_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO
PRINT 'Script 2695 applied: TPA desk patches.';
GO
