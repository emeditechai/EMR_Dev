-- ============================================================================================================
-- Migration: 2666_campaign_paced_sending.sql
-- Utility > Campaigns: paced bulk sending. The EMR.Web sender now runs one lane per channel (email, WhatsApp) side by
-- side; each lane takes a small batch per minute (e.g. 10) and sends it one by one with a few seconds between messages.
--   * CampaignRecipient.ClaimedAt: a lane claims its batch before sending, so a message is never picked twice (two app
--     instances, an IIS overlap on recycle). A claim left by a stopped app is free again after 15 minutes.
--   * usp_Campaign_SenderNext: per channel, claims the rows it returns.
--   * usp_Campaign_SenderMark / usp_Campaign_Action (RETRY): clear the claim.
--   * usp_Campaign_Get: messages still waiting per channel (for the time left on the results page).
-- Data goes EMR.Web -> EMR.Api (api/campaigns) -> these procedures. No page or role changes. Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH(N'dbo.CampaignRecipient', N'ClaimedAt') IS NULL
    ALTER TABLE dbo.CampaignRecipient ADD ClaimedAt DATETIME NULL;
GO

-- the next messages of one campaign for one lane (@Channel E / W; NULL = any), claimed for this sender
CREATE OR ALTER PROCEDURE dbo.usp_Campaign_SenderNext @CampaignId INT, @Batch INT, @Channel CHAR(1) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    ;WITH n AS
    (
        SELECT TOP (@Batch) r.RecipientId, r.Channel, r.Email, r.Phone, r.FieldsJson, r.ClaimedAt
          FROM dbo.CampaignRecipient r WITH (UPDLOCK, READPAST, ROWLOCK)
         WHERE r.CampaignId = @CampaignId AND r.Status = 'P' AND (@Channel IS NULL OR r.Channel = @Channel)
           AND (r.ClaimedAt IS NULL OR r.ClaimedAt < DATEADD(MINUTE, -15, GETDATE()))
           AND EXISTS (SELECT 1 FROM dbo.Campaign c WHERE c.CampaignId = r.CampaignId AND c.Status = 'SENDING')
         ORDER BY r.RecipientId
    )
    UPDATE n SET ClaimedAt = GETDATE()
    OUTPUT inserted.RecipientId, inserted.Channel, inserted.Email, inserted.Phone, inserted.FieldsJson;
END
GO

-- one message's result; returns whether the campaign is still sending (it may have been cancelled meanwhile)
CREATE OR ALTER PROCEDURE dbo.usp_Campaign_SenderMark @RecipientId BIGINT, @Status CHAR(1), @Message NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.CampaignRecipient
       SET Status = @Status, Message = @Message, Attempts = Attempts + 1, ClaimedAt = NULL,
           SentAt = CASE WHEN @Status = 'S' THEN GETDATE() ELSE SentAt END
     WHERE RecipientId = @RecipientId AND Status = 'P';
    SELECT CAST(CASE WHEN c.Status = 'SENDING' THEN 1 ELSE 0 END AS BIT)
      FROM dbo.CampaignRecipient r JOIN dbo.Campaign c ON c.CampaignId = r.CampaignId WHERE r.RecipientId = @RecipientId;
END
GO

