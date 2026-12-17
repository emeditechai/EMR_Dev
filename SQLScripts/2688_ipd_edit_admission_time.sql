/*
    2688 - IPD Edit Admission: change the admission date and time

    usp_Api_IpdAdmission_Update (built from the deployed body) gets @AdmissionAt (NULL = unchanged), @AdmissionAtReason and
    @CanBackdate (IPD.ADMISSION > Backdate permission, as a new admission). The change is refused once the final bill is made
    or the patient is discharged; it must not be in the future, at most 30 minutes back without the Backdate permission and
    at most 7 days before the admission was entered, in the financial year of the IP number, before the first bed transfer
    and not after the first charge. The first bed move (IpdBedMovement 'ADMIT') starts at the new time, so bed days follow;
    the package is re-checked for the new date; old -> new time and the reason go to the status log (ADMIT_TIME).
    Safe to re-run.
*/
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdAdmission_Update
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT,
    @AdmissionType VARCHAR(20), @AdmissionSource VARCHAR(20), @ReferralDoctorId INT = NULL, @AdmittingDoctorId INT, @ConsultantDoctorId INT,
    @DepartmentId INT = NULL, @ProvisionalDiagnosis NVARCHAR(500) = NULL, @DiagnosisCode NVARCHAR(20) = NULL, @ReasonForAdmission NVARCHAR(500) = NULL,
    @ExpectedDischargeAt DATETIME = NULL, @TariffCategoryId INT, @PayerType VARCHAR(12), @PackageId INT = NULL, @Remarks NVARCHAR(1000) = NULL,
    @Payers NVARCHAR(MAX) = NULL, @Attendants NVARCHAR(MAX) = NULL, @IsMlc BIT = 0, @Mlc NVARCHAR(MAX) = NULL, @CanChangeTariff BIT = 0,
    @CanChangePackage BIT = 0, @PackageReason NVARCHAR(300) = NULL,
    @AdmissionAt DATETIME = NULL, @AdmissionAtReason NVARCHAR(300) = NULL, @CanBackdate BIT = 0   -- 2688: NULL = admission time unchanged
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT;   -- called inside another transaction: only this procedure's work is undone on a refusal
    DECLARE @msg NVARCHAR(600), @now DATETIME = GETDATE();
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        DECLARE @oldTc INT, @oldPayer VARCHAR(12), @open BIT, @admAt DATETIME, @oldTcName NVARCHAR(150), @newTcName NVARCHAR(150),
                @oldPkg INT, @oldDept INT, @oldCon INT, @oldAdm INT, @bed INT, @bill INT, @oldPt VARCHAR(20), @newPt VARCHAR(20);
        -- locked: a bill / transfer / charge cannot slip in between the checks and the save
        SELECT @oldTc = TariffCategoryId, @oldPayer = PayerType, @open = IsOpen, @admAt = AdmissionAt, @oldPkg = PackageId, @oldDept = DepartmentId,
               @oldCon = ConsultantDoctorId, @oldAdm = AdmittingDoctorId, @bed = CurrentBedId, @bill = BillId
        FROM dbo.IpdAdmission WITH (UPDLOCK, HOLDLOCK) WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId AND BranchId = @BranchId;
        IF @open IS NULL THROW 54201, 'The admission was not found in this branch.', 1;
        IF @open = 0 THROW 54202, 'The admission is closed and cannot be changed.', 1;
        IF @bill IS NOT NULL OR EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND Status = 'BILL_FINAL') THROW 54230, 'The final bill is made: cancel the bill to change the admission.', 1;

        -- 2688: the admission date and time. Locked once the final bill is made or the patient is discharged; the same limits as
        -- a new admission (not in the future, 30 minutes back without the Backdate permission, at most 7 days before it was
        -- entered); stays in the financial year of the IP number, before the first bed transfer and the first charge. Bed days
        -- are counted live from the admission time and the bed moves (fn_Ipd_BedDays), so they follow the change.
        DECLARE @oldAt DATETIME = @admAt, @atChanged BIT = 0, @created DATETIME, @firstMove DATETIME, @firstCharge DATETIME;
        IF @AdmissionAt IS NOT NULL SET @AdmissionAt = DATEADD(MINUTE, DATEDIFF(MINUTE, 0, @AdmissionAt), 0);   -- whole minutes
        IF @AdmissionAt IS NOT NULL AND DATEDIFF(MINUTE, @admAt, @AdmissionAt) <> 0
        BEGIN
            SELECT @created = CreatedDate FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId;
            IF EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND (DischargeAt IS NOT NULL OR Status IN ('BILL_FINAL', 'DISCHARGED')))
               OR EXISTS (SELECT 1 FROM dbo.IpdBill WHERE AdmissionId = @AdmissionId AND Status = 'FINAL')
               OR EXISTS (SELECT 1 FROM dbo.IpdDischarge WHERE AdmissionId = @AdmissionId AND Status = 'DISCHARGED')
                THROW 54237, 'The admission date and time cannot be changed: the final bill is made or the patient is discharged.', 1;
            IF NULLIF(LTRIM(RTRIM(@AdmissionAtReason)), N'') IS NULL THROW 54238, 'Enter the reason for changing the admission date and time.', 1;
            IF @AdmissionAt > DATEADD(MINUTE, 5, @now) THROW 54239, 'The admission date and time cannot be in the future.', 1;
            IF @AdmissionAt < DATEADD(MINUTE, -30, @created) AND ISNULL(@CanBackdate, 0) = 0
                THROW 54240, 'You are not allowed to set the admission date and time more than 30 minutes before the admission was entered (Backdate permission).', 1;
            IF @AdmissionAt < DATEADD(DAY, -7, @created) THROW 54241, 'The admission date and time can be at most 7 days before the admission was entered.', 1;
            IF CASE WHEN MONTH(@AdmissionAt) >= 4 THEN YEAR(@AdmissionAt) ELSE YEAR(@AdmissionAt) - 1 END <> CASE WHEN MONTH(@oldAt) >= 4 THEN YEAR(@oldAt) ELSE YEAR(@oldAt) - 1 END
                THROW 54242, 'The admission date must stay in the financial year of the IP number.', 1;
            SELECT @firstMove = MIN(x.At) FROM (SELECT ToAt AS At FROM dbo.IpdBedMovement WHERE AdmissionId = @AdmissionId AND MoveType = 'ADMIT'
                                                UNION ALL SELECT FromAt FROM dbo.IpdBedMovement WHERE AdmissionId = @AdmissionId AND MoveType <> 'ADMIT') x;
            IF @firstMove IS NOT NULL AND @AdmissionAt >= @firstMove
            BEGIN
                SET @msg = CONCAT(N'The admission date and time must be before the first bed transfer (', FORMAT(@firstMove, 'dd-MMM-yyyy hh:mm tt'), N').');
                THROW 54243, @msg, 1;
            END
            SELECT @firstCharge = MIN(ChargeAt) FROM dbo.IpdCharge WHERE AdmissionId = @AdmissionId AND Status = 'POSTED';
            IF @firstCharge IS NOT NULL AND @AdmissionAt > @firstCharge
            BEGIN
                SET @msg = CONCAT(N'The admission date and time cannot be after the first charge of the stay (', FORMAT(@firstCharge, 'dd-MMM-yyyy hh:mm tt'), N').');
                THROW 54244, @msg, 1;
            END
            SET @admAt = @AdmissionAt; SET @atChanged = 1;
        END
        SET @PackageId = NULLIF(@PackageId, 0);
        SET @AdmissionType = UPPER(@AdmissionType); SET @AdmissionSource = UPPER(@AdmissionSource); SET @PayerType = UPPER(@PayerType);
        IF @AdmissionType NOT IN ('ELECTIVE', 'EMERGENCY', 'DAYCARE', 'MATERNITY', 'TRANSFERIN') THROW 54203, 'Choose the admission type.', 1;
        IF @AdmissionSource NOT IN ('DIRECT', 'OPD', 'EMERGENCY', 'REFERRAL') THROW 54204, 'Choose the admission source.', 1;
        IF @PayerType NOT IN ('CASH', 'CORPORATE', 'INSURANCE', 'SCHEME') THROW 54205, 'Choose the payer.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.DoctorMaster WHERE DoctorId = @AdmittingDoctorId AND IsActive = 1 AND CompanyId = @CompanyId) THROW 54206, 'Choose the admitting doctor.', 1;
        IF @AdmittingDoctorId <> (SELECT AdmittingDoctorId FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId)
           AND NOT EXISTS (SELECT 1 FROM dbo.DoctorDepartmentMap m JOIN dbo.DepartmentMaster x ON x.DeptId = m.DeptId AND x.IsActive = 1 AND x.DeptType = 'IPD'
                           WHERE m.DoctorId = @AdmittingDoctorId AND m.IsActive = 1)
            THROW 54215, 'The admitting doctor must belong to an IPD department (Master > Doctor > departments of type IPD).', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.DoctorMaster WHERE DoctorId = @ConsultantDoctorId AND IsActive = 1 AND CompanyId = @CompanyId) THROW 54207, 'Choose the consultant (treating doctor).', 1;
        IF @ConsultantDoctorId <> (SELECT ConsultantDoctorId FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId)
           AND NOT EXISTS (SELECT 1 FROM dbo.DoctorDepartmentMap m JOIN dbo.DepartmentMaster x ON x.DeptId = m.DeptId AND x.IsActive = 1 AND x.DeptType = 'IPD'
                           WHERE m.DoctorId = @ConsultantDoctorId AND m.IsActive = 1)
            THROW 54216, 'The consultant (treating doctor) must belong to an IPD department (Master > Doctor > departments of type IPD).', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.TariffCategoryMaster WHERE TariffCategoryId = @TariffCategoryId AND IsActive = 1 AND CompanyId = @CompanyId AND (BranchId = @BranchId OR BranchId IS NULL))
            THROW 54208, 'Choose the tariff category.', 1;
        IF NULLIF(@DepartmentId, 0) IS NOT NULL AND ISNULL(@DepartmentId, 0) <> ISNULL((SELECT DepartmentId FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId), 0)
           AND NOT EXISTS (SELECT 1 FROM dbo.DepartmentMaster WHERE DeptId = @DepartmentId AND IsActive = 1 AND DeptType = 'IPD')
            THROW 54217, 'Choose an IPD department (Master > Department, type IPD).', 1;
        -- the bed must stay in a ward of the department (as at admission): a change of ward is a bed transfer
        IF ISNULL(NULLIF(@DepartmentId, 0), 0) <> ISNULL(@oldDept, 0) AND NULLIF(@DepartmentId, 0) IS NOT NULL AND @bed IS NOT NULL
           AND EXISTS (SELECT 1 FROM dbo.BedMaster b JOIN dbo.WardMaster w ON w.WardId = b.WardId WHERE b.BedId = @bed AND w.DepartmentId IS NOT NULL AND w.DepartmentId <> @DepartmentId)
            THROW 54234, 'The patient''s bed is in a ward of another department. Use Transfer Bed (with "update department") to move the patient to a bed of the new department.', 1;
        -- a package change re-prices the charges: it needs the Package permission (and a reason when a package is replaced or removed), as the Package button
        IF ISNULL(@PackageId, 0) <> ISNULL(@oldPkg, 0)
        BEGIN
            IF ISNULL(@CanChangePackage, 0) = 0 THROW 54235, 'You are not allowed to change the package of an admission (Package permission).', 1;
            IF @oldPkg IS NOT NULL AND NULLIF(LTRIM(RTRIM(@PackageReason)), N'') IS NULL THROW 54236, 'Enter the reason for changing the package.', 1;
        END
        IF @PackageId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.HospitalPackageMaster WHERE HospitalPackage_ID = @PackageId AND Branch_ID = @BranchId AND Status = 1 AND ISNULL(TotalPackageAmount, 0) > 0)
            AND ISNULL(@PackageId, 0) <> ISNULL((SELECT PackageId FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId), 0)
            THROW 54232, 'Choose an active package of this branch that has an amount.', 1;
        IF @TariffCategoryId <> @oldTc AND NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission a CROSS APPLY dbo.fn_Ipd_IcuDailyRate(@BranchId, a.CurrentBedId, @TariffCategoryId, CAST(GETDATE() AS DATE)) r2
                                                         WHERE a.AdmissionId = @AdmissionId) /* 2493 icu */
           AND NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission a CROSS APPLY dbo.fn_Ipd_BedRate(@BranchId, a.CurrentBedId, @TariffCategoryId, CAST(GETDATE() AS DATE)) r
                                                         WHERE a.AdmissionId = @AdmissionId AND a.CurrentBedId IS NOT NULL)
            THROW 54231, 'The patient''s bed has no rate in the new tariff category (Master > IPD > Bed / Room Tariff): add the rate first.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.TariffCategoryMaster WHERE TariffCategoryId = @TariffCategoryId
                       AND CASE @PayerType WHEN 'CASH' THEN CASE WHEN PatientCategory LIKE N'%Cash%' OR PatientCategory LIKE N'%Self%' OR PatientCategory LIKE N'%Staff%' OR PatientCategory LIKE N'%Employee%' THEN 1 ELSE 0 END
                                           WHEN 'CORPORATE' THEN CASE WHEN PatientCategory LIKE N'%Corporate%' THEN 1 ELSE 0 END
                                           WHEN 'INSURANCE' THEN CASE WHEN PatientCategory LIKE N'%Insurance%' OR PatientCategory LIKE N'%TPA%' THEN 1 ELSE 0 END
                                           ELSE CASE WHEN PatientCategory LIKE N'%Government%' OR PatientCategory LIKE N'%Scheme%' THEN 1 ELSE 0 END END = 1)
            THROW 54233, 'The tariff category does not belong to the chosen payer (Master > Tariff Category > Patient Category).', 1;
        IF (@TariffCategoryId <> @oldTc OR @PayerType <> @oldPayer) AND ISNULL(@CanChangeTariff, 0) = 0
            THROW 54209, 'You are not allowed to change the payer or tariff category of an admission (it re-prices the whole stay).', 1;
        IF @ExpectedDischargeAt IS NOT NULL AND @ExpectedDischargeAt <= @admAt THROW 54210, 'The expected discharge must be after the admission time.', 1;

        DECLARE @P TABLE (Seq INT IDENTITY(1,1), PayerType VARCHAR(12), InsuranceTpaId INT, CorporateId INT, SchemeId INT, PolicyNo NVARCHAR(60), MemberId NVARCHAR(60),
                          CardHolderName NVARCHAR(150), RelationToHolder NVARCHAR(50), PolicyValidTo DATE, EmployeeId NVARCHAR(60), CardFilePath NVARCHAR(400), Remarks NVARCHAR(300));
        IF ISJSON(@Payers) = 1
            INSERT @P (PayerType, InsuranceTpaId, CorporateId, SchemeId, PolicyNo, MemberId, CardHolderName, RelationToHolder, PolicyValidTo, EmployeeId, CardFilePath, Remarks)
            SELECT UPPER(j.PayerType), j.InsuranceTpaId, j.CorporateId, j.SchemeId, LEFT(NULLIF(j.PolicyNo, N''), 60), LEFT(NULLIF(j.MemberId, N''), 60), LEFT(NULLIF(j.CardHolderName, N''), 150),
                   LEFT(NULLIF(j.RelationToHolder, N''), 50), j.PolicyValidTo, LEFT(NULLIF(j.EmployeeId, N''), 60), LEFT(NULLIF(j.CardFilePath, N''), 400), LEFT(NULLIF(j.Remarks, N''), 300)
            FROM OPENJSON(@Payers) WITH (PayerType VARCHAR(12), InsuranceTpaId INT, CorporateId INT, SchemeId INT, PolicyNo NVARCHAR(100), MemberId NVARCHAR(100), CardHolderName NVARCHAR(200),
                                         RelationToHolder NVARCHAR(100), PolicyValidTo DATE, EmployeeId NVARCHAR(100), CardFilePath NVARCHAR(500), Remarks NVARCHAR(500)) j
            WHERE j.PayerType IN ('CORPORATE', 'INSURANCE', 'SCHEME');
        IF @PayerType <> 'CASH' AND NOT EXISTS (SELECT 1 FROM @P WHERE Seq = 1 AND PayerType = @PayerType) THROW 54211, 'Enter the payer details (insurance / TPA, corporate or scheme).', 1;
        IF @PayerType = 'INSURANCE' AND EXISTS (SELECT 1 FROM @P WHERE Seq = 1 AND (InsuranceTpaId IS NULL OR PolicyNo IS NULL)) THROW 54212, 'Choose the insurance / TPA and enter the policy number.', 1;
        IF @PayerType = 'CORPORATE' AND EXISTS (SELECT 1 FROM @P WHERE Seq = 1 AND CorporateId IS NULL) THROW 54213, 'Choose the corporate.', 1;
        IF @PayerType = 'SCHEME' AND EXISTS (SELECT 1 FROM @P WHERE Seq = 1 AND SchemeId IS NULL) THROW 54214, 'Choose the government scheme.', 1;
        -- 2577: the package is valid on the admission date and allowed for the payer
        IF @PackageId IS NOT NULL
           AND (ISNULL(@oldPkg, 0) <> @PackageId OR @PayerType <> @oldPayer OR @atChanged = 1
                OR EXISTS (SELECT 1 FROM @P n LEFT JOIN dbo.IpdAdmissionPayer o ON o.AdmissionId = @AdmissionId AND o.Seq = 1
                           WHERE n.Seq = 1 AND (ISNULL(n.InsuranceTpaId, 0) <> ISNULL(o.InsuranceTpaId, 0) OR ISNULL(n.CorporateId, 0) <> ISNULL(o.CorporateId, 0))))
        BEGIN
            DECLARE @pkgMsg NVARCHAR(400) = (SELECT c.Message FROM dbo.fn_Ipd_PackageCheck(@PackageId, @BranchId, CAST(@admAt AS DATE), @PayerType,
                                                (SELECT TOP 1 InsuranceTpaId FROM @P WHERE Seq = 1), (SELECT TOP 1 CorporateId FROM @P WHERE Seq = 1)) c);
            IF @pkgMsg IS NOT NULL THROW 60000, @pkgMsg, 1;
            DECLARE @fitMsg NVARCHAR(400) = (SELECT Message FROM dbo.fn_Ipd_PackageFits(@PackageId, (SELECT PatientId FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId), CAST(@admAt AS DATE), @PayerType));   -- 2633: age / gender / payer
            IF @fitMsg IS NOT NULL THROW 60020, @fitMsg, 1;
        END

        SELECT @oldPt = PriceType FROM dbo.fn_Ipd_PhPriceType(@AdmissionId);
        SELECT @oldTcName = Name FROM dbo.TariffCategoryMaster WHERE TariffCategoryId = @oldTc;
        SELECT @newTcName = Name FROM dbo.TariffCategoryMaster WHERE TariffCategoryId = @TariffCategoryId;
        UPDATE dbo.IpdAdmission SET AdmissionAt = @admAt, AdmissionType = @AdmissionType, AdmissionSource = @AdmissionSource, ReferralDoctorId = NULLIF(@ReferralDoctorId, 0),
               AdmittingDoctorId = @AdmittingDoctorId, ConsultantDoctorId = @ConsultantDoctorId, DepartmentId = NULLIF(@DepartmentId, 0),
               ProvisionalDiagnosis = NULLIF(LTRIM(RTRIM(@ProvisionalDiagnosis)), N''), DiagnosisCode = NULLIF(LTRIM(RTRIM(@DiagnosisCode)), N''),
               ReasonForAdmission = NULLIF(LTRIM(RTRIM(@ReasonForAdmission)), N''), ExpectedDischargeAt = @ExpectedDischargeAt, TariffCategoryId = @TariffCategoryId,
               PayerType = @PayerType, PackageId = @PackageId, IsMlc = ISNULL(@IsMlc, 0), Remarks = NULLIF(LTRIM(RTRIM(@Remarks)), N''), ModifiedBy = @UserId, ModifiedDate = @now
        WHERE AdmissionId = @AdmissionId;

        IF @atChanged = 1
        BEGIN
            UPDATE dbo.IpdBedMovement SET FromAt = @admAt WHERE AdmissionId = @AdmissionId AND MoveType = 'ADMIT';   -- the first bed starts with the stay
            INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
            VALUES (@AdmissionId, 'ADMIT_TIME', CONCAT(N'Admission date and time ', FORMAT(@oldAt, 'dd-MMM-yyyy hh:mm tt'), N' → ', FORMAT(@admAt, 'dd-MMM-yyyy hh:mm tt'),
                    N': ', LEFT(LTRIM(RTRIM(@AdmissionAtReason)), 300)), @UserId);
        END

        DELETE dbo.IpdAdmissionPayer WHERE AdmissionId = @AdmissionId;
        INSERT dbo.IpdAdmissionPayer (AdmissionId, Seq, PayerType, InsuranceTpaId, CorporateId, SchemeId, PolicyNo, MemberId, CardHolderName, RelationToHolder, PolicyValidTo, EmployeeId, CardFilePath, Remarks)
        SELECT @AdmissionId, ROW_NUMBER() OVER (ORDER BY Seq), PayerType, InsuranceTpaId, CorporateId, SchemeId, PolicyNo, MemberId, CardHolderName, RelationToHolder, PolicyValidTo, EmployeeId, CardFilePath, Remarks
        FROM @P WHERE @PayerType <> 'CASH' OR Seq > 1;

        DELETE dbo.IpdAttendant WHERE AdmissionId = @AdmissionId;
        IF ISJSON(@Attendants) = 1
            INSERT dbo.IpdAttendant (AdmissionId, Name, Relation, Phone, Address, IdTypeId, IdNumber, IsPrimary, PassNo)
            SELECT @AdmissionId, LEFT(LTRIM(RTRIM(j.Name)), 150), LEFT(NULLIF(j.Relation, N''), 50), LEFT(NULLIF(j.Phone, N''), 20), LEFT(NULLIF(j.Address, N''), 400),
                   NULLIF(j.IdTypeId, 0), LEFT(NULLIF(j.IdNumber, N''), 60), ISNULL(j.IsPrimary, 0), LEFT(NULLIF(j.PassNo, N''), 30)
            FROM OPENJSON(@Attendants) WITH (Name NVARCHAR(200), Relation NVARCHAR(100), Phone NVARCHAR(40), Address NVARCHAR(500), IdTypeId INT, IdNumber NVARCHAR(100), IsPrimary BIT, PassNo NVARCHAR(60)) j
            WHERE NULLIF(LTRIM(RTRIM(j.Name)), N'') IS NOT NULL;

        -- 2572 (C1): a medico-legal case needs the nature of the case and who brought the patient
        IF ISNULL(@IsMlc, 0) = 1 AND (ISJSON(@Mlc) <> 1 OR NULLIF(LTRIM(RTRIM(JSON_VALUE(@Mlc, '$.Nature'))), N'') IS NULL
                                       OR NULLIF(LTRIM(RTRIM(JSON_VALUE(@Mlc, '$.BroughtBy'))), N'') IS NULL)
            THROW 59660, 'Medico-legal case: enter the nature of the case and who brought the patient (the police intimation can follow, before the final bill).', 1;
        IF ISNULL(@IsMlc, 0) = 1
        BEGIN
            DECLARE @mj NVARCHAR(MAX) = CASE WHEN ISJSON(@Mlc) = 1 THEN @Mlc ELSE N'{}' END;
            IF NOT EXISTS (SELECT 1 FROM dbo.IpdMlc WHERE AdmissionId = @AdmissionId) INSERT dbo.IpdMlc (AdmissionId) VALUES (@AdmissionId);
            UPDATE m SET MlcNo = LEFT(NULLIF(j.MlcNo, N''), 40), Nature = LEFT(NULLIF(j.Nature, N''), 40), IncidentAt = j.IncidentAt, IncidentPlace = LEFT(NULLIF(j.IncidentPlace, N''), 200),
                   BroughtBy = LEFT(NULLIF(j.BroughtBy, N''), 150), BroughtByPhone = LEFT(NULLIF(j.BroughtByPhone, N''), 20), PoliceStation = LEFT(NULLIF(j.PoliceStation, N''), 150),
                   OfficerName = LEFT(NULLIF(j.OfficerName, N''), 150), InformedAt = j.InformedAt, Remarks = LEFT(NULLIF(j.Remarks, N''), 500), ModifiedBy = @UserId, ModifiedDate = @now
            FROM dbo.IpdMlc m
            CROSS APPLY OPENJSON(@mj) WITH (MlcNo NVARCHAR(100), Nature NVARCHAR(100), IncidentAt DATETIME, IncidentPlace NVARCHAR(300), BroughtBy NVARCHAR(200), BroughtByPhone NVARCHAR(40),
                                           PoliceStation NVARCHAR(200), OfficerName NVARCHAR(200), InformedAt DATETIME, Remarks NVARCHAR(600)) j
            WHERE m.AdmissionId = @AdmissionId;
        END
        -- an MLC record is never deleted (medico-legal); un-ticking only clears the flag

        -- dependencies of the change (SQLScripts/2476)
        DECLARE @tariffRepriced INT = 0, @tariffKept INT = 0, @phRepriced INT = 0;
        IF ISNULL(@PackageId, 0) <> ISNULL(@oldPkg, 0) EXEC dbo.usp_Ipd_ApplyPackageFlags @AdmissionId = @AdmissionId;
        IF @TariffCategoryId <> @oldTc
            EXEC dbo.usp_Ipd_RepriceTariff @AdmissionId = @AdmissionId, @Repriced = @tariffRepriced OUTPUT, @Kept = @tariffKept OUTPUT;
        SELECT @newPt = PriceType FROM dbo.fn_Ipd_PhPriceType(@AdmissionId);
        IF @newPt <> @oldPt EXEC dbo.usp_Ipd_RepricePharmacy @AdmissionId = @AdmissionId, @CompanyId = @CompanyId, @Repriced = @phRepriced OUTPUT;
        IF ISNULL(@PackageId, 0) <> ISNULL(@oldPkg, 0)
            INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
            VALUES (@AdmissionId, 'PACKAGE', CONCAT(N'Package ', ISNULL((SELECT Package_Name FROM dbo.HospitalPackageMaster WHERE HospitalPackage_ID = @oldPkg), N'none'), N' → ',
                    ISNULL((SELECT Package_Name FROM dbo.HospitalPackageMaster WHERE HospitalPackage_ID = @PackageId), N'none'), N' (edit admission)',
                    ISNULL(N': ' + NULLIF(LTRIM(RTRIM(@PackageReason)), N''), N'')), @UserId);

        INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
        VALUES (@AdmissionId, 'EDIT', CONCAT(N'Admission details updated',
                CASE WHEN @TariffCategoryId <> @oldTc THEN N'; tariff category ' + ISNULL(@oldTcName, N'?') + N' → ' + ISNULL(@newTcName, N'?') END,
                CASE WHEN @PayerType <> @oldPayer THEN N'; payer ' + @oldPayer + N' → ' + @PayerType END,
                CASE WHEN @ConsultantDoctorId <> @oldCon THEN N'; consultant ' + ISNULL((SELECT FullName FROM dbo.DoctorMaster WHERE DoctorId = @oldCon), N'?') + N' → ' + ISNULL((SELECT FullName FROM dbo.DoctorMaster WHERE DoctorId = @ConsultantDoctorId), N'?') END,
                CASE WHEN @AdmittingDoctorId <> @oldAdm THEN N'; admitting doctor ' + ISNULL((SELECT FullName FROM dbo.DoctorMaster WHERE DoctorId = @oldAdm), N'?') + N' → ' + ISNULL((SELECT FullName FROM dbo.DoctorMaster WHERE DoctorId = @AdmittingDoctorId), N'?') END,
                CASE WHEN ISNULL(NULLIF(@DepartmentId, 0), 0) <> ISNULL(@oldDept, 0) THEN N'; department ' + ISNULL((SELECT DeptName FROM dbo.DepartmentMaster WHERE DeptId = @oldDept), N'none') + N' → ' + ISNULL((SELECT DeptName FROM dbo.DepartmentMaster WHERE DeptId = NULLIF(@DepartmentId, 0)), N'none') END,
                CASE WHEN @tariffRepriced + @tariffKept > 0 THEN CONCAT(N'; ', @tariffRepriced, N' charge(s) re-priced to the new tariff', CASE WHEN @tariffKept > 0 THEN CONCAT(N', ', @tariffKept, N' kept (edited rate or no rate in the new tariff)') END) END,
                CASE WHEN @phRepriced > 0 THEN CONCAT(N'; ', @phRepriced, N' pharmacy line(s) re-priced for the new payer') END), @UserId);
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @AdmissionId AS AdmissionId,
               @tariffRepriced AS TariffRepriced, @tariffKept AS TariffKept, @phRepriced AS PharmacyRepriced,
               CAST(CASE WHEN ISNULL(@PackageId, 0) <> ISNULL(@oldPkg, 0) THEN 1 ELSE 0 END AS BIT) AS PackageChanged, @atChanged AS AdmissionAtChanged;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO
