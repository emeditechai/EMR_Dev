-- ============================================================================================================
-- 2637 IPD LAB / Radiology orders end to end (2026-12-11)
--   * LabOrder.IsIPD (BIT, default 0): 1 for an order made on the IPD Patient page (LAB / Radiology tabs); old IPD orders
--     (AdmissionId set) are marked too. The LAB / B2C / B2B screens and reports leave them out (SQLScripts/2638).
--   * IPD LAB bill numbers: their own series IPD/<branch code><FY><6 digits>, e.g. IPD/HO2627000001
--     (usp_LAB_GetNextIpdBillNo, OPDBillSequence ModuleCode 'IPDLAB'); the LAB counter series (LAB/...) is not touched.
--     Bills made before keep their LAB/... number.
--   * usp_Api_IpdLab_Order: IsIPD = 1 + the IPD series; the log shows the company's currency symbol.
--   * usp_Api_IpdLab_Collect: collect the samples of an IPD LAB order (at the order, or later from the tab) the way
--     LAB > Sample Collection > Collect All does (usp_SampleCollection_CollectAll: barcodes, time stamp).
--   * usp_Api_IpdLab_List: + per order: samples to collect, printable reports (numeric / microbiology / image).
--   * usp_Api_IpdLab_ItemSamples: the samples of one ordered item (its result view on the IPD page).
--   * usp_LabReporting_GetHeaderList (Lab / Image / Microbiology Reporting lists): @PatientSource (IPD / NONIPD) and the
--     IPD badge columns (IsIPD, IpNo, WardBed). Patched from the live definition.
--   * IPD Patient page controls (not granted to any role): LAB_COLLECT (collect samples), LAB_REPORT (see results, print
--     LAB / radiology reports - also mapped on LabReportDispatch/PrintReportPdf and LabImageReporting/Print).
-- Errors 59950-59959. Safe to re-run. Applied on Dev_EMR.
-- ============================================================================================================
SET NOCOUNT ON;
GO
IF COL_LENGTH('dbo.LabOrder', 'IsIPD') IS NULL
    ALTER TABLE dbo.LabOrder ADD IsIPD BIT NOT NULL CONSTRAINT DF_LabOrder_IsIPD DEFAULT (0);
GO
UPDATE dbo.LabOrder SET IsIPD = 1 WHERE AdmissionId IS NOT NULL AND IsIPD = 0;
GO

