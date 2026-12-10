-- 2628 IPD Patient > Doctor Visits > Prescribe: a medicine prescribed at a doctor's visit does not need the patient's allergy
-- status recorded first (2026-12-10). usp_Api_IpdOrder_Save gets @FromVisitRx (default 0): only the "record the allergy status
-- first" gate (2572 B1, Hospital Settings IpdAllergyStatusRequired) is skipped for it. Every other rule stays: a medicine that
-- matches a known allergy still needs the doctor's reason, as do a major interaction and the same medicine running.
-- Orders from the Medicines tab are unchanged. Run after 2572 and 2627. Applied on Dev_EMR.
SET NOCOUNT ON;
GO

-- ── CPOE order (live + 2572: B1 allergy, B2 duplicate / interaction; 2628: @FromVisitRx) ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdOrder_Save
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @OrderType VARCHAR(10), @Priority VARCHAR(10) = 'ROUTINE',
    @DoctorId INT = NULL, @Source VARCHAR(10) = NULL, @ReadBack BIT = 0,
    @ItemId INT = NULL, @DrugName NVARCHAR(250) = NULL, @Dose NVARCHAR(60) = NULL, @Route VARCHAR(20) = NULL, @FrequencyCode VARCHAR(10) = NULL,
    @StartAt DATETIME = NULL, @DurationDays INT = NULL,
    @ServiceKind VARCHAR(10) = NULL, @RefId INT = NULL, @Qty DECIMAL(10,2) = NULL,
    @DietType NVARCHAR(60) = NULL, @Details NVARCHAR(1000) = NULL,
    @AllergyOverride NVARCHAR(300) = NULL, @InteractionOverride NVARCHAR(300) = NULL,
    @FromVisitRx BIT = 0                 -- 2628: prescribed at a doctor's visit (Doctor Visits > Prescribe)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @now DATETIME = GETDATE(), @msg NVARCHAR(600);
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        DECLARE @admAt DATETIME, @st VARCHAR(20);
        EXEC dbo.usp_Ipd_ClinicalCheck @CompanyId, @BranchId, @AdmissionId, @admAt OUTPUT, @st OUTPUT;
        SELECT @OrderType = UPPER(@OrderType), @Priority = ISNULL(NULLIF(UPPER(@Priority), ''), 'ROUTINE'),
               @Details = NULLIF(LTRIM(RTRIM(@Details)), N''), @DrugName = NULLIF(LTRIM(RTRIM(@DrugName)), N''), @Dose = NULLIF(LTRIM(RTRIM(@Dose)), N'');
        IF @OrderType NOT IN ('MED', 'SERVICE', 'DIET', 'NURSING') THROW 59240, 'Choose the kind of order.', 1;
        IF @Priority NOT IN ('ROUTINE', 'URGENT', 'STAT') THROW 59241, 'Choose the priority: routine, urgent or stat.', 1;

        -- who orders: a doctor directly; anyone else a verbal / telephone order of a doctor, read back, countersigned later
        DECLARE @my INT = dbo.fn_Ipd_UserDoctor(@CompanyId, @UserId), @due DATETIME = NULL;
        IF @my IS NOT NULL AND (@DoctorId IS NULL OR @DoctorId = @my)
            SELECT @DoctorId = @my, @Source = 'DIRECT', @ReadBack = 0;
        ELSE
        BEGIN
            SET @Source = UPPER(ISNULL(NULLIF(@Source, ''), 'VERBAL'));
            IF @Source NOT IN ('VERBAL', 'TELEPHONE') THROW 59242, 'An order for another doctor is a verbal or telephone order: choose which.', 1;
            IF @DoctorId IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.DoctorMaster WHERE DoctorId = @DoctorId AND CompanyId = @CompanyId AND IsActive = 1)
                THROW 59243, 'Choose the doctor who gave the order.', 1;
            IF ISNULL(@ReadBack, 0) = 0 THROW 59244, 'Read the order back to the doctor and tick "Read back and confirmed".', 1;
            SET @due = DATEADD(HOUR, ISNULL((SELECT TOP (1) IpdCountersignHours FROM dbo.HospitalSettings WHERE BranchId = @BranchId ORDER BY IsActive DESC), 24), @now);
        END

        DECLARE @serviceName NVARCHAR(250) = NULL, @high BIT = 0, @end DATETIME = NULL;
        IF @OrderType = 'MED'
        BEGIN
            IF @ItemId IS NOT NULL
            BEGIN
                SELECT @DrugName = ISNULL(@DrugName, ItemName), @high = ISNULL(IsHighAlert, 0)
                FROM dbo.PhItem WHERE ItemId = @ItemId AND CompanyId = @CompanyId AND IsActive = 1;
                IF @@ROWCOUNT = 0 THROW 59245, 'The medicine was not found in the Pharmacy Item Master.', 1;
            END
            IF @DrugName IS NULL THROW 59246, 'Choose the medicine (or type its name).', 1;
            IF @Dose IS NULL THROW 59247, 'Enter the dose (e.g. 500 mg, 1 tab, 10 units).', 1;
            SET @Route = UPPER(NULLIF(@Route, ''));
            IF @Route IS NULL OR @Route NOT IN ('PO', 'IV', 'IM', 'SC', 'SL', 'INH', 'NEB', 'TOP', 'PR', 'PV', 'RT', 'ID', 'EYE', 'EAR', 'NASAL', 'TD', 'OTHER')
                THROW 59248, 'Choose the route.', 1;
            DECLARE @fk VARCHAR(10) = (SELECT Kind FROM dbo.IpdFrequency WHERE FrequencyCode = @FrequencyCode AND IsActive = 1);
            IF @fk IS NULL THROW 59249, 'Choose the frequency.', 1;
            SET @StartAt = ISNULL(DATEADD(MINUTE, DATEDIFF(MINUTE, 0, @StartAt), 0), DATEADD(MINUTE, DATEDIFF(MINUTE, 0, @now), 0));
            IF @StartAt < DATEADD(HOUR, -1, @now) OR @StartAt < @admAt THROW 59250, 'The start cannot be in the past (or before the admission).', 1;
            IF @StartAt > DATEADD(DAY, 7, @now) THROW 59251, 'The start can be at most 7 days ahead.', 1;
            IF @fk = 'STAT' SELECT @Priority = 'STAT', @DurationDays = NULL;
            IF @DurationDays IS NOT NULL AND @DurationDays NOT BETWEEN 1 AND 90 THROW 59252, 'The duration must be 1 to 90 days.', 1;
            IF @DurationDays IS NOT NULL SET @end = DATEADD(DAY, @DurationDays, @StartAt);
            IF @fk <> 'STAT' AND EXISTS (SELECT 1 FROM dbo.IpdOrder WHERE AdmissionId = @AdmissionId AND OrderType = 'MED' AND Status = 'ACTIVE' AND Route = @Route
                       AND ((@ItemId IS NOT NULL AND ItemId = @ItemId) OR (@ItemId IS NULL AND DrugName = @DrugName))
                       AND (EndAt IS NULL OR EndAt > @StartAt))
            BEGIN
                SET @msg = @DrugName + N' (' + @Route + N') is already ordered and running: stop that order first to change the dose or frequency.';
                THROW 59253, @msg, 1;
            END
            -- 2572 (B1): the allergy status is recorded before the first medicine order (Hospital Settings IpdAllergyStatusRequired);
            -- 2628: not for a medicine prescribed at a doctor's visit
            IF ISNULL(@FromVisitRx, 0) = 0 AND (SELECT AllergyStatusRequired FROM dbo.fn_Ipd_GapSettings(@BranchId)) = 1
               AND (SELECT s.Recorded FROM dbo.IpdAdmission a CROSS APPLY dbo.fn_Ipd_AllergyStatus(a.PatientId) s WHERE a.AdmissionId = @AdmissionId) = 0
                THROW 59664, 'Record the patient''s allergy status first (banner > Allergies; tick "No known allergies" if none).', 1;
            -- 2572 (B1 / B2): a known allergy, a major interaction or the same medicine running needs the doctor's reason
            SELECT @AllergyOverride = NULLIF(LTRIM(RTRIM(@AllergyOverride)), N''), @InteractionOverride = NULLIF(LTRIM(RTRIM(@InteractionOverride)), N'');
            DECLARE @alert NVARCHAR(400) = (SELECT TOP 1 Message FROM dbo.fn_Ipd_MedAlerts(@CompanyId, @AdmissionId, @ItemId, @DrugName, NULL) WHERE Kind = 'ALLERGY');
            IF @alert IS NOT NULL AND @AllergyOverride IS NULL
            BEGIN SET @msg = @alert + N' Enter the reason to order it anyway.'; THROW 59665, @msg, 1; END
            SET @alert = (SELECT TOP 1 Message FROM dbo.fn_Ipd_MedAlerts(@CompanyId, @AdmissionId, @ItemId, @DrugName, NULL) WHERE Kind = 'DUPLICATE' OR (Kind = 'INTERACTION' AND Severity = 'MAJOR')
                          ORDER BY CASE WHEN Kind = 'INTERACTION' THEN 0 ELSE 1 END);
            IF @alert IS NOT NULL AND @InteractionOverride IS NULL
            BEGIN SET @msg = @alert + N' Enter the reason to order it anyway.'; THROW 59666, @msg, 1; END
        END
        ELSE IF @OrderType = 'SERVICE'
        BEGIN
            IF @st = 'BILL_FINAL' THROW 59254, 'The final bill is made: services cannot be ordered (cancel the bill first).', 1;
            SET @ServiceKind = UPPER(@ServiceKind);
            IF @ServiceKind = 'SERVICE'
                SELECT @serviceName = ServiceName FROM dbo.HospitalServiceMaster WHERE HospitalServiceId = @RefId AND BranchId = @BranchId AND IsActive = 1;
            ELSE IF @ServiceKind = 'PROCEDURE'
                SELECT @serviceName = ProcedureName FROM dbo.ProcedureMaster WHERE ProcedureId = @RefId AND BranchId = @BranchId AND IsActive = 1;
            IF @serviceName IS NULL THROW 59255, 'Choose the service or procedure.', 1;
            SET @Qty = ISNULL(@Qty, 1);
            IF @Qty <= 0 OR @Qty > 100 THROW 59256, 'The quantity must be 1 to 100.', 1;
        END
        ELSE IF @OrderType = 'DIET'
        BEGIN
            SET @DietType = NULLIF(LTRIM(RTRIM(@DietType)), N'');
            IF @DietType IS NULL THROW 59257, 'Choose the diet.', 1;
        END
        ELSE IF @Details IS NULL THROW 59258, 'Write the nursing instruction.', 1;

        INSERT dbo.IpdOrder (AdmissionId, OrderType, Priority, DoctorId, OrderedBy, OrderedAt, Source, ReadBack, CountersignDueAt, Status,
               ItemId, DrugName, Dose, Route, FrequencyCode, StartAt, EndAt, IsHighAlert, ServiceKind, RefId, ServiceName, Qty, DietType, Details, AllergyOverride, InteractionOverride)
        VALUES (@AdmissionId, @OrderType, @Priority, @DoctorId, @UserId, @now, @Source, ISNULL(@ReadBack, 0), @due, 'ACTIVE',
               CASE WHEN @OrderType = 'MED' THEN @ItemId END, CASE WHEN @OrderType = 'MED' THEN @DrugName END, CASE WHEN @OrderType = 'MED' THEN @Dose END,
               CASE WHEN @OrderType = 'MED' THEN @Route END, CASE WHEN @OrderType = 'MED' THEN @FrequencyCode END, CASE WHEN @OrderType = 'MED' THEN @StartAt END,
               @end, @high, CASE WHEN @OrderType = 'SERVICE' THEN @ServiceKind END, CASE WHEN @OrderType = 'SERVICE' THEN @RefId END, @serviceName,
               CASE WHEN @OrderType = 'SERVICE' THEN @Qty END, CASE WHEN @OrderType = 'DIET' THEN @DietType END, @Details,
               CASE WHEN @OrderType = 'MED' THEN @AllergyOverride END, CASE WHEN @OrderType = 'MED' THEN @InteractionOverride END);
        DECLARE @id INT = SCOPE_IDENTITY();
        -- one diet at a time: the new diet order replaces the running one
        IF @OrderType = 'DIET'
            UPDATE dbo.IpdOrder SET Status = 'COMPLETED', StoppedAt = @now, StoppedBy = @UserId, StopReason = N'Replaced by a new diet order'
            WHERE AdmissionId = @AdmissionId AND OrderType = 'DIET' AND Status = 'ACTIVE' AND OrderId <> @id;
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @id AS OrderId, @Source AS Source, @due AS CountersignDueAt, @high AS IsHighAlert;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO
