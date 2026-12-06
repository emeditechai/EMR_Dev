-- ============================================================================================================
-- 2606  OPD > OPD Manual Prescription Upload (page OPD.MANUALRX).
--       For a Completed OPD bill: upload the doctor's handwritten / scanned prescription (PDF, JPG, PNG; several pages
--       allowed) and record what it prescribes - the medicine list and the lab test list.
--   OpdManualRx           one per OPD bill (OPDServiceId): patient, consulting doctor, notes, version (edit check).
--   OpdManualRxFile       the uploaded files. The file itself is kept by EMR.Web outside wwwroot (App_Data/OpdManualRx),
--                         never served directly; FilePath is relative to that folder. Removing a file only marks it.
--   OpdManualRxMedicine   prescribed medicines, picked from EMR Medication Master (MedicationId; the name is the master's).
--   Medicines, lab tests and notes are optional: a bill may have only the uploaded prescription.
--   OpdManualRxLabTest    prescribed lab tests, picked from LAB Investigation Master (TestId; the name is the master's).
--   Only Completed, active OPD bills of the caller's branch qualify; every procedure checks it again.
--   One Save sends the new files and the medicines / tests / notes together (usp_Api_OpdManualRx_Save, one transaction).
--   Controls: VIEW (open, list, view files), SAVE, UPLOAD (files with the save), REMOVEFILE, PRINT.
--   Notification: Settings > Notification Setup > Send OPD Manual Prescription (event OPD_MANUAL_RX), needs 2397, 2528, 2531.
--   No role is granted: give them in Utility > Roles & Permissions. Errors 52601-52639. Re-runnable.
-- ============================================================================================================
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ── tables ─────────────────────────────────────────────────────────────────────────────────────────────────
IF OBJECT_ID('dbo.OpdManualRx', 'U') IS NULL
CREATE TABLE dbo.OpdManualRx (
    RxId          INT IDENTITY(1, 1) NOT NULL CONSTRAINT PK_OpdManualRx PRIMARY KEY,
    CompanyId     INT            NOT NULL,
    BranchId      INT            NOT NULL,
    OPDServiceId  INT            NOT NULL,
    PatientId     INT            NOT NULL,
    DoctorId      INT            NULL,
    Notes         NVARCHAR(1000) NULL,
    Version       INT            NOT NULL CONSTRAINT DF_OpdManualRx_Version DEFAULT (1),
    CreatedBy     INT            NOT NULL,
    CreatedDate   DATETIME       NOT NULL CONSTRAINT DF_OpdManualRx_CreatedDate DEFAULT (GETDATE()),
    ModifiedBy    INT            NULL,
    ModifiedDate  DATETIME       NULL,
    CONSTRAINT UQ_OpdManualRx_OPDServiceId UNIQUE (OPDServiceId)
);
GO
IF OBJECT_ID('dbo.OpdManualRxFile', 'U') IS NULL
CREATE TABLE dbo.OpdManualRxFile (
    FileId            INT IDENTITY(1, 1) NOT NULL CONSTRAINT PK_OpdManualRxFile PRIMARY KEY,
    RxId              INT            NOT NULL CONSTRAINT FK_OpdManualRxFile_Rx REFERENCES dbo.OpdManualRx (RxId),
    OriginalFileName  NVARCHAR(260)  NOT NULL,
    FilePath          NVARCHAR(400)  NOT NULL,
    ContentType       VARCHAR(100)   NOT NULL,
    FileSizeBytes     BIGINT         NOT NULL,
    IsActive          BIT            NOT NULL CONSTRAINT DF_OpdManualRxFile_IsActive DEFAULT (1),
    UploadedBy        INT            NOT NULL,
    UploadedDate      DATETIME       NOT NULL CONSTRAINT DF_OpdManualRxFile_UploadedDate DEFAULT (GETDATE()),
    RemovedBy         INT            NULL,
    RemovedDate       DATETIME       NULL,
    RemoveReason      NVARCHAR(300)  NULL
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_OpdManualRxFile_RxId' AND object_id = OBJECT_ID('dbo.OpdManualRxFile'))
    CREATE INDEX IX_OpdManualRxFile_RxId ON dbo.OpdManualRxFile (RxId) INCLUDE (IsActive);
GO
IF OBJECT_ID('dbo.OpdManualRxMedicine', 'U') IS NULL
CREATE TABLE dbo.OpdManualRxMedicine (
    LineId        INT IDENTITY(1, 1) NOT NULL CONSTRAINT PK_OpdManualRxMedicine PRIMARY KEY,
    RxId          INT            NOT NULL CONSTRAINT FK_OpdManualRxMedicine_Rx REFERENCES dbo.OpdManualRx (RxId),
    SortOrder     INT            NOT NULL,
    MedicationId  INT            NULL,
    MedicineName  NVARCHAR(200)  NOT NULL,
    Dose          NVARCHAR(50)   NULL,
    Frequency     NVARCHAR(50)   NULL,
    Timing        NVARCHAR(30)   NULL,
    Route         NVARCHAR(50)   NULL,
    DurationValue INT            NULL,
    DurationUnit  VARCHAR(10)    NULL,
    Quantity      DECIMAL(10, 2) NULL,
    Instructions  NVARCHAR(300)  NULL
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_OpdManualRxMedicine_RxId' AND object_id = OBJECT_ID('dbo.OpdManualRxMedicine'))
    CREATE INDEX IX_OpdManualRxMedicine_RxId ON dbo.OpdManualRxMedicine (RxId);
GO
IF OBJECT_ID('dbo.OpdManualRxLabTest', 'U') IS NULL
CREATE TABLE dbo.OpdManualRxLabTest (
    LineId        INT IDENTITY(1, 1) NOT NULL CONSTRAINT PK_OpdManualRxLabTest PRIMARY KEY,
    RxId          INT            NOT NULL CONSTRAINT FK_OpdManualRxLabTest_Rx REFERENCES dbo.OpdManualRx (RxId),
    SortOrder     INT            NOT NULL,
    TestId        INT            NULL,
    TestName      NVARCHAR(200)  NOT NULL,
    Urgency       VARCHAR(10)    NOT NULL CONSTRAINT DF_OpdManualRxLabTest_Urgency DEFAULT ('ROUTINE'),
    Instructions  NVARCHAR(300)  NULL
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_OpdManualRxLabTest_RxId' AND object_id = OBJECT_ID('dbo.OpdManualRxLabTest'))
    CREATE INDEX IX_OpdManualRxLabTest_RxId ON dbo.OpdManualRxLabTest (RxId);
GO

-- descriptions (picked up by the data dictionary)
DECLARE @d TABLE (t SYSNAME, c SYSNAME NULL, v NVARCHAR(400));
INSERT @d VALUES
 (N'OpdManualRx', NULL, N'OPD Manual Prescription Upload: one row per Completed OPD bill whose handwritten prescription was uploaded or transcribed.'),
 (N'OpdManualRx', N'OPDServiceId', N'The OPD bill (PatientOPDService). One manual prescription per bill.'),
 (N'OpdManualRx', N'Version', N'Raised on every save; a save sent with an older version is refused (someone else saved first).'),
 (N'OpdManualRxFile', NULL, N'Uploaded prescription files (PDF / JPG / PNG) of an OPD manual prescription; the file is kept by EMR.Web under App_Data/OpdManualRx.'),
 (N'OpdManualRxFile', N'FilePath', N'Path relative to EMR.Web App_Data/OpdManualRx; never a public URL.'),
 (N'OpdManualRxFile', N'IsActive', N'0 = removed by a user (RemovedBy / RemovedDate / RemoveReason); the file stays on disk for audit.'),
 (N'OpdManualRxMedicine', NULL, N'Medicines on an OPD manual prescription.'),
 (N'OpdManualRxMedicine', N'MedicationId', N'EmrMedicationMaster.MedicationId when picked from the master; NULL when typed.'),
 (N'OpdManualRxMedicine', N'DurationUnit', N'DAYS / WEEKS / MONTHS.'),
 (N'OpdManualRxLabTest', NULL, N'Lab tests on an OPD manual prescription.'),
 (N'OpdManualRxLabTest', N'TestId', N'LabInvestigationMaster.Test_ID when picked from the master; NULL when typed.'),
 (N'OpdManualRxLabTest', N'Urgency', N'ROUTINE / URGENT.');
DECLARE @t SYSNAME, @c SYSNAME, @v NVARCHAR(400);
DECLARE dc CURSOR LOCAL FAST_FORWARD FOR SELECT t, c, v FROM @d;
OPEN dc;
FETCH NEXT FROM dc INTO @t, @c, @v;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF @c IS NULL
    BEGIN
        IF EXISTS (SELECT 1 FROM sys.extended_properties WHERE class = 1 AND major_id = OBJECT_ID(N'dbo.' + @t) AND minor_id = 0 AND name = N'MS_Description')
            EXEC sys.sp_updateextendedproperty @name = N'MS_Description', @value = @v, @level0type = N'SCHEMA', @level0name = N'dbo', @level1type = N'TABLE', @level1name = @t;
        ELSE
            EXEC sys.sp_addextendedproperty @name = N'MS_Description', @value = @v, @level0type = N'SCHEMA', @level0name = N'dbo', @level1type = N'TABLE', @level1name = @t;
    END
    ELSE IF EXISTS (SELECT 1 FROM sys.extended_properties WHERE class = 1 AND major_id = OBJECT_ID(N'dbo.' + @t) AND name = N'MS_Description'
                    AND minor_id = COLUMNPROPERTY(OBJECT_ID(N'dbo.' + @t), @c, 'ColumnId'))
        EXEC sys.sp_updateextendedproperty @name = N'MS_Description', @value = @v, @level0type = N'SCHEMA', @level0name = N'dbo',
             @level1type = N'TABLE', @level1name = @t, @level2type = N'COLUMN', @level2name = @c;
    ELSE
        EXEC sys.sp_addextendedproperty @name = N'MS_Description', @value = @v, @level0type = N'SCHEMA', @level0name = N'dbo',
             @level1type = N'TABLE', @level1name = @t, @level2type = N'COLUMN', @level2name = @c;
    FETCH NEXT FROM dc INTO @t, @c, @v;
END
CLOSE dc;
DEALLOCATE dc;
GO

-- ── shared check: a Completed, active OPD bill of the branch ────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_OpdManualRx_CheckBill
    @CompanyId INT, @BranchId INT, @OPDServiceId INT, @PatientId INT OUTPUT, @DoctorId INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @status NVARCHAR(50), @active BIT, @branch INT;
    SELECT @status = s.Status, @active = s.IsActive, @branch = s.BranchId, @PatientId = s.PatientId, @DoctorId = s.ConsultingDoctorId
      FROM dbo.PatientOPDService s
     WHERE s.OPDServiceId = @OPDServiceId AND ISNULL(s.CompanyId, @CompanyId) = @CompanyId;
    IF @branch IS NULL OR @branch <> @BranchId THROW 52601, 'The OPD bill was not found in this branch.', 1;
    IF ISNULL(@active, 0) = 0 THROW 52602, 'The OPD bill is cancelled.', 1;
    IF ISNULL(@status, '') <> 'Completed' THROW 52603, 'The consultation of this OPD bill is not Completed yet. A manual prescription can be recorded only after the visit is Completed.', 1;
END;
GO

-- ── list: Completed OPD bills of the branch ─────────────────────────────────────────────────────────────────
-- RS1 bills (max 500, newest first); RS2 doctors who have Completed bills in the period (filter list).
--   @Search  bill no, token, patient name, UHID or mobile.   @RxState  ALL / PENDING (nothing recorded) / DONE.
CREATE OR ALTER PROCEDURE dbo.usp_Api_OpdManualRx_Bills
    @CompanyId INT, @BranchId INT, @FromDate DATE, @ToDate DATE,
    @Search NVARCHAR(100) = NULL, @DoctorId INT = NULL, @RxState VARCHAR(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @FromDate IS NULL OR @ToDate IS NULL THROW 52604, 'Choose the from and to dates.', 1;
    IF @ToDate < @FromDate THROW 52605, 'The to date is before the from date.', 1;
    IF DATEDIFF(DAY, @FromDate, @ToDate) > 366 THROW 52606, 'Choose a period of one year or less.', 1;
    DECLARE @From DATETIME2 = @FromDate, @To DATETIME2 = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME2));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');
    SET @RxState = ISNULL(NULLIF(UPPER(LTRIM(RTRIM(@RxState))), ''), 'ALL');
    IF @RxState NOT IN ('ALL', 'PENDING', 'DONE') SET @RxState = 'ALL';
    DECLARE @like NVARCHAR(110) = N'%' + REPLACE(REPLACE(REPLACE(@Search, N'[', N'[[]'), N'%', N'[%]'), N'_', N'[_]') + N'%';

    SELECT TOP (500)
           s.OPDServiceId, s.OPDBillNo AS BillNo, s.TokenNo, s.CreatedDate AS BillDate, s.VisitDate,
           p.PatientId, p.PatientCode AS Uhid,
           LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', NULLIF(p.MiddleName, '') + ' ', p.LastName))) AS PatientName,
           p.Gender, p.PhoneNumber AS Mobile,
           CASE WHEN p.DateOfBirth IS NOT NULL THEN DATEDIFF(YEAR, p.DateOfBirth, GETDATE())
                      - CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, p.DateOfBirth, GETDATE()), p.DateOfBirth) > GETDATE() THEN 1 ELSE 0 END END AS AgeYears,
           s.ConsultingDoctorId AS DoctorId,
           ISNULL(NULLIF(LTRIM(RTRIM(ISNULL(d.NamePrefix + ' ', '') + ISNULL(d.FullName, ''))), ''), 'No doctor') AS DoctorName,
           rx.RxId,
           ISNULL(f.Files, 0) AS Files, ISNULL(m.Medicines, 0) AS Medicines, ISNULL(l.Tests, 0) AS Tests,
           ISNULL(rx.ModifiedDate, rx.CreatedDate) AS RxUpdatedAt
      FROM dbo.PatientOPDService s
      INNER JOIN dbo.PatientMaster p ON p.PatientId = s.PatientId
      LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = s.ConsultingDoctorId
      LEFT JOIN dbo.OpdManualRx rx ON rx.OPDServiceId = s.OPDServiceId
      OUTER APPLY (SELECT COUNT(1) AS Files FROM dbo.OpdManualRxFile x WHERE x.RxId = rx.RxId AND x.IsActive = 1) f
      OUTER APPLY (SELECT COUNT(1) AS Medicines FROM dbo.OpdManualRxMedicine x WHERE x.RxId = rx.RxId) m
      OUTER APPLY (SELECT COUNT(1) AS Tests FROM dbo.OpdManualRxLabTest x WHERE x.RxId = rx.RxId) l
     WHERE s.BranchId = @BranchId AND ISNULL(s.CompanyId, @CompanyId) = @CompanyId
       AND s.IsActive = 1 AND s.Status = 'Completed'
       AND s.CreatedDate >= @From AND s.CreatedDate < @To
       AND (@DoctorId IS NULL OR s.ConsultingDoctorId = @DoctorId)
       AND (@Search IS NULL OR s.OPDBillNo LIKE @like OR s.TokenNo LIKE @like OR p.PatientCode LIKE @like OR p.PhoneNumber LIKE @like
            OR CONCAT(p.FirstName, ' ', NULLIF(p.MiddleName, '') + ' ', p.LastName) LIKE @like
            OR CONCAT(p.FirstName, ' ', p.LastName) LIKE @like)
       AND (@RxState = 'ALL'
            OR (@RxState = 'DONE' AND (ISNULL(f.Files, 0) + ISNULL(m.Medicines, 0) + ISNULL(l.Tests, 0)) > 0)
            OR (@RxState = 'PENDING' AND (ISNULL(f.Files, 0) + ISNULL(m.Medicines, 0) + ISNULL(l.Tests, 0)) = 0))
     ORDER BY s.CreatedDate DESC, s.OPDServiceId DESC;

    SELECT DISTINCT d.DoctorId, ISNULL(NULLIF(LTRIM(RTRIM(ISNULL(d.NamePrefix + ' ', '') + ISNULL(d.FullName, ''))), ''), 'Doctor ' + CAST(d.DoctorId AS VARCHAR(12))) AS DoctorName
      FROM dbo.PatientOPDService s
      INNER JOIN dbo.DoctorMaster d ON d.DoctorId = s.ConsultingDoctorId
     WHERE s.BranchId = @BranchId AND ISNULL(s.CompanyId, @CompanyId) = @CompanyId AND s.IsActive = 1 AND s.Status = 'Completed'
       AND s.CreatedDate >= @From AND s.CreatedDate < @To
     ORDER BY DoctorName;
END;
GO

-- ── one bill: RS1 header, RS2 files, RS3 medicines, RS4 lab tests ───────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_OpdManualRx_Get
    @CompanyId INT, @BranchId INT, @OPDServiceId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @patient INT, @doctor INT;
    EXEC dbo.usp_OpdManualRx_CheckBill @CompanyId, @BranchId, @OPDServiceId, @patient OUTPUT, @doctor OUTPUT;
    DECLARE @rx INT = (SELECT RxId FROM dbo.OpdManualRx WHERE OPDServiceId = @OPDServiceId);

    SELECT s.OPDServiceId, s.OPDBillNo AS BillNo, s.TokenNo, s.CreatedDate AS BillDate, s.VisitDate, s.BranchId,
           p.PatientId, p.PatientCode AS Uhid,
           LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', NULLIF(p.MiddleName, '') + ' ', p.LastName))) AS PatientName,
           p.Gender, p.PhoneNumber AS Mobile, p.KnownAllergies,
           CASE WHEN p.DateOfBirth IS NOT NULL THEN DATEDIFF(YEAR, p.DateOfBirth, GETDATE())
                      - CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, p.DateOfBirth, GETDATE()), p.DateOfBirth) > GETDATE() THEN 1 ELSE 0 END END AS AgeYears,
           s.ConsultingDoctorId AS DoctorId,
           ISNULL(NULLIF(LTRIM(RTRIM(ISNULL(d.NamePrefix + ' ', '') + ISNULL(d.FullName, ''))), ''), 'No doctor') AS DoctorName,
           rx.RxId, rx.Notes, ISNULL(rx.Version, 0) AS Version,
           rx.CreatedDate AS RxCreatedAt, ISNULL(NULLIF(cu.FullName, ''), cu.Username) AS RxCreatedBy,
           rx.ModifiedDate AS RxModifiedAt, ISNULL(NULLIF(mu.FullName, ''), mu.Username) AS RxModifiedBy
      FROM dbo.PatientOPDService s
      INNER JOIN dbo.PatientMaster p ON p.PatientId = s.PatientId
      LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = s.ConsultingDoctorId
      LEFT JOIN dbo.OpdManualRx rx ON rx.RxId = @rx
      LEFT JOIN dbo.Users cu ON cu.Id = rx.CreatedBy
      LEFT JOIN dbo.Users mu ON mu.Id = rx.ModifiedBy
     WHERE s.OPDServiceId = @OPDServiceId;

    SELECT f.FileId, f.OriginalFileName, f.ContentType, f.FileSizeBytes, f.UploadedDate, ISNULL(NULLIF(u.FullName, ''), u.Username) AS UploadedBy,
           f.FilePath
      FROM dbo.OpdManualRxFile f LEFT JOIN dbo.Users u ON u.Id = f.UploadedBy
     WHERE f.RxId = @rx AND f.IsActive = 1
     ORDER BY f.FileId;

    SELECT LineId, SortOrder, MedicationId, MedicineName, Dose, Frequency, Timing, Route, DurationValue, DurationUnit, Quantity, Instructions
      FROM dbo.OpdManualRxMedicine WHERE RxId = @rx ORDER BY SortOrder, LineId;

    SELECT LineId, SortOrder, TestId, TestName, Urgency, Instructions
      FROM dbo.OpdManualRxLabTest WHERE RxId = @rx ORDER BY SortOrder, LineId;
