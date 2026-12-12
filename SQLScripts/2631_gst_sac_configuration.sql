-- ============================================================================
-- Migration: 2631_gst_sac_configuration.sql
-- Description: one GST & SAC Configuration for IPD (Settings > GST & SAC Configuration, page SETTINGS.GSTSAC)
--   TaxCodeMaster      the tax codes: SAC, description, GST %, exempt, valid from / to (per company)
--   GstCategory        the IPD bill heads (OPD / LAB keep their own GST setup)
--   GstCategoryMap     each category's tax code; ApplyGst = 1: bills take the GST % from it (else the masters' own GST %
--                      stays and the SAC is used for printing only). Seeded with ApplyGst = 0 - no bill amount changes
--                      until a category is switched on.
--   GstItemOverride    one item (by its code) with its own tax code, e.g. a cosmetic procedure at 18 %
--   fn_GstFor / fn_GstSac  the tax of a category / item; IPD: usp_Ipd_PostCharge uses the GST % when switched on;
--                      usp_Api_IpdBill_Get returns each bill line's SacCode. Pharmacy keeps its HSN setup (PhHsn).
--   HospitalSettings.IpdGstEnabled  per branch: 0 = no GST on IPD bills (charges and room rent at 0 %); default 1 (as before).
--   Re-runnable.
-- ============================================================================
SET NOCOUNT ON;
GO

IF OBJECT_ID(N'dbo.TaxCodeMaster', N'U') IS NULL
CREATE TABLE dbo.TaxCodeMaster
(
    TaxCodeId     INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_TaxCodeMaster PRIMARY KEY,
    CompanyId     INT           NOT NULL,
    SacCode       NVARCHAR(10)  NOT NULL,
    Description   NVARCHAR(200) NOT NULL,
    GstPercent    DECIMAL(5,2)  NOT NULL CONSTRAINT DF_TaxCodeMaster_Gst DEFAULT (0),
    IsExempt      BIT           NOT NULL CONSTRAINT DF_TaxCodeMaster_Exempt DEFAULT (0),
    ValidFrom     DATE          NULL,
    ValidTo       DATE          NULL,
    IsActive      BIT           NOT NULL CONSTRAINT DF_TaxCodeMaster_Active DEFAULT (1),
    CreatedBy     INT NULL, CreatedDate DATETIME NOT NULL CONSTRAINT DF_TaxCodeMaster_Created DEFAULT (GETDATE()),
    ModifiedBy    INT NULL, ModifiedDate DATETIME NULL,
    CONSTRAINT CK_TaxCodeMaster_Gst CHECK (GstPercent BETWEEN 0 AND 28)
);
GO
IF OBJECT_ID(N'dbo.GstCategory', N'U') IS NULL
CREATE TABLE dbo.GstCategory
(
    CategoryCode  VARCHAR(30)   NOT NULL CONSTRAINT PK_GstCategory PRIMARY KEY,
    Module        VARCHAR(20)   NOT NULL,
    Title         NVARCHAR(100) NOT NULL,
    Sort          INT           NOT NULL,
    GstFromConfig BIT           NOT NULL CONSTRAINT DF_GstCategory_FromConfig DEFAULT (0)   -- 1: billing can apply its GST % (IPD now)
);
GO
IF OBJECT_ID(N'dbo.GstCategoryMap', N'U') IS NULL
CREATE TABLE dbo.GstCategoryMap
(
    CompanyId     INT          NOT NULL,
    CategoryCode  VARCHAR(30)  NOT NULL CONSTRAINT FK_GstCategoryMap_Cat REFERENCES dbo.GstCategory (CategoryCode),
    TaxCodeId     INT          NULL CONSTRAINT FK_GstCategoryMap_Tax REFERENCES dbo.TaxCodeMaster (TaxCodeId),
    ApplyGst      BIT          NOT NULL CONSTRAINT DF_GstCategoryMap_Apply DEFAULT (0),
    ModifiedBy    INT NULL, ModifiedDate DATETIME NULL,
    CONSTRAINT PK_GstCategoryMap PRIMARY KEY (CompanyId, CategoryCode)
);
GO
IF OBJECT_ID(N'dbo.GstItemOverride', N'U') IS NULL
CREATE TABLE dbo.GstItemOverride
(
    OverrideId    INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_GstItemOverride PRIMARY KEY,
    CompanyId     INT           NOT NULL,
    CategoryCode  VARCHAR(30)   NOT NULL CONSTRAINT FK_GstItemOverride_Cat REFERENCES dbo.GstCategory (CategoryCode),
    ItemCode      NVARCHAR(50)  NOT NULL,
    ItemName      NVARCHAR(250) NULL,
    TaxCodeId     INT           NOT NULL CONSTRAINT FK_GstItemOverride_Tax REFERENCES dbo.TaxCodeMaster (TaxCodeId),
    IsActive      BIT           NOT NULL CONSTRAINT DF_GstItemOverride_Active DEFAULT (1),
    CreatedBy     INT NULL, CreatedDate DATETIME NOT NULL CONSTRAINT DF_GstItemOverride_Created DEFAULT (GETDATE()),
    CONSTRAINT UQ_GstItemOverride UNIQUE (CompanyId, CategoryCode, ItemCode)
);
GO

