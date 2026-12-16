-- =====================================================================================================
-- 2670  TPA / Insurance master: fill the gaps of TPA_CASHLESS_PLAN.md section 2 A / A2 (Phase 1, masters)
--   1. Payer type (Retail / Group-Corporate / PSU-GIPSA / Government scheme) on the master
--   2. Own tariff category per payer (TPA-wise bed, ICU, visit, procedure, OT, service rates)
--   3. Rules per payer: intimation hours, query reply days, claim submission days, MoU discount %, TDS %,
--      room-rent eligibility (% of sum insured / fixed amount / room category), agreement validity
--   4. Portal, pre-auth and claim e-mail, toll-free, escalation contact, IRDAI reg. no, hospital's provider ID
--   5. Insurer <-> TPA link with dates            (InsuranceTpaInsurerLink)
--   6. Documents needed per payer                 (InsuranceTpaDocRule; none set = company checklist)
--   7. Agreed (PPN / MoU) packages per payer      (InsuranceTpaPackage -> HospitalPackageMaster)
--   8. Hospital IDs for claim forms: ROHINI ID, clinical establishment reg. no, hospital PAN (HospitalSettings)
-- Re-runnable.
-- =====================================================================================================
SET NOCOUNT ON;
GO

-- ---------- 1-4. new columns on InsuranceTPAMaster ----------
IF COL_LENGTH('dbo.InsuranceTPAMaster','PayerType') IS NULL
    ALTER TABLE dbo.InsuranceTPAMaster ADD PayerType VARCHAR(12) NOT NULL CONSTRAINT DF_InsTpa_PayerType DEFAULT ('RETAIL');
IF COL_LENGTH('dbo.InsuranceTPAMaster','TariffCategoryId') IS NULL
    ALTER TABLE dbo.InsuranceTPAMaster ADD TariffCategoryId INT NULL;
IF COL_LENGTH('dbo.InsuranceTPAMaster','IrdaiRegNo') IS NULL
    ALTER TABLE dbo.InsuranceTPAMaster ADD IrdaiRegNo NVARCHAR(50) NULL, HospitalProviderId NVARCHAR(50) NULL,
        PortalUrl NVARCHAR(300) NULL, PreAuthEmail NVARCHAR(150) NULL, ClaimEmail NVARCHAR(150) NULL, TollFreeNo NVARCHAR(30) NULL,
        EscalationName NVARCHAR(150) NULL, EscalationPhone NVARCHAR(20) NULL, EscalationEmail NVARCHAR(150) NULL,
        Gstin NVARCHAR(20) NULL, Pan NVARCHAR(20) NULL;
IF COL_LENGTH('dbo.InsuranceTPAMaster','IntimationHours') IS NULL
    ALTER TABLE dbo.InsuranceTPAMaster ADD
        IntimationHours INT NOT NULL CONSTRAINT DF_InsTpa_IntimHrs DEFAULT (24),
        QueryReplyDays INT NOT NULL CONSTRAINT DF_InsTpa_QryDays DEFAULT (7),
        ClaimSubmitDays INT NOT NULL CONSTRAINT DF_InsTpa_ClmDays DEFAULT (15),
        MouDiscountPct DECIMAL(5,2) NOT NULL CONSTRAINT DF_InsTpa_MouPct DEFAULT (0),
        TdsPct DECIMAL(5,2) NOT NULL CONSTRAINT DF_InsTpa_TdsPct DEFAULT (10),
        RoomRentRule VARCHAR(12) NOT NULL CONSTRAINT DF_InsTpa_RoomRule DEFAULT ('NONE'),
        RoomRentPctSI DECIMAL(5,2) NULL, IcuRentPctSI DECIMAL(5,2) NULL, RoomRentCapAmount DECIMAL(12,2) NULL,
        EligibleBedCategoryId INT NULL,
        AgreementFrom DATE NULL, AgreementTo DATE NULL;
GO
IF OBJECT_ID('dbo.CK_InsTpa_PayerType') IS NULL
    ALTER TABLE dbo.InsuranceTPAMaster ADD CONSTRAINT CK_InsTpa_PayerType CHECK (PayerType IN ('RETAIL','GROUP','PSU','GOVT'));
