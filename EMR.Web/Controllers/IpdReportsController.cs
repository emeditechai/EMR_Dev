using System.Text.Json;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Services;
using EMR.Web.Services.Reports;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>
/// Reports > IPD (SQLScripts/2586-2587), read through EMR.Api (api/ipd/reports -> usp_IpdRpt_*), in the Reports > Pharmacy pattern: one
/// page per report (REPORTS.IPD.*: VIEW = page and data, EXPORT = Excel / PDF), all drawn by Views/IpdReports/Report.cshtml from
/// <see cref="IpdReportDefs"/>, exported by <see cref="PharmacyReportExport"/>. The Super Admin may pick any branch or all branches;
/// everyone else sees their branch. Row links (IP no., bill, document) are built here, encrypted (CLAUDE.md).
/// </summary>
[Authorize]
public class IpdReportsController(IpdApiClient api, IAuditLogService audit, ILogger<IpdReportsController> logger) : Controller
{
    private int CurrentBranchId => User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;

    /// <summary>Filter values of a report run (query string of the data / export call).</summary>
    public sealed class IpdRptQuery
    {
        public DateTime? From { get; set; }
        public DateTime? To { get; set; }
        public int? Branch { get; set; }        // Super Admin only; 0 = all branches
        public int Page { get; set; } = 1;
        public int PageSize { get; set; } = 50;
        public int? User { get; set; }
        public string? Mode { get; set; }
        public string? Payer { get; set; }
        public int? Department { get; set; }
        public int? Doctor { get; set; }
        public string? Head { get; set; }
        public string? Search { get; set; }
        public string? Option { get; set; }
        public int? Ward { get; set; }
        public int? Referrer { get; set; }
    }

