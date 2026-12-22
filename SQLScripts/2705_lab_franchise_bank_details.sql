-- =============================================================================
-- 2705  Lab Franchise: bank details (1st tab of Add / Edit Franchise)
--
--   LabFranchiseMaster.Bank_Name, Bank_Branch_Name, Bank_IFSC, Bank_Account_No (all optional).
--   Indian formats, checked here and on the page:
--     IFSC        : 11 characters - 4 letters (bank), the digit 0, then 6 letters/digits (branch),
--                   e.g. SBIN0001234 (RBI format). Stored in capitals.
--     Account No. : digits only, 9 to 18 digits (the range Indian banks use).
--   IFSC and account number go together: one without the other is refused.
--   usp_Api_LabFranchiseMaster_SaveBank saves them (called by the API after the franchise is saved);
--   usp_Api_LabFranchiseMaster_GetById returns them.
-- Safe to re-run.
-- =============================================================================
SET NOCOUNT ON;
GO

IF COL_LENGTH('dbo.LabFranchiseMaster', 'Bank_Name') IS NULL
    ALTER TABLE dbo.LabFranchiseMaster ADD Bank_Name NVARCHAR(100) NULL;
IF COL_LENGTH('dbo.LabFranchiseMaster', 'Bank_Branch_Name') IS NULL
    ALTER TABLE dbo.LabFranchiseMaster ADD Bank_Branch_Name NVARCHAR(100) NULL;
IF COL_LENGTH('dbo.LabFranchiseMaster', 'Bank_IFSC') IS NULL
    ALTER TABLE dbo.LabFranchiseMaster ADD Bank_IFSC VARCHAR(11) NULL;
IF COL_LENGTH('dbo.LabFranchiseMaster', 'Bank_Account_No') IS NULL
    ALTER TABLE dbo.LabFranchiseMaster ADD Bank_Account_No VARCHAR(18) NULL;
GO

IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_LabFranchiseMaster_Bank_IFSC')
    ALTER TABLE dbo.LabFranchiseMaster WITH CHECK ADD CONSTRAINT CK_LabFranchiseMaster_Bank_IFSC
        CHECK (Bank_IFSC IS NULL OR (LEN(Bank_IFSC) = 11 AND Bank_IFSC LIKE '[A-Z][A-Z][A-Z][A-Z]0[A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9]'));
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_LabFranchiseMaster_Bank_Account_No')
    ALTER TABLE dbo.LabFranchiseMaster WITH CHECK ADD CONSTRAINT CK_LabFranchiseMaster_Bank_Account_No
        CHECK (Bank_Account_No IS NULL OR (LEN(Bank_Account_No) BETWEEN 9 AND 18 AND Bank_Account_No NOT LIKE '%[^0-9]%'));
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabFranchiseMaster_SaveBank
    @Franchise_ID      INT,
    @Bank_Name         NVARCHAR(100) = NULL,
    @Bank_Branch_Name  NVARCHAR(100) = NULL,
    @Bank_IFSC         VARCHAR(20)   = NULL,
    @Bank_Account_No   VARCHAR(30)   = NULL,
    @UserId            INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Bank_Name        = NULLIF(LTRIM(RTRIM(@Bank_Name)), N'');
    SET @Bank_Branch_Name = NULLIF(LTRIM(RTRIM(@Bank_Branch_Name)), N'');
    SET @Bank_IFSC        = NULLIF(UPPER(REPLACE(LTRIM(RTRIM(@Bank_IFSC)), ' ', '')), '');
    SET @Bank_Account_No  = NULLIF(REPLACE(LTRIM(RTRIM(@Bank_Account_No)), ' ', ''), '');

    IF @Bank_IFSC IS NOT NULL AND NOT (LEN(@Bank_IFSC) = 11
         AND @Bank_IFSC LIKE '[A-Z][A-Z][A-Z][A-Z]0[A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9]')
    BEGIN
        RAISERROR('Invalid IFSC code. It has 11 characters: 4 letters, then 0, then 6 letters or digits (e.g. SBIN0001234).', 16, 1);
        RETURN;
    END
    IF @Bank_Account_No IS NOT NULL AND NOT (LEN(@Bank_Account_No) BETWEEN 9 AND 18 AND @Bank_Account_No NOT LIKE '%[^0-9]%')
    BEGIN
        RAISERROR('Invalid bank account number. It must be 9 to 18 digits, numbers only.', 16, 1);
        RETURN;
    END
    IF (@Bank_IFSC IS NULL AND @Bank_Account_No IS NOT NULL) OR (@Bank_IFSC IS NOT NULL AND @Bank_Account_No IS NULL)
    BEGIN
        RAISERROR('Enter both the IFSC code and the account number for the bank details.', 16, 1);
        RETURN;
    END

    UPDATE dbo.LabFranchiseMaster
       SET Bank_Name = @Bank_Name, Bank_Branch_Name = @Bank_Branch_Name,
           Bank_IFSC = @Bank_IFSC, Bank_Account_No = @Bank_Account_No,
           ModifiedBy = ISNULL(@UserId, ModifiedBy), ModifiedDate = GETDATE()
     WHERE Franchise_ID = @Franchise_ID;
