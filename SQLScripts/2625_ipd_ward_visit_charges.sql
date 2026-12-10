-- ============================================================================================================
-- Migration: 2625_ipd_ward_visit_charges.sql
-- IPD Doctor Visit Charges by WARD (Master > IPD Master > IPD Doctor Visit Charges):
--   a visit charge belongs to a ward (required), optionally to one doctor (blank = every doctor), a visit type (ALL or
--   routine / emergency / cross / night) and a tariff category (blank = all), with effective dates.
--   A doctor visit is charged at the charge of the ward the patient's bed was in at the visit's date and time
--   (fn_Ipd_WardAt): that ward's charge for this doctor first, else the ward's charge for every doctor; the exact visit
--   type before ALL, the patient's tariff category before "all categories", latest effective date (fn_Ipd_VisitFee).
--   Used by the Doctor Visits tab (usp_Api_Ipd_ChargeLookups, usp_Api_IpdCharge_Add), the automatic visit charge of a
--   signed round (usp_Ipd_AutoVisitCharge) and the re-pricing on a tariff change (usp_Ipd_RepriceTariff).
--   Charges saved before (doctor only, no ward) are kept but no longer used: edit them to choose a ward.
-- Needs 2434, 2563. Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ── table: ward (required for new charges), doctor optional, visit type ALL ─────────────────────────────────
IF COL_LENGTH('dbo.IpdDoctorVisitFee', 'WardId') IS NULL
    ALTER TABLE dbo.IpdDoctorVisitFee ADD WardId INT NULL CONSTRAINT FK_IpdDoctorVisitFee_Ward REFERENCES dbo.WardMaster (WardId);
GO
IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.IpdDoctorVisitFee') AND name = 'DoctorId' AND is_nullable = 0)
    ALTER TABLE dbo.IpdDoctorVisitFee ALTER COLUMN DoctorId INT NULL;
GO
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_IpdDoctorVisitFee_Type' AND definition NOT LIKE '%ALL%')
BEGIN
    ALTER TABLE dbo.IpdDoctorVisitFee DROP CONSTRAINT CK_IpdDoctorVisitFee_Type;
    ALTER TABLE dbo.IpdDoctorVisitFee ADD CONSTRAINT CK_IpdDoctorVisitFee_Type CHECK (VisitType IN ('ALL', 'ROUTINE', 'EMERGENCY', 'CROSS', 'NIGHT'));
END
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_IpdDoctorVisitFee_Ward' AND object_id = OBJECT_ID('dbo.IpdDoctorVisitFee'))
    CREATE INDEX IX_IpdDoctorVisitFee_Ward ON dbo.IpdDoctorVisitFee (BranchId, WardId, IsActive) INCLUDE (DoctorId, VisitType, TariffCategoryId, Rate, EffectiveFrom, EffectiveTo);
GO
-- the old screen saved one charge per doctor as ROUTINE meaning "every visit type"
UPDATE dbo.IpdDoctorVisitFee SET VisitType = 'ALL' WHERE WardId IS NULL AND VisitType = 'ROUTINE';
GO

-- ── the ward of the patient's bed at a moment: the bed then, else the last bed before, else the first bed, else the current bed ──
CREATE OR ALTER FUNCTION dbo.fn_Ipd_WardAt (@AdmissionId INT, @At DATETIME)
RETURNS TABLE
AS RETURN
(
    SELECT TOP (1) x.WardId
    FROM (
        SELECT TOP (1) m.WardId, 0 AS P FROM dbo.IpdBedMovement m
         WHERE m.AdmissionId = @AdmissionId AND m.FromAt <= @At AND (m.ToAt IS NULL OR m.ToAt > @At) ORDER BY m.FromAt DESC, m.MovementId DESC
        UNION ALL
        SELECT TOP (1) m.WardId, 1 FROM dbo.IpdBedMovement m WHERE m.AdmissionId = @AdmissionId AND m.FromAt <= @At ORDER BY m.FromAt DESC, m.MovementId DESC
        UNION ALL
        SELECT TOP (1) m.WardId, 2 FROM dbo.IpdBedMovement m WHERE m.AdmissionId = @AdmissionId ORDER BY m.FromAt, m.MovementId
        UNION ALL
        SELECT b.WardId, 3 FROM dbo.IpdAdmission a JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId WHERE a.AdmissionId = @AdmissionId
    ) x
    WHERE x.WardId IS NOT NULL
    ORDER BY x.P
);
GO

