-- ============================================================================================================
-- Migration: 2665_campaign_whatsapp_image.sql
-- Utility > Campaigns: WhatsApp channel and a picture (JPEG / PNG) with the message.
--   * Campaign.Channel EMAIL, WHATSAPP or BOTH; Campaign.WhatsAppText = the WhatsApp message (with {{fields}}),
--     made from the email design (or written by hand) when the campaign is sent.
--   * CampaignRecipient.Phone and .Channel (E email / W WhatsApp): a BOTH campaign has one row per person and channel.
--   * CampaignImage: one picture per campaign (in the email, and sent as the WhatsApp image with the text as caption);
--     MediaUrl caches the WhatsApp upload of the picture so it is uploaded once per campaign, not once per person.
--   * CampaignOptOut.Phone: a patient can stop campaign WhatsApp messages (link at the end of the message).
--   * procedures usp_Campaign_* updated; usp_Campaign_Image_Get, usp_Campaign_Image_SetMedia, usp_Campaign_OptOutPhones.
--   * page map: Campaign/Image (WEB) and api/campaigns ImageGet (API); users' Permission_Version + 1.
-- Data goes EMR.Web -> EMR.Api (api/campaigns) -> these procedures. No role grants change. Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ── tables ──
IF COL_LENGTH(N'dbo.Campaign', N'WhatsAppText') IS NULL
    ALTER TABLE dbo.Campaign ADD WhatsAppText NVARCHAR(MAX) NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_Campaign_Channel')
    ALTER TABLE dbo.Campaign ADD CONSTRAINT CK_Campaign_Channel CHECK (Channel IN ('EMAIL', 'WHATSAPP', 'BOTH'));
GO
IF COL_LENGTH(N'dbo.CampaignRecipient', N'Phone') IS NULL
    ALTER TABLE dbo.CampaignRecipient ADD Phone NVARCHAR(30) NULL;
GO
IF COL_LENGTH(N'dbo.CampaignRecipient', N'Channel') IS NULL
    ALTER TABLE dbo.CampaignRecipient ADD Channel CHAR(1) NOT NULL CONSTRAINT DF_CampaignRecipient_Channel DEFAULT ('E')
        CONSTRAINT CK_CampaignRecipient_Channel CHECK (Channel IN ('E', 'W'));
GO

IF OBJECT_ID(N'dbo.CampaignImage', N'U') IS NULL
CREATE TABLE dbo.CampaignImage
(
    CampaignId    INT            NOT NULL CONSTRAINT PK_CampaignImage PRIMARY KEY
                                 CONSTRAINT FK_CampaignImage_Campaign REFERENCES dbo.Campaign (CampaignId) ON DELETE CASCADE,
    FileName      NVARCHAR(200)  NOT NULL,
    ContentType   VARCHAR(20)    NOT NULL CONSTRAINT CK_CampaignImage_Type CHECK (ContentType IN ('image/jpeg', 'image/png')),
    Data          VARBINARY(MAX) NOT NULL,
    SizeBytes     INT            NOT NULL,
    Placement     VARCHAR(10)    NOT NULL CONSTRAINT DF_CampaignImage_Placement DEFAULT ('TOP')
                                 CONSTRAINT CK_CampaignImage_Placement CHECK (Placement IN ('TOP', 'BOTTOM')),
    MediaUrl      NVARCHAR(1000) NULL,                     -- the WhatsApp upload of the picture (valid for a limited time)
    MediaUrlAt    DATETIME       NULL,
    CreatedDate   DATETIME       NOT NULL CONSTRAINT DF_CampaignImage_CreatedDate DEFAULT (GETDATE())
);
GO

-- opt-out by phone (WhatsApp) as well as by email
IF COL_LENGTH(N'dbo.CampaignOptOut', N'Phone') IS NULL
    ALTER TABLE dbo.CampaignOptOut ADD Phone NVARCHAR(30) NULL;
GO
IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.CampaignOptOut') AND name = N'Email' AND is_nullable = 0)
BEGIN
    IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_CampaignOptOut_Email' AND object_id = OBJECT_ID(N'dbo.CampaignOptOut'))
        DROP INDEX UX_CampaignOptOut_Email ON dbo.CampaignOptOut;
    ALTER TABLE dbo.CampaignOptOut ALTER COLUMN Email NVARCHAR(256) NULL;
END
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_CampaignOptOut_Email' AND object_id = OBJECT_ID(N'dbo.CampaignOptOut'))
    CREATE UNIQUE INDEX UX_CampaignOptOut_Email ON dbo.CampaignOptOut (CompanyId, Email) WHERE Email IS NOT NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_CampaignOptOut_Phone' AND object_id = OBJECT_ID(N'dbo.CampaignOptOut'))
    CREATE UNIQUE INDEX UX_CampaignOptOut_Phone ON dbo.CampaignOptOut (CompanyId, Phone) WHERE Phone IS NOT NULL;
GO

-- ════════════════════════════════════ stored procedures ════════════════════════════════════

-- the WhatsApp account a branch sends with: its own active configuration, else the company's default one
-- (the same rule as EMR.Web WhatsAppService.GetActiveConfigAsync)
CREATE OR ALTER FUNCTION dbo.fn_Campaign_WhatsAppConfig (@BranchId INT)
RETURNS TABLE
AS
RETURN
    SELECT TOP 1 w.Id, w.ConfigName, w.SenderPhone
      FROM dbo.WhatsAppConfiguration w
     WHERE w.IsActive = 1 AND LEN(LTRIM(RTRIM(ISNULL(w.ApiKey, '')))) > 0
       AND (w.BranchId = @BranchId
            OR (NOT EXISTS (SELECT 1 FROM dbo.WhatsAppConfiguration o WHERE o.BranchId = @BranchId AND o.IsActive = 1)
                AND w.IsDefault = 1 AND w.CompanyId = (SELECT b.CompanyId FROM dbo.Branchmaster b WHERE b.BranchID = @BranchId)))
     ORDER BY CASE WHEN w.BranchId = @BranchId THEN 0 ELSE 1 END,
              CASE WHEN EXISTS (SELECT 1 FROM dbo.Branchmaster h WHERE h.BranchID = w.BranchId AND h.IsHOBranch = 1) THEN 0 ELSE 1 END, w.BranchId;
GO

-- campaigns of the branch (all branches for Head Office) with their counts; RS2 the campaign templates
CREATE OR ALTER PROCEDURE dbo.usp_Campaign_List @CompanyId INT, @BranchId INT, @AllBranches BIT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP 300 c.CampaignId, c.Name, c.AudienceType, c.Channel, c.Status, c.Subject, c.CreatedDate, c.ScheduledAt, c.StartedAt, c.CompletedAt,
           c.BranchId, b.BranchName, COALESCE(NULLIF(u.FullName, ''), u.Username) AS CreatedByName,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.CampaignImage i WHERE i.CampaignId = c.CampaignId) THEN 1 ELSE 0 END AS BIT) AS HasImage,
           ISNULL(r.Total, 0) AS Total, ISNULL(r.Sent, 0) AS Sent, ISNULL(r.Failed, 0) AS Failed, ISNULL(r.Skipped, 0) AS Skipped, ISNULL(r.Pending, 0) AS Pending
      FROM dbo.Campaign c
      LEFT JOIN dbo.Branchmaster b ON b.BranchID = c.BranchId
      LEFT JOIN dbo.Users u ON u.Id = c.CreatedBy
     OUTER APPLY (SELECT COUNT(*) AS Total, SUM(CASE WHEN x.Status = 'S' THEN 1 ELSE 0 END) AS Sent, SUM(CASE WHEN x.Status = 'F' THEN 1 ELSE 0 END) AS Failed,
                         SUM(CASE WHEN x.Status = 'X' THEN 1 ELSE 0 END) AS Skipped, SUM(CASE WHEN x.Status = 'P' THEN 1 ELSE 0 END) AS Pending
                    FROM dbo.CampaignRecipient x WHERE x.CampaignId = c.CampaignId) r
     WHERE c.CompanyId = @CompanyId AND (@AllBranches = 1 OR c.BranchId = @BranchId)
     ORDER BY c.CampaignId DESC;

    SELECT t.TemplateId, t.Name, t.AudienceType, t.Subject, t.IsActive, t.CreatedDate, t.ModifiedDate,
           (SELECT COUNT(*) FROM dbo.Campaign c WHERE c.TemplateId = t.TemplateId) AS Used
      FROM dbo.CampaignTemplate t WHERE t.CompanyId = @CompanyId ORDER BY t.Name;
END
GO

