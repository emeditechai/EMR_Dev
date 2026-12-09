using System.Data;
using System.Net;
using System.Security.Claims;
using Dapper;
using EMR.Web.ApiClients;
using EMR.Web.Data;
using EMR.Web.Extensions;
using Microsoft.EntityFrameworkCore;

namespace EMR.Web.Services;

/// <summary>
/// Hospital Settings > LAB > "Email Notification to Patient (LAB Reports)": once every reportable test of a bill is
/// approved, the patient is emailed the final report (PDF attached) through the booking branch's SMTP configuration.
/// Triggered after an approval (Report Entry / Pathologist Dashboard) and after a LAB payment that clears the due.
/// Runs in the background, so a slow or failing mail server never delays or fails the approval / payment.
/// For a B2B order, this only fires when the booking Franchise's "Notification Required" flag (Master > Franchise
/// Setup) is on - a franchise with it off is expected to hand the report to its patient itself. B2C is unaffected.
/// </summary>
public interface ILabReportEmailService
{
    /// <summary>Queues the check-and-send for this bill; returns immediately.</summary>
    void QueueIfFinal(int labOrderId, ClaimsPrincipal user, string trigger);

    /// <summary>Checks the bill and sends the report now. Returns the outcome for logging / tests.</summary>
    Task<LabReportEmailOutcome> SendIfFinalAsync(int labOrderId, ClaimsPrincipal user, string trigger, bool resend = false);
}

public record LabReportEmailOutcome(string Status, string Message);

public static class LabReportEmailTriggers
{
    public const string EntryApproval = "EntryApproval";
    public const string PathologistApproval = "PathologistApproval";
    public const string PaymentCleared = "PaymentCleared";
    /// <summary>LAB > Report Dispatch > Send Report (SQLScripts/2392): sent on request, again if it was already sent.</summary>
    public const string DispatchSend = "DispatchSend";
}

