-- 2630 Ward Master: visiting hours, and visiting cards of IPD patients (2026-12-10).
-- Ward Master (Create / Edit / Details) sets the visiting hours of a ward: time slots (name, from, to, days of the week), how many
-- visitors may be with the patient at a time, how many visiting cards a patient gets and the rules printed on the card.
-- An IPD patient gets numbered visiting cards (IP no + -V1, -V2 …), each optionally for a person (an attendant of the admission or
-- typed). The card prints the visiting hours of the patient's CURRENT ward, so a reprint after a ward transfer shows the new hours.
-- Cards are issued automatically right after the admission (one per attendant, primary first, up to the ward's limit; one
-- unnamed card when there is no attendant) and from IPD Patient > Print > Visiting cards (control VISIT_CARD), where a card can be
-- cancelled (lost / returned) and another issued in its place.
--   WardVisitingPolicy, WardVisitingHour, IpdVisitorCard
--   usp_Api_WardVisiting_Get / _Save
--   usp_Api_IpdVisitorCard_List / _Issue / _Auto / _Cancel
-- Errors 59930-59949. Applied on Dev_EMR.
SET NOCOUNT ON;
GO

-- ── the visiting rules of a ward ──
IF OBJECT_ID('dbo.WardVisitingPolicy', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.WardVisitingPolicy
    (
        WardId          INT            NOT NULL CONSTRAINT PK_WardVisitingPolicy PRIMARY KEY
                                                CONSTRAINT FK_WardVisitingPolicy_Ward REFERENCES dbo.WardMaster (WardId),
        VisitorsAtATime TINYINT        NULL,          -- visitors with the patient at a time; NULL = not limited
        CardsPerPatient TINYINT        NOT NULL CONSTRAINT DF_WardVisitingPolicy_Cards DEFAULT (2),
        Rules           NVARCHAR(1000) NULL,          -- printed on the card (one rule a line)
        ModifiedBy      INT            NULL,
        ModifiedAt      DATETIME       NOT NULL CONSTRAINT DF_WardVisitingPolicy_ModifiedAt DEFAULT (GETDATE()),
        CONSTRAINT CK_WardVisitingPolicy_Cards CHECK (CardsPerPatient BETWEEN 0 AND 10),
        CONSTRAINT CK_WardVisitingPolicy_AtATime CHECK (VisitorsAtATime IS NULL OR VisitorsAtATime BETWEEN 1 AND 20)
    );
END
GO

-- ── the visiting time slots of a ward ──
IF OBJECT_ID('dbo.WardVisitingHour', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.WardVisitingHour
    (
        SlotId     INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_WardVisitingHour PRIMARY KEY,
        WardId     INT          NOT NULL CONSTRAINT FK_WardVisitingHour_Ward REFERENCES dbo.WardMaster (WardId),
        SlotName   NVARCHAR(40) NOT NULL,              -- Morning / Evening …
        FromTime   TIME(0)      NOT NULL,
        ToTime     TIME(0)      NOT NULL,
        Days       VARCHAR(30)  NULL,                  -- MON,TUE,WED,THU,FRI,SAT,SUN; NULL = every day
        SortOrder  INT          NOT NULL CONSTRAINT DF_WardVisitingHour_Sort DEFAULT (0),
        CreatedBy  INT          NULL,
        CreatedAt  DATETIME     NOT NULL CONSTRAINT DF_WardVisitingHour_CreatedAt DEFAULT (GETDATE()),
        CONSTRAINT CK_WardVisitingHour_Time CHECK (FromTime < ToTime)
    );
    CREATE INDEX IX_WardVisitingHour_Ward ON dbo.WardVisitingHour (WardId, SortOrder);
END
GO

-- ── the visiting cards of an admission ──
IF OBJECT_ID('dbo.IpdVisitorCard', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.IpdVisitorCard
    (
        CardId       INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_IpdVisitorCard PRIMARY KEY,
        AdmissionId  INT           NOT NULL CONSTRAINT FK_IpdVisitorCard_Admission REFERENCES dbo.IpdAdmission (AdmissionId),
        Seq          INT           NOT NULL,           -- 1, 2 … within the admission (a cancelled card keeps its number)
        CardNo       NVARCHAR(40)  NOT NULL,           -- IP no + -V + Seq
        HolderName   NVARCHAR(150) NULL,               -- the person the card is for (optional)
        Relation     NVARCHAR(50)  NULL,
        Phone        NVARCHAR(20)  NULL,
        Status       VARCHAR(10)   NOT NULL CONSTRAINT DF_IpdVisitorCard_Status DEFAULT ('ACTIVE'),   -- ACTIVE / CANCELLED
        IssuedBy     INT           NOT NULL,
        IssuedAt     DATETIME      NOT NULL CONSTRAINT DF_IpdVisitorCard_IssuedAt DEFAULT (GETDATE()),
        CancelledBy  INT           NULL,
        CancelledAt  DATETIME      NULL,
        CancelReason NVARCHAR(200) NULL,
        CONSTRAINT CK_IpdVisitorCard_Status CHECK (Status IN ('ACTIVE', 'CANCELLED')),
        CONSTRAINT UX_IpdVisitorCard_Seq UNIQUE (AdmissionId, Seq)
    );
END
GO

-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
--  Ward Master: visiting hours
-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
-- 1 the policy (one row, defaults when not set), 2 the slots
CREATE OR ALTER PROCEDURE dbo.usp_Api_WardVisiting_Get @CompanyId INT, @BranchId INT, @WardId INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.WardMaster WHERE WardId = @WardId AND CompanyId = @CompanyId) RETURN;
    SELECT w.WardId, w.WardName, p.VisitorsAtATime, ISNULL(p.CardsPerPatient, 2) AS CardsPerPatient, p.Rules, p.ModifiedAt,
           CAST(CASE WHEN p.WardId IS NULL THEN 0 ELSE 1 END AS BIT) AS IsSet
    FROM dbo.WardMaster w LEFT JOIN dbo.WardVisitingPolicy p ON p.WardId = w.WardId
    WHERE w.WardId = @WardId;
    SELECT SlotId, SlotName, CONVERT(CHAR(5), FromTime, 108) AS FromTime, CONVERT(CHAR(5), ToTime, 108) AS ToTime, Days, SortOrder
    FROM dbo.WardVisitingHour WHERE WardId = @WardId ORDER BY SortOrder, FromTime;
END;
GO

-- saves the policy and replaces the slots; @Slots = [{ "name": "Morning", "from": "10:00", "to": "11:00", "days": "MON,TUE" | null }]
CREATE OR ALTER PROCEDURE dbo.usp_Api_WardVisiting_Save
    @CompanyId INT, @BranchId INT, @UserId INT, @WardId INT,
    @VisitorsAtATime INT = NULL, @CardsPerPatient INT = 2, @Rules NVARCHAR(1000) = NULL, @Slots NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @sp BIT = 0, @msg NVARCHAR(600);
    BEGIN TRY
        IF NOT EXISTS (SELECT 1 FROM dbo.WardMaster WHERE WardId = @WardId AND CompanyId = @CompanyId) THROW 59930, 'The ward was not found.', 1;
        IF @VisitorsAtATime IS NOT NULL AND @VisitorsAtATime NOT BETWEEN 1 AND 20 THROW 59931, 'Visitors at a time must be 1 to 20 (leave it empty for no limit).', 1;
        SET @CardsPerPatient = ISNULL(@CardsPerPatient, 2);
        IF @CardsPerPatient NOT BETWEEN 0 AND 10 THROW 59932, 'Visiting cards per patient must be 0 to 10.', 1;
        SET @Rules = NULLIF(LTRIM(RTRIM(@Rules)), N'');

        CREATE TABLE #s (n INT IDENTITY(1,1), SlotName NVARCHAR(100), FromTxt NVARCHAR(10), ToTxt NVARCHAR(10), FromTime TIME(0), ToTime TIME(0), Days VARCHAR(60));
        IF NULLIF(LTRIM(RTRIM(@Slots)), N'') IS NOT NULL
        BEGIN
            IF ISJSON(@Slots) = 0 THROW 59933, 'The visiting hours could not be read.', 1;
            INSERT #s (SlotName, FromTxt, ToTxt, Days)
            SELECT NULLIF(LTRIM(RTRIM(j.name)), N''), NULLIF(LTRIM(RTRIM(j.[from])), N''), NULLIF(LTRIM(RTRIM(j.[to])), N''), NULLIF(UPPER(REPLACE(j.days, ' ', '')), '')
            FROM OPENJSON(@Slots) WITH (name NVARCHAR(100), [from] NVARCHAR(10), [to] NVARCHAR(10), days VARCHAR(60)) j;
        END
        IF (SELECT COUNT(*) FROM #s) > 8 THROW 59934, 'At most 8 visiting slots a ward.', 1;
        UPDATE #s SET FromTime = TRY_CONVERT(TIME(0), FromTxt), ToTime = TRY_CONVERT(TIME(0), ToTxt);
        SELECT TOP (1) @msg = CONCAT(N'Visiting slot ', n, N': ',
               CASE WHEN SlotName IS NULL THEN N'enter its name (e.g. Morning).'
                    WHEN LEN(SlotName) > 40 THEN N'the name can be at most 40 characters.'
                    WHEN FromTime IS NULL OR ToTime IS NULL THEN N'enter the from and to time.'
                    WHEN FromTime >= ToTime THEN N'the to time must be after the from time.'
                    ELSE N'choose valid days.' END)
        FROM #s
        WHERE SlotName IS NULL OR LEN(SlotName) > 40 OR FromTime IS NULL OR ToTime IS NULL OR FromTime >= ToTime
           OR EXISTS (SELECT 1 FROM STRING_SPLIT(ISNULL(Days, 'MON'), ',') d WHERE d.value NOT IN ('MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'))
        ORDER BY n;
        IF @msg IS NOT NULL THROW 59935, @msg, 1;
        -- an "every day" slot is all seven days; all seven days are stored as every day
        UPDATE #s SET Days = NULL
        WHERE Days IS NOT NULL AND (SELECT COUNT(DISTINCT d.value) FROM STRING_SPLIT(Days, ',') d) = 7;
        UPDATE s SET Days = x.Days
        FROM #s s CROSS APPLY (SELECT STRING_AGG(v.d, ',') WITHIN GROUP (ORDER BY v.o) AS Days
                               FROM (VALUES ('MON', 1), ('TUE', 2), ('WED', 3), ('THU', 4), ('FRI', 5), ('SAT', 6), ('SUN', 7)) v (d, o)
                               WHERE v.d IN (SELECT value FROM STRING_SPLIT(s.Days, ','))) x
        WHERE s.Days IS NOT NULL;
        -- two slots on the same day may not overlap
        SELECT TOP (1) @msg = CONCAT(N'The visiting slots "', a.SlotName, N'" and "', b.SlotName, N'" overlap on the same day.')
        FROM #s a JOIN #s b ON b.n > a.n AND a.FromTime < b.ToTime AND b.FromTime < a.ToTime
        WHERE a.Days IS NULL OR b.Days IS NULL
           OR EXISTS (SELECT 1 FROM STRING_SPLIT(a.Days, ',') x JOIN STRING_SPLIT(b.Days, ',') y ON y.value = x.value)
        ORDER BY a.n, b.n;
        IF @msg IS NOT NULL THROW 59936, @msg, 1;

        IF @tc = 0 BEGIN TRAN ELSE BEGIN SAVE TRAN ward_visit; SET @sp = 1; END
        MERGE dbo.WardVisitingPolicy AS t
        USING (SELECT @WardId AS WardId) AS s ON t.WardId = s.WardId
        WHEN MATCHED THEN UPDATE SET VisitorsAtATime = @VisitorsAtATime, CardsPerPatient = @CardsPerPatient, Rules = @Rules, ModifiedBy = @UserId, ModifiedAt = GETDATE()
        WHEN NOT MATCHED THEN INSERT (WardId, VisitorsAtATime, CardsPerPatient, Rules, ModifiedBy) VALUES (@WardId, @VisitorsAtATime, @CardsPerPatient, @Rules, @UserId);
        DELETE dbo.WardVisitingHour WHERE WardId = @WardId;
        INSERT dbo.WardVisitingHour (WardId, SlotName, FromTime, ToTime, Days, SortOrder, CreatedBy)
        SELECT @WardId, SlotName, FromTime, ToTime, Days, ROW_NUMBER() OVER (ORDER BY FromTime, n), @UserId FROM #s;
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @WardId AS WardId, (SELECT COUNT(*) FROM #s) AS Slots;
    END TRY
    BEGIN CATCH
        IF @tc = 0 AND @@TRANCOUNT > 0 ROLLBACK;
        ELSE IF @tc > 0 AND @sp = 1 AND XACT_STATE() = 1 ROLLBACK TRAN ward_visit;
        SELECT CAST(0 AS BIT) AS Success, CAST(ERROR_MESSAGE() AS NVARCHAR(600)) AS Error;
    END CATCH
END;
GO

-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
--  IPD visiting cards
-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
-- 1 the admission with its current ward's visiting rules, 2 the cards, 3 the current ward's slots, 4 the attendants (card holders)
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdVisitorCard_List @CompanyId INT, @BranchId INT, @AdmissionId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ward INT;
    SELECT @ward = b.WardId FROM dbo.IpdAdmission a LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
    WHERE a.AdmissionId = @AdmissionId AND a.CompanyId = @CompanyId AND a.BranchId = @BranchId;
    IF @@ROWCOUNT = 0 RETURN;
    SELECT a.AdmissionId, a.IpNo, a.Status, a.IsOpen, a.AdmissionAt, p.PatientCode,
           LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName,
           w.WardId, w.WardName, b.BedNumber, d.FullName AS ConsultantName,
           vp.VisitorsAtATime, ISNULL(vp.CardsPerPatient, 2) AS CardsPerPatient, vp.Rules,
           (SELECT COUNT(*) FROM dbo.IpdVisitorCard c WHERE c.AdmissionId = a.AdmissionId AND c.Status = 'ACTIVE') AS ActiveCards
    FROM dbo.IpdAdmission a
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
    LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    LEFT JOIN dbo.WardVisitingPolicy vp ON vp.WardId = w.WardId
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = a.ConsultantDoctorId
    WHERE a.AdmissionId = @AdmissionId;
    SELECT c.CardId, c.Seq, c.CardNo, c.HolderName, c.Relation, c.Phone, c.Status, c.IssuedAt, iu.FullName AS IssuedByName,
           c.CancelledAt, cu.FullName AS CancelledByName, c.CancelReason
    FROM dbo.IpdVisitorCard c
    LEFT JOIN dbo.Users iu ON iu.Id = c.IssuedBy
    LEFT JOIN dbo.Users cu ON cu.Id = c.CancelledBy
    WHERE c.AdmissionId = @AdmissionId
    ORDER BY CASE WHEN c.Status = 'ACTIVE' THEN 0 ELSE 1 END, c.Seq;
    SELECT SlotId, SlotName, CONVERT(CHAR(5), FromTime, 108) AS FromTime, CONVERT(CHAR(5), ToTime, 108) AS ToTime, Days
    FROM dbo.WardVisitingHour WHERE WardId = @ward ORDER BY SortOrder, FromTime;
    SELECT AttendantId, Name, Relation, Phone, IsPrimary FROM dbo.IpdAttendant WHERE AdmissionId = @AdmissionId ORDER BY IsPrimary DESC, AttendantId;
END;
GO

-- issues one card (up to the ward's cards per patient)
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdVisitorCard_Issue
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @HolderName NVARCHAR(150) = NULL, @Relation NVARCHAR(50) = NULL, @Phone NVARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @sp BIT = 0, @msg NVARCHAR(600), @ip NVARCHAR(30), @open BIT, @limit INT, @seq INT, @id INT;
    BEGIN TRY
        SELECT @ip = a.IpNo, @open = a.IsOpen, @limit = ISNULL(vp.CardsPerPatient, 2)
        FROM dbo.IpdAdmission a LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId LEFT JOIN dbo.WardVisitingPolicy vp ON vp.WardId = b.WardId
        WHERE a.AdmissionId = @AdmissionId AND a.CompanyId = @CompanyId AND a.BranchId = @BranchId;
        IF @ip IS NULL THROW 59940, 'The admission was not found.', 1;
        IF ISNULL(@open, 0) = 0 THROW 59941, 'The patient is not in the hospital: no visiting card can be issued.', 1;
        SELECT @HolderName = NULLIF(LTRIM(RTRIM(@HolderName)), N''), @Relation = NULLIF(LTRIM(RTRIM(@Relation)), N''), @Phone = NULLIF(LTRIM(RTRIM(@Phone)), N'');
        IF LEN(@HolderName) > 150 OR LEN(@Relation) > 50 OR LEN(@Phone) > 20 THROW 59942, 'The name, relation or phone is too long.', 1;
        IF @tc = 0 BEGIN TRAN ELSE BEGIN SAVE TRAN ipd_vcard; SET @sp = 1; END
        IF (SELECT COUNT(*) FROM dbo.IpdVisitorCard WITH (UPDLOCK, HOLDLOCK) WHERE AdmissionId = @AdmissionId AND Status = 'ACTIVE') >= @limit
        BEGIN
            SET @msg = CONCAT(N'The ward allows ', @limit, N' visiting card(s) per patient and they are issued: cancel a lost or returned card first.');
            THROW 59943, @msg, 1;
        END
        SET @seq = ISNULL((SELECT MAX(Seq) FROM dbo.IpdVisitorCard WITH (UPDLOCK, HOLDLOCK) WHERE AdmissionId = @AdmissionId), 0) + 1;
        INSERT dbo.IpdVisitorCard (AdmissionId, Seq, CardNo, HolderName, Relation, Phone, IssuedBy)
        VALUES (@AdmissionId, @seq, CONCAT(@ip, N'-V', @seq), @HolderName, @Relation, @Phone, @UserId);
        SET @id = SCOPE_IDENTITY();
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @id AS CardId, CONCAT(@ip, N'-V', @seq) AS CardNo;
    END TRY
    BEGIN CATCH
        IF @tc = 0 AND @@TRANCOUNT > 0 ROLLBACK;
        ELSE IF @tc > 0 AND @sp = 1 AND XACT_STATE() = 1 ROLLBACK TRAN ipd_vcard;
        SELECT CAST(0 AS BIT) AS Success, CAST(ERROR_MESSAGE() AS NVARCHAR(600)) AS Error;
    END CATCH
END;
GO

-- right after the admission: when the admission has no card yet, one card per attendant (primary first) up to the ward's cards per
-- patient, or one unnamed card when there is no attendant; nothing when the ward gives no cards (0)
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdVisitorCard_Auto @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @sp BIT = 0, @ip NVARCHAR(30), @open BIT, @limit INT, @n INT = 0;
    BEGIN TRY
        SELECT @ip = a.IpNo, @open = a.IsOpen, @limit = ISNULL(vp.CardsPerPatient, 2)
        FROM dbo.IpdAdmission a LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId LEFT JOIN dbo.WardVisitingPolicy vp ON vp.WardId = b.WardId
        WHERE a.AdmissionId = @AdmissionId AND a.CompanyId = @CompanyId AND a.BranchId = @BranchId;
        IF @ip IS NULL THROW 59940, 'The admission was not found.', 1;
        IF ISNULL(@open, 0) = 1 AND @limit > 0
        BEGIN
            IF @tc = 0 BEGIN TRAN ELSE BEGIN SAVE TRAN ipd_vcard_auto; SET @sp = 1; END
            IF NOT EXISTS (SELECT 1 FROM dbo.IpdVisitorCard WITH (UPDLOCK, HOLDLOCK) WHERE AdmissionId = @AdmissionId)
            BEGIN
                INSERT dbo.IpdVisitorCard (AdmissionId, Seq, CardNo, HolderName, Relation, Phone, IssuedBy)
                SELECT @AdmissionId, x.rn, CONCAT(@ip, N'-V', x.rn), x.Name, x.Relation, x.Phone, @UserId
                FROM (SELECT TOP (@limit) ROW_NUMBER() OVER (ORDER BY t.IsPrimary DESC, t.AttendantId) AS rn,
                             LEFT(t.Name, 150) AS Name, LEFT(t.Relation, 50) AS Relation, LEFT(t.Phone, 20) AS Phone
                      FROM dbo.IpdAttendant t WHERE t.AdmissionId = @AdmissionId AND NULLIF(LTRIM(RTRIM(t.Name)), N'') IS NOT NULL
                      ORDER BY t.IsPrimary DESC, t.AttendantId) x;
                SET @n = @@ROWCOUNT;
                IF @n = 0
                BEGIN
                    INSERT dbo.IpdVisitorCard (AdmissionId, Seq, CardNo, IssuedBy) VALUES (@AdmissionId, 1, CONCAT(@ip, N'-V1'), @UserId);
                    SET @n = 1;
                END
            END
            IF @tc = 0 COMMIT;
        END
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @n AS Issued,
               (SELECT COUNT(*) FROM dbo.IpdVisitorCard WHERE AdmissionId = @AdmissionId AND Status = 'ACTIVE') AS ActiveCards;
    END TRY
    BEGIN CATCH
        IF @tc = 0 AND @@TRANCOUNT > 0 ROLLBACK;
        ELSE IF @tc > 0 AND @sp = 1 AND XACT_STATE() = 1 ROLLBACK TRAN ipd_vcard_auto;
        SELECT CAST(0 AS BIT) AS Success, CAST(ERROR_MESSAGE() AS NVARCHAR(600)) AS Error;
    END CATCH
END;
GO

-- a lost / returned card is cancelled (its number is not used again)
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdVisitorCard_Cancel @CompanyId INT, @BranchId INT, @UserId INT, @CardId INT, @Reason NVARCHAR(200) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
    IF @Reason IS NULL BEGIN SELECT CAST(0 AS BIT) AS Success, N'Enter the reason (e.g. lost, returned).' AS Error; RETURN; END
    UPDATE c SET Status = 'CANCELLED', CancelledBy = @UserId, CancelledAt = GETDATE(), CancelReason = LEFT(@Reason, 200)
    FROM dbo.IpdVisitorCard c JOIN dbo.IpdAdmission a ON a.AdmissionId = c.AdmissionId
    WHERE c.CardId = @CardId AND c.Status = 'ACTIVE' AND a.CompanyId = @CompanyId AND a.BranchId = @BranchId;
    IF @@ROWCOUNT = 0 SELECT CAST(0 AS BIT) AS Success, N'The card was not found or is already cancelled.' AS Error;
    ELSE SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @CardId AS CardId;
END;
GO

-- ── IPD Patient: control VISIT_CARD (issue / cancel visiting cards); the list and the print are reads of the page (VIEW) ──
DECLARE @pp INT = (SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.PATIENT' AND CompanyId = 1), @pv INT, @ctl INT, @a NVARCHAR(60);
IF @pp IS NULL THROW 51500, 'Page IPD.PATIENT is missing (SQLScripts/2424).', 1;
SELECT @pv = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @pp AND Control_Code = 'VIEW';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pp, @Control_ID = @pv, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdAdmission', @Action = N'VisitorCards', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pp, @Control_ID = @pv, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdAdmission', @Action = N'PrintVisitorCard', @Source = 'SEED';
EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @pp, @Control_Code = 'VISIT_CARD', @Title = N'Issue / cancel visiting cards', @Sort_Order = 166, @Control_ID = @ctl OUTPUT;
DECLARE v CURSOR LOCAL FAST_FORWARD FOR SELECT value FROM STRING_SPLIT(N'IssueVisitorCard,CancelVisitorCard', ',');
OPEN v; FETCH NEXT FROM v INTO @a;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pp, @Control_ID = @ctl, @App = 'WEB', @Http_Method = 'POST', @Controller = N'IpdAdmission', @Action = @a, @Source = 'SEED';
    FETCH NEXT FROM v INTO @a;
END
CLOSE v; DEALLOCATE v;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2630 Ward visiting hours and IPD visiting cards - done.';
GO
