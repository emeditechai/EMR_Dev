using EMR.Web.ApiClients;
using EMR.Web.ApiClients.Models;
using EMR.Web.Data;
using EMR.Web.Extensions;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.AspNetCore.Mvc.Rendering;
using Microsoft.EntityFrameworkCore;

namespace EMR.Web.Controllers;

/// <summary>
/// Agent IP commission: the commission of the B2C bill's Com Agent (LabOrder.AgentCommID, a franchise), computed with
/// the rates of its IP for Agent, by the same rules as <see cref="DoctorIpCommissionController"/> (SQLScripts/2689).
/// Confidential: opens only while Doctor IP is unlocked with the company access code (one unlock for all Doctor IP
/// screens). Uses the Doctor IP Commission views with <see cref="DoctorIpCommissionIndexViewModel.IsAgent"/> set.
/// The Reports > LAB franchise commission pages in this controller (SQLScripts/2690) need only their page permission.
/// </summary>
[Authorize]
public class AgentIpCommissionController(
    IDoctorIpCommissionApiClient apiClient,
    IDoctorIpApiClient doctorIpApiClient,
    IReportApiClient reportApiClient,
    ApplicationDbContext dbContext,
    IAuditLogService auditLogService) : Controller
{
    private const string PageName = "Agent IP Commission";
    private const string IndexView = "~/Views/DoctorIpCommission/Index.cshtml";
    private const string DetailsView = "~/Views/DoctorIpCommission/Details.cshtml";

    // Must match DoctorIpController.UnlockKey: one unlock opens every Doctor IP screen.
    private string UnlockKey => $"DoctorIp.UnlockedUntil.{User.GetCompanyId()}.{User.GetUserId()}";

    private DateTime? UnlockedUntil()
    {
        var raw = HttpContext.Session.GetString(UnlockKey);
        return long.TryParse(raw, out var ticks) ? new DateTime(ticks, DateTimeKind.Utc) : null;
    }

    // Reports > LAB pages: governed by the normal page permission only, no access code (as the Doctor IP reports).
    private static readonly string[] OpenActions =
        [nameof(ReportBusiness), nameof(ReportStatement), nameof(ReportItemWise), nameof(ReportPending), nameof(ReportUnconfigured), nameof(GetReportData)];

    public override async Task OnActionExecutionAsync(ActionExecutingContext context, ActionExecutionDelegate next)
    {
        if (OpenActions.Contains(context.RouteData.Values["action"]?.ToString(), StringComparer.OrdinalIgnoreCase))
        {
            await next();
            return;
        }

        var until = UnlockedUntil();
        if (until == null || until.Value < DateTime.UtcNow)
        {
            HttpContext.Session.Remove(UnlockKey);
            context.Result = this.RedirectToActionEncrypted("Unlock", "DoctorIp",
                new { returnUrl = Request.Method == "GET" ? Request.Path + Request.QueryString : Url.Action(nameof(Index)) });
            return;
        }

        var minutes = HttpContext.Session.GetInt32(UnlockKey + ".Minutes") ?? 15;
        HttpContext.Session.SetString(UnlockKey, DateTime.UtcNow.AddMinutes(minutes).Ticks.ToString());
        await next();
    }

    /// <param name="agentId">Franchise (LabFranchiseMaster.Franchise_ID).</param>
    [HttpGet]
    public async Task<IActionResult> Index(int? agentId = null, DateTime? fromDate = null, DateTime? toDate = null, string tab = "pending", bool manual = false)
    {
        var branchId = User.GetCurrentBranchId();
        if (!branchId.HasValue)
        {
            TempData["ErrorMessage"] = "Select a branch to work with Agent IP commission.";
            return RedirectToAction("Index", "Home");
        }

        var from = (fromDate ?? new DateTime(DateTime.Today.Year, DateTime.Today.Month, 1)).Date;
        var to = (toDate ?? DateTime.Today).Date;
        if (to < from) (from, to) = (to, from);
        var companyId = User.GetCompanyId();

        try
        {
            var pending = await apiClient.GetPendingAsync(branchId.Value, agentId, from, to, companyId, agent: true);
            var computed = await apiClient.GetListAsync(branchId, agentId, from, to, companyId, agent: true);
            var setups = await doctorIpApiClient.GetListAsync(companyId, branchId, ipFor: "Agent");
            var until = UnlockedUntil();
            var (mode, runTime) = await RunSettingsAsync(branchId.Value);
            if (manual && mode == "Automatic")
                TempData["ErrorMessage"] = "Franchise commission is set to Automatic in Hospital Settings > LAB, so it cannot be run manually. Change Franchise Commission Run to Manual or Both to calculate from this screen.";

            return View(IndexView, new DoctorIpCommissionIndexViewModel
            {
                IsAgent = true,
                CommissionAfterDiscount = await dbContext.HospitalSettings.AsNoTracking()
                    .Where(x => x.BranchId == branchId.Value && x.IsActive).Select(x => x.AgentIpCommissionAfterDiscount).FirstOrDefaultAsync(),
                ComputeMode = mode,
                AutoRunTime = runTime,
                PendingItems = pending.ToList(),
                ComputedItems = computed.ToList(),
                SelectedDoctorId = agentId,
                FromDate = from,
                ToDate = to,
                ActiveTab = tab == "computed" ? "computed" : "pending",
                BranchName = (await dbContext.BranchMasters.FindAsync(branchId.Value))?.BranchName,
                UnlockMinutesLeft = until == null ? 0 : Math.Max(0, (int)Math.Ceiling((until.Value - DateTime.UtcNow).TotalMinutes)),
                DoctorOptions = setups.Where(s => s.Franchise_ID.HasValue)
                    .GroupBy(s => s.Franchise_ID!.Value).Select(g => g.First()).OrderBy(s => s.Franchise_Name)
                    .Select(s => new SelectListItem { Value = s.Franchise_ID!.Value.ToString(), Text = s.Franchise_Name, Selected = s.Franchise_ID == agentId })
                    .ToList()
            });
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = PageName;
            return View("ApiDown");
        }
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Calculate(int? agentId, DateTime fromDate, DateTime toDate)
    {
        var branchId = User.GetCurrentBranchId();
        if (!branchId.HasValue) return RedirectToAction(nameof(Index));
        if ((await RunSettingsAsync(branchId.Value)).Mode == "Automatic")
        {
            TempData["ErrorMessage"] = "Franchise commission is set to Automatic in Hospital Settings > LAB; it is computed by the scheduled job only.";
            return this.RedirectToActionEncrypted(nameof(Index), new { agentId });
        }
        if (fromDate == default || toDate == default || toDate.Date < fromDate.Date)
        {
            TempData["ErrorMessage"] = "Choose a valid From and To date before calculating.";
            return this.RedirectToActionEncrypted(nameof(Index), new { agentId });
        }
        var back = new { agentId, fromDate = fromDate.ToString("yyyy-MM-dd"), toDate = toDate.ToString("yyyy-MM-dd") };

        try
        {
            var results = (await apiClient.CalculateAsync(new DoctorIpCommissionCalculateRequestModel
            {
                Agent = true,
                BranchId = branchId.Value,
                DoctorId = agentId,
                FromDate = fromDate.Date,
                ToDate = toDate.Date,
                CompanyId = User.GetCompanyId(),
                UserId = User.GetUserId(),
                Source = "MANUAL"
            })).ToList();

            if (results.Count == 0)
            {
                TempData["ErrorMessage"] = "No pending lab order items found for the selected agent and period.";
                return this.RedirectToActionEncrypted(nameof(Index), back);
            }

            var items = results.Sum(r => r.Items_Computed);
            var total = results.Sum(r => r.Total_Commission);
            await auditLogService.LogAsync("Calculate Agent IP Commission", "Create",
                $"Computed Agent IP commission {fromDate:dd-MMM-yyyy} to {toDate:dd-MMM-yyyy}: {results.Count} agent(s), {items} item(s), total {EMR.Common.EmrCurrency.Number(total)}",
                User.GetUserId(), branchId.Value);

            TempData["SuccessMessage"] = $"Commission computed for {results.Count} agent(s): {items} test(s), total {EMR.Common.EmrCurrency.Format(total)}.";
            return this.RedirectToActionEncrypted(nameof(Index), new { agentId, back.fromDate, back.toDate, tab = "computed" });
        }
        catch (InvalidOperationException ex)
        {
            TempData["ErrorMessage"] = ex.Message;
            return this.RedirectToActionEncrypted(nameof(Index), back);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = PageName;
            return View("ApiDown");
        }
    }

    /// <summary>An agent's pending tests for the period, with the omitted ones flagged.</summary>
    [HttpGet]
    public async Task<IActionResult> PendingTests(int agentId, DateTime fromDate, DateTime toDate)
    {
        var branchId = User.GetCurrentBranchId();
        if (!branchId.HasValue) return Json(new { success = false, message = "Select a branch first." });
        if (fromDate == default || toDate == default || toDate.Date < fromDate.Date)
            return Json(new { success = false, message = "Choose a valid From and To date." });
        try
        {
            var tests = await apiClient.GetPendingTestsAsync(branchId.Value, agentId, fromDate.Date, toDate.Date, User.GetCompanyId(), agent: true);
            return Json(new { success = true, tests }, new System.Text.Json.JsonSerializerOptions { PropertyNamingPolicy = null });
        }
        catch (HttpRequestException)
        {
            return Json(new { success = false, message = "The API is not reachable. Try again." });
        }
    }

    /// <summary>Saves the test selection: omitted tests are left out of the manual and the scheduled run until included again.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> SaveOmitted(int agentId, DateTime fromDate, DateTime toDate, string? omitIds, string? includeIds, string? reason)
    {
        var branchId = User.GetCurrentBranchId();
        if (!branchId.HasValue) return Json(new { success = false, message = "Select a branch first." });
        if (fromDate == default || toDate == default || toDate.Date < fromDate.Date)
            return Json(new { success = false, message = "Choose a valid From and To date." });
        static List<int> Ids(string? csv) => (csv ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(s => int.TryParse(s, out var n) ? n : 0).Where(n => n > 0).Distinct().ToList();
        var omit = Ids(omitIds);
        var include = Ids(includeIds).Except(omit).ToList();
        if (omit.Count == 0 && include.Count == 0) return Json(new { success = true, omitted = 0, restored = 0 });
        if (reason is { Length: > 250 }) reason = reason[..250];

        try
        {
            var result = await apiClient.SetOmittedAsync(new DoctorIpCommissionOmitRequestModel
            {
                Agent = true,
                BranchId = branchId.Value,
                DoctorId = agentId,
                FromDate = fromDate.Date,
                ToDate = toDate.Date,
                CompanyId = User.GetCompanyId(),
                UserId = User.GetUserId(),
                OmitIds = omit,
                IncludeIds = include,
                Reason = reason
            });
            if (result.Omitted_Count > 0 || result.Restored_Count > 0)
                await auditLogService.LogAsync("Agent IP Commission Test Selection", "Update",
                    $"Agent #{agentId}, orders {fromDate:dd-MMM-yyyy} to {toDate:dd-MMM-yyyy}: {result.Omitted_Count} test(s) omitted, {result.Restored_Count} included again" +
                    (string.IsNullOrWhiteSpace(reason) ? "" : $" - {reason.Trim()}"), User.GetUserId(), branchId.Value);
            return Json(new { success = true, omitted = result.Omitted_Count, restored = result.Restored_Count });
        }
        catch (InvalidOperationException ex)
        {
            return Json(new { success = false, message = ex.Message });
        }
        catch (HttpRequestException)
        {
            return Json(new { success = false, message = "The API is not reachable. Try again." });
        }
    }

    /// <summary>Marks the commission of the selected bills of a run as paid (or not paid). Each bill is marked separately.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> MarkPaid(long id, string? orderIds, bool isPaid, DateTime? paidDate, string? reference, string? remarks)
    {
        var branchId = User.GetCurrentBranchId();
        if (!branchId.HasValue) return Json(new { success = false, message = "Select a branch first." });
        var ids = (orderIds ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(s => int.TryParse(s, out var n) ? n : 0).Where(n => n > 0).Distinct().ToList();
        if (ids.Count == 0) return Json(new { success = false, message = "Select at least one bill." });
        if (isPaid && paidDate == null) return Json(new { success = false, message = "Enter the date the commission was paid." });
        if (reference is { Length: > 100 }) reference = reference[..100];
        if (remarks is { Length: > 250 }) remarks = remarks[..250];

        try
        {
            var run = await apiClient.GetDetailAsync(id, agent: true);
            if (run == null || run.Header.Branch_ID != branchId.Value)
                return Json(new { success = false, message = "Commission record not found for this branch." });
            var result = await apiClient.SetPaidAsync(new DoctorIpCommissionSetPaidRequestModel
            {
                Agent = true,
                Commission_Hdr_ID = id, LabOrderIds = ids, IsPaid = isPaid, PaidDate = paidDate?.Date,
                Reference = reference, Remarks = remarks, UserId = User.GetUserId()
            });
            if (result.Updated_Bills > 0)
                await auditLogService.LogAsync("Agent IP Commission Payment", "Update",
                    $"Agent commission #{id} ({run.Header.Doctor_Name}): {result.Updated_Bills} bill(s), {EMR.Common.EmrCurrency.Number(result.Updated_Commission)} marked " +
                    (isPaid ? $"paid on {paidDate:dd-MMM-yyyy}" + (string.IsNullOrWhiteSpace(reference) ? "" : $", ref {reference.Trim()}") : "not paid"),
                    User.GetUserId(), branchId.Value);
            return Json(new { success = true, bills = result.Updated_Bills, amount = result.Updated_Commission });
        }
        catch (InvalidOperationException ex)
        {
            return Json(new { success = false, message = ex.Message });
        }
        catch (HttpRequestException)
        {
            return Json(new { success = false, message = "The API is not reachable. Try again." });
        }
    }

    [HttpGet]
    public async Task<IActionResult> Details(long id)
    {
        try
        {
            var item = await apiClient.GetDetailAsync(id, agent: true);
            var branchId = User.GetCurrentBranchId();
            if (item == null || (branchId.HasValue && item.Header.Branch_ID != branchId.Value))
            {
                TempData["ErrorMessage"] = "Commission record not found for this branch.";
                return this.RedirectToActionEncrypted(nameof(Index), new { tab = "computed" });
            }
            ViewData["IsAgent"] = true;
            return View(DetailsView, item);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = PageName;
            return View("ApiDown");
        }
    }

    /// <summary>Hospital Settings > LAB: the franchise commission run mode and time (separate from Doctor IP, SQLScripts/2690).</summary>
    private async Task<(string Mode, TimeSpan? RunTime)> RunSettingsAsync(int branchId)
    {
        var s = await dbContext.HospitalSettings.AsNoTracking()
            .Where(x => x.BranchId == branchId && x.IsActive)
            .Select(x => new { x.AgentIpComputeMode, x.AgentIpAutoRunTime })
            .FirstOrDefaultAsync();
        return (string.IsNullOrWhiteSpace(s?.AgentIpComputeMode) ? "Manual" : s!.AgentIpComputeMode, s?.AgentIpAutoRunTime);
    }

    // ── Reports > LAB > Franchise commission (Views/AgentIpCommission/Report*.cshtml on the shared LAB report shell) ──

    private static readonly Dictionary<string, string[]> ReportFilters = new(StringComparer.OrdinalIgnoreCase)
    {
        ["agentip-business"]     = ["agentId", "commissionStatus"],
        ["agentip-statement"]    = ["agentId", "itemType", "paidStatus"],
        ["agentip-itemwise"]     = ["agentId", "itemType"],
        ["agentip-pending"]      = ["agentId", "itemType", "frequency", "billPayment"],
        ["agentip-unconfigured"] = ["agentId", "reason"],
    };

    [HttpGet] public IActionResult ReportBusiness() => View();
    [HttpGet] public IActionResult ReportStatement() => View();
    [HttpGet] public IActionResult ReportItemWise() => View();
    [HttpGet] public IActionResult ReportPending() => View();
    [HttpGet] public IActionResult ReportUnconfigured() => View();

    [HttpGet]
    public async Task<IActionResult> GetReportData(string report, string fromDate, string toDate, string? search)
    {
        if (string.IsNullOrWhiteSpace(report) || !ReportFilters.TryGetValue(report, out var filters))
            return Json(new { success = false, message = "Unknown report." });
        var branchId = User.GetCurrentBranchId();
        if (!branchId.HasValue) return Json(new { success = false, message = "Select a branch first." });

        if (!DateTime.TryParse(fromDate, out var fDate)) fDate = DateTime.Today;
        if (!DateTime.TryParse(toDate, out var tDate)) tDate = DateTime.Today;
        if (tDate < fDate) (fDate, tDate) = (tDate, fDate);
        if ((tDate - fDate).TotalDays > 366)
            return Json(new { success = false, message = "Please select a date range of up to one year." });

        var query = new Dictionary<string, string?>
        {
            ["branchId"] = branchId.Value.ToString(),
            ["fromDate"] = fDate.ToString("yyyy-MM-dd"),
            ["toDate"] = tDate.ToString("yyyy-MM-dd"),
            ["search"] = search,
            ["userId"] = User.GetUserId().ToString(),
            ["isAdmin"] = "true",
            ["isSuperAdmin"] = User.IsSuperAdmin() ? "true" : "false"
        };
        foreach (var f in filters) query[f] = Request.Query[f].ToString();

        var result = await reportApiClient.RunLabReportRawAsync(report, query);
        if (!result.IsSuccess)
            return Json(new { success = false, message = result.ErrorMessage ?? "Unable to load the report." });
        return Content("{\"success\":true,\"scope\":\"ALL\",\"data\":" + result.Data + "}", "application/json");
    }
}
