using System.Text.Json;
using EMR.Shared.Security;
using EMR.Web.ApiClients;
using EMR.Web.ApiClients.Models;
using EMR.Web.Data;
using EMR.Web.Extensions;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

public sealed class OpdManualRxMedicineLine
{
    public int? MedicationId { get; set; }
    public string? MedicineName { get; set; }
    public string? Dose { get; set; }
    public string? Frequency { get; set; }
    public string? Timing { get; set; }
    public string? Route { get; set; }
    public int? DurationValue { get; set; }
    public string? DurationUnit { get; set; }
    public decimal? Quantity { get; set; }
    public string? Instructions { get; set; }
}

public sealed class OpdManualRxTestLine
{
    public int? TestId { get; set; }
    public string? TestName { get; set; }
    public string? Urgency { get; set; }
    public string? Instructions { get; set; }
}

public sealed class OpdManualRxSaveForm
{
    public int Id { get; set; }
    public int Version { get; set; }
    public string? Notes { get; set; }
    public List<OpdManualRxMedicineLine>? Medicines { get; set; }
    public List<OpdManualRxTestLine>? Tests { get; set; }
}

public sealed class OpdManualRxPrintView
{
    public PrescriptionPadInfo Pad { get; init; } = null!;
    public JsonElement Header { get; init; }
    public List<JsonElement> Medicines { get; init; } = [];
    public List<JsonElement> Tests { get; init; } = [];
    public int Files { get; init; }
}

public sealed class OpdManualRxRemoveForm
{
    public int FileId { get; set; }
    public string? Reason { get; set; }
}

