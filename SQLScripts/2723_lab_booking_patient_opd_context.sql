-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
-- 2723  LAB B2C booking: the patient's last OPD bill, and the tests the doctor advised in the EMR
--   usp_Api_LabBooking_PatientOpdContext, two result sets:
--     1. the patient's last OPD bill (number, date, doctor)
--     2. the investigations of the patient's latest saved EMR consultation (last @Days days), with the linked LAB test
--        (EmrInvestigationMaster.LabTestId, 2722). Tests billed since that consultation - alone or inside a profile /
--        package - are left out. LabTestId NULL = the EMR investigation has no LAB test linked.
--   Read only. Page endpoint LabOrderBooking/PatientOpdContext under B2C Booking / VIEW; no role is granted here.
--   Needs 2722. Safe to re-run.
-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_LabBooking_PatientOpdContext
    @CompanyId INT,
    @PatientId INT,
    @Days      INT = 90
AS
BEGIN
    SET NOCOUNT ON;

    SELECT TOP (1) s.OPDBillNo AS OpdBillNo, s.VisitDate, d.FullName AS DoctorName,
           CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.EmrPatientConsultation e WHERE e.OPDServiceId = s.OPDServiceId) THEN 1 ELSE 0 END AS BIT) AS EmrDone
      FROM dbo.PatientOPDService s
      LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = s.ConsultingDoctorId
     WHERE s.PatientId = @PatientId AND s.CompanyId = @CompanyId AND s.IsActive = 1 AND NULLIF(LTRIM(RTRIM(s.OPDBillNo)), '') IS NOT NULL
     ORDER BY s.OPDServiceId DESC;

    DECLARE @cid INT, @on DATETIME, @json NVARCHAR(MAX), @bill NVARCHAR(100), @doctor NVARCHAR(200);
    SELECT TOP (1) @cid = c.ConsultationId, @on = c.VisitDate, @json = c.EmrDataJson, @bill = c.OPDBillNo, @doctor = d.FullName
      FROM dbo.EmrPatientConsultation c
      LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = c.DoctorId
     WHERE c.PatientId = @PatientId AND c.CompanyId = @CompanyId
     ORDER BY c.VisitDate DESC, c.ConsultationId DESC;
    IF @on < DATEADD(DAY, -@Days, GETDATE()) OR ISJSON(@json) <> 1 SET @json = NULL;

    -- a saved list is "id|name,id|name": an id is found as ",id|" (a LAB name never has "|", see 2722)
    SELECT x.InvestigationId, x.InvestigationName, x.LabTestId, @bill AS OpdBillNo, @on AS AdvisedOn, @doctor AS DoctorName
      FROM (SELECT m.InvestigationId, m.InvestigationName, l.Test_ID AS LabTestId,
                   MIN(sec.DisplayOrder * 100000000 + f.DisplayOrder * 100000 + CHARINDEX(',' + CAST(m.InvestigationId AS NVARCHAR(12)) + '|', ',' + v.Val)) AS Pos
              FROM OPENJSON(ISNULL(@json, N'{}')) j
             CROSS APPLY (SELECT CAST(j.[value] AS NVARCHAR(MAX)) AS Val) v
              JOIN dbo.EmrTemplateFields f ON CAST(f.FieldId AS NVARCHAR(20)) = j.[key] AND f.FieldType = 'Investigation'
              JOIN dbo.EmrTemplateSections sec ON sec.SectionId = f.SectionId
              JOIN dbo.EmrInvestigationMaster m ON CHARINDEX(',' + CAST(m.InvestigationId AS NVARCHAR(12)) + '|', ',' + v.Val) > 0
              LEFT JOIN dbo.LabInvestigationMaster l ON l.Test_ID = m.LabTestId AND l.IsDeleted = 0 AND l.Status = 1
             WHERE j.[type] = 1
             GROUP BY m.InvestigationId, m.InvestigationName, l.Test_ID) x
     WHERE NOT EXISTS (
            SELECT 1 FROM dbo.LabOrder o
              JOIN dbo.LabOrderItem i ON i.LabOrderId = o.LabOrderId AND i.IsActive = 1
             WHERE x.LabTestId IS NOT NULL AND o.PatientId = @PatientId AND o.IsActive = 1 AND o.OrderDate >= @on
               AND ((i.Type = 'I' AND i.InvestigationId = x.LabTestId)
                    OR EXISTS (SELECT 1 FROM dbo.LabInvestigationProfileHeader h
                                 JOIN dbo.LabInvestigationProfileDetail pd ON pd.Profile_ID = h.Profile_ID AND ISNULL(pd.IsDeleted, 0) = 0
                                WHERE pd.Test_ID = x.LabTestId
                                  AND ((i.Type = 'P' AND h.Profile_ID = i.InvestigationId) OR (i.Type = 'I' AND h.Test_ID = i.InvestigationId)))))
     ORDER BY x.Pos;
END;
GO

DECLARE @page INT, @view INT;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'LAB.LABORDERBOOKING.B2CBOOKING';
OPEN c; FETCH NEXT FROM c INTO @page;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @view = NULL; SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
    IF @view IS NOT NULL
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'LabOrderBooking', @Action = N'PatientOpdContext', @Source = 'SEED';
    FETCH NEXT FROM c INTO @page;
END
CLOSE c; DEALLOCATE c;
GO
UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT '2723 LAB booking: last OPD bill and EMR advised tests - done.';
GO
