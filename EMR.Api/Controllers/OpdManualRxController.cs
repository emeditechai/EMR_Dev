using System.Security.Claims;
using EMR.Api.Models;
using EMR.Api.Services;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;

namespace EMR.Api.Controllers;

public record OpdManualRxSaveRequest(int Version, string? Notes, string? Medicines, string? Tests, string? Files);
public record OpdManualRxRemoveFileRequest(string? Reason);

/// <summary>
/// OPD > OPD Manual Prescription Upload (SQLScripts/2606): Completed OPD bills of the branch, the uploaded prescription
/// files, and the prescribed medicines and lab tests. Company, branch and user come from the token; the procedures check
/// the bill (branch, active, Completed) on every call. Rule errors of the procedures (52601-52639) come back as 400 with
/// their message.
/// </summary>
[ApiController]
[Route("api/opd-manual-rx")]
[Produces("application/json")]
public class OpdManualRxController(IIpdProcService db) : ControllerBase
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
        if (Caller() is not { } c) return BadRequest(ApiResponse.Fail("OPD Manual Prescription needs a signed-in user with a selected branch."));
        try { return await work(c); }
        catch (SqlException ex) when (ex.Number >= 50000) { return BadRequest(ApiResponse.Fail(ex.Message)); }
    }

    [HttpGet("bills")]
    public Task<IActionResult> Bills([FromQuery] DateTime? from, [FromQuery] DateTime? to, [FromQuery] string? search,
        [FromQuery] int? doctorId, [FromQuery] string? rxState) => Run(async c =>
        Sets(await db.SetsAsync("dbo.usp_Api_OpdManualRx_Bills", new
        {
            c.CompanyId, c.BranchId, FromDate = from?.Date, ToDate = to?.Date, Search = search,
            DoctorId = doctorId is > 0 ? doctorId : null, RxState = rxState
        }, 2)));

    [HttpGet("bills/{id:int}")]
    public Task<IActionResult> Get(int id) => Run(async c =>
        Sets(await db.SetsAsync("dbo.usp_Api_OpdManualRx_Get", new { c.CompanyId, c.BranchId, OPDServiceId = id }, 4)));

    [HttpPost("bills/{id:int}")]
    public Task<IActionResult> Save(int id, [FromBody] OpdManualRxSaveRequest r) => Run(async c =>
        Row(await db.RowAsync("dbo.usp_Api_OpdManualRx_Save", new
        {
            c.CompanyId, c.BranchId, c.UserId, OPDServiceId = id, r.Version, r.Notes, r.Medicines, r.Tests, r.Files
        })));

    [HttpGet("files/{fileId:int}")]
    public Task<IActionResult> File(int fileId) => Run(async c =>
        Row(await db.RowAsync("dbo.usp_Api_OpdManualRx_File", new { c.CompanyId, c.BranchId, FileId = fileId })));

    [HttpPost("files/{fileId:int}/remove")]
    public Task<IActionResult> RemoveFile(int fileId, [FromBody] OpdManualRxRemoveFileRequest r) => Run(async c =>
        Row(await db.RowAsync("dbo.usp_Api_OpdManualRx_RemoveFile", new { c.CompanyId, c.BranchId, c.UserId, FileId = fileId, r.Reason })));

    [HttpGet("medicines")]
    public Task<IActionResult> Medicines([FromQuery] string? search) => Run(async c =>
        Rows(await db.RowsAsync("dbo.usp_Api_OpdManualRx_SearchMedicines", new { c.CompanyId, Search = search })));

    [HttpGet("tests")]
    public Task<IActionResult> Tests([FromQuery] string? search) => Run(async c =>
        Rows(await db.RowsAsync("dbo.usp_Api_OpdManualRx_SearchTests", new { c.CompanyId, Search = search })));
}
