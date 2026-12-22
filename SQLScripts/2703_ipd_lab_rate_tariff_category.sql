-- =====================================================================================================
-- 2703  TPA-wise IPD LAB rates (TPA_Cashless_Development_Plan A2.2, the LAB part)
--   LabRateCardMaster.TariffCategoryId: an IPD LAB Rate List can now belong to one tariff category (a TPA's own
--   rate card, the common "TPA" card, ...). Empty = the branch's common IPD list for every payer (as before).
--   The rate of a LAB item for an admitted patient is taken in this order (per item, so a TPA list may hold only
--   the tests it changes):
--     1. the IPD list of the admission's own tariff category
--     2. the list of that category's fallback (Master > Tariff Category, 2671)
--     3. the list of the branch's default IPD category (Hospital Settings > IPD)
--     4. the branch's common IPD list (no category)
--   Save rule: one active IPD list per branch and tariff category on any date (was: per branch).
--   fn_Ipd_LabItems / fn_Ipd_LabRate gain @TariffCategoryId; usp_Api_IpdLab_Items and usp_Api_IpdLab_Order pass the
--   admission's category. Rate list procedures return TariffCategoryId / TariffCategoryName.
-- Needs 2435, 2436, 2671. Re-runnable.
-- =====================================================================================================
SET NOCOUNT ON;
GO
IF COL_LENGTH('dbo.LabRateCardMaster', 'TariffCategoryId') IS NULL
    ALTER TABLE dbo.LabRateCardMaster ADD TariffCategoryId INT NULL;
GO
IF OBJECT_ID('dbo.FK_LabRateCardMaster_TariffCategory') IS NULL
    ALTER TABLE dbo.LabRateCardMaster ADD CONSTRAINT FK_LabRateCardMaster_TariffCategory FOREIGN KEY (TariffCategoryId) REFERENCES dbo.TariffCategoryMaster (TariffCategoryId);
GO

-- ── 1. what an IPD patient can be ordered, at the rate of the admission's tariff category ───────────────────
-- @TariffCategoryId NULL = no category: the default category's list, then the common list.
CREATE OR ALTER FUNCTION dbo.fn_Ipd_LabItems (@BranchId INT, @OnDate DATE, @TariffCategoryId INT)
RETURNS TABLE
AS RETURN
(
    WITH cards AS
    (
        SELECT m.RateCard_ID, m.TariffCategoryId, m.Effective_From,
               CASE WHEN m.TariffCategoryId = @TariffCategoryId THEN 0
                    WHEN m.TariffCategoryId = (SELECT tc.FallbackTariffCategoryId FROM dbo.TariffCategoryMaster tc WHERE tc.TariffCategoryId = @TariffCategoryId) THEN 1
                    WHEN m.TariffCategoryId = (SELECT MAX(s.IpdDefaultTariffCategoryId) FROM dbo.HospitalSettings s WHERE s.BranchID = @BranchId) THEN 2
                    WHEN m.TariffCategoryId IS NULL THEN 3 ELSE 9 END AS Pri
        FROM dbo.LabRateCardMaster m
        WHERE m.Rate_Type = 'IPD' AND m.Branch_ID = @BranchId AND m.Status = 1 AND m.IsDeleted = 0
          AND @OnDate BETWEEN m.Effective_From AND m.Effective_To
    ),
    d AS
    (
        SELECT d.Item_Type, d.Item_ID, d.Rate, c.RateCard_ID, c.TariffCategoryId, c.Pri,
               ROW_NUMBER() OVER (PARTITION BY d.Item_Type, d.Item_ID ORDER BY c.Pri, c.Effective_From DESC, c.RateCard_ID DESC, d.Detail_ID DESC) AS rn
        FROM dbo.LabRateCardDetail d JOIN cards c ON c.RateCard_ID = d.RateCard_ID
        WHERE c.Pri < 9 AND d.IsDeleted = 0 AND d.Status = 1 AND d.Rate > 0
    )
    SELECT d.Item_Type AS ItemType, d.Item_ID AS ItemId, CAST(d.Rate AS DECIMAL(18,2)) AS Rate,
           COALESCE(i.Test_Code, h.Profile_Code) AS Code, COALESCE(i.Test_Name, h.Profile_Name) AS Name,
           COALESCE(i.Applicable_Gender, h.Applicable_Gender) AS Gender, dep.DeptName AS DepartmentName,
           CAST(CASE WHEN dep.DeptName LIKE N'%Radiolog%' OR dep.DeptName LIKE N'%Imaging%' OR dep.DeptName LIKE N'%X-Ray%' OR dep.DeptName LIKE N'%Sonograph%' THEN 1 ELSE 0 END AS BIT) AS IsRadiology,
           d.RateCard_ID, d.TariffCategoryId AS RateTariffCategoryId,
           CAST(CASE WHEN d.Pri = 0 THEN 0 ELSE 1 END AS BIT) AS UsedFallback
    FROM d
    LEFT JOIN dbo.LabInvestigationMaster i ON d.Item_Type IN ('Test', 'Profile') AND i.Test_ID = d.Item_ID AND i.IsDeleted = 0 AND i.Status = 1
    LEFT JOIN dbo.LabInvestigationProfileHeader h ON d.Item_Type = 'Package' AND h.Profile_ID = d.Item_ID AND h.IsDeleted = 0 AND h.Status = 1
    LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = i.Department_ID
    WHERE d.rn = 1 AND (i.Test_ID IS NOT NULL OR h.Profile_ID IS NOT NULL)
);
GO

