-- ============================================================================================================
-- 2642 IPD doctor's initial assessment: sign on behalf of a doctor (2026-12-11)
--   The discharge summary can be signed on behalf of the consultant (DISCHARGE_SUMMARY_ONBEHALF), but its record check
--   needs the doctor's initial assessment signed, which only a login linked to a doctor could sign - a user signing the
--   summary on behalf could never finish. Now a user with IPD Patient > CLIN_ASSESS_ONBEHALF (new, not granted to any role)
--   signs the doctor's assessment for a chosen doctor with the reason, recorded and logged as on behalf (as the summary).
--   IpdAssessment: SignedOnBehalf, OnBehalfReason. usp_Api_IpdAssessment_Save (+ @CanSignOnBehalf, @SignedByDoctorId,
--   @OnBehalfReason) and usp_Api_IpdClinical_Data (the two columns) patched from the live definitions.
-- Applied on Dev_EMR.
-- ============================================================================================================
SET NOCOUNT ON;
GO
IF COL_LENGTH('dbo.IpdAssessment', 'SignedOnBehalf') IS NULL
    ALTER TABLE dbo.IpdAssessment ADD SignedOnBehalf BIT NOT NULL CONSTRAINT DF_IpdAssessment_SignedOnBehalf DEFAULT 0;
