using System.Text.Json;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Services;
using EMR.Web.Services.Campaigns;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>
/// Utility > Campaigns (SQLScripts/2299): emails to Patients, Users or Doctors - everyone, a filtered group or people
/// picked by hand - written in the email designer or from a saved campaign template, sent now or at a set time by
/// <see cref="CampaignSenderService"/> with the mail settings of the chosen "send from" branch. Data goes through
/// EMR.Api (api/campaigns, stored procedures usp_Campaign_*). Channels (SQLScripts/2665): Email, WhatsApp (the
/// branch's WhatsApp account; the text is made from the design or written by hand) or both, with an optional picture
/// (JPEG / PNG) shown in the email and sent as the WhatsApp image.
/// </summary>
[Authorize]
public class CampaignController(ICampaignApiClient api, CampaignSenderService sender, IEmailService emailService, IEnumerable<ICampaignChannel> channels,
                                IDataProtectionProvider dataProtection, IAuditLogService audit) : Controller
{
    /// <summary>The page shrinks bigger pictures before upload; this is the limit for what reaches the server.</summary>
    private const int MaxImageBytes = 2 * 1024 * 1024;
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private int CompanyId => User.GetCompanyId();
    private int BranchId => User.GetCurrentBranchId() ?? 0;
    private bool IsHo => string.Equals(User.FindFirst("IsHOBranch")?.Value, "true", StringComparison.OrdinalIgnoreCase);

    /// <summary>Head Office may send from any branch; everyone else from the branch they are signed in to.</summary>
    private int SendBranch(int? requested) => IsHo && requested is > 0 ? requested.Value : BranchId;

    private static char Audience(string? t) => t is "U" or "D" ? t[0] : 'P';
    private static string Channel(string? c) => c?.ToUpperInvariant() is "WHATSAPP" or "BOTH" ? c.ToUpperInvariant() : "EMAIL";
    private static bool HasEmail(string channel) => channel is "EMAIL" or "BOTH";
    private static bool HasWhatsApp(string channel) => channel is "WHATSAPP" or "BOTH";
    private static string ChannelName(string channel) => channel switch { "WHATSAPP" => "WhatsApp", "BOTH" => "email and WhatsApp", _ => "email" };

    private static string AudiencesJson() => JsonSerializer.Serialize(CampaignAudiences.Names.Keys.Select(k => new
    {
        type = k.ToString(), name = CampaignAudiences.Name(k), single = CampaignAudiences.Single(k),
        fields = CampaignAudiences.Fields(k).Select(f => new { code = f.Code, label = f.Label, sample = f.Sample }),
        starter = CampaignAudiences.StarterDesign(k)
    }), Json);

    private static EmailType FieldsOnly(char type) => new("", "", "", CampaignAudiences.Fields(type), new EmailTemplateDesign(), "");

    // ── list ──────────────────────────────────────────────────────────────────────────────────────────────────

    [HttpGet]
    public async Task<IActionResult> Index()
    {
        var list = await api.ListAsync(CompanyId, BranchId, IsHo);
        ViewBag.Campaigns = list.Campaigns;
        ViewBag.Templates = list.Templates;
        return View();
    }

    // ── new campaign (wizard) ─────────────────────────────────────────────────────────────────────────────────

    public sealed class CampaignForm
    {
        public int CampaignId { get; set; }
        public string Name { get; set; } = "";
        public string AudienceType { get; set; } = "P";
        public int? TemplateId { get; set; }
        public int? SendBranchId { get; set; }
        public string Subject { get; set; } = "";
        public string? DesignJson { get; set; }
        public string? FilterJson { get; set; }
        /// <summary>EMAIL, WHATSAPP or BOTH.</summary>
        public string? Channel { get; set; }
        /// <summary>draft, send or schedule.</summary>
        public string? Action { get; set; }
        public DateTime? ScheduledAt { get; set; }
        /// <summary>keep, set (Image), remove or copy (the picture of ImageFrom).</summary>
        public string? ImageAction { get; set; }
        public IFormFile? Image { get; set; }
        public int? ImageFrom { get; set; }
        /// <summary>TOP or BOTTOM of the email.</summary>
        public string? ImagePlacement { get; set; }
    }

    [HttpGet]
    public async Task<IActionResult> Create(int? id, int? copy, string? type)
    {
        var form = new CampaignForm { AudienceType = Audience(type).ToString(), SendBranchId = BranchId, Channel = "EMAIL" };
        object? image = null;
        var source = id ?? copy;
        if (source is > 0)
        {
            var c = await api.GetAsync(source.Value, CompanyId, BranchId, IsHo);
            if (c is null) return NotFound();
            if (id is > 0 && c.Status != "DRAFT") return this.RedirectToActionEncrypted(nameof(Details), new { id });
            form = new CampaignForm
            {
                CampaignId = id is > 0 ? c.CampaignId : 0,
                Name = copy is > 0 ? "Copy of " + c.Name : c.Name,
                AudienceType = c.AudienceType, TemplateId = c.TemplateId, SendBranchId = c.BranchId,
                Subject = c.Subject, DesignJson = c.DesignJson, FilterJson = c.FilterJson, Channel = Channel(c.Channel),
                ScheduledAt = id is > 0 ? c.ScheduledAt : null, ImagePlacement = c.ImagePlacement
            };
            if (c.HasImage)
                image = new { url = Url.ActionEncrypted(nameof(Image), new { id = c.CampaignId }), from = c.CampaignId, fileName = c.ImageFileName,
                              size = c.ImageSize ?? 0, placement = c.ImagePlacement ?? "TOP" };
        }
        ViewBag.Form = JsonSerializer.Serialize(form, Json);
        ViewBag.Image = JsonSerializer.Serialize(image, Json);
        ViewBag.Audiences = AudiencesJson();
        ViewBag.IsHo = IsHo;
        ViewBag.IsEditing = id is > 0;
        return View();
    }

    /// <summary>Branches (with the mail account each sends from), roles and specialities for the wizard.</summary>
    [HttpGet]
    public async Task<IActionResult> AudienceOptions()
    {
        var o = await api.OptionsAsync(CompanyId);
        return Json(new
        {
            branches = o.Branches.Select(b => new { id = b.Id, name = b.Name, isHo = b.IsHo, senderEmail = b.SenderEmail, whatsAppSender = b.WhatsAppSender, hospitalName = b.HospitalName }),
            roles = o.Roles.Select(r => new { id = r.Id, name = r.Name }),
            specialities = o.Specialities.Select(s => new { id = s.Id, name = s.Name }),
            canChooseBranch = IsHo,
            pace = Paces(),
            currentBranchId = BranchId
        });
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AudienceCount(string audienceType, string? filterJson, string? channel)
    {
        var s = await api.AudienceAsync(CompanyId, Audience(audienceType).ToString(), ParseFilter(filterJson), Channel(channel));
        return Json(new
        {
            total = s.Total, reachable = s.Reachable, noEmail = s.NoEmail, unsubscribed = s.Unsubscribed, sharedEmail = s.SharedEmail,
            emailReachable = s.EmailReachable, whatsAppReachable = s.WhatsAppReachable, noPhone = s.NoPhone, whatsAppStopped = s.WhatsAppStopped,
            sharedPhone = s.SharedPhone,
            sample = s.Sample.Select(p => new { name = p.Name, email = p.Email, code = p.Code })
        });
    }

    [HttpGet]
    public async Task<IActionResult> AudienceSearch(string audienceType, string? term, string? channel, string? ids, int top = 50)
    {
        var ch = Channel(channel);
        var rows = await api.SearchAsync(CompanyId, Audience(audienceType).ToString(), term, ids, top);
        return Json(new
        {
            results = rows.Select(p =>
            {
                var mail = !string.IsNullOrWhiteSpace(p.Email) && System.Net.Mail.MailAddress.TryCreate(p.Email.Trim(), out _);
                var phone = (p.Phone ?? "").Count(char.IsDigit) >= 7;
                var canEmail = mail && !p.OptedOut;
                var ok = (HasEmail(ch) && canEmail) || (HasWhatsApp(ch) && phone);
                return new
                {
                    id = p.RefId, name = p.Name, code = p.Code, email = mail ? p.Email!.Trim() : null, phone = phone ? p.Phone!.Trim() : null,
                    unsubscribed = mail && p.OptedOut, canEmail, canWhatsApp = phone, disabled = !ok,
                    why = ok ? null : ch switch { "WHATSAPP" => "no mobile number", "BOTH" => "no email or mobile", _ => p.OptedOut ? "unsubscribed" : "no email" }
                };
            })
        });
    }

    private async Task<string> HospitalNameAsync(int branchId) =>
        (await api.OptionsAsync(CompanyId)).Branches.FirstOrDefault(b => b.Id == branchId)?.HospitalName?.Trim() ?? "";

    /// <summary>The email (sample values or the field names, in the common layout, as the "send from" branch sends it)
    /// and the WhatsApp message; with a picture the email has &lt;img src="cid:campaign-image"&gt; the page fills in.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Preview(string audienceType, string? subject, string? designJson, int? sendBranchId, bool asNames = false,
                                             string? imagePlacement = null)
    {
        var type = Audience(audienceType);
        var design = EmailTemplateDesigner.FromJson(designJson);
        var body = design is { } d ? EmailTemplateDesigner.Build(d) : "";
        var hospital = await HospitalNameAsync(SendBranch(sendBranchId));
        var values = CampaignAudiences.Fields(type).ToDictionary(f => f.Code, f => (string?)(asNames ? "[" + f.Label + "]" : f.Sample));
        if (!asNames && hospital.Length > 0) values["HospitalName"] = hospital;
        var (s, html) = CampaignMail.Render(subject ?? "", body, values, hospital, type == 'P' ? "#" : null,
                                            string.IsNullOrWhiteSpace(imagePlacement) ? null : Placement(imagePlacement));
        var waTemplate = design is null ? "" : CampaignWhatsApp.Text(design);
        var wa = CampaignWhatsApp.Render(waTemplate, values, type == 'P' ? "https://…/Campaign/Unsubscribe/…" : null);
        var unknown = EmailTemplateDesigner.UnknownFields((subject ?? "") + " " + body + " " + waTemplate, FieldsOnly(type));
        return Json(new
        {
            subject = s, html, whatsApp = wa, whatsAppAuto = design is null ? "" : CampaignWhatsApp.FromDesign(design), whatsAppLength = wa.Length,
            warning = unknown.Count == 0 ? null : $"Not filled for {CampaignAudiences.Name(type)}: {string.Join(", ", unknown.Select(u => "{{" + u + "}}"))}."
        });
    }

    /// <summary>A test with sample values to an email address and / or a mobile number, with the picture chosen on the page.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> SendTest([FromForm] CampaignForm m, string? testEmail, string? testPhone)
    {
        testEmail = testEmail?.Trim(); testPhone = testPhone?.Trim();
        var toEmail = !string.IsNullOrEmpty(testEmail);
        var toPhone = !string.IsNullOrEmpty(testPhone);
        if (!toEmail && !toPhone) return Json(new { success = false, message = "Enter an email address or a mobile number." });
        if (toEmail && !System.Net.Mail.MailAddress.TryCreate(testEmail!, out _)) return Json(new { success = false, message = "Enter a valid email address." });
        if (toPhone && testPhone!.Count(char.IsDigit) < 7) return Json(new { success = false, message = "Enter a valid mobile number (with the country code if it is not this branch's country)." });

        var type = Audience(m.AudienceType);
        var branch = SendBranch(m.SendBranchId);
        var design = EmailTemplateDesigner.FromJson(m.DesignJson);
        if (design is null) return Json(new { success = false, message = "Write the message." });
        var (image, imageError) = await ImageOfAsync(m);
        if (imageError is not null) return Json(new { success = false, message = imageError });
        var hospital = await HospitalNameAsync(branch);
        var values = CampaignAudiences.Fields(type).ToDictionary(f => f.Code, f => (string?)f.Sample);
        if (hospital.Length > 0) values["HospitalName"] = hospital;

        // the same channels the sender uses, with sample values and no stop / unsubscribe link
        var test = new CampaignRunning
        {
            CampaignId = 0, CompanyId = CompanyId, BranchId = branch, AudienceType = type.ToString(), Channel = "BOTH",
            Subject = "[Test] " + (m.Subject ?? ""), HtmlBody = EmailTemplateDesigner.Build(design),
            WhatsAppText = "[Test] " + CampaignWhatsApp.Text(design), HospitalName = hospital, HasImage = image is not null
        };
        var asset = new CampaignAsset
        {
            Image = image is null ? null : new CampaignImage
            {
                Data = image.Value.Data, ContentType = image.Value.Type, FileName = image.Value.Name, SizeBytes = image.Value.Data.Length,
                Placement = Placement(m.ImagePlacement)
            }
        };
        var results = new List<string>();
        var allOk = true;
        foreach (var (code, to, label) in new[] { ('E', toEmail ? testEmail : null, "email"), ('W', toPhone ? testPhone : null, "WhatsApp") })
        {
            if (to is null) continue;
            var ch = channels.First(c => c.Code == code);
            var (ok, message) = await ch.SendAsync(test, new CampaignPending { Channel = code.ToString(), Email = code == 'E' ? to : null, Phone = code == 'W' ? to : null },
                                                   values, asset, HttpContext.RequestAborted);
            allOk &= ok;
            results.Add(ok ? $"Test {label} sent to {to}." : $"{ch.Name}: {message}");
        }
        return Json(new { success = allOk, message = string.Join(" ", results) });
    }

    /// <summary>The campaign's picture (for the page: editing a draft, a copy, the results page).</summary>
    [HttpGet]
    public async Task<IActionResult> Image(int id)
    {
        if (await api.GetAsync(id, CompanyId, BranchId, IsHo) is null) return NotFound();
        var i = await api.ImageAsync(id, CompanyId);
        if (i is null) return NotFound();
        Response.Headers.CacheControl = "private, max-age=600";
        return File(i.Data, i.ContentType, i.FileName);
    }

    private object Paces() => sender.Paces().ToDictionary(p => p.Key.ToString(), p => new { perMinute = p.Value.PerMinute, gapSeconds = p.Value.GapSeconds });
    private int MinutesFor(char code, int pending) => sender.Paces().TryGetValue(code, out var p) ? p.Minutes(pending) : 0;

    private static string Placement(string? p) => p?.ToUpperInvariant() == "BOTTOM" ? "BOTTOM" : "TOP";

    /// <summary>The picture of the form: a new upload (checked to be a real JPEG / PNG), the saved one of a campaign, or none.</summary>
    private async Task<((byte[] Data, string Type, string Name)? Image, string? Error)> ImageOfAsync(CampaignForm m)
    {
        switch (m.ImageAction?.ToLowerInvariant())
        {
            case "set":
                if (m.Image is null || m.Image.Length == 0) return (null, "Choose the picture again.");
                if (m.Image.Length > MaxImageBytes) return (null, "The picture is larger than 2 MB. Choose a smaller one.");
                using (var ms = new MemoryStream())
                {
                    await m.Image.CopyToAsync(ms);
                    var data = ms.ToArray();
                    var kind = ImageKind(data);
                    if (kind is null) return (null, "Only JPEG or PNG pictures can be attached.");
                    var name = Path.GetFileName(m.Image.FileName);
                    return ((data, kind, string.IsNullOrWhiteSpace(name) ? (kind == "image/png" ? "image.png" : "image.jpg") : name), null);
                }
            case "keep" or "copy" when m.ImageFrom is > 0:
                if (await api.GetAsync(m.ImageFrom.Value, CompanyId, BranchId, IsHo) is null) return (null, null);
                var saved = await api.ImageAsync(m.ImageFrom.Value, CompanyId);
                return saved is null ? (null, null) : ((saved.Data, saved.ContentType, saved.FileName), null);
            default:
                return (null, null);
        }
    }

    /// <summary>JPEG or PNG by the file's first bytes (not by its name).</summary>
    private static string? ImageKind(byte[] b) =>
        b.Length > 8 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF ? "image/jpeg"
        : b.Length > 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 && b[4] == 0x0D && b[5] == 0x0A && b[6] == 0x1A && b[7] == 0x0A ? "image/png"
        : null;

    /// <summary>Saves the campaign as a draft, or sends it now / at the scheduled time (the recipients are fixed then).</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Save([FromForm] CampaignForm m)
    {
        var type = Audience(m.AudienceType);
        var channel = Channel(m.Channel);
        var action = m.Action is "send" or "schedule" ? m.Action : "draft";
        var design = EmailTemplateDesigner.FromJson(m.DesignJson);
        if (design is null) return Json(new { success = false, message = "Write the message.", field = "message" });
        var html = EmailTemplateDesigner.Build(design);
        var waText = CampaignWhatsApp.Text(design);
        var unknown = EmailTemplateDesigner.UnknownFields(m.Subject + " " + html + " " + (HasWhatsApp(channel) ? waText : ""), FieldsOnly(type));
        if (unknown.Count > 0)
            return Json(new { success = false, field = "message", message = $"These fields are not filled for {CampaignAudiences.Name(type)}: {string.Join(", ", unknown.Select(u => "{{" + u + "}}"))}." });
        if (HasWhatsApp(channel) && waText.Length > CampaignWhatsApp.MaxText)
            return Json(new { success = false, field = "whatsapp", message = $"The WhatsApp message is {waText.Length} characters; WhatsApp allows {CampaignWhatsApp.MaxText}. Shorten it." });
        if (action != "draft" && HasWhatsApp(channel) && waText.Length == 0)
            return Json(new { success = false, field = "whatsapp", message = "The WhatsApp message is empty." });
        if (action != "draft" && HasEmail(channel) && string.IsNullOrWhiteSpace(m.Subject))
            return Json(new { success = false, field = "subject", message = "Enter the subject line of the email." });
        var filter = ParseFilter(m.FilterJson);
        if (filter.Mode == "PICK" && filter.Ids.Count == 0 && action != "draft") return Json(new { success = false, field = "people", message = "Pick at least one recipient." });

        var branch = SendBranch(m.SendBranchId);
        if (action != "draft")
        {
            var b = (await api.OptionsAsync(CompanyId)).Branches.FirstOrDefault(x => x.Id == branch);
            if (HasEmail(channel) && string.IsNullOrWhiteSpace(b?.SenderEmail))
                return Json(new { success = false, field = "branch", message = "The chosen branch has no active mail settings. Set them up in Settings > SMTP, or send from another branch." });
            if (HasWhatsApp(channel) && string.IsNullOrWhiteSpace(b?.WhatsAppSender))
                return Json(new { success = false, field = "branch", message = "The chosen branch has no active WhatsApp account. Set it up in Settings > WhatsApp, or send from another branch." });
        }

        // the picture: a new upload, kept, removed, or copied from the campaign this one was made from
        var imageAction = (m.ImageAction ?? "keep").ToLowerInvariant();
        (byte[] Data, string Type, string Name)? upload = null;
        if (imageAction == "set")
        {
            var (img, error) = await ImageOfAsync(m);
            if (error is not null) return Json(new { success = false, field = "image", message = error });
            upload = img;
        }
        if (imageAction == "copy" && (m.ImageFrom is not > 0 || await api.GetAsync(m.ImageFrom.Value, CompanyId, BranchId, IsHo) is null)) imageAction = "keep";

        var (result, saveError) = await api.SaveAsync(new CampaignSaveRequest
        {
            CampaignId = m.CampaignId, CompanyId = CompanyId, BranchId = branch, UserId = User.GetUserId(),
            Name = m.Name ?? "", AudienceType = type.ToString(), TemplateId = m.TemplateId, Subject = m.Subject ?? "",
            DesignJson = EmailTemplateDesigner.ToJson(design), HtmlBody = html, Channel = channel, WhatsAppText = waText, Filter = filter,
            BaseUrl = await emailService.GetApplicationBaseUrlAsync(branch) ?? $"{Request.Scheme}://{Request.Host}{Request.PathBase}",
            Action = action, ScheduledAt = m.ScheduledAt,
            ImageAction = imageAction.ToUpperInvariant(), ImagePlacement = Placement(m.ImagePlacement), ImageCopyFrom = imageAction == "copy" ? m.ImageFrom : null,
            ImageFileName = upload?.Name, ImageContentType = upload?.Type, ImageData = upload?.Data
        });
        if (result is null) return Json(new { success = false, message = saveError });

        var who = CampaignAudiences.Name(type).ToLowerInvariant();
        await audit.LogAsync("Utility", "Campaign", action switch
        {
            "send" => $"Campaign #{result.CampaignId} \"{m.Name?.Trim()}\" ({ChannelName(channel)}) sent to {who}: {result.Queued} message(s) ({result.Skipped} skipped).",
            "schedule" => $"Campaign #{result.CampaignId} \"{m.Name?.Trim()}\" ({ChannelName(channel)}) scheduled for {m.ScheduledAt:dd MMM yyyy hh:mm tt}: {result.Queued} message(s) to {who}.",
            _ => $"Campaign #{result.CampaignId} \"{m.Name?.Trim()}\" saved as a draft."
        });
        if (action == "send") sender.Wake();   // the sender lanes start now (paced, in the background), not at their next check
        return Json(new { success = true, id = result.CampaignId, url = action == "draft" ? Url.Action(nameof(Index)) : Url.ActionEncrypted(nameof(Details), new { id = result.CampaignId }) });
    }

    // ── a campaign's progress ─────────────────────────────────────────────────────────────────────────────────

    [HttpGet]
    public async Task<IActionResult> Details(int id)
    {
        var c = await api.GetAsync(id, CompanyId, BranchId, IsHo);
        if (c is null) return NotFound();
        ViewBag.Campaign = c;
        ViewBag.ImageUrl = c.HasImage ? Url.ActionEncrypted(nameof(Image), new { id }) : null;
        return View();
    }

    [HttpGet]
    public async Task<IActionResult> Progress(int id)
    {
        var r = await api.GetAsync(id, CompanyId, BranchId, IsHo);
        if (r is null) return Json(new { success = false });
        return Json(new
        {
            success = true, status = r.Status, total = r.Total, sent = r.Sent, failed = r.Failed, skipped = r.Skipped, pending = r.Pending,
            emailTotal = r.EmailTotal, emailSent = r.EmailSent, emailFailed = r.EmailFailed,
            whatsAppTotal = r.WhatsAppTotal, whatsAppSent = r.WhatsAppSent, whatsAppFailed = r.WhatsAppFailed,
            emailPending = r.EmailPending, whatsAppPending = r.WhatsAppPending, pace = Paces(),
            // the lanes run side by side: the slower one decides (an estimate; other campaigns sending share the pace)
            minutesLeft = r.Status == "SENDING" ? Math.Max(MinutesFor('E', r.EmailPending), MinutesFor('W', r.WhatsAppPending)) : 0,
            startedAt = r.StartedAt?.ToString("dd MMM yyyy, hh:mm tt"), completedAt = r.CompletedAt?.ToString("dd MMM yyyy, hh:mm tt")
        });
    }

    [HttpGet]
    public async Task<IActionResult> Recipients(int id, string? status, string? search, string? channel)
    {
        if (await api.GetAsync(id, CompanyId, BranchId, IsHo) is null) return Json(new { success = false });
        var rows = await api.RecipientsAsync(id, CompanyId, status, search, channel);
        return Json(new
        {
            success = true,
            rows = rows.Select(r => new
            {
                name = r.Name, channel = r.Channel, to = r.Channel == "W" ? r.Phone : r.Email, status = r.Status, message = r.Message,
                sentAt = r.SentAt?.ToString("dd MMM, hh:mm tt"), attempts = r.Attempts
            })
        });
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Cancel(int id)
    {
        var n = await api.ActionAsync(id, CompanyId, User.GetUserId(), "CANCEL");
        if (n > 0) await audit.LogAsync("Utility", "Campaign", $"Campaign #{id} cancelled; messages not yet sent will not go out.");
        return Json(new { success = n > 0, message = n > 0 ? null : "Only a scheduled or sending campaign can be cancelled." });
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> RetryFailed(int id)
    {
        var n = await api.ActionAsync(id, CompanyId, User.GetUserId(), "RETRY");
        if (n > 0) sender.Wake();
        return Json(new { success = n > 0, message = n > 0 ? $"{n} message(s) will be sent again." : "There are no failed messages to send again." });
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Delete(int id)
    {
        var n = await api.ActionAsync(id, CompanyId, User.GetUserId(), "DELETE");
        TempData[n > 0 ? "SuccessMessage" : "ErrorMessage"] = n > 0 ? "Draft deleted." : "Only a draft can be deleted.";
        return RedirectToAction(nameof(Index));
    }

    // ── campaign templates ────────────────────────────────────────────────────────────────────────────────────

    public sealed class TemplateForm
    {
        public int TemplateId { get; set; }
        public string Name { get; set; } = "";
        public string AudienceType { get; set; } = "P";
        public string Subject { get; set; } = "";
        public string? DesignJson { get; set; }
        public bool IsActive { get; set; } = true;
    }

    [HttpGet]
    public async Task<IActionResult> TemplateEdit(int? id, string? type)
    {
        var form = new TemplateForm { AudienceType = Audience(type).ToString() };
        if (id is > 0)
        {
            var t = await api.TemplateGetAsync(id.Value, CompanyId);
            if (t is null) return NotFound();
            form = new TemplateForm { TemplateId = t.TemplateId, Name = t.Name, AudienceType = t.AudienceType, Subject = t.Subject, DesignJson = t.DesignJson, IsActive = t.IsActive };
        }
        else form.DesignJson = EmailTemplateDesigner.ToJson(CampaignAudiences.StarterDesign(form.AudienceType[0]));
        ViewBag.Form = JsonSerializer.Serialize(form, Json);
        ViewBag.Audiences = AudiencesJson();
        return View();
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> TemplateEdit([FromForm] TemplateForm m)
    {
        var type = Audience(m.AudienceType);
        var design = EmailTemplateDesigner.FromJson(m.DesignJson);
        if (design is null || string.IsNullOrWhiteSpace(EmailTemplateDesigner.Build(design))) return Json(new { success = false, message = "Write the message." });
        var unknown = EmailTemplateDesigner.UnknownFields(m.Subject + " " + EmailTemplateDesigner.Build(design), FieldsOnly(type));
        if (unknown.Count > 0)
            return Json(new { success = false, message = $"These fields are not filled for {CampaignAudiences.Name(type)}: {string.Join(", ", unknown.Select(u => "{{" + u + "}}"))}." });
        var (_, error) = await api.TemplateSaveAsync(new CampaignTemplate
        {
            TemplateId = m.TemplateId, CompanyId = CompanyId, UserId = User.GetUserId(), Name = m.Name ?? "", AudienceType = type.ToString(),
            Subject = m.Subject ?? "", DesignJson = EmailTemplateDesigner.ToJson(design), IsActive = m.IsActive
        });
        if (error is not null) return Json(new { success = false, message = error });
        TempData["SuccessMessage"] = $"Template \"{m.Name?.Trim()}\" saved.";
        return Json(new { success = true, url = Url.Action(nameof(Index)) + "#templates" });
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> TemplateDelete(int id)
    {
        await api.TemplateDeleteAsync(id, CompanyId);
        TempData["SuccessMessage"] = "Template deleted. Campaigns already sent with it keep their own copy of the message.";
        return Redirect(Url.Action(nameof(Index))! + "#templates");
    }

    [HttpGet]
    public async Task<IActionResult> TemplateGet(int id)
    {
        var t = await api.TemplateGetAsync(id, CompanyId);
        return t is null ? Json(new { success = false }) : Json(new { success = true, t.TemplateId, t.Name, t.AudienceType, t.Subject, t.DesignJson });
    }

    [HttpGet]
    public async Task<IActionResult> TemplateList(string audienceType) =>
        Json((await api.TemplateListAsync(CompanyId, Audience(audienceType).ToString())).Select(t => new { id = t.TemplateId, name = t.Name, subject = t.Subject }));

    // ── unsubscribe (patients; no sign-in) ────────────────────────────────────────────────────────────────────

    [HttpGet]
    [AllowAnonymous]
    [EMR.Shared.Security.PublicEndpoint]
    public IActionResult Unsubscribe(string id)
    {
        var t = ReadOptOut(id);
        ViewBag.Token = id;
        ViewBag.Email = t is null ? null : Mask(t.Value.Email);
        ViewBag.IsPhone = t?.Email.StartsWith("tel:") == true;
        ViewBag.Done = false;
        return View();
    }

    [HttpPost]
    [AllowAnonymous]
    [EMR.Shared.Security.PublicEndpoint]
    [ValidateAntiForgeryToken]
    [ActionName("Unsubscribe")]
    public async Task<IActionResult> UnsubscribeConfirm(string id)
    {
        var t = ReadOptOut(id);
        ViewBag.Token = id;
        ViewBag.Email = t is null ? null : Mask(t.Value.Email);
        var phone = t?.Email.StartsWith("tel:") == true;
        ViewBag.IsPhone = phone;
        if (t is not null)
        {
            if (phone) await api.OptOutAsync(t.Value.CompanyId, t.Value.CampaignId, null, t.Value.Email[4..]);
            else await api.OptOutAsync(t.Value.CompanyId, t.Value.CampaignId, t.Value.Email);
        }
        ViewBag.Done = t is not null;
        return View("Unsubscribe");
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────────────────────

    private static CampaignAudienceFilter ParseFilter(string? json)
    {
        CampaignAudienceFilter f;
        try { f = string.IsNullOrWhiteSpace(json) ? new() : JsonSerializer.Deserialize<CampaignAudienceFilter>(json, Json) ?? new(); }
        catch (JsonException) { f = new(); }
        if (f.Mode is not ("ALL" or "FILTER" or "PICK")) f.Mode = "ALL";
        return f;
    }

    private (int CompanyId, int CampaignId, string Email)? ReadOptOut(string? token)
    {
        if (string.IsNullOrWhiteSpace(token)) return null;
        try
        {
            var parts = dataProtection.CreateProtector(CampaignMail.OptOutPurpose).Unprotect(token).Split('|');
            return parts.Length == 3 && int.TryParse(parts[0], out var co) && int.TryParse(parts[1], out var c) ? (co, c, parts[2]) : null;
        }
        catch (System.Security.Cryptography.CryptographicException) { return null; }
    }

    private static string Mask(string email)
    {
        if (email.StartsWith("tel:"))
        {
            var d = email[4..];
            return d.Length <= 4 ? d : new string('*', Math.Min(6, d.Length - 3)) + d[^3..];
        }
        var at = email.IndexOf('@');
        return at <= 1 ? email : email[0] + new string('*', Math.Min(6, at - 1)) + email[at..];
    }
}
