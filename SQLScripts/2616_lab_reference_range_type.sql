-- ============================================================================
-- Migration: 2616_lab_reference_range_type.sql
-- Description: Reference Range Type on LabReferenceRangeMaster
--   ReferenceRangeType  1 = Quantitative (default; every existing range), 2 = Qualitative, 3 = Impression
--   Qualitative_Values  type 2: the expected values, comma separated, from Negative, Positive, Absent, Present
--   Impression_Text     type 3: free text, max 50 characters - per age / gender bracket (BulkSave reads it from each row);
--                       an Impression bracket keeps its Min / Max (Tier / Thresholds are Quantitative only)
--   Unit_ID becomes optional (qualitative / impression tests have no unit); a quantitative range still needs one.
--   Procedures: Create / Update / BulkSave / GetList / GetById take and return the three fields; GetNumericTests also
--   lists Select / Text / Descriptive tests. Reporting procedures are not changed.
--   Re-runnable.
-- ============================================================================
SET NOCOUNT ON;
GO

IF COL_LENGTH('dbo.LabReferenceRangeMaster', 'ReferenceRangeType') IS NULL
    ALTER TABLE dbo.LabReferenceRangeMaster ADD ReferenceRangeType TINYINT NOT NULL
        CONSTRAINT DF_LabRefRange_ReferenceRangeType DEFAULT (1);
GO
IF COL_LENGTH('dbo.LabReferenceRangeMaster', 'Qualitative_Values') IS NULL
    ALTER TABLE dbo.LabReferenceRangeMaster ADD Qualitative_Values NVARCHAR(100) NULL;
GO
IF COL_LENGTH('dbo.LabReferenceRangeMaster', 'Impression_Text') IS NULL
    ALTER TABLE dbo.LabReferenceRangeMaster ADD Impression_Text NVARCHAR(50) NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_LabRefRange_ReferenceRangeType')
    ALTER TABLE dbo.LabReferenceRangeMaster ADD CONSTRAINT CK_LabRefRange_ReferenceRangeType CHECK (ReferenceRangeType IN (1, 2, 3));
GO
IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.LabReferenceRangeMaster') AND name = N'Unit_ID' AND is_nullable = 0)
    ALTER TABLE dbo.LabReferenceRangeMaster ALTER COLUMN Unit_ID INT NULL;
GO