-- the branch's choice: charge GST on IPD bills or not (many hospitals do not; healthcare services are exempt)
IF COL_LENGTH('dbo.HospitalSettings', 'IpdGstEnabled') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD IpdGstEnabled BIT NOT NULL CONSTRAINT DF_HospitalSettings_IpdGstEnabled DEFAULT (1);
GO

-- categories ------------------------------------------------------------------------------------------------------
MERGE dbo.GstCategory AS t
USING (VALUES
    ('IPD_BED', 'IPD', N'Room / bed rent', 10, 1), ('IPD_ICU', 'IPD', N'ICU charges', 20, 1),
    ('IPD_DOCTOR', 'IPD', N'Doctor visits / fees', 30, 1), ('IPD_PROCEDURE', 'IPD', N'Procedures', 40, 1),
    ('IPD_OT', 'IPD', N'OT / surgery', 50, 1), ('IPD_LAB', 'IPD', N'Laboratory', 60, 1), ('IPD_RADIOLOGY', 'IPD', N'Radiology / imaging', 70, 1),
    ('IPD_PHARMACY', 'IPD', N'Pharmacy (IPD issues)', 80, 1), ('IPD_CONSUMABLE', 'IPD', N'Consumables', 90, 1),
    ('IPD_SERVICE', 'IPD', N'Hospital services', 100, 1), ('IPD_PACKAGE', 'IPD', N'Packages', 110, 1)
) AS s (CategoryCode, Module, Title, Sort, GstFromConfig)
ON t.CategoryCode = s.CategoryCode
WHEN MATCHED THEN UPDATE SET Module = s.Module, Title = s.Title, Sort = s.Sort, GstFromConfig = s.GstFromConfig
WHEN NOT MATCHED THEN INSERT (CategoryCode, Module, Title, Sort, GstFromConfig) VALUES (s.CategoryCode, s.Module, s.Title, s.Sort, s.GstFromConfig);
GO
-- IPD only (OPD / LAB keep their own GST setup): categories of other modules are taken out
DELETE o FROM dbo.GstItemOverride o JOIN dbo.GstCategory g ON g.CategoryCode = o.CategoryCode WHERE g.Module <> 'IPD';
DELETE m FROM dbo.GstCategoryMap m JOIN dbo.GstCategory g ON g.CategoryCode = m.CategoryCode WHERE g.Module <> 'IPD';
DELETE FROM dbo.GstCategory WHERE Module <> 'IPD';
GO

-- starter tax codes for every company (SAC 9993 human health services; healthcare services are exempt, notification
-- 12/2017 - Central Tax (Rate)); room rent above the threshold is 5 % (kept on the room tariff and the threshold setting)
INSERT dbo.TaxCodeMaster (CompanyId, SacCode, Description, GstPercent, IsExempt)
SELECT co.CompanyId, s.Sac, s.Descr, s.Gst, s.Exempt
FROM dbo.CompanyMaster co
CROSS JOIN (VALUES
    (N'999311', N'Inpatient services (healthcare - exempt)', 0, 1),
    (N'999312', N'Medical and dental services (healthcare - exempt)', 0, 1),
    (N'999316', N'Medical laboratory and diagnostic imaging services (exempt)', 0, 1),
    (N'999319', N'Other human health services (exempt)', 0, 1),
    (N'999311', N'Room rent above the daily threshold (5 %)', 5, 0),
    (N'999319', N'Cosmetic / non-medical services (18 %)', 18, 0)
) s (Sac, Descr, Gst, Exempt)
WHERE NOT EXISTS (SELECT 1 FROM dbo.TaxCodeMaster x WHERE x.CompanyId = co.CompanyId AND x.SacCode = s.Sac AND x.Description = s.Descr);
GO

