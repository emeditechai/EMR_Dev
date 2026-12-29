-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
-- 2720  IPD > Discharge: the standard flow of a death
--   Death declared (date and time of death, declaring doctor) -> death record / cause of death (MCCD Form 4) -> clearances
--   (nursing = last offices) -> final bill -> settlement -> death summary signed -> body handed over (gate pass) -> bed cleaning.
--   IpdDischarge  + DeathDeclaredAt, HandedOverIdProof, PoliceRelease
--   Advise        a death needs its date and time; no planned discharge
--   Death         orders, infusions, devices, consults, escalations and restraint end at the time of death
--   GatePass      body: relation, phone and ID proof of the receiver; medico-legal: the police release
--   CancelAdvice  FIX: the patient was left marked deceased when the death was cancelled
--   Workflow / RecordGaps   no allergy or medication reconciliation step after a death; the steps carry the names of a death
--   The procedures are patched from their live text (nothing else in them changes). Safe to re-run.
-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.IpdDischarge', 'DeathDeclaredAt') IS NULL ALTER TABLE dbo.IpdDischarge ADD DeathDeclaredAt DATETIME NULL;
IF COL_LENGTH('dbo.IpdDischarge', 'HandedOverIdProof') IS NULL ALTER TABLE dbo.IpdDischarge ADD HandedOverIdProof NVARCHAR(100) NULL;
IF COL_LENGTH('dbo.IpdDischarge', 'PoliceRelease') IS NULL ALTER TABLE dbo.IpdDischarge ADD PoliceRelease NVARCHAR(200) NULL;
GO
-- deaths recorded before this script: the time of death of their record
UPDATE d SET DeathDeclaredAt = r.DeathAt
FROM dbo.IpdDischarge d JOIN dbo.IpdDeathRecord r ON r.DischargeId = d.DischargeId AND r.IsActive = 1
WHERE d.DischargeType = 'DEATH' AND d.DeathDeclaredAt IS NULL;
GO