IF COL_LENGTH('dbo.IpdAssessment', 'OnBehalfReason') IS NULL
    ALTER TABLE dbo.IpdAssessment ADD OnBehalfReason NVARCHAR(300) NULL;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdAssessment_Save
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @Kind VARCHAR(10), @Data NVARCHAR(MAX), @Sign BIT = 0, @AmendReason NVARCHAR(300) = NULL,
    -- 2642: a user allowed to sign on behalf of a doctor (IPD Patient > CLIN_ASSESS_ONBEHALF) signs the doctor's assessment for
    -- the chosen doctor, with the reason (as the discharge summary)
    @CanSignOnBehalf BIT = 0, @SignedByDoctorId INT = NULL, @OnBehalfReason NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE(), @msg NVARCHAR(600);
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        DECLARE @admAt DATETIME, @st VARCHAR(20);
        EXEC dbo.usp_Ipd_ClinicalCheck @CompanyId, @BranchId, @AdmissionId, @admAt OUTPUT, @st OUTPUT;
        SET @Kind = UPPER(@Kind);
        IF @Kind NOT IN ('DOCTOR', 'NURSING') THROW 59210, 'Unknown assessment.', 1;
        IF ISJSON(@Data) <> 1 THROW 59211, 'The assessment could not be read.', 1;
        DECLARE @doc INT = CASE WHEN @Kind = 'DOCTOR' THEN dbo.fn_Ipd_UserDoctor(@CompanyId, @UserId) END;
        DECLARE @onBehalf BIT = 0;
        SET @OnBehalfReason = NULLIF(LTRIM(RTRIM(@OnBehalfReason)), N'');
        IF @Kind = 'DOCTOR' AND @Sign = 1 AND @doc IS NULL
        BEGIN
            IF ISNULL(@CanSignOnBehalf, 0) = 0
                THROW 59212, 'Only a doctor can sign the doctor''s assessment (your login is not linked to a doctor in Doctor Master), or a user allowed to sign on behalf of a doctor.', 1;
            IF NOT EXISTS (SELECT 1 FROM dbo.DoctorMaster WHERE DoctorId = @SignedByDoctorId AND IsActive = 1 AND (CompanyId = @CompanyId OR CompanyId IS NULL))
                THROW 59216, 'Choose the doctor on whose behalf the assessment is signed.', 1;
            IF @OnBehalfReason IS NULL OR LEN(@OnBehalfReason) < 5
                THROW 59217, 'Enter why you are signing on behalf of the doctor (at least 5 characters).', 1;
            SELECT @doc = @SignedByDoctorId, @onBehalf = 1;
        END
        -- required to sign (NABH AAC: the initial assessment documents these)
        IF @Sign = 1
        BEGIN
            DECLARE @miss NVARCHAR(400) = N'';
            IF @Kind = 'DOCTOR'
                SELECT @miss = CONCAT(
                    CASE WHEN NULLIF(LTRIM(JSON_VALUE(@Data, '$.chiefComplaints')), N'') IS NULL THEN N', chief complaints' END,
                    CASE WHEN NULLIF(LTRIM(JSON_VALUE(@Data, '$.historyOfIllness')), N'') IS NULL THEN N', history of present illness' END,
                    CASE WHEN NULLIF(LTRIM(JSON_VALUE(@Data, '$.examination')), N'') IS NULL THEN N', examination' END,
                    CASE WHEN NULLIF(LTRIM(JSON_VALUE(@Data, '$.provisionalDiagnosis')), N'') IS NULL THEN N', provisional diagnosis' END,
                    CASE WHEN NULLIF(LTRIM(JSON_VALUE(@Data, '$.plan')), N'') IS NULL THEN N', plan of care' END);
            ELSE
                SELECT @miss = CONCAT(
                    CASE WHEN NULLIF(LTRIM(JSON_VALUE(@Data, '$.generalCondition')), N'') IS NULL THEN N', general condition' END,
                    CASE WHEN NULLIF(LTRIM(JSON_VALUE(@Data, '$.consciousness')), N'') IS NULL THEN N', consciousness' END,
                    CASE WHEN NULLIF(LTRIM(JSON_VALUE(@Data, '$.allergies')), N'') IS NULL THEN N', allergies (write "None known" if none)' END,
                    CASE WHEN NULLIF(LTRIM(JSON_VALUE(@Data, '$.mobility')), N'') IS NULL THEN N', mobility' END,
                    CASE WHEN NULLIF(LTRIM(JSON_VALUE(@Data, '$.skin')), N'') IS NULL THEN N', skin condition' END);
            IF LEN(@miss) > 0 BEGIN SET @msg = N'Enter before signing: ' + STUFF(@miss, 1, 2, N'') + N'.'; THROW 59213, @msg, 1; END
        END

        DECLARE @cur INT, @curSt VARCHAR(12), @ver INT;
        SELECT @cur = AssessmentId, @curSt = Status, @ver = Version FROM dbo.IpdAssessment WITH (UPDLOCK)
        WHERE AdmissionId = @AdmissionId AND Kind = @Kind AND Status <> 'SUPERSEDED';
        SET @AmendReason = NULLIF(LTRIM(RTRIM(@AmendReason)), N'');

        IF @cur IS NOT NULL AND @curSt = 'SIGNED'
        BEGIN
            -- a signed assessment changes only as a new version, with the reason; the signed one is kept
            IF @AmendReason IS NULL THROW 59214, 'The assessment is signed: enter the reason for the amendment.', 1;
            IF @Kind = 'DOCTOR' AND @doc IS NULL THROW 59215, 'Only a doctor can amend the doctor''s assessment.', 1;
            UPDATE dbo.IpdAssessment SET Status = 'SUPERSEDED', ModifiedBy = @UserId, ModifiedDate = @now WHERE AssessmentId = @cur;
            INSERT dbo.IpdAssessment (AdmissionId, Kind, Data, Status, Version, DoctorId, SignedBy, SignedAt, AmendReason, CreatedBy, SignedOnBehalf, OnBehalfReason)
            VALUES (@AdmissionId, @Kind, @Data, CASE WHEN @Sign = 1 THEN 'SIGNED' ELSE 'DRAFT' END, @ver + 1, @doc,
                    CASE WHEN @Sign = 1 THEN @UserId END, CASE WHEN @Sign = 1 THEN @now END, @AmendReason, @UserId,
                    CASE WHEN @Sign = 1 THEN @onBehalf ELSE 0 END, CASE WHEN @Sign = 1 AND @onBehalf = 1 THEN @OnBehalfReason END);
            SET @cur = SCOPE_IDENTITY();
        END
        ELSE IF @cur IS NOT NULL
            UPDATE dbo.IpdAssessment
               SET Data = @Data, Status = CASE WHEN @Sign = 1 THEN 'SIGNED' ELSE 'DRAFT' END, DoctorId = ISNULL(@doc, DoctorId),
                   SignedBy = CASE WHEN @Sign = 1 THEN @UserId END, SignedAt = CASE WHEN @Sign = 1 THEN @now END, ModifiedBy = @UserId, ModifiedDate = @now,
                   SignedOnBehalf = CASE WHEN @Sign = 1 THEN @onBehalf ELSE 0 END, OnBehalfReason = CASE WHEN @Sign = 1 AND @onBehalf = 1 THEN @OnBehalfReason END
             WHERE AssessmentId = @cur;
        ELSE
        BEGIN
            INSERT dbo.IpdAssessment (AdmissionId, Kind, Data, Status, DoctorId, SignedBy, SignedAt, CreatedBy, SignedOnBehalf, OnBehalfReason)
            VALUES (@AdmissionId, @Kind, @Data, CASE WHEN @Sign = 1 THEN 'SIGNED' ELSE 'DRAFT' END, @doc,
                    CASE WHEN @Sign = 1 THEN @UserId END, CASE WHEN @Sign = 1 THEN @now END, @UserId,
                    CASE WHEN @Sign = 1 THEN @onBehalf ELSE 0 END, CASE WHEN @Sign = 1 AND @onBehalf = 1 THEN @OnBehalfReason END);
            SET @cur = SCOPE_IDENTITY();
        END
        IF @Sign = 1
            INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
            VALUES (@AdmissionId, 'ASSESSMENT', CONCAT(CASE @Kind WHEN 'DOCTOR' THEN N'Doctor' ELSE N'Nursing' END, N' initial assessment signed',
                CASE WHEN @onBehalf = 1 THEN CONCAT(N' on behalf of ', (SELECT FullName FROM dbo.DoctorMaster WHERE DoctorId = @doc), N' (', @OnBehalfReason, N')') END, CASE WHEN @AmendReason IS NOT NULL THEN N' (amended: ' + @AmendReason + N')' END), @UserId);
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @cur AS AssessmentId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdClinical_Data @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE();
    IF NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId)
    BEGIN
        SELECT TOP (0) CAST(NULL AS INT) AS AdmissionId; RETURN;
    END
    DECLARE @dh INT, @nh INT, @ch INT, @auto BIT;
    SELECT TOP (1) @dh = IpdDoctorAssessHours, @nh = IpdNursingAssessHours, @ch = IpdCountersignHours, @auto = IpdAutoVisitCharge
    FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC;

    -- 0 state
    SELECT a.AdmissionId, a.Status, a.AdmissionAt, a.ConsultantDoctorId, cd.FullName AS ConsultantName, p.KnownAllergies,
           dbo.fn_Ipd_UserDoctor(@CompanyId, @UserId) AS MyDoctorId,
           (SELECT FullName FROM dbo.DoctorMaster WHERE DoctorId = dbo.fn_Ipd_UserDoctor(@CompanyId, @UserId)) AS MyDoctorName,
           DATEADD(HOUR, ISNULL(@dh, 24), a.AdmissionAt) AS DoctorAssessDueAt,
           DATEADD(HOUR, ISNULL(@nh, 24), a.AdmissionAt) AS NursingAssessDueAt,
           ISNULL(@ch, 24) AS CountersignHours, ISNULL(@auto, 1) AS AutoVisitCharge,
           CAST(CASE WHEN a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED', 'BILL_FINAL') THEN 1 ELSE 0 END AS BIT) AS ClinicalOpen,
           CAST(CASE WHEN a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED') AND a.BillId IS NULL THEN 1 ELSE 0 END AS BIT) AS BillOpen,
           @now AS ServerNow
    FROM dbo.IpdAdmission a
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT JOIN dbo.DoctorMaster cd ON cd.DoctorId = a.ConsultantDoctorId
    WHERE a.AdmissionId = @AdmissionId;

    -- 1 assessments (current and earlier versions)
    SELECT s.AssessmentId, s.Kind, s.Status, s.Version, s.Data, s.DoctorId, d.FullName AS DoctorName, s.SignedAt,
           ISNULL(NULLIF(LTRIM(RTRIM(su.FullName)), N''), su.Username) AS SignedByName, s.AmendReason, s.CreatedDate, s.ModifiedDate,
           ISNULL(NULLIF(LTRIM(RTRIM(cu.FullName)), N''), cu.Username) AS CreatedByName,
           s.SignedOnBehalf, s.OnBehalfReason   -- 2642
    FROM dbo.IpdAssessment s
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = s.DoctorId
    LEFT JOIN dbo.Users su ON su.Id = s.SignedBy
    LEFT JOIN dbo.Users cu ON cu.Id = s.CreatedBy
    WHERE s.AdmissionId = @AdmissionId
    ORDER BY s.Kind, s.Version DESC;

    -- 2 rounds / progress notes
    SELECT n.NoteId, n.NoteType, n.DoctorId, d.FullName AS DoctorName, n.NoteAt, n.Subjective, n.Objective, n.Assessment, n.PlanText, n.Status,
           n.SignedAt, n.ChargeId, c.Net AS ChargeAmount, n.ChargeNote, n.CrossConsultId, n.StruckReason,
           ISNULL(NULLIF(LTRIM(RTRIM(cu.FullName)), N''), cu.Username) AS CreatedByName, n.CreatedBy
    FROM dbo.IpdProgressNote n
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = n.DoctorId
    LEFT JOIN dbo.IpdCharge c ON c.ChargeId = n.ChargeId
    LEFT JOIN dbo.Users cu ON cu.Id = n.CreatedBy
    WHERE n.AdmissionId = @AdmissionId
    ORDER BY n.NoteAt DESC, n.NoteId DESC;

    -- 3 orders
    SELECT o.OrderId, o.OrderType, o.Priority, o.DoctorId, d.FullName AS DoctorName, o.OrderedAt, o.Source, o.ReadBack, o.CountersignDueAt,
           o.CountersignedAt, ISNULL(NULLIF(LTRIM(RTRIM(csu.FullName)), N''), csu.Username) AS CountersignedByName,
           CAST(CASE WHEN o.Source <> 'DIRECT' AND o.CountersignedAt IS NULL AND o.Status <> 'CANCELLED' AND o.CountersignDueAt < @now THEN 1 ELSE 0 END AS BIT) AS CountersignOverdue,
           o.Status, o.AckAt, ISNULL(NULLIF(LTRIM(RTRIM(au.FullName)), N''), au.Username) AS AckByName, o.StoppedAt, o.StopReason,
           o.ItemId, o.DrugName, o.Dose, o.Route, o.FrequencyCode, f.FrequencyName, f.Kind AS FrequencyKind, o.StartAt, o.EndAt, o.IsHighAlert, o.IndentId,
           o.ServiceKind, o.RefId, o.ServiceName, o.Qty, o.DoneAt, o.ChargeId, o.DietType, o.Details, o.VerifyStatus, o.VerifyNote, o.VerifiedAt, o.AllergyOverride, o.InteractionOverride,
           ISNULL(NULLIF(LTRIM(RTRIM(ou.FullName)), N''), ou.Username) AS OrderedByName
    FROM dbo.IpdOrder o
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = o.DoctorId
    LEFT JOIN dbo.IpdFrequency f ON f.FrequencyCode = o.FrequencyCode
    LEFT JOIN dbo.Users ou ON ou.Id = o.OrderedBy
    LEFT JOIN dbo.Users au ON au.Id = o.AckBy
    LEFT JOIN dbo.Users csu ON csu.Id = o.CountersignedBy
    WHERE o.AdmissionId = @AdmissionId
    ORDER BY CASE o.Status WHEN 'ACTIVE' THEN 0 ELSE 1 END, o.OrderedAt DESC, o.OrderId DESC;

    -- 4 cross-consultations
    SELECT x.ConsultId, x.FromDoctorId, fd.FullName AS FromDoctorName, x.ToDoctorId, td.FullName AS ToDoctorName, x.Urgency, x.Reason,
           x.RequestedAt, x.Status, x.SeenAt, x.NoteId, x.CancelReason,
           ISNULL(NULLIF(LTRIM(RTRIM(ru.FullName)), N''), ru.Username) AS RequestedByName
    FROM dbo.IpdCrossConsult x
    LEFT JOIN dbo.DoctorMaster fd ON fd.DoctorId = x.FromDoctorId
    LEFT JOIN dbo.DoctorMaster td ON td.DoctorId = x.ToDoctorId
    LEFT JOIN dbo.Users ru ON ru.Id = x.RequestedBy
    WHERE x.AdmissionId = @AdmissionId
    ORDER BY CASE x.Status WHEN 'REQUESTED' THEN 0 ELSE 1 END, x.RequestedAt DESC;

    -- 5 frequencies
    SELECT FrequencyCode, FrequencyName, Kind, TimesCsv FROM dbo.IpdFrequency WHERE IsActive = 1 ORDER BY SortOrder;

    -- 6 doctors of the company (pickers)
    SELECT DoctorId, FullName FROM dbo.DoctorMaster WHERE CompanyId = @CompanyId AND IsActive = 1 ORDER BY FullName;
END;
GO

-- ── IPD Patient page: CLIN_ASSESS_ONBEHALF (new, not granted to any role; checked inside Clinical > Save assessment) ──
DECLARE @pp INT = (SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.PATIENT' AND CompanyId = 1), @c INT;
IF @pp IS NULL THROW 51500, 'Page IPD.PATIENT is missing (SQLScripts/2424).', 1;
EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @pp, @Control_Code = 'CLIN_ASSESS_ONBEHALF', @Title = N'Sign the doctor''s initial assessment on behalf of a doctor (with the reason)', @Sort_Order = 169, @Control_ID = @c OUTPUT;
GO
UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT 'Script 2642 applied: doctor''s initial assessment signed on behalf of a doctor.';
GO
