-- ============================================================================================================
-- 2731  LAB > Sample Collection: "Samples with phlebotomists" section, and the setting that shows it
--
--   HospitalSettings.ShowSamplesWithPhlebotomist (Hospital Settings > LAB > Phlebotomist App, per branch, default 1 = Yes).
--     It works only when "Is Phlebotomist App Required" is Yes for the branch.
--   usp_SampleCollection_WithPhlebotomists  the tests each phlebotomist is holding now: collected on a home visit whose
--     status is COLLECTED, not handed over to the lab yet. One row per test, whatever the date filter of the page.
--     When a visit could not collect every tube, the rest is collected on a second visit (ParentVisitId) of the same
--     booking, perhaps by another phlebotomist: each tube is listed under the visit it was collected on.
--   fn_LabHomeCollectedTubes  the collected tubes of one booking: the visit each was collected on, and whether the lab has
--     it (that visit is handed over). Used here and by 2732.
--   Read only. Run after 2396. Re-runnable.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
IF COL_LENGTH('dbo.HospitalSettings', 'ShowSamplesWithPhlebotomist') IS NULL
    ALTER TABLE dbo.HospitalSettings ADD ShowSamplesWithPhlebotomist BIT NOT NULL
        CONSTRAINT DF_HospitalSettings_ShowSamplesWithPhlebotomist DEFAULT (1);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_LabHomeVisit_Collected' AND object_id = OBJECT_ID('dbo.LabHomeVisit'))
    CREATE INDEX IX_LabHomeVisit_Collected ON dbo.LabHomeVisit (BranchId, LabOrderId) INCLUDE (PhlebotomistId, Status) WHERE Status = 'COLLECTED';
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_LabHomeVisit_LabOrder' AND object_id = OBJECT_ID('dbo.LabHomeVisit'))
    CREATE INDEX IX_LabHomeVisit_LabOrder ON dbo.LabHomeVisit (LabOrderId, VisitId) INCLUDE (Status, PhlebotomistId, HandoverId);
GO

-- The collected tubes (CollectionstatusID 2) of a booking, one row per test:
--   VisitId   the home visit it was collected on: the app saves the tube and the visit's COLLECTED event together, so it is the
--             first such event at or just after the time the tube was last marked collected. NULL = not collected by the app.
--   WithLab   1 = the lab has it: its visit is handed over; or it was collected at the lab desk, which is possible only
--             after a visit of the booking was handed over. 0 = not handed over yet.
CREATE OR ALTER FUNCTION dbo.fn_LabHomeCollectedTubes (@LabOrderId INT)
RETURNS TABLE
AS
RETURN
    SELECT sc.samplecollectionID AS SampleCollectionId, ov.VisitId, ov.CollectedAt,
           CAST(CASE WHEN ov.VisitId IS NOT NULL THEN ov.HandedOver
                     WHEN EXISTS (SELECT 1 FROM dbo.LabHomeVisit h WHERE h.LabOrderId = @LabOrderId AND h.Status IN ('HANDED_OVER', 'RECEIVED')) THEN 1
                     ELSE 0 END AS BIT) AS WithLab
      FROM dbo.SampleCollection sc
      OUTER APPLY (SELECT TOP 1 l.ChangedOn FROM dbo.LabSampleStatusLog l
                    WHERE l.SampleCollectionId = sc.samplecollectionID AND l.ToStatusId = 2 ORDER BY l.ChangedOn DESC, l.LogId DESC) lg
      OUTER APPLY (SELECT TOP 1 e.VisitId, CASE WHEN v.Status IN ('HANDED_OVER', 'RECEIVED') THEN 1 ELSE 0 END AS HandedOver,
                          CASE WHEN e.DeviceTime <= e.ServerTime AND e.DeviceTime >= DATEADD(DAY, -1, e.ServerTime) THEN e.DeviceTime ELSE e.ServerTime END AS CollectedAt
                     FROM dbo.LabHomeVisitEvent e JOIN dbo.LabHomeVisit v ON v.VisitId = e.VisitId
                    WHERE v.LabOrderId = @LabOrderId AND e.Status = 'COLLECTED'
                      AND (lg.ChangedOn IS NULL OR (e.ServerTime >= DATEADD(SECOND, -1, lg.ChangedOn) AND e.ServerTime < DATEADD(MINUTE, 5, lg.ChangedOn)))
                    ORDER BY e.ServerTime, e.VisitEventId) ov
     WHERE sc.Laborderid = @LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0 AND sc.CollectionstatusID = 2;
GO

