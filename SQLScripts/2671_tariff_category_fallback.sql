-- =====================================================================================================
-- 2671  TPA-wise rates with a fallback (TPA_CASHLESS_PLAN.md A2.2)
--   TariffCategoryMaster.FallbackTariffCategoryId: "if a rate is missing here, use" (Master > Tariff Category).
--   Every IPD rate (bed / room, ICU, procedure, OT, service) is taken in this order:
--     1. the patient's own tariff category (e.g. a TPA's own rate card)
--     2. its fallback category (e.g. the common "TPA" rate card)
--     3. the branch's default category (Hospital Settings > IPD), as before. A missing rate never stops billing.
--   The five functions below are the live ones with only the category order changed.
--   usp_Api_Ipd_Lookups: categories count their fallback's bed rates; insurers / TPAs return their TariffCategoryId
--   (New Admission picks the payer's rate card by itself).
-- Re-runnable.
-- =====================================================================================================
SET NOCOUNT ON;
GO
IF COL_LENGTH('dbo.TariffCategoryMaster','FallbackTariffCategoryId') IS NULL
    ALTER TABLE dbo.TariffCategoryMaster ADD FallbackTariffCategoryId INT NULL;
GO
IF OBJECT_ID('dbo.FK_TariffCategory_Fallback') IS NULL
    ALTER TABLE dbo.TariffCategoryMaster ADD CONSTRAINT FK_TariffCategory_Fallback FOREIGN KEY (FallbackTariffCategoryId) REFERENCES dbo.TariffCategoryMaster(TariffCategoryId);
IF OBJECT_ID('dbo.CK_TariffCategory_FallbackSelf') IS NULL
    ALTER TABLE dbo.TariffCategoryMaster ADD CONSTRAINT CK_TariffCategory_FallbackSelf CHECK (FallbackTariffCategoryId IS NULL OR FallbackTariffCategoryId <> TariffCategoryId);
GO

-- room rent: 0 % GST when the branch does not charge GST on IPD bills
-- Daily rate of a bed for a tariff category on a date (Master > IPD > Bed/Room Tariff). Most specific first:
-- the room, then the ward, then any ward of the bed category; the patient's tariff category before the branch's
-- default one (Hospital Settings > IPD). UsedFallback = 1 when the default category's rate was taken.
CREATE OR ALTER FUNCTION dbo.fn_Ipd_BedRate (@BranchId INT, @BedId INT, @TariffCategoryId INT, @OnDate DATE)
RETURNS TABLE
AS RETURN
(
    SELECT TOP (1) t.BedRateId, t.TariffCategoryId,
           CAST(t.RoomCharge AS DECIMAL(18,2)) AS RoomCharge, CAST(t.BedCharge AS DECIMAL(18,2)) AS BedCharge,
           CAST(t.NursingCharge AS DECIMAL(18,2)) AS NursingCharge, CAST(t.RmoCharge AS DECIMAL(18,2)) AS RmoCharge, CAST(t.AttendantCharge AS DECIMAL(18,2)) AS AttendantCharge,
           CAST(CASE WHEN b.IsIsolation = 1 OR r.IsIsolation = 1 THEN t.IsolationCharge ELSE 0 END AS DECIMAL(18,2)) AS IsolationCharge,
           CAST(CASE WHEN s.IpdGstEnabled = 0 THEN 0 ELSE t.GstPercentage END AS DECIMAL(5,2)) AS GstPercentage,   -- 2631: branch without IPD GST
           CAST(CASE WHEN t.TariffCategoryId = @TariffCategoryId THEN 0 ELSE 1 END AS BIT) AS UsedFallback
    FROM dbo.BedMaster b
    JOIN dbo.RoomMaster r ON r.RoomId = b.RoomId
    LEFT JOIN dbo.HospitalSettings s ON s.BranchID = @BranchId
    JOIN dbo.BedRoomTariffMaster t ON t.BranchId = @BranchId AND t.IsActive = 1 AND t.BedCategoryId = b.BedCategoryId
         AND t.TariffCategoryId IN (@TariffCategoryId, ISNULL((SELECT tc.FallbackTariffCategoryId FROM dbo.TariffCategoryMaster tc WHERE tc.TariffCategoryId = @TariffCategoryId), @TariffCategoryId), ISNULL(s.IpdDefaultTariffCategoryId, @TariffCategoryId))
         AND t.EffectiveFrom <= @OnDate AND (t.EffectiveTo IS NULL OR t.EffectiveTo >= @OnDate)
    WHERE b.BedId = @BedId
    ORDER BY CASE WHEN t.TariffCategoryId = @TariffCategoryId THEN 0 WHEN t.TariffCategoryId = (SELECT tc.FallbackTariffCategoryId FROM dbo.TariffCategoryMaster tc WHERE tc.TariffCategoryId = @TariffCategoryId) THEN 1 ELSE 2 END,
             CASE WHEN t.RoomId = b.RoomId THEN 0 WHEN t.WardId = b.WardId THEN 1 ELSE 2 END,
             t.EffectiveFrom DESC, t.BedRateId DESC
);
GO

-- ── 2. ICU tariff of a bed's ward ─────────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER FUNCTION dbo.fn_Ipd_IcuTariff (@BranchId INT, @WardId INT, @TariffCategoryId INT, @OnDate DATE)
RETURNS TABLE
AS RETURN
(
    SELECT TOP (1) t.IcuTariffId, i.IcuId, i.IcuName, i.IcuType,
           CAST(CASE WHEN t.TariffCategoryId = @TariffCategoryId THEN 0 ELSE 1 END AS BIT) AS UsedFallback
    FROM dbo.IcuMaster i
    JOIN dbo.IcuTariffMaster t ON t.IcuId = i.IcuId AND t.BranchId = @BranchId AND t.IsActive = 1
    LEFT JOIN dbo.HospitalSettings s ON s.BranchID = @BranchId
    WHERE i.BranchId = @BranchId AND i.WardId = @WardId AND i.IsActive = 1
      AND t.TariffCategoryId IN (@TariffCategoryId, ISNULL((SELECT tc.FallbackTariffCategoryId FROM dbo.TariffCategoryMaster tc WHERE tc.TariffCategoryId = @TariffCategoryId), @TariffCategoryId), ISNULL(s.IpdDefaultTariffCategoryId, @TariffCategoryId))
      AND CAST(t.EffectiveFrom AS DATE) <= @OnDate AND (t.EffectiveTo IS NULL OR CAST(t.EffectiveTo AS DATE) >= @OnDate)
      AND EXISTS (SELECT 1 FROM dbo.IcuTariffDetail d WHERE d.IcuTariffId = t.IcuTariffId)
    ORDER BY CASE WHEN t.TariffCategoryId = @TariffCategoryId THEN 0 WHEN t.TariffCategoryId = (SELECT tc.FallbackTariffCategoryId FROM dbo.TariffCategoryMaster tc WHERE tc.TariffCategoryId = @TariffCategoryId) THEN 1 ELSE 2 END, t.EffectiveFrom DESC, t.IcuTariffId DESC
);
GO

-- ── 3. rates (patient's tariff category first, else the branch's default category) ─────────────────────────────────
CREATE OR ALTER FUNCTION dbo.fn_Ipd_OtRate (@BranchId INT, @OtId INT, @TariffCategoryId INT, @OnDate DATE)
RETURNS TABLE
AS RETURN
(
    SELECT TOP (1) t.OtTariffId, CAST(t.OtUsageRate AS DECIMAL(18,2)) AS OtUsageRate, CAST(t.NursingCharges AS DECIMAL(18,2)) AS NursingCharges,
           CAST(t.EquipmentCharges AS DECIMAL(18,2)) AS EquipmentCharges, CAST(t.RecoveryCharges AS DECIMAL(18,2)) AS RecoveryCharges,
           CAST(t.ConsumableCharges AS DECIMAL(18,2)) AS ConsumableCharges, CAST(t.SpecialEquipmentCharges AS DECIMAL(18,2)) AS SpecialEquipmentCharges,
           CAST(CASE WHEN t.TariffCategoryId = @TariffCategoryId THEN 0 ELSE 1 END AS BIT) AS UsedFallback
    FROM dbo.OtTariffMaster t
    LEFT JOIN dbo.HospitalSettings s ON s.BranchID = @BranchId
    WHERE t.BranchId = @BranchId AND t.OtId = @OtId AND t.IsActive = 1
      AND t.TariffCategoryId IN (@TariffCategoryId, ISNULL((SELECT tc.FallbackTariffCategoryId FROM dbo.TariffCategoryMaster tc WHERE tc.TariffCategoryId = @TariffCategoryId), @TariffCategoryId), ISNULL(s.IpdDefaultTariffCategoryId, @TariffCategoryId))
      AND CAST(t.EffectiveFrom AS DATE) <= @OnDate AND (t.EffectiveTo IS NULL OR CAST(t.EffectiveTo AS DATE) >= @OnDate)
    ORDER BY CASE WHEN t.TariffCategoryId = @TariffCategoryId THEN 0 WHEN t.TariffCategoryId = (SELECT tc.FallbackTariffCategoryId FROM dbo.TariffCategoryMaster tc WHERE tc.TariffCategoryId = @TariffCategoryId) THEN 1 ELSE 2 END, t.EffectiveFrom DESC, t.OtTariffId DESC
);
GO

CREATE OR ALTER FUNCTION dbo.fn_Ipd_ProcedureRate (@BranchId INT, @ProcedureId INT, @TariffCategoryId INT, @OnDate DATE)
RETURNS TABLE
AS RETURN
(
    SELECT TOP (1) CAST(t.TotalRate AS DECIMAL(18,2)) AS Rate, t.SurgeonFee, t.AssistantFee, t.AnaesthetistFee, t.OtCharges, t.EquipmentCharges,
           t.ConsumableCharges, t.NursingCharges, CAST(CASE WHEN t.TariffCategoryId = @TariffCategoryId THEN 0 ELSE 1 END AS BIT) AS UsedFallback
    FROM dbo.ProcedureTariffMaster t
    LEFT JOIN dbo.HospitalSettings s ON s.BranchID = @BranchId
    WHERE t.BranchId = @BranchId AND t.ProcedureId = @ProcedureId AND t.IsActive = 1
      AND t.TariffCategoryId IN (@TariffCategoryId, ISNULL((SELECT tc.FallbackTariffCategoryId FROM dbo.TariffCategoryMaster tc WHERE tc.TariffCategoryId = @TariffCategoryId), @TariffCategoryId), ISNULL(s.IpdDefaultTariffCategoryId, @TariffCategoryId))
      AND CAST(t.EffectiveFrom AS DATE) <= @OnDate AND (t.EffectiveTo IS NULL OR CAST(t.EffectiveTo AS DATE) >= @OnDate)
    ORDER BY CASE WHEN t.TariffCategoryId = @TariffCategoryId THEN 0 WHEN t.TariffCategoryId = (SELECT tc.FallbackTariffCategoryId FROM dbo.TariffCategoryMaster tc WHERE tc.TariffCategoryId = @TariffCategoryId) THEN 1 ELSE 2 END, t.EffectiveFrom DESC, t.ProcedureTariffId DESC
);
GO

-- ── 2. rates ────────────────────────────────────────────────────────────────────────────────────────────────
-- Rate of a hospital service / procedure for the patient's tariff category (else the branch's default category).
CREATE OR ALTER FUNCTION dbo.fn_Ipd_ServiceRate (@BranchId INT, @ServiceId INT, @TariffCategoryId INT, @OnDate DATE)
RETURNS TABLE
AS RETURN
(
    SELECT TOP (1) CAST(r.Rate AS DECIMAL(18,2)) AS Rate, CAST(CASE WHEN r.TariffCategoryId = @TariffCategoryId THEN 0 ELSE 1 END AS BIT) AS UsedFallback
    FROM dbo.HospitalServiceRateMaster r
    LEFT JOIN dbo.HospitalSettings s ON s.BranchID = @BranchId
    WHERE r.BranchId = @BranchId AND r.HospitalServiceId = @ServiceId AND r.IsActive = 1
      AND r.TariffCategoryId IN (@TariffCategoryId, ISNULL((SELECT tc.FallbackTariffCategoryId FROM dbo.TariffCategoryMaster tc WHERE tc.TariffCategoryId = @TariffCategoryId), @TariffCategoryId), ISNULL(s.IpdDefaultTariffCategoryId, @TariffCategoryId))
      AND r.EffectiveFrom <= @OnDate AND (r.EffectiveTo IS NULL OR r.EffectiveTo >= @OnDate)
    ORDER BY CASE WHEN r.TariffCategoryId = @TariffCategoryId THEN 0 WHEN r.TariffCategoryId = (SELECT tc.FallbackTariffCategoryId FROM dbo.TariffCategoryMaster tc WHERE tc.TariffCategoryId = @TariffCategoryId) THEN 1 ELSE 2 END, r.EffectiveFrom DESC, r.ServiceRateId DESC
);
GO

