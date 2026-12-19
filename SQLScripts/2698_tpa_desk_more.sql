-- =====================================================================================================================
-- 2698  TPA desk - more optional parts, each with a Hospital Settings > IPD switch (off by default = not used):
--   TpaMouLedger        a deduction with reason "MoU discount" goes to the ledger "TPA MoU Discount" (no patient, no write-off)
--   TpaSecondaryPayer   a second claim, to the admission's second payer (payer no. 2), for what the first payer left to the patient
--   TpaDoctorFeeAdjust  doctor fee adjustment asked against a claim deduction (register for the doctor payout team)
--   TpaClaimReopen      reopen a claim after reconsideration: part of the written-off amount is owed by the TPA again
--   TpaPatientWhatsApp  WhatsApp to the patient at each TPA status change (pre-auth sent, query, approved, rejected, final ...)
--   TpaStatusChip       TPA status chip on the bed board and in the IPD patient header (billing, discharge tabs)
--   TpaClaimPdf         one-click claim file PDF: claim summary + the uploaded documents in one PDF
--   TpaDayCareCycles    day-care cycles (chemo, dialysis) under one approval: each cycle admission links to it
-- Error numbers 58400 - 58449.
-- =====================================================================================================================
SET NOCOUNT ON;
GO

-- ── 1. switches ────────────────────────────────────────────────────────────────────────────────────────────────────
DECLARE @c NVARCHAR(60), @sql NVARCHAR(400);
DECLARE s CURSOR LOCAL FAST_FORWARD FOR SELECT value FROM STRING_SPLIT(N'TpaMouLedger,TpaSecondaryPayer,TpaDoctorFeeAdjust,TpaClaimReopen,TpaPatientWhatsApp,TpaStatusChip,TpaClaimPdf,TpaDayCareCycles', ',');
OPEN s; FETCH NEXT FROM s INTO @c;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF COL_LENGTH('dbo.HospitalSettings', @c) IS NULL
    BEGIN
        SET @sql = N'ALTER TABLE dbo.HospitalSettings ADD ' + QUOTENAME(@c) + N' BIT NOT NULL CONSTRAINT ' + QUOTENAME(N'DF_HospitalSettings_' + @c) + N' DEFAULT (0);';
        EXEC (@sql);
    END
    FETCH NEXT FROM s INTO @c;
END
CLOSE s; DEALLOCATE s;
GO

CREATE OR ALTER FUNCTION dbo.fn_Ipd_TpaOptions (@BranchId INT)
RETURNS TABLE
AS RETURN
(
    SELECT CAST(ISNULL(hs.TpaNonPayableCheck, 0) AS BIT) AS NonPayableCheck, CAST(ISNULL(hs.TpaRoomProportionate, 0) AS BIT) AS RoomProportionate,
           CAST(ISNULL(hs.TpaApprovalHeads, 0) AS BIT) AS ApprovalHeads, CAST(ISNULL(hs.TpaImplants, 0) AS BIT) AS Implants,
           CAST(ISNULL(hs.TpaDoctorQuery, 0) AS BIT) AS DoctorQuery, CAST(ISNULL(hs.TpaSentLog, 0) AS BIT) AS SentLog,
           CAST(ISNULL(hs.TpaPrints, 0) AS BIT) AS Prints, CAST(ISNULL(hs.TpaRemittanceUpload, 0) AS BIT) AS RemittanceUpload,
           -- 2698
           CAST(ISNULL(hs.TpaMouLedger, 0) AS BIT) AS MouLedger, CAST(ISNULL(hs.TpaSecondaryPayer, 0) AS BIT) AS SecondaryPayer,
           CAST(ISNULL(hs.TpaDoctorFeeAdjust, 0) AS BIT) AS DoctorFeeAdjust, CAST(ISNULL(hs.TpaClaimReopen, 0) AS BIT) AS ClaimReopen,
           CAST(ISNULL(hs.TpaPatientWhatsApp, 0) AS BIT) AS PatientWhatsApp, CAST(ISNULL(hs.TpaStatusChip, 0) AS BIT) AS StatusChip,
           CAST(ISNULL(hs.TpaClaimPdf, 0) AS BIT) AS ClaimPdf, CAST(ISNULL(hs.TpaDayCareCycles, 0) AS BIT) AS DayCareCycles
    FROM (SELECT 1 AS One) o
    OUTER APPLY (SELECT TOP 1 * FROM dbo.HospitalSettings x WHERE x.BranchID = @BranchId ORDER BY x.Id DESC) hs
);
GO

-- ── 2. columns and tables ──────────────────────────────────────────────────────────────────────────────────────────
IF COL_LENGTH('dbo.IpdClaim', 'PayerSeq') IS NULL
    ALTER TABLE dbo.IpdClaim ADD PayerSeq TINYINT NOT NULL CONSTRAINT DF_IpdClaim_PayerSeq DEFAULT (1),       -- 1 first payer, 2 second payer
                                 ParentClaimId INT NULL,                                                         -- the second payer's claim: the first payer's claim
                                 OpenTxnId BIGINT NULL,                                                          -- the second payer's claim: patient -> TPA 2 journal
                                 ReopenedAmount DECIMAL(18,2) NOT NULL CONSTRAINT DF_IpdClaim_Reopened DEFAULT (0);  -- written off, owed again after reopening
GO
-- one live claim per bill and payer
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_IpdClaim_Bill' AND object_id = OBJECT_ID('dbo.IpdClaim'))
   AND NOT EXISTS (SELECT 1 FROM sys.index_columns ic JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
                   JOIN sys.indexes i ON i.object_id = ic.object_id AND i.index_id = ic.index_id WHERE i.name = 'UX_IpdClaim_Bill' AND c.name = 'PayerSeq')
    DROP INDEX UX_IpdClaim_Bill ON dbo.IpdClaim;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_IpdClaim_Bill' AND object_id = OBJECT_ID('dbo.IpdClaim'))
    CREATE UNIQUE INDEX UX_IpdClaim_Bill ON dbo.IpdClaim (BillId, PayerSeq) WHERE IsLive = 1;
GO

-- MoU discount as a third way for a disallowance
IF EXISTS (SELECT 1 FROM sys.check_constraints cc WHERE cc.parent_object_id = OBJECT_ID('dbo.IpdClaimSettlement') AND cc.definition LIKE '%DisallowAction%' AND cc.definition NOT LIKE '%MOU%')
BEGIN
    DECLARE @ck SYSNAME = (SELECT name FROM sys.check_constraints cc WHERE cc.parent_object_id = OBJECT_ID('dbo.IpdClaimSettlement') AND cc.definition LIKE '%DisallowAction%');
    EXEC (N'ALTER TABLE dbo.IpdClaimSettlement DROP CONSTRAINT ' + @ck);
END
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints cc WHERE cc.parent_object_id = OBJECT_ID('dbo.IpdClaimSettlement') AND cc.definition LIKE '%DisallowAction%')
    ALTER TABLE dbo.IpdClaimSettlement ADD CONSTRAINT CK_IpdClaimSettlement_DisAction CHECK (DisallowAction IS NULL OR DisallowAction IN ('WRITEOFF', 'PATIENT', 'MOU'));
GO

-- ledger: TPA MoU Discount (indirect expense)
IF NOT EXISTS (SELECT 1 FROM dbo.Acc_LedgerMaster WHERE LedgerCode = 'IPD_TPA_MOU')
    INSERT dbo.Acc_LedgerMaster (LedgerName, LedgerGroupId, OpeningBalance, OpeningBalanceType, IsActive, CreatedDate, LedgerCode, LedgerType, IsSystem, Remarks)
    SELECT N'TPA MoU Discount', LedgerGroupId, 0, 'Dr', 1, GETDATE(), 'IPD_TPA_MOU', 'EXPENSE', 1, N'Discount agreed with the TPA / insurer (MoU) deducted from IPD claims (SQLScripts/2698).'
    FROM dbo.Acc_LedgerGroup WHERE GroupName = 'Indirect Expenses';
GO

