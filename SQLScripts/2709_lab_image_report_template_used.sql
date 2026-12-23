-- ============================================================================================================
-- Migration: 2709_lab_image_report_template_used.sql   (application database; needs 2704)
-- Lab Image Reporting entry: a test can have several named Descriptive Test Templates (2704) and the editor
-- offers a Template picker. This keeps the template last used for each saved report, so the picker shows it
-- again when the report is reopened. Written after a successful save (never blocks it); the report itself is
-- unchanged (labentrydetails keeps the saved text).
--   dbo.LabImageReportTemplateUsed               : SampleCollectionId + TestId unique
--   usp_Api_LabImageReportTemplateUsed_Set       : keep / change it
--   usp_Api_LabImageReportTemplateUsed_Get       : the stored template name (none = not recorded)
-- Safe to re-run.
-- ============================================================================================================
SET NOCOUNT ON;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF OBJECT_ID(N'dbo.LabImageReportTemplateUsed', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.LabImageReportTemplateUsed
    (
        LabImageReportTemplateUsedId INT IDENTITY(1, 1) NOT NULL CONSTRAINT PK_LabImageReportTemplateUsed PRIMARY KEY,
        LabOrderId          INT           NOT NULL,
        SampleCollectionId  BIGINT        NOT NULL,
        TestId              INT           NOT NULL,
        TemplateName        NVARCHAR(150) NOT NULL,
        CreatedBy           INT           NULL,
        CreatedDate         DATETIME      NOT NULL CONSTRAINT DF_LabImageReportTemplateUsed_Created DEFAULT (GETDATE()),
        ModifiedBy          INT           NULL,
        ModifiedDate        DATETIME      NULL
    );
    CREATE UNIQUE INDEX UX_LabImageReportTemplateUsed_Sample_Test ON dbo.LabImageReportTemplateUsed (SampleCollectionId, TestId);
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabImageReportTemplateUsed_Set
    @LabOrderId         INT,
    @SampleCollectionId BIGINT,
    @TestId             INT,
    @TemplateName       NVARCHAR(150),
    @UserId             INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @TemplateName = NULLIF(LTRIM(RTRIM(@TemplateName)), N'');
    IF @TemplateName IS NULL OR @SampleCollectionId <= 0 OR @TestId <= 0 RETURN;

    MERGE dbo.LabImageReportTemplateUsed WITH (HOLDLOCK) AS t
    USING (SELECT @SampleCollectionId AS SampleCollectionId, @TestId AS TestId) AS s
       ON t.SampleCollectionId = s.SampleCollectionId AND t.TestId = s.TestId
    WHEN MATCHED AND t.TemplateName <> @TemplateName THEN
        UPDATE SET TemplateName = @TemplateName, LabOrderId = @LabOrderId, ModifiedBy = @UserId, ModifiedDate = GETDATE()
    WHEN NOT MATCHED THEN
        INSERT (LabOrderId, SampleCollectionId, TestId, TemplateName, CreatedBy)
        VALUES (@LabOrderId, @SampleCollectionId, @TestId, @TemplateName, @UserId);
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabImageReportTemplateUsed_Get
    @SampleCollectionId BIGINT,
    @TestId             INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TemplateName FROM dbo.LabImageReportTemplateUsed
     WHERE SampleCollectionId = @SampleCollectionId AND TestId = @TestId;
END
GO
PRINT 'Script 2709 applied: Lab Image Reporting keeps the template last used per report.';
GO
