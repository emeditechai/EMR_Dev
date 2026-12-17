-- ============================================================================================================
-- Migration: 2686_user_pathologist_qualification.sql  (2026-12-17)
-- User Master > Is Pathologist > Configure: new field Qualification (e.g. "MBBS, MD (Pathology)"), beside the
-- Registration No. LAB / Microbiology / Image reports print it under the pathologist's signature.
--   1. Users.Qualification NVARCHAR(200) NULL
--   2. dbo.ufn_User_Qualification (2685): the user's own Qualification first, then the linked doctor's
--      (DoctorMaster.Qualification), then that doctor's OPD certificate profile. Used by
--      usp_Api_LabReport_GetSignoffPanel and usp_LabReporting_GetPrintMeta (2685) - they need no change.
-- Needs 2685. Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.Users', 'Qualification') IS NULL
    ALTER TABLE dbo.Users ADD Qualification NVARCHAR(200) NULL;
GO

CREATE OR ALTER FUNCTION dbo.ufn_User_Qualification (@UserId INT)
RETURNS NVARCHAR(200)
AS
BEGIN
    DECLARE @q NVARCHAR(200) = (SELECT NULLIF(LTRIM(RTRIM(u.Qualification)), N'') FROM dbo.Users u WHERE u.Id = @UserId);
    IF @q IS NOT NULL RETURN @q;

    RETURN (
        SELECT TOP 1 q.Qualification
        FROM dbo.DoctorMaster dm
        LEFT JOIN dbo.CertificateDoctorProfile cp ON cp.DoctorId = dm.DoctorId
        CROSS APPLY (SELECT COALESCE(NULLIF(LTRIM(RTRIM(dm.Qualification)), N''), NULLIF(LTRIM(RTRIM(cp.Qualification)), N'')) AS Qualification) q
        WHERE @UserId IS NOT NULL AND dm.LinkedUserId = @UserId AND q.Qualification IS NOT NULL
        ORDER BY dm.IsActive DESC, dm.DoctorId DESC
    );
END
GO

PRINT '2686 User pathologist qualification - done.';
GO
