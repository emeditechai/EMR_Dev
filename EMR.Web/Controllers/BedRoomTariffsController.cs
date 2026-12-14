using EMR.Shared.Security;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Models.Entities;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Controllers;

[Authorize]
public class BedRoomTariffsController(
    IBedRoomTariffService tariffService,
    IIpdMasterApiClient ipdMasterApiClient,
    IAuditLogService auditLogService) : Controller
{
    public async Task<IActionResult> Index(
        int? wardId = null, int? roomId = null, 
        int? bedCategoryId = null, int? tariffCategoryId = null)
    {
        try
        {
            var companyId = User.GetCompanyId();
            var branchId = User.GetCurrentBranchId();
            var list = await ipdMasterApiClient.GetBedRoomTariffsAsync(wardId, roomId, bedCategoryId, tariffCategoryId, companyId, branchId);

            ViewBag.WardId = wardId;
            ViewBag.RoomId = roomId;
            ViewBag.BedCategoryId = bedCategoryId;
            ViewBag.TariffCategoryId = tariffCategoryId;

            ViewBag.WardOptions = await tariffService.GetWardOptionsAsync(wardId);
            ViewBag.RoomOptions = await tariffService.GetRoomOptionsAsync(wardId, roomId);
            ViewBag.BedCategoryOptions = await tariffService.GetBedCategoryOptionsAsync(bedCategoryId);
            ViewBag.TariffCategoryOptions = await tariffService.GetTariffCategoryOptionsAsync(tariffCategoryId);

            return View(list);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = "Bed/Room Tariff Master List";
            return View("ApiDown");
        }
    }

    [HttpGet]
    public async Task<IActionResult> Create(int? wardId = null, int? roomId = null, int? bedCategoryId = null, int? tariffCategoryId = null)
    {
        var branchId = User.GetCurrentBranchId() ?? 1;
        var model = new BedRoomTariffFormViewModel
        {
            CompanyId = User.GetCompanyId(),
            BranchId = branchId,
            WardId = wardId,
            RoomId = roomId,
            BedCategoryId = bedCategoryId,
            TariffCategoryId = tariffCategoryId,
            EffectiveFrom = DateTime.Today
        };
        await FillOptionsAsync(model);
        return View(model);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Create(BedRoomTariffFormViewModel model)
    {
        var companyId = User.GetCompanyId();
        var branchId = User.GetCurrentBranchId() ?? model.BranchId;
        model.BranchId = branchId;
        await FillOptionsAsync(model);
        CheckRoomAndCategory(model, savedBedCategoryId: null);

        // Check for overlapping effective date ranges
        if (model.WardId.HasValue && model.RoomId.HasValue && model.BedCategoryId.HasValue && model.TariffCategoryId.HasValue)
        {
            var isOverlapping = await tariffService.HasOverlappingDatesAsync(
                branchId, model.WardId.Value, model.RoomId.Value, model.BedCategoryId.Value, model.TariffCategoryId.Value,
                model.EffectiveFrom, model.EffectiveTo);

            if (isOverlapping)
            {
                ModelState.AddModelError(string.Empty, "An active tariff already exists for this Ward, Room, Bed Category, and Tariff Category during the specified effective date range (overlapping dates are not permitted).");
            }
        }

        if (!ModelState.IsValid)
            return View(model);

        var newId = await tariffService.CreateAsync(new BedRoomTariffMaster
        {
            CompanyId = companyId,
            BranchId = branchId,
            WardId = model.WardId!.Value,
            RoomId = model.RoomId!.Value,
            BedCategoryId = model.BedCategoryId!.Value,
            TariffCategoryId = model.TariffCategoryId!.Value,
            EffectiveFrom = model.EffectiveFrom,
            EffectiveTo = model.EffectiveTo,
            RoomCharge = model.RoomCharge,
            BedCharge = model.BedCharge,
            NursingCharge = model.NursingCharge,
            RmoCharge = model.RmoCharge,
            AttendantCharge = model.AttendantCharge,
            IsolationCharge = model.IsolationCharge,
            GstPercentage = model.GstPercentage,
            IsActive = model.IsActive
        }, User.GetUserId(), model.ChangeReason);

        await auditLogService.LogAsync("MasterData", "BedRoomTariffs.Create",
            $"Created Bed/Room tariff rate: RateId={newId}, Effective={model.EffectiveFrom:yyyy-MM-dd}",
            branchId: branchId);

        TempData["Success"] = "Bed/Room Tariff Rate created successfully.";
        return this.RedirectToActionEncrypted(nameof(Details), new { id = newId });
    }

    [HttpGet]
    public async Task<IActionResult> Edit(int id)
    {
        var entity = await tariffService.GetByIdAsync(id);
        if (entity is null) return NotFound();

        var model = new BedRoomTariffFormViewModel
        {
            BedRateId = entity.BedRateId,
            CompanyId = entity.CompanyId,
            BranchId = entity.BranchId,
            WardId = entity.WardId,
            RoomId = entity.RoomId,
            BedCategoryId = entity.BedCategoryId,
            TariffCategoryId = entity.TariffCategoryId,
            EffectiveFrom = entity.EffectiveFrom,
            EffectiveTo = entity.EffectiveTo,
            RoomCharge = entity.RoomCharge,
            BedCharge = entity.BedCharge,
            NursingCharge = entity.NursingCharge,
            RmoCharge = entity.RmoCharge,
            AttendantCharge = entity.AttendantCharge,
            IsolationCharge = entity.IsolationCharge,
            GstPercentage = entity.GstPercentage,
            IsActive = entity.IsActive
        };
        await FillOptionsAsync(model);
        return View(model);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Edit(BedRoomTariffFormViewModel model)
    {
        var companyId = User.GetCompanyId();
        var branchId = User.GetCurrentBranchId() ?? model.BranchId;
        model.BranchId = branchId;
        await FillOptionsAsync(model);
        var saved = await tariffService.GetByIdAsync(model.BedRateId);
        CheckRoomAndCategory(model, savedBedCategoryId: saved?.RoomId == model.RoomId ? saved?.BedCategoryId : null);

        // Check for overlapping effective date ranges excluding self
        if (model.WardId.HasValue && model.RoomId.HasValue && model.BedCategoryId.HasValue && model.TariffCategoryId.HasValue)
        {
            var isOverlapping = await tariffService.HasOverlappingDatesAsync(
                branchId, model.WardId.Value, model.RoomId.Value, model.BedCategoryId.Value, model.TariffCategoryId.Value,
                model.EffectiveFrom, model.EffectiveTo, excludeId: model.BedRateId);

            if (isOverlapping)
            {
                ModelState.AddModelError(string.Empty, "An active tariff already exists for this Ward, Room, Bed Category, and Tariff Category during the specified effective date range (overlapping dates are not permitted).");
            }
        }

        if (!ModelState.IsValid)
            return View(model);

        await tariffService.UpdateAsync(new BedRoomTariffMaster
        {
            BedRateId = model.BedRateId,
            CompanyId = companyId,
            BranchId = branchId,
            WardId = model.WardId!.Value,
            RoomId = model.RoomId!.Value,
            BedCategoryId = model.BedCategoryId!.Value,
            TariffCategoryId = model.TariffCategoryId!.Value,
            EffectiveFrom = model.EffectiveFrom,
            EffectiveTo = model.EffectiveTo,
            RoomCharge = model.RoomCharge,
            BedCharge = model.BedCharge,
            NursingCharge = model.NursingCharge,
            RmoCharge = model.RmoCharge,
            AttendantCharge = model.AttendantCharge,
            IsolationCharge = model.IsolationCharge,
            GstPercentage = model.GstPercentage,
            IsActive = model.IsActive
        }, User.GetUserId(), model.ChangeReason);

        await auditLogService.LogAsync("MasterData", "BedRoomTariffs.Edit",
            $"Updated Bed/Room tariff rate: RateId={model.BedRateId}, Reason: {model.ChangeReason}",
            branchId: branchId);

        TempData["Success"] = "Bed/Room Tariff Rate updated and change logged to history.";
        return this.RedirectToActionEncrypted(nameof(Details), new { id = model.BedRateId });
    }

    [HttpGet]
    public async Task<IActionResult> Details(int id)
    {
        var details = await tariffService.GetDetailsByIdAsync(id);
        if (details is null) return NotFound();
        return View(details);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Delete(int id)
    {
        var deleted = await tariffService.DeleteAsync(id, User.GetUserId());
        TempData[deleted ? "Success" : "Error"] = deleted
            ? "Bed/Room Tariff deleted successfully."
            : "Cannot delete this Bed/Room Tariff.";
        return RedirectToAction(nameof(Index));
    }

    /// <summary>
    /// SQLScripts/2646: Bed Category comes from the chosen room. Billing (fn_Ipd_BedRate) matches a rate on the BED's category,
    /// so the form offers the categories of the room's beds (the room's own category before it has beds); wards and rooms are
    /// those of the current branch. When the API is not reachable the form falls back to the full lists.
    /// </summary>
    private async Task FillOptionsAsync(BedRoomTariffFormViewModel model)
    {
        var branchId = User.GetCurrentBranchId() ?? model.BranchId;
        try { model.RoomCategories = (await ipdMasterApiClient.GetBedRoomTariffRoomCategoriesAsync(User.GetCompanyId(), branchId)).ToList(); }
        catch (HttpRequestException) { model.RoomCategories = []; }

        var wards = await tariffService.GetWardOptionsAsync(model.WardId);
        var rooms = await tariffService.GetRoomOptionsAsync(model.WardId, model.RoomId);
        var cats = await tariffService.GetBedCategoryOptionsAsync(model.BedCategoryId);
        model.TariffCategoryOptions = await tariffService.GetTariffCategoryOptionsAsync(model.TariffCategoryId);
        if (!model.RoomCategories.Any())
        {
            model.WardOptions = wards; model.RoomOptions = rooms; model.BedCategoryOptions = cats;
            return;
        }

        var wardIds = model.RoomCategories.Select(r => r.WardId.ToString()).ToHashSet();
        var roomIds = model.RoomCategories.Select(r => r.RoomId.ToString()).ToHashSet();
        model.WardOptions = wards.Where(w => wardIds.Contains(w.Value) || w.Selected).ToList();
        model.RoomOptions = model.WardId is null ? [] : rooms.Where(r => roomIds.Contains(r.Value) || r.Selected).ToList();

        // the categories of the chosen room; a saved category no bed of the room has any more stays visible (Edit)
        var forRoom = model.RoomCategories.Where(r => r.RoomId == model.RoomId).ToList();
        var options = forRoom.Select(c => new SelectListItem(RoomCategoryText(c), c.BedCategoryId.ToString(), c.BedCategoryId == model.BedCategoryId)).ToList();
        if (model.BedCategoryId is int sel && forRoom.All(c => c.BedCategoryId != sel) && cats.FirstOrDefault(c => c.Value == sel.ToString()) is { } old)
            options.Add(new SelectListItem(old.Text + " - no bed of this room", old.Value, true));
        model.BedCategoryOptions = options;
    }

    public static string RoomCategoryText(BedRoomTariffRoomCategoryViewModel c) =>
        c.Beds > 0 ? $"{c.CategoryName} - {c.Beds} bed{(c.Beds == 1 ? "" : "s")}" : $"{c.CategoryName} - room category (no bed yet)";

    /// <summary>The room must be in the chosen ward and the bed category one the room can be charged at (a saved one may stay on Edit).</summary>
    private void CheckRoomAndCategory(BedRoomTariffFormViewModel model, int? savedBedCategoryId)
    {
        if (!model.RoomCategories.Any() || model.RoomId is not int roomId) return;
        var forRoom = model.RoomCategories.Where(r => r.RoomId == roomId).ToList();
        if (forRoom.Count == 0) return;   // a room of another setup the list does not cover: leave it to the old checks
        if (model.WardId is int wardId && forRoom[0].WardId != wardId)
            ModelState.AddModelError(nameof(model.RoomId), "This room is not in the selected ward.");
        if (model.BedCategoryId is int cat && cat != savedBedCategoryId && forRoom.All(c => c.BedCategoryId != cat))
            ModelState.AddModelError(nameof(model.BedCategoryId),
                $"Room {forRoom[0].RoomNumber} has no bed of this category, so the rate would never be charged. Choose one of: {string.Join(", ", forRoom.Select(c => c.CategoryName))}.");
    }

    [HttpGet]
    public async Task<IActionResult> GetRoomsByWard(int wardId)
    {
        var rooms = await tariffService.GetRoomOptionsAsync(wardId);
        return Json(rooms);
    }

    // ── Export: the list as filtered on the screen, Excel or CSV, built on the server (Services/ListExport) ──
    [HttpGet, RequiresPermission("MASTER.BEDROOMTARIFFS", PermissionControls.Export)]
    public async Task<IActionResult> Export(string? format, int? wardId = null, int? roomId = null, int? bedCategoryId = null, int? tariffCategoryId = null)
    {
        try
        {
            var list = (await ipdMasterApiClient.GetBedRoomTariffsAsync(wardId, roomId, bedCategoryId, tariffCategoryId, User.GetCompanyId(), User.GetCurrentBranchId())).ToList();
            var cur = EMR.Common.EmrCurrency.Symbol;
            var sheet = new ExportSheet("Bed Room Tariffs", "Bed / Room Tariff Master", [
                new("Ward"), new("Room"), new("Room Type"), new("Bed Category"), new("Tariff Category"), new("Patient Category"),
                new("Effective From", ExportKind.Date), new("Effective To", ExportKind.Date),
                new($"Room ({cur})", ExportKind.Money), new($"Bed ({cur})", ExportKind.Money), new($"Nursing ({cur})", ExportKind.Money),
                new($"RMO ({cur})", ExportKind.Money), new($"Attendant ({cur})", ExportKind.Money), new($"Isolation ({cur})", ExportKind.Money),
                new($"Base / Day ({cur})", ExportKind.Money), new("GST %", ExportKind.Percent), new($"GST ({cur})", ExportKind.Money),
                new($"Total / Day ({cur})", ExportKind.Money), new("Status")])
                .AddRange(list, t => [t.WardName, t.RoomNumber, t.RoomType, t.BedCategoryName, t.TariffCategoryName, t.PatientCategory,
                    t.EffectiveFrom, t.EffectiveTo, t.RoomCharge, t.BedCharge, t.NursingCharge, t.RmoCharge, t.AttendantCharge, t.IsolationCharge,
                    t.TotalBaseCharge, t.GstPercentage, t.TotalGstAmount, t.TotalGrossAmount, t.IsActive ? "Active" : "Inactive"]);
            string?[] filters = [ListExport.Filter("Ward", wardId, await tariffService.GetWardOptionsAsync(wardId)),
                ListExport.Filter("Room", roomId, await tariffService.GetRoomOptionsAsync(wardId, roomId)),
                ListExport.Filter("Bed category", bedCategoryId, await tariffService.GetBedCategoryOptionsAsync(bedCategoryId)),
                ListExport.Filter("Tariff category", tariffCategoryId, await tariffService.GetTariffCategoryOptionsAsync(tariffCategoryId))];
            await auditLogService.LogActivityAsync("IPD Masters", "MASTER.BEDROOMTARIFFS.Export", $"Bed / room tariff list exported ({ListExport.Format(format)}, {list.Count} rows)",
                User.GetUserId(), User.GetCurrentBranchId(), "IPD");
            return ListExport.File(format, "BedRoomTariffs", User, filters, [sheet]);
        }
        catch (HttpRequestException)
        {
            TempData["Error"] = "The list could not be exported: the EMR API is not reachable. Try again in a moment.";
            return this.RedirectToActionEncrypted(nameof(Index), new { wardId, roomId, bedCategoryId, tariffCategoryId });
        }
    }
}
