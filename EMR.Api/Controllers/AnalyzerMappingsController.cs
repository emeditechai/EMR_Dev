using EMR.Api.Models;
using EMR.Api.Services;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Api.Controllers;

[ApiController]
[Route("api/lab/analyzer-test-mappings")]
public class AnalyzerMappingsController(IAnalyzerInterfaceService service) : AnalyzerInterfaceControllerBase
{
    [HttpGet]
    public async Task<IActionResult> GetList([FromQuery] int connectionId, [FromQuery] string? search, [FromQuery] bool? status)
        => Ok(await service.GetMappingsAsync(connectionId, search, status));

    [HttpGet("{id:int}")]
    public async Task<IActionResult> GetById(int id)
    {
        var item = await service.GetMappingAsync(id);
        return item is null ? NotFound(new { message = $"Mapping #{id} not found." }) : Ok(item);
    }

    [HttpGet("investigations")]
    public async Task<IActionResult> Investigations([FromQuery] int connectionId, [FromQuery] string? search)
        => Ok(await service.SearchInvestigationsAsync(connectionId, search));

    [HttpPost]
    public Task<IActionResult> Create([FromBody] AnalyzerMappingSaveRequest request) => Run(async () =>
    {
        request.Mapping_Id = 0;
        return Ok(new { id = await service.SaveMappingAsync(request), message = "Mapping saved." });
    });

    [HttpPut("{id:int}")]
    public Task<IActionResult> Update(int id, [FromBody] AnalyzerMappingSaveRequest request) => Run(async () =>
    {
        request.Mapping_Id = id;
        return Ok(new { id = await service.SaveMappingAsync(request), message = "Mapping updated." });
    });

    [HttpDelete("{id:int}")]
    public async Task<IActionResult> Delete(int id, [FromQuery] int? userId)
        => await service.DeleteMappingAsync(id, userId)
            ? Ok(new { message = "Mapping deleted." })
            : NotFound(new { message = $"Mapping #{id} not found." });

    // Bulk: validateOnly=true previews the outcome of every row, false applies the valid ones.
    [HttpPost("bulk")]
    public Task<IActionResult> Bulk([FromBody] AnalyzerMappingBulkRequest request) => Run(async () =>
        Ok(await service.BulkMappingsAsync(request)));

    [HttpPost("copy")]
    public Task<IActionResult> Copy([FromBody] AnalyzerMappingCopyRequest request) => Run(async () =>
        Ok(await service.CopyMappingsAsync(request)));
}