-- ── IPD LAB bill number: IPD/<BranchCode><FY><6-digit seq> ─────────────────────────────────────────────────────
CREATE OR ALTER PROCEDURE dbo.usp_LAB_GetNextIpdBillNo
    @BranchId INT,
    @BillNo   NVARCHAR(50) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @BranchCode NVARCHAR(20) = (SELECT UPPER(LTRIM(RTRIM(BranchCode))) FROM dbo.Branchmaster WHERE BranchID = @BranchId);
    IF @BranchCode IS NULL OR @BranchCode = '' SET @BranchCode = 'BR';
    -- financial year Apr-Mar, as the LAB series: Apr 2026 - Mar 2027 = '2627'
    DECLARE @Today DATE = CAST(GETDATE() AS DATE);
    DECLARE @FYStart INT = CASE WHEN MONTH(@Today) >= 4 THEN YEAR(@Today) ELSE YEAR(@Today) - 1 END;
    DECLARE @FY NVARCHAR(4) = RIGHT(CAST(@FYStart AS NVARCHAR(4)), 2) + RIGHT(CAST(@FYStart + 1 AS NVARCHAR(4)), 2);
    DECLARE @NewSeq INT = 0;

    UPDATE dbo.OPDBillSequence WITH (UPDLOCK, ROWLOCK, HOLDLOCK)
    SET @NewSeq = LastSeq = LastSeq + 1
    WHERE BranchId = @BranchId AND FinancialYear = @FY AND ModuleCode = 'IPDLAB';
    IF @@ROWCOUNT = 0
    BEGIN
        BEGIN TRY
            INSERT INTO dbo.OPDBillSequence (BranchId, FinancialYear, ModuleCode, LastSeq, CompanyId)
            VALUES (@BranchId, @FY, 'IPDLAB', 1, ISNULL((SELECT CompanyId FROM dbo.BranchMaster WHERE BranchId = @BranchId), 1));
            SET @NewSeq = 1;
        END TRY
        BEGIN CATCH
            IF ERROR_NUMBER() IN (2627, 2601)
                UPDATE dbo.OPDBillSequence WITH (UPDLOCK, ROWLOCK, HOLDLOCK)
                SET @NewSeq = LastSeq = LastSeq + 1
                WHERE BranchId = @BranchId AND FinancialYear = @FY AND ModuleCode = 'IPDLAB';
            ELSE THROW;
        END CATCH
    END
    SET @BillNo = 'IPD/' + @BranchCode + @FY + RIGHT('000000' + CAST(@NewSeq AS NVARCHAR(10)), 6);
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdLab_Order
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @Items NVARCHAR(MAX), @DoctorId INT = NULL, @Remarks NVARCHAR(300) = NULL
    -- 2637: IsIPD = 1 and the IPD LAB bill series (IPD/<branch code><FY><6 digits>, usp_LAB_GetNextIpdBillNo)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT OFF;
    DECLARE @tc INT = @@TRANCOUNT, @msg NVARCHAR(1000), @now DATETIME = GETDATE();
    BEGIN TRY
        IF @tc = 0 BEGIN TRAN; ELSE SAVE TRAN ipd_sp;
        DECLARE @open BIT, @status VARCHAR(20), @bill INT, @patient INT, @ip NVARCHAR(40), @gender NVARCHAR(20);
        SELECT @open = a.IsOpen, @status = a.Status, @bill = a.BillId, @patient = a.PatientId, @ip = a.IpNo, @gender = p.Gender
        FROM dbo.IpdAdmission a WITH (UPDLOCK) JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
        WHERE a.AdmissionId = @AdmissionId AND a.CompanyId = @CompanyId AND a.BranchId = @BranchId;
        IF @open IS NULL THROW 55001, 'The admission was not found in this branch.', 1;
        IF @open = 0 OR @bill IS NOT NULL OR @status NOT IN ('ADMITTED', 'DISCHARGE_ADVISED')
            THROW 55002, 'Tests can be ordered only for an admitted patient before the final bill.', 1;
        IF @DoctorId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.DoctorMaster WHERE DoctorId = @DoctorId AND CompanyId = @CompanyId AND IsActive = 1)
            THROW 55003, 'Choose the ordering doctor.', 1;

        DECLARE @L TABLE (Seq INT IDENTITY(1,1), ItemType VARCHAR(10), ItemId INT, IsUrgent BIT, Rate DECIMAL(18,2), Code NVARCHAR(100), Name NVARCHAR(300),
                          IsRadiology BIT, Gender NVARCHAR(20), ItemRowId INT NULL);
        IF ISJSON(@Items) = 1
            INSERT @L (ItemType, ItemId, IsUrgent)
            SELECT j.ItemType, j.ItemId, ISNULL(j.IsUrgent, 0) FROM OPENJSON(@Items) WITH (ItemType VARCHAR(10), ItemId INT, IsUrgent BIT) j WHERE j.ItemId > 0;
        IF NOT EXISTS (SELECT 1 FROM @L) THROW 55004, 'Add at least one test.', 1;
        IF EXISTS (SELECT 1 FROM @L WHERE ItemType NOT IN ('Test', 'Profile', 'Package')) THROW 55005, 'Unknown kind of LAB item.', 1;
        IF EXISTS (SELECT ItemType, ItemId FROM @L GROUP BY ItemType, ItemId HAVING COUNT(*) > 1) THROW 55006, 'A test is added twice.', 1;
        UPDATE l SET Rate = x.Rate, Code = x.Code, Name = x.Name, IsRadiology = x.IsRadiology, Gender = x.Gender
        FROM @L l JOIN dbo.fn_Ipd_LabItems(@BranchId, CAST(@now AS DATE)) x ON x.ItemType = l.ItemType AND x.ItemId = l.ItemId;
        SET @msg = (SELECT TOP 1 CONCAT(N'Item ', l.ItemType, N' #', l.ItemId) FROM @L l WHERE l.Rate IS NULL);
        IF @msg IS NOT NULL
        BEGIN
            SET @msg = @msg + N' is not on this branch''s IPD LAB Rate List (Master > IPD Master > IPD LAB Rate List): it cannot be ordered.';
            THROW 55007, @msg, 1;
        END
        SET @msg = (SELECT TOP 1 Name FROM @L WHERE Gender IN (N'Male', N'Female') AND @gender IN (N'Male', N'Female') AND Gender <> @gender);
        IF @msg IS NOT NULL BEGIN SET @msg = N'"' + @msg + N'" is only for ' + (SELECT TOP 1 LOWER(Gender) FROM @L WHERE Name = @msg) + N' patients.'; THROW 55008, @msg, 1; END
        -- the same test still pending (not reported) on this admission
        SET @msg = (SELECT TOP 1 l.Name FROM @L l
                    JOIN dbo.LabOrderItem li ON li.InvestigationId = l.ItemId AND li.IsActive = 1 AND li.[Type] = CASE WHEN l.ItemType = 'Package' THEN 'P' ELSE 'I' END
                    JOIN dbo.LabOrder lo ON lo.LabOrderId = li.LabOrderId AND lo.AdmissionId = @AdmissionId AND lo.IsActive = 1
                    WHERE CAST(lo.OrderDate AS DATE) = CAST(@now AS DATE)
                      AND NOT EXISTS (SELECT 1 FROM dbo.labentrydetails e WHERE e.LabOrderId = lo.LabOrderId AND e.ReportStatusId = 5 AND e.IsActive = 1));
        IF @msg IS NOT NULL AND NOT EXISTS (SELECT 1 FROM @L WHERE IsUrgent = 1)
        BEGIN SET @msg = N'"' + @msg + N'" is already ordered today and not yet reported. Mark it urgent to order it again.'; THROW 55009, @msg, 1; END

        DECLARE @total DECIMAL(18,2) = (SELECT SUM(Rate) FROM @L), @billNo NVARCHAR(50), @order INT;
        EXEC dbo.usp_LAB_GetNextIpdBillNo @BranchId = @BranchId, @BillNo = @billNo OUTPUT;   -- 2637: own series, not the LAB counter's
        INSERT dbo.LabOrder (PatientId, BranchId, OrderDate, BillNo, TokenNo, TotalAmount, CollectionType, PhlebotomistId, BookingDate, IsUrgent, CreatedBy, CreatedDate, IsActive,
                             IsB2B, AdmissionId, OrderedByDoctorId, IpdRemarks, IsIPD)
        VALUES (@patient, @BranchId, @now, @billNo, NULL, @total, 'Lab', NULL, @now, CASE WHEN EXISTS (SELECT 1 FROM @L WHERE IsUrgent = 1) THEN 1 ELSE 0 END,
                @UserId, @now, 1, 0, @AdmissionId, @DoctorId, NULLIF(LTRIM(RTRIM(@Remarks)), N''), 1);
        SET @order = CAST(SCOPE_IDENTITY() AS INT);
        INSERT dbo.LabOrderItem (LabOrderId, InvestigationId, [Type], Price, IsUrgent, CreatedBy, CreatedDate, IsActive)
        SELECT @order, ItemId, CASE WHEN ItemType = 'Package' THEN 'P' ELSE 'I' END, Rate, IsUrgent, @UserId, @now, 1 FROM @L ORDER BY Seq;
        UPDATE l SET ItemRowId = li.LabOrderItemId
        FROM @L l JOIN dbo.LabOrderItem li ON li.LabOrderId = @order AND li.InvestigationId = l.ItemId AND li.[Type] = CASE WHEN l.ItemType = 'Package' THEN 'P' ELSE 'I' END;
        -- settled at the LAB counter as credit to the IP bill (no payment lines: no cash, receipt or day-closing effect)
        INSERT dbo.PaymentHeader (ModuleCode, ModuleRefId, BranchId, PatientId, SubTotal, LineDiscountTotal, HeaderDiscountType, HeaderDiscountValue, HeaderDiscountAmount,
               NetAmount, TotalPaid, BalanceDue, PaymentStatus, Notes, CreatedDate, CreatedBy, IsActive, TotalCgstAmount, TotalSgstAmount, TotalIgstAmount, CompanyId, RoundOffAmount)
        VALUES ('LAB', @order, @BranchId, @patient, @total, 0, NULL, 0, 0, @total, 0, 0, 'P', LEFT(N'IPD credit: charged to IP bill ' + @ip, 500), @now, @UserId, 1, 0, 0, 0, @CompanyId, 0);
        -- the IP bill
        DECLARE @s INT = 1, @n INT = (SELECT COUNT(*) FROM @L), @cid BIGINT, @h VARCHAR(20), @code NVARCHAR(50), @name NVARCHAR(250), @rate DECIMAL(18,2), @row INT;
        WHILE @s <= @n
        BEGIN
            SELECT @h = CASE WHEN IsRadiology = 1 THEN 'RADIOLOGY' ELSE 'LAB' END, @code = LEFT(Code, 50), @name = LEFT(Name + CASE WHEN IsUrgent = 1 THEN N' (urgent)' ELSE N'' END, 250),
                   @rate = Rate, @row = ItemRowId FROM @L WHERE Seq = @s;
            EXEC dbo.usp_Ipd_PostCharge @AdmissionId = @AdmissionId, @UserId = @UserId, @Head = @h, @ItemCode = @code, @ItemName = @name, @SourceModule = 'LAB',
                 @SourceId = @row, @SourceNo = @billNo, @DoctorId = @DoctorId, @ChargeAt = @now, @Qty = 1, @Rate = @rate, @Discount = 0, @GstPercent = 0,
                 @MasterRate = @rate, @RefKind = 'LAB', @RefId = @order, @ChargeId = @cid OUTPUT;
            SET @s += 1;
        END
        INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
        SELECT @AdmissionId, 'LAB_ORDER', LEFT(CONCAT(N'LAB order ', @billNo, N' (', @n, N' item(s), ', ISNULL((SELECT TOP 1 Symbol FROM dbo.vw_CompanyCurrency WHERE CompanyId = @CompanyId), N''), FORMAT(@total, 'N2'), N'): ', STRING_AGG(CAST(Name AS NVARCHAR(MAX)), N', ')), 1000), @UserId FROM @L;
        IF @tc = 0 COMMIT;
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @order AS LabOrderId, @billNo AS BillNo, @total AS Total, @n AS Items;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() = -1 OR (XACT_STATE() = 1 AND @tc = 0) ROLLBACK; ELSE IF XACT_STATE() = 1 ROLLBACK TRAN ipd_sp;
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdLab_List @CompanyId INT, @AdmissionId INT, @Kind VARCHAR(3) = NULL, @IncludeCancelled BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.IpdAdmission WHERE AdmissionId = @AdmissionId AND CompanyId = @CompanyId) RETURN;
    SELECT lo.LabOrderId, lo.BillNo, lo.TokenNo, lo.OrderDate, li.LabOrderItemId, li.[Type] AS ItemKind, li.InvestigationId, li.Price, li.IsUrgent,
           CAST(li.IsActive AS BIT) AS IsActive,
           COALESCE(CASE WHEN li.[Type] = 'P' THEN h.Profile_Name END, i.Test_Name) AS ItemName,
           COALESCE(CASE WHEN li.[Type] = 'P' THEN h.Profile_Code END, i.Test_Code) AS ItemCode,
           CASE WHEN li.[Type] = 'P' THEN 'Package' WHEN ISNULL(i.Is_Profile_Test, 0) = 1 THEN 'Profile' ELSE 'Test' END AS ItemType,
           dep.DeptName AS DepartmentName,
           CAST(CASE WHEN dep.DeptName LIKE N'%Radiolog%' OR dep.DeptName LIKE N'%Imaging%' OR dep.DeptName LIKE N'%X-Ray%' OR dep.DeptName LIKE N'%Sonograph%' THEN 1 ELSE 0 END AS BIT) AS IsRadiology,
           d.FullName AS OrderedByDoctor, u.FullName AS OrderedByUser, lo.IpdRemarks,
           st.Samples, st.Collected, st.Rejected, st.Recollect, st.BarcodeNo, st.Entered, st.ReportLevel,
           CASE WHEN li.IsActive = 0 THEN 'CANCELLED' WHEN st.ReportLevel = 3 THEN 'REPORTED' WHEN st.ReportLevel = 2 THEN 'VALIDATED'
                WHEN st.ReportLevel = 1 OR st.Entered > 0 THEN 'IN_PROCESS' WHEN st.Rejected > 0 OR st.Recollect > 0 THEN 'RECOLLECT'
                WHEN st.Collected > 0 THEN 'COLLECTED' ELSE 'ORDERED' END AS ItemStatus,
           CAST(CASE WHEN li.IsActive = 1 AND ISNULL(st.Collected, 0) = 0 AND ISNULL(st.Entered, 0) = 0 AND a.BillId IS NULL AND a.IsOpen = 1 THEN 1 ELSE 0 END AS BIT) AS CanCancel,
           c.ChargeId, c.Status AS ChargeStatus, c.CancelReason,
           -- 2637: the order (bill) as a whole - samples still to collect, and what each of its reports can print
           -- (validated / approved results, read the way the reports pick them: ufn_Lab_ReportingTypeKey)
           CAST(lo.IsIPD AS BIT) AS IsIPD, lo.IsActive AS OrderActive, ISNULL(ps.PendingSamples, 0) AS PendingSamples, ISNULL(ps.OrderSamples, 0) AS OrderSamples,
           ISNULL(rp.NumericReady, 0) AS NumericReady, ISNULL(rp.TemplateReady, 0) AS TemplateReady, ISNULL(rp.ImageReady, 0) AS ImageReady,
           ISNULL(rp.ApprovedReady, 0) AS ApprovedReady, ISNULL(rp.AllReady, 0) AS AllReady
    FROM dbo.LabOrder lo
    JOIN dbo.IpdAdmission a ON a.AdmissionId = lo.AdmissionId
    JOIN dbo.LabOrderItem li ON li.LabOrderId = lo.LabOrderId
    LEFT JOIN dbo.LabInvestigationMaster i ON li.[Type] <> 'P' AND i.Test_ID = li.InvestigationId
    LEFT JOIN dbo.LabInvestigationProfileHeader h ON li.[Type] = 'P' AND h.Profile_ID = li.InvestigationId
    LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = i.Department_ID
    LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = lo.OrderedByDoctorId
    LEFT JOIN dbo.Users u ON u.Id = lo.CreatedBy
    OUTER APPLY dbo.fn_Ipd_LabItemStatus(li.LabOrderItemId) st
    OUTER APPLY (SELECT COUNT(*) AS OrderSamples,
                        SUM(CASE WHEN sc.CollectionstatusID IS NULL OR sc.CollectionstatusID IN (1, 3) THEN 1 ELSE 0 END) AS PendingSamples
                 FROM dbo.SampleCollection sc WHERE sc.Laborderid = lo.LabOrderId AND sc.Is_Active = 1 AND ISNULL(sc.Iscancelled, 0) = 0) ps
    OUTER APPLY (SELECT SUM(CASE WHEN k.TypeKey = N'numeric' THEN 1 ELSE 0 END) AS NumericReady,
                        SUM(CASE WHEN k.TypeKey = N'template' THEN 1 ELSE 0 END) AS TemplateReady,
                        SUM(CASE WHEN k.TypeKey NOT IN (N'numeric', N'template') THEN 1 ELSE 0 END) AS ImageReady,
                        SUM(CASE WHEN e.ReportStatusId = 5 THEN 1 ELSE 0 END) AS ApprovedReady, COUNT(*) AS AllReady
                 FROM dbo.SampleCollection sc
                 JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
                 JOIN dbo.labentrydetails e ON e.SamplecollectionID = sc.samplecollectionID AND e.IsActive = 1 AND e.ReportStatusId IN (3, 5)
                      AND (NULLIF(LTRIM(RTRIM(e.TestValue)), N'') IS NOT NULL OR NULLIF(LTRIM(RTRIM(CAST(e.Template_Html AS NVARCHAR(MAX)))), N'') IS NOT NULL)
                 CROSS APPLY (SELECT dbo.ufn_Lab_ReportingTypeKey(lim.Reporting_Type, sc.ProfileId) AS TypeKey) k
                 WHERE sc.Laborderid = lo.LabOrderId AND sc.Is_Active = 1 AND ISNULL(sc.Iscancelled, 0) = 0 AND sc.CollectionstatusID = 2) rp
    OUTER APPLY (SELECT TOP 1 x.ChargeId, x.Status, x.CancelReason FROM dbo.IpdCharge x WHERE x.AdmissionId = lo.AdmissionId AND x.SourceModule = 'LAB' AND x.SourceId = li.LabOrderItemId ORDER BY x.ChargeId DESC) c
    WHERE lo.AdmissionId = @AdmissionId AND (ISNULL(@IncludeCancelled, 0) = 1 OR li.IsActive = 1)
      AND (@Kind IS NULL
           OR (@Kind = 'RAD' AND (dep.DeptName LIKE N'%Radiolog%' OR dep.DeptName LIKE N'%Imaging%' OR dep.DeptName LIKE N'%X-Ray%' OR dep.DeptName LIKE N'%Sonograph%'))
           OR (@Kind = 'LAB' AND NOT (ISNULL(dep.DeptName, N'') LIKE N'%Radiolog%' OR ISNULL(dep.DeptName, N'') LIKE N'%Imaging%' OR ISNULL(dep.DeptName, N'') LIKE N'%X-Ray%' OR ISNULL(dep.DeptName, N'') LIKE N'%Sonograph%')))
    ORDER BY lo.OrderDate DESC, lo.LabOrderId DESC, li.LabOrderItemId;