-- The qualitative values in a fixed order, without repeats; only Negative / Positive / Absent / Present. NULL = none.
CREATE OR ALTER FUNCTION dbo.ufn_LabRefRange_QualitativeList (@Values NVARCHAR(400))
RETURNS NVARCHAR(100)
AS
BEGIN
    DECLARE @r NVARCHAR(100);
    SELECT @r = STRING_AGG(v.Name, N', ') WITHIN GROUP (ORDER BY v.Ord)
    FROM (VALUES (1, N'Negative'), (2, N'Positive'), (3, N'Absent'), (4, N'Present')) v (Ord, Name)
    WHERE EXISTS (SELECT 1 FROM STRING_SPLIT(ISNULL(@Values, N''), N',') s WHERE LTRIM(RTRIM(s.value)) = v.Name);
    RETURN @r;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReferenceRange_Create
    @CompanyId                 INT,
    @Test_ID                   INT,
    @Method_ID                 INT = NULL,
    @Unit_ID                   INT = NULL,
    @Is_Common_For_All         BIT = 0,
    @Age_From                  DECIMAL(6,2),
    @Age_To                    DECIMAL(6,2),
    @Age_Unit                  VARCHAR(20) = 'Years',
    @Gender                    VARCHAR(20) = 'All',
    @Pregnancy_Trimester       VARCHAR(50) = 'Not Applicable',
    @Low_Value                 DECIMAL(18,4) = NULL,
    @High_Value                DECIMAL(18,4) = NULL,
    @Tier                      VARCHAR(50) = NULL,
    @Low_Threshold             DECIMAL(18,4) = NULL,
    @High_Threshold            DECIMAL(18,4) = NULL,
    @Notification_Required     BIT = 0,
    @Acknowledgement_Required  BIT = 0,
    @Special_Remarks           NVARCHAR(1000) = NULL,
    @Range_Source              NVARCHAR(500) = NULL,
    @Effective_From            DATE,
    @Effective_To              DATE = NULL,
    @Status                    BIT = 1,
    @ReferenceRangeType        TINYINT = 1,
    @Qualitative_Values        NVARCHAR(100) = NULL,
    @Impression_Text           NVARCHAR(200) = NULL,   -- wider than the column, so a longer text is refused, not cut
    @CreatedBy                 INT = NULL,
    @NewRefRange_ID            INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    -- 2616: reference range type
    SET @ReferenceRangeType = ISNULL(NULLIF(@ReferenceRangeType, 0), 1);
    IF @ReferenceRangeType NOT IN (1, 2, 3)
    BEGIN
        RAISERROR('Reference Range Type must be 1 (Quantitative), 2 (Qualitative) or 3 (Impression).', 16, 1);
        RETURN;
    END
    IF @ReferenceRangeType = 2
    BEGIN
        SET @Qualitative_Values = dbo.ufn_LabRefRange_QualitativeList(@Qualitative_Values);
        IF @Qualitative_Values IS NULL
        BEGIN
            RAISERROR('Select at least one qualitative value (Negative, Positive, Absent, Present).', 16, 1);
            RETURN;
        END
    END
    IF @ReferenceRangeType = 3
    BEGIN
        SET @Impression_Text = NULLIF(LTRIM(RTRIM(@Impression_Text)), N'');
        IF @Impression_Text IS NULL OR LEN(@Impression_Text) > 50
        BEGIN
            RAISERROR('Impression is required and must be at most 50 characters.', 16, 1);
            RETURN;
        END
    END
    IF @ReferenceRangeType <> 2 SET @Qualitative_Values = NULL;
    IF @ReferenceRangeType <> 3 SET @Impression_Text = NULL;
    -- Min / Max stay for Quantitative and Impression; Tier and Thresholds are Quantitative only
    IF @ReferenceRangeType = 2
        SELECT @Low_Value = NULL, @High_Value = NULL;
    IF @ReferenceRangeType <> 1
        SELECT @Tier = NULL, @Low_Threshold = NULL, @High_Threshold = NULL;
    IF @Unit_ID = 0 SET @Unit_ID = NULL;

    -- Validation
    IF NOT EXISTS (SELECT 1 FROM dbo.LabInvestigationMaster WHERE Test_ID = @Test_ID AND IsDeleted = 0)
    BEGIN
        RAISERROR('Selected Test is invalid or does not exist.', 16, 1);
        RETURN;
    END

    -- a unit is needed only for a quantitative range (2616)
    IF (@ReferenceRangeType = 1 OR @Unit_ID IS NOT NULL)
       AND NOT EXISTS (SELECT 1 FROM dbo.LabUnitMaster WHERE Unit_ID = @Unit_ID AND IsDeleted = 0)
    BEGIN
        RAISERROR('Selected Unit is invalid or does not exist.', 16, 1);
        RETURN;
    END

    IF @Age_From < 0 OR @Age_To < 0 OR @Age_From > @Age_To
    BEGIN
        RAISERROR('Age From must be less than or equal to Age To and non-negative.', 16, 1);
        RETURN;
    END

    IF @Low_Value IS NOT NULL AND @High_Value IS NOT NULL AND @Low_Value > @High_Value
    BEGIN
        RAISERROR('Low Value must be less than or equal to High Value.', 16, 1);
        RETURN;
    END

    IF @Low_Threshold IS NOT NULL AND @High_Threshold IS NOT NULL AND @Low_Threshold > @High_Threshold
    BEGIN
        RAISERROR('Low Threshold must be less than or equal to High Threshold.', 16, 1);
        RETURN;
    END

    IF @Effective_To IS NOT NULL AND @Effective_From > @Effective_To
    BEGIN
        RAISERROR('Effective From must be before or equal to Effective To.', 16, 1);
        RETURN;
    END

    -- If Method_ID is null, try to inherit from test
    IF @Method_ID IS NULL OR @Method_ID = 0
    BEGIN
        SELECT @Method_ID = Method_ID FROM dbo.LabInvestigationMaster WHERE Test_ID = @Test_ID;
    END

    -- If saving a common range, supersede all existing ranges for this test
    IF @Is_Common_For_All = 1
    BEGIN
        UPDATE dbo.LabReferenceRangeMaster
        SET IsDeleted = 1,
            ModifiedBy = @CreatedBy,
            ModifiedDate = GETDATE()
        WHERE Test_ID = @Test_ID
          AND CompanyId = @CompanyId
          AND IsDeleted = 0;
    END

    INSERT INTO dbo.LabReferenceRangeMaster (
        CompanyId,
        Test_ID,
        Method_ID,
        Unit_ID,
        Is_Common_For_All,
        Age_From,
        Age_To,
        Age_Unit,
        Gender,
        Pregnancy_Trimester,
        Low_Value,
        High_Value,
        Tier,
        Low_Threshold,
        High_Threshold,
        Notification_Required,
        Acknowledgement_Required,
        Special_Remarks,
        ReferenceRangeType,
        Qualitative_Values,
        Impression_Text,
        Range_Source,
        Effective_From,
        Effective_To,
        Status,
        IsDeleted,
        CreatedBy,
        CreatedDate
    )
    VALUES (
        @CompanyId,
        @Test_ID,
        @Method_ID,
        @Unit_ID,
        ISNULL(@Is_Common_For_All, 0),
        @Age_From,
        @Age_To,
        ISNULL(@Age_Unit, 'Years'),
        ISNULL(@Gender, 'All'),
        ISNULL(@Pregnancy_Trimester, 'Not Applicable'),
        @Low_Value,
        @High_Value,
        @Tier,
        @Low_Threshold,
        @High_Threshold,
        ISNULL(@Notification_Required, 0),
        ISNULL(@Acknowledgement_Required, 0),
        @Special_Remarks,
        @ReferenceRangeType,
        @Qualitative_Values,
        @Impression_Text,
        @Range_Source,
        @Effective_From,
        @Effective_To,
        ISNULL(@Status, 1),
        0,
        @CreatedBy,
        GETDATE()
    );

    SET @NewRefRange_ID = SCOPE_IDENTITY();
