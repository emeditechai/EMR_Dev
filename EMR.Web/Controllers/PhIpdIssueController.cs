using System.Text.Json;
using EMR.Shared.Security;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>
/// Pharmacy > Sales > IPD Issue (PHARMACY.IPDISSUE, SQLScripts/2475): dashboard of the medicine indents raised by the wards.
/// Per indent line the pharmacist issues batches (stock out, IP bill - the 2437 issue) and / or marks the rest not issued with
/// a reason; a line the ward did not receive can be taken back to stock. Controls: ISSUE, TAKE_BACK.
/// SQLScripts/2716: an open line may be changed to another medicine in stock, same generic first (ISSUE control); it is issued and
/// billed in its place, and the Nursing Station of the patient's ward is alerted (ward alert + bell).
/// Web -> EMR.Api api/ipd -> stored procedures.
/// </summary>
[Authorize]
public class PhIpdIssueController(IpdApiClient api, IActionPermissionGuard permissionGuard, IAuditLogService auditLogService,
    EMR.Web.Services.Notifications.INotificationService notifications, ILogger<PhIpdIssueController> logger) : Controller
{
    public const string Page = "PHARMACY.IPDISSUE";
    private IActionResult Fail(string message) => Json(new { success = false, error = message });

    private async Task<IActionResult> Read(Func<Task<object>> call)
    {
        try { return Json(new { success = true, data = await call() }); }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Fail("The EMR API is not reachable. Try again in a moment."); }
    }

    private async Task<IActionResult> Write(Func<Task<JsonElement>> call, string action, string description, int refId, Func<JsonElement, Task<int>>? after = null)
    {
        try
        {
            var row = await call();
            if (!row.B("Success")) return Fail(row.S("Error") is { Length: > 0 } e ? e : "The request could not be completed.");
            await auditLogService.LogActivityAsync(eventType: "Pharmacy IPD Issue", actionName: action, description: description + (row.S("IssueNo") is { Length: > 0 } n ? $" ({n})" : ""),
                userId: User.GetUserId(), branchId: User.GetCurrentBranchId(), moduleCode: "PHARMACY", referenceId: refId);
            if (after is null) return Json(new { success = true, data = row });
            return Json(new { success = true, data = row, alerted = await after(row) });
        }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Fail("The EMR API is not reachable. Nothing was saved; try again in a moment."); }
    }

    [HttpGet]
    public async Task<IActionResult> Index()
    {
        ViewData["CanIssue"] = await permissionGuard.AllowsAsync(HttpContext, Page, "ISSUE");
        ViewData["CanTakeBack"] = await permissionGuard.AllowsAsync(HttpContext, Page, "TAKE_BACK");
        return View("~/Views/PharmacyIpdIssue/Index.cshtml");
    }

    [HttpGet]
    public Task<IActionResult> Board(string? status, int? storeId, string? q, DateTime? from, DateTime? to) => Read(async () =>
    {
        var s = await api.SetsAsync("/ph-indent-board" + IpdApiClient.Q(("status", status), ("storeId", storeId), ("q", q),
            ("from", from?.ToString("yyyy-MM-dd")), ("to", to?.ToString("yyyy-MM-dd"))));
        return new { tiles = s.ElementAtOrDefault(0), rows = s.ElementAtOrDefault(1) };
    });

    [HttpGet]
    public Task<IActionResult> Detail(int id) => Read(async () =>
    {
        var s = await api.SetsAsync($"/ph-indents/{id}");
        var adm = s.First(0).I("AdmissionId");   // the patient's name opens the Medicines tab: link encrypted (CLAUDE.md)
        return new { header = s.ElementAtOrDefault(0), lines = s.ElementAtOrDefault(1), issues = s.ElementAtOrDefault(2), patientUrl = adm > 0 ? Url.IpdPatientUrl(adm, "indent") : null };
    });

    [HttpGet]
    public Task<IActionResult> Batches(int itemId, int? storeId) => Read(async () => await api.GetAsync($"/ph-batches/{itemId}" + IpdApiClient.Q(("storeId", storeId))));

    public sealed class IssueLine { public int IndentLineId { get; set; } public int BatchId { get; set; } public decimal Qty { get; set; } }
    public sealed class NotIssueLine { public int IndentLineId { get; set; } public string? Reason { get; set; } public string? Remarks { get; set; } }
    public sealed class ProcessBody { public List<IssueLine> Issue { get; set; } = []; public List<NotIssueLine> NotIssue { get; set; } = []; public int? StoreId { get; set; } public string? Remarks { get; set; } }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Process(int id, [FromBody] ProcessBody b)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, Page, "ISSUE")) return Fail(PermissionFilter.DeniedMessage);
        if (b.Issue.Count == 0 && b.NotIssue.Count == 0) return Fail("Enter a quantity to issue, or mark a line not issued.");
        // a substitute issued: the ward alert is saved with the issue; the bell goes to the nurses who see the patient
        return await Write(() => api.PostAsync($"/ph-indents/{id}/process", new
        {
            Issue = b.Issue.Count > 0 ? JsonSerializer.Serialize(b.Issue) : null,
            NotIssue = b.NotIssue.Count > 0 ? JsonSerializer.Serialize(b.NotIssue) : null,
            b.StoreId, b.Remarks
        }), "PharmacyIpdIssue", $"Indent {id}: {b.Issue.Count} batch line(s) issued, {b.NotIssue.Count} line(s) not issued", id,
            row => row.I("IssueId") is > 0 and var issueId ? NotifySubstituteAsync(issueId) : Task.FromResult(0));
    }

    /// <summary>The bell for a substitute issued (SQLScripts/2716): the users who may open IPD > Nursing Station and see this patient
    /// there (super admin / Administrator, the room's in-charge nurse), as the doctor's prescription alert does. Never undoes the issue.
    /// Returns 0 when no substitute was issued, else 1 + the number of users the bell went to (the ward alert itself is always there).</summary>
    private async Task<int> NotifySubstituteAsync(int issueId)
    {
        try
        {
            var s = await api.SetsAsync($"/ph-issues/{issueId}/subst-alert");
            var a = s.ElementAtOrDefault(0).Items().FirstOrDefault();
            if (!a.Has() || a.I("AlertId") <= 0) return 0;
            var me = User.GetUserId();
            var may = s.ElementAtOrDefault(2).Items().Select(r => r.I("UserId")).ToHashSet();
            var to = s.ElementAtOrDefault(1).Items().Select(r => r.I("UserId")).Where(u => u > 0 && u != me && may.Contains(u)).Distinct().ToList();
            var station = a.NI("NursingStationId");
            var link = station is > 0 ? Url.ActionEncrypted("Station", "IpdClinical", new { stationId = station }) : Url.Action("Station", "IpdClinical");
            await notifications.NotifyUsersAsync(to, "IPD_WARD", a.S("Severity") is { Length: > 0 } sev ? sev : "WARNING", a.S("Title"), a.S("Message"),
                link, "IPD", a.I("AlertId"), $"IPDWARD:{a.I("AlertId")}", User.GetCurrentBranchId(), me);
            return 1 + to.Count;
        }
        catch (Exception ex) when (ex is InvalidOperationException or HttpRequestException)
        {
            logger.LogWarning(ex, "Substitute alert bell of issue {IssueId} not sent (the ward alert is saved)", issueId);
            return 1;
        }
    }

    // ── change the medicine of an open line to another one in stock (same generic first), or back (SQLScripts/2716) ──
    [HttpGet]
    public Task<IActionResult> Substitutes(int lineId, string? q) => Read(async () =>
    {
        var s = await api.SetsAsync($"/ph-indent-lines/{lineId}/substitutes" + IpdApiClient.Q(("q", string.IsNullOrWhiteSpace(q) ? null : q.Trim())));
        return new { line = s.ElementAtOrDefault(0).Items(), options = s.ElementAtOrDefault(1).Items() };
    });

    public sealed class SubstituteBody { public int? SubItemId { get; set; } public string? Reason { get; set; } public string? Remarks { get; set; } }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Substitute(int lineId, [FromBody] SubstituteBody b)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, Page, "ISSUE")) return Fail(PermissionFilter.DeniedMessage);
        return await Write(() => api.PostAsync($"/ph-indent-lines/{lineId}/substitute", new { b.SubItemId, b.Reason, b.Remarks }),
            b.SubItemId is > 0 ? "PharmacyIpdSubstitute" : "PharmacyIpdSubstituteUndo",
            b.SubItemId is > 0 ? $"Indent line {lineId}: medicine changed to item {b.SubItemId}" + (string.IsNullOrWhiteSpace(b.Reason) ? "" : $" ({b.Reason})") : $"Indent line {lineId}: change undone", lineId);
    }

    public sealed class TakeBackBody { public string? Remarks { get; set; } }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> TakeBack(int lineId, [FromBody] TakeBackBody b)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, Page, "TAKE_BACK")) return Fail(PermissionFilter.DeniedMessage);
        return await Write(() => api.PostAsync($"/ph-issue-lines/{lineId}/take-back", b), "PharmacyIpdTakeBack", $"Issue line {lineId} taken back (not received by the ward)", lineId);
    }
}
