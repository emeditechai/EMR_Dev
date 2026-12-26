using EMR.Web.ApiClients;
using EMR.Web.ApiClients.Models;
using EMR.Web.Extensions;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>Master &gt; Lab &gt; Allergy Comments (SQLScripts/2710).</summary>
[Authorize]
public class LabAllergyCommentsController(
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
            return View(new LabAllergyIndexViewModel<LabAllergyCommentItem>
            {
                Items = await api.GetCommentsAsync(companyId, status: bool.TryParse(status, out var on) ? on : null, trigger: filter, search: search),
                Status = status,
                Filter = filter,
                Search = search,
                Dashboard = await dashboardService.GetDashboardAsync(companyId, "LabAllergyComments")
            });
        }
        catch (HttpRequestException) { return ApiDown(); }
    }

    [HttpGet]
    public Task<IActionResult> Create() => FormAsync(new LabAllergyCommentFormViewModel());

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Create(LabAllergyCommentFormViewModel model)
    {
        model.Comment_ID = 0;
        return SaveAsync(model);
    }

    [HttpGet]
    public async Task<IActionResult> Edit(int id)
    {
        try
        {
            var c = (await api.GetCommentsAsync(User.GetCompanyId(), id: id)).FirstOrDefault();
            if (c is null)
            {
                TempData["ErrorMessage"] = "Comment not found.";
                return RedirectToAction(nameof(Index));
            }
            return await FormAsync(new LabAllergyCommentFormViewModel
            {
                Comment_ID = c.Comment_ID, Trigger_Code = c.Trigger_Code, Language_Name = c.Language_Name, Comment_Text = c.Comment_Text, Print_Order = c.Print_Order, Is_Editable = c.Is_Editable
            });
        }
        catch (HttpRequestException) { return ApiDown(); }
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Edit(int id, LabAllergyCommentFormViewModel model)
    {
        if (id <= 0 || id != model.Comment_ID) return BadRequest();
        return await SaveAsync(model);
    }

    private async Task<IActionResult> SaveAsync(LabAllergyCommentFormViewModel model)
    {
        if (!ModelState.IsValid) return await FormAsync(model);
        try
        {
            var id = await api.SaveCommentAsync(new LabAllergyCommentSaveRequest
            {
                CompanyId = User.GetCompanyId(),
                Id = model.Comment_ID,
                Trigger = model.Trigger_Code,
                Language = model.Language_Name,
                Text = model.Comment_Text,
                Print_Order = model.Print_Order,
                Is_Editable = model.Is_Editable,
                UserId = User.GetUserId()
            });
            await LogAsync(model.Comment_ID == 0 ? "Create" : "Edit", $"Allergy comment #{id} ({model.Trigger_Code}, {model.Language_Name}) saved");
            TempData["SuccessMessage"] = "Comment saved.";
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
        await api.SetStatusAsync("comments", User.GetCompanyId(), id, status, User.GetUserId());
        return status ? "Comment activated." : "Comment made inactive.";
    }, "ToggleStatus", $"Comment #{id} set to {(status ? "active" : "inactive")}");

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Delete(int id) => ChangeAsync(async () =>
    {
        await api.DeleteAsync("comments", User.GetCompanyId(), id, User.GetUserId());
        return "Comment deleted.";
    }, "Delete", $"Comment #{id} deleted");

    private Task<IActionResult> FormAsync(LabAllergyCommentFormViewModel model) => Task.FromResult<IActionResult>(View("Form", model));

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
        auditLogService.LogAsync("Allergy Comments", action, details, User.GetUserId(), User.GetCurrentBranchId() ?? 1);

    private ViewResult ApiDown()
    {
        ViewData["PageName"] = "Allergy Comments";
        return View("ApiDown");
    }
}
