-- ============================================================================================================
-- 2604  ABDM M1: ABHA verification (Phase A) and creation (Phase B) with ABDM (OPD registration, IPD admission,
--       LAB B2C / B2B booking).
--   Used only when Hospital Settings > OPD > Enable ABHA (2355) is on; default off, so nothing changes until a company
--   turns it on and saves its ABDM credentials.
--   AbdmSettings          ABDM client ID / secret per company (secret encrypted by the application), Sandbox or Production.
--   AbdmAbhaVerification  one row each time an ABHA number was verified by OTP, or created with the Aadhaar OTP
--                         (Phase B). A patient shows as verified while the ABHA number on the patient has a row
--                         in the same company and ABDM environment, so editing the number by hand drops the badge
--                         without any change to the save code.
--   AbdmApiLog            every call to ABDM (no Aadhaar number, full mobile number, OTP or token is written).
--   Phase B (create ABHA, ABHA Address, ABHA card) needs no new table: the Aadhaar number is never stored.
-- Re-runnable.
-- ============================================================================================================
SET NOCOUNT ON;
GO
IF OBJECT_ID('dbo.AbdmSettings', 'U') IS NULL
CREATE TABLE dbo.AbdmSettings
(
    CompanyId        INT            NOT NULL CONSTRAINT PK_AbdmSettings PRIMARY KEY,
    Environment      NVARCHAR(10)   NOT NULL CONSTRAINT DF_AbdmSettings_Environment DEFAULT (N'SANDBOX'),
    ClientId         NVARCHAR(100)  NULL,
    ClientSecretEnc  NVARCHAR(MAX)  NULL,
    ModifiedBy       INT            NULL,
    ModifiedDate     DATETIME       NOT NULL CONSTRAINT DF_AbdmSettings_Modified DEFAULT (GETDATE()),
    CONSTRAINT CK_AbdmSettings_Environment CHECK (Environment IN (N'SANDBOX', N'PRODUCTION'))
);
GO
IF OBJECT_ID('dbo.AbdmAbhaVerification', 'U') IS NULL
CREATE TABLE dbo.AbdmAbhaVerification
(
    VerificationId   BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_AbdmAbhaVerification PRIMARY KEY,
    CompanyId        INT            NOT NULL,
    BranchId         INT            NULL,
    Environment      NVARCHAR(10)   NOT NULL,
    AbhaNumber       NVARCHAR(20)   NOT NULL,
    AbhaAddress      NVARCHAR(100)  NULL,
    PatientName      NVARCHAR(200)  NULL,
    Gender           NVARCHAR(10)   NULL,
    DateOfBirth      NVARCHAR(20)   NULL,
    MobileLast4      NVARCHAR(4)    NULL,
    Method           NVARCHAR(20)   NOT NULL,
    VerifiedBy       INT            NULL,
    VerifiedOn       DATETIME       NOT NULL CONSTRAINT DF_AbdmAbhaVerification_On DEFAULT (GETDATE())
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_AbdmAbhaVerification_Abha' AND object_id = OBJECT_ID('dbo.AbdmAbhaVerification'))
    CREATE INDEX IX_AbdmAbhaVerification_Abha ON dbo.AbdmAbhaVerification (CompanyId, Environment, AbhaNumber) INCLUDE (VerifiedOn);
GO
IF OBJECT_ID('dbo.AbdmApiLog', 'U') IS NULL
CREATE TABLE dbo.AbdmApiLog
(
    LogId            BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_AbdmApiLog PRIMARY KEY,
    CompanyId        INT            NOT NULL,
    BranchId         INT            NULL,
    UserId           INT            NULL,
    Environment      NVARCHAR(10)   NOT NULL,
    Api              NVARCHAR(100)  NOT NULL,
    RequestId        NVARCHAR(50)   NULL,
    HttpStatus       INT            NULL,
    Success          BIT            NOT NULL,
    Message          NVARCHAR(500)  NULL,
    DurationMs       INT            NULL,
    CreatedDate      DATETIME       NOT NULL CONSTRAINT DF_AbdmApiLog_Created DEFAULT (GETDATE())
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_AbdmApiLog_Company' AND object_id = OBJECT_ID('dbo.AbdmApiLog'))
    CREATE INDEX IX_AbdmApiLog_Company ON dbo.AbdmApiLog (CompanyId, CreatedDate);
GO

-- descriptions (picked up by the data dictionary)
DECLARE @d TABLE (t SYSNAME, c SYSNAME, v NVARCHAR(400));
INSERT @d VALUES
 (N'AbdmSettings', N'CompanyId', N'Company the ABDM credentials belong to (one row per company, used by all branches).'),
 (N'AbdmSettings', N'Environment', N'SANDBOX or PRODUCTION: which ABDM servers are called.'),
 (N'AbdmSettings', N'ClientId', N'ABDM client ID issued for the product (sandbox or production).'),
 (N'AbdmSettings', N'ClientSecretEnc', N'ABDM client secret, encrypted by the application; never sent back to the page.'),
 (N'AbdmSettings', N'ModifiedBy', N'User who last saved the credentials.'),
 (N'AbdmSettings', N'ModifiedDate', N'When the credentials were last saved.'),
 (N'AbdmAbhaVerification', N'VerificationId', N'Row key.'),
 (N'AbdmAbhaVerification', N'CompanyId', N'Company whose user verified the ABHA number.'),
 (N'AbdmAbhaVerification', N'BranchId', N'Branch the user was working in.'),
 (N'AbdmAbhaVerification', N'Environment', N'SANDBOX or PRODUCTION: a sandbox verification never marks a production patient as verified.'),
 (N'AbdmAbhaVerification', N'AbhaNumber', N'Verified 14-digit ABHA number as nn-nnnn-nnnn-nnnn.'),
 (N'AbdmAbhaVerification', N'AbhaAddress', N'Preferred ABHA address returned by ABDM.'),
 (N'AbdmAbhaVerification', N'PatientName', N'Name on the ABHA profile at the time of verification.'),
 (N'AbdmAbhaVerification', N'Gender', N'Gender on the ABHA profile (M, F, O).'),
 (N'AbdmAbhaVerification', N'DateOfBirth', N'Date of birth on the ABHA profile as returned (may be the year only).'),
 (N'AbdmAbhaVerification', N'MobileLast4', N'Last 4 digits of the mobile on the ABHA profile.'),
 (N'AbdmAbhaVerification', N'Method', N'How the patient proved it: AADHAAR_OTP, MOBILE_OTP (ABHA number), MOBILE_SEARCH, or AADHAAR_ENROL (ABHA created or found with the Aadhaar OTP).'),
 (N'AbdmAbhaVerification', N'VerifiedBy', N'User who did the verification.'),
 (N'AbdmAbhaVerification', N'VerifiedOn', N'When it was verified.'),
 (N'AbdmApiLog', N'LogId', N'Row key.'),
 (N'AbdmApiLog', N'CompanyId', N'Company whose credentials made the call.'),
 (N'AbdmApiLog', N'BranchId', N'Branch the user was working in.'),
 (N'AbdmApiLog', N'UserId', N'User whose action made the call (null for the session token).'),
 (N'AbdmApiLog', N'Environment', N'SANDBOX or PRODUCTION.'),
 (N'AbdmApiLog', N'Api', N'ABDM API called, e.g. sessions, profile/login/request/otp.'),
 (N'AbdmApiLog', N'RequestId', N'REQUEST-ID header sent to ABDM, to quote to ABDM support.'),
 (N'AbdmApiLog', N'HttpStatus', N'HTTP status ABDM returned (null when ABDM could not be reached).'),
 (N'AbdmApiLog', N'Success', N'1 = the call worked.'),
 (N'AbdmApiLog', N'Message', N'ABDM error message, or ABDM''s short answer (e.g. where an OTP was sent) with any number masked to its last 4 digits; never an Aadhaar number, full mobile number, OTP or token.'),
 (N'AbdmApiLog', N'DurationMs', N'How long the call took.'),
 (N'AbdmApiLog', N'CreatedDate', N'When the call was made.');
DECLARE @t SYSNAME, @c SYSNAME, @v NVARCHAR(400);
DECLARE dc CURSOR LOCAL FAST_FORWARD FOR SELECT t, c, v FROM @d;
OPEN dc;
FETCH NEXT FROM dc INTO @t, @c, @v;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF EXISTS (SELECT 1 FROM sys.extended_properties WHERE class = 1 AND major_id = OBJECT_ID(N'dbo.' + @t) AND name = N'MS_Description'
               AND minor_id = COLUMNPROPERTY(OBJECT_ID(N'dbo.' + @t), @c, 'ColumnId'))
        EXEC sys.sp_updateextendedproperty @name = N'MS_Description', @value = @v, @level0type = N'SCHEMA', @level0name = N'dbo',
             @level1type = N'TABLE', @level1name = @t, @level2type = N'COLUMN', @level2name = @c;
    ELSE
        EXEC sys.sp_addextendedproperty @name = N'MS_Description', @value = @v, @level0type = N'SCHEMA', @level0name = N'dbo',
             @level1type = N'TABLE', @level1name = @t, @level2type = N'COLUMN', @level2name = @c;
    FETCH NEXT FROM dc INTO @t, @c, @v;
END
CLOSE dc;
DEALLOCATE dc;
GO
PRINT 'Script 2604 applied: ABDM ABHA verification.';
GO