-- each category of each company: its default tax code (ApplyGst off - nothing changes in bills until switched on)
INSERT dbo.GstCategoryMap (CompanyId, CategoryCode, TaxCodeId, ApplyGst)
SELECT co.CompanyId, c.CategoryCode,
       (SELECT TOP 1 x.TaxCodeId FROM dbo.TaxCodeMaster x WHERE x.CompanyId = co.CompanyId AND x.IsExempt = 1 AND x.SacCode =
            CASE WHEN c.CategoryCode = 'IPD_DOCTOR' THEN N'999312'
                 WHEN c.CategoryCode IN ('IPD_LAB', 'IPD_RADIOLOGY') THEN N'999316'
                 WHEN c.CategoryCode = 'IPD_SERVICE' THEN N'999319'
                 ELSE N'999311' END ORDER BY x.TaxCodeId),
       0
FROM dbo.CompanyMaster co CROSS JOIN dbo.GstCategory c
WHERE NOT EXISTS (SELECT 1 FROM dbo.GstCategoryMap m WHERE m.CompanyId = co.CompanyId AND m.CategoryCode = c.CategoryCode);
GO

-- the tax of an item of a category: its override, else the category's tax code; GstPercent 0 when exempt ---------------
CREATE OR ALTER FUNCTION dbo.fn_GstFor (@CompanyId INT, @CategoryCode VARCHAR(30), @ItemCode NVARCHAR(50))
RETURNS TABLE
AS RETURN
(
    SELECT TOP 1 t.TaxCodeId, t.SacCode, CAST(CASE WHEN t.IsExempt = 1 THEN 0 ELSE t.GstPercent END AS DECIMAL(5,2)) AS GstPercent,
           t.IsExempt, CAST(ISNULL(m.ApplyGst, 0) AS BIT) AS ApplyGst, x.Src
    FROM (SELECT o.TaxCodeId, 0 AS Src FROM dbo.GstItemOverride o
          WHERE o.CompanyId = @CompanyId AND o.CategoryCode = @CategoryCode AND o.ItemCode = @ItemCode AND o.IsActive = 1
          UNION ALL
          SELECT cm.TaxCodeId, 1 FROM dbo.GstCategoryMap cm WHERE cm.CompanyId = @CompanyId AND cm.CategoryCode = @CategoryCode) x
    JOIN dbo.TaxCodeMaster t ON t.TaxCodeId = x.TaxCodeId AND t.IsActive = 1
         AND (t.ValidFrom IS NULL OR t.ValidFrom <= CAST(GETDATE() AS DATE)) AND (t.ValidTo IS NULL OR t.ValidTo >= CAST(GETDATE() AS DATE))
    LEFT JOIN dbo.GstCategoryMap m ON m.CompanyId = @CompanyId AND m.CategoryCode = @CategoryCode
    ORDER BY x.Src
);
GO

CREATE OR ALTER FUNCTION dbo.fn_GstSac (@CompanyId INT, @CategoryCode VARCHAR(30), @ItemCode NVARCHAR(50))
RETURNS NVARCHAR(10)
AS
BEGIN
    RETURN (SELECT TOP 1 SacCode FROM dbo.fn_GstFor(@CompanyId, @CategoryCode, @ItemCode));
END
GO

-- IPD: a charge takes its GST % from the configuration when its category is switched on ------------------------------
CREATE OR ALTER PROCEDURE dbo.usp_Ipd_PostCharge
    @AdmissionId INT, @UserId INT, @Head VARCHAR(20), @ItemCode NVARCHAR(50) = NULL, @ItemName NVARCHAR(250),
    @SourceModule VARCHAR(10) = 'IPD', @SourceId INT = NULL, @SourceNo NVARCHAR(50) = NULL, @DoctorId INT = NULL, @ChargeAt DATETIME,
    @Qty DECIMAL(18,3), @Rate DECIMAL(18,2), @Discount DECIMAL(18,2) = 0, @GstPercent DECIMAL(5,2) = 0, @Remarks NVARCHAR(300) = NULL,
    @ExcludePackage BIT = 0, @MasterRate DECIMAL(18,2) = NULL, @RefKind VARCHAR(10) = NULL, @RefId INT = NULL,
    @ChargeId BIGINT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @open BIT, @status VARCHAR(20), @admAt DATETIME, @bill INT;
    SELECT @open = IsOpen, @status = Status, @admAt = AdmissionAt, @bill = BillId FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId;
    IF @open IS NULL THROW 54901, 'The admission was not found.', 1;
    IF @open = 0 OR @status NOT IN ('ADMITTED', 'DISCHARGE_ADVISED') OR @bill IS NOT NULL
        THROW 54902, 'Charges can be added only before the final bill (cancel the bill to add more).', 1;
    IF @Head NOT IN ('DOCTOR', 'LAB', 'RADIOLOGY', 'PHARMACY', 'CONSUMABLE', 'PROCEDURE', 'OT', 'SERVICE') THROW 54903, 'Choose the bill head of the charge.', 1;
    IF NULLIF(LTRIM(RTRIM(@ItemName)), N'') IS NULL THROW 54904, 'Enter the name of the charge.', 1;
    IF ISNULL(@Qty, 0) <= 0 THROW 54905, 'The quantity must be more than zero.', 1;
    IF ISNULL(@Rate, -1) < 0 THROW 54906, 'The rate cannot be negative.', 1;
    IF @ChargeAt < @admAt THROW 54907, 'The charge cannot be dated before the admission.', 1;
    IF @ChargeAt > DATEADD(MINUTE, 5, GETDATE()) THROW 54908, 'The charge cannot be dated in the future.', 1;
    -- 2631: GST & SAC Configuration - a category set to "apply GST" gives the GST % of its tax code (item override first)
    DECLARE @cfgGst DECIMAL(5,2);
    SELECT @cfgGst = g.GstPercent
    FROM dbo.IpdAdmission a
    JOIN dbo.Branchmaster b ON b.BranchID = a.BranchId
    CROSS APPLY dbo.fn_GstFor(b.CompanyId, 'IPD_' + @Head, @ItemCode) g
    WHERE a.AdmissionId = @AdmissionId AND g.ApplyGst = 1;
    IF @cfgGst IS NOT NULL SET @GstPercent = @cfgGst;
    -- the branch does not charge GST on IPD bills (Hospital Settings IpdGstEnabled = 0): every charge at 0 %
    IF EXISTS (SELECT 1 FROM dbo.IpdAdmission a JOIN dbo.HospitalSettings hs ON hs.BranchID = a.BranchId
               WHERE a.AdmissionId = @AdmissionId AND hs.IpdGstEnabled = 0) SET @GstPercent = 0;
    IF @GstPercent < 0 OR @GstPercent > 28 THROW 54909, 'GST % must be between 0 and 28.', 1;
    DECLARE @gross DECIMAL(18,2) = ROUND(@Qty * @Rate, 2);
    SET @Discount = ISNULL(@Discount, 0);
    IF @Discount < 0 OR @Discount > @gross THROW 54910, 'The discount cannot be more than the amount.', 1;
    DECLARE @pkg BIT = CASE WHEN ISNULL(@ExcludePackage, 0) = 0 THEN dbo.fn_Ipd_InPackage(@AdmissionId, @Head) ELSE 0 END;
    DECLARE @g DECIMAL(18,2) = CASE WHEN @pkg = 1 THEN 0 ELSE @gross END, @d DECIMAL(18,2) = CASE WHEN @pkg = 1 THEN 0 ELSE @Discount END;
    DECLARE @gst DECIMAL(18,2) = ROUND((@g - @d) * CASE WHEN @pkg = 1 THEN 0 ELSE @GstPercent END / 100, 2);
    INSERT dbo.IpdCharge (AdmissionId, ChargeAt, Head, ItemCode, ItemName, SourceModule, SourceId, SourceNo, DoctorId, Qty, Rate, Gross, Discount, GstPercent, GstAmount, Net,
           IsPackageItem, Status, Remarks, CreatedBy, ListDiscount, ExcludePackage, MasterRate, RefKind, RefId)
    VALUES (@AdmissionId, @ChargeAt, @Head, @ItemCode, LTRIM(RTRIM(@ItemName)), ISNULL(@SourceModule, 'IPD'), @SourceId, @SourceNo, @DoctorId, @Qty, @Rate, @g, @d,
            CASE WHEN @pkg = 1 THEN 0 ELSE @GstPercent END, @gst, @g - @d + @gst, @pkg, 'POSTED', NULLIF(LTRIM(RTRIM(@Remarks)), N''), @UserId,
            @Discount, ISNULL(@ExcludePackage, 0), @MasterRate, @RefKind, @RefId);
    SET @ChargeId = SCOPE_IDENTITY();
