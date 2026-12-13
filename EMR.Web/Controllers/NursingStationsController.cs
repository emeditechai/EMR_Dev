using System.Text.Json;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Models;
using EMR.Web.Models.Entities;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

[Authorize]
public class NursingStationsController(
    INursingStationService nursingStationService,
    IIpdMasterApiClient ipdMasterApiClient,
    IpdApiClient ipdApi,
    IAuditLogService auditLogService) : Controller
{
    // ── room-wise in-charge nurse (SQLScripts/2657): EMR.Api -> usp_Api_NsRoomNurse_Get / _Save ──

    /// <summary>The room grid of the form: the rooms of the ward with their in-charge nurse (on this station or another), and the nurses.</summary>
    [HttpGet]
    public async Task<IActionResult> RoomAllotment(int wardId, int? id = null)
    {
        if (wardId <= 0) return Json(new { success = false, message = "Select the ward first." });
        try
        {
            var sets = await ipdApi.SetsAsync($"/nursing-stations/rooms" + IpdApiClient.Q(("wardId", wardId), ("stationId", id is > 0 ? id : null)));
            return Json(new { success = true, rooms = sets.ElementAtOrDefault(0), nurses = sets.ElementAtOrDefault(1) });
        }
        catch (InvalidOperationException ex) { return Json(new { success = false, message = ex.Message }); }
        catch (HttpRequestException) { return Json(new { success = false, message = "The EMR API is not reachable: the rooms cannot be shown now." }); }
    }

    /// <summary>The allotment as posted, checked before the station is saved (the procedure checks it again: ward, nurse, other stations).</summary>
    private void CheckRooms(NursingStationFormViewModel model)
    {
        if (!model.RoomsLoaded || string.IsNullOrWhiteSpace(model.RoomNursesJson)) return;
        try
        {
            using var doc = JsonDocument.Parse(model.RoomNursesJson);
            if (doc.RootElement.ValueKind != JsonValueKind.Array) throw new JsonException();
            var seen = new HashSet<int>();
            foreach (var r in doc.RootElement.EnumerateArray())
                if (r.I("roomId") <= 0 || r.I("nurseUserId") <= 0 || !seen.Add(r.I("roomId"))) throw new JsonException();
        }
        catch (JsonException) { ModelState.AddModelError(nameof(model.RoomNursesJson), "The room-wise in-charge nurses could not be read. Reload the page and try again."); }
    }

    /// <summary>Saves the room allotment of the station; returns the error, or null when saved (or not loaded, so left as it is).</summary>
    private async Task<string?> SaveRoomsAsync(int stationId, NursingStationFormViewModel model)
    {
        if (!model.RoomsLoaded) return null;
        try
        {
            var row = await ipdApi.PostAsync($"/nursing-stations/{stationId}/rooms", new { Rooms = string.IsNullOrWhiteSpace(model.RoomNursesJson) ? "[]" : model.RoomNursesJson });
            return row.B("Success") ? null : (row.S("Error") is { Length: > 0 } e ? e : "The room-wise in-charge nurses could not be saved.");
        }
        catch (InvalidOperationException ex) { return ex.Message; }
        catch (HttpRequestException) { return "The EMR API is not reachable."; }
    }

    private async Task<List<NursingStationRoomNurseRow>?> LoadRoomsAsync(int stationId, int wardId)
    {
        try
        {
            var sets = await ipdApi.SetsAsync($"/nursing-stations/rooms" + IpdApiClient.Q(("wardId", wardId), ("stationId", stationId)));
            return sets.ElementAtOrDefault(0).Items().Select(r => new NursingStationRoomNurseRow
            {
                RoomNumber = r.S("RoomNumber"), RoomType = r.S("RoomType"), RoomCategory = r.S("RoomCategory"), BedCapacity = r.I("BedCapacity"),
                Patients = r.I("Patients"), NurseName = string.IsNullOrWhiteSpace(r.S("NurseName")) ? null : r.S("NurseName"),
                OtherStation = string.IsNullOrWhiteSpace(r.S("OtherStationCode")) ? null : $"{r.S("OtherStationCode")} · {r.S("OtherNurseName")}"
            }).ToList();
        }
        catch (HttpRequestException) { return null; }
        catch (InvalidOperationException) { return null; }
    }

    public async Task<IActionResult> Index(int? wardId = null)
    {
        try
        {
            var companyId = User.GetCompanyId();
            var branchId = User.GetCurrentBranchId();
            var list = await ipdMasterApiClient.GetNursingStationsAsync(wardId, companyId, branchId);

            ViewBag.WardId = wardId;
            ViewBag.WardOptions = await nursingStationService.GetWardOptionsAsync(wardId);

            return View(list);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = "Nursing Station Master List";
            return View("ApiDown");
        }
    }

    [HttpGet]
    public async Task<IActionResult> Create(int? wardId = null)
    {
        var companyId = User.GetCompanyId();
        var branchId = User.GetCurrentBranchId();
        var model = new NursingStationFormViewModel
        {
            CompanyId = companyId,
            BranchId = branchId,
            WardId = wardId,
            WardOptions = await nursingStationService.GetWardOptionsAsync(wardId)
        };
        return View(model);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Create(NursingStationFormViewModel model)
    {
        var companyId = User.GetCompanyId();
        var branchId = User.GetCurrentBranchId();
        model.StationCode = model.StationCode.Trim().ToUpper();
        model.StationName = model.StationName.Trim();

        if (await nursingStationService.CodeExistsAsync(model.StationCode, companyId: companyId))
            ModelState.AddModelError(nameof(model.StationCode), "This Nursing Station Code already exists.");
        CheckRooms(model);

        if (!ModelState.IsValid)
        {
            model.WardOptions = await nursingStationService.GetWardOptionsAsync(model.WardId);
            return View(model);
        }

        var newId = await nursingStationService.CreateAsync(new NursingStationMaster
        {
            CompanyId = companyId,
            BranchId = model.BranchId ?? branchId,
            WardId = model.WardId!.Value,
            StationCode = model.StationCode,
            StationName = model.StationName,
            Description = model.Description?.Trim(),
            IsActive = model.IsActive
        }, User.GetUserId());

        await auditLogService.LogAsync("MasterData", "NursingStations.Create",
            $"Created nursing station: {model.StationName} ({model.StationCode})",
            branchId: model.BranchId);

        if (await SaveRoomsAsync(newId, model) is { } rErr)
        {
            TempData["Error"] = $"The nursing station was created, but not its room-wise in-charge nurses: {rErr}";
            return this.RedirectToActionEncrypted(nameof(Edit), new { id = newId });
        }
        TempData["Success"] = "Nursing Station created successfully.";
        return this.RedirectToActionEncrypted(nameof(Index), new { wardId = model.WardId });
    }

    [HttpGet]
    public async Task<IActionResult> Edit(int id)
    {
        var entity = await nursingStationService.GetByIdAsync(id);
        if (entity is null) return NotFound();

        return View(new NursingStationFormViewModel
        {
            NursingStationId = entity.NursingStationId,
            CompanyId = entity.CompanyId,
            BranchId = entity.BranchId,
            WardId = entity.WardId,
            StationCode = entity.StationCode,
            StationName = entity.StationName,
            Description = entity.Description,
            IsActive = entity.IsActive,
            WardOptions = await nursingStationService.GetWardOptionsAsync(entity.WardId)
        });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Edit(NursingStationFormViewModel model)
    {
        var companyId = User.GetCompanyId();
        var branchId = User.GetCurrentBranchId();
        model.StationCode = model.StationCode.Trim().ToUpper();
        model.StationName = model.StationName.Trim();

        if (await nursingStationService.CodeExistsAsync(model.StationCode, excludeId: model.NursingStationId, companyId: companyId))
            ModelState.AddModelError(nameof(model.StationCode), "This Nursing Station Code already exists.");
        CheckRooms(model);

        if (!ModelState.IsValid)
        {
            model.WardOptions = await nursingStationService.GetWardOptionsAsync(model.WardId);
            return View(model);
        }

        await nursingStationService.UpdateAsync(new NursingStationMaster
        {
            NursingStationId = model.NursingStationId,
            WardId = model.WardId!.Value,
            StationCode = model.StationCode,
            StationName = model.StationName,
            Description = model.Description?.Trim(),
            IsActive = model.IsActive
        }, User.GetUserId());

        await auditLogService.LogAsync("MasterData", "NursingStations.Edit",
            $"Updated nursing station: {model.StationName} ({model.StationCode})",
            branchId: model.BranchId);

        if (await SaveRoomsAsync(model.NursingStationId, model) is { } rErr)
        {
            TempData["Error"] = $"The nursing station was saved, but not its room-wise in-charge nurses: {rErr}";
            return this.RedirectToActionEncrypted(nameof(Edit), new { id = model.NursingStationId });
        }
        TempData["Success"] = "Nursing Station updated successfully.";
        return this.RedirectToActionEncrypted(nameof(Index), new { wardId = model.WardId });
    }

    [HttpGet]
    public async Task<IActionResult> Details(int id)
    {
        var details = await nursingStationService.GetDetailsByIdAsync(id);
        if (details is null) return NotFound();
        ViewBag.RoomNurses = await LoadRoomsAsync(details.NursingStationId, details.WardId);   // 2657; null = API not reachable
        return View(details);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Delete(int id)
    {
        var deleted = await nursingStationService.DeleteAsync(id);
        TempData[deleted ? "Success" : "Error"] = deleted
            ? "Nursing Station deleted successfully."
            : "Cannot delete this Nursing Station.";
        return RedirectToAction(nameof(Index));
    }
}
