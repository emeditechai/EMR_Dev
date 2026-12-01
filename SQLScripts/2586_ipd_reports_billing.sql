-- ============================================================================================================
-- Migration: 2586_ipd_reports_billing.sql
-- Reports > IPD > Billing & Collection (B1-B16 of the IPD Reports plan), read through EMR.Api, as Reports > Pharmacy:
--   every report procedure (usp_IpdRpt_*) has the same parameters and answers the same three result sets:
--     1 tiles (one row) · 2 the requested page of rows (@PageSize 0 = every row, for export) · 3 totals (one row, TotalRows)
--   @BranchId NULL = all branches of the company (EMR.Web allows that to the Super Admin only).
--   Collections by receipt date (cash basis); billing by bill date. Figures come from posted documents only.
--   Menu: Reports > IPD > Billing & Collection, one page per report (REPORTS.IPD.BILL.*) with VIEW and EXPORT. No grants.
-- Needs the IPD scripts up to 2578. Safe to re-run.
-- ============================================================================================================
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ── indexes for date-range reports ───────────────────────────────────────────────────────────────────────
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_IpdAdvance_Rpt' AND object_id = OBJECT_ID('dbo.IpdAdvance'))
    CREATE INDEX IX_IpdAdvance_Rpt ON dbo.IpdAdvance (CreatedDate) INCLUDE (AdmissionId, Kind, Amount, IsActive, PaymentHeaderId, CreatedBy);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_IpdBill_Rpt' AND object_id = OBJECT_ID('dbo.IpdBill'))
    CREATE INDEX IX_IpdBill_Rpt ON dbo.IpdBill (CompanyId, BillAt) INCLUDE (BranchId, AdmissionId, Status, Net, CreatedBy);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_IpdCharge_Rpt' AND object_id = OBJECT_ID('dbo.IpdCharge'))
    CREATE INDEX IX_IpdCharge_Rpt ON dbo.IpdCharge (CreatedDate) INCLUDE (AdmissionId, Status, Discount, Net, CancelledAt);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_PaymentHeader_IpdRpt' AND object_id = OBJECT_ID('dbo.PaymentHeader'))
    CREATE INDEX IX_PaymentHeader_IpdRpt ON dbo.PaymentHeader (ModuleCode, ModuleRefId) INCLUDE (BranchId);
GO

-- ── filter lists: 1 users, 2 payment modes, 3 branches, 4 IPD departments, 5 consultants, 6 bill heads, 7 payers ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_Lookups @CompanyId INT, @BranchId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT DISTINCT CAST(u.Id AS VARCHAR(10)) AS Value, ISNULL(NULLIF(u.FullName, ''), u.Username) AS Text
      FROM dbo.Users u
     WHERE u.Id IN (SELECT v.CreatedBy FROM dbo.IpdAdvance v JOIN dbo.IpdAdmission a ON a.AdmissionId = v.AdmissionId WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId)
                    UNION SELECT b.CreatedBy FROM dbo.IpdBill b WHERE b.CompanyId = @CompanyId AND (@BranchId IS NULL OR b.BranchId = @BranchId)
                    UNION SELECT c.CreatedBy FROM dbo.IpdCharge c JOIN dbo.IpdAdmission a ON a.AdmissionId = c.AdmissionId WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId))
     ORDER BY Text;
    SELECT UPPER(MethodCode) AS Value, MethodName AS Text FROM dbo.PaymentMethodMaster WHERE IsActive = 1 AND UPPER(MethodCode) NOT IN ('POINTS') ORDER BY PaymentMethodId;
    SELECT CAST(BranchID AS VARCHAR(10)) AS Value, BranchName + N' (' + BranchCode + N')' AS Text FROM dbo.BranchMaster WHERE CompanyId = @CompanyId AND IsActive = 1 ORDER BY ISNULL(IsHOBranch, 0) DESC, BranchName;
    SELECT CAST(DeptId AS VARCHAR(10)) AS Value, DeptName AS Text FROM dbo.DepartmentMaster WHERE IsActive = 1 AND DeptType = 'IPD' ORDER BY DeptName;
    SELECT DISTINCT CAST(d.DoctorId AS VARCHAR(10)) AS Value, LTRIM(RTRIM(CONCAT(NULLIF(d.NamePrefix, '') + ' ', d.FullName))) AS Text
      FROM dbo.DoctorMaster d WHERE d.DoctorId IN (SELECT ConsultantDoctorId FROM dbo.IpdAdmission WHERE CompanyId = @CompanyId AND (@BranchId IS NULL OR BranchId = @BranchId))
     ORDER BY Text;
    SELECT Head AS Value, HeadName AS Text FROM dbo.fn_Ipd_Heads() WHERE Head NOT IN ('ADJUST') ORDER BY Sort;
    SELECT v.Value, v.Text FROM (VALUES ('CASH', N'Cash / self', 1), ('CORPORATE', N'Corporate', 2), ('INSURANCE', N'Insurance / TPA', 3), ('SCHEME', N'Government scheme', 4)) v (Value, Text, S) ORDER BY v.S;
END
GO

-- ── every IPD receipt and refund (B1, B2): receipts are PaymentDetail rows of module IPD, refunds are IpdAdvance REFUND ──
CREATE OR ALTER FUNCTION dbo.fn_IpdRpt_Collections (@CompanyId INT, @BranchId INT, @From DATETIME, @To DATETIME)
RETURNS TABLE
AS RETURN
(
    SELECT pd.PaymentDetailId AS Seq, br.BranchCode, pd.ReceiptNo AS DocNo, COALESCE(pd.PaymentDate, pd.CreatedDate) AS TxnDate, a.AdmissionId, a.IpNo,
           LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, a.PayerType,
           CAST(CASE WHEN v.Kind = 'ADVANCE' THEN 'ADVANCE' WHEN a.DischargeAt IS NOT NULL AND COALESCE(pd.PaymentDate, pd.CreatedDate) > a.DischargeAt THEN 'POSTDIS' ELSE 'SETTLE' END AS VARCHAR(10)) AS KindCode,
           CAST(CASE WHEN v.Kind = 'ADVANCE' THEN N'Advance' WHEN a.DischargeAt IS NOT NULL AND COALESCE(pd.PaymentDate, pd.CreatedDate) > a.DischargeAt THEN N'After discharge' ELSE N'Bill settlement' END AS NVARCHAR(30)) AS KindText,
           UPPER(pm.MethodCode) AS Mode, pm.MethodName, COALESCE(NULLIF(pd.UPIRefNo, ''), NULLIF(pd.TransactionRef, ''), pd.ChequeNo) AS Reference,
           CAST(pd.PaidAmount AS DECIMAL(18,2)) AS Amount, pd.CreatedBy
      FROM dbo.PaymentDetail pd
      JOIN dbo.PaymentHeader ph ON ph.PaymentHeaderId = pd.PaymentHeaderId AND RTRIM(ph.ModuleCode) = 'IPD'
      JOIN dbo.IpdAdmission a ON a.AdmissionId = ph.ModuleRefId
      JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
      JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      JOIN dbo.PaymentMethodMaster pm ON pm.PaymentMethodId = pd.PaymentMethodId
      OUTER APPLY (SELECT TOP 1 x.Kind FROM dbo.IpdAdvance x WHERE x.PaymentHeaderId = ph.PaymentHeaderId AND x.Kind IN ('ADVANCE', 'SETTLE')) v
     WHERE pd.IsActive = 1 AND a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId)
       AND COALESCE(pd.PaymentDate, pd.CreatedDate) >= @From AND COALESCE(pd.PaymentDate, pd.CreatedDate) < @To
    UNION ALL
    SELECT 1000000000 + v.AdvanceId, br.BranchCode, v.DocNo, v.CreatedDate, a.AdmissionId, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))), p.PatientCode, a.PayerType,
           'REFUND', N'Refund', UPPER(ISNULL(pm.MethodCode, v.Mode)), ISNULL(pm.MethodName, v.Mode), v.RefNo, CAST(-v.Amount AS DECIMAL(18,2)), v.CreatedBy
      FROM dbo.IpdAdvance v
      JOIN dbo.IpdAdmission a ON a.AdmissionId = v.AdmissionId
      JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
      JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      OUTER APPLY (SELECT TOP 1 m.MethodCode, m.MethodName FROM dbo.PaymentMethodMaster m WHERE m.MethodName = v.Mode OR UPPER(m.MethodCode) = UPPER(v.Mode)) pm
     WHERE v.Kind = 'REFUND' AND v.IsActive = 1 AND a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId)
       AND v.CreatedDate >= @From AND v.CreatedDate < @To
);
GO

