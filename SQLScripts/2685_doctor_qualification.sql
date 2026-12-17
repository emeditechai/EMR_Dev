-- ============================================================================================================
-- Migration: 2685_doctor_qualification.sql  (2026-12-17)
-- Doctor Master: new field Qualification (e.g. "MBBS, MD (Pathology)") on Add / Edit / View.
-- LAB, Microbiology and Image reports print it under the signing doctor's name (signature block), for a user who
-- is linked to a doctor (DoctorMaster.LinkedUserId). No qualification: the line is left out ("Pathologist" for a
-- pathologist, as before).
--   1. DoctorMaster.Qualification NVARCHAR(200) NULL
--   2. dbo.ufn_User_Qualification(@UserId): the linked doctor's qualification, else the OPD certificate profile's
--   3. usp_Api_LabReport_GetSignoffPanel, usp_LabReporting_GetPrintMeta: + Qualification column (bodies as deployed)
--   4. trg_DoctorMaster_ChangeLog: Qualification changes appear in the doctor's Audit History (2679)
--   5. usp_Api_Doctor_Export (2668): + Qualification column for the Doctor Excel / CSV download
--   (Doctor bulk upload reads / writes the column itself: Qualification column after Medical License No)
-- Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.DoctorMaster', 'Qualification') IS NULL
    ALTER TABLE dbo.DoctorMaster ADD Qualification NVARCHAR(200) NULL;
GO

