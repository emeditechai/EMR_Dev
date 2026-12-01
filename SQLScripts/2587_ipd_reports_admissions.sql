-- ============================================================================================================
-- Migration: 2587_ipd_reports_admissions.sql
-- Reports > IPD > Admissions & Census (A1-A12 of the IPD Reports plan), read through EMR.Api, as section B (2586):
--   every report procedure (usp_IpdRpt_*) answers three result sets: 1 tiles · 2 the page of rows (@PageSize 0 = all) · 3 totals (TotalRows)
--   and takes the section B parameters plus @WardId and @ReferrerId. @BranchId NULL = all branches (Super Admin only).
-- One census definition for every report (A3, A4, A12, later H1 / H2): usp_IpdRpt__Census, from the bed movements:
--   a patient is in a bed at midnight M when the movement started before M and had not ended before M (the midnight census);
--   patient days = those midnights summed; closing of a day = opening of the next; LOS of a stay = days from admission to
--   discharge (a same-day stay counts 1); available beds = active beds not Blocked / Maintenance at that midnight (bed status log).
--   Ward-to-ward (or category) moves are transfers in / out; a bed change inside the same ward is not.
-- Menu: Reports > IPD > Admissions & Census (REPORTS.IPD.ADT.*), VIEW and EXPORT per report. No grants.
-- Needs 2586. Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ── indexes for date-range reports ───────────────────────────────────────────────────────────────────────
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_IpdAdmission_Rpt' AND object_id = OBJECT_ID('dbo.IpdAdmission'))
    CREATE INDEX IX_IpdAdmission_Rpt ON dbo.IpdAdmission (CompanyId, AdmissionAt) INCLUDE (BranchId, Status, DischargeAt, DepartmentId, ConsultantDoctorId, PayerType, ReferralDoctorId);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_IpdDischarge_Rpt' AND object_id = OBJECT_ID('dbo.IpdDischarge'))
    CREATE INDEX IX_IpdDischarge_Rpt ON dbo.IpdDischarge (CompanyId, GatePassAt) INCLUDE (BranchId, AdmissionId, Status, DischargeType);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_IpdDeathRecord_Rpt' AND object_id = OBJECT_ID('dbo.IpdDeathRecord'))
    CREATE INDEX IX_IpdDeathRecord_Rpt ON dbo.IpdDeathRecord (CompanyId, DeathAt) INCLUDE (BranchId, AdmissionId, IsActive);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_IpdBedMovement_Rpt' AND object_id = OBJECT_ID('dbo.IpdBedMovement'))
    CREATE INDEX IX_IpdBedMovement_Rpt ON dbo.IpdBedMovement (FromAt) INCLUDE (AdmissionId, ToAt, WardId, BedId, BedCategoryId, MoveType, EndType);
GO

-- ── filter lists: 1 users, 2 payment modes, 3 branches, 4 IPD departments, 5 consultants, 6 bill heads, 7 payers, 8 wards, 9 referral doctors ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_Lookups @CompanyId INT, @BranchId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT DISTINCT CAST(u.Id AS VARCHAR(10)) AS Value, ISNULL(NULLIF(u.FullName, ''), u.Username) AS Text
      FROM dbo.Users u
     WHERE u.Id IN (SELECT v.CreatedBy FROM dbo.IpdAdvance v JOIN dbo.IpdAdmission a ON a.AdmissionId = v.AdmissionId WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId)
                    UNION SELECT b.CreatedBy FROM dbo.IpdBill b WHERE b.CompanyId = @CompanyId AND (@BranchId IS NULL OR b.BranchId = @BranchId)
                    UNION SELECT c.CreatedBy FROM dbo.IpdCharge c JOIN dbo.IpdAdmission a ON a.AdmissionId = c.AdmissionId WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId)
                    UNION SELECT a.CreatedBy FROM dbo.IpdAdmission a WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId))
     ORDER BY Text;
    SELECT UPPER(MethodCode) AS Value, MethodName AS Text FROM dbo.PaymentMethodMaster WHERE IsActive = 1 AND UPPER(MethodCode) NOT IN ('POINTS') ORDER BY PaymentMethodId;
    SELECT CAST(BranchID AS VARCHAR(10)) AS Value, BranchName + N' (' + BranchCode + N')' AS Text FROM dbo.BranchMaster WHERE CompanyId = @CompanyId AND IsActive = 1 ORDER BY ISNULL(IsHOBranch, 0) DESC, BranchName;
    SELECT CAST(DeptId AS VARCHAR(10)) AS Value, DeptName AS Text FROM dbo.DepartmentMaster WHERE IsActive = 1 AND DeptType = 'IPD' ORDER BY DeptName;
    SELECT DISTINCT CAST(d.DoctorId AS VARCHAR(10)) AS Value, LTRIM(RTRIM(CONCAT(NULLIF(d.NamePrefix, '') + ' ', d.FullName))) AS Text
      FROM dbo.DoctorMaster d WHERE d.DoctorId IN (SELECT ConsultantDoctorId FROM dbo.IpdAdmission WHERE CompanyId = @CompanyId AND (@BranchId IS NULL OR BranchId = @BranchId))
     ORDER BY Text;
    SELECT Head AS Value, HeadName AS Text FROM dbo.fn_Ipd_Heads() WHERE Head NOT IN ('ADJUST') ORDER BY Sort;
    SELECT v.Value, v.Text FROM (VALUES ('CASH', N'Cash / self', 1), ('CORPORATE', N'Corporate', 2), ('INSURANCE', N'Insurance / TPA', 3), ('SCHEME', N'Government scheme', 4)) v (Value, Text, S) ORDER BY v.S;
    SELECT CAST(w.WardId AS VARCHAR(10)) AS Value, w.WardName + CASE WHEN @BranchId IS NULL THEN N' (' + br.BranchCode + N')' ELSE N'' END AS Text
      FROM dbo.WardMaster w JOIN dbo.BranchMaster br ON br.BranchID = w.BranchId
     WHERE w.CompanyId = @CompanyId AND (@BranchId IS NULL OR w.BranchId = @BranchId) AND w.IsActive = 1 ORDER BY w.WardName;
    SELECT DISTINCT CAST(d.DoctorId AS VARCHAR(10)) AS Value, LTRIM(RTRIM(CONCAT(NULLIF(d.NamePrefix, '') + ' ', d.FullName))) AS Text
      FROM dbo.DoctorMaster d WHERE d.DoctorId IN (SELECT ReferralDoctorId FROM dbo.IpdAdmission WHERE CompanyId = @CompanyId AND (@BranchId IS NULL OR BranchId = @BranchId))
     ORDER BY Text;
END
GO

-- ── the bed movements of the admissions in a period, with the movement before and after (transfers) ──
CREATE OR ALTER FUNCTION dbo.fn_IpdRpt_Moves (@CompanyId INT, @BranchId INT, @FromAt DATETIME, @ToAt DATETIME)
RETURNS TABLE
AS RETURN
(
    WITH m AS (
        SELECT m.MovementId, m.AdmissionId, a.BranchId, a.PatientId, a.AdmissionAt, a.DepartmentId, a.ConsultantDoctorId, a.PayerType,
               m.BedId, m.WardId, m.BedCategoryId, w.DepartmentId AS WardDeptId, m.FromAt, m.ToAt, m.MoveType, m.EndType, m.Reason, m.OrderedByDoctorId, m.CreatedBy,
               LAG(m.WardId) OVER (PARTITION BY m.AdmissionId ORDER BY m.FromAt, m.MovementId) AS PrevWardId,
               LAG(m.BedCategoryId) OVER (PARTITION BY m.AdmissionId ORDER BY m.FromAt, m.MovementId) AS PrevCategoryId,
               LAG(m.BedId) OVER (PARTITION BY m.AdmissionId ORDER BY m.FromAt, m.MovementId) AS PrevBedId,
               LAG(m.ToAt) OVER (PARTITION BY m.AdmissionId ORDER BY m.FromAt, m.MovementId) AS PrevToAt,
               LEAD(m.WardId) OVER (PARTITION BY m.AdmissionId ORDER BY m.FromAt, m.MovementId) AS NextWardId,
               LEAD(m.BedCategoryId) OVER (PARTITION BY m.AdmissionId ORDER BY m.FromAt, m.MovementId) AS NextCategoryId,
               LEAD(m.FromAt) OVER (PARTITION BY m.AdmissionId ORDER BY m.FromAt, m.MovementId) AS NextFromAt
          FROM dbo.IpdBedMovement m
          JOIN dbo.IpdAdmission a ON a.AdmissionId = m.AdmissionId
          LEFT JOIN dbo.WardMaster w ON w.WardId = m.WardId
         WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId) AND a.Status <> 'CANCELLED'
           AND a.AdmissionAt < @ToAt AND (a.DischargeAt IS NULL OR a.DischargeAt >= DATEADD(DAY, -2, @FromAt))
    )
    SELECT m.*, CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.IpdDischarge d WHERE d.AdmissionId = m.AdmissionId AND d.Status = 'DISCHARGED' AND d.DischargeType = 'DEATH') THEN 1 ELSE 0 END AS BIT) AS IsDeath
      FROM m
     WHERE m.FromAt < @ToAt AND (m.ToAt IS NULL OR m.ToAt >= @FromAt)
);
GO