-- ── B1 Daily Collection Register: every receipt and refund with its payment mode ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_CollectionRegister
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT c.*, (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = c.CreatedBy) AS UserName, ROW_NUMBER() OVER (ORDER BY c.TxnDate, c.Seq) AS Rn INTO #R
      FROM dbo.fn_IpdRpt_Collections(@CompanyId, @BranchId, @From, @end) c
     WHERE (@UserId IS NULL OR c.CreatedBy = @UserId) AND (@Mode IS NULL OR c.Mode = @Mode) AND (@Payer IS NULL OR c.PayerType = @Payer)
       AND (@Option IS NULL OR c.KindCode = @Option)
       AND (@Search IS NULL OR c.DocNo LIKE @like OR c.IpNo LIKE @like OR c.PatientName LIKE @like OR c.PatientCode LIKE @like OR c.Reference LIKE @like);
    SELECT COUNT(CASE WHEN Amount > 0 THEN 1 END) AS Receipts,
           ISNULL(SUM(CASE WHEN Mode = 'CASH' AND Amount > 0 THEN Amount END), 0) AS Cash, ISNULL(SUM(CASE WHEN Mode = 'CARD' AND Amount > 0 THEN Amount END), 0) AS Card,
           ISNULL(SUM(CASE WHEN Mode = 'UPI' AND Amount > 0 THEN Amount END), 0) AS Upi, ISNULL(SUM(CASE WHEN Mode NOT IN ('CASH', 'CARD', 'UPI') AND Amount > 0 THEN Amount END), 0) AS Bank,
           ISNULL(SUM(CASE WHEN Amount < 0 THEN -Amount END), 0) AS Refunds, ISNULL(SUM(Amount), 0) AS Net
      FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(Amount) AS Amount FROM #R;
END
GO

-- ── B2 Collection Summary: day / month by user and payment mode (matches the IPD day closing) ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_CollectionSummary
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT CASE WHEN @Option = 'MONTH' THEN DATEFROMPARTS(YEAR(c.TxnDate), MONTH(c.TxnDate), 1) ELSE CAST(c.TxnDate AS DATE) END AS PeriodDate,
           CASE WHEN @Option IN ('DAY', 'MONTH') THEN NULL ELSE c.CreatedBy END AS U, c.Mode, c.Amount
      INTO #C FROM dbo.fn_IpdRpt_Collections(@CompanyId, @BranchId, @From, @end) c
     WHERE (@UserId IS NULL OR c.CreatedBy = @UserId) AND (@Payer IS NULL OR c.PayerType = @Payer);
    SELECT x.*, CASE WHEN @Option = 'MONTH' THEN FORMAT(x.PeriodDate, 'MMM yyyy') ELSE FORMAT(x.PeriodDate, 'dd MMM yyyy') END AS PeriodLabel,
           CASE WHEN x.U IS NULL THEN N'All users' ELSE (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = x.U) END AS UserName, ROW_NUMBER() OVER (ORDER BY x.PeriodDate, x.U) AS Rn
      INTO #R FROM (
        SELECT PeriodDate, U, COUNT(CASE WHEN Amount > 0 THEN 1 END) AS Receipts,
               SUM(CASE WHEN Mode = 'CASH' AND Amount > 0 THEN Amount ELSE 0 END) AS Cash, SUM(CASE WHEN Mode = 'CARD' AND Amount > 0 THEN Amount ELSE 0 END) AS Card,
               SUM(CASE WHEN Mode = 'UPI' AND Amount > 0 THEN Amount ELSE 0 END) AS Upi, SUM(CASE WHEN Mode NOT IN ('CASH', 'CARD', 'UPI') AND Amount > 0 THEN Amount ELSE 0 END) AS Bank,
               SUM(CASE WHEN Amount > 0 THEN Amount ELSE 0 END) AS Collected, SUM(CASE WHEN Amount < 0 THEN -Amount ELSE 0 END) AS Refunds,
               SUM(CASE WHEN Mode = 'CASH' THEN Amount ELSE 0 END) AS NetCash, SUM(Amount) AS Net
          FROM #C GROUP BY PeriodDate, U) x;
    SELECT ISNULL(SUM(Receipts), 0) AS Receipts, ISNULL(SUM(Collected), 0) AS Collected, ISNULL(SUM(Refunds), 0) AS Refunds, ISNULL(SUM(NetCash), 0) AS NetCash,
           ISNULL(SUM(Net - NetCash), 0) AS NetNonCash, ISNULL(SUM(Net), 0) AS Net FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(Receipts) AS Receipts, SUM(Cash) AS Cash, SUM(Card) AS Card, SUM(Upi) AS Upi, SUM(Bank) AS Bank, SUM(Collected) AS Collected,
           SUM(Refunds) AS Refunds, SUM(NetCash) AS NetCash, SUM(Net) AS Net FROM #R;
END
GO

-- ── B3 Advance / Deposit Register: per admission received, refunded, adjusted against the bill and still held ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_AdvanceRegister
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT a.AdmissionId INTO #A FROM dbo.IpdAdmission a
     WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId) AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND EXISTS (SELECT 1 FROM dbo.IpdAdvance v WHERE v.AdmissionId = a.AdmissionId AND v.IsActive = 1 AND v.Kind IN ('ADVANCE', 'REFUND') AND v.CreatedDate >= @From AND v.CreatedDate < @end
                   AND (@UserId IS NULL OR v.CreatedBy = @UserId));
    SELECT x.*, CAST(CASE WHEN x.Held > 0.5 THEN N'Held' WHEN x.Adjusted > 0 AND x.TotalRefunded > 0 THEN N'Adjusted, rest refunded' WHEN x.Adjusted > 0 THEN N'Adjusted against the bill'
                     WHEN x.TotalRefunded > 0 THEN N'Refunded' ELSE N'-' END AS NVARCHAR(40)) AS DepositStatus,
           ROW_NUMBER() OVER (ORDER BY x.AdmissionAt, x.AdmissionId) AS Rn
      INTO #R FROM (
        SELECT a.AdmissionId, br.BranchCode, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, a.AdmissionAt, a.Status AS AdmissionStatus, a.PayerType,
               ISNULL(m.RecIn, 0) AS ReceivedInPeriod, ISNULL(m.RefIn, 0) AS RefundedInPeriod, ISNULL(m.Rec, 0) AS TotalReceived, ISNULL(m.Ref, 0) AS TotalRefunded,
               CAST(ISNULL(CASE WHEN b.Status = 'FINAL' THEN b.AdvanceAdjusted END, 0) AS DECIMAL(18,2)) AS Adjusted,
               CAST(CASE WHEN a.Status = 'CANCELLED' THEN 0
                         WHEN ISNULL(m.Rec, 0) - ISNULL(m.Ref, 0) - ISNULL(CASE WHEN b.Status = 'FINAL' THEN b.AdvanceAdjusted END, 0) > 0
                         THEN ISNULL(m.Rec, 0) - ISNULL(m.Ref, 0) - ISNULL(CASE WHEN b.Status = 'FINAL' THEN b.AdvanceAdjusted END, 0) ELSE 0 END AS DECIMAL(18,2)) AS Held
          FROM #A t JOIN dbo.IpdAdmission a ON a.AdmissionId = t.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
          LEFT JOIN dbo.IpdBill b ON b.BillId = a.BillId
          OUTER APPLY (SELECT SUM(CASE WHEN v.Kind = 'ADVANCE' THEN v.Amount END) AS Rec, SUM(CASE WHEN v.Kind = 'REFUND' THEN v.Amount END) AS Ref,
                              SUM(CASE WHEN v.Kind = 'ADVANCE' AND v.CreatedDate >= @From AND v.CreatedDate < @end THEN v.Amount END) AS RecIn,
                              SUM(CASE WHEN v.Kind = 'REFUND' AND v.CreatedDate >= @From AND v.CreatedDate < @end THEN v.Amount END) AS RefIn
                         FROM dbo.IpdAdvance v WHERE v.AdmissionId = a.AdmissionId AND v.IsActive = 1 AND v.Kind IN ('ADVANCE', 'REFUND')) m
         WHERE @Search IS NULL OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like) x
     WHERE @Option IS NULL OR (@Option = 'HELD' AND x.Held > 0.5) OR (@Option = 'ADJUSTED' AND x.Adjusted > 0) OR (@Option = 'REFUNDED' AND x.TotalRefunded > 0);
    SELECT COUNT(*) AS Admissions, ISNULL(SUM(ReceivedInPeriod), 0) AS Received, ISNULL(SUM(RefundedInPeriod), 0) AS Refunded,
           ISNULL(SUM(Adjusted), 0) AS Adjusted, ISNULL(SUM(Held), 0) AS Held FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(ReceivedInPeriod) AS ReceivedInPeriod, SUM(RefundedInPeriod) AS RefundedInPeriod, SUM(TotalReceived) AS TotalReceived,
           SUM(TotalRefunded) AS TotalRefunded, SUM(Adjusted) AS Adjusted, SUM(Held) AS Held FROM #R;