-- ── 2. rate of one LAB item for an admitted patient (same order as above) ──────────────────────────────────────
CREATE OR ALTER FUNCTION dbo.fn_Ipd_LabRate (@BranchId INT, @ItemType VARCHAR(50), @ItemId INT, @OnDate DATE, @TariffCategoryId INT)
RETURNS TABLE
AS RETURN
(
    SELECT TOP (1) CAST(d.Rate AS DECIMAL(18,2)) AS Rate, d.Is_Discount_Allowed, m.RateCard_ID
    FROM dbo.LabRateCardMaster m
    JOIN dbo.LabRateCardDetail d ON d.RateCard_ID = m.RateCard_ID AND d.IsDeleted = 0 AND d.Status = 1
    WHERE m.Rate_Type = 'IPD' AND m.Branch_ID = @BranchId AND m.Status = 1 AND m.IsDeleted = 0
      AND @OnDate BETWEEN m.Effective_From AND m.Effective_To
      AND d.Item_Type = @ItemType AND d.Item_ID = @ItemId AND d.Rate > 0
      AND (m.TariffCategoryId IS NULL OR m.TariffCategoryId = @TariffCategoryId
           OR m.TariffCategoryId = (SELECT tc.FallbackTariffCategoryId FROM dbo.TariffCategoryMaster tc WHERE tc.TariffCategoryId = @TariffCategoryId)
           OR m.TariffCategoryId = (SELECT MAX(s.IpdDefaultTariffCategoryId) FROM dbo.HospitalSettings s WHERE s.BranchID = @BranchId))
    ORDER BY CASE WHEN m.TariffCategoryId = @TariffCategoryId THEN 0
                  WHEN m.TariffCategoryId = (SELECT tc.FallbackTariffCategoryId FROM dbo.TariffCategoryMaster tc WHERE tc.TariffCategoryId = @TariffCategoryId) THEN 1
                  WHEN m.TariffCategoryId IS NOT NULL THEN 2 ELSE 3 END,
             m.Effective_From DESC, m.RateCard_ID DESC
);
GO