-- ── the visit charge of a doctor's visit to an admitted patient at a moment (ward-wise) ──
CREATE OR ALTER FUNCTION dbo.fn_Ipd_VisitFee (@AdmissionId INT, @DoctorId INT, @VisitType VARCHAR(12), @At DATETIME)
RETURNS TABLE
AS RETURN
(
    SELECT TOP (1) f.Rate, f.FeeId, f.WardId, CAST(CASE WHEN f.DoctorId IS NULL THEN 0 ELSE 1 END AS BIT) AS DoctorSpecific
    FROM dbo.IpdAdmission a
    CROSS APPLY dbo.fn_Ipd_WardAt(a.AdmissionId, @At) wa
    JOIN dbo.IpdDoctorVisitFee f ON f.BranchId = a.BranchId AND f.WardId = wa.WardId AND f.IsActive = 1
         AND (f.DoctorId = @DoctorId OR f.DoctorId IS NULL) AND (f.VisitType = @VisitType OR f.VisitType = 'ALL')
         AND (f.TariffCategoryId = a.TariffCategoryId OR f.TariffCategoryId IS NULL)
         AND f.EffectiveFrom <= CAST(@At AS DATE) AND (f.EffectiveTo IS NULL OR f.EffectiveTo >= CAST(@At AS DATE))
    WHERE a.AdmissionId = @AdmissionId
    ORDER BY CASE WHEN f.DoctorId IS NULL THEN 1 ELSE 0 END, CASE WHEN f.VisitType = @VisitType THEN 0 ELSE 1 END,
             CASE WHEN f.TariffCategoryId IS NULL THEN 1 ELSE 0 END, f.EffectiveFrom DESC, f.FeeId DESC
);
GO

