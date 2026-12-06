-- ============================================================================================================
-- 2608  LAB > Modify Lab Bill (page LAB.MODIFYBILL). Changes made to a LAB bill after billing - first: the referral doctor.
--   A bill's referral doctor can be changed (or removed) only until the Doctor IP commission of the bill is calculated
--   (Doctor IP Commission, SQLScripts/2221: LabOrderItem.is_IPGenerated = 1 / a row in Doctor_IP_Commission_Dtl). After
--   that the commission already belongs to a doctor and the bill is locked here.
--   The doctor written is LabOrder.RefDoctorId (what commission, reports and prints read); ReferralDoctorId follows when it
--   is set. Cancelled bills are not changed. Every change is kept in LabBillModifyLog (old / new doctor, reason, who, when).
--   Controls: VIEW, REFDOCTOR. No role is granted. Errors 52640-52659. Re-runnable.
-- ============================================================================================================
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF OBJECT_ID('dbo.LabBillModifyLog', 'U') IS NULL
CREATE TABLE dbo.LabBillModifyLog (
    LogId        INT IDENTITY(1, 1) NOT NULL CONSTRAINT PK_LabBillModifyLog PRIMARY KEY,
    CompanyId    INT            NOT NULL,
    BranchId     INT            NOT NULL,
    LabOrderId   INT            NOT NULL,
    FieldCode    VARCHAR(20)    NOT NULL,        -- REF_DOCTOR
    OldValueId   INT            NULL,
    OldValueText NVARCHAR(250)  NULL,
    NewValueId   INT            NULL,
    NewValueText NVARCHAR(250)  NULL,
    Reason       NVARCHAR(300)  NOT NULL,
    CreatedBy    INT            NOT NULL,
    CreatedOn    DATETIME       NOT NULL CONSTRAINT DF_LabBillModifyLog_CreatedOn DEFAULT (GETDATE())
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_LabBillModifyLog_Order' AND object_id = OBJECT_ID('dbo.LabBillModifyLog'))
    CREATE INDEX IX_LabBillModifyLog_Order ON dbo.LabBillModifyLog (LabOrderId, CreatedOn);
GO
IF NOT EXISTS (SELECT 1 FROM sys.extended_properties WHERE class = 1 AND major_id = OBJECT_ID('dbo.LabBillModifyLog') AND minor_id = 0 AND name = 'MS_Description')
    EXEC sys.sp_addextendedproperty @name = N'MS_Description',
         @value = N'LAB > Modify Lab Bill: each change made to a LAB bill after billing (REF_DOCTOR = referral doctor), with the old and new value, reason, user and time.',
         @level0type = N'SCHEMA', @level0name = N'dbo', @level1type = N'TABLE', @level1name = N'LabBillModifyLog';
GO

-- ── the doctor's display name ───────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER FUNCTION dbo.ufn_Lab_DoctorName (@DoctorId INT)
RETURNS NVARCHAR(250)
AS
BEGIN
    RETURN (SELECT LTRIM(RTRIM(ISNULL(d.NamePrefix + ' ', '') + d.FullName)) FROM dbo.DoctorMaster d WHERE d.DoctorId = @DoctorId);
END;
GO

-- ── is the Doctor IP commission of a bill calculated? (1 = locked) ──────────────────────────────────────────
CREATE OR ALTER FUNCTION dbo.ufn_Lab_BillCommissioned (@LabOrderId INT)
RETURNS BIT
AS
BEGIN
    RETURN CASE WHEN EXISTS (SELECT 1 FROM dbo.LabOrderItem i WHERE i.LabOrderId = @LabOrderId AND ISNULL(i.is_IPGenerated, 0) = 1)
                  OR EXISTS (SELECT 1 FROM dbo.Doctor_IP_Commission_Dtl d JOIN dbo.Doctor_IP_Commission_Hdr h ON h.Commission_Hdr_ID = d.Commission_Hdr_ID
                             WHERE d.LabOrderId = @LabOrderId AND ISNULL(h.IsDeleted, 0) = 0)
                THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END;
END;
GO

-- ── list: active LAB bills of the branch ────────────────────────────────────────────────────────────────────
--   @Search   bill no, patient name, UHID, mobile or referral doctor.   @State  ALL / OPEN (can change) / LOCKED.
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabModifyBill_List
    @CompanyId INT, @BranchId INT, @FromDate DATE, @ToDate DATE, @Search NVARCHAR(100) = NULL, @RefDoctorId INT = NULL, @State VARCHAR(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @FromDate IS NULL OR @ToDate IS NULL THROW 52640, 'Choose the from and to dates.', 1;
    IF @ToDate < @FromDate THROW 52641, 'The to date is before the from date.', 1;
    IF DATEDIFF(DAY, @FromDate, @ToDate) > 366 THROW 52642, 'Choose a period of one year or less.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.Branchmaster b WHERE b.BranchID = @BranchId AND ISNULL(b.CompanyId, @CompanyId) = @CompanyId)
        THROW 52643, 'The branch does not belong to your company.', 1;
    DECLARE @From DATETIME = @FromDate, @To DATETIME = DATEADD(DAY, 1, CAST(@ToDate AS DATETIME));
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');
    SET @State = ISNULL(NULLIF(UPPER(LTRIM(RTRIM(@State))), ''), 'ALL');
    DECLARE @like NVARCHAR(110) = N'%' + REPLACE(REPLACE(REPLACE(@Search, N'[', N'[[]'), N'%', N'[%]'), N'_', N'[_]') + N'%';

    SELECT TOP (500) x.*
    FROM (
        SELECT o.LabOrderId, o.BillNo, COALESCE(o.OrderDate, o.CreatedDate) AS BillDate, o.TotalAmount, o.IsB2B,
               p.PatientId, p.PatientCode AS Uhid,
               LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', NULLIF(p.MiddleName, '') + ' ', p.LastName))) AS PatientName,
               p.PhoneNumber AS Mobile,
               o.RefDoctorId, dbo.ufn_Lab_DoctorName(o.RefDoctorId) AS RefDoctorName,
               dbo.ufn_Lab_BillCommissioned(o.LabOrderId) AS IsCommissioned,
               (SELECT COUNT(1) FROM dbo.LabBillModifyLog l WHERE l.LabOrderId = o.LabOrderId) AS Changes
        FROM dbo.LabOrder o
        INNER JOIN dbo.PatientMaster p ON p.PatientId = o.PatientId
        WHERE o.BranchId = @BranchId AND o.IsActive = 1
          AND COALESCE(o.OrderDate, o.CreatedDate) >= @From AND COALESCE(o.OrderDate, o.CreatedDate) < @To
          AND (@RefDoctorId IS NULL OR o.RefDoctorId = @RefDoctorId OR (@RefDoctorId = 0 AND o.RefDoctorId IS NULL))
          AND (@Search IS NULL OR o.BillNo LIKE @like OR p.PatientCode LIKE @like OR p.PhoneNumber LIKE @like
               OR CONCAT(p.FirstName, ' ', NULLIF(p.MiddleName, '') + ' ', p.LastName) LIKE @like OR CONCAT(p.FirstName, ' ', p.LastName) LIKE @like
               OR dbo.ufn_Lab_DoctorName(o.RefDoctorId) LIKE @like)
    ) x
    WHERE @State = 'ALL' OR (@State = 'OPEN' AND x.IsCommissioned = 0) OR (@State = 'LOCKED' AND x.IsCommissioned = 1)
    ORDER BY x.BillDate DESC, x.LabOrderId DESC;
END;
GO

-- ── one bill: RS1 the bill, RS2 its tests, RS3 its change history ───────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabModifyBill_Get
    @CompanyId INT, @BranchId INT, @LabOrderId INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.LabOrder o JOIN dbo.Branchmaster b ON b.BranchID = o.BranchId
                   WHERE o.LabOrderId = @LabOrderId AND o.BranchId = @BranchId AND ISNULL(b.CompanyId, @CompanyId) = @CompanyId)
        THROW 52644, 'The LAB bill was not found in this branch.', 1;

    SELECT o.LabOrderId, o.BillNo, COALESCE(o.OrderDate, o.CreatedDate) AS BillDate, o.TotalAmount, o.IsB2B, o.IsActive,
           p.PatientId, p.PatientCode AS Uhid,
           LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', NULLIF(p.MiddleName, '') + ' ', p.LastName))) AS PatientName,
           p.Gender, p.PhoneNumber AS Mobile,
           o.RefDoctorId, dbo.ufn_Lab_DoctorName(o.RefDoctorId) AS RefDoctorName,
           dbo.ufn_Lab_BillCommissioned(o.LabOrderId) AS IsCommissioned,
           (SELECT MAX(h.Computed_Date) FROM dbo.Doctor_IP_Commission_Dtl d JOIN dbo.Doctor_IP_Commission_Hdr h ON h.Commission_Hdr_ID = d.Commission_Hdr_ID
             WHERE d.LabOrderId = o.LabOrderId AND ISNULL(h.IsDeleted, 0) = 0) AS CommissionedOn,
           (SELECT TOP 1 dbo.ufn_Lab_DoctorName(h.Doctor_ID) FROM dbo.Doctor_IP_Commission_Dtl d JOIN dbo.Doctor_IP_Commission_Hdr h ON h.Commission_Hdr_ID = d.Commission_Hdr_ID
             WHERE d.LabOrderId = o.LabOrderId AND ISNULL(h.IsDeleted, 0) = 0 ORDER BY h.Computed_Date DESC) AS CommissionDoctor
    FROM dbo.LabOrder o
    INNER JOIN dbo.PatientMaster p ON p.PatientId = o.PatientId
    WHERE o.LabOrderId = @LabOrderId;

    SELECT i.LabOrderItemId, i.InvestigationId, ISNULL(i.Type, 'I') AS ItemType,
           COALESCE(t.Test_Name, pk.Profile_Name, CONCAT(N'#', i.InvestigationId)) AS TestName, i.Price, i.IsActive,
           CAST(ISNULL(i.is_IPGenerated, 0) AS BIT) AS IsCommissioned
    FROM dbo.LabOrderItem i
    LEFT JOIN dbo.LabInvestigationMaster t ON t.Test_ID = i.InvestigationId AND ISNULL(i.Type, 'I') = 'I'
    LEFT JOIN dbo.LabInvestigationProfileHeader pk ON pk.Profile_ID = i.InvestigationId AND i.Type = 'P'
    WHERE i.LabOrderId = @LabOrderId
    ORDER BY i.LabOrderItemId;

    SELECT l.LogId, l.FieldCode, l.OldValueText, l.NewValueText, l.Reason, l.CreatedOn,
           ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username) AS ChangedBy
    FROM dbo.LabBillModifyLog l LEFT JOIN dbo.Users u ON u.Id = l.CreatedBy
    WHERE l.LabOrderId = @LabOrderId
    ORDER BY l.CreatedOn DESC, l.LogId DESC;
