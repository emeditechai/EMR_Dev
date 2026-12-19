-- ============================================================================================================
-- Migration: 2694_tpa_desk_procedures.sql  (2026-12-19)
-- TPA cashless plan, phases 2-9 (simple form): procedures of IPD > Insurance Desk, the TPA case page and TPA MIS.
--   usp_Api_IpdTpa_Desk        worklist of insurance admissions: status tiles, one row each with status, clock, approved /
--                              bill so far / balance with the warning %, step; overdue first; branch or all branches
--   usp_Api_IpdTpa_Case        one case: header, settings, timeline (pre-auth + claim events + case log), red flags, gaps
--   usp_Api_IpdTpa_CaseSave    intimation, policy check, consent, ICD-10 / procedure codes, investigation status, owner
--   usp_Api_IpdTpa_LogAdd      note, shift handover, investigator visit, financial counselling, grievance
--   usp_Api_IpdTpa_ConvertToCash  rejected / short approval: payer to cash, default tariff (re-price), pre-auth cancelled
--   usp_Api_IpdTpa_Mis         turnaround per TPA, deductions by reason, pending lists, receivable
-- Needs 2693. Error numbers 58300-58349. Safe to re-run. Applied on Dev_EMR.
-- ============================================================================================================
SET NOCOUNT ON;
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ── the desk worklist ──────────────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_Desk
    @CompanyId INT, @BranchId INT, @AllBranches BIT = 0, @Status VARCHAR(30) = NULL, @InsuranceTpaId INT = NULL,
    @OverdueOnly BIT = 0, @WardId INT = NULL, @Search NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE(), @like NVARCHAR(110) = N'%' + NULLIF(LTRIM(RTRIM(@Search)), N'') + N'%';
    CREATE TABLE #d (AdmissionId INT PRIMARY KEY, BranchId INT, IpNo NVARCHAR(40), AdmissionAt DATETIME, AdmissionType VARCHAR(20), IsOpen BIT, AdmissionStatus VARCHAR(20),
        PatientCode NVARCHAR(40), PatientName NVARCHAR(250), DoctorName NVARCHAR(150), WardId INT, WardName NVARCHAR(150), BedNumber NVARCHAR(40),
        InsuranceTpaId INT, PayerName NVARCHAR(200), PayerKind NVARCHAR(30), TpaRefNo NVARCHAR(60), Status VARCHAR(30), Step INT, Since DATETIME, DueAt DATETIME,
        Overdue BIT, MinutesInStatus INT, Approved DECIMAL(18,2), BillSoFar DECIMAL(18,2), WarnPercent INT, OwnerName NVARCHAR(150), RedFlags INT, BranchName NVARCHAR(150));
    INSERT #d
    SELECT a.AdmissionId, a.BranchId, a.IpNo, a.AdmissionAt, a.AdmissionType, a.IsOpen, a.Status, pt.PatientCode,
           LTRIM(RTRIM(CONCAT(NULLIF(pt.Salutation, '') + ' ', pt.FirstName, ' ', pt.LastName))), d.FullName, w.WardId, w.WardName, bd.BedNumber,
           s.InsuranceTpaId, ins.Name, ins.Type, pa.TpaRefNo, s.Status, s.Step, s.Since, s.DueAt, s.Overdue, s.MinutesInStatus,
           ISNULL(au.Authorised, 0), CAST(CASE WHEN b.BillId IS NOT NULL THEN b.Net ELSE lt.Net END AS DECIMAL(18,2)), st.WarnPercent, uo.FullName,
           (SELECT COUNT(*) FROM dbo.fn_Ipd_TpaRedFlags(a.AdmissionId)), br.BranchName
    FROM dbo.IpdAdmission a
    JOIN dbo.PatientMaster pt ON pt.PatientId = a.PatientId
    LEFT JOIN dbo.IpdTpaCase c ON c.AdmissionId = a.AdmissionId
    CROSS APPLY dbo.fn_Ipd_TpaState(a.AdmissionId) s
    CROSS APPLY dbo.fn_Ipd_TpaSettings(a.BranchId, s.InsuranceTpaId) st
    LEFT JOIN dbo.InsuranceTPAMaster ins ON ins.InsuranceTPA_ID = s.InsuranceTpaId
    LEFT JOIN dbo.IpdPreAuth pa ON pa.PreAuthId = s.PreAuthId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = a.ConsultantDoctorId
    LEFT JOIN dbo.BedMaster bd ON bd.BedId = a.CurrentBedId
    LEFT JOIN dbo.WardMaster w ON w.WardId = bd.WardId
    LEFT JOIN dbo.IpdBill b ON b.BillId = a.BillId AND b.Status = 'FINAL'
    LEFT JOIN dbo.Users uo ON uo.Id = c.OwnerUserId
    LEFT JOIN dbo.BranchMaster br ON br.BranchId = a.BranchId
    OUTER APPLY (SELECT TOP 1 Authorised FROM dbo.fn_Ipd_PreAuthAuthorised(a.AdmissionId)) au
    OUTER APPLY (SELECT TOP 1 Net FROM dbo.fn_Ipd_LiveTotal(a.AdmissionId, @now) WHERE b.BillId IS NULL) lt
    WHERE a.CompanyId = @CompanyId AND (@AllBranches = 1 OR a.BranchId = @BranchId)
      AND a.Status <> 'CANCELLED' AND (a.PayerType = 'INSURANCE' OR c.AdmissionId IS NOT NULL)
      AND a.AdmissionAt >= DATEADD(DAY, -365, @now)
      AND (a.IsOpen = 1 OR s.Status NOT IN ('SETTLED', 'CASH', 'REJECTED'));

    -- 1 rows (after filters), overdue first, then the oldest clock
    SELECT x.*, CAST(CASE WHEN x.Approved > 0 THEN ROUND(x.BillSoFar * 100.0 / x.Approved, 0) END AS INT) AS UsedPercent,
           CAST(x.Approved - x.BillSoFar AS DECIMAL(18,2)) AS Balance,
           (SELECT OpenQueries FROM dbo.fn_Ipd_TpaDoctorQueriesOpen(x.AdmissionId)) AS DoctorQueries,   -- 2697 option
           CAST(CASE WHEN x.Approved > 0 AND x.BillSoFar >= x.Approved THEN 2 WHEN x.Approved > 0 AND x.BillSoFar * 100.0 >= x.Approved * x.WarnPercent THEN 1 ELSE 0 END AS INT) AS LimitLevel
    FROM #d x
    WHERE (@Status IS NULL OR x.Status IN (SELECT value FROM STRING_SPLIT(@Status, ',')))
      AND (@InsuranceTpaId IS NULL OR x.InsuranceTpaId = @InsuranceTpaId)
      AND (ISNULL(@OverdueOnly, 0) = 0 OR x.Overdue = 1)
      AND (@WardId IS NULL OR x.WardId = @WardId)
      AND (@like IS NULL OR x.IpNo LIKE @like OR x.PatientCode LIKE @like OR x.PatientName LIKE @like OR x.TpaRefNo LIKE @like)
    ORDER BY x.Overdue DESC, CASE WHEN x.DueAt IS NULL THEN 1 ELSE 0 END, x.DueAt, x.Since;
    -- 2 tiles: count per status, overdue, near / over the limit (whole worklist, not filtered)
    SELECT Status, COUNT(*) AS Cnt FROM #d GROUP BY Status;
    SELECT SUM(CAST(Overdue AS INT)) AS Overdue,
           SUM(CASE WHEN Approved > 0 AND BillSoFar * 100.0 >= Approved * WarnPercent THEN 1 ELSE 0 END) AS NearLimit,
           COUNT(*) AS Total
    FROM #d;
