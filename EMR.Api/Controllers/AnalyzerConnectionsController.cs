using EMR.Api.Models;
using EMR.Api.Services;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Api.Controllers;

[ApiController]
[Route("api/lab/analyzer-connections")]
public class AnalyzerConnectionsController(IAnalyzerInterfaceService service) : AnalyzerInterfaceControllerBase
{
    [HttpGet]
    public async Task<IActionResult> GetList([FromQuery] int companyId, [FromQuery] int? branchId, [FromQuery] bool? status, [FromQuery] string? search)
        => Ok(await service.GetConnectionsAsync(companyId, branchId, status, search));

    [HttpGet("{id:int}")]
    public async Task<IActionResult> GetById(int id)
    {
        var item = await service.GetConnectionAsync(id);
        return item is null ? NotFound(new { message = $"Connection #{id} not found." }) : Ok(item);
    }

    [HttpGet("analyzer-options")]
    public async Task<IActionResult> AnalyzerOptions([FromQuery] int companyId)
        => Ok(await service.GetAnalyzerOptionsAsync(companyId));

    [HttpPost]
    public Task<IActionResult> Create([FromBody] AnalyzerConnectionSaveRequest request) => Run(async () =>
    {
        request.Connection_Id = 0;
        var id = await service.SaveConnectionAsync(request);
        return Ok(new { id, message = "Connection created successfully." });
    });

    [HttpPut("{id:int}")]
    public Task<IActionResult> Update(int id, [FromBody] AnalyzerConnectionSaveRequest request) => Run(async () =>
    {
        request.Connection_Id = id;
        await service.SaveConnectionAsync(request);
        return Ok(new { id, message = "Connection updated successfully." });
    });

    [HttpPost("{id:int}/toggle-status")]
    public async Task<IActionResult> ToggleStatus(int id, [FromQuery] int? userId)
    {
        var status = await service.ToggleConnectionStatusAsync(id, userId);
        return status is null ? NotFound(new { message = $"Connection #{id} not found." }) : Ok(new { status = status.Value });
    }

    [HttpDelete("{id:int}")]
    public async Task<IActionResult> Delete(int id, [FromQuery] int? userId)
        => await service.DeleteConnectionAsync(id, userId)
            ? Ok(new { message = "Connection deleted successfully." })
            : NotFound(new { message = $"Connection #{id} not found." });

    [HttpPost("{id:int}/copy-to-branch")]
    public Task<IActionResult> CopyToBranch(int id, [FromBody] AnalyzerConnectionCopyRequest request) => Run(async () =>
        Ok(await service.CopyConnectionToBranchAsync(id, request)));
}
