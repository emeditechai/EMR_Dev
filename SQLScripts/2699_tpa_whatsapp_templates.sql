-- =====================================================================================================================
-- 2699  TPA status WhatsApp to the patient (2698) as editable notification texts: one event per status, with a default
--       English text for every company. Settings > Notification Templates: edit the English text or add other languages
--       (the patient's language is used when it has a text, else English). Placeholders:
--       {PatientName} {IpNo} {HospitalName} {TpaName} {ApprovedAmount} (with the currency) {TpaRefNo} {PreAuthNo}
--       Optional parts: {#ApprovedAmount}...{/ApprovedAmount} only when there is an amount.
-- =====================================================================================================================
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO
DECLARE @ph NVARCHAR(400) = N'{PatientName},{IpNo},{HospitalName},{TpaName},{ApprovedAmount},{TpaRefNo},{PreAuthNo}';
DECLARE @e TABLE (EventCode VARCHAR(40), Name NVARCHAR(100), Description NVARCHAR(300), SortOrder INT, Body NVARCHAR(MAX));
INSERT @e VALUES
 ('IPD_TPA_PREAUTH_SENT', N'IPD insurance: cashless request sent', N'The pre-authorisation request is sent to the insurer / TPA.', 300,
  N'Dear {PatientName}, your cashless (pre-authorisation) request has been sent to {TpaName}. We will update you when they reply. IP No. {IpNo} - {HospitalName}'),
 ('IPD_TPA_QUERY', N'IPD insurance: query from the insurer', N'The insurer / TPA asked a question on the cashless request.', 301,
  N'Dear {PatientName}, {TpaName} has asked a question on your cashless request. Our insurance desk is answering it; we may ask you for a document. IP No. {IpNo} - {HospitalName}'),
 ('IPD_TPA_APPROVED', N'IPD insurance: cashless approved', N'The cashless request is approved (initial approval).', 302,
  N'Dear {PatientName}, your cashless request is approved by {TpaName}{#ApprovedAmount} for {ApprovedAmount}{/ApprovedAmount}. IP No. {IpNo} - {HospitalName}'),
 ('IPD_TPA_ENHANCE_SENT', N'IPD insurance: enhancement requested', N'A request to increase the approved amount is sent.', 303,
  N'Dear {PatientName}, a request to increase the approved amount has been sent to {TpaName}. IP No. {IpNo} - {HospitalName}'),
 ('IPD_TPA_FINAL_SENT', N'IPD insurance: final bill sent', N'The final bill is sent for the final approval.', 304,
  N'Dear {PatientName}, your final bill has been sent to {TpaName} for the final approval. We will inform you as soon as it is received. IP No. {IpNo} - {HospitalName}'),
 ('IPD_TPA_FINAL_APPROVED', N'IPD insurance: final approval received', N'The final approval is received; the patient can complete the discharge.', 305,
  N'Dear {PatientName}, the final approval from {TpaName} has been received{#ApprovedAmount} ({ApprovedAmount}){/ApprovedAmount}. Please meet the billing desk to complete your discharge. IP No. {IpNo} - {HospitalName}'),
 ('IPD_TPA_REJECTED', N'IPD insurance: cashless not approved', N'The insurer / TPA did not approve the cashless request.', 306,
  N'Dear {PatientName}, {TpaName} has not approved the cashless request. Please meet our insurance desk for the next steps. IP No. {IpNo} - {HospitalName}');

MERGE dbo.NotifyEvent AS t
USING (SELECT EventCode, 'IPD' AS Module, Name, 'WHATSAPP' AS Channels, @ph AS Placeholders, Description, SortOrder, Body FROM @e) s
ON t.EventCode = s.EventCode
WHEN MATCHED THEN UPDATE SET Module = s.Module, Name = s.Name, Channels = s.Channels, Placeholders = s.Placeholders, Description = s.Description, SortOrder = s.SortOrder,
    RefWhatsApp = s.Body, IsActive = 1
WHEN NOT MATCHED THEN INSERT (EventCode, Module, Name, Channels, Placeholders, Description, SortOrder, RefWhatsApp)
    VALUES (s.EventCode, s.Module, s.Name, s.Channels, s.Placeholders, s.Description, s.SortOrder, s.Body);

-- the default English text of every company (editable; not overwritten when the script runs again)
INSERT dbo.NotifyTemplate (CompanyId, BranchId, EventCode, Channel, LanguageId, Subject, Heading, Body)
SELECT c.CompanyId, NULL, x.EventCode, 'WHATSAPP', l.LanguageId, NULL, NULL, x.Body
FROM @e x JOIN dbo.LanguageMaster l ON l.LanguageCode = 'en' CROSS JOIN dbo.CompanyMaster c
WHERE c.IsActive = 1 AND NOT EXISTS (SELECT 1 FROM dbo.NotifyTemplate n WHERE n.CompanyId = c.CompanyId AND n.BranchId IS NULL AND n.EventCode = x.EventCode
                                     AND n.Channel = 'WHATSAPP' AND n.LanguageId = l.LanguageId);
GO

-- the due messages now return the values; the text is made from the template (EMR.Web TpaWhatsAppWorker)
CREATE OR ALTER PROCEDURE dbo.usp_IpdTpa_NotifyDue @Take INT = 30
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @now DATETIME = GETDATE();
    DECLARE @S TABLE (AdmissionId INT, BranchId INT, Status VARCHAR(30), Since DATETIME, Mobile NVARCHAR(30), HasRow BIT);
    INSERT @S
    SELECT a.AdmissionId, a.BranchId, s.Status, s.Since, NULLIF(LTRIM(RTRIM(p.PhoneNumber)), N''), CAST(CASE WHEN l.NotifyId IS NULL THEN 0 ELSE 1 END AS BIT)
    FROM dbo.IpdAdmission a
    JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    CROSS APPLY dbo.fn_Ipd_TpaOptions(a.BranchId) o
    CROSS APPLY dbo.fn_Ipd_TpaState(a.AdmissionId) s
    OUTER APPLY (SELECT TOP 1 n.NotifyId, n.TpaStatus FROM dbo.IpdTpaNotify n WHERE n.AdmissionId = a.AdmissionId ORDER BY n.NotifyId DESC) l
    WHERE o.PatientWhatsApp = 1 AND a.Status NOT IN ('CANCELLED') AND a.AdmissionAt >= DATEADD(DAY, -60, @now)
      AND (a.PayerType = 'INSURANCE' OR EXISTS (SELECT 1 FROM dbo.IpdTpaCase k WHERE k.AdmissionId = a.AdmissionId))
      AND s.Status IN ('PREAUTH_SENT', 'PREAUTH_QUERY', 'APPROVED', 'ENHANCE_SENT', 'FINAL_SENT', 'FINAL_APPROVED', 'REJECTED')
      AND ISNULL(l.TpaStatus, '') <> s.Status;
    INSERT dbo.IpdTpaNotify (AdmissionId, BranchId, TpaStatus, Mobile, MessageText, State, Detail)
    SELECT AdmissionId, BranchId, Status, Mobile, NULL,
           CASE WHEN HasRow = 0 AND ISNULL(Since, @now) < DATEADD(MINUTE, -30, @now) THEN 'SKIPPED' WHEN Mobile IS NULL THEN 'SKIPPED' ELSE 'PENDING' END,
           CASE WHEN HasRow = 0 AND ISNULL(Since, @now) < DATEADD(MINUTE, -30, @now) THEN N'Status before the switch was on' WHEN Mobile IS NULL THEN N'No mobile number' END
    FROM @S;
    DECLARE @C TABLE (NotifyId INT);
    UPDATE TOP (@Take) dbo.IpdTpaNotify SET State = 'SENDING' OUTPUT inserted.NotifyId INTO @C WHERE State = 'PENDING';
    SELECT n.NotifyId, n.AdmissionId, n.BranchId, n.Mobile, n.TpaStatus,
           CASE n.TpaStatus WHEN 'PREAUTH_SENT' THEN 'IPD_TPA_PREAUTH_SENT' WHEN 'PREAUTH_QUERY' THEN 'IPD_TPA_QUERY' WHEN 'APPROVED' THEN 'IPD_TPA_APPROVED'
                WHEN 'ENHANCE_SENT' THEN 'IPD_TPA_ENHANCE_SENT' WHEN 'FINAL_SENT' THEN 'IPD_TPA_FINAL_SENT' WHEN 'FINAL_APPROVED' THEN 'IPD_TPA_FINAL_APPROVED'
                ELSE 'IPD_TPA_REJECTED' END AS EventCode,
           p.LanguageId, LTRIM(RTRIM(CONCAT(p.FirstName, ' ', p.LastName))) AS PatientName, a.IpNo, br.BranchName AS HospitalName, t.Name AS TpaName,
           CASE WHEN n.TpaStatus = 'FINAL_APPROVED' THEN COALESCE(pa.FinalApprovedAmount, pa.ApprovedAmount) WHEN n.TpaStatus = 'APPROVED' THEN pa.ApprovedAmount END AS ApprovedAmount,
           pa.TpaRefNo, pa.PreAuthNo
    FROM @C c JOIN dbo.IpdTpaNotify n ON n.NotifyId = c.NotifyId
    JOIN dbo.IpdAdmission a ON a.AdmissionId = n.AdmissionId JOIN dbo.PatientMaster p ON p.PatientId = a.PatientId
    LEFT JOIN dbo.BranchMaster br ON br.BranchID = a.BranchId
    LEFT JOIN dbo.IpdPreAuth pa ON pa.AdmissionId = a.AdmissionId AND pa.IsLive = 1
    LEFT JOIN dbo.InsuranceTPAMaster t ON t.InsuranceTPA_ID = COALESCE(pa.InsuranceTpaId, (SELECT TOP 1 InsuranceTpaId FROM dbo.IpdAdmissionPayer y WHERE y.AdmissionId = a.AdmissionId AND y.Seq = 1));
END
GO

-- the text sent is kept on the row
CREATE OR ALTER PROCEDURE dbo.usp_IpdTpa_NotifyMark @NotifyId INT, @State VARCHAR(10), @Detail NVARCHAR(400) = NULL, @MessageText NVARCHAR(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.IpdTpaNotify SET State = @State, Detail = LEFT(@Detail, 400), MessageText = COALESCE(LEFT(@MessageText, 1000), MessageText),
           SentAt = CASE WHEN @State = 'SENT' THEN GETDATE() END WHERE NotifyId = @NotifyId;
END
GO
PRINT 'Script 2699 applied: TPA status WhatsApp texts (Settings > Notification Templates).';
GO
