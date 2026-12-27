-- =============================================================================================================
-- 2715: OPD > Doctor Dashboard - From / To visit-date filter beside "Patient queue" (to look back at completed EMRs).
-- usp_Api_DoctorDashboard_GetQueue gets an optional @ToDate: with it the queue and the two counts cover
-- @QueueDate .. @ToDate (latest day first); without it nothing changes (one day, as before).
-- Re-runnable (CREATE OR ALTER). Body otherwise as in 2062.
-- =============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_DoctorDashboard_GetQueue
    @CompanyId INT = NULL,
    @BranchId INT,
    @DoctorId INT,
    @QueueDate DATE,
    @ToDate DATE = NULL            -- 2715: the last visit date of a From - To range (NULL: @QueueDate only, as before)
AS
BEGIN
    SET NOCOUNT ON;

    IF @QueueDate IS NULL SET @QueueDate = CAST(GETDATE() AS DATE);
    IF @ToDate IS NULL OR @ToDate < @QueueDate SET @ToDate = @QueueDate;
    DECLARE @ToExcl DATE = DATEADD(DAY, 1, @ToDate);

    SELECT
        pos.OPDServiceId,
        pos.PatientId,
        p.PatientCode,
        ISNULL(p.FirstName + ' ', '') + ISNULL(p.MiddleName + ' ', '') + ISNULL(p.LastName, '') AS PatientName,
        p.PhoneNumber,
        p.Gender,
        CASE
            WHEN p.DateOfBirth IS NULL THEN NULL
            ELSE DATEDIFF(YEAR, p.DateOfBirth, GETDATE())
               - CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, p.DateOfBirth, GETDATE()), p.DateOfBirth) > GETDATE() THEN 1 ELSE 0 END
        END AS Age,
        p.DateOfBirth,
        pos.TokenNo,
        pos.OPDBillNo,
        pos.VisitDate,
        pos.Status,
        pos.ServiceType,
        pos.AppointmentTime,
        (SELECT TOP 1 PaymentStatus FROM PaymentHeader
         WHERE ModuleCode = 'OPD' AND ModuleRefId = pos.OPDServiceId AND IsActive = 1) AS PaymentStatus,
        CAST(
            CASE WHEN EXISTS (SELECT 1 FROM EmrPatientConsultation e WHERE e.OPDServiceId = pos.OPDServiceId)
            THEN 1 ELSE 0 END
        AS BIT) AS IsEmrDone,
        pos.ConsultingDoctorId,
        d.FullName AS ConsultingDoctorName,
        p.PhotoPath,
        -- Video consultation fields
        ISNULL(
            (SELECT TOP 1 sm.ConsultingType
             FROM PatientOPDServiceItem i
             JOIN ServiceMaster sm ON sm.ServiceId = i.ServiceId
             WHERE i.OPDServiceId = pos.OPDServiceId AND sm.ConsultingType = 'Video' AND i.IsActive = 1),
            'Walk-In'
        ) AS ConsultingType,
        (SELECT TOP 1 vc.DoctorHostUrl
         FROM tbl_VideoConsultation vc
         WHERE vc.OPDServiceId = pos.OPDServiceId AND vc.Status = 'Scheduled') AS VideoHostUrl,
        (SELECT TOP 1 vc.PatientRoomUrl
         FROM tbl_VideoConsultation vc
         WHERE vc.OPDServiceId = pos.OPDServiceId AND vc.Status = 'Scheduled') AS VideoPatientUrl
    FROM PatientOPDService pos
    INNER JOIN PatientMaster p ON p.PatientId = pos.PatientId
    LEFT JOIN DoctorMaster d ON d.DoctorId = pos.ConsultingDoctorId
    WHERE pos.BranchId = @BranchId
      AND pos.VisitDate >= @QueueDate AND pos.VisitDate < @ToExcl
      AND pos.IsActive = 1
      AND p.IsActive = 1
      AND pos.Status IN ('Consulting', 'Completed', 'Skipped')
      AND (@DoctorId IS NULL OR @DoctorId = 0 OR pos.ConsultingDoctorId = @DoctorId)
      AND (@CompanyId IS NULL OR p.CompanyId = @CompanyId)
    ORDER BY
        CASE
            WHEN pos.Status = 'Consulting' THEN 0
            WHEN pos.Status = 'Skipped' THEN 1
            ELSE 2
        END ASC,
        CAST(pos.VisitDate AS DATE) DESC,   -- a range: the latest day first (tokens start again each day)
        pos.TokenNo ASC;

    -- ResultSet 2: Stats
    SELECT
        (SELECT COUNT(*) FROM PatientOPDService
         WHERE BranchId = @BranchId
           AND VisitDate >= @QueueDate AND VisitDate < @ToExcl
           AND IsActive = 1
           AND Status IN ('Consulting', 'Skipped')
           AND (@DoctorId IS NULL OR @DoctorId = 0 OR ConsultingDoctorId = @DoctorId)) AS TotalWaiting,
        (SELECT COUNT(*) FROM PatientOPDService
         WHERE BranchId = @BranchId
           AND VisitDate >= @QueueDate AND VisitDate < @ToExcl
           AND IsActive = 1
           AND Status = 'Completed'
           AND (@DoctorId IS NULL OR @DoctorId = 0 OR ConsultingDoctorId = @DoctorId)) AS TotalCompleted;
END
GO
