using System.Security.Claims;
using EMR.Api.Models;
using EMR.Api.Services;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Api.Controllers;

public record IpdNurseAssignRequest(int NurseUserId, string BedIds, DateTime FromDate, DateTime ToDate, int? ShiftId, string? Remarks);
public record IpdNurseEndRequest(int AssignmentId, DateTime EndDate);
public record IpdNurseCancelRequest(int AssignmentId, string? Reason);
public record IpdNurseCopyRequest(DateTime SourceDate, DateTime FromDate, DateTime ToDate, int? WardId);

/// <summary>
/// IPD > Nurse Assignment (SQLScripts/2657): nurses given one or many beds for a date or a date range, for a shift or the
/// whole day. Company, branch and user come from the caller's token.
/// </summary>
[ApiController]
[Route("api/ipd/nurses")]
[Produces("application/json")]
public class IpdNurseController(IIpdProcService ipd) : ControllerBase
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

    [HttpGet("lookups")]
    public Task<IActionResult> Lookups() => Run(async c => Sets(await ipd.SetsAsync("dbo.usp_Api_IpdNurse_Lookups", new { c.CompanyId, c.BranchId }, 3)));

    [HttpGet("board")]
    public Task<IActionResult> Board([FromQuery] DateTime? date, [FromQuery] int? wardId, [FromQuery] int? shiftId) => Run(async c =>
        Sets(await ipd.SetsAsync("dbo.usp_Api_IpdNurse_Board", new { c.CompanyId, c.BranchId, Date = (date ?? DateTime.Today).Date, WardId = wardId, ShiftId = shiftId }, 2)));

    [HttpGet("list")]
    public Task<IActionResult> List([FromQuery] DateTime? fromDate, [FromQuery] DateTime? toDate, [FromQuery] int? nurseUserId, [FromQuery] int? wardId,
        [FromQuery] bool includeCancelled = false) => Run(async c =>
        Sets(await ipd.SetsAsync("dbo.usp_Api_IpdNurse_List", new
        {
            c.CompanyId, c.BranchId, FromDate = (fromDate ?? DateTime.Today).Date, ToDate = (toDate ?? DateTime.Today.AddDays(7)).Date,
            NurseUserId = nurseUserId, WardId = wardId, IncludeCancelled = includeCancelled
        }, 1)));

    [HttpPost("assign")]
    public Task<IActionResult> Assign([FromBody] IpdNurseAssignRequest r) => Run(async c =>
        Row(await ipd.RowAsync("dbo.usp_Api_IpdNurse_Assign", new { c.CompanyId, c.BranchId, c.UserId, r.NurseUserId, r.BedIds, FromDate = r.FromDate.Date, ToDate = r.ToDate.Date, r.ShiftId, r.Remarks })));

    [HttpPost("end")]
    public Task<IActionResult> End([FromBody] IpdNurseEndRequest r) => Run(async c =>
        Row(await ipd.RowAsync("dbo.usp_Api_IpdNurse_End", new { c.CompanyId, c.BranchId, c.UserId, r.AssignmentId, EndDate = r.EndDate.Date })));

    [HttpPost("cancel")]
    public Task<IActionResult> Cancel([FromBody] IpdNurseCancelRequest r) => Run(async c =>
        Row(await ipd.RowAsync("dbo.usp_Api_IpdNurse_Cancel", new { c.CompanyId, c.BranchId, c.UserId, r.AssignmentId, r.Reason })));

    [HttpPost("copy")]
    public Task<IActionResult> Copy([FromBody] IpdNurseCopyRequest r) => Run(async c =>
        Row(await ipd.RowAsync("dbo.usp_Api_IpdNurse_Copy", new { c.CompanyId, c.BranchId, c.UserId, SourceDate = r.SourceDate.Date, FromDate = r.FromDate.Date, ToDate = r.ToDate.Date, r.WardId })));
}
