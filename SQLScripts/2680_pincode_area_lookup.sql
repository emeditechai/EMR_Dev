-- ============================================================================================================
-- Migration: 2680_pincode_area_lookup.sql  (2026-12-16)
-- OPD Patient Registration, LAB B2C Booking and IPD Admission: typing a 6-digit Pincode fills Country, State, District, City and Area.
--   AreaMaster.Pincode            the area's PIN (Master > Area shows and edits it). One PIN has several areas (post offices).
--   usp_Api_Pincode_Lookup        the areas of a PIN from the masters: country / state / district / city ids + the areas.
--                                 Several cities with the PIN: the one with most of its areas.
--   dbo.PincodeImport             the PINs taken in full from India Post (then answered from the masters only).
--   usp_Api_Pincode_Import        a PIN not taken in full yet (none of its areas known, or only some typed in Area Master): EMR.Api asks India Post (api.postalpincode.in, free, no key;
--                                 only the PIN is sent) and passes its post offices here as JSON. They are matched to the
--                                 masters in order - State (by name, under INDIA) -> District (by name) -> City -> Area:
--                                   city = a city of the district named like one of the post offices, else the city that
--                                   already has areas with those names, else the city named like the district ("Howrah" /
--                                   "Howrah City"), else a new city named like the district;
--                                   area = the post office: an area of that city with the same name gets the PIN (if it has
--                                   none), otherwise a new area is added with the PIN.
--                                 A PIN that already has areas keeps their city; only its missing post offices are added.
--                                 A missing state / district is added too. New rows get a generated code (area P711101-1, city C711101 ...), the
--                                 user as CreatedBy, and can be renamed in the masters. Then it returns the lookup.
-- LookupPincode (OPD) / api/pincode/{pin} go with the pages that already load areas (OPD/GetAreasByCity) - no new grant.
-- Safe to re-run.
-- ============================================================================================================
IF COL_LENGTH('dbo.AreaMaster', 'Pincode') IS NULL
    ALTER TABLE dbo.AreaMaster ADD Pincode VARCHAR(6) NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_AreaMaster_Pincode' AND object_id = OBJECT_ID('dbo.AreaMaster'))
    CREATE INDEX IX_AreaMaster_Pincode ON dbo.AreaMaster (Pincode) INCLUDE (CityId, AreaName, IsActive) WHERE Pincode IS NOT NULL;
GO