-- ── 3. order screen list and order save: the admission's tariff category ──────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdLab_Items @CompanyId INT, @BranchId INT, @AdmissionId INT, @Kind VARCHAR(3) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @gender NVARCHAR(20), @tariff INT;
    SELECT @gender = p.Gender, @tariff = a.TariffCategoryId FROM dbo.IpdAdmission a JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    WHERE a.AdmissionId = @AdmissionId AND a.CompanyId = @CompanyId AND a.BranchId = @BranchId;
    SELECT x.ItemType, x.ItemId, x.Code, x.Name, x.Rate, x.DepartmentName, x.IsRadiology
    FROM dbo.fn_Ipd_LabItems(@BranchId, CAST(GETDATE() AS DATE), @tariff) x
    WHERE (@Kind IS NULL OR (@Kind = 'RAD' AND x.IsRadiology = 1) OR (@Kind = 'LAB' AND x.IsRadiology = 0))
      AND (x.Gender IS NULL OR x.Gender IN (N'', N'Both', N'All', N'Any') OR @gender IS NULL OR x.Gender = @gender)
    ORDER BY CASE x.ItemType WHEN 'Package' THEN 0 WHEN 'Profile' THEN 1 ELSE 2 END, x.Name;
    -- has the branch an IPD LAB rate list in force today?
    SELECT CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.LabRateCardMaster WHERE Rate_Type = 'IPD' AND Branch_ID = @BranchId AND Status = 1 AND IsDeleted = 0
                                  AND CAST(GETDATE() AS DATE) BETWEEN Effective_From AND Effective_To) THEN 1 ELSE 0 END AS BIT) AS HasRateList;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdLab_Order
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @Items NVARCHAR(MAX), @DoctorId INT = NULL, @Remarks NVARCHAR(300) = NULL
    -- 2637: IsIPD = 1 and the IPD LAB bill series (IPD/<branch code><FY><6 digits>, usp_LAB_GetNextIpdBillNo)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @msg NVARCHAR(1000), @now DATETIME = GETDATE();
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        DECLARE @tariff INT, @open BIT, @status VARCHAR(20), @bill INT, @patient INT, @ip NVARCHAR(40), @gender NVARCHAR(20);
        SELECT @tariff = a.TariffCategoryId, @open = a.IsOpen, @status = a.Status, @bill = a.BillId, @patient = a.PatientId, @ip = a.IpNo, @gender = p.Gender
        FROM dbo.IpdAdmission a WITH (UPDLOCK) JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
        WHERE a.AdmissionId = @AdmissionId AND a.CompanyId = @CompanyId AND a.BranchId = @BranchId;
        IF @open IS NULL THROW 55001, 'The admission was not found in this branch.', 1;
        IF @open = 0 OR @bill IS NOT NULL OR @status NOT IN ('ADMITTED', 'DISCHARGE_ADVISED')
            THROW 55002, 'Tests can be ordered only for an admitted patient before the final bill.', 1;
        IF @DoctorId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.DoctorMaster WHERE DoctorId = @DoctorId AND CompanyId = @CompanyId AND IsActive = 1)
            THROW 55003, 'Choose the ordering doctor.', 1;

        DECLARE @L TABLE (Seq INT IDENTITY(1,1), ItemType VARCHAR(10), ItemId INT, IsUrgent BIT, Rate DECIMAL(18,2), Code NVARCHAR(100), Name NVARCHAR(300),
                          IsRadiology BIT, Gender NVARCHAR(20), ItemRowId INT NULL);
        IF ISJSON(@Items) = 1
            INSERT @L (ItemType, ItemId, IsUrgent)
            SELECT j.ItemType, j.ItemId, ISNULL(j.IsUrgent, 0) FROM OPENJSON(@Items) WITH (ItemType VARCHAR(10), ItemId INT, IsUrgent BIT) j WHERE j.ItemId > 0;
        IF NOT EXISTS (SELECT 1 FROM @L) THROW 55004, 'Add at least one test.', 1;
        IF EXISTS (SELECT 1 FROM @L WHERE ItemType NOT IN ('Test', 'Profile', 'Package')) THROW 55005, 'Unknown kind of LAB item.', 1;
        IF EXISTS (SELECT ItemType, ItemId FROM @L GROUP BY ItemType, ItemId HAVING COUNT(*) > 1) THROW 55006, 'A test is added twice.', 1;
        UPDATE l SET Rate = x.Rate, Code = x.Code, Name = x.Name, IsRadiology = x.IsRadiology, Gender = x.Gender
        FROM @L l JOIN dbo.fn_Ipd_LabItems(@BranchId, CAST(@now AS DATE), @tariff) x ON x.ItemType = l.ItemType AND x.ItemId = l.ItemId;
        SET @msg = (SELECT TOP 1 CONCAT(N'Item ', l.ItemType, N' #', l.ItemId) FROM @L l WHERE l.Rate IS NULL);
        IF @msg IS NOT NULL
        BEGIN
            SET @msg = @msg + N' is not on this patient''s IPD LAB Rate List (nor the common one) (Master > IPD Master > IPD LAB Rate List): it cannot be ordered.';
            THROW 55007, @msg, 1;
        END
        SET @msg = (SELECT TOP 1 Name FROM @L WHERE Gender IN (N'Male', N'Female') AND @gender IN (N'Male', N'Female') AND Gender <> @gender);
        IF @msg IS NOT NULL BEGIN SET @msg = N'"' + @msg + N'" is only for ' + (SELECT TOP 1 LOWER(Gender) FROM @L WHERE Name = @msg) + N' patients.'; THROW 55008, @msg, 1; END
        -- the same test still pending (not reported) on this admission
        SET @msg = (SELECT TOP 1 l.Name FROM @L l
                    JOIN dbo.LabOrderItem li ON li.InvestigationId = l.ItemId AND li.IsActive = 1 AND li.[Type] = CASE WHEN l.ItemType = 'Package' THEN 'P' ELSE 'I' END
                    JOIN dbo.LabOrder lo ON lo.LabOrderId = li.LabOrderId AND lo.AdmissionId = @AdmissionId AND lo.IsActive = 1
                    WHERE CAST(lo.OrderDate AS DATE) = CAST(@now AS DATE)
                      AND NOT EXISTS (SELECT 1 FROM dbo.labentrydetails e WHERE e.LabOrderId = lo.LabOrderId AND e.ReportStatusId = 5 AND e.IsActive = 1));
        IF @msg IS NOT NULL AND NOT EXISTS (SELECT 1 FROM @L WHERE IsUrgent = 1)
        BEGIN SET @msg = N'"' + @msg + N'" is already ordered today and not yet reported. Mark it urgent to order it again.'; THROW 55009, @msg, 1; END

        DECLARE @total DECIMAL(18,2) = (SELECT SUM(Rate) FROM @L), @billNo NVARCHAR(50), @order INT;
        EXEC dbo.usp_LAB_GetNextIpdBillNo @BranchId = @BranchId, @BillNo = @billNo OUTPUT;   -- 2637: own series, not the LAB counter's
        INSERT dbo.LabOrder (PatientId, BranchId, OrderDate, BillNo, TokenNo, TotalAmount, CollectionType, PhlebotomistId, BookingDate, IsUrgent, CreatedBy, CreatedDate, IsActive,
                             IsB2B, AdmissionId, OrderedByDoctorId, IpdRemarks, IsIPD)
        VALUES (@patient, @BranchId, @now, @billNo, NULL, @total, 'Lab', NULL, @now, CASE WHEN EXISTS (SELECT 1 FROM @L WHERE IsUrgent = 1) THEN 1 ELSE 0 END,
                @UserId, @now, 1, 0, @AdmissionId, @DoctorId, NULLIF(LTRIM(RTRIM(@Remarks)), N''), 1);
        SET @order = CAST(SCOPE_IDENTITY() AS INT);
        INSERT dbo.LabOrderItem (LabOrderId, InvestigationId, [Type], Price, IsUrgent, CreatedBy, CreatedDate, IsActive)
        SELECT @order, ItemId, CASE WHEN ItemType = 'Package' THEN 'P' ELSE 'I' END, Rate, IsUrgent, @UserId, @now, 1 FROM @L ORDER BY Seq;
        UPDATE l SET ItemRowId = li.LabOrderItemId
        FROM @L l JOIN dbo.LabOrderItem li ON li.LabOrderId = @order AND li.InvestigationId = l.ItemId AND li.[Type] = CASE WHEN l.ItemType = 'Package' THEN 'P' ELSE 'I' END;
        -- settled at the LAB counter as credit to the IP bill (no payment lines: no cash, receipt or day-closing effect)
        INSERT dbo.PaymentHeader (ModuleCode, ModuleRefId, BranchId, PatientId, SubTotal, LineDiscountTotal, HeaderDiscountType, HeaderDiscountValue, HeaderDiscountAmount,
               NetAmount, TotalPaid, BalanceDue, PaymentStatus, Notes, CreatedDate, CreatedBy, IsActive, TotalCgstAmount, TotalSgstAmount, TotalIgstAmount, CompanyId, RoundOffAmount)
        VALUES ('LAB', @order, @BranchId, @patient, @total, 0, NULL, 0, 0, @total, 0, 0, 'P', LEFT(N'IPD credit: charged to IP bill ' + @ip, 500), @now, @UserId, 1, 0, 0, 0, @CompanyId, 0);
        -- the IP bill
        DECLARE @s INT = 1, @n INT = (SELECT COUNT(*) FROM @L), @cid BIGINT, @h VARCHAR(20), @code NVARCHAR(50), @name NVARCHAR(250), @rate DECIMAL(18,2), @row INT;
        WHILE @s <= @n
        BEGIN
            SELECT @h = CASE WHEN IsRadiology = 1 THEN 'RADIOLOGY' ELSE 'LAB' END, @code = LEFT(Code, 50), @name = LEFT(Name + CASE WHEN IsUrgent = 1 THEN N' (urgent)' ELSE N'' END, 250),
                   @rate = Rate, @row = ItemRowId FROM @L WHERE Seq = @s;
            EXEC dbo.usp_Ipd_PostCharge @AdmissionId = @AdmissionId, @UserId = @UserId, @Head = @h, @ItemCode = @code, @ItemName = @name, @SourceModule = 'LAB',
                 @SourceId = @row, @SourceNo = @billNo, @DoctorId = @DoctorId, @ChargeAt = @now, @Qty = 1, @Rate = @rate, @Discount = 0, @GstPercent = 0,
                 @MasterRate = @rate, @RefKind = 'LAB', @RefId = @order, @ChargeId = @cid OUTPUT;
            SET @s += 1;
        END
        INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
        SELECT @AdmissionId, 'LAB_ORDER', LEFT(CONCAT(N'LAB order ', @billNo, N' (', @n, N' item(s), ', ISNULL((SELECT TOP 1 Symbol FROM dbo.vw_CompanyCurrency WHERE CompanyId = @CompanyId), N''), FORMAT(@total, 'N2'), N'): ', STRING_AGG(CAST(Name AS NVARCHAR(MAX)), N', ')), 1000), @UserId FROM @L;
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @order AS LabOrderId, @billNo AS BillNo, @total AS Total, @n AS Items;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- ── 4. rate list save: one active IPD list per branch and tariff category ────────────────────────────────────
CREATE OR ALTER PROCEDURE [dbo].[usp_Api_LabRateCardMaster_Save]
    @RateCard_ID     INT = NULL OUTPUT,
    @CompanyId       INT = 1,
    @Branch_ID       INT = NULL,
    @B2CIdentity_ID  INT = NULL,
    @Rate_Type       VARCHAR(50),
    @Effective_From  DATE,
    @Effective_To    DATE,
    @Status          BIT = 1,
    @UserId          INT = NULL,
    @Details         [dbo].[udt_LabRateCardDetail] READONLY,
    @TariffCategoryId INT = NULL,          -- 2703: IPD lists only; NULL = common list for every payer
    @PayerCodes      NVARCHAR(MAX) = NULL   -- JSON [{"Item_Type":"Test","Item_ID":12,"Payer_Code":"01003044"}]; NULL leaves the codes as they are
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRANSACTION;

    BEGIN TRY
        IF @Rate_Type <> 'IPD' SET @TariffCategoryId = NULL;   -- 2703

        -- For Corporate rate cards, Branch_ID is always NULL
        IF @Rate_Type = 'Corporate'
        BEGIN
            SET @Branch_ID = NULL;
        END

        -- Validation: Check if another rate card already exists for this Corporate
        IF @Rate_Type = 'Corporate' AND @B2CIdentity_ID IS NOT NULL
        BEGIN
            IF EXISTS (
                SELECT 1 FROM [dbo].[LabRateCardMaster]
                WHERE [Rate_Type] = 'Corporate'
                  AND [B2CIdentity_ID] = @B2CIdentity_ID
                  AND [IsDeleted] = 0
                  AND (@RateCard_ID IS NULL OR @RateCard_ID = 0 OR [RateCard_ID] <> @RateCard_ID)
            )
            BEGIN
                RAISERROR('A rate list already exists for this Corporate. Only one rate list is allowed per Corporate.', 16, 1);
            END
        END

        -- IPD LAB rate list (SQLScripts/2435): a branch, no overlapping dates, rates above zero
        IF @Rate_Type = 'IPD'
        BEGIN
            IF @Branch_ID IS NULL RAISERROR('Choose the branch of the IPD LAB rate list.', 16, 1);
            IF @Effective_To < @Effective_From RAISERROR('Effective To cannot be before Effective From.', 16, 1);
            IF @TariffCategoryId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM [dbo].[TariffCategoryMaster] WHERE [TariffCategoryId] = @TariffCategoryId AND [CompanyId] = @CompanyId)
                RAISERROR('Choose a tariff category of this company.', 16, 1);
            IF EXISTS (SELECT 1 FROM [dbo].[LabRateCardMaster]
                       WHERE [Rate_Type] = 'IPD' AND [Branch_ID] = @Branch_ID AND [IsDeleted] = 0 AND [Status] = 1 AND @Status = 1
                         AND (@RateCard_ID IS NULL OR @RateCard_ID = 0 OR [RateCard_ID] <> @RateCard_ID)
                         AND ISNULL([TariffCategoryId], 0) = ISNULL(@TariffCategoryId, 0)
                         AND [Effective_From] <= @Effective_To AND [Effective_To] >= @Effective_From)
                RAISERROR('This branch already has an active IPD LAB rate list for this tariff category over these dates. Edit it, or end it before the new one starts.', 16, 1);
            IF EXISTS (SELECT 1 FROM @Details WHERE ISNULL([Rate], 0) <= 0)
                RAISERROR('Every test, profile and package of the IPD LAB rate list needs a rate above zero.', 16, 1);
        END

        IF @RateCard_ID IS NULL OR @RateCard_ID = 0
        BEGIN
            INSERT INTO [dbo].[LabRateCardMaster]
            (
                [CompanyId], [Branch_ID], [B2CIdentity_ID], [Rate_Type], [TariffCategoryId], [Effective_From], [Effective_To],
                [Status], [IsDeleted], [CreatedBy], [CreatedDate]
            )
            VALUES
            (
                @CompanyId, @Branch_ID, @B2CIdentity_ID, @Rate_Type, @TariffCategoryId, @Effective_From, @Effective_To,
                @Status, 0, @UserId, GETDATE()
            );

            SET @RateCard_ID = SCOPE_IDENTITY();
        END
        ELSE
        BEGIN
            -- Update Header
            UPDATE [dbo].[LabRateCardMaster]
            SET [Branch_ID]      = @Branch_ID,
                [B2CIdentity_ID] = @B2CIdentity_ID,
                [Rate_Type]      = @Rate_Type,
                [TariffCategoryId] = @TariffCategoryId,
                [Effective_From] = @Effective_From,
                [Effective_To]   = @Effective_To,
                [Status]         = @Status,
                [ModifiedBy]     = @UserId,
                [ModifiedDate]   = GETDATE()
            WHERE [RateCard_ID] = @RateCard_ID AND [IsDeleted] = 0;
        END

        -- Synchronize Details using UDT (Delete non-matching, Update existing, Insert new)
        UPDATE [dbo].[LabRateCardDetail]
        SET [IsDeleted] = 1,
            [ModifiedBy] = @UserId,
            [ModifiedDate] = GETDATE()
        WHERE [RateCard_ID] = @RateCard_ID
          AND [IsDeleted] = 0
          AND NOT EXISTS (
              SELECT 1 FROM @Details s WHERE s.[Item_Type] = [dbo].[LabRateCardDetail].[Item_Type] AND s.[Item_ID] = [dbo].[LabRateCardDetail].[Item_ID]
          );

        -- Merge / Insert Details
        MERGE INTO [dbo].[LabRateCardDetail] AS Target
        USING @Details AS Source
        ON (Target.[RateCard_ID] = @RateCard_ID AND Target.[Item_Type] = Source.[Item_Type] AND Target.[Item_ID] = Source.[Item_ID] AND Target.[IsDeleted] = 0)
        WHEN MATCHED THEN
            UPDATE SET 
                Target.[Rate] = Source.[Rate],
                Target.[Is_Discount_Allowed] = Source.[Is_Discount_Allowed],
                Target.[Status] = Source.[Status],
                Target.[ModifiedBy] = @UserId,
                Target.[ModifiedDate] = GETDATE()
        WHEN NOT MATCHED THEN
            INSERT ([RateCard_ID], [Item_Type], [Item_ID], [Rate], [Is_Discount_Allowed], [Status], [IsDeleted], [CreatedBy], [CreatedDate])
            VALUES (@RateCard_ID, Source.[Item_Type], Source.[Item_ID], Source.[Rate], Source.[Is_Discount_Allowed], Source.[Status], 0, @UserId, GETDATE());

        -- The payer's own code for each line (e.g. the WBHS code of the test); empty = no code
        IF @PayerCodes IS NOT NULL AND ISJSON(@PayerCodes) = 1
            UPDATE d
            SET d.[Payer_Code] = NULLIF(LTRIM(RTRIM(j.[Payer_Code])), N'')
            FROM [dbo].[LabRateCardDetail] d
            INNER JOIN OPENJSON(@PayerCodes) WITH ([Item_Type] VARCHAR(20), [Item_ID] INT, [Payer_Code] NVARCHAR(30)) j
                ON j.[Item_Type] = d.[Item_Type] AND j.[Item_ID] = d.[Item_ID]
            WHERE d.[RateCard_ID] = @RateCard_ID AND d.[IsDeleted] = 0;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        DECLARE @ErrMsg NVARCHAR(4000) = ERROR_MESSAGE();
        RAISERROR(@ErrMsg, 16, 1);
    END CATCH
