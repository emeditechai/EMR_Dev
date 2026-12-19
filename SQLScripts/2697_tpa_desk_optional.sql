-- ============================================================================================================
-- Migration: 2697_tpa_desk_optional.sql  (2026-12-19)
-- TPA cashless plan: the optional parts, each switched on per branch in Hospital Settings > IPD > TPA / insurance
-- (all OFF by default, so nothing changes until a hospital turns one on):
--   TpaNonPayableCheck   bill lines that match the non-payable list (IRDAI list of items not paid by insurers; edit
--                        IpdTpaNonPayable) are shown on the case with their total, and printed on the interim bill
--   TpaRoomProportionate room rent above the payer's eligibility (TPA master: % of sum insured or fixed cap): the
--                        proportionate deduction estimate on the case
--   TpaApprovalHeads     amount approved per head (bed, doctor, lab ...) from the approval letter, against the bill per head
--   TpaImplants          implant register on the case: name, make, batch, serial, MRP, invoice, sticker
--   TpaDoctorQuery       TPA query to the treating doctor and the doctor's reply on the case; open ones on the desk
--   TpaSentLog           log of every document / e-mail sent to the payer
--   TpaPrints            prints from the case: pre-auth request (Part A style), interim bill, claim summary (Part B
--                        style), patient's estimated share
--   TpaRemittanceUpload  bulk settlement: paste / upload the remittance advice (CSV) to fill the claim amounts
--   Always on (information only): death in hospital (final authorisation first, body release not held for the TPA)
--   and the earlier claim of a re-admission are shown on the case.
-- Error numbers 58370-58399. Needs 2693-2696. Safe to re-run. Applied on Dev_EMR.
-- ============================================================================================================
SET NOCOUNT ON;
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ── 1. switches ────────────────────────────────────────────────────────────────────────────────────────────────
IF COL_LENGTH('dbo.HospitalSettings', 'TpaNonPayableCheck') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD
        TpaNonPayableCheck   BIT NOT NULL CONSTRAINT DF_HospitalSettings_TpaNonPayableCheck DEFAULT (0),
        TpaRoomProportionate BIT NOT NULL CONSTRAINT DF_HospitalSettings_TpaRoomProportionate DEFAULT (0),
        TpaApprovalHeads     BIT NOT NULL CONSTRAINT DF_HospitalSettings_TpaApprovalHeads DEFAULT (0),
        TpaImplants          BIT NOT NULL CONSTRAINT DF_HospitalSettings_TpaImplants DEFAULT (0),
        TpaDoctorQuery       BIT NOT NULL CONSTRAINT DF_HospitalSettings_TpaDoctorQuery DEFAULT (0),
        TpaSentLog           BIT NOT NULL CONSTRAINT DF_HospitalSettings_TpaSentLog DEFAULT (0),
        TpaPrints            BIT NOT NULL CONSTRAINT DF_HospitalSettings_TpaPrints DEFAULT (0),
        TpaRemittanceUpload  BIT NOT NULL CONSTRAINT DF_HospitalSettings_TpaRemittanceUpload DEFAULT (0);
GO
CREATE OR ALTER FUNCTION dbo.fn_Ipd_TpaOptions (@BranchId INT)
RETURNS TABLE
AS RETURN
(
    SELECT CAST(ISNULL(hs.TpaNonPayableCheck, 0) AS BIT) AS NonPayableCheck, CAST(ISNULL(hs.TpaRoomProportionate, 0) AS BIT) AS RoomProportionate,
           CAST(ISNULL(hs.TpaApprovalHeads, 0) AS BIT) AS ApprovalHeads, CAST(ISNULL(hs.TpaImplants, 0) AS BIT) AS Implants,
           CAST(ISNULL(hs.TpaDoctorQuery, 0) AS BIT) AS DoctorQuery, CAST(ISNULL(hs.TpaSentLog, 0) AS BIT) AS SentLog,
           CAST(ISNULL(hs.TpaPrints, 0) AS BIT) AS Prints, CAST(ISNULL(hs.TpaRemittanceUpload, 0) AS BIT) AS RemittanceUpload
    FROM (SELECT 1 AS One) o
    OUTER APPLY (SELECT TOP 1 * FROM dbo.HospitalSettings x WHERE x.BranchID = @BranchId ORDER BY x.Id DESC) hs
);
GO

