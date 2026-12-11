-- ============================================================================
-- Migration: 2632_ipd_package_master.sql
-- Description: IPD Hospital Package Master
--   1. Add / Edit / Copy on their own page (was a pop-up): GET HospitalPackages/Create (ADD), /Edit (EDIT), /Copy (ADD).
--   2. Price by room category: HospitalPackageRoomPrice (bed category -> amount); a patient billed at the package rate (cash)
--      gets the price of the room category of the current bed, else the package amount (insurer / corporate rates unchanged).
--   3. Length of stay: HospitalPackageMaster IncludedWardDays / IncludedIcuDays (ward: else the Bed line's quantity, as before),
--      ExtraWardDayRate / ExtraIcuDayRate: a day beyond is billed at that rate (else at the room / ICU tariff, as before).
--   4. Inclusions / exclusions: HospitalPackageTerm (I / E, text).
--   5. Limits per head: HospitalPackageCap (head, included-up-to amount): charges of the head above it are billed
--      ("Above package limit"); new head Pharmacy / Medicines in a package.
--   A package without these settings is billed exactly as before. Replaces fn_Ipd_PackageCover, fn_Ipd_AdmissionPackage,
--   fn_Ipd_BillLines (from the live 2577+ versions). Re-runnable.
-- ============================================================================
SET NOCOUNT ON;
GO

DECLARE @page INT = (SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'MASTER.HOSPITALPACKAGES' AND CompanyId = 1), @add INT, @edit INT;
IF @page IS NULL THROW 52632, 'Page MASTER.HOSPITALPACKAGES is missing.', 1;
SELECT @add = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'ADD';
SELECT @edit = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'EDIT';
IF @add IS NULL EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'ADD', @Title = N'Add / copy packages', @Sort_Order = 20, @Control_ID = @add OUTPUT;
IF @edit IS NULL EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'EDIT', @Title = N'Edit packages', @Sort_Order = 30, @Control_ID = @edit OUTPUT;
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @add, @App = 'WEB', @Http_Method = 'GET', @Controller = N'HospitalPackages', @Action = N'Create', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @add, @App = 'WEB', @Http_Method = 'GET', @Controller = N'HospitalPackages', @Action = N'Copy', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @edit, @App = 'WEB', @Http_Method = 'GET', @Controller = N'HospitalPackages', @Action = N'Edit', @Source = 'SEED';
GO

-- 2-5. package rules ------------------------------------------------------------------------------------------------
IF COL_LENGTH('dbo.HospitalPackageMaster', 'IncludedWardDays') IS NULL
    ALTER TABLE dbo.HospitalPackageMaster ADD IncludedWardDays INT NULL, IncludedIcuDays INT NULL,
        ExtraWardDayRate DECIMAL(18,2) NULL, ExtraIcuDayRate DECIMAL(18,2) NULL;
GO
IF OBJECT_ID(N'dbo.HospitalPackageRoomPrice', N'U') IS NULL
CREATE TABLE dbo.HospitalPackageRoomPrice
(
    HospitalPackage_ID INT NOT NULL CONSTRAINT FK_HospitalPackageRoomPrice_Pkg REFERENCES dbo.HospitalPackageMaster (HospitalPackage_ID) ON DELETE CASCADE,
    BedCategoryId      INT NOT NULL,
    Amount             DECIMAL(18,2) NOT NULL CONSTRAINT CK_HospitalPackageRoomPrice_Amount CHECK (Amount >= 0),
    CONSTRAINT PK_HospitalPackageRoomPrice PRIMARY KEY (HospitalPackage_ID, BedCategoryId)
);
GO
IF OBJECT_ID(N'dbo.HospitalPackageTerm', N'U') IS NULL
CREATE TABLE dbo.HospitalPackageTerm
(
    TermId             INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_HospitalPackageTerm PRIMARY KEY,
    HospitalPackage_ID INT NOT NULL CONSTRAINT FK_HospitalPackageTerm_Pkg REFERENCES dbo.HospitalPackageMaster (HospitalPackage_ID) ON DELETE CASCADE,
    TermType           CHAR(1) NOT NULL CONSTRAINT CK_HospitalPackageTerm_Type CHECK (TermType IN ('I', 'E')),   -- Included / Excluded
    TermText           NVARCHAR(300) NOT NULL,
    Sort               INT NOT NULL CONSTRAINT DF_HospitalPackageTerm_Sort DEFAULT (0)
);
GO
IF OBJECT_ID(N'dbo.HospitalPackageCap', N'U') IS NULL
CREATE TABLE dbo.HospitalPackageCap
(
    HospitalPackage_ID INT NOT NULL CONSTRAINT FK_HospitalPackageCap_Pkg REFERENCES dbo.HospitalPackageMaster (HospitalPackage_ID) ON DELETE CASCADE,
    Head               VARCHAR(20) NOT NULL,       -- PHARMACY, CONSUMABLE, LAB, RADIOLOGY, PROCEDURE, OT, DOCTOR, SERVICE
    CapAmount          DECIMAL(18,2) NOT NULL CONSTRAINT CK_HospitalPackageCap_Amount CHECK (CapAmount >= 0),
    CONSTRAINT PK_HospitalPackageCap PRIMARY KEY (HospitalPackage_ID, Head)
);
GO

-- a bed day of an admission against its package: in the package, or beyond it at the extra-day rate
CREATE OR ALTER FUNCTION dbo.fn_Ipd_PackageDay (@AdmissionId INT, @AsOf DATETIME, @DayNo INT, @IsIcu BIT, @PackageId INT,
                                                @IncWard INT, @IncIcu INT, @ExtraWard DECIMAL(18,2), @ExtraIcu DECIMAL(18,2))
RETURNS TABLE
AS RETURN
(
    SELECT CAST(CASE WHEN @PackageId IS NOT NULL AND o.Ord <= CASE WHEN @IsIcu = 1 THEN @IncIcu ELSE @IncWard END THEN 1 ELSE 0 END AS BIT) AS InPkg,
           CAST(CASE WHEN @PackageId IS NOT NULL AND o.Ord > CASE WHEN @IsIcu = 1 THEN @IncIcu ELSE @IncWard END
                      AND (CASE WHEN @IsIcu = 1 THEN @ExtraIcu ELSE @ExtraWard END) > 0 THEN 1 ELSE 0 END AS BIT) AS Extra,
           CAST(CASE WHEN @IsIcu = 1 THEN @ExtraIcu ELSE @ExtraWard END AS DECIMAL(18,2)) AS ExtraRate
    FROM (SELECT CASE WHEN @PackageId IS NULL THEN 0
                      ELSE (SELECT COUNT(*) FROM dbo.fn_Ipd_BedDays(@AdmissionId, @AsOf) b2 WHERE b2.IsIcu = @IsIcu AND b2.DayNo <= @DayNo) END AS Ord) o
);
GO

CREATE OR ALTER FUNCTION dbo.fn_Ipd_PackageCover (@PackageId INT)
RETURNS TABLE
AS RETURN
(
    SELECT x.Head, CAST(MAX(x.Days) AS INT) AS Days
    FROM (SELECT CASE WHEN d.DetailHeadType IN (N'Bed', N'Room', N'Nursing') THEN 'BED' WHEN d.DetailHeadType = N'Doctor fee' THEN 'DOCTOR'
                      WHEN d.DetailHeadType = N'Procedure' THEN 'PROCEDURE' WHEN d.DetailHeadType IN (N'OT', N'Anaesthesia', N'Equipment') THEN 'OT'
                      WHEN d.DetailHeadType = N'Consumables' THEN 'CONSUMABLE' WHEN d.DetailHeadType = N'Hospital services' THEN 'SERVICE'
                      WHEN d.DetailHeadType IN (N'Pharmacy', N'Medicines') THEN 'PHARMACY' END AS Head,   -- 2632
                 CASE WHEN d.DetailHeadType IN (N'Bed', N'Room') THEN d.Quantity END AS Days
          FROM dbo.HospitalPackageDetail d WHERE d.HospitalPackage_ID = @PackageId) x
    WHERE x.Head IS NOT NULL
    GROUP BY x.Head
);
GO

CREATE OR ALTER FUNCTION dbo.fn_Ipd_AdmissionPackage (@AdmissionId INT)
RETURNS TABLE
AS RETURN
(
    SELECT a.AdmissionId, a.PackageId,
           -- 2632: the package price for the patient's room category (current bed), when the package has one and the payer pays the package rate
           CAST(CASE WHEN c.RateSource = 'PACKAGE' AND rp.Amount > 0 THEN rp.Amount ELSE c.Amount END AS DECIMAL(18,2)) AS Amount,
           CAST(CASE WHEN c.RateSource = 'PACKAGE' AND rp.Amount > 0 THEN 'ROOMCAT' ELSE c.RateSource END AS VARCHAR(10)) AS RateSource, c.Message
    FROM dbo.IpdAdmission a
    OUTER APPLY (SELECT TOP 1 InsuranceTpaId, CorporateId FROM dbo.IpdAdmissionPayer py WHERE py.AdmissionId = a.AdmissionId AND py.Seq = 1) py
    CROSS APPLY dbo.fn_Ipd_PackageCheck(a.PackageId, a.BranchId, CAST(a.AdmissionAt AS DATE), a.PayerType, py.InsuranceTpaId, py.CorporateId) c
    OUTER APPLY (SELECT TOP 1 r.Amount FROM dbo.BedMaster bm JOIN dbo.HospitalPackageRoomPrice r ON r.HospitalPackage_ID = a.PackageId AND r.BedCategoryId = bm.BedCategoryId
                 WHERE bm.BedId = a.CurrentBedId) rp
    WHERE a.AdmissionId = @AdmissionId AND a.PackageId IS NOT NULL
);
GO

CREATE OR ALTER FUNCTION dbo.fn_Ipd_BillLines (@AdmissionId INT, @AsOf DATETIME)
RETURNS TABLE
AS RETURN
(
    WITH adm AS
    (
        SELECT a.AdmissionId, a.BillId, a.PackageId, a.AdmissionAt,
               (SELECT MAX(pc.Days) FROM dbo.fn_Ipd_PackageCover(a.PackageId) pc WHERE pc.Head = 'BED') AS PkgDays,
               -- 2632: length of stay - ward / ICU days in the package (ward: else the Bed line's quantity) and the rate of a day beyond
               COALESCE(hp.IncludedWardDays, (SELECT MAX(pc.Days) FROM dbo.fn_Ipd_PackageCover(a.PackageId) pc WHERE pc.Head = 'BED'), 0) AS IncWard,
               ISNULL(hp.IncludedIcuDays, 0) AS IncIcu, ISNULL(hp.ExtraWardDayRate, 0) AS ExtraWard, ISNULL(hp.ExtraIcuDayRate, 0) AS ExtraIcu
        FROM dbo.IpdAdmission a LEFT JOIN dbo.HospitalPackageMaster hp ON hp.HospitalPackage_ID = a.PackageId
        WHERE a.AdmissionId = @AdmissionId
    )
    -- bed days (live) priced from the Bed / Room Tariff
    SELECT CAST(CONCAT('B', bd.DayNo, '-', v.Code) AS NVARCHAR(40)) AS LineKey,
           CAST(CASE WHEN bd.IsIcu = 1 THEN 'ICU' ELSE 'BED' END AS VARCHAR(20)) AS Head,
           CAST(bd.DayDate AS DATETIME) AS ChargeAt, CAST(v.Code AS NVARCHAR(50)) AS ItemCode,
           CAST(CASE WHEN bd.NoTariff = 1 AND pk.InPkg = 0 THEN N'No bed tariff for ' + ISNULL(bd.BedCategoryName, N'this bed')
                     WHEN bd.NoTariff = 1 THEN N'Bed (in package)' ELSE v.Name END AS NVARCHAR(250)) AS ItemName,
           CAST(CONCAT(N'Day ', bd.DayNo, N' · ', bd.WardName, N' / ', bd.RoomNumber, N' / ', bd.BedNumber) AS NVARCHAR(300)) AS Detail,
           CAST(NULL AS NVARCHAR(150)) AS DoctorName,
           CAST(1 AS DECIMAL(18,3)) AS Qty, v.Amount AS Rate,
           CAST(CASE WHEN pk.InPkg = 1 THEN 0 ELSE v.Amount END AS DECIMAL(18,2)) AS Gross, CAST(0 AS DECIMAL(18,2)) AS Discount,
           CAST(CASE WHEN pk.InPkg = 1 THEN 0 ELSE bd.GstPercent END AS DECIMAL(5,2)) AS GstPercent,
           CAST(CASE WHEN pk.InPkg = 1 THEN 0 ELSE ROUND(v.Amount * bd.GstPercent / 100, 2) END AS DECIMAL(18,2)) AS GstAmount,
           CAST(CASE WHEN pk.InPkg = 1 THEN 0 ELSE v.Amount + ROUND(v.Amount * bd.GstPercent / 100, 2) END AS DECIMAL(18,2)) AS Net,
           CAST('ACCRUED' AS VARCHAR(10)) AS Status, CAST('IPD' AS VARCHAR(10)) AS SourceModule, CAST(NULL AS NVARCHAR(50)) AS SourceNo,
           CAST(pk.InPkg AS BIT) AS IsPackageItem, CAST(CASE WHEN pk.InPkg = 1 THEN 0 ELSE bd.NoTariff END AS BIT) AS NoTariff, bd.UsedFallback, bd.DayNo, v.Sort
    FROM adm
    CROSS APPLY dbo.fn_Ipd_BedDays(@AdmissionId, @AsOf) bd
    CROSS APPLY dbo.fn_Ipd_PackageDay(@AdmissionId, @AsOf, bd.DayNo, bd.IsIcu, adm.PackageId, adm.IncWard, adm.IncIcu, adm.ExtraWard, adm.ExtraIcu) pk
    CROSS APPLY (VALUES ('ROOM', N'Room Rent', bd.RoomCharge, 1), ('BED', N'Bed Charge', bd.BedCharge, 2),
                        ('NURSING', N'Nursing Charge', bd.NursingCharge, 3), ('RMO', N'RMO Charge', bd.RmoCharge, 4), ('ATTENDANT', N'Attendant Charge', bd.AttendantCharge, 5),
                        ('ISOLATION', N'Isolation Charge', bd.IsolationCharge, 6), ('NOTARIFF', N'', CAST(0 AS DECIMAL(18,2)), 7)) v (Code, Name, Amount, Sort)
    WHERE adm.BillId IS NULL AND bd.IcuTariffId IS NULL AND pk.Extra = 0
      AND ((bd.NoTariff = 0 AND v.Code <> 'NOTARIFF' AND v.Amount > 0) OR (bd.NoTariff = 1 AND v.Code = 'NOTARIFF'))

    UNION ALL
    -- ICU days (live) priced from the ICU tariff: mandatory heads every day, optional heads on days the device was in use;
    -- a head not billed "Per Day" only once, on the first ICU day it applies
    SELECT CAST(CONCAT('I', bd.DayNo, '-', dt.IcuTariffDetailId) AS NVARCHAR(40)), CAST('ICU' AS VARCHAR(20)), CAST(bd.DayDate AS DATETIME),
           CAST(dt.RateHeadCode AS NVARCHAR(50)), CAST(dt.RateHeadName AS NVARCHAR(250)),
           CAST(CONCAT(N'Day ', bd.DayNo, N' · ', bd.IcuName, N' · ', bd.RoomNumber, N' / ', bd.BedNumber) AS NVARCHAR(300)),
           CAST(NULL AS NVARCHAR(150)), CAST(1 AS DECIMAL(18,3)), CAST(dt.RateAmount AS DECIMAL(18,2)),
           CAST(CASE WHEN pk.InPkg = 1 THEN 0 ELSE dt.RateAmount END AS DECIMAL(18,2)),
           CAST(0 AS DECIMAL(18,2)), CAST(0 AS DECIMAL(5,2)), CAST(0 AS DECIMAL(18,2)), CAST(CASE WHEN pk.InPkg = 1 THEN 0 ELSE dt.RateAmount END AS DECIMAL(18,2)),
           CAST('ACCRUED' AS VARCHAR(10)), CAST('IPD' AS VARCHAR(10)), CAST(NULL AS NVARCHAR(50)), CAST(pk.InPkg AS BIT), CAST(0 AS BIT), bd.UsedFallback, bd.DayNo,
           10 + ISNULL(dt.DisplayOrder, 0)
    FROM adm
    CROSS APPLY dbo.fn_Ipd_BedDays(@AdmissionId, @AsOf) bd
    CROSS APPLY dbo.fn_Ipd_PackageDay(@AdmissionId, @AsOf, bd.DayNo, bd.IsIcu, adm.PackageId, adm.IncWard, adm.IncIcu, adm.ExtraWard, adm.ExtraIcu) pk
    JOIN dbo.IcuTariffDetail dt ON dt.IcuTariffId = bd.IcuTariffId AND dt.RateAmount > 0
    WHERE adm.BillId IS NULL AND bd.IcuTariffId IS NOT NULL AND pk.Extra = 0
      AND (dt.IsMandatory = 1
           OR EXISTS (SELECT 1 FROM dbo.IpdIcuDevice dv WHERE dv.AdmissionId = @AdmissionId AND dv.Status = 'ACTIVE' AND dv.HeadCode = dt.RateHeadCode
                      AND dv.StartAt < DATEADD(DAY, 1, CAST(bd.DayDate AS DATETIME)) AND (dv.StopAt IS NULL OR dv.StopAt > CAST(bd.DayDate AS DATETIME))
                      AND dv.StartAt <= @AsOf))
      AND (ISNULL(dt.BillingFrequency, N'Per Day') IN (N'Per Day', N'Daily', N'Day')
           OR bd.DayNo = (SELECT MIN(b2.DayNo) FROM dbo.fn_Ipd_BedDays(@AdmissionId, @AsOf) b2
                          WHERE b2.IcuTariffId IS NOT NULL
                            AND (dt.IsMandatory = 1
                                 OR EXISTS (SELECT 1 FROM dbo.IpdIcuDevice dv WHERE dv.AdmissionId = @AdmissionId AND dv.Status = 'ACTIVE' AND dv.HeadCode = dt.RateHeadCode
                                            AND dv.StartAt < DATEADD(DAY, 1, CAST(b2.DayDate AS DATETIME)) AND (dv.StopAt IS NULL OR dv.StopAt > CAST(b2.DayDate AS DATETIME))))))

    UNION ALL
    -- 2632: a day beyond the package's length of stay at the package's extra-day rate (instead of the room / ICU tariff)
    SELECT CAST(CONCAT('X', bd.DayNo) AS NVARCHAR(40)), CAST(CASE WHEN bd.IsIcu = 1 THEN 'ICU' ELSE 'BED' END AS VARCHAR(20)), CAST(bd.DayDate AS DATETIME),
           CAST('EXTRADAY' AS NVARCHAR(50)), CAST(CASE WHEN bd.IsIcu = 1 THEN N'Extra ICU day (beyond package)' ELSE N'Extra day (beyond package)' END AS NVARCHAR(250)),
           CAST(CONCAT(N'Day ', bd.DayNo, N' · ', bd.WardName, N' / ', bd.RoomNumber, N' / ', bd.BedNumber) AS NVARCHAR(300)), CAST(NULL AS NVARCHAR(150)),
           CAST(1 AS DECIMAL(18,3)), pk.ExtraRate, pk.ExtraRate, CAST(0 AS DECIMAL(18,2)), CAST(0 AS DECIMAL(5,2)), CAST(0 AS DECIMAL(18,2)), pk.ExtraRate,
           CAST('ACCRUED' AS VARCHAR(10)), CAST('IPD' AS VARCHAR(10)), CAST(NULL AS NVARCHAR(50)), CAST(0 AS BIT), CAST(0 AS BIT), CAST(0 AS BIT), bd.DayNo, 0
    FROM adm
    CROSS APPLY dbo.fn_Ipd_BedDays(@AdmissionId, @AsOf) bd
    CROSS APPLY dbo.fn_Ipd_PackageDay(@AdmissionId, @AsOf, bd.DayNo, bd.IsIcu, adm.PackageId, adm.IncWard, adm.IncIcu, adm.ExtraWard, adm.ExtraIcu) pk
    WHERE adm.BillId IS NULL AND pk.Extra = 1

    UNION ALL
    -- 2632: a head in the package only up to its limit (e.g. pharmacy up to 8,000): what was used above it is billed
    SELECT CAST(CONCAT('CAP-', cp.Head) AS NVARCHAR(40)), cp.Head, @AsOf, CAST('PKGLIMIT' AS NVARCHAR(50)),
           CAST(CONCAT(N'Above package limit - ', cp.Head) AS NVARCHAR(250)),
           CAST(CONCAT(N'Used ', FORMAT(u.Used, 'N2'), N', included up to ', FORMAT(cp.CapAmount, 'N2')) AS NVARCHAR(300)), CAST(NULL AS NVARCHAR(150)),
           CAST(1 AS DECIMAL(18,3)), CAST(u.Used - cp.CapAmount AS DECIMAL(18,2)), CAST(u.Used - cp.CapAmount AS DECIMAL(18,2)), CAST(0 AS DECIMAL(18,2)),
           CAST(0 AS DECIMAL(5,2)), CAST(0 AS DECIMAL(18,2)), CAST(u.Used - cp.CapAmount AS DECIMAL(18,2)),
           CAST('ACCRUED' AS VARCHAR(10)), CAST('IPD' AS VARCHAR(10)), CAST(NULL AS NVARCHAR(50)), CAST(0 AS BIT), CAST(0 AS BIT), CAST(0 AS BIT), CAST(NULL AS INT), 90
    FROM adm
    JOIN dbo.HospitalPackageCap cp ON cp.HospitalPackage_ID = adm.PackageId AND cp.CapAmount >= 0
    CROSS APPLY (SELECT CAST(ISNULL(SUM(ROUND(c.Qty * c.Rate, 2) - ISNULL(c.ListDiscount, 0)), 0) AS DECIMAL(18,2)) AS Used
                 FROM dbo.IpdCharge c WHERE c.AdmissionId = adm.AdmissionId AND c.Status = 'POSTED' AND c.IsPackageItem = 1
                   AND c.Head = cp.Head AND c.ChargeAt <= @AsOf) u
    WHERE adm.BillId IS NULL AND u.Used > cp.CapAmount

    UNION ALL
    -- the package amount (live, once)
    SELECT CAST('PKG' AS NVARCHAR(40)), CAST('PACKAGE' AS VARCHAR(20)), adm.AdmissionAt, CAST(p.Package_Code AS NVARCHAR(50)), CAST(p.Package_Name AS NVARCHAR(250)),
           CAST(N'Package' AS NVARCHAR(300)), CAST(NULL AS NVARCHAR(150)), CAST(1 AS DECIMAL(18,3)), CAST(ISNULL(pr.Amount, p.TotalPackageAmount) AS DECIMAL(18,2)),
           CAST(ISNULL(pr.Amount, p.TotalPackageAmount) AS DECIMAL(18,2)), CAST(0 AS DECIMAL(18,2)), CAST(0 AS DECIMAL(5,2)), CAST(0 AS DECIMAL(18,2)),
           CAST(ISNULL(pr.Amount, p.TotalPackageAmount) AS DECIMAL(18,2)), CAST('ACCRUED' AS VARCHAR(10)), CAST('IPD' AS VARCHAR(10)), CAST(NULL AS NVARCHAR(50)),
           CAST(0 AS BIT), CAST(0 AS BIT), CAST(0 AS BIT), CAST(NULL AS INT), 0
    FROM adm JOIN dbo.HospitalPackageMaster p ON p.HospitalPackage_ID = adm.PackageId
    OUTER APPLY (SELECT Amount FROM dbo.fn_Ipd_AdmissionPackage(adm.AdmissionId)) pr   -- 2577: the payer's agreed package rate
    WHERE adm.BillId IS NULL AND adm.AdmissionAt <= @AsOf

    UNION ALL
    -- posted charges (live)
    SELECT CAST(CONCAT('C', c.ChargeId) AS NVARCHAR(40)), c.Head, c.ChargeAt, c.ItemCode, c.ItemName,
           CAST(CASE WHEN c.SourceNo IS NOT NULL THEN CONCAT(c.SourceModule, N' ', c.SourceNo) ELSE c.Remarks END AS NVARCHAR(300)),
           CAST(doc.FullName AS NVARCHAR(150)),
           c.Qty, c.Rate, c.Gross, c.Discount, c.GstPercent, c.GstAmount, c.Net,
           CAST('POSTED' AS VARCHAR(10)), c.SourceModule, c.SourceNo, c.IsPackageItem, CAST(0 AS BIT), CAST(0 AS BIT), CAST(NULL AS INT), 0
    FROM adm
    JOIN dbo.IpdCharge c ON c.AdmissionId = adm.AdmissionId AND c.Status = 'POSTED' AND c.ChargeAt <= @AsOf
    LEFT JOIN dbo.DoctorMaster doc ON doc.DoctorId = c.DoctorId
    WHERE adm.BillId IS NULL

    UNION ALL
    -- the final bill: its frozen lines
    SELECT l.LineKey, l.Head, l.ChargeAt, l.ItemCode, l.ItemName, l.Detail, l.DoctorName, l.Qty, l.Rate, l.Gross,
           CAST(l.ItemDiscount + l.BillDiscount AS DECIMAL(18,2)), l.GstPercent, l.GstAmount, l.Net,
           CAST('BILLED' AS VARCHAR(10)), l.SourceModule, l.SourceNo, l.IsPackageItem, CAST(0 AS BIT), CAST(0 AS BIT), l.DayNo, l.Sort
    FROM adm JOIN dbo.IpdBillLine l ON l.BillId = adm.BillId

    UNION ALL
    SELECT CAST('ROUNDOFF' AS NVARCHAR(40)), CAST('ADJUST' AS VARCHAR(20)), b.BillUpToAt, CAST(NULL AS NVARCHAR(50)), CAST(N'Round off' AS NVARCHAR(250)),
           CAST(NULL AS NVARCHAR(300)), CAST(NULL AS NVARCHAR(150)), CAST(1 AS DECIMAL(18,3)), b.RoundOff, CAST(0 AS DECIMAL(18,2)), CAST(0 AS DECIMAL(18,2)),
           CAST(0 AS DECIMAL(5,2)), CAST(0 AS DECIMAL(18,2)), b.RoundOff, CAST('BILLED' AS VARCHAR(10)), CAST('IPD' AS VARCHAR(10)), b.BillNo,
           CAST(0 AS BIT), CAST(0 AS BIT), CAST(0 AS BIT), CAST(NULL AS INT), 0
    FROM adm JOIN dbo.IpdBill b ON b.BillId = adm.BillId WHERE b.RoundOff <> 0
);
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2632: Hospital Package Master - pages, room-category price, length of stay, extra days, inclusions / exclusions, head limits.';
GO