-- ── IPD > Doctor Visit Charges (master): 1 wards of the branch, 2 IPD doctors, 3 tariff categories ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdDoctorFee_Lookups @CompanyId INT, @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT w.WardId AS Id, w.WardName AS Name, w.WardCode AS Code, w.WardType, dep.DeptName AS DepartmentName,
           (SELECT COUNT(*) FROM dbo.BedMaster b WHERE b.WardId = w.WardId AND b.IsActive = 1) AS Beds
      FROM dbo.WardMaster w LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = w.DepartmentId
     WHERE w.BranchId = @BranchId AND w.IsActive = 1 ORDER BY w.WardName;
    SELECT d.DoctorId AS Id, d.FullName AS Name,
           (SELECT STRING_AGG(dp.DeptName, ', ') FROM dbo.DoctorDepartmentMap m JOIN dbo.DepartmentMaster dp ON dp.DeptId = m.DeptId AND dp.IsActive = 1
            WHERE m.DoctorId = d.DoctorId AND m.IsActive = 1 AND dp.DeptType = 'IPD') AS Departments
    FROM dbo.DoctorMaster d WHERE d.CompanyId = @CompanyId AND d.IsActive = 1
      AND EXISTS (SELECT 1 FROM dbo.DoctorDepartmentMap m JOIN dbo.DepartmentMaster dp ON dp.DeptId = m.DeptId AND dp.IsActive = 1 WHERE m.DoctorId = d.DoctorId AND m.IsActive = 1 AND dp.DeptType = 'IPD')
    ORDER BY d.FullName;
    SELECT TariffCategoryId AS Id, Name FROM dbo.TariffCategoryMaster WHERE IsActive = 1 ORDER BY Name;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdDoctorFee_List
    @CompanyId INT, @BranchId INT, @WardId INT = NULL, @DoctorId INT = NULL, @Search NVARCHAR(100) = NULL, @IncludeInactive BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');
    DECLARE @today DATE = CAST(GETDATE() AS DATE);
    SELECT f.FeeId, f.WardId, w.WardName, f.DoctorId, ISNULL(d.FullName, N'All doctors') AS DoctorName, f.VisitType,
           CASE f.VisitType WHEN 'ALL' THEN N'All visit types' WHEN 'EMERGENCY' THEN N'Emergency visit' WHEN 'CROSS' THEN N'Cross consultation' WHEN 'NIGHT' THEN N'Night visit' ELSE N'Routine round' END AS VisitTypeName,
           f.TariffCategoryId, ISNULL(tc.Name, N'All categories') AS TariffCategoryName, f.Rate, f.EffectiveFrom, f.EffectiveTo, f.Remarks, f.IsActive,
           CAST(CASE WHEN f.IsActive = 1 AND f.WardId IS NOT NULL AND f.EffectiveFrom <= @today AND (f.EffectiveTo IS NULL OR f.EffectiveTo >= @today) THEN 1 ELSE 0 END AS BIT) AS IsCurrent,
           CAST(CASE WHEN f.WardId IS NULL THEN 1 ELSE 0 END AS BIT) AS NoWard,
           u.FullName AS ModifiedByName, ISNULL(f.ModifiedDate, f.CreatedDate) AS ModifiedAt
    FROM dbo.IpdDoctorVisitFee f
    LEFT JOIN dbo.WardMaster w ON w.WardId = f.WardId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = f.DoctorId
    LEFT JOIN dbo.TariffCategoryMaster tc ON tc.TariffCategoryId = f.TariffCategoryId
    LEFT JOIN dbo.Users u ON u.Id = ISNULL(f.ModifiedBy, f.CreatedBy)
    WHERE f.CompanyId = @CompanyId AND f.BranchId = @BranchId AND (ISNULL(@IncludeInactive, 0) = 1 OR f.IsActive = 1)
      AND (@WardId IS NULL OR f.WardId = @WardId) AND (@DoctorId IS NULL OR f.DoctorId = @DoctorId)
      AND (@Search IS NULL OR w.WardName LIKE N'%' + @Search + N'%' OR d.FullName LIKE N'%' + @Search + N'%')
    ORDER BY CASE WHEN f.WardId IS NULL THEN 1 ELSE 0 END, w.WardName, CASE WHEN f.DoctorId IS NULL THEN 0 ELSE 1 END, d.FullName,
             CASE f.VisitType WHEN 'ALL' THEN 0 WHEN 'ROUTINE' THEN 1 WHEN 'EMERGENCY' THEN 2 WHEN 'CROSS' THEN 3 ELSE 4 END, tc.Name, f.EffectiveFrom DESC;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdDoctorFee_Save
    @CompanyId INT, @BranchId INT, @UserId INT, @FeeId INT = NULL, @WardId INT = NULL, @DoctorId INT = NULL, @VisitType VARCHAR(12) = 'ALL', @TariffCategoryId INT = NULL,
    @Rate DECIMAL(18,2), @EffectiveFrom DATE, @EffectiveTo DATE = NULL, @Remarks NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT;
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        SET @VisitType = ISNULL(UPPER(NULLIF(@VisitType, '')), 'ALL');
        IF @WardId IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.WardMaster WHERE WardId = @WardId AND BranchId = @BranchId AND IsActive = 1)
            THROW 54991, 'Choose the ward (an active ward of this branch).', 1;
        IF @DoctorId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.DoctorMaster WHERE DoctorId = @DoctorId AND CompanyId = @CompanyId AND IsActive = 1) THROW 54981, 'Choose a valid doctor, or leave it as All doctors.', 1;
        IF @DoctorId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.DoctorDepartmentMap m JOIN dbo.DepartmentMaster dp ON dp.DeptId = m.DeptId AND dp.IsActive = 1
                                                 WHERE m.DoctorId = @DoctorId AND m.IsActive = 1 AND dp.DeptType = 'IPD')
            THROW 54990, 'Only a doctor of an IPD-type department can have an own IPD visit charge (Master > Doctor > departments of type IPD).', 1;
        IF @VisitType NOT IN ('ALL', 'ROUTINE', 'EMERGENCY', 'CROSS', 'NIGHT') THROW 54982, 'Choose the type of visit.', 1;
        IF @TariffCategoryId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TariffCategoryMaster WHERE TariffCategoryId = @TariffCategoryId AND IsActive = 1) THROW 54983, 'Choose a valid tariff category.', 1;
        IF ISNULL(@Rate, 0) <= 0 THROW 54984, 'Enter the visit charge (more than zero).', 1;
        IF @Rate <> ROUND(@Rate, 2) THROW 54985, 'The charge can have at most two decimals.', 1;
        IF @EffectiveFrom IS NULL THROW 54986, 'Enter the date from which the charge applies.', 1;
        IF @EffectiveTo IS NOT NULL AND @EffectiveTo < @EffectiveFrom THROW 54987, 'The end date cannot be before the start date.', 1;
        IF @FeeId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.IpdDoctorVisitFee WITH (UPDLOCK) WHERE FeeId = @FeeId AND CompanyId = @CompanyId AND BranchId = @BranchId)
            THROW 54988, 'The charge was not found in this branch.', 1;
        -- no two active charges of the same ward, doctor (or all doctors), visit type and category over the same dates
        IF EXISTS (SELECT 1 FROM dbo.IpdDoctorVisitFee WITH (UPDLOCK, HOLDLOCK)
                   WHERE BranchId = @BranchId AND WardId = @WardId AND ISNULL(DoctorId, 0) = ISNULL(@DoctorId, 0) AND VisitType = @VisitType AND IsActive = 1 AND FeeId <> ISNULL(@FeeId, 0)
                     AND ISNULL(TariffCategoryId, 0) = ISNULL(@TariffCategoryId, 0)
                     AND EffectiveFrom <= ISNULL(@EffectiveTo, '9999-12-31') AND ISNULL(EffectiveTo, '9999-12-31') >= @EffectiveFrom)
            THROW 54989, 'This ward already has this visit charge over these dates. Edit it, or end it (Effective To) before adding a new one.', 1;
        IF @FeeId IS NULL
        BEGIN
            INSERT dbo.IpdDoctorVisitFee (CompanyId, BranchId, WardId, DoctorId, VisitType, TariffCategoryId, Rate, EffectiveFrom, EffectiveTo, Remarks, CreatedBy)
            VALUES (@CompanyId, @BranchId, @WardId, @DoctorId, @VisitType, @TariffCategoryId, @Rate, @EffectiveFrom, @EffectiveTo, NULLIF(LTRIM(RTRIM(@Remarks)), N''), @UserId);
            SET @FeeId = CAST(SCOPE_IDENTITY() AS INT);
        END
        ELSE
            UPDATE dbo.IpdDoctorVisitFee SET WardId = @WardId, DoctorId = @DoctorId, VisitType = @VisitType, TariffCategoryId = @TariffCategoryId, Rate = @Rate, EffectiveFrom = @EffectiveFrom,
                   EffectiveTo = @EffectiveTo, Remarks = NULLIF(LTRIM(RTRIM(@Remarks)), N''), IsActive = 1, ModifiedBy = @UserId, ModifiedDate = GETDATE()
            WHERE FeeId = @FeeId;
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @FeeId AS FeeId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO

-- Pick lists of the charge screens with the patient's rates (tariff category of the admission).
CREATE OR ALTER PROCEDURE dbo.usp_Api_Ipd_ChargeLookups @CompanyId INT, @BranchId INT, @AdmissionId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @tc INT, @pkg INT, @today DATE = CAST(GETDATE() AS DATE), @nowAt DATETIME = GETDATE();
    SELECT @tc = TariffCategoryId, @pkg = PackageId FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId;
    IF @tc IS NULL RETURN;
    -- 1 services
    SELECT s.HospitalServiceId AS Id, s.ServiceCode AS Code, s.ServiceName AS Name, s.ServiceType AS [Type], s.UOM, CAST(ISNULL(s.TaxPercentage, 0) AS DECIMAL(5,2)) AS GstPercent,
           r.Rate, r.UsedFallback
    FROM dbo.HospitalServiceMaster s OUTER APPLY dbo.fn_Ipd_ServiceRate(@BranchId, s.HospitalServiceId, @tc, @today) r
    WHERE s.BranchId = @BranchId AND s.IsActive = 1 ORDER BY s.ServiceName;
    -- 2 procedures
    SELECT p.ProcedureId AS Id, p.ProcedureCode AS Code, p.ProcedureName AS Name, p.ProcedureCategory AS [Type], r.Rate, r.SurgeonFee, r.AssistantFee, r.AnaesthetistFee,
           r.OtCharges, r.EquipmentCharges, r.ConsumableCharges, r.NursingCharges, r.UsedFallback
    FROM dbo.ProcedureMaster p OUTER APPLY dbo.fn_Ipd_ProcedureRate(@BranchId, p.ProcedureId, @tc, @today) r
    WHERE p.BranchId = @BranchId AND p.IsActive = 1 ORDER BY p.ProcedureName;
    -- 3 doctors of IPD-type departments with the visit charges of the patient's ward now (IPD > Doctor Visit Charges, ward-wise; 2625)
    DECLARE @ward INT = (SELECT WardId FROM dbo.fn_Ipd_WardAt(@AdmissionId, @nowAt));
    DECLARE @wardName NVARCHAR(150) = (SELECT WardName FROM dbo.WardMaster WHERE WardId = @ward);
    SELECT d.DoctorId AS Id, d.FullName AS Name, fr.Rate AS RoutineRate, fe.Rate AS EmergencyRate, fc.Rate AS CrossRate, fn.Rate AS NightRate, @ward AS WardId, @wardName AS WardName,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.DoctorDepartmentMap m JOIN dbo.DepartmentMaster dp ON dp.DeptId = m.DeptId AND dp.IsActive = 1 WHERE m.DoctorId = d.DoctorId AND m.IsActive = 1 AND dp.DeptType = 'IPD') THEN 1 ELSE 0 END AS BIT) AS IsIpd
    FROM dbo.DoctorMaster d
    OUTER APPLY dbo.fn_Ipd_VisitFee(@AdmissionId, d.DoctorId, 'ROUTINE', @nowAt) fr
    OUTER APPLY dbo.fn_Ipd_VisitFee(@AdmissionId, d.DoctorId, 'EMERGENCY', @nowAt) fe
    OUTER APPLY dbo.fn_Ipd_VisitFee(@AdmissionId, d.DoctorId, 'CROSS', @nowAt) fc
    OUTER APPLY dbo.fn_Ipd_VisitFee(@AdmissionId, d.DoctorId, 'NIGHT', @nowAt) fn
    WHERE d.CompanyId = @CompanyId AND d.IsActive = 1
      AND EXISTS (SELECT 1 FROM dbo.DoctorDepartmentMap m JOIN dbo.DepartmentMaster dp ON dp.DeptId = m.DeptId AND dp.IsActive = 1 WHERE m.DoctorId = d.DoctorId AND m.IsActive = 1 AND dp.DeptType = 'IPD')
    ORDER BY d.FullName;
    -- 4 packages of the branch
    SELECT p.HospitalPackage_ID AS Id, p.Package_Code AS Code, p.Package_Name AS Name, p.Package_Type AS [Type], p.TotalPackageAmount AS Amount,
           (SELECT MAX(c.Days) FROM dbo.fn_Ipd_PackageCover(p.HospitalPackage_ID) c WHERE c.Head = 'BED') AS BedDays,
           (SELECT STRING_AGG(c.Head, ',') FROM dbo.fn_Ipd_PackageCover(p.HospitalPackage_ID) c) AS Heads
    FROM dbo.HospitalPackageMaster p
    WHERE p.Branch_ID = @BranchId AND p.Status = 1 AND (p.ValidTo IS NULL OR p.ValidTo >= @today) AND ISNULL(p.TotalPackageAmount, 0) > 0 ORDER BY p.Package_Name;
    -- 5 the admission's package and what it includes
    SELECT d.DetailHeadType, d.ItemName, d.Quantity, d.UnitRate, d.Amount, d.BillingFrequency, d.Remarks
    FROM dbo.HospitalPackageDetail d WHERE d.HospitalPackage_ID = @pkg ORDER BY d.DisplayOrder, d.HospitalPackageDetail_ID;
