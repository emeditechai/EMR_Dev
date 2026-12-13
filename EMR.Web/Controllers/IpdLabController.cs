using System.Text.Json;
using EMR.Shared.Security;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>
/// IPD Patient workspace > LAB and Radiology tabs (Phase 4, SQLScripts/2436): tests ordered for an admitted patient at the
/// branch's IPD LAB rates, charged to the IP bill. The order is an ordinary LAB order, so the LAB screens (sample collection,
/// result entry, reports) work it as usual. Controls of IPD.PATIENT: LAB_ORDER, LAB_CANCEL, LAB_COLLECT, LAB_REPORT.
/// Web -> EMR.Api api/ipd -> procedures.
/// SQLScripts/2637: the order is flagged LabOrder.IsIPD = 1 and numbered IPD/&lt;BranchCode&gt;&lt;FY&gt;&lt;6-digit serial&gt;; its samples can be
/// collected at order time or later from the order (LAB_COLLECT); each test's values and the reports are seen here (LAB_REPORT).
/// </summary>
[Authorize]
public class IpdLabController(IpdApiClient api, ILabReportingApiClient reporting, IQueryStringEncryptionService encryption,
    IActionPermissionGuard permissionGuard, IAuditLogService auditLogService, ILabReportPdfService reportPdf, ILogger<IpdLabController> logger) : Controller
{
    private Task<bool> Can(string control) => permissionGuard.AllowsAsync(HttpContext, IpdAdmissionController.PatientPage, control);

    private IActionResult Fail(string message) => Json(new { success = false, error = message });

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
            await auditLogService.LogActivityAsync(eventType: "IPD LAB", actionName: action, description: description + (row.S("BillNo") is { Length: > 0 } b ? $" ({b})" : ""),
                userId: User.GetUserId(), branchId: User.GetCurrentBranchId(), moduleCode: "IPD", referenceId: refId);
            return Json(new { success = true, data = row });
        }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Fail("The EMR API is not reachable. Nothing was saved; try again in a moment."); }
    }

    [HttpGet]
    public Task<IActionResult> LabItems(int id, string? kind) => Read(async () =>
    {
        var s = await api.SetsAsync($"/admissions/{id}/lab-items" + IpdApiClient.Q(("kind", kind)));
        return new { items = s.ElementAtOrDefault(0), hasRateList = s.ElementAtOrDefault(1) };
    });

    /// <summary>The tests ordered, one row per test with its order's sample / report counts (2637), plus one encrypted
    /// token per LAB order for the report prints (the page never builds a plain labOrderId query string).</summary>
    [HttpGet]
    public Task<IActionResult> LabOrders(int id, string? kind, bool includeCancelled = false) => Read(async () =>
    {
        var rows = await api.GetAsync($"/admissions/{id}/lab-orders" + IpdApiClient.Q(("kind", kind), ("includeCancelled", includeCancelled)));
        var enc = new Dictionary<int, string>();
        foreach (var r in rows.Items())
            if (r.I("LabOrderId") is > 0 and var o && !enc.ContainsKey(o))
                enc[o] = encryption.EncryptParameters(new Dictionary<string, string?> { ["labOrderId"] = o.ToString() });
        return new { rows, enc };
    });

    public sealed class OrderLine { public string ItemType { get; set; } = ""; public int ItemId { get; set; } public bool IsUrgent { get; set; } }
    public sealed class OrderBody
    {
        public List<OrderLine> Items { get; set; } = [];
        public int? DoctorId { get; set; }
        public string? Remarks { get; set; }
        /// <summary>LAB tab: collect the order's samples now (the barcodes are made at once). Radiology is collected on order, as always.</summary>
        public bool CollectNow { get; set; }
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Order(int id, [FromBody] OrderBody b)
    {
        if (!await Can("LAB_ORDER")) return Fail(PermissionFilter.DeniedMessage);
        if (b.Items.Count == 0) return Fail("Add at least one test.");
        if (b.CollectNow && !await Can("LAB_COLLECT")) return Fail("Collecting the sample needs the IPD Patient › Collect LAB samples permission. Order without collecting, or ask for it.");
        return await Write(() => api.PostAsync($"/admissions/{id}/lab-orders", new { Items = JsonSerializer.Serialize(b.Items), b.DoctorId, b.Remarks, b.CollectNow }),
            "IPD.LabOrder", $"Admission {id}: {b.Items.Count} LAB item(s) ordered{(b.CollectNow ? ", samples collected" : "")}", id);
    }

    /// <summary>Collects every pending sample of one LAB order of the admission (as LAB › Sample Collection › Collect All).</summary>
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> CollectSamples(int id, int labOrderId)
    {
        if (!await Can("LAB_COLLECT")) return Fail(PermissionFilter.DeniedMessage);
        return await Write(() => api.PostAsync($"/admissions/{id}/lab-orders/{labOrderId}/collect", new { }),
            "IPD.LabCollect", $"Admission {id}: samples of LAB order {labOrderId} collected", id);
    }

    /// <summary>
    /// The view (eye) icon of a test: its result values as the LAB reported them - value, unit, reference range and flag, or the
    /// template / image report text. Values show only once validated or approved; before that the test's stage is shown.
    /// </summary>
    [HttpGet]
    public async Task<IActionResult> ItemResults(int id, int itemId)
    {
        if (!await Can("LAB_REPORT")) return Fail(PermissionFilter.DeniedMessage);
        return await Read(async () =>
        {
            var s = await api.SetsAsync($"/admissions/{id}/lab-items/{itemId}/samples");
            var head = s.First(0);
            if (!head.Has()) throw new InvalidOperationException("The test was not found on this admission.");
            var sampleIds = s.ElementAtOrDefault(1).Items()
                .Select(r => long.TryParse(r.S("SampleCollectionId"), out var v) ? v : 0).Where(v => v > 0).ToHashSet();

            var results = new List<object>();
            if (sampleIds.Count > 0)
            {
                var detail = await reporting.GetDetailAsync(head.I("LabOrderId"), null, "All");
                foreach (var x in detail?.Items.Where(x => sampleIds.Contains(x.SamplecollectionID)) ?? [])
                {
                    var ready = x.ReportStatusId is 3 or 5;   // 3 Validated, 5 Approved (LabReportStatusMaster)
                    results.Add(new
                    {
                        x.SamplecollectionID, x.TestName, x.TestCode, Group = x.ProfilePackageName ?? x.ProfileName ?? x.PackageName,
                        x.DepartmentName, x.SampleTypeName, x.BarcodeNo, x.ReportingType, x.SampleCollectionStatus, x.CollectionstatusID,
                        x.ReportStatusId, x.ReportStatusName, x.ReportBadgeClass, Ready = ready, Approved = x.ReportStatusId == 5,
                        TestValue = ready ? x.TestValue : null, x.UnitName, x.ReferenceRange, AbnormalFlag = ready ? x.AbnormalFlag : null,
                        TemplateHtml = ready ? x.TemplateHtml : null, Remarks = ready ? x.Remarks : null, x.ValidatedDate, x.ApprovedDate
                    });
                }
            }
            return new { item = head, samples = sampleIds.Count, results };
        });
    }

    /// <summary>The LAB order (IPD bill) belongs to this admission: the order view and its report never open another patient's bill.</summary>
    private async Task<JsonElement?> OrderOfAdmissionAsync(int id, int labOrderId)
    {
        if (labOrderId <= 0) return null;
        var rows = await api.GetAsync($"/admissions/{id}/lab-orders" + IpdApiClient.Q(("includeCancelled", true)));
        foreach (var r in rows.Items()) if (r.I("LabOrderId") == labOrderId) return r;
        return null;
    }

    /// <summary>
    /// The view (eye) icon of an order (IPD bill no): every test of the order with its stage and result values (values only once
    /// validated or approved), and what its report prints by the B2C report rule: the approved tests only (B2C Order List >
    /// Print Lab Report), so the report is offered once at least one test is approved.
    /// </summary>
    [HttpGet]
    public async Task<IActionResult> OrderResults(int id, int labOrderId)
    {
        if (!await Can("LAB_REPORT")) return Fail(PermissionFilter.DeniedMessage);
        return await Read(async () =>
        {
            var head = await OrderOfAdmissionAsync(id, labOrderId) ?? throw new InvalidOperationException("The LAB order was not found on this admission.");
            var detail = await reporting.GetDetailAsync(labOrderId, null, "All");
            var results = new List<object>();
            int approved = 0, validated = 0, collected = 0, total = 0, image = 0;
            foreach (var x in detail?.Items ?? [])
            {
                var ready = x.ReportStatusId is 3 or 5;   // 3 Validated, 5 Approved (LabReportStatusMaster)
                total++;
                if (x.ReportStatusId == 5) approved++; else if (x.ReportStatusId == 3) validated++;
                if (x.CollectionstatusID != 1) collected++;
                if (ready && string.Equals(x.ReportingType, "Image", StringComparison.OrdinalIgnoreCase)) image++;
                results.Add(new
                {
                    x.SamplecollectionID, x.TestName, x.TestCode, Group = x.ProfilePackageName ?? x.ProfileName ?? x.PackageName,
                    x.DepartmentName, x.SampleTypeName, x.BarcodeNo, x.ReportingType, x.SampleCollectionStatus, x.CollectionstatusID,
                    x.ReportStatusId, x.ReportStatusName, x.ReportBadgeClass, Ready = ready, Approved = x.ReportStatusId == 5,
                    TestValue = ready ? x.TestValue : null, x.UnitName, x.ReferenceRange, AbnormalFlag = ready ? x.AbnormalFlag : null,
                    TemplateHtml = ready ? x.TemplateHtml : null, Remarks = ready ? x.Remarks : null, x.ValidatedDate, x.ApprovedDate
                });
            }
            // the PDF reports the approved tests make (Lab Report / Microbiology Report); image reports have their own page
            var types = approved > 0 ? await reportPdf.GetPrintableReportTypesAsync(labOrderId, LabReportPrintBuilder.ScopeApproved) : [];
            return new
            {
                order = new { LabOrderId = labOrderId, BillNo = head.S("BillNo"), TokenNo = head.S("TokenNo"), OrderDate = head.S("OrderDate"),
                    Doctor = head.S("OrderedByDoctor"), OrderedBy = head.S("OrderedByUser"), Active = head.B("OrderActive") },
                counts = new { total, collected, validated, approved, image },
                reportTypes = types, results
            };
        });
    }

    /// <summary>
    /// The order's report as a PDF by the B2C report rule (B2C Order List > Print Lab Report, LabReporting/PrintReportPdf):
    /// scope "approved" (only the approved tests), reportingType "auto" = the first report the approved tests make (the Lab Report,
    /// then the Microbiology Report) with the others named in X-Report-Available so the page can switch. mode=print / download
    /// records the print in the audit log as LAB.ReportPrinted (as LogReportPrintedJson); preview records nothing.
    /// </summary>
    [HttpGet]
    public async Task<IActionResult> ReportPdf(int id, int labOrderId, string? reportingType = "auto", string mode = "preview")
    {
        if (!await Can("LAB_REPORT")) return StatusCode(StatusCodes.Status403Forbidden, new { message = PermissionFilter.DeniedMessage });
        try
        {
            if (await OrderOfAdmissionAsync(id, labOrderId) is null) return NotFound(new { message = "The LAB order was not found on this admission." });
            const string scope = LabReportPrintBuilder.ScopeApproved;
            var available = await reportPdf.GetPrintableReportTypesAsync(labOrderId, scope);
            var reportType = string.IsNullOrWhiteSpace(reportingType) || string.Equals(reportingType, "auto", StringComparison.OrdinalIgnoreCase)
                ? available.FirstOrDefault() ?? LabReportTypes.Numeric : LabReportTypes.Normalize(reportingType);

            var vm = await reportPdf.BuildAsync(labOrderId, User, scope, reportType, null);
            if (vm == null) return NotFound(new { message = "Lab report details not found." });
            if (vm.IncludedTestCount == 0)
                return Conflict(new { message = "Nothing to print yet. The report opens once at least one test of this order is approved." });

            var pdf = EMR.Common.LabReportPdfDocument.Generate(vm, reportPdf.LoadLogo(vm.HospitalLogoPath));
            var safeBill = new string((vm.BillNo ?? $"Order{labOrderId}").Select(ch => char.IsLetterOrDigit(ch) ? ch : '-').ToArray());
            var fileName = $"{LabReportTypes.FilePrefix(reportType)}_{safeBill}{(vm.ShowNotApprovedWatermark ? "_NOT-APPROVED" : "")}.pdf";

            var isPreview = !string.Equals(mode, "print", StringComparison.OrdinalIgnoreCase) && !string.Equals(mode, "download", StringComparison.OrdinalIgnoreCase);
            if (!isPreview)
                await auditLogService.LogActivityAsync(eventType: "Lab Reporting", actionName: "LAB.ReportPrinted",
                    description: $"{LabReportTypes.Title(reportType)} printed{LabReportTypes.Marker(reportType)} - {(vm.IsFinal ? "Final report" : "Provisional report")} (approved tests only) - from IPD Patient > LAB. Order: {vm.BillNo}. {vm.IncludedTestCount} test(s) on the printout.",
                    userId: User.GetUserId(), branchId: User.GetCurrentBranchId(), moduleCode: "LAB", referenceNo: vm.BillNo, referenceId: labOrderId);

            Response.Headers["X-Report-Type"] = reportType;
            Response.Headers["X-Report-Available"] = string.Join(",", available);
            Response.Headers["X-Report-Status"] = vm.IsFinal ? "final" : "provisional";
            Response.Headers["X-Report-Tests"] = vm.IncludedTestCount.ToString();
            Response.Headers.CacheControl = "no-store";
            if (string.Equals(mode, "download", StringComparison.OrdinalIgnoreCase)) return File(pdf, "application/pdf", fileName);
            Response.Headers.ContentDisposition = $"inline; filename=\"{fileName}\"";
            return File(pdf, "application/pdf");
        }
        catch (HttpRequestException ex)
        {
            logger.LogWarning(ex, "Reporting service unreachable");
            return StatusCode(503, new { message = "The reporting service is unreachable. Please try again." });
        }
    }

    public sealed class ReasonBody { public string? Reason { get; set; } }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> CancelItem(int itemId, [FromBody] ReasonBody b)
    {
        if (!await Can("LAB_CANCEL")) return Fail(PermissionFilter.DeniedMessage);
        return await Write(() => api.PostAsync($"/lab-items/{itemId}/cancel", new { b.Reason }), "IPD.LabCancel", $"LAB test {itemId} cancelled: {b.Reason}", itemId);
    }
}