-- ── the census, day by day: fills #Census (created by the calling report) ──
--   @Grp: WARD (default), DEPT (the admission's department; beds of the wards of that department), CATEGORY (bed category),
--   DOCTOR (consultant; no beds), HOSPITAL (one row a day). Opening = in a bed at the day's first midnight, Closing = at its last.
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt__Census
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Grp VARCHAR(10) = NULL, @WardId INT = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Grp = ISNULL(NULLIF(@Grp, ''), 'WARD');
    DECLARE @s DATETIME = CAST(@From AS DATETIME), @e DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME));
    SELECT TOP (DATEDIFF(DAY, @From, @To) + 1) DATEADD(DAY, ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1, @From) AS D INTO #Days
      FROM sys.all_columns c1 CROSS JOIN sys.all_columns c2;
    SELECT d.D, CAST(d.D AS DATETIME) AS S, DATEADD(DAY, 1, CAST(d.D AS DATETIME)) AS E INTO #DW FROM #Days d;

    SELECT m.*,
           CASE @Grp WHEN 'DEPT' THEN m.DepartmentId WHEN 'CATEGORY' THEN m.BedCategoryId WHEN 'DOCTOR' THEN m.ConsultantDoctorId WHEN 'HOSPITAL' THEN 0 ELSE m.WardId END AS K,
           -- came from a bed of the same group the same day: not a transfer in
           CAST(CASE WHEN m.MoveType <> 'ADMIT' AND m.PrevToAt IS NOT NULL AND CAST(m.PrevToAt AS DATE) = CAST(m.FromAt AS DATE) AND (@WardId IS NULL OR m.PrevWardId = @WardId)
                      AND (@Grp IN ('DEPT', 'DOCTOR', 'HOSPITAL') OR (@Grp = 'CATEGORY' AND m.PrevCategoryId = m.BedCategoryId) OR (@Grp = 'WARD' AND m.PrevWardId = m.WardId))
                     THEN 1 ELSE 0 END AS BIT) AS PrevSame,
           -- went to a bed of the same group the same day: not a transfer out
           CAST(CASE WHEN m.EndType IN ('TRANSFER', 'SWAP') AND m.NextFromAt IS NOT NULL AND CAST(m.NextFromAt AS DATE) = CAST(m.ToAt AS DATE) AND (@WardId IS NULL OR m.NextWardId = @WardId)
                      AND (@Grp IN ('DEPT', 'DOCTOR', 'HOSPITAL') OR (@Grp = 'CATEGORY' AND m.NextCategoryId = m.BedCategoryId) OR (@Grp = 'WARD' AND m.NextWardId = m.WardId))
                     THEN 1 ELSE 0 END AS BIT) AS NextSame,
           CASE WHEN DATEDIFF(DAY, m.AdmissionAt, m.ToAt) < 1 THEN 1 ELSE DATEDIFF(DAY, m.AdmissionAt, m.ToAt) END AS Los
      INTO #M
      FROM dbo.fn_IpdRpt_Moves(@CompanyId, @BranchId, @s, @e) m
     WHERE (@WardId IS NULL OR m.WardId = @WardId) AND (@DepartmentId IS NULL OR m.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR m.ConsultantDoctorId = @DoctorId);

    INSERT #Census (D, K, Opening, Admitted, TransIn, TransOut, Discharged, Died, Closing, LosDays)
    SELECT d.D, m.K,
           SUM(CASE WHEN m.FromAt < d.S AND (m.ToAt IS NULL OR m.ToAt >= d.S) THEN 1 ELSE 0 END),
           SUM(CASE WHEN m.FromAt >= d.S AND m.FromAt < d.E AND m.MoveType = 'ADMIT' THEN 1 ELSE 0 END),
           SUM(CASE WHEN m.FromAt >= d.S AND m.FromAt < d.E AND m.MoveType <> 'ADMIT' AND m.PrevSame = 0 THEN 1 ELSE 0 END),
           SUM(CASE WHEN m.ToAt >= d.S AND m.ToAt < d.E AND m.EndType IN ('TRANSFER', 'SWAP') AND m.NextSame = 0 THEN 1 ELSE 0 END),
           SUM(CASE WHEN m.ToAt >= d.S AND m.ToAt < d.E AND ISNULL(m.EndType, '') NOT IN ('TRANSFER', 'SWAP') AND m.IsDeath = 0 THEN 1 ELSE 0 END),
           SUM(CASE WHEN m.ToAt >= d.S AND m.ToAt < d.E AND ISNULL(m.EndType, '') NOT IN ('TRANSFER', 'SWAP') AND m.IsDeath = 1 THEN 1 ELSE 0 END),
           SUM(CASE WHEN m.FromAt < d.E AND (m.ToAt IS NULL OR m.ToAt >= d.E) THEN 1 ELSE 0 END),
           SUM(CASE WHEN m.ToAt >= d.S AND m.ToAt < d.E AND ISNULL(m.EndType, '') NOT IN ('TRANSFER', 'SWAP') THEN m.Los ELSE 0 END)
      FROM #DW d JOIN #M m ON m.FromAt < d.E AND (m.ToAt IS NULL OR m.ToAt >= d.S)
     GROUP BY d.D, m.K;

    -- available beds at each day's midnight: active, created by then, not Blocked / Maintenance then (bed status log)
    IF @Grp <> 'DOCTOR'
    BEGIN
        SELECT d.D, CASE @Grp WHEN 'DEPT' THEN w.DepartmentId WHEN 'CATEGORY' THEN b.BedCategoryId WHEN 'HOSPITAL' THEN 0 ELSE b.WardId END AS K, COUNT(*) AS Beds
          INTO #B
          FROM #DW d
          JOIN dbo.BedMaster b ON b.IsActive = 1 AND b.CompanyId = @CompanyId AND (@BranchId IS NULL OR b.BranchId = @BranchId) AND b.CreatedDate < d.E
          JOIN dbo.WardMaster w ON w.WardId = b.WardId AND w.IsActive = 1
          OUTER APPLY (SELECT TOP 1 l.ToStatus FROM dbo.IpdBedStatusLog l WHERE l.BedId = b.BedId AND l.CreatedDate < d.E ORDER BY l.CreatedDate DESC, l.LogId DESC) st
          OUTER APPLY (SELECT TOP 1 l.FromStatus FROM dbo.IpdBedStatusLog l WHERE l.BedId = b.BedId AND l.CreatedDate >= d.E ORDER BY l.CreatedDate, l.LogId) nx
         WHERE (@WardId IS NULL OR b.WardId = @WardId) AND (@DepartmentId IS NULL OR w.DepartmentId = @DepartmentId)
           AND ISNULL(st.ToStatus, ISNULL(nx.FromStatus, b.BedStatus)) NOT IN (N'Blocked', N'Maintenance')
         GROUP BY d.D, CASE @Grp WHEN 'DEPT' THEN w.DepartmentId WHEN 'CATEGORY' THEN b.BedCategoryId WHEN 'HOSPITAL' THEN 0 ELSE b.WardId END;
        UPDATE c SET Beds = b.Beds FROM #Census c JOIN #B b ON b.D = c.D AND EXISTS (SELECT b.K INTERSECT SELECT c.K);
        INSERT #Census (D, K, Beds) SELECT b.D, b.K, b.Beds FROM #B b WHERE NOT EXISTS (SELECT 1 FROM #Census c WHERE c.D = b.D AND EXISTS (SELECT b.K INTERSECT SELECT c.K));
    END
END
GO

-- ── A1 Admission Register: every admission of the period (admission date) ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_AdmissionRegister
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL, @WardId INT = NULL, @ReferrerId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(UPPER(@Option), ''); SET @Payer = NULLIF(UPPER(@Payer), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @s DATETIME = CAST(@From AS DATETIME), @e DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT a.AdmissionId, br.BranchCode, a.IpNo, a.AdmissionAt, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, CONCAT(dbo.fn_Ipd_AgeText(p.DateOfBirth, CAST(a.AdmissionAt AS DATE)), N' / ', LEFT(p.Gender, 1)) AS AgeSex,
           CASE a.AdmissionType WHEN 'ELECTIVE' THEN N'Elective' WHEN 'EMERGENCY' THEN N'Emergency' WHEN 'DAYCARE' THEN N'Day care' WHEN 'MATERNITY' THEN N'Maternity' WHEN 'TRANSFERIN' THEN N'Transfer in' ELSE a.AdmissionType END AS AdmissionTypeText,
           CASE a.AdmissionSource WHEN 'OPD' THEN N'OPD' WHEN 'DIRECT' THEN N'Direct' WHEN 'EMERGENCY' THEN N'Emergency' WHEN 'REFERRAL' THEN N'Referral' ELSE a.AdmissionSource END AS SourceText,
           dep.DeptName AS DepartmentName, LTRIM(RTRIM(CONCAT(NULLIF(ad.NamePrefix, '') + ' ', ad.FullName))) AS AdmittingDoctor, LTRIM(RTRIM(CONCAT(NULLIF(cd.NamePrefix, '') + ' ', cd.FullName))) AS ConsultantName, LTRIM(RTRIM(CONCAT(NULLIF(rd.NamePrefix, '') + ' ', rd.FullName))) AS ReferredBy,
           fw.WardName, fb.BedNumber, a.PayerType, a.ProvisionalDiagnosis AS Diagnosis,
           CAST(CASE WHEN a.IsMlc = 1 THEN N'MLC' ELSE N'' END AS NVARCHAR(5)) AS Mlc,
           CAST(CASE WHEN a.ReadmitOfAdmissionId IS NOT NULL THEN CONCAT(N'Readmission (', a.ReadmitDays, N' d)') ELSE N'' END AS NVARCHAR(40)) AS Readmission,
           CASE a.Status WHEN 'ADMITTED' THEN N'Admitted' WHEN 'DISCHARGE_ADVISED' THEN N'Discharge advised' WHEN 'BILL_FINAL' THEN N'Final bill made' WHEN 'DISCHARGED' THEN N'Discharged' WHEN 'CANCELLED' THEN N'Cancelled' ELSE a.Status END AS StatusText,
           a.AdmissionType, a.AdmissionSource, a.IsMlc, a.ReadmitOfAdmissionId, a.Status,
           (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = a.CreatedBy) AS UserName, ROW_NUMBER() OVER (ORDER BY a.AdmissionAt, a.AdmissionId) AS Rn
      INTO #R
      FROM dbo.IpdAdmission a JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = a.DepartmentId
      LEFT JOIN dbo.DoctorMaster ad ON ad.DoctorId = a.AdmittingDoctorId LEFT JOIN dbo.DoctorMaster cd ON cd.DoctorId = a.ConsultantDoctorId LEFT JOIN dbo.DoctorMaster rd ON rd.DoctorId = a.ReferralDoctorId
      OUTER APPLY (SELECT TOP 1 m.WardId, m.BedId FROM dbo.IpdBedMovement m WHERE m.AdmissionId = a.AdmissionId ORDER BY m.FromAt, m.MovementId) fm
      LEFT JOIN dbo.WardMaster fw ON fw.WardId = fm.WardId LEFT JOIN dbo.BedMaster fb ON fb.BedId = fm.BedId
     WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId) AND a.AdmissionAt >= @s AND a.AdmissionAt < @e AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND (@WardId IS NULL OR fm.WardId = @WardId) AND (@ReferrerId IS NULL OR a.ReferralDoctorId = @ReferrerId) AND (@UserId IS NULL OR a.CreatedBy = @UserId)
       AND (@Search IS NULL OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like)
       AND (CASE WHEN @Option = 'CANCELLED' THEN CASE WHEN a.Status = 'CANCELLED' THEN 1 ELSE 0 END
                 WHEN @Option = 'ALL' THEN 1
                 WHEN a.Status = 'CANCELLED' THEN 0
                 WHEN @Option IS NULL THEN 1
                 WHEN @Option LIKE 'T:%' THEN CASE WHEN a.AdmissionType = SUBSTRING(@Option, 3, 20) THEN 1 ELSE 0 END
                 WHEN @Option LIKE 'S:%' THEN CASE WHEN a.AdmissionSource = SUBSTRING(@Option, 3, 20) THEN 1 ELSE 0 END
                 WHEN @Option = 'MLC' THEN CASE WHEN a.IsMlc = 1 THEN 1 ELSE 0 END
                 WHEN @Option = 'READMIT' THEN CASE WHEN a.ReadmitOfAdmissionId IS NOT NULL THEN 1 ELSE 0 END
                 ELSE 1 END) = 1;
    SELECT COUNT(CASE WHEN Status <> 'CANCELLED' THEN 1 END) AS Admissions, COUNT(CASE WHEN AdmissionType = 'EMERGENCY' AND Status <> 'CANCELLED' THEN 1 END) AS Emergency,
           COUNT(CASE WHEN AdmissionType = 'ELECTIVE' AND Status <> 'CANCELLED' THEN 1 END) AS Elective, COUNT(CASE WHEN AdmissionType = 'DAYCARE' AND Status <> 'CANCELLED' THEN 1 END) AS Daycare,
           COUNT(CASE WHEN IsMlc = 1 AND Status <> 'CANCELLED' THEN 1 END) AS MlcCases, COUNT(CASE WHEN ReadmitOfAdmissionId IS NOT NULL AND Status <> 'CANCELLED' THEN 1 END) AS Readmissions FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows FROM #R;
