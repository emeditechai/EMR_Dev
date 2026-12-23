-- ============================================================================================================
-- Migration: 2706_lab_referral_doctor_marketing_executive.sql   (application database; needs 2173, 2441)
-- B2C / B2B LAB booking: the Referral Doctor dropdown also shows the doctor's assigned Marketing Executive
-- (Doctor Master > Marketing Executive). usp_Lab_GetReferralDoctors returns it as a new LAST column
-- (MarketingExecutiveName), so callers that read only the first four columns keep working. Safe to re-run.
-- ============================================================================================================
SET NOCOUNT ON;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.usp_Lab_GetReferralDoctors
    @CompanyId INT = NULL,
    @BranchId  INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    -- Active Doctor Master doctors marked "Is Referral Doctor" and assigned to an active LAB-type department,
    -- available in the branch (same branch rule as the Doctor list: created in the branch or mapped to it).
    SELECT d.DoctorId,
           LTRIM(RTRIM(ISNULL(d.NamePrefix + ' ', '') + d.FullName)) AS DoctorName,
           ps.SpecialityName,
           dep.DepartmentNames,
           NULLIF(LTRIM(RTRIM(me.ExecutiveName)), N'') AS MarketingExecutiveName   -- 2706: assigned executive
    FROM dbo.DoctorMaster d
    LEFT JOIN dbo.DoctorSpecialityMaster ps ON ps.SpecialityId = d.PrimarySpecialityId
    LEFT JOIN dbo.MarketingExecutive me ON me.ExecutiveId = d.MarketingExecutiveId AND me.IsDeleted = 0
    CROSS APPLY (
        SELECT STRING_AGG(CAST(dm.DeptName AS NVARCHAR(MAX)), N', ') AS DepartmentNames
        FROM dbo.DoctorDepartmentMap ddm
        INNER JOIN dbo.DepartmentMaster dm ON dm.DeptId = ddm.DeptId
        WHERE ddm.DoctorId = d.DoctorId AND ddm.IsActive = 1 AND dm.IsActive = 1 AND dm.DeptType = 'LAB'
    ) dep
    WHERE d.IsActive = 1
      AND d.IsReferralDoctor = 1
      AND dep.DepartmentNames IS NOT NULL
      AND (@CompanyId IS NULL OR d.CompanyId = @CompanyId)
      AND (@BranchId IS NULL
           OR d.CreatedBranchId = @BranchId
           OR EXISTS (SELECT 1 FROM dbo.DoctorBranchMap dbm
                      WHERE dbm.DoctorId = d.DoctorId AND dbm.BranchId = @BranchId AND dbm.IsActive = 1))
    ORDER BY d.FullName;
END;
GO
PRINT 'Script 2706 applied: Referral Doctor list carries the assigned Marketing Executive.';
GO