END
GO

-- ── B4 Refund Register: advance refunds, refunds after discharge, cancelled admissions ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_RefundRegister
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT v.AdvanceId, br.BranchCode, v.DocNo, v.CreatedDate AS RefundAt, a.AdmissionId, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, a.PayerType,
           CAST(v.Amount AS DECIMAL(18,2)) AS Amount, UPPER(ISNULL(pm.MethodCode, v.Mode)) AS Mode, ISNULL(pm.MethodName, v.Mode) AS MethodName, v.RefNo AS Reference, v.Remarks AS Reason,
           CAST(CASE WHEN a.Status = 'CANCELLED' THEN N'Admission cancelled' WHEN a.DischargeAt IS NOT NULL AND v.CreatedDate > a.DischargeAt THEN N'After discharge (over-paid)' ELSE N'Excess advance' END AS NVARCHAR(40)) AS Context,
           (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = v.CreatedBy) AS UserName, ROW_NUMBER() OVER (ORDER BY v.CreatedDate, v.AdvanceId) AS Rn
      INTO #R
      FROM dbo.IpdAdvance v JOIN dbo.IpdAdmission a ON a.AdmissionId = v.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      OUTER APPLY (SELECT TOP 1 m.MethodCode, m.MethodName FROM dbo.PaymentMethodMaster m WHERE m.MethodName = v.Mode OR UPPER(m.MethodCode) = UPPER(v.Mode)) pm
     WHERE v.Kind = 'REFUND' AND v.IsActive = 1 AND a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId)
       AND v.CreatedDate >= @From AND v.CreatedDate < @end AND (@UserId IS NULL OR v.CreatedBy = @UserId) AND (@Mode IS NULL OR UPPER(ISNULL(pm.MethodCode, v.Mode)) = @Mode)
       AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND (@Search IS NULL OR v.DocNo LIKE @like OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like OR v.RefNo LIKE @like);
    SELECT COUNT(*) AS Refunds, ISNULL(SUM(Amount), 0) AS Amount, ISNULL(SUM(CASE WHEN Mode = 'CASH' THEN Amount END), 0) AS Cash,
           ISNULL(SUM(CASE WHEN Mode <> 'CASH' THEN Amount END), 0) AS NonCash, COUNT(CASE WHEN Context = N'Admission cancelled' THEN 1 END) AS Cancelled FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(Amount) AS Amount FROM #R;
END
GO

-- ── B5 IPD Billing Register: final bills with discount, GST, TPA / patient share and balance ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_BillingRegister
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT b.BillId, b.BillNo, b.BillAt, b.BillUpToAt, br.BranchCode, a.AdmissionId, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, a.PayerType,
           ISNULL(tpa.Name, N'') AS PayerName, dep.DeptName AS DepartmentName, LTRIM(RTRIM(CONCAT(NULLIF(d.NamePrefix, '') + ' ', d.FullName))) AS ConsultantName,
           b.Gross, CAST(b.ItemDiscount + b.BillDiscount AS DECIMAL(18,2)) AS Discount, b.Gst, b.RoundOff, b.Net, CAST(b.PayerShare - b.PayerToPatient AS DECIMAL(18,2)) AS PayerShare,
           CAST(b.Net - b.PayerShare + b.PayerToPatient AS DECIMAL(18,2)) AS PatientShare, b.AdvanceAdjusted,
           CAST(CASE WHEN b.Status = 'FINAL' AND a.BillId = b.BillId THEN ISNULL((SELECT Due FROM dbo.fn_Ipd_SettleCalc(a.AdmissionId, NULL, 0, 0)), 0) ELSE 0 END AS DECIMAL(18,2)) AS Balance,
           CAST(CASE b.Status WHEN 'FINAL' THEN N'Final' ELSE N'Cancelled' END AS NVARCHAR(20)) AS Status, (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = b.CreatedBy) AS UserName,
           ROW_NUMBER() OVER (ORDER BY b.BillAt, b.BillId) AS Rn
      INTO #R
      FROM dbo.IpdBill b JOIN dbo.IpdAdmission a ON a.AdmissionId = b.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = b.BranchId
      LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = a.DepartmentId LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = a.ConsultantDoctorId
      LEFT JOIN dbo.InsuranceTPAMaster tpa ON tpa.InsuranceTPA_ID = b.InsuranceTpaId
     WHERE b.CompanyId = @CompanyId AND (@BranchId IS NULL OR b.BranchId = @BranchId) AND b.BillAt >= @From AND b.BillAt < @end
       AND (b.Status = 'FINAL' OR @Option = 'ALL') AND (@UserId IS NULL OR b.CreatedBy = @UserId) AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND (@Search IS NULL OR b.BillNo LIKE @like OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like);
    SELECT COUNT(CASE WHEN Status = N'Final' THEN 1 END) AS Bills, ISNULL(SUM(CASE WHEN Status = N'Final' THEN Net END), 0) AS Net, ISNULL(SUM(CASE WHEN Status = N'Final' THEN Discount END), 0) AS Discount,
           ISNULL(SUM(CASE WHEN Status = N'Final' THEN Gst END), 0) AS Gst, ISNULL(SUM(CASE WHEN Status = N'Final' THEN PayerShare END), 0) AS PayerShare,
           ISNULL(SUM(Balance), 0) AS Balance FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(CASE WHEN Status = N'Final' THEN Gross END) AS Gross, SUM(CASE WHEN Status = N'Final' THEN Discount END) AS Discount,
           SUM(CASE WHEN Status = N'Final' THEN Gst END) AS Gst, SUM(CASE WHEN Status = N'Final' THEN RoundOff END) AS RoundOff, SUM(CASE WHEN Status = N'Final' THEN Net END) AS Net,
           SUM(CASE WHEN Status = N'Final' THEN PayerShare END) AS PayerShare, SUM(CASE WHEN Status = N'Final' THEN PatientShare END) AS PatientShare,
           SUM(CASE WHEN Status = N'Final' THEN AdvanceAdjusted END) AS AdvanceAdjusted, SUM(Balance) AS Balance FROM #R;
END
GO