END
GO

-- ── A2 Discharge Register: every gate pass of the period, type, LOS, bill, credit, discharge TAT (advice to gate pass) ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_DischargeRegister
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL, @WardId INT = NULL, @ReferrerId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(UPPER(@Option), ''); SET @Payer = NULLIF(UPPER(@Payer), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @s DATETIME = CAST(@From AS DATETIME), @e DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT d.DischargeId, br.BranchCode, d.GatePassNo, d.GatePassAt, a.AdmissionId, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, CONCAT(dbo.fn_Ipd_AgeText(p.DateOfBirth, CAST(a.AdmissionAt AS DATE)), N' / ', LEFT(p.Gender, 1)) AS AgeSex, a.AdmissionAt,
           CASE WHEN DATEDIFF(DAY, a.AdmissionAt, d.GatePassAt) < 1 THEN 1 ELSE DATEDIFF(DAY, a.AdmissionAt, d.GatePassAt) END AS LosDays,
           d.DischargeType, CASE d.DischargeType WHEN 'NORMAL' THEN N'Normal' WHEN 'LAMA' THEN N'LAMA' WHEN 'DAMA' THEN N'DAMA' WHEN 'ABSCONDED' THEN N'Absconded' WHEN 'TRANSFER' THEN N'Transferred out' WHEN 'DEATH' THEN N'Death' ELSE d.DischargeType END AS DischargeTypeText,
           dep.DeptName AS DepartmentName, LTRIM(RTRIM(CONCAT(NULLIF(cd.NamePrefix, '') + ' ', cd.FullName))) AS ConsultantName, a.PayerType, b.BillId, b.BillNo, CAST(b.Net AS DECIMAL(18,2)) AS BillAmount,
           CAST(CASE WHEN d.IsCreditDischarge = 1 THEN N'Credit' ELSE N'' END AS NVARCHAR(10)) AS Credit, CAST(CASE WHEN d.IsCreditDischarge = 1 THEN d.CreditAmount END AS DECIMAL(18,2)) AS CreditAmount,
           d.AdvisedAt, CASE WHEN d.AdvisedAt IS NOT NULL AND d.GatePassAt >= d.AdvisedAt THEN DATEDIFF(MINUTE, d.AdvisedAt, d.GatePassAt) END AS TatMinutes,
           CAST(CASE WHEN d.AdvisedAt IS NULL THEN N'No advice' WHEN DATEDIFF(MINUTE, d.AdvisedAt, d.GatePassAt) > ISNULL(s.IpdDischargeTatTargetMinutes, 180) THEN N'Over target' ELSE N'Within target' END AS NVARCHAR(20)) AS TatStatus,
           ISNULL(s.IpdDischargeTatTargetMinutes, 180) AS TatTarget, d.TransferTo, LTRIM(RTRIM(CONCAT(d.HandedOverTo, N' ' + NULLIF(N'(' + d.HandedOverRelation + N')', N'()')))) AS HandedOverTo,
           (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = d.GatePassBy) AS UserName, ROW_NUMBER() OVER (ORDER BY d.GatePassAt, d.DischargeId) AS Rn
      INTO #R
      FROM dbo.IpdDischarge d JOIN dbo.IpdAdmission a ON a.AdmissionId = d.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = a.DepartmentId LEFT JOIN dbo.DoctorMaster cd ON cd.DoctorId = a.ConsultantDoctorId
      LEFT JOIN dbo.IpdBill b ON b.BillId = a.BillId AND b.Status = 'FINAL'
      OUTER APPLY (SELECT TOP 1 h.IpdDischargeTatTargetMinutes FROM dbo.HospitalSettings h WHERE h.BranchID = a.BranchId ORDER BY h.Id DESC) s
     WHERE d.Status = 'DISCHARGED' AND d.CompanyId = @CompanyId AND (@BranchId IS NULL OR d.BranchId = @BranchId) AND d.GatePassAt >= @s AND d.GatePassAt < @e
       AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId) AND (@Search IS NULL OR a.IpNo LIKE @like OR d.GatePassNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like)
       AND (@Option IS NULL OR d.DischargeType = @Option OR (@Option = 'CREDIT' AND d.IsCreditDischarge = 1)
            OR (@Option = 'OVERTAT' AND DATEDIFF(MINUTE, d.AdvisedAt, d.GatePassAt) > ISNULL(s.IpdDischargeTatTargetMinutes, 180)));
    SELECT COUNT(*) AS Discharges, COUNT(CASE WHEN DischargeType = 'NORMAL' THEN 1 END) AS Normal, COUNT(CASE WHEN DischargeType IN ('LAMA', 'DAMA', 'ABSCONDED') THEN 1 END) AS AgainstAdvice,
           COUNT(CASE WHEN DischargeType = 'DEATH' THEN 1 END) AS Deaths, COUNT(CASE WHEN Credit = N'Credit' THEN 1 END) AS CreditDischarges,
           AVG(TatMinutes) AS AvgTat, CAST(ROUND(ISNULL(AVG(CAST(LosDays AS DECIMAL(9,2))), 0), 1) AS DECIMAL(9,1)) AS Alos FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(LosDays) AS LosDays, SUM(BillAmount) AS BillAmount, SUM(CreditAmount) AS CreditAmount FROM #R;
END
GO

-- ── A3 Daily Census (midnight): per day and ward / department / bed category, opening + in - out = closing; occupancy ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_DailyCensus
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL, @WardId INT = NULL, @ReferrerId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(UPPER(@Option), ''); SET @Payer = NULLIF(UPPER(@Payer), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @s DATETIME = CAST(@From AS DATETIME), @e DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    DECLARE @today DATE = CAST(@now AS DATE), @grp VARCHAR(10) = CASE WHEN @Option IN ('DEPT', 'CATEGORY', 'HOSPITAL') THEN @Option ELSE 'WARD' END;
    IF @To > @today SET @To = @today;
    IF @From > @To SET @From = @To;
    CREATE TABLE #Census (D DATE NOT NULL, K INT NULL, Beds INT NOT NULL DEFAULT 0, Opening INT NOT NULL DEFAULT 0, Admitted INT NOT NULL DEFAULT 0, TransIn INT NOT NULL DEFAULT 0,
                          TransOut INT NOT NULL DEFAULT 0, Discharged INT NOT NULL DEFAULT 0, Died INT NOT NULL DEFAULT 0, Closing INT NOT NULL DEFAULT 0, LosDays INT NOT NULL DEFAULT 0);
    EXEC dbo.usp_IpdRpt__Census @CompanyId = @CompanyId, @BranchId = @BranchId, @From = @From, @To = @To, @Grp = @grp, @WardId = @WardId, @DepartmentId = @DepartmentId;
    SELECT c.D AS CensusDate, c.K, CASE WHEN @grp = 'HOSPITAL' THEN N'Whole hospital' WHEN c.K IS NULL THEN N'(not set)'
                WHEN @grp = 'DEPT' THEN (SELECT DeptName FROM dbo.DepartmentMaster WHERE DeptId = c.K)
                WHEN @grp = 'CATEGORY' THEN (SELECT CategoryName FROM dbo.BedCategoryMaster WHERE BedCategoryId = c.K)
                WHEN @grp = 'DOCTOR' THEN (SELECT LTRIM(RTRIM(CONCAT(NULLIF(d.NamePrefix, '') + ' ', d.FullName))) FROM dbo.DoctorMaster d WHERE d.DoctorId = c.K)
                ELSE (SELECT WardName FROM dbo.WardMaster WHERE WardId = c.K) END AS GroupName,
           c.Beds, c.Opening, c.Admitted, c.TransIn, c.TransOut, c.Discharged, c.Died, c.Closing,
           CAST(CASE WHEN c.Beds > 0 THEN ROUND(c.Closing * 100.0 / c.Beds, 1) END AS DECIMAL(9,1)) AS OccupancyPct
      INTO #X FROM #Census c;
    SELECT x.*, ROW_NUMBER() OVER (ORDER BY x.CensusDate DESC, x.GroupName) AS Rn INTO #R FROM #X x;
    SELECT ISNULL(SUM(Admitted), 0) AS Admitted, ISNULL(SUM(Discharged), 0) AS Discharged, ISNULL(SUM(Died), 0) AS Died, ISNULL(SUM(Closing), 0) AS PatientDays,
           ISNULL(SUM(CASE WHEN CensusDate = @To THEN Closing END), 0) AS InHouse,
           CAST(CASE WHEN SUM(Beds) > 0 THEN ROUND(SUM(Closing) * 100.0 / SUM(Beds), 1) ELSE 0 END AS DECIMAL(9,1)) AS OccupancyPct FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(Admitted) AS Admitted, SUM(TransIn) AS TransIn, SUM(TransOut) AS TransOut, SUM(Discharged) AS Discharged, SUM(Died) AS Died FROM #R;
END
GO

-- ── A4 Bed Occupancy & Turnover: occupancy %, ALOS, bed turnover rate, turnover interval by ward / bed category / department / month ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_BedOccupancy
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL, @WardId INT = NULL, @ReferrerId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(UPPER(@Option), ''); SET @Payer = NULLIF(UPPER(@Payer), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @s DATETIME = CAST(@From AS DATETIME), @e DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    DECLARE @today DATE = CAST(@now AS DATE), @grp VARCHAR(10) = CASE WHEN @Option IN ('DEPT', 'CATEGORY', 'HOSPITAL') THEN @Option WHEN @Option = 'MONTH' THEN 'HOSPITAL' ELSE 'WARD' END;
    IF @To > @today SET @To = @today;
    IF @From > @To SET @From = @To;
    CREATE TABLE #Census (D DATE NOT NULL, K INT NULL, Beds INT NOT NULL DEFAULT 0, Opening INT NOT NULL DEFAULT 0, Admitted INT NOT NULL DEFAULT 0, TransIn INT NOT NULL DEFAULT 0,
                          TransOut INT NOT NULL DEFAULT 0, Discharged INT NOT NULL DEFAULT 0, Died INT NOT NULL DEFAULT 0, Closing INT NOT NULL DEFAULT 0, LosDays INT NOT NULL DEFAULT 0);
    EXEC dbo.usp_IpdRpt__Census @CompanyId = @CompanyId, @BranchId = @BranchId, @From = @From, @To = @To, @Grp = @grp, @WardId = @WardId, @DepartmentId = @DepartmentId;
    SELECT CASE WHEN @Option = 'MONTH' THEN DATEFROMPARTS(YEAR(c.D), MONTH(c.D), 1) END AS PeriodDate, c.K,
           COUNT(DISTINCT c.D) AS Days, SUM(c.Beds) AS BedDays, SUM(c.Closing) AS PatientDays, SUM(c.Admitted) AS Admissions,
           SUM(c.Discharged + c.Died) AS Discharges, SUM(c.Died) AS Deaths, SUM(c.LosDays) AS LosDays
      INTO #G FROM #Census c GROUP BY CASE WHEN @Option = 'MONTH' THEN DATEFROMPARTS(YEAR(c.D), MONTH(c.D), 1) END, c.K;
    SELECT g.*, CASE WHEN @Option = 'MONTH' THEN FORMAT(g.PeriodDate, 'MMM yyyy') ELSE N'Whole period' END AS PeriodLabel, CASE WHEN @grp = 'HOSPITAL' THEN N'Whole hospital' WHEN g.K IS NULL THEN N'(not set)'
                WHEN @grp = 'DEPT' THEN (SELECT DeptName FROM dbo.DepartmentMaster WHERE DeptId = g.K)
                WHEN @grp = 'CATEGORY' THEN (SELECT CategoryName FROM dbo.BedCategoryMaster WHERE BedCategoryId = g.K)
                WHEN @grp = 'DOCTOR' THEN (SELECT LTRIM(RTRIM(CONCAT(NULLIF(d.NamePrefix, '') + ' ', d.FullName))) FROM dbo.DoctorMaster d WHERE d.DoctorId = g.K)
                ELSE (SELECT WardName FROM dbo.WardMaster WHERE WardId = g.K) END AS GroupName,
           CAST(ROUND(g.BedDays * 1.0 / NULLIF(g.Days, 0), 1) AS DECIMAL(9,1)) AS Beds,
           CAST(CASE WHEN g.BedDays > 0 THEN ROUND(g.PatientDays * 100.0 / g.BedDays, 1) END AS DECIMAL(9,1)) AS OccupancyPct,
           CAST(CASE WHEN g.Discharges > 0 THEN ROUND(g.LosDays * 1.0 / g.Discharges, 1) END AS DECIMAL(9,1)) AS Alos,
           CAST(CASE WHEN g.BedDays > 0 THEN ROUND(g.Discharges / (g.BedDays * 1.0 / g.Days), 2) END AS DECIMAL(9,2)) AS Btr,
           CAST(CASE WHEN g.Discharges > 0 THEN ROUND((g.BedDays - g.PatientDays) * 1.0 / g.Discharges, 1) END AS DECIMAL(9,1)) AS Ti,
           ROW_NUMBER() OVER (ORDER BY g.PeriodDate, g.K) AS Rn
      INTO #R FROM #G g;
    DECLARE @days INT = DATEDIFF(DAY, @From, @To) + 1;
    SELECT CAST(CASE WHEN SUM(BedDays) > 0 THEN ROUND(SUM(PatientDays) * 100.0 / SUM(BedDays), 1) ELSE 0 END AS DECIMAL(9,1)) AS OccupancyPct,
           CAST(CASE WHEN SUM(Discharges) > 0 THEN ROUND(SUM(LosDays) * 1.0 / SUM(Discharges), 1) ELSE 0 END AS DECIMAL(9,1)) AS Alos,
           CAST(CASE WHEN SUM(BedDays) > 0 THEN ROUND(SUM(Discharges) / (SUM(BedDays) * 1.0 / @days), 2) ELSE 0 END AS DECIMAL(9,2)) AS Btr,
           CAST(CASE WHEN SUM(Discharges) > 0 THEN ROUND((SUM(BedDays) - SUM(PatientDays)) * 1.0 / SUM(Discharges), 1) ELSE 0 END AS DECIMAL(9,1)) AS Ti,
           ISNULL(SUM(PatientDays), 0) AS PatientDays, ISNULL(SUM(Discharges), 0) AS Discharges FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(BedDays) AS BedDays, SUM(PatientDays) AS PatientDays, SUM(Admissions) AS Admissions, SUM(Discharges) AS Discharges, SUM(Deaths) AS Deaths,
           CAST(CASE WHEN SUM(BedDays) > 0 THEN ROUND(SUM(PatientDays) * 100.0 / SUM(BedDays), 1) END AS DECIMAL(9,1)) AS OccupancyPct,
           CAST(CASE WHEN SUM(Discharges) > 0 THEN ROUND(SUM(LosDays) * 1.0 / SUM(Discharges), 1) END AS DECIMAL(9,1)) AS Alos,
           CAST(CASE WHEN SUM(BedDays) > 0 THEN ROUND(SUM(Discharges) / (SUM(BedDays) * 1.0 / @days), 2) END AS DECIMAL(9,2)) AS Btr,
           CAST(CASE WHEN SUM(Discharges) > 0 THEN ROUND((SUM(BedDays) - SUM(PatientDays)) * 1.0 / SUM(Discharges), 1) END AS DECIMAL(9,1)) AS Ti FROM #R;
END
GO