IF OBJECT_ID('dbo.IpdClaimReopen', 'U') IS NULL
CREATE TABLE dbo.IpdClaimReopen (
    ReopenId    INT IDENTITY(1,1) CONSTRAINT PK_IpdClaimReopen PRIMARY KEY,
    ClaimId     INT NOT NULL,
    Amount      DECIMAL(18,2) NOT NULL CONSTRAINT CK_IpdClaimReopen_Amt CHECK (Amount > 0),
    Reason      NVARCHAR(400) NOT NULL,
    RefNo       NVARCHAR(100) NULL,           -- reconsideration / grievance / ombudsman reference
    TxnId       BIGINT NULL,
    CreatedBy   INT NULL,
    CreatedDate DATETIME NOT NULL CONSTRAINT DF_IpdClaimReopen_Date DEFAULT (GETDATE())
);
GO

IF OBJECT_ID('dbo.IpdTpaDoctorAdjust', 'U') IS NULL
CREATE TABLE dbo.IpdTpaDoctorAdjust (
    AdjustId     INT IDENTITY(1,1) CONSTRAINT PK_IpdTpaDoctorAdjust PRIMARY KEY,
    AdmissionId  INT NOT NULL,
    ClaimId      INT NULL,
    DoctorId     INT NOT NULL,
    Amount       DECIMAL(18,2) NOT NULL CONSTRAINT CK_IpdTpaDoctorAdjust_Amt CHECK (Amount > 0),
    Reason       NVARCHAR(400) NOT NULL,
    Status       VARCHAR(10) NOT NULL CONSTRAINT DF_IpdTpaDoctorAdjust_St DEFAULT ('PENDING')
                 CONSTRAINT CK_IpdTpaDoctorAdjust_St CHECK (Status IN ('PENDING', 'DONE', 'CANCELLED')),
    DoneRemarks  NVARCHAR(300) NULL,
    DecidedBy    INT NULL,
    DecidedAt    DATETIME NULL,
    CreatedBy    INT NULL,
    CreatedDate  DATETIME NOT NULL CONSTRAINT DF_IpdTpaDoctorAdjust_Date DEFAULT (GETDATE())
);
GO

IF OBJECT_ID('dbo.IpdTpaNotify', 'U') IS NULL
CREATE TABLE dbo.IpdTpaNotify (
    NotifyId     INT IDENTITY(1,1) CONSTRAINT PK_IpdTpaNotify PRIMARY KEY,
    AdmissionId  INT NOT NULL,
    BranchId     INT NOT NULL,
    TpaStatus    VARCHAR(30) NOT NULL,
    Mobile       NVARCHAR(30) NULL,
    MessageText  NVARCHAR(1000) NULL,
    State        VARCHAR(10) NOT NULL CONSTRAINT CK_IpdTpaNotify_State CHECK (State IN ('PENDING', 'SENDING', 'SENT', 'FAILED', 'SKIPPED')),
    Detail       NVARCHAR(400) NULL,
    CreatedAt    DATETIME NOT NULL CONSTRAINT DF_IpdTpaNotify_At DEFAULT (GETDATE()),
    SentAt       DATETIME NULL
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_IpdTpaNotify_Adm' AND object_id = OBJECT_ID('dbo.IpdTpaNotify'))
    CREATE INDEX IX_IpdTpaNotify_Adm ON dbo.IpdTpaNotify (AdmissionId, NotifyId DESC);
GO

IF COL_LENGTH('dbo.IpdPreAuth', 'CyclesApproved') IS NULL
    ALTER TABLE dbo.IpdPreAuth ADD CyclesApproved INT NULL;      -- day-care: cycles covered by this approval
GO
IF OBJECT_ID('dbo.IpdTpaCycle', 'U') IS NULL
CREATE TABLE dbo.IpdTpaCycle (
    AdmissionId     INT NOT NULL CONSTRAINT PK_IpdTpaCycle PRIMARY KEY,   -- the cycle's (day-care) admission
    ParentPreAuthId INT NOT NULL,                                         -- the approval it is under
    CycleNo         INT NOT NULL,
    PreAuthId       INT NOT NULL,                                         -- the approved pre-auth made on the cycle admission
    CreatedBy       INT NULL,
    CreatedDate     DATETIME NOT NULL CONSTRAINT DF_IpdTpaCycle_Date DEFAULT (GETDATE())
);
GO

-- ── 3. reopen a claim: part of the written-off amount owed by the TPA again (Dr TPA, Cr write-off ledger) ──────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdClaim_Reopen @CompanyId INT, @BranchId INT, @UserId INT, @ClaimId INT, @Amount DECIMAL(18,2), @Reason NVARCHAR(400), @RefNo NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE(), @msg NVARCHAR(600);
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        IF NOT EXISTS (SELECT 1 FROM dbo.fn_Ipd_TpaOptions(@BranchId) WHERE ClaimReopen = 1) THROW 58400, 'Reopening claims is switched off (Hospital Settings > IPD > TPA).', 1;
        SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
        IF @Reason IS NULL THROW 58401, 'Enter the reason (reconsideration / grievance outcome).', 1;
        DECLARE @st VARCHAR(20), @wo DECIMAL(18,2), @no NVARCHAR(40), @tpa INT, @adm INT, @billNo NVARCHAR(40), @tpaName NVARCHAR(200);
        SELECT @st = c.Status, @wo = c.WrittenOffAmount, @no = c.ClaimNo, @tpa = c.InsuranceTpaId, @adm = c.AdmissionId, @billNo = b.BillNo, @tpaName = t.Name
        FROM dbo.IpdClaim c WITH (UPDLOCK) JOIN dbo.IpdBill b ON b.BillId = c.BillId LEFT JOIN dbo.InsuranceTPAMaster t ON t.InsuranceTPA_ID = c.InsuranceTpaId
        WHERE c.ClaimId = @ClaimId AND c.CompanyId = @CompanyId AND c.BranchId = @BranchId AND c.IsLive = 1;
        IF @st IS NULL THROW 58402, 'The claim was not found in this branch.', 1;
        IF @st NOT IN ('SETTLED', 'PART_SETTLED') THROW 58403, 'Only a settled or part-settled claim can be reopened.', 1;
        IF ISNULL(@Amount, 0) <= 0 THROW 58404, 'Enter the amount the TPA will pay again.', 1;
        IF @Amount > @wo
        BEGIN
            SET @msg = CONCAT(N'Only the written-off amount (', FORMAT(@wo, 'N2'), N') can be reopened. An amount moved to the patient is collected from the patient.');
            THROW 58405, @msg, 1;
        END
        DECLARE @tpaL INT, @woL INT = (SELECT TOP 1 LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerCode = 'IPD_TPA_WRITEOFF'), @lines NVARCHAR(MAX), @tid BIGINT, @vno NVARCHAR(50), @narr NVARCHAR(400);
        IF @woL IS NULL THROW 58406, 'The ledger "TPA Claim Disallowance Written Off" is missing (run SQLScripts/2539).', 1;
        EXEC dbo.usp_Ipd_TpaLedger @InsuranceTpaId = @tpa, @LedgerId = @tpaL OUTPUT;
        INSERT dbo.IpdClaimReopen (ClaimId, Amount, Reason, RefNo, CreatedBy) VALUES (@ClaimId, @Amount, @Reason, NULLIF(LTRIM(RTRIM(@RefNo)), N''), @UserId);
        DECLARE @rid INT = CAST(SCOPE_IDENTITY() AS INT);
        SET @narr = CONCAT(N'Claim ', @no, N' reopened (bill ', @billNo, N') - ', @tpaName, N': ', LEFT(@Reason, 200));
        SET @lines = (SELECT * FROM (VALUES (@tpaL, @Amount, CAST(0 AS DECIMAL(18,2)), N'Owed again by the TPA'),
                                            (@woL, 0, @Amount, N'Write-off reversed')) v (LedgerId, Dr, Cr, Narration) FOR JSON PATH);
        EXEC dbo.usp_Acc_PostVoucher @VoucherTypeCode = 'JRN', @TransactionDate = @now, @CompanyId = @CompanyId, @BranchId = @BranchId, @ReferenceType = 'IPD_TPAREOPEN', @ReferenceId = @rid,
             @Narration = @narr, @PayeeName = @tpaName, @PaymentMode = NULL, @InstrumentNo = NULL, @LinesJson = @lines, @IsManual = 0, @UserId = @UserId,
             @TransactionId = @tid OUTPUT, @VoucherNo = @vno OUTPUT;
        UPDATE dbo.IpdClaimReopen SET TxnId = @tid WHERE ReopenId = @rid;
        UPDATE dbo.IpdClaim SET ReopenedAmount = ReopenedAmount + @Amount, ModifiedBy = @UserId, ModifiedDate = @now WHERE ClaimId = @ClaimId;
        INSERT dbo.IpdClaimEvent (ClaimId, EventType, EventAt, Amount, RefNo, Remarks, CreatedBy)
        VALUES (@ClaimId, 'REOPEN', @now, @Amount, NULLIF(LTRIM(RTRIM(@RefNo)), N''), CONCAT(N'Claim reopened: ', @Reason), @UserId);
        EXEC dbo.usp_Ipd_ClaimRefresh @ClaimId = @ClaimId;
        INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy) VALUES (@adm, 'TPA_SETTLE', CONCAT(N'Claim ', @no, N' reopened: ', LEFT(@Reason, 200)), @UserId);
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, (SELECT Status FROM dbo.IpdClaim WHERE ClaimId = @ClaimId) AS ClaimStatus;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO

-- ── 4. second payer's claim: for what the first payer moved to the patient (Dr TPA 2, Cr patient receivable) ─────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_SecondaryClaim @CompanyId INT, @BranchId INT, @UserId INT, @ClaimId INT, @Amount DECIMAL(18,2)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE(), @msg NVARCHAR(600);
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        IF NOT EXISTS (SELECT 1 FROM dbo.fn_Ipd_TpaOptions(@BranchId) WHERE SecondaryPayer = 1) THROW 58410, 'The second payer''s claim is switched off (Hospital Settings > IPD > TPA).', 1;
        DECLARE @adm INT, @bill INT, @seq TINYINT, @toPat DECIMAL(18,2), @st VARCHAR(20), @no1 NVARCHAR(40), @tpa2 INT, @policy NVARCHAR(100), @billAt DATETIME, @billNo NVARCHAR(40), @party NVARCHAR(250), @ip NVARCHAR(40);
        SELECT @adm = c.AdmissionId, @bill = c.BillId, @seq = c.PayerSeq, @toPat = c.ToPatientAmount, @st = c.Status, @no1 = c.ClaimNo, @billAt = b.BillAt, @billNo = b.BillNo,
               @party = LTRIM(RTRIM(CONCAT(p.FirstName, ' ', p.LastName))), @ip = a.IpNo
        FROM dbo.IpdClaim c JOIN dbo.IpdBill b ON b.BillId = c.BillId JOIN dbo.IpdAdmission a ON a.AdmissionId = c.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
        WHERE c.ClaimId = @ClaimId AND c.CompanyId = @CompanyId AND c.BranchId = @BranchId AND c.IsLive = 1;
        IF @adm IS NULL THROW 58411, 'The claim was not found in this branch.', 1;
        IF @seq <> 1 THROW 58412, 'Choose the first payer''s claim.', 1;
        IF @st NOT IN ('SETTLED', 'PART_SETTLED') OR ISNULL(@toPat, 0) <= 0 THROW 58413, 'The first payer has not moved any amount to the patient yet (settle the claim first).', 1;
        IF EXISTS (SELECT 1 FROM dbo.IpdClaim WITH (UPDLOCK) WHERE BillId = @bill AND PayerSeq = 2 AND IsLive = 1) THROW 58414, 'The second payer''s claim is already made.', 1;
        SELECT TOP 1 @tpa2 = InsuranceTpaId, @policy = PolicyNo FROM dbo.IpdAdmissionPayer WHERE AdmissionId = @adm AND Seq = 2 AND PayerType = 'INSURANCE' AND InsuranceTpaId IS NOT NULL;
        IF @tpa2 IS NULL THROW 58415, 'Add the second payer (insurance / TPA, payer no. 2) on the admission first.', 1;
        IF ISNULL(@Amount, 0) <= 0 OR @Amount > @toPat
        BEGIN
            SET @msg = CONCAT(N'The amount must be more than 0 and not more than what the first payer moved to the patient (', FORMAT(@toPat, 'N2'), N').');
            THROW 58416, @msg, 1;
        END
        DECLARE @no NVARCHAR(40), @cid INT;
        EXEC dbo.usp_Ipd_NextNumber @BranchId = @BranchId, @DocType = 'CLM', @DocDate = @now, @DocNo = @no OUTPUT;
        INSERT dbo.IpdClaim (CompanyId, BranchId, AdmissionId, BillId, PreAuthId, InsuranceTpaId, ClaimNo, TpaClaimRef, ClaimAmount, Status, CreatedBy, PayerSeq, ParentClaimId)
        VALUES (@CompanyId, @BranchId, @adm, @bill, NULL, @tpa2, @no, NULL, @Amount, 'OPEN', @UserId, 2, @ClaimId);
        SET @cid = CAST(SCOPE_IDENTITY() AS INT);
        INSERT dbo.IpdTpaChecklist (ClaimId, DocTypeId, IsDone)
        SELECT @cid, t.DocTypeId, 0 FROM dbo.IpdTpaDocType t WHERE t.CompanyId = @CompanyId AND t.IsActive = 1 AND t.Stage IN ('CLAIM', 'BOTH');
        -- the amount is no longer the patient's: patient receivable -> the second TPA
        DECLARE @recv INT = (SELECT TOP 1 LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerName = 'Patient Receivable'), @tpaL INT, @lines NVARCHAR(MAX), @tid BIGINT, @vno NVARCHAR(50),
                @tpaName NVARCHAR(200) = (SELECT Name FROM dbo.InsuranceTPAMaster WHERE InsuranceTPA_ID = @tpa2), @narr NVARCHAR(400);
        IF @recv IS NULL THROW 58417, 'The ledger "Patient Receivable" is missing.', 1;
        EXEC dbo.usp_Ipd_TpaLedger @InsuranceTpaId = @tpa2, @LedgerId = @tpaL OUTPUT;
        SET @narr = CONCAT(N'Second payer''s claim ', @no, N' (after ', @no1, N') - bill ', @billNo, N', ', @ip, N' - ', @party, N' - ', @tpaName);
        SET @lines = (SELECT * FROM (VALUES (@tpaL, @Amount, CAST(0 AS DECIMAL(18,2)), N'Claimed from the second payer'),
                                            (@recv, 0, @Amount, N'No longer payable by the patient')) v (LedgerId, Dr, Cr, Narration) FOR JSON PATH);
        EXEC dbo.usp_Acc_PostVoucher @VoucherTypeCode = 'JRN', @TransactionDate = @now, @CompanyId = @CompanyId, @BranchId = @BranchId, @ReferenceType = 'IPD_TPASECOND', @ReferenceId = @cid,
             @Narration = @narr, @PayeeName = @tpaName, @PaymentMode = NULL, @InstrumentNo = NULL, @LinesJson = @lines, @IsManual = 0, @UserId = @UserId,
             @TransactionId = @tid OUTPUT, @VoucherNo = @vno OUTPUT;
        UPDATE dbo.IpdClaim SET OpenTxnId = @tid WHERE ClaimId = @cid;
        INSERT dbo.IpdClaimEvent (ClaimId, EventType, EventAt, Amount, Remarks, CreatedBy)
        VALUES (@cid, 'CREATED', @now, @Amount, CONCAT(N'Second payer''s claim, for the amount ', @no1, N' moved to the patient.'), @UserId);
        EXEC dbo.usp_Ipd_ClaimRefresh @ClaimId = @cid;
        INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy) VALUES (@adm, 'TPA_SETTLE', CONCAT(N'Second payer''s claim ', @no, N' made (', @tpaName, N')'), @UserId);
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @cid AS ClaimId, @no AS ClaimNo;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO

-- ── 5. doctor fee adjustment (register; the doctor payout team marks it done) ────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_DoctorAdjustSave @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT,
    @AdjustId INT = NULL, @Action VARCHAR(10) = 'ADD', @ClaimId INT = NULL, @DoctorId INT = NULL, @Amount DECIMAL(18,2) = NULL, @Reason NVARCHAR(400) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM dbo.fn_Ipd_TpaOptions(@BranchId) WHERE DoctorFeeAdjust = 1) THROW 58420, 'Doctor fee adjustment is switched off (Hospital Settings > IPD > TPA).', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId) THROW 58421, 'The admission was not found in this branch.', 1;
        SET @Action = UPPER(ISNULL(@Action, 'ADD'));
        IF @Action = 'ADD'
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM dbo.DoctorMaster WHERE DoctorId = @DoctorId) THROW 58422, 'Choose the doctor.', 1;
            IF ISNULL(@Amount, 0) <= 0 THROW 58423, 'Enter the amount to adjust from the doctor''s fee.', 1;
            IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL THROW 58424, 'Enter the reason (the TPA deduction).', 1;
            IF @ClaimId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.IpdClaim WHERE ClaimId = @ClaimId AND AdmissionId = @AdmissionId) THROW 58425, 'The claim is not of this admission.', 1;
            INSERT dbo.IpdTpaDoctorAdjust (AdmissionId, ClaimId, DoctorId, Amount, Reason, CreatedBy) VALUES (@AdmissionId, @ClaimId, @DoctorId, @Amount, LTRIM(RTRIM(@Reason)), @UserId);
        END
        ELSE IF @Action IN ('DONE', 'CANCEL')
        BEGIN
            UPDATE dbo.IpdTpaDoctorAdjust SET Status = CASE @Action WHEN 'DONE' THEN 'DONE' ELSE 'CANCELLED' END, DoneRemarks = NULLIF(LTRIM(RTRIM(@Reason)), N''), DecidedBy = @UserId, DecidedAt = GETDATE()
            WHERE AdjustId = @AdjustId AND AdmissionId = @AdmissionId AND Status = 'PENDING';
            IF @@ROWCOUNT = 0 THROW 58426, 'The adjustment was not found or is already closed.', 1;
        END
        ELSE THROW 58427, 'Unknown action.', 1;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error;
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO

-- ── 6. day-care cycles under one approval ───────────────────────────────────────────────────────────────────────────
-- @Action CYCLES: set the cycles an approval covers (on its own admission); LINK: this admission is a cycle under @ParentPreAuthId
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_CycleSave @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @Action VARCHAR(10),
    @PreAuthId INT = NULL, @Cycles INT = NULL, @ParentPreAuthId INT = NULL, @Amount DECIMAL(18,2) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE(), @msg NVARCHAR(600);
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        IF NOT EXISTS (SELECT 1 FROM dbo.fn_Ipd_TpaOptions(@BranchId) WHERE DayCareCycles = 1) THROW 58430, 'Day-care cycles are switched off (Hospital Settings > IPD > TPA).', 1;
        DECLARE @patient INT = (SELECT PatientId FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId);
        IF @patient IS NULL THROW 58431, 'The admission was not found in this branch.', 1;
        SET @Action = UPPER(@Action);
        IF @Action = 'CYCLES'
        BEGIN
            IF ISNULL(@Cycles, 0) < 0 OR @Cycles > 60 THROW 58432, 'Enter the number of cycles (0 to 60).', 1;
            UPDATE dbo.IpdPreAuth SET CyclesApproved = NULLIF(@Cycles, 0), ModifiedBy = @UserId, ModifiedDate = @now
            WHERE PreAuthId = @PreAuthId AND AdmissionId = @AdmissionId AND IsLive = 1 AND Status IN ('APPROVED', 'FINAL_APPROVED', 'ENHANCE_REQUESTED', 'FINAL_REQUESTED');
            IF @@ROWCOUNT = 0 THROW 58433, 'The approved pre-auth of this admission was not found.', 1;
            IF @Cycles > 0 AND @Cycles < (SELECT COUNT(*) FROM dbo.IpdTpaCycle WHERE ParentPreAuthId = @PreAuthId) THROW 58434, 'More cycles are already linked than this number.', 1;
        END
        ELSE IF @Action = 'LINK'
        BEGIN
            IF EXISTS (SELECT 1 FROM dbo.IpdPreAuth WHERE AdmissionId = @AdmissionId AND IsLive = 1) THROW 58435, 'This admission already has its own pre-auth.', 1;
            DECLARE @pAdm INT, @pSt VARCHAR(20), @cyc INT, @appr DECIMAL(18,2), @tpa INT, @payer INT, @ref NVARCHAR(100), @pol NVARCHAR(100), @mem NVARCHAR(100), @diag NVARCHAR(500), @pno NVARCHAR(40),
                    @used INT, @usedAmt DECIMAL(18,2);
            SELECT @pAdm = p.AdmissionId, @pSt = p.Status, @cyc = p.CyclesApproved, @appr = COALESCE(p.FinalApprovedAmount, p.ApprovedAmount), @tpa = p.InsuranceTpaId, @payer = p.PayerId,
                   @ref = p.TpaRefNo, @pol = p.PolicyNo, @mem = p.MemberId, @diag = p.Diagnosis, @pno = p.PreAuthNo
            FROM dbo.IpdPreAuth p WITH (UPDLOCK) JOIN dbo.IpdAdmission a ON a.AdmissionId = p.AdmissionId
            WHERE p.PreAuthId = @ParentPreAuthId AND a.PatientId = @patient AND p.CompanyId = @CompanyId AND p.IsLive = 1;
            IF @pAdm IS NULL THROW 58436, 'Choose an approval of this patient.', 1;
            IF @pSt NOT IN ('APPROVED', 'FINAL_APPROVED') THROW 58437, 'The approval is not approved.', 1;
            IF ISNULL(@cyc, 0) = 0 THROW 58438, 'Enter the cycles that approval covers first (on its own admission).', 1;
            SELECT @used = COUNT(*), @usedAmt = ISNULL(SUM(COALESCE(x.ApprovedAmount, 0)), 0) FROM dbo.IpdTpaCycle c JOIN dbo.IpdPreAuth x ON x.PreAuthId = c.PreAuthId WHERE c.ParentPreAuthId = @ParentPreAuthId;
            IF @used >= @cyc THROW 58439, 'All the cycles of that approval are used. Ask the TPA for a new approval.', 1;
            IF ISNULL(@Amount, 0) <= 0 OR @Amount > @appr - @usedAmt
            BEGIN
                SET @msg = CONCAT(N'The amount for this cycle must be more than 0 and not more than the approval left (', FORMAT(@appr - @usedAmt, 'N2'), N').');
                THROW 58440, @msg, 1;
            END
            DECLARE @no NVARCHAR(40), @pid INT;
            EXEC dbo.usp_Ipd_NextNumber @BranchId = @BranchId, @DocType = 'IPA', @DocDate = @now, @DocNo = @no OUTPUT;
            INSERT dbo.IpdPreAuth (CompanyId, BranchId, AdmissionId, PayerId, InsuranceTpaId, PreAuthNo, TpaRefNo, PolicyNo, MemberId, Status, IsLive, Diagnosis, ApprovedAmount, RequestedAmount,
                                   RequestedAt, DecisionAt, Remarks, CreatedBy, CreatedDate)
            VALUES (@CompanyId, @BranchId, @AdmissionId, NULL, @tpa, @no, @ref, @pol, @mem, 'APPROVED', 1, @diag, @Amount, @Amount, @now, @now,
                    CONCAT(N'Day-care cycle ', @used + 1, N' of ', @cyc, N' under approval ', @pno, ISNULL(N' (TPA ref. ' + @ref + N')', N'')), @UserId, @now);
            SET @pid = CAST(SCOPE_IDENTITY() AS INT);
            INSERT dbo.IpdTpaCycle (AdmissionId, ParentPreAuthId, CycleNo, PreAuthId, CreatedBy) VALUES (@AdmissionId, @ParentPreAuthId, @used + 1, @pid, @UserId);
            INSERT dbo.IpdTpaCaseLog (AdmissionId, Kind, EventAt, Remarks, CreatedBy)
            VALUES (@AdmissionId, 'NOTE', @now, CONCAT(N'Day-care cycle ', @used + 1, N' of ', @cyc, N' under approval ', @pno, N' - ', FORMAT(@Amount, 'N2')), @UserId);
        END
        ELSE THROW 58441, 'Unknown action.', 1;
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO

-- ── 7. the case's more parts: 1 claims (payer no.), 2 doctor adjustments, 3 doctors, 4 cycles, 5 second payer ─────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_More @CompanyId INT, @AdmissionId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @patient INT, @branch INT, @cons INT;
    SELECT @patient = PatientId, @branch = BranchId, @cons = ConsultantDoctorId FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId;
    IF @patient IS NULL RETURN;
    SELECT c.ClaimId, c.ClaimNo, c.PayerSeq, c.Status, c.ClaimAmount, c.SettledAmount, c.TdsAmount, c.ToPatientAmount, c.WrittenOffAmount, c.ReopenedAmount, t.Name AS TpaName,
           CAST(CASE WHEN c.PayerSeq = 1 AND c.Status IN ('SETTLED', 'PART_SETTLED') AND c.ToPatientAmount > 0
                      AND NOT EXISTS (SELECT 1 FROM dbo.IpdClaim z WHERE z.BillId = c.BillId AND z.PayerSeq = 2 AND z.IsLive = 1) THEN 1 ELSE 0 END AS BIT) AS CanSecond
    FROM dbo.IpdClaim c LEFT JOIN dbo.InsuranceTPAMaster t ON t.InsuranceTPA_ID = c.InsuranceTpaId
    WHERE c.AdmissionId = @AdmissionId AND c.IsLive = 1 ORDER BY c.PayerSeq, c.ClaimId;
    SELECT j.AdjustId, j.ClaimId, cl.ClaimNo, j.DoctorId, d.FullName AS DoctorName, j.Amount, j.Reason, j.Status, j.DoneRemarks, j.CreatedDate, j.DecidedAt
    FROM dbo.IpdTpaDoctorAdjust j JOIN dbo.DoctorMaster d ON d.DoctorId = j.DoctorId LEFT JOIN dbo.IpdClaim cl ON cl.ClaimId = j.ClaimId
    WHERE j.AdmissionId = @AdmissionId ORDER BY j.AdjustId DESC;
    -- doctors of the stay: consultant and visiting doctors
    SELECT DISTINCT d.DoctorId, d.FullName AS DoctorName
    FROM dbo.DoctorMaster d
    WHERE d.DoctorId = @cons OR d.DoctorId IN (SELECT v.DoctorId FROM dbo.IpdCharge v WHERE v.AdmissionId = @AdmissionId AND v.DoctorId IS NOT NULL)
    ORDER BY d.FullName;
    -- cycles: this admission's own approval (cycles it covers, used) and the patient's approvals with cycles left
    SELECT p.PreAuthId, p.PreAuthNo, p.TpaRefNo, a.IpNo, p.AdmissionId, p.Status, p.CyclesApproved, COALESCE(p.FinalApprovedAmount, p.ApprovedAmount) AS Approved,
           (SELECT COUNT(*) FROM dbo.IpdTpaCycle c WHERE c.ParentPreAuthId = p.PreAuthId) AS CyclesUsed,
           (SELECT ISNULL(SUM(x.ApprovedAmount), 0) FROM dbo.IpdTpaCycle c JOIN dbo.IpdPreAuth x ON x.PreAuthId = c.PreAuthId WHERE c.ParentPreAuthId = p.PreAuthId) AS UsedAmount,
           CAST(CASE WHEN p.AdmissionId = @AdmissionId THEN 1 ELSE 0 END AS BIT) AS IsOwn,
           (SELECT CycleNo FROM dbo.IpdTpaCycle c WHERE c.AdmissionId = @AdmissionId AND c.ParentPreAuthId = p.PreAuthId) AS ThisCycleNo
    FROM dbo.IpdPreAuth p JOIN dbo.IpdAdmission a ON a.AdmissionId = p.AdmissionId
    WHERE a.PatientId = @patient AND p.IsLive = 1 AND p.Status IN ('APPROVED', 'FINAL_APPROVED', 'ENHANCE_REQUESTED', 'FINAL_REQUESTED')
      AND (p.AdmissionId = @AdmissionId OR ISNULL(p.CyclesApproved, 0) > 0)
      AND NOT EXISTS (SELECT 1 FROM dbo.IpdTpaCycle c WHERE c.PreAuthId = p.PreAuthId)      -- a cycle's own copy is not an approval to link to
    ORDER BY CASE WHEN p.AdmissionId = @AdmissionId THEN 0 ELSE 1 END, p.PreAuthId DESC;
    SELECT TOP 1 py.InsuranceTpaId, t.Name AS TpaName, py.PolicyNo
    FROM dbo.IpdAdmissionPayer py LEFT JOIN dbo.InsuranceTPAMaster t ON t.InsuranceTPA_ID = py.InsuranceTpaId
    WHERE py.AdmissionId = @AdmissionId AND py.Seq = 2 AND py.PayerType = 'INSURANCE' AND py.InsuranceTpaId IS NOT NULL;
END
GO

-- ── 8. status chips: bed board (all open cases of the branch) and the patient header (one admission) ────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_Chips @CompanyId INT, @BranchId INT, @AdmissionId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.fn_Ipd_TpaOptions(@BranchId) WHERE StatusChip = 1) RETURN;
    SELECT a.AdmissionId, s.Status, s.Overdue, s.DueAt
    FROM dbo.IpdAdmission a
    CROSS APPLY dbo.fn_Ipd_TpaState(a.AdmissionId) s
    WHERE a.CompanyId = @CompanyId AND a.BranchId = @BranchId AND (@AdmissionId IS NULL OR a.AdmissionId = @AdmissionId)
      AND (@AdmissionId IS NOT NULL OR a.Status NOT IN ('DISCHARGED', 'CANCELLED'))
      AND (a.PayerType = 'INSURANCE' OR EXISTS (SELECT 1 FROM dbo.IpdTpaCase k WHERE k.AdmissionId = a.AdmissionId))
      AND s.Status IS NOT NULL;
END
GO

