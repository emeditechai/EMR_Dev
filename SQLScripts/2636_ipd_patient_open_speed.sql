-- 2636 IPD: Admission List and opening a patient load fast also on a cold plan cache (2026-12-11).
--   The live bill (fn_Ipd_BillLines and its package functions) takes ~0.8 s to compile; the patient header compiled it three times in one
--   statement (bill, payer share via the pre-auth deduction, outside the package: ~6-8 s on the first open) and the list twice (~6.7 s).
--   On a server short of memory (SQL Express) the cached plans are dropped within minutes, so users met this compile again and again.
--   * usp_Api_IpdAdmission_Get (from 2577, patched from the live definition): money into #mny first - the live bill once; the payer
--     share of an insurance stay without a final bill (fn_Ipd_PayerShare) and the amount outside a package (fn_Ipd_OutsidePackage) only
--     for such a stay. Same columns and values.
--   * usp_Api_IpdAdmission_List (from 2626, patched from the live definition): one money fill instead of three statements; the
--     insurance payer share only when such a stay is in the set. Same sets and values.
-- Run after 2626 and 2577. Applied on Dev_EMR.
SET NOCOUNT ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdAdmission_Get @CompanyId INT, @AdmissionId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE();
    -- 2636: the money first, into #mny. The live bill is read once (it was read three times: bill, payer share, outside the
    -- package); the payer share of an insurance stay with no final bill and the amount outside a package are worked out only
    -- for such a stay - a statement on a temp table of the procedure is compiled only when it runs, which keeps the first open
    -- of a patient fast when the server has dropped the cached plan.
    CREATE TABLE #mny (AdmissionId INT PRIMARY KEY, Net DECIMAL(18,2) NULL, Days BIGINT NULL, NoTariff BIT NULL, PayerShare DECIMAL(18,2) NULL,
                       Approved DECIMAL(18,2) NULL, Insured BIT NOT NULL, HasPackage BIT NOT NULL, OutsideAmount DECIMAL(18,2) NULL, OutsideLines INT NULL);
    INSERT #mny (AdmissionId, Net, Days, NoTariff, PayerShare, Approved, Insured, HasPackage)
    SELECT a.AdmissionId, lt.Net, lt.Days, lt.NoTariff,
           CAST(ISNULL(CASE WHEN bl.BillId IS NOT NULL THEN bl.PayerShare - bl.PayerToPatient END, 0) AS DECIMAL(18,2)),   -- = fn_Ipd_PayerShare unless Insured
           pa.Authorised, CASE WHEN a.PayerType = 'INSURANCE' AND a.BillId IS NULL THEN 1 ELSE 0 END, CASE WHEN a.PackageId IS NOT NULL THEN 1 ELSE 0 END
    FROM dbo.IpdAdmission a
    CROSS APPLY dbo.fn_Ipd_LiveTotal(a.AdmissionId, @now) lt
    LEFT JOIN dbo.IpdBill bl ON bl.BillId = a.BillId AND bl.Status = 'FINAL'
    OUTER APPLY (SELECT TOP 1 Authorised FROM dbo.fn_Ipd_PreAuthAuthorised(a.AdmissionId)) pa
    WHERE a.AdmissionId = @AdmissionId AND a.CompanyId = @CompanyId;
    IF EXISTS (SELECT 1 FROM #mny WHERE Insured = 1)
        UPDATE m SET PayerShare = ps.PayerShare FROM #mny m CROSS APPLY dbo.fn_Ipd_PayerShare(m.AdmissionId, m.Net) ps WHERE m.Insured = 1;
    IF EXISTS (SELECT 1 FROM #mny WHERE HasPackage = 1)
        UPDATE m SET OutsideAmount = op.OutsideAmount, OutsideLines = op.OutsideLines
        FROM #mny m CROSS APPLY dbo.fn_Ipd_OutsidePackage(m.AdmissionId, @now) op WHERE m.HasPackage = 1;

    -- 1 header + live money
    SELECT h.*, m.Net AS BillNow, m.Days AS BedDays, m.NoTariff, mo.AdvanceTotal, mo.RefundTotal, mo.NetAdvance,
           CAST(m.Net - m.PayerShare - mo.NetAdvance AS DECIMAL(18,2)) AS BalanceDue, m.PayerShare AS PayerShareNow, m.Approved AS PayerApproved,
           CAST(CASE WHEN h.IsOpen = 1 AND h.PayerType = 'CASH' AND (m.Net > mo.NetAdvance OR (mo.NetAdvance > 0 AND m.Net >= mo.NetAdvance * h.DepositAlertPercent / 100.0)) THEN 1 ELSE 0 END AS BIT) AS DepositAlert,
           DATEDIFF(DAY, h.AdmissionAt, ISNULL(h.DischargeAt, @now)) + 1 AS DayCount,
           -- 2575: alerts of the banner
           pa.PreAuthAlert, pa.PreAuthUsedPercent, pa.PreAuthApproved, pa.PreAuthOverBy,
           x.CodeStatus, x.IsolationType, x.IsolationReason, x.IsolationSince, x.ReadmitDays, rd.IpNo AS ReadmitOfIpNo,
           CAST(CASE WHEN pd.PatientId IS NULL THEN 0 ELSE 1 END AS BIT) AS IsDeceased,
           CAST(CASE WHEN x.IsMlc = 1 AND (NULLIF(LTRIM(RTRIM(ml.PoliceStation)), N'') IS NULL OR ml.InformedAt IS NULL) THEN 1 ELSE 0 END AS BIT) AS MlcPoliceDue,
           CAST(CASE WHEN x.AdmissionType = 'DAYCARE' AND h.IsOpen = 1 AND DATEDIFF(HOUR, h.AdmissionAt, @now) > gs.DaycareMaxHours THEN 1 ELSE 0 END AS BIT) AS DaycareOverstay,
           CAST(CASE WHEN pkd.Days > 0 AND m.Days > pkd.Days THEN m.Days - pkd.Days ELSE 0 END AS INT) AS PackageOverstayDays, pkd.Days AS PackageDays,
           (SELECT COUNT(*) FROM dbo.IpdEscalation e WHERE e.AdmissionId = h.AdmissionId AND e.Status = 'OPEN') AS OpenEscalations,
           (SELECT COUNT(*) FROM dbo.IpdOrder o WHERE o.AdmissionId = h.AdmissionId AND o.OrderType = 'MED' AND o.Status = 'ACTIVE' AND ISNULL(o.VerifyStatus, '') <> 'VERIFIED') AS UnverifiedOrders,
           (SELECT COUNT(*) FROM dbo.IpdOrder o WHERE o.AdmissionId = h.AdmissionId AND o.OrderType = 'MED' AND o.Status = 'ACTIVE' AND o.VerifyStatus = 'QUERY') AS PharmacistQueries,
           al.Recorded AS AllergyRecorded, mo2.IpNo AS MotherIpNo, adj.SuppNet, adj.CreditNet, gs.MarScanRequired, gs.MarNeedsVerify,
           CAST(m.Net - m.PayerShare - mo.NetAdvance + adj.AdjNet AS DECIMAL(18,2)) AS BalanceAfterAdjustments,
           m.OutsideAmount AS OutsidePackageAmount, m.OutsideLines AS OutsidePackageLines, ap.RateSource AS PackageRateSource, ap.Amount AS PackageAmount   -- 2577
    FROM dbo.fn_Ipd_AdmissionHeader(@CompanyId, @AdmissionId) h
    JOIN #mny m ON m.AdmissionId = h.AdmissionId
    CROSS APPLY dbo.fn_Ipd_Money(h.AdmissionId) mo
    CROSS APPLY dbo.fn_Ipd_PreAuthAlert(h.AdmissionId, m.Net) pa
    CROSS APPLY dbo.fn_Ipd_GapSettings(h.BranchId) gs
    CROSS APPLY dbo.fn_Ipd_PostBillAdj(h.AdmissionId) adj
    CROSS APPLY dbo.fn_Ipd_AllergyStatus(h.PatientId) al
    JOIN dbo.IpdAdmission x ON x.AdmissionId = h.AdmissionId
    LEFT JOIN dbo.IpdAdmission rd ON rd.AdmissionId = x.ReadmitOfAdmissionId
    LEFT JOIN dbo.IpdAdmission mo2 ON mo2.AdmissionId = x.MotherAdmissionId
    LEFT JOIN dbo.PatientDeceased pd ON pd.PatientId = h.PatientId
    LEFT JOIN dbo.IpdMlc ml ON ml.AdmissionId = h.AdmissionId
    OUTER APPLY (SELECT MAX(c.Days) AS Days FROM dbo.fn_Ipd_PackageCover(x.PackageId) c WHERE c.Head = 'BED') pkd
    OUTER APPLY (SELECT Amount, RateSource FROM dbo.fn_Ipd_AdmissionPackage(h.AdmissionId)) ap;   -- 2541
    IF @@ROWCOUNT = 0 RETURN;
    -- 2 payers
    SELECT py.PayerId, py.Seq, py.PayerType, py.InsuranceTpaId, py.CorporateId, py.SchemeId, COALESCE(ins.Name, corp.Corporate_Name, sch.SchemeName) AS PayerName,
           py.PolicyNo, py.MemberId, py.CardHolderName, py.RelationToHolder, py.PolicyValidTo, py.EmployeeId, py.CardFilePath, py.Remarks
    FROM dbo.IpdAdmissionPayer py
    LEFT JOIN dbo.InsuranceTPAMaster ins ON ins.InsuranceTPA_ID = py.InsuranceTpaId
    LEFT JOIN dbo.CorporateMaster corp ON corp.Corporate_ID = py.CorporateId
    LEFT JOIN dbo.GovernmentSchemeMaster sch ON sch.Scheme_ID = py.SchemeId
    WHERE py.AdmissionId = @AdmissionId ORDER BY py.Seq;
    -- 3 attendants
    SELECT a.AttendantId, a.Name, a.Relation, a.Phone, a.Address, a.IdTypeId, it.IdentificationTypeName AS IdTypeName, a.IdNumber, a.IsPrimary, a.PassNo
    FROM dbo.IpdAttendant a LEFT JOIN dbo.IdentificationTypeMaster it ON it.IdentificationTypeId = a.IdTypeId
    WHERE a.AdmissionId = @AdmissionId ORDER BY a.IsPrimary DESC, a.AttendantId;
    -- 4 MLC
    SELECT m.* FROM dbo.IpdMlc m WHERE m.AdmissionId = @AdmissionId;
    -- 5 consents (text read separately for print)
    SELECT c.AdmissionConsentId, c.ConsentId, c.ConsentType, c.Language, c.Version, c.SignedByName, c.SignedByRelation, c.WitnessName, c.SignaturePath,
           c.WitnessSignaturePath, c.SignedAt, u.FullName AS CapturedByName
    FROM dbo.IpdAdmissionConsent c LEFT JOIN dbo.Users u ON u.Id = c.CreatedBy
    WHERE c.AdmissionId = @AdmissionId ORDER BY c.SignedAt;
    -- 6 bed movements
    SELECT m.MovementId, m.MoveType, m.EndType, m.FromAt, m.ToAt, m.BedId, b.BedNumber, r.RoomNumber, w.WardName, bc.CategoryName AS BedCategoryName, m.Reason,
           u.FullName AS CreatedByName
    FROM dbo.IpdBedMovement m
    JOIN dbo.BedMaster b ON b.BedId = m.BedId
    LEFT JOIN dbo.RoomMaster r ON r.RoomId = m.RoomId
    LEFT JOIN dbo.WardMaster w ON w.WardId = m.WardId
    LEFT JOIN dbo.BedCategoryMaster bc ON bc.BedCategoryId = m.BedCategoryId
    LEFT JOIN dbo.Users u ON u.Id = m.CreatedBy
    WHERE m.AdmissionId = @AdmissionId ORDER BY m.FromAt, m.MovementId;
    -- 7 advances and refunds (with the modes of each receipt)
    SELECT v.AdvanceId, v.Kind, v.Amount, v.DocNo, v.Mode, v.RefNo, v.Remarks, v.CreatedDate, u.FullName AS CreatedByName,
           CASE WHEN v.Kind IN ('ADVANCE', 'SETTLE') THEN
                STUFF((SELECT N', ' + pm.MethodName + N' ₹' + FORMAT(pd.PaidAmount, 'N2', 'en-IN')
                       FROM dbo.PaymentDetail pd JOIN dbo.PaymentMethodMaster pm ON pm.PaymentMethodId = pd.PaymentMethodId
                       WHERE pd.PaymentHeaderId = v.PaymentHeaderId AND pd.IsActive = 1 FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, N'')
                ELSE v.Mode END AS Modes
    FROM dbo.IpdAdvance v LEFT JOIN dbo.Users u ON u.Id = v.CreatedBy
    WHERE v.AdmissionId = @AdmissionId AND v.IsActive = 1 ORDER BY v.CreatedDate, v.AdvanceId;
    -- 8 documents
    SELECT d.DocumentId, d.DocType, d.Title, d.FilePath, d.Remarks, d.CreatedDate, u.FullName AS CreatedByName
    FROM dbo.IpdDocument d LEFT JOIN dbo.Users u ON u.Id = d.CreatedBy
    WHERE d.AdmissionId = @AdmissionId AND d.IsActive = 1 ORDER BY d.CreatedDate DESC;
    -- 9 activity log
    SELECT l.LogId, l.Action, l.FromStatus, l.ToStatus, l.Remarks, l.CreatedDate, u.FullName AS CreatedByName
    FROM dbo.IpdStatusLog l LEFT JOIN dbo.Users u ON u.Id = l.CreatedBy
    WHERE l.AdmissionId = @AdmissionId ORDER BY l.LogId DESC;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdAdmission_List
    @CompanyId INT, @BranchId INT, @Status VARCHAR(20) = NULL, @FromDate DATE = NULL, @ToDate DATE = NULL, @Search NVARCHAR(100) = NULL,
    @WardId INT = NULL, @PayerType VARCHAR(12) = NULL, @Page INT = 1, @PageSize INT = 25,
    @ConsultantId INT = NULL, @DepartmentId INT = NULL, @Flag VARCHAR(20) = NULL, @Sort VARCHAR(20) = NULL,
    @WithSummary BIT = 1, @WithLookups BIT = 1   -- 2626: the page asks for the tiles / filter lists only when it needs them
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Page = CASE WHEN @Page < 1 THEN 1 ELSE @Page END;
    SET @PageSize = CASE WHEN @PageSize < 1 THEN 25 WHEN @PageSize > 2000 THEN 2000 ELSE @PageSize END;
    SET @Status = NULLIF(UPPER(@Status), ''); SET @PayerType = NULLIF(UPPER(@PayerType), '');
    SET @Flag = NULLIF(UPPER(@Flag), ''); SET @Sort = ISNULL(NULLIF(UPPER(@Sort), ''), 'ADMITTED_DESC');
    SET @ConsultantId = NULLIF(@ConsultantId, 0); SET @DepartmentId = NULLIF(@DepartmentId, 0); SET @WardId = NULLIF(@WardId, 0);
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @now DATETIME = GETDATE(), @today DATE = CAST(GETDATE() AS DATE);
    DECLARE @pct DECIMAL(9,2) = ISNULL((SELECT TOP 1 IpdDepositAlertPercent FROM dbo.HospitalSettings WHERE BranchID = @BranchId ORDER BY IsActive DESC), 80);
    DECLARE @hasIndent BIT = CASE WHEN OBJECT_ID('dbo.IpdPhIndent', 'U') IS NOT NULL THEN 1 ELSE 0 END;

    CREATE TABLE #x (AdmissionId INT PRIMARY KEY, IpNo NVARCHAR(40), Status VARCHAR(20), IsOpen BIT, AdmissionAt DATETIME, AdmissionType VARCHAR(20), PayerType VARCHAR(12),
                     DischargeAt DATETIME, ExpectedDischargeAt DATETIME, PatientId INT, PatientCode NVARCHAR(50), PatientName NVARCHAR(300), Gender NVARCHAR(20), PhoneNumber NVARCHAR(30),
                     AgeText NVARCHAR(30), DateOfBirth DATE, BedNumber NVARCHAR(50), WardName NVARCHAR(150), IsIcu BIT, ConsultantDoctorId INT, ConsultantDoctorName NVARCHAR(200),
                     DepartmentName NVARCHAR(150), TariffCategoryName NVARCHAR(150), PackageName NVARCHAR(250), IsMlc BIT, DayCount INT,
                     BillNow DECIMAL(18,2) NULL, NetAdvance DECIMAL(18,2) NULL, OpenIndents INT NULL, PayerShare DECIMAL(18,2) NULL);
    INSERT #x
    SELECT a.AdmissionId, a.IpNo, a.Status, a.IsOpen, a.AdmissionAt, a.AdmissionType, a.PayerType, a.DischargeAt, a.ExpectedDischargeAt, p.PatientId, p.PatientCode,
           LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))), p.Gender, p.PhoneNumber,
           NULL, p.DateOfBirth, b.BedNumber, w.WardName, CAST(ISNULL(b.IsICU, 0) AS BIT),
           a.ConsultantDoctorId, d.FullName, dep.DeptName, tc.Name, pk.Package_Name, CAST(ISNULL(a.IsMlc, 0) AS BIT),
           DATEDIFF(DAY, a.AdmissionAt, ISNULL(a.DischargeAt, @now)) + 1, NULL, NULL, NULL, NULL
    FROM dbo.IpdAdmission a
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
    LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = a.ConsultantDoctorId
    LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = a.DepartmentId
    LEFT JOIN dbo.TariffCategoryMaster tc ON tc.TariffCategoryId = a.TariffCategoryId
    LEFT JOIN dbo.HospitalPackageMaster pk ON pk.HospitalPackage_ID = a.PackageId
    WHERE a.CompanyId = @CompanyId AND a.BranchId = @BranchId
      AND (@Status IS NULL OR (@Status = 'OPEN' AND a.IsOpen = 1) OR a.Status = @Status)
      AND (@FromDate IS NULL OR a.AdmissionAt >= @FromDate) AND (@ToDate IS NULL OR a.AdmissionAt < DATEADD(DAY, 1, CAST(@ToDate AS DATETIME)))
      AND (@WardId IS NULL OR b.WardId = @WardId) AND (@PayerType IS NULL OR a.PayerType = @PayerType)
      AND (@ConsultantId IS NULL OR a.ConsultantDoctorId = @ConsultantId) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId)
      AND (@Flag IS NULL OR @Flag IN ('LOW_DEPOSIT', 'DUE', 'INDENT')
           OR (@Flag = 'ICU' AND ISNULL(b.IsICU, 0) = 1) OR (@Flag = 'MLC' AND ISNULL(a.IsMlc, 0) = 1) OR (@Flag = 'PACKAGE' AND a.PackageId IS NOT NULL)
           OR (@Flag = 'DISCHARGE_DUE' AND a.IsOpen = 1 AND a.ExpectedDischargeAt < DATEADD(DAY, 1, CAST(@today AS DATETIME))))
      AND (@Search IS NULL OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.PhoneNumber LIKE @like OR b.BedNumber LIKE @like OR w.WardName LIKE @like
           OR d.FullName LIKE @like OR CONCAT(p.FirstName, ' ', p.MiddleName, ' ', p.LastName) LIKE @like OR CONCAT(p.FirstName, ' ', p.LastName) LIKE @like);

    -- money (live bill, advance, payer share) is the costly part: worked out once per admission into #m, shared by the tiles and the rows (2626).
    -- 2636: one fill (it was three statements, each compiling the whole bill: ~3 s each on a cold plan cache); a statement on a temp table of the
    -- procedure is compiled only when it runs, so only the branch that runs is compiled.
    CREATE TABLE #m (AdmissionId INT PRIMARY KEY, BillNow DECIMAL(18,2) NULL, NetAdvance DECIMAL(18,2) NULL, PayerShare DECIMAL(18,2) NULL,
                     Insured BIT NOT NULL DEFAULT 0, Done BIT NOT NULL DEFAULT 0);
    CREATE TABLE #pg (AdmissionId INT PRIMARY KEY, RowNo INT);
    IF @WithSummary = 1
        INSERT #m (AdmissionId) SELECT a.AdmissionId FROM dbo.IpdAdmission a WHERE a.CompanyId = @CompanyId AND a.BranchId = @BranchId AND a.IsOpen = 1;
    IF @Flag = 'INDENT' AND @hasIndent = 1
        EXEC (N'DELETE x FROM #x x WHERE NOT EXISTS (SELECT 1 FROM dbo.IpdPhIndent i WHERE i.AdmissionId = x.AdmissionId AND i.Status IN (''PENDING'', ''PARTIAL''))');

    -- money for every row only when the sort / filter needs it (a branch's in-hospital list is small)
    DECLARE @allMoney BIT = CASE WHEN @Sort IN ('BALANCE_DESC', 'BILL_DESC') OR @Flag IN ('LOW_DEPOSIT', 'DUE') THEN 1 ELSE 0 END, @total INT;
    IF @allMoney = 1
    BEGIN
        INSERT #m (AdmissionId) SELECT x.AdmissionId FROM #x x WHERE NOT EXISTS (SELECT 1 FROM #m m WHERE m.AdmissionId = x.AdmissionId);
        -- 2636: one read of the live bill per admission; the insurance payer share only when such a stay is in the set
        UPDATE m SET BillNow = lt.Net FROM #m m OUTER APPLY (SELECT Net FROM dbo.fn_Ipd_LiveTotal(m.AdmissionId, @now)) lt WHERE m.Done = 0;
        UPDATE m SET NetAdvance = mo.NetAdvance,
                     PayerShare = CAST(ISNULL(CASE WHEN bl.BillId IS NOT NULL THEN bl.PayerShare - bl.PayerToPatient END, 0) AS DECIMAL(18,2)),   -- = fn_Ipd_PayerShare unless Insured
                     Insured = CASE WHEN a.PayerType = 'INSURANCE' AND a.BillId IS NULL THEN 1 ELSE 0 END
        FROM #m m JOIN dbo.IpdAdmission a ON a.AdmissionId = m.AdmissionId CROSS APPLY dbo.fn_Ipd_Money(m.AdmissionId) mo
        LEFT JOIN dbo.IpdBill bl ON bl.BillId = a.BillId AND bl.Status = 'FINAL'
        WHERE m.Done = 0;
        IF EXISTS (SELECT 1 FROM #m WHERE Done = 0 AND Insured = 1)
            UPDATE m SET PayerShare = ps.PayerShare FROM #m m CROSS APPLY dbo.fn_Ipd_PayerShare(m.AdmissionId, m.BillNow) ps WHERE m.Done = 0 AND m.Insured = 1;
        UPDATE #m SET Done = 1 WHERE Done = 0;
        UPDATE x SET BillNow = CASE WHEN x.Status = 'CANCELLED' THEN 0 ELSE m.BillNow END, NetAdvance = m.NetAdvance, PayerShare = m.PayerShare
        FROM #x x JOIN #m m ON m.AdmissionId = x.AdmissionId;
        IF @Flag = 'DUE' DELETE #x WHERE NOT (IsOpen = 1 AND ISNULL(BillNow, 0) - ISNULL(PayerShare, 0) - ISNULL(NetAdvance, 0) > 0);
        IF @Flag = 'LOW_DEPOSIT' DELETE #x WHERE NOT (IsOpen = 1 AND PayerType = 'CASH' AND (BillNow > NetAdvance OR (NetAdvance > 0 AND BillNow >= NetAdvance * @pct / 100.0)));
    END

    SET @total = (SELECT COUNT(*) FROM #x);
    INSERT #pg (AdmissionId, RowNo)
    SELECT AdmissionId, rn FROM (
        SELECT AdmissionId, ROW_NUMBER() OVER (ORDER BY
            CASE WHEN @Sort = 'BALANCE_DESC' THEN ISNULL(BillNow, 0) - ISNULL(PayerShare, 0) - ISNULL(NetAdvance, 0) END DESC,
            CASE WHEN @Sort = 'BILL_DESC' THEN BillNow END DESC,
            CASE WHEN @Sort = 'DAYS_DESC' THEN DayCount END DESC,
            CASE WHEN @Sort = 'NAME' THEN PatientName END ASC,
            CASE WHEN @Sort = 'BED' THEN ISNULL(WardName, N'~') END ASC, CASE WHEN @Sort = 'BED' THEN BedNumber END ASC,
            CASE WHEN @Sort = 'IPNO' THEN IpNo END DESC,
            CASE WHEN @Sort = 'ADMITTED_ASC' THEN AdmissionAt END ASC,
            AdmissionAt DESC, AdmissionId DESC) AS rn
        FROM #x) s
    WHERE rn > (@Page - 1) * @PageSize AND rn <= @Page * @PageSize;

    IF @allMoney = 0
    BEGIN
        INSERT #m (AdmissionId) SELECT g.AdmissionId FROM #pg g WHERE NOT EXISTS (SELECT 1 FROM #m m WHERE m.AdmissionId = g.AdmissionId);
        -- 2636: one read of the live bill per admission; the insurance payer share only when such a stay is in the set
        UPDATE m SET BillNow = lt.Net FROM #m m OUTER APPLY (SELECT Net FROM dbo.fn_Ipd_LiveTotal(m.AdmissionId, @now)) lt WHERE m.Done = 0;
        UPDATE m SET NetAdvance = mo.NetAdvance,
                     PayerShare = CAST(ISNULL(CASE WHEN bl.BillId IS NOT NULL THEN bl.PayerShare - bl.PayerToPatient END, 0) AS DECIMAL(18,2)),   -- = fn_Ipd_PayerShare unless Insured
                     Insured = CASE WHEN a.PayerType = 'INSURANCE' AND a.BillId IS NULL THEN 1 ELSE 0 END
        FROM #m m JOIN dbo.IpdAdmission a ON a.AdmissionId = m.AdmissionId CROSS APPLY dbo.fn_Ipd_Money(m.AdmissionId) mo
        LEFT JOIN dbo.IpdBill bl ON bl.BillId = a.BillId AND bl.Status = 'FINAL'
        WHERE m.Done = 0;
        IF EXISTS (SELECT 1 FROM #m WHERE Done = 0 AND Insured = 1)
            UPDATE m SET PayerShare = ps.PayerShare FROM #m m CROSS APPLY dbo.fn_Ipd_PayerShare(m.AdmissionId, m.BillNow) ps WHERE m.Done = 0 AND m.Insured = 1;
        UPDATE #m SET Done = 1 WHERE Done = 0;
        UPDATE x SET BillNow = CASE WHEN x.Status = 'CANCELLED' THEN NULL ELSE m.BillNow END, NetAdvance = m.NetAdvance, PayerShare = m.PayerShare
        FROM #x x JOIN #pg g ON g.AdmissionId = x.AdmissionId JOIN #m m ON m.AdmissionId = x.AdmissionId;
    END
    UPDATE x SET AgeText = dbo.fn_Ipd_AgeText(x.DateOfBirth, @today) FROM #x x JOIN #pg g ON g.AdmissionId = x.AdmissionId;
    IF @hasIndent = 1
        EXEC (N'UPDATE x SET OpenIndents = (SELECT COUNT(*) FROM dbo.IpdPhIndent i WHERE i.AdmissionId = x.AdmissionId AND i.Status IN (''PENDING'', ''PARTIAL''))
                FROM #x x JOIN #pg g ON g.AdmissionId = x.AdmissionId');

    SELECT x.AdmissionId, x.IpNo, x.Status, x.IsOpen, x.AdmissionAt, x.AdmissionType, x.PayerType, x.DischargeAt, x.ExpectedDischargeAt, x.PatientId, x.PatientCode,
           x.PatientName, x.Gender, x.PhoneNumber, x.AgeText, x.BedNumber, x.WardName, x.IsIcu, x.ConsultantDoctorId, x.ConsultantDoctorName, x.DepartmentName,
           x.TariffCategoryName, x.PackageName, x.IsMlc, x.DayCount, x.BillNow, x.NetAdvance,
           CAST(CASE WHEN x.Status = 'CANCELLED' THEN NULL ELSE ISNULL(x.BillNow, 0) - ISNULL(x.PayerShare, 0) - ISNULL(x.NetAdvance, 0) END AS DECIMAL(18,2)) AS BalanceDue,
           CAST(CASE WHEN ISNULL(x.BillNow, 0) > 0 THEN ROUND(ISNULL(x.NetAdvance, 0) * 100.0 / x.BillNow, 0) END AS INT) AS AdvanceCoverPct,
           CAST(CASE WHEN x.IsOpen = 1 AND x.PayerType = 'CASH' AND (x.BillNow > x.NetAdvance OR (x.NetAdvance > 0 AND x.BillNow >= x.NetAdvance * @pct / 100.0)) THEN 1 ELSE 0 END AS BIT) AS DepositAlert,
           CAST(CASE WHEN x.IsOpen = 1 AND x.ExpectedDischargeAt < CAST(@today AS DATETIME) THEN 1 ELSE 0 END AS BIT) AS DischargeOverdue,
           CAST(CASE WHEN x.IsOpen = 1 AND x.ExpectedDischargeAt >= CAST(@today AS DATETIME) AND x.ExpectedDischargeAt < DATEADD(DAY, 1, CAST(@today AS DATETIME)) THEN 1 ELSE 0 END AS BIT) AS DischargeToday,
           CAST(CASE WHEN CAST(x.AdmissionAt AS DATE) = @today THEN 1 ELSE 0 END AS BIT) AS AdmittedToday,
           ISNULL(x.OpenIndents, 0) AS OpenIndents
    FROM #x x JOIN #pg g ON g.AdmissionId = x.AdmissionId
    ORDER BY g.RowNo;

    SELECT @total AS Total, c.CntOpen, c.CntAdmitted, c.CntAdvised, c.CntDischarged, c.CntCancelled, c.CntAll
    FROM (SELECT ISNULL(SUM(CASE WHEN a.IsOpen = 1 THEN 1 ELSE 0 END), 0) AS CntOpen, ISNULL(SUM(CASE WHEN a.Status = 'ADMITTED' THEN 1 ELSE 0 END), 0) AS CntAdmitted,
                 ISNULL(SUM(CASE WHEN a.Status = 'DISCHARGE_ADVISED' THEN 1 ELSE 0 END), 0) AS CntAdvised, ISNULL(SUM(CASE WHEN a.Status = 'DISCHARGED' THEN 1 ELSE 0 END), 0) AS CntDischarged,
                 ISNULL(SUM(CASE WHEN a.Status = 'CANCELLED' THEN 1 ELSE 0 END), 0) AS CntCancelled, COUNT(*) AS CntAll
          FROM dbo.IpdAdmission a
          JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
          LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
          LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
          LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = a.ConsultantDoctorId
          WHERE a.CompanyId = @CompanyId AND a.BranchId = @BranchId
      AND (@FromDate IS NULL OR a.AdmissionAt >= @FromDate) AND (@ToDate IS NULL OR a.AdmissionAt < DATEADD(DAY, 1, CAST(@ToDate AS DATETIME)))
      AND (@WardId IS NULL OR b.WardId = @WardId) AND (@PayerType IS NULL OR a.PayerType = @PayerType)
      AND (@ConsultantId IS NULL OR a.ConsultantDoctorId = @ConsultantId) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId)
      AND (@Search IS NULL OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.PhoneNumber LIKE @like OR b.BedNumber LIKE @like OR w.WardName LIKE @like
           OR d.FullName LIKE @like OR CONCAT(p.FirstName, ' ', p.MiddleName, ' ', p.LastName) LIKE @like OR CONCAT(p.FirstName, ' ', p.LastName) LIKE @like)) c;

    -- summary tiles (whole branch, not the filter); empty when the page did not ask for them
    IF @WithSummary = 1
        SELECT COUNT(*) AS InHospital,
               SUM(CASE WHEN CAST(a.AdmissionAt AS DATE) = @today THEN 1 ELSE 0 END) AS AdmittedToday,
               SUM(CASE WHEN a.Status = 'DISCHARGE_ADVISED' THEN 1 ELSE 0 END) AS DischargeAdvised,
               SUM(CASE WHEN ISNULL(b.IsICU, 0) = 1 THEN 1 ELSE 0 END) AS InIcu,
               SUM(CASE WHEN ISNULL(a.IsMlc, 0) = 1 THEN 1 ELSE 0 END) AS Mlc,
               SUM(CASE WHEN a.PayerType = 'CASH' AND (m.BillNow > m.NetAdvance OR (m.NetAdvance > 0 AND m.BillNow >= m.NetAdvance * @pct / 100.0)) THEN 1 ELSE 0 END) AS DepositAlerts,
               CAST(SUM(CASE WHEN ISNULL(m.BillNow, 0) - ISNULL(m.PayerShare, 0) - ISNULL(m.NetAdvance, 0) > 0 THEN ISNULL(m.BillNow, 0) - ISNULL(m.PayerShare, 0) - ISNULL(m.NetAdvance, 0) ELSE 0 END) AS DECIMAL(18,2)) AS TotalDue,
               SUM(CASE WHEN a.ExpectedDischargeAt < DATEADD(DAY, 1, CAST(@today AS DATETIME)) THEN 1 ELSE 0 END) AS DischargeDue,
               (SELECT COUNT(*) FROM dbo.IpdAdmission d WHERE d.CompanyId = @CompanyId AND d.BranchId = @BranchId AND d.DischargeAt >= @today AND d.DischargeAt < DATEADD(DAY, 1, CAST(@today AS DATETIME))) AS DischargedToday
        FROM dbo.IpdAdmission a JOIN #m m ON m.AdmissionId = a.AdmissionId LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
        WHERE a.CompanyId = @CompanyId AND a.BranchId = @BranchId AND a.IsOpen = 1;
    ELSE SELECT CAST(NULL AS INT) AS InHospital WHERE 1 = 0;

    -- filter lookups (once per page visit; empty sets otherwise)
    IF @WithLookups = 0
    BEGIN
        SELECT CAST(NULL AS INT) AS Id, CAST(NULL AS NVARCHAR(1)) AS Name WHERE 1 = 0;
        SELECT CAST(NULL AS INT) AS Id, CAST(NULL AS NVARCHAR(1)) AS Name WHERE 1 = 0;
        SELECT CAST(NULL AS INT) AS Id, CAST(NULL AS NVARCHAR(1)) AS Name WHERE 1 = 0;
        RETURN;
    END
    SELECT w.WardId AS Id, w.WardName AS Name FROM dbo.WardMaster w WHERE w.BranchId = @BranchId AND ISNULL(w.IsActive, 1) = 1 ORDER BY w.WardName;
    SELECT DISTINCT d.DoctorId AS Id, d.FullName AS Name FROM dbo.IpdAdmission a JOIN dbo.DoctorMaster d ON d.DoctorId = a.ConsultantDoctorId
     WHERE a.CompanyId = @CompanyId AND a.BranchId = @BranchId ORDER BY d.FullName;
    SELECT DISTINCT dep.DeptId AS Id, dep.DeptName AS Name FROM dbo.IpdAdmission a JOIN dbo.DepartmentMaster dep ON dep.DeptId = a.DepartmentId
     WHERE a.CompanyId = @CompanyId AND a.BranchId = @BranchId ORDER BY dep.DeptName;
END;
GO
