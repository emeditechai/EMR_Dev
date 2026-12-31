using EMR.Api.Models;
using EMR.Api.Services;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Api.Controllers;

// Agent endpoints (orders by barcode, message upload) and the result-review / raw-message screens.
[ApiController]
[Route("api/lab/analyzer-interface")]
public class AnalyzerInterfaceController(IAnalyzerInterfaceService service) : AnalyzerInterfaceControllerBase
{
    [HttpGet("agent/orders")]
    public Task<IActionResult> Orders([FromQuery] int connectionId, [FromQuery] string barcode) => Run(async () =>
        string.IsNullOrWhiteSpace(barcode)
            ? BadRequest(new { message = "Barcode is required." })
            : Ok(await service.GetOrdersByBarcodeAsync(connectionId, barcode.Trim())));

    [HttpPost("agent/messages")]
    public Task<IActionResult> SaveMessage([FromBody] AnalyzerSaveMessageRequest request) => Run(async () =>
    {
        if (request.AgentMessageGuid == Guid.Empty) return BadRequest(new { message = "AgentMessageGuid is required." });
        if (string.IsNullOrEmpty(request.MessageText)) return BadRequest(new { message = "MessageText is required." });
        return Ok(await service.SaveMessageAsync(request));
    });

    [HttpGet("results")]
    public async Task<IActionResult> Results([FromQuery] int companyId, [FromQuery] int? branchId, [FromQuery] int? connectionId,
        [FromQuery] string? status, [FromQuery] string? search, [FromQuery] DateTime? from, [FromQuery] DateTime? to,
        [FromQuery] int page = 1, [FromQuery] int pageSize = 50)
        => Ok(await service.GetResultsAsync(companyId, branchId, connectionId, status, search, from, to, page, pageSize));

    [HttpGet("results/{id:long}")]
    public async Task<IActionResult> Result(long id)
    {
        var item = await service.GetResultAsync(id);
        return item is null ? NotFound(new { message = $"Result #{id} not found." }) : Ok(item);
    }

    [HttpPost("results/{id:long}/reject")]
    public Task<IActionResult> Reject(long id, [FromBody] AnalyzerResultRejectRequest request) => Run(async () =>
    {
        await service.RejectResultAsync(id, request);
        return Ok(new { message = "Result rejected." });
    });

    [HttpPost("connections/{connectionId:int}/reprocess")]
    public Task<IActionResult> Reprocess(int connectionId) => Run(async () => Ok(await service.ReprocessAsync(connectionId)));

    [HttpGet("messages")]
    public async Task<IActionResult> Messages([FromQuery] int companyId, [FromQuery] int? branchId, [FromQuery] int? connectionId,
        [FromQuery] string? direction, [FromQuery] string? parseStatus, [FromQuery] DateTime? from, [FromQuery] DateTime? to,
        [FromQuery] int page = 1, [FromQuery] int pageSize = 50)
        => Ok(await service.GetMessagesAsync(companyId, branchId, connectionId, direction, parseStatus, from, to, page, pageSize));

    [HttpGet("messages/{id:long}")]
    public async Task<IActionResult> Message(long id)
    {
        var item = await service.GetMessageAsync(id);
        return item is null ? NotFound(new { message = $"Message #{id} not found." }) : Ok(item);
    }
}
