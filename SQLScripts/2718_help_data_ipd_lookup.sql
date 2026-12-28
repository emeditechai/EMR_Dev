-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
-- 2718  Ask eMedi (AI Help Assistant): an IPD number gives the admission's live data
--   Typing an IP no. (IP/HO/2627/000017) - or an IPD bill, medicine indent, pharmacy issue, advance / refund receipt,
--   claim or gate pass number - answers with that admission: patient, status, day of stay, ward / bed, consultant, payer,
--   the bill so far, advance and balance (as Current Billing Estimation), the open medicine indents, and the workflow
--   steps still to do with a link to each (EMR.Api HelpData, usp_Api_IpdEstimate_Live, usp_Api_IpdWorkflow_Get).
--   Shown only to users who may open IPD > Admission List or IPD bills (data scope IPD, as 2566). Safe to re-run.
-- ════════════════════════════════════════════════════════════════════════════════════════════════════════════
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- the admission(s) an IPD document number belongs to (exact number, spaces ignored); in the branch asked (all for a
-- Super Admin without a branch); the admission's own number first, then the newest
CREATE OR ALTER PROCEDURE dbo.usp_HelpData_IpdLookup @CompanyId INT, @BranchId INT = NULL, @Text NVARCHAR(60)
AS
BEGIN
    SET NOCOUNT ON;
    SET @Text = UPPER(REPLACE(LTRIM(RTRIM(ISNULL(@Text, N''))), N' ', N''));
    IF @Text = N'' RETURN;
    DECLARE @m TABLE (AdmissionId INT NOT NULL, MatchKind VARCHAR(12) NOT NULL, MatchNo NVARCHAR(40) NOT NULL);
    INSERT @m SELECT a.AdmissionId, 'ADMISSION', a.IpNo FROM dbo.IpdAdmission a WHERE a.IpNo = @Text AND a.CompanyId = @CompanyId;
    INSERT @m SELECT b.AdmissionId, 'BILL', b.BillNo FROM dbo.IpdBill b WHERE b.BillNo = @Text AND b.CompanyId = @CompanyId;
    INSERT @m SELECT h.AdmissionId, 'INDENT', h.IndentNo FROM dbo.IpdPhIndent h WHERE h.IndentNo = @Text AND h.CompanyId = @CompanyId;
    INSERT @m SELECT DISTINCT s.AdmissionId, 'ISSUE', s.IssueNo FROM dbo.IpdPhIssue s WHERE s.IssueNo = @Text AND s.CompanyId = @CompanyId;
    INSERT @m SELECT DISTINCT v.AdmissionId, CASE v.Kind WHEN 'REFUND' THEN 'REFUND' ELSE 'RECEIPT' END, v.DocNo FROM dbo.IpdAdvance v WHERE v.DocNo = @Text;
    INSERT @m SELECT c.AdmissionId, 'CLAIM', c.ClaimNo FROM dbo.IpdClaim c WHERE c.ClaimNo = @Text AND c.CompanyId = @CompanyId;
    INSERT @m SELECT d.AdmissionId, 'GATEPASS', d.GatePassNo FROM dbo.IpdDischarge d WHERE d.GatePassNo = @Text AND d.CompanyId = @CompanyId;

    SELECT TOP (5) a.AdmissionId, a.BranchId, br.BranchName, a.IpNo, m.MatchKind, m.MatchNo, a.Status, a.IsOpen, a.AdmissionAt, a.DischargeAt,
           LTRIM(RTRIM(CONCAT(NULLIF(p.Salutation, N'') + N' ', p.FirstName, N' ', p.LastName))) AS PatientName, p.PatientCode,
           fb.BillNo AS FinalBillNo, fb.Net AS FinalBillNet, fb.BillAt AS FinalBillAt,
           (SELECT COUNT(*) FROM dbo.IpdPhIndentLine l JOIN dbo.IpdPhIndent h ON h.IndentId = l.IndentId
             WHERE h.AdmissionId = a.AdmissionId AND l.Status IN ('PENDING', 'PARTIAL')) AS OpenIndentLines,
           (SELECT COUNT(*) FROM dbo.IpdPhIssueLine il JOIN dbo.IpdPhIssue s ON s.IssueId = il.IssueId
             WHERE s.AdmissionId = a.AdmissionId AND il.ReceiveStatus = 'PENDING') AS AwaitingReceive
    FROM @m m
    JOIN dbo.IpdAdmission a ON a.AdmissionId = m.AdmissionId AND a.CompanyId = @CompanyId AND (@BranchId IS NULL OR a.BranchId = @BranchId)
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT JOIN dbo.Branchmaster br ON br.BranchID = a.BranchId
    OUTER APPLY (SELECT TOP (1) b.BillNo, b.Net, b.BillAt FROM dbo.IpdBill b WHERE b.AdmissionId = a.AdmissionId AND b.Status <> 'CANCELLED' ORDER BY b.BillId DESC) fb
    ORDER BY CASE m.MatchKind WHEN 'ADMISSION' THEN 0 ELSE 1 END, a.AdmissionId DESC;
END;
GO

-- the Help Center guide "Ask eMedi: find a bill, open screens and see today's numbers" says so (2300)
UPDATE dbo.HelpArticle
SET BodyJson = REPLACE(BodyJson, N'"Numbers of a period:',
        N'"An IPD number (IP/HO/2627/000017) - or an IPD bill, indent, pharmacy issue, receipt, claim or gate pass number - shows the admission: patient, status, ward / bed, consultant, bill so far, advance, balance and the steps still to do, each opening its tab on the IPD patient page.", "Numbers of a period:'),
    Keywords = Keywords + N' ipd ip no admission number inpatient indent gate pass'
WHERE Code = 'AI.DATA' AND BodyJson NOT LIKE N'%An IPD number%' AND BodyJson LIKE N'%"Numbers of a period:%';
GO

PRINT '2718 Ask eMedi IPD number lookup - done.';
GO