END
GO

-- ── one case ───────────────────────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_Case @CompanyId INT, @AdmissionId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE();
    IF NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId) RETURN;
    -- 1 header
    SELECT a.AdmissionId, a.BranchId, a.IpNo, a.AdmissionAt, a.AdmissionType, a.IsOpen, a.Status AS AdmissionStatus, a.PayerType, a.IsMlc, a.DischargeAt,
           pt.PatientCode, LTRIM(RTRIM(CONCAT(NULLIF(pt.Salutation, '') + ' ', pt.FirstName, ' ', pt.LastName))) AS PatientName,
           d.FullName AS DoctorName, w.WardName, bd.BedNumber, m.MlcNo,
           py.PolicyNo, py.MemberId, py.CardHolderName, py.PolicyValidTo, py.EmployeeId, ins.Name AS PayerName, ins.Type AS PayerKind, ins.PortalUrl, ins.PreAuthEmail, ins.TollFreeNo,
           c.IntimatedAt, c.IntimationMode, c.IntimationRef, c.PolicyFrom, c.PolicyTo, c.SumInsured, c.BalanceSumInsured, c.RoomEligibility, c.CoverNotes,
           c.EligibilityAt, ue.FullName AS EligibilityByName, c.ConsentAt, uc.FullName AS ConsentByName, c.Icd10Code, c.ProcedureCode,
           c.InvestigationStatus, c.ConvertedToCashAt, c.ConvertReason, c.OwnerUserId, uo.FullName AS OwnerName,
           s.Status, s.Step, s.Since, s.DueAt, s.Overdue, s.MinutesInStatus, s.PreAuthId, s.ClaimId,
           pa.PreAuthNo, pa.TpaRefNo, pa.Status AS PreAuthStatus,
           pa.Diagnosis, pa.TreatmentPlan, pa.ExpectedDays, pa.EstimatedAmount, pa.RequestedAmount, pa.CoPayPercent, pa.Deductible, pa.NonPayable AS PaNonPayable,
           ISNULL(au.Authorised, 0) AS Approved, CAST(CASE WHEN b.BillId IS NOT NULL THEN b.Net ELSE lt.Net END AS DECIMAL(18,2)) AS BillSoFar,
           b.BillNo, st.*, g.Gaps
    FROM dbo.IpdAdmission a
    JOIN dbo.PatientMaster pt ON pt.PatientId = a.PatientId
    LEFT JOIN dbo.IpdTpaCase c ON c.AdmissionId = a.AdmissionId
    LEFT JOIN dbo.IpdAdmissionPayer py ON py.AdmissionId = a.AdmissionId AND py.Seq = 1 AND py.PayerType = 'INSURANCE'
    LEFT JOIN dbo.InsuranceTPAMaster ins ON ins.InsuranceTPA_ID = py.InsuranceTpaId
    CROSS APPLY dbo.fn_Ipd_TpaState(a.AdmissionId) s
    CROSS APPLY dbo.fn_Ipd_TpaSettings(a.BranchId, py.InsuranceTpaId) st
    CROSS APPLY dbo.fn_Ipd_TpaPreAuthGaps(a.AdmissionId) g
    LEFT JOIN dbo.IpdPreAuth pa ON pa.PreAuthId = s.PreAuthId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = a.ConsultantDoctorId
    LEFT JOIN dbo.BedMaster bd ON bd.BedId = a.CurrentBedId
    LEFT JOIN dbo.WardMaster w ON w.WardId = bd.WardId
    LEFT JOIN dbo.IpdMlc m ON m.AdmissionId = a.AdmissionId
    LEFT JOIN dbo.IpdBill b ON b.BillId = a.BillId AND b.Status = 'FINAL'
    LEFT JOIN dbo.Users ue ON ue.Id = c.EligibilityBy
    LEFT JOIN dbo.Users uc ON uc.Id = c.ConsentBy
    LEFT JOIN dbo.Users uo ON uo.Id = c.OwnerUserId
    OUTER APPLY (SELECT TOP 1 Authorised FROM dbo.fn_Ipd_PreAuthAuthorised(a.AdmissionId)) au
    OUTER APPLY (SELECT TOP 1 Net FROM dbo.fn_Ipd_LiveTotal(a.AdmissionId, @now) WHERE b.BillId IS NULL) lt
    WHERE a.AdmissionId = @AdmissionId;
    -- 2 timeline: pre-auth steps, claim steps, case log (newest first)
    SELECT t.* FROM (
        SELECT 'PREAUTH' AS Source, e.EventType AS Kind, e.EventAt, e.Amount, e.RefNo, e.Remarks, CAST(NULL AS NVARCHAR(400)) AS Extra, u.FullName AS ByName
        FROM dbo.IpdPreAuthEvent e JOIN dbo.IpdPreAuth p ON p.PreAuthId = e.PreAuthId LEFT JOIN dbo.Users u ON u.Id = e.CreatedBy
        WHERE p.AdmissionId = @AdmissionId
        UNION ALL
        SELECT 'CLAIM', e.EventType, e.EventAt, e.Amount, e.RefNo, e.Remarks, NULL, u.FullName
        FROM dbo.IpdClaimEvent e JOIN dbo.IpdClaim k ON k.ClaimId = e.ClaimId LEFT JOIN dbo.Users u ON u.Id = e.CreatedBy
        WHERE k.AdmissionId = @AdmissionId
        UNION ALL
        SELECT 'CASE', l.Kind, l.EventAt, NULL, NULL, l.Remarks, l.Extra, u.FullName
        FROM dbo.IpdTpaCaseLog l LEFT JOIN dbo.Users u ON u.Id = l.CreatedBy
        WHERE l.AdmissionId = @AdmissionId
    ) t ORDER BY t.EventAt DESC;
    -- 3 red flags
    SELECT Code, Label FROM dbo.fn_Ipd_TpaRedFlags(@AdmissionId);
    -- 4 claims with the query clock
    SELECT k.ClaimId, k.ClaimNo, k.Status, k.ClaimAmount, k.SettledAmount, k.TdsAmount, k.DisallowedAmount, k.SubmittedAt, k.SubmissionMode, k.SubmissionRef,
           CAST(k.ClaimAmount - k.SettledAmount - k.TdsAmount - k.DisallowedAmount AS DECIMAL(18,2)) AS Outstanding,
           (SELECT MAX(e.EventAt) FROM dbo.IpdClaimEvent e WHERE e.ClaimId = k.ClaimId AND e.EventType = 'QUERY') AS LastQueryAt
    FROM dbo.IpdClaim k WHERE k.AdmissionId = @AdmissionId ORDER BY k.ClaimId DESC;
END
GO

-- ── case details ───────────────────────────────────────────────────────────────────────────────────────────────
-- @Section: INTIMATION | ELIGIBILITY | CONSENT | CODES | INVESTIGATION | OWNER
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_CaseSave
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @Section VARCHAR(20),
    @IntimatedAt DATETIME = NULL, @IntimationMode VARCHAR(10) = NULL, @IntimationRef NVARCHAR(60) = NULL,
    @PolicyFrom DATE = NULL, @PolicyTo DATE = NULL, @SumInsured DECIMAL(18,2) = NULL, @BalanceSumInsured DECIMAL(18,2) = NULL,
    @RoomEligibility NVARCHAR(100) = NULL, @CoverNotes NVARCHAR(500) = NULL,
    @Icd10Code NVARCHAR(20) = NULL, @ProcedureCode NVARCHAR(30) = NULL, @InvestigationStatus VARCHAR(10) = NULL, @Remarks NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE(), @log NVARCHAR(1000), @kind VARCHAR(20);
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN tpa_sp;
        DECLARE @admAt DATETIME, @astat VARCHAR(20);
        SELECT @admAt = AdmissionAt, @astat = Status FROM dbo.IpdAdmission WITH (UPDLOCK)
        WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId;
        IF @admAt IS NULL THROW 58300, 'The admission was not found in this branch.', 1;
        IF @astat = 'CANCELLED' THROW 58301, 'The admission is cancelled.', 1;
        SET @Section = UPPER(LTRIM(RTRIM(@Section)));
        SET @Remarks = NULLIF(LTRIM(RTRIM(@Remarks)), N'');
        IF NOT EXISTS (SELECT 1 FROM dbo.IpdTpaCase WHERE AdmissionId = @AdmissionId)
            INSERT dbo.IpdTpaCase (AdmissionId, CompanyId, BranchId, CreatedBy) VALUES (@AdmissionId, @CompanyId, @BranchId, @UserId);

        IF @Section = 'INTIMATION'
        BEGIN
            SET @IntimatedAt = ISNULL(@IntimatedAt, @now); SET @IntimationMode = UPPER(LTRIM(RTRIM(@IntimationMode)));
            IF @IntimationMode IS NULL OR @IntimationMode NOT IN ('PORTAL', 'EMAIL', 'PHONE', 'OTHER') THROW 58302, 'Choose how the TPA was told (portal, e-mail, phone, other).', 1;
            IF @IntimatedAt > DATEADD(MINUTE, 5, @now) THROW 58303, 'The intimation time cannot be in the future.', 1;
            IF @IntimatedAt < DATEADD(DAY, -7, @admAt) THROW 58304, 'The intimation time is more than 7 days before the admission.', 1;
            UPDATE dbo.IpdTpaCase SET IntimatedAt = @IntimatedAt, IntimationMode = @IntimationMode, IntimationRef = NULLIF(LTRIM(RTRIM(@IntimationRef)), N'')
            WHERE AdmissionId = @AdmissionId;
            SELECT @kind = 'INTIMATION', @log = CONCAT(N'TPA told by ', LOWER(@IntimationMode), ISNULL(N', ref ' + NULLIF(LTRIM(RTRIM(@IntimationRef)), N''), N''));
        END
        ELSE IF @Section = 'ELIGIBILITY'
        BEGIN
            IF @PolicyFrom IS NULL OR @PolicyTo IS NULL THROW 58305, 'Enter the policy period (from and to).', 1;
            IF @PolicyTo < @PolicyFrom THROW 58306, 'The policy end is before its start.', 1;
            IF CAST(@admAt AS DATE) NOT BETWEEN @PolicyFrom AND @PolicyTo THROW 58307, 'The admission date is outside the policy period: the policy does not cover this stay.', 1;
            IF ISNULL(@SumInsured, 0) < 0 OR ISNULL(@BalanceSumInsured, 0) < 0 OR ISNULL(@BalanceSumInsured, 0) > ISNULL(@SumInsured, 0) + 0.001
                THROW 58308, 'Check the sum insured and its balance (the balance cannot be more than the sum insured).', 1;
            UPDATE dbo.IpdTpaCase SET PolicyFrom = @PolicyFrom, PolicyTo = @PolicyTo, SumInsured = @SumInsured, BalanceSumInsured = @BalanceSumInsured,
                   RoomEligibility = NULLIF(LTRIM(RTRIM(@RoomEligibility)), N''), CoverNotes = NULLIF(LTRIM(RTRIM(@CoverNotes)), N''),
                   EligibilityAt = @now, EligibilityBy = @UserId
            WHERE AdmissionId = @AdmissionId;
            SELECT @kind = 'ELIGIBILITY', @log = CONCAT(N'Policy checked: ', FORMAT(@PolicyFrom, 'dd-MMM-yyyy'), N' to ', FORMAT(@PolicyTo, 'dd-MMM-yyyy'),
                   ISNULL(N', balance ' + CAST(@BalanceSumInsured AS NVARCHAR(30)), N''), ISNULL(N', room ' + NULLIF(LTRIM(RTRIM(@RoomEligibility)), N''), N''));
        END
        ELSE IF @Section = 'CONSENT'
        BEGIN
            UPDATE dbo.IpdTpaCase SET ConsentAt = @now, ConsentBy = @UserId WHERE AdmissionId = @AdmissionId;
            SELECT @kind = 'CONSENT', @log = N'Patient / family consent taken to share medical records with the insurer / TPA';
        END
        ELSE IF @Section = 'CODES'
        BEGIN
            SET @Icd10Code = UPPER(NULLIF(LTRIM(RTRIM(@Icd10Code)), N''));
            IF @Icd10Code IS NOT NULL AND @Icd10Code NOT LIKE '[A-Z][0-9][0-9A-Z]%' THROW 58309, 'The ICD-10 code looks wrong (a letter and two characters, e.g. K35.8).', 1;
            UPDATE dbo.IpdTpaCase SET Icd10Code = @Icd10Code, ProcedureCode = UPPER(NULLIF(LTRIM(RTRIM(@ProcedureCode)), N'')) WHERE AdmissionId = @AdmissionId;
            SELECT @kind = 'CODES', @log = CONCAT(N'Codes: ICD-10 ', ISNULL(@Icd10Code, N'-'), N', procedure ', ISNULL(UPPER(NULLIF(LTRIM(RTRIM(@ProcedureCode)), N'')), N'-'));
        END
        ELSE IF @Section = 'INVESTIGATION'
        BEGIN
            SET @InvestigationStatus = NULLIF(UPPER(LTRIM(RTRIM(@InvestigationStatus))), '');
            IF @InvestigationStatus IS NOT NULL AND @InvestigationStatus NOT IN ('UNDER', 'CLEARED') THROW 58310, 'Choose Under investigation or Cleared.', 1;
            UPDATE dbo.IpdTpaCase SET InvestigationStatus = @InvestigationStatus WHERE AdmissionId = @AdmissionId;
            SELECT @kind = 'INVESTIGATION', @log = CONCAT(N'Investigation status: ', CASE @InvestigationStatus WHEN 'UNDER' THEN N'under investigation' WHEN 'CLEARED' THEN N'cleared' ELSE N'none' END);
        END
        ELSE IF @Section = 'OWNER'
        BEGIN
            UPDATE dbo.IpdTpaCase SET OwnerUserId = @UserId WHERE AdmissionId = @AdmissionId;
            SELECT @kind = 'OWNER', @log = N'Case taken by this user';
        END
        ELSE THROW 58311, 'Unknown section.', 1;

        UPDATE dbo.IpdTpaCase SET ModifiedBy = @UserId, ModifiedDate = @now WHERE AdmissionId = @AdmissionId;
        INSERT dbo.IpdTpaCaseLog (AdmissionId, Kind, EventAt, Remarks, CreatedBy)
        VALUES (@AdmissionId, @kind, CASE WHEN @Section = 'INTIMATION' THEN @IntimatedAt ELSE @now END, LEFT(CONCAT(@log, ISNULL(N' - ' + @Remarks, N'')), 1000), @UserId);
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @AdmissionId AS AdmissionId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN tpa_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO

-- ── notes, handover, investigator visit, counselling, grievance ────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_LogAdd
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @Kind VARCHAR(20), @EventAt DATETIME = NULL, @Remarks NVARCHAR(1000) = NULL, @Extra NVARCHAR(400) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE();
    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId)
            THROW 58320, 'The admission was not found in this branch.', 1;
        SET @Kind = UPPER(LTRIM(RTRIM(@Kind))); SET @Remarks = NULLIF(LTRIM(RTRIM(@Remarks)), N''); SET @Extra = NULLIF(LTRIM(RTRIM(@Extra)), N'');
        IF @Kind NOT IN ('NOTE', 'HANDOVER', 'INVESTIGATION', 'COUNSELLING', 'GRIEVANCE') THROW 58321, 'Unknown entry type.', 1;
        IF @Remarks IS NULL THROW 58322, 'Enter the details.', 1;
        IF @Kind IN ('INVESTIGATION', 'GRIEVANCE') AND @Extra IS NULL
            THROW 58323, 'Enter the investigator''s name / agency (visit) or the level and reference (grievance).', 1;
        SET @EventAt = ISNULL(@EventAt, @now);
        IF @EventAt > DATEADD(MINUTE, 5, @now) THROW 58324, 'The time cannot be in the future.', 1;
        INSERT dbo.IpdTpaCaseLog (AdmissionId, Kind, EventAt, Remarks, Extra, CreatedBy) VALUES (@AdmissionId, @Kind, @EventAt, @Remarks, @Extra, @UserId);
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, CAST(SCOPE_IDENTITY() AS INT) AS LogId;
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO

-- ── convert to cash: payer cash, default tariff (charges re-price on the live bill), live pre-auth cancelled ────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_ConvertToCash
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @Reason NVARCHAR(300), @Counselling NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE();
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN tpa_sp;
        DECLARE @payer VARCHAR(12), @bill INT, @open BIT;
        SELECT @payer = PayerType, @bill = BillId, @open = IsOpen FROM dbo.IpdAdmission WITH (UPDLOCK)
        WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId;
        IF @payer IS NULL THROW 58330, 'The admission was not found in this branch.', 1;
        IF @payer <> 'INSURANCE' THROW 58331, 'The admission is not on insurance.', 1;
        IF @open = 0 OR EXISTS (SELECT 1 FROM dbo.IpdBill WHERE BillId = @bill AND Status = 'FINAL')
            THROW 58332, 'The final bill is made: cancel it first to change the payer.', 1;
        SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N''); SET @Counselling = NULLIF(LTRIM(RTRIM(@Counselling)), N'');
        IF @Reason IS NULL THROW 58333, 'Enter the reason (rejection, short approval, patient''s choice ...).', 1;
        IF @Counselling IS NULL THROW 58334, 'Enter what the patient / family was told (financial counselling).', 1;
        DECLARE @pa INT, @pst VARCHAR(20);
        SELECT TOP 1 @pa = PreAuthId, @pst = Status FROM dbo.IpdPreAuth WHERE AdmissionId = @AdmissionId AND IsLive = 1;
        IF @pa IS NOT NULL
        BEGIN
            UPDATE dbo.IpdPreAuth SET Status = 'CANCELLED', IsLive = 0, CancelReason = LEFT(N'Converted to cash: ' + @Reason, 300), PrevStatus = NULL,
                   ModifiedBy = @UserId, ModifiedDate = @now WHERE PreAuthId = @pa;
            INSERT dbo.IpdPreAuthEvent (PreAuthId, EventType, EventAt, Remarks, FromStatus, ToStatus, CreatedBy)
            VALUES (@pa, 'CANCEL', @now, LEFT(N'Converted to cash: ' + @Reason, 500), @pst, 'CANCELLED', @UserId);
        END
        DECLARE @tariff INT = (SELECT TOP 1 hs.IpdDefaultTariffCategoryId FROM dbo.HospitalSettings hs WHERE hs.BranchID = @BranchId ORDER BY hs.Id DESC);
        UPDATE dbo.IpdAdmission SET PayerType = 'CASH', TariffCategoryId = ISNULL(@tariff, TariffCategoryId), ModifiedBy = @UserId, ModifiedDate = @now
        WHERE AdmissionId = @AdmissionId;
        IF NOT EXISTS (SELECT 1 FROM dbo.IpdTpaCase WHERE AdmissionId = @AdmissionId)
            INSERT dbo.IpdTpaCase (AdmissionId, CompanyId, BranchId, CreatedBy) VALUES (@AdmissionId, @CompanyId, @BranchId, @UserId);
        UPDATE dbo.IpdTpaCase SET ConvertedToCashAt = @now, ConvertReason = @Reason, ModifiedBy = @UserId, ModifiedDate = @now WHERE AdmissionId = @AdmissionId;
        INSERT dbo.IpdTpaCaseLog (AdmissionId, Kind, EventAt, Remarks, CreatedBy) VALUES (@AdmissionId, 'CONVERT_CASH', @now, @Reason, @UserId);
        INSERT dbo.IpdTpaCaseLog (AdmissionId, Kind, EventAt, Remarks, CreatedBy) VALUES (@AdmissionId, 'COUNSELLING', @now, @Counselling, @UserId);
        INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
        VALUES (@AdmissionId, 'PAYER_CASH', LEFT(N'Insurance converted to cash: ' + @Reason + CASE WHEN @tariff IS NOT NULL THEN N' (default tariff applied)' ELSE N'' END, 500), @UserId);
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @AdmissionId AS AdmissionId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN tpa_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO

-- ── TPA MIS ────────────────────────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_Mis @CompanyId INT, @BranchId INT, @FromDate DATE, @ToDate DATE, @AllBranches BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @to DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME)), @from DATETIME = CAST(@FromDate AS DATETIME), @now DATETIME = GETDATE();
    -- 1 turnaround per TPA (pre-auths made / claims billed in the period)
    SELECT ins.InsuranceTPA_ID AS InsuranceTpaId, ins.Name AS PayerName,
           COUNT(DISTINCT p.PreAuthId) AS PreAuths,
           CAST(AVG(CAST(DATEDIFF(MINUTE, p.RequestedAt, p.DecisionAt) AS DECIMAL(12,1))) AS DECIMAL(12,1)) AS AvgDecisionMinutes,
           SUM(CASE WHEN p.DecisionAt IS NOT NULL AND DATEDIFF(MINUTE, p.RequestedAt, p.DecisionAt) <= st.PreAuthSlaMinutes THEN 1 ELSE 0 END) AS DecidedInTime,
           SUM(CASE WHEN p.DecisionAt IS NOT NULL THEN 1 ELSE 0 END) AS Decided,
           CAST(AVG(CAST(DATEDIFF(MINUTE, p.FinalRequestedAt, p.FinalDecisionAt) AS DECIMAL(12,1))) AS DECIMAL(12,1)) AS AvgFinalMinutes,
           SUM(CASE WHEN p.Status = 'REJECTED' THEN 1 ELSE 0 END) AS Rejected,
           (SELECT COUNT(*) FROM dbo.IpdClaim k JOIN dbo.IpdBill b ON b.BillId = k.BillId WHERE k.InsuranceTpaId = ins.InsuranceTPA_ID AND k.CompanyId = @CompanyId
              AND (@AllBranches = 1 OR k.BranchId = @BranchId) AND k.Status <> 'CANCELLED' AND b.BillAt >= @from AND b.BillAt < @to) AS Claims,
           (SELECT CAST(AVG(CAST(DATEDIFF(DAY, b.BillAt, k.SubmittedAt) AS DECIMAL(12,1))) AS DECIMAL(12,1)) FROM dbo.IpdClaim k JOIN dbo.IpdBill b ON b.BillId = k.BillId
              WHERE k.InsuranceTpaId = ins.InsuranceTPA_ID AND k.CompanyId = @CompanyId AND (@AllBranches = 1 OR k.BranchId = @BranchId)
                AND k.SubmittedAt IS NOT NULL AND b.BillAt >= @from AND b.BillAt < @to) AS AvgSubmitDays,
           (SELECT CAST(AVG(CAST(DATEDIFF(DAY, k.SubmittedAt, fs.FirstOn) AS DECIMAL(12,1))) AS DECIMAL(12,1)) FROM dbo.IpdClaim k JOIN dbo.IpdBill b ON b.BillId = k.BillId
              CROSS APPLY (SELECT MIN(s.SettledOn) AS FirstOn FROM dbo.IpdClaimSettlement s WHERE s.ClaimId = k.ClaimId AND s.Status = 'POSTED') fs
              WHERE k.InsuranceTpaId = ins.InsuranceTPA_ID AND k.CompanyId = @CompanyId AND (@AllBranches = 1 OR k.BranchId = @BranchId)
                AND fs.FirstOn IS NOT NULL AND b.BillAt >= @from AND b.BillAt < @to) AS AvgSettleDays
    FROM dbo.InsuranceTPAMaster ins
    JOIN dbo.IpdPreAuth p ON p.InsuranceTpaId = ins.InsuranceTPA_ID AND p.CompanyId = @CompanyId AND (@AllBranches = 1 OR p.BranchId = @BranchId)
         AND p.CreatedDate >= @from AND p.CreatedDate < @to AND p.Status <> 'CANCELLED'
    CROSS APPLY dbo.fn_Ipd_TpaSettings(p.BranchId, ins.InsuranceTPA_ID) st
    WHERE ins.CompanyId = @CompanyId
    GROUP BY ins.InsuranceTPA_ID, ins.Name
    ORDER BY ins.Name;
    -- 2 deductions by TPA and reason (settlements entered in the period)
    SELECT ins.Name AS PayerName, ISNULL(s.DeductionCode, CASE WHEN s.DisallowedAmount = 0 THEN 'NONE' ELSE 'OTHER' END) AS DeductionCode, COUNT(*) AS Settlements,
           SUM(s.DisallowedAmount) AS Disallowed, SUM(s.Amount) AS Received, SUM(s.TdsAmount) AS Tds
    FROM dbo.IpdClaimSettlement s JOIN dbo.IpdClaim k ON k.ClaimId = s.ClaimId
    JOIN dbo.InsuranceTPAMaster ins ON ins.InsuranceTPA_ID = k.InsuranceTpaId
    WHERE s.Status = 'POSTED' AND k.CompanyId = @CompanyId AND (@AllBranches = 1 OR k.BranchId = @BranchId) AND s.SettledOn BETWEEN @FromDate AND @ToDate
    GROUP BY ins.Name, ISNULL(s.DeductionCode, CASE WHEN s.DisallowedAmount = 0 THEN 'NONE' ELSE 'OTHER' END)
    ORDER BY ins.Name, SUM(s.DisallowedAmount) DESC;
    -- 3 pending now, with days (open insurance work of the branch)
    SELECT s.Status, a.IpNo, LTRIM(RTRIM(CONCAT(pt.FirstName, ' ', pt.LastName))) AS PatientName, ins.Name AS PayerName,
           s.Since, s.DueAt, s.Overdue, DATEDIFF(DAY, s.Since, @now) AS DaysInStatus
    FROM dbo.IpdAdmission a
    JOIN dbo.PatientMaster pt ON pt.PatientId = a.PatientId
    CROSS APPLY dbo.fn_Ipd_TpaState(a.AdmissionId) s
    LEFT JOIN dbo.InsuranceTPAMaster ins ON ins.InsuranceTPA_ID = s.InsuranceTpaId
    WHERE a.CompanyId = @CompanyId AND (@AllBranches = 1 OR a.BranchId = @BranchId) AND a.PayerType = 'INSURANCE' AND a.Status <> 'CANCELLED'
      AND s.Status IN ('INTIMATION_PENDING', 'CLAIM_PENDING', 'CLAIM_QUERY', 'PREAUTH_QUERY', 'FINAL_SENT')
    ORDER BY s.Status, s.Since;
    -- 4 receivable by TPA: claims outstanding, by age of the bill
    SELECT ins.Name AS PayerName, COUNT(*) AS Claims,
           SUM(o.Outstanding) AS Outstanding,
           SUM(CASE WHEN DATEDIFF(DAY, b.BillAt, @now) <= 30 THEN o.Outstanding ELSE 0 END) AS Upto30,
           SUM(CASE WHEN DATEDIFF(DAY, b.BillAt, @now) BETWEEN 31 AND 60 THEN o.Outstanding ELSE 0 END) AS D31to60,
           SUM(CASE WHEN DATEDIFF(DAY, b.BillAt, @now) BETWEEN 61 AND 90 THEN o.Outstanding ELSE 0 END) AS D61to90,
           SUM(CASE WHEN DATEDIFF(DAY, b.BillAt, @now) > 90 THEN o.Outstanding ELSE 0 END) AS Over90,
           SUM(CASE WHEN k.Status = 'OPEN' THEN o.Outstanding ELSE 0 END) AS NotSubmitted
    FROM dbo.IpdClaim k JOIN dbo.IpdBill b ON b.BillId = k.BillId
    JOIN dbo.InsuranceTPAMaster ins ON ins.InsuranceTPA_ID = k.InsuranceTpaId
    CROSS APPLY (SELECT CAST(k.ClaimAmount - k.SettledAmount - k.TdsAmount - k.DisallowedAmount AS DECIMAL(18,2)) AS Outstanding) o
    WHERE k.CompanyId = @CompanyId AND (@AllBranches = 1 OR k.BranchId = @BranchId) AND k.IsLive = 1 AND k.Status NOT IN ('SETTLED', 'CANCELLED') AND o.Outstanding > 0
    GROUP BY ins.Name ORDER BY SUM(o.Outstanding) DESC;
    -- 5 open stays: approved but not yet billed (unbilled TPA receivable)
    SELECT ins.Name AS PayerName, COUNT(*) AS Stays, SUM(ISNULL(au.Authorised, 0)) AS Approved
    FROM dbo.IpdAdmission a
    CROSS APPLY dbo.fn_Ipd_TpaState(a.AdmissionId) s
    JOIN dbo.InsuranceTPAMaster ins ON ins.InsuranceTPA_ID = s.InsuranceTpaId
    OUTER APPLY (SELECT TOP 1 Authorised FROM dbo.fn_Ipd_PreAuthAuthorised(a.AdmissionId)) au
    WHERE a.CompanyId = @CompanyId AND (@AllBranches = 1 OR a.BranchId = @BranchId) AND a.IsOpen = 1 AND a.PayerType = 'INSURANCE' AND a.BillId IS NULL
    GROUP BY ins.Name ORDER BY ins.Name;
END
GO
PRINT 'Script 2694 applied: TPA desk procedures.';
GO