public class LabReportEmailService(
    IServiceScopeFactory scopeFactory,
    IDbConnectionFactory db,
    ApplicationDbContext dbContext,
    ILabReportingApiClient labReportingApiClient,
    ILabReportPdfService reportPdfService,
    IEmailService emailService,
    IAuditLogService auditLogService,
    ILogger<LabReportEmailService> logger) : ILabReportEmailService
{
    private sealed class EmailState
    {
        public int LabOrderId { get; set; }
        public int BranchId { get; set; }
        public string? BillNo { get; set; }
        public string? TokenNo { get; set; }
        public string? PatientName { get; set; }
        public string? PatientEmail { get; set; }
        public int TotalTests { get; set; }
        public int ApprovedTests { get; set; }
        public bool IsFinal { get; set; }
        public DateTime? FinalApprovedOn { get; set; }
        public bool EmailEnabled { get; set; }
        public bool IsB2B { get; set; }
        public bool NotificationAllowed { get; set; }
    }

    private sealed class Claim
    {
        public int? LabReportEmailLogId { get; set; }
        public bool Proceed { get; set; }
        public bool IsRevised { get; set; }
    }

    public void QueueIfFinal(int labOrderId, ClaimsPrincipal user, string trigger)
    {
        if (labOrderId <= 0) return;
        _ = Task.Run(async () =>
        {
            try
            {
                using var scope = scopeFactory.CreateScope();
                var svc = scope.ServiceProvider.GetRequiredService<ILabReportEmailService>();
                await svc.SendIfFinalAsync(labOrderId, user, trigger);
            }
            catch (Exception ex)
            {
                logger.LogError(ex, "[LAB-REPORT-EMAIL] Unexpected error for LabOrderId {LabOrderId}", labOrderId);
            }
        });
    }

    public async Task<LabReportEmailOutcome> SendIfFinalAsync(int labOrderId, ClaimsPrincipal user, string trigger, bool resend = false)
    {
        EmailState? state;
        using (var con = db.CreateConnection())
        {
            state = await con.QueryFirstOrDefaultAsync<EmailState>(
                "dbo.usp_LabReportEmail_GetState", new { LabOrderId = labOrderId }, commandType: CommandType.StoredProcedure);
        }

        // Nothing is recorded while the setting is off or the bill is not final yet - those are the normal cases.
        if (state == null) return new("NotFound", "Lab order not found.");
        if (!state.EmailEnabled) return new("Disabled", "Lab report email is switched off for this branch.");
        // B2B Franchise gate: a franchise with "Notification Required" switched off never has its
        // patients emailed the report - the franchise handles delivery to the patient instead.
        if (state.IsB2B && !state.NotificationAllowed)
            return new("NotApplicable", "Franchise notification is switched off for this B2B order.");
        if (!state.IsFinal || state.FinalApprovedOn == null)
            return new("NotFinal", $"{state.ApprovedTests} of {state.TotalTests} test(s) approved.");

        var email = state.PatientEmail?.Trim();
        var claim = await ClaimAsync(state, email, trigger, user, resend);
        if (claim == null || !claim.Proceed) return new("AlreadyHandled", "This final report was already emailed (or is being emailed).");
        var logId = claim.LabReportEmailLogId!.Value;

        try
        {
            if (!IsValidEmail(email))
                return await FinishAsync(state, logId, "Skipped",
                    string.IsNullOrWhiteSpace(email) ? "Patient has no email address." : $"Patient email '{email}' is not valid.",
                    email, claim.IsRevised, user, trigger);

            // Same rule as the Report Dispatch print: no hand-over while a due is outstanding.
            // The payment that clears it triggers this again.
            var detail = await labReportingApiClient.GetDetailAsync(labOrderId);
            if (detail == null)
                return await FinishAsync(state, logId, "Failed", "Report details could not be loaded.", email, claim.IsRevised, user, trigger);
            if (detail.BalanceDue > 0)
                return await FinishAsync(state, logId, "Skipped",
                    $"Outstanding due of {EMR.Common.EmrCurrency.Format(detail.BalanceDue)} - the report will be emailed once the bill is paid.",
                    email, claim.IsRevised, user, trigger);

            // One PDF per report of the bill: the Lab Report and/or the Microbiology Report (Reporting Type Template).
            var reports = new List<(string Type, EMR.Common.LabReportPrintViewModel Vm, byte[] Pdf)>();
            foreach (var type in new[] { LabReportTypes.Numeric, LabReportTypes.Template })
            {
                var rvm = await reportPdfService.BuildAsync(labOrderId, user, LabReportPrintBuilder.ScopeApproved, type);
                // the patient's digital copy carries the letterhead, except a franchise B2B bill whose franchise has
                // Report Header Required = No (Franchise Master)
                if (rvm != null) rvm.ShowLetterhead = rvm.FranchiseHeaderRequired ?? true;
                if (rvm == null || rvm.IncludedTestCount == 0) continue;
                rvm.PrintSequence = 1;   // the patient's copy is an original, never "DUPLICATE"
                reports.Add((type, rvm, LabReportPdfDocument.Generate(rvm, reportPdfService.LoadLogo(rvm.HospitalLogoPath))));
            }
            if (reports.Count == 0)
                return await FinishAsync(state, logId, "Failed", "The approved report could not be generated.", email, claim.IsRevised, user, trigger);
            var vm = reports[0].Vm;

            var settings = await dbContext.HospitalSettings.AsNoTracking()
                .Where(s => s.BranchId == state.BranchId && s.IsActive)
                .OrderByDescending(s => s.Id)
                .FirstOrDefaultAsync();

            var hospital = string.IsNullOrWhiteSpace(settings?.HospitalName) ? vm.HospitalName : settings!.HospitalName!;
            var tests = reports.SelectMany(r => r.Vm.Sections).SelectMany(s => s.Groups).SelectMany(g => g.Rows).Select(r => r.TestName)
                          .Where(n => !string.IsNullOrWhiteSpace(n)).Distinct().ToList();

            var subject = $"{(claim.IsRevised ? "Revised " : "")}Lab Report - {state.BillNo} | {hospital}";
            var body = BuildBody(state, hospital, settings, tests, claim.IsRevised);
            // SQLScripts/2544: in the patient's language when a text exists for it (else the English above)
            using (var langCon = db.CreateConnection())
                if (await NotifyLanguage.EmailAsync(langCon, state.BranchId, EMR.Common.NotifyText.LabReport, await NotifyLanguage.OfLabOrderAsync(langCon, labOrderId),
                        new Dictionary<string, string?>
                        {
                            ["PatientName"] = state.PatientName, ["HospitalName"] = hospital, ["BillNo"] = state.BillNo, ["TokenNo"] = state.TokenNo,
                            ["ApprovedOn"] = state.FinalApprovedOn?.ToString("dd MMM yyyy, hh:mm tt") ?? "", ["TestCount"] = tests.Count.ToString(),
                            ["TestList"] = string.Join("\n", tests.Select(t => "✓ " + t)), ["Revised"] = claim.IsRevised ? "1" : null
                        }, hospital, settings?.Address, logger) is { } lang)
                    (subject, body) = lang;
            var safeBill = new string((state.BillNo ?? $"Order{labOrderId}").Select(ch => char.IsLetterOrDigit(ch) ? ch : '-').ToArray());

            var attachments = reports
                .Select(r => new System.Net.Mail.Attachment(new MemoryStream(r.Pdf), $"{LabReportTypes.FilePrefix(r.Type)}_{safeBill}.pdf", "application/pdf"))
                .ToList();
            bool ok; string message;
            try { (ok, message) = await emailService.SendEmailAsync(state.BranchId, email!, subject, body, attachments.ToArray()); }
            finally { attachments.ForEach(a => a.Dispose()); }

            return ok
                ? await FinishAsync(state, logId, "Sent", $"Emailed to {email}.", email, claim.IsRevised, user, trigger)
                : await FinishAsync(state, logId, "Failed", message, email, claim.IsRevised, user, trigger);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "[LAB-REPORT-EMAIL] Failed for LabOrderId {LabOrderId}", labOrderId);
            return await FinishAsync(state, logId, "Failed", ex.Message, email, claim.IsRevised, user, trigger);
        }
    }

    private async Task<Claim?> ClaimAsync(EmailState state, string? email, string trigger, ClaimsPrincipal user, bool resend = false)
    {
        using var con = db.CreateConnection();
        return await con.QueryFirstOrDefaultAsync<Claim>(
            "dbo.usp_LabReportEmail_Claim",
            new
            {
                state.LabOrderId,
                state.BranchId,
                state.BillNo,
                state.FinalApprovedOn,
                RecipientEmail = email,
                TriggeredBy = trigger,
                UserId = user.GetUserId() is > 0 and var id ? (int?)id : null,
                Resend = resend   // 2392: Report Dispatch > Send Report
            },
            commandType: CommandType.StoredProcedure);
    }

    private async Task<LabReportEmailOutcome> FinishAsync(EmailState state, int logId, string status, string message,
        string? email, bool isRevised, ClaimsPrincipal user, string trigger)
    {
        try
        {
            using var con = db.CreateConnection();
            await con.ExecuteAsync("dbo.usp_LabReportEmail_Complete",
                new { LabReportEmailLogId = logId, Status = status, Message = message },
                commandType: CommandType.StoredProcedure);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "[LAB-REPORT-EMAIL] Could not record status {Status} for log {LogId}", status, logId);
        }

        // The bill's activity trail shows what happened to the patient's copy.
        try
        {
            var action = status switch { "Sent" => "LAB.ReportEmailed", "Skipped" => "LAB.ReportEmailSkipped", _ => "LAB.ReportEmailFailed" };
            var what = isRevised ? "Revised lab report" : "Lab report";
            var description = status switch
            {
                "Sent" => $"{what} emailed to the patient ({email}) with the approved report PDF attached.",
                "Skipped" => $"{what} email not sent: {message}",
                _ => $"{what} email failed: {message}"
            };
            await auditLogService.LogActivityAsync(
                eventType: "Lab Reporting",
                actionName: action,
                description: description,
                userId: user.GetUserId() is > 0 and var uid ? uid : null,
                branchId: state.BranchId,
                moduleCode: "LAB",
                referenceNo: state.BillNo,
                referenceId: state.LabOrderId,
                metadata: new { state.LabOrderId, state.BillNo, Recipient = email, Status = status, Trigger = trigger, IsRevised = isRevised });
        }
        catch { /* logging never fails the notification */ }

        logger.LogInformation("[LAB-REPORT-EMAIL] LabOrderId {LabOrderId}: {Status} - {Message}", state.LabOrderId, status, message);
        return new(status, message);
    }

    private static bool IsValidEmail(string? email)
    {
        if (string.IsNullOrWhiteSpace(email)) return false;
        try { return new System.Net.Mail.MailAddress(email).Address == email; }
        catch { return false; }
    }

    private static string BuildBody(EmailState state, string hospital, Models.Entities.HospitalSettings? s, List<string> tests, bool isRevised)
    {
        static string H(string? v) => WebUtility.HtmlEncode(v ?? string.Empty);

        var testRows = string.Join("", tests.Select(t =>
            $"<tr><td style=\"padding:6px 0;border-bottom:1px solid #eeebf3;color:#1b1530;font-size:14px;\"><span style=\"color:#644098;\">&#10003;</span>&nbsp; {H(t)}</td></tr>"));
        var contact = string.Join(" &nbsp;|&nbsp; ", new[]
        {
            string.IsNullOrWhiteSpace(s?.ContactNumber1) ? null : $"Phone: {H(s!.ContactNumber1)}",
            string.IsNullOrWhiteSpace(s?.EmailAddress) ? null : $"Email: {H(s!.EmailAddress)}",
            string.IsNullOrWhiteSpace(s?.Website) ? null : $"<a href=\"{H(s!.Website)}\" style=\"color:#644098;\">{H(s!.Website)}</a>"
        }.Where(x => x != null));
        var revisedNote = isRevised
            ? EmailLayout.Callout("This is a <strong>revised</strong> report and replaces the one sent earlier for this bill.", "warn")
            : "";

        var content =
            EmailLayout.Greeting(state.PatientName)
            + revisedNote
            + EmailLayout.P("Your laboratory test report is ready. It has been reviewed and approved, and a copy is attached to this email as a PDF document.")
            + EmailLayout.Details(
                ("Bill No", H(state.BillNo)),
                ("Token No", H(state.TokenNo)),
                ("Report approved on", state.FinalApprovedOn?.ToString("dd MMM yyyy, hh:mm tt") ?? ""),
                ("Tests reported", tests.Count.ToString()))
            + (tests.Count == 0 ? "" : $@"<div style=""font-size:12px;font-weight:700;letter-spacing:.5px;text-transform:uppercase;color:#6b6880;margin:0 0 4px;"">Investigations</div>
    <table role=""presentation"" width=""100%"" cellpadding=""0"" cellspacing=""0"" style=""margin:0 0 18px;"">{testRows}</table>")
            + EmailLayout.P("Please share this report with your doctor, who will interpret the results in the context of your health. If you have any questions, feel free to contact us.")
            + EmailLayout.P($"Wishing you good health,<br><strong>{H(hospital)}</strong>");

        var footer = (string.IsNullOrWhiteSpace(s?.Address) ? "" : $"{H(s!.Address)}<br>")
                   + (contact.Length == 0 ? "" : contact + "<br>")
                   + "This email and its attachment contain confidential medical information meant only for the addressee. If you received it by mistake, please delete it and let us know.";

        return EmailLayout.Wrap(content, heading: "Your lab report is ready", organisation: hospital, footerHtml: footer);
    }
}