END

GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReferenceRange_Update
    @RefRange_ID               INT,
    @CompanyId                 INT,
    @Test_ID                   INT,
    @Method_ID                 INT = NULL,
    @Unit_ID                   INT = NULL,
    @Is_Common_For_All         BIT = 0,
    @Age_From                  DECIMAL(6,2),
    @Age_To                    DECIMAL(6,2),
    @Age_Unit                  VARCHAR(20) = 'Years',
    @Gender                    VARCHAR(20) = 'All',
    @Pregnancy_Trimester       VARCHAR(50) = 'Not Applicable',
    @Low_Value                 DECIMAL(18,4) = NULL,
    @High_Value                DECIMAL(18,4) = NULL,
    @Tier                      VARCHAR(50) = NULL,
    @Low_Threshold             DECIMAL(18,4) = NULL,
    @High_Threshold            DECIMAL(18,4) = NULL,
    @Notification_Required     BIT = 0,
    @Acknowledgement_Required  BIT = 0,
    @Special_Remarks           NVARCHAR(1000) = NULL,
    @Range_Source              NVARCHAR(500) = NULL,
    @Effective_From            DATE,
    @Effective_To              DATE = NULL,
    @Status                    BIT,
    @ReferenceRangeType        TINYINT = 1,
    @Qualitative_Values        NVARCHAR(100) = NULL,
    @Impression_Text           NVARCHAR(200) = NULL,   -- wider than the column, so a longer text is refused, not cut,
    @ModifiedBy                INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    -- 2616: reference range type
    SET @ReferenceRangeType = ISNULL(NULLIF(@ReferenceRangeType, 0), 1);
    IF @ReferenceRangeType NOT IN (1, 2, 3)
    BEGIN
        RAISERROR('Reference Range Type must be 1 (Quantitative), 2 (Qualitative) or 3 (Impression).', 16, 1);
        RETURN;
    END
    IF @ReferenceRangeType = 2
    BEGIN
        SET @Qualitative_Values = dbo.ufn_LabRefRange_QualitativeList(@Qualitative_Values);
        IF @Qualitative_Values IS NULL
        BEGIN
            RAISERROR('Select at least one qualitative value (Negative, Positive, Absent, Present).', 16, 1);
            RETURN;
        END
    END
    IF @ReferenceRangeType = 3
    BEGIN
        SET @Impression_Text = NULLIF(LTRIM(RTRIM(@Impression_Text)), N'');
        IF @Impression_Text IS NULL OR LEN(@Impression_Text) > 50
        BEGIN
            RAISERROR('Impression is required and must be at most 50 characters.', 16, 1);
            RETURN;
        END
    END
    IF @ReferenceRangeType <> 2 SET @Qualitative_Values = NULL;
    IF @ReferenceRangeType <> 3 SET @Impression_Text = NULL;
    -- Min / Max stay for Quantitative and Impression; Tier and Thresholds are Quantitative only
    IF @ReferenceRangeType = 2
        SELECT @Low_Value = NULL, @High_Value = NULL;
    IF @ReferenceRangeType <> 1
        SELECT @Tier = NULL, @Low_Threshold = NULL, @High_Threshold = NULL;
    IF @Unit_ID = 0 SET @Unit_ID = NULL;

    IF NOT EXISTS (SELECT 1 FROM dbo.LabReferenceRangeMaster WHERE RefRange_ID = @RefRange_ID AND CompanyId = @CompanyId AND IsDeleted = 0)
    BEGIN
        RAISERROR('Reference range record not found.', 16, 1);
        RETURN;
    END

    IF NOT EXISTS (SELECT 1 FROM dbo.LabInvestigationMaster WHERE Test_ID = @Test_ID AND IsDeleted = 0)
    BEGIN
        RAISERROR('Selected Test is invalid or does not exist.', 16, 1);
        RETURN;
    END

    -- a unit is needed only for a quantitative range (2616)
    IF (@ReferenceRangeType = 1 OR @Unit_ID IS NOT NULL)
       AND NOT EXISTS (SELECT 1 FROM dbo.LabUnitMaster WHERE Unit_ID = @Unit_ID AND IsDeleted = 0)
    BEGIN
        RAISERROR('Selected Unit is invalid or does not exist.', 16, 1);
        RETURN;
    END

    IF @Age_From < 0 OR @Age_To < 0 OR @Age_From > @Age_To
    BEGIN
        RAISERROR('Age From must be less than or equal to Age To and non-negative.', 16, 1);
        RETURN;
    END

    IF @Low_Value IS NOT NULL AND @High_Value IS NOT NULL AND @Low_Value > @High_Value
    BEGIN
        RAISERROR('Low Value must be less than or equal to High Value.', 16, 1);
        RETURN;
    END

    IF @Low_Threshold IS NOT NULL AND @High_Threshold IS NOT NULL AND @Low_Threshold > @High_Threshold
    BEGIN
        RAISERROR('Low Threshold must be less than or equal to High Threshold.', 16, 1);
        RETURN;
    END

    IF @Effective_To IS NOT NULL AND @Effective_From > @Effective_To
    BEGIN
        RAISERROR('Effective From must be before or equal to Effective To.', 16, 1);
        RETURN;
    END

    -- If Method_ID is null, try to inherit from test
    IF @Method_ID IS NULL OR @Method_ID = 0
    BEGIN
        SELECT @Method_ID = Method_ID FROM dbo.LabInvestigationMaster WHERE Test_ID = @Test_ID;
    END

    -- If updating to a common range, deactivate any other records for this test
    IF @Is_Common_For_All = 1
    BEGIN
        UPDATE dbo.LabReferenceRangeMaster
        SET IsDeleted = 1,
            ModifiedBy = @ModifiedBy,
            ModifiedDate = GETDATE()
        WHERE Test_ID = @Test_ID
          AND CompanyId = @CompanyId
          AND RefRange_ID <> @RefRange_ID
          AND IsDeleted = 0;
    END

    UPDATE dbo.LabReferenceRangeMaster
    SET 
        Test_ID                  = @Test_ID,
        Method_ID                = @Method_ID,
        Unit_ID                  = @Unit_ID,
        Is_Common_For_All        = ISNULL(@Is_Common_For_All, 0),
        Age_From                 = @Age_From,
        Age_To                   = @Age_To,
        Age_Unit                 = ISNULL(@Age_Unit, 'Years'),
        Gender                   = ISNULL(@Gender, 'All'),
        Pregnancy_Trimester      = ISNULL(@Pregnancy_Trimester, 'Not Applicable'),
        Low_Value                = @Low_Value,
        High_Value               = @High_Value,
        Tier                     = @Tier,
        Low_Threshold            = @Low_Threshold,
        High_Threshold           = @High_Threshold,
        Notification_Required    = ISNULL(@Notification_Required, 0),
        Acknowledgement_Required = ISNULL(@Acknowledgement_Required, 0),
        Special_Remarks          = @Special_Remarks,
        ReferenceRangeType       = @ReferenceRangeType,
        Qualitative_Values       = @Qualitative_Values,
        Impression_Text          = @Impression_Text,
        Range_Source             = @Range_Source,
        Effective_From           = @Effective_From,
        Effective_To             = @Effective_To,
        Status                   = @Status,
        ModifiedBy               = @ModifiedBy,
        ModifiedDate             = GETDATE()
    WHERE RefRange_ID = @RefRange_ID
      AND CompanyId = @CompanyId
      AND IsDeleted = 0;
END

GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReferenceRange_BulkSave
    @CompanyId                 INT,
    @Test_ID                   INT,
    @Method_ID                 INT = NULL,
    @Unit_ID                   INT = NULL,
    @Is_Common_For_All         BIT = 0,
    @Notification_Required     BIT = 0,
    @Acknowledgement_Required  BIT = 0,
    @Range_Source              NVARCHAR(500) = NULL,
    @Effective_From            DATE,
    @Effective_To              DATE = NULL,
    @RangeItemsJson            NVARCHAR(MAX), -- JSON Array of range items
    @ReferenceRangeType        TINYINT = 1,
    @Qualitative_Values        NVARCHAR(100) = NULL,
    @Impression_Text           NVARCHAR(200) = NULL,   -- wider than the column, so a longer text is refused, not cut
    @CreatedBy                 INT = NULL,
    @InsertedCount             INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- 2616: reference range type
    SET @ReferenceRangeType = ISNULL(NULLIF(@ReferenceRangeType, 0), 1);
    IF @ReferenceRangeType NOT IN (1, 2, 3)
    BEGIN
        RAISERROR('Reference Range Type must be 1 (Quantitative), 2 (Qualitative) or 3 (Impression).', 16, 1);
        RETURN;
    END
    IF @ReferenceRangeType = 2
    BEGIN
        SET @Qualitative_Values = dbo.ufn_LabRefRange_QualitativeList(@Qualitative_Values);
        IF @Qualitative_Values IS NULL
        BEGIN
            RAISERROR('Select at least one qualitative value (Negative, Positive, Absent, Present).', 16, 1);
            RETURN;
        END
    END
    -- Impression: each bracket has its own text (JSON Impression_Text), @Impression_Text is the fallback for a bracket without one
    IF @ReferenceRangeType = 3
    BEGIN
        SET @Impression_Text = NULLIF(LTRIM(RTRIM(@Impression_Text)), N'');
        IF EXISTS (SELECT 1 FROM OPENJSON(@RangeItemsJson) WITH (Impression_Text NVARCHAR(200) '$.Impression_Text') j
                   WHERE LEN(COALESCE(NULLIF(LTRIM(RTRIM(j.Impression_Text)), N''), @Impression_Text, N'')) NOT BETWEEN 1 AND 50)
        BEGIN
            RAISERROR('Every bracket needs an impression of at most 50 characters.', 16, 1);
            RETURN;
        END
    END
    IF @ReferenceRangeType <> 2 SET @Qualitative_Values = NULL;
    IF @ReferenceRangeType <> 3 SET @Impression_Text = NULL;
    -- Min / Max stay for Quantitative and Impression; Tier and Thresholds are Quantitative only
    IF @Unit_ID = 0 SET @Unit_ID = NULL;

    BEGIN TRY
        BEGIN TRANSACTION;

        IF NOT EXISTS (SELECT 1 FROM dbo.LabInvestigationMaster WHERE Test_ID = @Test_ID AND IsDeleted = 0)
        BEGIN
            RAISERROR('Selected Test is invalid or does not exist.', 16, 1);
            ROLLBACK TRANSACTION;
            RETURN;
        END

        IF (@ReferenceRangeType = 1 OR @Unit_ID IS NOT NULL)
           AND NOT EXISTS (SELECT 1 FROM dbo.LabUnitMaster WHERE Unit_ID = @Unit_ID AND IsDeleted = 0)
        BEGIN
            RAISERROR('Selected Unit is invalid or does not exist.', 16, 1);
            ROLLBACK TRANSACTION;
            RETURN;
        END

        -- If Method_ID is null, try to inherit from test
        IF @Method_ID IS NULL OR @Method_ID = 0
        BEGIN
            SELECT @Method_ID = Method_ID FROM dbo.LabInvestigationMaster WHERE Test_ID = @Test_ID;
        END

        -- Soft delete all existing reference range records for this test & company
        UPDATE dbo.LabReferenceRangeMaster
        SET IsDeleted = 1,
            ModifiedBy = @CreatedBy,
            ModifiedDate = GETDATE()
        WHERE Test_ID = @Test_ID
          AND CompanyId = @CompanyId
          AND IsDeleted = 0;

        -- Insert new reference range brackets
        INSERT INTO dbo.LabReferenceRangeMaster (
            CompanyId,
            Test_ID,
            Method_ID,
            Unit_ID,
            Is_Common_For_All,
            Age_From,
            Age_To,
            Age_Unit,
            Gender,
            Pregnancy_Trimester,
            Low_Value,
            High_Value,
            Tier,
            Low_Threshold,
            High_Threshold,
            Notification_Required,
            Acknowledgement_Required,
            Special_Remarks,
            ReferenceRangeType,
            Qualitative_Values,
            Impression_Text,
            Range_Source,
            Effective_From,
            Effective_To,
            Status,
            IsDeleted,
            CreatedBy,
            CreatedDate
        )
        SELECT 
            @CompanyId,
            @Test_ID,
            @Method_ID,
            @Unit_ID,
            @Is_Common_For_All,
            j.Age_From,
            j.Age_To,
            ISNULL(j.Age_Unit, 'Years'),
            ISNULL(j.Gender, 'All'),
            ISNULL(j.Pregnancy_Trimester, 'Not Applicable'),
            CASE WHEN @ReferenceRangeType IN (1, 3) THEN j.Low_Value END,
            CASE WHEN @ReferenceRangeType IN (1, 3) THEN j.High_Value END,
            CASE WHEN @ReferenceRangeType = 1 THEN j.Tier END,
            CASE WHEN @ReferenceRangeType = 1 THEN j.Low_Threshold END,
            CASE WHEN @ReferenceRangeType = 1 THEN j.High_Threshold END,
            ISNULL(@Notification_Required, 0),
            ISNULL(@Acknowledgement_Required, 0),
            j.Special_Remarks,
            @ReferenceRangeType,
            @Qualitative_Values,
            CASE WHEN @ReferenceRangeType = 3 THEN COALESCE(NULLIF(LTRIM(RTRIM(j.Impression_Text)), N''), @Impression_Text) END,
            @Range_Source,
            @Effective_From,
            @Effective_To,
            1, -- Active by default
            0,
            @CreatedBy,
            GETDATE()
        FROM OPENJSON(@RangeItemsJson)
        WITH (
            Age_From            DECIMAL(6,2)    '$.Age_From',
            Age_To              DECIMAL(6,2)    '$.Age_To',
            Age_Unit            VARCHAR(20)     '$.Age_Unit',
            Gender              VARCHAR(20)     '$.Gender',
            Pregnancy_Trimester VARCHAR(50)     '$.Pregnancy_Trimester',
            Low_Value           DECIMAL(18,4)   '$.Low_Value',
            High_Value          DECIMAL(18,4)   '$.High_Value',
            Tier                VARCHAR(50)     '$.Tier',
            Low_Threshold       DECIMAL(18,4)   '$.Low_Threshold',
            High_Threshold      DECIMAL(18,4)   '$.High_Threshold',
            Special_Remarks     NVARCHAR(1000)  '$.Special_Remarks',
            Impression_Text     NVARCHAR(200)   '$.Impression_Text'
        ) AS j;

        SET @InsertedCount = @@ROWCOUNT;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END

GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReferenceRange_GetList
    @Test_ID     INT = NULL,
    @Gender      VARCHAR(20) = NULL,
    @Status      BIT = NULL,
    @Search      NVARCHAR(100) = NULL,
    @CompanyId   INT = 1
AS
BEGIN
    SET NOCOUNT ON;

    SELECT 
        r.RefRange_ID,
        r.CompanyId,
        r.Test_ID,
        t.Test_Code,
        t.Test_Name,
        r.Method_ID,
        m.Method_Name,
        r.Unit_ID,
        u.Unit_Name,
        u.Unit_Symbol,
        r.Is_Common_For_All,
        r.Age_From,
        r.Age_To,
        r.Age_Unit,
        r.Gender,
        r.Pregnancy_Trimester,
        r.Low_Value,
        r.High_Value,
        r.Tier,
        r.Low_Threshold,
        r.High_Threshold,
        r.Notification_Required,
        r.Acknowledgement_Required,
        r.Special_Remarks,
        ISNULL(r.ReferenceRangeType, 1) AS ReferenceRangeType,
        r.Qualitative_Values,
        r.Impression_Text,
        r.Range_Source,
        r.Effective_From,
        r.Effective_To,
        r.Status,
        r.CreatedDate,
        r.ModifiedDate
    FROM dbo.LabReferenceRangeMaster r
    INNER JOIN dbo.LabInvestigationMaster t ON r.Test_ID = t.Test_ID
    LEFT JOIN dbo.LabTestMethodMaster m ON r.Method_ID = m.Method_ID
    LEFT JOIN dbo.LabUnitMaster u ON r.Unit_ID = u.Unit_ID
    WHERE r.CompanyId = @CompanyId
      AND r.IsDeleted = 0
      AND (@Test_ID IS NULL OR r.Test_ID = @Test_ID)
      AND (@Gender IS NULL OR @Gender = '' OR r.Gender = @Gender)
      AND (@Status IS NULL OR r.Status = @Status)
      AND (@Search IS NULL OR @Search = '' OR (
            t.Test_Name LIKE '%' + @Search + '%' OR
            t.Test_Code LIKE '%' + @Search + '%' OR
            ISNULL(m.Method_Name, '') LIKE '%' + @Search + '%' OR
            ISNULL(r.Tier, '') LIKE '%' + @Search + '%' OR
            ISNULL(r.Special_Remarks, '') LIKE '%' + @Search + '%' OR
            ISNULL(r.Qualitative_Values, '') LIKE '%' + @Search + '%' OR
            ISNULL(r.Impression_Text, '') LIKE '%' + @Search + '%' OR
            ISNULL(r.Range_Source, '') LIKE '%' + @Search + '%'
      ))
    ORDER BY t.Test_Name ASC, r.Gender ASC, r.Age_From ASC, r.RefRange_ID DESC;
