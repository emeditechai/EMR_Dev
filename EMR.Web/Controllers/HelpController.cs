using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>
/// Utility > Help Center (SQLScripts/2300): the user guide of the whole application for every signed-in user -
/// modules with their setup order, step-by-step guides, FAQs, troubleshooting, help for every page (also from the ?
/// button in the top bar) and the Help Assistant. Data comes from EMR.Api api/help (usp_Help_* procedures).
/// </summary>
[Authorize]
[EMR.Shared.Security.PublicEndpoint]   // help is for everyone who is signed in, whatever their role
public class HelpController(IHelpApiClient api, EMR.Web.Services.IAskAiFeatures askAi,
    EMR.Shared.Security.IPermissionService permissions,
    Microsoft.Extensions.Options.IOptionsMonitor<EMR.Shared.Security.EmrAuthorizationOptions> authOptions) : Controller
{
    /// <summary>
    /// Ask AI data answers (SQLScripts/2321): what this user may be told, from the same page permissions as the screens -
    /// LAB bills (B2C Order List), OPD bills (Service Booking), samples / reports (Sample Collection) and patients
    /// (Patient Registration or B2C Booking). Asked in a branch: that branch only; a Super Admin without a branch: all.
    /// </summary>
    private async Task<(int? BranchId, List<string> Scopes)> DataScopeAsync()
    {
        var branchId = HttpContext.Session.GetInt32("SelectedBranchId") ?? User.GetCurrentBranchId();
        if (branchId is null && !User.IsSuperAdmin()) return (null, []);
        var opts = authOptions.CurrentValue;
        var subject = EMR.Shared.Security.PermissionSubjectReader.FromPrincipal(User);
        var set = subject is null ? null : await permissions.GetPermissionSetAsync(subject);
        bool Can(params string[] pages) => pages.Any(p => set is null ? !opts.IsEnforced(p) : !set.Blocks(opts, p, EMR.Shared.Security.PermissionControls.View));
        var scopes = new List<string>();
        if (Can("LAB.LABORDERBOOKING.B2CORDERLIST")) scopes.Add("LAB");
        if (Can("OPD.SERVICEBOOKING")) scopes.Add("OPD");
        if (Can("IPD.ADMISSIONLIST", "IPD.BILLS")) scopes.Add("IPD");                  // cancelled IPD bills / admissions (SQLScripts/2566)
        if (Can("PHARMACY.SALEBILLS", "PHARMACY.POS")) scopes.Add("PHARMACY");      // cancelled pharmacy sales
        if (Can("LAB.SAMPLECOLLECTION", "LAB.LABREPORTING")) scopes.Add("SAMPLES");
        if (Can("OPD.PATIENTREGISTRATION", "LAB.LABORDERBOOKING.B2CBOOKING")) scopes.Add("PATIENTS");
        return (branchId, scopes);
    }

    private int CompanyId => User.GetCompanyId();
    /// <summary>Hospital Settings > LAB > Enable Ask AI Features (SQLScripts/2302): the assistant on the help pages.</summary>
    private async Task SetAskAiAsync() => ViewBag.AskAi = await askAi.IsEnabledAsync(HttpContext);

    private bool IsAdmin => User.HasClaim("IsSuperAdmin", "true") || User.IsInRole("SuperAdmin") || User.IsInRole("Administrator");

    [HttpGet]
    public async Task<IActionResult> Index()
    {
        ViewBag.IsAdmin = IsAdmin;
        await SetAskAiAsync();
        return View(await api.HomeAsync(CompanyId));
    }

    [HttpGet]
    public async Task<IActionResult> Module(string id)
    {
        var m = await api.ModuleAsync(CompanyId, id ?? "");
        if (m is null) return RedirectToAction(nameof(Index));
        ViewBag.Modules = (await api.HomeAsync(CompanyId)).Modules;
        await SetAskAiAsync();
        return View(m);
    }

    [HttpGet]
    public async Task<IActionResult> Article(string id)
    {
        var a = await api.ArticleAsync(CompanyId, id ?? "");
        if (a is null) return RedirectToAction(nameof(Index));
        ViewBag.Modules = (await api.HomeAsync(CompanyId)).Modules;
        await SetAskAiAsync();
        return View(a);
    }

    /// <summary>Help for one page (by page code).</summary>
    [HttpGet]
    public async Task<IActionResult> Page(string id)
    {
        var p = await api.PageAsync(CompanyId, id, null, null);
        if (p is null) return RedirectToAction(nameof(Index));
        ViewBag.Modules = (await api.HomeAsync(CompanyId)).Modules;
        await SetAskAiAsync();
        return View(p);
    }

    /// <summary>Help for the screen the user is on (the Ask AI drawer), by its controller / action.</summary>
    [HttpGet]
    public async Task<IActionResult> ForScreen(string? screen, string? view) =>   // not "controller"/"action": those are route values
        await api.PageAsync(CompanyId, null, screen, view) is { } p ? Json(new { found = true, page = p }) : Json(new { found = false });

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Ask(string question, string? pageCode)
    {
        if (!await askAi.IsEnabledAsync(HttpContext))
            return Json(new { found = false, text = "Ask eMedi is switched off for this branch (Hospital Settings > LAB > Enable Ask AI Features)." });
        if (string.IsNullOrWhiteSpace(question)) return Json(new { found = false, text = "Type a question." });
        var (branchId, scopes) = await DataScopeAsync();
        var answer = await api.AskAsync(new HelpAskRequest
        {
            CompanyId = CompanyId, UserId = User.GetUserId(), Question = question.Trim(), PageCode = pageCode, BranchId = branchId, DataScopes = scopes
        });
        EncryptLinks(answer);
        return Json(answer);
    }

    /// <summary>The answer's links (EMR.Api builds them with plain queries: /IpdAdmission/Patient?id=9&amp;tab=billing) as
    /// encrypted ?q= links (CLAUDE.md); help.js opens them as they are.</summary>
    private void EncryptLinks(HelpAnswer? a)
    {
        if (a is null) return;
        a.OpenUrl = HttpContext.EncryptLink(a.OpenUrl);
        foreach (var l in a.Pages.Concat(a.Related)) l.Url = HttpContext.EncryptLink(l.Url);
        if (a.Data is null) return;
        foreach (var r in a.Data.Rows) r.Url = HttpContext.EncryptLink(r.Url);
        foreach (var x in a.Data.Actions) x.Url = HttpContext.EncryptLink(x.Url) ?? x.Url;
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Feedback(string? articleCode, string? pageCode, string? question, bool? helpful, string? comment,
                                              string? kind, string? intent, string? signal)
    {
        // a vote ("Did this answer your question?") or a related topic opened from an answer (signal CLICK): the assistant learns from both
        await api.FeedbackAsync(new HelpFeedbackRequest
        {
            CompanyId = CompanyId, UserId = User.GetUserId(), ArticleCode = articleCode, PageCode = string.IsNullOrWhiteSpace(pageCode) ? null : pageCode,
            Question = question, Helpful = signal == "CLICK" ? null : helpful ?? false, Comment = comment, Kind = kind, Intent = intent,
            Signal = signal == "CLICK" ? "CLICK" : null
        });
        return Json(new { saved = true });
    }

    /// <summary>For administrators: questions the assistant could not answer and topics marked not helpful.</summary>
    [HttpGet]
    public async Task<IActionResult> Insights()
    {
        if (!IsAdmin) return RedirectToAction(nameof(Index));
        ViewBag.Stats = await api.LearningStatsAsync(CompanyId);
        ViewBag.Gaps = await api.GapsAsync(CompanyId);
        return View(await api.FeedbackListAsync(CompanyId));
    }

    /// <summary>For administrators: teach the assistant the right topic for a question it answered wrongly or not at all.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Teach(string question, string targetCode, string? intent)
    {
        if (!IsAdmin) return Forbid();
        if (string.IsNullOrWhiteSpace(question) || string.IsNullOrWhiteSpace(targetCode)) return Json(new { saved = false, message = "Choose the right topic." });
        await api.TeachAsync(new HelpTeachRequest { CompanyId = CompanyId, UserId = User.GetUserId(), Question = question.Trim(), TargetCode = targetCode, Intent = intent });
        return Json(new { saved = true });
    }

    /// <summary>For administrators: make the assistant forget a learned answer.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Forget(int id)
    {
        if (!IsAdmin) return Forbid();
        await api.ForgetAsync(CompanyId, id, User.GetUserId());
        return Json(new { saved = true });
    }
}