END;
GO

-- ── save, in one go: new prescription files + notes + medicines + lab tests (the lists are replaced as sent) ─
-- @Version: the version the page loaded (0 = none yet); refused when someone saved in between.
-- @Files     JSON [{originalFileName, filePath, contentType, fileSizeBytes}] - files the web has just stored; added to the bill.
-- @Medicines JSON [{medicationId, medicineName, dose, frequency, timing, route, durationValue, durationUnit, quantity, instructions}]
-- @Tests     JSON [{testId, testName, urgency, instructions}]
CREATE OR ALTER PROCEDURE dbo.usp_Api_OpdManualRx_Save
    @CompanyId INT, @BranchId INT, @UserId INT, @OPDServiceId INT, @Version INT = 0,
    @Notes NVARCHAR(MAX) = NULL, @Medicines NVARCHAR(MAX) = NULL, @Tests NVARCHAR(MAX) = NULL, @Files NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT;
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN rx_sp;
        DECLARE @patient INT, @doctor INT;
        EXEC dbo.usp_OpdManualRx_CheckBill @CompanyId, @BranchId, @OPDServiceId, @patient OUTPUT, @doctor OUTPUT;

        SET @Notes = NULLIF(LTRIM(RTRIM(@Notes)), N'');
        IF LEN(@Notes) > 1000 THROW 52610, 'Notes / advice can have at most 1000 characters.', 1;
        SET @Medicines = ISNULL(NULLIF(LTRIM(RTRIM(@Medicines)), N''), N'[]');
        SET @Tests = ISNULL(NULLIF(LTRIM(RTRIM(@Tests)), N''), N'[]');
        IF ISJSON(@Medicines) = 0 OR LEFT(@Medicines, 1) <> N'[' THROW 52611, 'The medicine list could not be read. Reload the page and try again.', 1;
        IF ISJSON(@Tests) = 0 OR LEFT(@Tests, 1) <> N'[' THROW 52612, 'The lab test list could not be read. Reload the page and try again.', 1;

        DECLARE @m TABLE (Seq INT, MedicationId INT NULL, MedicineName NVARCHAR(400), Dose NVARCHAR(200), Frequency NVARCHAR(200), Timing NVARCHAR(200),
                          Route NVARCHAR(200), DurationValue INT, DurationUnit VARCHAR(20), Quantity DECIMAL(12, 2), Instructions NVARCHAR(1000));
        INSERT @m
        SELECT CAST(j.[key] AS INT) + 1,
               TRY_CAST(JSON_VALUE(j.value, '$.medicationId') AS INT),
               NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.medicineName'))), N''),
               NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.dose'))), N''),
               NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.frequency'))), N''),
               NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.timing'))), N''),
               NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.route'))), N''),
               TRY_CAST(JSON_VALUE(j.value, '$.durationValue') AS INT),
               NULLIF(UPPER(LTRIM(RTRIM(JSON_VALUE(j.value, '$.durationUnit')))), ''),
               TRY_CAST(JSON_VALUE(j.value, '$.quantity') AS DECIMAL(12, 2)),
               NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.instructions'))), N'')
          FROM OPENJSON(@Medicines) j;

        DECLARE @l TABLE (Seq INT, TestId INT NULL, TestName NVARCHAR(400), Urgency VARCHAR(20), Instructions NVARCHAR(1000));
        INSERT @l
        SELECT CAST(j.[key] AS INT) + 1,
               TRY_CAST(JSON_VALUE(j.value, '$.testId') AS INT),
               NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.testName'))), N''),
               ISNULL(NULLIF(UPPER(LTRIM(RTRIM(JSON_VALUE(j.value, '$.urgency')))), ''), 'ROUTINE'),
               NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.instructions'))), N'')
          FROM OPENJSON(@Tests) j;

        SET @Files = ISNULL(NULLIF(LTRIM(RTRIM(@Files)), N''), N'[]');
        IF ISJSON(@Files) = 0 OR LEFT(@Files, 1) <> N'[' THROW 52629, 'The uploaded file list could not be read. Choose the files again.', 1;
        DECLARE @f TABLE (Seq INT, OriginalFileName NVARCHAR(400), FilePath NVARCHAR(500), ContentType VARCHAR(200), FileSizeBytes BIGINT);
        INSERT @f
        SELECT CAST(j.[key] AS INT) + 1,
               NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.originalFileName'))), N''),
               NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.filePath'))), N''),
               NULLIF(LTRIM(RTRIM(JSON_VALUE(j.value, '$.contentType'))), ''),
               TRY_CAST(JSON_VALUE(j.value, '$.fileSizeBytes') AS BIGINT)
          FROM OPENJSON(@Files) j;

        DECLARE @e NVARCHAR(400), @seq INT;
        -- files
        SELECT TOP 1 @seq = Seq FROM @f WHERE OriginalFileName IS NULL OR FilePath IS NULL OR LEN(FilePath) > 400 ORDER BY Seq;
        IF @seq IS NOT NULL BEGIN SET @e = CONCAT(N'File ', @seq, N' could not be stored. Choose it again.'); THROW 52630, @e, 1; END
        SELECT TOP 1 @e = OriginalFileName FROM @f WHERE ISNULL(ContentType, '') NOT IN ('application/pdf', 'image/jpeg', 'image/png');
        IF @e IS NOT NULL BEGIN SET @e = CONCAT(@e, N': upload a PDF, JPG or PNG file.'); THROW 52631, @e, 1; END
        SELECT TOP 1 @e = OriginalFileName FROM @f WHERE ISNULL(FileSizeBytes, 0) <= 0 OR FileSizeBytes > 10485760;
        IF @e IS NOT NULL BEGIN SET @e = CONCAT(@e, N': the file must be larger than 0 bytes and at most 10 MB.'); THROW 52632, @e, 1; END
        SET @e = NULL; SET @seq = NULL;
        IF (SELECT COUNT(1) FROM @m) > 50 THROW 52613, 'A prescription can have at most 50 medicines.', 1;
        IF (SELECT COUNT(1) FROM @l) > 50 THROW 52614, 'A prescription can have at most 50 lab tests.', 1;

        -- medicines
        SELECT TOP 1 @seq = Seq FROM @m WHERE MedicineName IS NULL AND MedicationId IS NULL ORDER BY Seq;
        IF @seq IS NOT NULL BEGIN SET @e = CONCAT(N'Medicine row ', @seq, N': pick the medicine from the Medication Master.'); THROW 52615, @e, 1; END
        SELECT TOP 1 @seq = Seq FROM @m WHERE LEN(MedicineName) > 200 OR LEN(Dose) > 50 OR LEN(Frequency) > 50 OR LEN(Timing) > 30 OR LEN(Route) > 50
                                             OR LEN(Instructions) > 300 ORDER BY Seq;
        IF @seq IS NOT NULL BEGIN SET @e = CONCAT(N'Medicine row ', @seq, N': a value is too long (name 200, dose / frequency / route 50, timing 30, instructions 300 characters).'); THROW 52616, @e, 1; END
        SELECT TOP 1 @seq = Seq FROM @m WHERE DurationValue IS NOT NULL AND (DurationValue < 1 OR DurationValue > 365) ORDER BY Seq;
        IF @seq IS NOT NULL BEGIN SET @e = CONCAT(N'Medicine row ', @seq, N': the duration must be between 1 and 365.'); THROW 52617, @e, 1; END
        SELECT TOP 1 @seq = Seq FROM @m WHERE (DurationValue IS NOT NULL AND ISNULL(DurationUnit, '') NOT IN ('DAYS', 'WEEKS', 'MONTHS'))
                                             OR (DurationValue IS NULL AND DurationUnit IS NOT NULL AND DurationUnit NOT IN ('DAYS', 'WEEKS', 'MONTHS')) ORDER BY Seq;
        IF @seq IS NOT NULL BEGIN SET @e = CONCAT(N'Medicine row ', @seq, N': choose the duration unit (days, weeks or months).'); THROW 52618, @e, 1; END
        SELECT TOP 1 @seq = Seq FROM @m WHERE Quantity IS NOT NULL AND (Quantity <= 0 OR Quantity > 9999) ORDER BY Seq;
        IF @seq IS NOT NULL BEGIN SET @e = CONCAT(N'Medicine row ', @seq, N': the quantity must be more than 0 and at most 9999.'); THROW 52619, @e, 1; END
        SELECT TOP 1 @seq = m.Seq FROM @m m
         WHERE m.MedicationId IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.EmrMedicationMaster x WHERE x.MedicationId = m.MedicationId AND ISNULL(x.CompanyId, @CompanyId) = @CompanyId
                                                                                                AND ISNULL(x.IsActive, 1) = 1)
         ORDER BY m.Seq;
        IF @seq IS NOT NULL BEGIN SET @e = CONCAT(N'Medicine row ', @seq, N': pick the medicine from the Medication Master (Master > EMR Medications).'); THROW 52620, @e, 1; END
        UPDATE m SET MedicineName = x.MedicationName FROM @m m INNER JOIN dbo.EmrMedicationMaster x ON x.MedicationId = m.MedicationId;
        SET @e = NULL;
        SELECT TOP 1 @e = MIN(MedicineName) FROM @m GROUP BY MedicationId, ISNULL(Dose, N''), ISNULL(Frequency, N'') HAVING COUNT(1) > 1;
        IF @e IS NOT NULL BEGIN SET @e = CONCAT(N'"', @e, N'" is entered twice with the same dose and frequency. Remove the extra row.'); THROW 52621, @e, 1; END

        -- lab tests
        SET @seq = NULL;
        SELECT TOP 1 @seq = Seq FROM @l WHERE TestName IS NULL AND TestId IS NULL ORDER BY Seq;
        IF @seq IS NOT NULL BEGIN SET @e = CONCAT(N'Lab test row ', @seq, N': pick the test from the LAB Investigation Master.'); THROW 52622, @e, 1; END
        SELECT TOP 1 @seq = Seq FROM @l WHERE LEN(TestName) > 200 OR LEN(Instructions) > 300 ORDER BY Seq;
        IF @seq IS NOT NULL BEGIN SET @e = CONCAT(N'Lab test row ', @seq, N': a value is too long (name 200, instructions 300 characters).'); THROW 52623, @e, 1; END
        SELECT TOP 1 @seq = Seq FROM @l WHERE Urgency NOT IN ('ROUTINE', 'URGENT') ORDER BY Seq;
        IF @seq IS NOT NULL BEGIN SET @e = CONCAT(N'Lab test row ', @seq, N': choose Routine or Urgent.'); THROW 52624, @e, 1; END
        SELECT TOP 1 @seq = l.Seq FROM @l l
         WHERE l.TestId IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.LabInvestigationMaster x WHERE x.Test_ID = l.TestId AND ISNULL(x.CompanyId, @CompanyId) = @CompanyId
                                                                                         AND ISNULL(x.IsDeleted, 0) = 0 AND ISNULL(x.Status, 1) = 1)
         ORDER BY l.Seq;
        IF @seq IS NOT NULL BEGIN SET @e = CONCAT(N'Lab test row ', @seq, N': pick the test from the LAB Investigation Master.'); THROW 52625, @e, 1; END
        UPDATE l SET TestName = x.Test_Name FROM @l l INNER JOIN dbo.LabInvestigationMaster x ON x.Test_ID = l.TestId;
        SET @e = NULL;
        SELECT TOP 1 @e = MIN(TestName) FROM @l GROUP BY TestId HAVING COUNT(1) > 1;
        IF @e IS NOT NULL BEGIN SET @e = CONCAT(N'"', @e, N'" is entered twice. Remove the extra row.'); THROW 52626, @e, 1; END

        -- header (one per bill), with the edit check
        DECLARE @rx INT, @ver INT;
        SELECT @rx = RxId, @ver = Version FROM dbo.OpdManualRx WITH (UPDLOCK, HOLDLOCK) WHERE OPDServiceId = @OPDServiceId;
        IF @rx IS NOT NULL AND ISNULL(@Version, 0) <> @ver
            THROW 52627, 'Someone else saved this prescription after you opened it. Reload the bill to see their changes, then save again.', 1;
        IF @rx IS NULL
        BEGIN
            IF ISNULL(@Version, 0) <> 0
                THROW 52627, 'Someone else changed this prescription after you opened it. Reload the bill to see their changes, then save again.', 1;
            -- medicines, lab tests and notes are optional (uploading the prescription alone is enough): nothing to keep
            IF NOT EXISTS (SELECT 1 FROM @m) AND NOT EXISTS (SELECT 1 FROM @l) AND @Notes IS NULL AND NOT EXISTS (SELECT 1 FROM @f)
            BEGIN
                IF @tc = 0 COMMIT;
                SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, CAST(NULL AS INT) AS RxId, 0 AS Version, 0 AS Medicines, 0 AS Tests,
                       0 AS NewFiles, 0 AS Files;
                RETURN;
            END
            INSERT dbo.OpdManualRx (CompanyId, BranchId, OPDServiceId, PatientId, DoctorId, Notes, Version, CreatedBy)
            VALUES (@CompanyId, @BranchId, @OPDServiceId, @patient, @doctor, @Notes, 1, @UserId);
            SET @rx = SCOPE_IDENTITY(); SET @ver = 1;
        END
        ELSE
        BEGIN
            SET @ver = @ver + 1;
            UPDATE dbo.OpdManualRx SET Notes = @Notes, Version = @ver, ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE RxId = @rx;
        END

        DELETE dbo.OpdManualRxMedicine WHERE RxId = @rx;
        INSERT dbo.OpdManualRxMedicine (RxId, SortOrder, MedicationId, MedicineName, Dose, Frequency, Timing, Route, DurationValue, DurationUnit, Quantity, Instructions)
        SELECT @rx, Seq, MedicationId, MedicineName, Dose, Frequency, Timing, Route, DurationValue, CASE WHEN DurationValue IS NULL THEN NULL ELSE DurationUnit END, Quantity, Instructions
          FROM @m;
        DELETE dbo.OpdManualRxLabTest WHERE RxId = @rx;
        INSERT dbo.OpdManualRxLabTest (RxId, SortOrder, TestId, TestName, Urgency, Instructions)
        SELECT @rx, Seq, TestId, TestName, Urgency, Instructions FROM @l;

        IF (SELECT COUNT(1) FROM dbo.OpdManualRxFile WHERE RxId = @rx AND IsActive = 1) + (SELECT COUNT(1) FROM @f) > 10
            THROW 52633, 'A bill can have at most 10 prescription files. Remove one, or choose fewer files.', 1;
        INSERT dbo.OpdManualRxFile (RxId, OriginalFileName, FilePath, ContentType, FileSizeBytes, UploadedBy)
        SELECT @rx, LEFT(OriginalFileName, 260), FilePath, ContentType, FileSizeBytes, @UserId FROM @f ORDER BY Seq;

        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @rx AS RxId, @ver AS Version,
               (SELECT COUNT(1) FROM @m) AS Medicines, (SELECT COUNT(1) FROM @l) AS Tests, (SELECT COUNT(1) FROM @f) AS NewFiles,
               (SELECT COUNT(1) FROM dbo.OpdManualRxFile WHERE RxId = @rx AND IsActive = 1) AS Files;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN rx_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- files are added only by usp_Api_OpdManualRx_Save now (one save: files + medicines + tests)
