using System.Text.Json;
using EMR.Shared.Security;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

public sealed class LabModifyRefDoctorForm
{
    public int Id { get; set; }
    public int? RefDoctorId { get; set; }
    public string? Reason { get; set; }
}

/// <summary>
/// LAB > Modify Lab Bill (LAB.MODIFYBILL, SQLScripts/2608): changes to a LAB bill after billing. First: the referral doctor -
/// allowed only until the bill's Doctor IP commission is calculated (Doctor IP Commission); the procedure checks it again and
/// locks the bill's tests while it changes. Every change is logged with a reason. Web -> EMR.Api api/lab-modify-bill -> procedures.
/// Record links are encrypted (CLAUDE.md).
/// </summary>
[Authorize]
public class LabModifyBillController(LabModifyBillApiClient api, IActionPermissionGuard permissionGuard, IAuditLogService auditLogService,
    ILogger<LabModifyBillController> logger) : Controller
{
    public const string Page = "LAB.MODIFYBILL";

    private IActionResult Fail(string message) => Json(new { success = false, error = message });

    private async Task<IActionResult> Read(Func<Task<object>> call)
    {
        if (User.GetCurrentBranchId() is null) return Fail("Select a branch first.");
        try { return Json(new { success = true, data = await call() }); }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "Modify Lab Bill API unreachable"); return Fail("The EMR API is not reachable. Try again in a moment."); }
    }

    [HttpGet]
    public async Task<IActionResult> Index()
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        ViewBag.CanChangeDoctor = await permissionGuard.AllowsAsync(HttpContext, Page, "REFDOCTOR");
        try
        {
            var doctors = await api.GetAsync("/doctors");
            ViewBag.Doctors = doctors.Items().Select(d => new
            {
                id = d.I("DoctorId"),
                name = d.S("DoctorName"),
                dept = d.S("DepartmentNames")
            }).ToList();
        }
        catch (Exception ex) when (ex is InvalidOperationException or HttpRequestException)
        {
            logger.LogWarning(ex, "Referral doctors not loaded");
            ViewBag.Doctors = Array.Empty<object>();
            ViewBag.DoctorsError = ex is HttpRequestException ? "The EMR API is not reachable." : ex.Message;
        }
        return View();
    }

    /// <summary>Active LAB bills of the period; each row carries its encrypted Detail link.</summary>
    [HttpGet]
    public Task<IActionResult> Bills(DateTime? from, DateTime? to, string? search, int? refDoctorId, string? state) => Read(async () =>
    {
        if (from is null || to is null) throw new InvalidOperationException("Choose the from and to dates.");
        if (search is { Length: > 100 }) throw new InvalidOperationException("Search text can have at most 100 characters.");
        var rows = await api.GetAsync("/bills" + LabModifyBillApiClient.Q(("from", from), ("to", to), ("search", search?.Trim()),
            ("refDoctorId", refDoctorId), ("state", state)));
        var list = rows.Items().Select(r => (object)new { row = r, detailUrl = Url.ActionEncrypted("Detail", new { id = r.I("LabOrderId") }) }).ToList();
        return new { rows = list, capped = list.Count >= 500 };
    });

    /// <summary>One bill: the bill (with its commission state), its tests and its change history.</summary>
    [HttpGet]
    public Task<IActionResult> Detail(int id) => Read(async () =>
    {
        if (id <= 0) throw new InvalidOperationException("Choose a LAB bill.");
        var sets = await api.SetsAsync($"/bills/{id}");
        var bill = sets.First(0);
        if (!bill.Has()) throw new InvalidOperationException("The LAB bill was not found in this branch.");
        return new { bill, items = sets.ElementAtOrDefault(1).Items(), history = sets.ElementAtOrDefault(2).Items() };
    });

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> SaveRefDoctor([FromBody] LabModifyRefDoctorForm? form)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, Page, "REFDOCTOR")) return Fail(PermissionFilter.DeniedMessage);
        if (User.GetCurrentBranchId() is null) return Fail("Select a branch first.");
        if (form is null || form.Id <= 0) return Fail("Choose a LAB bill.");
        if (form.RefDoctorId is < 0) return Fail("Choose the referral doctor.");
        if (string.IsNullOrWhiteSpace(form.Reason)) return Fail("Enter the reason for changing the referral doctor.");
        if (form.Reason.Trim().Length > 300) return Fail("The reason can have at most 300 characters.");
        try
        {
            var row = await api.PostAsync($"/bills/{form.Id}/ref-doctor", new { RefDoctorId = form.RefDoctorId is > 0 ? form.RefDoctorId : null, Reason = form.Reason.Trim() });
            if (!row.B("Success")) return Fail(row.S("Error") is { Length: > 0 } e ? e : "The referral doctor could not be changed.");
            await auditLogService.LogActivityAsync(eventType: "LAB", actionName: "ModifyBillRefDoctor",
                description: $"LAB bill {row.S("BillNo")}: referral doctor changed from {row.S("OldDoctor")} to {row.S("NewDoctor")}. Reason: {form.Reason.Trim()}",
                userId: User.GetUserId(), branchId: User.GetCurrentBranchId(), moduleCode: "LAB", referenceId: form.Id);
            return Json(new { success = true, data = row });
        }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "Modify Lab Bill API unreachable"); return Fail("The EMR API is not reachable. Nothing was changed; try again in a moment."); }
    }
}