-- ---------- admission lookups: a category counts its fallback's bed rates; each insurer / TPA brings its rate card ----------
-- ── lookups for the admission page (one round trip) ─────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_Ipd_Lookups @CompanyId INT, @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    -- 1 doctors of the branch (not referral-only doctors), with their first department; IsIpd = mapped to a department
    --   of type IPD (Master > Doctor): only those can be the admitting doctor or the consultant
    SELECT d.DoctorId, LTRIM(RTRIM(CONCAT(NULLIF(d.NamePrefix, '') + ' ', d.FullName))) AS DoctorName,
           dd.DeptId, dep.DeptName, sp.SpecialityName,
           CAST(CASE WHEN ipd.Names IS NULL THEN 0 ELSE 1 END AS BIT) AS IsIpd, ipd.Names AS IpdDeptNames, ipd.FirstDeptId AS IpdDeptId
    FROM dbo.DoctorMaster d
    OUTER APPLY (SELECT STRING_AGG(x.DeptName, ', ') WITHIN GROUP (ORDER BY x.DeptName) AS Names, MIN(x.DeptId) AS FirstDeptId
                 FROM dbo.DoctorDepartmentMap m JOIN dbo.DepartmentMaster x ON x.DeptId = m.DeptId AND x.IsActive = 1 AND x.DeptType = 'IPD'
                 WHERE m.DoctorId = d.DoctorId AND m.IsActive = 1) ipd
    OUTER APPLY (SELECT TOP 1 m.DeptId FROM dbo.DoctorDepartmentMap m WHERE m.DoctorId = d.DoctorId AND m.IsActive = 1 ORDER BY m.DoctorDepartmentMapId) dd
    LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = dd.DeptId
    LEFT JOIN dbo.DoctorSpecialityMaster sp ON sp.SpecialityId = d.PrimarySpecialityId
    WHERE d.IsActive = 1 AND d.CompanyId = @CompanyId AND ISNULL(d.IsSuspended, 0) = 0 AND (ISNULL(d.IsReferralDoctor, 0) = 0 OR EXISTS (SELECT 1 FROM dbo.DoctorDepartmentMap rm WHERE rm.DoctorId = d.DoctorId AND rm.IsActive = 1))   -- 2578
      AND (EXISTS (SELECT 1 FROM dbo.DoctorBranchMap bm WHERE bm.DoctorId = d.DoctorId AND bm.BranchId = @BranchId AND bm.IsActive = 1)
           OR NOT EXISTS (SELECT 1 FROM dbo.DoctorBranchMap bm WHERE bm.DoctorId = d.DoctorId AND bm.IsActive = 1))
    ORDER BY d.FullName;
    -- 2 "Referred by": every active doctor of the company (hospital and referral doctors)
    SELECT d.DoctorId, LTRIM(RTRIM(CONCAT(NULLIF(d.NamePrefix, '') + ' ', d.FullName))) AS DoctorName,
           CAST(ISNULL(d.IsReferralDoctor, 0) AS BIT) AS IsReferralDoctor,
           (SELECT STRING_AGG(t.DeptType, ', ') WITHIN GROUP (ORDER BY t.DeptType) FROM (SELECT DISTINCT x.DeptType FROM dbo.DoctorDepartmentMap m
              JOIN dbo.DepartmentMaster x ON x.DeptId = m.DeptId AND x.IsActive = 1 WHERE m.DoctorId = d.DoctorId AND m.IsActive = 1 AND NULLIF(x.DeptType, '') IS NOT NULL) t) AS DeptTypes   -- 2578
    FROM dbo.DoctorMaster d WHERE d.IsActive = 1 AND d.CompanyId = @CompanyId ORDER BY d.FullName;
    -- 3 IPD departments (Master > Department, type IPD): the wards of the bed board belong to them
    SELECT DeptId, DeptName, DeptType FROM dbo.DepartmentMaster
    WHERE IsActive = 1 AND (CompanyId = @CompanyId OR CompanyId IS NULL) AND DeptType = 'IPD' ORDER BY DeptName;
    -- 4 tariff categories, with how many bed / room rates (own + its fallback category, 2671) of this branch are in force today (the page prefers a category that has rates)
    SELECT tc.TariffCategoryId, tc.Code, tc.Name, tc.PatientCategory,
           (SELECT COUNT(*) FROM dbo.BedRoomTariffMaster t WHERE t.TariffCategoryId IN (tc.TariffCategoryId, ISNULL(tc.FallbackTariffCategoryId, tc.TariffCategoryId)) AND t.BranchId = @BranchId AND t.IsActive = 1
              AND t.EffectiveFrom <= CAST(GETDATE() AS DATE) AND (t.EffectiveTo IS NULL OR t.EffectiveTo >= CAST(GETDATE() AS DATE))) AS BedRates
    FROM dbo.TariffCategoryMaster tc
    WHERE tc.IsActive = 1 AND tc.CompanyId = @CompanyId AND (tc.BranchId = @BranchId OR tc.BranchId IS NULL) ORDER BY tc.Name;
    -- 5 insurance / TPA
    SELECT InsuranceTPA_ID AS Id, Name, Type, NetworkCategory, AuthorizationRequired, TariffCategoryId FROM dbo.InsuranceTPAMaster   -- 2671: its own rate card
    WHERE Status = 1 AND Branch_ID = @BranchId ORDER BY Name;
    -- 6 corporates
    SELECT Corporate_ID AS Id, Corporate_Name AS Name, Credit_Limit AS CreditLimit FROM dbo.CorporateMaster
    WHERE Status = 1 AND Branch_ID = @BranchId AND (Effective_To IS NULL OR Effective_To >= CAST(GETDATE() AS DATE)) ORDER BY Corporate_Name;
    -- 7 government schemes
    SELECT Scheme_ID AS Id, SchemeName AS Name, SchemeType FROM dbo.GovernmentSchemeMaster
    WHERE IsActive = 1 AND Branch_ID = @BranchId AND (Effective_To IS NULL OR Effective_To >= CAST(GETDATE() AS DATE)) ORDER BY SchemeName;
    -- 8 packages
    SELECT HospitalPackage_ID AS Id, Package_Name AS Name, Package_Type AS PackageType, TotalPackageAmount AS Amount FROM dbo.HospitalPackageMaster
    WHERE Status = 1 AND Branch_ID = @BranchId AND (ValidTo IS NULL OR ValidTo >= GETDATE()) AND ISNULL(TotalPackageAmount, 0) > 0 ORDER BY Package_Name;
    -- 9 IPD consents
    SELECT Consent_ID AS Id, ConsentType, Language, Version, WitnessRequired FROM dbo.ConsentMaster
    WHERE Status = 1 AND Type = 'IPD' AND Branch_ID = @BranchId ORDER BY ConsentType, Language;
    -- 10 payment modes
    SELECT PaymentMethodId, UPPER(MethodCode) AS MethodCode, MethodName FROM dbo.PaymentMethodMaster
    WHERE IsActive = 1 AND UPPER(MethodCode) <> 'POINTS' ORDER BY PaymentMethodId;
    -- 11 IPD settings of the branch (defaults when Hospital Settings has no row)
    SELECT ISNULL(s.IpdNumberPrefix, N'IP') AS IpdNumberPrefix, ISNULL(s.IpdBedChargeMode, 'CALENDAR') AS IpdBedChargeMode,
           ISNULL(s.IpdDischargeGraceHour, 12) AS IpdDischargeGraceHour, ISNULL(s.IpdHourlyGraceHours, 2) AS IpdHourlyGraceHours,
           s.IpdDefaultTariffCategoryId, ISNULL(s.IpdMinAdvanceDays, 0) AS IpdMinAdvanceDays, ISNULL(s.IpdDepositAlertPercent, 80) AS IpdDepositAlertPercent,
           ISNULL(s.IpdEstimateValidityDays, 7) AS IpdEstimateValidityDays, ISNULL(s.IpdDefaultDischargeHour, 11) AS IpdDefaultDischargeHour,
           CAST(ISNULL(s.IpdBlockWardGenderMismatch, 1) AS BIT) AS IpdBlockWardGenderMismatch, CAST(ISNULL(s.IpdConsentRequired, 0) AS BIT) AS IpdConsentRequired
    FROM (SELECT 1 AS x) one LEFT JOIN dbo.HospitalSettings s ON s.BranchID = @BranchId;
    -- 12 bed categories
    SELECT BedCategoryId, CategoryName FROM dbo.BedCategoryMaster WHERE IsActive = 1 AND CompanyId = @CompanyId ORDER BY CategoryName;
    -- 13-19 patient demographic lists (same masters as OPD / LAB registration)
    SELECT RelationId AS Id, RelationName AS Name FROM dbo.RelationMaster WHERE IsActive = 1 ORDER BY SortOrder, RelationName;
    SELECT IdentificationTypeId AS Id, IdentificationTypeName AS Name FROM dbo.IdentificationTypeMaster WHERE IsActive = 1 ORDER BY IdentificationTypeName;
    SELECT ReligionId AS Id, ReligionName AS Name FROM dbo.ReligionMaster WHERE IsActive = 1 ORDER BY ReligionName;
    SELECT OccupationId AS Id, OccupationName AS Name FROM dbo.OccupationMaster WHERE IsActive = 1 ORDER BY OccupationName;
    SELECT MaritalStatusId AS Id, StatusName AS Name FROM dbo.MaritalStatusMaster WHERE IsActive = 1 ORDER BY StatusName;
    SELECT LanguageId AS Id, LanguageName AS Name FROM dbo.LanguageMaster WHERE IsActive = 1 ORDER BY LanguageName;
    SELECT CountryId AS Id, CountryName AS Name FROM dbo.CountryMaster WHERE IsActive = 1 ORDER BY CountryName;
END;
GO
PRINT '2671 TPA-wise rates with fallback: done';
GO