-- ── 9. WhatsApp to the patient at each TPA status change (EMR.Web TpaWhatsAppWorker, every 5 minutes) ───────────────
-- A case seen for the first time is recorded without a message unless its status changed in the last 30 minutes, so
-- switching it on does not message every open case.
CREATE OR ALTER PROCEDURE dbo.usp_IpdTpa_NotifyDue @Take INT = 30
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE();
    DECLARE @S TABLE (AdmissionId INT, BranchId INT, Status VARCHAR(30), Since DATETIME, Mobile NVARCHAR(30), Txt NVARCHAR(1000), Last VARCHAR(30), HasRow BIT);
    INSERT @S
    SELECT a.AdmissionId, a.BranchId, s.Status, s.Since, NULLIF(LTRIM(RTRIM(p.PhoneNumber)), N''),
           CONCAT(N'Dear ', LTRIM(RTRIM(CONCAT(p.FirstName, ' ', p.LastName))), N', ',
                  CASE s.Status
                      WHEN 'PREAUTH_SENT'   THEN N'your cashless (pre-authorisation) request has been sent to your insurer / TPA.'
                      WHEN 'PREAUTH_QUERY'  THEN N'your insurer / TPA has asked a question on your cashless request. Our insurance desk is answering it; we may ask you for a document.'
                      WHEN 'APPROVED'       THEN CONCAT(N'your cashless request is approved', CASE WHEN pa.ApprovedAmount > 0 THEN CONCAT(N' for ', FORMAT(pa.ApprovedAmount, 'N0')) ELSE N'' END, N'.')
                      WHEN 'ENHANCE_SENT'   THEN N'a request to increase the approved amount has been sent to your insurer / TPA.'
                      WHEN 'FINAL_SENT'     THEN N'your final bill has been sent to your insurer / TPA for the final approval.'
                      WHEN 'FINAL_APPROVED' THEN N'the final approval from your insurer / TPA has been received. Please meet the billing desk for discharge.'
                      WHEN 'REJECTED'       THEN N'your insurer / TPA has not approved the cashless request. Please meet our insurance desk.'
                  END,
                  N' IP No. ', a.IpNo, N' - ', ISNULL(br.BranchName, N'')),
           l.TpaStatus, CAST(CASE WHEN l.NotifyId IS NULL THEN 0 ELSE 1 END AS BIT)
    FROM dbo.IpdAdmission a
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
    CROSS APPLY dbo.fn_Ipd_TpaOptions(a.BranchId) o
    CROSS APPLY dbo.fn_Ipd_TpaState(a.AdmissionId) s
    LEFT JOIN dbo.IpdPreAuth pa ON pa.PreAuthId = s.PreAuthId
    OUTER APPLY (SELECT TOP 1 n.NotifyId, n.TpaStatus FROM dbo.IpdTpaNotify n WHERE n.AdmissionId = a.AdmissionId ORDER BY n.NotifyId DESC) l
    WHERE o.PatientWhatsApp = 1 AND a.Status NOT IN ('CANCELLED') AND a.AdmissionAt >= DATEADD(DAY, -60, @now)
      AND (a.PayerType = 'INSURANCE' OR EXISTS (SELECT 1 FROM dbo.IpdTpaCase k WHERE k.AdmissionId = a.AdmissionId))
      AND s.Status IN ('PREAUTH_SENT', 'PREAUTH_QUERY', 'APPROVED', 'ENHANCE_SENT', 'FINAL_SENT', 'FINAL_APPROVED', 'REJECTED')
      AND ISNULL(l.TpaStatus, '') <> s.Status;
    INSERT dbo.IpdTpaNotify (AdmissionId, BranchId, TpaStatus, Mobile, MessageText, State, Detail)
    SELECT AdmissionId, BranchId, Status, Mobile, Txt,
           CASE WHEN HasRow = 0 AND ISNULL(Since, @now) < DATEADD(MINUTE, -30, @now) THEN 'SKIPPED' WHEN Mobile IS NULL THEN 'SKIPPED' ELSE 'PENDING' END,
           CASE WHEN HasRow = 0 AND ISNULL(Since, @now) < DATEADD(MINUTE, -30, @now) THEN N'Status before the switch was on' WHEN Mobile IS NULL THEN N'No mobile number' END
    FROM @S;
    -- claim the pending ones (once)
    UPDATE TOP (@Take) dbo.IpdTpaNotify SET State = 'SENDING'
    OUTPUT inserted.NotifyId, inserted.AdmissionId, inserted.BranchId, inserted.Mobile, inserted.MessageText
    WHERE State = 'PENDING';
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_IpdTpa_NotifyMark @NotifyId INT, @State VARCHAR(10), @Detail NVARCHAR(400) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.IpdTpaNotify SET State = @State, Detail = LEFT(@Detail, 400), SentAt = CASE WHEN @State = 'SENT' THEN GETDATE() END WHERE NotifyId = @NotifyId;
END
GO