-- ── A5 Current Inpatients (as on now): bed, day, consultant, payer, running bill, advance held, balance, alerts, expected discharge ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_CurrentInpatients
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL, @WardId INT = NULL, @ReferrerId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(UPPER(@Option), ''); SET @Payer = NULLIF(UPPER(@Payer), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @s DATETIME = CAST(@From AS DATETIME), @e DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT a.AdmissionId INTO #A FROM dbo.IpdAdmission a JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
      LEFT JOIN dbo.BedMaster bm ON bm.BedId = a.CurrentBedId
     WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId) AND a.IsOpen = 1 AND a.Status <> 'CANCELLED' AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId) AND (@WardId IS NULL OR bm.WardId = @WardId) AND (@Search IS NULL OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like);
    SELECT a.AdmissionId, br.BranchCode, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, CONCAT(dbo.fn_Ipd_AgeText(p.DateOfBirth, CAST(a.AdmissionAt AS DATE)), N' / ', LEFT(p.Gender, 1)) AS AgeSex, w.WardName, bm.BedNumber,
           CAST(CASE WHEN bm.IsICU = 1 THEN N'ICU' ELSE N'' END AS NVARCHAR(5)) AS Icu, dep.DeptName AS DepartmentName, LTRIM(RTRIM(CONCAT(NULLIF(cd.NamePrefix, '') + ' ', cd.FullName))) AS ConsultantName, a.PayerType, a.AdmissionAt,
           DATEDIFF(DAY, a.AdmissionAt, @now) + 1 AS DayCount, a.ExpectedDischargeAt,
           CASE a.Status WHEN 'ADMITTED' THEN N'Admitted' WHEN 'DISCHARGE_ADVISED' THEN N'Discharge advised' WHEN 'BILL_FINAL' THEN N'Final bill made' ELSE a.Status END AS StatusText, a.Status,
           CAST(ISNULL(b.Net, lt.Net) AS DECIMAL(18,2)) AS BillSoFar, mo.NetAdvance AS AdvanceHeld,
           CAST(CASE WHEN b.BillId IS NOT NULL THEN ISNULL(sc.Due, 0) ELSE lt.Net - ps.PayerShare - mo.NetAdvance END AS DECIMAL(18,2)) AS Balance,
           CAST(CONCAT(CASE WHEN a.PayerType = 'CASH' AND b.BillId IS NULL AND (lt.Net > mo.NetAdvance OR (mo.NetAdvance > 0 AND lt.Net >= mo.NetAdvance * ISNULL(s.IpdDepositAlertPercent, 80) / 100.0)) THEN N'Collect deposit ' ELSE N'' END,
                       CASE WHEN a.ExpectedDischargeAt IS NOT NULL AND a.ExpectedDischargeAt < @now AND a.Status = 'ADMITTED' THEN N'Past expected discharge ' ELSE N'' END,
                       CASE WHEN a.IsMlc = 1 THEN N'MLC ' ELSE N'' END, CASE WHEN a.IsolationType IS NOT NULL THEN N'Isolation ' ELSE N'' END) AS NVARCHAR(120)) AS Alerts,
           a.IsMlc, ROW_NUMBER() OVER (ORDER BY w.WardName, bm.BedNumber, a.AdmissionId) AS Rn
      INTO #X
      FROM #A t JOIN dbo.IpdAdmission a ON a.AdmissionId = t.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      LEFT JOIN dbo.BedMaster bm ON bm.BedId = a.CurrentBedId LEFT JOIN dbo.WardMaster w ON w.WardId = bm.WardId
      LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = a.DepartmentId LEFT JOIN dbo.DoctorMaster cd ON cd.DoctorId = a.ConsultantDoctorId
      OUTER APPLY (SELECT TOP 1 h.IpdDepositAlertPercent FROM dbo.HospitalSettings h WHERE h.BranchID = a.BranchId ORDER BY h.Id DESC) s
      LEFT JOIN dbo.IpdBill b ON b.BillId = a.BillId AND b.Status = 'FINAL'
      OUTER APPLY (SELECT Net FROM dbo.fn_Ipd_LiveTotal(a.AdmissionId, @now)) lt
      OUTER APPLY (SELECT PayerShare FROM dbo.fn_Ipd_PayerShare(a.AdmissionId, lt.Net)) ps
      CROSS APPLY dbo.fn_Ipd_Money(a.AdmissionId) mo
      OUTER APPLY (SELECT Due FROM dbo.fn_Ipd_SettleCalc(a.AdmissionId, NULL, 0, 0) WHERE b.BillId IS NOT NULL) sc;
    SELECT x.* INTO #R FROM #X x
     WHERE @Option IS NULL OR (@Option = 'ADVISED' AND x.Status IN ('DISCHARGE_ADVISED', 'BILL_FINAL')) OR (@Option = 'OVERSTAY' AND x.Alerts LIKE N'%Past expected discharge%')
        OR (@Option = 'DEPOSIT' AND x.Alerts LIKE N'%Collect deposit%') OR (@Option = 'ICU' AND x.Icu = N'ICU') OR (@Option = 'MLC' AND x.IsMlc = 1);
    SELECT COUNT(*) AS Patients, COUNT(CASE WHEN Status IN ('DISCHARGE_ADVISED', 'BILL_FINAL') THEN 1 END) AS Advised, COUNT(CASE WHEN Icu = N'ICU' THEN 1 END) AS InIcu,
           ISNULL(SUM(BillSoFar), 0) AS BillSoFar, ISNULL(SUM(AdvanceHeld), 0) AS AdvanceHeld, COUNT(CASE WHEN Alerts LIKE N'%Collect deposit%' THEN 1 END) AS DepositAlerts FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(BillSoFar) AS BillSoFar, SUM(AdvanceHeld) AS AdvanceHeld, SUM(Balance) AS Balance FROM #R;
END
GO