SET XACT_ABORT ON;
SET NOCOUNT ON;
DECLARE @p TABLE (Id INT IDENTITY PRIMARY KEY, Obj SYSNAME NOT NULL, F NVARCHAR(MAX) NOT NULL, T NVARCHAR(MAX) NOT NULL, What NVARCHAR(100) NOT NULL);
INSERT @p VALUES (N'usp_Api_IpdDischarge_Advise',
N'@TransferTo NVARCHAR(300) = NULL',
N'@TransferTo NVARCHAR(300) = NULL, @DeathAt DATETIME = NULL',
N'time of death');
INSERT @p VALUES (N'usp_Api_IpdDischarge_Advise',
N'        DECLARE @id INT, @oldType VARCHAR(12);',
N'        -- 2720: a death is declared with its date and time; it has no planned discharge
        IF @DischargeType <> ''DEATH'' SET @DeathAt = NULL;
        ELSE
        BEGIN
            SET @PlannedAt = NULL;
            IF @DeathAt IS NULL OR @DeathAt < @admAt OR @DeathAt > DATEADD(MINUTE, 5, @now) THROW 58413, ''Enter the date and time of death (after the admission, not in the future).'', 1;
            IF EXISTS (SELECT 1 FROM dbo.IpdDeathRecord WHERE AdmissionId = @AdmissionId AND IsActive = 1 AND DATEDIFF(MINUTE, DeathAt, @DeathAt) <> 0)
                THROW 58414, ''The death record is already made: correct the date and time of death there (Death record > Correct).'', 1;
        END
        DECLARE @id INT, @oldType VARCHAR(12);',
N'death rules');
INSERT @p VALUES (N'usp_Api_IpdDischarge_Advise',
N'PlannedAt, AdviceRemarks, TransferTo, CreatedBy)',
N'PlannedAt, AdviceRemarks, TransferTo, DeathDeclaredAt, CreatedBy)',
N'insert column');
INSERT @p VALUES (N'usp_Api_IpdDischarge_Advise',
N'NULLIF(LTRIM(RTRIM(@TransferTo)), N''''), @UserId);',
N'NULLIF(LTRIM(RTRIM(@TransferTo)), N''''), @DeathAt, @UserId);',
N'insert value');
INSERT @p VALUES (N'usp_Api_IpdDischarge_Advise',
N'TransferTo = NULLIF(LTRIM(RTRIM(@TransferTo)), N''''), ModifiedBy',
N'TransferTo = NULLIF(LTRIM(RTRIM(@TransferTo)), N''''), DeathDeclaredAt = @DeathAt, ModifiedBy',
N'update');
INSERT @p VALUES (N'usp_Api_IpdDischarge_Advise',
N'CONCAT(N''Discharge advised ('', @DischargeType, N'')'',',
N'CONCAT(CASE WHEN @DischargeType = ''DEATH'' THEN N''Death declared, time of death '' + FORMAT(@DeathAt, ''dd-MMM-yyyy HH:mm'') ELSE CONCAT(N''Discharge advised ('', @DischargeType, N'')'') END,',
N'log');
INSERT @p VALUES (N'usp_Api_IpdDischarge_Advise',
N'CONCAT(N''Discharge advice changed ('', @DischargeType, N'')'',',
N'CONCAT(N''Discharge advice changed ('', @DischargeType, N'')'', CASE WHEN @DeathAt IS NOT NULL THEN N'', time of death '' + FORMAT(@DeathAt, ''dd-MMM-yyyy HH:mm'') ELSE N'''' END,',
N'log of a change');
INSERT @p VALUES (N'usp_Api_IpdDischarge_CancelAdvice',
N'        IF @status = ''DISCHARGE_ADVISED''
',
N'        -- 2720: the death was cancelled with its record: the patient is not deceased
        DELETE dbo.PatientDeceased WHERE AdmissionId = @AdmissionId;
        IF @status = ''DISCHARGE_ADVISED''
',
N'patient no longer deceased');
INSERT @p VALUES (N'usp_Api_IpdDischarge_Death',
N'                SET @live = CAST(SCOPE_IDENTITY() AS INT);
',
N'                SET @live = CAST(SCOPE_IDENTITY() AS INT);
                -- 2720: what runs on the patient ends at the time of death (doses due before it can still be charted)
                UPDATE dbo.IpdOrder SET Status = ''STOPPED'', StoppedAt = CASE WHEN ISNULL(StartAt, OrderedAt) > @DeathAt THEN ISNULL(StartAt, OrderedAt) ELSE @DeathAt END, StoppedBy = @UserId, StopReason = N''Patient died'' WHERE AdmissionId = @AdmissionId AND Status = ''ACTIVE'';
                UPDATE dbo.IpdIcuInfusion SET Status = ''STOPPED'', StopAt = CASE WHEN StartAt > @DeathAt THEN StartAt ELSE @DeathAt END, StopReason = N''Patient died'' WHERE AdmissionId = @AdmissionId AND Status = ''RUNNING'';
                UPDATE dbo.IpdIcuDevice SET StopAt = CASE WHEN StartAt > @DeathAt THEN StartAt ELSE @DeathAt END, ModifiedBy = @UserId, ModifiedDate = @now WHERE AdmissionId = @AdmissionId AND Status = ''ACTIVE'' AND StopAt IS NULL;
                UPDATE dbo.IpdCrossConsult SET Status = ''CANCELLED'', CancelledBy = @UserId, CancelReason = N''Patient died'' WHERE AdmissionId = @AdmissionId AND Status = ''REQUESTED'';
                UPDATE dbo.IpdEscalation SET Status = ''CLOSED'', ClosedBy = @UserId, ClosedAt = @now, CloseNote = N''Patient died'' WHERE AdmissionId = @AdmissionId AND Status <> ''CLOSED'';
                UPDATE dbo.IpdRestraint SET Status = ''ENDED'', EndAt = CASE WHEN StartAt > @DeathAt THEN StartAt ELSE @DeathAt END, EndReason = N''Patient died'', EndedBy = @UserId WHERE AdmissionId = @AdmissionId AND Status = ''ACTIVE'';
',
N'orders end at death');
INSERT @p VALUES (N'usp_Api_IpdDischarge_Death',
N'        INSERT dbo.IpdStatusLog (AdmissionId, Action, FromStatus, ToStatus, Remarks, CreatedBy)
        VALUES (@AdmissionId, ''DEATH_RECORD''',
N'        IF NULLIF(LTRIM(RTRIM(@VoidReason)), N'''') IS NULL
            UPDATE dbo.IpdDischarge SET DeathDeclaredAt = @DeathAt WHERE DischargeId = @id;   -- 2720: one time of death
        INSERT dbo.IpdStatusLog (AdmissionId, Action, FromStatus, ToStatus, Remarks, CreatedBy)
        VALUES (@AdmissionId, ''DEATH_RECORD''',
N'one time of death');
INSERT @p VALUES (N'usp_Api_IpdDischarge_GatePass',
N'@StaleBillReason NVARCHAR(300) = NULL
',
N'@StaleBillReason NVARCHAR(300) = NULL,
    @HandedOverIdProof NVARCHAR(100) = NULL, @PoliceRelease NVARCHAR(200) = NULL
',
N'parameters');
INSERT @p VALUES (N'usp_Api_IpdDischarge_GatePass',
N'            THROW 58505, ''The discharge summary must be signed',
N'            IF @type = ''DEATH'' THROW 58505, ''The death summary must be signed by the consultant before the body is handed over.'', 1; ELSE THROW 58505, ''The discharge summary must be signed',
N'death summary message');
INSERT @p VALUES (N'usp_Api_IpdDischarge_GatePass',
N'        DECLARE @no NVARCHAR(40);
',
N'        -- 2720: a body is released to an identified person; in a medico-legal death only with the police release
        SET @HandedOverIdProof = NULLIF(LTRIM(RTRIM(@HandedOverIdProof)), N''''); SET @PoliceRelease = NULLIF(LTRIM(RTRIM(@PoliceRelease)), N'''');
        IF @type = ''DEATH''
        BEGIN
            IF NULLIF(LTRIM(RTRIM(@HandedOverRelation)), N'''') IS NULL THROW 58513, ''Enter the relation of the person receiving the body (or Police).'', 1;
            IF NULLIF(LTRIM(RTRIM(@HandedOverPhone)), N'''') IS NULL THROW 58514, ''Enter the phone of the person receiving the body.'', 1;
            IF @HandedOverIdProof IS NULL THROW 58515, ''Enter the ID proof (type and number) of the person receiving the body.'', 1;
            IF @PoliceRelease IS NULL AND EXISTS (SELECT 1 FROM dbo.IpdDeathRecord r JOIN dbo.IpdAdmission a ON a.AdmissionId = r.AdmissionId
                                                  WHERE r.DeathId = @death AND (r.PoliceIntimated = 1 OR r.PostMortem = 1 OR a.IsMlc = 1 OR r.MannerOfDeath <> ''NATURAL''))
                THROW 58516, ''Medico-legal death: enter the police release (NOC / inquest no. and the officer) before the body is handed over.'', 1;
        END
        ELSE SELECT @HandedOverIdProof = NULL, @PoliceRelease = NULL;

        DECLARE @no NVARCHAR(40);
',
N'body handover rules');
INSERT @p VALUES (N'usp_Api_IpdDischarge_GatePass',
N'GatePassRemarks = NULLIF(LTRIM(RTRIM(@Remarks)), N''''),',
N'GatePassRemarks = NULLIF(LTRIM(RTRIM(@Remarks)), N''''), HandedOverIdProof = @HandedOverIdProof, PoliceRelease = @PoliceRelease,',
N'saved');
INSERT @p VALUES (N'fn_Ipd_RecordGaps',
N'r.Stage = ''ADMISSION'' AND r.Status = ''ACTIVE'')',
N'r.Stage = ''ADMISSION'' AND r.Status = ''ACTIVE'')
      AND NOT EXISTS (SELECT 1 FROM dbo.IpdDischarge dd WHERE dd.AdmissionId = @AdmissionId AND dd.Status <> ''CANCELLED'' AND dd.DischargeType = ''DEATH'')   -- 2720: not asked after a death',
N'no reconciliation after a death');
INSERT @p VALUES (N'usp_Api_IpdWorkflow_Get',
N'    IF @allergyReq = 1 OR @allergyOk = 1
',
N'    DECLARE @died BIT = CASE WHEN @advised = 1 AND @dtype = ''DEATH'' THEN 1 ELSE 0 END;   -- 2720: the steps of a death
    IF (@allergyReq = 1 AND @died = 0) OR @allergyOk = 1
',
N'no allergy step after a death');
INSERT @p VALUES (N'usp_Api_IpdWorkflow_Get',
N'    INSERT @s VALUES (130, ''CARE'', ''MED_RECON'',',
N'    IF @died = 0 OR EXISTS (SELECT 1 FROM dbo.IpdMedRecon WHERE AdmissionId = @AdmissionId AND Stage = ''ADMISSION'' AND Status = ''ACTIVE'')
    INSERT @s VALUES (130, ''CARE'', ''MED_RECON'',',
N'no reconciliation step');
INSERT @p VALUES (N'usp_Api_IpdWorkflow_Get',
N'''ADVICE'', N''Discharge advised'',',
N'''ADVICE'', CASE WHEN @died = 1 THEN N''Death declared'' ELSE N''Discharge advised'' END,',
N'declared');
INSERT @p VALUES (N'usp_Api_IpdWorkflow_Get',
N'WHEN ''NURSING'' THEN N''Nursing clearance'' ELSE',
N'WHEN ''NURSING'' THEN CASE WHEN @died = 1 THEN N''Nursing clearance (last offices)'' ELSE N''Nursing clearance'' END ELSE',
N'last offices');
INSERT @p VALUES (N'usp_Api_IpdWorkflow_Get',
N'''SUMMARY'', N''Discharge summary signed by the consultant'',',
N'''SUMMARY'', CASE WHEN @died = 1 THEN N''Death summary signed by the consultant'' ELSE N''Discharge summary signed by the consultant'' END,',
N'death summary');
INSERT @p VALUES (N'usp_Api_IpdWorkflow_Get',
N'(265, ''DISCHARGE'', ''DEATH'', N''Death recorded (cause, certifying doctor)''',
N'(215, ''DISCHARGE'', ''DEATH'', N''Death record: cause of death certified (MCCD)''',
N'record right after the declaration');
INSERT @p VALUES (N'usp_Api_IpdWorkflow_Get',
N'''GATEPASS'', N''Gate pass issued'',',
N'''GATEPASS'', CASE WHEN @died = 1 THEN N''Body handed over (gate pass)'' ELSE N''Gate pass issued'' END,',
N'body handover');
INSERT @p VALUES (N'usp_Api_IpdDischarge_Board',
N'd.IsCreditDischarge, d.CreditAmount, a.IpNo,',
N'd.IsCreditDischarge, d.CreditAmount, d.DeathDeclaredAt, st.DeathId, a.IpNo,',
N'death on the board');

UPDATE @p SET F = REPLACE(F, NCHAR(13), N''), T = REPLACE(T, NCHAR(13), N'');
DECLARE @obj SYSNAME, @d NVARCHAR(MAX), @d0 NVARCHAR(MAX), @id INT, @f NVARCHAR(MAX), @t NVARCHAR(MAX), @msg NVARCHAR(400), @c INT;
BEGIN TRAN;
DECLARE o CURSOR LOCAL STATIC FOR SELECT Obj FROM @p GROUP BY Obj ORDER BY MIN(Id);
OPEN o; FETCH NEXT FROM o INTO @obj;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @d = (SELECT REPLACE(definition, NCHAR(13), N'') FROM sys.sql_modules WHERE object_id = OBJECT_ID(N'dbo.' + @obj));
    IF @d IS NULL BEGIN SET @msg = N'2720: dbo.' + @obj + N' is missing.'; THROW 51000, @msg, 1; END
    SET @d0 = @d; SET @id = 0;
    WHILE 1 = 1
    BEGIN
        SELECT TOP (1) @id = Id, @f = F, @t = T FROM @p WHERE Obj = @obj AND Id > @id ORDER BY Id;
        IF @@ROWCOUNT = 0 BREAK;
        IF CHARINDEX(@t, @d) > 0 CONTINUE;   -- already applied
        SET @c = (DATALENGTH(@d) - DATALENGTH(REPLACE(@d, @f, N''))) / DATALENGTH(@f);
        IF @c <> 1
        BEGIN
            SET @msg = CONCAT(N'2720: dbo.', @obj, N' is not the expected version (', (SELECT What FROM @p WHERE Id = @id), N', found ', @c, N' times) - nothing changed.');
            THROW 51000, @msg, 1;
        END
        SET @d = REPLACE(@d, @f, @t);
    END
    IF @d = @d0 PRINT N'2720: ' + @obj + N' - already applied.';
    ELSE
    BEGIN
        IF @d NOT LIKE N'%CREATE OR ALTER%' SET @d = STUFF(@d, CHARINDEX(N'CREATE', @d), 6, N'CREATE OR ALTER');
        EXEC sys.sp_executesql @d;
        PRINT N'2720: ' + @obj + N' - updated.';
    END
    FETCH NEXT FROM o INTO @obj;
END
CLOSE o; DEALLOCATE o;
COMMIT;
PRINT '2720 IPD death flow - done.';
GO
