-- ============================================================================================================
-- Migration: 2714_doctor_ai_assistant.sql
-- Doctor AI assistant in the EMR consultation (DOCTOR_AI_VOICE_PLAN.md). Everything runs on our own server
-- (LLM inside EMR.Api); this script holds the branch switch, the audit log and the data procedures.
--   HospitalSettings.EnableDoctorAiAssistant  Hospital Settings > OPD: show the assistant in the EMR consultation
--                                             (off by default, per branch, like "AI Features at Billing").
--   DoctorAiSuggestionLog                     every AI answer: input, output, model, time taken.
--   DoctorAiSuggestionAction                  every suggestion the doctor added (AI or "your usual").
--   usp_Api_DoctorAi_Context                  the switch, patient age / gender / known allergies, doctor's speciality.
--   usp_Api_DoctorAi_DoctorHistory            the doctor's own saved consultations, field by field (for "your usual").
--   usp_Api_DoctorAi_MatchItems               candidates in the EMR Investigation / Medication masters for suggested names.
--   usp_Api_DoctorAi_Log, usp_Api_DoctorAi_Action   the audit rows.
-- Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.HospitalSettings', 'EnableDoctorAiAssistant') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD EnableDoctorAiAssistant BIT NOT NULL
        CONSTRAINT DF_HospitalSettings_EnableDoctorAiAssistant DEFAULT (0);
GO

IF OBJECT_ID('dbo.DoctorAiSuggestionLog', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.DoctorAiSuggestionLog (
        LogId        BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_DoctorAiSuggestionLog PRIMARY KEY,
        CompanyId    INT            NOT NULL,
        BranchId     INT            NOT NULL,
        UserId       INT            NULL,
        DoctorId     INT            NULL,
        OPDServiceId INT            NULL,
        PatientId    INT            NULL,
        Kind         VARCHAR(10)    NOT NULL,          -- SUGGEST
        Model        NVARCHAR(120)  NULL,
        InputJson    NVARCHAR(MAX)  NULL,
        OutputJson   NVARCHAR(MAX)  NULL,
        DurationMs   INT            NULL,
        Success      BIT            NOT NULL CONSTRAINT DF_DoctorAiSuggestionLog_Success DEFAULT (1),
        Error        NVARCHAR(400)  NULL,
        CreatedAt    DATETIME2(0)   NOT NULL CONSTRAINT DF_DoctorAiSuggestionLog_CreatedAt DEFAULT (SYSDATETIME())
    );
    CREATE INDEX IX_DoctorAiSuggestionLog_Doctor ON dbo.DoctorAiSuggestionLog (DoctorId, CreatedAt DESC);
    CREATE INDEX IX_DoctorAiSuggestionLog_Visit ON dbo.DoctorAiSuggestionLog (OPDServiceId);
END
GO

IF OBJECT_ID('dbo.DoctorAiSuggestionAction', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.DoctorAiSuggestionAction (
        ActionId     BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_DoctorAiSuggestionAction PRIMARY KEY,
        LogId        BIGINT         NULL CONSTRAINT FK_DoctorAiSuggestionAction_Log REFERENCES dbo.DoctorAiSuggestionLog (LogId),
        CompanyId    INT            NOT NULL,
        BranchId     INT            NOT NULL,
        UserId       INT            NULL,
        DoctorId     INT            NULL,
        OPDServiceId INT            NULL,
        Source       VARCHAR(10)    NOT NULL,          -- AI, HABIT
        ItemKind     VARCHAR(12)    NOT NULL,          -- DIAGNOSIS, TEST, MEDICINE
        ItemId       INT            NULL,              -- EMR master id (TEST / MEDICINE)
        ItemName     NVARCHAR(200)  NOT NULL,
        Action       VARCHAR(10)    NOT NULL,          -- ADDED
        CreatedAt    DATETIME2(0)   NOT NULL CONSTRAINT DF_DoctorAiSuggestionAction_CreatedAt DEFAULT (SYSDATETIME()),
        CONSTRAINT CK_DoctorAiSuggestionAction_Source CHECK (Source IN ('AI', 'HABIT')),
        CONSTRAINT CK_DoctorAiSuggestionAction_Kind CHECK (ItemKind IN ('DIAGNOSIS', 'TEST', 'MEDICINE'))
    );
    CREATE INDEX IX_DoctorAiSuggestionAction_Doctor ON dbo.DoctorAiSuggestionAction (DoctorId, CreatedAt DESC);
END
GO

-- ── the switch, the patient and the doctor of one OPD visit (this branch only) ─────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_DoctorAi_Context
    @CompanyId    INT,
    @BranchId     INT,
    @OpdServiceId INT,
    @DoctorId     INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @today DATE = CAST(GETDATE() AS DATE);
    SELECT CAST(ISNULL((SELECT TOP 1 hs.EnableDoctorAiAssistant FROM dbo.HospitalSettings hs WHERE hs.BranchID = @BranchId), 0) AS BIT) AS Enabled,
           s.PatientId,
           CASE WHEN m.DateOfBirth IS NULL THEN NULL
                ELSE DATEDIFF(YEAR, m.DateOfBirth, @today)
                     - CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, m.DateOfBirth, @today), CAST(m.DateOfBirth AS DATE)) > @today THEN 1 ELSE 0 END
           END AS AgeYears,
           CASE WHEN m.DateOfBirth IS NULL THEN NULL ELSE DATEDIFF(MONTH, m.DateOfBirth, @today) END AS AgeMonths,
           m.Gender,
           NULLIF(LTRIM(RTRIM(m.KnownAllergies)), N'') AS KnownAllergies,
           sp.SpecialityName AS Speciality
      FROM dbo.PatientOPDService s
      JOIN dbo.PatientMaster m ON m.PatientId = s.PatientId
      LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = @DoctorId
      LEFT JOIN dbo.DoctorSpecialityMaster sp ON sp.SpecialityId = d.PrimarySpecialityId
     WHERE s.OPDServiceId = @OpdServiceId
       AND s.BranchId = @BranchId;