END;
GO

-- ── change the referral doctor (NULL = no referral doctor) ──────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabModifyBill_SetRefDoctor
    @CompanyId INT, @BranchId INT, @UserId INT, @LabOrderId INT, @RefDoctorId INT = NULL, @Reason NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT;
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN lmb_sp;
        DECLARE @active BIT, @branch INT, @old INT, @billNo NVARCHAR(50);
        SELECT @active = o.IsActive, @branch = o.BranchId, @old = o.RefDoctorId, @billNo = o.BillNo
          FROM dbo.LabOrder o WITH (UPDLOCK, HOLDLOCK)
          JOIN dbo.Branchmaster b ON b.BranchID = o.BranchId
         WHERE o.LabOrderId = @LabOrderId AND ISNULL(b.CompanyId, @CompanyId) = @CompanyId;
        IF @branch IS NULL OR @branch <> @BranchId THROW 52645, 'The LAB bill was not found in this branch.', 1;
        IF ISNULL(@active, 0) = 0 THROW 52646, 'This LAB bill is cancelled; it cannot be changed.', 1;

        -- the commission must not be calculated (the test rows are locked so a commission run cannot start on them meanwhile)
        IF EXISTS (SELECT 1 FROM dbo.LabOrderItem i WITH (UPDLOCK, HOLDLOCK) WHERE i.LabOrderId = @LabOrderId AND ISNULL(i.is_IPGenerated, 0) = 1)
           OR dbo.ufn_Lab_BillCommissioned(@LabOrderId) = 1
            THROW 52647, 'The doctor commission of this bill is already calculated (Doctor IP Commission). The referral doctor can no longer be changed.', 1;

        SET @RefDoctorId = NULLIF(@RefDoctorId, 0);
        IF @RefDoctorId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.DoctorMaster d WHERE d.DoctorId = @RefDoctorId AND d.IsActive = 1
                                                    AND ISNULL(d.IsReferralDoctor, 0) = 1 AND ISNULL(d.CompanyId, @CompanyId) = @CompanyId)
            THROW 52648, 'Choose an active referral doctor (Doctor Master, Is Referral Doctor).', 1;
        IF ISNULL(@old, 0) = ISNULL(@RefDoctorId, 0) THROW 52649, 'This is already the referral doctor of the bill.', 1;
        SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
        IF @Reason IS NULL THROW 52650, 'Enter the reason for changing the referral doctor.', 1;
        IF LEN(@Reason) > 300 THROW 52651, 'The reason can have at most 300 characters.', 1;

        UPDATE dbo.LabOrder
           SET RefDoctorId = @RefDoctorId,
               ReferralDoctorId = CASE WHEN ReferralDoctorId IS NOT NULL THEN @RefDoctorId END,
               ModifiedBy = @UserId, ModifiedDate = GETDATE()
         WHERE LabOrderId = @LabOrderId;

        INSERT dbo.LabBillModifyLog (CompanyId, BranchId, LabOrderId, FieldCode, OldValueId, OldValueText, NewValueId, NewValueText, Reason, CreatedBy)
        VALUES (@CompanyId, @BranchId, @LabOrderId, 'REF_DOCTOR', @old, ISNULL(dbo.ufn_Lab_DoctorName(@old), N'No referral doctor'),
                @RefDoctorId, ISNULL(dbo.ufn_Lab_DoctorName(@RefDoctorId), N'No referral doctor'), @Reason, @UserId);

        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @LabOrderId AS LabOrderId, @billNo AS BillNo,
               ISNULL(dbo.ufn_Lab_DoctorName(@old), N'No referral doctor') AS OldDoctor, ISNULL(dbo.ufn_Lab_DoctorName(@RefDoctorId), N'No referral doctor') AS NewDoctor;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN lmb_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- ── the referral doctors to choose from (as B2C booking) ────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabModifyBill_Doctors @CompanyId INT, @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_Lab_GetReferralDoctors @CompanyId = @CompanyId, @BranchId = @BranchId;