-- one campaign (design, filter, picture, counts in all and per channel) with the sending branch's mail and WhatsApp accounts
CREATE OR ALTER PROCEDURE dbo.usp_Campaign_Get @CampaignId INT, @CompanyId INT, @BranchId INT, @AllBranches BIT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT c.CampaignId, c.Name, c.AudienceType, c.Channel, c.Status, c.Subject, c.DesignJson, c.HtmlBody, c.WhatsAppText, c.SelectionMode, c.FilterJson, c.TemplateId,
           c.CreatedDate, c.ScheduledAt, c.StartedAt, c.CompletedAt, c.BranchId, b.BranchName, COALESCE(NULLIF(u.FullName, ''), u.Username) AS CreatedByName,
           (SELECT TOP 1 h.HotelName FROM dbo.HospitalSettings h WHERE h.BranchId = c.BranchId) AS HospitalName,
           (SELECT TOP 1 s.SenderEmail FROM dbo.SmtpEmailConfiguration s WHERE s.BranchId = c.BranchId AND s.IsActive = 1 ORDER BY s.IsDefault DESC, s.Id) AS SenderEmail,
           (SELECT TOP 1 COALESCE(NULLIF(w.SenderPhone, ''), w.ConfigName) FROM dbo.fn_Campaign_WhatsAppConfig(c.BranchId) w) AS WhatsAppSender,
           CAST(CASE WHEN i.CampaignId IS NULL THEN 0 ELSE 1 END AS BIT) AS HasImage, i.FileName AS ImageFileName, i.Placement AS ImagePlacement, i.SizeBytes AS ImageSize,
           ISNULL(r.Total, 0) AS Total, ISNULL(r.Sent, 0) AS Sent, ISNULL(r.Failed, 0) AS Failed, ISNULL(r.Skipped, 0) AS Skipped, ISNULL(r.Pending, 0) AS Pending,
           ISNULL(r.EmailTotal, 0) AS EmailTotal, ISNULL(r.EmailSent, 0) AS EmailSent, ISNULL(r.EmailFailed, 0) AS EmailFailed,
           ISNULL(r.WhatsAppTotal, 0) AS WhatsAppTotal, ISNULL(r.WhatsAppSent, 0) AS WhatsAppSent, ISNULL(r.WhatsAppFailed, 0) AS WhatsAppFailed
      FROM dbo.Campaign c
      LEFT JOIN dbo.Branchmaster b ON b.BranchID = c.BranchId
      LEFT JOIN dbo.Users u ON u.Id = c.CreatedBy
      LEFT JOIN dbo.CampaignImage i ON i.CampaignId = c.CampaignId
     OUTER APPLY (SELECT COUNT(*) AS Total, SUM(CASE WHEN x.Status = 'S' THEN 1 ELSE 0 END) AS Sent, SUM(CASE WHEN x.Status = 'F' THEN 1 ELSE 0 END) AS Failed,
                         SUM(CASE WHEN x.Status = 'X' THEN 1 ELSE 0 END) AS Skipped, SUM(CASE WHEN x.Status = 'P' THEN 1 ELSE 0 END) AS Pending,
                         SUM(CASE WHEN x.Channel = 'E' AND x.Status <> 'X' THEN 1 ELSE 0 END) AS EmailTotal,
                         SUM(CASE WHEN x.Channel = 'E' AND x.Status = 'S' THEN 1 ELSE 0 END) AS EmailSent,
                         SUM(CASE WHEN x.Channel = 'E' AND x.Status = 'F' THEN 1 ELSE 0 END) AS EmailFailed,
                         SUM(CASE WHEN x.Channel = 'W' AND x.Status <> 'X' THEN 1 ELSE 0 END) AS WhatsAppTotal,
                         SUM(CASE WHEN x.Channel = 'W' AND x.Status = 'S' THEN 1 ELSE 0 END) AS WhatsAppSent,
                         SUM(CASE WHEN x.Channel = 'W' AND x.Status = 'F' THEN 1 ELSE 0 END) AS WhatsAppFailed
                    FROM dbo.CampaignRecipient x WHERE x.CampaignId = c.CampaignId) r
     WHERE c.CampaignId = @CampaignId AND c.CompanyId = @CompanyId AND (@AllBranches = 1 OR c.BranchId = @BranchId);
END
GO