IF OBJECT_ID('dbo.CK_InsTpa_RoomRule') IS NULL
    ALTER TABLE dbo.InsuranceTPAMaster ADD CONSTRAINT CK_InsTpa_RoomRule CHECK (RoomRentRule IN ('NONE','PCT_SI','FIXED','ROOM_TYPE'));
IF OBJECT_ID('dbo.CK_InsTpa_Pcts') IS NULL
    ALTER TABLE dbo.InsuranceTPAMaster ADD CONSTRAINT CK_InsTpa_Pcts CHECK (MouDiscountPct BETWEEN 0 AND 100 AND TdsPct BETWEEN 0 AND 100
        AND IntimationHours >= 0 AND QueryReplyDays >= 0 AND ClaimSubmitDays >= 0);
IF OBJECT_ID('dbo.FK_InsTpa_TariffCategory') IS NULL
    ALTER TABLE dbo.InsuranceTPAMaster ADD CONSTRAINT FK_InsTpa_TariffCategory FOREIGN KEY (TariffCategoryId) REFERENCES dbo.TariffCategoryMaster(TariffCategoryId);
GO
-- existing rows: TPAs and insurers point to the common "TPA" / "Insurance (Direct)" category of their company
UPDATE i SET TariffCategoryId = t.TariffCategoryId
FROM dbo.InsuranceTPAMaster i
JOIN dbo.TariffCategoryMaster t ON t.CompanyId = i.CompanyId AND t.IsActive = 1 AND t.Code = CASE WHEN i.Type = 'TPA' THEN 'TPA' ELSE 'INS' END
WHERE i.TariffCategoryId IS NULL;
GO

-- ---------- 5. insurer <-> TPA ----------
IF OBJECT_ID('dbo.InsuranceTpaInsurerLink') IS NULL
CREATE TABLE dbo.InsuranceTpaInsurerLink (
    LinkId      INT IDENTITY(1,1) CONSTRAINT PK_InsuranceTpaInsurerLink PRIMARY KEY,
    TpaId       INT NOT NULL CONSTRAINT FK_InsTpaLink_Tpa REFERENCES dbo.InsuranceTPAMaster(InsuranceTPA_ID),
    InsurerId   INT NOT NULL CONSTRAINT FK_InsTpaLink_Insurer REFERENCES dbo.InsuranceTPAMaster(InsuranceTPA_ID),
    FromDate    DATE NULL,
    ToDate      DATE NULL,
    CreatedBy   INT NULL,
    CreatedDate DATETIME NOT NULL CONSTRAINT DF_InsTpaLink_Created DEFAULT (GETDATE()),
    CONSTRAINT CK_InsTpaLink_Self CHECK (TpaId <> InsurerId),
    CONSTRAINT CK_InsTpaLink_Dates CHECK (ToDate IS NULL OR FromDate IS NULL OR ToDate >= FromDate)
);
GO

-- ---------- 6. documents per payer ----------
IF OBJECT_ID('dbo.InsuranceTpaDocRule') IS NULL
CREATE TABLE dbo.InsuranceTpaDocRule (
    RuleId          INT IDENTITY(1,1) CONSTRAINT PK_InsuranceTpaDocRule PRIMARY KEY,
    InsuranceTpaId  INT NOT NULL CONSTRAINT FK_InsTpaDoc_Payer REFERENCES dbo.InsuranceTPAMaster(InsuranceTPA_ID),
    DocTypeId       INT NOT NULL CONSTRAINT FK_InsTpaDoc_Type REFERENCES dbo.IpdTpaDocType(DocTypeId),
    Stage           VARCHAR(8) NOT NULL CONSTRAINT CK_InsTpaDoc_Stage CHECK (Stage IN ('PREAUTH','CLAIM','BOTH')),
    IsMandatory     BIT NOT NULL CONSTRAINT DF_InsTpaDoc_Mand DEFAULT (1),
    CONSTRAINT UQ_InsTpaDoc UNIQUE (InsuranceTpaId, DocTypeId)
);
GO

