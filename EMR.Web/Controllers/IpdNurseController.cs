using System.Text.Json;
using EMR.Shared.Security;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>
/// IPD > Nurse Assignment (SQLScripts/2661): assign nurses (users marked Nursing staff, or any staff) to one or many beds
/// for a date or a date range, for a shift or the whole day; end early, cancel, copy a day. Page IPD.NURSEASSIGN
/// (VIEW, ASSIGN, CANCEL). Web -> EMR.Api api/ipd/nurses -> procedures.
/// </summary>
[Authorize]
public class IpdNurseController(IpdApiClient api, IActionPermissionGuard permissionGuard, IAuditLogService auditLogService, ILogger<IpdNurseController> logger) : Controller
{
    public const string Page = "IPD.NURSEASSIGN";

    private Task<bool> Can(string control) => permissionGuard.AllowsAsync(HttpContext, Page, control);
    private IActionResult Fail(string message) => Json(new { success = false, error = message });

    private async Task<IActionResult> Read(Func<Task<object>> call)
    {
        try { return Json(new { success = true, data = await call() }); }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Fail("The EMR API is not reachable. Try again in a moment."); }
    }

    private async Task<IActionResult> Write(string control, string url, object body, string action, string description)
    {
        if (!await Can(control)) return Fail(PermissionFilter.DeniedMessage);
        try
        {
            var row = await api.PostAsync(url, body);
            if (!row.B("Success")) return Fail(row.S("Error") is { Length: > 0 } e ? e : "The request could not be completed.");
            await auditLogService.LogActivityAsync(eventType: "IPD Nurse", actionName: action, description: description, userId: User.GetUserId(),
                branchId: User.GetCurrentBranchId(), moduleCode: "IPD", referenceId: 0);
            return Json(new { success = true, data = row });
        }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Fail("The EMR API is not reachable. Nothing was saved; try again in a moment."); }
    }

    [HttpGet]
    public async Task<IActionResult> Index()
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        foreach (var c in new[] { "ASSIGN", "CANCEL" }) ViewData["Can" + c] = await Can(c);
        return View();
    }

    [HttpGet]
    public Task<IActionResult> Lookups() => Read(async () =>
    {
        var s = await api.SetsAsync("/nurses/lookups");
        return new { staff = s.ElementAtOrDefault(0), wards = s.ElementAtOrDefault(1), shifts = s.ElementAtOrDefault(2) };
    });

    [HttpGet]
    public Task<IActionResult> Board(DateTime? date, int? wardId, int? shiftId) => Read(async () =>
    {
        var s = await api.SetsAsync("/nurses/board" + IpdApiClient.Q(("date", (date ?? DateTime.Today).ToString("yyyy-MM-dd")), ("wardId", wardId), ("shiftId", shiftId)));
        return new { beds = s.ElementAtOrDefault(0), assignments = s.ElementAtOrDefault(1) };
    });

    [HttpGet]
    public Task<IActionResult> List(DateTime? fromDate, DateTime? toDate, int? nurseUserId, int? wardId, bool includeCancelled = false) => Read(async () =>
    {
        var s = await api.SetsAsync("/nurses/list" + IpdApiClient.Q(("fromDate", fromDate?.ToString("yyyy-MM-dd")), ("toDate", toDate?.ToString("yyyy-MM-dd")),
            ("nurseUserId", nurseUserId), ("wardId", wardId), ("includeCancelled", includeCancelled)));
        return new { rows = s.ElementAtOrDefault(0) };
    });

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Assign([FromBody] JsonElement b) =>
        Write("ASSIGN", "/nurses/assign", b, "IPD.NurseAssign", $"Nurse {b.S("nurseUserId")} assigned to beds {b.S("bedIds")} {b.S("fromDate")} to {b.S("toDate")}");

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> End([FromBody] JsonElement b) =>
        Write("ASSIGN", "/nurses/end", b, "IPD.NurseAssignEnd", $"Nurse assignment {b.S("assignmentId")} ended on {b.S("endDate")}");

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Copy([FromBody] JsonElement b) =>
        Write("ASSIGN", "/nurses/copy", b, "IPD.NurseAssignCopy", $"Nurse assignments of {b.S("sourceDate")} copied to {b.S("fromDate")} - {b.S("toDate")}");

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Cancel([FromBody] JsonElement b) =>
        Write("CANCEL", "/nurses/cancel", b, "IPD.NurseAssignCancel", $"Nurse assignment {b.S("assignmentId")} cancelled: {b.S("reason")}");
}
