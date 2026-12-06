using System.Data;
using System.Globalization;
using System.Net;
using System.Text;
using Dapper;
using EMR.Web.Data;
using EMR.Web.Services.Notifications;

namespace EMR.Web.Services;

/// <summary>Settings > Notification Setup > Send OPD Manual Prescription (SQLScripts/2606).</summary>
public static class OpdManualRxNotifyEvents
{
    public const string Saved = "OPD_MANUAL_RX";
    public static bool Is(string? code) => code == Saved;
}

/// <summary>A medicine line of the prescription as sent.</summary>
public sealed record OpdRxMedicineLine(string Name, string? Dose, string? Frequency, string? Timing, string? Route, string? Duration, string? Quantity, string? Instructions);

/// <summary>A lab test line of the prescription as sent.</summary>
public sealed record OpdRxTestLine(string Name, bool Urgent, string? Instructions);

/// <summary>An uploaded prescription file (read from App_Data/OpdManualRx).</summary>
public sealed record OpdRxFile(string FileName, string ContentType, string FullPath);

/// <summary>
/// What was saved, collected while the request still runs (the background send has no signed-in user): the bill, patient,
/// doctor, the lists, all active files of the bill, who saved it and the encrypted print link for the bell.
/// </summary>
public sealed record OpdRxNotice(
    int BranchId, int OPDServiceId, int Version, string? BillNo, string? TokenNo, DateTime? BillDate, string? PatientName, string? Uhid,
    string? AgeGender, string? DoctorName, string? Allergies, string? Notes, IReadOnlyList<OpdRxMedicineLine> Medicines,
    IReadOnlyList<OpdRxTestLine> Tests, IReadOnlyList<OpdRxFile> Files, int NewFiles, bool FirstSave, string? ActorName, int? ActorUserId,
    string? PrintLink);

/// <summary>
/// Send OPD Manual Prescription (SQLScripts/2606): after a manual prescription is saved, the users chosen for the branch
/// (Settings > Notification Setup, event OPD_MANUAL_RX) get it - patient, bill, doctor, medicines, lab tests, advice - with
/// the uploaded files attached: by WhatsApp (users with a mobile number; the first file with the text, the others after it),
/// by e-mail (files attached up to 20 MB) and always in their notification bell (pushed live). Sent in the background after
/// the save: it never slows down or fails the save. Every delivery is logged (dbo.AuditNotifyLog, channel WHATSAPP / EMAIL / BELL).
/// </summary>
public interface IOpdManualRxNotificationService
{
    /// <summary>Sends in the background (returns at once). Nothing is sent when the event is off for the branch or has no user.</summary>
    void Queue(OpdRxNotice notice);

    /// <summary>A sample prescription (no file) to the chosen users - the page's Send test.</summary>
    Task<(int Sent, int Skipped, string Message)> SendTestAsync(int branchId, int? actorUserId);
}