END;
GO

-- ── collect the samples of an IPD LAB order (Sample Collection > Collect All: tube barcodes, date / time now) ─────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdLab_Collect
    @CompanyId INT, @BranchId INT, @UserId INT, @AdmissionId INT, @LabOrderId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @bill NVARCHAR(100), @pending INT, @left INT;
    BEGIN TRY
        SELECT @bill = lo.BillNo
        FROM dbo.LabOrder lo JOIN dbo.IpdAdmission a ON a.AdmissionId = lo.AdmissionId
        WHERE lo.LabOrderId = @LabOrderId AND lo.AdmissionId = @AdmissionId AND a.CompanyId = @CompanyId AND a.BranchId = @BranchId AND lo.IsActive = 1;
        IF @bill IS NULL THROW 59950, 'The LAB order was not found on this admission.', 1;
        SET @pending = (SELECT COUNT(*) FROM dbo.SampleCollection WHERE Laborderid = @LabOrderId AND Is_Active = 1 AND ISNULL(Iscancelled, 0) = 0
                                                                     AND (CollectionstatusID IS NULL OR CollectionstatusID IN (1, 3)));
        IF @pending = 0 THROW 59951, 'Every sample of this order is already collected.', 1;

        CREATE TABLE #c (RowsUpdated INT);
        INSERT #c EXEC dbo.usp_SampleCollection_CollectAll @LabOrderId = @LabOrderId, @UserId = @UserId, @EnforceHomeHandover = 0;
        SET @left = (SELECT COUNT(*) FROM dbo.SampleCollection WHERE Laborderid = @LabOrderId AND Is_Active = 1 AND ISNULL(Iscancelled, 0) = 0
                                                                  AND (CollectionstatusID IS NULL OR CollectionstatusID IN (1, 3)));
        INSERT dbo.IpdStatusLog (AdmissionId, Action, Remarks, CreatedBy)
        VALUES (@AdmissionId, 'LAB_COLLECT', LEFT(CONCAT(N'LAB samples collected: ', @bill, N' (', @pending - @left, N' sample(s))'), 1000), @UserId);
        SELECT CAST(1 AS BIT) AS Success, CAST(NULL AS NVARCHAR(600)) AS Error, @pending - @left AS Collected, @left AS StillPending, @bill AS BillNo;
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() >= 50000 SELECT CAST(0 AS BIT) AS Success, ERROR_MESSAGE() AS Error; ELSE THROW;
    END CATCH