-- ── B6 Discount Register: on charge lines, on the final bill and on settlement; above the branch limit flagged ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_DiscountRegister
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT x.*, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, br.BranchCode, (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = x.GivenBy) AS GivenByName,
           CAST(CASE WHEN x.KindCode IN ('BILL', 'SETTLE') AND x.DiscPct > gs.DiscountLimitPercent THEN N'Above limit' ELSE N'' END AS NVARCHAR(20)) AS AboveLimit,
           gs.DiscountLimitPercent AS LimitPercent, ROW_NUMBER() OVER (ORDER BY x.GivenAt, x.KindCode, x.RefId) AS Rn
      INTO #R FROM (
        SELECT 'LINE' AS KindCode, N'Charge line' AS KindText, c.ChargeId AS RefId, c.CreatedDate AS GivenAt, c.AdmissionId, c.ItemName AS Reference,
               c.Gross AS BaseAmount, CAST(c.Discount AS DECIMAL(18,2)) AS Discount, CAST(CASE WHEN c.Gross > 0 THEN c.Discount * 100.0 / c.Gross END AS DECIMAL(9,2)) AS DiscPct,
               c.Remarks AS Reason, c.CreatedBy AS GivenBy
          FROM dbo.IpdCharge c WHERE c.Status <> 'CANCELLED' AND ISNULL(c.Discount, 0) > 0 AND c.CreatedDate >= @From AND c.CreatedDate < @end
        UNION ALL
        SELECT 'BILL', N'Final bill', b.BillId, b.BillAt, b.AdmissionId, b.BillNo, CAST(b.Gross - b.ItemDiscount AS DECIMAL(18,2)), CAST(b.BillDiscount AS DECIMAL(18,2)),
               CAST(CASE WHEN b.BillDiscountType = 'P' THEN b.BillDiscountValue WHEN b.Gross - b.ItemDiscount > 0 THEN b.BillDiscount * 100.0 / (b.Gross - b.ItemDiscount) END AS DECIMAL(9,2)),
               b.DiscountReason, b.CreatedBy
          FROM dbo.IpdBill b WHERE b.Status = 'FINAL' AND b.BillDiscount > 0 AND b.BillAt >= @From AND b.BillAt < @end
        UNION ALL
        SELECT 'SETTLE', N'Settlement', v.AdvanceId, v.CreatedDate, v.AdmissionId, v.DocNo,
               CAST(sb.PatientShare AS DECIMAL(18,2)), CAST(v.DiscAmount AS DECIMAL(18,2)),
               CAST(CASE WHEN v.DiscType = 'P' THEN v.DiscValue WHEN sb.PatientShare > 0 THEN v.DiscAmount * 100.0 / sb.PatientShare END AS DECIMAL(9,2)),
               v.Remarks, v.CreatedBy
          FROM dbo.IpdAdvance v
          OUTER APPLY (SELECT b.Net - b.PayerShare + b.PayerToPatient AS PatientShare FROM dbo.IpdBill b WHERE b.BillId = v.BillId) sb
         WHERE v.Kind = 'ADJUST' AND v.IsActive = 1 AND ISNULL(v.DiscAmount, 0) > 0 AND v.CreatedDate >= @From AND v.CreatedDate < @end) x
      JOIN dbo.IpdAdmission a ON a.AdmissionId = x.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      CROSS APPLY dbo.fn_Ipd_GapSettings(a.BranchId) gs
     WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId) AND (@UserId IS NULL OR x.GivenBy = @UserId) AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND (@Option IS NULL OR x.KindCode = @Option OR (@Option = 'ABOVE' AND x.KindCode IN ('BILL', 'SETTLE') AND x.DiscPct > gs.DiscountLimitPercent))
       AND (@Search IS NULL OR x.Reference LIKE @like OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like OR x.Reason LIKE @like);
    SELECT COUNT(*) AS Entries, ISNULL(SUM(Discount), 0) AS Discount, ISNULL(SUM(CASE WHEN KindCode = 'LINE' THEN Discount END), 0) AS LineDiscount,
           ISNULL(SUM(CASE WHEN KindCode = 'BILL' THEN Discount END), 0) AS BillDiscount, ISNULL(SUM(CASE WHEN KindCode = 'SETTLE' THEN Discount END), 0) AS SettleDiscount,
           COUNT(CASE WHEN AboveLimit <> N'' THEN 1 END) AS AboveLimitCount FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(BaseAmount) AS BaseAmount, SUM(Discount) AS Discount FROM #R;
END
GO

-- ── B7 Bill Cancellation Register: cancelled final bills and what was billed after ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_BillCancellations
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT b.BillId, b.BillNo, b.BillAt, b.CancelledAt, br.BranchCode, a.AdmissionId, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, a.PayerType, b.Net, b.CancelReason,
           (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = b.CancelledBy) AS CancelledByName, (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = b.CreatedBy) AS BilledByName, nb.BillNo AS RebilledNo, nb.Net AS RebilledNet,
           ROW_NUMBER() OVER (ORDER BY b.CancelledAt, b.BillId) AS Rn
      INTO #R
      FROM dbo.IpdBill b JOIN dbo.IpdAdmission a ON a.AdmissionId = b.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = b.BranchId
      OUTER APPLY (SELECT TOP 1 x.BillNo, x.Net FROM dbo.IpdBill x WHERE x.AdmissionId = b.AdmissionId AND x.BillId > b.BillId ORDER BY x.BillId) nb
     WHERE b.CompanyId = @CompanyId AND (@BranchId IS NULL OR b.BranchId = @BranchId) AND b.Status = 'CANCELLED' AND b.CancelledAt >= @From AND b.CancelledAt < @end
       AND (@UserId IS NULL OR b.CancelledBy = @UserId) AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND (@Search IS NULL OR b.BillNo LIKE @like OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like OR b.CancelReason LIKE @like);
    SELECT COUNT(*) AS Cancelled, ISNULL(SUM(Net), 0) AS Value, COUNT(RebilledNo) AS Rebilled, ISNULL(SUM(RebilledNet), 0) AS RebilledValue FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(Net) AS Net, SUM(RebilledNet) AS RebilledNet FROM #R;
END
GO

-- ── B8 Charge Cancellation Register: charge lines cancelled before the bill ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_ChargeCancellations
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT c.ChargeId, c.ChargeAt, c.CancelledAt, br.BranchCode, a.AdmissionId, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, hd.HeadName, c.ItemName, c.Qty, c.Net,
           c.SourceModule, c.SourceNo, c.CancelReason, (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = c.CancelledBy) AS CancelledByName, (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = c.CreatedBy) AS PostedByName,
           ROW_NUMBER() OVER (ORDER BY c.CancelledAt, c.ChargeId) AS Rn
      INTO #R
      FROM dbo.IpdCharge c JOIN dbo.IpdAdmission a ON a.AdmissionId = c.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      LEFT JOIN dbo.fn_Ipd_Heads() hd ON hd.Head = c.Head
     WHERE c.Status = 'CANCELLED' AND c.CancelledAt >= @From AND c.CancelledAt < @end AND a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId)
       AND (@UserId IS NULL OR c.CancelledBy = @UserId) AND (@Head IS NULL OR c.Head = @Head) AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND (@Search IS NULL OR c.ItemName LIKE @like OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like OR c.CancelReason LIKE @like);
    SELECT COUNT(*) AS Cancelled, ISNULL(SUM(Net), 0) AS Value, COUNT(DISTINCT AdmissionId) AS Admissions FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(Net) AS Net FROM #R;
END
GO

-- ── B9 Supplementary Bill & Credit Note Register (after the discharge) ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_BillAdjustments
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT j.AdjId, j.DocNo, j.Kind, CAST(CASE j.Kind WHEN 'SUPP' THEN N'Supplementary bill' ELSE N'Credit note' END AS NVARCHAR(30)) AS KindText, j.DocAt,
           br.BranchCode, a.AdmissionId, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, b.BillNo, j.Gross, j.Gst, j.Net,
           CAST(CASE j.Kind WHEN 'SUPP' THEN 1 ELSE -1 END * CASE j.Status WHEN 'ACTIVE' THEN j.Net ELSE 0 END AS DECIMAL(18,2)) AS Effect,
           j.Reason, CAST(CASE j.Status WHEN 'ACTIVE' THEN N'Active' ELSE N'Cancelled' END AS NVARCHAR(20)) AS Status, j.CancelReason, (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = j.CreatedBy) AS UserName,
           ROW_NUMBER() OVER (ORDER BY j.DocAt, j.AdjId) AS Rn
      INTO #R
      FROM dbo.IpdBillAdjustment j JOIN dbo.IpdAdmission a ON a.AdmissionId = j.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
      JOIN dbo.BranchMaster br ON br.BranchID = j.BranchId JOIN dbo.IpdBill b ON b.BillId = j.BillId
     WHERE j.CompanyId = @CompanyId AND (@BranchId IS NULL OR j.BranchId = @BranchId) AND j.DocAt >= @From AND j.DocAt < @end
       AND (@Option IS NULL OR j.Kind = @Option) AND (@UserId IS NULL OR j.CreatedBy = @UserId) AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND (@Search IS NULL OR j.DocNo LIKE @like OR b.BillNo LIKE @like OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like);
    SELECT COUNT(*) AS Documents, ISNULL(SUM(CASE WHEN Kind = 'SUPP' AND Status = N'Active' THEN Net END), 0) AS Supplementary,
           ISNULL(SUM(CASE WHEN Kind = 'CRED' AND Status = N'Active' THEN Net END), 0) AS CreditNotes, ISNULL(SUM(Effect), 0) AS NetEffect,
           COUNT(CASE WHEN Status = N'Cancelled' THEN 1 END) AS CancelledDocs FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(Effect) AS Effect FROM #R;
