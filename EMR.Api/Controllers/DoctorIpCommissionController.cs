using EMR.Api.Models;
using EMR.Api.Services;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Api.Controllers;

[ApiController]
[Route("api/doctor-ip-commission")]
[Produces("application/json")]
public class DoctorIpCommissionController(IDoctorIpCommissionService service) : ControllerBase
{
    [HttpGet]
    public async Task<IActionResult> GetList([FromQuery] int? branchId, [FromQuery] int? doctorId,
        [FromQuery] DateTime? fromDate, [FromQuery] DateTime? toDate, [FromQuery] int? companyId, [FromQuery] bool agent = false)
        => Ok(ApiResponse<IEnumerable<DoctorIpCommissionListItem>>.Ok(
            await service.GetListAsync(branchId, doctorId, fromDate, toDate, companyId, agent)));

    [HttpGet("{id:long}")]
    public async Task<IActionResult> GetDetail(long id, [FromQuery] bool agent = false)
    {
        var item = await service.GetDetailAsync(id, agent);
        return item == null
            ? NotFound(ApiResponse<object>.Fail("Commission record not found."))
            : Ok(ApiResponse<DoctorIpCommissionDetail>.Ok(item));
    }

    [HttpGet("pending")]
    public async Task<IActionResult> GetPending([FromQuery] int branchId, [FromQuery] int? doctorId,
        [FromQuery] DateTime? fromDate, [FromQuery] DateTime? toDate, [FromQuery] int? companyId, [FromQuery] bool agent = false)
        => Ok(ApiResponse<IEnumerable<DoctorIpCommissionPendingItem>>.Ok(
            await service.GetPendingAsync(branchId, doctorId, fromDate, toDate, companyId, agent)));

    [HttpGet("pending-tests")]
    public async Task<IActionResult> GetPendingTests([FromQuery] int branchId, [FromQuery] int doctorId,
        [FromQuery] DateTime fromDate, [FromQuery] DateTime toDate, [FromQuery] int? companyId, [FromQuery] bool agent = false)
        => Ok(ApiResponse<IEnumerable<DoctorIpCommissionPendingTest>>.Ok(
            await service.GetPendingTestsAsync(branchId, doctorId, fromDate, toDate, companyId, agent)));

    [HttpPost("omit")]
    public async Task<IActionResult> SetOmitted([FromBody] DoctorIpCommissionOmitRequest req)
    {
        try
        {
            return Ok(ApiResponse<DoctorIpCommissionOmitResult>.Ok(await service.SetOmittedAsync(req), "Test selection saved."));
        }
        catch (Exception ex)
        {
            return BadRequest(ApiResponse<object>.Fail(ex.Message));
        }
    }

    [HttpPost("paid")]
    public async Task<IActionResult> SetPaid([FromBody] DoctorIpCommissionSetPaidRequest req)
    {
        try
        {
            return Ok(ApiResponse<DoctorIpCommissionSetPaidResult>.Ok(await service.SetPaidAsync(req), "Commission payment saved."));
        }
        catch (Exception ex)
        {
            return BadRequest(ApiResponse<object>.Fail(ex.Message));
        }
    }

    [HttpPost("calculate")]
    public async Task<IActionResult> Calculate([FromBody] DoctorIpCommissionCalculateRequest req)
    {
        try
        {
            var results = await service.CalculateAsync(req);
            return Ok(ApiResponse<IEnumerable<DoctorIpCommissionCalculateResult>>.Ok(results, "Commission calculated successfully."));
        }
        catch (Exception ex)
        {
            return BadRequest(ApiResponse<object>.Fail(ex.Message));
        }
    }

    [HttpGet("due-schedules")]
    public async Task<IActionResult> GetDueSchedules([FromQuery] DateTime? today, [FromQuery] int? branchId, [FromQuery] bool agent = false)
        => Ok(ApiResponse<IEnumerable<DoctorIpCommissionDueSchedule>>.Ok(
            await service.GetDueSchedulesAsync(today ?? DateTime.Today, branchId, agent)));
}