-- the lists of the wizard: branches (with the mail and WhatsApp accounts each one sends with), roles, specialities
CREATE OR ALTER PROCEDURE dbo.usp_Campaign_Options @CompanyId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT b.BranchID AS Id, b.BranchName AS Name, CAST(ISNULL(b.IsHOBranch, 0) AS BIT) AS IsHo,
           (SELECT TOP 1 s.SenderEmail FROM dbo.SmtpEmailConfiguration s WHERE s.BranchId = b.BranchID AND s.IsActive = 1 ORDER BY s.IsDefault DESC, s.Id) AS SenderEmail,
           (SELECT TOP 1 COALESCE(NULLIF(w.SenderPhone, ''), w.ConfigName) FROM dbo.fn_Campaign_WhatsAppConfig(b.BranchID) w) AS WhatsAppSender,
           (SELECT TOP 1 h.HotelName FROM dbo.HospitalSettings h WHERE h.BranchId = b.BranchID) AS HospitalName
      FROM dbo.Branchmaster b WHERE b.CompanyId = @CompanyId AND b.IsActive = 1 ORDER BY b.IsHOBranch DESC, b.BranchName;
    SELECT Id, Name FROM dbo.roles ORDER BY Name;   -- 2334: roles are global
    SELECT SpecialityId AS Id, SpecialityName AS Name FROM dbo.DoctorSpecialityMaster
     WHERE ISNULL(IsActive, 1) = 1 AND ISNULL(CompanyId, @CompanyId) = @CompanyId ORDER BY SpecialityName;
END
GO

-- saves a campaign (new or a draft) and its picture; with recipients (JSON) the list is fixed and sending can start.
-- @ImageAction KEEP (leave the picture as it is), SET (@Image* is the new picture), REMOVE, COPY (the picture of @ImageCopyFrom)
CREATE OR ALTER PROCEDURE dbo.usp_Campaign_Save
    @CampaignId INT, @CompanyId INT, @BranchId INT, @Name NVARCHAR(150), @AudienceType CHAR(1), @TemplateId INT = NULL,
    @Subject NVARCHAR(255), @DesignJson NVARCHAR(MAX), @HtmlBody NVARCHAR(MAX), @SelectionMode VARCHAR(10), @FilterJson NVARCHAR(MAX) = NULL,
    @BaseUrl NVARCHAR(300) = NULL, @Status VARCHAR(12), @ScheduledAt DATETIME = NULL, @UserId INT, @RecipientsJson NVARCHAR(MAX) = NULL,
    @Channel VARCHAR(10) = 'EMAIL', @WhatsAppText NVARCHAR(MAX) = NULL,
    @ImageAction VARCHAR(10) = 'KEEP', @ImageFileName NVARCHAR(200) = NULL, @ImageContentType VARCHAR(20) = NULL, @ImageData VARBINARY(MAX) = NULL,
    @ImagePlacement VARCHAR(10) = 'TOP', @ImageCopyFrom INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @Status NOT IN ('DRAFT', 'SCHEDULED', 'SENDING') THROW 51001, 'Unknown campaign status.', 1;
    IF @Channel NOT IN ('EMAIL', 'WHATSAPP', 'BOTH') SET @Channel = 'EMAIL';
    IF @ImagePlacement NOT IN ('TOP', 'BOTTOM') SET @ImagePlacement = 'TOP';
    BEGIN TRAN;
    IF @CampaignId > 0
    BEGIN
        UPDATE dbo.Campaign
           SET BranchId = @BranchId, Name = @Name, AudienceType = @AudienceType, Channel = @Channel, TemplateId = @TemplateId, Subject = @Subject,
               DesignJson = @DesignJson, HtmlBody = @HtmlBody, WhatsAppText = @WhatsAppText, SelectionMode = @SelectionMode, FilterJson = @FilterJson,
               BaseUrl = @BaseUrl, Status = @Status, ScheduledAt = @ScheduledAt, StartedAt = CASE WHEN @Status = 'SENDING' THEN GETDATE() END,
               ModifiedBy = @UserId, ModifiedDate = GETDATE()
         WHERE CampaignId = @CampaignId AND CompanyId = @CompanyId AND Status = 'DRAFT';
        IF @@ROWCOUNT = 0 THROW 51002, 'This campaign is no longer a draft.', 1;
    END
    ELSE
    BEGIN
        INSERT dbo.Campaign (CompanyId, BranchId, Name, AudienceType, Channel, TemplateId, Subject, DesignJson, HtmlBody, WhatsAppText, SelectionMode, FilterJson,
                             BaseUrl, Status, ScheduledAt, StartedAt, CreatedBy)
        VALUES (@CompanyId, @BranchId, @Name, @AudienceType, @Channel, @TemplateId, @Subject, @DesignJson, @HtmlBody, @WhatsAppText, @SelectionMode, @FilterJson,
                @BaseUrl, @Status, @ScheduledAt, CASE WHEN @Status = 'SENDING' THEN GETDATE() END, @UserId);
        SET @CampaignId = CAST(SCOPE_IDENTITY() AS INT);
    END

    -- the picture
    IF @ImageAction = 'REMOVE' OR (@ImageAction IN ('SET', 'COPY'))
        DELETE FROM dbo.CampaignImage WHERE CampaignId = @CampaignId AND NOT (@ImageAction = 'COPY' AND @ImageCopyFrom = @CampaignId);
    IF @ImageAction = 'SET' AND @ImageData IS NOT NULL AND @ImageContentType IN ('image/jpeg', 'image/png')
        INSERT dbo.CampaignImage (CampaignId, FileName, ContentType, Data, SizeBytes, Placement)
        VALUES (@CampaignId, ISNULL(NULLIF(@ImageFileName, N''), N'image'), @ImageContentType, @ImageData, DATALENGTH(@ImageData), @ImagePlacement);
    ELSE IF @ImageAction = 'COPY' AND @ImageCopyFrom IS NOT NULL AND @ImageCopyFrom <> @CampaignId
        INSERT dbo.CampaignImage (CampaignId, FileName, ContentType, Data, SizeBytes, Placement)
        SELECT @CampaignId, i.FileName, i.ContentType, i.Data, i.SizeBytes, @ImagePlacement
          FROM dbo.CampaignImage i JOIN dbo.Campaign s ON s.CampaignId = i.CampaignId
         WHERE i.CampaignId = @ImageCopyFrom AND s.CompanyId = @CompanyId;
    ELSE IF @ImageAction = 'KEEP'
        UPDATE dbo.CampaignImage SET Placement = @ImagePlacement WHERE CampaignId = @CampaignId;

    IF @RecipientsJson IS NOT NULL
        INSERT dbo.CampaignRecipient (CampaignId, RefId, Name, Email, Phone, Channel, FieldsJson, Status, Message)
        SELECT @CampaignId, j.RefId, j.Name, j.Email, j.Phone, ISNULL(j.Channel, 'E'), j.FieldsJson, j.Status, j.Message
          FROM OPENJSON(@RecipientsJson) WITH (RefId INT '$.refId', Name NVARCHAR(200) '$.name', Email NVARCHAR(256) '$.email', Phone NVARCHAR(30) '$.phone',
                                               Channel CHAR(1) '$.channel', FieldsJson NVARCHAR(MAX) '$.fieldsJson', Status CHAR(1) '$.status',
                                               Message NVARCHAR(500) '$.message') j;
    COMMIT;
    SELECT @CampaignId AS CampaignId;