CREATE OR ALTER PROCEDURE dbo.usp_SampleCollection_WithPhlebotomists
    @BranchId  INT,
    @CreatedBy INT = NULL   -- 2266: a franchise login (its user id): only its own orders; NULL = all
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @IsOn BIT = ISNULL((SELECT TOP 1 CASE WHEN hs.IsPhlebotomistAppRequired = 1 AND hs.ShowSamplesWithPhlebotomist = 1 THEN 1 ELSE 0 END
                                  FROM dbo.HospitalSettings hs WHERE hs.BranchId = @BranchId ORDER BY hs.IsActive DESC, hs.Id DESC), 0);
    SELECT @IsOn AS IsOn;

    SELECT v.PhlebotomistId, ISNULL(NULLIF(u.FullName, N''), u.Username) AS PhlebotomistName,
           COALESCE(NULLIF(u.PhoneNumber, N''), u.Phone) AS PhlebotomistPhone,
           v.VisitId, v.LabOrderId, lo.BillNo, lo.TokenNo, p.PatientCode,
           LTRIM(RTRIM(CONCAT(p.Salutation, N' ', p.FirstName, N' ', p.LastName))) AS PatientName,
           CAST(CASE WHEN ISNULL(lo.IsUrgent, 0) = 1
                       OR EXISTS (SELECT 1 FROM dbo.LabOrderItem i WHERE i.LabOrderId = lo.LabOrderId AND i.IsUrgent = 1) THEN 1 ELSE 0 END AS BIT) AS IsUrgent,
           on_visit.CollectedAt,
           sc.samplecollectionID AS SampleCollectionId, lim.Test_Name AS TestName, sc.ProfileName,
           ISNULL(stm.Sample_Name, N'') AS SampleName, ISNULL(NULLIF(stm.Container_Type, N''), N'Standard Tube') AS ContainerType,
           sc.BarcodeNo
      FROM dbo.LabHomeVisit v
      JOIN dbo.LabOrder lo ON lo.LabOrderId = v.LabOrderId AND lo.IsActive = 1
      JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
      JOIN dbo.Users u ON u.Id = v.PhlebotomistId
      JOIN dbo.SampleCollection sc ON sc.Laborderid = v.LabOrderId AND sc.Is_Active = 1 AND sc.Iscancelled = 0 AND sc.CollectionstatusID = 2
      JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
      LEFT JOIN dbo.LabTestCategoryMaster cat ON cat.Category_ID = COALESCE(sc.TestcategoryID, lim.Category_ID)
      LEFT JOIN dbo.LabSampleTypeMaster stm ON stm.Sample_Type_ID = lim.Sample_Type_ID
      JOIN (SELECT lo2.LabOrderId, t.SampleCollectionId, t.VisitId, t.CollectedAt
              FROM (SELECT DISTINCT LabOrderId FROM dbo.LabHomeVisit WHERE BranchId = @BranchId AND Status = 'COLLECTED') lo2
             CROSS APPLY dbo.fn_LabHomeCollectedTubes(lo2.LabOrderId) t) on_visit
        ON on_visit.LabOrderId = v.LabOrderId AND on_visit.SampleCollectionId = sc.samplecollectionID
     WHERE @IsOn = 1 AND v.BranchId = @BranchId AND v.Status = 'COLLECTED' AND on_visit.VisitId = v.VisitId
       AND ISNULL(cat.Is_Sample_Collection_Required, 1) = 1
       AND (@CreatedBy IS NULL OR lo.CreatedBy = @CreatedBy
            OR (lo.AgentType = 'F' AND lo.B2BAgentID = (SELECT fu.ReferenceUserID FROM dbo.Users fu WHERE fu.Id = @CreatedBy AND fu.User_Type = 'F')))
     ORDER BY PhlebotomistName, v.PhlebotomistId, on_visit.CollectedAt, v.VisitId, ISNULL(sc.BarcodeNo, N''), ISNULL(sc.ProfileName, N'ZZZ'), lim.Test_Name;
END
GO

-- the new request of the page goes with the right to open it
DECLARE @page INT, @view INT;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'LAB.SAMPLECOLLECTION';
OPEN c; FETCH NEXT FROM c INTO @page;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @view = NULL; SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
    IF @view IS NOT NULL
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'SampleCollection', @Action = N'WithPhlebotomistsJson', @Source = 'SEED';
    FETCH NEXT FROM c INTO @page;
END
CLOSE c; DEALLOCATE c;
GO
UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT 'Script 2731 applied: Sample Collection > Samples with phlebotomists; Hospital Settings > Show Samples with Phlebotomist.';
GO