public class OpdManualRxNotificationService(IServiceScopeFactory scopeFactory, IDbConnectionFactory db, IWhatsAppService whatsApp, IEmailService email,
    INotificationService bell, ILogger<OpdManualRxNotificationService> logger) : IOpdManualRxNotificationService
{
    private const long MaxEmailAttachBytes = 20L * 1024 * 1024;
    private const int WhatsAppTextMax = 3500;
    private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;
    private static string H(string? s) => WebUtility.HtmlEncode(s ?? "");

    private sealed class Setting
    {
        public int CompanyId { get; set; }
        public int BranchId { get; set; }
        public bool IsEnabled { get; set; }
        public bool SendWhatsApp { get; set; }
        public bool SendEmail { get; set; }
        public string? BranchName { get; set; }
    }

    private sealed class Recipient
    {
        public int UserId { get; set; }
        public string? Name { get; set; }
        public string? Mobile { get; set; }
        public string? Email { get; set; }
    }

    public void Queue(OpdRxNotice notice) => _ = Task.Run(async () =>
    {
        try
        {
            using var scope = scopeFactory.CreateScope();
            var svc = (OpdManualRxNotificationService)scope.ServiceProvider.GetRequiredService<IOpdManualRxNotificationService>();
            await svc.SendAsync(notice, test: false);
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "[OPD-RX-NOTIFY] bill {Bill} not sent", notice.OPDServiceId);
        }
    });

    public Task<(int Sent, int Skipped, string Message)> SendTestAsync(int branchId, int? actorUserId) =>
        SendAsync(new OpdRxNotice(branchId, 0, 0, "OPD/TEST/0001", "T-01", DateTime.Now, "Sample patient", "P0001", "35 yrs / Male", "Dr. Sample",
            null, "Review after 5 days.",
            [new OpdRxMedicineLine("Paracetamol 500mg Tab", "1 tab", "1-0-1", "After food", "Oral", "5 days", "10", null)],
            [new OpdRxTestLine("Complete Blood Count (CBC)", false, null)], [], 0, true, null, actorUserId, null), test: true);

    private async Task<(int Sent, int Skipped, string Message)> SendAsync(OpdRxNotice n, bool test)
    {
        using var con = db.CreateConnection();
        var setting = await con.QueryFirstOrDefaultAsync<Setting>("dbo.usp_AuditNotify_EventSetting",
            new { n.BranchId, EventCode = OpdManualRxNotifyEvents.Saved }, commandType: CommandType.StoredProcedure);
        if (setting is not { IsEnabled: true })
            return (0, 0, "This notification is off for this branch - switch it on and save it first.");
        var users = (await con.QueryAsync<Recipient>("dbo.usp_AuditNotify_GetRecipients",
            new { n.BranchId, EventCode = OpdManualRxNotifyEvents.Saved }, commandType: CommandType.StoredProcedure)).ToList();
        if (users.Count == 0) return (0, 0, "Nobody is chosen for this notification - save it with users first.");

        var actor = n.ActorName;
        if (string.IsNullOrWhiteSpace(actor) && n.ActorUserId is > 0)
            actor = await con.QueryFirstOrDefaultAsync<string>(
                "SELECT ISNULL(NULLIF(LTRIM(RTRIM(FullName)), ''), Username) FROM dbo.Users WHERE Id = @id", new { id = n.ActorUserId });
        n = n with { ActorName = actor };

        var refNo = test ? "TEST" : n.BillNo ?? $"OPD #{n.OPDServiceId}";
        var text = (test ? "🧪 *TEST* - no prescription was saved.\n\n" : "") + ComposeText(n, setting.BranchName);
        var subject = (test ? "[TEST] " : "") + $"OPD Prescription - {n.PatientName} - {n.BillNo}";
        var html = (test ? "<p style=\"color:#b45309\"><b>TEST</b> - no prescription was saved.</p>" : "") + ComposeHtml(n, setting.BranchName);

        // the files, read once
        var files = new List<(OpdRxFile File, byte[] Bytes)>();
        foreach (var f in n.Files)
        {
            try { files.Add((f, await File.ReadAllBytesAsync(f.FullPath))); }
            catch (Exception ex) { logger.LogWarning(ex, "[OPD-RX-NOTIFY] file {Path} not read", f.FullPath); }
        }

        int sent = 0, skipped = 0;
        Task Log(Recipient r, string? address, string channel, string status, string detail, string body) =>
            con.ExecuteAsync("dbo.usp_AuditNotify_Log", new
            {
                setting.CompanyId, BranchId = (int?)n.BranchId, EventCode = OpdManualRxNotifyEvents.Saved, RefNo = refNo, UserId = (int?)r.UserId,
                Phone = address, Status = status, Detail = detail.Length > 500 ? detail[..500] : detail, Message = body, TriggeredBy = n.ActorUserId,
                Channel = channel, RecipientName = r.Name
            }, commandType: CommandType.StoredProcedure);

        // ── WhatsApp: the text with the first file, then the other files ──
        if (setting.SendWhatsApp)
        {
            var urls = new List<(string Url, string Name)>();
            var failedUploads = 0;
            if (users.Any(u => !string.IsNullOrWhiteSpace(u.Mobile)))
                foreach (var (f, bytes) in files)
                {
                    var url = await whatsApp.UploadMediaAsync(bytes, f.ContentType, n.BranchId);
                    if (string.IsNullOrWhiteSpace(url)) failedUploads++; else urls.Add((url!, f.FileName));
                }
            var waText = text + (failedUploads > 0 ? $"\n\n⚠ {failedUploads} file(s) could not be attached - open the bill in OPD Manual Prescription Upload." : "");
            if (waText.Length > WhatsAppTextMax) waText = waText[..WhatsAppTextMax] + "…";
            foreach (var r in users)
            {
                string status, detail;
                if (string.IsNullOrWhiteSpace(r.Mobile)) { status = "Skipped"; detail = "No mobile number in User Master."; }
                else
                {
                    try
                    {
                        var first = urls.FirstOrDefault();
                        var res = await whatsApp.SendTextMessageAsync(r.Mobile!, waText, n.BranchId, "OPD", n.OPDServiceId > 0 ? n.OPDServiceId : null,
                            first.Url, first.Name);
                        var extra = 0;
                        if (res.Success)
                            for (var i = 1; i < urls.Count; i++)
                            {
                                var more = await whatsApp.SendTextMessageAsync(r.Mobile!, $"Prescription {n.BillNo} - file {i + 1} of {urls.Count}", n.BranchId, "OPD",
                                    n.OPDServiceId > 0 ? n.OPDServiceId : null, urls[i].Url, urls[i].Name);
                                if (more.Success) extra++;
                            }
                        status = res.Success ? "Sent" : "Failed";
                        detail = res.Success
                            ? $"WhatsApp to {r.Mobile}" + (urls.Count > 0 ? $" with {1 + extra} of {urls.Count} file(s)" : "")
                            : res.ErrorMessage ?? "WhatsApp did not accept the message.";
                    }
                    catch (Exception ex) { status = "Failed"; detail = ex.Message; }
                }
                if (status == "Sent") sent++; else skipped++;
                await Log(r, r.Mobile, "WHATSAPP", status, detail, waText);
            }
        }

        // ── e-mail: the prescription with the files attached (up to 20 MB) ──
        if (setting.SendEmail)
        {
            long total = 0;
            var attach = files.Where(x => (total += x.Bytes.LongLength) <= MaxEmailAttachBytes).ToList();
            var body = html + (attach.Count < files.Count
                ? $"<p style=\"color:#b45309\">{files.Count - attach.Count} file(s) were too large to attach - open the bill in OPD Manual Prescription Upload.</p>" : "");
            foreach (var r in users)
            {
                string status, detail;
                if (string.IsNullOrWhiteSpace(r.Email) || !r.Email.Contains('@')) { status = "Skipped"; detail = "No e-mail in User Master."; }
                else
                {
                    try
                    {
                        // a new set of attachments per message (each is disposed by the send)
                        var list = attach.Select(x => new System.Net.Mail.Attachment(new MemoryStream(x.Bytes), x.File.FileName, x.File.ContentType)).ToList();
                        var (ok, m) = await email.SendEmailAsync(n.BranchId, r.Email!, subject, body, list);
                        status = ok ? "Sent" : "Failed";
                        detail = ok ? $"E-mail to {r.Email}" + (list.Count > 0 ? $" with {list.Count} file(s)" : "") : (string.IsNullOrWhiteSpace(m) ? "The e-mail was not sent." : m);
                    }
                    catch (Exception ex) { status = "Failed"; detail = ex.Message; }
                }
                if (status == "Sent") sent++; else skipped++;
                await Log(r, r.Email, "EMAIL", status, detail, subject);
            }
        }

        // ── the bell: always, to every chosen user (pushed live to their open tabs) ──
        var title = (test ? "[TEST] " : "") + $"Prescription: {n.PatientName} ({n.BillNo})";
        var summary = $"{n.DoctorName} · {n.Medicines.Count} medicine(s), {n.Tests.Count} lab test(s)" +
                      (n.Files.Count > 0 ? $", {n.Files.Count} file(s)" : "") + (string.IsNullOrWhiteSpace(n.ActorName) ? "" : $" · saved by {n.ActorName}");
        await bell.NotifyUsersAsync(users.Select(u => u.UserId), "OPD_MANUAL_RX", "INFO", title, summary, n.PrintLink, "OPD",
            n.OPDServiceId > 0 ? n.OPDServiceId : null, $"OPDRX:{n.OPDServiceId}:{n.Version}:{DateTime.Now:yyyyMMddHHmmss}", n.BranchId, n.ActorUserId);
        foreach (var r in users) await Log(r, null, "BELL", "Sent", "Notification bell", title);
        sent += users.Count;

        return (sent, skipped, $"{sent} sent{(skipped > 0 ? $", {skipped} not sent (see the log below)" : "")}.");
    }

    // ── the message ──────────────────────────────────────────────────────────────────────────────────────────────
    private static string ComposeText(OpdRxNotice n, string? branch)
    {
        var sb = new StringBuilder();
        sb.Append("📝 *OPD Prescription").Append(n.FirstSave ? "" : " (updated)").Append("*\n\n");
        sb.Append("Patient: *").Append(n.PatientName).Append('*').Append(string.IsNullOrWhiteSpace(n.Uhid) ? "" : $" ({n.Uhid})")
          .Append(string.IsNullOrWhiteSpace(n.AgeGender) ? "" : $" · {n.AgeGender}").Append('\n');
        sb.Append("Bill: ").Append(n.BillNo).Append(string.IsNullOrWhiteSpace(n.TokenNo) ? "" : $" · Token {n.TokenNo}")
          .Append(n.BillDate is { } d ? $" · {d.ToString("dd-MMM-yyyy", Inv)}" : "").Append('\n');
        sb.Append("Doctor: ").Append(n.DoctorName ?? "-").Append('\n');
        if (!string.IsNullOrWhiteSpace(n.Allergies)) sb.Append("⚠ Allergies: ").Append(n.Allergies).Append('\n');

        sb.Append("\n*℞ Medicines*").Append(n.Medicines.Count == 0 ? ": none\n" : "\n");
        var i = 0;
        foreach (var m in n.Medicines)
        {
            i++;
            var parts = new[] { m.Dose, m.Frequency, m.Timing, m.Route, m.Duration, string.IsNullOrWhiteSpace(m.Quantity) ? null : "Qty " + m.Quantity }
                .Where(p => !string.IsNullOrWhiteSpace(p));
            sb.Append(i).Append(". ").Append(m.Name);
            var detail = string.Join(" · ", parts);
            if (detail.Length > 0) sb.Append(" - ").Append(detail);
            if (!string.IsNullOrWhiteSpace(m.Instructions)) sb.Append("\n   ↳ ").Append(m.Instructions);
            sb.Append('\n');
        }
        sb.Append("\n*Lab tests*").Append(n.Tests.Count == 0 ? ": none\n" : "\n");
        i = 0;
        foreach (var t in n.Tests)
        {
            i++;
            sb.Append(i).Append(". ").Append(t.Name).Append(t.Urgent ? " - *URGENT*" : "");
            if (!string.IsNullOrWhiteSpace(t.Instructions)) sb.Append(" (").Append(t.Instructions).Append(')');
            sb.Append('\n');
        }
        if (!string.IsNullOrWhiteSpace(n.Notes)) sb.Append("\n*Advice:* ").Append(n.Notes).Append('\n');
        if (n.Files.Count > 0) sb.Append("\n📎 ").Append(n.Files.Count).Append(" prescription file(s) attached").Append(n.NewFiles > 0 && !n.FirstSave ? $" ({n.NewFiles} new)" : "").Append('\n');
        sb.Append("\nBranch: ").Append(branch ?? "-").Append('\n');
        sb.Append("Saved by ").Append(string.IsNullOrWhiteSpace(n.ActorName) ? "-" : n.ActorName).Append(" · ").Append(DateTime.Now.ToString("dd-MMM-yyyy hh:mm tt", Inv));
        return sb.ToString();
    }

    private static string ComposeHtml(OpdRxNotice n, string? branch)
    {
        const string td = "padding:6px;border:1px solid #e5e7eb;vertical-align:top";
        const string th = "text-align:left;padding:6px;border:1px solid #e5e7eb;background:#f3f4f6";
        static string Row(string l, string? v) => $"<tr><td style=\"color:#6b7280;padding:2px 14px 2px 0\">{H(l)}</td><td><b>{H(v)}</b></td></tr>";
        var h = new StringBuilder();
        h.Append("<div style=\"font-family:Segoe UI,Arial,sans-serif;font-size:14px;color:#111827\">")
         .Append("<h3 style=\"margin:0 0 8px\">OPD Prescription").Append(n.FirstSave ? "" : " (updated)").Append("</h3>")
         .Append("<table style=\"border-collapse:collapse;margin-bottom:12px\">")
         .Append(Row("Patient", $"{n.PatientName}{(string.IsNullOrWhiteSpace(n.Uhid) ? "" : $" ({n.Uhid})")}{(string.IsNullOrWhiteSpace(n.AgeGender) ? "" : $" · {n.AgeGender}")}"))
         .Append(Row("Bill", $"{n.BillNo}{(string.IsNullOrWhiteSpace(n.TokenNo) ? "" : $" · Token {n.TokenNo}")}{(n.BillDate is { } d ? $" · {d.ToString("dd-MMM-yyyy", Inv)}" : "")}"))
         .Append(Row("Doctor", n.DoctorName ?? "-"))
         .Append(Row("Branch", branch ?? "-"));
        if (!string.IsNullOrWhiteSpace(n.Allergies)) h.Append(Row("Allergies", n.Allergies));
        h.Append("</table>");

        h.Append("<h4 style=\"margin:10px 0 4px\">℞ Medicines</h4>");
        if (n.Medicines.Count == 0) h.Append("<p style=\"color:#6b7280\">None.</p>");
        else
        {
            h.Append("<table style=\"border-collapse:collapse;width:100%;font-size:13px\"><tr>");
            foreach (var c in new[] { "#", "Medicine", "Dose", "Frequency", "When", "Route", "Duration", "Qty", "Instructions" })
                h.Append("<th style=\"").Append(th).Append("\">").Append(c).Append("</th>");
            h.Append("</tr>");
            var i = 0;
            foreach (var m in n.Medicines)
                h.Append("<tr>").Append($"<td style=\"{td}\">{++i}</td><td style=\"{td}\"><b>{H(m.Name)}</b></td><td style=\"{td}\">{H(m.Dose)}</td>")
                 .Append($"<td style=\"{td}\">{H(m.Frequency)}</td><td style=\"{td}\">{H(m.Timing)}</td><td style=\"{td}\">{H(m.Route)}</td>")
                 .Append($"<td style=\"{td}\">{H(m.Duration)}</td><td style=\"{td}\">{H(m.Quantity)}</td><td style=\"{td}\">{H(m.Instructions)}</td></tr>");
            h.Append("</table>");
        }

        h.Append("<h4 style=\"margin:14px 0 4px\">Lab tests</h4>");
        if (n.Tests.Count == 0) h.Append("<p style=\"color:#6b7280\">None.</p>");
        else
        {
            h.Append("<table style=\"border-collapse:collapse;width:100%;font-size:13px\"><tr>");
            foreach (var c in new[] { "#", "Test", "Urgency", "Instructions" }) h.Append("<th style=\"").Append(th).Append("\">").Append(c).Append("</th>");
            h.Append("</tr>");
            var i = 0;
            foreach (var t in n.Tests)
                h.Append("<tr>").Append($"<td style=\"{td}\">{++i}</td><td style=\"{td}\"><b>{H(t.Name)}</b></td>")
                 .Append($"<td style=\"{td}\">{(t.Urgent ? "<b style=\"color:#b91c1c\">URGENT</b>" : "Routine")}</td><td style=\"{td}\">{H(t.Instructions)}</td></tr>");
            h.Append("</table>");
        }
        if (!string.IsNullOrWhiteSpace(n.Notes))
            h.Append("<h4 style=\"margin:14px 0 4px\">Advice</h4><p style=\"white-space:pre-wrap\">").Append(H(n.Notes)).Append("</p>");
        if (n.Files.Count > 0) h.Append("<p>📎 ").Append(n.Files.Count).Append(" prescription file(s) attached.</p>");
        h.Append("<p style=\"color:#6b7280;font-size:12px\">Saved by ").Append(H(string.IsNullOrWhiteSpace(n.ActorName) ? "-" : n.ActorName)).Append(" on ")
         .Append(DateTime.Now.ToString("dd-MMM-yyyy hh:mm tt", Inv)).Append(".</p></div>");
        return h.ToString();
    }
}
