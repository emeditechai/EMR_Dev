using System.Diagnostics;
using EMR.Common;
using EMR.Web.ApiClients;
using EMR.Web.Data;
using Microsoft.EntityFrameworkCore;

namespace EMR.Web.Services;

/// <summary>
/// The doctor's prescription to the patient when the OPD visit is completed (Doctor Dashboard: Complete). Hospital
/// Settings > "Email Notification Required" (send emails for bills and prescriptions) = Yes: the prescription PDF -
/// the same page as Print (OPD/PrintPrescription, the branch's Dr. Prescription print template) - goes by e-mail
/// ("Prescription Delivery" template of Utility > Email Templates, else a standard message) and by WhatsApp (the branch's
/// WhatsApp gateway). No = neither. Only a visit with a saved EMR consultation is sent. Runs in the background: it never
/// slows down or fails completing the visit; what was sent is in the e-mail / WhatsApp logs.
/// </summary>
public interface IOpdPrescriptionNotifier
{
    /// <summary>Sends in the background (returns at once). hostUrl: this site's address, which headless Chrome opens.</summary>
    void Queue(int opdServiceId, string hostUrl);
}

public sealed class OpdPrescriptionNotifier(IServiceScopeFactory scopeFactory, IQueryStringEncryptionService queryEncryption,
    ILogger<OpdPrescriptionNotifier> logger) : IOpdPrescriptionNotifier
{
    private const string WhatsAppText =
        "Dear {PatientName}, thank you for visiting {HospitalName}. Your prescription from {DoctorName} (visit {BillNo}, {VisitDate}) is attached."
        + "{#FollowUp} Please come for your follow-up on {FollowUp}.{/FollowUp} Wish you a speedy recovery!";

    public void Queue(int opdServiceId, string hostUrl)
    {
        // no signed-in user in the background: EMR.Api is called with the service token, never a finished request's session
        using (ExecutionContext.SuppressFlow())
        {
            _ = Task.Run(async () =>
            {
                try { await SendAsync(opdServiceId, hostUrl); }
                catch (Exception ex) { logger.LogWarning(ex, "[OPD-RX-SEND] prescription of OPD {Id} not sent", opdServiceId); }
            });
        }
    }

    private async Task SendAsync(int opdServiceId, string hostUrl)
    {
        using var scope = scopeFactory.CreateScope();
        var sp = scope.ServiceProvider;
        var pad = await sp.GetRequiredService<IServiceBookingApiClient>().GetPrescriptionPadAsync(opdServiceId, null);
        if (pad is null || !pad.HasConsultation)
        {
            logger.LogInformation("[OPD-RX-SEND] OPD {Id}: no saved EMR consultation, nothing sent", opdServiceId);
            return;
        }

        var db = sp.GetRequiredService<ApplicationDbContext>();
        var settings = await db.HospitalSettings.AsNoTracking().Where(s => s.BranchId == pad.BranchId)
            .OrderByDescending(s => s.IsActive).ThenByDescending(s => s.Id).FirstOrDefaultAsync();
        if (settings is { EmailNotificationRequired: false })
        {
            logger.LogInformation("[OPD-RX-SEND] OPD {Id}: Email Notification Required is No for branch {Branch}", opdServiceId, pad.BranchId);
            return;
        }

        var patientId = await db.PatientOPDServices.AsNoTracking().Where(b => b.OPDServiceId == opdServiceId).Select(b => b.PatientId).FirstOrDefaultAsync();
        var email = await db.PatientMasters.AsNoTracking().Where(p => p.PatientId == patientId).Select(p => p.EmailId).FirstOrDefaultAsync();
        var phone = pad.PhoneNumber?.Trim();
        var whatsApp = sp.GetRequiredService<IWhatsAppService>();
        var waConfig = string.IsNullOrWhiteSpace(phone) ? null : await whatsApp.GetActiveConfigAsync(pad.BranchId);
        var sendWhatsApp = waConfig is { IsEnabled: true };
        var sendEmail = !string.IsNullOrWhiteSpace(email);
        if (!sendWhatsApp && !sendEmail)
        {
            logger.LogInformation("[OPD-RX-SEND] OPD {Id}: no e-mail address, and no mobile number or WhatsApp gateway", opdServiceId);
            return;
        }

        DateTime? followUp = null;
        if (pad.DoctorId is > 0)
        {
            try
            {
                var emr = await sp.GetRequiredService<IEmrConsultationApiClient>().GetConsultationDataAsync(opdServiceId, pad.DoctorId.Value);
                followUp = emr?.SavedConsultation?.FollowUpDate;
            }
            catch (Exception ex) { logger.LogDebug(ex, "[OPD-RX-SEND] OPD {Id}: follow-up date not read", opdServiceId); }
        }

        var hospitalName = settings?.HospitalName ?? "our hospital";
        var values = new Dictionary<string, string?>
        {
            ["PatientName"] = pad.PatientName, ["HospitalName"] = hospitalName, ["DoctorName"] = pad.DoctorName,
            ["BillNo"] = pad.OPDBillNo, ["TokenNo"] = pad.TokenNo, ["VisitDate"] = pad.VisitDate.ToString("dd-MMM-yyyy"),
            ["FollowUp"] = followUp?.ToString("dd-MMM-yyyy")
        };
        var safeNo = string.Concat((pad.OPDBillNo ?? opdServiceId.ToString()).Select(ch => char.IsLetterOrDigit(ch) || ch == '-' ? ch : '_'));
        var fileName = $"Prescription_{safeNo}.pdf";

        // the prescription PDF, once for both: the print page itself (the same as Print), by headless Chrome
        var secret = Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes($"prescription-{opdServiceId}-{pad.DoctorId ?? 0}-emr"));
        var q = queryEncryption.EncryptParameters(new Dictionary<string, string?>
        {
            ["opdServiceId"] = opdServiceId.ToString(), ["doctorId"] = (pad.DoctorId ?? 0).ToString(), ["secret"] = secret
        });
        var pdf = await RenderPdfAsync($"{hostUrl.TrimEnd('/')}/OPD/PrintPrescriptionAnonymous?q={Uri.EscapeDataString(q)}", opdServiceId);

        if (sendWhatsApp)
        {
            try
            {
                string? documentUrl = null;
                if (pdf is not null) documentUrl = await whatsApp.UploadMediaAsync(pdf, "application/pdf", pad.BranchId);
                var text = NotifyText.Fill(WhatsAppText, values);
                if (documentUrl is null) text += "\n\nYour prescription PDF could not be attached - please ask the hospital for a copy.";
                var r = await whatsApp.SendTextMessageAsync(phone!, text, pad.BranchId, "OPD_RX", opdServiceId, documentUrl, documentUrl is null ? null : fileName);
                logger.LogInformation("[OPD-RX-SEND] OPD {Id}: WhatsApp {Result}", opdServiceId, r.Success ? "sent" : r.ErrorMessage);
            }
            catch (Exception ex) { logger.LogWarning(ex, "[OPD-RX-SEND] OPD {Id}: WhatsApp not sent", opdServiceId); }
        }

        if (sendEmail)
        {
            try
            {
                var template = await db.EmailTemplates.AsNoTracking()
                    .FirstOrDefaultAsync(t => t.BranchId == pad.BranchId && t.TemplateName == "Prescription Delivery" && t.IsActive);
                // the template's {{Fields}} in the subject and the body (Utility > Email Templates)
                string Fill(string text) => text
                    .Replace("{{PatientName}}", pad.PatientName ?? "").Replace("{{DoctorName}}", pad.DoctorName ?? "")
                    .Replace("{{TokenNo}}", pad.TokenNo ?? "N/A").Replace("{{VisitDate}}", values["VisitDate"])
                    .Replace("{{HospitalName}}", hospitalName).Replace("{{BillNo}}", pad.OPDBillNo ?? "");
                string H(string? s) => System.Net.WebUtility.HtmlEncode(s ?? "");
                var subject = template is not null ? Fill(template.Subject) : $"Your prescription - {hospitalName}";
                var html = template is not null ? Fill(template.HtmlBody) : EmailLayout.Wrap(
                    EmailLayout.P($"Dear {H(pad.PatientName)},")
                    + EmailLayout.P($"Thank you for visiting {H(hospitalName)}. Your prescription from {H(pad.DoctorName)} "
                                    + $"(visit {H(pad.OPDBillNo)}, {H(values["VisitDate"])}) is attached.")
                    + (followUp is null ? "" : EmailLayout.P($"Please come for your follow-up on <b>{H(values["FollowUp"])}</b>."))
                    + EmailLayout.P("Wish you a speedy recovery!"),
                    heading: "Your prescription", organisation: hospitalName,
                    footerHtml: $"&copy; {DateTime.Now.Year} {H(hospitalName)}." + (string.IsNullOrWhiteSpace(settings?.Address) ? "" : $"<br/>{H(settings!.Address)}"));
                var attachments = pdf is null ? null : new List<System.Net.Mail.Attachment> { new(new MemoryStream(pdf), fileName, "application/pdf") };
                try
                {
                    var (ok, message) = await sp.GetRequiredService<IEmailService>().SendEmailAsync(pad.BranchId, email!.Trim(), subject, html, attachments);
                    logger.LogInformation("[OPD-RX-SEND] OPD {Id}: e-mail {Result}", opdServiceId, ok ? "sent" : message);
                }
                finally { attachments?.ForEach(a => a.Dispose()); }
            }
            catch (Exception ex) { logger.LogWarning(ex, "[OPD-RX-SEND] OPD {Id}: e-mail not sent", opdServiceId); }
        }
    }

    /// <summary>
    /// The page as a PDF by headless Chrome (installed on the server, as for the bills' PDFs): Chrome's own header and footer
    /// (date, address) left out, at most 90 s. Null when Chrome is missing or fails - the messages then go without it.
    /// </summary>
    private async Task<byte[]?> RenderPdfAsync(string url, int opdServiceId)
    {
        var path = Path.Combine(Path.GetTempPath(), $"Prescription_{opdServiceId}_{Guid.NewGuid():N}.pdf");
        try
        {
            using var process = new Process();
            process.StartInfo.FileName = OperatingSystem.IsWindows() ? "chrome"
                : OperatingSystem.IsMacOS() ? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" : "google-chrome";
            process.StartInfo.Arguments = $"--headless --disable-gpu --no-pdf-header-footer --ignore-certificate-errors --print-to-pdf=\"{path}\" \"{url}\"";
            process.StartInfo.UseShellExecute = OperatingSystem.IsWindows();   // Windows finds chrome.exe through its App Paths
            process.StartInfo.CreateNoWindow = true;
            process.Start();
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(90));
            try { await process.WaitForExitAsync(timeout.Token); }
            catch (OperationCanceledException)
            {
                try { process.Kill(true); } catch { /* already gone */ }
                logger.LogWarning("[OPD-RX-SEND] OPD {Id}: Chrome took over 90 s, PDF not made", opdServiceId);
                return null;
            }
            if (File.Exists(path) && new FileInfo(path).Length > 0) return await File.ReadAllBytesAsync(path);
            logger.LogWarning("[OPD-RX-SEND] OPD {Id}: Chrome made no PDF", opdServiceId);
            return null;
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "[OPD-RX-SEND] OPD {Id}: PDF not made (is Google Chrome installed on the server?)", opdServiceId);
            return null;
        }
        finally
        {
            try { if (File.Exists(path)) File.Delete(path); } catch { /* temp file */ }
        }
    }
}
