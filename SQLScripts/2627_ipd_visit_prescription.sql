-- 2627 IPD Patient > Doctor Visits: "Prescribe" on a doctor's visit (2026-12-10).
-- A doctor's visit (an IpdCharge line of head DOCTOR) gets a prescription: what the doctor recommended at that visit. Each item is
-- made through its own existing flow, so every rule of that flow applies (allergy / interaction / duplicate checks, verbal-order
-- read back and countersign, LAB sample and token, pharmacy indent):
--   MED / SERVICE / DIET / NURSING  -> IpdOrder (usp_Api_IpdOrder_Save)
--   LAB / RAD                        -> LAB order on the IP bill (usp_Api_IpdLab_Order)
--   CONSULT                          -> cross-consultation (usp_Api_IpdCrossConsult_Save)
--   TRANSFER                         -> NEW bed / ward transfer request (IpdTransferReq): the ward staff do the transfer with
--                                       Transfer Bed; a request counts as done once the patient moves after it (to the asked ward /
--                                       bed category when one was asked)
-- and is then linked to the visit (IpdVisitRxItem). The doctor's advice / notes of the visit are kept on the prescription.
-- The patient's ward gets an alert of what was sent (Nursing Station + bell / push to the Nursing Station users); see the end.
-- Errors 59900-59929. Applied on Dev_EMR.
SET NOCOUNT ON;
GO