-- the qualification printed under a signature: the doctor linked to the user (active first), else that doctor's
-- OPD certificate profile; NULL when the user is not a doctor or none is recorded
CREATE OR ALTER FUNCTION dbo.ufn_User_Qualification (@UserId INT)
RETURNS NVARCHAR(200)
AS
BEGIN
    RETURN (
        SELECT TOP 1 q.Qualification
        FROM dbo.DoctorMaster dm
        LEFT JOIN dbo.CertificateDoctorProfile cp ON cp.DoctorId = dm.DoctorId
        CROSS APPLY (SELECT COALESCE(NULLIF(LTRIM(RTRIM(dm.Qualification)), N''), NULLIF(LTRIM(RTRIM(cp.Qualification)), N'')) AS Qualification) q
        WHERE @UserId IS NOT NULL AND dm.LinkedUserId = @UserId AND q.Qualification IS NOT NULL
        ORDER BY dm.IsActive DESC, dm.DoctorId DESC
    );
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_LabReport_GetSignoffPanel
    @LabOrderId       INT,
    @BranchId         INT = NULL,
    @DepartmentId     INT = NULL,
    @ReportingType    NVARCHAR(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @BranchId IS NULL
        SELECT @BranchId = BranchId FROM dbo.LabOrder WHERE LabOrderId = @LabOrderId;

    -- Check if Pathologist Approval is required in HospitalSettings for this branch
    DECLARE @PathologistApprovalRequired BIT = 0;
    SELECT TOP 1 @PathologistApprovalRequired = ISNULL(PathologistApprovalRequired, 0)
    FROM dbo.HospitalSettings
    WHERE BranchId = @BranchId AND IsActive = 1;

    -- ─────────────────────────────────────────────────────────────────────────
    -- Scope: which tests of this bill are actually being printed.
    -- A bill can hold tests of several departments and both reporting types (e.g. a
    -- Pathology numeric test and a Radiology image test). Each is signed by its own
    -- pathologist through its own approval flow, so the signature block must only ever
    -- consider the approvals of the tests on the report in hand. Without this, the
    -- earliest approval on the bill was printed on every report, which put a radiologist
    -- on a pathology report and vice versa.
    -- When the caller asks for nothing in particular, the scope stays open and the
    -- behaviour is exactly as before.
    -- ─────────────────────────────────────────────────────────────────────────
    DECLARE @ScopeAll BIT = CASE WHEN @ReportingType IS NULL
                                  AND (@DepartmentId IS NULL OR @DepartmentId <= 0)
                                 THEN 1 ELSE 0 END;

    DECLARE @ScopeSamples TABLE (SamplecollectionID BIGINT PRIMARY KEY);

    IF @ScopeAll = 0
    BEGIN
        INSERT INTO @ScopeSamples (SamplecollectionID)
        SELECT DISTINCT sc.samplecollectionID
        FROM dbo.SampleCollection sc
        INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
        WHERE sc.Laborderid = @LabOrderId
          AND sc.Is_Active = 1
          AND ISNULL(sc.Iscancelled, 0) = 0
          AND (@ReportingType IS NULL
               OR dbo.ufn_Lab_ReportingTypeKey(lim.Reporting_Type, sc.ProfileId) = LOWER(LTRIM(RTRIM(@ReportingType))))
          AND (@DepartmentId IS NULL OR @DepartmentId <= 0
               OR COALESCE(NULLIF(sc.DepartmentID, 0), lim.Department_ID) = @DepartmentId);
    END

    DECLARE @HasFlow  BIT = CASE WHEN EXISTS (SELECT 1 FROM dbo.LabReportApproval a
                                              WHERE a.LabOrderId = @LabOrderId AND a.[Source] = 'FLOW'
                                                AND (@ScopeAll = 1 OR a.SamplecollectionID IN (SELECT SamplecollectionID FROM @ScopeSamples))) THEN 1 ELSE 0 END;
    DECLARE @HasEntry BIT = CASE WHEN EXISTS (SELECT 1 FROM dbo.LabReportApproval a
                                              WHERE a.LabOrderId = @LabOrderId AND a.[Source] = 'ENTRY'
                                                AND (@ScopeAll = 1 OR a.SamplecollectionID IN (SELECT SamplecollectionID FROM @ScopeSamples))) THEN 1 ELSE 0 END;

    -- ─────────────────────────────────────────────────────────────────────────
    -- CASE 1: Pathologist Approval Required = YES (1)
    -- Whoever actually signed the printed tests signs the report. The level structure is
    -- unchanged; the only addition is the scope filter, so approvals of other departments
    -- or of the other reporting type on the same bill are no longer mistaken for these.
    -- ─────────────────────────────────────────────────────────────────────────
    IF @PathologistApprovalRequired = 1
    BEGIN
        -- (a) signed through the Pathologist Approval Flow
        IF @HasFlow = 1
        BEGIN
            -- One signature per department per level: a report covering two departments is signed
            -- by each department's own approver, the way the configured signatories in CASE 2 are.
            -- A single-department report is numbered 1..n exactly as before.
            ;WITH Scoped AS (
                SELECT a.Level_No, a.TotalLevels, a.Flow_ID, a.ApprovedBy, a.ApprovedDate,
                       COALESCE(NULLIF(sc.DepartmentID, 0), lim.Department_ID) AS DeptId
                FROM dbo.LabReportApproval a
                LEFT JOIN dbo.SampleCollection sc ON sc.samplecollectionID = a.SamplecollectionID
                LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = a.InvestigationID
                WHERE a.LabOrderId = @LabOrderId AND a.[Source] = 'FLOW'
                  AND (@ScopeAll = 1 OR a.SamplecollectionID IN (SELECT SamplecollectionID FROM @ScopeSamples))
            ),
            Signed AS (
                SELECT s.DeptId, s.Level_No, s.TotalLevels, s.Flow_ID, s.ApprovedBy,
                       MIN(s.ApprovedDate) AS SignedOn, COUNT(1) AS TestsSigned,
                       ROW_NUMBER() OVER (PARTITION BY s.DeptId, s.Level_No
                                          ORDER BY MIN(s.ApprovedDate), s.ApprovedBy) AS rn
                FROM Scoped s
                GROUP BY s.DeptId, s.Level_No, s.TotalLevels, s.Flow_ID, s.ApprovedBy
            ),
            Blocks AS (
                SELECT s.DeptId, s.Level_No, s.TotalLevels, s.Flow_ID, s.ApprovedBy, s.SignedOn, s.TestsSigned
                FROM Signed s
                WHERE s.rn = 1
            ),
            DeptStat AS (
                SELECT COUNT(1) AS DeptCount FROM (SELECT DISTINCT DeptId FROM Blocks) d
            ),
            Numbered AS (
                SELECT ROW_NUMBER() OVER (ORDER BY b.DeptId, b.Level_No) AS SeqNo,
                       COUNT(1) OVER ()                                  AS BlockCount,
                       COUNT(1) OVER (PARTITION BY b.DeptId)             AS DeptBlockCount,
                       ds.DeptCount,
                       b.*
                FROM Blocks b CROSS JOIN DeptStat ds
            )
            SELECT
                CAST(n.SeqNo AS INT)                                                  AS LevelNo,
                CAST(n.BlockCount AS INT)                                             AS TotalLevels,
                CASE
                     -- several departments on one report: name the department, and the level
                     -- inside it only when that department signs at more than one level
                     WHEN n.DeptCount > 1 AND dm.DeptName IS NOT NULL AND n.DeptBlockCount > 1
                          THEN dm.DeptName + ' - ' + ISNULL(NULLIF(l.Level_Title, ''), 'Signatory ' + CAST(n.Level_No AS VARCHAR(2)))
                     WHEN n.DeptCount > 1 AND dm.DeptName IS NOT NULL
                          THEN dm.DeptName
                     ELSE ISNULL(l.Level_Title, 'Signatory ' + CAST(n.Level_No AS VARCHAR(2)))
                END                                                                   AS LevelTitle,
                CAST(CASE WHEN n.SeqNo >= n.BlockCount THEN 1 ELSE 0 END AS BIT)      AS IsFinalLevel,
                n.ApprovedBy AS UserId,
                ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username)              AS FullName,
                ISNULL(NULLIF(LTRIM(RTRIM(u.RegistrationNo)), ''), u.CertificationNo) AS RegistrationNo,
                u.SignaturePath,
                dbo.ufn_User_Qualification(u.Id) AS Qualification,   -- 2685
                CAST(ISNULL(u.IsPathologist, 0) AS BIT)                               AS IsPathologist,
                n.SignedOn, n.TestsSigned,
                'FLOW'                                                                AS [Source]
            FROM Numbered n
            INNER JOIN dbo.Users u ON u.Id = n.ApprovedBy
            LEFT  JOIN dbo.LabApprovalFlowLevel l ON l.Flow_ID = n.Flow_ID AND l.Level_No = n.Level_No
            LEFT  JOIN dbo.DepartmentMaster dm ON dm.DeptId = n.DeptId
            ORDER BY n.SeqNo;
            RETURN;
        END

        -- (b) approved on the Entry screen with nothing configured: whoever approved it signs for it
        IF @HasEntry = 1
        BEGIN
            ;WITH Appr AS (
                SELECT a.ApprovedBy, MIN(a.ApprovedDate) AS SignedOn, COUNT(1) AS TestsSigned,
                       ROW_NUMBER() OVER (ORDER BY MIN(a.ApprovedDate), a.ApprovedBy) AS rn
                FROM dbo.LabReportApproval a
                WHERE a.LabOrderId = @LabOrderId AND a.[Source] = 'ENTRY'
                  AND (@ScopeAll = 1 OR a.SamplecollectionID IN (SELECT SamplecollectionID FROM @ScopeSamples))
                GROUP BY a.ApprovedBy
            )
            SELECT
                CAST(ap.rn AS INT)                                                    AS LevelNo,
                (SELECT COUNT(1) FROM Appr)                                           AS TotalLevels,
                'Approved by'                                                         AS LevelTitle,
                CAST(1 AS BIT)                                                        AS IsFinalLevel,
                ap.ApprovedBy                                                         AS UserId,
                ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username)              AS FullName,
                ISNULL(NULLIF(LTRIM(RTRIM(u.RegistrationNo)), ''), u.CertificationNo) AS RegistrationNo,
                u.SignaturePath,
                dbo.ufn_User_Qualification(u.Id) AS Qualification,   -- 2685
                CAST(ISNULL(u.IsPathologist, 0) AS BIT)                               AS IsPathologist,
                ap.SignedOn, ap.TestsSigned,
                'ENTRY'                                                               AS [Source]
            FROM Appr ap
            INNER JOIN dbo.Users u ON u.Id = ap.ApprovedBy
            WHERE ap.rn <= 3
            ORDER BY ap.rn;
            RETURN;
        END

        -- (c) fallback empty result
        SELECT TOP 0
            CAST(NULL AS INT) AS LevelNo, CAST(NULL AS INT) AS TotalLevels, CAST(NULL AS NVARCHAR(100)) AS LevelTitle,
            CAST(NULL AS BIT) AS IsFinalLevel, CAST(NULL AS INT) AS UserId, CAST(NULL AS NVARCHAR(200)) AS FullName,
            CAST(NULL AS NVARCHAR(100)) AS RegistrationNo, CAST(NULL AS NVARCHAR(260)) AS SignaturePath, CAST(NULL AS NVARCHAR(200)) AS Qualification,
            CAST(NULL AS BIT) AS IsPathologist, CAST(NULL AS DATETIME) AS SignedOn, CAST(NULL AS INT) AS TestsSigned,
            CAST(NULL AS VARCHAR(10)) AS [Source];
        RETURN;
    END

    -- ─────────────────────────────────────────────────────────────────────────
    -- CASE 2: Pathologist Approval Required = NO (0)
    -- Apply department-wise signatories configured in Hospital Settings
    -- Works for both Lab Report (Numeric) and Image Report (Image)
    -- ─────────────────────────────────────────────────────────────────────────

    DECLARE @ReportDeptIds TABLE (DepartmentId INT PRIMARY KEY);

    IF @DepartmentId IS NOT NULL AND @DepartmentId > 0
    BEGIN
        INSERT INTO @ReportDeptIds (DepartmentId) VALUES (@DepartmentId);
    END
    ELSE
    BEGIN
        -- Find distinct departments of the investigations present in this order
        -- If @ReportingType is supplied ('Numeric' or 'Image'), only take matching investigations
        INSERT INTO @ReportDeptIds (DepartmentId)
        SELECT DISTINCT DeptId
        FROM (
            SELECT DISTINCT lim.Department_ID AS DeptId
            FROM dbo.labentrydetails led
            INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = led.InvestigationID
            WHERE led.LabOrderId = @LabOrderId
              AND led.IsActive = 1
              AND (@ReportingType IS NULL OR dbo.ufn_Lab_ReportingTypeKey(lim.Reporting_Type, (SELECT sc_p.ProfileId FROM dbo.SampleCollection sc_p WHERE sc_p.samplecollectionID = led.SamplecollectionID)) = LOWER(LTRIM(RTRIM(@ReportingType))))
              AND lim.Department_ID IS NOT NULL

            UNION

            SELECT DISTINCT COALESCE(sc.DepartmentID, lim.Department_ID) AS DeptId
            FROM dbo.SampleCollection sc
            INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
            WHERE sc.Laborderid = @LabOrderId
              AND sc.Is_Active = 1 AND ISNULL(sc.Iscancelled, 0) = 0
              AND (@ReportingType IS NULL OR dbo.ufn_Lab_ReportingTypeKey(lim.Reporting_Type, sc.ProfileId) = LOWER(LTRIM(RTRIM(@ReportingType))))
              AND COALESCE(sc.DepartmentID, lim.Department_ID) IS NOT NULL

            UNION

            SELECT DISTINCT lim.Department_ID AS DeptId
            FROM dbo.LabOrderItem loi
            INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = loi.InvestigationId
            WHERE loi.LabOrderId = @LabOrderId
              AND loi.IsActive = 1
              AND (@ReportingType IS NULL OR dbo.ufn_Lab_ReportingTypeKey(lim.Reporting_Type, NULL) = LOWER(LTRIM(RTRIM(@ReportingType))))
              AND lim.Department_ID IS NOT NULL
        ) t;
    END

    -- (a) Return department-specific signatories configured for these departments
    IF EXISTS (
        SELECT 1 FROM dbo.LabReportDefaultSignatory d
        INNER JOIN @ReportDeptIds r ON r.DepartmentId = d.DepartmentId
        WHERE d.BranchId = @BranchId AND d.IsActive = 1
    )
    BEGIN
        ;WITH DeptSigs AS (
            SELECT
                d.DepartmentId,
                dm.DeptName AS DepartmentName,
                d.SlotNo,
                d.UserId,
                ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username)              AS FullName,
                ISNULL(NULLIF(LTRIM(RTRIM(u.RegistrationNo)), ''), u.CertificationNo) AS RegistrationNo,
                -- the uploaded signature image wins, else the pathologist's profile signature
                ISNULL(d.SignaturePath, u.SignaturePath)                              AS SignaturePath,
                dbo.ufn_User_Qualification(u.Id) AS Qualification,   -- 2685
                CAST(ISNULL(u.IsPathologist, 0) AS BIT)                               AS IsPathologist
            FROM dbo.LabReportDefaultSignatory d
            INNER JOIN @ReportDeptIds r ON r.DepartmentId = d.DepartmentId
            INNER JOIN dbo.Users u ON u.Id = d.UserId
            LEFT  JOIN dbo.DepartmentMaster dm ON dm.DeptId = d.DepartmentId
            WHERE d.BranchId = @BranchId AND d.IsActive = 1 AND ISNULL(u.IsActive, 1) = 1
        ),
        Numbered AS (
            SELECT
                ROW_NUMBER() OVER (ORDER BY s.DepartmentId, s.SlotNo) AS LevelNo,
                COUNT(1) OVER ()                                      AS TotalLevels,
                COUNT(1) OVER (PARTITION BY s.DepartmentId)           AS DeptSlotCount,
                s.*
            FROM DeptSigs s
        )
        SELECT
            n.LevelNo,
            n.TotalLevels,
            CASE 
                WHEN n.DeptSlotCount > 1 
                THEN ISNULL(n.DepartmentName, 'Signatory') + ' (' + CAST(n.SlotNo AS VARCHAR(2)) + ')'
                ELSE ISNULL(n.DepartmentName, 'Signatory')
            END                                                                   AS LevelTitle,
            CAST(CASE WHEN n.LevelNo >= n.TotalLevels THEN 1 ELSE 0 END AS BIT)   AS IsFinalLevel,
            n.UserId,
            n.FullName,
            n.RegistrationNo,
            n.SignaturePath,
            n.Qualification,   -- 2685
            n.IsPathologist,
            CAST(NULL AS DATETIME)                                                AS SignedOn,
            0                                                                     AS TestsSigned,
            'CONFIG'                                                              AS [Source]
        FROM Numbered n
        ORDER BY n.LevelNo;
        RETURN;
    END

    -- (b) Fallback to Entry approver if recorded
    IF @HasEntry = 1
    BEGIN
        ;WITH Appr AS (
            SELECT a.ApprovedBy, MIN(a.ApprovedDate) AS SignedOn, COUNT(1) AS TestsSigned,
                   ROW_NUMBER() OVER (ORDER BY MIN(a.ApprovedDate), a.ApprovedBy) AS rn
            FROM dbo.LabReportApproval a
            WHERE a.LabOrderId = @LabOrderId AND a.[Source] = 'ENTRY'
              AND (@ScopeAll = 1 OR a.SamplecollectionID IN (SELECT SamplecollectionID FROM @ScopeSamples))
            GROUP BY a.ApprovedBy
        )
        SELECT
            CAST(ap.rn AS INT)                                                    AS LevelNo,
            (SELECT COUNT(1) FROM Appr)                                           AS TotalLevels,
            'Approved by'                                                         AS LevelTitle,
            CAST(1 AS BIT)                                                        AS IsFinalLevel,
            ap.ApprovedBy                                                         AS UserId,
            ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username)              AS FullName,
            ISNULL(NULLIF(LTRIM(RTRIM(u.RegistrationNo)), ''), u.CertificationNo) AS RegistrationNo,
            u.SignaturePath,
            dbo.ufn_User_Qualification(u.Id) AS Qualification,   -- 2685
            CAST(ISNULL(u.IsPathologist, 0) AS BIT)                               AS IsPathologist,
            ap.SignedOn, ap.TestsSigned,
            'ENTRY'                                                               AS [Source]
        FROM Appr ap
        INNER JOIN dbo.Users u ON u.Id = ap.ApprovedBy
        WHERE ap.rn <= 3
        ORDER BY ap.rn;
        RETURN;
    END

    -- (c) Fallback empty
    SELECT TOP 0
        CAST(NULL AS INT) AS LevelNo, CAST(NULL AS INT) AS TotalLevels, CAST(NULL AS NVARCHAR(100)) AS LevelTitle,
        CAST(NULL AS BIT) AS IsFinalLevel, CAST(NULL AS INT) AS UserId, CAST(NULL AS NVARCHAR(200)) AS FullName,
        CAST(NULL AS NVARCHAR(100)) AS RegistrationNo, CAST(NULL AS NVARCHAR(260)) AS SignaturePath, CAST(NULL AS NVARCHAR(200)) AS Qualification,
        CAST(NULL AS BIT) AS IsPathologist, CAST(NULL AS DATETIME) AS SignedOn, CAST(NULL AS INT) AS TestsSigned,
        CAST(NULL AS VARCHAR(10)) AS [Source];
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_LabReporting_GetPrintMeta
    @LabOrderId INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @BillNo   NVARCHAR(100);
    DECLARE @BranchId INT;
    SELECT @BillNo = lo.BillNo, @BranchId = lo.BranchId FROM dbo.LabOrder lo WHERE lo.LabOrderId = @LabOrderId;

    -- ── RS1: department / category per sample ───────────────────────────────
    SELECT
        sc.samplecollectionID                           AS SamplecollectionID,
        d.DeptId                                        AS DepartmentId,
        d.DeptName                                      AS DepartmentName,
        c.Category_ID                                   AS CategoryId,
        c.Category_Name                                 AS CategoryName,
        ISNULL(c.Display_Order, 9999)                   AS CategoryOrder,
        sub.SubCategory_Name                            AS SubCategoryName,
        sc.ReceivedDate                                 AS ReceivedDate
    FROM dbo.SampleCollection sc
    INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
    LEFT  JOIN dbo.LabTestCategoryMaster c    ON c.Category_ID = COALESCE(NULLIF(sc.TestcategoryID, 0), lim.Category_ID)
    LEFT  JOIN dbo.LabTestSubCategoryMaster sub ON sub.SubCategory_ID = COALESCE(NULLIF(sc.TestsubcategoryID, 0), lim.SubCategory_ID)
    LEFT  JOIN dbo.DepartmentMaster d         ON d.DeptId = COALESCE(NULLIF(sc.DepartmentID, 0), lim.Department_ID)
    WHERE sc.Laborderid = @LabOrderId
      AND sc.Is_Active = 1
      AND sc.Iscancelled = 0;

    -- ── RS2: signatories (validated / approved by) ──────────────────────────
    ;WITH Ev AS (
        SELECT
            CASE a.ActionName WHEN 'LAB.ReportValidated' THEN 'VALIDATED' ELSE 'APPROVED' END AS SignRole,
            a.UserId,
            MAX(a.CreatedDate) AS EventDate
        FROM dbo.AuditLogs a
        WHERE @BillNo IS NOT NULL
          AND a.ModuleCode = 'LAB'
          AND a.ReferenceNo = @BillNo
          AND a.ActionName IN ('LAB.ReportValidated', 'LAB.ReportApproved')
          AND a.UserId IS NOT NULL
        GROUP BY CASE a.ActionName WHEN 'LAB.ReportValidated' THEN 'VALIDATED' ELSE 'APPROVED' END, a.UserId

        UNION ALL

        -- fallback for orders approved before audit logging existed: last modifier of approved rows
        SELECT 'APPROVED', led.ModifiedBy, MAX(led.Approved_Date)
        FROM dbo.labentrydetails led
        WHERE led.LabOrderId = @LabOrderId
          AND led.ReportStatusId = 5
          AND led.ModifiedBy IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM dbo.AuditLogs a2
                          WHERE a2.ModuleCode = 'LAB' AND a2.ReferenceNo = @BillNo
                            AND a2.ActionName = 'LAB.ReportApproved' AND a2.UserId IS NOT NULL)
        GROUP BY led.ModifiedBy
    )
    SELECT
        Ev.SignRole,
        Ev.UserId,
        ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), ''), u.Username) AS FullName,
        u.RegistrationNo,
        u.CertificationNo,
        dbo.ufn_User_Qualification(u.Id) AS Qualification,   -- 2685
        CAST(ISNULL(u.IsPathologist, 0) AS BIT)                  AS IsPathologist,
        Ev.EventDate
    FROM Ev
    INNER JOIN dbo.Users u ON u.Id = Ev.UserId
    ORDER BY Ev.SignRole, Ev.EventDate DESC;

    -- ── RS3: processing lab (where the specimen was tested) ─────────────────
    DECLARE @LabBranchId INT = @BranchId;
    SELECT TOP 1 @LabBranchId = sc.TargetBranchID
    FROM dbo.SampleCollection sc
    WHERE sc.Laborderid = @LabOrderId AND sc.IsTransferred = 1 AND sc.TargetBranchID IS NOT NULL
    ORDER BY sc.TransferredDate DESC;

    SELECT TOP 1
        b.BranchId                                       AS BranchId,
        b.BranchName                                     AS BranchName,
        b.BranchCode                                     AS BranchCode,
        COALESCE(NULLIF(LTRIM(RTRIM(hs.Address)), ''), b.Address) AS Address,
        b.City                                           AS City,
        b.State                                          AS State,
        b.Pincode                                        AS Pincode,
        hs.ContactNumber1                                AS Phone,
        hs.EmailAddress                                  AS Email
    FROM dbo.Branchmaster b
    LEFT JOIN dbo.HospitalSettings hs ON hs.BranchID = b.BranchID AND hs.IsActive = 1
    WHERE b.BranchID = @LabBranchId;

    -- ── RS4: B2B partner (Franchise 'F' / Company 'C'); no row for B2C ───────
    -- Credit Facility Type: same source/mapping as usp_B2B_GetPartnerCreditStatus.
    SELECT TOP 1
        CASE o.AgentType WHEN 'F' THEN 'FRANCHISE' ELSE 'COMPANY' END              AS ClientType,
        CASE WHEN o.AgentType = 'F' THEN f.Franchise_Code ELSE corp.Corporate_Code END AS Code,
        CASE WHEN o.AgentType = 'F' THEN f.Franchise_Name ELSE corp.Corporate_Name END AS Name,
        CASE WHEN o.AgentType = 'C'
             THEN NULLIF(LTRIM(RTRIM(CONCAT(corp.Address,
                        CASE WHEN NULLIF(CAST(corp.Pincode AS NVARCHAR(20)), '') IS NOT NULL
                             THEN ' - ' + CAST(corp.Pincode AS NVARCHAR(20)) ELSE '' END))), '')
             ELSE NULL END                                                          AS Address,
        CASE WHEN o.AgentType = 'F' THEN f.Mobile_No ELSE corp.Contact_No END       AS Phone,
        CASE WHEN o.AgentType = 'F' THEN ISNULL(fc.Credit_Facility_Type, 1) ELSE 2 END AS CreditFacilityType,
        CASE
            WHEN o.AgentType = 'F' THEN
                CASE ISNULL(fc.Credit_Facility_Type, 1)
                    WHEN 1 THEN 'Prepaid (Wallet)'
                    WHEN 2 THEN 'Postpaid (Credit)'
                    WHEN 3 THEN 'Hybrid'
                    ELSE 'Prepaid (Wallet)'
                END
            ELSE 'Postpaid (Credit)'
        END                                                                         AS CreditFacilityTypeName
    FROM dbo.LabOrder o
    LEFT JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID  = o.B2BAgentID AND o.AgentType = 'F'
    LEFT JOIN dbo.LabFranchiseCreditLimitMaster fc ON fc.Franchise_ID = f.Franchise_ID AND o.AgentType = 'F'
    LEFT JOIN dbo.CorporateMaster  corp ON corp.Corporate_ID = o.B2BAgentID AND o.AgentType = 'C'
    WHERE o.LabOrderId = @LabOrderId
      AND o.IsB2B = 1
      AND o.AgentType IN ('F', 'C');
