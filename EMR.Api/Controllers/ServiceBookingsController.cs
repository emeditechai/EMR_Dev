using EMR.Api.Models;
using EMR.Api.Services;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Api.Controllers;

[ApiController]
[Route("api/servicebookings")]
public class ServiceBookingsController(IServiceBookingService svc) : ControllerBase
{
    // GET /api/servicebookings?branchId=1&fromDate=2026-03-04&toDate=2026-03-04&page=1&pageSize=10&search=
    [HttpGet]
    public async Task<IActionResult> GetPaged(
        [FromQuery] int?    branchId   = null,
        [FromQuery] string? fromDate   = null,
        [FromQuery] string? toDate     = null,
        [FromQuery] int     page       = 1,
        [FromQuery] int     pageSize   = 10,
        [FromQuery] string? search     = null,
        [FromQuery] string? paymentStatus = null)
    {
        if (page < 1) page = 1;
        if (pageSize is < 1 or > 200) pageSize = 10;

        DateTime? from = DateTime.TryParse(fromDate, out var fd) ? fd : null;
        DateTime? to   = DateTime.TryParse(toDate,   out var td) ? td : null;

        var result = await svc.GetPagedAsync(branchId, from, to, page, pageSize, search?.Trim(), paymentStatus?.Trim().ToUpperInvariant() is "DUE" or "PARTIAL" or "PAID" or "PCAN" or "FCAN" ? paymentStatus.Trim().ToUpperInvariant() : null);
        return Ok(ApiResponse<ServiceBookingPagedResult>.Ok(result));
    }

    // GET /api/servicebookings/{id}
    [HttpGet("{id:int}")]
    public async Task<IActionResult> GetById(int id)
    {
        var detail = await svc.GetByIdAsync(id);
        if (detail is null)
            return NotFound(ApiResponse<ServiceBookingDetail>.Fail($"Service booking {id} not found."));

        return Ok(ApiResponse<ServiceBookingDetail>.Ok(detail));
    }

    // GET /api/servicebookings/{id}/prescription-pad?branchId=1 - the doctor prescription pad of a visit (SQLScripts/2527)
    [HttpGet("{id:int}/prescription-pad")]
    public async Task<IActionResult> GetPrescriptionPad(int id, [FromQuery] int? branchId = null)
    {
        var pad = await svc.GetPrescriptionPadAsync(id, branchId);
        if (pad is null)
            return NotFound(ApiResponse<PrescriptionPadInfo>.Fail($"Service booking {id} not found."));
        return Ok(ApiResponse<PrescriptionPadInfo>.Ok(pad));
    }

    // PUT /api/servicebookings/{id}/status?status=Completed&userId=1
    [HttpPut("{id:int}/status")]
    public async Task<IActionResult> UpdateStatus(int id, [FromQuery] string status, [FromQuery] int userId = 0)
    {
        if (string.IsNullOrWhiteSpace(status))
            return BadRequest(ApiResponse<bool>.Fail("Status is required."));

        var success = await svc.UpdateStatusAsync(id, status, userId);
        if (!success)
            return NotFound(ApiResponse<bool>.Fail($"Service booking {id} not found or update failed."));

        return Ok(ApiResponse<bool>.Ok(true, "Status updated successfully."));
    }

    // GET /api/servicebookings/doctor-queue?branchId=1&doctorId=2&date=2026-03-04[&toDate=2026-03-10]
    // toDate (SQLScripts/2715): the queue from date to toDate (Doctor Dashboard From / To filter)
    [HttpGet("doctor-queue")]
    public async Task<IActionResult> GetDoctorQueue(
        [FromQuery] int branchId,
        [FromQuery] int? doctorId = null,
        [FromQuery] string? date = null,
        [FromQuery] string? toDate = null)
    {
        DateTime? parsedDate = DateTime.TryParse(date, out var d) ? d : null;
        DateTime? parsedTo = parsedDate.HasValue && DateTime.TryParse(toDate, out var t) && t.Date >= parsedDate.Value.Date ? t : null;
        var result = await svc.GetDoctorDashboardQueueAsync(branchId, doctorId, parsedDate, parsedTo);
        return Ok(ApiResponse<DoctorDashboardQueueResult>.Ok(result));
    }
}