-- the branch's switches (bulk settlement page, desk)
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_Options @BranchId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT * FROM dbo.fn_Ipd_TpaOptions(@BranchId);
END
GO

-- ── 2. non-payable list (IRDAI: items not payable in hospitalisation), matched on the bill line name ───────────
IF OBJECT_ID('dbo.IpdTpaNonPayable', 'U') IS NULL
CREATE TABLE dbo.IpdTpaNonPayable (
    NonPayableId INT IDENTITY(1,1) CONSTRAINT PK_IpdTpaNonPayable PRIMARY KEY,
    CompanyId    INT NOT NULL,
    Keyword      NVARCHAR(60) NOT NULL,
    IsActive     BIT NOT NULL CONSTRAINT DF_IpdTpaNonPayable_Active DEFAULT (1),
    CONSTRAINT UQ_IpdTpaNonPayable UNIQUE (CompanyId, Keyword)
);
GO
DECLARE @np TABLE (k NVARCHAR(60));
INSERT @np VALUES (N'glove'), (N'admission kit'), (N'toiletr'), (N'attendant'), (N'registration'), (N'documentation'), (N'file charge'),
    (N'telephone'), (N'television'), (N'tv charge'), (N'diaper'), (N'sanitary'), (N'baby food'), (N'comb'), (N'tooth'), (N'soap'),
    (N'slipper'), (N'tissue'), (N'mask'), (N'cap'), (N'shoe cover'), (N'apron'), (N'courier'), (N'certificate'), (N'medical record'),
    (N'laundry'), (N'housekeeping'), (N'ambulance collar'), (N'crepe bandage'), (N'thermometer'), (N'nebuliser kit'), (N'spacer');
INSERT dbo.IpdTpaNonPayable (CompanyId, Keyword)
SELECT c.CompanyId, n.k FROM dbo.CompanyMaster c CROSS JOIN @np n
WHERE c.IsActive = 1 AND NOT EXISTS (SELECT 1 FROM dbo.IpdTpaNonPayable x WHERE x.CompanyId = c.CompanyId);
GO

-- ── 3. approved amount per head, implants ──────────────────────────────────────────────────────────────────────
IF OBJECT_ID('dbo.IpdTpaApprovalHead', 'U') IS NULL
CREATE TABLE dbo.IpdTpaApprovalHead (
    AdmissionId INT NOT NULL CONSTRAINT FK_IpdTpaApprovalHead_Adm REFERENCES dbo.IpdAdmission (AdmissionId),
    Head        VARCHAR(20) NOT NULL,
    Amount      DECIMAL(18,2) NOT NULL,
    ModifiedBy INT NULL, ModifiedDate DATETIME NOT NULL CONSTRAINT DF_IpdTpaApprovalHead_Mod DEFAULT (GETDATE()),
    CONSTRAINT PK_IpdTpaApprovalHead PRIMARY KEY (AdmissionId, Head),
    CONSTRAINT CK_IpdTpaApprovalHead_Amt CHECK (Amount >= 0)
);
GO
IF OBJECT_ID('dbo.IpdTpaImplant', 'U') IS NULL
CREATE TABLE dbo.IpdTpaImplant (
    ImplantId   INT IDENTITY(1,1) CONSTRAINT PK_IpdTpaImplant PRIMARY KEY,
    AdmissionId INT NOT NULL CONSTRAINT FK_IpdTpaImplant_Adm REFERENCES dbo.IpdAdmission (AdmissionId),
    Name        NVARCHAR(150) NOT NULL,
    Make        NVARCHAR(100) NULL,
    BatchNo     NVARCHAR(60) NULL,
    SerialNo    NVARCHAR(60) NULL,
    Mrp         DECIMAL(18,2) NULL,
    InvoiceNo   NVARCHAR(60) NULL,
    StickerKept BIT NOT NULL CONSTRAINT DF_IpdTpaImplant_Sticker DEFAULT (0),
    IsActive    BIT NOT NULL CONSTRAINT DF_IpdTpaImplant_Active DEFAULT (1),
    CreatedBy INT NULL, CreatedDate DATETIME NOT NULL CONSTRAINT DF_IpdTpaImplant_Created DEFAULT (GETDATE())
);
GO