DROP PROCEDURE IF EXISTS dbo.usp_Api_OpdManualRx_AddFile;
GO

-- ── remove a file (marked, kept on disk) ────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_OpdManualRx_RemoveFile
    @CompanyId INT, @BranchId INT, @UserId INT, @FileId INT, @Reason NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT;
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN rx_sp;
        DECLARE @bill INT, @active BIT;
        SELECT @bill = rx.OPDServiceId, @active = f.IsActive
          FROM dbo.OpdManualRxFile f INNER JOIN dbo.OpdManualRx rx ON rx.RxId = f.RxId
         WHERE f.FileId = @FileId AND rx.CompanyId = @CompanyId AND rx.BranchId = @BranchId;
        IF @bill IS NULL THROW 52634, 'The file was not found in this branch.', 1;
        IF @active = 0 THROW 52635, 'The file was already removed. Reload the bill.', 1;
        SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
        IF @Reason IS NULL THROW 52636, 'Enter why the file is being removed.', 1;
        IF LEN(@Reason) > 300 THROW 52637, 'The reason can have at most 300 characters.', 1;
        DECLARE @patient INT, @doctor INT;
        EXEC dbo.usp_OpdManualRx_CheckBill @CompanyId, @BranchId, @bill, @patient OUTPUT, @doctor OUTPUT;
        UPDATE dbo.OpdManualRxFile SET IsActive = 0, RemovedBy = @UserId, RemovedDate = GETDATE(), RemoveReason = @Reason WHERE FileId = @FileId;
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @FileId AS FileId, @bill AS OPDServiceId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN rx_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- ── a file to show (active, of the branch) ──────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_OpdManualRx_File
    @CompanyId INT, @BranchId INT, @FileId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT f.FileId, f.OriginalFileName, f.FilePath, f.ContentType, f.FileSizeBytes, rx.OPDServiceId
      FROM dbo.OpdManualRxFile f INNER JOIN dbo.OpdManualRx rx ON rx.RxId = f.RxId
     WHERE f.FileId = @FileId AND f.IsActive = 1 AND rx.CompanyId = @CompanyId AND rx.BranchId = @BranchId;
