-- ============================================================================
-- Migration: 2682_doctor_ip_agent.sql
-- Description: Doctor IP - "IP for Agent" beside "IP for Doctor" on the Doctor IP master.
--   An agent IP is set up exactly like a doctor IP (branch, effective period, frequency of disbursal,
--   commission % per test / profile / package) but for a B2B agent instead of a referral doctor.
--   In this phase the agent is a franchise (LabFranchiseMaster, AgentType 'F' as on LabOrder);
--   Agent_Type is kept so corporates ('C') can be added later.
--   * Agent_IP_Hdr / Agent_IP_Dtl - same columns as Doctor_IP_Hdr / Doctor_IP_Dtl (2176 + 2220), with
--     Agent_Type + Agent_ID in place of Doctor_ID / Speciality_ID.
--   * usp_AgentIp_GetFranchises / GetList / GetById / Save / ToggleStatus / Delete - the same rules as the
--     usp_DoctorIp_* procedures: one active IP per agent per branch for any period, % between 0 and 100.
--     Result columns use the names of the Doctor IP procedures (Doctor_IP_Hdr_ID, Doctor_IP_Dtl_ID) so the
--     API reads both with the same models; Ip_For = 'Agent' marks them.
--   * Endpoint map: DoctorIp/GetFranchises on MASTER.DOCTORIP (VIEW).
--   Only the master: commission calculation, the scheduled run and the reports stay doctor-only.
--   Run after 2220. Re-runnable.
-- ============================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- 1. Tables ------------------------------------------------------------------
IF OBJECT_ID('dbo.Agent_IP_Hdr', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.Agent_IP_Hdr
    (
        Agent_IP_Hdr_ID  INT IDENTITY(1,1) PRIMARY KEY,
        CompanyId        INT NOT NULL DEFAULT 1,
        Agent_Type       CHAR(1) NOT NULL CONSTRAINT DF_Agent_IP_Hdr_Agent_Type DEFAULT 'F'
                         CONSTRAINT CK_Agent_IP_Hdr_Agent_Type CHECK (Agent_Type IN ('F', 'C')),   -- F = franchise, C = corporate
        Agent_ID         INT NOT NULL,                                                              -- LabFranchiseMaster.Franchise_ID when 'F'
        Branch_ID        INT NOT NULL,
        Effective_From   DATE NOT NULL,
        Effective_To     DATE NOT NULL,
        Frequency_Of_Disbursal VARCHAR(20) NOT NULL DEFAULT 'Monthly',
        IsActive         BIT NOT NULL DEFAULT 1,
        IsDeleted        BIT NOT NULL DEFAULT 0,
        Created_By       INT NULL,
        CreatedDate      DATETIME NOT NULL DEFAULT GETDATE(),
        Updated_By       INT NULL,
        UpdatedDate      DATETIME NULL,
        CONSTRAINT CK_Agent_IP_Hdr_Dates CHECK (Effective_To >= Effective_From)
    );
    CREATE INDEX IX_Agent_IP_Hdr_Agent ON dbo.Agent_IP_Hdr (Agent_Type, Agent_ID, Branch_ID, IsDeleted);
END
GO

IF OBJECT_ID('dbo.Agent_IP_Dtl', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.Agent_IP_Dtl
    (
        Agent_IP_Dtl_ID  BIGINT IDENTITY(1,1) PRIMARY KEY,
        Agent_IP_Hdr_ID  INT NOT NULL REFERENCES dbo.Agent_IP_Hdr (Agent_IP_Hdr_ID),
        Item_Type        VARCHAR(10) NOT NULL CONSTRAINT DF_Agent_IP_Dtl_Item_Type DEFAULT 'Test'
                         CONSTRAINT CK_Agent_IP_Dtl_Item_Type CHECK (Item_Type IN ('Test', 'Profile', 'Package')),
        Department_ID    INT NULL,
        Category_ID      INT NULL,
        Sub_Category_ID  INT NULL,
        Test_ID          BIGINT NOT NULL,   -- LabInvestigationMaster.Test_ID, or the package's Profile_ID when Item_Type = 'Package'
        Commission_Rate  DECIMAL(18,2) NOT NULL,
        CONSTRAINT CK_Agent_IP_Dtl_Rate CHECK (Commission_Rate BETWEEN 0 AND 100)
    );
    CREATE UNIQUE INDEX UX_Agent_IP_Dtl_Item ON dbo.Agent_IP_Dtl (Agent_IP_Hdr_ID, Item_Type, Test_ID);
END
GO

-- 2. Lookup --------------------------------------------------------------------
-- Active franchises of the branch (Franchise Master, parent branch).
CREATE OR ALTER PROCEDURE dbo.usp_AgentIp_GetFranchises
    @CompanyId INT = NULL,
    @BranchId  INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT f.Franchise_ID AS Id,
           f.Franchise_Name + CASE WHEN ISNULL(f.Franchise_Code, '') = '' THEN '' ELSE ' (' + f.Franchise_Code + ')' END AS Name
    FROM dbo.LabFranchiseMaster f
    WHERE ISNULL(f.IsDeleted, 0) = 0 AND ISNULL(f.IsActive, 1) = 1
      AND (@CompanyId IS NULL OR f.CompanyId = @CompanyId)
      AND (@BranchId IS NULL OR f.Parent_Branch_ID = @BranchId)
    ORDER BY f.Franchise_Name;
END
GO

-- 3. CRUD ----------------------------------------------------------------------
CREATE OR ALTER PROCEDURE dbo.usp_AgentIp_GetList
    @CompanyId INT = NULL,
    @BranchId  INT = NULL,
    @Status    BIT = NULL,
    @Search    NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT h.Agent_IP_Hdr_ID AS Doctor_IP_Hdr_ID,
           'Agent' AS Ip_For,
           h.Agent_Type,
           h.Agent_ID AS Franchise_ID,
           f.Franchise_Name,
           h.Branch_ID,
           b.BranchName AS Branch_Name,
           h.Effective_From,
           h.Effective_To,
           h.IsActive,
           h.Frequency_Of_Disbursal,
           (SELECT COUNT(*) FROM dbo.Agent_IP_Dtl x WHERE x.Agent_IP_Hdr_ID = h.Agent_IP_Hdr_ID) AS Item_Count,
           (SELECT CAST(AVG(x.Commission_Rate) AS DECIMAL(18,2)) FROM dbo.Agent_IP_Dtl x WHERE x.Agent_IP_Hdr_ID = h.Agent_IP_Hdr_ID) AS Avg_Rate,
           h.CreatedDate,
           h.UpdatedDate
    FROM dbo.Agent_IP_Hdr h
    JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = h.Agent_ID AND h.Agent_Type = 'F'
    LEFT JOIN dbo.Branchmaster b ON b.BranchID = h.Branch_ID
    WHERE h.IsDeleted = 0
      AND (@CompanyId IS NULL OR h.CompanyId = @CompanyId)
      AND (@BranchId IS NULL OR h.Branch_ID = @BranchId)
      AND (@Status IS NULL OR h.IsActive = @Status)
      AND (@Search IS NULL OR LTRIM(RTRIM(@Search)) = ''
           OR f.Franchise_Name LIKE '%' + LTRIM(RTRIM(@Search)) + '%'
           OR f.Franchise_Code LIKE '%' + LTRIM(RTRIM(@Search)) + '%')
    ORDER BY f.Franchise_Name, h.Effective_From DESC;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_AgentIp_GetById
    @Id INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT h.Agent_IP_Hdr_ID AS Doctor_IP_Hdr_ID, h.CompanyId,
           'Agent' AS Ip_For, h.Agent_Type,
           h.Agent_ID AS Franchise_ID, f.Franchise_Name,
           h.Branch_ID, b.BranchName AS Branch_Name,
           h.Effective_From, h.Effective_To, h.Frequency_Of_Disbursal, h.IsActive,
           h.Created_By, h.CreatedDate, h.Updated_By, h.UpdatedDate
    FROM dbo.Agent_IP_Hdr h
    JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = h.Agent_ID AND h.Agent_Type = 'F'
    LEFT JOIN dbo.Branchmaster b ON b.BranchID = h.Branch_ID
    WHERE h.Agent_IP_Hdr_ID = @Id AND h.IsDeleted = 0;

    SELECT x.Agent_IP_Dtl_ID AS Doctor_IP_Dtl_ID, x.Agent_IP_Hdr_ID AS Doctor_IP_Hdr_ID, x.Test_ID,
           ISNULL(m.Test_Code, ph.Profile_Code) AS Test_Code,
           ISNULL(m.Test_Name, ph.Profile_Name) AS Test_Name,
           x.Item_Type,
           x.Department_ID, dep.DeptName AS Department_Name,
           x.Category_ID, c.Category_Name,
           x.Sub_Category_ID, sc.SubCategory_Name AS Sub_Category_Name,
           ISNULL(ISNULL(m.MRP, ph.MRP), 0) AS MRP, x.Commission_Rate
    FROM dbo.Agent_IP_Dtl x
    LEFT JOIN dbo.LabInvestigationMaster m ON x.Item_Type <> 'Package' AND m.Test_ID = x.Test_ID
    LEFT JOIN dbo.LabInvestigationProfileHeader ph ON x.Item_Type = 'Package' AND ph.Profile_ID = x.Test_ID
    LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = x.Department_ID
    LEFT JOIN dbo.LabTestCategoryMaster c ON c.Category_ID = x.Category_ID
    LEFT JOIN dbo.LabTestSubCategoryMaster sc ON sc.SubCategory_ID = x.Sub_Category_ID
    WHERE x.Agent_IP_Hdr_ID = @Id
    ORDER BY CASE WHEN x.Item_Type = 'Package' THEN 1 ELSE 0 END, dep.DeptName, c.Category_Name, ISNULL(m.Test_Name, ph.Profile_Name);
END
GO

-- Header + details in one transaction (same @DetailsJson as usp_DoctorIp_Save).
CREATE OR ALTER PROCEDURE dbo.usp_AgentIp_Save
    @Id            INT = 0,
    @CompanyId     INT = 1,
    @Agent_Type    CHAR(1) = 'F',
    @Agent_ID      INT,
    @Branch_ID     INT,
    @Effective_From DATE,
    @Effective_To   DATE,
    @Frequency_Of_Disbursal VARCHAR(20) = 'Monthly',
    @IsActive      BIT = 1,
    @DetailsJson   NVARCHAR(MAX),
    @UserId        INT = NULL,
    @NewId         INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET @NewId = NULLIF(@Id, 0);
    SET @Agent_Type = ISNULL(@Agent_Type, 'F');

    IF @Effective_To < @Effective_From
    BEGIN RAISERROR('Effective To must be on or after Effective From.', 16, 1); RETURN; END

    IF @Agent_Type <> 'F'
    BEGIN RAISERROR('Only a franchise can be selected as the agent.', 16, 1); RETURN; END

    IF NOT EXISTS (SELECT 1 FROM dbo.LabFranchiseMaster
                   WHERE Franchise_ID = @Agent_ID AND CompanyId = @CompanyId AND ISNULL(IsDeleted, 0) = 0 AND ISNULL(IsActive, 1) = 1)
    BEGIN RAISERROR('Select an active franchise.', 16, 1); RETURN; END

    IF @NewId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.Agent_IP_Hdr WHERE Agent_IP_Hdr_ID = @NewId AND IsDeleted = 0)
    BEGIN RAISERROR('Agent IP record not found.', 16, 1); RETURN; END

    IF @IsActive = 1 AND EXISTS (
        SELECT 1 FROM dbo.Agent_IP_Hdr
        WHERE Agent_Type = @Agent_Type AND Agent_ID = @Agent_ID AND Branch_ID = @Branch_ID AND IsDeleted = 0 AND IsActive = 1
          AND Agent_IP_Hdr_ID <> ISNULL(@NewId, 0)
          AND Effective_From <= @Effective_To AND Effective_To >= @Effective_From)
    BEGIN RAISERROR('This franchise already has an active Agent IP for this branch in an overlapping period.', 16, 1); RETURN; END

    IF @DetailsJson IS NULL OR ISJSON(@DetailsJson) = 0
    BEGIN RAISERROR('Add at least one test, profile or package with a commission %%.', 16, 1); RETURN; END

    DECLARE @D TABLE (IsPackage BIT NOT NULL, Test_ID BIGINT NOT NULL, Commission_Rate DECIMAL(18,2), PRIMARY KEY (IsPackage, Test_ID));
    INSERT INTO @D (IsPackage, Test_ID, Commission_Rate)
    SELECT j.IsPackage, j.Test_ID, MAX(j.Commission_Rate)
    FROM (SELECT CAST(CASE WHEN Item_Type = 'Package' THEN 1 ELSE 0 END AS BIT) AS IsPackage, Test_ID, Commission_Rate
          FROM OPENJSON(@DetailsJson)
               WITH (Item_Type VARCHAR(10) '$.Item_Type', Test_ID BIGINT '$.Test_ID', Commission_Rate DECIMAL(18,2) '$.Commission_Rate')) j
    WHERE j.Test_ID IS NOT NULL
    GROUP BY j.IsPackage, j.Test_ID;

    IF NOT EXISTS (SELECT 1 FROM @D)
    BEGIN RAISERROR('Add at least one test, profile or package with a commission %%.', 16, 1); RETURN; END
    IF EXISTS (SELECT 1 FROM @D WHERE Commission_Rate IS NULL OR Commission_Rate < 0 OR Commission_Rate > 100)
    BEGIN RAISERROR('Commission %% must be between 0 and 100 for every row.', 16, 1); RETURN; END

    BEGIN TRANSACTION;
    BEGIN TRY
        IF @NewId IS NULL
        BEGIN
            INSERT INTO dbo.Agent_IP_Hdr (CompanyId, Agent_Type, Agent_ID, Branch_ID, Effective_From, Effective_To, Frequency_Of_Disbursal, IsActive, Created_By)
            VALUES (@CompanyId, @Agent_Type, @Agent_ID, @Branch_ID, @Effective_From, @Effective_To, ISNULL(@Frequency_Of_Disbursal, 'Monthly'), ISNULL(@IsActive, 1), @UserId);
            SET @NewId = SCOPE_IDENTITY();
        END
        ELSE
        BEGIN
            UPDATE dbo.Agent_IP_Hdr
               SET Agent_Type = @Agent_Type, Agent_ID = @Agent_ID, Branch_ID = @Branch_ID,
                   Effective_From = @Effective_From, Effective_To = @Effective_To,
                   Frequency_Of_Disbursal = ISNULL(@Frequency_Of_Disbursal, 'Monthly'), IsActive = ISNULL(@IsActive, 1),
                   Updated_By = @UserId, UpdatedDate = GETDATE()
             WHERE Agent_IP_Hdr_ID = @NewId;
            DELETE FROM dbo.Agent_IP_Dtl WHERE Agent_IP_Hdr_ID = @NewId;
        END

        INSERT INTO dbo.Agent_IP_Dtl (Agent_IP_Hdr_ID, Item_Type, Department_ID, Category_ID, Sub_Category_ID, Test_ID, Commission_Rate)
        SELECT @NewId, CASE WHEN m.Is_Profile_Test = 1 THEN 'Profile' ELSE 'Test' END,
               ISNULL(m.Department_ID, c.Department_ID), m.Category_ID, m.SubCategory_ID, d.Test_ID, d.Commission_Rate
        FROM @D d
        JOIN dbo.LabInvestigationMaster m ON m.Test_ID = d.Test_ID AND m.IsDeleted = 0
        LEFT JOIN dbo.LabTestCategoryMaster c ON c.Category_ID = m.Category_ID
        WHERE d.IsPackage = 0;

        INSERT INTO dbo.Agent_IP_Dtl (Agent_IP_Hdr_ID, Item_Type, Test_ID, Commission_Rate)
        SELECT @NewId, 'Package', d.Test_ID, d.Commission_Rate
        FROM @D d
        JOIN dbo.LabInvestigationProfileHeader ph ON ph.Profile_ID = d.Test_ID AND ph.IsDeleted = 0 AND ph.Profile_Type = 2
        WHERE d.IsPackage = 1;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_AgentIp_ToggleStatus
    @Id INT, @IsActive BIT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Type CHAR(1), @Agent INT, @Branch INT, @From DATE, @To DATE;
    SELECT @Type = Agent_Type, @Agent = Agent_ID, @Branch = Branch_ID, @From = Effective_From, @To = Effective_To
    FROM dbo.Agent_IP_Hdr WHERE Agent_IP_Hdr_ID = @Id AND IsDeleted = 0;
    IF @Agent IS NULL BEGIN RAISERROR('Agent IP record not found.', 16, 1); RETURN; END

    IF @IsActive = 1 AND EXISTS (
        SELECT 1 FROM dbo.Agent_IP_Hdr
        WHERE Agent_Type = @Type AND Agent_ID = @Agent AND Branch_ID = @Branch AND IsDeleted = 0 AND IsActive = 1
          AND Agent_IP_Hdr_ID <> @Id AND Effective_From <= @To AND Effective_To >= @From)
    BEGIN RAISERROR('Cannot activate: another active Agent IP for this franchise and branch overlaps this period.', 16, 1); RETURN; END

    UPDATE dbo.Agent_IP_Hdr SET IsActive = @IsActive, Updated_By = @UserId, UpdatedDate = GETDATE() WHERE Agent_IP_Hdr_ID = @Id;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_AgentIp_Delete
    @Id INT, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.Agent_IP_Hdr WHERE Agent_IP_Hdr_ID = @Id AND IsDeleted = 0)
    BEGIN RAISERROR('Agent IP record not found or already deleted.', 16, 1); RETURN; END
    UPDATE dbo.Agent_IP_Hdr SET IsDeleted = 1, IsActive = 0, Updated_By = @UserId, UpdatedDate = GETDATE() WHERE Agent_IP_Hdr_ID = @Id;
END
GO

-- 4. Endpoint map: the franchise dropdown is part of the Doctor IP master page (VIEW) ------------------
DECLARE @page INT, @view INT;
DECLARE pc CURSOR LOCAL FAST_FORWARD FOR
    SELECT p.Page_ID, c.Control_ID FROM dbo.PageMaster p
    LEFT JOIN dbo.PageControlMaster c ON c.Page_ID = p.Page_ID AND c.Control_Code = 'VIEW'
    WHERE p.Page_Code = 'MASTER.DOCTORIP';
OPEN pc; FETCH NEXT FROM pc INTO @page, @view;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET',
         @Controller = N'DoctorIp', @Action = N'GetFranchises', @Source = 'SEED';
    FETCH NEXT FROM pc INTO @page, @view;
END
CLOSE pc; DEALLOCATE pc;
GO

PRINT 'Script 2682 applied: Doctor IP - IP for Agent (franchise).';
GO