END;
GO

CREATE OR ALTER PROCEDURE [dbo].[usp_Api_LabRateCardMaster_GetList]
    @RateType     VARCHAR(50) = NULL,
    @BranchId     INT = NULL,
    @Status       BIT = NULL,
    @CompanyId    INT = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SELECT 
        h.[RateCard_ID],
        h.[CompanyId],
        h.[Branch_ID],
        b.[BranchName] AS [Branch_Name],
        h.[B2CIdentity_ID],
        CASE 
            WHEN h.[Rate_Type] = 'Franchise' THEN f.[Franchise_Name]
            WHEN h.[Rate_Type] = 'Corporate' THEN c.[Corporate_Name]
            ELSE NULL 
        END AS [Entity_Name],
        h.[Rate_Type],
        h.[TariffCategoryId],
        tcm.[Name] AS [TariffCategoryName],
        h.[Effective_From],
        h.[Effective_To],
        h.[Status],
        h.[CreatedBy],
        h.[CreatedDate],
        h.[ModifiedBy],
        h.[ModifiedDate],
        (SELECT COUNT(1) FROM [dbo].[LabRateCardDetail] d WHERE d.[RateCard_ID] = h.[RateCard_ID] AND d.[IsDeleted] = 0) AS [ItemCount]
    FROM [dbo].[LabRateCardMaster] h
    LEFT JOIN [dbo].[BranchMaster] b ON h.[Branch_ID] = b.[BranchId]
    LEFT JOIN [dbo].[LabFranchiseMaster] f ON h.[B2CIdentity_ID] = f.[Franchise_ID]
    LEFT JOIN [dbo].[CorporateMaster] c ON h.[B2CIdentity_ID] = c.[Corporate_ID]
    LEFT JOIN [dbo].[TariffCategoryMaster] tcm ON tcm.[TariffCategoryId] = h.[TariffCategoryId]
    WHERE h.[IsDeleted] = 0
      AND (@CompanyId IS NULL OR h.[CompanyId] = @CompanyId)
      AND (@RateType IS NULL OR h.[Rate_Type] = @RateType)
      AND (
          @BranchId IS NULL 
          OR h.[Branch_ID] = @BranchId 
          OR (h.[Rate_Type] = 'Corporate' AND h.[Branch_ID] IS NULL)
      )
      AND (@Status IS NULL OR h.[Status] = @Status)
    ORDER BY b.[BranchName] ASC, h.[Effective_From] DESC;