-- ── A6 Transfer Register: bed / ward transfers, bed swaps, ICU in / out with reason, time and ordering doctor ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_TransferRegister
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL, @WardId INT = NULL, @ReferrerId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(UPPER(@Option), ''); SET @Payer = NULLIF(UPPER(@Payer), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @s DATETIME = CAST(@From AS DATETIME), @e DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT m.MovementId, br.BranchCode, m.FromAt AS TransferAt, a.AdmissionId, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, m.MoveType,
           CASE m.MoveType WHEN 'TRANSFER' THEN N'Ward / bed transfer' WHEN 'ICU_IN' THEN N'Shifted to ICU' WHEN 'ICU_OUT' THEN N'Shifted out of ICU' WHEN 'SWAP' THEN N'Bed swap' ELSE m.MoveType END AS MoveTypeText,
           pw.WardName AS FromWard, pb.BedNumber AS FromBed, tw.WardName AS ToWard, tb.BedNumber AS ToBed, pc.CategoryName AS FromCategory, tc.CategoryName AS ToCategory,
           m.Reason, LTRIM(RTRIM(CONCAT(NULLIF(od.NamePrefix, '') + ' ', od.FullName))) AS OrderedBy, dep.DeptName AS DepartmentName, (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = m.CreatedBy) AS UserName,
           ROW_NUMBER() OVER (ORDER BY m.FromAt, m.MovementId) AS Rn
      INTO #R
      FROM dbo.fn_IpdRpt_Moves(@CompanyId, @BranchId, @s, @e) m
      JOIN dbo.IpdAdmission a ON a.AdmissionId = m.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      LEFT JOIN dbo.WardMaster pw ON pw.WardId = m.PrevWardId LEFT JOIN dbo.BedMaster pb ON pb.BedId = m.PrevBedId
      LEFT JOIN dbo.WardMaster tw ON tw.WardId = m.WardId LEFT JOIN dbo.BedMaster tb ON tb.BedId = m.BedId
      LEFT JOIN dbo.BedCategoryMaster pc ON pc.BedCategoryId = m.PrevCategoryId LEFT JOIN dbo.BedCategoryMaster tc ON tc.BedCategoryId = m.BedCategoryId
      LEFT JOIN dbo.DoctorMaster od ON od.DoctorId = m.OrderedByDoctorId LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = a.DepartmentId
     WHERE m.MoveType <> 'ADMIT' AND m.FromAt >= @s AND m.FromAt < @e AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND (@WardId IS NULL OR m.WardId = @WardId OR m.PrevWardId = @WardId) AND (@UserId IS NULL OR m.CreatedBy = @UserId) AND (@Option IS NULL OR m.MoveType = @Option) AND (@Search IS NULL OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like);
    SELECT COUNT(*) AS Transfers, COUNT(CASE WHEN MoveType = 'TRANSFER' THEN 1 END) AS WardTransfers, COUNT(CASE WHEN MoveType = 'ICU_IN' THEN 1 END) AS IcuIn,
           COUNT(CASE WHEN MoveType = 'ICU_OUT' THEN 1 END) AS IcuOut, COUNT(CASE WHEN MoveType = 'SWAP' THEN 1 END) AS Swaps FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows FROM #R;
END
GO

-- ── A7 Readmission Register: admissions within N days (branch setting, 30) of a discharge of the same patient ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_ReadmissionRegister
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL, @WardId INT = NULL, @ReferrerId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(UPPER(@Option), ''); SET @Payer = NULLIF(UPPER(@Payer), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @s DATETIME = CAST(@From AS DATETIME), @e DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    DECLARE @days INT = TRY_CAST(@Option AS INT);
    SELECT a.AdmissionId, a.BranchId, a.PatientId, a.AdmissionAt INTO #A FROM dbo.IpdAdmission a JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
     WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId) AND a.Status <> 'CANCELLED' AND a.AdmissionAt >= @s AND a.AdmissionAt < @e AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId);
    SELECT a.AdmissionId, br.BranchCode, a.IpNo, a.AdmissionAt, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, CONCAT(dbo.fn_Ipd_AgeText(p.DateOfBirth, CAST(a.AdmissionAt AS DATE)), N' / ', LEFT(p.Gender, 1)) AS AgeSex, dep.DeptName AS DepartmentName, LTRIM(RTRIM(CONCAT(NULLIF(cd.NamePrefix, '') + ' ', cd.FullName))) AS ConsultantName,
           a.ProvisionalDiagnosis AS Diagnosis, pv.AdmissionId AS PrevAdmissionId, pv.IpNo AS PrevIpNo, pv.DischargeAt AS PrevDischargeAt,
           DATEDIFF(DAY, pv.DischargeAt, a.AdmissionAt) AS GapDays, ISNULL(@days, gs.ReadmitDays) AS WithinDays,
           CASE pd.DischargeType WHEN 'NORMAL' THEN N'Normal' WHEN 'LAMA' THEN N'LAMA' WHEN 'DAMA' THEN N'DAMA' WHEN 'ABSCONDED' THEN N'Absconded' WHEN 'TRANSFER' THEN N'Transferred out' ELSE pd.DischargeType END AS PrevDischargeType,
           COALESCE(NULLIF(ds.Diagnoses, N''), pv.ProvisionalDiagnosis) AS PrevDiagnosis, pdep.DeptName AS PrevDepartment,
           ROW_NUMBER() OVER (ORDER BY a.AdmissionAt, a.AdmissionId) AS Rn
      INTO #R
      FROM #A t JOIN dbo.IpdAdmission a ON a.AdmissionId = t.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = a.DepartmentId LEFT JOIN dbo.DoctorMaster cd ON cd.DoctorId = a.ConsultantDoctorId
      CROSS APPLY dbo.fn_Ipd_GapSettings(a.BranchId) gs
      CROSS APPLY (SELECT TOP 1 x.AdmissionId, x.IpNo, x.DischargeAt, x.ProvisionalDiagnosis, x.DepartmentId FROM dbo.IpdAdmission x
                    WHERE x.PatientId = a.PatientId AND x.CompanyId = a.CompanyId AND x.AdmissionId <> a.AdmissionId AND x.Status <> 'CANCELLED'
                      AND x.DischargeAt IS NOT NULL AND x.DischargeAt <= a.AdmissionAt ORDER BY x.DischargeAt DESC) pv
      LEFT JOIN dbo.DepartmentMaster pdep ON pdep.DeptId = pv.DepartmentId
      OUTER APPLY (SELECT TOP 1 d.DischargeType FROM dbo.IpdDischarge d WHERE d.AdmissionId = pv.AdmissionId AND d.Status = 'DISCHARGED' ORDER BY d.DischargeId DESC) pd
      OUTER APPLY (SELECT TOP 1 s.Diagnoses FROM dbo.IpdDischargeSummary s WHERE s.AdmissionId = pv.AdmissionId ORDER BY s.Version DESC, s.SummaryId DESC) ds
     WHERE DATEDIFF(DAY, pv.DischargeAt, a.AdmissionAt) <= ISNULL(@days, gs.ReadmitDays) AND (@Search IS NULL OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like);
    DECLARE @all INT = (SELECT COUNT(*) FROM #A);
    SELECT @all AS Admissions, COUNT(*) AS Readmissions, CAST(CASE WHEN @all > 0 THEN ROUND(COUNT(*) * 100.0 / @all, 1) ELSE 0 END AS DECIMAL(9,1)) AS RatePct,
           COUNT(CASE WHEN GapDays <= 7 THEN 1 END) AS Within7 FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows FROM #R;
END
GO

-- ── A8 LAMA / DAMA & Absconded Register: leaving against advice with reason, risks explained, explaining doctor, witness ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_LamaRegister
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL, @WardId INT = NULL, @ReferrerId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(UPPER(@Option), ''); SET @Payer = NULLIF(UPPER(@Payer), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @s DATETIME = CAST(@From AS DATETIME), @e DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT d.DischargeId, br.BranchCode, d.GatePassAt, a.AdmissionId, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, CONCAT(dbo.fn_Ipd_AgeText(p.DateOfBirth, CAST(a.AdmissionAt AS DATE)), N' / ', LEFT(p.Gender, 1)) AS AgeSex, a.AdmissionAt,
           CASE WHEN DATEDIFF(DAY, a.AdmissionAt, d.GatePassAt) < 1 THEN 1 ELSE DATEDIFF(DAY, a.AdmissionAt, d.GatePassAt) END AS LosDays,
           d.DischargeType, CASE d.DischargeType WHEN 'ABSCONDED' THEN N'Absconded' ELSE d.DischargeType END AS DischargeTypeText,
           dep.DeptName AS DepartmentName, LTRIM(RTRIM(CONCAT(NULLIF(cd.NamePrefix, '') + ' ', cd.FullName))) AS ConsultantName,
           COALESCE(NULLIF(l.Reason, N''), NULLIF(d.GatePassRemarks, N''), d.AdviceRemarks) AS Reason, l.RisksExplained, LTRIM(RTRIM(CONCAT(NULLIF(ed.NamePrefix, '') + ' ', ed.FullName))) AS ExplainedBy,
           LTRIM(RTRIM(CONCAT(l.SignedByName, N' ' + NULLIF(N'(' + l.SignedByRelation + N')', N'()')))) AS SignedBy, l.WitnessName,
           CAST(CASE WHEN d.DischargeType IN ('LAMA', 'DAMA') AND l.LamaId IS NULL THEN N'Form not recorded' ELSE N'' END AS NVARCHAR(30)) AS Gap,
           CAST(b.Net AS DECIMAL(18,2)) AS BillAmount, (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = d.GatePassBy) AS UserName, ROW_NUMBER() OVER (ORDER BY d.GatePassAt, d.DischargeId) AS Rn
      INTO #R
      FROM dbo.IpdDischarge d JOIN dbo.IpdAdmission a ON a.AdmissionId = d.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = a.DepartmentId LEFT JOIN dbo.DoctorMaster cd ON cd.DoctorId = a.ConsultantDoctorId
      LEFT JOIN dbo.IpdBill b ON b.BillId = a.BillId AND b.Status = 'FINAL'
      OUTER APPLY (SELECT TOP 1 * FROM dbo.IpdLamaRecord x WHERE x.AdmissionId = a.AdmissionId AND x.IsActive = 1 ORDER BY x.LamaId DESC) l
      LEFT JOIN dbo.DoctorMaster ed ON ed.DoctorId = l.ExplainedByDoctorId
     WHERE d.Status = 'DISCHARGED' AND d.DischargeType IN ('LAMA', 'DAMA', 'ABSCONDED') AND d.CompanyId = @CompanyId AND (@BranchId IS NULL OR d.BranchId = @BranchId)
       AND d.GatePassAt >= @s AND d.GatePassAt < @e AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId) AND (@Option IS NULL OR d.DischargeType = @Option) AND (@Search IS NULL OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like);
    DECLARE @dis INT = (SELECT COUNT(*) FROM dbo.IpdDischarge d JOIN dbo.IpdAdmission a ON a.AdmissionId = d.AdmissionId
                         WHERE d.Status = 'DISCHARGED' AND d.CompanyId = @CompanyId AND (@BranchId IS NULL OR d.BranchId = @BranchId) AND d.GatePassAt >= @s AND d.GatePassAt < @e AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId));
    SELECT COUNT(*) AS Total, COUNT(CASE WHEN DischargeType = 'LAMA' THEN 1 END) AS Lama, COUNT(CASE WHEN DischargeType = 'DAMA' THEN 1 END) AS Dama,
           COUNT(CASE WHEN DischargeType = 'ABSCONDED' THEN 1 END) AS Absconded,
           CAST(CASE WHEN @dis > 0 THEN ROUND(COUNT(*) * 100.0 / @dis, 1) ELSE 0 END AS DECIMAL(9,1)) AS PctOfDischarges FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(BillAmount) AS BillAmount FROM #R;
END
GO

-- ── A9 MLC Register: medico-legal admissions, MLC no., nature, police station, informed at, pending intimations ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_MlcRegister
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL, @WardId INT = NULL, @ReferrerId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(UPPER(@Option), ''); SET @Payer = NULLIF(UPPER(@Payer), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @s DATETIME = CAST(@From AS DATETIME), @e DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT a.AdmissionId, br.BranchCode, m.MlcNo, a.AdmissionAt, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, CONCAT(dbo.fn_Ipd_AgeText(p.DateOfBirth, CAST(a.AdmissionAt AS DATE)), N' / ', LEFT(p.Gender, 1)) AS AgeSex, m.Nature, m.IncidentAt, m.IncidentPlace,
           LTRIM(RTRIM(CONCAT(m.BroughtBy, N' ' + NULLIF(m.BroughtByPhone, N'')))) AS BroughtBy, m.PoliceStation, m.OfficerName, m.InformedAt,
           CASE a.Status WHEN 'ADMITTED' THEN N'Admitted' WHEN 'DISCHARGE_ADVISED' THEN N'Discharge advised' WHEN 'BILL_FINAL' THEN N'Final bill made' WHEN 'DISCHARGED' THEN N'Discharged' ELSE a.Status END AS StatusText,
           CAST(CASE WHEN dr.DeathId IS NOT NULL THEN N'Died' ELSE N'' END AS NVARCHAR(10)) AS Death,
           CAST(LTRIM(RTRIM(CONCAT(CASE WHEN m.AdmissionId IS NULL THEN N'MLC details not entered. ' WHEN m.InformedAt IS NULL THEN N'Police not informed. ' ELSE N'' END,
                                   CASE WHEN dr.DeathId IS NOT NULL AND ISNULL(dr.PoliceIntimated, 0) = 0 THEN N'Death not intimated to police.' ELSE N'' END))) AS NVARCHAR(120)) AS Pending,
           dep.DeptName AS DepartmentName, LTRIM(RTRIM(CONCAT(NULLIF(cd.NamePrefix, '') + ' ', cd.FullName))) AS ConsultantName, ROW_NUMBER() OVER (ORDER BY a.AdmissionAt, a.AdmissionId) AS Rn
      INTO #X
      FROM dbo.IpdAdmission a JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      LEFT JOIN dbo.IpdMlc m ON m.AdmissionId = a.AdmissionId
      LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = a.DepartmentId LEFT JOIN dbo.DoctorMaster cd ON cd.DoctorId = a.ConsultantDoctorId
      OUTER APPLY (SELECT TOP 1 x.DeathId, x.PoliceIntimated FROM dbo.IpdDeathRecord x WHERE x.AdmissionId = a.AdmissionId AND x.IsActive = 1 ORDER BY x.DeathId DESC) dr
     WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId) AND a.Status <> 'CANCELLED' AND (a.IsMlc = 1 OR m.AdmissionId IS NOT NULL) AND a.AdmissionAt >= @s AND a.AdmissionAt < @e AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND ((@Search IS NULL OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like) OR m.MlcNo LIKE @like OR m.PoliceStation LIKE @like);
    SELECT * INTO #R FROM #X WHERE @Option IS NULL OR (@Option = 'PENDING' AND Pending <> N'');
    SELECT COUNT(*) AS Cases, COUNT(InformedAt) AS Informed, COUNT(CASE WHEN Pending <> N'' THEN 1 END) AS PendingCount, COUNT(CASE WHEN Death = N'Died' THEN 1 END) AS Deaths FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows FROM #R;
END
GO

