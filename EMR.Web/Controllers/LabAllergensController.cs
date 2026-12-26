using EMR.Web.ApiClients;
using EMR.Web.ApiClients.Models;
using EMR.Web.Extensions;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Controllers;

/// <summary>Master &gt; Lab &gt; Allergen Master (SQLScripts/2710).</summary>
[Authorize]
public class LabAllergensController(
    ILabAllergyApiClient api,
    ILabMasterDashboardService dashboardService,
    IAuditLogService auditLogService) : Controller
{
    [HttpGet]
    public async Task<IActionResult> Index(string? status = null, string? filter = null, string? search = null)
    {
        var companyId = User.GetCompanyId();
        try
        {
            return View(new LabAllergyIndexViewModel<LabAllergenItem>
            {
                Items = await api.GetAllergensAsync(companyId, status: bool.TryParse(status, out var on) ? on : null, group: filter, search: search),
                Status = status,
                Filter = filter,
                Search = search,
                Dashboard = await dashboardService.GetDashboardAsync(companyId, "LabAllergens")
            });
        }
        catch (HttpRequestException) { return ApiDown(); }
    }

    [HttpGet]
    public Task<IActionResult> Create() => FormAsync(new LabAllergenFormViewModel());

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Create(LabAllergenFormViewModel model)
    {
        model.Allergen_ID = 0;
        return SaveAsync(model);
    }

    [HttpGet]
    public async Task<IActionResult> Edit(int id)
    {
        try
        {
            var a = (await api.GetAllergensAsync(User.GetCompanyId(), id: id)).FirstOrDefault();
            if (a is null)
            {
                TempData["ErrorMessage"] = "Allergen not found.";
                return RedirectToAction(nameof(Index));
            }
            return await FormAsync(new LabAllergenFormViewModel
            {
                Allergen_ID = a.Allergen_ID, Allergen_Code = a.Allergen_Code, Allergen_Name = a.Allergen_Name, Scientific_Name = a.Scientific_Name, Local_Name = a.Local_Name,
                Allergen_Group = a.Allergen_Group, Antibody = a.Antibody, Parent_Allergen_ID = a.Parent_Allergen_ID, Display_Order = a.Display_Order
            });
        }
        catch (HttpRequestException) { return ApiDown(); }
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Edit(int id, LabAllergenFormViewModel model)
    {
        if (id <= 0 || id != model.Allergen_ID) return BadRequest();
        return await SaveAsync(model);
    }

    private async Task<IActionResult> SaveAsync(LabAllergenFormViewModel model)
    {
        if (!ModelState.IsValid) return await FormAsync(model);
        try
        {
            var id = await api.SaveAllergenAsync(new LabAllergenSaveRequest
            {
                CompanyId = User.GetCompanyId(),
                Id = model.Allergen_ID,
                Code = model.Allergen_Code,
                Name = model.Allergen_Name,
                Scientific_Name = model.Scientific_Name,
                Local_Name = model.Local_Name,
                Group = model.Allergen_Group,
                Antibody = model.Antibody,
                Parent_ID = model.Parent_Allergen_ID,
                Display_Order = model.Display_Order,
                UserId = User.GetUserId()
            });
            await LogAsync(model.Allergen_ID == 0 ? "Create" : "Edit", $"Allergen #{id} {model.Allergen_Code} '{model.Allergen_Name}' saved");
            TempData["SuccessMessage"] = "Allergen saved.";
            return RedirectToAction(nameof(Index));
        }
        catch (InvalidOperationException ex)
        {
            ModelState.AddModelError(string.Empty, ex.Message);
            return await FormAsync(model);
        }
        catch (HttpRequestException) { return ApiDown(); }
    }

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> ToggleStatus(int id, bool status) => ChangeAsync(async () =>
    {
        await api.SetStatusAsync("allergens", User.GetCompanyId(), id, status, User.GetUserId());
        return status ? "Allergen activated." : "Allergen made inactive.";
    }, "ToggleStatus", $"Allergen #{id} set to {(status ? "active" : "inactive")}");

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Delete(int id) => ChangeAsync(async () =>
    {
        await api.DeleteAsync("allergens", User.GetCompanyId(), id, User.GetUserId());
        return "Allergen deleted.";
    }, "Delete", $"Allergen #{id} deleted");

    /// <summary>Common allergens, draft rule sets, standard comments and draft panels. What the company already has is not changed.</summary>
    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> LoadStarterKit() => ChangeAsync(async () =>
    {
        var r = await api.LoadStarterKitAsync(User.GetCompanyId(), User.GetUserId());
        return r.Allergens + r.Rule_Sets + r.Comments + r.Panels == 0
            ? "The starter kit is already loaded. Nothing was changed."
            : $"Starter kit loaded: {r.Allergens} allergens, {r.Rule_Sets} rule sets, {r.Comments} comments, {r.Panels} panels.";
    }, "LoadStarterKit", "Allergy starter kit loaded");

    private async Task<IActionResult> FormAsync(LabAllergenFormViewModel model)
    {
        try
        {
            // only a whole allergen can have components
            model.ParentOptions = (await api.GetAllergensAsync(User.GetCompanyId()))
                .Where(a => a.Parent_Allergen_ID is null && a.Allergen_ID != model.Allergen_ID)
                .Select(a => new SelectListItem($"{a.Allergen_Code} - {a.Allergen_Name}" + (a.Antibody == "IgE" ? "" : $" ({a.Antibody})"), a.Allergen_ID.ToString())).ToList();
            return View("Form", model);
        }
        catch (HttpRequestException) { return ApiDown(); }
    }

    /// <summary>Runs a change; a refusal is shown on the list.</summary>
    private async Task<IActionResult> ChangeAsync(Func<Task<string>> work, string action, string log, Func<IActionResult>? next = null)
    {
        try
        {
            TempData["SuccessMessage"] = await work();
            await LogAsync(action, log);
        }
        catch (InvalidOperationException ex) { TempData["ErrorMessage"] = ex.Message; }
        catch (HttpRequestException) { return ApiDown(); }
        return next?.Invoke() ?? RedirectToAction(nameof(Index));
    }

    private Task LogAsync(string action, string details) =>
        auditLogService.LogAsync("Allergen Master", action, details, User.GetUserId(), User.GetCurrentBranchId() ?? 1);

    private ViewResult ApiDown()
    {
        ViewData["PageName"] = "Allergen Master";
        return View("ApiDown");
    }
}
