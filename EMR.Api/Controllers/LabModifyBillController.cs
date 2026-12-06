using System.Security.Claims;
using EMR.Api.Models;
using EMR.Api.Services;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;

namespace EMR.Api.Controllers;

public record LabModifyRefDoctorRequest(int? RefDoctorId, string? Reason);

/// <summary>
/// LAB > Modify Lab Bill (SQLScripts/2608): changes to a LAB bill after billing - the referral doctor, until the bill's
/// Doctor IP commission is calculated. Company, branch and user come from the token; the procedures check every rule.
/// Rule errors (52640-52659) come back as 400 with their message.
/// </summary>
[ApiController]
[Route("api/lab-modify-bill")]
[Produces("application/json")]
public class LabModifyBillController(IIpdProcService db) : ControllerBase
{
    private IActionResult Row(IDictionary<string, object?>? row) => Ok(ApiResponse<IDictionary<string, object?>?>.Ok(row));
    private IActionResult Rows(List<IDictionary<string, object?>> rows) => Ok(ApiResponse<List<IDictionary<string, object?>>>.Ok(rows));
    private IActionResult Sets(List<List<IDictionary<string, object?>>> sets) => Ok(ApiResponse<List<List<IDictionary<string, object?>>>>.Ok(sets));

    private (int CompanyId, int BranchId, int UserId)? Caller()
    {
        if (!int.TryParse(User.FindFirstValue(ClaimTypes.NameIdentifier), out var userId) || userId <= 0) return null;
        if (!int.TryParse(User.FindFirstValue("BranchId"), out var branchId) || branchId <= 0) return null;
        var companyId = int.TryParse(User.FindFirstValue("CompanyId"), out var c) && c > 0 ? c : 1;
        return (companyId, branchId, userId);
    }

    private async Task<IActionResult> Run(Func<(int CompanyId, int BranchId, int UserId), Task<IActionResult>> work)
    {
        if (Caller() is not { } c) return BadRequest(ApiResponse.Fail("Modify Lab Bill needs a signed-in user with a selected branch."));
        try { return await work(c); }
        catch (SqlException ex) when (ex.Number >= 50000) { return BadRequest(ApiResponse.Fail(ex.Message)); }
    }

    [HttpGet("bills")]
    public Task<IActionResult> Bills([FromQuery] DateTime? from, [FromQuery] DateTime? to, [FromQuery] string? search, [FromQuery] int? refDoctorId,
        [FromQuery] string? state) => Run(async c =>
        Rows(await db.RowsAsync("dbo.usp_Api_LabModifyBill_List", new
        {
            c.CompanyId, c.BranchId, FromDate = from?.Date, ToDate = to?.Date, Search = search, RefDoctorId = refDoctorId is >= 0 ? refDoctorId : null, State = state
        })));

    [HttpGet("bills/{id:int}")]
    public Task<IActionResult> Get(int id) => Run(async c =>
        Sets(await db.SetsAsync("dbo.usp_Api_LabModifyBill_Get", new { c.CompanyId, c.BranchId, LabOrderId = id }, 3)));

    [HttpPost("bills/{id:int}/ref-doctor")]
    public Task<IActionResult> SetRefDoctor(int id, [FromBody] LabModifyRefDoctorRequest r) => Run(async c =>
        Row(await db.RowAsync("dbo.usp_Api_LabModifyBill_SetRefDoctor", new
        {
            c.CompanyId, c.BranchId, c.UserId, LabOrderId = id, RefDoctorId = r.RefDoctorId is > 0 ? r.RefDoctorId : null, r.Reason
        })));

    [HttpGet("doctors")]
    public Task<IActionResult> Doctors() => Run(async c =>
        Rows(await db.RowsAsync("dbo.usp_Api_LabModifyBill_Doctors", new { c.CompanyId, c.BranchId })));
}
