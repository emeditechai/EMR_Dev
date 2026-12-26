using EMR.Web.ApiClients;
using EMR.Web.ApiClients.Models;
using EMR.Web.Extensions;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Controllers;

/// <summary>Master &gt; Lab &gt; Allergy Rule Set: kit limits and class bands, Draft &gt; Submitted &gt; Approved &gt; Retired (SQLScripts/2710).
/// When Hospital Settings &gt; LAB asks for no approval, saving puts the rule set in force at once.</summary>
[Authorize]
public class LabAllergyRuleSetsController(
    ILabAllergyApiClient api,
    ILabUnitApiClient unitApi,
    ILabMasterDashboardService dashboardService,
    EMR.Shared.Security.IPermissionService permissions,
    IAuditLogService auditLogService) : Controller
{
    [HttpGet]
    public async Task<IActionResult> Index(string? status = null, string? filter = null, string? search = null)
    {
        var companyId = User.GetCompanyId();
        try
        {
            return View(new LabAllergyIndexViewModel<LabAllergyRuleSetItem>
            {
                Items = await api.GetRuleSetsAsync(companyId, status, search),
                Status = status,
                Filter = filter,
                Search = search,
                Dashboard = await dashboardService.GetDashboardAsync(companyId, "LabAllergyRuleSets")
            });
        }
        catch (HttpRequestException) { return ApiDown(); }
    }

    [HttpGet]
    public Task<IActionResult> Create() => FormAsync(new LabAllergyRuleSetFormViewModel
    {
        Bands = [new() { Class_Code = "0", Lower_Incl = 0, Display_Colour = "#FFFFFF" }]
    });

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Create(LabAllergyRuleSetFormViewModel model, bool submit = false)
    {
        model.Rule_Set_ID = 0;
        return SaveAsync(model, submit);
    }

    [HttpGet]
    public async Task<IActionResult> Edit(int id)
    {
        try
        {
            var r = await api.GetRuleSetAsync(User.GetCompanyId(), id);
            if (r is null || r.Version_Status != "Draft")
            {
                TempData["ErrorMessage"] = r is null ? "Rule set not found." : "Only a draft can be edited. Make a new version to change an approved rule set.";
                return r is null ? RedirectToAction(nameof(Index)) : this.RedirectToActionEncrypted(nameof(Details), new { id });
            }
            return await FormAsync(new LabAllergyRuleSetFormViewModel
            {
                Rule_Set_ID = r.Rule_Set_ID, Version_No = r.Version_No, Review_Remarks = r.Review_Remarks, Rule_Set_Name = r.Rule_Set_Name, Antibody = r.Antibody, Technique = r.Technique,
                Kit_Name = r.Kit_Name, Kit_Insert_Version = r.Kit_Insert_Version, Analyser = r.Analyser, Unit_ID = r.Unit_ID, Lowest_Reportable = r.Lowest_Reportable,
                Highest_Reportable = r.Highest_Reportable, Positive_Cutoff = r.Positive_Cutoff, Decimals = r.Decimals, Print_Class = r.Print_Class, Bands = r.Bands
            });
        }
        catch (HttpRequestException) { return ApiDown(); }
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Edit(int id, LabAllergyRuleSetFormViewModel model, bool submit = false)
    {
        if (id <= 0 || id != model.Rule_Set_ID) return BadRequest();
        return await SaveAsync(model, submit);
    }

    private async Task<IActionResult> SaveAsync(LabAllergyRuleSetFormViewModel model, bool submit)
    {
        if (!ModelState.IsValid) return await FormAsync(model);
        try
        {
            var id = await api.SaveRuleSetAsync(new LabAllergyRuleSetSaveRequest
            {
                CompanyId = User.GetCompanyId(),
                Id = model.Rule_Set_ID,
                Name = model.Rule_Set_Name,
                Antibody = model.Antibody,
                Technique = model.Technique,
                Kit_Name = model.Kit_Name,
                Kit_Insert_Version = model.Kit_Insert_Version,
                Analyser = model.Analyser,
                Unit_ID = model.Unit_ID,
                Lowest = model.Lowest_Reportable,
                Highest = model.Highest_Reportable,
                Cutoff = model.Positive_Cutoff,
                Decimals = model.Decimals,
                Print_Class = model.Print_Class,
                Bands = model.Bands,
                UserId = User.GetUserId()
            });
            await LogAsync(model.Rule_Set_ID == 0 ? "Create" : "Edit", $"Allergy rule set #{id} '{model.Rule_Set_Name}' saved with {model.Bands.Count} bands");
            // the procedure decides by the setting as it is now, so the message follows what was really stored
            var saved = await api.GetRuleSetAsync(User.GetCompanyId(), id);
            if (saved?.Version_Status == "Approved")
            {
                await LogAsync("PutInForce", $"Allergy rule set #{id} '{model.Rule_Set_Name}' version {saved.Version_No} put in force on saving: approval is not required");
                TempData["SuccessMessage"] = "Rule set saved. It is now in force.";
            }
            else if (submit && await CanSubmitAsync())
                return await MoveAsync(id, "submit", "Saved and submitted for approval.", refused: "The draft is saved but not submitted. ");
            else
                TempData["SuccessMessage"] = "Draft saved.";
            return this.RedirectToActionEncrypted(nameof(Details), new { id });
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
            var r = await api.GetRuleSetAsync(User.GetCompanyId(), id);
            if (r is not null) return View(r);
            TempData["ErrorMessage"] = "Rule set not found.";
            return RedirectToAction(nameof(Index));
        }
        catch (HttpRequestException) { return ApiDown(); }
    }

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Submit(int id) => MoveAsync(id, "submit", "Submitted for approval.");

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Approve(int id) => MoveAsync(id, "approve", "Rule set approved. It is now in force.");

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> SendBack(int id, string? remarks) => MoveAsync(id, "sendback", "Sent back for correction.", remarks);

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Retire(int id) => MoveAsync(id, "retire", "Rule set retired.");

    [HttpPost, ValidateAntiForgeryToken]
    public Task<IActionResult> Delete(int id) => ChangeAsync(async () =>
    {
        await api.MoveRuleSetAsync(User.GetCompanyId(), id, "delete", User.GetUserId());
        return "Draft deleted.";
    }, "Delete", $"Allergy rule set draft #{id} deleted");

    /// <summary>A copy of an approved or retired version, as a draft.</summary>
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> NewVersion(int id)
    {
        var newId = 0;
        return await ChangeAsync(async () =>
        {
            newId = await api.NewRuleSetVersionAsync(User.GetCompanyId(), id, User.GetUserId());
            return await api.RuleSetApprovalRequiredAsync(User.GetCompanyId())
                ? "New version made. The approved version stays in force until this one is approved."
                : "New version made. The approved version stays in force until you save this one.";
        }, "NewVersion", $"New version made from allergy rule set #{id}",
        () => newId > 0 ? this.RedirectToActionEncrypted(nameof(Edit), new { id = newId }) : this.RedirectToActionEncrypted(nameof(Details), new { id }));
    }

    private Task<IActionResult> MoveAsync(int id, string step, string done, string? remarks = null, string refused = "") => ChangeAsync(async () =>
    {
        await api.MoveRuleSetAsync(User.GetCompanyId(), id, step, User.GetUserId(), remarks);
        return done;
    }, step, $"Allergy rule set #{id}: {step}" + (string.IsNullOrWhiteSpace(remarks) ? "" : $" ({remarks})"), () => this.RedirectToActionEncrypted(nameof(Details), new { id }), refused);

    // Save and Submit runs inside Create / Edit, so the Submit right is checked here
    private Task<bool> CanSubmitAsync() => permissions.CanAsync(EMR.Shared.Security.PermissionSubjectReader.FromPrincipal(User)!, "MASTER.LABALLERGYRULESETS", "SUBMIT");

    private async Task<IActionResult> FormAsync(LabAllergyRuleSetFormViewModel model)
    {
        try
        {
            model.UnitOptions = (await unitApi.GetListAsync(status: true))
                .Select(u => new SelectListItem(string.IsNullOrWhiteSpace(u.Unit_Symbol) ? u.Unit_Name : $"{u.Unit_Symbol} - {u.Unit_Name}", u.Unit_ID.ToString())).ToList();
            model.ApprovalRequired = await api.RuleSetApprovalRequiredAsync(User.GetCompanyId());
            return View("Form", model);
        }
        catch (HttpRequestException) { return ApiDown(); }
    }

    /// <summary>Runs a change; a refusal is shown on the list.</summary>
    private async Task<IActionResult> ChangeAsync(Func<Task<string>> work, string action, string log, Func<IActionResult>? next = null, string refused = "")
    {
        try
        {
            TempData["SuccessMessage"] = await work();
            await LogAsync(action, log);
        }
        catch (InvalidOperationException ex) { TempData["ErrorMessage"] = refused + ex.Message; }
        catch (HttpRequestException) { return ApiDown(); }
        return next?.Invoke() ?? RedirectToAction(nameof(Index));
    }

    private Task LogAsync(string action, string details) =>
        auditLogService.LogAsync("Allergy Rule Set", action, details, User.GetUserId(), User.GetCurrentBranchId() ?? 1);

    private ViewResult ApiDown()
    {
        ViewData["PageName"] = "Allergy Rule Set";
        return View("ApiDown");
    }
}