END;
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
         AND t.TariffCategoryId IN (@TariffCategoryId, ISNULL(s.IpdDefaultTariffCategoryId, @TariffCategoryId))
         AND t.EffectiveFrom <= @OnDate AND (t.EffectiveTo IS NULL OR t.EffectiveTo >= @OnDate)
    WHERE b.BedId = @BedId
    ORDER BY CASE WHEN t.TariffCategoryId = @TariffCategoryId THEN 0 ELSE 1 END,
             CASE WHEN t.RoomId = b.RoomId THEN 0 WHEN t.WardId = b.WardId THEN 1 ELSE 2 END,
             t.EffectiveFrom DESC, t.BedRateId DESC
);
GO

-- IPD bill: each line's SAC from the configuration
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdBill_Get @CompanyId INT, @BillId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @adm INT = (SELECT AdmissionId FROM dbo.IpdBill WHERE BillId = @BillId AND CompanyId = @CompanyId);
    IF @adm IS NULL RETURN;
    DECLARE @pa DECIMAL(18,2) = (SELECT AdjNet FROM dbo.fn_Ipd_PostBillAdj(@adm));
    SELECT b.*, CAST((b.Net - b.PayerShare + b.PayerToPatient) AS DECIMAL(18,2)) AS PatientShare, CAST(b.PayerShare - b.PayerToPatient AS DECIMAL(18,2)) AS PayerShareNow,
           tpa.Name AS PayerName, pa.PreAuthNo, pa.TpaRefNo, cl.ClaimNo, u.FullName AS CreatedByName, uc.FullName AS CancelledByName, mo.NetAdvance AS AdvanceHeld, mo.AdvanceTotal, mo.RefundTotal, mo.SettleTotal,
           @pa AS PostBillAdjustments,
           CAST(CASE WHEN b.Status = 'FINAL' AND (b.Net - b.PayerShare + b.PayerToPatient) + @pa - mo.NetAdvance > 0 THEN (b.Net - b.PayerShare + b.PayerToPatient) + @pa - mo.NetAdvance ELSE 0 END AS DECIMAL(18,2)) AS BalanceDue,
           CAST(CASE WHEN b.Status = 'FINAL' AND mo.NetAdvance - (b.Net - b.PayerShare + b.PayerToPatient) - @pa > 0 THEN mo.NetAdvance - (b.Net - b.PayerShare + b.PayerToPatient) - @pa ELSE 0 END AS DECIMAL(18,2)) AS RefundDue,
           s.HotelName AS HospitalName, s.Address AS HospitalAddress, s.ContactNumber1 AS HospitalPhone, s.EmailAddress AS HospitalEmail, s.GSTCode AS HospitalGstin
    FROM dbo.IpdBill b
    LEFT JOIN dbo.Users u ON u.Id = b.CreatedBy LEFT JOIN dbo.Users uc ON uc.Id = b.CancelledBy
    LEFT JOIN dbo.HospitalSettings s ON s.BranchID = b.BranchId
    LEFT JOIN dbo.InsuranceTPAMaster tpa ON tpa.InsuranceTPA_ID = b.InsuranceTpaId
    LEFT JOIN dbo.IpdPreAuth pa ON pa.PreAuthId = b.PreAuthId
    LEFT JOIN dbo.IpdClaim cl ON cl.BillId = b.BillId AND cl.IsLive = 1
    CROSS APPLY dbo.fn_Ipd_Money(b.AdmissionId) mo
    WHERE b.BillId = @BillId;
    SELECT h.*, pbm.BeneficiaryId FROM dbo.fn_Ipd_AdmissionHeader(@CompanyId, @adm) h
    LEFT JOIN dbo.PatientMaster pbm ON pbm.PatientId = h.PatientId;
    SELECT l.*, hd.HeadName, hd.Sort AS HeadSort,
           dbo.fn_GstSac(bm.CompanyId, 'IPD_' + l.Head, l.ItemCode) AS SacCode   -- 2631: GST & SAC Configuration
    FROM dbo.IpdBillLine l LEFT JOIN dbo.fn_Ipd_Heads() hd ON hd.Head = l.Head
    LEFT JOIN dbo.IpdBill bb ON bb.BillId = l.BillId LEFT JOIN dbo.Branchmaster bm ON bm.BranchID = bb.BranchId
    WHERE l.BillId = @BillId ORDER BY hd.Sort, l.ChargeAt, l.DayNo, l.Sort, l.BillLineId;
    SELECT hd.Head, hd.HeadName, hd.Sort, COUNT(*) AS Lines, SUM(l.Gross) AS Gross, SUM(l.ItemDiscount + l.BillDiscount) AS Discount, SUM(l.GstAmount) AS Gst, SUM(l.Net) AS Net
    FROM dbo.IpdBillLine l JOIN dbo.fn_Ipd_Heads() hd ON hd.Head = l.Head WHERE l.BillId = @BillId GROUP BY hd.Head, hd.HeadName, hd.Sort ORDER BY hd.Sort;
    SELECT v.AdvanceId, v.Kind, v.Amount, v.DocNo, v.Mode, v.CreatedDate,
           (SELECT STRING_AGG(pm.MethodName, ', ') FROM dbo.PaymentDetail pd JOIN dbo.PaymentMethodMaster pm ON pm.PaymentMethodId = pd.PaymentMethodId
            WHERE pd.PaymentHeaderId = v.PaymentHeaderId AND pd.IsActive = 1) AS Modes
    FROM dbo.IpdAdvance v WHERE v.AdmissionId = @adm AND v.IsActive = 1 ORDER BY v.CreatedDate, v.AdvanceId;
    -- 6 supplementary bills / credit notes after it
    SELECT j.AdjId, j.Kind, j.DocNo, j.DocAt, j.Net, j.Reason, j.Status FROM dbo.IpdBillAdjustment j WHERE j.BillId = @BillId ORDER BY j.DocAt, j.AdjId;
