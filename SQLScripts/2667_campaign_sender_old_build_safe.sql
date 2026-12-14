-- ============================================================================================================
-- 2667  Utility > Campaigns: an older build's sender can no longer take WhatsApp messages
-- ------------------------------------------------------------------------------------------------------------
-- usp_Campaign_SenderNext without @Channel used to return rows of every channel. A sender built before 2665 (email only)
-- calls it that way, so when two app copies share a database (e.g. two developer machines on Dev, or an old server)
-- the old one could take a scheduled campaign's WhatsApp rows, send them as emails and mark them Sent - the WhatsApp
-- messages never went out. Now no @Channel means email rows only (all that an old sender can send); the current
-- sender always passes E or W. Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- the next messages of one campaign for one lane (@Channel E / W; NULL = E, for senders built before 2665), claimed for this sender
CREATE OR ALTER PROCEDURE dbo.usp_Campaign_SenderNext @CampaignId INT, @Batch INT, @Channel CHAR(1) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Channel = ISNULL(NULLIF(LTRIM(RTRIM(@Channel)), ''), 'E');
    ;WITH n AS
    (
        SELECT TOP (@Batch) r.RecipientId, r.Channel, r.Email, r.Phone, r.FieldsJson, r.ClaimedAt
          FROM dbo.CampaignRecipient r WITH (UPDLOCK, READPAST, ROWLOCK)
         WHERE r.CampaignId = @CampaignId AND r.Status = 'P' AND ISNULL(r.Channel, 'E') = @Channel
           AND (r.ClaimedAt IS NULL OR r.ClaimedAt < DATEADD(MINUTE, -15, GETDATE()))
           AND EXISTS (SELECT 1 FROM dbo.Campaign c WHERE c.CampaignId = r.CampaignId AND c.Status = 'SENDING')
         ORDER BY r.RecipientId
    )
    UPDATE n SET ClaimedAt = GETDATE()
    OUTPUT inserted.RecipientId, inserted.Channel, inserted.Email, inserted.Phone, inserted.FieldsJson;
END
GO

PRINT '2667_campaign_sender_old_build_safe applied.';
GO
