/* 2651  Pharmacy > Sales > Sales Dashboard: IPD issue details (medicine issued to admitted patients).
   usp_Api_PhSalesDash_Ipd answers, for the period (same rules as usp_Api_PhSalesDash_Get: issues of Kind ISSUE,
   net = issued - returned, at the issue price):
     1 summary          issues, patients, gross, returns, net, cost, billed / not yet billed, open indents now, not-issued lines,
                        lines waiting for the ward to confirm receipt
     2 by head          Pharmacy / Consumable
     3 by ward          the ward the patient was in when the issue was made (bed movement; current bed when unknown)
     4 top patients     10 admissions with the highest net medicine value
     5 not issued       indent lines not issued in the period, by reason
   Re-runnable. */
SET NOCOUNT ON;
GO
CREATE OR ALTER PROCEDURE dbo.usp_Api_PhSalesDash_Ipd @CompanyId INT, @BranchId INT, @From DATE = NULL, @To DATE = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @From IS NULL SET @From = DATEFROMPARTS(YEAR(GETDATE()), MONTH(GETDATE()), 1);
    IF @To IS NULL SET @To = CAST(GETDATE() AS DATE);
    IF @To < @From BEGIN DECLARE @sw DATE = @From; SET @From = @To; SET @To = @sw; END
    IF DATEDIFF(DAY, @From, @To) > 365 SET @From = DATEADD(DAY, -365, @To);
    DECLARE @start DATETIME = @From, @end DATETIME = DATEADD(DAY, 1, CAST(@To AS DATETIME));

    CREATE TABLE #I (IssueId INT PRIMARY KEY, AdmissionId INT NOT NULL, IssueAt DATETIME NOT NULL, Head VARCHAR(20) NULL, WardId INT NULL,
                     Gross DECIMAL(18,2) NOT NULL, Returned DECIMAL(18,2) NOT NULL, Cost DECIMAL(18,2) NOT NULL);
    INSERT #I
    SELECT x.IssueId, x.AdmissionId, x.IssueAt, x.Head,
           COALESCE(mv.WardId, cb.WardId),
           x.Total, ISNULL(ln.Returned, 0), ISNULL(ln.KeptCost, 0)
      FROM dbo.IpdPhIssue x
      JOIN dbo.IpdAdmission a ON a.AdmissionId = x.AdmissionId
      OUTER APPLY (SELECT SUM(CAST(ROUND(l.ReturnedQty * l.UnitPrice, 2) AS DECIMAL(18,2))) AS Returned,
                          SUM(CAST(ROUND((l.Qty - l.ReturnedQty) * l.UnitCost, 2) AS DECIMAL(18,2))) AS KeptCost
                     FROM dbo.IpdPhIssueLine l WHERE l.IssueId = x.IssueId) ln
      OUTER APPLY (SELECT TOP 1 m.WardId FROM dbo.IpdBedMovement m
                    WHERE m.AdmissionId = x.AdmissionId AND m.FromAt <= x.IssueAt AND (m.ToAt IS NULL OR m.ToAt > x.IssueAt) ORDER BY m.FromAt DESC) mv
      LEFT JOIN dbo.BedMaster cb ON cb.BedId = a.CurrentBedId
     WHERE x.CompanyId = @CompanyId AND x.BranchId = @BranchId AND x.Kind = 'ISSUE' AND x.IssueAt >= @start AND x.IssueAt < @end;

    -- 1 summary
    SELECT COUNT(*) AS Issues,
           COUNT(DISTINCT i.AdmissionId) AS Patients,
           ISNULL(SUM(i.Gross), 0) AS Gross,
           ISNULL(SUM(i.Returned), 0) AS Returns,
           ISNULL(SUM(i.Gross - i.Returned), 0) AS Net,
           ISNULL(SUM(i.Cost), 0) AS Cost,
           ISNULL(SUM(CASE WHEN a.BillId IS NOT NULL THEN i.Gross - i.Returned END), 0) AS BilledNet,
           ISNULL(SUM(CASE WHEN a.BillId IS NULL THEN i.Gross - i.Returned END), 0) AS UnbilledNet,
           (SELECT COUNT(*) FROM dbo.IpdPhIndent n WHERE n.CompanyId = @CompanyId AND n.BranchId = @BranchId AND n.Status IN ('PENDING', 'PARTIAL')) AS OpenIndents,
           (SELECT COUNT(*) FROM dbo.IpdPhIndentLine l JOIN dbo.IpdPhIndent n ON n.IndentId = l.IndentId
             WHERE n.CompanyId = @CompanyId AND n.BranchId = @BranchId AND n.Status IN ('PENDING', 'PARTIAL') AND l.Status IN ('PENDING', 'PARTIAL')) AS OpenLines,
           (SELECT COUNT(*) FROM dbo.IpdPhIndent n WHERE n.CompanyId = @CompanyId AND n.BranchId = @BranchId AND n.Status IN ('PENDING', 'PARTIAL') AND n.Priority IN ('STAT', 'URGENT')) AS UrgentIndents,
           (SELECT MIN(n.IndentAt) FROM dbo.IpdPhIndent n WHERE n.CompanyId = @CompanyId AND n.BranchId = @BranchId AND n.Status IN ('PENDING', 'PARTIAL')) AS OldestOpenAt,
           (SELECT COUNT(*) FROM dbo.IpdPhIndentLine l JOIN dbo.IpdPhIndent n ON n.IndentId = l.IndentId
             WHERE n.CompanyId = @CompanyId AND n.BranchId = @BranchId AND l.Status = 'NOT_ISSUED' AND l.NotIssuedAt >= @start AND l.NotIssuedAt < @end) AS NotIssuedLines,
           (SELECT COUNT(*) FROM dbo.IpdPhIssueLine l JOIN dbo.IpdPhIssue x ON x.IssueId = l.IssueId JOIN dbo.IpdAdmission ad ON ad.AdmissionId = x.AdmissionId
             WHERE x.CompanyId = @CompanyId AND x.BranchId = @BranchId AND x.Kind = 'ISSUE' AND ad.IsOpen = 1 AND l.ReceiveStatus = 'PENDING' AND l.Qty > l.ReturnedQty) AS AwaitingReceipt
      FROM #I i JOIN dbo.IpdAdmission a ON a.AdmissionId = i.AdmissionId;

    -- 2 by head
    SELECT CASE ISNULL(i.Head, 'PHARMACY') WHEN 'CONSUMABLE' THEN N'Consumables' ELSE N'Medicines' END AS Head,
           COUNT(*) AS Issues, SUM(i.Gross - i.Returned) AS Net, SUM(i.Cost) AS Cost
      FROM #I i GROUP BY CASE ISNULL(i.Head, 'PHARMACY') WHEN 'CONSUMABLE' THEN N'Consumables' ELSE N'Medicines' END
     ORDER BY SUM(i.Gross - i.Returned) DESC;

    -- 3 by ward
    SELECT ISNULL(w.WardName, N'Ward not known') AS WardName, COUNT(DISTINCT i.AdmissionId) AS Patients, COUNT(*) AS Issues,
           SUM(i.Gross - i.Returned) AS Net, SUM(i.Returned) AS Returns, SUM(i.Cost) AS Cost
      FROM #I i LEFT JOIN dbo.WardMaster w ON w.WardId = i.WardId
     GROUP BY ISNULL(w.WardName, N'Ward not known')
     ORDER BY SUM(i.Gross - i.Returned) DESC;

    -- 4 top patients
    SELECT TOP 10 i.AdmissionId, a.IpNo,
           NULLIF(LTRIM(RTRIM(ISNULL(p.FirstName + ' ', '') + ISNULL(p.LastName, ''))), '') AS PatientName, p.PatientCode,
           CONCAT(w.WardName, CASE WHEN b.BedNumber IS NOT NULL THEN N' · ' + b.BedNumber END) AS Bed,
           a.Status, CAST(CASE WHEN a.BillId IS NOT NULL THEN 1 ELSE 0 END AS BIT) AS Billed,
           COUNT(*) AS Issues, SUM(i.Gross - i.Returned) AS Net, SUM(i.Returned) AS Returns, MAX(i.IssueAt) AS LastIssueAt
      FROM #I i JOIN dbo.IpdAdmission a ON a.AdmissionId = i.AdmissionId
      LEFT JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
      LEFT JOIN dbo.BedMaster b ON b.BedId = a.CurrentBedId
      LEFT JOIN dbo.WardMaster w ON w.WardId = b.WardId
     GROUP BY i.AdmissionId, a.IpNo, p.FirstName, p.LastName, p.PatientCode, w.WardName, b.BedNumber, a.Status, a.BillId
     ORDER BY SUM(i.Gross - i.Returned) DESC, MAX(i.IssueAt) DESC;

    -- 5 not issued in the period, by reason
    SELECT ISNULL(NULLIF(l.NotIssueReason, ''), N'No reason given') AS Reason, COUNT(*) AS Lines
      FROM dbo.IpdPhIndentLine l JOIN dbo.IpdPhIndent n ON n.IndentId = l.IndentId
     WHERE n.CompanyId = @CompanyId AND n.BranchId = @BranchId AND l.Status = 'NOT_ISSUED' AND l.NotIssuedAt >= @start AND l.NotIssuedAt < @end
     GROUP BY ISNULL(NULLIF(l.NotIssueReason, ''), N'No reason given')
     ORDER BY COUNT(*) DESC;
END
GO

-- the dashboard reads it through its own page (VIEW control of PHARMACY.SALESDASHBOARD): no new web action, nothing to map
PRINT 'Script 2651 applied: Sales Dashboard IPD issue details (usp_Api_PhSalesDash_Ipd).';
GO
