/* ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════
   2660  IPD > Nursing Station: critical LAB values of the admitted patients.
         - which result is critical: the existing LAB rule, dbo.ufn_LabCriticalOrderResults / dbo.ufn_LabCriticalEval (2202):
           the saved flag Critical / Panic, or a numeric value beyond the patient's Critical / Panic reference-range threshold
           (LabReferenceRangeMaster Tier 'Critical Value' / 'Panic Value'). Same as Report Entry, sign-off and LR-16.
         - when: once the result is submitted from Report Entry (ReportStatusId 2 Report Entry, 3 Validated, 5 Approved);
           a draft (1) or a re-collected sample (4) does not alert.
         - the patients: open IPD admissions of the branch, LAB orders of the admission (LabOrder.AdmissionId), wherever the
           sample is processed (own branch or the target branch of a transfer).
         - who sees it: the room-wise rule of 2659 (super admin / Administrator all, others their allotted rooms).
         - a nurse acknowledges it (IpdLabCriticalAck, with an optional note such as "Dr informed"); a changed value alerts again.
           The lab's own communication record (LabCriticalCommunication, 2202) is shown, not changed.
         Run after 2659. Re-runnable.
   ═══════════════════════════════════════════════════════════════════════════════════════════════════════════════ */
SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID('dbo.IpdLabCriticalAck', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.IpdLabCriticalAck (
        AckId            INT IDENTITY(1, 1) NOT NULL CONSTRAINT PK_IpdLabCriticalAck PRIMARY KEY,
        CompanyId        INT            NOT NULL,
        BranchId         INT            NOT NULL,
        AdmissionId      INT            NOT NULL,
        LabEntryDetailId INT            NOT NULL,
        LabOrderId       INT            NOT NULL,
        TestValue        NVARCHAR(100)  NOT NULL,     -- the value seen; a changed value alerts again
        Severity         VARCHAR(10)    NULL,
        Note             NVARCHAR(300)  NULL,
        AckBy            INT            NOT NULL,
        AckAt            DATETIME       NOT NULL CONSTRAINT DF_IpdLabCriticalAck_AckAt DEFAULT (GETDATE())
    );
    CREATE INDEX IX_IpdLabCriticalAck_Entry ON dbo.IpdLabCriticalAck (LabEntryDetailId, TestValue);
    CREATE INDEX IX_IpdLabCriticalAck_Adm ON dbo.IpdLabCriticalAck (AdmissionId);
END
GO

-- the critical results of the open admissions of a branch (submitted from Report Entry or later), with the nurse's acknowledgement
CREATE OR ALTER FUNCTION dbo.ufn_Ipd_LabCritical (@CompanyId INT, @BranchId INT)
RETURNS TABLE
AS RETURN
    SELECT a.AdmissionId, r.LabEntryDetailId, r.SampleId, r.LabOrderId, lo.BillNo, r.TestCode, r.TestName, r.ProfileName,
           r.TestValue, r.Unit, r.Severity, r.ThresholdDir, r.Threshold, r.SavedFlag, r.ReportStatusId, r.EnteredOn, r.ApprovedOn,
           ak.AckAt, ak.AckBy, ak.Note AS AckNote
    FROM dbo.IpdAdmission a
    JOIN dbo.LabOrder lo ON lo.AdmissionId = a.AdmissionId AND ISNULL(lo.IsActive, 1) = 1
    CROSS APPLY (SELECT DISTINCT CASE WHEN sc.IsTransferred = 1 THEN sc.TargetBranchID ELSE sc.BranchID END AS HoldBranch
                 FROM dbo.SampleCollection sc WHERE sc.Laborderid = lo.LabOrderId AND sc.Is_Active = 1 AND ISNULL(sc.Iscancelled, 0) = 0) hb
    CROSS APPLY dbo.ufn_LabCriticalOrderResults(hb.HoldBranch, lo.LabOrderId) r
    OUTER APPLY (SELECT TOP (1) k.AckAt, k.AckBy, k.Note FROM dbo.IpdLabCriticalAck k
                 WHERE k.LabEntryDetailId = r.LabEntryDetailId AND k.TestValue = LEFT(r.TestValue, 100) ORDER BY k.AckId DESC) ak
    WHERE a.CompanyId = @CompanyId AND a.BranchId = @BranchId AND a.IsOpen = 1
      AND a.Status IN ('ADMITTED', 'DISCHARGE_ADVISED', 'BILL_FINAL')
      AND r.IsCritical = 1 AND r.ReportStatusId IN (2, 3, 5);
GO

-- ── IPD > Nursing Station: the critical LAB values (not acknowledged + acknowledged today) of the station / all wards ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdLabCritical_List @CompanyId INT, @BranchId INT, @UserId INT, @StationId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ward INT = (SELECT WardId FROM dbo.NursingStationMaster WHERE NursingStationId = @StationId AND (BranchId = @BranchId OR BranchId IS NULL));
    DECLARE @all BIT = dbo.ufn_Ipd_SeesAllStations(@UserId, @BranchId);
    DECLARE @today DATE = CAST(GETDATE() AS DATE);

    SELECT c.LabEntryDetailId, c.AdmissionId, c.LabOrderId, c.BillNo, c.TestCode, c.TestName, c.ProfileName, c.TestValue, c.Unit,
           c.Severity, c.ThresholdDir, c.Threshold, c.ReportStatusId,
           CASE c.ReportStatusId WHEN 5 THEN 'Approved' WHEN 3 THEN 'Validated' ELSE 'Entered, not validated yet' END AS LabStage,
           c.EnteredOn, c.ApprovedOn, c.AckAt, au.FullName AS AckByName, c.AckNote,
           b.BedNumber, rm.RoomNumber, w.WardName, ad.IpNo,
           LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName,
           li.InformedName AS LabInformedName, li.InformedRole AS LabInformedRole, li.Mode AS LabInformedMode, li.InformedOn AS LabInformedOn,
           li.Outcome AS LabInformedOutcome
    FROM dbo.ufn_Ipd_LabCritical(@CompanyId, @BranchId) c
    JOIN dbo.IpdAdmission ad ON ad.AdmissionId = c.AdmissionId
    JOIN dbo.PatientMaster p ON p.PatientId = ad.PatientId
    LEFT JOIN dbo.BedMaster b ON b.BedId = ad.CurrentBedId
    LEFT JOIN dbo.RoomMaster rm ON rm.RoomId = b.RoomId
    LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
    LEFT JOIN dbo.Users au ON au.Id = c.AckBy
    OUTER APPLY (SELECT TOP (1) x.InformedName, x.InformedRole, x.Mode, x.InformedOn, x.Outcome FROM dbo.LabCriticalCommunication x
                 WHERE x.SamplecollectionID = c.SampleId AND x.IsActive = 1
                   AND (x.LabEntryDetailId IS NULL OR x.LabEntryDetailId = c.LabEntryDetailId)
                 ORDER BY CASE WHEN x.Outcome = 'INFORMED' THEN 0 ELSE 1 END, x.InformedOn DESC) li
    WHERE (@ward IS NULL OR b.WardId = @ward)
      AND (@all = 1 OR b.RoomId IN (SELECT RoomId FROM dbo.ufn_Ipd_MyRooms(@UserId, @BranchId)))
      AND (c.AckAt IS NULL OR c.AckAt >= @today)
    ORDER BY CASE WHEN c.AckAt IS NULL THEN 0 ELSE 1 END, CASE WHEN c.Severity = 'PANIC' THEN 0 ELSE 1 END, c.EnteredOn DESC;
END
GO

-- ── a nurse acknowledges a critical LAB value (the value as it is now) ──
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdLabCritical_Ack
    @CompanyId INT, @BranchId INT, @UserId INT, @LabEntryDetailId INT, @Note NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @adm INT, @order INT, @value NVARCHAR(100), @sev VARCHAR(10), @acked DATETIME;
    SELECT TOP (1) @adm = c.AdmissionId, @order = c.LabOrderId, @value = LEFT(c.TestValue, 100), @sev = c.Severity, @acked = c.AckAt
    FROM dbo.ufn_Ipd_LabCritical(@CompanyId, @BranchId) c WHERE c.LabEntryDetailId = @LabEntryDetailId;
    IF @adm IS NULL
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'This result is no longer a critical value of an admitted patient.' AS Error; RETURN; END
    IF dbo.ufn_Ipd_StationSeesAdmission(@UserId, @BranchId, @adm) = 0
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'This patient''s room is not allotted to you on the Nursing Station.' AS Error; RETURN; END
    IF @acked IS NOT NULL
    BEGIN SELECT CAST(0 AS BIT) AS Success, N'This critical value is already acknowledged.' AS Error; RETURN; END

    INSERT dbo.IpdLabCriticalAck (CompanyId, BranchId, AdmissionId, LabEntryDetailId, LabOrderId, TestValue, Severity, Note, AckBy)
    VALUES (@CompanyId, @BranchId, @adm, @LabEntryDetailId, @order, @value, @sev, NULLIF(LTRIM(RTRIM(@Note)), N''), @UserId);
    SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, SCOPE_IDENTITY() AS AckId;
END
GO

-- ── Web endpoints of IPD > Nursing Station (VIEW, as StationData) ──
DECLARE @page INT, @view INT;
SELECT @page = Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.NURSINGSTATION' AND CompanyId = 1;
SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
IF @page IS NOT NULL AND @view IS NOT NULL
BEGIN
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdClinical', @Action = N'StationLabCritical', @Source = 'SEED';
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'POST', @Controller = N'IpdClinical', @Action = N'AckLabCritical', @Source = 'SEED';
END
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
