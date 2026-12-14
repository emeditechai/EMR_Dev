-- ============================================================================================================
-- 2668  Master > Doctor Master: server-side Excel / CSV download of the list
-- ------------------------------------------------------------------------------------------------------------
-- * usp_Api_Doctor_Export: every doctor that matches the list's filters (the same filters as
--   usp_Api_Doctor_GetPagedList, no paging), with the details a list needs on paper:
--     RS1 doctors  - name, gender, date of birth, mobile, email, licence no, specialities, departments (with type),
--                    branches, referral / RMO / payroll, marketing executive, status, suspension, joining and created dates
--     RS2 fees     - one row per consulting fee (doctor, service, amount, branch) for the doctors of RS1
--   Amounts are plain numbers: the currency is written by EMR.Web (EmrCurrency), never in SQL.
-- * Control EXPORT ("Download list (Excel / CSV)") on MASTER.DOCTORS, mapped to WEB GET Doctors/Export and
--   API GET Doctors/Export (api/doctors/export). Roles granted the whole page get it; it can be denied per control.
-- Data goes EMR.Web -> EMR.Api (api/doctors/export) -> this procedure. Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_Doctor_Export
    @CompanyId   INT           = NULL,
    @BranchId    INT           = NULL,
    @Search      NVARCHAR(100) = NULL,
    @Status      VARCHAR(10)   = NULL,   -- active / inactive / suspended
    @Referral    VARCHAR(3)    = NULL,   -- yes / no
    @Speciality  NVARCHAR(200) = NULL,   -- speciality name
    @Department  NVARCHAR(200) = NULL,   -- department name
    @DeptType    VARCHAR(10)   = NULL,   -- OPD / LAB / IPD / MED
    @DoctorId    INT           = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');
    SET @Status = NULLIF(LOWER(LTRIM(RTRIM(@Status))), '');
    SET @Referral = NULLIF(LOWER(LTRIM(RTRIM(@Referral))), '');
    SET @Speciality = NULLIF(LTRIM(RTRIM(@Speciality)), N'');
    SET @Department = NULLIF(LTRIM(RTRIM(@Department)), N'');
    SET @DeptType = NULLIF(UPPER(LTRIM(RTRIM(@DeptType))), '');
    IF @DoctorId <= 0 SET @DoctorId = NULL;

    -- the scope and the searchable columns, as in usp_Api_Doctor_GetPagedList
    SELECT d.DoctorId,
           ISNULL(d.NamePrefix + ' ', '') + d.FullName AS FullName,
           ps.SpecialityName                           AS PrimarySpecialityName,
           ISNULL(dep.DepartmentNames, '')             AS DepartmentNames,
           d.PhoneNumber, d.EmailId, d.IsActive, d.IsReferralDoctor, d.IsSuspended,
           me.ExecutiveName AS MarketingExecutiveName
    INTO #D
    FROM dbo.DoctorMaster d
    INNER JOIN dbo.DoctorSpecialityMaster ps ON ps.SpecialityId = d.PrimarySpecialityId
    LEFT JOIN dbo.MarketingExecutive me ON me.ExecutiveId = d.MarketingExecutiveId AND me.IsDeleted = 0
    OUTER APPLY (
        SELECT STUFF((SELECT ', ' + dm.DeptName
                      FROM dbo.DoctorDepartmentMap ddm
                      INNER JOIN dbo.DepartmentMaster dm ON dm.DeptId = ddm.DeptId
                      WHERE ddm.DoctorId = d.DoctorId AND ddm.IsActive = 1
                      FOR XML PATH(''), TYPE).value('.', 'NVARCHAR(MAX)'), 1, 2, '') AS DepartmentNames
    ) dep
    WHERE (@CompanyId IS NULL OR d.CompanyId = @CompanyId)
      AND (@BranchId IS NULL OR d.CreatedBranchId = @BranchId
           OR EXISTS (SELECT 1 FROM dbo.DoctorBranchMap dbm WHERE dbm.DoctorId = d.DoctorId AND dbm.BranchId = @BranchId AND dbm.IsActive = 1));

    SELECT x.DoctorId INTO #F FROM #D x
    WHERE (@DoctorId IS NULL OR x.DoctorId = @DoctorId)
      AND (@Search IS NULL
           OR x.FullName LIKE N'%' + @Search + N'%' OR ISNULL(x.PhoneNumber, N'') LIKE N'%' + @Search + N'%'
           OR ISNULL(x.EmailId, N'') LIKE N'%' + @Search + N'%' OR x.PrimarySpecialityName LIKE N'%' + @Search + N'%'
           OR x.DepartmentNames LIKE N'%' + @Search + N'%'
           OR ISNULL(x.MarketingExecutiveName, N'') LIKE N'%' + @Search + N'%')
      AND (@Status IS NULL OR (@Status = 'active' AND x.IsActive = 1) OR (@Status = 'inactive' AND x.IsActive = 0) OR (@Status = 'suspended' AND x.IsSuspended = 1))
      AND (@Referral IS NULL OR (@Referral = 'yes' AND x.IsReferralDoctor = 1) OR (@Referral = 'no' AND ISNULL(x.IsReferralDoctor, 0) = 0))
      AND (@Speciality IS NULL OR x.PrimarySpecialityName = @Speciality)
      AND (@Department IS NULL OR N', ' + x.DepartmentNames + N',' LIKE N'%, ' + @Department + N',%')
      AND (@DeptType IS NULL OR EXISTS (
            SELECT 1 FROM dbo.DoctorDepartmentMap ddm3
            INNER JOIN dbo.DepartmentMaster dm3 ON dm3.DeptId = ddm3.DeptId
            WHERE ddm3.DoctorId = x.DoctorId AND ddm3.IsActive = 1 AND UPPER(LTRIM(RTRIM(dm3.DeptType))) = @DeptType));

    -- RS1: doctors, in the list's order
    SELECT d.DoctorId,
           ISNULL(d.NamePrefix + ' ', '') + d.FullName  AS FullName,
           d.Gender, d.DateOfBirth, d.PhoneNumber, d.EmailId, d.MedicalLicenseNo,
           ps.SpecialityName                            AS PrimarySpeciality,
           ss.SpecialityName                            AS SecondarySpeciality,
           ISNULL(dep.Departments, '')                  AS Departments,
           ISNULL(br.Branches, '')                      AS Branches,
           CAST(ISNULL(d.IsReferralDoctor, 0) AS BIT)   AS IsReferralDoctor,
           CAST(ISNULL(d.IsRMO, 0) AS BIT)              AS IsRMO,
           CAST(ISNULL(d.IsUnderPayroll, 0) AS BIT)     AS IsUnderPayroll,
           me.ExecutiveName                             AS MarketingExecutiveName,
           me.ExecutiveType                             AS MarketingExecutiveType,
           d.IsActive,
           CAST(ISNULL(d.IsSuspended, 0) AS BIT)        AS IsSuspended,
           d.SuspendReason, d.SuspendedAt,
           d.JoiningDate, d.CreatedDate
    FROM #F f
    INNER JOIN dbo.DoctorMaster d ON d.DoctorId = f.DoctorId
    INNER JOIN dbo.DoctorSpecialityMaster ps ON ps.SpecialityId = d.PrimarySpecialityId
    LEFT JOIN dbo.DoctorSpecialityMaster ss ON ss.SpecialityId = d.SecondarySpecialityId
    LEFT JOIN dbo.MarketingExecutive me ON me.ExecutiveId = d.MarketingExecutiveId AND me.IsDeleted = 0
    OUTER APPLY (
        SELECT STUFF((SELECT ', ' + dm.DeptName + ISNULL(' (' + NULLIF(UPPER(LTRIM(RTRIM(dm.DeptType))), '') + ')', '')
                      FROM dbo.DoctorDepartmentMap ddm
                      INNER JOIN dbo.DepartmentMaster dm ON dm.DeptId = ddm.DeptId
                      WHERE ddm.DoctorId = d.DoctorId AND ddm.IsActive = 1
                      ORDER BY dm.DeptName
                      FOR XML PATH(''), TYPE).value('.', 'NVARCHAR(MAX)'), 1, 2, '') AS Departments
    ) dep
    OUTER APPLY (
        SELECT STUFF((SELECT ', ' + b.BranchName
                      FROM dbo.Branchmaster b
                      WHERE b.BranchID = d.CreatedBranchId
                         OR EXISTS (SELECT 1 FROM dbo.DoctorBranchMap m WHERE m.DoctorId = d.DoctorId AND m.BranchId = b.BranchID AND m.IsActive = 1)
                      ORDER BY b.IsHOBranch DESC, b.BranchName
                      FOR XML PATH(''), TYPE).value('.', 'NVARCHAR(MAX)'), 1, 2, '') AS Branches
    ) br
    ORDER BY d.IsActive DESC, ISNULL(d.NamePrefix + ' ', '') + d.FullName, d.DoctorId;

    -- RS2: consulting fees of those doctors (the branch's fees when a branch is chosen)
    SELECT m.DoctorId,
           ISNULL(d.NamePrefix + ' ', '') + d.FullName AS DoctorName,
           s.ItemName                                  AS ServiceName,
           CAST(s.ItemCharges AS DECIMAL(18, 2))       AS Amount,
           b.BranchName,
           m.GraceTime
    FROM #F f
    INNER JOIN dbo.DoctorConsultingFeeMap m ON m.DoctorId = f.DoctorId AND m.IsActive = 1
    INNER JOIN dbo.DoctorMaster d ON d.DoctorId = m.DoctorId
    INNER JOIN dbo.ServiceMaster s ON s.ServiceId = m.ServiceId
    LEFT JOIN dbo.Branchmaster b ON b.BranchID = m.BranchId
    WHERE m.BranchId = ISNULL(@BranchId, m.BranchId)
    ORDER BY d.IsActive DESC, ISNULL(d.NamePrefix + ' ', '') + d.FullName, b.BranchName, s.ItemName;

    DROP TABLE #F;
    DROP TABLE #D;
END
GO

-- the EXPORT control on Doctor Master, and its endpoints
DECLARE @page INT, @ctl INT;
DECLARE pc CURSOR LOCAL FAST_FORWARD FOR SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'MASTER.DOCTORS';
OPEN pc; FETCH NEXT FROM pc INTO @page;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @ctl = NULL;
    SELECT @ctl = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'EXPORT';
    IF @ctl IS NULL
        EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'EXPORT',
             @Title = N'Download list (Excel / CSV)', @Sort_Order = 60, @Control_ID = @ctl OUTPUT;
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'GET',
         @Controller = N'Doctors', @Action = N'Export', @Source = 'SEED';
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'API', @Http_Method = 'GET',
         @Controller = N'Doctors', @Action = N'Export', @Source = 'SEED';
    FETCH NEXT FROM pc INTO @page;
END
CLOSE pc; DEALLOCATE pc;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2668 Doctor Master export - done.';
GO
