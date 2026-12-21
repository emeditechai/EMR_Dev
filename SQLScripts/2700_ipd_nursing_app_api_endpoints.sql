-- ============================================================================================================
-- Migration: 2700_ipd_nursing_app_api_endpoints.sql   (application database)
-- Nursing Station mobile app (EMRNursingApp): opens the EMR.Api IpdClinical endpoints the app calls to api/auth tokens
-- (App = 'API'). Each endpoint is mapped to the same page and control the web Nursing Station already uses
-- (SQLScripts 2565, 2660). The Nurse role is granted the nursing controls of those pages (see the end).
--
-- Deliberately NOT mapped (each serves doctor and nurse actions in one endpoint, so a nurse permission would also open
-- the doctor action):
--   POST orders/{id}/action          (OrderAction: ACK and STOP / CANCEL)
--   POST admissions/{id}/assessment  (Assessment: NURSING and DOCTOR kinds)
-- Map them only once nurse-only endpoints exist.
-- Safe to re-run.
-- ============================================================================================================
SET NOCOUNT ON;
GO

DECLARE @station INT, @patient INT;
SELECT @station = Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.NURSINGSTATION' AND CompanyId = 1;
SELECT @patient = Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.PATIENT' AND CompanyId = 1;
IF @station IS NULL THROW 52700, 'Page IPD.NURSINGSTATION is missing (SQLScripts/2565).', 1;
IF @patient IS NULL THROW 52701, 'Page IPD.PATIENT is missing (SQLScripts/2424).', 1;

DECLARE @m TABLE (PageId INT, ControlCode VARCHAR(30), Verb VARCHAR(6), Act NVARCHAR(60));
INSERT @m VALUES
    -- IPD > Nursing Station (open page)
    (@station, 'VIEW',          'GET',  N'Station'),
    (@station, 'VIEW',          'GET',  N'WardAlerts'),
    (@station, 'VIEW',          'GET',  N'WardAlert'),
    (@station, 'VIEW',          'POST', N'WardAlertAck'),
    (@station, 'VIEW',          'GET',  N'LabCritical'),
    (@station, 'VIEW',          'POST', N'LabCriticalAck'),
    -- IPD Patient (open page): the clinical and nursing reads
    (@patient, 'VIEW',          'GET',  N'Clinical'),
    (@patient, 'VIEW',          'GET',  N'Nursing'),
    -- IPD Patient: nursing actions
    (@patient, 'NURS_CHART',    'POST', N'Vital'),
    (@patient, 'NURS_CHART',    'POST', N'IntakeOutput'),
    (@patient, 'NURS_CHART',    'POST', N'NursingNote'),
    (@patient, 'NURS_CHART',    'POST', N'Risk'),
    (@patient, 'NURS_MAR',      'POST', N'Mar'),
    (@patient, 'NURS_ASSESS',   'POST', N'CarePlan'),
    (@patient, 'NURS_HANDOVER', 'POST', N'Handover'),
    (@patient, 'NURS_INCIDENT', 'POST', N'Incident'),
    (@patient, 'CLIN_CORRECT',  'POST', N'Strike');        -- strike out a wrong entry (eMAR dose), as on the web

IF EXISTS (SELECT 1 FROM @m x WHERE NOT EXISTS (SELECT 1 FROM dbo.PageControlMaster c WHERE c.Page_ID = x.PageId AND c.Control_Code = x.ControlCode))
    THROW 52702, 'A page control is missing (SQLScripts/2565).', 1;

DECLARE @page INT, @ctl INT, @verb VARCHAR(6), @act NVARCHAR(60);
DECLARE mm CURSOR LOCAL FAST_FORWARD FOR
    SELECT x.PageId, c.Control_ID, x.Verb, x.Act
      FROM @m x JOIN dbo.PageControlMaster c ON c.Page_ID = x.PageId AND c.Control_Code = x.ControlCode;
OPEN mm; FETCH NEXT FROM mm INTO @page, @ctl, @verb, @act;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @ctl, @App = 'API', @Http_Method = @verb,
         @Controller = N'IpdClinical', @Action = @act, @Source = 'SEED';
    FETCH NEXT FROM mm INTO @page, @ctl, @verb, @act;
END
CLOSE mm; DEALLOCATE mm;
GO

-- ── Starter grant: the Nurse role, per control (never the whole IPD.PATIENT page, which also holds the doctor's controls).
-- EMR.Web does not enforce IPD yet (Authorization:EnforceModules), EMR.Api does. A client changes this in Settings > Security.
DECLARE @g TABLE (PageCode NVARCHAR(60), ControlCode VARCHAR(30));
INSERT @g VALUES
    (N'IPD.NURSINGSTATION', 'VIEW'),
    (N'IPD.PATIENT', 'VIEW'),
    (N'IPD.PATIENT', 'NURS_CHART'),
    (N'IPD.PATIENT', 'NURS_MAR'),
    (N'IPD.PATIENT', 'NURS_ASSESS'),
    (N'IPD.PATIENT', 'NURS_HANDOVER'),
    (N'IPD.PATIENT', 'NURS_INCIDENT'),
    (N'IPD.PATIENT', 'CLIN_CORRECT');    -- strike out a wrong entry with a reason

DECLARE @role INT, @co INT, @page INT, @ctl INT;
DECLARE gg CURSOR LOCAL FAST_FORWARD FOR
    SELECT r.Id, r.CompanyId, p.Page_ID, c.Control_ID
      FROM dbo.Roles r
      JOIN dbo.PageMaster p ON p.CompanyId = r.CompanyId
      JOIN @g x ON x.PageCode = p.Page_Code
      JOIN dbo.PageControlMaster c ON c.Page_ID = p.Page_ID AND c.Control_Code = x.ControlCode
     WHERE r.Name = N'Nurse'
       AND NOT EXISTS (SELECT 1 FROM dbo.RolePermission rp
                        WHERE rp.Role_ID = r.Id AND rp.Page_ID = p.Page_ID AND rp.Control_ID = c.Control_ID AND rp.Branch_ID IS NULL);
OPEN gg; FETCH NEXT FROM gg INTO @role, @co, @page, @ctl;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.usp_Auth_RolePermission_Upsert @Role_ID = @role, @Page_ID = @page, @Control_ID = @ctl, @Permission = 'A', @CompanyId = @co,
         @Reason = N'Nursing Station app (2700)', @ChangedBy = 1;
    FETCH NEXT FROM gg INTO @role, @co, @page, @ctl;
END
CLOSE gg; DEALLOCATE gg;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO

PRINT 'Script 2700 applied: Nursing Station app - IpdClinical API endpoints and Nurse role grants.';
GO