END;
GO

-- ── menu: LAB > Modify Lab Bill (before Bill Cancellation & Refund) ─────────────────────────────────────────
DECLARE @nav INT = (SELECT Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = N'LAB' AND CompanyId = 1), @page INT, @view INT, @ref INT;
IF @nav IS NULL THROW 52659, 'Menu LAB is missing.', 1;
EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = 1, @Menu_ID = @nav, @Page_Code = N'LAB.MODIFYBILL', @Title = N'Modify Lab Bill',
     @Controller = N'LabModifyBill', @Action = N'Index', @Show_In_Menu = 1, @Sort_Order = 105, @Icon = N'bi bi-pencil-square me-2',
     @Route_Values = NULL, @Link_Target = NULL, @UserId = NULL, @Page_ID = @page OUTPUT;
SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
IF @view IS NULL EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'VIEW', @Title = N'Open page, find bills', @Sort_Order = 10, @Control_ID = @view OUTPUT;
SELECT @ref = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'REFDOCTOR';
IF @ref IS NULL EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'REFDOCTOR', @Title = N'Change referral doctor', @Sort_Order = 20, @Control_ID = @ref OUTPUT;
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'LabModifyBill', @Action = N'Index', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'LabModifyBill', @Action = N'Bills', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'LabModifyBill', @Action = N'Detail', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ref, @App = 'WEB', @Http_Method = 'POST', @Controller = N'LabModifyBill', @Action = N'SaveRefDoctor', @Source = 'SEED';
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT 'Script 2608 applied: LAB > Modify Lab Bill (LAB.MODIFYBILL) - referral doctor until the Doctor IP commission is calculated.';
GO