    // ── A. Admissions & Census (A1-A12): page, data, export ─────────────────────────────────────────────────
    [HttpGet] public Task<IActionResult> AdmissionRegister() => PageOf();
    [HttpGet] public Task<IActionResult> AdmissionRegisterData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> AdmissionRegisterExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> DischargeRegister() => PageOf();
    [HttpGet] public Task<IActionResult> DischargeRegisterData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> DischargeRegisterExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> DailyCensus() => PageOf();
    [HttpGet] public Task<IActionResult> DailyCensusData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> DailyCensusExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> BedOccupancy() => PageOf();
    [HttpGet] public Task<IActionResult> BedOccupancyData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> BedOccupancyExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> CurrentInpatients() => PageOf();
    [HttpGet] public Task<IActionResult> CurrentInpatientsData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> CurrentInpatientsExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> TransferRegister() => PageOf();
    [HttpGet] public Task<IActionResult> TransferRegisterData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> TransferRegisterExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> ReadmissionRegister() => PageOf();
    [HttpGet] public Task<IActionResult> ReadmissionRegisterData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> ReadmissionRegisterExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> LamaRegister() => PageOf();
    [HttpGet] public Task<IActionResult> LamaRegisterData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> LamaRegisterExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> MlcRegister() => PageOf();
    [HttpGet] public Task<IActionResult> MlcRegisterData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> MlcRegisterExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> DeathRegister() => PageOf();
    [HttpGet] public Task<IActionResult> DeathRegisterData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> DeathRegisterExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> ReferralRegister() => PageOf();
    [HttpGet] public Task<IActionResult> ReferralRegisterData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> ReferralRegisterExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> DepartmentStats() => PageOf();
    [HttpGet] public Task<IActionResult> DepartmentStatsData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> DepartmentStatsExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);

    // ── B. Billing & Collection (B1-B16): page, data, export ──────────────────────────────────────────────────
    [HttpGet] public Task<IActionResult> CollectionRegister() => PageOf();
    [HttpGet] public Task<IActionResult> CollectionRegisterData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> CollectionRegisterExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> CollectionSummary() => PageOf();
    [HttpGet] public Task<IActionResult> CollectionSummaryData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> CollectionSummaryExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> AdvanceRegister() => PageOf();
    [HttpGet] public Task<IActionResult> AdvanceRegisterData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> AdvanceRegisterExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> RefundRegister() => PageOf();
    [HttpGet] public Task<IActionResult> RefundRegisterData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> RefundRegisterExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> BillingRegister() => PageOf();
    [HttpGet] public Task<IActionResult> BillingRegisterData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> BillingRegisterExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> DiscountRegister() => PageOf();
    [HttpGet] public Task<IActionResult> DiscountRegisterData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> DiscountRegisterExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> BillCancellations() => PageOf();
    [HttpGet] public Task<IActionResult> BillCancellationsData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> BillCancellationsExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> ChargeCancellations() => PageOf();
    [HttpGet] public Task<IActionResult> ChargeCancellationsData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> ChargeCancellationsExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> BillAdjustments() => PageOf();
    [HttpGet] public Task<IActionResult> BillAdjustmentsData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> BillAdjustmentsExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> OutstandingDues() => PageOf();
    [HttpGet] public Task<IActionResult> OutstandingDuesData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> OutstandingDuesExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> CreditDischarges() => PageOf();
    [HttpGet] public Task<IActionResult> CreditDischargesData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> CreditDischargesExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> HeadRevenue() => PageOf();
    [HttpGet] public Task<IActionResult> HeadRevenueData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> HeadRevenueExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> ItemRevenue() => PageOf();
    [HttpGet] public Task<IActionResult> ItemRevenueData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> ItemRevenueExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> PackageUtilisation() => PageOf();
    [HttpGet] public Task<IActionResult> PackageUtilisationData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> PackageUtilisationExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> RunningBills() => PageOf();
    [HttpGet] public Task<IActionResult> RunningBillsData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> RunningBillsExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);
    [HttpGet] public Task<IActionResult> GstSummary() => PageOf();
    [HttpGet] public Task<IActionResult> GstSummaryData([FromQuery] IpdRptQuery q) => DataOf(q);
    [HttpGet] public Task<IActionResult> GstSummaryExport(string format, [FromQuery] IpdRptQuery q) => ExportOf(format, q);

    // ── shared ──────────────────────────────────────────────────────────────────────────────────────────────
    private PhRptDef Def()
    {
        var action = (string)RouteData.Values["action"]!;
        foreach (var suffix in new[] { "Data", "Export" })
            if (action.EndsWith(suffix, StringComparison.Ordinal) && IpdReportDefs.ByAction(action[..^suffix.Length]) is { } d) return d;
        return IpdReportDefs.ByAction(action)!;
    }

    private async Task<IActionResult> PageOf()
    {
        var def = Def();
        ViewBag.Lists = await ListsAsync(User.IsSuperAdmin() ? null : CurrentBranchId);
        ViewBag.IsSuperAdmin = User.IsSuperAdmin();
        ViewBag.CurrentBranchId = CurrentBranchId;
        return View("~/Views/IpdReports/Report.cshtml", def);
    }

    private async Task<IActionResult> DataOf(IpdRptQuery q)
    {
        var def = Def();
        if (Validate(def, q) is { } err) return Json(new { success = false, message = err });
        try
        {
            var r = await RunAsync(def, q, Math.Clamp(q.PageSize, 10, 200));
            // page links per row, encrypted (CLAUDE.md): "_lnk_<Field>" next to the column's value
            foreach (var col in def.Cols.Where(c => c.Link != null))
            {
                var (controller, action, idField) = SplitLink(col.Link!);
                foreach (var row in r.Rows)
                    if (row.TryGetValue(idField, out var id) && id is int n && n > 0)
                        row["_lnk_" + col.Field] = Url.ActionEncrypted(action, controller, new { id = n });
            }
            return Json(new { success = true, tiles = r.Tiles, rows = r.Rows, totals = r.Totals, totalRows = r.TotalRows });
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "IPD report {Report} failed", def.Code);
            return Json(new { success = false, message = "The report could not be loaded: " + ex.Message });
        }
    }

    private async Task<IActionResult> ExportOf(string format, IpdRptQuery q)
    {
        var def = Def();
        var pdf = string.Equals(format, "pdf", StringComparison.OrdinalIgnoreCase);
        if (!pdf && !string.Equals(format, "excel", StringComparison.OrdinalIgnoreCase)) return BadRequest("Choose Excel or PDF.");
        if (Validate(def, q) is { } err) return BadRequest(err);
        PhRptResult r;
        try { r = await RunAsync(def, q, 0); }
        catch (Exception ex)
        {
            logger.LogError(ex, "IPD report export {Report} failed", def.Code);
            return StatusCode(StatusCodes.Status502BadGateway, "The report could not be exported: " + ex.Message);
        }
        var (from, to) = Dates(def, q);
        var lists = await ListsAsync(null);
        var branch = BranchOf(q);
        var branchLabel = branch == null ? "All branches"
            : branch == CurrentBranchId ? User.FindFirst("BranchName")?.Value ?? Name(lists, "branch", branch) : Name(lists, "branch", branch);
        var info = new PhRptExportInfo(branchLabel, from, to, FilterText(def, q, lists), User.GetDisplayName(), DateTime.Now);
        var name = $"IPD_{def.Code}_{def.Action}_{(def.DateMode == "none" ? DateTime.Today.ToString("yyyy-MM-dd") : $"{from:yyyy-MM-dd}_to_{to:yyyy-MM-dd}")}";
        try { await audit.LogAsync("REPORT_EXPORT", $"IpdReports.{def.Action}", $"{def.Code} {def.Title} exported as {(pdf ? "PDF" : "Excel")} ({r.TotalRows} rows)", User.GetUserId(), CurrentBranchId); }
        catch (Exception ex) { logger.LogWarning(ex, "Audit of IPD report export failed"); }
        return pdf
            ? File(PharmacyReportExport.BuildPdf(def, r, info), "application/pdf", name + ".pdf")
            : File(PharmacyReportExport.BuildExcel(def, r, info), "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", name + ".xlsx");
    }

    private static (string Controller, string Action, string IdField) SplitLink(string link)
    {
        var parts = link.Split(':');
        var page = parts[0].Split('/');
        return (page[0], page[1], parts[1]);
    }

    private static (DateTime From, DateTime To) Dates(PhRptDef def, IpdRptQuery q)
    {
        if (def.DateMode == "none") return (DateTime.Today, DateTime.Today);
        var from = (q.From ?? DateTime.Today).Date; var to = (q.To ?? DateTime.Today).Date;
        return to < from ? (to, from) : (from, to);
    }

    private static string? Validate(PhRptDef def, IpdRptQuery q)
    {
        var (from, to) = Dates(def, q);
        return (to - from).TotalDays > 366 ? "Please select a date range of up to one year." : null;
    }

    /// <summary>The branch of the run: the Super Admin's choice (0 = all), otherwise the user's own branch.</summary>
    private int? BranchOf(IpdRptQuery q) => User.IsSuperAdmin() && q.Branch.HasValue ? (q.Branch == 0 ? null : q.Branch) : CurrentBranchId;

    private static bool Has(PhRptDef def, string filter) => def.Filters.Contains(filter);

    private async Task<PhRptResult> RunAsync(PhRptDef def, IpdRptQuery q, int pageSize)
    {
        var (from, to) = Dates(def, q);
        var data = await api.GetAsync($"/reports/{def.Key}" + IpdApiClient.Q(
            ("branchId", BranchOf(q)), ("from", from.ToString("yyyy-MM-dd")), ("to", to.ToString("yyyy-MM-dd")), ("page", Math.Max(1, q.Page)), ("pageSize", pageSize),
            ("userId", Has(def, "user") ? q.User : null), ("mode", Has(def, "mode") ? q.Mode : null), ("payer", Has(def, "payer") ? q.Payer : null),
            ("departmentId", Has(def, "department") ? q.Department : null), ("doctorId", Has(def, "doctor") ? q.Doctor : null),
            ("head", Has(def, "head") ? q.Head : null), ("search", Has(def, "search") ? q.Search?.Trim() : null), ("option", Has(def, "option") ? q.Option : null),
            ("wardId", Has(def, "ward") ? q.Ward : null), ("referrerId", Has(def, "referrer") ? q.Referrer : null)));
        var sets = data.Deserialize<List<List<Dictionary<string, JsonElement>>>>() ?? [];
        static IDictionary<string, object?> Row(Dictionary<string, JsonElement> r) =>
            r.ToDictionary(kv => char.ToUpperInvariant(kv.Key[0]) + kv.Key[1..], kv => PharmacyApiClient.Plain(kv.Value), StringComparer.OrdinalIgnoreCase);
        var totals = sets.Count > 2 ? sets[2].Select(Row).FirstOrDefault() : null;
        totals ??= new Dictionary<string, object?>();
        return new PhRptResult(sets.Count > 0 ? sets[0].Select(Row).FirstOrDefault() ?? new Dictionary<string, object?>() : new Dictionary<string, object?>(),
            sets.Count > 1 ? sets[1].Select(Row).ToList() : [], totals, totals.TryGetValue("TotalRows", out var t) && t is int n ? n : 0);
    }

    private static readonly string[] ListNames = ["user", "mode", "branch", "department", "doctor", "head", "payer", "ward", "referrer"];

    /// <summary>The filter lists by name; empty when the API cannot give them.</summary>
    private async Task<Dictionary<string, List<(string Value, string Text)>>> ListsAsync(int? branchId)
    {
        var lists = new Dictionary<string, List<(string Value, string Text)>>();
        try
        {
            var sets = await api.SetsAsync("/reports/lookups" + IpdApiClient.Q(("branchId", branchId)));
            for (var i = 0; i < ListNames.Length && i < sets.Count; i++)
                lists[ListNames[i]] = sets[i].EnumerateArray().Select(r => (Str(r, "value"), Str(r, "text"))).ToList();
        }
        catch (Exception ex) { logger.LogWarning(ex, "IPD report filter lists could not be loaded"); }
        return lists;
    }

    private static string Str(JsonElement r, string name) =>
        r.TryGetProperty(name, out var v) || r.TryGetProperty(char.ToUpperInvariant(name[0]) + name[1..], out v) ? v.ToString() : "";

    private static string Name(Dictionary<string, List<(string Value, string Text)>> lists, string list, object value) =>
        lists.TryGetValue(list, out var l) && l.FirstOrDefault(x => x.Value == value.ToString()).Text is { } t ? t : "#" + value;

    private static List<string> FilterText(PhRptDef def, IpdRptQuery q, Dictionary<string, List<(string Value, string Text)>> lists)
    {
        var f = new List<string>();
        if (Has(def, "user") && q.User is > 0) f.Add("User: " + Name(lists, "user", q.User));
        if (Has(def, "mode") && !string.IsNullOrEmpty(q.Mode)) f.Add("Mode: " + Name(lists, "mode", q.Mode));
        if (Has(def, "payer") && !string.IsNullOrEmpty(q.Payer)) f.Add("Payer: " + Name(lists, "payer", q.Payer));
        if (Has(def, "department") && q.Department is > 0) f.Add("Department: " + Name(lists, "department", q.Department));
        if (Has(def, "doctor") && q.Doctor is > 0) f.Add("Consultant: " + Name(lists, "doctor", q.Doctor));
        if (Has(def, "head") && !string.IsNullOrEmpty(q.Head)) f.Add("Head: " + Name(lists, "head", q.Head));
        if (Has(def, "ward") && q.Ward is > 0) f.Add("Ward: " + Name(lists, "ward", q.Ward));
        if (Has(def, "referrer") && q.Referrer is > 0) f.Add("Referred by: " + Name(lists, "referrer", q.Referrer));
        if (Has(def, "search") && !string.IsNullOrWhiteSpace(q.Search)) f.Add($"Search: \"{q.Search.Trim()}\"");
        if (Has(def, "option") && !string.IsNullOrEmpty(q.Option)) f.Add(def.Options.FirstOrDefault(o => o.Value == q.Option).Text ?? q.Option);
        return f;
    }
}
