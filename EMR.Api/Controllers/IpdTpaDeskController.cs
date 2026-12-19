using System.Security.Claims;
using EMR.Api.Models;
using EMR.Api.Services;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Api.Controllers;

public record IpdTpaCaseSaveRequest(string Section, DateTime? IntimatedAt, string? IntimationMode, string? IntimationRef, DateTime? PolicyFrom, DateTime? PolicyTo,
    decimal? SumInsured, decimal? BalanceSumInsured, string? RoomEligibility, string? CoverNotes, string? Icd10Code, string? ProcedureCode,
    string? InvestigationStatus, string? Remarks);
public record IpdTpaLogRequest(string Kind, DateTime? EventAt, string? Remarks, string? Extra);
public record IpdTpaConvertRequest(string? Reason, string? Counselling);
public record IpdTpaHeadsRequest(string Heads);
public record IpdTpaImplantRequest(int? ImplantId, bool Remove, string? Name, string? Make, string? BatchNo, string? SerialNo, decimal? Mrp, string? InvoiceNo, bool StickerKept);
public record IpdTpaDoctorAdjustRequest(int? AdjustId, string? Action, int? ClaimId, int? DoctorId, decimal? Amount, string? Reason);   // 2698
public record IpdTpaCycleRequest(string Action, int? PreAuthId, int? Cycles, int? ParentPreAuthId, decimal? Amount);
public record IpdTpaReopenRequest(decimal Amount, string? Reason, string? RefNo);
public record IpdTpaSecondaryRequest(decimal Amount);
public record IpdTpaBulkSettleRequest(DateTime SettledOn, string? Mode, string? UtrNo, string Lines, string? Remarks);

/// <summary>
/// TPA cashless plan phases 2-9 in a simple form (SQLScripts/2693-2696): IPD > Insurance Desk (worklist with one status
/// per insurance admission and its clock), the TPA case (intimation, policy check, consent, codes, investigation, notes,
/// convert to cash), bulk settlement (one UTR, many claims) and TPA MIS. Company, branch and user come from the token.
/// </summary>
[ApiController]
[Route("api/ipd/tpa-desk")]
[Produces("application/json")]
public class IpdTpaDeskController(IIpdProcService ipd) : ControllerBase
{
    private IActionResult Row(IDictionary<string, object?>? row) => Ok(ApiResponse<IDictionary<string, object?>?>.Ok(row));
    private IActionResult Sets(List<List<IDictionary<string, object?>>> sets) => Ok(ApiResponse<List<List<IDictionary<string, object?>>>>.Ok(sets));

    private (int CompanyId, int BranchId, int UserId)? Caller()
    {
        if (!int.TryParse(User.FindFirstValue(ClaimTypes.NameIdentifier), out var userId) || userId <= 0) return null;
        if (!int.TryParse(User.FindFirstValue("BranchId"), out var branchId) || branchId <= 0) return null;
        var companyId = int.TryParse(User.FindFirstValue("CompanyId"), out var c) && c > 0 ? c : 1;
        return (companyId, branchId, userId);
    }

    private async Task<IActionResult> Run(Func<(int CompanyId, int BranchId, int UserId), Task<IActionResult>> work) =>
        Caller() is { } c ? await work(c) : BadRequest(ApiResponse.Fail("IPD needs a signed-in user with a selected branch."));

    [HttpGet]
    public Task<IActionResult> Desk([FromQuery] bool allBranches, [FromQuery] string? status, [FromQuery] int? insuranceTpaId, [FromQuery] bool overdueOnly,
        [FromQuery] int? wardId, [FromQuery] string? search) => Run(async c =>
        Sets(await ipd.SetsAsync("dbo.usp_Api_IpdTpa_Desk", new { c.CompanyId, c.BranchId, AllBranches = allBranches, Status = status, InsuranceTpaId = insuranceTpaId,
            OverdueOnly = overdueOnly, WardId = wardId, Search = search }, 3)));

    [HttpGet("cases/{id:int}")]
    public Task<IActionResult> Case(int id) => Run(async c => Sets(await ipd.SetsAsync("dbo.usp_Api_IpdTpa_Case", new { c.CompanyId, AdmissionId = id }, 4)));

    [HttpPost("cases/{id:int}/save")]
    public Task<IActionResult> CaseSave(int id, [FromBody] IpdTpaCaseSaveRequest r) => Run(async c =>
        Row(await ipd.RowAsync("dbo.usp_Api_IpdTpa_CaseSave", new { c.CompanyId, c.BranchId, c.UserId, AdmissionId = id, r.Section, r.IntimatedAt, r.IntimationMode,
            r.IntimationRef, PolicyFrom = r.PolicyFrom?.Date, PolicyTo = r.PolicyTo?.Date, r.SumInsured, r.BalanceSumInsured, r.RoomEligibility, r.CoverNotes,
            r.Icd10Code, r.ProcedureCode, r.InvestigationStatus, r.Remarks })));

    [HttpPost("cases/{id:int}/log")]
    public Task<IActionResult> LogAdd(int id, [FromBody] IpdTpaLogRequest r) => Run(async c =>
        Row(await ipd.RowAsync("dbo.usp_Api_IpdTpa_LogAdd", new { c.CompanyId, c.BranchId, c.UserId, AdmissionId = id, r.Kind, r.EventAt, r.Remarks, r.Extra })));

