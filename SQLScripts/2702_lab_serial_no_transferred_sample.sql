-- ============================================================================================================
-- Migration: 2702_lab_serial_no_transferred_sample.sql   (application database; needs 2514, 2067)
-- Lab Serial No save on the report entry pages (LAB / IMAGE / MICRO) failed with "Lab order not found in this branch."
-- at the branch a sample was transferred to (e.g. Kolkata -> HO): usp_Api_LabSerialNo_Save only accepted the order's
-- own branch. It now also accepts the branch a sample of the order was transferred to and received at - the same rule
-- the report entry list / detail procedures use. Safe to re-run.
-- ============================================================================================================
SET NOCOUNT ON;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabSerialNo_Save
    @LabOrderId  INT,
    @ReportType  VARCHAR(10),
    @BranchId    INT,
    @LabSerialNo NVARCHAR(100),
    @UserId      INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @ReportType = UPPER(LTRIM(RTRIM(ISNULL(@ReportType, ''))));
    SET @LabSerialNo = NULLIF(LTRIM(RTRIM(@LabSerialNo)), N'');
    DECLARE @Req BIT = ISNULL((SELECT TOP 1 hs.IsLabSerialNoReq FROM dbo.HospitalSettings hs WHERE hs.BranchId = @BranchId), 0);

    IF @ReportType NOT IN ('LAB', 'IMAGE', 'MICRO')
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'Unknown report type.' AS Message; RETURN; END
    -- the order's own branch, or the branch a sample of it was transferred to and received at (same rule as the
    -- report entry list / detail procedures)
    IF NOT EXISTS (SELECT 1 FROM dbo.LabOrder WHERE LabOrderId = @LabOrderId AND BranchId = @BranchId)
       AND NOT EXISTS (SELECT 1 FROM dbo.SampleCollection sc
                       WHERE sc.LabOrderId = @LabOrderId AND sc.IsTransferred = 1
                         AND sc.TargetBranchID = @BranchId AND ISNULL(sc.IsReceived, 0) = 1)
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'Lab order not found in this branch.' AS Message; RETURN; END
    IF @Req = 1 AND @LabSerialNo IS NULL
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'Enter the Lab Serial No.' AS Message; RETURN; END
    IF LEN(@LabSerialNo) > 50
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'The Lab Serial No can be up to 50 characters.' AS Message; RETURN; END
    IF @LabSerialNo IS NULL
    BEGIN SELECT CAST(1 AS BIT) AS Success, N'' AS Message; RETURN; END   -- not required and not given: nothing to keep

    -- approved: the serial stays as it is (LAB = numeric / text entries, IMAGE = image entries; all of them approved)
    DECLARE @Stored NVARCHAR(50) = (SELECT LabSerialNo FROM dbo.LabReportSerialNo WHERE LabOrderId = @LabOrderId AND ReportType = @ReportType);
    IF @Stored IS NOT NULL AND @Stored <> @LabSerialNo AND @ReportType IN ('LAB', 'IMAGE')
       AND EXISTS (SELECT 1 FROM dbo.labentrydetails e WHERE e.LabOrderId = @LabOrderId AND ISNULL(e.IsActive, 1) = 1
                      AND ((@ReportType = 'IMAGE' AND e.Reporting_Type = 'Image') OR (@ReportType = 'LAB' AND ISNULL(e.Reporting_Type, '') <> 'Image')))
       AND NOT EXISTS (SELECT 1 FROM dbo.labentrydetails e WHERE e.LabOrderId = @LabOrderId AND ISNULL(e.IsActive, 1) = 1 AND ISNULL(e.ReportStatusId, 0) <> 5
                      AND ((@ReportType = 'IMAGE' AND e.Reporting_Type = 'Image') OR (@ReportType = 'LAB' AND ISNULL(e.Reporting_Type, '') <> 'Image')))
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'The report is approved - its Lab Serial No cannot be changed.' AS Message; RETURN; END

    MERGE dbo.LabReportSerialNo WITH (HOLDLOCK) AS t
    USING (SELECT @LabOrderId AS LabOrderId, @ReportType AS ReportType) AS s
       ON t.LabOrderId = s.LabOrderId AND t.ReportType = s.ReportType
    WHEN MATCHED AND t.LabSerialNo <> @LabSerialNo THEN
        UPDATE SET LabSerialNo = @LabSerialNo, ModifiedBy = @UserId, ModifiedDate = GETDATE()
    WHEN NOT MATCHED THEN
        INSERT (LabOrderId, ReportType, BranchId, LabSerialNo, CreatedBy) VALUES (@LabOrderId, @ReportType, @BranchId, @LabSerialNo, @UserId);
    SELECT CAST(1 AS BIT) AS Success, N'' AS Message;
END
GO
PRINT 'Script 2702 applied: Lab Serial No save accepts transferred (received) samples.';
GO