-- ── A10 Death Register: deaths with cause (MCCD parts), manner, within / after 48 h of admission, police, body handed over; death rates ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_DeathRegister
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL, @WardId INT = NULL, @ReferrerId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(UPPER(@Option), ''); SET @Payer = NULLIF(UPPER(@Payer), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @s DATETIME = CAST(@From AS DATETIME), @e DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT r.DeathId, br.BranchCode, r.DeathRegNo, r.DeathAt, a.AdmissionId, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, CONCAT(dbo.fn_Ipd_AgeText(p.DateOfBirth, CAST(a.AdmissionAt AS DATE)), N' / ', LEFT(p.Gender, 1)) AS AgeSex, a.AdmissionAt,
           DATEDIFF(HOUR, a.AdmissionAt, r.DeathAt) AS HoursAfterAdmission,
           CAST(CASE WHEN DATEDIFF(MINUTE, a.AdmissionAt, r.DeathAt) < 48 * 60 THEN N'Within 48 h' ELSE N'After 48 h' END AS NVARCHAR(15)) AS Within48,
           dep.DeptName AS DepartmentName, LTRIM(RTRIM(CONCAT(NULLIF(cd.NamePrefix, '') + ' ', cd.FullName))) AS ConsultantName,
           r.CauseImmediate, r.CauseAntecedent, LTRIM(RTRIM(CONCAT(r.CauseUnderlying, N' ' + NULLIF(N'[' + r.UnderlyingIcd + N']', N'[]')))) AS CauseUnderlying, r.OtherConditions,
           CASE r.MannerOfDeath WHEN 'NATURAL' THEN N'Natural' WHEN 'ACCIDENT' THEN N'Accident' WHEN 'SUICIDE' THEN N'Suicide' WHEN 'HOMICIDE' THEN N'Homicide' WHEN 'PENDING' THEN N'Pending investigation' ELSE r.MannerOfDeath END AS Manner,
           N'Form ' + r.FormType AS FormType, CAST(CASE WHEN a.IsMlc = 1 THEN N'MLC' ELSE N'' END AS NVARCHAR(5)) AS Mlc,
           CAST(CASE WHEN r.PoliceIntimated = 1 THEN N'Yes' + ISNULL(N', ' + r.PoliceStation, N'') ELSE N'No' END AS NVARCHAR(120)) AS Police,
           CAST(CASE WHEN r.PostMortem = 1 THEN N'Yes' ELSE N'No' END AS NVARCHAR(5)) AS PostMortem, LTRIM(RTRIM(CONCAT(NULLIF(ce.NamePrefix, '') + ' ', ce.FullName))) AS CertifiedBy,
           LTRIM(RTRIM(CONCAT(r.BodyHandedTo, N' ' + NULLIF(N'(' + r.BodyHandedRelation + N')', N'()')))) AS BodyHandedTo, r.BodyHandedAt,
           ROW_NUMBER() OVER (ORDER BY r.DeathAt, r.DeathId) AS Rn
      INTO #R
      FROM dbo.IpdDeathRecord r JOIN dbo.IpdAdmission a ON a.AdmissionId = r.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = a.DepartmentId LEFT JOIN dbo.DoctorMaster cd ON cd.DoctorId = a.ConsultantDoctorId
      LEFT JOIN dbo.DoctorMaster ce ON ce.DoctorId = r.CertifiedByDoctorId
     WHERE r.IsActive = 1 AND r.CompanyId = @CompanyId AND (@BranchId IS NULL OR r.BranchId = @BranchId) AND r.DeathAt >= @s AND r.DeathAt < @e AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND (@Option IS NULL OR (@Option = 'W48' AND DATEDIFF(MINUTE, a.AdmissionAt, r.DeathAt) < 48 * 60) OR (@Option = 'A48' AND DATEDIFF(MINUTE, a.AdmissionAt, r.DeathAt) >= 48 * 60)
            OR (@Option = 'MLC' AND (a.IsMlc = 1 OR r.MannerOfDeath <> 'NATURAL')))
       AND ((@Search IS NULL OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like) OR r.DeathRegNo LIKE @like);
    -- rates: discharges of the period (gate passes, deaths included)
    DECLARE @dis INT = (SELECT COUNT(*) FROM dbo.IpdDischarge d JOIN dbo.IpdAdmission a ON a.AdmissionId = d.AdmissionId
                         WHERE d.Status = 'DISCHARGED' AND d.CompanyId = @CompanyId AND (@BranchId IS NULL OR d.BranchId = @BranchId) AND d.GatePassAt >= @s AND d.GatePassAt < @e AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId));
    DECLARE @w48 INT = (SELECT COUNT(*) FROM #R WHERE Within48 = N'Within 48 h'), @n INT = (SELECT COUNT(*) FROM #R);
    SELECT @n AS Deaths, @w48 AS Within48, @n - @w48 AS After48, @dis AS Discharges,
           CAST(CASE WHEN @dis > 0 THEN ROUND(@n * 100.0 / @dis, 2) ELSE 0 END AS DECIMAL(9,2)) AS GrossRate,
           CAST(CASE WHEN @dis - @w48 > 0 THEN ROUND((@n - @w48) * 100.0 / (@dis - @w48), 2) ELSE 0 END AS DECIMAL(9,2)) AS NetRate;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows FROM #R;
END
GO

-- ── A11 Referral Register: admissions of the period by referring doctor, with the bills (final, else running) and collections ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_ReferralRegister
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL, @WardId INT = NULL, @ReferrerId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(UPPER(@Option), ''); SET @Payer = NULLIF(UPPER(@Payer), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @s DATETIME = CAST(@From AS DATETIME), @e DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT a.AdmissionId, a.ReferralDoctorId, a.Status, a.IsOpen, a.BillId INTO #A FROM dbo.IpdAdmission a
     WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId) AND a.Status <> 'CANCELLED' AND a.AdmissionAt >= @s AND a.AdmissionAt < @e AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND (@ReferrerId IS NULL OR a.ReferralDoctorId = @ReferrerId) AND (@Option = 'ALL' OR a.ReferralDoctorId IS NOT NULL);
    SELECT t.AdmissionId, t.ReferralDoctorId,
           CASE WHEN t.Status = 'DISCHARGED' THEN 1 ELSE 0 END AS Discharged,
           CAST(ISNULL(b.Net, 0) AS DECIMAL(18,2)) AS Billed, CAST(CASE WHEN b.BillId IS NULL AND t.IsOpen = 1 THEN ISNULL(lt.Net, 0) ELSE 0 END AS DECIMAL(18,2)) AS Running,
           CAST(ISNULL(col.Amount, 0) AS DECIMAL(18,2)) AS Collected
      INTO #P
      FROM #A t
      LEFT JOIN dbo.IpdBill b ON b.BillId = t.BillId AND b.Status = 'FINAL'
      OUTER APPLY (SELECT Net FROM dbo.fn_Ipd_LiveTotal(t.AdmissionId, @now) WHERE t.IsOpen = 1 AND b.BillId IS NULL) lt
      OUTER APPLY (SELECT SUM(c.Amount) AS Amount FROM dbo.fn_IpdRpt_Collections(@CompanyId, @BranchId, '19000101', '99991231') c WHERE c.AdmissionId = t.AdmissionId) col;
    SELECT x.*, CASE WHEN x.ReferralDoctorId IS NULL THEN N'No referral (self / direct)' ELSE (SELECT LTRIM(RTRIM(CONCAT(NULLIF(d.NamePrefix, '') + ' ', d.FullName))) FROM dbo.DoctorMaster d WHERE d.DoctorId = x.ReferralDoctorId) END AS ReferrerName,
           (SELECT TOP 1 NULLIF(d.PhoneNumber, '') FROM dbo.DoctorMaster d WHERE d.DoctorId = x.ReferralDoctorId) AS ReferrerPhone,
           CAST(CASE WHEN x.Admissions > 0 THEN ROUND((x.Billed + x.Running) / x.Admissions, 2) END AS DECIMAL(18,2)) AS AvgBill,
           ROW_NUMBER() OVER (ORDER BY x.Admissions DESC, x.Billed + x.Running DESC, x.ReferralDoctorId) AS Rn
      INTO #R
      FROM (SELECT ReferralDoctorId, COUNT(*) AS Admissions, SUM(Discharged) AS Discharged, SUM(Billed) AS Billed, SUM(Running) AS Running, SUM(Collected) AS Collected
              FROM #P GROUP BY ReferralDoctorId) x;
    DELETE FROM #R WHERE @Search IS NOT NULL AND ReferrerName NOT LIKE @like;
    SELECT COUNT(CASE WHEN ReferralDoctorId IS NOT NULL THEN 1 END) AS Referrers, ISNULL(SUM(Admissions), 0) AS Admissions, ISNULL(SUM(Billed), 0) AS Billed,
           ISNULL(SUM(Running), 0) AS Running, ISNULL(SUM(Collected), 0) AS Collected FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(Admissions) AS Admissions, SUM(Discharged) AS Discharged, SUM(Billed) AS Billed, SUM(Running) AS Running, SUM(Collected) AS Collected FROM #R;
END
GO

-- ── A12 Department & Consultant Statistics: admissions, discharges, deaths, patient days, ALOS, occupancy, death rate (the census of A3 / A4) ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_DepartmentStats
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL, @WardId INT = NULL, @ReferrerId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(UPPER(@Option), ''); SET @Payer = NULLIF(UPPER(@Payer), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @s DATETIME = CAST(@From AS DATETIME), @e DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    DECLARE @today DATE = CAST(@now AS DATE), @grp VARCHAR(10) = CASE WHEN @Option = 'DOCTOR' THEN 'DOCTOR' ELSE 'DEPT' END;
    IF @To > @today SET @To = @today;
    IF @From > @To SET @From = @To;
    CREATE TABLE #Census (D DATE NOT NULL, K INT NULL, Beds INT NOT NULL DEFAULT 0, Opening INT NOT NULL DEFAULT 0, Admitted INT NOT NULL DEFAULT 0, TransIn INT NOT NULL DEFAULT 0,
                          TransOut INT NOT NULL DEFAULT 0, Discharged INT NOT NULL DEFAULT 0, Died INT NOT NULL DEFAULT 0, Closing INT NOT NULL DEFAULT 0, LosDays INT NOT NULL DEFAULT 0);
    EXEC dbo.usp_IpdRpt__Census @CompanyId = @CompanyId, @BranchId = @BranchId, @From = @From, @To = @To, @Grp = @grp, @WardId = @WardId, @DepartmentId = @DepartmentId, @DoctorId = @DoctorId;
    SELECT c.K, SUM(c.Admitted) AS Admissions, SUM(c.Discharged + c.Died) AS Discharges, SUM(c.Died) AS Deaths, SUM(c.Closing) AS PatientDays, SUM(c.LosDays) AS LosDays,
           SUM(c.Beds) AS BedDays, COUNT(DISTINCT c.D) AS Days
      INTO #G FROM #Census c GROUP BY c.K;
    SELECT g.*, CASE WHEN @grp = 'HOSPITAL' THEN N'Whole hospital' WHEN g.K IS NULL THEN N'(not set)'
                WHEN @grp = 'DEPT' THEN (SELECT DeptName FROM dbo.DepartmentMaster WHERE DeptId = g.K)
                WHEN @grp = 'CATEGORY' THEN (SELECT CategoryName FROM dbo.BedCategoryMaster WHERE BedCategoryId = g.K)
                WHEN @grp = 'DOCTOR' THEN (SELECT LTRIM(RTRIM(CONCAT(NULLIF(d.NamePrefix, '') + ' ', d.FullName))) FROM dbo.DoctorMaster d WHERE d.DoctorId = g.K)
                ELSE (SELECT WardName FROM dbo.WardMaster WHERE WardId = g.K) END AS GroupName,
           CAST(CASE WHEN g.Discharges > 0 THEN ROUND(g.LosDays * 1.0 / g.Discharges, 1) END AS DECIMAL(9,1)) AS Alos,
           CAST(CASE WHEN g.BedDays > 0 THEN ROUND(g.PatientDays * 100.0 / g.BedDays, 1) END AS DECIMAL(9,1)) AS OccupancyPct,
           CAST(CASE WHEN g.Discharges > 0 THEN ROUND(g.Deaths * 100.0 / g.Discharges, 2) END AS DECIMAL(9,2)) AS DeathRatePct,
           CAST(NULL AS DECIMAL(9,1)) AS SharePct
      INTO #X FROM #G g WHERE g.Admissions + g.Discharges + g.PatientDays > 0 OR @grp = 'DEPT';
    DECLARE @pd INT = (SELECT SUM(PatientDays) FROM #X);
    UPDATE #X SET SharePct = CASE WHEN @pd > 0 THEN ROUND(PatientDays * 100.0 / @pd, 1) END;
    SELECT x.*, ROW_NUMBER() OVER (ORDER BY x.PatientDays DESC, x.Admissions DESC, x.GroupName) AS Rn INTO #R FROM #X x;
    SELECT ISNULL(SUM(Admissions), 0) AS Admissions, ISNULL(SUM(Discharges), 0) AS Discharges, ISNULL(SUM(PatientDays), 0) AS PatientDays,
           CAST(CASE WHEN SUM(Discharges) > 0 THEN ROUND(SUM(LosDays) * 1.0 / SUM(Discharges), 1) ELSE 0 END AS DECIMAL(9,1)) AS Alos, ISNULL(SUM(Deaths), 0) AS Deaths,
           CAST(CASE WHEN SUM(Discharges) > 0 THEN ROUND(SUM(Deaths) * 100.0 / SUM(Discharges), 2) ELSE 0 END AS DECIMAL(9,2)) AS DeathRatePct FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(Admissions) AS Admissions, SUM(Discharges) AS Discharges, SUM(Deaths) AS Deaths, SUM(PatientDays) AS PatientDays,
           CAST(CASE WHEN SUM(Discharges) > 0 THEN ROUND(SUM(LosDays) * 1.0 / SUM(Discharges), 1) END AS DECIMAL(9,1)) AS Alos,
           CAST(CASE WHEN SUM(BedDays) > 0 THEN ROUND(SUM(PatientDays) * 100.0 / SUM(BedDays), 1) END AS DECIMAL(9,1)) AS OccupancyPct,
           CAST(CASE WHEN SUM(Discharges) > 0 THEN ROUND(SUM(Deaths) * 100.0 / SUM(Discharges), 2) END AS DECIMAL(9,2)) AS DeathRatePct FROM #R;
END
GO

-- ── menu: Reports > IPD > Admissions & Census (before Billing & Collection), one page per report (VIEW, EXPORT) ──
DECLARE @Pages TABLE (Code NVARCHAR(100), Title NVARCHAR(150), Action NVARCHAR(100), Sort INT, Icon NVARCHAR(100));
INSERT @Pages VALUES
 (N'REPORTS.IPD.ADT.ADMISSIONREGISTER', N'Admission Register', N'AdmissionRegister', 10, N'bi bi-person-plus me-2'),
 (N'REPORTS.IPD.ADT.DISCHARGEREGISTER', N'Discharge Register', N'DischargeRegister', 20, N'bi bi-door-open me-2'),
 (N'REPORTS.IPD.ADT.DAILYCENSUS', N'Daily Census (midnight)', N'DailyCensus', 30, N'bi bi-calendar-check me-2'),
 (N'REPORTS.IPD.ADT.BEDOCCUPANCY', N'Bed Occupancy & Turnover', N'BedOccupancy', 40, N'bi bi-grid-3x3-gap me-2'),
 (N'REPORTS.IPD.ADT.CURRENTINPATIENTS', N'Current Inpatients', N'CurrentInpatients', 50, N'bi bi-people me-2'),
 (N'REPORTS.IPD.ADT.TRANSFERREGISTER', N'Transfer Register', N'TransferRegister', 60, N'bi bi-arrow-left-right me-2'),
 (N'REPORTS.IPD.ADT.READMISSIONREGISTER', N'Readmission Register', N'ReadmissionRegister', 70, N'bi bi-arrow-repeat me-2'),
 (N'REPORTS.IPD.ADT.LAMAREGISTER', N'LAMA / DAMA & Absconded Register', N'LamaRegister', 80, N'bi bi-box-arrow-right me-2'),
 (N'REPORTS.IPD.ADT.MLCREGISTER', N'MLC Register', N'MlcRegister', 90, N'bi bi-shield-exclamation me-2'),
 (N'REPORTS.IPD.ADT.DEATHREGISTER', N'Death Register', N'DeathRegister', 100, N'bi bi-journal-x me-2'),
 (N'REPORTS.IPD.ADT.REFERRALREGISTER', N'Referral Register', N'ReferralRegister', 110, N'bi bi-share me-2'),
 (N'REPORTS.IPD.ADT.DEPARTMENTSTATS', N'Department & Consultant Statistics', N'DepartmentStats', 120, N'bi bi-bar-chart me-2');

DECLARE @co INT, @reports INT, @ipd INT, @grp INT, @page INT, @view INT, @exp INT, @pc NVARCHAR(100), @title NVARCHAR(150), @action NVARCHAR(100), @sort INT, @icon NVARCHAR(100);
DECLARE co CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT CompanyId FROM dbo.MenuMaster WHERE Menu_Code = 'REPORTS';
OPEN co; FETCH NEXT FROM co INTO @co;
WHILE @@FETCH_STATUS = 0
BEGIN
    SELECT @reports = Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = 'REPORTS' AND CompanyId = @co;
    SET @ipd = NULL; SET @grp = NULL;
    EXEC dbo.usp_Auth_MenuMaster_Upsert @CompanyId = @co, @Parent_Menu_ID = @reports, @Menu_Type = 'MENU', @Menu_Code = N'REPORTS.IPD', @Title = N'IPD',
         @Icon = N'bi bi-hospital me-2', @Sort_Order = 27, @UserId = NULL, @Menu_ID = @ipd OUTPUT;
    EXEC dbo.usp_Auth_MenuMaster_Upsert @CompanyId = @co, @Parent_Menu_ID = @ipd, @Menu_Type = 'MENU', @Menu_Code = N'REPORTS.IPD.ADT', @Title = N'Admissions & Census',
         @Icon = N'bi bi-hospital-fill me-2', @Sort_Order = 10, @UserId = NULL, @Menu_ID = @grp OUTPUT;

    DECLARE p CURSOR LOCAL FAST_FORWARD FOR SELECT Code, Title, Action, Sort, Icon FROM @Pages;
    OPEN p; FETCH NEXT FROM p INTO @pc, @title, @action, @sort, @icon;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @page = NULL;
        EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = @co, @Menu_ID = @grp, @Page_Code = @pc, @Title = @title, @Controller = N'IpdReports', @Action = @action,
             @Show_In_Menu = 1, @Sort_Order = @sort, @Icon = @icon, @Route_Values = NULL, @Link_Target = NULL, @UserId = NULL, @Page_ID = @page OUTPUT;
        SET @view = NULL; SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
        SET @exp = NULL;
        EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'EXPORT', @Title = N'Export to Excel / PDF', @Sort_Order = 20, @Control_ID = @exp OUTPUT;
        DECLARE @a1 NVARCHAR(100) = @action, @a2 NVARCHAR(100) = @action + N'Data', @a3 NVARCHAR(100) = @action + N'Export';
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdReports', @Action = @a1, @Source = 'SEED';
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdReports', @Action = @a2, @Source = 'SEED';
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @exp, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdReports', @Action = @a3, @Source = 'SEED';
        FETCH NEXT FROM p INTO @pc, @title, @action, @sort, @icon;
    END
    CLOSE p; DEALLOCATE p;
    FETCH NEXT FROM co INTO @co;
END
CLOSE co; DEALLOCATE co;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO

PRINT 'Script 2587 applied: Reports > IPD > Admissions & Census (A1-A12): census procedure, report procedures, indexes, menu and pages.';
GO