-- ---------- 7. agreed packages per payer ----------
IF OBJECT_ID('dbo.InsuranceTpaPackage') IS NULL
CREATE TABLE dbo.InsuranceTpaPackage (
    PayerPackageId     INT IDENTITY(1,1) CONSTRAINT PK_InsuranceTpaPackage PRIMARY KEY,
    InsuranceTpaId     INT NOT NULL CONSTRAINT FK_InsTpaPkg_Payer REFERENCES dbo.InsuranceTPAMaster(InsuranceTPA_ID),
    HospitalPackage_ID INT NOT NULL CONSTRAINT FK_InsTpaPkg_Pkg REFERENCES dbo.HospitalPackageMaster(HospitalPackage_ID),
    PayerPackageCode   NVARCHAR(50) NULL,      -- the payer's own code (PPN / MoU)
    AgreedAmount       DECIMAL(12,2) NOT NULL,
    ValidFrom          DATE NULL,
    ValidTo            DATE NULL,
    CreatedBy          INT NULL,
    CreatedDate        DATETIME NOT NULL CONSTRAINT DF_InsTpaPkg_Created DEFAULT (GETDATE()),
    CONSTRAINT CK_InsTpaPkg_Amt CHECK (AgreedAmount >= 0),
    CONSTRAINT CK_InsTpaPkg_Dates CHECK (ValidTo IS NULL OR ValidFrom IS NULL OR ValidTo >= ValidFrom)
);
GO

-- ---------- 8. hospital IDs for claim forms ----------
IF COL_LENGTH('dbo.HospitalSettings','RohiniId') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD RohiniId NVARCHAR(30) NULL, ClinicalEstRegNo NVARCHAR(60) NULL, HospitalPan NVARCHAR(20) NULL;
GO

-- ---------- procedures: master ----------
CREATE OR ALTER PROCEDURE dbo.usp_InsuranceTPA_GetById
    @InsuranceTPA_ID INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT i.*, b.BranchName, b.BranchCode, t.Name AS TariffCategoryName
    FROM dbo.InsuranceTPAMaster i
    INNER JOIN dbo.Branchmaster b ON i.Branch_ID = b.BranchID
    LEFT JOIN dbo.TariffCategoryMaster t ON t.TariffCategoryId = i.TariffCategoryId
    WHERE i.InsuranceTPA_ID = @InsuranceTPA_ID;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_InsuranceTPA_GetList
    @BranchId INT = NULL, @Type NVARCHAR(50) = NULL, @NetworkCategory NVARCHAR(50) = NULL, @Status BIT = NULL,
    @Search NVARCHAR(100) = NULL, @CompanyId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT i.*, b.BranchName, b.BranchCode, t.Name AS TariffCategoryName
    FROM dbo.InsuranceTPAMaster i
    INNER JOIN dbo.Branchmaster b ON i.Branch_ID = b.BranchID
    LEFT JOIN dbo.TariffCategoryMaster t ON t.TariffCategoryId = i.TariffCategoryId
    WHERE (@BranchId IS NULL OR i.Branch_ID = @BranchId)
      AND (@Type IS NULL OR @Type = '' OR i.Type = @Type)
      AND (@NetworkCategory IS NULL OR @NetworkCategory = '' OR i.NetworkCategory = @NetworkCategory)
      AND (@Status IS NULL OR i.Status = @Status)
      AND (@CompanyId IS NULL OR i.CompanyId = @CompanyId)
      AND (@Search IS NULL OR @Search = '' OR
           i.Name LIKE '%' + @Search + '%' OR i.Code LIKE '%' + @Search + '%' OR i.SchemeName LIKE '%' + @Search + '%' OR
           i.PolicyPrefix LIKE '%' + @Search + '%' OR i.ContactPerson LIKE '%' + @Search + '%' OR
           i.ContactNumber LIKE '%' + @Search + '%' OR i.Email LIKE '%' + @Search + '%' OR i.HospitalProviderId LIKE '%' + @Search + '%')
    ORDER BY i.CreatedDate DESC;
END
GO

-- rules part of the master (called after create / update)
CREATE OR ALTER PROCEDURE dbo.usp_InsuranceTPA_SaveRules
    @InsuranceTPA_ID INT, @PayerType VARCHAR(12) = 'RETAIL', @TariffCategoryId INT = NULL,
    @IrdaiRegNo NVARCHAR(50) = NULL, @HospitalProviderId NVARCHAR(50) = NULL, @PortalUrl NVARCHAR(300) = NULL,
    @PreAuthEmail NVARCHAR(150) = NULL, @ClaimEmail NVARCHAR(150) = NULL, @TollFreeNo NVARCHAR(30) = NULL,
    @EscalationName NVARCHAR(150) = NULL, @EscalationPhone NVARCHAR(20) = NULL, @EscalationEmail NVARCHAR(150) = NULL,
    @Gstin NVARCHAR(20) = NULL, @Pan NVARCHAR(20) = NULL,
    @IntimationHours INT = 24, @QueryReplyDays INT = 7, @ClaimSubmitDays INT = 15,
    @MouDiscountPct DECIMAL(5,2) = 0, @TdsPct DECIMAL(5,2) = 10,
    @RoomRentRule VARCHAR(12) = 'NONE', @RoomRentPctSI DECIMAL(5,2) = NULL, @IcuRentPctSI DECIMAL(5,2) = NULL,
    @RoomRentCapAmount DECIMAL(12,2) = NULL, @EligibleBedCategoryId INT = NULL,
    @AgreementFrom DATE = NULL, @AgreementTo DATE = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @AgreementTo IS NOT NULL AND @AgreementFrom IS NOT NULL AND @AgreementTo < @AgreementFrom
        THROW 51001, 'Agreement "valid to" date is before the "valid from" date.', 1;
    IF @TariffCategoryId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TariffCategoryMaster t JOIN dbo.InsuranceTPAMaster i ON i.CompanyId = t.CompanyId
                                                   WHERE t.TariffCategoryId = @TariffCategoryId AND i.InsuranceTPA_ID = @InsuranceTPA_ID AND t.IsActive = 1)
        THROW 51002, 'Tariff category not found or inactive.', 1;
    -- keep only the room-rent fields that belong to the chosen rule
    IF @RoomRentRule <> 'PCT_SI' SELECT @RoomRentPctSI = NULL, @IcuRentPctSI = NULL;
    IF @RoomRentRule <> 'FIXED' SET @RoomRentCapAmount = NULL;
    IF @RoomRentRule <> 'ROOM_TYPE' SET @EligibleBedCategoryId = NULL;

    UPDATE dbo.InsuranceTPAMaster SET
        PayerType = @PayerType, TariffCategoryId = @TariffCategoryId,
        IrdaiRegNo = NULLIF(LTRIM(RTRIM(@IrdaiRegNo)),''), HospitalProviderId = NULLIF(LTRIM(RTRIM(@HospitalProviderId)),''),
        PortalUrl = NULLIF(LTRIM(RTRIM(@PortalUrl)),''), PreAuthEmail = NULLIF(LTRIM(RTRIM(@PreAuthEmail)),''),
        ClaimEmail = NULLIF(LTRIM(RTRIM(@ClaimEmail)),''), TollFreeNo = NULLIF(LTRIM(RTRIM(@TollFreeNo)),''),
        EscalationName = NULLIF(LTRIM(RTRIM(@EscalationName)),''), EscalationPhone = NULLIF(LTRIM(RTRIM(@EscalationPhone)),''),
        EscalationEmail = NULLIF(LTRIM(RTRIM(@EscalationEmail)),''),
        Gstin = UPPER(NULLIF(LTRIM(RTRIM(@Gstin)),'')), Pan = UPPER(NULLIF(LTRIM(RTRIM(@Pan)),'')),
        IntimationHours = ISNULL(@IntimationHours,24), QueryReplyDays = ISNULL(@QueryReplyDays,7), ClaimSubmitDays = ISNULL(@ClaimSubmitDays,15),
        MouDiscountPct = ISNULL(@MouDiscountPct,0), TdsPct = ISNULL(@TdsPct,10),
        RoomRentRule = ISNULL(@RoomRentRule,'NONE'), RoomRentPctSI = @RoomRentPctSI, IcuRentPctSI = @IcuRentPctSI,
        RoomRentCapAmount = @RoomRentCapAmount, EligibleBedCategoryId = @EligibleBedCategoryId,
        AgreementFrom = @AgreementFrom, AgreementTo = @AgreementTo
    WHERE InsuranceTPA_ID = @InsuranceTPA_ID;
