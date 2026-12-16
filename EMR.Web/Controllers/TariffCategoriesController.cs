using EMR.Shared.Security;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Models.Entities;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

[Authorize]
public class TariffCategoriesController(
    ITariffCategoryService tariffCategoryService,
    RateCardService rateCardService,
    IIpdMasterApiClient ipdMasterApiClient,
    IAuditLogService auditLogService) : Controller
{
    public async Task<IActionResult> Index(string? patientCategory = null)
    {
        try
        {
            var companyId = User.GetCompanyId();
            var branchId = User.GetCurrentBranchId();
            var list = await ipdMasterApiClient.GetTariffCategoriesAsync(patientCategory, companyId, branchId);

            ViewBag.SelectedCategory = patientCategory;
            ViewBag.PatientCategoryOptions = tariffCategoryService.GetPatientCategoryOptions(patientCategory);

            return View(list);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = "Tariff Category Master List";
            return View("ApiDown");
        }
    }

    [HttpGet]
    public async Task<IActionResult> Create()
    {
        return View(new TariffCategoryFormViewModel
        {
            CompanyId = User.GetCompanyId(),
            BranchId = User.GetCurrentBranchId(),
            PatientCategoryOptions = tariffCategoryService.GetPatientCategoryOptions(),
            FallbackOptions = await tariffCategoryService.GetFallbackOptionsAsync(User.GetCompanyId(), null, null)
        });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Create(TariffCategoryFormViewModel model)
    {
        var companyId = User.GetCompanyId();
        var branchId = User.GetCurrentBranchId();
        model.Code = model.Code.Trim().ToUpper();
        model.Name = model.Name.Trim();

        if (await tariffCategoryService.CodeExistsAsync(model.Code, companyId: companyId))
            ModelState.AddModelError(nameof(model.Code), "This Tariff Code already exists in the company.");

        if (await tariffCategoryService.NameExistsAsync(model.Name, companyId: companyId))
            ModelState.AddModelError(nameof(model.Name), "This Tariff Category Name already exists.");

        if (!ModelState.IsValid)
        {
            model.PatientCategoryOptions = tariffCategoryService.GetPatientCategoryOptions(model.PatientCategory);
            model.FallbackOptions = await tariffCategoryService.GetFallbackOptionsAsync(companyId, model.TariffCategoryId == 0 ? null : model.TariffCategoryId, model.FallbackTariffCategoryId);
            return View(model);
        }

        var newId = await tariffCategoryService.CreateAsync(new TariffCategoryMaster
        {
            CompanyId = companyId,
            BranchId = model.BranchId ?? branchId,
            Code = model.Code,
            Name = model.Name,
            PatientCategory = model.PatientCategory,
            Description = model.Description?.Trim(),
            FallbackTariffCategoryId = model.FallbackTariffCategoryId,
            IsActive = model.IsActive
        }, User.GetUserId());

        await auditLogService.LogAsync("MasterData", "TariffCategories.Create",
            $"Created tariff category: {model.Name} ({model.Code})",
            branchId: model.BranchId);

        TempData["Success"] = "Tariff Category created successfully.";
        return RedirectToAction(nameof(Index));
    }

    [HttpGet]
    public async Task<IActionResult> Edit(int id)
    {
        var entity = await tariffCategoryService.GetByIdAsync(id);
        if (entity is null) return NotFound();

        return View(new TariffCategoryFormViewModel
        {
            TariffCategoryId = entity.TariffCategoryId,
            CompanyId = entity.CompanyId,
            BranchId = entity.BranchId,
            Code = entity.Code,
            Name = entity.Name,
            PatientCategory = entity.PatientCategory,
            Description = entity.Description,
            IsActive = entity.IsActive,
            FallbackTariffCategoryId = entity.FallbackTariffCategoryId,
            PatientCategoryOptions = tariffCategoryService.GetPatientCategoryOptions(entity.PatientCategory),
            FallbackOptions = await tariffCategoryService.GetFallbackOptionsAsync(entity.CompanyId, entity.TariffCategoryId, entity.FallbackTariffCategoryId)
        });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Edit(TariffCategoryFormViewModel model)
    {
        var companyId = User.GetCompanyId();
        var branchId = User.GetCurrentBranchId();
        model.Code = model.Code.Trim().ToUpper();
        model.Name = model.Name.Trim();

        if (await tariffCategoryService.CodeExistsAsync(model.Code, excludeId: model.TariffCategoryId, companyId: companyId))
            ModelState.AddModelError(nameof(model.Code), "This Tariff Code already exists in the company.");

        if (await tariffCategoryService.NameExistsAsync(model.Name, excludeId: model.TariffCategoryId, companyId: companyId))
            ModelState.AddModelError(nameof(model.Name), "This Tariff Category Name already exists.");

        if (!ModelState.IsValid)
        {
            model.PatientCategoryOptions = tariffCategoryService.GetPatientCategoryOptions(model.PatientCategory);
            model.FallbackOptions = await tariffCategoryService.GetFallbackOptionsAsync(companyId, model.TariffCategoryId == 0 ? null : model.TariffCategoryId, model.FallbackTariffCategoryId);
            return View(model);
        }

        await tariffCategoryService.UpdateAsync(new TariffCategoryMaster
        {
            TariffCategoryId = model.TariffCategoryId,
            Code = model.Code,
            Name = model.Name,
            PatientCategory = model.PatientCategory,
            Description = model.Description?.Trim(),
            FallbackTariffCategoryId = model.FallbackTariffCategoryId,
            IsActive = model.IsActive
        }, User.GetUserId());

        await auditLogService.LogAsync("MasterData", "TariffCategories.Edit",
            $"Updated tariff category: {model.Name} ({model.Code})",
            branchId: model.BranchId);

        TempData["Success"] = "Tariff Category updated successfully.";
        return RedirectToAction(nameof(Index));
    }

    [HttpGet]
    public async Task<IActionResult> Details(int id)
    {
        var details = await tariffCategoryService.GetDetailsByIdAsync(id);
        if (details is null) return NotFound();
        return View(details);
    }

    // ---- rate card (2672): download the sheet, upload it to preview, upload again to save ----
    [HttpGet]
    public async Task<IActionResult> RateSheet(int id)
    {
        var cat = await tariffCategoryService.GetByIdAsync(id);
        if (cat is null || cat.CompanyId != User.GetCompanyId()) return NotFound();
        var bytes = await rateCardService.BuildSheetAsync(id, cat.Name, cat.CompanyId, User.GetCurrentBranchId() ?? 1);
        var safe = string.Concat(cat.Code.Where(char.IsLetterOrDigit));
        return File(bytes, "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", $"RateCard_{safe}_{DateTime.Today:yyyyMMdd}.xlsx");
    }

    [HttpPost, ValidateAntiForgeryToken, RequestSizeLimit(10_000_000)]
    public async Task<IActionResult> UploadRates(int id, IFormFile? file, DateTime? effectiveFrom, bool save = false)
    {
        var cat = await tariffCategoryService.GetByIdAsync(id);
        if (cat is null || cat.CompanyId != User.GetCompanyId()) return Json(new { success = false, message = "Tariff category not found." });
        if (file is null || file.Length == 0) return Json(new { success = false, message = "Choose the filled rate sheet (.xlsx)." });
        if (effectiveFrom is null) return Json(new { success = false, message = "Choose the date the rates start from." });
        try
        {
            List<Dictionary<string, object?>> rows; List<string> problems;
            await using (var s = file.OpenReadStream()) (rows, problems) = RateCardService.ReadSheet(s);
            if (save && problems.Count > 0) return Json(new { success = false, message = "Correct the cells listed and upload again.", problems });
            var result = (await rateCardService.ImportAsync(id, cat.CompanyId, User.GetCurrentBranchId() ?? 1, effectiveFrom.Value, rows, save, User.GetUserId())).ToList();
            if (save)
                await auditLogService.LogAsync("MasterData", "TariffCategories.UploadRates",
                    $"Rate card uploaded for {cat.Name} ({cat.Code}) from {effectiveFrom:dd MMM yyyy}: {result.Count(r => r.Status is "NEW" or "CHANGED")} rates saved",
                    branchId: User.GetCurrentBranchId());
            return Json(new { success = true, saved = save, rows = result, problems });
        }
        catch (Microsoft.Data.SqlClient.SqlException ex) when (ex.Number >= 50000)
        {
            return Json(new { success = false, message = ex.Message });
        }
        catch (Exception ex) when (ex is InvalidDataException or ArgumentException or IOException or NotSupportedException)
        {
            return Json(new { success = false, message = "The file could not be read: upload the .xlsx downloaded from this page." });
        }
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Delete(int id)
    {
        var deleted = await tariffCategoryService.DeleteAsync(id);
        TempData[deleted ? "Success" : "Error"] = deleted
            ? "Tariff Category deleted successfully."
            : "Cannot delete this Tariff Category.";
        return RedirectToAction(nameof(Index));
    }

    // ── Export: the list as filtered on the screen, Excel or CSV, built on the server (Services/ListExport) ──
    [HttpGet, RequiresPermission("MASTER.TARIFFCATEGORIES", PermissionControls.Export)]
    public async Task<IActionResult> Export(string? format, string? patientCategory = null)
    {
        try
        {
            var list = (await ipdMasterApiClient.GetTariffCategoriesAsync(patientCategory, User.GetCompanyId(), User.GetCurrentBranchId())).ToList();
            var sheet = new ExportSheet("Tariff Categories", "Tariff Category Master", [
                new("Tariff Code"), new("Tariff Category"), new("Patient Category"), new("Description / Contract Scope"), new("Status"), new("Created", ExportKind.Date)])
                .AddRange(list, t => [t.Code, t.Name, t.PatientCategory, t.Description, t.IsActive ? "Active" : "Inactive", t.CreatedDate]);
            await auditLogService.LogActivityAsync("IPD Masters", "MASTER.TARIFFCATEGORIES.Export", $"Tariff category list exported ({ListExport.Format(format)}, {list.Count} rows)",
                User.GetUserId(), User.GetCurrentBranchId(), "IPD");
            return ListExport.File(format, "TariffCategories", User, [ListExport.Filter("Patient category", patientCategory)], [sheet]);
        }
        catch (HttpRequestException)
        {
            TempData["Error"] = "The list could not be exported: the EMR API is not reachable. Try again in a moment.";
            return this.RedirectToActionEncrypted(nameof(Index), new { patientCategory });
        }
    }
}
