-- ============================================================================
-- Migration: 2657_phlebo_one_phone_per_user.sql
-- Description: Phlebotomist / Marketing app - when phone approval is ON, a user may have only ONE approved phone.
--   Before: switching approval on (Hospital Settings > "Phone Approval Required") left every phone that was approved while it was
--   off still approved, so one user could sign in on two phones.
--   Now:    usp_Phlebo_Device_OneApprovedPerUser keeps, for each user of the company, the approved phone used most recently
--           (LastSeen, then ApprovedDate) and blocks (REVOKED) the user's other approved phones. A blocked phone is signed out
--           by the app (v1.9) and its saved sign-in and queued data are removed from the phone.
--   Called by Hospital Settings when approval is switched on, and below for every company that has approval on today.
--   A supervisor can unblock a phone on Lab > Phlebotomist Phones (approving one phone blocks the user's others, as before).
--   Needs 2646 (PhleboSettings.RequireDeviceApproval). Safe to re-run. Run it in the database it is meant for.
-- ============================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.PhleboSettings', 'RequireDeviceApproval') IS NULL
BEGIN
    RAISERROR('Run 2646 (phone approval switch) first.', 20, 1) WITH LOG;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Phlebo_Device_OneApprovedPerUser
    @CompanyId INT
AS
BEGIN
    SET NOCOUNT ON;
    ;WITH ranked AS (
        SELECT d.PhleboDeviceId,
               ROW_NUMBER() OVER (PARTITION BY d.UserId
                                  ORDER BY ISNULL(d.LastSeen, '19000101') DESC, ISNULL(d.ApprovedDate, '19000101') DESC, d.PhleboDeviceId DESC) AS rn
          FROM dbo.PhleboDevice d
         WHERE d.CompanyId = @CompanyId AND d.Status = 'APPROVED'
    )
    UPDATE d SET d.Status = 'REVOKED'
      FROM dbo.PhleboDevice d
      JOIN ranked r ON r.PhleboDeviceId = d.PhleboDeviceId
     WHERE r.rn > 1;

    SELECT @@ROWCOUNT AS PhonesBlocked;
END
GO

-- companies that already have approval on: apply the rule now (set to 0 to skip)
DECLARE @ApplyNow BIT = 1;
IF @ApplyNow = 1
BEGIN
    DECLARE @c INT;
    DECLARE cur CURSOR LOCAL FAST_FORWARD FOR
        SELECT CompanyId FROM dbo.PhleboSettings WHERE RequireDeviceApproval = 1;
    OPEN cur;
    FETCH NEXT FROM cur INTO @c;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC dbo.usp_Phlebo_Device_OneApprovedPerUser @CompanyId = @c;
        FETCH NEXT FROM cur INTO @c;
    END
    CLOSE cur; DEALLOCATE cur;
END
GO

PRINT 'Script 2657 applied: one approved phone per user when phone approval is on.';
GO