END
GO

-- ---------- procedures: links, documents, packages ----------
-- 5 sets: links, documents (all company doc types with this payer's choice), packages, lookups (tariff categories, bed categories,
-- packages, other side of the link)
CREATE OR ALTER PROCEDURE dbo.usp_Api_InsuranceTpa_Rules
    @InsuranceTPA_ID INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @co INT, @type NVARCHAR(50);
    SELECT @co = CompanyId, @type = Type FROM dbo.InsuranceTPAMaster WHERE InsuranceTPA_ID = @InsuranceTPA_ID;

    SELECT l.LinkId, CASE WHEN l.TpaId = @InsuranceTPA_ID THEN l.InsurerId ELSE l.TpaId END AS OtherId,
           o.Name AS OtherName, o.Code AS OtherCode, o.Type AS OtherType, l.FromDate, l.ToDate,
           CAST(CASE WHEN (l.FromDate IS NULL OR l.FromDate <= CAST(GETDATE() AS DATE)) AND (l.ToDate IS NULL OR l.ToDate >= CAST(GETDATE() AS DATE)) THEN 1 ELSE 0 END AS BIT) AS IsCurrent
    FROM dbo.InsuranceTpaInsurerLink l
    JOIN dbo.InsuranceTPAMaster o ON o.InsuranceTPA_ID = CASE WHEN l.TpaId = @InsuranceTPA_ID THEN l.InsurerId ELSE l.TpaId END
    WHERE @InsuranceTPA_ID IN (l.TpaId, l.InsurerId)
    ORDER BY o.Name, l.FromDate;

    SELECT d.DocTypeId, d.Name, d.Stage AS CompanyStage, d.IsMandatory AS CompanyMandatory,
           CAST(CASE WHEN r.RuleId IS NULL THEN 0 ELSE 1 END AS BIT) AS Selected,
           ISNULL(r.Stage, d.Stage) AS Stage, ISNULL(r.IsMandatory, d.IsMandatory) AS IsMandatory
    FROM dbo.IpdTpaDocType d
    LEFT JOIN dbo.InsuranceTpaDocRule r ON r.DocTypeId = d.DocTypeId AND r.InsuranceTpaId = @InsuranceTPA_ID
    WHERE d.CompanyId = @co AND (d.IsActive = 1 OR r.RuleId IS NOT NULL)
    ORDER BY d.SortOrder, d.Name;

    SELECT p.PayerPackageId, p.HospitalPackage_ID, h.Package_Code, h.Package_Name, h.TotalPackageAmount AS HospitalAmount,
           p.PayerPackageCode, p.AgreedAmount, p.ValidFrom, p.ValidTo
    FROM dbo.InsuranceTpaPackage p
    JOIN dbo.HospitalPackageMaster h ON h.HospitalPackage_ID = p.HospitalPackage_ID
    WHERE p.InsuranceTpaId = @InsuranceTPA_ID
    ORDER BY h.Package_Name;

    -- lookups
    SELECT InsuranceTPA_ID AS Id, Name, Code, Type FROM dbo.InsuranceTPAMaster
    WHERE CompanyId = @co AND Status = 1 AND InsuranceTPA_ID <> @InsuranceTPA_ID
      AND ((@type = 'TPA' AND Type <> 'TPA') OR (@type <> 'TPA' AND Type = 'TPA'))
    ORDER BY Name;
    SELECT HospitalPackage_ID AS Id, Package_Code AS Code, Package_Name AS Name, TotalPackageAmount AS Amount
    FROM dbo.HospitalPackageMaster WHERE CompanyId = @co AND Status = 1 ORDER BY Package_Name;
END
GO