END;
GO

-- Lines: [{Kind: SERVICE|PROCEDURE|DOCTOR|MANUAL, RefId, Head, ItemName, Qty, Rate, Discount, GstPercent, DoctorId, ChargeAt, Remarks, ExcludePackage}]
-- The master rate is used; a different rate (or a charge without a master rate) needs @CanEditRate, a discount @CanDiscount.
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdCharge_Add
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @Lines NVARCHAR(MAX), @CanEditRate BIT = 0, @CanDiscount BIT = 0
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @msg NVARCHAR(600), @now DATETIME = GETDATE();
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        DECLARE @tcat INT;
        SELECT @tcat = TariffCategoryId FROM dbo.IpdAdmission WITH (UPDLOCK) WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId;
        IF @tcat IS NULL THROW 54911, 'The admission was not found in this branch.', 1;
        IF ISJSON(@Lines) <> 1 THROW 54912, 'Add at least one charge.', 1;
        DECLARE @L TABLE (Seq INT IDENTITY(1,1), Kind VARCHAR(10), RefId INT, Head VARCHAR(20), ItemCode NVARCHAR(50), ItemName NVARCHAR(250), Qty DECIMAL(18,3), Rate DECIMAL(18,2),
                          Discount DECIMAL(18,2), GstPercent DECIMAL(5,2), DoctorId INT, ChargeAt DATETIME, Remarks NVARCHAR(300), ExcludePackage BIT, MasterRate DECIMAL(18,2), VisitType VARCHAR(12));
        INSERT @L (Kind, RefId, Head, ItemName, Qty, Rate, Discount, GstPercent, DoctorId, ChargeAt, Remarks, ExcludePackage, VisitType)
        SELECT UPPER(j.Kind), j.RefId, UPPER(NULLIF(j.Head, '')), j.ItemName, ISNULL(j.Qty, 1), j.Rate, ISNULL(j.Discount, 0), ISNULL(j.GstPercent, 0), j.DoctorId,
               ISNULL(j.ChargeAt, @now), j.Remarks, ISNULL(j.ExcludePackage, 0), ISNULL(UPPER(NULLIF(j.VisitType, '')), 'ROUTINE')
        FROM OPENJSON(@Lines) WITH (Kind VARCHAR(10), RefId INT, Head VARCHAR(20), ItemName NVARCHAR(250), Qty DECIMAL(18,3), Rate DECIMAL(18,2), Discount DECIMAL(18,2),
                                    GstPercent DECIMAL(5,2), DoctorId INT, ChargeAt DATETIME, Remarks NVARCHAR(300), ExcludePackage BIT, VisitType VARCHAR(12)) j;
        IF NOT EXISTS (SELECT 1 FROM @L) THROW 54912, 'Add at least one charge.', 1;
        IF EXISTS (SELECT 1 FROM @L WHERE Kind NOT IN ('SERVICE', 'PROCEDURE', 'DOCTOR', 'MANUAL') OR Kind IS NULL) THROW 54913, 'Unknown kind of charge.', 1;
        -- masters
        UPDATE l SET ItemCode = s.ServiceCode, ItemName = s.ServiceName, GstPercent = ISNULL(s.TaxPercentage, 0),
               Head = CASE WHEN s.ServiceType LIKE N'OT%' THEN 'OT' WHEN s.ServiceType LIKE N'%Consumable%' THEN 'CONSUMABLE' WHEN s.ServiceType LIKE N'%Radiolog%' OR s.ServiceType LIKE N'%Imaging%' THEN 'RADIOLOGY' ELSE 'SERVICE' END,
               MasterRate = r.Rate
        FROM @L l JOIN dbo.HospitalServiceMaster s ON s.HospitalServiceId = l.RefId AND s.BranchId = @BranchId AND s.IsActive = 1
        OUTER APPLY dbo.fn_Ipd_ServiceRate(@BranchId, l.RefId, @tcat, CAST(l.ChargeAt AS DATE)) r
        WHERE l.Kind = 'SERVICE';
        UPDATE l SET ItemCode = p.ProcedureCode, ItemName = p.ProcedureName, GstPercent = 0, Head = 'PROCEDURE', MasterRate = r.Rate
        FROM @L l JOIN dbo.ProcedureMaster p ON p.ProcedureId = l.RefId AND p.BranchId = @BranchId AND p.IsActive = 1
        OUTER APPLY dbo.fn_Ipd_ProcedureRate(@BranchId, l.RefId, @tcat, CAST(l.ChargeAt AS DATE)) r
        WHERE l.Kind = 'PROCEDURE';
        IF EXISTS (SELECT 1 FROM @L WHERE Kind = 'DOCTOR' AND VisitType NOT IN ('ROUTINE', 'EMERGENCY', 'CROSS', 'NIGHT')) THROW 54919, 'Choose the type of visit.', 1;
        UPDATE l SET DoctorId = d.DoctorId, ItemCode = l.VisitType,
               ItemName = CASE l.VisitType WHEN 'EMERGENCY' THEN N'Emergency visit' WHEN 'CROSS' THEN N'Cross consultation' WHEN 'NIGHT' THEN N'Night visit' ELSE N'Routine round' END + N' - ' + d.FullName,
               GstPercent = 0, Head = 'DOCTOR', MasterRate = f.Rate
        FROM @L l JOIN dbo.DoctorMaster d ON d.DoctorId = l.RefId AND d.IsActive = 1 AND d.CompanyId = @CompanyId
        OUTER APPLY dbo.fn_Ipd_VisitFee(@AdmissionId, l.RefId, l.VisitType, l.ChargeAt) f
        WHERE l.Kind = 'DOCTOR';
        IF EXISTS (SELECT 1 FROM @L WHERE Kind <> 'MANUAL' AND Head IS NULL) THROW 54914, 'A service, procedure or doctor chosen is not active in this branch.', 1;
        -- a service / procedure / doctor without a tariff rate for the patient cannot be charged (no rate entry instead)
        DECLARE @noRateKind VARCHAR(10), @noRateAt DATETIME;
        SELECT TOP 1 @msg = ItemName, @noRateKind = Kind, @noRateAt = ChargeAt FROM @L WHERE Kind <> 'MANUAL' AND ISNULL(MasterRate, 0) <= 0;
        IF @msg IS NOT NULL AND @noRateKind = 'DOCTOR'
        BEGIN
            -- ward-wise visit charges (2625): name the ward the patient was in at the visit
            SET @msg = N'"' + @msg + N'" cannot be charged: the ward ' + ISNULL(N'"' + (SELECT wm.WardName FROM dbo.fn_Ipd_WardAt(@AdmissionId, @noRateAt) wa JOIN dbo.WardMaster wm ON wm.WardId = wa.WardId) + N'"', N'of the patient')
                     + N' has no visit charge for this visit type and tariff category on that date. Add it in Master > IPD Master > IPD Doctor Visit Charges first.';
            THROW 54918, @msg, 1;
        END
        IF @msg IS NOT NULL
        BEGIN
            SET @msg = N'"' + @msg + N'" has no rate for this patient''s tariff category: it cannot be charged. '
                     + CASE WHEN @noRateKind = 'DOCTOR' THEN N'Add the doctor''s visit charge in Master > IPD Master > IPD Doctor Visit Charges first.' ELSE N'Add the rate in the master tariff first.' END;
            THROW 54918, @msg, 1;
        END
        UPDATE @L SET Rate = MasterRate WHERE Rate IS NULL AND MasterRate IS NOT NULL;
        IF EXISTS (SELECT 1 FROM @L WHERE Rate IS NULL) THROW 54915, 'Enter the rate of every charge.', 1;
        -- a doctor visit is always charged at the ward's IPD visit charge (no rate change, even with RATE_EDIT)
        UPDATE @L SET Rate = MasterRate WHERE Kind = 'DOCTOR';
        IF ISNULL(@CanEditRate, 0) = 0
        BEGIN
            SET @msg = (SELECT TOP 1 ItemName FROM @L WHERE Kind = 'MANUAL' OR Rate <> MasterRate);
            IF @msg IS NOT NULL
            BEGIN
                SET @msg = N'"' + @msg + N'": the rate was changed or entered - you are not allowed to (ask for the rate-edit right).';
                THROW 54916, @msg, 1;
            END
        END
        IF ISNULL(@CanDiscount, 0) = 0 AND EXISTS (SELECT 1 FROM @L WHERE Discount > 0) THROW 54917, 'You are not allowed to give a discount on a charge.', 1;
        IF EXISTS (SELECT 1 FROM @L WHERE Kind = 'DOCTOR' AND ISNULL(Head, '') <> 'DOCTOR') THROW 54914, 'Choose the doctor.', 1;
        DECLARE @s INT = 1, @id BIGINT, @n INT = (SELECT COUNT(*) FROM @L);
        DECLARE @Ids TABLE (ChargeId BIGINT);
        DECLARE @h VARCHAR(20), @ic NVARCHAR(50), @in NVARCHAR(250), @q DECIMAL(18,3), @r DECIMAL(18,2), @dsc DECIMAL(18,2), @gp DECIMAL(5,2), @doc INT, @at DATETIME,
                @rm NVARCHAR(300), @ex BIT, @mr DECIMAL(18,2), @k VARCHAR(10), @ref INT;
        WHILE @s <= @n
        BEGIN
            SELECT @h = Head, @ic = ItemCode, @in = ItemName, @q = Qty, @r = Rate, @dsc = Discount, @gp = GstPercent, @doc = DoctorId, @at = ChargeAt, @rm = Remarks,
                   @ex = ExcludePackage, @mr = MasterRate, @k = Kind, @ref = RefId FROM @L WHERE Seq = @s;
            EXEC dbo.usp_Ipd_PostCharge @AdmissionId = @AdmissionId, @UserId = @UserId, @Head = @h, @ItemCode = @ic, @ItemName = @in, @SourceModule = 'IPD',
                 @DoctorId = @doc, @ChargeAt = @at, @Qty = @q, @Rate = @r, @Discount = @dsc, @GstPercent = @gp, @Remarks = @rm, @ExcludePackage = @ex,
                 @MasterRate = @mr, @RefKind = @k, @RefId = @ref, @ChargeId = @id OUTPUT;
            INSERT @Ids VALUES (@id);
            SET @s += 1;
        END
        INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
        SELECT @AdmissionId, 'CHARGE', CONCAT(@n, N' charge(s) added: ', STRING_AGG(CAST(ItemName AS NVARCHAR(MAX)), N', ')), @UserId FROM @L;
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @n AS Added, (SELECT STRING_AGG(CAST(ChargeId AS VARCHAR(20)), ',') FROM @Ids) AS ChargeIds;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- ── the automatic doctor visit charge of a signed round / cross-consultation note (never throws) ──
CREATE OR ALTER PROCEDURE dbo.usp_Ipd_AutoVisitCharge
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @DoctorId INT, @VisitType VARCHAR(12), @At DATETIME, @NoteId INT,
    @ChargeId BIGINT OUTPUT, @Note NVARCHAR(300) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET @ChargeId = NULL; SET @Note = NULL;
    DECLARE @auto BIT = ISNULL((SELECT TOP (1) IpdAutoVisitCharge FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC), 1);
    IF @auto = 0 BEGIN SET @Note = N'Automatic visit charge is off (Hospital Settings > IPD).'; RETURN; END
    DECLARE @st VARCHAR(20), @bill INT, @tcat INT, @admAt DATETIME;
    SELECT @st = Status, @bill = BillId, @tcat = TariffCategoryId, @admAt = AdmissionAt FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId;
    IF @st NOT IN ('ADMITTED', 'DISCHARGE_ADVISED') OR @bill IS NOT NULL BEGIN SET @Note = N'Not charged: the final bill is made.'; RETURN; END
    IF EXISTS (SELECT 1 FROM dbo.IpdCharge WHERE AdmissionId = @AdmissionId AND Head = 'DOCTOR' AND DoctorId = @DoctorId AND Status = 'POSTED'
               AND CAST(ChargeAt AS DATE) = CAST(@At AS DATE))
    BEGIN SET @Note = N'The doctor''s visit is already charged for this day.'; RETURN; END
    DECLARE @rate DECIMAL(18,2) = (SELECT TOP (1) Rate FROM dbo.fn_Ipd_VisitFee(@AdmissionId, @DoctorId, @VisitType, @At));
    IF ISNULL(@rate, 0) <= 0
    BEGIN SET @Note = N'Not charged: the patient''s ward has no IPD visit charge for this visit (Master > IPD Master > IPD Doctor Visit Charges).'; RETURN; END
    DECLARE @name NVARCHAR(250) = CASE @VisitType WHEN 'CROSS' THEN N'Cross consultation' ELSE N'Routine round' END + N' - ' + (SELECT FullName FROM dbo.DoctorMaster WHERE DoctorId = @DoctorId);
    IF @At < @admAt SET @At = @admAt;
    IF @At > GETDATE() SET @At = GETDATE();
    BEGIN TRY
        EXEC dbo.usp_Ipd_PostCharge @AdmissionId = @AdmissionId, @UserId = @UserId, @Head = 'DOCTOR', @ItemCode = @VisitType, @ItemName = @name,
             @SourceModule = 'IPD', @SourceId = @NoteId, @SourceNo = NULL, @DoctorId = @DoctorId, @ChargeAt = @At, @Qty = 1, @Rate = @rate,
             @Remarks = N'Charged on signing the note', @MasterRate = @rate, @RefKind = 'DOCTOR', @RefId = @DoctorId, @ChargeId = @ChargeId OUTPUT;
        SET @Note = N'Visit charged.';
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 THROW;
        SET @ChargeId = NULL; SET @Note = N'Not charged: ' + ERROR_MESSAGE();
    END CATCH