END;
GO

-- ── lookups: medicines (EMR Medication Master) and lab tests (LAB Investigation Master) ─────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_OpdManualRx_SearchMedicines
    @CompanyId INT, @Search NVARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');
    DECLARE @like NVARCHAR(110) = N'%' + REPLACE(REPLACE(REPLACE(@Search, N'[', N'[[]'), N'%', N'[%]'), N'_', N'[_]') + N'%';
    SELECT TOP (30) MedicationId, MedicationName, GenericName, Strength, Category, RouteOfAdministration AS Route
      FROM dbo.EmrMedicationMaster
     WHERE ISNULL(IsActive, 1) = 1 AND ISNULL(CompanyId, @CompanyId) = @CompanyId
       AND (@Search IS NULL OR MedicationName LIKE @like OR GenericName LIKE @like)
     ORDER BY CASE WHEN MedicationName LIKE @Search + N'%' THEN 0 ELSE 1 END, MedicationName;
END;
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_OpdManualRx_SearchTests
    @CompanyId INT, @Search NVARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');
    DECLARE @like NVARCHAR(110) = N'%' + REPLACE(REPLACE(REPLACE(@Search, N'[', N'[[]'), N'%', N'[%]'), N'_', N'[_]') + N'%';
    SELECT TOP (30) Test_ID AS TestId, Test_Code AS TestCode, Test_Name AS TestName
      FROM dbo.LabInvestigationMaster
     WHERE ISNULL(Status, 1) = 1 AND ISNULL(IsDeleted, 0) = 0 AND ISNULL(CompanyId, @CompanyId) = @CompanyId
       AND (@Search IS NULL OR Test_Name LIKE @like OR Test_Code LIKE @like OR Reporting_Name LIKE @like)
     ORDER BY CASE WHEN Test_Name LIKE @Search + N'%' OR Test_Code = @Search THEN 0 ELSE 1 END, Test_Name;