END;
GO

-- ── the samples of one ordered item (a test, a profile or a package) - for its result view ───────────────────
CREATE OR ALTER PROCEDURE dbo.usp_Api_IpdLab_ItemSamples @CompanyId INT, @AdmissionId INT, @LabOrderItemId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT li.LabOrderItemId, li.LabOrderId, lo.BillNo, lo.OrderDate, CAST(li.IsActive AS BIT) AS IsActive,
           COALESCE(CASE WHEN li.[Type] = 'P' THEN h.Profile_Name END, i.Test_Name) AS ItemName,
           COALESCE(CASE WHEN li.[Type] = 'P' THEN h.Profile_Code END, i.Test_Code) AS ItemCode,
           CASE WHEN li.[Type] = 'P' THEN 'Package' WHEN ISNULL(i.Is_Profile_Test, 0) = 1 THEN 'Profile' ELSE 'Test' END AS ItemType
    FROM dbo.LabOrderItem li
    JOIN dbo.LabOrder lo ON lo.LabOrderId = li.LabOrderId
    JOIN dbo.IpdAdmission a ON a.AdmissionId = lo.AdmissionId
    LEFT JOIN dbo.LabInvestigationMaster i ON li.[Type] <> 'P' AND i.Test_ID = li.InvestigationId
    LEFT JOIN dbo.LabInvestigationProfileHeader h ON li.[Type] = 'P' AND h.Profile_ID = li.InvestigationId
    WHERE li.LabOrderItemId = @LabOrderItemId AND lo.AdmissionId = @AdmissionId AND a.CompanyId = @CompanyId;
    IF @@ROWCOUNT = 0 BEGIN SELECT CAST(NULL AS BIGINT) AS SampleCollectionId WHERE 1 = 0; RETURN; END

    -- the item's samples, matched as fn_Ipd_LabItemStatus matches them
    SELECT sc.samplecollectionID AS SampleCollectionId
    FROM dbo.LabOrderItem li
    JOIN dbo.SampleCollection sc ON sc.Laborderid = li.LabOrderId AND ISNULL(sc.Iscancelled, 0) = 0
         AND ((li.[Type] = 'P' AND sc.PackageId = li.InvestigationId)
           OR (li.[Type] <> 'P' AND sc.PackageId IS NULL AND (sc.ProfileId IN (SELECT Profile_ID FROM dbo.LabInvestigationProfileHeader WHERE Test_ID = li.InvestigationId)
                                                          OR (sc.ProfileId IS NULL AND sc.InvestigationID = li.InvestigationId))))
    WHERE li.LabOrderItemId = @LabOrderItemId;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_LabReporting_GetHeaderList
    @BranchId        INT,
    @FromDate        DATETIME      = NULL,
    @ToDate          DATETIME      = NULL,
    @DateFilterType  VARCHAR(20)   = 'BookingDate',
    @StatusFilter    VARCHAR(50)   = 'All',
    @Search          NVARCHAR(100) = NULL,
    @DepartmentId    INT           = NULL,
    @CategoryId      INT           = NULL,
    @SubCategoryId   INT           = NULL,
    -- Department Access of the logged-in user (User Master), comma separated DeptIds.
    -- NULL = not restricted (super admin / other callers); '' = no department -> nothing is listed.
    @AllowedDepartmentIds NVARCHAR(MAX) = NULL,
    @ReportingType   NVARCHAR(50)  = 'Numeric',
    -- 2637: NULL = every order; 'IPD' = ordered from an IPD admission (LabOrder.IsIPD); 'NONIPD' = OPD / walk-in / B2B
    @PatientSource   VARCHAR(10)   = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @RestrictDept BIT = CASE WHEN @AllowedDepartmentIds IS NULL THEN 0 ELSE 1 END;
    DECLARE @AllowedDept TABLE (DeptId INT PRIMARY KEY);
    IF @RestrictDept = 1
        INSERT INTO @AllowedDept (DeptId)
        SELECT DISTINCT TRY_CAST(LTRIM(RTRIM(value)) AS INT)
        FROM STRING_SPLIT(@AllowedDepartmentIds, ',')
        WHERE TRY_CAST(LTRIM(RTRIM(value)) AS INT) IS NOT NULL;

    IF @FromDate IS NULL
        SET @FromDate = CAST(CAST(GETDATE() AS DATE) AS DATETIME);
    
    IF @ToDate IS NULL
        SET @ToDate = DATEADD(SECOND, 86399, CAST(CAST(GETDATE() AS DATE) AS DATETIME));
    ELSE IF CAST(@ToDate AS TIME) = '00:00:00'
        SET @ToDate = DATEADD(SECOND, 86399, CAST(CAST(@ToDate AS DATE) AS DATETIME));

    WITH EligibleOrders AS (
        SELECT 
            sc.Laborderid,
            COUNT(1) AS TotalInHouseTests,
            SUM(CASE WHEN sc.CollectionstatusID = 2 THEN 1 ELSE 0 END) AS CollectedInHouseTests,
            MIN(sc.Bookingdatetime) AS MinBookingDateTime,
            MIN(sc.Orderdate) AS MinOrderDate,
            MIN(CASE WHEN sc.CollectionstatusID = 2 AND sc.Samplecollectiondate IS NOT NULL
                     THEN CAST(sc.Samplecollectiondate AS DATETIME) + CAST(ISNULL(sc.Samplecollectiontime, '00:00') AS DATETIME) END) AS MinCollectionDateTime,
            MAX(CASE WHEN sc.IsTransferred = 1 THEN 1 ELSE 0 END) AS HasTransferredSamples,
            MAX(CASE WHEN sc.IsTransferred = 1 THEN sc.SourceBranchID ELSE NULL END) AS TransferredSourceBranchId,
            MAX(CASE WHEN sc.IsTransferred = 1 THEN sc.TransferredDate ELSE NULL END) AS TransferredDate
        FROM dbo.SampleCollection sc
        INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
        WHERE (
            -- Native non-transferred sample at this branch
            (ISNULL(sc.IsTransferred, 0) = 0 AND sc.BranchID = @BranchId)
            -- OR sample transferred TO this branch AND received
            OR (sc.IsTransferred = 1 AND sc.TargetBranchID = @BranchId AND sc.IsReceived = 1)
            -- transferred out of this branch but APPROVED at the target: the bill belongs to the source branch again
            OR (sc.IsTransferred = 1 AND sc.SourceBranchID = @BranchId
                AND EXISTS (SELECT 1 FROM dbo.labentrydetails l_ap
                            WHERE l_ap.SamplecollectionID = sc.samplecollectionID
                              AND l_ap.IsActive = 1 AND l_ap.ReportStatusId = 5))
        )
          AND sc.Is_Active = 1
          AND sc.Iscancelled = 0
          AND ISNULL(sc.IsoutSource, 0) = 0
          AND (@ReportingType IS NULL OR dbo.ufn_Lab_ReportingTypeKey(lim.Reporting_Type, sc.ProfileId) = LOWER(LTRIM(RTRIM(@ReportingType))))
          AND (@RestrictDept = 0 OR sc.DepartmentID IN (SELECT DeptId FROM @AllowedDept))
        GROUP BY sc.Laborderid
        HAVING SUM(CASE WHEN sc.CollectionstatusID = 2 THEN 1 ELSE 0 END) > 0
           -- 2419: a Home Collection (Phlebotomist App branch) comes for reporting only once it is handed over to the lab
           AND dbo.fn_LabHomeCollectionHold(sc.Laborderid) IS NULL
           AND (
               (@DepartmentId IS NULL AND @CategoryId IS NULL AND @SubCategoryId IS NULL)
               OR EXISTS (
                   SELECT 1
                   FROM dbo.SampleCollection sc_f
                   LEFT JOIN dbo.LabInvestigationMaster lim_f ON lim_f.Test_ID = sc_f.InvestigationID
                   WHERE sc_f.Laborderid = sc.Laborderid
                     AND (
                         (ISNULL(sc_f.IsTransferred, 0) = 0 AND sc_f.BranchID = @BranchId)
                         OR (sc_f.IsTransferred = 1 AND sc_f.TargetBranchID = @BranchId AND sc_f.IsReceived = 1)
                         -- transferred out of this branch but APPROVED at the target: the bill belongs to the source branch again
                         OR (sc_f.IsTransferred = 1 AND sc_f.SourceBranchID = @BranchId
                             AND EXISTS (SELECT 1 FROM dbo.labentrydetails l_ap2
                                         WHERE l_ap2.SamplecollectionID = sc_f.samplecollectionID
                                           AND l_ap2.IsActive = 1 AND l_ap2.ReportStatusId = 5))
                     )
                     AND sc_f.Is_Active = 1
                     AND sc_f.Iscancelled = 0
                     AND ISNULL(sc_f.IsoutSource, 0) = 0
                     AND (@ReportingType IS NULL OR dbo.ufn_Lab_ReportingTypeKey(lim_f.Reporting_Type, sc_f.ProfileId) = LOWER(LTRIM(RTRIM(@ReportingType))))
                     AND (@RestrictDept = 0 OR sc_f.DepartmentID IN (SELECT DeptId FROM @AllowedDept))
                     AND (@DepartmentId IS NULL OR sc_f.DepartmentID = @DepartmentId OR lim_f.Department_ID = @DepartmentId)
                     AND (@CategoryId IS NULL OR sc_f.TestcategoryID = @CategoryId OR lim_f.Category_ID = @CategoryId)
                     AND (@SubCategoryId IS NULL OR sc_f.TestsubcategoryID = @SubCategoryId OR lim_f.SubCategory_ID = @SubCategoryId)
               )
           )
    ),
    ReportAggregates AS (
        SELECT 
            eo.Laborderid,
            COUNT(led.LabEntryDetailId) AS TotalEnteredCount,
            SUM(CASE WHEN led.ReportStatusId = 1 THEN 1 ELSE 0 END) AS DraftCount,
            SUM(CASE WHEN led.ReportStatusId = 2 THEN 1 ELSE 0 END) AS EntryCount,
            SUM(CASE WHEN led.ReportStatusId = 3 THEN 1 ELSE 0 END) AS ValidatedCount,
            SUM(CASE WHEN led.ReportStatusId = 5 OR res.StatusCode IN ('REPORT_APPROVE', 'REPORT_APPROVED') THEN 1 ELSE 0 END) AS ApprovedCount
        FROM EligibleOrders eo
        INNER JOIN dbo.SampleCollection sc ON sc.Laborderid = eo.Laborderid 
            AND sc.CollectionstatusID = 2 
            AND ISNULL(sc.IsoutSource, 0) = 0
            AND sc.Is_Active = 1 
            AND sc.Iscancelled = 0
            AND (@RestrictDept = 0 OR sc.DepartmentID IN (SELECT DeptId FROM @AllowedDept))
            AND (
                (ISNULL(sc.IsTransferred, 0) = 0 AND sc.BranchID = @BranchId)
                OR (sc.IsTransferred = 1 AND sc.TargetBranchID = @BranchId AND sc.IsReceived = 1)
                -- transferred out of this branch but APPROVED at the target: the bill belongs to the source branch again
                OR (sc.IsTransferred = 1 AND sc.SourceBranchID = @BranchId
                    AND EXISTS (SELECT 1 FROM dbo.labentrydetails l_ap3
                                WHERE l_ap3.SamplecollectionID = sc.samplecollectionID
                                  AND l_ap3.IsActive = 1 AND l_ap3.ReportStatusId = 5))
            )
        INNER JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = sc.InvestigationID
        LEFT JOIN dbo.labentrydetails led ON led.SamplecollectionID = sc.samplecollectionID AND led.IsActive = 1
        LEFT JOIN dbo.Reportentrystatus res ON res.ReportStatusId = led.ReportStatusId
        WHERE (@ReportingType IS NULL OR dbo.ufn_Lab_ReportingTypeKey(lim.Reporting_Type, sc.ProfileId) = LOWER(LTRIM(RTRIM(@ReportingType))))
        GROUP BY eo.Laborderid
    )
    SELECT 
        lo.LabOrderId,
        lo.BranchId,
        p.PatientId,
        p.PatientCode,
        LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        CASE 
            WHEN p.DateOfBirth IS NOT NULL THEN 
                DATEDIFF(YEAR, p.DateOfBirth, GETDATE()) - 
                CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, p.DateOfBirth, GETDATE()), p.DateOfBirth) > GETDATE() THEN 1 ELSE 0 END
            ELSE NULL 
        END AS Age,
        p.Gender,
        p.PhoneNumber,
        p.EmailId,
        lo.OrderDate,
        ISNULL(lo.BookingDate, eo.MinBookingDateTime) AS BookingDateTime,
        lo.BillNo,
        lo.TokenNo,
        lo.IsUrgent,
        ISNULL(lo.CollectionType, 'Lab') AS CollectionType,
        eo.TotalInHouseTests,
        eo.CollectedInHouseTests,
        CASE 
            WHEN eo.CollectedInHouseTests >= eo.TotalInHouseTests THEN 'Collected'
            ELSE 'Partially Collected'
        END AS SampleCollectionStatus,
        CASE 
            WHEN ra.TotalEnteredCount = 0 THEN 0
            WHEN ra.ApprovedCount = eo.CollectedInHouseTests AND eo.CollectedInHouseTests > 0 THEN 5
            WHEN ra.ValidatedCount = eo.CollectedInHouseTests AND eo.CollectedInHouseTests > 0 THEN 3
            WHEN ra.EntryCount > 0 AND (ra.EntryCount + ra.ValidatedCount + ra.ApprovedCount) = eo.CollectedInHouseTests THEN 2
            WHEN ra.DraftCount > 0 OR ra.TotalEnteredCount > 0 THEN 1
            ELSE 0
        END AS ReportStatusId,
        CASE 
            WHEN ra.TotalEnteredCount = 0 THEN 'Pending Entry'
            WHEN ra.ApprovedCount = eo.CollectedInHouseTests AND eo.CollectedInHouseTests > 0 THEN 'Report Approve'
            WHEN ra.ValidatedCount = eo.CollectedInHouseTests AND eo.CollectedInHouseTests > 0 THEN 'Report Validated'
            WHEN ra.EntryCount > 0 AND (ra.EntryCount + ra.ValidatedCount + ra.ApprovedCount) = eo.CollectedInHouseTests THEN 'Report Entry'
            WHEN ra.DraftCount > 0 OR ra.TotalEnteredCount > 0 THEN 'Draft'
            ELSE 'Pending Entry'
        END AS ReportStatusName,
        CASE 
            WHEN ra.TotalEnteredCount = 0 THEN 'bg-secondary-subtle text-secondary border border-secondary-subtle'
            WHEN ra.ApprovedCount = eo.CollectedInHouseTests AND eo.CollectedInHouseTests > 0 THEN 'bg-info-subtle text-info border border-info-subtle'
            WHEN ra.ValidatedCount = eo.CollectedInHouseTests AND eo.CollectedInHouseTests > 0 THEN 'bg-success-subtle text-success border border-success-subtle'
            WHEN ra.EntryCount > 0 AND (ra.EntryCount + ra.ValidatedCount + ra.ApprovedCount) = eo.CollectedInHouseTests THEN 'bg-primary-subtle text-primary border border-primary-subtle'
            WHEN ra.DraftCount > 0 OR ra.TotalEnteredCount > 0 THEN 'bg-warning-subtle text-warning border border-warning-subtle'
            ELSE 'bg-secondary-subtle text-secondary border border-secondary-subtle'
        END AS ReportBadgeClass,
        ra.TotalEnteredCount,
        ra.DraftCount,
        ra.EntryCount,
        ra.ValidatedCount,
        ra.ApprovedCount,
        eo.HasTransferredSamples,
        eo.TransferredSourceBranchId,
        eo.TransferredDate,
        -- 2637: IPD orders (badge + IP no. and the bed now)
        CAST(ISNULL(lo.IsIPD, 0) AS BIT) AS IsIPD, ia.IpNo, ia.AdmissionId,
        NULLIF(LTRIM(RTRIM(CONCAT(iw.WardName, CASE WHEN ib.BedNumber IS NOT NULL THEN N' · ' + ib.BedNumber END))), N'') AS WardBed
    INTO #FinalOrders
    FROM EligibleOrders eo
    INNER JOIN dbo.LabOrder lo ON lo.LabOrderId = eo.Laborderid
    INNER JOIN dbo.PatientMaster p ON p.PatientId = lo.PatientId
    LEFT JOIN ReportAggregates ra ON ra.Laborderid = eo.Laborderid
    LEFT JOIN dbo.IpdAdmission ia ON ia.AdmissionId = lo.AdmissionId
    LEFT JOIN dbo.BedMaster ib ON ib.BedId = ia.CurrentBedId
    LEFT JOIN dbo.WardMaster iw ON iw.WardId = ib.WardId
    WHERE (UPPER(ISNULL(@PatientSource, '')) NOT IN ('IPD', 'NONIPD')
           OR (UPPER(@PatientSource) = 'IPD' AND ISNULL(lo.IsIPD, 0) = 1)
           OR (UPPER(@PatientSource) = 'NONIPD' AND ISNULL(lo.IsIPD, 0) = 0))
    AND (
        (@DateFilterType = 'BookingDate' AND ISNULL(lo.BookingDate, eo.MinBookingDateTime) BETWEEN @FromDate AND @ToDate)
        OR (@DateFilterType = 'OrderDate' AND lo.OrderDate BETWEEN @FromDate AND @ToDate)
        OR (@DateFilterType = 'CollectionDate' AND eo.MinCollectionDateTime BETWEEN @FromDate AND @ToDate)
    )
    AND (
        @Search IS NULL 
        OR lo.BillNo LIKE '%' + @Search + '%'
        OR lo.TokenNo LIKE '%' + @Search + '%'
        OR p.PatientCode LIKE '%' + @Search + '%'
        OR p.FirstName LIKE '%' + @Search + '%'
        OR p.LastName LIKE '%' + @Search + '%'
        OR p.PhoneNumber LIKE '%' + @Search + '%'
    );

    -- RS 1: Summary Statistics (names read by both screens: TotalOrders, PendingOrders, DraftOrders, EnteredOrders, ValidatedOrders)
    SELECT
        COUNT(1) AS TotalOrders,
        SUM(CASE WHEN ReportStatusName = 'Pending Entry' THEN 1 ELSE 0 END) AS PendingOrders,
        SUM(CASE WHEN ReportStatusName = 'Draft' THEN 1 ELSE 0 END) AS DraftOrders,
        SUM(CASE WHEN ReportStatusName = 'Report Entry' THEN 1 ELSE 0 END) AS EnteredOrders,
        SUM(CASE WHEN ReportStatusName = 'Report Validated' THEN 1 ELSE 0 END) AS ValidatedOrders,
        SUM(CASE WHEN ReportStatusName = 'Report Approve' THEN 1 ELSE 0 END) AS ApprovedOrders
    FROM #FinalOrders;

    -- RS 2: Orders of the clicked card - its status name as the screens send it ("Pending Entry", "Report Entry", ...)
    --        or the short code (Pending, Entered, Validated, Approved)
    DECLARE @NormalizedStatus VARCHAR(50) = UPPER(LTRIM(RTRIM(ISNULL(@StatusFilter, 'ALL'))));

    SELECT *
    FROM #FinalOrders
    WHERE (
        @NormalizedStatus = 'ALL'
        OR (@NormalizedStatus IN ('PENDING', 'PENDING ENTRY') AND ReportStatusName = 'Pending Entry')
        OR (@NormalizedStatus = 'DRAFT' AND ReportStatusName = 'Draft')
        OR (@NormalizedStatus IN ('REPORT ENTRY', 'ENTRY', 'ENTERED') AND ReportStatusName = 'Report Entry')
        OR (@NormalizedStatus IN ('REPORT VALIDATED', 'VALIDATED') AND ReportStatusName = 'Report Validated')
        OR (@NormalizedStatus IN ('REPORT APPROVE', 'REPORT APPROVED', 'APPROVE', 'APPROVED') AND ReportStatusName IN ('Report Approve', 'Report Approved'))
    )
    ORDER BY
        IsUrgent DESC,
        BookingDateTime DESC,
        LabOrderId DESC;

    DROP TABLE #FinalOrders;
