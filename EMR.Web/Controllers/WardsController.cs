using EMR.Shared.Security;
using System.Text.Json;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Models;
using EMR.Web.Models.Entities;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Controllers;

[Authorize]
public class WardsController(
    IWardService wardService,
    IIpdMasterApiClient ipdMasterApiClient,
    IpdApiClient ipdApi,
    IAuditLogService auditLogService,
    ILogger<WardsController> logger) : Controller
{
    // ── visiting hours (SQLScripts/2630): EMR.Api -> usp_Api_WardVisiting_Get / _Save ──
    private async Task<WardVisitingView?> LoadVisitingAsync(int wardId)
    {
        try
        {
            var sets = await ipdApi.SetsAsync($"/wards/{wardId}/visiting");
            var p = sets.First(0);
            var v = new WardVisitingView();
            if (p.Has())
            {
                v.IsSet = p.B("IsSet"); v.VisitorsAtATime = p.NI("VisitorsAtATime"); v.CardsPerPatient = p.I("CardsPerPatient");
                v.Rules = string.IsNullOrWhiteSpace(p.S("Rules")) ? null : p.S("Rules");
            }
            v.Slots = sets.ElementAtOrDefault(1).Items().Select(r => new WardVisitingSlot
            {
                Name = r.S("SlotName"), From = r.S("FromTime"), To = r.S("ToTime"), Days = string.IsNullOrWhiteSpace(r.S("Days")) ? null : r.S("Days")
            }).ToList();
            return v;
        }
        catch (HttpRequestException) { return null; }
        catch (InvalidOperationException) { return null; }
    }

    private static string SlotsJson(WardVisitingView v) =>
        JsonSerializer.Serialize(v.Slots.Select(s => new { name = s.Name, from = s.From, to = s.To, days = s.Days }));

    /// <summary>The slots as posted, checked before the ward is saved (the procedure checks them again, overlaps included).</summary>
    private void CheckVisiting(WardFormViewModel model)
    {
        if (!model.VisitingLoaded || string.IsNullOrWhiteSpace(model.VisitingSlotsJson)) return;
        try
        {
            using var doc = JsonDocument.Parse(model.VisitingSlotsJson);
            if (doc.RootElement.ValueKind != JsonValueKind.Array) throw new JsonException();
            var n = 0;
            foreach (var r in doc.RootElement.EnumerateArray())
            {
                n++;
                var name = r.S("name").Trim();
                var okFrom = TimeSpan.TryParse(r.S("from"), out var from);
                var okTo = TimeSpan.TryParse(r.S("to"), out var to);
                var err = name.Length == 0 ? "enter its name (e.g. Morning)."
                    : name.Length > 40 ? "the name can be at most 40 characters."
                    : !okFrom || !okTo ? "enter the from and to time."
                    : from >= to ? "the to time must be after the from time." : null;
                if (err is not null) { ModelState.AddModelError(nameof(model.VisitingSlotsJson), $"Visiting slot {n}: {err}"); return; }
            }
            if (n > 8) ModelState.AddModelError(nameof(model.VisitingSlotsJson), "At most 8 visiting slots a ward.");
        }
        catch (JsonException) { ModelState.AddModelError(nameof(model.VisitingSlotsJson), "The visiting hours could not be read."); }
    }

    /// <summary>Saves the visiting hours of the ward; returns the error, or null when saved (or not loaded, so left as they are).</summary>
    private async Task<string?> SaveVisitingAsync(int wardId, WardFormViewModel model)
    {
        if (!model.VisitingLoaded) return null;
        try
        {
            var row = await ipdApi.PostAsync($"/wards/{wardId}/visiting", new
            {
                model.VisitorsAtATime, model.CardsPerPatient, Rules = model.VisitingRules?.Trim(), Slots = model.VisitingSlotsJson
            });
            return row.B("Success") ? null : (row.S("Error") is { Length: > 0 } e ? e : "The visiting hours could not be saved.");
        }
        catch (InvalidOperationException ex) { return ex.Message; }
        catch (HttpRequestException) { return "The EMR API is not reachable."; }
    }

    /// <summary>
    /// The Ward Type dropdown from dbo.WardType (SQLScripts/2663, EMR.Api GET api/ipd-masters/ward-types): the active types, plus
    /// <paramref name="keep"/> (the ward's saved type) when it was switched off since, marked "(inactive)". Loaded = false when the
    /// EMR API cannot be reached (the selected value is still offered, so the form shows what was chosen).
    /// </summary>
    private async Task<(List<SelectListItem> Options, HashSet<string> Allowed, bool Loaded)> WardTypesAsync(string? selected, string? keep, bool includeInactive = false)
    {
        var options = new List<SelectListItem>();
        var allowed = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        bool Is(string v) => string.Equals(v, selected, StringComparison.OrdinalIgnoreCase);
        try
        {
            foreach (var t in await ipdMasterApiClient.GetWardTypesAsync(includeInactive))
            {
                if (t.IsActive) allowed.Add(t.WardTypeName);
                options.Add(new SelectListItem(t.IsActive ? t.WardTypeName : t.WardTypeName + " (inactive)", t.WardTypeName, Is(t.WardTypeName)));
            }
            if (!string.IsNullOrWhiteSpace(keep) && !options.Any(o => string.Equals(o.Value, keep, StringComparison.OrdinalIgnoreCase)))
                options.Add(new SelectListItem(keep + " (inactive)", keep, Is(keep)));
            return (options, allowed, true);
        }
        catch (HttpRequestException ex)
        {
            logger.LogWarning(ex, "Ward types not loaded - EMR API unreachable");
            foreach (var v in new[] { selected, keep }.Where(v => !string.IsNullOrWhiteSpace(v)).Distinct(StringComparer.OrdinalIgnoreCase))
                options.Add(new SelectListItem(v, v, Is(v!)));
            return (options, allowed, false);
        }
    }

    /// <summary>The ward type must be an active type of dbo.WardType, or the type the ward already has.</summary>
    private void CheckWardType(WardFormViewModel model, (List<SelectListItem> Options, HashSet<string> Allowed, bool Loaded) types, string? savedType)
    {
        var v = model.WardType?.Trim();
        if (!types.Loaded)
            ModelState.AddModelError(nameof(model.WardType), "The ward types could not be loaded (the EMR API is not reachable). Try again in a moment.");
        else if (string.IsNullOrEmpty(v))
            ModelState.AddModelError(nameof(model.WardType), "Select the ward type.");
        else if (!types.Allowed.Contains(v) && !string.Equals(v, savedType, StringComparison.OrdinalIgnoreCase))
            ModelState.AddModelError(nameof(model.WardType), "Select a ward type from the list.");
        else model.WardType = v;
    }

    public async Task<IActionResult> Index(int? floorId = null, int? departmentId = null, string? wardType = null)
    {
        try
        {
            var companyId = User.GetCompanyId();
            var branchId = User.GetCurrentBranchId();
            var list = await ipdMasterApiClient.GetWardsAsync(floorId, departmentId, wardType, companyId, branchId);

            ViewBag.FloorId = floorId;
            ViewBag.DepartmentId = departmentId;
            ViewBag.WardType = wardType;
            ViewBag.FloorOptions = await wardService.GetFloorOptionsAsync(floorId);
            ViewBag.DepartmentOptions = await wardService.GetIpdDepartmentOptionsAsync(departmentId);
            ViewBag.WardTypeOptions = (await WardTypesAsync(wardType, null, includeInactive: true)).Options;   // filter: every type, old wards too

            return View(list);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = "Ward Master List";
            return View("ApiDown");
        }
    }

    [HttpGet]
    public async Task<IActionResult> Create(int? floorId = null, int? departmentId = null)
    {
        var model = new WardFormViewModel
        {
            CompanyId = User.GetCompanyId(),
            BranchId = User.GetCurrentBranchId(),
            FloorId = floorId,
            DepartmentId = departmentId,
            FloorOptions = await wardService.GetFloorOptionsAsync(floorId),
            DepartmentOptions = await wardService.GetIpdDepartmentOptionsAsync(departmentId),
            WardTypeOptions = (await WardTypesAsync("General Ward", null)).Options,
            GenderOptions = wardService.GetGenderOptions()
        };
        return View(model);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Create(WardFormViewModel model)
    {
        var companyId = User.GetCompanyId();
        var branchId = User.GetCurrentBranchId();
        model.WardCode = model.WardCode.Trim().ToUpper();
        model.WardName = model.WardName.Trim();

        if (model.WardCode.Length > 5)
            ModelState.AddModelError(nameof(model.WardCode), "Ward Code cannot exceed 5 characters.");
        if (model.MinAgeDays is int mn && model.MaxAgeDays is int mx && mn > mx)
            ModelState.AddModelError(nameof(model.MaxAgeDays), "The maximum age must be at least the minimum age.");

        if (await wardService.CodeExistsAsync(model.WardCode, companyId: companyId))
            ModelState.AddModelError(nameof(model.WardCode), "This Ward Code already exists.");
        CheckVisiting(model);
        var types = await WardTypesAsync(model.WardType, null);
        CheckWardType(model, types, null);

        if (!ModelState.IsValid)
        {
            model.FloorOptions = await wardService.GetFloorOptionsAsync(model.FloorId);
            model.DepartmentOptions = await wardService.GetIpdDepartmentOptionsAsync(model.DepartmentId);
            model.WardTypeOptions = types.Options;
            model.GenderOptions = wardService.GetGenderOptions(model.Gender);
            return View(model);
        }

        var newId = await wardService.CreateAsync(new WardMaster
        {
            CompanyId = companyId,
            BranchId = model.BranchId ?? branchId,
            FloorId = model.FloorId!.Value,
            DepartmentId = model.DepartmentId!.Value,
            WardCode = model.WardCode,
            WardName = model.WardName,
            WardType = model.WardType,
            Gender = model.Gender,
            Capacity = model.Capacity,
            IsIsolationWard = model.IsIsolationWard,
            MinAgeDays = model.MinAgeDays,
            MaxAgeDays = model.MaxAgeDays,
            Description = model.Description?.Trim(),
            IsActive = model.IsActive
        }, User.GetUserId());

        await auditLogService.LogAsync("MasterData", "Wards.Create",
            $"Created ward: {model.WardName} ({model.WardCode})",
            branchId: model.BranchId);

        if (await SaveVisitingAsync(newId, model) is { } vErr)
        {
            TempData["Error"] = $"The ward was created, but not its visiting hours: {vErr}";
            return this.RedirectToActionEncrypted(nameof(Edit), new { id = newId });
        }
        TempData["Success"] = "Ward created successfully.";
        return this.RedirectToActionEncrypted(nameof(Details), new { id = newId });
    }

    [HttpGet]
    public async Task<IActionResult> Edit(int id)
    {
        var entity = await wardService.GetByIdAsync(id);
        if (entity is null) return NotFound();
        var visiting = await LoadVisitingAsync(id);

        return View(new WardFormViewModel
        {
            VisitingLoaded = visiting is not null,
            VisitorsAtATime = visiting?.VisitorsAtATime,
            CardsPerPatient = visiting?.CardsPerPatient ?? 2,
            VisitingRules = visiting?.Rules,
            VisitingSlotsJson = visiting is null ? null : SlotsJson(visiting),
            WardId = entity.WardId,
            CompanyId = entity.CompanyId,
            BranchId = entity.BranchId,
            FloorId = entity.FloorId,
            DepartmentId = entity.DepartmentId,
            WardCode = entity.WardCode,
            WardName = entity.WardName,
            WardType = entity.WardType,
            Gender = entity.Gender,
            Capacity = entity.Capacity,
            IsIsolationWard = entity.IsIsolationWard,
            MinAgeDays = entity.MinAgeDays,
            MaxAgeDays = entity.MaxAgeDays,
            Description = entity.Description,
            IsActive = entity.IsActive,
            FloorOptions = await wardService.GetFloorOptionsAsync(entity.FloorId),
            DepartmentOptions = await wardService.GetIpdDepartmentOptionsAsync(entity.DepartmentId),
            WardTypeOptions = (await WardTypesAsync(entity.WardType, entity.WardType)).Options,
            GenderOptions = wardService.GetGenderOptions(entity.Gender)
        });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Edit(WardFormViewModel model)
    {
        var companyId = User.GetCompanyId();
        var branchId = User.GetCurrentBranchId();
        model.WardCode = model.WardCode.Trim().ToUpper();
        model.WardName = model.WardName.Trim();

        if (model.WardCode.Length > 5)
            ModelState.AddModelError(nameof(model.WardCode), "Ward Code cannot exceed 5 characters.");
        if (model.MinAgeDays is int mn && model.MaxAgeDays is int mx && mn > mx)
            ModelState.AddModelError(nameof(model.MaxAgeDays), "The maximum age must be at least the minimum age.");

        if (await wardService.CodeExistsAsync(model.WardCode, excludeId: model.WardId, companyId: companyId))
            ModelState.AddModelError(nameof(model.WardCode), "This Ward Code already exists.");
        CheckVisiting(model);
        var savedType = (await wardService.GetByIdAsync(model.WardId))?.WardType;   // a switched-off type the ward already has may stay
        var types = await WardTypesAsync(model.WardType, savedType);
        CheckWardType(model, types, savedType);

        if (!ModelState.IsValid)
        {
            model.FloorOptions = await wardService.GetFloorOptionsAsync(model.FloorId);
            model.DepartmentOptions = await wardService.GetIpdDepartmentOptionsAsync(model.DepartmentId);
            model.WardTypeOptions = types.Options;
            model.GenderOptions = wardService.GetGenderOptions(model.Gender);
            return View(model);
        }

        await wardService.UpdateAsync(new WardMaster
        {
            WardId = model.WardId,
            FloorId = model.FloorId!.Value,
            DepartmentId = model.DepartmentId!.Value,
            WardCode = model.WardCode,
            WardName = model.WardName,
            WardType = model.WardType,
            Gender = model.Gender,
            Capacity = model.Capacity,
            IsIsolationWard = model.IsIsolationWard,
            MinAgeDays = model.MinAgeDays,
            MaxAgeDays = model.MaxAgeDays,
            Description = model.Description?.Trim(),
            IsActive = model.IsActive
        }, User.GetUserId());

        await auditLogService.LogAsync("MasterData", "Wards.Edit",
            $"Updated ward: {model.WardName} ({model.WardCode})",
            branchId: model.BranchId);

        if (await SaveVisitingAsync(model.WardId, model) is { } vErr)
        {
            TempData["Error"] = $"The ward was saved, but not its visiting hours: {vErr}";
            return this.RedirectToActionEncrypted(nameof(Edit), new { id = model.WardId });
        }
        TempData["Success"] = "Ward updated successfully.";
        return RedirectToAction(nameof(Index));
    }

    [HttpGet]
    public async Task<IActionResult> Details(int id)
    {
        var details = await wardService.GetDetailsByIdAsync(id);
        if (details is null) return NotFound();
        ViewBag.Visiting = await LoadVisitingAsync(id);
        return View(details);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Delete(int id)
    {
        bool deleted;
        try { deleted = await wardService.DeleteAsync(id); }
        catch (Microsoft.Data.SqlClient.SqlException ex) when (ex.Number == 547)
        {
            // still used by rooms, beds, admissions or IPD visit charges (SQLScripts/2625)
            TempData["Error"] = "This ward is in use (rooms, beds, admissions or IPD doctor visit charges). Make it inactive instead.";
            return RedirectToAction(nameof(Index));
        }
        TempData[deleted ? "Success" : "Error"] = deleted
            ? "Ward deleted successfully."
            : "Cannot delete this Ward.";
        return RedirectToAction(nameof(Index));
    }

    // ── Export: the list as filtered on the screen, Excel or CSV, built on the server (Services/ListExport) ──
    [HttpGet, RequiresPermission("MASTER.WARDS", PermissionControls.Export)]
    public async Task<IActionResult> Export(string? format, int? floorId = null, int? departmentId = null, string? wardType = null)
    {
        try
        {
            var list = (await ipdMasterApiClient.GetWardsAsync(floorId, departmentId, wardType, User.GetCompanyId(), User.GetCurrentBranchId())).ToList();
            var sheet = new ExportSheet("Wards", "Ward Master", [
                new("Ward Code"), new("Ward Name"), new("Floor"), new("Building"), new("Department"), new("Ward Type"), new("Gender"),
                new("Capacity", ExportKind.Int), new("Isolation Ward", ExportKind.YesNo), new("Nursing Stations", ExportKind.Int),
                new("Status"), new("Created", ExportKind.Date)])
                .AddRange(list, w => [w.WardCode, w.WardName, w.FloorName, w.BuildingName, w.DepartmentName, w.WardType, w.Gender,
                    w.Capacity, w.IsIsolationWard, w.TotalNursingStations, w.IsActive ? "Active" : "Inactive", w.CreatedDate]);
            string?[] filters = [ListExport.Filter("Floor", floorId, await wardService.GetFloorOptionsAsync(floorId)),
                ListExport.Filter("Department", departmentId, await wardService.GetIpdDepartmentOptionsAsync(departmentId)), ListExport.Filter("Ward type", wardType)];
            await auditLogService.LogActivityAsync("IPD Masters", "MASTER.WARDS.Export", $"Ward list exported ({ListExport.Format(format)}, {list.Count} rows)",
                User.GetUserId(), User.GetCurrentBranchId(), "IPD");
            return ListExport.File(format, "Wards", User, filters, [sheet]);
        }
        catch (HttpRequestException)
        {
            TempData["Error"] = "The list could not be exported: the EMR API is not reachable. Try again in a moment.";
            return this.RedirectToActionEncrypted(nameof(Index), new { floorId, departmentId, wardType });
        }
    }
}