END;
GO

-- ── menu: OPD > OPD Manual Prescription Upload (after Patient Vitals) ───────────────────────────────────────
DECLARE @nav INT, @page INT, @ctl INT;
SELECT @nav = Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = N'OPD' AND CompanyId = 1;
IF @nav IS NULL THROW 52639, 'Menu OPD is missing.', 1;
EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = 1, @Menu_ID = @nav, @Page_Code = N'OPD.MANUALRX', @Title = N'OPD Manual Prescription Upload',
     @Controller = N'OpdManualRx', @Action = N'Index', @Show_In_Menu = 1, @Sort_Order = 85, @Icon = N'bi bi-file-earmark-medical me-2',
     @Route_Values = NULL, @Link_Target = NULL, @UserId = NULL, @Page_ID = @page OUTPUT;

DECLARE @k TABLE (Code VARCHAR(30), Title NVARCHAR(100), Sort INT, Method VARCHAR(10), Actions NVARCHAR(400));
INSERT @k VALUES
 ('VIEW',       N'Open page, find bills, view files', 10, 'GET',  N'Index,Bills,Detail,ViewFile,SearchMedicines,SearchTests'),
 ('SAVE',       N'Save medicines, lab tests and notes', 20, 'POST', N'Save'),
 ('UPLOAD',     N'Upload prescription files (with Save)', 30, 'POST', N''),
 ('REMOVEFILE', N'Remove an uploaded file',            40, 'POST', N'RemoveFile'),
 ('PRINT',      N'Print the prescription',             50, 'GET',  N'Print');