END
GO

-- ── B10 Outstanding Dues & Ageing (as on today): in-house balances and dues of discharged patients ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_OutstandingDues
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT a.AdmissionId INTO #A FROM dbo.IpdAdmission a JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
     WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId) AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND ((a.IsOpen = 1 AND a.Status <> 'CANCELLED') OR (a.Status = 'DISCHARGED' AND a.BillId IS NOT NULL))
       AND (@Search IS NULL OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like OR p.PhoneNumber LIKE @like);
    SELECT a.AdmissionId, br.BranchCode, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, p.PhoneNumber, a.PayerType, a.AdmissionAt, a.DischargeAt, b.BillNo,
           CAST(CASE WHEN a.IsOpen = 1 THEN N'In hospital' ELSE N'Discharged' END AS NVARCHAR(20)) AS StayStatus,
           CAST(CASE WHEN a.BillId IS NOT NULL THEN b.Net - b.PayerShare + b.PayerToPatient + adj.AdjNet ELSE lt.Net - ps.PayerShare END AS DECIMAL(18,2)) AS PatientBill,
           mo.NetAdvance AS Paid,
           CAST(CASE WHEN a.BillId IS NOT NULL THEN ISNULL(sc.Due, 0) ELSE lt.Net - ps.PayerShare - mo.NetAdvance END AS DECIMAL(18,2)) AS Due,
           DATEDIFF(DAY, ISNULL(a.DischargeAt, a.AdmissionAt), @now) AS DaysOutstanding, d.CreditReason
      INTO #D
      FROM #A t JOIN dbo.IpdAdmission a ON a.AdmissionId = t.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      LEFT JOIN dbo.IpdBill b ON b.BillId = a.BillId AND b.Status = 'FINAL'
      OUTER APPLY (SELECT Net FROM dbo.fn_Ipd_LiveTotal(a.AdmissionId, @now) WHERE a.BillId IS NULL) lt
      OUTER APPLY (SELECT PayerShare FROM dbo.fn_Ipd_PayerShare(a.AdmissionId, lt.Net) WHERE a.BillId IS NULL) ps
      CROSS APPLY dbo.fn_Ipd_Money(a.AdmissionId) mo
      CROSS APPLY dbo.fn_Ipd_PostBillAdj(a.AdmissionId) adj
      OUTER APPLY (SELECT Due FROM dbo.fn_Ipd_SettleCalc(a.AdmissionId, NULL, 0, 0) WHERE a.BillId IS NOT NULL) sc
      OUTER APPLY (SELECT TOP 1 x.CreditReason FROM dbo.IpdDischarge x WHERE x.AdmissionId = a.AdmissionId AND x.IsCreditDischarge = 1 ORDER BY x.DischargeId DESC) d;
    SELECT x.*, CAST(CASE WHEN x.StayStatus = N'In hospital' THEN N'In hospital' WHEN x.DaysOutstanding <= 30 THEN N'0-30 days' WHEN x.DaysOutstanding <= 60 THEN N'31-60 days'
                          WHEN x.DaysOutstanding <= 90 THEN N'61-90 days' ELSE N'90+ days' END AS NVARCHAR(20)) AS Bucket,
           ROW_NUMBER() OVER (ORDER BY CASE WHEN x.StayStatus = N'In hospital' THEN 1 ELSE 0 END, x.DaysOutstanding DESC, x.AdmissionId) AS Rn
      INTO #R FROM #D x
     WHERE x.Due > 0.5 AND (@Option IS NULL OR (@Option = 'INHOUSE' AND x.StayStatus = N'In hospital') OR (@Option = 'DISCHARGED' AND x.StayStatus = N'Discharged'));
    SELECT COUNT(*) AS Patients, ISNULL(SUM(Due), 0) AS Due, ISNULL(SUM(CASE WHEN StayStatus = N'In hospital' THEN Due END), 0) AS InHouse,
           ISNULL(SUM(CASE WHEN StayStatus = N'Discharged' THEN Due END), 0) AS Discharged, ISNULL(SUM(CASE WHEN Bucket = N'90+ days' THEN Due END), 0) AS Over90 FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(PatientBill) AS PatientBill, SUM(Paid) AS Paid, SUM(Due) AS Due FROM #R;
END
GO

-- ── B11 Credit Discharge Register: patients sent home with a balance, collected since and still due ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_CreditDischarges
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT d.DischargeId, d.GatePassNo, d.GatePassAt, br.BranchCode, a.AdmissionId, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, p.PhoneNumber, a.PayerType, b.BillNo,
           CAST(d.CreditAmount AS DECIMAL(18,2)) AS CreditAmount, d.CreditReason, (SELECT TOP 1 ISNULL(NULLIF(FullName, ''), Username) FROM dbo.Users WHERE Id = d.GatePassBy) AS ApprovedByName,
           CAST(ISNULL((SELECT SUM(v.Amount) FROM dbo.IpdAdvance v WHERE v.AdmissionId = a.AdmissionId AND v.IsActive = 1 AND v.Kind = 'SETTLE' AND v.CreatedDate > d.GatePassAt), 0) AS DECIMAL(18,2)) AS CollectedSince,
           CAST(CASE WHEN ISNULL(sc.Due, 0) > 0 THEN sc.Due ELSE 0 END AS DECIMAL(18,2)) AS DueNow, DATEDIFF(DAY, d.GatePassAt, @now) AS DaysSince,
           ROW_NUMBER() OVER (ORDER BY d.GatePassAt, d.DischargeId) AS Rn
      INTO #R
      FROM dbo.IpdDischarge d JOIN dbo.IpdAdmission a ON a.AdmissionId = d.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      LEFT JOIN dbo.IpdBill b ON b.BillId = a.BillId
      OUTER APPLY (SELECT Due FROM dbo.fn_Ipd_SettleCalc(a.AdmissionId, NULL, 0, 0)) sc
     WHERE d.Status = 'DISCHARGED' AND d.IsCreditDischarge = 1 AND d.GatePassAt >= @From AND d.GatePassAt < @end
       AND a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId) AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND (@Option IS NULL OR (@Option = 'DUE' AND ISNULL(sc.Due, 0) > 0.5) OR (@Option = 'CLEARED' AND ISNULL(sc.Due, 0) <= 0.5))
       AND (@Search IS NULL OR d.GatePassNo LIKE @like OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like);
    SELECT COUNT(*) AS Discharges, ISNULL(SUM(CreditAmount), 0) AS CreditGiven, ISNULL(SUM(CollectedSince), 0) AS Collected, ISNULL(SUM(DueNow), 0) AS DueNow FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(CreditAmount) AS CreditAmount, SUM(CollectedSince) AS CollectedSince, SUM(DueNow) AS DueNow FROM #R;
END
GO

-- ── B12 Head-wise Revenue: final bills by bill head (bed, ICU, doctor, LAB, pharmacy, OT ...) ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_HeadRevenue
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT CASE WHEN @Option = 'MONTH' THEN DATEFROMPARTS(YEAR(b.BillAt), MONTH(b.BillAt), 1) WHEN @Option = 'DAY' THEN CAST(b.BillAt AS DATE) END AS PeriodDate,
           l.Head, COUNT(*) AS Lines, SUM(l.Gross) AS Gross, SUM(l.ItemDiscount + l.BillDiscount) AS Discount, SUM(l.GstAmount) AS Gst, SUM(l.Net) AS Net
      INTO #H
      FROM dbo.IpdBillLine l JOIN dbo.IpdBill b ON b.BillId = l.BillId AND b.Status = 'FINAL' JOIN dbo.IpdAdmission a ON a.AdmissionId = b.AdmissionId
     WHERE b.CompanyId = @CompanyId AND (@BranchId IS NULL OR b.BranchId = @BranchId) AND b.BillAt >= @From AND b.BillAt < @end AND l.Head <> 'ADJUST' AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
     GROUP BY CASE WHEN @Option = 'MONTH' THEN DATEFROMPARTS(YEAR(b.BillAt), MONTH(b.BillAt), 1) WHEN @Option = 'DAY' THEN CAST(b.BillAt AS DATE) END, l.Head;
    DECLARE @total DECIMAL(18,2) = (SELECT SUM(Net) FROM #H);
    SELECT h.*, hd.HeadName, CASE WHEN @Option = 'MONTH' THEN FORMAT(h.PeriodDate, 'MMM yyyy') WHEN @Option = 'DAY' THEN FORMAT(h.PeriodDate, 'dd MMM yyyy') ELSE N'Whole period' END AS PeriodLabel,
           CAST(CASE WHEN @total > 0 THEN h.Net * 100.0 / @total END AS DECIMAL(9,2)) AS SharePct, ROW_NUMBER() OVER (ORDER BY h.PeriodDate, hd.Sort) AS Rn
      INTO #R FROM #H h JOIN dbo.fn_Ipd_Heads() hd ON hd.Head = h.Head;
    SELECT ISNULL(SUM(Gross), 0) AS Gross, ISNULL(SUM(Discount), 0) AS Discount, ISNULL(SUM(Gst), 0) AS Gst, ISNULL(SUM(Net), 0) AS Net,
           (SELECT TOP 1 HeadName FROM #R GROUP BY HeadName ORDER BY SUM(Net) DESC) AS TopHead FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(Lines) AS Lines, SUM(Gross) AS Gross, SUM(Discount) AS Discount, SUM(Gst) AS Gst, SUM(Net) AS Net,
           CAST(CASE WHEN SUM(Net) > 0 THEN 100 END AS DECIMAL(9,2)) AS SharePct FROM #R;
END
GO

-- ── B13 Service / Item-wise Revenue: each service, procedure, test or item on final bills ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_ItemRevenue
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT l.Head, ISNULL(l.ItemCode, N'') AS ItemCode, l.ItemName, COUNT(*) AS Lines, SUM(l.Qty) AS Qty, SUM(l.Gross) AS Gross,
           SUM(l.ItemDiscount + l.BillDiscount) AS Discount, SUM(l.GstAmount) AS Gst, SUM(l.Net) AS Net, COUNT(DISTINCT b.AdmissionId) AS Patients
      INTO #I
      FROM dbo.IpdBillLine l JOIN dbo.IpdBill b ON b.BillId = l.BillId AND b.Status = 'FINAL' JOIN dbo.IpdAdmission a ON a.AdmissionId = b.AdmissionId
     WHERE b.CompanyId = @CompanyId AND (@BranchId IS NULL OR b.BranchId = @BranchId) AND b.BillAt >= @From AND b.BillAt < @end AND l.Head <> 'ADJUST' AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND (@Head IS NULL OR l.Head = @Head) AND (@Search IS NULL OR l.ItemName LIKE @like OR l.ItemCode LIKE @like)
     GROUP BY l.Head, ISNULL(l.ItemCode, N''), l.ItemName;
    SELECT i.*, hd.HeadName, CAST(CASE WHEN i.Qty > 0 THEN i.Gross / i.Qty END AS DECIMAL(18,2)) AS AvgRate, ROW_NUMBER() OVER (ORDER BY i.Net DESC, i.ItemName) AS Rn
      INTO #R FROM #I i JOIN dbo.fn_Ipd_Heads() hd ON hd.Head = i.Head;
    SELECT COUNT(*) AS Items, ISNULL(SUM(Gross), 0) AS Gross, ISNULL(SUM(Discount), 0) AS Discount, ISNULL(SUM(Net), 0) AS Net,
           (SELECT TOP 1 ItemName FROM #R ORDER BY Net DESC) AS TopItem FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(Lines) AS Lines, SUM(Qty) AS Qty, SUM(Gross) AS Gross, SUM(Discount) AS Discount, SUM(Gst) AS Gst, SUM(Net) AS Net FROM #R;
END
GO

-- ── B14 Package Utilisation: package admissions, the payer's package rate, what was billed outside it, days over ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_PackageUtilisation
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT a.AdmissionId INTO #A FROM dbo.IpdAdmission a JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
     WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId) AND a.PackageId IS NOT NULL AND a.Status <> 'CANCELLED'
       AND a.AdmissionAt >= @From AND a.AdmissionAt < @end AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND (@Search IS NULL OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like);
    SELECT a.AdmissionId, br.BranchCode, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, a.PayerType, a.AdmissionAt, a.DischargeAt, pk.Package_Name AS PackageName,
           ap.Amount AS PackageAmount, CAST(CASE ap.RateSource WHEN 'INSURER' THEN N'Insurer rate' WHEN 'CORPORATE' THEN N'Corporate rate' ELSE N'Package rate' END AS NVARCHAR(20)) AS RateSource,
           pc.Days AS PackageDays, bd.Days AS StayDays, CASE WHEN pc.Days > 0 AND bd.Days > pc.Days THEN bd.Days - pc.Days ELSE 0 END AS DaysOver,
           ISNULL(op.OutsideAmount, 0) AS OutsideAmount, CAST(ISNULL(b.Net, lt.Net) AS DECIMAL(18,2)) AS TotalBill,
           CAST(CASE WHEN a.IsOpen = 1 AND a.BillId IS NULL THEN N'In hospital (live)' WHEN b.BillId IS NOT NULL THEN N'Billed' ELSE a.Status END AS NVARCHAR(30)) AS Status,
           ROW_NUMBER() OVER (ORDER BY a.AdmissionAt, a.AdmissionId) AS Rn
      INTO #R
      FROM #A t JOIN dbo.IpdAdmission a ON a.AdmissionId = t.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      JOIN dbo.HospitalPackageMaster pk ON pk.HospitalPackage_ID = a.PackageId
      LEFT JOIN dbo.IpdBill b ON b.BillId = a.BillId AND b.Status = 'FINAL'
      OUTER APPLY (SELECT TOP 1 Amount, RateSource FROM dbo.fn_Ipd_AdmissionPackage(a.AdmissionId)) ap
      OUTER APPLY (SELECT MAX(c.Days) AS Days FROM dbo.fn_Ipd_PackageCover(a.PackageId) c WHERE c.Head = 'BED') pc
      OUTER APPLY (SELECT COUNT(*) AS Days FROM dbo.fn_Ipd_BedDays(a.AdmissionId, ISNULL(a.BillUpToAt, ISNULL(a.DischargeAt, @now)))) bd
      OUTER APPLY (SELECT OutsideAmount FROM dbo.fn_Ipd_OutsidePackage(a.AdmissionId, ISNULL(a.BillUpToAt, @now))) op
      OUTER APPLY (SELECT Net FROM dbo.fn_Ipd_LiveTotal(a.AdmissionId, @now) WHERE b.BillId IS NULL) lt;
    SELECT COUNT(*) AS Admissions, ISNULL(SUM(PackageAmount), 0) AS PackageRevenue, ISNULL(SUM(OutsideAmount), 0) AS Outside,
           COUNT(CASE WHEN DaysOver > 0 THEN 1 END) AS OverStay FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(PackageAmount) AS PackageAmount, SUM(OutsideAmount) AS OutsideAmount, SUM(TotalBill) AS TotalBill, SUM(DaysOver) AS DaysOver FROM #R;
END
GO

-- ── B15 Running Bill Snapshot (as on now): every admitted patient's bill so far, advance, balance, alerts ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_RunningBills
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT a.AdmissionId INTO #A FROM dbo.IpdAdmission a JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
     WHERE a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId) AND a.IsOpen = 1 AND a.Status <> 'CANCELLED' AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
       AND (@Search IS NULL OR a.IpNo LIKE @like OR p.PatientCode LIKE @like OR p.FirstName LIKE @like OR p.LastName LIKE @like);
    SELECT a.AdmissionId, br.BranchCode, a.IpNo, LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, '') + ' ', p.FirstName, ' ', p.LastName))) AS PatientName, p.PatientCode, bm.BedNumber, w.WardName, dep.DeptName AS DepartmentName,
           LTRIM(RTRIM(CONCAT(NULLIF(d.NamePrefix, '') + ' ', d.FullName))) AS ConsultantName, a.PayerType, a.AdmissionAt,
           DATEDIFF(DAY, a.AdmissionAt, @now) + 1 AS DayCount,
           CAST(ISNULL(b.Net, lt.Net) AS DECIMAL(18,2)) AS BillSoFar, CAST(ps.PayerShare AS DECIMAL(18,2)) AS PayerShare, mo.NetAdvance AS AdvanceHeld,
           CAST(CASE WHEN b.BillId IS NOT NULL THEN ISNULL(sc.Due, 0) ELSE lt.Net - ps.PayerShare - mo.NetAdvance END AS DECIMAL(18,2)) AS Balance,
           pa.PreAuthUsedPercent,
           CAST(CONCAT(CASE WHEN a.PayerType = 'CASH' AND b.BillId IS NULL AND (lt.Net > mo.NetAdvance OR (mo.NetAdvance > 0 AND lt.Net >= mo.NetAdvance * ISNULL(s.IpdDepositAlertPercent, 80) / 100.0)) THEN N'Collect deposit ' ELSE N'' END,
                       CASE WHEN pa.PreAuthAlert = 1 THEN N'Near approved amount ' ELSE N'' END, CASE WHEN b.BillId IS NOT NULL THEN N'Final bill made' ELSE N'' END) AS NVARCHAR(80)) AS Alerts,
           ROW_NUMBER() OVER (ORDER BY w.WardName, bm.BedNumber, a.AdmissionId) AS Rn
      INTO #R
      FROM #A t JOIN dbo.IpdAdmission a ON a.AdmissionId = t.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
      LEFT JOIN dbo.BedMaster bm ON bm.BedId = a.CurrentBedId LEFT JOIN dbo.WardMaster w ON w.WardId = bm.WardId
      LEFT JOIN dbo.DepartmentMaster dep ON dep.DeptId = a.DepartmentId LEFT JOIN dbo.DoctorMaster d ON d.DoctorId = a.ConsultantDoctorId
      LEFT JOIN dbo.HospitalSettings s ON s.BranchID = a.BranchId
      LEFT JOIN dbo.IpdBill b ON b.BillId = a.BillId AND b.Status = 'FINAL'
      OUTER APPLY (SELECT Net FROM dbo.fn_Ipd_LiveTotal(a.AdmissionId, @now)) lt
      OUTER APPLY (SELECT PayerShare FROM dbo.fn_Ipd_PayerShare(a.AdmissionId, lt.Net)) ps
      CROSS APPLY dbo.fn_Ipd_Money(a.AdmissionId) mo
      OUTER APPLY (SELECT Due FROM dbo.fn_Ipd_SettleCalc(a.AdmissionId, NULL, 0, 0) WHERE b.BillId IS NOT NULL) sc
      OUTER APPLY (SELECT PreAuthAlert, PreAuthUsedPercent FROM dbo.fn_Ipd_PreAuthAlert(a.AdmissionId, lt.Net)) pa
     WHERE @Option IS NULL OR (@Option = 'ALERT' AND EXISTS (SELECT 1 WHERE (a.PayerType = 'CASH' AND b.BillId IS NULL AND (lt.Net > mo.NetAdvance OR (mo.NetAdvance > 0 AND lt.Net >= mo.NetAdvance * ISNULL(s.IpdDepositAlertPercent, 80) / 100.0))) OR pa.PreAuthAlert = 1));
    SELECT COUNT(*) AS Patients, ISNULL(SUM(BillSoFar), 0) AS BillSoFar, ISNULL(SUM(AdvanceHeld), 0) AS AdvanceHeld, ISNULL(SUM(CASE WHEN Balance > 0 THEN Balance END), 0) AS Balance,
           COUNT(CASE WHEN Alerts LIKE N'%Collect deposit%' THEN 1 END) AS DepositAlerts FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(BillSoFar) AS BillSoFar, SUM(PayerShare) AS PayerShare, SUM(AdvanceHeld) AS AdvanceHeld, SUM(Balance) AS Balance FROM #R;
