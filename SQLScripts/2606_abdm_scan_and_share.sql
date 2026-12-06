-- ============================================================================================================
-- 2606  ABDM M1 Phase B: Scan and Share. The patient scans the branch's QR code (Settings > ABDM Facility IDs) with the
--   ABHA app; ABDM sends their profile to eCare (POST /api/v3/hip/patient/share, signed by the ABDM gateway); eCare
--   answers with a token number and the profile waits in this queue for the branch's desk (the ABHA dialog of OPD
--   registration, IPD admission and LAB booking) to pick it up. Needs the branch's HFR ID (2605) and Enable ABHA on.
--   AbdmPatientShare   one row per share: the branch it was for, the token, the profile ABDM sent (the patient chose to
--                      share it), and whether the desk used it. A share expires after 30 minutes; sharing again
--                      within that time gets the same token.
-- Re-runnable.
-- ============================================================================================================
SET NOCOUNT ON;
GO
IF OBJECT_ID('dbo.AbdmPatientShare', 'U') IS NULL
CREATE TABLE dbo.AbdmPatientShare
(
    ShareId          BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_AbdmPatientShare PRIMARY KEY,
    CompanyId        INT            NOT NULL,
    BranchId         INT            NOT NULL,
    Environment      NVARCHAR(10)   NOT NULL,
    HipId            NVARCHAR(30)   NOT NULL,
    CounterId        NVARCHAR(50)   NULL,
    RequestId        NVARCHAR(50)   NULL,
    TokenNumber      INT            NOT NULL,
    TokenDate        DATE           NOT NULL,
    AbhaNumber       NVARCHAR(20)   NULL,
    AbhaAddress      NVARCHAR(100)  NULL,
    PatientName      NVARCHAR(200)  NULL,
    Gender           NVARCHAR(10)   NULL,
    DateOfBirth      NVARCHAR(20)   NULL,
    YearOfBirth      INT            NULL,
    Mobile           NVARCHAR(15)   NULL,
    Address          NVARCHAR(500)  NULL,
    District         NVARCHAR(100)  NULL,
    State            NVARCHAR(100)  NULL,
    Pincode          NVARCHAR(10)   NULL,
    Status           NVARCHAR(10)   NOT NULL CONSTRAINT DF_AbdmPatientShare_Status DEFAULT (N'WAITING'),
    ReceivedOn       DATETIME       NOT NULL CONSTRAINT DF_AbdmPatientShare_Received DEFAULT (GETDATE()),
    ExpiresOn        DATETIME       NOT NULL,
    TokenSentOk      BIT            NULL,
    UsedBy           INT            NULL,
    UsedOn           DATETIME       NULL,
    CONSTRAINT CK_AbdmPatientShare_Status CHECK (Status IN (N'WAITING', N'USED', N'DISMISSED'))
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_AbdmPatientShare_Branch' AND object_id = OBJECT_ID('dbo.AbdmPatientShare'))
    CREATE INDEX IX_AbdmPatientShare_Branch ON dbo.AbdmPatientShare (BranchId, TokenDate, Status) INCLUDE (ExpiresOn, TokenNumber);
GO

-- descriptions (picked up by the data dictionary)
DECLARE @d TABLE (t SYSNAME, c SYSNAME, v NVARCHAR(400));
INSERT @d VALUES
 (N'AbdmPatientShare', N'ShareId', N'Row key.'),
 (N'AbdmPatientShare', N'CompanyId', N'Company of the branch the patient shared with.'),
 (N'AbdmPatientShare', N'BranchId', N'Branch whose QR code was scanned (found by the HFR ID, and the counter when branches share one HFR ID).'),
 (N'AbdmPatientShare', N'Environment', N'SANDBOX or PRODUCTION (the ABDM servers the share came from).'),
 (N'AbdmPatientShare', N'HipId', N'HFR ID ABDM sent (hipId), as on the QR code.'),
 (N'AbdmPatientShare', N'CounterId', N'Counter on the QR code (the branch code).'),
 (N'AbdmPatientShare', N'RequestId', N'REQUEST-ID of ABDM''s call, quoted back with the token.'),
 (N'AbdmPatientShare', N'TokenNumber', N'Token number given to the patient (per branch, per day).'),
 (N'AbdmPatientShare', N'TokenDate', N'Day the token belongs to.'),
 (N'AbdmPatientShare', N'AbhaNumber', N'ABHA number the patient shared (nn-nnnn-nnnn-nnnn).'),
 (N'AbdmPatientShare', N'AbhaAddress', N'ABHA address the patient shared.'),
 (N'AbdmPatientShare', N'PatientName', N'Name on the shared ABHA profile.'),
 (N'AbdmPatientShare', N'Gender', N'Gender on the shared profile (M, F, O).'),
 (N'AbdmPatientShare', N'DateOfBirth', N'Date of birth on the shared profile (yyyy-MM-dd when complete).'),
 (N'AbdmPatientShare', N'YearOfBirth', N'Year of birth on the shared profile.'),
 (N'AbdmPatientShare', N'Mobile', N'Mobile on the shared profile (the patient chose to share it).'),
 (N'AbdmPatientShare', N'Address', N'Address line on the shared profile.'),
 (N'AbdmPatientShare', N'District', N'District on the shared profile.'),
 (N'AbdmPatientShare', N'State', N'State on the shared profile.'),
 (N'AbdmPatientShare', N'Pincode', N'PIN code on the shared profile.'),
 (N'AbdmPatientShare', N'Status', N'WAITING for the desk, USED (filled into a form) or DISMISSED.'),
 (N'AbdmPatientShare', N'ReceivedOn', N'When ABDM sent the share.'),
 (N'AbdmPatientShare', N'ExpiresOn', N'When the token lapses (30 minutes); the desk list leaves it out after this.'),
 (N'AbdmPatientShare', N'TokenSentOk', N'1 = the token reached ABDM (on-share), 0 = sending it failed, null = not tried yet.'),
 (N'AbdmPatientShare', N'UsedBy', N'User who filled it into a form.'),
 (N'AbdmPatientShare', N'UsedOn', N'When it was used.'),
 (N'AbdmAbhaVerification', N'Method', N'How the patient proved it: AADHAAR_OTP, MOBILE_OTP (ABHA number), MOBILE_SEARCH, AADHAAR_ENROL (ABHA created or found with the Aadhaar OTP) or SCAN_SHARE (profile shared from the ABHA app by scanning the branch QR code).');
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
PRINT 'Script 2606 applied: ABDM Scan and Share queue.';
GO