DECLARE @code VARCHAR(30), @title NVARCHAR(100), @sort INT, @method VARCHAR(10), @actions NVARCHAR(400), @one NVARCHAR(60);
DECLARE k CURSOR LOCAL FAST_FORWARD FOR SELECT Code, Title, Sort, Method, Actions FROM @k;
OPEN k; FETCH NEXT FROM k INTO @code, @title, @sort, @method, @actions;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @ctl = NULL;
    SELECT @ctl = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = @code;
    IF @ctl IS NULL EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = @code, @Title = @title, @Sort_Order = @sort, @Control_ID = @ctl OUTPUT;
    DECLARE e CURSOR LOCAL FAST_FORWARD FOR SELECT value FROM STRING_SPLIT(@actions, ',') WHERE value <> N'';
    OPEN e; FETCH NEXT FROM e INTO @one;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = @method, @Controller = N'OpdManualRx', @Action = @one, @Source = 'SEED';
        FETCH NEXT FROM e INTO @one;
    END
    CLOSE e; DEALLOCATE e;
    FETCH NEXT FROM k INTO @code, @title, @sort, @method, @actions;
END
CLOSE k; DEALLOCATE k;
GO

-- the separate Upload action is gone (files go with Save)
UPDATE dbo.PageEndpointMap SET IsActive = 0 WHERE Controller = N'OpdManualRx' AND Action = N'Upload';
GO