END
GO

-- ── B16 IPD GST Summary: taxable value and GST by rate (bills, supplementary bills, credit notes) ──
CREATE OR ALTER PROCEDURE dbo.usp_IpdRpt_GstSummary
    @CompanyId INT, @BranchId INT = NULL, @From DATE, @To DATE, @Page INT = 1, @PageSize INT = 50,
    @UserId INT = NULL, @Mode VARCHAR(20) = NULL, @Payer VARCHAR(12) = NULL, @DepartmentId INT = NULL, @DoctorId INT = NULL,
    @Head VARCHAR(20) = NULL, @Search NVARCHAR(100) = NULL, @Option VARCHAR(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @Search = NULLIF(LTRIM(RTRIM(@Search)), N''); SET @Option = NULLIF(@Option, ''); SET @Mode = NULLIF(UPPER(@Mode), ''); SET @Payer = NULLIF(UPPER(@Payer), ''); SET @Head = NULLIF(UPPER(@Head), '');
    DECLARE @like NVARCHAR(110) = N'%' + @Search + N'%', @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME)), @now DATETIME = GETDATE();
    SELECT CASE WHEN @Option = 'MONTH' THEN DATEFROMPARTS(YEAR(x.DocAt), MONTH(x.DocAt), 1) END AS PeriodDate, x.DocType, x.Sort, x.GstPercent,
           COUNT(*) AS Lines, SUM(x.Taxable) AS Taxable, SUM(x.Gst) AS Gst, SUM(x.RoomGst) AS RoomRentGst
      INTO #G FROM (
        SELECT b.BillAt AS DocAt, N'IPD bills' AS DocType, 1 AS Sort, l.GstPercent, CAST(l.Gross - l.ItemDiscount - l.BillDiscount AS DECIMAL(18,2)) AS Taxable, l.GstAmount AS Gst,
               CASE WHEN l.Head = 'BED' THEN l.GstAmount ELSE 0 END AS RoomGst
      FROM dbo.IpdBillLine l JOIN dbo.IpdBill b ON b.BillId = l.BillId AND b.Status = 'FINAL' JOIN dbo.IpdAdmission a ON a.AdmissionId = b.AdmissionId
     WHERE b.CompanyId = @CompanyId AND (@BranchId IS NULL OR b.BranchId = @BranchId) AND b.BillAt >= @From AND b.BillAt < @end AND l.Head <> 'ADJUST' AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)
        UNION ALL
        SELECT j.DocAt, CASE j.Kind WHEN 'SUPP' THEN N'Supplementary bills' ELSE N'Credit notes' END, CASE j.Kind WHEN 'SUPP' THEN 2 ELSE 3 END, jl.GstPercent,
               CASE j.Kind WHEN 'SUPP' THEN 1 ELSE -1 END * jl.Gross, CASE j.Kind WHEN 'SUPP' THEN 1 ELSE -1 END * jl.GstAmount,
               CASE WHEN jl.Head = 'BED' THEN CASE j.Kind WHEN 'SUPP' THEN 1 ELSE -1 END * jl.GstAmount ELSE 0 END
          FROM dbo.IpdBillAdjustment j JOIN dbo.IpdBillAdjustmentLine jl ON jl.AdjId = j.AdjId JOIN dbo.IpdAdmission a ON a.AdmissionId = j.AdmissionId
         WHERE j.Status = 'ACTIVE' AND j.CompanyId = @CompanyId AND (@BranchId IS NULL OR j.BranchId = @BranchId) AND j.DocAt >= @From AND j.DocAt < @end AND (@Payer IS NULL OR a.PayerType = @Payer) AND (@DepartmentId IS NULL OR a.DepartmentId = @DepartmentId) AND (@DoctorId IS NULL OR a.ConsultantDoctorId = @DoctorId)) x
     GROUP BY CASE WHEN @Option = 'MONTH' THEN DATEFROMPARTS(YEAR(x.DocAt), MONTH(x.DocAt), 1) END, x.DocType, x.Sort, x.GstPercent;
    SELECT g.*, CASE WHEN @Option = 'MONTH' THEN FORMAT(g.PeriodDate, 'MMM yyyy') ELSE N'Whole period' END AS PeriodLabel,
           CAST(ROUND(g.Gst / 2, 2) AS DECIMAL(18,2)) AS Cgst, CAST(g.Gst - ROUND(g.Gst / 2, 2) AS DECIMAL(18,2)) AS Sgst,
           ROW_NUMBER() OVER (ORDER BY g.PeriodDate, g.Sort, g.GstPercent) AS Rn
      INTO #R FROM #G g;
    SELECT ISNULL(SUM(Taxable), 0) AS Taxable, ISNULL(SUM(Cgst), 0) AS Cgst, ISNULL(SUM(Sgst), 0) AS Sgst, ISNULL(SUM(Gst), 0) AS Gst,
           ISNULL(SUM(CASE WHEN GstPercent = 0 THEN Taxable END), 0) AS Exempt, ISNULL(SUM(RoomRentGst), 0) AS RoomRentGst FROM #R;
    SELECT * FROM #R ORDER BY Rn OFFSET (CASE WHEN @PageSize > 0 THEN (@Page - 1) * @PageSize ELSE 0 END) ROWS
     FETCH NEXT (CASE WHEN @PageSize > 0 THEN @PageSize ELSE 2147483647 END) ROWS ONLY;
    SELECT COUNT(*) AS TotalRows, SUM(Lines) AS Lines, SUM(Taxable) AS Taxable, SUM(Cgst) AS Cgst, SUM(Sgst) AS Sgst, SUM(Gst) AS Gst, SUM(RoomRentGst) AS RoomRentGst FROM #R;
