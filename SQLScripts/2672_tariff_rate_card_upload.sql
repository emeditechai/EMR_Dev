-- =====================================================================================================
-- 2672  Rate card upload per tariff category (TPA_CASHLESS_PLAN.md A2.6: TPAs send their tariff as a sheet)
--   Master > Tariff Category > Details > Rate card:
--     1. Download: an Excel sheet of every room (ward / room / bed category), service and procedure,
--        with this category's rate in force today (blank = none, the fallback rate is used)
--     2. Upload the filled sheet: preview what is new, changed, the same, or wrong
--     3. Save from a chosen date: the old rate ends the day before, the new one starts on that date
--   A blank rate is left alone (never deletes a rate). ICU and OT rates stay on their own masters.
-- Re-runnable.
-- =====================================================================================================
SET NOCOUNT ON;
GO

-- 3 sets: rooms, services, procedures (with this category's rate in force on @OnDate)
CREATE OR ALTER PROCEDURE dbo.usp_TariffCategory_RateSheet
    @TariffCategoryId INT, @CompanyId INT, @BranchId INT, @OnDate DATE = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @OnDate = ISNULL(@OnDate, CAST(GETDATE() AS DATE));

    SELECT k.WardId, k.RoomId, k.BedCategoryId, w.WardName, r.RoomNumber, bc.CategoryName,
           t.RoomCharge, t.BedCharge, t.NursingCharge, t.RmoCharge, t.AttendantCharge, t.IsolationCharge, t.GstPercentage
    FROM (SELECT DISTINCT b.WardId, b.RoomId, b.BedCategoryId FROM dbo.BedMaster b WHERE b.BranchId = @BranchId AND b.IsActive = 1) k
    JOIN dbo.WardMaster w ON w.WardId = k.WardId
    JOIN dbo.RoomMaster r ON r.RoomId = k.RoomId
    JOIN dbo.BedCategoryMaster bc ON bc.BedCategoryId = k.BedCategoryId
    OUTER APPLY (SELECT TOP 1 * FROM dbo.BedRoomTariffMaster x
                 WHERE x.BranchId = @BranchId AND x.TariffCategoryId = @TariffCategoryId AND x.IsActive = 1
                   AND x.WardId = k.WardId AND x.RoomId = k.RoomId AND x.BedCategoryId = k.BedCategoryId
                   AND x.EffectiveFrom <= @OnDate AND (x.EffectiveTo IS NULL OR x.EffectiveTo >= @OnDate)
                 ORDER BY x.EffectiveFrom DESC, x.BedRateId DESC) t
    ORDER BY w.WardName, r.RoomNumber, bc.CategoryName;

    SELECT s.HospitalServiceId AS Id, s.ServiceCode AS Code, s.ServiceName AS Name, s.ServiceType AS [Group], t.Rate
    FROM dbo.HospitalServiceMaster s
    OUTER APPLY (SELECT TOP 1 x.Rate FROM dbo.HospitalServiceRateMaster x
                 WHERE x.BranchId = @BranchId AND x.TariffCategoryId = @TariffCategoryId AND x.IsActive = 1 AND x.HospitalServiceId = s.HospitalServiceId
                   AND x.EffectiveFrom <= @OnDate AND (x.EffectiveTo IS NULL OR x.EffectiveTo >= @OnDate)
                 ORDER BY x.EffectiveFrom DESC, x.ServiceRateId DESC) t
    WHERE s.IsActive = 1 AND s.CompanyId = @CompanyId AND (s.BranchId = @BranchId OR s.BranchId IS NULL)
    ORDER BY s.ServiceName;

    SELECT p.ProcedureId AS Id, p.ProcedureCode AS Code, p.ProcedureName AS Name, p.ProcedureCategory AS [Group],
           t.SurgeonFee, t.AssistantFee, t.AnaesthetistFee, t.OtCharges, t.EquipmentCharges, t.ConsumableCharges, t.NursingCharges, t.TotalRate
    FROM dbo.ProcedureMaster p
    OUTER APPLY (SELECT TOP 1 * FROM dbo.ProcedureTariffMaster x
                 WHERE x.BranchId = @BranchId AND x.TariffCategoryId = @TariffCategoryId AND x.IsActive = 1 AND x.ProcedureId = p.ProcedureId
                   AND CAST(x.EffectiveFrom AS DATE) <= @OnDate AND (x.EffectiveTo IS NULL OR CAST(x.EffectiveTo AS DATE) >= @OnDate)
                 ORDER BY x.EffectiveFrom DESC, x.ProcedureTariffId DESC) t
    WHERE p.IsActive = 1 AND p.CompanyId = @CompanyId AND (p.BranchId = @BranchId OR p.BranchId IS NULL)
    ORDER BY p.ProcedureName;
END
GO

-- @Json rows:  {"S":"R","Row":5,"WardId":1,"RoomId":2,"BedCategoryId":3,"RoomCharge":..,"BedCharge":..,"NursingCharge":..,"RmoCharge":..,"AttendantCharge":..,"IsolationCharge":..,"GstPercentage":..}
--              {"S":"S","Row":7,"Id":12,"Rate":..}
--              {"S":"P","Row":9,"Id":4,"SurgeonFee":..,"AssistantFee":..,"AnaesthetistFee":..,"OtCharges":..,"EquipmentCharges":..,"ConsumableCharges":..,"NursingCharges":..}
-- Returns one row per sheet row: Sheet, Row, Item, Status (NEW / CHANGED / SAME / ERROR), Message, OldValue, NewValue.
-- @Save = 1 writes NEW and CHANGED rows from @EffectiveFrom (only when there is no ERROR row).
CREATE OR ALTER PROCEDURE dbo.usp_TariffCategory_ImportRates
    @TariffCategoryId INT, @CompanyId INT, @BranchId INT, @EffectiveFrom DATE, @Json NVARCHAR(MAX), @Save BIT = 0, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.TariffCategoryMaster WHERE TariffCategoryId = @TariffCategoryId AND CompanyId = @CompanyId)
        THROW 51101, 'Tariff category not found.', 1;
    IF @EffectiveFrom IS NULL THROW 51102, 'Choose the date the rates start from.', 1;
    IF ISJSON(ISNULL(@Json, '[]')) = 0 THROW 51103, 'The sheet could not be read.', 1;
    DECLARE @dayBefore DATE = DATEADD(DAY, -1, @EffectiveFrom);

    -- ---------- rooms ----------
    DECLARE @r TABLE (RowNo INT, WardId INT, RoomId INT, BedCategoryId INT, RoomCharge DECIMAL(18,2), BedCharge DECIMAL(18,2), NursingCharge DECIMAL(18,2),
                      RmoCharge DECIMAL(18,2), AttendantCharge DECIMAL(18,2), IsolationCharge DECIMAL(18,2), GstPercentage DECIMAL(5,2),
                      Item NVARCHAR(300), OldId INT, OldTotal DECIMAL(18,2), NewTotal DECIMAL(18,2), Status VARCHAR(8), Msg NVARCHAR(200));
    INSERT @r (RowNo, WardId, RoomId, BedCategoryId, RoomCharge, BedCharge, NursingCharge, RmoCharge, AttendantCharge, IsolationCharge, GstPercentage)
    SELECT [Row], WardId, RoomId, BedCategoryId, RoomCharge, ISNULL(BedCharge,0), ISNULL(NursingCharge,0), ISNULL(RmoCharge,0), ISNULL(AttendantCharge,0), ISNULL(IsolationCharge,0), ISNULL(GstPercentage,0)
    FROM OPENJSON(@Json) WITH (S CHAR(1), [Row] INT, WardId INT, RoomId INT, BedCategoryId INT, RoomCharge DECIMAL(18,2), BedCharge DECIMAL(18,2),
         NursingCharge DECIMAL(18,2), RmoCharge DECIMAL(18,2), AttendantCharge DECIMAL(18,2), IsolationCharge DECIMAL(18,2), GstPercentage DECIMAL(5,2))
    WHERE S = 'R';
    UPDATE x SET Item = w.WardName + N' / ' + rm.RoomNumber + N' / ' + bc.CategoryName
    FROM @r x JOIN dbo.WardMaster w ON w.WardId = x.WardId AND w.BranchId = @BranchId
    JOIN dbo.RoomMaster rm ON rm.RoomId = x.RoomId AND rm.WardId = x.WardId
    JOIN dbo.BedCategoryMaster bc ON bc.BedCategoryId = x.BedCategoryId;
    UPDATE x SET OldId = t.BedRateId,
           OldTotal = t.RoomCharge + t.BedCharge + t.NursingCharge + t.RmoCharge + t.AttendantCharge + t.IsolationCharge,
           NewTotal = x.RoomCharge + x.BedCharge + x.NursingCharge + x.RmoCharge + x.AttendantCharge + x.IsolationCharge,
           Status = CASE WHEN t.BedRateId IS NULL THEN 'NEW'
                         WHEN t.RoomCharge = x.RoomCharge AND t.BedCharge = x.BedCharge AND t.NursingCharge = x.NursingCharge AND t.RmoCharge = x.RmoCharge
                          AND t.AttendantCharge = x.AttendantCharge AND t.IsolationCharge = x.IsolationCharge AND t.GstPercentage = x.GstPercentage THEN 'SAME'
                         ELSE 'CHANGED' END
    FROM @r x
    OUTER APPLY (SELECT TOP 1 * FROM dbo.BedRoomTariffMaster t WHERE t.BranchId = @BranchId AND t.TariffCategoryId = @TariffCategoryId AND t.IsActive = 1
                 AND t.WardId = x.WardId AND t.RoomId = x.RoomId AND t.BedCategoryId = x.BedCategoryId
                 AND t.EffectiveFrom <= @EffectiveFrom AND (t.EffectiveTo IS NULL OR t.EffectiveTo >= @EffectiveFrom)
                 ORDER BY t.EffectiveFrom DESC, t.BedRateId DESC) t;
    UPDATE @r SET Status = 'ERROR', Msg = N'Room not found (do not change the hidden key columns).' WHERE Item IS NULL;
    UPDATE @r SET Status = 'ERROR', Msg = N'Charges and GST cannot be negative.'
    WHERE Status <> 'ERROR' AND (RoomCharge < 0 OR BedCharge < 0 OR NursingCharge < 0 OR RmoCharge < 0 OR AttendantCharge < 0 OR IsolationCharge < 0 OR GstPercentage < 0 OR GstPercentage > 100);

    -- ---------- services ----------
    DECLARE @s TABLE (RowNo INT, Id INT, Rate DECIMAL(18,2), Item NVARCHAR(300), OldRate DECIMAL(18,2), OldExists BIT, Status VARCHAR(8), Msg NVARCHAR(200));
    INSERT @s (RowNo, Id, Rate) SELECT [Row], Id, Rate FROM OPENJSON(@Json) WITH (S CHAR(1), [Row] INT, Id INT, Rate DECIMAL(18,2)) WHERE S = 'S';
    UPDATE x SET Item = m.ServiceName + ISNULL(N' (' + m.ServiceCode + N')', N'')
    FROM @s x JOIN dbo.HospitalServiceMaster m ON m.HospitalServiceId = x.Id AND m.CompanyId = @CompanyId;
    UPDATE x SET OldRate = t.Rate, OldExists = CASE WHEN t.ServiceRateId IS NULL THEN 0 ELSE 1 END,
           Status = CASE WHEN t.ServiceRateId IS NULL THEN 'NEW' WHEN t.Rate = x.Rate THEN 'SAME' ELSE 'CHANGED' END
    FROM @s x
    OUTER APPLY (SELECT TOP 1 t.ServiceRateId, t.Rate FROM dbo.HospitalServiceRateMaster t WHERE t.BranchId = @BranchId AND t.TariffCategoryId = @TariffCategoryId
                 AND t.IsActive = 1 AND t.HospitalServiceId = x.Id AND t.EffectiveFrom <= @EffectiveFrom AND (t.EffectiveTo IS NULL OR t.EffectiveTo >= @EffectiveFrom)
                 ORDER BY t.EffectiveFrom DESC, t.ServiceRateId DESC) t;
    UPDATE @s SET Status = 'ERROR', Msg = N'Service not found (do not change the hidden key column).' WHERE Item IS NULL;
    UPDATE @s SET Status = 'ERROR', Msg = N'The rate cannot be negative.' WHERE Status <> 'ERROR' AND Rate < 0;

    -- ---------- procedures ----------
    DECLARE @p TABLE (RowNo INT, Id INT, SurgeonFee DECIMAL(18,2), AssistantFee DECIMAL(18,2), AnaesthetistFee DECIMAL(18,2), OtCharges DECIMAL(18,2),
                      EquipmentCharges DECIMAL(18,2), ConsumableCharges DECIMAL(18,2), NursingCharges DECIMAL(18,2), TotalRate DECIMAL(18,2),
                      Item NVARCHAR(300), OldTotal DECIMAL(18,2), Status VARCHAR(8), Msg NVARCHAR(200));
    INSERT @p (RowNo, Id, SurgeonFee, AssistantFee, AnaesthetistFee, OtCharges, EquipmentCharges, ConsumableCharges, NursingCharges)
    SELECT [Row], Id, ISNULL(SurgeonFee,0), ISNULL(AssistantFee,0), ISNULL(AnaesthetistFee,0), ISNULL(OtCharges,0), ISNULL(EquipmentCharges,0), ISNULL(ConsumableCharges,0), ISNULL(NursingCharges,0)
    FROM OPENJSON(@Json) WITH (S CHAR(1), [Row] INT, Id INT, SurgeonFee DECIMAL(18,2), AssistantFee DECIMAL(18,2), AnaesthetistFee DECIMAL(18,2), OtCharges DECIMAL(18,2),
         EquipmentCharges DECIMAL(18,2), ConsumableCharges DECIMAL(18,2), NursingCharges DECIMAL(18,2))
    WHERE S = 'P';
    UPDATE @p SET TotalRate = SurgeonFee + AssistantFee + AnaesthetistFee + OtCharges + EquipmentCharges + ConsumableCharges + NursingCharges;
    UPDATE x SET Item = m.ProcedureName + ISNULL(N' (' + m.ProcedureCode + N')', N'')
    FROM @p x JOIN dbo.ProcedureMaster m ON m.ProcedureId = x.Id AND m.CompanyId = @CompanyId;
    UPDATE x SET OldTotal = t.TotalRate,
           Status = CASE WHEN t.ProcedureTariffId IS NULL THEN 'NEW'
                         WHEN t.SurgeonFee = x.SurgeonFee AND t.AssistantFee = x.AssistantFee AND t.AnaesthetistFee = x.AnaesthetistFee AND t.OtCharges = x.OtCharges
                          AND t.EquipmentCharges = x.EquipmentCharges AND t.ConsumableCharges = x.ConsumableCharges AND t.NursingCharges = x.NursingCharges THEN 'SAME'
                         ELSE 'CHANGED' END
    FROM @p x
    OUTER APPLY (SELECT TOP 1 * FROM dbo.ProcedureTariffMaster t WHERE t.BranchId = @BranchId AND t.TariffCategoryId = @TariffCategoryId AND t.IsActive = 1
                 AND t.ProcedureId = x.Id AND CAST(t.EffectiveFrom AS DATE) <= @EffectiveFrom AND (t.EffectiveTo IS NULL OR CAST(t.EffectiveTo AS DATE) >= @EffectiveFrom)
                 ORDER BY t.EffectiveFrom DESC, t.ProcedureTariffId DESC) t;
    UPDATE @p SET Status = 'ERROR', Msg = N'Procedure not found (do not change the hidden key column).' WHERE Item IS NULL;
    UPDATE @p SET Status = 'ERROR', Msg = N'Fees cannot be negative.'
    WHERE Status <> 'ERROR' AND (SurgeonFee < 0 OR AssistantFee < 0 OR AnaesthetistFee < 0 OR OtCharges < 0 OR EquipmentCharges < 0 OR ConsumableCharges < 0 OR NursingCharges < 0);
    UPDATE @p SET Status = 'ERROR', Msg = N'Enter at least one fee, or leave the whole row blank.' WHERE Status <> 'ERROR' AND TotalRate = 0;

    -- ---------- save ----------
    IF @Save = 1
    BEGIN
        IF EXISTS (SELECT 1 FROM @r WHERE Status = 'ERROR') OR EXISTS (SELECT 1 FROM @s WHERE Status = 'ERROR') OR EXISTS (SELECT 1 FROM @p WHERE Status = 'ERROR')
            THROW 51104, 'Correct the rows marked as errors and upload again.', 1;
        DECLARE @hist TABLE (BedRateId INT, CompanyId INT, BranchId INT, WardId INT, RoomId INT, BedCategoryId INT, TariffCategoryId INT, EffectiveFrom DATE,
               EffectiveTo DATE, RoomCharge DECIMAL(18,2), BedCharge DECIMAL(18,2), NursingCharge DECIMAL(18,2), AttendantCharge DECIMAL(18,2),
               IsolationCharge DECIMAL(18,2), GstPercentage DECIMAL(5,2), IsActive BIT, ChangeAction NVARCHAR(20), ChangeReason NVARCHAR(200),
               ChangedBy INT, ChangedDate DATETIME2, RmoCharge DECIMAL(18,2));
        BEGIN TRAN;
        -- rooms: rates starting on / after the date are replaced; the one in force ends the day before
        UPDATE t SET IsActive = 0, ModifiedBy = @UserId, ModifiedDate = SYSDATETIME()
        FROM dbo.BedRoomTariffMaster t JOIN @r x ON x.Status IN ('NEW','CHANGED') AND t.WardId = x.WardId AND t.RoomId = x.RoomId AND t.BedCategoryId = x.BedCategoryId
        WHERE t.BranchId = @BranchId AND t.TariffCategoryId = @TariffCategoryId AND t.IsActive = 1 AND t.EffectiveFrom >= @EffectiveFrom;
        UPDATE t SET EffectiveTo = @dayBefore, ModifiedBy = @UserId, ModifiedDate = SYSDATETIME()
        FROM dbo.BedRoomTariffMaster t JOIN @r x ON x.Status IN ('NEW','CHANGED') AND t.WardId = x.WardId AND t.RoomId = x.RoomId AND t.BedCategoryId = x.BedCategoryId
        WHERE t.BranchId = @BranchId AND t.TariffCategoryId = @TariffCategoryId AND t.IsActive = 1 AND t.EffectiveFrom < @EffectiveFrom
          AND (t.EffectiveTo IS NULL OR t.EffectiveTo >= @EffectiveFrom);
        INSERT dbo.BedRoomTariffMaster (CompanyId, BranchId, WardId, RoomId, BedCategoryId, TariffCategoryId, EffectiveFrom, RoomCharge, BedCharge, NursingCharge,
               AttendantCharge, IsolationCharge, GstPercentage, IsActive, CreatedBy, CreatedDate, RmoCharge)
        OUTPUT inserted.BedRateId, inserted.CompanyId, inserted.BranchId, inserted.WardId, inserted.RoomId, inserted.BedCategoryId, inserted.TariffCategoryId,
               inserted.EffectiveFrom, inserted.EffectiveTo, inserted.RoomCharge, inserted.BedCharge, inserted.NursingCharge, inserted.AttendantCharge,
               inserted.IsolationCharge, inserted.GstPercentage, inserted.IsActive, N'CREATED', N'Rate card upload', @UserId, SYSDATETIME(), inserted.RmoCharge
        INTO @hist
        SELECT @CompanyId, @BranchId, WardId, RoomId, BedCategoryId, @TariffCategoryId, @EffectiveFrom, RoomCharge, BedCharge, NursingCharge,
               AttendantCharge, IsolationCharge, GstPercentage, 1, @UserId, SYSDATETIME(), RmoCharge
        FROM @r WHERE Status IN ('NEW','CHANGED');
        INSERT dbo.BedRoomTariffHistory (BedRateId, CompanyId, BranchId, WardId, RoomId, BedCategoryId, TariffCategoryId, EffectiveFrom, EffectiveTo, RoomCharge,
               BedCharge, NursingCharge, AttendantCharge, IsolationCharge, GstPercentage, IsActive, ChangeAction, ChangeReason, ChangedBy, ChangedDate, RmoCharge)
        SELECT * FROM @hist;

        -- services
        UPDATE t SET IsActive = 0, ModifiedBy = @UserId, ModifiedDate = GETDATE()
        FROM dbo.HospitalServiceRateMaster t JOIN @s x ON x.Status IN ('NEW','CHANGED') AND t.HospitalServiceId = x.Id
        WHERE t.BranchId = @BranchId AND t.TariffCategoryId = @TariffCategoryId AND t.IsActive = 1 AND t.EffectiveFrom >= @EffectiveFrom;
        UPDATE t SET EffectiveTo = @dayBefore, ModifiedBy = @UserId, ModifiedDate = GETDATE()
        FROM dbo.HospitalServiceRateMaster t JOIN @s x ON x.Status IN ('NEW','CHANGED') AND t.HospitalServiceId = x.Id
        WHERE t.BranchId = @BranchId AND t.TariffCategoryId = @TariffCategoryId AND t.IsActive = 1 AND t.EffectiveFrom < @EffectiveFrom
          AND (t.EffectiveTo IS NULL OR t.EffectiveTo >= @EffectiveFrom);
        INSERT dbo.HospitalServiceRateMaster (CompanyId, BranchId, TariffCategoryId, HospitalServiceId, Rate, EffectiveFrom, Description, IsActive, CreatedBy, CreatedDate)
        SELECT @CompanyId, @BranchId, @TariffCategoryId, Id, Rate, @EffectiveFrom, N'Rate card upload', 1, @UserId, GETDATE()
        FROM @s WHERE Status IN ('NEW','CHANGED');

        -- procedures
        UPDATE t SET IsActive = 0, ModifiedBy = @UserId, ModifiedDate = SYSDATETIME()
        FROM dbo.ProcedureTariffMaster t JOIN @p x ON x.Status IN ('NEW','CHANGED') AND t.ProcedureId = x.Id
        WHERE t.BranchId = @BranchId AND t.TariffCategoryId = @TariffCategoryId AND t.IsActive = 1 AND CAST(t.EffectiveFrom AS DATE) >= @EffectiveFrom;
        UPDATE t SET EffectiveTo = CAST(@dayBefore AS DATETIME2), ModifiedBy = @UserId, ModifiedDate = SYSDATETIME()
        FROM dbo.ProcedureTariffMaster t JOIN @p x ON x.Status IN ('NEW','CHANGED') AND t.ProcedureId = x.Id
        WHERE t.BranchId = @BranchId AND t.TariffCategoryId = @TariffCategoryId AND t.IsActive = 1 AND CAST(t.EffectiveFrom AS DATE) < @EffectiveFrom
          AND (t.EffectiveTo IS NULL OR CAST(t.EffectiveTo AS DATE) >= @EffectiveFrom);
        INSERT dbo.ProcedureTariffMaster (CompanyId, BranchId, TariffCategoryId, ProcedureId, SurgeonFee, AssistantFee, AnaesthetistFee, OtCharges, EquipmentCharges,
               ConsumableCharges, NursingCharges, TotalRate, EffectiveFrom, Description, IsActive, CreatedBy, CreatedDate)
        SELECT @CompanyId, @BranchId, @TariffCategoryId, Id, SurgeonFee, AssistantFee, AnaesthetistFee, OtCharges, EquipmentCharges,
               ConsumableCharges, NursingCharges, TotalRate, CAST(@EffectiveFrom AS DATETIME2), N'Rate card upload', 1, @UserId, SYSDATETIME()
        FROM @p WHERE Status IN ('NEW','CHANGED');
        COMMIT;
    END

    SELECT 'Rooms' AS Sheet, RowNo AS [Row], Item, Status, Msg AS Message, OldTotal AS OldValue, NewTotal AS NewValue FROM @r
    UNION ALL SELECT 'Services', RowNo, Item, Status, Msg, OldRate, Rate FROM @s
    UNION ALL SELECT 'Procedures', RowNo, Item, Status, Msg, OldTotal, TotalRate FROM @p
    ORDER BY 1, 2;
END
GO

-- page permissions (Master > Tariff Category): download with Details, preview / save with Edit
DECLARE @pg INT = (SELECT TOP 1 Page_ID FROM dbo.PageMaster WHERE Page_Code = N'MASTER.TARIFFCATEGORIES' AND CompanyId = 1);
DECLARE @cDet INT = (SELECT Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @pg AND Control_Code = 'DETAILS');
DECLARE @cEdit INT = (SELECT Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @pg AND Control_Code = 'EDIT');
IF @pg IS NOT NULL
BEGIN
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pg, @Control_ID = @cDet, @App = 'WEB', @Http_Method = 'GET', @Controller = N'TariffCategories', @Action = N'RateSheet', @Source = 'SEED';
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pg, @Control_ID = @cEdit, @App = 'WEB', @Http_Method = 'POST', @Controller = N'TariffCategories', @Action = N'UploadRates', @Source = 'SEED';
END
GO
PRINT '2672 rate card upload: done';
GO