-- lookups for the master form: tariff categories (with how many bed rates) and bed categories
CREATE OR ALTER PROCEDURE dbo.usp_Api_InsuranceTpa_FormLookups
    @CompanyId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT t.TariffCategoryId AS Id, t.Name, t.Code, t.PatientCategory,
           (SELECT COUNT(*) FROM dbo.BedRoomTariffMaster r WHERE r.TariffCategoryId = t.TariffCategoryId) AS BedRates
    FROM dbo.TariffCategoryMaster t WHERE t.CompanyId = @CompanyId AND t.IsActive = 1 ORDER BY t.Name;
    SELECT BedCategoryId AS Id, CategoryName AS Name FROM dbo.BedCategoryMaster
    WHERE CompanyId = @CompanyId AND IsActive = 1 ORDER BY CategoryName;
END
GO

-- @Part = LINKS : [{OtherId, FromDate, ToDate}]   DOCS : [{DocTypeId, Stage, IsMandatory}]
--         PACKAGES : [{HospitalPackage_ID, PayerPackageCode, AgreedAmount, ValidFrom, ValidTo}]   (each replaces the whole list)
CREATE OR ALTER PROCEDURE dbo.usp_Api_InsuranceTpa_SaveRuleList
    @InsuranceTPA_ID INT, @Part VARCHAR(10), @Json NVARCHAR(MAX), @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @co INT, @type NVARCHAR(50);
    SELECT @co = CompanyId, @type = Type FROM dbo.InsuranceTPAMaster WHERE InsuranceTPA_ID = @InsuranceTPA_ID;
    IF @co IS NULL THROW 51010, 'Insurance / TPA not found.', 1;
    IF ISJSON(ISNULL(@Json,'[]')) = 0 THROW 51011, 'Bad list.', 1;

    BEGIN TRAN;
    IF @Part = 'LINKS'
    BEGIN
        DECLARE @l TABLE (OtherId INT, FromDate DATE, ToDate DATE);
        INSERT @l SELECT OtherId, FromDate, ToDate FROM OPENJSON(@Json) WITH (OtherId INT, FromDate DATE, ToDate DATE) WHERE OtherId IS NOT NULL;
        IF EXISTS (SELECT 1 FROM @l x LEFT JOIN dbo.InsuranceTPAMaster o ON o.InsuranceTPA_ID = x.OtherId AND o.CompanyId = @co
                   WHERE o.InsuranceTPA_ID IS NULL OR o.InsuranceTPA_ID = @InsuranceTPA_ID
                      OR (@type = 'TPA' AND o.Type = 'TPA') OR (@type <> 'TPA' AND o.Type <> 'TPA'))
            THROW 51012, 'A TPA can be linked only to an insurer, and an insurer only to a TPA.', 1;
        IF EXISTS (SELECT 1 FROM @l WHERE ToDate < FromDate) THROW 51013, 'A link ends before it starts.', 1;
        DELETE FROM dbo.InsuranceTpaInsurerLink WHERE @InsuranceTPA_ID IN (TpaId, InsurerId);
        INSERT dbo.InsuranceTpaInsurerLink (TpaId, InsurerId, FromDate, ToDate, CreatedBy)
        SELECT CASE WHEN @type = 'TPA' THEN @InsuranceTPA_ID ELSE OtherId END,
               CASE WHEN @type = 'TPA' THEN OtherId ELSE @InsuranceTPA_ID END, FromDate, ToDate, @UserId FROM @l;
    END
    ELSE IF @Part = 'DOCS'
    BEGIN
        DELETE FROM dbo.InsuranceTpaDocRule WHERE InsuranceTpaId = @InsuranceTPA_ID;
        INSERT dbo.InsuranceTpaDocRule (InsuranceTpaId, DocTypeId, Stage, IsMandatory)
        SELECT @InsuranceTPA_ID, j.DocTypeId, ISNULL(j.Stage, d.Stage), ISNULL(j.IsMandatory, 1)
        FROM OPENJSON(@Json) WITH (DocTypeId INT, Stage VARCHAR(8), IsMandatory BIT) j
        JOIN dbo.IpdTpaDocType d ON d.DocTypeId = j.DocTypeId AND d.CompanyId = @co;
    END
    ELSE IF @Part = 'PACKAGES'
    BEGIN
        DECLARE @p TABLE (HospitalPackage_ID INT, PayerPackageCode NVARCHAR(50), AgreedAmount DECIMAL(12,2), ValidFrom DATE, ValidTo DATE);
        INSERT @p SELECT * FROM OPENJSON(@Json) WITH (HospitalPackage_ID INT, PayerPackageCode NVARCHAR(50), AgreedAmount DECIMAL(12,2), ValidFrom DATE, ValidTo DATE)
        WHERE HospitalPackage_ID IS NOT NULL;
        IF EXISTS (SELECT 1 FROM @p x LEFT JOIN dbo.HospitalPackageMaster h ON h.HospitalPackage_ID = x.HospitalPackage_ID AND h.CompanyId = @co WHERE h.HospitalPackage_ID IS NULL)
            THROW 51014, 'Package not found.', 1;
        IF EXISTS (SELECT 1 FROM @p WHERE AgreedAmount IS NULL OR AgreedAmount < 0) THROW 51015, 'Enter the agreed amount of every package.', 1;
        IF EXISTS (SELECT 1 FROM @p WHERE ValidTo < ValidFrom) THROW 51016, 'A package ends before it starts.', 1;
        DELETE FROM dbo.InsuranceTpaPackage WHERE InsuranceTpaId = @InsuranceTPA_ID;
        INSERT dbo.InsuranceTpaPackage (InsuranceTpaId, HospitalPackage_ID, PayerPackageCode, AgreedAmount, ValidFrom, ValidTo, CreatedBy)
        SELECT @InsuranceTPA_ID, HospitalPackage_ID, NULLIF(LTRIM(RTRIM(PayerPackageCode)),''), AgreedAmount, ValidFrom, ValidTo, @UserId FROM @p;
    END
    ELSE THROW 51017, 'Unknown list.', 1;
    COMMIT;