-- Cancel (scheduled / sending: what has not gone out yet is skipped), RETRY (failed ones go again), DELETE (drafts only)
CREATE OR ALTER PROCEDURE dbo.usp_Campaign_Action @CampaignId INT, @CompanyId INT, @Action VARCHAR(10), @UserId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @n INT = 0;
    IF @Action = 'CANCEL'
    BEGIN
        UPDATE dbo.Campaign SET Status = 'CANCELLED', CompletedAt = GETDATE(), ModifiedBy = @UserId, ModifiedDate = GETDATE()
         WHERE CampaignId = @CampaignId AND CompanyId = @CompanyId AND Status IN ('SCHEDULED', 'SENDING');
        SET @n = @@ROWCOUNT;
        IF @n > 0 UPDATE dbo.CampaignRecipient SET Status = 'X', Message = N'Campaign cancelled', ClaimedAt = NULL WHERE CampaignId = @CampaignId AND Status = 'P';
    END
    ELSE IF @Action = 'RETRY'
    BEGIN
        UPDATE r SET Status = 'P', Message = NULL, ClaimedAt = NULL
          FROM dbo.CampaignRecipient r JOIN dbo.Campaign c ON c.CampaignId = r.CampaignId
         WHERE r.CampaignId = @CampaignId AND c.CompanyId = @CompanyId AND r.Status = 'F' AND c.Status IN ('COMPLETED', 'SENDING');
        SET @n = @@ROWCOUNT;
        IF @n > 0 UPDATE dbo.Campaign SET Status = 'SENDING', CompletedAt = NULL WHERE CampaignId = @CampaignId AND Status = 'COMPLETED';
    END
    ELSE IF @Action = 'DELETE'
    BEGIN
        DELETE FROM dbo.Campaign WHERE CampaignId = @CampaignId AND CompanyId = @CompanyId AND Status = 'DRAFT';
        SET @n = @@ROWCOUNT;
    END
    SELECT @n AS Affected;
END
GO

-- one campaign (design, filter, picture, counts in all and per channel, waiting per channel) with its accounts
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
           ISNULL(r.EmailTotal, 0) AS EmailTotal, ISNULL(r.EmailSent, 0) AS EmailSent, ISNULL(r.EmailFailed, 0) AS EmailFailed, ISNULL(r.EmailPending, 0) AS EmailPending,
           ISNULL(r.WhatsAppTotal, 0) AS WhatsAppTotal, ISNULL(r.WhatsAppSent, 0) AS WhatsAppSent, ISNULL(r.WhatsAppFailed, 0) AS WhatsAppFailed,
           ISNULL(r.WhatsAppPending, 0) AS WhatsAppPending
      FROM dbo.Campaign c
      LEFT JOIN dbo.Branchmaster b ON b.BranchID = c.BranchId
      LEFT JOIN dbo.Users u ON u.Id = c.CreatedBy
      LEFT JOIN dbo.CampaignImage i ON i.CampaignId = c.CampaignId
     OUTER APPLY (SELECT COUNT(*) AS Total, SUM(CASE WHEN x.Status = 'S' THEN 1 ELSE 0 END) AS Sent, SUM(CASE WHEN x.Status = 'F' THEN 1 ELSE 0 END) AS Failed,
                         SUM(CASE WHEN x.Status = 'X' THEN 1 ELSE 0 END) AS Skipped, SUM(CASE WHEN x.Status = 'P' THEN 1 ELSE 0 END) AS Pending,
                         SUM(CASE WHEN x.Channel = 'E' AND x.Status <> 'X' THEN 1 ELSE 0 END) AS EmailTotal,
                         SUM(CASE WHEN x.Channel = 'E' AND x.Status = 'S' THEN 1 ELSE 0 END) AS EmailSent,
                         SUM(CASE WHEN x.Channel = 'E' AND x.Status = 'F' THEN 1 ELSE 0 END) AS EmailFailed,
                         SUM(CASE WHEN x.Channel = 'E' AND x.Status = 'P' THEN 1 ELSE 0 END) AS EmailPending,
                         SUM(CASE WHEN x.Channel = 'W' AND x.Status <> 'X' THEN 1 ELSE 0 END) AS WhatsAppTotal,
                         SUM(CASE WHEN x.Channel = 'W' AND x.Status = 'S' THEN 1 ELSE 0 END) AS WhatsAppSent,
                         SUM(CASE WHEN x.Channel = 'W' AND x.Status = 'F' THEN 1 ELSE 0 END) AS WhatsAppFailed,
                         SUM(CASE WHEN x.Channel = 'W' AND x.Status = 'P' THEN 1 ELSE 0 END) AS WhatsAppPending
                    FROM dbo.CampaignRecipient x WHERE x.CampaignId = c.CampaignId) r
     WHERE c.CampaignId = @CampaignId AND c.CompanyId = @CompanyId AND (@AllBranches = 1 OR c.BranchId = @BranchId);
END
GO
PRINT 'Script 2666 applied: Utility > Campaigns - paced sending (claims, per-channel lanes).';
GO
