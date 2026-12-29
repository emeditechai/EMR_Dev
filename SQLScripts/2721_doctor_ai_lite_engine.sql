-- ============================================================================================================
-- Migration: 2721_doctor_ai_lite_engine.sql
-- Lite AI: a second engine for the Doctor AI assistant and voice dictation in the EMR consultation, for small servers
-- (DOCTOR_AI_VOICE_PLAN.md section 12). Run it BEFORE the new EMR.Web is started (Hospital Settings reads the column).
--   HospitalSettings.DoctorAiEngine        Hospital Settings > OPD > AI Engine, per branch: FULL (AI server, as before) or
--                                          LITE (ML.NET and a small speech model inside EMR.Api). Default FULL.
--   usp_Api_DoctorAi_Context               also returns the engine.
--   usp_Api_DoctorAi_DoctorHistory         @DoctorId NULL = every doctor of the company (the Lite model learns from them).
--   usp_Api_DoctorAi_Engine                the branch's engine (each dictated phrase).
--   usp_Api_DoctorAi_MedicineWords         generic names of the EMR medicine master (puts misheard medicine names right).
-- Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.HospitalSettings', 'DoctorAiEngine') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD DoctorAiEngine NVARCHAR(10) NOT NULL
        CONSTRAINT DF_HospitalSettings_DoctorAiEngine DEFAULT (N'FULL')
        CONSTRAINT CK_HospitalSettings_DoctorAiEngine CHECK (DoctorAiEngine IN (N'FULL', N'LITE'));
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
           ISNULL((SELECT TOP 1 hs.DoctorAiEngine FROM dbo.HospitalSettings hs WHERE hs.BranchID = @BranchId), N'FULL') AS Engine,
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
    @DoctorId  INT = NULL,        -- NULL = every doctor of the company (2721)
    @Top       INT = 800
AS
BEGIN
    SET NOCOUNT ON;
    WITH c AS (
        SELECT TOP (@Top) ec.ConsultationId, ec.EmrDataJson
          FROM dbo.EmrPatientConsultation ec
         WHERE (@DoctorId IS NULL OR ec.DoctorId = @DoctorId) AND ec.CompanyId = @CompanyId AND ISJSON(ec.EmrDataJson) = 1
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

CREATE OR ALTER PROCEDURE dbo.usp_Api_DoctorAi_Engine @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT ISNULL((SELECT TOP 1 DoctorAiEngine FROM dbo.HospitalSettings WHERE BranchID = @BranchId), N'FULL') AS Engine;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_DoctorAi_MedicineWords @CompanyId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT DISTINCT TOP (3000) LTRIM(RTRIM(GenericName)) AS GenericName
      FROM dbo.EmrMedicationMaster
     WHERE CompanyId = @CompanyId AND IsActive = 1 AND NULLIF(LTRIM(RTRIM(GenericName)), N'') IS NOT NULL;
END
GO
PRINT 'Script 2721 applied: Doctor AI - Lite AI engine.';
GO
