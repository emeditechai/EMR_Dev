using System.Text.Json;
using EMR.Shared.Security;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>
/// TPA cashless plan phases 2-9 in a simple form (SQLScripts/2693-2696):
///   IPD > Insurance Desk (IPD.TPADESK) - status tiles, worklist (overdue first), step bar and timeline, the TPA case page
///         (intimation, policy check, consent, codes, investigation, notes / handover / visits / counselling / grievance,
///         convert to cash). Control CASE writes; ALL_BRANCHES lets the central claims team see every branch.
///   IPD > TPA Bulk Settlement (IPD.TPASETTLE) - one UTR for many claims of one payer (control SETTLE).
///   IPD > TPA MIS (IPD.TPAMIS) - turnaround, deductions by reason, pending lists, receivable.
/// Clocks and checks come from Hospital Settings > IPD > TPA / insurance (the TPA master's own hours / days win).
/// Web -> EMR.Api api/ipd/tpa-desk -> procedures.
/// </summary>
[Authorize]
public class IpdTpaDeskController(IpdApiClient api, IActionPermissionGuard permissionGuard, IAuditLogService auditLogService,
    IWebHostEnvironment env, ILogger<IpdTpaDeskController> logger) : Controller
{
    public const string DeskPage = "IPD.TPADESK", SettlePage = "IPD.TPASETTLE", MisPage = "IPD.TPAMIS";

    private IActionResult Fail(string message) => Json(new { success = false, error = message });
    private Task<bool> Can(string page, string control) => permissionGuard.AllowsAsync(HttpContext, page, control);

    private async Task<IActionResult> Read(Func<Task<object>> call)
    {
        try { return Json(new { success = true, data = await call() }); }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Fail("The EMR API is not reachable. Try again in a moment."); }
    }

    private async Task<IActionResult> Write(Func<Task<JsonElement>> call, string action, string description, int refId)
    {
        try
        {
            var row = await call();
            if (!row.B("Success")) return Fail(row.S("Error") is { Length: > 0 } e ? e : "The request could not be completed.");
            await auditLogService.LogActivityAsync(eventType: "IPD TPA", actionName: action, description: description,
                userId: User.GetUserId(), branchId: User.GetCurrentBranchId(), moduleCode: "IPD", referenceId: refId);
            return Json(new { success = true, data = row });
        }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Fail("The EMR API is not reachable. Nothing was saved; try again in a moment."); }
    }

    private static Dictionary<string, object?> Body(JsonElement body)
    {
        var d = new Dictionary<string, object?>(StringComparer.OrdinalIgnoreCase);
        if (body.ValueKind == JsonValueKind.Object)
            foreach (var p in body.EnumerateObject())
                if (!p.Name.StartsWith("can", StringComparison.OrdinalIgnoreCase)) d[p.Name] = p.Value;
        return d;
    }

    private string CaseUrl(int admissionId) => Url.ActionEncrypted("Case", "IpdTpaDesk", new { id = admissionId });
    private string PatientUrl(int admissionId) => Url.ActionEncrypted("Patient", "IpdAdmission", new { id = admissionId, tab = "insurance" });

    // ── IPD > Insurance Desk ─────────────────────────────────────────────────────────────────────────────────────
    [HttpGet]
    public async Task<IActionResult> Index()
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        ViewData["CanAll"] = await Can(DeskPage, "ALL_BRANCHES");
        return View();
    }

    [HttpGet]
    public Task<IActionResult> DeskData(bool allBranches, string? status, int? insuranceTpaId, bool overdueOnly, int? wardId, string? search) => Read(async () =>
    {
        if (allBranches && !await Can(DeskPage, "ALL_BRANCHES")) allBranches = false;
        var q = new List<string> { "allBranches=" + allBranches.ToString().ToLowerInvariant(), "overdueOnly=" + overdueOnly.ToString().ToLowerInvariant() };
        if (!string.IsNullOrWhiteSpace(status)) q.Add("status=" + Uri.EscapeDataString(status));
        if (insuranceTpaId is > 0) q.Add("insuranceTpaId=" + insuranceTpaId);
        if (wardId is > 0) q.Add("wardId=" + wardId);
        if (!string.IsNullOrWhiteSpace(search)) q.Add("search=" + Uri.EscapeDataString(search.Trim()));
        var sets = await api.SetsAsync("/tpa-desk?" + string.Join("&", q));
        var rows = sets.ElementAtOrDefault(0).Items();
        var lookups = await api.SetsAsync("/insurance/lookups");
        return new
        {
            rows, counts = sets.ElementAtOrDefault(1).Items(), totals = sets.First(2), tpas = lookups.ElementAtOrDefault(0).Items(),
            links = rows.Select(r => r.I("AdmissionId")).Distinct().ToDictionary(id => id.ToString(), id => new { c = CaseUrl(id), p = PatientUrl(id) })
        };
    });

    [HttpGet]
    public async Task<IActionResult> Case(int id)
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        if (id <= 0) return RedirectToAction(nameof(Index));
        ViewData["AdmissionId"] = id;
        ViewData["CanCase"] = await Can(DeskPage, "CASE");
        ViewData["PatientUrl"] = PatientUrl(id);
        ViewData["PrintUrls"] = new[] { "PREAUTH", "INTERIM", "CLAIM", "ESTIMATE" }.ToDictionary(k => k, k => Url.ActionEncrypted("Print", "IpdTpaDesk", new { id, kind = k }));
        ViewData["ClaimsUrl"] = Url.Action("Index", "IpdClaims");
        return View();
    }

    [HttpGet]
    public Task<IActionResult> CaseData(int id) => Read(async () =>
    {
        var sets = await api.SetsAsync($"/tpa-desk/cases/{id}");
        return new
        {
            head = sets.First(0), timeline = sets.ElementAtOrDefault(1).Items(), flags = sets.ElementAtOrDefault(2).Items(), claims = sets.ElementAtOrDefault(3).Items()
        };
    });

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> CaseSave(int id, [FromBody] JsonElement body)
    {
        if (!await Can(DeskPage, "CASE")) return Fail(PermissionFilter.DeniedMessage);
        var section = body.ValueKind == JsonValueKind.Object && body.TryGetProperty("section", out var s) ? s.GetString() : null;
        return await Write(() => api.PostAsync($"/tpa-desk/cases/{id}/save", Body(body)), "IPD.TpaCase", $"Admission {id}: TPA case {section}", id);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> LogAdd(int id, [FromBody] JsonElement body)
    {
        if (!await Can(DeskPage, "CASE")) return Fail(PermissionFilter.DeniedMessage);
        return await Write(() => api.PostAsync($"/tpa-desk/cases/{id}/log", Body(body)), "IPD.TpaCaseLog", $"Admission {id}: TPA case entry", id);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> ConvertToCash(int id, [FromBody] JsonElement body)
    {
        if (!await Can(DeskPage, "CASE")) return Fail(PermissionFilter.DeniedMessage);
        return await Write(() => api.PostAsync($"/tpa-desk/cases/{id}/convert-cash", Body(body)), "IPD.TpaConvertCash", $"Admission {id}: insurance converted to cash", id);
    }

    // ── 2697: optional parts ─────────────────────────────────────────────────────────────────────────────────────
    [HttpGet]
    public Task<IActionResult> ExtrasData(int id) => Read(async () =>
    {
        var sets = await api.SetsAsync($"/tpa-desk/cases/{id}/extras");
        return new
        {
            options = sets.First(0), nonPayable = sets.ElementAtOrDefault(1).Items(), heads = sets.ElementAtOrDefault(2).Items(),
            implants = sets.ElementAtOrDefault(3).Items(), room = sets.First(4)
        };
    });

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> HeadsSave(int id, [FromBody] JsonElement body)
    {
        if (!await Can(DeskPage, "CASE")) return Fail(PermissionFilter.DeniedMessage);
        var heads = body.ValueKind == JsonValueKind.Object && body.TryGetProperty("heads", out var h) ? h.GetRawText() : "[]";
        return await Write(() => api.PostAsync($"/tpa-desk/cases/{id}/heads", new { Heads = heads }), "IPD.TpaHeads", $"Admission {id}: approved per head", id);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> ImplantSave(int id, [FromBody] JsonElement body)
    {
        if (!await Can(DeskPage, "CASE")) return Fail(PermissionFilter.DeniedMessage);
        return await Write(() => api.PostAsync($"/tpa-desk/cases/{id}/implant", Body(body)), "IPD.TpaImplant", $"Admission {id}: implant register", id);
    }

    // ── 2698: more optional parts ────────────────────────────────────────────────────────────────────────────────
    /// <summary>Claims (payer no., reopen, second payer), doctor fee adjustments, doctors, day-care cycles, second payer.</summary>
    [HttpGet]
    public Task<IActionResult> MoreData(int id) => Read(async () =>
    {
        var sets = await api.SetsAsync($"/tpa-desk/cases/{id}/more");
        var claims = sets.ElementAtOrDefault(0).Items().Select(c => new
        {
            row = c,
            pdf = Url.ActionEncrypted("ClaimPdf", "IpdTpaDesk", new { id = c.I("ClaimId") })   // JS cannot encrypt
        }).ToList();
        return new
        {
            claims, adjust = sets.ElementAtOrDefault(1).Items(), doctors = sets.ElementAtOrDefault(2).Items(), cycles = sets.ElementAtOrDefault(3).Items(),
            second = sets.First(4), canSettle = await Can(SettlePage, "SETTLE")
        };
    });

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> DoctorAdjustSave(int id, [FromBody] JsonElement body)
    {
        if (!await Can(DeskPage, "CASE")) return Fail(PermissionFilter.DeniedMessage);
        return await Write(() => api.PostAsync($"/tpa-desk/cases/{id}/doctor-adjust", Body(body)), "IPD.TpaDoctorAdjust", $"Admission {id}: doctor fee adjustment", id);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> CycleSave(int id, [FromBody] JsonElement body)
    {
        if (!await Can(DeskPage, "CASE")) return Fail(PermissionFilter.DeniedMessage);
        return await Write(() => api.PostAsync($"/tpa-desk/cases/{id}/cycle", Body(body)), "IPD.TpaCycle", $"Admission {id}: day-care cycle", id);
    }

    /// <summary>Reopen a claim: part of the written-off amount owed by the TPA again (accounts: Dr TPA, Cr write-off).</summary>
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> ClaimReopen(int claimId, [FromBody] JsonElement body)
    {
        if (!await Can(SettlePage, "SETTLE")) return Fail(PermissionFilter.DeniedMessage);
        return await Write(() => api.PostAsync($"/tpa-desk/claims/{claimId}/reopen", Body(body)), "IPD.TpaClaimReopen", $"Claim {claimId}: reopened", claimId);
    }

    /// <summary>Second payer's claim for what the first payer moved to the patient (accounts: Dr TPA 2, Cr patient receivable).</summary>
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> SecondaryClaim(int claimId, [FromBody] JsonElement body)
    {
        if (!await Can(SettlePage, "SETTLE")) return Fail(PermissionFilter.DeniedMessage);
        return await Write(() => api.PostAsync($"/tpa-desk/claims/{claimId}/secondary", Body(body)), "IPD.TpaSecondaryClaim", $"Claim {claimId}: second payer's claim", claimId);
    }

    /// <summary>One-click claim file PDF (option TpaClaimPdf): cover + the uploaded documents.</summary>
    [HttpGet]
    public async Task<IActionResult> ClaimPdf(int id)
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        try
        {
            var options = await api.GetAsync("/tpa-desk/options");
            if (!options.B("ClaimPdf")) return Content("The claim file PDF is switched off (Hospital Settings > IPD > TPA).");
            var sets = await api.SetsAsync($"/tpa-desk/claims/{id}/file");
            var head = sets.First(0);
            if (head.ValueKind != JsonValueKind.Object) return NotFound();
            var bytes = TpaClaimFilePdf.Build(env, head, sets.ElementAtOrDefault(1).Items().ToList(), sets.ElementAtOrDefault(2).Items().ToList());
            var name = "Claim-" + string.Concat((head.S("ClaimNo") ?? id.ToString()).Select(ch => char.IsLetterOrDigit(ch) ? ch : '-')) + ".pdf";
            return File(bytes, "application/pdf", name);
        }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Content("The EMR API is not reachable. Try again in a moment."); }
    }

    /// <summary>Prints of a case (option TpaPrints): kind PREAUTH (Part A style), INTERIM, CLAIM (Part B style), ESTIMATE.</summary>
    [HttpGet]
    public async Task<IActionResult> Print(int id, string? kind)
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        var sets = await api.SetsAsync($"/tpa-desk/cases/{id}");
        var extras = await api.SetsAsync($"/tpa-desk/cases/{id}/extras");
        if (!extras.First(0).B("Prints")) return Content("TPA prints are switched off (Hospital Settings > IPD > TPA).");
        ViewData["Kind"] = kind is "INTERIM" or "CLAIM" or "ESTIMATE" ? kind : "PREAUTH";
        ViewData["Head"] = sets.First(0);
        ViewData["Claims"] = sets.ElementAtOrDefault(3).Items();
        ViewData["Heads"] = extras.ElementAtOrDefault(2).Items();
        ViewData["NonPayable"] = extras.ElementAtOrDefault(1).Items();
        ViewData["Implants"] = extras.ElementAtOrDefault(3).Items();
        ViewData["Room"] = extras.First(4);
        return View();
    }

    // ── IPD > TPA Bulk Settlement ────────────────────────────────────────────────────────────────────────────────
    [HttpGet]
    public async Task<IActionResult> BulkSettle()
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        ViewData["CanSettle"] = await Can(SettlePage, "SETTLE");
        return View();
    }

    /// <summary>Claims of a payer that wait for money (submitted, query, part settled) and the payment modes.</summary>
    [HttpGet]
    public Task<IActionResult> BulkData(int? insuranceTpaId) => Read(async () =>
    {
        var lookups = await api.SetsAsync("/insurance/lookups");
        var rows = new List<JsonElement>();
        if (insuranceTpaId is > 0)
            rows = (await api.SetsAsync($"/claims?status=ACTIVE&insuranceTpaId={insuranceTpaId}&fromDate={DateTime.Today.AddYears(-2):yyyy-MM-dd}&toDate={DateTime.Today:yyyy-MM-dd}"))
                .ElementAtOrDefault(0).Items().Where(r => r.S("Status") is "SUBMITTED" or "QUERY" or "PART_SETTLED").ToList();
        var options = await api.GetAsync("/tpa-desk/options");
        return new { rows, tpas = lookups.ElementAtOrDefault(0).Items(), modes = lookups.ElementAtOrDefault(1).Items(), remittanceUpload = options.B("RemittanceUpload") };
    });

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> BulkSave([FromBody] JsonElement body)
    {
        if (!await Can(SettlePage, "SETTLE")) return Fail(PermissionFilter.DeniedMessage);
        var d = Body(body);
        if (d.TryGetValue("lines", out var lines) && lines is JsonElement le && le.ValueKind == JsonValueKind.Array) d["lines"] = le.GetRawText();
        return await Write(() => api.PostAsync("/tpa-desk/bulk-settle", d), "IPD.TpaBulkSettle", "TPA bulk settlement (one UTR, many claims)", 0);
    }

    // ── IPD > TPA MIS ────────────────────────────────────────────────────────────────────────────────────────────
    [HttpGet]
    public async Task<IActionResult> Mis()
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        ViewData["CanAll"] = await Can(MisPage, "ALL_BRANCHES");
        return View();
    }

    [HttpGet]
    public Task<IActionResult> MisData(DateTime? fromDate, DateTime? toDate, bool allBranches) => Read(async () =>
    {
        if (allBranches && !await Can(MisPage, "ALL_BRANCHES")) allBranches = false;
        var from = (fromDate ?? new DateTime(DateTime.Today.Year, DateTime.Today.Month, 1)).ToString("yyyy-MM-dd");
        var to = (toDate ?? DateTime.Today).ToString("yyyy-MM-dd");
        var sets = await api.SetsAsync($"/tpa-desk/mis?fromDate={from}&toDate={to}&allBranches={allBranches.ToString().ToLowerInvariant()}");
        return new
        {
            tat = sets.ElementAtOrDefault(0).Items(), deductions = sets.ElementAtOrDefault(1).Items(), pending = sets.ElementAtOrDefault(2).Items(),
            receivable = sets.ElementAtOrDefault(3).Items(), unbilled = sets.ElementAtOrDefault(4).Items()
        };
    });
}
