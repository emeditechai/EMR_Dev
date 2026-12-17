-- ============================================================================================================
-- Migration: 2683_lab_bill_nabl_tag.sql  (2026-12-16)
-- LAB B2C / B2B bill: a test marked "NABL Accredited Test" in the Investigation Master (or a profile / package marked
-- NABL accredited) shows "(NABL)" after its name on the bill view and the bill print.
-- usp_LabOrder_GetDetail: line items (result set 2) get IsNabl BIT; nothing else changes (body taken from 2623 as
-- deployed). The name itself is not changed in the database - reports and other screens are not affected.
-- Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
CREATE OR ALTER PROCEDURE dbo.usp_LabOrder_GetDetail
(
    @LabOrderId INT
)
AS
BEGIN
    SET NOCOUNT ON;
    SET ANSI_NULLS ON;
    SET QUOTED_IDENTIFIER ON;

    -- RS1: Order Header & Patient Info
    SELECT 
        o.LabOrderId,
        o.PatientId,
        o.BranchId,
        b.BranchName,
        o.OrderDate,
        o.BillNo,
        o.TokenNo,
        o.BookingNo,                                             -- 2384
        CAST(ISNULL(o.IsBookingRequired, 0) AS BIT) AS IsBookingRequired,
        o.TotalAmount,
        o.CollectionType,
        o.PhlebotomistId,
        o.IsUrgent,
        phleb.FullName AS PhlebotomistName,
        ISNULL(o.RefDoctorId, o.ReferralDoctorId) AS ReferralDoctorId,
        COALESCE(NULLIF(LTRIM(RTRIM(ISNULL(rdoc.NamePrefix + ' ', '') + rdoc.FullName)), ''), NULLIF(LTRIM(RTRIM(ISNULL(rd.Salutation, '') + ' ' + ISNULL(rd.DoctorName, ''))), '')) AS ReferralDoctorName,
        me.ExecutiveName AS MarketingExecutiveName, me.ExecutiveType AS MarketingExecutiveType,   -- SQLScripts/2442
        o.BookingDate,
        o.IsActive,
        o.CreatedDate,
        ISNULL(NULLIF(u.FullName, ''), u.Username) AS CreatedByName,
        u.Username AS CreatedByUsername,
        o.IsB2B,
        o.B2BAgentID,
        o.AgentType,
        o.B2BTotal,
        CASE 
            WHEN o.AgentType = 'F' THEN f.Franchise_Name
            WHEN o.AgentType = 'C' THEN corp.Corporate_Name
            ELSE NULL
        END AS AgentName,
        CASE 
            WHEN o.AgentType = 'F' THEN f.Franchise_Code
            WHEN o.AgentType = 'C' THEN corp.Corporate_Code
            ELSE NULL
        END AS AgentCode,
        p.PatientCode,
        o.Beneficiary_ID AS BeneficiaryId, o.Govt_Scheme_Name AS GovtSchemeName /* 2535: snapshot of the B2B government scheme order */,
        LTRIM(RTRIM(ISNULL(p.Salutation, '') + ' ' + ISNULL(p.FirstName, '') + ' ' + ISNULL(p.LastName, ''))) AS PatientName,
        p.PhoneNumber,
        p.EmailId,
        p.Gender, o.LmpDate /* 2453 */,
        p.DateOfBirth,
        DATEDIFF(YEAR, p.DateOfBirth, GETDATE()) - 
            CASE WHEN DATEADD(YEAR, DATEDIFF(YEAR, p.DateOfBirth, GETDATE()), p.DateOfBirth) > GETDATE() THEN 1 ELSE 0 END AS Age,
        p.Address,
        ph.PaymentHeaderId,
        CASE 
            WHEN o.IsB2B = 1 AND ISNULL(ph.TotalPaid, 0) >= ISNULL(o.B2BTotal, o.TotalAmount) THEN 'P'
            WHEN o.IsB2B = 1 AND ISNULL(ph.TotalPaid, 0) > 0 THEN 'R'
            WHEN o.IsB2B = 1 THEN 'U'
            ELSE ISNULL(ph.PaymentStatus, 'U')
        END AS PaymentStatus,
        ISNULL(ph.TotalPaid, 0)       AS TotalPaid,
        CASE 
            WHEN o.IsB2B = 1 THEN 
                CASE WHEN ISNULL(o.B2BTotal, o.TotalAmount) - ISNULL(ph.TotalPaid, 0.00) < 0 THEN 0.00 
                     ELSE ISNULL(o.B2BTotal, o.TotalAmount) - ISNULL(ph.TotalPaid, 0.00) END
            ELSE ISNULL(ph.BalanceDue, o.TotalAmount)
        END AS BalanceDue,
        ISNULL(ph.NetAmount, o.TotalAmount)  AS NetAmount,
        ISNULL(ph.HeaderDiscountAmount, 0)   AS DiscountAmount,
        ISNULL(ph.RoundOffAmount, 0)         AS RoundOffAmount,
        -- why the discount was given and who approved / entered it (asked at billing since 2121)
        NULLIF(LTRIM(RTRIM(ph.DiscountReason)), '') AS DiscountReason,
        ph.DiscountApprovedDate,
        (SELECT ISNULL(NULLIF(LTRIM(RTRIM(x.FullName)), ''), x.Username) FROM dbo.Users x WHERE x.Id = ph.DiscountApprovedBy) AS DiscountApprovedByName,
        (SELECT ISNULL(NULLIF(LTRIM(RTRIM(x.FullName)), ''), x.Username) FROM dbo.Users x WHERE x.Id = ph.DiscountEnteredBy)  AS DiscountEnteredByName
    FROM dbo.LabOrder o
    INNER JOIN dbo.PatientMaster p ON p.PatientId = o.PatientId
    LEFT JOIN dbo.BranchMaster b ON b.BranchID = o.BranchId
    LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = o.LabOrderId AND ph.IsActive = 1
    LEFT JOIN dbo.Users u ON u.Id = o.CreatedBy
    LEFT JOIN dbo.Users phleb ON phleb.Id = o.PhlebotomistId
    LEFT JOIN dbo.ReferralDoctorMaster rd ON rd.ReferralDoctorId = o.ReferralDoctorId
    LEFT JOIN dbo.DoctorMaster rdoc ON rdoc.DoctorId = o.RefDoctorId
    LEFT JOIN dbo.MarketingExecutive me ON me.ExecutiveId = o.MarketingExecutiveId /* 2445 */
    LEFT JOIN dbo.LabFranchiseMaster f ON f.Franchise_ID = o.B2BAgentID AND o.AgentType = 'F'
    LEFT JOIN dbo.CorporateMaster corp ON corp.Corporate_ID = o.B2BAgentID AND o.AgentType = 'C'
    WHERE o.LabOrderId = @LabOrderId;

    -- RS2: Line Items
    SELECT 
        loi.LabOrderItemId,
        loi.LabOrderId,
        loi.InvestigationId,
        ISNULL(loi.Type, 'I') AS Type,
        CASE WHEN loi.Type = 'P' THEN pkg.Profile_Code ELSE lim.Test_Code END AS TestCode,
        CASE WHEN loi.Type = 'P' THEN pkg.Profile_Name ELSE lim.Test_Name END AS TestName,
        CASE WHEN loi.Type = 'P' THEN 'Package' ELSE stm.Sample_Name END AS SampleType,
        CASE WHEN loi.Type = 'P' THEN CAST(ISNULL(pkg.Profile_TAT_Hours, 24) AS NVARCHAR(50)) ELSE CAST(lim.TAT_Hours AS NVARCHAR(50)) END AS TATHours,
        CASE WHEN loi.Type = 'P' THEN 'Package' ELSE dm.DeptName END AS DepartmentName,
        CASE WHEN loi.Type = 'P' THEN 'Package' ELSE cm.Category_Name END AS CategoryName,
        CASE WHEN loi.Type = 'P' THEN 'Package' ELSE scm.SubCategory_Name END AS SubCategoryName,
        loi.Price,
        loi.B2BRate,
        loi.IsUrgent,
        ISNULL(pli.LineDiscountAmount, 0) AS DiscountAmount,
        ISNULL(pli.NetLineAmount, loi.Price) AS NetAmount,
        loi.IsActive,
        -- 2623: the bill lists its lines by Test Category, then Test Sub Category Display Order (a package: its first member)
        ord.CategoryOrder,
        ord.SubCategoryOrder,
        -- 2683: NABL accredited test (or profile / package): the bill view and print show "(NABL)" after its name
        CAST(CASE WHEN loi.Type = 'P' THEN ISNULL(pkg.Profile_NABL_Accredited, 0)
                  ELSE ISNULL(lim.NABL_Accredited, 0) END AS BIT) AS IsNabl
    FROM dbo.LabOrderItem loi
    LEFT JOIN dbo.LabInvestigationProfileHeader pkg ON pkg.Profile_ID = loi.InvestigationId AND loi.Type = 'P'
    LEFT JOIN dbo.LabInvestigationMaster lim ON lim.Test_ID = loi.InvestigationId AND ISNULL(loi.Type, 'I') <> 'P'
    LEFT JOIN dbo.DepartmentMaster dm ON dm.DeptId = lim.Department_ID
    LEFT JOIN dbo.LabTestCategoryMaster cm ON cm.Category_ID = lim.Category_ID
    LEFT JOIN dbo.LabTestSubCategoryMaster scm ON scm.SubCategory_ID = lim.SubCategory_ID
    LEFT JOIN dbo.LabSampleTypeMaster stm ON stm.Sample_Type_ID = lim.Sample_Type_ID
    LEFT JOIN dbo.PaymentHeader ph ON ph.ModuleCode = 'LAB' AND ph.ModuleRefId = loi.LabOrderId AND ph.IsActive = 1
    LEFT JOIN dbo.PaymentLineItem pli ON pli.PaymentHeaderId = ph.PaymentHeaderId 
        AND (pli.ModuleLineRefId = loi.LabOrderItemId OR pli.ModuleLineRefId = loi.InvestigationId)
        AND pli.IsActive = 1
    OUTER APPLY (
        SELECT TOP 1
            ISNULL(o_cat.Display_Order, 9999) AS CategoryOrder,
            ISNULL(o_sub.Display_Order, 9999) AS SubCategoryOrder
        FROM (
            -- a test (or a profile billed as a test): its own category / sub category
            SELECT lim.Category_ID, lim.SubCategory_ID WHERE ISNULL(loi.Type, 'I') <> 'P'
            UNION ALL
            -- a package: its member tests / profiles
            SELECT m.Category_ID, m.SubCategory_ID
            FROM dbo.LabInvestigationProfileDetail pd
            INNER JOIN dbo.LabInvestigationMaster m ON m.Test_ID = pd.Test_ID
            WHERE loi.Type = 'P' AND pd.Profile_ID = loi.InvestigationId AND pd.IsDeleted = 0
        ) x
        LEFT JOIN dbo.LabTestCategoryMaster o_cat    ON o_cat.Category_ID = x.Category_ID
        LEFT JOIN dbo.LabTestSubCategoryMaster o_sub ON o_sub.SubCategory_ID = x.SubCategory_ID
        ORDER BY ISNULL(o_cat.Display_Order, 9999), ISNULL(o_sub.Display_Order, 9999)
    ) ord
    WHERE loi.LabOrderId = @LabOrderId
    ORDER BY ISNULL(ord.CategoryOrder, 9999), ISNULL(ord.SubCategoryOrder, 9999), loi.LabOrderItemId;   -- 2623 (was: LabOrderItemId)

    -- RS3: Payments Recorded
    SELECT 
        pd.PaymentDetailId,
        pm.MethodName,
        pm.MethodCode,
        pd.PaidAmount,
        pd.PaymentDate,
        pd.ReceiptNo,
        pd.TransactionRef,
        pd.ChequeNo,
        pd.BankName,
        pd.UPIRefNo,
        pd.CardLast4,
        pd.Notes,
        -- 2205: who received it, and whether it was collected later against the balance due (same rule as
        -- usp_MoneyReceipt_Get: the bill's PaymentHeader existed before the payment)
        ISNULL(NULLIF(LTRIM(RTRIM(u.FullName)), N''), u.Username) AS ReceivedByName,
        CAST(CASE WHEN DATEDIFF(SECOND, ph.CreatedDate, pd.CreatedDate) > 5 THEN 1 ELSE 0 END AS BIT) AS IsDueCollection
    FROM dbo.PaymentHeader ph
    INNER JOIN dbo.PaymentDetail pd ON pd.PaymentHeaderId = ph.PaymentHeaderId AND pd.IsActive = 1
    LEFT JOIN dbo.PaymentMethodMaster pm ON pm.PaymentMethodId = pd.PaymentMethodId
    LEFT JOIN dbo.Users u ON u.Id = pd.CreatedBy
    WHERE ph.ModuleCode = 'LAB' AND ph.ModuleRefId = @LabOrderId AND ph.IsActive = 1
    ORDER BY pd.PaymentDate, pd.PaymentDetailId;
END;
GO
PRINT '2683 LAB bill NABL tag - done.';
GO