IF OBJECT_ID('dbo.IpdVisitRx', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.IpdVisitRx
    (
        RxId        INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_IpdVisitRx PRIMARY KEY,
        AdmissionId INT            NOT NULL CONSTRAINT FK_IpdVisitRx_Admission REFERENCES dbo.IpdAdmission (AdmissionId),
        ChargeId    BIGINT         NOT NULL,          -- the doctor's visit (IpdCharge, head DOCTOR)
        DoctorId    INT            NOT NULL,          -- the visiting doctor
        VisitAt     DATETIME       NOT NULL,
        VisitType   VARCHAR(12)    NULL,              -- ROUTINE / EMERGENCY / CROSS / NIGHT
        Advice      NVARCHAR(2000) NULL,              -- the doctor's advice / notes of the visit
        CreatedBy   INT            NOT NULL,
        CreatedAt   DATETIME       NOT NULL CONSTRAINT DF_IpdVisitRx_CreatedAt DEFAULT (GETDATE()),
        ModifiedBy  INT            NULL,
        ModifiedAt  DATETIME       NULL,
        CONSTRAINT UX_IpdVisitRx_Charge UNIQUE (ChargeId)
    );
    CREATE INDEX IX_IpdVisitRx_Adm ON dbo.IpdVisitRx (AdmissionId);
END
GO

IF OBJECT_ID('dbo.IpdTransferReq', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.IpdTransferReq
    (
        ReqId           INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_IpdTransferReq PRIMARY KEY,
        AdmissionId     INT           NOT NULL CONSTRAINT FK_IpdTransferReq_Admission REFERENCES dbo.IpdAdmission (AdmissionId),
        DoctorId        INT           NOT NULL,       -- the doctor who asked for it
        ToWardId        INT           NULL CONSTRAINT FK_IpdTransferReq_Ward REFERENCES dbo.WardMaster (WardId),
        ToBedCategoryId INT           NULL CONSTRAINT FK_IpdTransferReq_BedCat REFERENCES dbo.BedCategoryMaster (BedCategoryId),
        Urgency         VARCHAR(10)   NOT NULL CONSTRAINT DF_IpdTransferReq_Urgency DEFAULT ('ROUTINE'),
        Reason          NVARCHAR(500) NOT NULL,
        RequestedBy     INT           NOT NULL,
        RequestedAt     DATETIME      NOT NULL,
        Status          VARCHAR(10)   NOT NULL CONSTRAINT DF_IpdTransferReq_Status DEFAULT ('REQUESTED'),   -- REQUESTED / CANCELLED (done is worked out from the bed moves)
        CancelledBy     INT           NULL,
        CancelledAt     DATETIME      NULL,
        CancelReason    NVARCHAR(300) NULL,
        CONSTRAINT CK_IpdTransferReq_Urgency CHECK (Urgency IN ('ROUTINE', 'URGENT')),
        CONSTRAINT CK_IpdTransferReq_Status CHECK (Status IN ('REQUESTED', 'CANCELLED'))
    );
    CREATE INDEX IX_IpdTransferReq_Adm ON dbo.IpdTransferReq (AdmissionId, Status);
END
GO

IF OBJECT_ID('dbo.IpdVisitRxItem', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.IpdVisitRxItem
    (
        RxItemId  INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_IpdVisitRxItem PRIMARY KEY,
        RxId      INT           NOT NULL CONSTRAINT FK_IpdVisitRxItem_Rx REFERENCES dbo.IpdVisitRx (RxId),
        Kind      VARCHAR(10)   NOT NULL,
        RefId     INT           NOT NULL,             -- OrderId / LabOrderId / ConsultId / ReqId
        Summary   NVARCHAR(500) NULL,                 -- what was prescribed, as written at the time
        CreatedBy INT           NOT NULL,
        CreatedAt DATETIME      NOT NULL CONSTRAINT DF_IpdVisitRxItem_CreatedAt DEFAULT (GETDATE()),
        CONSTRAINT CK_IpdVisitRxItem_Kind CHECK (Kind IN ('MED', 'LAB', 'RAD', 'SERVICE', 'DIET', 'NURSING', 'CONSULT', 'TRANSFER')),
        CONSTRAINT UX_IpdVisitRxItem_Ref UNIQUE (Kind, RefId)
    );
    CREATE INDEX IX_IpdVisitRxItem_Rx ON dbo.IpdVisitRxItem (RxId);
END
GO

-- ── is a transfer request done: a bed move of the patient after it (to the asked ward / bed category when asked) ──
CREATE OR ALTER FUNCTION dbo.fn_Ipd_TransferReqDone (@ReqId INT)
RETURNS TABLE
AS RETURN
(
    SELECT TOP (1) m.MovementId, m.FromAt AS DoneAt, w.WardName, b.BedNumber
    FROM dbo.IpdTransferReq r
    JOIN dbo.IpdBedMovement m ON m.AdmissionId = r.AdmissionId AND m.MoveType <> 'ADMIT' AND m.CreatedDate >= r.RequestedAt
         AND (r.ToWardId IS NULL OR m.WardId = r.ToWardId) AND (r.ToBedCategoryId IS NULL OR m.BedCategoryId = r.ToBedCategoryId)
    LEFT JOIN dbo.WardMaster w ON w.WardId = m.WardId
    LEFT JOIN dbo.BedMaster b ON b.BedId = m.BedId
    WHERE r.ReqId = @ReqId AND r.Status = 'REQUESTED'
    ORDER BY m.FromAt, m.MovementId
);
GO

-- ── shared: the prescription of a visit (made on its first item / advice) ──
CREATE OR ALTER PROCEDURE dbo.usp_Ipd_VisitRxHeader
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @ChargeId BIGINT, @RxId INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @doc INT, @at DATETIME, @type NVARCHAR(100), @st VARCHAR(10);
    SELECT @doc = c.RefId, @at = c.ChargeAt, @type = c.ItemCode, @st = c.Status
    FROM dbo.IpdCharge c JOIN dbo.IpdAdmission a ON a.AdmissionId = c.AdmissionId
    WHERE c.ChargeId = @ChargeId AND c.AdmissionId = @AdmissionId AND c.Head = 'DOCTOR' AND a.CompanyId = @CompanyId AND a.BranchId = @BranchId;
    IF @at IS NULL THROW 59900, 'The doctor''s visit was not found for this patient.', 1;
    IF @st <> 'POSTED' THROW 59901, 'The visit charge is cancelled: prescribe on a visit that stands.', 1;
    IF @doc IS NULL THROW 59902, 'The visit has no doctor.', 1;
    SELECT @RxId = RxId FROM dbo.IpdVisitRx WITH (UPDLOCK) WHERE ChargeId = @ChargeId;
    IF @RxId IS NULL
    BEGIN
        INSERT dbo.IpdVisitRx (AdmissionId, ChargeId, DoctorId, VisitAt, VisitType, CreatedBy)
        VALUES (@AdmissionId, @ChargeId, @doc, @at, LEFT(@type, 12), @UserId);
        SET @RxId = SCOPE_IDENTITY();
    END
END;
GO

-- ── link an item made by its own flow to the visit ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdVisitRx_Link
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @ChargeId BIGINT, @Kind VARCHAR(10), @RefId INT, @Summary NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT;
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        SET @Kind = UPPER(LTRIM(RTRIM(@Kind)));
        IF @Kind NOT IN ('MED', 'LAB', 'RAD', 'SERVICE', 'DIET', 'NURSING', 'CONSULT', 'TRANSFER') THROW 59903, 'Unknown kind of prescription item.', 1;
        DECLARE @rx INT;
        EXEC dbo.usp_Ipd_VisitRxHeader @CompanyId, @BranchId, @UserId, @AdmissionId, @ChargeId, @rx OUTPUT;
        IF NOT ((@Kind IN ('MED', 'SERVICE', 'DIET', 'NURSING') AND EXISTS (SELECT 1 FROM dbo.IpdOrder WHERE OrderId = @RefId AND AdmissionId = @AdmissionId AND OrderType = @Kind))
             OR (@Kind IN ('LAB', 'RAD') AND EXISTS (SELECT 1 FROM dbo.LabOrder WHERE LabOrderId = @RefId AND AdmissionId = @AdmissionId))
             OR (@Kind = 'CONSULT' AND EXISTS (SELECT 1 FROM dbo.IpdCrossConsult WHERE ConsultId = @RefId AND AdmissionId = @AdmissionId))
             OR (@Kind = 'TRANSFER' AND EXISTS (SELECT 1 FROM dbo.IpdTransferReq WHERE ReqId = @RefId AND AdmissionId = @AdmissionId)))
            THROW 59904, 'The prescribed item was not found for this patient.', 1;
        IF EXISTS (SELECT 1 FROM dbo.IpdVisitRxItem WHERE Kind = @Kind AND RefId = @RefId) THROW 59905, 'This item is already on a visit''s prescription.', 1;
        INSERT dbo.IpdVisitRxItem (RxId, Kind, RefId, Summary, CreatedBy) VALUES (@rx, @Kind, @RefId, NULLIF(LTRIM(RTRIM(@Summary)), N''), @UserId);
        DECLARE @id INT = SCOPE_IDENTITY();
        UPDATE dbo.IpdVisitRx SET ModifiedBy = @UserId, ModifiedAt = GETDATE() WHERE RxId = @rx;
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @rx AS RxId, @id AS RxItemId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- ── the doctor's advice / notes of the visit ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdVisitRx_Advice
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @ChargeId BIGINT, @Advice NVARCHAR(2000) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT;
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        DECLARE @admAt DATETIME, @st VARCHAR(20), @rx INT;
        EXEC dbo.usp_Ipd_ClinicalCheck @CompanyId, @BranchId, @AdmissionId, @admAt OUTPUT, @st OUTPUT;
        EXEC dbo.usp_Ipd_VisitRxHeader @CompanyId, @BranchId, @UserId, @AdmissionId, @ChargeId, @rx OUTPUT;
        UPDATE dbo.IpdVisitRx SET Advice = NULLIF(LTRIM(RTRIM(@Advice)), N''), ModifiedBy = @UserId, ModifiedAt = GETDATE() WHERE RxId = @rx;
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @rx AS RxId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- ── bed / ward transfer request: ask / cancel ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTransferReq_Save
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @ReqId INT = NULL, @DoctorId INT = NULL, @ToWardId INT = NULL, @ToBedCategoryId INT = NULL,
    @Urgency VARCHAR(10) = 'ROUTINE', @Reason NVARCHAR(500) = NULL, @Cancel BIT = 0, @CancelReason NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE();
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        DECLARE @admAt DATETIME, @st VARCHAR(20);
        EXEC dbo.usp_Ipd_ClinicalCheck @CompanyId, @BranchId, @AdmissionId, @admAt OUTPUT, @st OUTPUT;
        IF @Cancel = 1
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM dbo.IpdTransferReq WITH (UPDLOCK) WHERE ReqId = @ReqId AND AdmissionId = @AdmissionId AND Status = 'REQUESTED')
               OR EXISTS (SELECT 1 FROM dbo.fn_Ipd_TransferReqDone(@ReqId))
                THROW 59910, 'Only an open transfer request can be cancelled.', 1;
            IF NULLIF(LTRIM(RTRIM(@CancelReason)), N'') IS NULL THROW 59911, 'Enter the reason.', 1;
            UPDATE dbo.IpdTransferReq SET Status = 'CANCELLED', CancelledBy = @UserId, CancelledAt = @now, CancelReason = LTRIM(RTRIM(@CancelReason)) WHERE ReqId = @ReqId;
        END
        ELSE
        BEGIN
            IF @st NOT IN ('ADMITTED', 'DISCHARGE_ADVISED') THROW 59912, 'A transfer can be asked for only while the patient is admitted.', 1;
            SET @Urgency = ISNULL(NULLIF(UPPER(@Urgency), ''), 'ROUTINE');
            IF @Urgency NOT IN ('ROUTINE', 'URGENT') THROW 59913, 'Choose routine or urgent.', 1;
            SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
            IF @Reason IS NULL THROW 59914, 'Enter the reason for the transfer (e.g. needs ICU monitoring, isolation, step-down to ward).', 1;
            SET @DoctorId = COALESCE(@DoctorId, dbo.fn_Ipd_UserDoctor(@CompanyId, @UserId));
            IF @DoctorId IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.DoctorMaster WHERE DoctorId = @DoctorId AND CompanyId = @CompanyId AND IsActive = 1)
                THROW 59915, 'Choose the doctor who asks for the transfer.', 1;
            IF @ToWardId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.WardMaster WHERE WardId = @ToWardId AND BranchId = @BranchId AND ISNULL(IsActive, 1) = 1)
                THROW 59916, 'The ward was not found in this branch.', 1;
            IF @ToBedCategoryId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.BedCategoryMaster WHERE BedCategoryId = @ToBedCategoryId AND ISNULL(IsActive, 1) = 1)
                THROW 59917, 'The bed category was not found.', 1;
            IF @ToWardId IS NULL AND @ToBedCategoryId IS NULL THROW 59918, 'Choose the ward or the bed category to move the patient to.', 1;
            IF @ToWardId IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.IpdAdmission a JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId WHERE a.AdmissionId = @AdmissionId AND b.WardId = @ToWardId)
               AND @ToBedCategoryId IS NULL
                THROW 59919, 'The patient is already in this ward.', 1;
            IF EXISTS (SELECT 1 FROM dbo.IpdTransferReq r WHERE r.AdmissionId = @AdmissionId AND r.Status = 'REQUESTED' AND NOT EXISTS (SELECT 1 FROM dbo.fn_Ipd_TransferReqDone(r.ReqId)))
                THROW 59920, 'A transfer request is already open for this patient: cancel it first (Bed & Transfers tab).', 1;
            INSERT dbo.IpdTransferReq (AdmissionId, DoctorId, ToWardId, ToBedCategoryId, Urgency, Reason, RequestedBy, RequestedAt)
            VALUES (@AdmissionId, @DoctorId, @ToWardId, @ToBedCategoryId, @Urgency, @Reason, @UserId, @now);
            SET @ReqId = SCOPE_IDENTITY();
        END
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @ReqId AS ReqId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- ── transfer requests of an admission (Bed & Transfers tab) ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTransferReq_List @CompanyId INT, @BranchId INT, @AdmissionId INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId) RETURN;
    SELECT r.ReqId, r.Urgency, r.Reason, r.RequestedAt, r.ToWardId, w.WardName AS ToWardName, w.WardType AS ToWardType, r.ToBedCategoryId, bc.CategoryName AS ToBedCategoryName,
           d.FullName AS DoctorName, u.FullName AS RequestedByName,
           CASE WHEN r.Status = 'CANCELLED' THEN 'CANCELLED' WHEN dn.MovementId IS NOT NULL THEN 'DONE' ELSE 'REQUESTED' END AS Status,
           dn.DoneAt, dn.WardName AS DoneWardName, dn.BedNumber AS DoneBedNumber, r.CancelledAt, r.CancelReason, cu.FullName AS CancelledByName,
           (SELECT TOP (1) x.ChargeId FROM dbo.IpdVisitRxItem i JOIN dbo.IpdVisitRx x ON x.RxId = i.RxId WHERE i.Kind = 'TRANSFER' AND i.RefId = r.ReqId) AS VisitChargeId
    FROM dbo.IpdTransferReq r
    LEFT JOIN dbo.WardMaster w ON w.WardId = r.ToWardId
    LEFT JOIN dbo.BedCategoryMaster bc ON bc.BedCategoryId = r.ToBedCategoryId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = r.DoctorId
    LEFT JOIN dbo.Users u ON u.Id = r.RequestedBy
    LEFT JOIN dbo.Users cu ON cu.Id = r.CancelledBy
    OUTER APPLY dbo.fn_Ipd_TransferReqDone(r.ReqId) dn
    WHERE r.AdmissionId = @AdmissionId
    ORDER BY CASE WHEN r.Status = 'REQUESTED' AND dn.MovementId IS NULL THEN 0 ELSE 1 END, r.RequestedAt DESC;
