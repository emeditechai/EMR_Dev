using EMR.Web.ApiClients;
using EMR.Web.ApiClients.Models;
using EMR.Web.Extensions;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>Master &gt; Lab &gt; Allergy Panel: one Allergic test, its rule set and its allergens in print order (SQLScripts/2710).</summary>
[Authorize]
public class LabAllergyPanelsController(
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
            return View(new LabAllergyIndexViewModel<LabAllergyPanelItem>
            {
                Items = await api.GetPanelsAsync(companyId, bool.TryParse(status, out var on) ? on : null, search),
                Status = status,
                Filter = filter,
                Search = search,
                Dashboard = await dashboardService.GetDashboardAsync(companyId, "LabAllergyPanels")
            });
        }
        catch (HttpRequestException) { return ApiDown(); }
    }

    [HttpGet]
    public Task<IActionResult> Create() => FormAsync(new LabAllergyPanelFormViewModel());

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Create(LabAllergyPanelFormViewModel model)
    {
        model.Panel_ID = 0;
        return SaveAsync(model);
    }

    [HttpGet]
    public async Task<IActionResult> Edit(int id)
    {
        try
        {
            var p = await api.GetPanelAsync(User.GetCompanyId(), id);
            if (p is null)
            {
                TempData["ErrorMessage"] = "Panel not found.";
                return RedirectToAction(nameof(Index));
            }
            return await FormAsync(new LabAllergyPanelFormViewModel
            {
                Panel_ID = p.Panel_ID, Panel_Code = p.Panel_Code, Status = p.Status, Panel_Name = p.Panel_Name, Test_ID = p.Test_ID, Rule_Set_Root_ID = p.Rule_Set_Root_ID,
                Report_Layout = p.Report_Layout, Disclaimer = p.Disclaimer, Allergen_IDs = p.Allergens.Select(a => a.Allergen_ID).ToList()
            });
        }
        catch (HttpRequestException) { return ApiDown(); }
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Edit(int id, LabAllergyPanelFormViewModel model)
    {
        if (id <= 0 || id != model.Panel_ID) return BadRequest();
        return await SaveAsync(model);
    }

    private async Task<IActionResult> SaveAsync(LabAllergyPanelFormViewModel model)
    {
        if (!ModelState.IsValid) return await FormAsync(model);
        try
        {
            var id = await api.SavePanelAsync(new LabAllergyPanelSaveRequest
            {
                CompanyId = User.GetCompanyId(),
                Id = model.Panel_ID,
                Name = model.Panel_Name,
                Test_ID = model.Test_ID!.Value,
                Rule_Set_Root_ID = model.Rule_Set_Root_ID!.Value,
                Report_Layout = model.Report_Layout,
                Disclaimer = model.Disclaimer,
                Allergen_IDs = model.Allergen_IDs,
                UserId = User.GetUserId()
            });
            await LogAsync(model.Panel_ID == 0 ? "Create" : "Edit", $"Allergy panel #{id} '{model.Panel_Name}' saved with {model.Allergen_IDs.Count} allergens");
            TempData["SuccessMessage"] = "Panel saved.";
            return RedirectToAction(nameof(Index));
        }
        catch (InvalidOperationException ex)
        {
            ModelState.AddModelError(string.Empty, ex.Message);
            return await FormAsync(model);
        }
        catch (HttpRequestException) { return ApiDown(); }
    }

    [HttpGet]
    public async Task<IActionResult> Details(int id)
    {
        try
        {
            var p = await api.GetPanelAsync(User.GetCompanyId(), id);
            if (p is not null) return View(p);
            TempData["ErrorMessage"] = "Panel not found.";
            return RedirectToAction(nameof(Index));
        }
        catch (HttpRequestException) { return ApiDown(); }
    }

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> ToggleStatus(int id, bool status) => ChangeAsync(async () =>
    {
        await api.SetStatusAsync("panels", User.GetCompanyId(), id, status, User.GetUserId());
        return status ? "Panel activated." : "Panel made inactive.";
    }, "ToggleStatus", $"Panel #{id} set to {(status ? "active" : "inactive")}");

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Delete(int id) => ChangeAsync(async () =>
    {
        await api.DeleteAsync("panels", User.GetCompanyId(), id, User.GetUserId());
        return "Panel deleted.";
    }, "Delete", $"Panel #{id} deleted");

    private async Task<IActionResult> FormAsync(LabAllergyPanelFormViewModel model)
    {
        try
        {
            var companyId = User.GetCompanyId();
            model.Lookups = await api.GetPanelLookupsAsync(companyId);
            // names of the chosen allergens; an inactive one stays in a panel that already has it, so all are read
            var all = model.Allergen_IDs.Count == 0 ? [] : (await api.GetAllergensAsync(companyId)).ToDictionary(a => a.Allergen_ID);
            model.Chosen = model.Allergen_IDs.Distinct().Where(all.ContainsKey).Select(i => all[i]).Select(a => new LabAllergyLookupItem
            {
                Id = a.Allergen_ID, Text = $"{a.Allergen_Code} - {a.Allergen_Name}" + (a.Status ? "" : " (inactive)"), Antibody = a.Antibody, Allergen_Group = a.Allergen_Group
            }).ToList();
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
        auditLogService.LogAsync("Allergy Panel", action, details, User.GetUserId(), User.GetCurrentBranchId() ?? 1);

    private ViewResult ApiDown()
    {
        ViewData["PageName"] = "Allergy Panel";
        return View("ApiDown");
    }
}