END
GO

-- delete must clear the child rows first (links / documents / packages)
CREATE OR ALTER PROCEDURE dbo.usp_InsuranceTPA_Delete
    @InsuranceTPA_ID INT, @ModifiedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF EXISTS (SELECT 1 FROM dbo.IpdAdmissionPayer WHERE InsuranceTpaId = @InsuranceTPA_ID)
        THROW 51020, 'This insurer / TPA is used on admissions: make it inactive instead of deleting it.', 1;
    BEGIN TRAN;
    DELETE FROM dbo.InsuranceTpaInsurerLink WHERE @InsuranceTPA_ID IN (TpaId, InsurerId);
    DELETE FROM dbo.InsuranceTpaDocRule WHERE InsuranceTpaId = @InsuranceTPA_ID;
    DELETE FROM dbo.InsuranceTpaPackage WHERE InsuranceTpaId = @InsuranceTPA_ID;
    DELETE FROM dbo.InsuranceTariffMaster WHERE InsuranceTPA_ID = @InsuranceTPA_ID;
    DELETE FROM dbo.InsuranceTPAMaster WHERE InsuranceTPA_ID = @InsuranceTPA_ID;
    COMMIT;
END
GO
-- ---------- page permissions: the lists on the details page ----------
DECLARE @pg INT = (SELECT TOP 1 Page_ID FROM dbo.PageMaster WHERE Page_Code = N'MASTER.INSURANCES' AND CompanyId = 1);
DECLARE @cDet INT = (SELECT Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @pg AND Control_Code = 'DETAILS');
DECLARE @cEdit INT = (SELECT Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @pg AND Control_Code = 'EDIT');
IF @pg IS NOT NULL
BEGIN
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pg, @Control_ID = @cDet, @App = 'WEB', @Http_Method = 'GET', @Controller = N'Insurances', @Action = N'Rules', @Source = 'SEED';
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pg, @Control_ID = @cEdit, @App = 'WEB', @Http_Method = 'POST', @Controller = N'Insurances', @Action = N'SaveRules', @Source = 'SEED';
END
GO
PRINT '2670 TPA master rules: done';
GO