END
GO

-- ── menu: Reports > IPD > Billing & Collection, one page per report (VIEW, EXPORT) ─────────────────────
DECLARE @Pages TABLE (Code NVARCHAR(100), Title NVARCHAR(150), Action NVARCHAR(100), Sort INT, Icon NVARCHAR(100));
INSERT @Pages VALUES
 (N'REPORTS.IPD.BILL.COLLECTIONREGISTER',  N'Daily Collection Register',              N'CollectionRegister',  10,  N'bi bi-cash-coin me-2'),
 (N'REPORTS.IPD.BILL.COLLECTIONSUMMARY',   N'Collection Summary (mode x user)',       N'CollectionSummary',   20,  N'bi bi-table me-2'),
 (N'REPORTS.IPD.BILL.ADVANCEREGISTER',     N'Advance / Deposit Register',             N'AdvanceRegister',     30,  N'bi bi-piggy-bank me-2'),
 (N'REPORTS.IPD.BILL.REFUNDREGISTER',      N'Refund Register',                        N'RefundRegister',      40,  N'bi bi-arrow-counterclockwise me-2'),
 (N'REPORTS.IPD.BILL.BILLINGREGISTER',     N'IPD Billing Register',                   N'BillingRegister',     50,  N'bi bi-receipt me-2'),
 (N'REPORTS.IPD.BILL.DISCOUNTREGISTER',    N'Discount Register',                      N'DiscountRegister',    60,  N'bi bi-percent me-2'),
 (N'REPORTS.IPD.BILL.BILLCANCELLATIONS',   N'Bill Cancellation Register',             N'BillCancellations',   70,  N'bi bi-x-octagon me-2'),
 (N'REPORTS.IPD.BILL.CHARGECANCELLATIONS', N'Charge Cancellation Register',           N'ChargeCancellations', 80,  N'bi bi-slash-circle me-2'),
 (N'REPORTS.IPD.BILL.BILLADJUSTMENTS',     N'Supplementary Bill & Credit Note Register', N'BillAdjustments',  90,  N'bi bi-journal-plus me-2'),
 (N'REPORTS.IPD.BILL.OUTSTANDINGDUES',     N'Outstanding Dues & Ageing',              N'OutstandingDues',     100, N'bi bi-hourglass-split me-2'),
 (N'REPORTS.IPD.BILL.CREDITDISCHARGES',    N'Credit Discharge Register',              N'CreditDischarges',    110, N'bi bi-door-open me-2'),
 (N'REPORTS.IPD.BILL.HEADREVENUE',         N'Head-wise Revenue',                      N'HeadRevenue',         120, N'bi bi-pie-chart me-2'),
 (N'REPORTS.IPD.BILL.ITEMREVENUE',         N'Service / Item-wise Revenue',            N'ItemRevenue',         130, N'bi bi-list-ol me-2'),
 (N'REPORTS.IPD.BILL.PACKAGEUTILISATION',  N'Package Utilisation',                    N'PackageUtilisation',  140, N'bi bi-box-seam me-2'),
 (N'REPORTS.IPD.BILL.RUNNINGBILLS',        N'Running Bill Snapshot (in-house)',       N'RunningBills',        150, N'bi bi-activity me-2'),
 (N'REPORTS.IPD.BILL.GSTSUMMARY',          N'IPD GST Summary',                        N'GstSummary',          160, N'bi bi-bank me-2');

DECLARE @co INT, @reports INT, @ipd INT, @grp INT, @page INT, @view INT, @exp INT, @pc NVARCHAR(100), @title NVARCHAR(150), @action NVARCHAR(100), @sort INT, @icon NVARCHAR(100);
DECLARE co CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT CompanyId FROM dbo.MenuMaster WHERE Menu_Code = 'REPORTS';
OPEN co; FETCH NEXT FROM co INTO @co;
WHILE @@FETCH_STATUS = 0
BEGIN
    SELECT @reports = Menu_ID FROM dbo.MenuMaster WHERE Menu_Code = 'REPORTS' AND CompanyId = @co;
    SET @ipd = NULL; SET @grp = NULL;
    EXEC dbo.usp_Auth_MenuMaster_Upsert @CompanyId = @co, @Parent_Menu_ID = @reports, @Menu_Type = 'MENU', @Menu_Code = N'REPORTS.IPD', @Title = N'IPD',
         @Icon = N'bi bi-hospital me-2', @Sort_Order = 27, @UserId = NULL, @Menu_ID = @ipd OUTPUT;
    EXEC dbo.usp_Auth_MenuMaster_Upsert @CompanyId = @co, @Parent_Menu_ID = @ipd, @Menu_Type = 'MENU', @Menu_Code = N'REPORTS.IPD.BILL', @Title = N'Billing & Collection',
         @Icon = N'bi bi-cash-stack me-2', @Sort_Order = 20, @UserId = NULL, @Menu_ID = @grp OUTPUT;

    DECLARE p CURSOR LOCAL FAST_FORWARD FOR SELECT Code, Title, Action, Sort, Icon FROM @Pages;
    OPEN p; FETCH NEXT FROM p INTO @pc, @title, @action, @sort, @icon;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @page = NULL;
        EXEC dbo.usp_Auth_PageMaster_Upsert @CompanyId = @co, @Menu_ID = @grp, @Page_Code = @pc, @Title = @title, @Controller = N'IpdReports', @Action = @action,
             @Show_In_Menu = 1, @Sort_Order = @sort, @Icon = @icon, @Route_Values = NULL, @Link_Target = NULL, @UserId = NULL, @Page_ID = @page OUTPUT;
        SET @view = NULL; SELECT @view = Control_ID FROM dbo.PageControlMaster WHERE Page_ID = @page AND Control_Code = 'VIEW';
        SET @exp = NULL;
        EXEC dbo.usp_Auth_PageControlMaster_Upsert @Page_ID = @page, @Control_Code = 'EXPORT', @Title = N'Export to Excel / PDF', @Sort_Order = 20, @Control_ID = @exp OUTPUT;
        DECLARE @a1 NVARCHAR(100) = @action, @a2 NVARCHAR(100) = @action + N'Data', @a3 NVARCHAR(100) = @action + N'Export';
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdReports', @Action = @a1, @Source = 'SEED';
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @view, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdReports', @Action = @a2, @Source = 'SEED';
        EXEC dbo.usp_Auth_PageEndpointMap_Upsert @Page_ID = @page, @Control_ID = @exp, @App = 'WEB', @Http_Method = 'GET', @Controller = N'IpdReports', @Action = @a3, @Source = 'SEED';
        FETCH NEXT FROM p INTO @pc, @title, @action, @sort, @icon;
    END
    CLOSE p; DEALLOCATE p;
    FETCH NEXT FROM co INTO @co;
END
CLOSE co; DEALLOCATE co;
GO

UPDATE dbo.Users SET Permission_Version = Permission_Version + 1;
GO

PRINT 'Script 2586 applied: Reports > IPD > Billing & Collection (B1-B16): report procedures, indexes, menu and pages.';
GO
