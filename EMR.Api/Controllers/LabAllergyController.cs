using EMR.Api.Models;
using EMR.Api.Services;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;

namespace EMR.Api.Controllers;

/// <summary>Allergy masters: allergens, rule sets, comments, panels (SQLScripts/2710).</summary>
[ApiController]
[Route("api/lab-allergy")]
[Produces("application/json")]
public class LabAllergyController(ILabAllergyService service) : ControllerBase
{
    // ── allergens ──
    [HttpGet("allergens")]
    public async Task<IActionResult> GetAllergens([FromQuery] int companyId, [FromQuery] int? id, [FromQuery] bool? status, [FromQuery] string? group, [FromQuery] string? search)
        => Ok(ApiResponse<IEnumerable<LabAllergenItem>>.Ok(await service.GetAllergensAsync(companyId, id, status, group, search)));

    [HttpPost("allergens")]
    public Task<IActionResult> SaveAllergen([FromBody] LabAllergenSaveRequest req) => RunAsync(() => service.SaveAllergenAsync(req));

    [HttpPost("starter-kit")]
    public Task<IActionResult> LoadStarterKit([FromBody] LabAllergyActionRequest req) => RunAsync(() => service.LoadStarterKitAsync(req.CompanyId, req.UserId));

    // ── rule sets ──
    [HttpGet("rule-sets")]
    public async Task<IActionResult> GetRuleSets([FromQuery] int companyId, [FromQuery] string? status, [FromQuery] string? search)
        => Ok(ApiResponse<IEnumerable<LabAllergyRuleSetItem>>.Ok(await service.GetRuleSetsAsync(companyId, status, search)));

    [HttpGet("rule-sets/{id:int}")]
    public async Task<IActionResult> GetRuleSet(int id, [FromQuery] int companyId)
        => Ok(ApiResponse<LabAllergyRuleSetItem?>.Ok(await service.GetRuleSetAsync(companyId, id)));

    /// <summary>True when a saved rule set waits for approval; false when saving puts it in force (Hospital Settings > LAB).</summary>
    [HttpGet("rule-sets/approval-required")]
    public async Task<IActionResult> RuleSetApprovalRequired([FromQuery] int companyId)
        => Ok(ApiResponse<bool>.Ok(await service.RuleSetApprovalRequiredAsync(companyId)));

    [HttpPost("rule-sets")]
    public Task<IActionResult> SaveRuleSet([FromBody] LabAllergyRuleSetSaveRequest req) => RunAsync(() => service.SaveRuleSetAsync(req));

    /// <param name="id">The version.</param>
    /// <param name="step">submit, approve, sendback, retire or delete.</param>
    /// <param name="req">Company, user and, to send back, the remarks.</param>
    [HttpPost("rule-sets/{id:int}/move/{step}")]
    public Task<IActionResult> MoveRuleSet(int id, string step, [FromBody] LabAllergyActionRequest req)
        => RunAsync(async () => { await service.MoveRuleSetAsync(req.CompanyId, id, step.ToUpperInvariant(), req.Remarks, req.UserId); return true; });

    [HttpPost("rule-sets/{id:int}/new-version")]
    public Task<IActionResult> NewRuleSetVersion(int id, [FromBody] LabAllergyActionRequest req) => RunAsync(() => service.NewRuleSetVersionAsync(req.CompanyId, id, req.UserId));

    // ── comments ──
    [HttpGet("comments")]
    public async Task<IActionResult> GetComments([FromQuery] int companyId, [FromQuery] int? id, [FromQuery] bool? status, [FromQuery] string? trigger, [FromQuery] string? search)
        => Ok(ApiResponse<IEnumerable<LabAllergyCommentItem>>.Ok(await service.GetCommentsAsync(companyId, id, status, trigger, search)));

    [HttpPost("comments")]
    public Task<IActionResult> SaveComment([FromBody] LabAllergyCommentSaveRequest req) => RunAsync(() => service.SaveCommentAsync(req));

    // ── panels ──
    [HttpGet("panels")]
    public async Task<IActionResult> GetPanels([FromQuery] int companyId, [FromQuery] bool? status, [FromQuery] string? search)
        => Ok(ApiResponse<IEnumerable<LabAllergyPanelItem>>.Ok(await service.GetPanelsAsync(companyId, status, search)));

    [HttpGet("panels/{id:int}")]
    public async Task<IActionResult> GetPanel(int id, [FromQuery] int companyId)
        => Ok(ApiResponse<LabAllergyPanelItem?>.Ok(await service.GetPanelAsync(companyId, id)));

    [HttpGet("panels/lookups")]
    public async Task<IActionResult> GetPanelLookups([FromQuery] int companyId)
        => Ok(ApiResponse<LabAllergyPanelLookups>.Ok(await service.GetPanelLookupsAsync(companyId)));

    [HttpPost("panels")]
    public Task<IActionResult> SavePanel([FromBody] LabAllergyPanelSaveRequest req) => RunAsync(() => service.SavePanelAsync(req));

    // ── allergens, comments, panels ──
    [HttpPost("{master:regex(^(allergens|comments|panels)$)}/{id:int}/status")]
    public Task<IActionResult> SetStatus(string master, int id, [FromBody] LabAllergyActionRequest req)
        => RunAsync(async () => { await service.SetStatusAsync(master, req.CompanyId, id, req.Status, req.UserId); return true; });

    [HttpDelete("{master:regex(^(allergens|comments|panels)$)}/{id:int}")]
    public Task<IActionResult> Delete(string master, int id, [FromQuery] int companyId, [FromQuery] int? userId)
        => RunAsync(async () => { await service.DeleteAsync(master, companyId, id, userId); return true; });

    /// <summary>The refusals of the procedures (586xx) are sentences for the user; anything else is a fault and is not hidden as one.</summary>
    private async Task<IActionResult> RunAsync<T>(Func<Task<T>> work)
    {
        try { return Ok(ApiResponse<T>.Ok(await work())); }
        catch (SqlException ex) when (ex.Number is >= 58600 and <= 58699) { return BadRequest(ApiResponse<object>.Fail(ex.Message)); }
    }
}