-- ── 4. case log: doctor query / reply, documents sent ──────────────────────────────────────────────────────────
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_IpdTpaCaseLog_Kind' AND definition NOT LIKE '%DOCTOR_QUERY%')
    ALTER TABLE dbo.IpdTpaCaseLog DROP CONSTRAINT CK_IpdTpaCaseLog_Kind;
GO
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_IpdTpaCaseLog_Kind')
    ALTER TABLE dbo.IpdTpaCaseLog ADD CONSTRAINT CK_IpdTpaCaseLog_Kind CHECK (Kind IN ('NOTE', 'HANDOVER', 'INVESTIGATION', 'COUNSELLING', 'GRIEVANCE', 'REDFLAG_OVERRIDE',
        'INTIMATION', 'ELIGIBILITY', 'CONSENT', 'CODES', 'CONVERT_CASH', 'OWNER', 'DOCTOR_QUERY', 'DOCTOR_REPLY', 'SENT'));
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_LogAdd
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @Kind VARCHAR(20), @EventAt DATETIME = NULL, @Remarks NVARCHAR(1000) = NULL, @Extra NVARCHAR(400) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE();
    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId)
            THROW 58320, 'The admission was not found in this branch.', 1;
        SET @Kind = UPPER(LTRIM(RTRIM(@Kind))); SET @Remarks = NULLIF(LTRIM(RTRIM(@Remarks)), N''); SET @Extra = NULLIF(LTRIM(RTRIM(@Extra)), N'');
        IF @Kind NOT IN ('NOTE', 'HANDOVER', 'INVESTIGATION', 'COUNSELLING', 'GRIEVANCE', 'DOCTOR_QUERY', 'DOCTOR_REPLY', 'SENT') THROW 58321, 'Unknown entry type.', 1;
        -- 2697: the optional kinds only when switched on
        IF @Kind IN ('DOCTOR_QUERY', 'DOCTOR_REPLY') AND NOT EXISTS (SELECT 1 FROM dbo.fn_Ipd_TpaOptions(@BranchId) WHERE DoctorQuery = 1)
            THROW 58370, 'Doctor queries are switched off (Hospital Settings > IPD > TPA).', 1;
        IF @Kind = 'SENT' AND NOT EXISTS (SELECT 1 FROM dbo.fn_Ipd_TpaOptions(@BranchId) WHERE SentLog = 1)
            THROW 58371, 'The sent-documents log is switched off (Hospital Settings > IPD > TPA).', 1;
        IF @Remarks IS NULL THROW 58322, 'Enter the details.', 1;
        IF @Kind IN ('INVESTIGATION', 'GRIEVANCE', 'DOCTOR_QUERY', 'SENT') AND @Extra IS NULL
            THROW 58323, 'Enter the second field (investigator / grievance level / doctor / sent to and how).', 1;
        SET @EventAt = ISNULL(@EventAt, @now);
        IF @EventAt > DATEADD(MINUTE, 5, @now) THROW 58324, 'The time cannot be in the future.', 1;
        INSERT dbo.IpdTpaCaseLog (AdmissionId, Kind, EventAt, Remarks, Extra, CreatedBy) VALUES (@AdmissionId, @Kind, @EventAt, @Remarks, @Extra, @UserId);
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, CAST(SCOPE_IDENTITY() AS INT) AS LogId;
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO

-- ── 5. the optional data of a case ─────────────────────────────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_Extras @CompanyId INT, @AdmissionId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE(), @branch INT, @bill INT, @tpa INT, @si DECIMAL(18,2), @readmitOf INT;
    SELECT @branch = a.BranchId, @bill = b.BillId, @tpa = py.InsuranceTpaId, @si = c.SumInsured, @readmitOf = a.ReadmitOfAdmissionId
    FROM dbo.IpdAdmission a
    LEFT JOIN dbo.IpdBill b ON b.BillId = a.BillId AND b.Status = 'FINAL'
    LEFT JOIN dbo.IpdAdmissionPayer py ON py.AdmissionId = a.AdmissionId AND py.Seq = 1 AND py.PayerType = 'INSURANCE'
    LEFT JOIN dbo.IpdTpaCase c ON c.AdmissionId = a.AdmissionId
    WHERE a.AdmissionId = @AdmissionId AND a.CompanyId = @CompanyId;
    IF @branch IS NULL RETURN;

    -- bill lines: the final bill, or the running bill now
    DECLARE @L TABLE (Head VARCHAR(20), ItemName NVARCHAR(250), Qty DECIMAL(18,3), Net DECIMAL(18,2), DayNo INT);
    IF @bill IS NOT NULL INSERT @L SELECT Head, ItemName, Qty, Net, DayNo FROM dbo.IpdBillLine WHERE BillId = @bill;
    ELSE INSERT @L SELECT Head, ItemName, Qty, Net, DayNo FROM dbo.fn_Ipd_BillLines(@AdmissionId, @now) WHERE ISNULL(Status, '') <> 'CANCELLED';

    -- 1 switches + always-on information (death, earlier claim of a re-admission)
    SELECT o.*,
           d.DeathAt, d.BodyHandedAt,
           ra.IpNo AS ReadmitOfIpNo, rc.ClaimNo AS ReadmitOfClaimNo, rc.Status AS ReadmitOfClaimStatus,
           m.RoomRentRule, m.RoomRentPctSI, m.RoomRentCapAmount
    FROM dbo.fn_Ipd_TpaOptions(@branch) o
    OUTER APPLY (SELECT TOP 1 DeathAt, BodyHandedAt FROM dbo.IpdDeathRecord WHERE AdmissionId = @AdmissionId AND IsActive = 1) d
    LEFT JOIN dbo.IpdAdmission ra ON ra.AdmissionId = @readmitOf
    OUTER APPLY (SELECT TOP 1 ClaimNo, Status FROM dbo.IpdClaim WHERE AdmissionId = @readmitOf AND IsLive = 1 ORDER BY ClaimId DESC) rc
    LEFT JOIN dbo.InsuranceTPAMaster m ON m.InsuranceTPA_ID = @tpa;
    -- 2 non-payable lines
    SELECT l.Head, l.ItemName, l.Qty, l.Net, k.Keyword
    FROM @L l CROSS APPLY (SELECT TOP 1 n.Keyword FROM dbo.IpdTpaNonPayable n WHERE n.CompanyId = @CompanyId AND n.IsActive = 1 AND l.ItemName LIKE N'%' + n.Keyword + N'%') k
    WHERE l.Net > 0 AND EXISTS (SELECT 1 FROM dbo.fn_Ipd_TpaOptions(@branch) WHERE NonPayableCheck = 1);
    -- 3 approved per head against the bill per head
    SELECT h.Head, SUM(h.Approved) AS Approved, SUM(h.Billed) AS Billed
    FROM (SELECT Head, Amount AS Approved, CAST(0 AS DECIMAL(18,2)) AS Billed FROM dbo.IpdTpaApprovalHead WHERE AdmissionId = @AdmissionId
          UNION ALL SELECT Head, 0, Net FROM @L) h
    GROUP BY h.Head ORDER BY h.Head;
    -- 4 implants
    SELECT ImplantId, Name, Make, BatchNo, SerialNo, Mrp, InvoiceNo, StickerKept, CreatedDate FROM dbo.IpdTpaImplant WHERE AdmissionId = @AdmissionId AND IsActive = 1 ORDER BY ImplantId;
    -- 5 room rent: eligibility per day vs charged per day; proportionate deduction estimate on the associated heads
    --   (IRDAI: proportionate deduction does not apply to medicines, implants and package rates)
    DECLARE @days INT = (SELECT COUNT(*) FROM @L WHERE Head = 'BED'), @bed DECIMAL(18,2) = (SELECT ISNULL(SUM(Net), 0) FROM @L WHERE Head = 'BED');
    DECLARE @elig DECIMAL(18,2) = (SELECT CASE m.RoomRentRule WHEN 'PCT_SI' THEN CAST(@si * m.RoomRentPctSI / 100.0 AS DECIMAL(18,2)) WHEN 'FIXED' THEN m.RoomRentCapAmount END
                                   FROM dbo.InsuranceTPAMaster m WHERE m.InsuranceTPA_ID = @tpa);
    DECLARE @assoc DECIMAL(18,2) = (SELECT ISNULL(SUM(Net), 0) FROM @L WHERE Head IN ('DOCTOR', 'SERVICE', 'LAB', 'OT', 'PROCEDURE', 'NURSING'));
    SELECT @days AS BedDays, @bed AS BedCharged, CAST(CASE WHEN @days > 0 THEN @bed / @days END AS DECIMAL(18,2)) AS PerDay, @elig AS EligiblePerDay, @assoc AS Associated,
           CAST(CASE WHEN @elig > 0 AND @days > 0 AND @bed / @days > @elig THEN @elig / (@bed / @days) END AS DECIMAL(9,4)) AS Ratio,
           CAST(CASE WHEN @elig > 0 AND @days > 0 AND @bed / @days > @elig
                     THEN (@bed - @elig * @days) + @assoc * (1 - @elig / (@bed / @days)) ELSE 0 END AS DECIMAL(18,2)) AS Deduction
    WHERE EXISTS (SELECT 1 FROM dbo.fn_Ipd_TpaOptions(@branch) WHERE RoomProportionate = 1);