/// <summary>
/// OPD > OPD Manual Prescription Upload (OPD.MANUALRX, SQLScripts/2606). Completed OPD bills of the branch, found by bill
/// no / patient / doctor; for a bill: upload the doctor's handwritten prescription (PDF / JPG / PNG, several pages) and
/// record the prescribed medicines (EMR Medication Master) and lab tests (LAB Investigation Master). Web -> EMR.Api api/opd-manual-rx -> procedures, which check the bill
/// again on every call. Files are kept in App_Data/OpdManualRx (never web-served directly) and shown through ViewFile.
/// Record links are encrypted (CLAUDE.md).
/// </summary>
[Authorize]
public class OpdManualRxController(OpdManualRxApiClient api, IActionPermissionGuard permissionGuard, IWebHostEnvironment env,
    IServiceBookingApiClient serviceBookingApi, ApplicationDbContext dbContext, IPrintTemplateRuntime printRuntime, IOpdManualRxNotificationService notifier,
    IAuditLogService auditLogService, ILogger<OpdManualRxController> logger) : Controller
{
    public const string Page = "OPD.MANUALRX";
    private const long MaxBytes = 10 * 1024 * 1024;
    private const int MaxFilesPerUpload = 10;
    private static readonly Dictionary<string, string> Types = new(StringComparer.OrdinalIgnoreCase)
    {
        [".pdf"] = "application/pdf", [".jpg"] = "image/jpeg", [".jpeg"] = "image/jpeg", [".png"] = "image/png"
    };
    private static readonly HashSet<string> Units = ["DAYS", "WEEKS", "MONTHS"];
    private static readonly JsonSerializerOptions Camel = new(JsonSerializerDefaults.Web);

    private string Root => Path.Combine(env.ContentRootPath, "App_Data", "OpdManualRx");
    private IActionResult Fail(string message) => Json(new { success = false, error = message });
    private Task<bool> Can(string control) => permissionGuard.AllowsAsync(HttpContext, Page, control);

    private async Task<IActionResult> Read(Func<Task<object>> call)
    {
        if (User.GetCurrentBranchId() is null) return Fail("Select a branch first.");
        try { return Json(new { success = true, data = await call() }); }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "OPD Manual Prescription API unreachable"); return Fail("The EMR API is not reachable. Try again in a moment."); }
    }

    private Task AuditAsync(string action, string description, int? refId) =>
        auditLogService.LogActivityAsync(eventType: "OPD", actionName: action, description: description, userId: User.GetUserId(),
            branchId: User.GetCurrentBranchId(), moduleCode: "OPD", referenceId: refId);

    // ── page ───────────────────────────────────────────────────────────────────────────────────────────────────
    [HttpGet]
    public async Task<IActionResult> Index()
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        ViewBag.CanSave = await Can("SAVE");
        ViewBag.CanUpload = await Can("UPLOAD");
        ViewBag.CanRemove = await Can("REMOVEFILE");
        ViewBag.CanPrint = await Can("PRINT");
        return View();
    }

    /// <summary>Completed OPD bills of the period with what is recorded on each; each row carries its encrypted Detail link.</summary>
    [HttpGet]
    public Task<IActionResult> Bills(DateTime? from, DateTime? to, string? search, int? doctorId, string? rxState) => Read(async () =>
    {
        if (from is null || to is null) throw new InvalidOperationException("Choose the from and to dates.");
        if (search is { Length: > 100 }) throw new InvalidOperationException("Search text can have at most 100 characters.");
        var sets = await api.SetsAsync("/bills" + OpdManualRxApiClient.Q(("from", from), ("to", to), ("search", search?.Trim()),
            ("doctorId", doctorId is > 0 ? doctorId : null), ("rxState", rxState)));
        var rows = sets.ElementAtOrDefault(0).Items().Select(r => (object)new
        {
            row = r,
            detailUrl = Url.ActionEncrypted("Detail", new { id = r.I("OPDServiceId") })
        }).ToList();
        return new { rows, doctors = sets.ElementAtOrDefault(1).Items(), capped = rows.Count >= 500 };
    });

    /// <summary>One bill: patient / doctor header, files (with encrypted view links), medicines and lab tests.</summary>
    [HttpGet]
    public Task<IActionResult> Detail(int id) => Read(async () =>
    {
        if (id <= 0) throw new InvalidOperationException("Choose an OPD bill.");
        var sets = await api.SetsAsync($"/bills/{id}");
        var header = sets.First(0);
        if (!header.Has()) throw new InvalidOperationException("The OPD bill was not found in this branch.");
        return new
        {
            header,
            printUrl = Url.ActionEncrypted("Print", new { id }),
            files = sets.ElementAtOrDefault(1).Items().Select(f => (object)new
            {
                // the row as the procedure gives it (names unchanged - a dictionary keeps its keys), without the server path
                file = f.EnumerateObject().Where(p => p.Name != "FilePath").ToDictionary(p => p.Name, p => (object?)p.Value),
                viewUrl = Url.ActionEncrypted("ViewFile", new { id = f.I("FileId") })
            }).ToList(),
            medicines = sets.ElementAtOrDefault(2).Items(),
            tests = sets.ElementAtOrDefault(3).Items()
        };
    });

    [HttpGet]
    public Task<IActionResult> SearchMedicines(string? term) => Read(async () =>
        (object)await api.GetAsync("/medicines" + OpdManualRxApiClient.Q(("search", Term(term)))));

    [HttpGet]
    public Task<IActionResult> SearchTests(string? term) => Read(async () =>
        (object)await api.GetAsync("/tests" + OpdManualRxApiClient.Q(("search", Term(term)))));

    /// <summary>Search text for the master lists (empty = the first items of the master).</summary>
    private static string? Term(string? term) => string.IsNullOrWhiteSpace(term) ? null : term.Trim()[..Math.Min(term.Trim().Length, 100)];

    // ── save medicines / lab tests / notes ─────────────────────────────────────────────────────────────────────
    private static string? Validate(OpdManualRxSaveForm f)
    {
        if (f.Id <= 0) return "Choose an OPD bill.";
        if (f.Version < 0) return "Reload the bill and try again.";
        if ((f.Notes?.Trim().Length ?? 0) > 1000) return "Notes / advice can have at most 1000 characters.";
        var meds = f.Medicines ?? [];
        var tests = f.Tests ?? [];
        if (meds.Count > 50) return "A prescription can have at most 50 medicines.";
        if (tests.Count > 50) return "A prescription can have at most 50 lab tests.";
        for (var i = 0; i < meds.Count; i++)
        {
            var m = meds[i]; var row = $"Medicine row {i + 1}: ";
            if (m.MedicationId is not > 0) return row + "pick the medicine from the Medication Master.";
            if (string.IsNullOrWhiteSpace(m.MedicineName)) return row + "pick the medicine from the Medication Master.";
            if (m.MedicineName.Trim().Length > 200) return row + "the name can have at most 200 characters.";
            if ((m.Dose?.Trim().Length ?? 0) > 50 || (m.Frequency?.Trim().Length ?? 0) > 50 || (m.Route?.Trim().Length ?? 0) > 50 || (m.Timing?.Trim().Length ?? 0) > 30)
                return row + "dose, frequency and route can have at most 50 characters, timing 30.";
            if ((m.Instructions?.Trim().Length ?? 0) > 300) return row + "instructions can have at most 300 characters.";
            if (m.DurationValue is < 1 or > 365) return row + "the duration must be between 1 and 365.";
            if (m.DurationValue is not null && !Units.Contains((m.DurationUnit ?? "").Trim().ToUpperInvariant())) return row + "choose the duration unit (days, weeks or months).";
            if (m.Quantity is <= 0 or > 9999) return row + "the quantity must be more than 0 and at most 9999.";
        }
        for (var i = 0; i < tests.Count; i++)
        {
            var t = tests[i]; var row = $"Lab test row {i + 1}: ";
            if (t.TestId is not > 0) return row + "pick the test from the LAB Investigation Master.";
            if (string.IsNullOrWhiteSpace(t.TestName)) return row + "pick the test from the LAB Investigation Master.";
            if (t.TestName.Trim().Length > 200) return row + "the name can have at most 200 characters.";
            if ((t.Instructions?.Trim().Length ?? 0) > 300) return row + "instructions can have at most 300 characters.";
            var u = (t.Urgency ?? "ROUTINE").Trim().ToUpperInvariant();
            if (u is not ("ROUTINE" or "URGENT")) return row + "choose Routine or Urgent.";
        }
        return null;
    }

    /// <summary>
    /// The one save of the page (multipart): the new prescription files and the medicines / lab tests / notes together.
    /// Everything is checked first (lists, file type by extension and content, size, count); the files are stored, then the
    /// API saves files and lists in one transaction - when it refuses, the stored files are removed again, so nothing is half
    /// saved. After the save, Send OPD Manual Prescription goes out in the background (Settings > Notification Setup).
    /// </summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    [RequestSizeLimit(MaxFilesPerUpload * MaxBytes + 2 * 1024 * 1024)]
    [RequestFormLimits(MultipartBodyLengthLimit = MaxFilesPerUpload * MaxBytes + 2 * 1024 * 1024)]
    public async Task<IActionResult> Save([FromForm] int id, [FromForm] int version, [FromForm] string? notes, [FromForm] string? medicines,
        [FromForm] string? tests, List<IFormFile>? files)
    {
        if (!await Can("SAVE")) return Fail(PermissionFilter.DeniedMessage);
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return Fail("Select a branch first.");
        files = files?.Where(f => f is not null).ToList() ?? [];
        if (files.Count > 0 && !await Can("UPLOAD")) return Fail("You do not have permission to upload prescription files.");

        OpdManualRxSaveForm form;
        try
        {
            form = new OpdManualRxSaveForm
            {
                Id = id, Version = version, Notes = notes,
                Medicines = string.IsNullOrWhiteSpace(medicines) ? [] : JsonSerializer.Deserialize<List<OpdManualRxMedicineLine>>(medicines, Camel) ?? [],
                Tests = string.IsNullOrWhiteSpace(tests) ? [] : JsonSerializer.Deserialize<List<OpdManualRxTestLine>>(tests, Camel) ?? []
            };
        }
        catch (JsonException) { return Fail("The medicine / lab test list could not be read. Reload the page and try again."); }
        if (Validate(form) is { } error) return Fail(error);

        if (files.Count > MaxFilesPerUpload) return Fail($"Upload at most {MaxFilesPerUpload} files at a time.");
        foreach (var f in files)
        {
            var name = Path.GetFileName(f.FileName);
            if (f.Length == 0) return Fail($"{name} is empty.");
            if (f.Length > MaxBytes) return Fail($"{name} is larger than 10 MB.");
            var ext = Path.GetExtension(name).ToLowerInvariant();
            if (!Types.ContainsKey(ext)) return Fail($"{name}: upload a PDF, JPG or PNG file.");
            if (!await LooksLikeAsync(f, ext)) return Fail($"{name}: the content is not a valid {ext.TrimStart('.').ToUpperInvariant()} file.");
        }

        // store the files first; they are recorded with the lists in one call below
        var month = DateTime.Now.ToString("yyyy-MM");
        var stored = new List<(string Full, object Row)>();
        try
        {
            if (files.Count > 0) Directory.CreateDirectory(Path.Combine(Root, month));
            foreach (var f in files)
            {
                var original = Path.GetFileName(f.FileName);
                var ext = Path.GetExtension(original).ToLowerInvariant();
                var name = $"{id}_{Guid.NewGuid():N}{ext}";
                var full = Path.Combine(Root, month, name);
                await using (var stream = new FileStream(full, FileMode.CreateNew)) await f.CopyToAsync(stream, HttpContext.RequestAborted);
                stored.Add((full, new
                {
                    originalFileName = original.Length > 260 ? original[..260] : original,
                    filePath = $"{month}/{name}",
                    contentType = Types[ext],
                    fileSizeBytes = f.Length
                }));
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or OperationCanceledException)
        {
            stored.ForEach(x => TryDelete(x.Full));
            logger.LogWarning(ex, "OPD manual prescription files for bill {Bill} could not be stored", id);
            return Fail("The files could not be stored on the server. Nothing was saved; try again.");
        }

        JsonElement row;
        try
        {
            row = await api.PostAsync($"/bills/{id}", new
            {
                form.Version,
                Notes = form.Notes?.Trim(),
                Medicines = JsonSerializer.Serialize(form.Medicines ?? [], Camel),
                Tests = JsonSerializer.Serialize(form.Tests ?? [], Camel),
                Files = JsonSerializer.Serialize(stored.Select(x => x.Row), Camel)
            });
        }
        catch (Exception ex) when (ex is InvalidOperationException or HttpRequestException)
        {
            stored.ForEach(x => TryDelete(x.Full));
            if (ex is HttpRequestException) logger.LogWarning(ex, "OPD Manual Prescription API unreachable");
            return Fail(ex is HttpRequestException ? "The EMR API is not reachable. Nothing was saved; try again in a moment." : ex.Message);
        }
        if (!row.B("Success"))
        {
            stored.ForEach(x => TryDelete(x.Full));
            return Fail(row.S("Error") is { Length: > 0 } e ? e : "The prescription could not be saved.");
        }
        if (row.NI("RxId") is null) return Json(new { success = true, data = row });   // nothing to save

        await AuditAsync("ManualRxSave", $"OPD manual prescription saved for OPD bill #{id}: {row.I("NewFiles")} new file(s) " +
            $"({string.Join(", ", files.Select(f => Path.GetFileName(f.FileName)))}), {row.I("Medicines")} medicine(s), {row.I("Tests")} lab test(s)", id);
        await QueueNotificationAsync(id, branchId.Value, row.I("Version"), row.I("NewFiles"), version == 0);
        return Json(new { success = true, data = row });
    }

    /// <summary>
    /// Collects the saved prescription (while the signed-in user's API token is still at hand) and hands it to Send OPD
    /// Manual Prescription, which sends it in the background. A failure here never fails the save.
    /// </summary>
    private async Task QueueNotificationAsync(int id, int branchId, int version, int newFiles, bool firstSave)
    {
        try
        {
            var sets = await api.SetsAsync($"/bills/{id}");
            var h = sets.First(0);
            if (!h.Has()) return;
            var root = Path.GetFullPath(Root) + Path.DirectorySeparatorChar;
            var files = sets.ElementAtOrDefault(1).Items()
                .Select(f => (f, full: Path.GetFullPath(Path.Combine(root, f.S("FilePath").Replace('/', Path.DirectorySeparatorChar)))))
                .Where(x => x.full.StartsWith(root, StringComparison.Ordinal) && System.IO.File.Exists(x.full))
                .Select(x => new OpdRxFile(x.f.S("OriginalFileName"), x.f.S("ContentType"), x.full)).ToList();
            static string Unit(string u, int d) => (u switch { "WEEKS" => "week", "MONTHS" => "month", _ => "day" }) + (d == 1 ? "" : "s");
            var meds = sets.ElementAtOrDefault(2).Items().Select(m => new OpdRxMedicineLine(m.S("MedicineName"), m.S("Dose"), m.S("Frequency"), m.S("Timing"),
                m.S("Route"), m.NI("DurationValue") is int d ? $"{d} {Unit(m.S("DurationUnit"), d)}" : null,
                m.Prop("Quantity") is null ? null : m.M("Quantity").ToString("0.##"), m.S("Instructions"))).ToList();
            var tests = sets.ElementAtOrDefault(3).Items().Select(t => new OpdRxTestLine(t.S("TestName"), t.S("Urgency") == "URGENT", t.S("Instructions"))).ToList();
            var age = h.NI("AgeYears") is int a ? $"{a} yrs" : null;
            notifier.Queue(new OpdRxNotice(branchId, id, version, h.S("BillNo"), h.S("TokenNo"), h.D("BillDate"), h.S("PatientName"), h.S("Uhid"),
                string.Join(" / ", new[] { age, h.S("Gender") }.Where(x => !string.IsNullOrWhiteSpace(x))), h.S("DoctorName"), h.S("KnownAllergies"),
                h.S("Notes"), meds, tests, files, newFiles, firstSave, User.FindFirst("DisplayName")?.Value ?? User.Identity?.Name, User.GetUserId(),
                Url.ActionEncrypted("Print", new { id })));
        }
        catch (Exception ex) when (ex is InvalidOperationException or HttpRequestException)
        {
            logger.LogWarning(ex, "OPD manual prescription notification for bill {Bill} not queued", id);
        }
    }

    // ── print ──────────────────────────────────────────────────────────────────────────────────────────────────
    /// <summary>
    /// The manual prescription printed as the doctor's prescription: the branch's Dr. Prescription print template (header,
    /// Patient Information section, footer - as OPD > Print Dr. Prescription) with the recorded medicines, lab tests and advice.
    /// </summary>
    [HttpGet]
    public async Task<IActionResult> Print(int id)
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        if (!await Can("PRINT")) return Forbid();
        try
        {
            List<JsonElement> sets;
            try { sets = await api.SetsAsync($"/bills/{id}"); }
            catch (InvalidOperationException ex) { return NotFound(ex.Message); }
            var header = sets.First(0);
            if (!header.Has()) return NotFound("The OPD bill was not found in this branch.");
            var pad = await PrescriptionPadPrint.PrepareAsync(this, serviceBookingApi, dbContext, printRuntime, id, User.GetCurrentBranchId(), null);
            if (pad is null) return NotFound("The OPD bill was not found in this branch.");
            await AuditAsync("ManualRxPrint", $"OPD manual prescription printed for OPD bill #{id}", id);
            return View(new OpdManualRxPrintView
            {
                Pad = pad, Header = header,
                Medicines = sets.ElementAtOrDefault(2).Items(), Tests = sets.ElementAtOrDefault(3).Items(),
                Files = sets.ElementAtOrDefault(1).Items().Count
            });
        }
        catch (HttpRequestException) { ViewData["PageName"] = "Print Prescription"; return View("ApiDown"); }
    }

    // ── files ──────────────────────────────────────────────────────────────────────────────────────────────────
    /// <summary>The file's first bytes match its extension (PDF, JPEG, PNG).</summary>
    private static async Task<bool> LooksLikeAsync(IFormFile file, string ext)
    {
        var h = new byte[8];
        await using var s = file.OpenReadStream();
        var n = await s.ReadAsync(h.AsMemory(0, h.Length));
        if (n < 4) return false;
        return ext switch
        {
            ".pdf" => h[0] == 0x25 && h[1] == 0x50 && h[2] == 0x44 && h[3] == 0x46,
            ".png" => h[0] == 0x89 && h[1] == 0x50 && h[2] == 0x4E && h[3] == 0x47,
            ".jpg" or ".jpeg" => h[0] == 0xFF && h[1] == 0xD8 && h[2] == 0xFF,
            _ => false
        };
    }

    private void TryDelete(string path)
    {
        try { if (System.IO.File.Exists(path)) System.IO.File.Delete(path); }
        catch (IOException ex) { logger.LogWarning(ex, "Could not delete {Path}", path); }
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> RemoveFile([FromBody] OpdManualRxRemoveForm? form)
    {
        if (!await Can("REMOVEFILE")) return Fail(PermissionFilter.DeniedMessage);
        if (User.GetCurrentBranchId() is null) return Fail("Select a branch first.");
        if (form is null || form.FileId <= 0) return Fail("Choose the file to remove.");
        if (string.IsNullOrWhiteSpace(form.Reason)) return Fail("Enter why the file is being removed.");
        if (form.Reason.Trim().Length > 300) return Fail("The reason can have at most 300 characters.");
        try
        {
            var row = await api.PostAsync($"/files/{form.FileId}/remove", new { Reason = form.Reason.Trim() });
            if (!row.B("Success")) return Fail(row.S("Error") is { Length: > 0 } e ? e : "The file could not be removed.");
            await AuditAsync("ManualRxRemoveFile", $"OPD manual prescription file #{form.FileId} removed from OPD bill #{row.I("OPDServiceId")}: {form.Reason.Trim()}",
                row.I("OPDServiceId"));
            return Json(new { success = true, data = row });
        }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex) { logger.LogWarning(ex, "OPD Manual Prescription API unreachable"); return Fail("The EMR API is not reachable. Nothing was removed; try again in a moment."); }
    }

    /// <summary>Shows an active file of the branch in the browser (PDF / image inline).</summary>
    [HttpGet]
    public async Task<IActionResult> ViewFile(int id)
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        JsonElement row;
        try { row = await api.GetAsync($"/files/{id}"); }
        catch (InvalidOperationException ex) { return NotFound(ex.Message); }
        catch (HttpRequestException) { return Content("The EMR API is not reachable. Try again in a moment."); }
        if (!row.Has()) return NotFound("The file was not found, or it has been removed.");

        var root = Path.GetFullPath(Root) + Path.DirectorySeparatorChar;
        var full = Path.GetFullPath(Path.Combine(root, row.S("FilePath").Replace('/', Path.DirectorySeparatorChar)));
        if (!full.StartsWith(root, StringComparison.Ordinal) || !System.IO.File.Exists(full))
            return NotFound("The file is no longer on the server.");
        var type = row.S("ContentType") is { Length: > 0 } t ? t : "application/octet-stream";
        Response.Headers.ContentDisposition = new System.Net.Http.Headers.ContentDispositionHeaderValue("inline")
            { FileNameStar = row.S("OriginalFileName") is { Length: > 0 } n ? n : "prescription" }.ToString();
        Response.Headers["X-Content-Type-Options"] = "nosniff";
        return PhysicalFile(full, type);
    }
}