END

GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReferenceRange_GetById
    @RefRange_ID INT,
    @CompanyId   INT = 1
AS
BEGIN
    SET NOCOUNT ON;

    SELECT 
        r.RefRange_ID,
        r.CompanyId,
        r.Test_ID,
        t.Test_Code,
        t.Test_Name,
        r.Method_ID,
        m.Method_Name,
        r.Unit_ID,
        u.Unit_Name,
        u.Unit_Symbol,
        r.Is_Common_For_All,
        r.Age_From,
        r.Age_To,
        r.Age_Unit,
        r.Gender,
        r.Pregnancy_Trimester,
        r.Low_Value,
        r.High_Value,
        r.Tier,
        r.Low_Threshold,
        r.High_Threshold,
        r.Notification_Required,
        r.Acknowledgement_Required,
        r.Special_Remarks,
        ISNULL(r.ReferenceRangeType, 1) AS ReferenceRangeType,
        r.Qualitative_Values,
        r.Impression_Text,
        r.Range_Source,
        r.Effective_From,
        r.Effective_To,
        r.Status,
        r.CreatedBy,
        r.CreatedDate,
        r.ModifiedBy,
        r.ModifiedDate
    FROM dbo.LabReferenceRangeMaster r
    INNER JOIN dbo.LabInvestigationMaster t ON r.Test_ID = t.Test_ID
    LEFT JOIN dbo.LabTestMethodMaster m ON r.Method_ID = m.Method_ID
    LEFT JOIN dbo.LabUnitMaster u ON r.Unit_ID = u.Unit_ID
    WHERE r.RefRange_ID = @RefRange_ID
      AND r.CompanyId = @CompanyId
      AND r.IsDeleted = 0;