END;
GO

CREATE OR ALTER TRIGGER dbo.trg_DoctorMaster_ChangeLog ON dbo.DoctorMaster
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM inserted) RETURN;
    DECLARE @tran BIGINT = CURRENT_TRANSACTION_ID(), @byUpdated BIT = CASE WHEN UPDATE(ModifiedBy) THEN 1 ELSE 0 END;

    ;WITH pairs AS
    (
        SELECT i.DoctorId, CASE WHEN @byUpdated = 1 THEN i.ModifiedBy END AS ChangedBy, v.FieldCode, v.OldValue, v.NewValue
        FROM inserted i
        JOIN deleted d ON d.DoctorId = i.DoctorId
        CROSS APPLY (VALUES
            ('PREFIX',      d.NamePrefix, i.NamePrefix),
            ('NAME',        d.FullName, i.FullName),
            ('GENDER',      d.Gender, i.Gender),
            ('DOB',         CONVERT(NVARCHAR(10), d.DateOfBirth, 23), CONVERT(NVARCHAR(10), i.DateOfBirth, 23)),
            ('EMAIL',       NULLIF(LTRIM(RTRIM(d.EmailId)), N''), NULLIF(LTRIM(RTRIM(i.EmailId)), N'')),
            ('PHONE',       NULLIF(LTRIM(RTRIM(d.PhoneNumber)), N''), NULLIF(LTRIM(RTRIM(i.PhoneNumber)), N'')),
            ('LICENSE',     NULLIF(LTRIM(RTRIM(d.MedicalLicenseNo)), N''), NULLIF(LTRIM(RTRIM(i.MedicalLicenseNo)), N'')),
            ('QUALIFICATION', NULLIF(LTRIM(RTRIM(d.Qualification)), N''), NULLIF(LTRIM(RTRIM(i.Qualification)), N'')),   -- 2685
            ('PRIMARY_SPEC',
                CASE WHEN d.PrimarySpecialityId IS NOT NULL THEN ISNULL((SELECT s.SpecialityName FROM dbo.DoctorSpecialityMaster s WHERE s.SpecialityId = d.PrimarySpecialityId), N'#' + CAST(d.PrimarySpecialityId AS NVARCHAR(12))) END,
                CASE WHEN i.PrimarySpecialityId IS NOT NULL THEN ISNULL((SELECT s.SpecialityName FROM dbo.DoctorSpecialityMaster s WHERE s.SpecialityId = i.PrimarySpecialityId), N'#' + CAST(i.PrimarySpecialityId AS NVARCHAR(12))) END),
            ('SECONDARY_SPEC',
                CASE WHEN d.SecondarySpecialityId IS NOT NULL THEN ISNULL((SELECT s.SpecialityName FROM dbo.DoctorSpecialityMaster s WHERE s.SpecialityId = d.SecondarySpecialityId), N'#' + CAST(d.SecondarySpecialityId AS NVARCHAR(12))) END,
                CASE WHEN i.SecondarySpecialityId IS NOT NULL THEN ISNULL((SELECT s.SpecialityName FROM dbo.DoctorSpecialityMaster s WHERE s.SpecialityId = i.SecondarySpecialityId), N'#' + CAST(i.SecondarySpecialityId AS NVARCHAR(12))) END),
            ('JOINING',     CONVERT(NVARCHAR(10), d.JoiningDate, 23), CONVERT(NVARCHAR(10), i.JoiningDate, 23)),
            ('MARKETING_EXEC',
                CASE WHEN d.MarketingExecutiveId IS NOT NULL THEN ISNULL((SELECT m.ExecutiveName + N' (' + m.ExecutiveCode + N')' FROM dbo.MarketingExecutive m WHERE m.ExecutiveId = d.MarketingExecutiveId), N'#' + CAST(d.MarketingExecutiveId AS NVARCHAR(12))) END,
                CASE WHEN i.MarketingExecutiveId IS NOT NULL THEN ISNULL((SELECT m.ExecutiveName + N' (' + m.ExecutiveCode + N')' FROM dbo.MarketingExecutive m WHERE m.ExecutiveId = i.MarketingExecutiveId), N'#' + CAST(i.MarketingExecutiveId AS NVARCHAR(12))) END),
            ('ACTIVE',      CASE d.IsActive WHEN 1 THEN N'Active' WHEN 0 THEN N'Inactive' END, CASE i.IsActive WHEN 1 THEN N'Active' WHEN 0 THEN N'Inactive' END),
            ('REFERRAL',    CASE d.IsReferralDoctor WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END, CASE i.IsReferralDoctor WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END),
            ('RMO',         CASE d.IsRMO WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END, CASE i.IsRMO WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END),
            ('PAYROLL',     CASE d.IsUnderPayroll WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END, CASE i.IsUnderPayroll WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END),
            ('SUSPENDED',   CASE d.IsSuspended WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END, CASE i.IsSuspended WHEN 1 THEN N'Yes' WHEN 0 THEN N'No' END),
            ('SUSPEND_REASON', NULLIF(LTRIM(RTRIM(d.SuspendReason)), N''), NULLIF(LTRIM(RTRIM(i.SuspendReason)), N'')),
            ('LOGIN',
                CASE WHEN d.LinkedUserId IS NOT NULL THEN ISNULL((SELECT u.Username FROM dbo.Users u WHERE u.Id = d.LinkedUserId), N'#' + CAST(d.LinkedUserId AS NVARCHAR(12))) END,
                CASE WHEN i.LinkedUserId IS NOT NULL THEN ISNULL((SELECT u.Username FROM dbo.Users u WHERE u.Id = i.LinkedUserId), N'#' + CAST(i.LinkedUserId AS NVARCHAR(12))) END),
            ('SIGNATURE',
                CASE WHEN NULLIF(d.SignaturePath, N'') IS NOT NULL THEN N'On file' END,
                CASE WHEN NULLIF(i.SignaturePath, N'') IS NULL THEN NULL
                     WHEN NULLIF(d.SignaturePath, N'') IS NULL THEN N'On file'
                     WHEN d.SignaturePath <> i.SignaturePath THEN N'Replaced' ELSE N'On file' END)
        ) v (FieldCode, OldValue, NewValue)
    )
    INSERT INTO dbo.DoctorChangeLog (DoctorId, FieldCode, OldValue, NewValue, ChangedBy, TranId)
    SELECT DoctorId, FieldCode, LEFT(OldValue, 500), LEFT(NewValue, 500), ChangedBy, @tran
    FROM pairs
    WHERE ISNULL(OldValue, N'') COLLATE Latin1_General_CS_AS <> ISNULL(NewValue, N'') COLLATE Latin1_General_CS_AS
       OR (FieldCode = 'SIGNATURE' AND NewValue = N'Replaced');
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_Doctor_Export
    @CompanyId   INT           = NULL,
    @BranchId    INT           = NULL,
    @Search      NVARCHAR(100) = NULL,
    @Status      VARCHAR(10)   = NULL,   -- active / inactive / suspended
    @Referral    VARCHAR(3)    = NULL,   -- yes / no
    @Speciality  NVARCHAR(200) = NULL,   -- speciality name
    @Department  NVARCHAR(200) = NULL,   -- department name
    @DeptType    VARCHAR(10)   = NULL,   -- OPD / LAB / IPD / MED
    @DoctorId    INT           = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N'');
    SET @Status = NULLIF(LOWER(LTRIM(RTRIM(@Status))), '');
    SET @Referral = NULLIF(LOWER(LTRIM(RTRIM(@Referral))), '');
    SET @Speciality = NULLIF(LTRIM(RTRIM(@Speciality)), N'');
    SET @Department = NULLIF(LTRIM(RTRIM(@Department)), N'');
    SET @DeptType = NULLIF(UPPER(LTRIM(RTRIM(@DeptType))), '');
    IF @DoctorId <= 0 SET @DoctorId = NULL;

    -- the scope and the searchable columns, as in usp_Api_Doctor_GetPagedList
    SELECT d.DoctorId,
           ISNULL(d.NamePrefix + ' ', '') + d.FullName AS FullName,
           ps.SpecialityName                           AS PrimarySpecialityName,
           ISNULL(dep.DepartmentNames, '')             AS DepartmentNames,
           d.PhoneNumber, d.EmailId, d.IsActive, d.IsReferralDoctor, d.IsSuspended,
           me.ExecutiveName AS MarketingExecutiveName
    INTO #D
    FROM dbo.DoctorMaster d
    INNER JOIN dbo.DoctorSpecialityMaster ps ON ps.SpecialityId = d.PrimarySpecialityId
    LEFT JOIN dbo.MarketingExecutive me ON me.ExecutiveId = d.MarketingExecutiveId AND me.IsDeleted = 0
    OUTER APPLY (
        SELECT STUFF((SELECT ', ' + dm.DeptName
                      FROM dbo.DoctorDepartmentMap ddm
                      INNER JOIN dbo.DepartmentMaster dm ON dm.DeptId = ddm.DeptId
                      WHERE ddm.DoctorId = d.DoctorId AND ddm.IsActive = 1
                      FOR XML PATH(''), TYPE).value('.', 'NVARCHAR(MAX)'), 1, 2, '') AS DepartmentNames
    ) dep
    WHERE (@CompanyId IS NULL OR d.CompanyId = @CompanyId)
      AND (@BranchId IS NULL OR d.CreatedBranchId = @BranchId
           OR EXISTS (SELECT 1 FROM dbo.DoctorBranchMap dbm WHERE dbm.DoctorId = d.DoctorId AND dbm.BranchId = @BranchId AND dbm.IsActive = 1));

    SELECT x.DoctorId INTO #F FROM #D x
    WHERE (@DoctorId IS NULL OR x.DoctorId = @DoctorId)
      AND (@Search IS NULL
           OR x.FullName LIKE N'%' + @Search + N'%' OR ISNULL(x.PhoneNumber, N'') LIKE N'%' + @Search + N'%'
           OR ISNULL(x.EmailId, N'') LIKE N'%' + @Search + N'%' OR x.PrimarySpecialityName LIKE N'%' + @Search + N'%'
           OR x.DepartmentNames LIKE N'%' + @Search + N'%'
           OR ISNULL(x.MarketingExecutiveName, N'') LIKE N'%' + @Search + N'%')
      AND (@Status IS NULL OR (@Status = 'active' AND x.IsActive = 1) OR (@Status = 'inactive' AND x.IsActive = 0) OR (@Status = 'suspended' AND x.IsSuspended = 1))
      AND (@Referral IS NULL OR (@Referral = 'yes' AND x.IsReferralDoctor = 1) OR (@Referral = 'no' AND ISNULL(x.IsReferralDoctor, 0) = 0))
      AND (@Speciality IS NULL OR x.PrimarySpecialityName = @Speciality)
      AND (@Department IS NULL OR N', ' + x.DepartmentNames + N',' LIKE N'%, ' + @Department + N',%')
      AND (@DeptType IS NULL OR EXISTS (
            SELECT 1 FROM dbo.DoctorDepartmentMap ddm3
            INNER JOIN dbo.DepartmentMaster dm3 ON dm3.DeptId = ddm3.DeptId
            WHERE ddm3.DoctorId = x.DoctorId AND ddm3.IsActive = 1 AND UPPER(LTRIM(RTRIM(dm3.DeptType))) = @DeptType));

    -- RS1: doctors, in the list's order
    SELECT d.DoctorId,
           ISNULL(d.NamePrefix + ' ', '') + d.FullName  AS FullName,
           d.Gender, d.DateOfBirth, d.PhoneNumber, d.EmailId, d.MedicalLicenseNo, d.Qualification,   -- 2685
           ps.SpecialityName                            AS PrimarySpeciality,
           ss.SpecialityName                            AS SecondarySpeciality,
           ISNULL(dep.Departments, '')                  AS Departments,
           ISNULL(br.Branches, '')                      AS Branches,
           CAST(ISNULL(d.IsReferralDoctor, 0) AS BIT)   AS IsReferralDoctor,
           CAST(ISNULL(d.IsRMO, 0) AS BIT)              AS IsRMO,
           CAST(ISNULL(d.IsUnderPayroll, 0) AS BIT)     AS IsUnderPayroll,
           me.ExecutiveName                             AS MarketingExecutiveName,
           me.ExecutiveType                             AS MarketingExecutiveType,
           d.IsActive,
           CAST(ISNULL(d.IsSuspended, 0) AS BIT)        AS IsSuspended,
           d.SuspendReason, d.SuspendedAt,
           d.JoiningDate, d.CreatedDate
    FROM #F f
    INNER JOIN dbo.DoctorMaster d ON d.DoctorId = f.DoctorId
    INNER JOIN dbo.DoctorSpecialityMaster ps ON ps.SpecialityId = d.PrimarySpecialityId
    LEFT JOIN dbo.DoctorSpecialityMaster ss ON ss.SpecialityId = d.SecondarySpecialityId
    LEFT JOIN dbo.MarketingExecutive me ON me.ExecutiveId = d.MarketingExecutiveId AND me.IsDeleted = 0
    OUTER APPLY (
        SELECT STUFF((SELECT ', ' + dm.DeptName + ISNULL(' (' + NULLIF(UPPER(LTRIM(RTRIM(dm.DeptType))), '') + ')', '')
                      FROM dbo.DoctorDepartmentMap ddm
                      INNER JOIN dbo.DepartmentMaster dm ON dm.DeptId = ddm.DeptId
                      WHERE ddm.DoctorId = d.DoctorId AND ddm.IsActive = 1
                      ORDER BY dm.DeptName
                      FOR XML PATH(''), TYPE).value('.', 'NVARCHAR(MAX)'), 1, 2, '') AS Departments
    ) dep
    OUTER APPLY (
        SELECT STUFF((SELECT ', ' + b.BranchName
                      FROM dbo.Branchmaster b
                      WHERE b.BranchID = d.CreatedBranchId
                         OR EXISTS (SELECT 1 FROM dbo.DoctorBranchMap m WHERE m.DoctorId = d.DoctorId AND m.BranchId = b.BranchID AND m.IsActive = 1)
                      ORDER BY b.IsHOBranch DESC, b.BranchName
                      FOR XML PATH(''), TYPE).value('.', 'NVARCHAR(MAX)'), 1, 2, '') AS Branches
    ) br
    ORDER BY d.IsActive DESC, ISNULL(d.NamePrefix + ' ', '') + d.FullName, d.DoctorId;

    -- RS2: consulting fees of those doctors (the branch's fees when a branch is chosen)
    SELECT m.DoctorId,
           ISNULL(d.NamePrefix + ' ', '') + d.FullName AS DoctorName,
           s.ItemName                                  AS ServiceName,
           CAST(s.ItemCharges AS DECIMAL(18, 2))       AS Amount,
           b.BranchName,
           m.GraceTime
    FROM #F f
    INNER JOIN dbo.DoctorConsultingFeeMap m ON m.DoctorId = f.DoctorId AND m.IsActive = 1
    INNER JOIN dbo.DoctorMaster d ON d.DoctorId = m.DoctorId
    INNER JOIN dbo.ServiceMaster s ON s.ServiceId = m.ServiceId
    LEFT JOIN dbo.Branchmaster b ON b.BranchID = m.BranchId
    WHERE m.BranchId = ISNULL(@BranchId, m.BranchId)
    ORDER BY d.IsActive DESC, ISNULL(d.NamePrefix + ' ', '') + d.FullName, b.BranchName, s.ItemName;

    DROP TABLE #F;
    DROP TABLE #D;
END
GO

PRINT '2685 Doctor qualification - done.';
GO