END;
GO

-- ── the prescriptions of the visits of an admission, each item with its live status; wards and bed categories for a transfer ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdVisitRx_Data @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId) RETURN;
    -- 1 prescriptions
    SELECT x.RxId, x.ChargeId, x.DoctorId, d.FullName AS DoctorName, x.VisitAt, x.VisitType, x.Advice, x.ModifiedAt,
           (SELECT COUNT(*) FROM dbo.IpdVisitRxItem i WHERE i.RxId = x.RxId) AS Items
    FROM dbo.IpdVisitRx x LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = x.DoctorId
    WHERE x.AdmissionId = @AdmissionId ORDER BY x.VisitAt DESC;
    -- 2 items with their live status (Done / Active / Pending / Cancelled …)
    SELECT i.RxItemId, x.ChargeId, i.Kind, i.RefId, i.Summary, i.CreatedAt, u.FullName AS CreatedByName,
           CASE WHEN i.Kind IN ('MED', 'SERVICE', 'DIET', 'NURSING') THEN o.Status
                WHEN i.Kind IN ('LAB', 'RAD') THEN CASE WHEN lb.Active = 0 THEN 'CANCELLED' WHEN lb.Reported = lb.Active THEN 'REPORTED' WHEN lb.Collected > 0 THEN 'IN_PROCESS' ELSE 'ORDERED' END
                WHEN i.Kind = 'CONSULT' THEN cc.Status
                WHEN i.Kind = 'TRANSFER' THEN CASE WHEN tr.Status = 'CANCELLED' THEN 'CANCELLED' WHEN tdn.MovementId IS NOT NULL THEN 'DONE' ELSE 'REQUESTED' END END AS Status,
           CASE WHEN i.Kind IN ('MED', 'SERVICE', 'DIET', 'NURSING') THEN
                     CONCAT_WS(N' · ', CASE WHEN o.Source <> 'DIRECT' AND o.CountersignedAt IS NULL AND o.Status <> 'CANCELLED' THEN N'verbal order, to countersign' END,
                            CASE WHEN i.Kind = 'SERVICE' AND o.DoneAt IS NOT NULL THEN N'done and charged' END,
                            CASE WHEN i.Kind = 'MED' AND o.IndentId IS NOT NULL THEN N'indent sent to the pharmacy' END,
                            CASE WHEN o.Status IN ('STOPPED', 'CANCELLED') AND o.StopReason IS NOT NULL THEN o.StopReason END)
                WHEN i.Kind IN ('LAB', 'RAD') THEN CONCAT(lb.Active, N' test(s) · bill ', lo.BillNo, CASE WHEN lb.Reported > 0 THEN CONCAT(N' · ', lb.Reported, N' reported') END)
                WHEN i.Kind = 'CONSULT' THEN cd.FullName
                WHEN i.Kind = 'TRANSFER' THEN CASE WHEN tdn.MovementId IS NOT NULL THEN CONCAT(N'moved to ', tdn.WardName, N' · ', tdn.BedNumber) WHEN tr.Status = 'CANCELLED' THEN tr.CancelReason END END AS StatusNote
    FROM dbo.IpdVisitRxItem i
    JOIN dbo.IpdVisitRx x ON x.RxId = i.RxId
    LEFT JOIN dbo.Users u ON u.Id = i.CreatedBy
    OUTER APPLY (SELECT oo.Status, oo.Source, oo.CountersignedAt, oo.DoneAt, oo.IndentId, oo.StopReason
                 FROM dbo.IpdOrder oo WHERE i.Kind IN ('MED', 'SERVICE', 'DIET', 'NURSING') AND oo.OrderId = i.RefId) o
    LEFT JOIN dbo.LabOrder lo ON i.Kind IN ('LAB', 'RAD') AND lo.LabOrderId = i.RefId
    OUTER APPLY (SELECT SUM(CASE WHEN li.IsActive = 1 THEN 1 ELSE 0 END) AS Active,
                        SUM(CASE WHEN li.IsActive = 1 AND s.ReportLevel = 3 THEN 1 ELSE 0 END) AS Reported,
                        SUM(CASE WHEN li.IsActive = 1 AND (s.Collected > 0 OR s.Entered > 0) THEN 1 ELSE 0 END) AS Collected
                 FROM dbo.LabOrderItem li OUTER APPLY dbo.fn_Ipd_LabItemStatus(li.LabOrderItemId) s
                 WHERE i.Kind IN ('LAB', 'RAD') AND li.LabOrderId = i.RefId) lb
    LEFT JOIN dbo.IpdCrossConsult cc ON i.Kind = 'CONSULT' AND cc.ConsultId = i.RefId
    LEFT JOIN dbo.DoctorMaster cd ON cd.DoctorId = cc.ToDoctorId
    LEFT JOIN dbo.IpdTransferReq tr ON i.Kind = 'TRANSFER' AND tr.ReqId = i.RefId
    OUTER APPLY (SELECT TOP (1) t.MovementId, t.WardName, t.BedNumber FROM dbo.fn_Ipd_TransferReqDone(tr.ReqId) t WHERE i.Kind = 'TRANSFER') tdn
    WHERE x.AdmissionId = @AdmissionId
    ORDER BY x.ChargeId, i.RxItemId;
    -- 3 wards of the branch with free beds (transfer request)
    SELECT w.WardId AS Id, w.WardName AS Name, w.WardType,
           (SELECT COUNT(*) FROM dbo.BedMaster b WHERE b.WardId = w.WardId AND b.IsActive = 1 AND NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission a WHERE a.CurrentBedId = b.BedId AND a.IsOpen = 1)) AS FreeBeds
    FROM dbo.WardMaster w WHERE w.BranchId = @BranchId AND ISNULL(w.IsActive, 1) = 1 ORDER BY w.WardName;
    -- 4 bed categories
    SELECT bc.BedCategoryId AS Id, bc.CategoryName AS Name FROM dbo.BedCategoryMaster bc
    WHERE ISNULL(bc.IsActive, 1) = 1 AND (bc.BranchId = @BranchId OR bc.BranchId IS NULL) AND (bc.CompanyId = @CompanyId OR bc.CompanyId IS NULL) ORDER BY bc.CategoryName;
    -- 5 the doctor's visits of the admission (the visit's doctor and time for the dialog)
    SELECT c.ChargeId, c.RefId AS DoctorId, d.FullName AS DoctorName, c.ChargeAt, c.ItemCode AS VisitType, c.ItemName, c.Status
    FROM dbo.IpdCharge c LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = c.RefId
    WHERE c.AdmissionId = @AdmissionId AND c.Head = 'DOCTOR' ORDER BY c.ChargeAt DESC;