END

GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReferenceRange_GetNumericTests
    @CompanyId INT = 1
AS
BEGIN
    SET NOCOUNT ON;

    SELECT 
        t.Test_ID,
        t.Test_Code,
        t.Test_Name,
        t.Reporting_Type,
        t.Method_ID,
        m.Method_Name,
        t.Unit_ID,
        u.Unit_Name,
        u.Unit_Symbol,
        t.Applicable_Gender
    FROM dbo.LabInvestigationMaster t
    LEFT JOIN dbo.LabTestMethodMaster m ON t.Method_ID = m.Method_ID AND m.IsDeleted = 0
    LEFT JOIN dbo.LabUnitMaster u ON t.Unit_ID = u.Unit_ID AND u.IsDeleted = 0
    WHERE t.CompanyId = @CompanyId
      AND t.IsDeleted = 0
      AND t.Status = 1
      AND LOWER(LTRIM(RTRIM(ISNULL(t.Reporting_Type, '')))) IN ('numeric', 'select', 'text', 'descriptive')   -- 2616: qualitative / impression ranges too
      -- Exclude parent profiles / packages (such as CBC, LFT, Lipid Profile)
      AND ISNULL(t.Is_Profile_Test, 0) = 0
      AND NOT EXISTS (
          SELECT 1 
          FROM dbo.LabInvestigationProfileHeader h 
          WHERE h.Test_ID = t.Test_ID 
            AND h.IsDeleted = 0
      )
    ORDER BY t.Test_Name ASC;
END
GO

PRINT '2616: Reference Range Type ready.';
GO