END;
GO


-- menu: Settings > GST & SAC Configuration ------------------------------------------------------------------------
DECLARE @nav INT = (SELECT Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = N'SETTINGS' AND CompanyId = 1), @page INT, @view INT, @edit INT;
IF @nav IS NULL THROW 52631, 'Menu SETTINGS is missing.', 1;
EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = 1, @Menu_ID = @nav, @Page_Code = N'SETTINGS.GSTSAC', @Title = N'GST & SAC Configuration',
     @Controller = N'GstSacConfig', @Action = N'Index', @Show_In_Menu = 1, @Sort_Order = 60, @Icon = N'bi bi-percent me-2',
     @Route_Values = NULL, @Link_Target = NULL, @UserId = NULL, @Page_ID = @page OUTPUT;
SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
IF @view IS NULL EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'VIEW', @Title = N'Open page', @Sort_Order = 10, @Control_ID = @view OUTPUT;
SELECT @edit = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'EDIT';
IF @edit IS NULL EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'EDIT', @Title = N'Change tax codes, mappings and IPD GST settings', @Sort_Order = 20, @Control_ID = @edit OUTPUT;
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'GstSacConfig', @Action = N'Index', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @edit, @App = 'WEB', @Http_Method = 'POST', @Controller = N'GstSacConfig', @Action = N'SaveTaxCode', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @edit, @App = 'WEB', @Http_Method = 'POST', @Controller = N'GstSacConfig', @Action = N'SaveMappings', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @edit, @App = 'WEB', @Http_Method = 'POST', @Controller = N'GstSacConfig', @Action = N'SaveOverride', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @edit, @App = 'WEB', @Http_Method = 'GET', @Controller = N'GstSacConfig', @Action = N'SearchItems', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @edit, @App = 'WEB', @Http_Method = 'POST', @Controller = N'GstSacConfig', @Action = N'DeleteOverride', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @edit, @App = 'WEB', @Http_Method = 'POST', @Controller = N'GstSacConfig', @Action = N'SaveIpdSettings', @Source = 'SEED';
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2631: GST & SAC Configuration ready (Settings > GST & SAC Configuration).';
GO