END;
GO


-- ═════════════════════════════════════════════════════════════════════════════════════════════════════════════
-- Ward alert of a prescription (2026-12-10, user decision): when a doctor's prescription is sent, the Nursing Station of the patient's
-- ward gets an alert (IpdWardAlert, shown on IPD > Nursing Station until a nurse marks it seen) and every user of the branch who may
-- open IPD > Nursing Station (effective permission IPD.NURSINGSTATION / VIEW = Allow, usp_Auth_GetEffectivePermissions; Super Admin
-- included) gets it in the bell, pushed live (the web app sends it). No pharmacy indent from the prescription: indents stay on the
-- Medicines tab.
-- ═════════════════════════════════════════════════════════════════════════════════════════════════════════════
IF OBJECT_ID('dbo.IpdWardAlert', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.IpdWardAlert
    (
        AlertId          INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_IpdWardAlert PRIMARY KEY,
        CompanyId        INT            NOT NULL,
        BranchId         INT            NOT NULL,
        WardId           INT            NULL,           -- the patient's ward when the alert was made
        AdmissionId      INT            NOT NULL CONSTRAINT FK_IpdWardAlert_Admission REFERENCES dbo.IpdAdmission (AdmissionId),
        Kind             VARCHAR(20)    NOT NULL CONSTRAINT DF_IpdWardAlert_Kind DEFAULT ('VISIT_RX'),
        RefId            INT            NULL,           -- IpdVisitRx.RxId
        Severity         VARCHAR(10)    NOT NULL CONSTRAINT DF_IpdWardAlert_Severity DEFAULT ('INFO'),   -- INFO / WARNING (urgent / STAT)
        Title            NVARCHAR(200)  NOT NULL,
        Message          NVARCHAR(1000) NOT NULL,
        CreatedBy        INT            NOT NULL,
        CreatedAt        DATETIME       NOT NULL CONSTRAINT DF_IpdWardAlert_CreatedAt DEFAULT (GETDATE()),
        AckBy            INT            NULL,
        AckAt            DATETIME       NULL,
        CONSTRAINT CK_IpdWardAlert_Severity CHECK (Severity IN ('INFO', 'WARNING'))
    );
    CREATE INDEX IX_IpdWardAlert_Open ON dbo.IpdWardAlert (BranchId, WardId, AckAt);
    CREATE INDEX IX_IpdWardAlert_Adm ON dbo.IpdWardAlert (AdmissionId);
END
GO

-- ── the users of a branch who may open a page (VIEW allowed): the same answer as usp_Auth_GetEffectivePermissions for that one
--    page, worked out for all users at once (that procedure builds the whole tree per user: seconds for a branch).
--    Order: control (user row, then roles: a deny wins), page, sub-menu, menu, nav item; nothing set = not allowed; Super Admin always. ──
CREATE OR ALTER PROCEDURE dbo.usp_Ipd_PageUsers @CompanyId INT, @BranchId INT, @PageCode NVARCHAR(150)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @page INT, @ctl INT, @sub INT, @menu INT, @nav INT;
    SELECT @page = pg.Page_ID,
           @sub  = CASE WHEN m1.Menu_Type = 'SUBMENU' THEN m1.Menu_ID END,
           @menu = CASE WHEN m1.Menu_Type = 'MENU' THEN m1.Menu_ID WHEN m1.Menu_Type = 'SUBMENU' THEN m2.Menu_ID END,
           @nav  = CASE WHEN m1.Menu_Type = 'NAV' THEN m1.Menu_ID WHEN m1.Menu_Type = 'MENU' THEN m2.Menu_ID WHEN m1.Menu_Type = 'SUBMENU' THEN m3.Menu_ID END
    FROM dbo.PageMaster pg
    LEFT JOIN dbo.MenuMaster m1 ON m1.Menu_ID = pg.Menu_ID AND m1.IsActive = 1
    LEFT JOIN dbo.MenuMaster m2 ON m2.Menu_ID = m1.Parent_Menu_ID AND m2.IsActive = 1
    LEFT JOIN dbo.MenuMaster m3 ON m3.Menu_ID = m2.Parent_Menu_ID AND m3.IsActive = 1
    WHERE pg.Page_Code = @PageCode AND pg.IsActive = 1 AND pg.CompanyId = 1;     -- 2334: one global tree
    SET @ctl = (SELECT Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW' AND IsActive = 1);
    IF @page IS NULL OR @ctl IS NULL BEGIN SELECT CAST(NULL AS INT) AS UserId WHERE 1 = 0; RETURN; END

    ;WITH cand AS (
        SELECT u.Id AS UserId, CAST(ISNULL(u.IsSuperAdmin, 0) AS BIT) AS IsSuper FROM dbo.Users u
        WHERE u.IsActive = 1 AND (ISNULL(u.IsSuperAdmin, 0) = 1
              OR (u.CompanyId = @CompanyId AND (EXISTS (SELECT 1 FROM dbo.Userroles ur WHERE ur.UserId = u.Id AND ur.IsActive = 1 AND (ur.Branch_ID IS NULL OR ur.Branch_ID = @BranchId))
                                                OR EXISTS (SELECT 1 FROM dbo.UserPermission up WHERE up.User_ID = u.Id AND (up.Branch_ID IS NULL OR up.Branch_ID = @BranchId)))))),
    lvl AS (SELECT * FROM (VALUES (5, @page, @ctl, CAST(NULL AS INT)), (4, @page, NULL, NULL), (3, NULL, NULL, @sub), (2, NULL, NULL, @menu), (1, NULL, NULL, @nav)) v (Scope, PageId, CtlId, MenuId)),
    dec AS (
        SELECT c.UserId, c.IsSuper, l.Scope,
               (SELECT TOP (1) up.Permission FROM dbo.UserPermission up
                WHERE up.User_ID = c.UserId AND (up.Branch_ID IS NULL OR up.Branch_ID = @BranchId)
                  AND ((l.Scope = 5 AND up.Page_ID = l.PageId AND up.Control_ID = l.CtlId) OR (l.Scope = 4 AND up.Page_ID = l.PageId AND up.Control_ID IS NULL)
                       OR (l.Scope <= 3 AND l.MenuId IS NOT NULL AND up.Menu_ID = l.MenuId))
                ORDER BY CASE WHEN up.Branch_ID IS NULL THEN 1 ELSE 0 END) AS UserPerm,
               (SELECT CASE WHEN SUM(CASE WHEN rp.Permission = 'D' THEN 1 ELSE 0 END) > 0 THEN 'D' ELSE 'A' END
                FROM dbo.RolePermission rp
                WHERE rp.Role_ID IN (SELECT ur.RoleId FROM dbo.Userroles ur WHERE ur.UserId = c.UserId AND ur.IsActive = 1 AND (ur.Branch_ID IS NULL OR ur.Branch_ID = @BranchId))
                  AND (rp.Branch_ID IS NULL OR rp.Branch_ID = @BranchId)
                  AND ((l.Scope = 5 AND rp.Page_ID = l.PageId AND rp.Control_ID = l.CtlId) OR (l.Scope = 4 AND rp.Page_ID = l.PageId AND rp.Control_ID IS NULL)
                       OR (l.Scope <= 3 AND l.MenuId IS NOT NULL AND rp.Menu_ID = l.MenuId))
                HAVING COUNT(1) > 0) AS RolePerm
        FROM cand c CROSS JOIN lvl l),
    first AS (
        SELECT d.UserId, d.IsSuper, COALESCE(d.UserPerm, d.RolePerm) AS Perm,
               ROW_NUMBER() OVER (PARTITION BY d.UserId ORDER BY CASE WHEN COALESCE(d.UserPerm, d.RolePerm) IS NULL THEN 1 ELSE 0 END, d.Scope DESC) AS rn
        FROM dec d)
    SELECT UserId FROM first WHERE rn = 1 AND (IsSuper = 1 OR Perm = 'A');
END;
GO

-- ── the users of a branch who may open IPD > Nursing Station (the ward alert's bell recipients) ──
CREATE OR ALTER PROCEDURE dbo.usp_Ipd_NursingStationUsers @CompanyId INT, @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_Ipd_PageUsers @CompanyId, @BranchId, N'IPD.NURSINGSTATION';
END;
GO

-- ── make the ward alert of what was just sent from a visit; returns the alert and the bell recipients ──
-- @ItemIds: JSON array of the IpdVisitRxItem ids saved by this send; @AdviceChanged: the visit's advice was written / changed.
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdVisitRx_Alert
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @ChargeId BIGINT, @ItemIds NVARCHAR(MAX) = NULL, @AdviceChanged BIT = 0, @Urgent BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @rx INT, @doc NVARCHAR(200), @visit NVARCHAR(500), @advice NVARCHAR(2000);
    SELECT @rx = x.RxId, @doc = d.FullName, @visit = c.ItemName, @advice = x.Advice
    FROM dbo.IpdVisitRx x JOIN dbo.IpdAdmission a ON a.AdmissionId = x.AdmissionId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = x.DoctorId LEFT JOIN dbo.IpdCharge c ON c.ChargeId = x.ChargeId
    WHERE x.ChargeId = @ChargeId AND x.AdmissionId = @AdmissionId AND a.CompanyId = @CompanyId AND a.BranchId = @BranchId;
    IF @rx IS NULL BEGIN SELECT CAST(0 AS BIT) AS Success, N'The visit has no prescription.' AS Error; RETURN; END

    DECLARE @items TABLE (Kind VARCHAR(10), Summary NVARCHAR(500), Seq INT);
    INSERT @items SELECT i.Kind, i.Summary, i.RxItemId FROM dbo.IpdVisitRxItem i
    WHERE i.RxId = @rx AND ISJSON(@ItemIds) = 1 AND i.RxItemId IN (SELECT TRY_CAST(value AS INT) FROM OPENJSON(@ItemIds));
    IF NOT EXISTS (SELECT 1 FROM @items) AND ISNULL(@AdviceChanged, 0) = 0 BEGIN SELECT CAST(0 AS BIT) AS Success, N'Nothing new to tell the ward.' AS Error; RETURN; END

    DECLARE @ward INT, @wardName NVARCHAR(150), @bed NVARCHAR(50), @patient NVARCHAR(300), @ip NVARCHAR(40), @station INT, @stationName NVARCHAR(150);
    SELECT @ward = b.WardId, @wardName = w.WardName, @bed = b.BedNumber, @ip = a.IpNo,
           @patient = LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName)))
    FROM dbo.IpdAdmission a JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    WHERE a.AdmissionId = @AdmissionId;
    SELECT TOP (1) @station = s.NursingStationId, @stationName = s.StationName FROM dbo.NursingStationMaster s
    WHERE s.WardId = @ward AND s.IsActive = 1 AND (s.BranchId = @BranchId OR s.BranchId IS NULL) ORDER BY s.NursingStationId;

    -- "2 Medicine, 1 LAB test, Transfer: …" then the lines
    DECLARE @label TABLE (Kind VARCHAR(10), Name NVARCHAR(40));
    INSERT @label VALUES ('MED', N'medicine'), ('LAB', N'LAB test'), ('RAD', N'radiology'), ('SERVICE', N'procedure / service'), ('DIET', N'diet'),
                         ('NURSING', N'nursing instruction'), ('CONSULT', N'cross-consultation'), ('TRANSFER', N'bed / ward transfer');
    DECLARE @counts NVARCHAR(400) = (SELECT STRING_AGG(CONCAT(n.Cnt, N' ', l.Name), N', ') FROM (SELECT Kind, COUNT(*) AS Cnt FROM @items GROUP BY Kind) n JOIN @label l ON l.Kind = n.Kind);
    DECLARE @lines NVARCHAR(MAX) = (SELECT STRING_AGG(CONCAT(l.Name, N': ', i.Summary), N'; ') WITHIN GROUP (ORDER BY i.Seq) FROM @items i JOIN @label l ON l.Kind = i.Kind);
    DECLARE @title NVARCHAR(200) = LEFT(CONCAT(CASE WHEN @Urgent = 1 THEN N'URGENT · ' END, N'Doctor''s orders · ', ISNULL(@bed + N' ', N''), @patient), 200);
    DECLARE @msg NVARCHAR(1000) = LEFT(CONCAT(N'Dr ', @doc, N' (', @visit, N'): ', ISNULL(@counts, N''),
                                              CASE WHEN @AdviceChanged = 1 THEN CASE WHEN @counts IS NULL THEN N'advice' ELSE N' + advice' END END,
                                              CASE WHEN @lines IS NOT NULL THEN N'. ' + @lines END,
                                              CASE WHEN @AdviceChanged = 1 AND @advice IS NOT NULL THEN N'. Advice: ' + @advice END), 1000);

    INSERT dbo.IpdWardAlert (CompanyId, BranchId, WardId, AdmissionId, Kind, RefId, Severity, Title, Message, CreatedBy)
    VALUES (@CompanyId, @BranchId, @ward, @AdmissionId, 'VISIT_RX', @rx, CASE WHEN @Urgent = 1 THEN 'WARNING' ELSE 'INFO' END, @title, @msg, @UserId);
    DECLARE @alert INT = SCOPE_IDENTITY();

    SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @alert AS AlertId, CASE WHEN @Urgent = 1 THEN 'WARNING' ELSE 'INFO' END AS Severity,
           @title AS Title, @msg AS Message, @ward AS WardId, @wardName AS WardName, @station AS NursingStationId, @stationName AS StationName, @ip AS IpNo;
    -- the recipients (the web app leaves out the sender; a nested INSERT-EXEC is not allowed, so returned as it is)
    EXEC dbo.usp_Ipd_NursingStationUsers @CompanyId, @BranchId;