-- ── Settings > Notification Setup > Send OPD Manual Prescription (area OPD_MANUAL_RX, event OPD_MANUAL_RX) ───
-- When a manual prescription is saved (files and / or medicines / lab tests), the users chosen for the branch get the
-- prescription - patient, bill, doctor, medicines, lab tests, advice - with the uploaded files attached, by WhatsApp
-- (users with a mobile in User Master) and / or e-mail, and in their bell (live push). Off until switched on per branch.
MERGE dbo.AuditNotifyArea AS t
USING (VALUES ('OPD_MANUAL_RX', N'Send OPD Manual Prescription',
               N'When a manual prescription is saved on OPD > OPD Manual Prescription Upload: the uploaded prescription with the medicines and lab tests advised, to the users you choose - by WhatsApp, e-mail and their notification bell.',
               'bi-file-earmark-medical', 50)) AS s (AreaCode, Title, Description, Icon, SortOrder) ON t.AreaCode = s.AreaCode
WHEN MATCHED THEN UPDATE SET Title = s.Title, Description = s.Description, Icon = s.Icon, SortOrder = s.SortOrder
WHEN NOT MATCHED THEN INSERT (AreaCode, Title, Description, Icon, SortOrder) VALUES (s.AreaCode, s.Title, s.Description, s.Icon, s.SortOrder);
GO
MERGE dbo.AuditNotifyEvent AS t
USING (VALUES ('OPD_MANUAL_RX', 'OPD', 'OPD_MANUAL_RX', N'OPD manual prescription saved',
     N'The prescription uploaded for a Completed OPD bill (files attached) with the medicines, lab tests and advice recorded - sent each time it is saved. WhatsApp goes to users with a mobile number; the bell always.',
     'bi-file-earmark-medical', 510, 1, 0, 0, 0, 0)
) AS s (EventCode, Module, AreaCode, Title, Description, Icon, SortOrder, SupportsEmail, SupportsDoctor, IsDaily, HasThreshold, HasAmountThreshold)
ON t.EventCode = s.EventCode
WHEN MATCHED THEN UPDATE SET Module = s.Module, AreaCode = s.AreaCode, Title = s.Title, Description = s.Description, Icon = s.Icon, SortOrder = s.SortOrder,
     SupportsEmail = s.SupportsEmail, SupportsDoctor = s.SupportsDoctor, IsDaily = s.IsDaily, HasThreshold = s.HasThreshold, HasAmountThreshold = s.HasAmountThreshold
WHEN NOT MATCHED THEN INSERT (EventCode, Module, AreaCode, Title, Description, Icon, SortOrder, SupportsEmail, SupportsDoctor, IsDaily, HasThreshold, HasAmountThreshold)
     VALUES (s.EventCode, s.Module, s.AreaCode, s.Title, s.Description, s.Icon, s.SortOrder, s.SupportsEmail, s.SupportsDoctor, s.IsDaily, s.HasThreshold, s.HasAmountThreshold);
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT 'Script 2606 applied: OPD > OPD Manual Prescription Upload (OPD.MANUALRX).';
GO
