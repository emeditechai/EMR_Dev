using EMR.Shared.Security;
using System.Text.Json;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>
/// IPD > Doctor Visit Charges, ward-wise (SQLScripts/2434, 2625): the IPD visit charge of each ward, for every doctor or one
/// doctor, every visit type or one (routine round, emergency, cross consultation, night) and every tariff category or one,
/// with effective dates. A visit is charged at the charge of the ward the patient's bed was in at the visit. Separate from
/// the OPD consulting fee; the Doctor Visits tab of the IPD Patient workspace charges from it. Page IPD.DOCTORFEE: VIEW, SAVE, DELETE.
/// </summary>
[Authorize]
public class IpdDoctorFeeController(IpdApiClient api, IAuditLogService auditLogService, ILogger<IpdDoctorFeeController> logger) : Controller
{
    private IActionResult Fail(string message) => Json(new { success = false, error = message });

    private async Task<IActionResult> Read(Func<Task<object>> call)
    {
        try { return Json(new { success = true, data = await call() }); }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Fail("The EMR API is not reachable. Try again in a moment."); }
    }

    private async Task<IActionResult> Write(Func<Task<JsonElement>> call, string action, string description)
    {
        try
        {
            var row = await call();
            if (!row.B("Success")) return Fail(row.S("Error") is { Length: > 0 } e ? e : "The request could not be completed.");
            await auditLogService.LogActivityAsync(eventType: "IPD Masters", actionName: action, description: description, userId: User.GetUserId(),
                branchId: User.GetCurrentBranchId(), moduleCode: "IPD", referenceId: row.I("FeeId"));
            return Json(new { success = true, data = row });
        }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Fail("The EMR API is not reachable. Nothing was saved; try again in a moment."); }
    }

    [HttpGet]
    public IActionResult Index()
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        return View();
    }

    [HttpGet]
    public Task<IActionResult> Lookups() => Read(async () =>
    {
        var s = await api.SetsAsync("/doctor-fees/lookups");
        return new { wards = s.ElementAtOrDefault(0), doctors = s.ElementAtOrDefault(1), tariffCategories = s.ElementAtOrDefault(2) };
    });

    [HttpGet]
    public Task<IActionResult> ListData(int? wardId, int? doctorId, string? search, bool includeInactive = false) => Read(async () =>
        await api.GetAsync("/doctor-fees" + IpdApiClient.Q(("wardId", wardId), ("doctorId", doctorId), ("search", search), ("includeInactive", includeInactive))));

    public sealed class FeeBody
    {
        public int? FeeId { get; set; }
        public int? WardId { get; set; }
        public int? DoctorId { get; set; }
        public string? VisitType { get; set; }
        public int? TariffCategoryId { get; set; }
        public decimal Rate { get; set; }
        public DateTime EffectiveFrom { get; set; }
        public DateTime? EffectiveTo { get; set; }
        public string? Remarks { get; set; }
    }

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Save([FromBody] FeeBody b) =>
        Write(() => api.PostAsync("/doctor-fees", b), "IPD.DoctorFeeSave",
            $"IPD visit charge {(b.FeeId is null ? "added" : "edited")}: ward {b.WardId}, doctor {(b.DoctorId is null ? "all" : b.DoctorId.ToString())}, {b.VisitType ?? "ALL"}, "
            + $"{EMR.Common.EmrCurrency.Symbol}{EMR.Common.EmrCurrency.Number(b.Rate)} from {b.EffectiveFrom:dd-MMM-yyyy}");

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Remove(int id) =>
        Write(() => api.PostAsync($"/doctor-fees/{id}/remove", new { }), "IPD.DoctorFeeRemove", $"IPD visit charge {id} removed");

    // ── Export (Services/ListExport): the list is filtered in the browser, so the page first asks ExportLink for the
    //    encrypted download address of the filters in use (CLAUDE.md: no plain query string in a page URL). ──
    [HttpGet, RequiresPermission("IPD.DOCTORFEE", PermissionControls.Export)]
    public IActionResult ExportLink(string? format, int? wardId, int? doctorId, string? search, bool includeInactive = false) =>
        Json(new { success = true, data = new { url = Url.ActionEncrypted(nameof(Export), new { format = ListExport.Format(format), wardId, doctorId, search, includeInactive }) } });

    [HttpGet, RequiresPermission("IPD.DOCTORFEE", PermissionControls.Export)]
    public async Task<IActionResult> Export(string? format, int? wardId, int? doctorId, string? search, bool includeInactive = false)
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        try
        {
            var rows = (await api.GetAsync("/doctor-fees" + IpdApiClient.Q(("wardId", wardId), ("doctorId", doctorId), ("search", search), ("includeInactive", includeInactive)))).Items();
            var cur = EMR.Common.EmrCurrency.Symbol;
            var sheet = new ExportSheet("Doctor Visit Charges", "IPD Doctor Visit Charges (ward-wise)", [
                new("Ward"), new("Doctor"), new("Visit Type"), new("Tariff Category"), new($"Charge / Visit ({cur})", ExportKind.Money),
                new("Effective From", ExportKind.Date), new("Effective To", ExportKind.Date), new("In Force Today"), new("Status"), new("Remarks"),
                new("Updated", ExportKind.DateTime), new("Updated By")])
                .AddRange(rows, r => [r.S("WardName"), r.Prop("DoctorId") is { ValueKind: not System.Text.Json.JsonValueKind.Null } ? r.S("DoctorName") : "All doctors",
                    r.S("VisitTypeName") is { Length: > 0 } vt ? vt : r.S("VisitType"), r.S("TariffCategoryName") is { Length: > 0 } tc ? tc : "All",
                    r.M("Rate"), r.D("EffectiveFrom"), r.D("EffectiveTo"), r.B("IsCurrent") ? "Yes" : "No", r.B("IsActive") ? "Active" : "Removed",
                    r.S("Remarks"), r.D("ModifiedAt"), r.S("ModifiedByName")]);
            // filter names from the page's own lists
            string? ward = null, doctor = null;
            if (wardId is not null || doctorId is not null)
            {
                var s = await api.SetsAsync("/doctor-fees/lookups");
                ward = wardId is null ? null : s.ElementAtOrDefault(0).Items().FirstOrDefault(w => w.I("Id") == wardId) is { ValueKind: System.Text.Json.JsonValueKind.Object } w ? w.S("Name") : $"#{wardId}";
                doctor = doctorId is null ? null : s.ElementAtOrDefault(1).Items().FirstOrDefault(d => d.I("Id") == doctorId) is { ValueKind: System.Text.Json.JsonValueKind.Object } d ? d.S("Name") : $"#{doctorId}";
            }
            string?[] filters = [ListExport.Filter("Ward", ward), ListExport.Filter("Doctor", doctor), ListExport.Filter("Find", search),
                includeInactive ? "Removed charges included" : null];
            await auditLogService.LogActivityAsync("IPD Masters", "IPD.DoctorFeeExport", $"IPD doctor visit charges exported ({ListExport.Format(format)}, {rows.Count} rows)",
                User.GetUserId(), User.GetCurrentBranchId(), "IPD");
            return ListExport.File(format, "IpdDoctorVisitCharges", User, filters, [sheet]);
        }
        catch (Exception ex) when (ex is InvalidOperationException or HttpRequestException)
        {
            logger.LogWarning(ex, "IPD doctor visit charge export failed");
            TempData["Error"] = "The list could not be exported: " + (ex is HttpRequestException ? "the EMR API is not reachable. Try again in a moment." : ex.Message);
            return RedirectToAction(nameof(Index));
        }
    }
}