END
GO

-- a campaign's picture (for the page, and for the sender with the WhatsApp upload it has made)
CREATE OR ALTER PROCEDURE dbo.usp_Campaign_Image_Get @CampaignId INT, @CompanyId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT i.CampaignId, i.FileName, i.ContentType, i.Data, i.SizeBytes, i.Placement, i.MediaUrl, i.MediaUrlAt
      FROM dbo.CampaignImage i JOIN dbo.Campaign c ON c.CampaignId = i.CampaignId
     WHERE i.CampaignId = @CampaignId AND c.CompanyId = @CompanyId;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_Campaign_Image_SetMedia @CampaignId INT, @MediaUrl NVARCHAR(1000)
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.CampaignImage SET MediaUrl = @MediaUrl, MediaUrlAt = CASE WHEN @MediaUrl IS NULL THEN NULL ELSE GETDATE() END WHERE CampaignId = @CampaignId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Campaign_Recipients @CampaignId INT, @CompanyId INT, @Status CHAR(1) = NULL, @Search NVARCHAR(100) = NULL, @Channel CHAR(1) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP 2000 r.Name, r.Email, r.Phone, r.Channel, r.Status, r.Message, r.SentAt, r.Attempts
      FROM dbo.CampaignRecipient r JOIN dbo.Campaign c ON c.CampaignId = r.CampaignId
     WHERE r.CampaignId = @CampaignId AND c.CompanyId = @CompanyId AND (@Status IS NULL OR r.Status = @Status) AND (@Channel IS NULL OR r.Channel = @Channel)
       AND (@Search IS NULL OR r.Name LIKE '%' + @Search + '%' OR r.Email LIKE '%' + @Search + '%' OR r.Phone LIKE '%' + @Search + '%')
     ORDER BY CASE r.Status WHEN 'F' THEN 0 WHEN 'P' THEN 1 WHEN 'S' THEN 2 ELSE 3 END, r.Name, r.Channel;