END
GO

-- ── 6. saves ───────────────────────────────────────────────────────────────────────────────────────────────────
-- @Heads JSON: [{"Head":"BED","Amount":20000}, ...] - replaces the list
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_HeadsSave @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @Heads NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT;
    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId) THROW 58372, 'The admission was not found in this branch.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.fn_Ipd_TpaOptions(@BranchId) WHERE ApprovalHeads = 1) THROW 58373, 'Approval per head is switched off (Hospital Settings > IPD > TPA).', 1;
        IF ISJSON(@Heads) <> 1 THROW 58374, 'The heads are not valid.', 1;
        DECLARE @H TABLE (Head VARCHAR(20), Amount DECIMAL(18,2));
        INSERT @H SELECT UPPER(LTRIM(RTRIM(Head))), Amount FROM OPENJSON(@Heads) WITH (Head VARCHAR(20), Amount DECIMAL(18,2)) WHERE NULLIF(LTRIM(RTRIM(Head)), '') IS NOT NULL AND Amount IS NOT NULL;
        IF EXISTS (SELECT 1 FROM @H WHERE Amount < 0) THROW 58375, 'An amount cannot be negative.', 1;
        IF EXISTS (SELECT Head FROM @H GROUP BY Head HAVING COUNT(*) > 1) THROW 58376, 'A head is listed twice.', 1;
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN tpa_sp;
        DELETE dbo.IpdTpaApprovalHead WHERE AdmissionId = @AdmissionId;
        INSERT dbo.IpdTpaApprovalHead (AdmissionId, Head, Amount, ModifiedBy) SELECT @AdmissionId, Head, Amount, @UserId FROM @H WHERE Amount > 0;
        INSERT dbo.IpdTpaCaseLog (AdmissionId, Kind, EventAt, Remarks, CreatedBy)
        VALUES (@AdmissionId, 'NOTE', GETDATE(), LEFT(N'Approved per head: ' + ISNULL((SELECT STRING_AGG(CONCAT(Head, N' ', CAST(Amount AS NVARCHAR(30))), N', ') FROM @H WHERE Amount > 0), N'cleared'), 1000), @UserId);
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN tpa_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO
-- implant add (@ImplantId NULL) or remove (@Remove = 1)
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdTpa_ImplantSave
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @ImplantId INT = NULL, @Remove BIT = 0,
    @Name NVARCHAR(150) = NULL, @Make NVARCHAR(100) = NULL, @BatchNo NVARCHAR(60) = NULL, @SerialNo NVARCHAR(60) = NULL, @Mrp DECIMAL(18,2) = NULL,
    @InvoiceNo NVARCHAR(60) = NULL, @StickerKept BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId) THROW 58377, 'The admission was not found in this branch.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.fn_Ipd_TpaOptions(@BranchId) WHERE Implants = 1) THROW 58378, 'The implant register is switched off (Hospital Settings > IPD > TPA).', 1;
        IF @Remove = 1
        BEGIN
            UPDATE dbo.IpdTpaImplant SET IsActive = 0 WHERE ImplantId = @ImplantId AND AdmissionId = @AdmissionId;
            IF @@ROWCOUNT = 0 THROW 58379, 'The implant was not found.', 1;
        END
        ELSE
        BEGIN
            SET @Name = NULLIF(LTRIM(RTRIM(@Name)), N'');
            IF @Name IS NULL THROW 58380, 'Enter the implant name.', 1;
            IF NULLIF(LTRIM(RTRIM(@BatchNo)), N'') IS NULL AND NULLIF(LTRIM(RTRIM(@SerialNo)), N'') IS NULL THROW 58381, 'Enter the batch or serial number (from the sticker).', 1;
            IF ISNULL(@Mrp, 0) < 0 THROW 58382, 'The MRP is not valid.', 1;
            INSERT dbo.IpdTpaImplant (AdmissionId, Name, Make, BatchNo, SerialNo, Mrp, InvoiceNo, StickerKept, CreatedBy)
            VALUES (@AdmissionId, @Name, NULLIF(LTRIM(RTRIM(@Make)), N''), NULLIF(LTRIM(RTRIM(@BatchNo)), N''), NULLIF(LTRIM(RTRIM(@SerialNo)), N''), @Mrp,
                    NULLIF(LTRIM(RTRIM(@InvoiceNo)), N''), ISNULL(@StickerKept, 0), @UserId);
        END
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error;
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END
GO