END
GO

-- ── the doctor's own saved consultations, one row per filled field (newest consultations first) ───────────────
-- EmrDataJson is keyed by field id (template edits keep field ids since 2713). Only fields the assistant can learn
-- from: text / choice fields (the complaint is picked in EMR.Api by AI role) and the Investigation / Medication lists.
CREATE OR ALTER PROCEDURE dbo.usp_Api_DoctorAi_DoctorHistory
    @CompanyId INT,
    @DoctorId  INT,
    @Top       INT = 800
AS
BEGIN
    SET NOCOUNT ON;
    WITH c AS (
        SELECT TOP (@Top) ec.ConsultationId, ec.EmrDataJson
          FROM dbo.EmrPatientConsultation ec
         WHERE ec.DoctorId = @DoctorId AND ec.CompanyId = @CompanyId AND ISJSON(ec.EmrDataJson) = 1
         ORDER BY ec.ConsultationId DESC
    )
    SELECT c.ConsultationId, f.FieldId, f.FieldName, f.FieldType, f.AiRole, sec.SectionName,
           CAST(j.[value] AS NVARCHAR(MAX)) AS Value
      FROM c
     CROSS APPLY OPENJSON(c.EmrDataJson) j
      JOIN dbo.EmrTemplateFields f ON CAST(f.FieldId AS NVARCHAR(20)) = j.[key]
      JOIN dbo.EmrTemplateSections sec ON sec.SectionId = f.SectionId
     WHERE f.FieldType IN ('Text', 'TextArea', 'RichText', 'Select', 'MultiSelect', 'Investigation', 'Medication')
       AND j.[type] IN (1, 2)                                   -- string / number values
       AND LEN(CAST(j.[value] AS NVARCHAR(MAX))) > 0;
END
GO