-- the PINs already taken in full from India Post: answered from the masters from then on. A PIN typed in Area Master by
-- hand (one area) is not in here yet - its first lookup still asks India Post once and adds the post offices that are missing.
IF OBJECT_ID('dbo.PincodeImport', 'U') IS NULL
    CREATE TABLE dbo.PincodeImport
    (
        Pincode     VARCHAR(6) NOT NULL CONSTRAINT PK_PincodeImport PRIMARY KEY,
        OfficeCount INT        NOT NULL,
        ImportedAt  DATETIME   NOT NULL CONSTRAINT DF_PincodeImport_ImportedAt DEFAULT (GETDATE()),
        ImportedBy  INT        NULL
    );
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_Pincode_Lookup @Pincode VARCHAR(6)
AS
BEGIN
    SET NOCOUNT ON;
    IF @Pincode IS NULL OR @Pincode NOT LIKE '[1-9][0-9][0-9][0-9][0-9][0-9]' RETURN;

    DECLARE @city INT;
    SELECT TOP (1) @city = a.CityId
    FROM dbo.AreaMaster a
    JOIN dbo.CityMaster c ON c.CityId = a.CityId AND c.IsActive = 1
    WHERE a.Pincode = @Pincode AND a.IsActive = 1
    GROUP BY a.CityId
    ORDER BY COUNT(*) DESC, a.CityId;
    IF @city IS NULL RETURN;

    -- one row per area of the PIN in that city, with the chain above it. First = the main post office: areas are added in
    -- India Post's order of rank (head, sub, branch office), so the lowest AreaId of the PIN is the one the form selects.
    -- Complete = 1: the PIN's post offices were all taken from India Post already (dbo.PincodeImport)
    SELECT s.CountryId, d.StateId, c.DistrictId, c.CityId, a.AreaId, a.AreaName,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.PincodeImport pi WHERE pi.Pincode = @Pincode) THEN 1 ELSE 0 END AS BIT) AS Complete
    FROM dbo.AreaMaster a
    JOIN dbo.CityMaster c ON c.CityId = a.CityId
    JOIN dbo.DistrictMaster d ON d.DistrictId = c.DistrictId
    JOIN dbo.StateMaster s ON s.StateId = d.StateId
    WHERE a.CityId = @city AND a.Pincode = @Pincode AND a.IsActive = 1
    ORDER BY a.AreaId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_Pincode_Import @Pincode VARCHAR(6), @UserId INT = NULL, @PostOffices NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @Pincode IS NULL OR @Pincode NOT LIKE '[1-9][0-9][0-9][0-9][0-9][0-9]' OR ISJSON(@PostOffices) <> 1 RETURN;

    -- already taken in full (another user meanwhile): just answer
    IF EXISTS (SELECT 1 FROM dbo.PincodeImport WHERE Pincode = @Pincode)
    BEGIN EXEC dbo.usp_Api_Pincode_Lookup @Pincode; RETURN; END

    -- Rnk: 0 head post office, 1 sub post office, 2 branch post office - the main office of the PIN first
    DECLARE @po TABLE (Name NVARCHAR(200), District NVARCHAR(200), State NVARCHAR(200), Delivery BIT, Rnk TINYINT);
    INSERT INTO @po (Name, District, State, Delivery, Rnk)
    SELECT LTRIM(RTRIM(j.Name)), MIN(LTRIM(RTRIM(j.District))), MIN(LTRIM(RTRIM(j.State))),
           MAX(CASE WHEN j.DeliveryStatus = N'Delivery' THEN 1 ELSE 0 END),
           MIN(CASE WHEN j.BranchType LIKE N'Head%' THEN 0 WHEN j.BranchType LIKE N'Sub%' THEN 1 ELSE 2 END)
    FROM OPENJSON(@PostOffices) WITH (Name NVARCHAR(200) '$.Name', District NVARCHAR(200) '$.District',
                                      State NVARCHAR(200) '$.State', DeliveryStatus NVARCHAR(40) '$.DeliveryStatus',
                                      BranchType NVARCHAR(60) '$.BranchType') j
    WHERE NULLIF(LTRIM(RTRIM(j.Name)), N'') IS NOT NULL
    GROUP BY LTRIM(RTRIM(j.Name));
    IF NOT EXISTS (SELECT 1 FROM @po) RETURN;

    DECLARE @stateName NVARCHAR(200), @districtName NVARCHAR(200);
    SELECT TOP (1) @stateName = State, @districtName = District FROM @po
    WHERE NULLIF(State, N'') IS NOT NULL AND NULLIF(District, N'') IS NOT NULL
    GROUP BY State, District ORDER BY COUNT(*) DESC;
    IF @stateName IS NULL OR @districtName IS NULL RETURN;

    DECLARE @country INT, @state INT, @district INT, @city INT, @code NVARCHAR(40), @n INT;
    SELECT TOP (1) @country = CountryId FROM dbo.CountryMaster WHERE UPPER(LTRIM(RTRIM(CountryName))) = N'INDIA' ORDER BY IsActive DESC, CountryId;
    IF @country IS NULL RETURN;

    BEGIN TRAN;
    -- the PIN already has areas (typed in Area Master): their city keeps it, only the missing post offices are added there
    SELECT TOP (1) @city = a.CityId
    FROM dbo.AreaMaster a JOIN dbo.CityMaster c ON c.CityId = a.CityId AND c.IsActive = 1
    WHERE a.Pincode = @Pincode AND a.IsActive = 1
    GROUP BY a.CityId ORDER BY COUNT(*) DESC, a.CityId;

    IF @city IS NULL
    BEGIN
    -- state (by name, under INDIA)
    SELECT TOP (1) @state = StateId FROM dbo.StateMaster
    WHERE CountryId = @country AND REPLACE(LOWER(LTRIM(RTRIM(StateName))), N' ', N'') = REPLACE(LOWER(@stateName), N' ', N'')
    ORDER BY IsActive DESC, StateId;
    IF @state IS NULL
    BEGIN
        SET @n = 0; SET @code = N'S' + @Pincode;
        WHILE EXISTS (SELECT 1 FROM dbo.StateMaster WHERE StateCode = @code) BEGIN SET @n += 1; SET @code = N'S' + @Pincode + N'-' + CAST(@n AS NVARCHAR(5)); END
        INSERT INTO dbo.StateMaster (StateCode, StateName, CountryId, IsActive, CreatedBy, CreatedDate) VALUES (@code, @stateName, @country, 1, @UserId, GETDATE());
        SET @state = SCOPE_IDENTITY();
    END

    -- district (by name, in the state)
    SELECT TOP (1) @district = DistrictId FROM dbo.DistrictMaster
    WHERE StateId = @state AND REPLACE(LOWER(LTRIM(RTRIM(DistrictName))), N' ', N'') = REPLACE(LOWER(@districtName), N' ', N'')
    ORDER BY IsActive DESC, DistrictId;
    IF @district IS NULL
    BEGIN
        SET @n = 0; SET @code = N'D' + @Pincode;
        WHILE EXISTS (SELECT 1 FROM dbo.DistrictMaster WHERE DistrictCode = @code) BEGIN SET @n += 1; SET @code = N'D' + @Pincode + N'-' + CAST(@n AS NVARCHAR(5)); END
        INSERT INTO dbo.DistrictMaster (DistrictCode, DistrictName, StateId, IsActive, CreatedBy, CreatedDate) VALUES (@code, @districtName, @state, 1, @UserId, GETDATE());
        SET @district = SCOPE_IDENTITY();
    END

    -- city: named like a post office (head / delivery office first) -> holding areas of those names -> named like the district
    SELECT TOP (1) @city = c.CityId
    FROM dbo.CityMaster c JOIN @po p ON LOWER(LTRIM(RTRIM(c.CityName))) = LOWER(p.Name)
    WHERE c.DistrictId = @district AND c.IsActive = 1
    ORDER BY p.Rnk, p.Delivery DESC, c.CityId;
    IF @city IS NULL
        SELECT TOP (1) @city = c.CityId
        FROM dbo.CityMaster c
        JOIN dbo.AreaMaster a ON a.CityId = c.CityId AND a.IsActive = 1
        JOIN @po p ON LOWER(LTRIM(RTRIM(a.AreaName))) = LOWER(p.Name)
        WHERE c.DistrictId = @district AND c.IsActive = 1
        GROUP BY c.CityId ORDER BY COUNT(*) DESC, c.CityId;
    IF @city IS NULL   -- "Howrah" / "Howrah City" for the Howrah district (exact name first)
        SELECT TOP (1) @city = CityId FROM dbo.CityMaster
        WHERE DistrictId = @district AND IsActive = 1 AND LOWER(LTRIM(CityName)) LIKE LOWER(@districtName) + N'%'
        ORDER BY CASE WHEN REPLACE(LOWER(LTRIM(RTRIM(CityName))), N' ', N'') = REPLACE(LOWER(@districtName), N' ', N'') THEN 0 ELSE 1 END, CityId;
    IF @city IS NULL   -- a switched-off city of that name: switched on again rather than a second one
    BEGIN
        SELECT TOP (1) @city = CityId FROM dbo.CityMaster
        WHERE DistrictId = @district AND REPLACE(LOWER(LTRIM(RTRIM(CityName))), N' ', N'') = REPLACE(LOWER(@districtName), N' ', N'')
        ORDER BY CityId;
        IF @city IS NOT NULL UPDATE dbo.CityMaster SET IsActive = 1, ModifiedBy = @UserId, ModifiedDate = GETDATE() WHERE CityId = @city;
    END
    IF @city IS NULL
    BEGIN
        SET @n = 0; SET @code = N'C' + @Pincode;
        WHILE EXISTS (SELECT 1 FROM dbo.CityMaster WHERE CityCode = @code) BEGIN SET @n += 1; SET @code = N'C' + @Pincode + N'-' + CAST(@n AS NVARCHAR(5)); END
        INSERT INTO dbo.CityMaster (CityCode, CityName, DistrictId, IsActive, CreatedBy, CreatedDate) VALUES (@code, @districtName, @district, 1, @UserId, GETDATE());
        SET @city = SCOPE_IDENTITY();
    END

    END   -- @city IS NULL

    -- areas: an area of the city with the post office's name gets the PIN; otherwise a new area
    UPDATE a SET Pincode = @Pincode, ModifiedBy = @UserId, ModifiedDate = GETDATE()
    FROM dbo.AreaMaster a JOIN @po p ON LOWER(LTRIM(RTRIM(a.AreaName))) = LOWER(p.Name)
    WHERE a.CityId = @city AND a.Pincode IS NULL;

    DECLARE @name NVARCHAR(200);
    DECLARE pc CURSOR LOCAL FAST_FORWARD FOR
        SELECT p.Name FROM @po p
        WHERE NOT EXISTS (SELECT 1 FROM dbo.AreaMaster a WHERE a.CityId = @city AND LOWER(LTRIM(RTRIM(a.AreaName))) = LOWER(p.Name))
        ORDER BY p.Rnk, p.Delivery DESC, p.Name;
    OPEN pc; FETCH NEXT FROM pc INTO @name;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @n = 1; SET @code = N'P' + @Pincode + N'-1';
        WHILE EXISTS (SELECT 1 FROM dbo.AreaMaster WHERE AreaCode = @code) BEGIN SET @n += 1; SET @code = N'P' + @Pincode + N'-' + CAST(@n AS NVARCHAR(5)); END
        INSERT INTO dbo.AreaMaster (AreaCode, AreaName, CityId, Pincode, IsActive, CreatedBy, CreatedDate)
        VALUES (@code, @name, @city, @Pincode, 1, @UserId, GETDATE());
        FETCH NEXT FROM pc INTO @name;
    END
    CLOSE pc; DEALLOCATE pc;

    -- taken in full: next time from the masters only
    IF NOT EXISTS (SELECT 1 FROM dbo.PincodeImport WHERE Pincode = @Pincode)
        INSERT INTO dbo.PincodeImport (Pincode, OfficeCount, ImportedBy) VALUES (@Pincode, (SELECT COUNT(*) FROM @po), @UserId);
    COMMIT;

    EXEC dbo.usp_Api_Pincode_Lookup @Pincode;
END
GO

-- OPD/LookupPincode and IpdAdmission/LookupPincode (EMR.Web), and Pincode/Lookup (EMR.Api), go wherever that
-- controller's GetAreasByCity is mapped (OPD Registration / LAB B2C, IPD Admission)
DECLARE @page INT, @ctl INT, @controller NVARCHAR(100);
DECLARE pc CURSOR LOCAL FAST_FORWARD FOR
    SELECT DISTINCT Page_ID, Control_ID, Controller FROM dbo.PageEndpointMap
    WHERE App = 'WEB' AND Controller IN (N'OPD', N'IpdAdmission') AND Action = N'GetAreasByCity' AND Page_ID IS NOT NULL;
OPEN pc; FETCH NEXT FROM pc INTO @page, @ctl, @controller;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'GET',
         @Controller = @controller, @Action = N'LookupPincode', @Source = 'SEED';
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'API', @Http_Method = 'GET',
         @Controller = N'Pincode', @Action = N'Lookup', @Source = 'SEED';
    FETCH NEXT FROM pc INTO @page, @ctl, @controller;
END
CLOSE pc; DEALLOCATE pc;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2680 Pincode -> area lookup - done.';
GO