END;
GO

-- ── IPD > Nursing Station: the open ward alerts (of the station's ward, or all wards) and today's seen ones ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdWardAlert_List @CompanyId INT, @BranchId INT, @StationId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ward INT = (SELECT WardId FROM dbo.NursingStationMaster WHERE NursingStationId = @StationId AND (BranchId = @BranchId OR BranchId IS NULL));
    SELECT al.AlertId, al.AdmissionId, al.Kind, al.Severity, al.Title, al.Message, al.CreatedAt, cu.FullName AS CreatedByName, al.AckAt, au.FullName AS AckByName,
           w.WardName, b.BedNumber, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName
    FROM dbo.IpdWardAlert al
    JOIN dbo.IpdAdmission a ON a.AdmissionId = al.AdmissionId
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
    LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    LEFT JOIN dbo.Users cu ON cu.Id = al.CreatedBy
    LEFT JOIN dbo.Users au ON au.Id = al.AckBy
    WHERE al.CompanyId = @CompanyId AND al.BranchId = @BranchId AND a.IsOpen = 1
      AND (@ward IS NULL OR b.WardId = @ward OR al.WardId = @ward)
      AND (al.AckAt IS NULL OR al.AckAt >= CAST(GETDATE() AS DATE))
    ORDER BY CASE WHEN al.AckAt IS NULL THEN 0 ELSE 1 END, CASE WHEN al.Severity = 'WARNING' THEN 0 ELSE 1 END, al.CreatedAt DESC;
END;
GO

-- ── a nurse marks a ward alert seen ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdWardAlert_Ack @CompanyId INT, @BranchId INT, @UserId INT, @AlertId INT
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.IpdWardAlert SET AckBy = @UserId, AckAt = GETDATE()
    WHERE AlertId = @AlertId AND CompanyId = @CompanyId AND BranchId = @BranchId AND AckAt IS NULL;
    IF @@ROWCOUNT = 0 SELECT CAST(0 AS BIT) AS Success, N'The alert was not found or is already marked seen.' AS Error;
    ELSE SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @AlertId AS AlertId;
END;
GO