END;
GO

-- ── IPD Patient page: LAB_COLLECT, LAB_REPORT (new, not granted to any role) ──────────────────────────────────
DECLARE @pp INT = (SELECT Page_ID FROM dbo.PageMaster WHERE Page_Code = N'IPD.PATIENT' AND CompanyId = 1), @col INT, @rep INT;
IF @pp IS NULL THROW 51500, 'Page IPD.PATIENT is missing (SQLScripts/2424).', 1;
EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @pp, @Control_Code = 'LAB_COLLECT', @Title = N'Collect LAB samples (at the order or later)', @Sort_Order = 167, @Control_ID = @col OUTPUT;
EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @pp, @Control_Code = 'LAB_REPORT', @Title = N'See LAB / radiology results and print the reports', @Sort_Order = 168, @Control_ID = @rep OUTPUT;
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pp, @Control_ID = @col, @App = 'WEB', @Http_Method = 'POST', @Controller = N'IpdLab', @Action = N'CollectSamples', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pp, @Control_ID = @rep, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdLab', @Action = N'ItemResults', @Source = 'SEED';
-- the report print itself is the LAB's (same PDF / page as Lab Report Dispatch), also allowed from the IPD Patient page
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pp, @Control_ID = @rep, @App = 'WEB', @Http_Method = 'GET', @Controller = N'LabReportDispatch', @Action = N'PrintReportPdf', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pp, @Control_ID = @rep, @App = 'WEB', @Http_Method = 'GET', @Controller = N'LabReportDispatch', @Action = N'GetReportTestsJson', @Source = 'SEED';
EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @pp, @Control_ID = @rep, @App = 'WEB', @Http_Method = 'GET', @Controller = N'LabImageReporting', @Action = N'Print', @Source = 'SEED';
GO
UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO
PRINT 'Script 2637 applied: IPD LAB / Radiology orders (IsIPD, IPD bill series, collection, results, report print).';
GO
