-- ============================================================================================================
-- Migration: 2679_doctor_change_history.sql  (2026-12-16)
-- Master > Doctor > Details: "Audit History" - who changed what on a doctor, field by field, with the old and new value.
--   dbo.DoctorChangeLog            one row per changed field (or department / branch added / removed)
--   trg_DoctorMaster_ChangeLog     records every change to the doctor, whatever saved it (Doctor form, bulk upload,
--                                  marketing executive, signature, login link, suspension, other procedures)
--   trg_DoctorDepartmentMap_ChangeLog / trg_DoctorBranchMap_ChangeLog
--                                  departments / branches added or removed. The maps are saved as "delete all, insert
--                                  again" in one transaction: a removal and a re-insert of the same department in the
--                                  same transaction cancel out, so only real changes are kept.
--   usp_Api_Doctor_ChangeHistory   the history of one doctor (company-checked), newest first; EMR.Api GET
--                                  api/doctors/{id}/history -> EMR.Web Doctors/History (the Details page).
-- Who: the user the save wrote into ModifiedBy (map rows: CreatedBy, or the doctor's ModifiedBy in the same save).
-- Values are kept as text at the time of the change (executive / speciality / department names), so the history still
-- reads right after a master is renamed. History starts when this script is applied; the doctor's creation comes from
-- DoctorMaster.CreatedDate / CreatedBy. The triggers only write the log - they never change or block a save.
-- Doctors/History and api/doctors/{id}/history go with the existing Doctor Details control (no new grant). Safe to re-run.
-- ============================================================================================================
IF OBJECT_ID('dbo.DoctorChangeLog', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.DoctorChangeLog
    (
        LogId      BIGINT IDENTITY(1, 1) NOT NULL CONSTRAINT PK_DoctorChangeLog PRIMARY KEY,
        DoctorId   INT            NOT NULL,
        FieldCode  VARCHAR(40)    NOT NULL,        -- EMAIL, PHONE, MARKETING_EXEC, DEPARTMENT, BRANCH ...
        RefId      INT            NULL,            -- DEPARTMENT / BRANCH: the DeptId / BranchId
        OldValue   NVARCHAR(500)  NULL,
        NewValue   NVARCHAR(500)  NULL,
        ChangedBy  INT            NULL,
        ChangedAt  DATETIME       NOT NULL CONSTRAINT DF_DoctorChangeLog_ChangedAt DEFAULT (GETDATE()),
        TranId     BIGINT         NULL             -- one save = one transaction: the history groups by it
    );
    CREATE INDEX IX_DoctorChangeLog_Doctor ON dbo.DoctorChangeLog (DoctorId, ChangedAt DESC) INCLUDE (FieldCode, TranId);
END
GO

CREATE OR ALTER TRIGGER dbo.trg_DoctorMaster_ChangeLog ON dbo.DoctorMaster
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM inserted) RETURN;
    DECLARE @tran BIGINT = CURRENT_TRANSACTION_ID(), @byUpdated BIT = CASE WHEN UPDATE(ModifiedBy) THEN 1 ELSE 0 END;

    ;WITH pairs AS
    (
        SELECT i.DoctorId, CASE WHEN @byUpdated = 1 THEN i.ModifiedBy END AS ChangedBy, v.FieldCode, v.OldValue, v.NewValue
        FROM inserted i
        JOIN deleted d ON d.DoctorId = i.DoctorId
        CROSS APPLY (VALUES
            ('PREFIX',      d.NamePrefix, i.NamePrefix),
            ('NAME',        d.FullName, i.FullName),
            ('GENDER',      d.Gender, i.Gender),
            ('DOB',         CONVERT(NVARCHAR(10), d.DateOfBirth, 23), CONVERT(NVARCHAR(10), i.DateOfBirth, 23)),
            ('EMAIL',       NULLIF(LTRIM(RTRIM(d.EmailId)), N''), NULLIF(LTRIM(RTRIM(i.EmailId)), N'')),
            ('PHONE',       NULLIF(LTRIM(RTRIM(d.PhoneNumber)), N''), NULLIF(LTRIM(RTRIM(i.PhoneNumber)), N'')),
            ('LICENSE',     NULLIF(LTRIM(RTRIM(d.MedicalLicenseNo)), N''), NULLIF(LTRIM(RTRIM(i.MedicalLicenseNo)), N'')),
            ('PRIMARY_SPEC',
                CASE WHEN d.PrimarySpecialityId IS NOT NULL THEN ISNULL((SELECT s.SpecialityName FROM dbo.DoctorSpecialityMaster s WHERE s.SpecialityId = d.PrimarySpecialityId), N'#' + CAST(d.PrimarySpecialityId AS NVARCHAR(12))) END,
                CASE WHEN i.PrimarySpecialityId IS NOT NULL THEN ISNULL((SELECT s.SpecialityName FROM dbo.DoctorSpecialityMaster s WHERE s.SpecialityId = i.PrimarySpecialityId), N'#' + CAST(i.PrimarySpecialityId AS NVARCHAR(12))) END),
            ('SECONDARY_SPEC',
                CASE WHEN d.SecondarySpecialityId IS NOT NULL THEN ISNULL((SELECT s.SpecialityName FROM dbo.DoctorSpecialityMaster s WHERE s.SpecialityId = d.SecondarySpecialityId), N'#' + CAST(d.SecondarySpecialityId AS NVARCHAR(12))) END,
                CASE WHEN i.SecondarySpecialityId IS NOT NULL THEN ISNULL((SELECT s.SpecialityName FROM dbo.DoctorSpecialityMaster s WHERE s.SpecialityId = i.SecondarySpecialityId), N'#' + CAST(i.SecondarySpecialityId AS NVARCHAR(12))) END),
            ('JOINING',     CONVERT(NVARCHAR(10), d.JoiningDate, 23), CONVERT(NVARCHAR(10), i.JoiningDate, 23)),
            ('MARKETING_EXEC',
                CASE WHEN d.MarketingExecutiveId IS NOT NULL THEN ISNULL((SELECT m.ExecutiveName + N' (' + m.ExecutiveCode + N')' FROM dbo.MarketingExecutive m WHERE m.ExecutiveId = d.MarketingExecutiveId), N'#' + CAST(d.MarketingExecutiveId AS NVARCHAR(12))) END,
                CASE WHEN i.MarketingExecutiveId IS NOT NULL THEN ISNULL((SELECT m.ExecutiveName + N' (' + m.ExecutiveCode + N')' FROM dbo.MarketingExecutive m WHERE m.ExecutiveId = i.MarketingExecutiveId), N'#' + CAST(i.MarketingExecutiveId AS NVARCHAR(12))) END),
            ('ACTIVE',      CASE d.IsActive WHEN 1 THEN N'Active' WHEN 0 THEN N'Inactive' END, CASE i.IsActive WHEN 1 THEN N'Active' WHEN 0 THEN N'Inactive' END),
            ('REFERRAL',    CASE d.IsReferralDoctor WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END, CASE i.IsReferralDoctor WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END),
            ('RMO',         CASE d.IsRMO WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END, CASE i.IsRMO WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END),
            ('PAYROLL',     CASE d.IsUnderPayroll WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END, CASE i.IsUnderPayroll WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END),
            ('SUSPENDED',   CASE d.IsSuspended WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END, CASE i.IsSuspended WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END),
            ('SUSPEND_REASON', NULLIF(LTRIM(RTRIM(d.SuspendReason)), N''), NULLIF(LTRIM(RTRIM(i.SuspendReason)), N'')),
            ('LOGIN',
                CASE WHEN d.LinkedUserId IS NOT NULL THEN ISNULL((SELECT u.Username FROM dbo.Users u WHERE u.Id = d.LinkedUserId), N'#' + CAST(d.LinkedUserId AS NVARCHAR(12))) END,
                CASE WHEN i.LinkedUserId IS NOT NULL THEN ISNULL((SELECT u.Username FROM dbo.Users u WHERE u.Id = i.LinkedUserId), N'#' + CAST(i.LinkedUserId AS NVARCHAR(12))) END),
            ('SIGNATURE',
                CASE WHEN NULLIF(d.SignaturePath, N'') IS NOT NULL THEN N'On file' END,
                CASE WHEN NULLIF(i.SignaturePath, N'') IS NULL THEN NULL
                     WHEN NULLIF(d.SignaturePath, N'') IS NULL THEN N'On file'
                     WHEN d.SignaturePath <> i.SignaturePath THEN N'Replaced' ELSE N'On file' END)
        ) v (FieldCode, OldValue, NewValue)
    )
    INSERT INTO dbo.DoctorChangeLog (DoctorId, FieldCode, OldValue, NewValue, ChangedBy, TranId)
    SELECT DoctorId, FieldCode, LEFT(OldValue, 500), LEFT(NewValue, 500), ChangedBy, @tran
    FROM pairs
    WHERE ISNULL(OldValue, N'') COLLATE Latin1_General_CS_AS <> ISNULL(NewValue, N'') COLLATE Latin1_General_CS_AS
       OR (FieldCode = 'SIGNATURE' AND NewValue = N'Replaced');
END
GO

-- departments / branches: added / removed. Removed rows are logged at once; an insert of the same department in the same
-- transaction deletes that "removed" row again (the maps are saved as delete-all + insert), anything else is "added".
CREATE OR ALTER TRIGGER dbo.trg_DoctorDepartmentMap_ChangeLog ON dbo.DoctorDepartmentMap
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @tran BIGINT = CURRENT_TRANSACTION_ID();

    INSERT INTO dbo.DoctorChangeLog (DoctorId, FieldCode, RefId, OldValue, NewValue, ChangedBy, TranId)
    SELECT d.DoctorId, 'DEPARTMENT', d.DeptId, LEFT(ISNULL(x.DeptName, N'#' + CAST(d.DeptId AS NVARCHAR(12))), 500), NULL, dm.ModifiedBy, @tran
    FROM deleted d
    LEFT JOIN inserted i ON i.DoctorDepartmentMapId = d.DoctorDepartmentMapId
    LEFT JOIN dbo.DoctorMaster dm ON dm.DoctorId = d.DoctorId
    LEFT JOIN dbo.DepartmentMaster x ON x.DeptId = d.DeptId
    WHERE ISNULL(d.IsActive, 1) = 1 AND (i.DoctorDepartmentMapId IS NULL OR ISNULL(i.IsActive, 1) = 0);

    DECLARE @came TABLE (DoctorId INT, RefId INT, ChangedBy INT, Matched BIT DEFAULT 0);
    INSERT INTO @came (DoctorId, RefId, ChangedBy)
    SELECT i.DoctorId, i.DeptId, COALESCE(i.ModifiedBy, i.CreatedBy)
    FROM inserted i
    LEFT JOIN deleted d ON d.DoctorDepartmentMapId = i.DoctorDepartmentMapId
    WHERE ISNULL(i.IsActive, 1) = 1 AND (d.DoctorDepartmentMapId IS NULL OR ISNULL(d.IsActive, 1) = 0);
    IF NOT EXISTS (SELECT 1 FROM @came) RETURN;

    UPDATE c SET Matched = 1 FROM @came c
    WHERE EXISTS (SELECT 1 FROM dbo.DoctorChangeLog l WHERE l.DoctorId = c.DoctorId AND l.FieldCode = 'DEPARTMENT' AND l.RefId = c.RefId
                  AND l.TranId = @tran AND l.NewValue IS NULL);
    DELETE l FROM dbo.DoctorChangeLog l
    JOIN @came c ON c.Matched = 1 AND l.DoctorId = c.DoctorId AND l.RefId = c.RefId
    WHERE l.FieldCode = 'DEPARTMENT' AND l.TranId = @tran AND l.NewValue IS NULL;

    INSERT INTO dbo.DoctorChangeLog (DoctorId, FieldCode, RefId, OldValue, NewValue, ChangedBy, TranId)
    SELECT c.DoctorId, 'DEPARTMENT', c.RefId, NULL, LEFT(ISNULL(x.DeptName, N'#' + CAST(c.RefId AS NVARCHAR(12))), 500), c.ChangedBy, @tran
    FROM @came c LEFT JOIN dbo.DepartmentMaster x ON x.DeptId = c.RefId
    WHERE c.Matched = 0
      -- a brand-new doctor's first departments are part of "created", not a change
      AND NOT EXISTS (SELECT 1 FROM dbo.DoctorMaster dm WHERE dm.DoctorId = c.DoctorId AND dm.CreatedDate >= DATEADD(SECOND, -30, GETDATE()) AND dm.ModifiedDate IS NULL);
END
GO

CREATE OR ALTER TRIGGER dbo.trg_DoctorBranchMap_ChangeLog ON dbo.DoctorBranchMap
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @tran BIGINT = CURRENT_TRANSACTION_ID();

    INSERT INTO dbo.DoctorChangeLog (DoctorId, FieldCode, RefId, OldValue, NewValue, ChangedBy, TranId)
    SELECT d.DoctorId, 'BRANCH', d.BranchId, LEFT(ISNULL(x.BranchName, N'#' + CAST(d.BranchId AS NVARCHAR(12))), 500), NULL, dm.ModifiedBy, @tran
    FROM deleted d
    LEFT JOIN inserted i ON i.DoctorBranchMapId = d.DoctorBranchMapId
    LEFT JOIN dbo.DoctorMaster dm ON dm.DoctorId = d.DoctorId
    LEFT JOIN dbo.BranchMaster x ON x.BranchID = d.BranchId
    WHERE ISNULL(d.IsActive, 1) = 1 AND (i.DoctorBranchMapId IS NULL OR ISNULL(i.IsActive, 1) = 0);

    DECLARE @came TABLE (DoctorId INT, RefId INT, ChangedBy INT, Matched BIT DEFAULT 0);
    INSERT INTO @came (DoctorId, RefId, ChangedBy)
    SELECT i.DoctorId, i.BranchId, COALESCE(i.ModifiedBy, i.CreatedBy)
    FROM inserted i
    LEFT JOIN deleted d ON d.DoctorBranchMapId = i.DoctorBranchMapId
    WHERE ISNULL(i.IsActive, 1) = 1 AND (d.DoctorBranchMapId IS NULL OR ISNULL(d.IsActive, 1) = 0);
    IF NOT EXISTS (SELECT 1 FROM @came) RETURN;

    UPDATE c SET Matched = 1 FROM @came c
    WHERE EXISTS (SELECT 1 FROM dbo.DoctorChangeLog l WHERE l.DoctorId = c.DoctorId AND l.FieldCode = 'BRANCH' AND l.RefId = c.RefId
                  AND l.TranId = @tran AND l.NewValue IS NULL);
    DELETE l FROM dbo.DoctorChangeLog l
    JOIN @came c ON c.Matched = 1 AND l.DoctorId = c.DoctorId AND l.RefId = c.RefId
    WHERE l.FieldCode = 'BRANCH' AND l.TranId = @tran AND l.NewValue IS NULL;

    INSERT INTO dbo.DoctorChangeLog (DoctorId, FieldCode, RefId, OldValue, NewValue, ChangedBy, TranId)
    SELECT c.DoctorId, 'BRANCH', c.RefId, NULL, LEFT(ISNULL(x.BranchName, N'#' + CAST(c.RefId AS NVARCHAR(12))), 500), c.ChangedBy, @tran
    FROM @came c LEFT JOIN dbo.BranchMaster x ON x.BranchID = c.RefId
    WHERE c.Matched = 0
      AND NOT EXISTS (SELECT 1 FROM dbo.DoctorMaster dm WHERE dm.DoctorId = c.DoctorId AND dm.CreatedDate >= DATEADD(SECOND, -30, GETDATE()) AND dm.ModifiedDate IS NULL);
END
GO

-- the history of one doctor of the company, newest first: one row per change; Created comes from the doctor itself
CREATE OR ALTER PROCEDURE dbo.usp_Api_Doctor_ChangeHistory @CompanyId INT, @DoctorId INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.DoctorMaster WHERE DoctorId = @DoctorId AND (CompanyId = @CompanyId OR CompanyId IS NULL)) RETURN;

    SELECT l.LogId, l.FieldCode, l.OldValue, l.NewValue, l.ChangedAt,
           CONCAT(CAST(l.ChangedBy AS VARCHAR(12)), ':', CAST(ISNULL(l.TranId, l.LogId) AS VARCHAR(20))) AS GroupKey,
           NULLIF(LTRIM(RTRIM(COALESCE(u.FullName, u.Username))), N'') AS ChangedByName
    FROM dbo.DoctorChangeLog l
    LEFT JOIN dbo.Users u ON u.Id = l.ChangedBy
    WHERE l.DoctorId = @DoctorId
    UNION ALL
    SELECT CAST(0 AS BIGINT), 'CREATED', NULL, NULL, d.CreatedDate, 'created',
           NULLIF(LTRIM(RTRIM(COALESCE(u.FullName, u.Username))), N'')
    FROM dbo.DoctorMaster d
    LEFT JOIN dbo.Users u ON u.Id = d.CreatedBy
    WHERE d.DoctorId = @DoctorId AND d.CreatedDate IS NOT NULL
    ORDER BY ChangedAt DESC, LogId DESC;
END
GO

-- Doctors/History (EMR.Web) and api/doctors/{id}/history (EMR.Api) go with the Doctor Details control
DECLARE @page INT, @ctl INT;
DECLARE pc CURSOR LOCAL FAST_FORWARD FOR
    SELECT DISTINCT Page_ID, Control_ID FROM dbo.PageEndpointMap
    WHERE App = 'WEB' AND Controller = N'Doctors' AND Action = N'Details' AND Page_ID IS NOT NULL;
OPEN pc; FETCH NEXT FROM pc INTO @page, @ctl;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'GET',
         @Controller = N'Doctors', @Action = N'History', @Source = 'SEED';
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'API', @Http_Method = 'GET',
         @Controller = N'Doctors', @Action = N'History', @Source = 'SEED';
    FETCH NEXT FROM pc INTO @page, @ctl;
END
CLOSE pc; DEALLOCATE pc;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2679 Doctor change history - done.';
GO