-- ── master candidates for suggested names ──────────────────────────────────────────────────────────────────────
-- @Items = JSON array of { "i": item index, "k": "TEST" | "MED", "t": a search word }. Returns up to 8 active master
-- rows per word; EMR.Api scores them against the whole suggested name and keeps the best.
CREATE OR ALTER PROCEDURE dbo.usp_Api_DoctorAi_MatchItems
    @CompanyId INT,
    @Items     NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT w.i AS ItemIndex, w.k AS Kind, x.ItemId, x.ItemName, x.Generic, x.Strength, x.Category
      FROM OPENJSON(@Items) WITH (i INT '$.i', k VARCHAR(10) '$.k', t NVARCHAR(100) '$.t') w
     CROSS APPLY (
        SELECT TOP (8) inv.InvestigationId AS ItemId, inv.InvestigationName AS ItemName, CAST(NULL AS NVARCHAR(200)) AS Generic,
               CAST(NULL AS NVARCHAR(100)) AS Strength, inv.Category
          FROM dbo.EmrInvestigationMaster inv
         WHERE w.k = 'TEST' AND inv.IsActive = 1 AND inv.CompanyId = @CompanyId AND LEN(w.t) >= 2
           AND inv.InvestigationName LIKE N'%' + w.t + N'%'
         ORDER BY LEN(inv.InvestigationName)
        UNION ALL
        SELECT TOP (8) med.MedicationId, med.MedicationName, med.GenericName, med.Strength, med.Category
          FROM dbo.EmrMedicationMaster med
         WHERE w.k = 'MED' AND med.IsActive = 1 AND med.CompanyId = @CompanyId AND LEN(w.t) >= 3
           AND (med.MedicationName LIKE N'%' + w.t + N'%' OR med.GenericName LIKE N'%' + w.t + N'%')
         ORDER BY LEN(med.MedicationName)
     ) x;
END
GO

-- ── audit ──────────────────────────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_DoctorAi_Log
    @CompanyId    INT,
    @BranchId     INT,
    @UserId       INT,
    @DoctorId     INT,
    @OpdServiceId INT,
    @PatientId    INT,
    @Kind         VARCHAR(10),
    @Model        NVARCHAR(120),
    @InputJson    NVARCHAR(MAX),
    @OutputJson   NVARCHAR(MAX),
    @DurationMs   INT,
    @Success      BIT,
    @Error        NVARCHAR(400) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    INSERT dbo.DoctorAiSuggestionLog (CompanyId, BranchId, UserId, DoctorId, OPDServiceId, PatientId, Kind, Model, InputJson, OutputJson, DurationMs, Success, Error)
    VALUES (@CompanyId, @BranchId, @UserId, @DoctorId, @OpdServiceId, @PatientId, @Kind, @Model, @InputJson, @OutputJson, @DurationMs, @Success, LEFT(@Error, 400));
    SELECT CAST(SCOPE_IDENTITY() AS BIGINT) AS LogId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_DoctorAi_Action
    @CompanyId    INT,
    @BranchId     INT,
    @UserId       INT,
    @LogId        BIGINT = NULL,
    @DoctorId     INT = NULL,
    @OpdServiceId INT = NULL,
    @Source       VARCHAR(10),
    @ItemKind     VARCHAR(12),
    @ItemId       INT = NULL,
    @ItemName     NVARCHAR(200),
    @Action       VARCHAR(10) = 'ADDED'
AS
BEGIN
    SET NOCOUNT ON;
    -- a log row of another company / branch is not linked
    IF @LogId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.DoctorAiSuggestionLog WHERE LogId = @LogId AND CompanyId = @CompanyId AND BranchId = @BranchId)
        SET @LogId = NULL;
    INSERT dbo.DoctorAiSuggestionAction (LogId, CompanyId, BranchId, UserId, DoctorId, OPDServiceId, Source, ItemKind, ItemId, ItemName, Action)
    VALUES (@LogId, @CompanyId, @BranchId, @UserId, @DoctorId, @OpdServiceId, @Source, @ItemKind, @ItemId, LEFT(@ItemName, 200), @Action);
    SELECT CAST(SCOPE_IDENTITY() AS BIGINT) AS ActionId;
END
GO
PRINT 'Script 2714 applied: Doctor AI assistant - branch switch, audit log and data procedures.';
GO
