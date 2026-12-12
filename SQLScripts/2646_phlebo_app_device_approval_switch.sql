-- ============================================================================
-- Migration: 2646_phlebo_app_device_approval_switch.sql
-- Description: Phlebotomist / Marketing app - "device approval" can be switched off per company (demo, small labs).
--   PhleboSettings.RequireDeviceApproval  1 (default) = as before: the first phone of a user is approved when
--                                         AutoApproveFirstDevice is on, every later phone waits for a supervisor
--                                         0 = every phone is approved when it registers; nobody sees "waiting for device approval"
--   Turning it off also approves the phones that are waiting now (PENDING). A phone a supervisor REVOKED stays revoked.
--   usp_Phlebo_Device_Register is the live definition (2374) + the switch; the Marketing app registers through it too.
--   The switch is added ON (approval required) for every company. Change it on Hospital Settings > Edit ("Phone Approval Required"), or
--       UPDATE dbo.PhleboSettings SET RequireDeviceApproval = 0 WHERE CompanyId = <id>;
--   and approve the waiting phones:  UPDATE dbo.PhleboDevice SET Status='APPROVED', ApprovedDate=GETDATE() WHERE Status='PENDING';
--   Needs 2373 and 2374 (PhleboSettings, PhleboDevice) applied first. Safe to re-run; it never changes the setting unless
--   @DemoApprovalOff = 1. Run it in the database it is meant for (no database is named here).
-- ============================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID('dbo.PhleboSettings', 'U') IS NULL OR OBJECT_ID('dbo.PhleboDevice', 'U') IS NULL
BEGIN
    RAISERROR('Run 2373 and 2374 (Phlebotomist app tables and procedures) first.', 20, 1) WITH LOG;
END
GO

IF COL_LENGTH('dbo.PhleboSettings', 'RequireDeviceApproval') IS NULL
    ALTER TABLE dbo.PhleboSettings ADD RequireDeviceApproval BIT NOT NULL
        CONSTRAINT DF_PhleboSettings_RequireDevice DEFAULT (1);
GO

IF NOT EXISTS (SELECT 1 FROM sys.extended_properties WHERE major_id = OBJECT_ID('dbo.PhleboSettings') AND minor_id = COLUMNPROPERTY(OBJECT_ID('dbo.PhleboSettings'), 'RequireDeviceApproval', 'ColumnId') AND name = 'MS_Description')
    EXEC sys.sp_addextendedproperty @name = N'MS_Description', @value = N'1 = a supervisor approves each phone of the Phlebotomist / Marketing app (the first one automatically when AutoApproveFirstDevice is on); 0 = every phone is approved when it registers.',
         @level0type = N'SCHEMA', @level0name = N'dbo', @level1type = N'TABLE', @level1name = N'PhleboSettings', @level2type = N'COLUMN', @level2name = N'RequireDeviceApproval';
GO

CREATE OR ALTER PROCEDURE dbo.usp_Phlebo_Device_Register
    @UserId     INT,
    @CompanyId  INT,
    @DeviceId   NVARCHAR(100),
    @DeviceName NVARCHAR(150) = NULL,
    @Platform   VARCHAR(10) = NULL,
    @AppVersion VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF NULLIF(LTRIM(RTRIM(@DeviceId)), N'') IS NULL BEGIN RAISERROR('Device id is required.', 16, 1); RETURN; END

    IF EXISTS (SELECT 1 FROM dbo.PhleboDevice WHERE UserId = @UserId AND DeviceId = @DeviceId)
        UPDATE dbo.PhleboDevice SET DeviceName = ISNULL(@DeviceName, DeviceName), Platform = ISNULL(@Platform, Platform),
               AppVersion = ISNULL(@AppVersion, AppVersion), LastSeen = GETDATE()
         WHERE UserId = @UserId AND DeviceId = @DeviceId;
    ELSE
    BEGIN
        DECLARE @Auto BIT = 0, @Require BIT = 1;
        SELECT @Require = RequireDeviceApproval FROM dbo.PhleboSettings WHERE CompanyId = @CompanyId;
        IF @Require = 0
            SET @Auto = 1;                                              -- approval switched off: every phone is approved
        ELSE IF NOT EXISTS (SELECT 1 FROM dbo.PhleboDevice WHERE UserId = @UserId AND Status <> 'REVOKED')
            SELECT @Auto = AutoApproveFirstDevice FROM dbo.PhleboSettings WHERE CompanyId = @CompanyId;
        INSERT dbo.PhleboDevice (CompanyId, UserId, DeviceId, DeviceName, Platform, AppVersion, Status, ApprovedDate, LastSeen)
        VALUES (@CompanyId, @UserId, @DeviceId, @DeviceName, @Platform, @AppVersion,
                CASE WHEN @Auto = 1 THEN 'APPROVED' ELSE 'PENDING' END, CASE WHEN @Auto = 1 THEN GETDATE() END, GETDATE());
    END
    SELECT Status FROM dbo.PhleboDevice WHERE UserId = @UserId AND DeviceId = @DeviceId;
END
GO

-- demo set-up (set to 1 only for a demo database): approval off for every company, phones waiting today are approved
DECLARE @DemoApprovalOff BIT = 0;
IF @DemoApprovalOff = 1
BEGIN
    UPDATE dbo.PhleboSettings SET RequireDeviceApproval = 0;
    UPDATE dbo.PhleboDevice SET Status = 'APPROVED', ApprovedDate = GETDATE() WHERE Status = 'PENDING';
END
GO

PRINT 'Script 2646 applied: device approval switch (PhleboSettings.RequireDeviceApproval).';
GO