END;
GO

CREATE OR ALTER PROCEDURE [dbo].[usp_Api_LabRateCardMaster_GetById]
    @RateCard_ID INT
AS
BEGIN
    SET NOCOUNT ON;

    -- Resultset 1: Header
    SELECT 
        h.[RateCard_ID],
        h.[CompanyId],
        h.[Branch_ID],
        b.[BranchName] AS [Branch_Name],
        h.[B2CIdentity_ID],
        CASE 
            WHEN h.[Rate_Type] = 'Franchise' THEN f.[Franchise_Name]
            WHEN h.[Rate_Type] = 'Corporate' THEN c.[Corporate_Name]
            ELSE NULL 
        END AS [Entity_Name],
        h.[Rate_Type],
        h.[TariffCategoryId],
        tcm.[Name] AS [TariffCategoryName],
        h.[Effective_From],
        h.[Effective_To],
        h.[Status],
        h.[CreatedBy],
        h.[CreatedDate],
        h.[ModifiedBy],
        h.[ModifiedDate]
    FROM [dbo].[LabRateCardMaster] h
    LEFT JOIN [dbo].[BranchMaster] b ON h.[Branch_ID] = b.[BranchId]
    LEFT JOIN [dbo].[LabFranchiseMaster] f ON h.[B2CIdentity_ID] = f.[Franchise_ID]
    LEFT JOIN [dbo].[CorporateMaster] c ON h.[B2CIdentity_ID] = c.[Corporate_ID]
    LEFT JOIN [dbo].[TariffCategoryMaster] tcm ON tcm.[TariffCategoryId] = h.[TariffCategoryId]
    WHERE h.[RateCard_ID] = @RateCard_ID AND h.[IsDeleted] = 0;

    -- Resultset 2: Details with Item Names & Rates resolved for Tests, Profiles, and Packages
    DECLARE @Branch_ID INT;
    SELECT @Branch_ID = [Branch_ID] FROM [dbo].[LabRateCardMaster] WHERE [RateCard_ID] = @RateCard_ID;

    SELECT 
        d.[Detail_ID],
        d.[RateCard_ID],
        d.[Item_Type],
        d.[Item_ID],
        COALESCE(t.[Test_Name], pkg.[Profile_Name], 'Unknown Item') AS [Item_Name],
        COALESCE(t.[Test_Code], pkg.[Profile_Code], '') AS [Item_Code],
        COALESCE(t.[MRP], pkg.[MRP], 0) AS [Default_Rate],
        COALESCE(b2cd.[Rate], t.[MRP], pkg.[MRP], 0) AS [Branch_Rate],
        t.[Category_ID],
        t.[SubCategory_ID],
        t.[Department_ID],
        ISNULL(t.[Is_Profile_Test], 0) AS [Is_Profile_Test],
        d.[Rate],
        d.[Payer_Code],
        ISNULL(d.[Is_Discount_Allowed], 0) AS [Is_Discount_Allowed],
        d.[Status]
    FROM [dbo].[LabRateCardDetail] d
    LEFT JOIN [dbo].[LabInvestigationMaster] t 
        ON d.[Item_ID] = t.[Test_ID] AND d.[Item_Type] IN ('Test', 'Profile')
    LEFT JOIN [dbo].[LabInvestigationProfileHeader] pkg 
        ON d.[Item_ID] = pkg.[Profile_ID] AND d.[Item_Type] = 'Package' AND pkg.[IsDeleted] = 0
    OUTER APPLY (
        SELECT TOP 1 cd.[Rate]
        FROM [dbo].[LabRateCardMaster] ch
        INNER JOIN [dbo].[LabRateCardDetail] cd ON ch.[RateCard_ID] = cd.[RateCard_ID] AND cd.[IsDeleted] = 0
        WHERE ch.[Rate_Type] = 'B2C'
          AND ch.[Branch_ID] = @Branch_ID
          AND ch.[Status] = 1
          AND ch.[IsDeleted] = 0
          AND cd.[Item_Type] = d.[Item_Type]
          AND cd.[Item_ID] = d.[Item_ID]
        ORDER BY ch.[Effective_From] DESC, ch.[RateCard_ID] DESC
    ) b2cd
    WHERE d.[RateCard_ID] = @RateCard_ID AND d.[IsDeleted] = 0
    ORDER BY 
        CASE d.[Item_Type] 
            WHEN 'Package' THEN 1 
            WHEN 'Profile' THEN 2 
            ELSE 3 
        END ASC,
        COALESCE(t.[Test_Name], pkg.[Profile_Name]) ASC;
END
GO