END
GO

-- GetById: + bank details (live definition, one change marked 2705)
-- 4. Stored Procedure: usp_Api_LabFranchiseMaster_GetById
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabFranchiseMaster_GetById
    @Franchise_ID INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT 
        f.Franchise_ID,
        f.CompanyId,
        f.Franchise_Code,
        f.Franchise_Name,
        ISNULL(f.Mobile_No, '') AS Mobile_No,
        f.Email,
        f.Franchise_Type,
        CASE f.Franchise_Type
            WHEN 1 THEN 'Collection Center'
            WHEN 2 THEN 'Franchise Lab'
            WHEN 3 THEN 'Pickup Point'
            WHEN 4 THEN 'Marketing'
            ELSE 'Unknown'
        END AS Franchise_Type_Name,
        f.Parent_Branch_ID,
        pb.BranchName AS Parent_Branch_Name,
        f.Onboarding_Date,
        f.Go_Live_Date,
        f.Agreement_Doc_Path,
        f.Agreement_Valid_From,
        f.Agreement_Valid_To,
        f.Status,
        f.Suspension_Reason,
        f.IsActive,
        f.IsNotificationRequired,
        f.PreprintedBarcode,
        f.IsReportHeaderRequired,
        f.Bank_Name, f.Bank_Branch_Name, f.Bank_IFSC, f.Bank_Account_No,   -- 2705
        f.Bypass_Credit_Limit,
        f.Bypass_Effective_From,
        f.Bypass_Effective_To,
        f.Bypass_Updated_By,
        f.Bypass_Updated_Date,
        COALESCE(NULLIF(bu.FullName, ''), bu.Username) AS Bypass_Updated_By_Name,
        f.CreatedBy,
        f.CreatedDate,
        f.ModifiedBy,
        f.ModifiedDate,

        -- Credit Limit Details
        c.Credit_ID,
        ISNULL(c.Credit_Facility_Type, 1) AS Credit_Facility_Type,
        CASE c.Credit_Facility_Type
            WHEN 1 THEN 'Prepaid (Wallet)'
            WHEN 2 THEN 'Postpaid (Credit)'
            WHEN 3 THEN 'Hybrid'
            ELSE 'Prepaid (Wallet)'
        END AS Credit_Facility_Type_Name,
        ISNULL(c.Credit_Limit, 0.00) AS Credit_Limit,
        c.Credit_Days,
        ISNULL(c.Grace_Days, 0) AS Grace_Days,
        c.Security_Deposit_Amount,
        c.Security_Deposit_Received_On,
        c.Interest_On_Overdue_Percent,
        ISNULL(c.Temporary_Limit_Increase, 0.00) AS Temporary_Limit_Increase,
        c.Temp_Limit_Valid_Till
    FROM dbo.LabFranchiseMaster f
    LEFT JOIN dbo.Branchmaster pb ON f.Parent_Branch_ID = pb.BranchID
    LEFT JOIN dbo.LabFranchiseCreditLimitMaster c ON f.Franchise_ID = c.Franchise_ID
    LEFT JOIN dbo.Users bu ON bu.Id = f.Bypass_Updated_By
    WHERE f.Franchise_ID = @Franchise_ID AND f.IsDeleted = 0;
END
GO
PRINT '2705 franchise bank details - done.';
GO
