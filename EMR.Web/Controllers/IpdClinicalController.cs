using System.Text.Json;
using EMR.Shared.Security;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>
/// IPD Phase 3 - Clinical (SQLScripts/2562-2565): the Clinical tab (doctor's assessment, rounds / progress notes, CPOE orders with
/// verbal-order countersign, cross-consultation), the Nursing tab (eMAR, vitals with NEWS2, intake / output, nursing notes, Morse /
/// Braden risk, nursing assessment, care plan, SBAR handover, incidents) and IPD > Nursing Station. Each write checks its own
/// IPD.PATIENT control; page IPD.NURSINGSTATION. Web -> EMR.Api api/ipd -> procedures.
/// </summary>
[Authorize]
public class IpdClinicalController(IpdApiClient api, IActionPermissionGuard permissionGuard, IAuditLogService auditLogService,
    EMR.Web.Services.Notifications.INotificationService notifications, ILogger<IpdClinicalController> logger) : Controller
{
    public const string StationPage = "IPD.NURSINGSTATION";
    private const string PatientPage = IpdAdmissionController.PatientPage;

    private IActionResult Fail(string message) => Json(new { success = false, error = message });

    private async Task<IActionResult> Read(Func<Task<object>> call)
    {
        try { return Json(new { success = true, data = await call() }); }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Fail("The EMR API is not reachable. Try again in a moment."); }
    }

    /// <summary>Checks the control, calls the API, writes the audit line (when given) and returns the procedure's row.</summary>
    private async Task<IActionResult> Write(string control, Func<Task<JsonElement>> call, string? action = null, string? description = null, int refId = 0)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, PatientPage, control)) return Fail(PermissionFilter.DeniedMessage);
        try
        {
            var row = await call();
            if (!row.B("Success")) return Fail(row.S("Error") is { Length: > 0 } e ? e : "The request could not be completed.");
            if (action != null)
                await auditLogService.LogActivityAsync(eventType: "IPD Clinical", actionName: action, description: description, userId: User.GetUserId(),
                    branchId: User.GetCurrentBranchId(), moduleCode: "IPD", referenceId: refId);
            return Json(new { success = true, data = row });
        }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Fail("The EMR API is not reachable. Nothing was saved; try again in a moment."); }
    }

    private static JsonElement? P(JsonElement b, string name) => b.ValueKind == JsonValueKind.Object && b.TryGetProperty(name, out var v) && v.ValueKind != JsonValueKind.Null ? v : null;
    private static string? Str(JsonElement b, string name) => P(b, name) is { } v ? (v.ValueKind == JsonValueKind.String ? v.GetString() : v.ToString()) : null;
    private static bool Bool(JsonElement b, string name) => P(b, name) is { } v && (v.ValueKind == JsonValueKind.True || (v.ValueKind == JsonValueKind.String && v.GetString() == "true"));

    // ── reads ──────────────────────────────────────────────────────────────────────────────────────────────────
    [HttpGet]
    public Task<IActionResult> Data(int id) => Read(async () =>
    {
        var s = await api.SetsAsync($"/admissions/{id}/clinical");
        return new
        {
            state = s.ElementAtOrDefault(0), assessments = s.ElementAtOrDefault(1), notes = s.ElementAtOrDefault(2), orders = s.ElementAtOrDefault(3),
            consults = s.ElementAtOrDefault(4), frequencies = s.ElementAtOrDefault(5), doctors = s.ElementAtOrDefault(6)
        };
    });

    [HttpGet]
    public Task<IActionResult> NursingData(int id, DateTime? fromAt, DateTime? toAt) => Read(async () =>
    {
        var s = await api.SetsAsync($"/admissions/{id}/nursing" + IpdApiClient.Q(("fromAt", fromAt?.ToString("yyyy-MM-ddTHH:mm")), ("toAt", toAt?.ToString("yyyy-MM-ddTHH:mm"))));
        return new
        {
            state = s.ElementAtOrDefault(0), medOrders = s.ElementAtOrDefault(1), doses = s.ElementAtOrDefault(2), vitals = s.ElementAtOrDefault(3),
            io = s.ElementAtOrDefault(4), notes = s.ElementAtOrDefault(5), risks = s.ElementAtOrDefault(6), plans = s.ElementAtOrDefault(7),
            handovers = s.ElementAtOrDefault(8), incidents = s.ElementAtOrDefault(9), instructions = s.ElementAtOrDefault(10)
        };
    });

    [HttpGet]
    public Task<IActionResult> Services(string? q) => Read(async () => await api.GetAsync("/clinical/services" + IpdApiClient.Q(("q", q))));

    // ── IPD > Nursing Station ──────────────────────────────────────────────────────────────────────────────────
    /// <summary>stationId (encrypted ?q=, from a ward alert in the bell) opens the page on that station.</summary>
    [HttpGet]
    public async Task<IActionResult> Station(int? stationId)
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        ViewData["CanPatient"] = await permissionGuard.AllowsAsync(HttpContext, PatientPage, "VIEW");
        ViewData["StationId"] = stationId;
        return View();
    }

    // ward alerts of doctors' prescriptions (SQLScripts/2627): open ones of the station's ward + today's seen ones
    [HttpGet]
    public Task<IActionResult> StationAlerts(int? stationId) => Read(async () =>
    {
        var rows = await api.GetAsync("/nursing-station/alerts" + IpdApiClient.Q(("stationId", stationId)));
        return rows.ValueKind != JsonValueKind.Array ? Array.Empty<object>() : rows.EnumerateArray().Select(r => (object)new
        {
            // 2716: a medicine changed by the pharmacy opens the Medicines tab (issued items: receive / not received)
            row = r, open = Url.ActionEncrypted("Patient", "IpdAdmission", new { id = r.I("AdmissionId"), tab = r.S("Kind") == "PH_SUBST" ? "indent" : "clinical" })
        }).ToList();
    });

    // one ward alert for the station's View popup (SQLScripts/2629): the alert, the visit, the advice and the prescription's items
    [HttpGet]
    public async Task<IActionResult> StationAlert(int alertId)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, StationPage, "VIEW")) return Fail(PermissionFilter.DeniedMessage);
        return await Read(async () =>
        {
            var s = await api.SetsAsync($"/ward-alerts/{alertId}");
            var head = s.ElementAtOrDefault(0);
            var row = head.ValueKind == JsonValueKind.Array ? head.EnumerateArray().FirstOrDefault() : default;
            if (row.ValueKind != JsonValueKind.Object) return (object)new { alert = (object?)null };
            return new
            {
                alert = row, items = s.ElementAtOrDefault(1),
                open = Url.ActionEncrypted("Patient", "IpdAdmission", new { id = row.I("AdmissionId"), tab = "clinical" })
            };
        });
    }

    public sealed class AlertAckBody { public int AlertId { get; set; } }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> AckStationAlert([FromBody] AlertAckBody b)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, StationPage, "VIEW")) return Fail(PermissionFilter.DeniedMessage);
        try
        {
            var row = await api.PostAsync($"/ward-alerts/{b.AlertId}/ack", new { });
            return row.B("Success") ? Json(new { success = true, data = row }) : Fail(row.S("Error") is { Length: > 0 } e ? e : "The alert could not be marked seen.");
        }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Fail("The EMR API is not reachable. Try again in a moment."); }
    }

    // critical LAB values of the admitted patients (SQLScripts/2660): the LAB rule of Report Entry (2202), from the result's
    // submission; links (encrypted) open the patient's LAB tab and the order's report view
    [HttpGet]
    public Task<IActionResult> StationLabCritical(int? stationId) => Read(async () =>
    {
        var rows = await api.GetAsync("/nursing-station/lab-critical" + IpdApiClient.Q(("stationId", stationId)));
        return rows.ValueKind != JsonValueKind.Array ? Array.Empty<object>() : rows.EnumerateArray().Select(r => (object)new
        {
            row = r,
            open = Url.ActionEncrypted("Patient", "IpdAdmission", new { id = r.I("AdmissionId"), tab = "lab" })
        }).ToList();
    });

    public sealed class LabCriticalAckBody { public int EntryId { get; set; } public string? Note { get; set; } }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> AckLabCritical([FromBody] LabCriticalAckBody b)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, StationPage, "VIEW")) return Fail(PermissionFilter.DeniedMessage);
        try
        {
            var note = string.IsNullOrWhiteSpace(b.Note) ? null : b.Note.Trim();
            if (note is { Length: > 300 }) return Fail("Keep the note within 300 characters.");
            var row = await api.PostAsync($"/nursing-station/lab-critical/{b.EntryId}/ack", new { Note = note });
            return row.B("Success") ? Json(new { success = true, data = row }) : Fail(row.S("Error") is { Length: > 0 } e ? e : "The critical value could not be acknowledged.");
        }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Fail("The EMR API is not reachable. Try again in a moment."); }
    }

    [HttpGet]
    public Task<IActionResult> StationData(int? stationId) => Read(async () =>
    {
        var s = await api.SetsAsync("/nursing-station" + IpdApiClient.Q(("stationId", stationId)));
        var rows = s.ElementAtOrDefault(1);
        // the patient workspace link (encrypted, opened on the Nursing tab)
        var links = rows.ValueKind == JsonValueKind.Array
            ? rows.EnumerateArray().Select(r => new { id = r.I("AdmissionId"), url = Url.ActionEncrypted("Patient", "IpdAdmission", new { id = r.I("AdmissionId"), tab = "nursing" }) }).ToList()
            : [];
        var scope = s.ElementAtOrDefault(2).Items().FirstOrDefault();   // 2659: what this user may see (absent from an older API)
        return new { stations = s.ElementAtOrDefault(0), patients = rows, links, scope = scope.ValueKind == JsonValueKind.Object ? (object)scope : null };
    });

    // ── doctor ─────────────────────────────────────────────────────────────────────────────────────────────────
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> SaveAssessment(int id, [FromBody] JsonElement b)
    {
        // 2642: a login not linked to a doctor signs on behalf of the chosen doctor, with the reason (IPD Patient > CLIN_ASSESS_ONBEHALF)
        var onBehalfReason = Str(b, "onBehalfReason");
        var signedBy = int.TryParse(Str(b, "signedByDoctorId"), out var sd) && sd > 0 ? sd : (int?)null;
        var canOnBehalf = Bool(b, "sign") && signedBy is not null && await permissionGuard.AllowsAsync(HttpContext, PatientPage, "CLIN_ASSESS_ONBEHALF");
        return await Write("CLIN_ASSESS", () => api.PostAsync($"/admissions/{id}/assessment", new
            {
                Kind = "DOCTOR", Data = Str(b, "data") ?? "{}", Sign = Bool(b, "sign"), AmendReason = Str(b, "amendReason"),
                CanSignOnBehalf = canOnBehalf, SignedByDoctorId = signedBy, OnBehalfReason = onBehalfReason
            }),
            Bool(b, "sign") ? "IPD.DoctorAssessmentSign" : null,
            $"Admission {id}: doctor's initial assessment signed" + (signedBy is not null && onBehalfReason is { Length: > 0 } ? $" on behalf of doctor {signedBy} ({onBehalfReason})" : ""), id);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> SaveNursingAssessment(int id, [FromBody] JsonElement b) =>
        Write("NURS_ASSESS", () => api.PostAsync($"/admissions/{id}/assessment", new { Kind = "NURSING", Data = Str(b, "data") ?? "{}", Sign = Bool(b, "sign"), AmendReason = Str(b, "amendReason") }),
            Bool(b, "sign") ? "IPD.NursingAssessmentSign" : null, $"Admission {id}: nursing initial assessment signed", id);

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> SaveNote(int id, [FromBody] JsonElement b) =>
        Write("CLIN_NOTE", () => api.PostAsync($"/admissions/{id}/notes", b), Bool(b, "sign") ? "IPD.NoteSign" : null, $"Admission {id}: {Str(b, "noteType")} note signed", id);

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> SaveOrder(int id, [FromBody] JsonElement b) =>
        Write("CLIN_ORDER", () => api.PostAsync($"/admissions/{id}/orders", b), "IPD.Order",
            $"Admission {id}: {Str(b, "orderType")} order {Str(b, "drugName") ?? Str(b, "dietType") ?? Str(b, "details") ?? ""}".Trim(), id);

    public sealed class OrderActionBody { public int OrderId { get; set; } public string? Reason { get; set; } public DateTime? At { get; set; } public int? IndentId { get; set; } }

    private Task<IActionResult> OrderAction(string control, string action, OrderActionBody b, bool audit = true) =>
        Write(control, () => api.PostAsync($"/orders/{b.OrderId}/action", new { Action = action, b.Reason, b.At, b.IndentId }),
            audit ? "IPD.Order" + action : null, $"Order {b.OrderId}: {action}{(string.IsNullOrWhiteSpace(b.Reason) ? "" : " - " + b.Reason)}", b.OrderId);

    [HttpPost, ValidateAntiForgeryToken] public Task<IActionResult> StopOrder([FromBody] OrderActionBody b) => OrderAction("CLIN_ORDER", "STOP", b);
    [HttpPost, ValidateAntiForgeryToken] public Task<IActionResult> CancelOrder([FromBody] OrderActionBody b) => OrderAction("CLIN_ORDER", "CANCEL", b);
    [HttpPost, ValidateAntiForgeryToken] public Task<IActionResult> Countersign([FromBody] OrderActionBody b) => OrderAction("CLIN_COUNTERSIGN", "COUNTERSIGN", b);
    [HttpPost, ValidateAntiForgeryToken] public Task<IActionResult> AckOrder([FromBody] OrderActionBody b) => OrderAction("NURS_MAR", "ACK", b, audit: false);
    [HttpPost, ValidateAntiForgeryToken] public Task<IActionResult> OrderDone([FromBody] OrderActionBody b) => OrderAction("ORDER_DONE", "DONE", b);
    [HttpPost, ValidateAntiForgeryToken] public Task<IActionResult> LinkIndent([FromBody] OrderActionBody b) => OrderAction("CLIN_ORDER", "INDENT", b, audit: false);

    /// <summary>SQLScripts/2712: skip the countersign of one verbal / telephone order (orderId) or of every pending one of the
    /// admission (admissionId), with a reason; IPD Patient > CLIN_COUNTERSIGN_SKIP.</summary>
    public sealed class CountersignSkipBody { public int? AdmissionId { get; set; } public int? OrderId { get; set; } public string? Reason { get; set; } }
    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> SkipCountersign([FromBody] CountersignSkipBody b) =>
        Write("CLIN_COUNTERSIGN_SKIP", () => api.PostAsync("/orders/countersign-skip", new { b.AdmissionId, b.OrderId, b.Reason }), "IPD.OrderCountersignSkip",
            $"{(b.OrderId is > 0 ? $"Order {b.OrderId}" : $"Admission {b.AdmissionId}: every pending verbal / telephone order")}: countersign skipped - {b.Reason}",
            b.OrderId ?? b.AdmissionId ?? 0);

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> CrossConsult(int id, [FromBody] JsonElement b) =>
        Write("CLIN_CONSULT", () => api.PostAsync($"/admissions/{id}/cross-consults", b), "IPD.CrossConsult",
            $"Admission {id}: cross-consultation {(Bool(b, "cancel") ? "cancelled" : "requested")}", id);

    // ── Doctor Visits > Prescribe (SQLScripts/2627) ──────────────────────────────────────────────────────────────
    // Each item is saved by its own action (SaveOrder, IpdLab/Order, CrossConsult, TransferRequest) with that action's control and
    // checks; VisitRxLink then puts it on the visit's prescription. The link needs the control of the item's kind.
    [HttpGet]
    public Task<IActionResult> VisitRxData(int id) => Read(async () =>
    {
        var s = await api.SetsAsync($"/admissions/{id}/visit-rx");
        return new { rx = s.ElementAtOrDefault(0), items = s.ElementAtOrDefault(1), wards = s.ElementAtOrDefault(2), bedCategories = s.ElementAtOrDefault(3), visits = s.ElementAtOrDefault(4) };
    });

    public sealed class VisitRxLinkBody { public long ChargeId { get; set; } public string Kind { get; set; } = ""; public int RefId { get; set; } public string? Summary { get; set; } }

    private static string RxControl(string? kind) => (kind ?? "").ToUpperInvariant() switch
    {
        "LAB" or "RAD" => "LAB_ORDER",
        "CONSULT" => "CLIN_CONSULT",
        _ => "CLIN_ORDER"   // MED, SERVICE, DIET, NURSING, TRANSFER
    };

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> VisitRxLink(int id, [FromBody] VisitRxLinkBody b) =>
        Write(RxControl(b.Kind), () => api.PostAsync($"/admissions/{id}/visit-rx/link", new { b.ChargeId, b.Kind, b.RefId, b.Summary }),
            "IPD.VisitPrescribe", $"Admission {id}: visit {b.ChargeId} prescribed {b.Kind} {b.Summary}".Trim(), id);

    public sealed class VisitRxAdviceBody { public long ChargeId { get; set; } public string? Advice { get; set; } }

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> VisitRxAdvice(int id, [FromBody] VisitRxAdviceBody b) =>
        Write("CLIN_ORDER", () => api.PostAsync($"/admissions/{id}/visit-rx/advice", new { b.ChargeId, b.Advice }), "IPD.VisitAdvice", $"Admission {id}: visit {b.ChargeId} advice saved", id);

    public sealed class VisitRxNotifyBody { public long ChargeId { get; set; } public List<int> ItemIds { get; set; } = []; public bool AdviceChanged { get; set; } public bool Urgent { get; set; } }

    /// <summary>After a prescription is sent: the ward alert on the Nursing Station of the patient's ward, and a bell notification
    /// (pushed live; a desktop notification when the tab is in the background) to the users of the branch who may open
    /// IPD > Nursing Station and see this patient there (2659: super admin / Administrator, the room's in-charge nurse), except the sender. A failure here never undoes the prescription.</summary>
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> VisitRxNotify(int id, [FromBody] VisitRxNotifyBody b)
    {
        if (!(await permissionGuard.AllowsAsync(HttpContext, PatientPage, "CLIN_ORDER") || await permissionGuard.AllowsAsync(HttpContext, PatientPage, "LAB_ORDER")
              || await permissionGuard.AllowsAsync(HttpContext, PatientPage, "CLIN_CONSULT"))) return Fail(PermissionFilter.DeniedMessage);
        try
        {
            var s = await api.PostSetsAsync($"/admissions/{id}/visit-rx/alert", new { b.ChargeId, ItemIds = JsonSerializer.Serialize(b.ItemIds), b.AdviceChanged, b.Urgent });
            var a = s.ElementAtOrDefault(0).Items().FirstOrDefault();
            if (!a.B("Success")) return Fail(a.S("Error") is { Length: > 0 } e ? e : "The ward could not be alerted.");
            var me = User.GetUserId();
            var to = s.ElementAtOrDefault(1).Items().Select(r => r.I("UserId")).Where(u => u > 0 && u != me).ToList();
            // 2659: only those who may see this patient on the Nursing Station (super admin / Administrator, the room's in-charge nurse)
            if (s.ElementAtOrDefault(2) is { ValueKind: JsonValueKind.Array } seeing)
            {
                var may = seeing.Items().Select(r => r.I("UserId")).ToHashSet();
                to = to.Where(may.Contains).ToList();
            }
            var station = a.NI("NursingStationId");
            var link = station is > 0 ? Url.ActionEncrypted("Station", "IpdClinical", new { stationId = station }) : Url.Action("Station", "IpdClinical");
            await notifications.NotifyUsersAsync(to, "IPD_WARD", a.S("Severity") is { Length: > 0 } sev ? sev : "INFO", a.S("Title"), a.S("Message"),
                link, "IPD", a.I("AlertId"), $"IPDWARD:{a.I("AlertId")}", User.GetCurrentBranchId(), me);
            return Json(new { success = true, data = new { alertId = a.I("AlertId"), ward = a.S("WardName"), station = a.S("StationName"), notified = to.Count } });
        }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "IPD API unreachable"); return Fail("The EMR API is not reachable: the ward was not alerted."); }
    }

    [HttpGet]
    public Task<IActionResult> TransferRequests(int id) => Read(async () => await api.GetAsync($"/admissions/{id}/transfer-requests"));

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> TransferRequest(int id, [FromBody] JsonElement b) =>
        Write("CLIN_ORDER", () => api.PostAsync($"/admissions/{id}/transfer-requests", b), "IPD.TransferRequest",
            $"Admission {id}: bed / ward transfer {(Bool(b, "cancel") ? "request cancelled" : "requested")}", id);

    // ── nursing ────────────────────────────────────────────────────────────────────────────────────────────────
    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Mar(int orderId, [FromBody] JsonElement b) =>
        Write("NURS_MAR", () => api.PostAsync($"/orders/{orderId}/mar", b), Str(b, "outcome") is "HELD" or "REFUSED" ? "IPD.MarNotGiven" : null,
            $"Order {orderId}: dose {Str(b, "outcome")} - {Str(b, "reason")}", orderId);

    [HttpPost, ValidateAntiForgeryToken] public Task<IActionResult> Vital(int id, [FromBody] JsonElement b) => Write("NURS_CHART", () => api.PostAsync($"/admissions/{id}/vitals", b));
    [HttpPost, ValidateAntiForgeryToken] public Task<IActionResult> IntakeOutput(int id, [FromBody] JsonElement b) => Write("NURS_CHART", () => api.PostAsync($"/admissions/{id}/intake-output", b));
    [HttpPost, ValidateAntiForgeryToken] public Task<IActionResult> NursingNote(int id, [FromBody] JsonElement b) => Write("NURS_CHART", () => api.PostAsync($"/admissions/{id}/nursing-notes", b));
    [HttpPost, ValidateAntiForgeryToken] public Task<IActionResult> Risk(int id, [FromBody] JsonElement b) => Write("NURS_CHART", () => api.PostAsync($"/admissions/{id}/risk", b));
    [HttpPost, ValidateAntiForgeryToken] public Task<IActionResult> CarePlan(int id, [FromBody] JsonElement b) => Write("NURS_ASSESS", () => api.PostAsync($"/admissions/{id}/care-plan", b));
    [HttpPost, ValidateAntiForgeryToken] public Task<IActionResult> Handover(int id, [FromBody] JsonElement b) => Write("NURS_HANDOVER", () => api.PostAsync($"/admissions/{id}/handover", b));

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Incident(int id, [FromBody] JsonElement b) =>
        Write("NURS_INCIDENT", () => api.PostAsync($"/admissions/{id}/incidents", b), "IPD.Incident",
            $"Admission {id}: incident {(Bool(b, "close") ? "closed" : $"{Str(b, "incidentType")} ({Str(b, "severity")}) reported")}", id);

    public sealed class StrikeBody { public string Kind { get; set; } = ""; public long Id { get; set; } public string? Reason { get; set; } }

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Strike([FromBody] StrikeBody b) =>
        Write("CLIN_CORRECT", () => api.PostAsync("/clinical/strike", new { b.Kind, b.Id, b.Reason }), "IPD.ClinicalStrike", $"{b.Kind} {b.Id} struck out: {b.Reason}", (int)b.Id);
}