-- ── 7. pages: the new posts on the Insurance Desk (control CASE) ───────────────────────────────────────────────
DECLARE @page INT = (SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.TPADESK' AND CompanyId = 1), @ctl INT, @view INT, @a NVARCHAR(60);
IF @page IS NULL THROW 58390, 'Page IPD.TPADESK is missing (SQLScripts/2696).', 1;
SELECT @ctl = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'CASE';
SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
DECLARE p CURSOR LOCAL FAST_FORWARD FOR SELECT value FROM STRING_SPLIT(N'HeadsSave,ImplantSave', ',');
OPEN p; FETCH NEXT FROM p INTO @a;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'POST', @Controller = N'IpdTpaDesk', @Action = @a, @Source = 'SEED';
    FETCH NEXT FROM p INTO @a;
END
CLOSE p; DEALLOCATE p;
DECLARE g CURSOR LOCAL FAST_FORWARD FOR SELECT value FROM STRING_SPLIT(N'ExtrasData,Print', ',');
OPEN g; FETCH NEXT FROM g INTO @a;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdTpaDesk', @Action = @a, @Source = 'SEED';
    FETCH NEXT FROM g INTO @a;
END
CLOSE g; DEALLOCATE g;
GO
PRINT 'Script 2697 applied: TPA desk optional parts.';
GO