    [HttpPost("cases/{id:int}/convert-cash")]
    public Task<IActionResult> ConvertToCash(int id, [FromBody] IpdTpaConvertRequest r) => Run(async c =>
        Row(await ipd.RowAsync("dbo.usp_Api_IpdTpa_ConvertToCash", new { c.CompanyId, c.BranchId, c.UserId, AdmissionId = id, r.Reason, r.Counselling })));

    [HttpPost("bulk-settle")]
    public Task<IActionResult> BulkSettle([FromBody] IpdTpaBulkSettleRequest r) => Run(async c =>
        Row(await ipd.RowAsync("dbo.usp_Api_IpdClaim_BulkSettle", new { c.CompanyId, c.BranchId, c.UserId, SettledOn = r.SettledOn.Date, r.Mode, r.UtrNo, r.Lines, r.Remarks })));

    // ── 2697: optional parts (Hospital Settings > IPD > TPA switches) ─────────────────────────────────────────────
    [HttpGet("options")]
    public Task<IActionResult> Options() => Run(async c => Row(await ipd.RowAsync("dbo.usp_Api_IpdTpa_Options", new { c.BranchId })));

    [HttpGet("cases/{id:int}/extras")]
    public Task<IActionResult> Extras(int id) => Run(async c => Sets(await ipd.SetsAsync("dbo.usp_Api_IpdTpa_Extras", new { c.CompanyId, AdmissionId = id }, 5)));

    [HttpPost("cases/{id:int}/heads")]
    public Task<IActionResult> HeadsSave(int id, [FromBody] IpdTpaHeadsRequest r) => Run(async c =>
        Row(await ipd.RowAsync("dbo.usp_Api_IpdTpa_HeadsSave", new { c.CompanyId, c.BranchId, c.UserId, AdmissionId = id, r.Heads })));

    [HttpPost("cases/{id:int}/implant")]
    public Task<IActionResult> ImplantSave(int id, [FromBody] IpdTpaImplantRequest r) => Run(async c =>
        Row(await ipd.RowAsync("dbo.usp_Api_IpdTpa_ImplantSave", new { c.CompanyId, c.BranchId, c.UserId, AdmissionId = id, r.ImplantId, r.Remove, r.Name, r.Make,
            r.BatchNo, r.SerialNo, r.Mrp, r.InvoiceNo, r.StickerKept })));

    // ── 2698: more optional parts ──
    [HttpGet("cases/{id:int}/more")]
    public Task<IActionResult> More(int id) => Run(async c => Sets(await ipd.SetsAsync("dbo.usp_Api_IpdTpa_More", new { c.CompanyId, AdmissionId = id }, 5)));

    [HttpPost("cases/{id:int}/doctor-adjust")]
    public Task<IActionResult> DoctorAdjust(int id, [FromBody] IpdTpaDoctorAdjustRequest r) => Run(async c =>
        Row(await ipd.RowAsync("dbo.usp_Api_IpdTpa_DoctorAdjustSave", new { c.CompanyId, c.BranchId, c.UserId, AdmissionId = id, r.AdjustId, r.Action, r.ClaimId, r.DoctorId, r.Amount, r.Reason })));

    [HttpPost("cases/{id:int}/cycle")]
    public Task<IActionResult> Cycle(int id, [FromBody] IpdTpaCycleRequest r) => Run(async c =>
        Row(await ipd.RowAsync("dbo.usp_Api_IpdTpa_CycleSave", new { c.CompanyId, c.BranchId, c.UserId, AdmissionId = id, r.Action, r.PreAuthId, r.Cycles, r.ParentPreAuthId, r.Amount })));

    [HttpPost("claims/{claimId:int}/reopen")]
    public Task<IActionResult> Reopen(int claimId, [FromBody] IpdTpaReopenRequest r) => Run(async c =>
        Row(await ipd.RowAsync("dbo.usp_Api_IpdClaim_Reopen", new { c.CompanyId, c.BranchId, c.UserId, ClaimId = claimId, r.Amount, r.Reason, r.RefNo })));

    [HttpPost("claims/{claimId:int}/secondary")]
    public Task<IActionResult> Secondary(int claimId, [FromBody] IpdTpaSecondaryRequest r) => Run(async c =>
        Row(await ipd.RowAsync("dbo.usp_Api_IpdTpa_SecondaryClaim", new { c.CompanyId, c.BranchId, c.UserId, ClaimId = claimId, r.Amount })));

    [HttpGet("claims/{claimId:int}/file")]
    public Task<IActionResult> ClaimFile(int claimId) => Run(async c => Sets(await ipd.SetsAsync("dbo.usp_Api_IpdTpa_ClaimFile", new { c.CompanyId, c.BranchId, ClaimId = claimId }, 3)));

    [HttpGet("chips")]
    public Task<IActionResult> Chips([FromQuery] int? admissionId) => Run(async c =>
        Sets(await ipd.SetsAsync("dbo.usp_Api_IpdTpa_Chips", new { c.CompanyId, c.BranchId, AdmissionId = admissionId }, 1)));

    [HttpGet("mis")]
    public Task<IActionResult> Mis([FromQuery] DateTime fromDate, [FromQuery] DateTime toDate, [FromQuery] bool allBranches) => Run(async c =>
        Sets(await ipd.SetsAsync("dbo.usp_Api_IpdTpa_Mis", new { c.CompanyId, c.BranchId, FromDate = fromDate.Date, ToDate = toDate.Date, AllBranches = allBranches }, 5)));
}