-- ── 10. claim file (one-click PDF): 1 claim header, 2 documents (claim, its pre-auth, the admission's TPA documents) ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_ClaimFile @CompanyId INT, @BranchId INT, @ClaimId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @adm INT, @pa INT;
    SELECT @adm = AdmissionId, @pa = PreAuthId FROM dbo.IpdClaim WHERE ClaimId = @ClaimId AND CompanyId = @CompanyId AND BranchId = @BranchId;
    IF @adm IS NULL RETURN;
    SELECT c.ClaimId, c.ClaimNo, c.PayerSeq, c.TpaClaimRef, c.ClaimAmount, c.Status, c.SubmittedAt, c.SettledAmount, c.TdsAmount, c.DisallowedAmount,
           b.BillNo, b.BillAt, b.Net AS BillNet, a.IpNo, a.AdmissionAt, a.DischargeAt, LTRIM(RTRIM(CONCAT(p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode,
           t.Name AS TpaName, pa.PreAuthNo, pa.TpaRefNo AS PreAuthRef, COALESCE(pa.FinalApprovedAmount, pa.ApprovedAmount) AS Approved, pa.Diagnosis,
           py.PolicyNo, py.MemberId, k.Icd10Code, k.ProcedureCode, br.BranchName, d.FullName AS ConsultantName
    FROM dbo.IpdClaim c JOIN dbo.IpdBill b ON b.BillId = c.BillId JOIN dbo.IpdAdmission a ON a.AdmissionId = c.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT JOIN dbo.InsuranceTPAMaster t ON t.InsuranceTPA_ID = c.InsuranceTpaId LEFT JOIN dbo.IpdPreAuth pa ON pa.PreAuthId = c.PreAuthId
    LEFT JOIN dbo.IpdAdmissionPayer py ON py.AdmissionId = a.AdmissionId AND py.Seq = c.PayerSeq
    LEFT JOIN dbo.IpdTpaCase k ON k.AdmissionId = a.AdmissionId LEFT JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = a.ConsultantDoctorId
    WHERE c.ClaimId = @ClaimId;
    SELECT x.DocumentId, x.Title, x.FilePath, x.DocType, dt.Name AS DocTypeName, x.CreatedDate
    FROM dbo.IpdDocument x LEFT JOIN dbo.IpdTpaDocType dt ON dt.DocTypeId = x.TpaDocTypeId
    WHERE x.AdmissionId = @adm AND x.IsActive = 1 AND (x.ClaimId = @ClaimId OR (@pa IS NOT NULL AND x.PreAuthId = @pa) OR x.TpaDocTypeId IS NOT NULL)
    ORDER BY ISNULL(dt.SortOrder, 999), x.DocumentId;
    SELECT dt.Name, k.IsDone FROM dbo.IpdTpaChecklist k JOIN dbo.IpdTpaDocType dt ON dt.DocTypeId = k.DocTypeId WHERE k.ClaimId = @ClaimId ORDER BY ISNULL(dt.SortOrder, 999);
END
GO

-- ── 11. patched: settlement (MoU), TPA posting (MoU), claim totals (MoU, reopened, second payer) ──────────────────
-- ── 10. TPA postings: SETTLE (RefId = settlement: bank + TDS against the TPA), TOPATIENT (settlement: disallowance
--        moved to the patient), WRITEOFF (RefId = write-off, after approval) ───────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Ipd_PostTpaLedger @Kind VARCHAR(10), @RefId INT, @UserId INT = NULL, @TransactionId BIGINT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET @TransactionId = NULL;
    DECLARE @recv INT = (SELECT TOP 1 LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerName = 'Patient Receivable'),
            @bank INT = (SELECT TOP 1 LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerName = 'Bank Account'),
            @cash INT = (SELECT TOP 1 LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerName = 'Cash Account'),
            @tdsL INT = (SELECT TOP 1 LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerCode = 'IPD_TDS_RECV'),
            @woL INT = (SELECT TOP 1 LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerCode = 'IPD_TPA_WRITEOFF'),
            @mouL INT = (SELECT TOP 1 LedgerId FROM dbo.Acc_LedgerMaster WHERE LedgerCode = 'IPD_TPA_MOU');   -- 2698
    DECLARE @co INT, @br INT, @tpa INT, @tpaL INT, @tpaName NVARCHAR(200), @claimNo NVARCHAR(40), @billNo NVARCHAR(40), @ip NVARCHAR(40), @party NVARCHAR(250),
            @date DATETIME, @amt DECIMAL(18,2), @tds DECIMAL(18,2), @dis DECIMAL(18,2), @mode NVARCHAR(100), @utr NVARCHAR(60), @no NVARCHAR(40),
            @narr NVARCHAR(400), @lines NVARCHAR(MAX), @tid BIGINT, @vno NVARCHAR(50), @claim INT;
    IF @Kind IN ('SETTLE', 'TOPATIENT', 'MOU')
        SELECT @claim = s.ClaimId, @date = CAST(s.SettledOn AS DATETIME), @amt = s.Amount, @tds = s.TdsAmount, @dis = s.DisallowedAmount, @mode = s.Mode, @utr = s.UtrNo, @no = s.SettlementNo
        FROM dbo.IpdClaimSettlement s WHERE s.SettlementId = @RefId AND s.Status = 'POSTED';
    ELSE IF @Kind = 'WRITEOFF'
        SELECT @claim = w.ClaimId, @date = ISNULL(w.DecidedAt, GETDATE()), @dis = w.Amount, @no = CONCAT(N'WO-', w.WriteOffId)
        FROM dbo.IpdClaimWriteOff w WHERE w.WriteOffId = @RefId AND w.Status = 'APPROVED';
    ELSE THROW 58010, 'Unknown TPA posting.', 1;
    IF @claim IS NULL RETURN;
    SELECT @co = c.CompanyId, @br = c.BranchId, @tpa = c.InsuranceTpaId, @claimNo = c.ClaimNo, @billNo = b.BillNo, @ip = a.IpNo,
           @party = LTRIM(RTRIM(CONCAT(p.FirstName, ' ', p.LastName))), @tpaName = t.Name
    FROM dbo.IpdClaim c JOIN dbo.IpdBill b ON b.BillId = c.BillId JOIN dbo.IpdAdmission a ON a.AdmissionId = c.AdmissionId
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId LEFT JOIN dbo.InsuranceTPAMaster t ON t.InsuranceTPA_ID = c.InsuranceTpaId
    WHERE c.ClaimId = @claim;
    EXEC dbo.usp_Ipd_TpaLedger @InsuranceTpaId = @tpa, @LedgerId = @tpaL OUTPUT;

    IF @Kind = 'SETTLE'
    BEGIN
        IF ISNULL(@amt, 0) + ISNULL(@tds, 0) <= 0 RETURN;
        IF @tds > 0 AND @tdsL IS NULL THROW 58011, 'The ledger "TDS Receivable (TPA / Insurance)" is missing (run SQLScripts/2539).', 1;
        DECLARE @modeCode NVARCHAR(30) = (SELECT TOP 1 UPPER(MethodCode) FROM dbo.PaymentMethodMaster WHERE MethodName = @mode OR UPPER(MethodCode) = UPPER(@mode));
        DECLARE @modeL INT = dbo.fn_Acc_ModeLedger(@br, ISNULL(@modeCode, 'NEFT'), CASE WHEN @modeCode = 'CASH' THEN @cash ELSE @bank END);
        SET @narr = CONCAT(N'TPA settlement ', @no, N' - claim ', @claimNo, N' (bill ', @billNo, N', ', @ip, N' - ', @party, N') - ', @tpaName, ISNULL(N' - UTR ' + @utr, N''));
        SET @lines = (SELECT LedgerId, Dr, Cr, Narration FROM (VALUES
                        (@modeL, @amt, CAST(0 AS DECIMAL(18,2)), N'Received from the TPA'),
                        (@tdsL, @tds, 0, N'TDS deducted by the TPA'),
                        (@tpaL, 0, @amt + @tds, N'Claim ' + @claimNo + N' settled')) v (LedgerId, Dr, Cr, Narration)
                      WHERE Dr > 0 OR Cr > 0 FOR JSON PATH);
        DECLARE @vt VARCHAR(5) = CASE WHEN @amt > 0 THEN 'RCT' ELSE 'JRN' END;
        EXEC dbo.usp_Acc_PostVoucher @VoucherTypeCode = @vt, @TransactionDate = @date, @CompanyId = @co, @BranchId = @br,
             @ReferenceType = 'IPD_TPASETTLE', @ReferenceId = @RefId, @Narration = @narr, @PayeeName = @tpaName, @PaymentMode = @modeCode, @InstrumentNo = @utr,
             @LinesJson = @lines, @IsManual = 0, @UserId = @UserId, @TransactionId = @tid OUTPUT, @VoucherNo = @vno OUTPUT;
    END
    ELSE
    BEGIN
        IF ISNULL(@dis, 0) <= 0 RETURN;
        IF @Kind = 'TOPATIENT' AND @recv IS NULL THROW 58012, 'The ledger "Patient Receivable" is missing.', 1;
        IF @Kind = 'MOU' AND @mouL IS NULL THROW 58014, 'The ledger "TPA MoU Discount" is missing (run SQLScripts/2698).', 1;
        IF @Kind = 'WRITEOFF' AND @woL IS NULL THROW 58013, 'The ledger "TPA Claim Disallowance Written Off" is missing (run SQLScripts/2539).', 1;
        SET @narr = CASE WHEN @Kind = 'MOU' THEN CONCAT(N'Claim ', @claimNo, N' MoU discount - bill ', @billNo, N', ', @ip, N' - ', @party, N' (', @tpaName, N')')
                         WHEN @Kind = 'TOPATIENT'
                         THEN CONCAT(N'Claim ', @claimNo, N' disallowance recovered from the patient - bill ', @billNo, N', ', @ip, N' - ', @party, N' (', @tpaName, N')')
                         ELSE CONCAT(N'Claim ', @claimNo, N' disallowance written off - bill ', @billNo, N', ', @ip, N' - ', @party, N' (', @tpaName, N')') END;
        SET @lines = (SELECT * FROM (VALUES (CASE @Kind WHEN 'TOPATIENT' THEN @recv WHEN 'MOU' THEN @mouL ELSE @woL END, @dis, CAST(0 AS DECIMAL(18,2)),
                                             CASE @Kind WHEN 'TOPATIENT' THEN N'Now payable by the patient' WHEN 'MOU' THEN N'MoU discount' ELSE N'Written off' END),
                                            (@tpaL, 0, @dis, N'Disallowed by the TPA')) v (LedgerId, Dr, Cr, Narration) FOR JSON PATH);
        IF @Kind = 'MOU' SET @party = @tpaName;
        DECLARE @rt NVARCHAR(30) = CASE @Kind WHEN 'TOPATIENT' THEN 'IPD_TPAPATIENT' WHEN 'MOU' THEN 'IPD_TPAMOU' ELSE 'IPD_TPAWRITEOFF' END;
        EXEC dbo.usp_Acc_PostVoucher @VoucherTypeCode = 'JRN', @TransactionDate = @date, @CompanyId = @co, @BranchId = @br, @ReferenceType = @rt, @ReferenceId = @RefId,
             @Narration = @narr, @PayeeName = @party, @PaymentMode = NULL, @InstrumentNo = NULL, @LinesJson = @lines, @IsManual = 0, @UserId = @UserId,
             @TransactionId = @tid OUTPUT, @VoucherNo = @vno OUTPUT;
    END
    SET @TransactionId = @tid;
END;
GO

-- ── 11. claim totals and status from its settlements / write-offs ──────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Ipd_ClaimRefresh @ClaimId INT
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE c SET
        SettledAmount = x.Settled, TdsAmount = x.Tds, ToPatientAmount = x.ToPatient,
        WrittenOffAmount = w.WrittenOff - c.ReopenedAmount,
        DisallowedAmount = x.ToPatient + x.Mou + w.WrittenOff - c.ReopenedAmount + w.Pending,
        LastSettledAt = x.LastOn,
        Status = CASE WHEN c.Status IN ('CANCELLED', 'OPEN') THEN c.Status
                      WHEN c.ClaimAmount - x.Settled - x.Tds - (x.ToPatient + x.Mou + w.WrittenOff - c.ReopenedAmount + w.Pending) <= 0 THEN 'SETTLED'
                      WHEN c.Status = 'QUERY' THEN 'QUERY'
                      WHEN x.Settled + x.Tds + x.ToPatient + x.Mou + w.WrittenOff + w.Pending > 0 THEN 'PART_SETTLED'
                      ELSE 'SUBMITTED' END,
        ModifiedDate = GETDATE()
    FROM dbo.IpdClaim c
    CROSS APPLY (SELECT CAST(ISNULL(SUM(s.Amount), 0) AS DECIMAL(18,2)) AS Settled, CAST(ISNULL(SUM(s.TdsAmount), 0) AS DECIMAL(18,2)) AS Tds,
                        CAST(ISNULL(SUM(CASE WHEN s.DisallowAction = 'PATIENT' THEN s.DisallowedAmount ELSE 0 END), 0) AS DECIMAL(18,2)) AS ToPatient,
                        CAST(ISNULL(SUM(CASE WHEN s.DisallowAction = 'MOU' THEN s.DisallowedAmount ELSE 0 END), 0) AS DECIMAL(18,2)) AS Mou,   -- 2698
                        (SELECT MAX(z.SettledOn) FROM dbo.IpdClaimSettlement z WHERE z.ClaimId = c.ClaimId AND z.Status = 'POSTED') AS LastOn
                 FROM dbo.IpdClaimSettlement s WHERE s.ClaimId = c.ClaimId AND s.Status = 'POSTED') x
    CROSS APPLY (SELECT CAST(ISNULL(SUM(CASE WHEN o.Status = 'APPROVED' THEN o.Amount ELSE 0 END), 0) AS DECIMAL(18,2)) AS WrittenOff,
                        CAST(ISNULL(SUM(CASE WHEN o.Status = 'PENDING' THEN o.Amount ELSE 0 END), 0) AS DECIMAL(18,2)) AS Pending
                 FROM dbo.IpdClaimWriteOff o WHERE o.ClaimId = c.ClaimId) w
    WHERE c.ClaimId = @ClaimId;
    -- the bill: what the TPA no longer owes and the patient now does
    -- 2698: with a second payer: what the first payer moved to the patient, less the second payer's claim, plus what the second moved
    UPDATE b SET PayerToPatient = ISNULL(z.ToPat, 0)
    FROM dbo.IpdBill b JOIN dbo.IpdClaim c ON c.BillId = b.BillId
    OUTER APPLY (SELECT SUM(CASE WHEN y.PayerSeq = 1 THEN y.ToPatientAmount ELSE y.ToPatientAmount - y.ClaimAmount END) AS ToPat
                 FROM dbo.IpdClaim y WHERE y.BillId = c.BillId AND y.IsLive = 1 AND y.Status <> 'CANCELLED') z
    WHERE c.ClaimId = @ClaimId;
END;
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
        IF @DisallowedAmount > 0 AND (@DisallowAction IS NULL OR @DisallowAction NOT IN ('PATIENT', 'WRITEOFF', 'MOU'))
            THROW 58079, 'Choose what happens to the disallowed amount: collect from the patient, or write off (needs approval).', 1;
        IF @DisallowedAmount > 0 AND NULLIF(LTRIM(RTRIM(@DisallowReason)), N'') IS NULL THROW 58080, 'Enter the TPA''s reason for the disallowance.', 1;
        IF @DisallowedAmount = 0 SET @DisallowAction = NULL;
        -- 2695: reason of the deduction
        SET @DeductionCode = NULLIF(UPPER(LTRIM(RTRIM(@DeductionCode))), '');
        IF @DisallowedAmount > 0 AND (@DeductionCode IS NULL OR @DeductionCode NOT IN ('NONPAYABLE', 'ROOM', 'PACKAGE', 'COPAY', 'MOU', 'NOTNECESSARY', 'OTHER'))
            THROW 58352, 'Choose the reason of the deduction (non-payable, room / proportionate, package, co-pay, MoU discount, not necessary, other).', 1;
        IF @DisallowedAmount = 0 SET @DeductionCode = NULL;
        -- 2698: MoU discount goes to the ledger "TPA MoU Discount" (Hospital Settings > IPD > TPA)
        IF @DeductionCode = 'MOU' AND EXISTS (SELECT 1 FROM dbo.fn_Ipd_TpaOptions(@BranchId) WHERE MouLedger = 1) SET @DisallowAction = 'MOU';
        DECLARE @no NVARCHAR(40);
        EXEC dbo.usp_Ipd_NextNumber @BranchId = @BranchId, @DocType = 'TPS', @DocDate = @now, @DocNo = @no OUTPUT;
        INSERT dbo.IpdClaimSettlement (ClaimId, SettlementNo, SettledOn, Mode, UtrNo, Amount, TdsAmount, DisallowedAmount, DisallowReason, DisallowAction, Remarks, CreatedBy)
        VALUES (@ClaimId, @no, @SettledOn, @modeName, NULLIF(LTRIM(RTRIM(@UtrNo)), N''), @Amount, @TdsAmount, @DisallowedAmount, NULLIF(LTRIM(RTRIM(@DisallowReason)), N''),
                @DisallowAction, NULLIF(LTRIM(RTRIM(@Remarks)), N''), @UserId);
        DECLARE @sid INT = CAST(SCOPE_IDENTITY() AS INT), @t1 BIGINT, @t2 BIGINT, @wo INT = NULL;
        IF @Amount + @TdsAmount > 0 EXEC dbo.usp_Ipd_PostTpaLedger @Kind = 'SETTLE', @RefId = @sid, @UserId = @UserId, @TransactionId = @t1 OUTPUT;
        IF @DisallowAction = 'MOU' EXEC dbo.usp_Ipd_PostTpaLedger @Kind = 'MOU', @RefId = @sid, @UserId = @UserId, @TransactionId = @t2 OUTPUT;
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
                                 CASE @DisallowAction WHEN 'PATIENT' THEN N' (to the patient)' WHEN 'MOU' THEN N' (MoU discount)' ELSE N' (write-off asked)' END) ELSE N'' END), @UserId);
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

-- ── 12. page endpoints ──────────────────────────────────────────────────────────────────────────────────────────────
DECLARE @map TABLE (PageCode NVARCHAR(40), Control VARCHAR(30), Method VARCHAR(6), Controller NVARCHAR(60), Action NVARCHAR(60));
INSERT @map VALUES (N'IPD.TPADESK', 'VIEW', 'GET', N'IpdTpaDesk', N'MoreData'), (N'IPD.TPADESK', 'VIEW', 'GET', N'IpdTpaDesk', N'ClaimPdf'),
                   (N'IPD.TPADESK', 'CASE', 'POST', N'IpdTpaDesk', N'DoctorAdjustSave'), (N'IPD.TPADESK', 'CASE', 'POST', N'IpdTpaDesk', N'CycleSave'),
                   (N'IPD.TPASETTLE', 'SETTLE', 'POST', N'IpdTpaDesk', N'ClaimReopen'), (N'IPD.TPASETTLE', 'SETTLE', 'POST', N'IpdTpaDesk', N'SecondaryClaim'),
                   (N'IPD.BEDBOARD', 'VIEW', 'GET', N'IpdBeds', N'TpaChips');
DECLARE @pc NVARCHAR(40), @cc VARCHAR(30), @m VARCHAR(6), @ctr NVARCHAR(60), @a NVARCHAR(60), @page INT, @ctl INT;
DECLARE e CURSOR LOCAL FAST_FORWARD FOR SELECT PageCode, Control, Method, Controller, Action FROM @map;
OPEN e; FETCH NEXT FROM e INTO @pc, @cc, @m, @ctr, @a;
WHILE @@FETCH_STATUS = 0
BEGIN
    SELECT @page = Page_ID FROM dbo.PageMaster WHERE Page_Code = @pc AND CompanyId = 1;
    SELECT @ctl = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = @cc;
    IF @ctl IS NULL BEGIN DECLARE @err NVARCHAR(200) = CONCAT(N'Page ', @pc, N' control ', @cc, N' is missing.'); THROW 58449, @err, 1; END
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = @m, @Controller = @ctr, @Action = @a, @Source = 'SEED';
    SELECT @page = NULL, @ctl = NULL;
    FETCH NEXT FROM e INTO @pc, @cc, @m, @ctr, @a;
END
CLOSE e; DEALLOCATE e;
GO
PRINT 'Script 2698 applied: TPA desk - MoU ledger, second payer, doctor fee adjustment, reopen, WhatsApp, chips, claim PDF, day-care cycles.';
GO