END;
GO

-- new tariff category: master-rate charges re-priced (rate of the charge date); edited rates / no rate kept
CREATE OR ALTER PROCEDURE dbo.usp_Ipd_RepriceTariff @AdmissionId INT, @Repriced INT = 0 OUTPUT, @Kept INT = 0 OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @br INT, @tc INT;
    SELECT @br = BranchId, @tc = TariffCategoryId FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId;
    DECLARE @R TABLE (ChargeId BIGINT PRIMARY KEY, NewRate DECIMAL(18,2));
    INSERT @R (ChargeId, NewRate)
    SELECT c.ChargeId, CASE c.RefKind WHEN 'SERVICE' THEN sr.Rate WHEN 'PROCEDURE' THEN pr.Rate WHEN 'DOCTOR' THEN df.Rate END
    FROM dbo.IpdCharge c
    OUTER APPLY (SELECT Rate FROM dbo.fn_Ipd_ServiceRate(@br, c.RefId, @tc, CAST(c.ChargeAt AS DATE)) WHERE c.RefKind = 'SERVICE') sr
    OUTER APPLY (SELECT Rate FROM dbo.fn_Ipd_ProcedureRate(@br, c.RefId, @tc, CAST(c.ChargeAt AS DATE)) WHERE c.RefKind = 'PROCEDURE') pr
    OUTER APPLY (SELECT Rate FROM dbo.fn_Ipd_VisitFee(@AdmissionId, c.RefId, c.ItemCode, c.ChargeAt) WHERE c.RefKind = 'DOCTOR') df
    WHERE c.AdmissionId = @AdmissionId AND c.Status = 'POSTED' AND ISNULL(c.SourceModule, 'IPD') = 'IPD' AND c.RefKind IN ('SERVICE', 'PROCEDURE', 'DOCTOR');
    -- only a charge still at its master rate follows the tariff (a hand-edited rate is the user's decision)
    SELECT @Kept = COUNT(*) FROM @R r JOIN dbo.IpdCharge c ON c.ChargeId = r.ChargeId
     WHERE c.MasterRate IS NULL OR c.Rate <> c.MasterRate OR ISNULL(r.NewRate, 0) <= 0;
    DELETE r FROM @R r JOIN dbo.IpdCharge c ON c.ChargeId = r.ChargeId
     WHERE c.MasterRate IS NULL OR c.Rate <> c.MasterRate OR ISNULL(r.NewRate, 0) <= 0 OR r.NewRate = c.Rate;
    SET @Repriced = (SELECT COUNT(*) FROM @R);
    IF @Repriced = 0 RETURN;
    UPDATE c SET Rate = r.NewRate, MasterRate = r.NewRate FROM dbo.IpdCharge c JOIN @R r ON r.ChargeId = c.ChargeId;
    DECLARE @ids NVARCHAR(MAX) = (SELECT STRING_AGG(CAST(ChargeId AS VARCHAR(20)), ',') FROM @R);
    EXEC dbo.usp_Ipd_ChargeRecalc @AdmissionId = @AdmissionId, @ChargeIds = @ids;
END;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT 'Script 2625 applied: IPD doctor visit charges by ward (fn_Ipd_WardAt, fn_Ipd_VisitFee), master procedures, Doctor Visits tab, automatic visit charge, tariff re-pricing.';
GO