END
GO

-- ── the sender (EMR.Web background service) ──
CREATE OR ALTER PROCEDURE dbo.usp_Campaign_SenderRunning
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.Campaign SET Status = 'SENDING', StartedAt = ISNULL(StartedAt, GETDATE()) WHERE Status = 'SCHEDULED' AND ScheduledAt <= GETDATE();
    SELECT c.CampaignId, c.CompanyId, c.BranchId, c.AudienceType, c.Channel, c.Subject, c.HtmlBody, c.WhatsAppText, c.BaseUrl,
           ISNULL((SELECT TOP 1 h.HotelName FROM dbo.HospitalSettings h WHERE h.BranchId = c.BranchId), N'') AS HospitalName,
           CAST(CASE WHEN i.CampaignId IS NULL THEN 0 ELSE 1 END AS BIT) AS HasImage, i.Placement AS ImagePlacement
      FROM dbo.Campaign c LEFT JOIN dbo.CampaignImage i ON i.CampaignId = c.CampaignId
     WHERE c.Status = 'SENDING' ORDER BY c.StartedAt;
END
GO
-- the next recipients to send: emails first (quick), then WhatsApp (one every few seconds)
CREATE OR ALTER PROCEDURE dbo.usp_Campaign_SenderNext @CampaignId INT, @Batch INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (@Batch) r.RecipientId, r.Channel, r.Email, r.Phone, r.FieldsJson
      FROM dbo.CampaignRecipient r JOIN dbo.Campaign c ON c.CampaignId = r.CampaignId
     WHERE r.CampaignId = @CampaignId AND r.Status = 'P' AND c.Status = 'SENDING'
     ORDER BY r.Channel, r.RecipientId;
END
GO

-- a patient stops campaign emails (@Email) or campaign WhatsApp messages (@Phone) - the link in the message
CREATE OR ALTER PROCEDURE dbo.usp_Campaign_OptOut @CompanyId INT, @Email NVARCHAR(256) = NULL, @CampaignId INT = NULL, @Phone NVARCHAR(30) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Email = NULLIF(LTRIM(RTRIM(@Email)), N'');
    SET @Phone = NULLIF(LTRIM(RTRIM(@Phone)), N'');
    IF @Email IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CampaignOptOut WHERE CompanyId = @CompanyId AND Email = @Email)
        INSERT dbo.CampaignOptOut (CompanyId, Email, CampaignId) VALUES (@CompanyId, @Email, @CampaignId);
    IF @Phone IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CampaignOptOut WHERE CompanyId = @CompanyId AND Phone = @Phone)
        INSERT dbo.CampaignOptOut (CompanyId, Phone, CampaignId) VALUES (@CompanyId, @Phone, @CampaignId);
END
GO
-- the phones (last 10 digits) that stopped campaign WhatsApp messages
CREATE OR ALTER PROCEDURE dbo.usp_Campaign_OptOutPhones @CompanyId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT Phone FROM dbo.CampaignOptOut WHERE CompanyId = @CompanyId AND Phone IS NOT NULL;
END
GO

-- ── Utility > Campaigns: the picture endpoints ──
DECLARE @page INT;
DECLARE cc CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT p.Page_ID FROM dbo.PageMaster p WHERE p.Page_Code = N'UTILITY.CAMPAIGNS';
OPEN cc; FETCH NEXT FROM cc INTO @page;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = NULL, @App = 'WEB', @Http_Method = 'GET', @Controller = N'Campaign',  @Action = N'Image',    @Source = 'SEED';
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = NULL, @App = 'API', @Http_Method = 'GET', @Controller = N'Campaigns', @Action = N'ImageGet', @Source = 'SEED';
    FETCH NEXT FROM cc INTO @page;
END
CLOSE cc; DEALLOCATE cc;
-- signed-in users pick up the new page calls
UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT 'Script 2665 applied: Utility > Campaigns - WhatsApp channel, picture (JPEG / PNG), WhatsApp opt-out.';
GO
