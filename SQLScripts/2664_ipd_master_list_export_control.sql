-- ============================================================================
-- Migration: 2664_ipd_master_list_export_control.sql
-- Server-side Excel / CSV download (EMR.Web Services/ListExport.cs) on the IPD / hospital master lists:
--   Master > Wards, Rooms, Bed Categories, Beds, Tariff Categories, Bed/Room Tariffs, Hospital Service Rates,
--   Procedure Tariffs, OT Tariffs, Hospital Packages, IPD Doctor Visit Charges, IPD LAB Rate List.
-- Control EXPORT ("Download list (Excel / CSV)") on each page (IPD LAB Rate List already has it from 2495), every
-- company, and the endpoints mapped to it: GET <Controller>/Export, and GET <Controller>/ExportLink on the two pages
-- whose filters live in the browser (they ask for the encrypted download address first).
-- Roles granted the whole page get it; a role can be denied it per control, as with 2495. Safe to re-run.
-- ============================================================================
SET NOCOUNT ON;
GO

DECLARE @Pages TABLE (Code NVARCHAR(100), Ctl NVARCHAR(60), Acts NVARCHAR(100));
INSERT @Pages VALUES
 (N'MASTER.WARDS',                N'Wards',                N'Export'),
 (N'MASTER.ROOMS',                N'Rooms',                N'Export'),
 (N'MASTER.BEDCATEGORIES',        N'BedCategories',        N'Export'),
 (N'MASTER.BEDS',                 N'Beds',                 N'Export'),
 (N'MASTER.TARIFFCATEGORIES',     N'TariffCategories',     N'Export'),
 (N'MASTER.BEDROOMTARIFFS',       N'BedRoomTariffs',       N'Export'),
 (N'MASTER.HOSPITALSERVICERATES', N'HospitalServiceRates', N'Export'),
 (N'MASTER.PROCEDURETARIFFS',     N'ProcedureTariffs',     N'Export'),
 (N'MASTER.OTTARIFFS',            N'OtTariffs',            N'Export'),
 (N'MASTER.HOSPITALPACKAGES',     N'HospitalPackages',     N'Export'),
 (N'IPD.DOCTORFEE',               N'IpdDoctorFee',         N'Export,ExportLink'),
 (N'MASTER.IPD_LABRATELIST',      N'LabRateListIpd',       N'Export,ExportLink');

DECLARE @page INT, @ctl INT, @code NVARCHAR(100), @c NVARCHAR(60), @acts NVARCHAR(100), @act NVARCHAR(60), @n INT = 0;
DECLARE pc CURSOR LOCAL FAST_FORWARD FOR
    SELECT p.Page_ID, x.Code, x.Ctl, x.Acts FROM dbo.PageMaster p JOIN @Pages x ON x.Code = p.Page_Code;
OPEN pc; FETCH NEXT FROM pc INTO @page, @code, @c, @acts;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @ctl = NULL;
    SELECT @ctl = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'EXPORT';
    IF @ctl IS NULL
        EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'EXPORT',
             @Title = N'Download list (Excel / CSV)', @Sort_Order = 60, @Control_ID = @ctl OUTPUT;

    DECLARE a CURSOR LOCAL FAST_FORWARD FOR SELECT value FROM STRING_SPLIT(@acts, ',') WHERE value <> '';
    OPEN a; FETCH NEXT FROM a INTO @act;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'GET',
             @Controller = @c, @Action = @act, @Source = 'SEED';
        FETCH NEXT FROM a INTO @act;
    END
    CLOSE a; DEALLOCATE a;
    SET @n += 1;
    FETCH NEXT FROM pc INTO @page, @code, @c, @acts;
END
CLOSE pc; DEALLOCATE pc;
PRINT CONCAT('2664: EXPORT control and endpoints on ', @n, ' page(s).');
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2664 IPD master list export control - done.';
GO
