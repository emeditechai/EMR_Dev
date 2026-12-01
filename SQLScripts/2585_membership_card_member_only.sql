-- ============================================================================================================
-- Migration: 2585_membership_card_member_only.sql
-- Membership card on billing: only a card the patient is a MEMBER of (Membership Cards > card > Members).
--   Before, usp_Membership_CardForPatient also took any active card one of whose members has the same mobile number
--   (a family sharing one phone): a patient not added to the card showed its card number on the B2C LAB bill, could
--   redeem its points, and the bill earned points on it (usp_Membership_SyncBill / usp_Membership_RedeemOnBill use it).
--   Now: the patient's own membership only; @Phone is kept for the callers but no longer matches a card.
--   The plan's discount (benefits) already went by membership only - unchanged.
--   The last query lists the points already earned / redeemed by bills of a patient who is not a member of the card
--   (nothing is changed: reverse them by hand if needed). Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.usp_Membership_CardForPatient
    @PatientId INT = NULL,
    @Phone     NVARCHAR(30) = NULL,   -- 2585: no longer used to find a card (kept for the callers)
    @CompanyId INT = NULL,
    @CardId    INT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET @CardId = NULL;
    IF @PatientId IS NULL RETURN;      -- a card belongs to its members only
    IF @CompanyId IS NULL              -- 2332: the patient's own company only
        SELECT @CompanyId = CompanyId FROM dbo.PatientMaster WHERE PatientId = @PatientId;
    DECLARE @Today DATE = CAST(GETDATE() AS DATE);

    SELECT TOP 1 @CardId = c.CardId
    FROM dbo.MembershipCard c
    INNER JOIN dbo.MembershipPlan pl ON pl.PlanId = c.PlanId AND pl.IsActive = 1 AND ISNULL(pl.IsDeleted, 0) = 0
    INNER JOIN dbo.MembershipCardMember m ON m.CardId = c.CardId AND m.IsActive = 1 AND m.PatientId = @PatientId
    WHERE c.Status = 'Active' AND @Today BETWEEN c.ValidFrom AND c.ValidTo
      AND (@CompanyId IS NULL OR c.CompanyId = @CompanyId)
    ORDER BY CASE WHEN m.IsPrimary = 1 THEN 0 ELSE 1 END, c.ValidTo DESC, c.CardId DESC;
END;
GO

PRINT 'Script 2585 applied: a membership card is used on a bill only for its members.';
GO

-- points earned / redeemed earlier on a card by a patient who is not (an active) member of it - for review
SELECT l.LedgerId, l.CreatedDate, c.CardNo, l.TxnType, l.Points, l.Amount, l.Narration,
       p.PatientCode, LTRIM(RTRIM(ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName, p.PhoneNumber
FROM dbo.MembershipLedger l
INNER JOIN dbo.MembershipCard c ON c.CardId = l.CardId
INNER JOIN dbo.PatientMaster p ON p.PatientId = l.PatientId
WHERE l.TxnType IN ('EARN', 'REDEEM')
  AND NOT EXISTS (SELECT 1 FROM dbo.MembershipCardMember m WHERE m.CardId = l.CardId AND m.PatientId = l.PatientId AND m.IsActive = 1)
ORDER BY l.CreatedDate;
GO
