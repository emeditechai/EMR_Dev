using System.Security.Claims;
using EMR.Api.Models;
using EMR.Api.Services;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Api.Controllers;

/// <summary>Doctor Master API</summary>
[ApiController]
[Route("api/[controller]")]
[Produces("application/json")]
public class DoctorsController(IDoctorService doctorService, IIpdProcService procs) : ControllerBase
{
    // GET api/doctors/5/history - Doctor Details > Audit History (SQLScripts/2679): every recorded change, newest first.
    // The company comes from the token; the procedure returns nothing for another company's doctor.
    [HttpGet("{id:int}/history")]
    public async Task<IActionResult> History(int id)
    {
        if (!int.TryParse(User.FindFirstValue(System.Security.Claims.ClaimTypes.NameIdentifier), out var userId) || userId <= 0)
            return BadRequest(ApiResponse.Fail("A signed-in user is needed."));
        var companyId = int.TryParse(User.FindFirstValue("CompanyId"), out var c) && c > 0 ? c : 1;
        return Ok(ApiResponse<List<IDictionary<string, object?>>>.Ok(
            await procs.RowsAsync("dbo.usp_Api_Doctor_ChangeHistory", new { CompanyId = companyId, DoctorId = id })));
    }

    // ── GET /api/doctors?branchId=1 ──────────────────────────────────────────

    /// <summary>Get all doctors, optionally filtered by branch and company.</summary>
    [HttpGet]
    [ProducesResponseType(typeof(ApiResponse<PagedResult<DoctorListItem>>), 200)]
    public async Task<IActionResult> GetList(
        [FromQuery] int? companyId,
        [FromQuery] int? branchId,
        [FromQuery] string? searchQuery = null,
        [FromQuery] int pageNumber = 1,
        [FromQuery] int pageSize = 10)
    {
        var data = await doctorService.GetListAsync(companyId, branchId, searchQuery, pageNumber, pageSize);
        return Ok(ApiResponse<PagedResult<DoctorListItem>>.Ok(data));
    }

    // GET api/doctors/paged - Doctor Master list paged and filtered on the server (SQLScripts/2315)
    [HttpGet("paged")]
    [ProducesResponseType(typeof(ApiResponse<DoctorPagedList>), 200)]
    public async Task<IActionResult> GetPagedList(
        [FromQuery] int? companyId, [FromQuery] int? branchId, [FromQuery] string? search = null, [FromQuery] string? status = null,
        [FromQuery] string? referral = null, [FromQuery] string? speciality = null, [FromQuery] string? department = null,
        [FromQuery] int? doctorId = null, [FromQuery] int pageNumber = 1, [FromQuery] int pageSize = 25, [FromQuery] string? deptType = null)
    {
        var data = await doctorService.GetPagedListAsync(companyId, branchId, search?.Trim(),
            Status(status), Referral(referral),
            speciality?.Trim(), department?.Trim(), doctorId, pageNumber, pageSize, deptType?.Trim().ToUpperInvariant());
        return Ok(ApiResponse<DoctorPagedList>.Ok(data));
    }

    // GET api/doctors/export - every doctor matching the Doctor Master filters, with their fees (Excel / CSV download, 2668)
    [HttpGet("export")]
    [ProducesResponseType(typeof(ApiResponse<DoctorExport>), 200)]
    public async Task<IActionResult> Export(
        [FromQuery] int? companyId, [FromQuery] int? branchId, [FromQuery] string? search = null, [FromQuery] string? status = null,
        [FromQuery] string? referral = null, [FromQuery] string? speciality = null, [FromQuery] string? department = null,
        [FromQuery] int? doctorId = null, [FromQuery] string? deptType = null)
    {
        var data = await doctorService.ExportAsync(companyId, branchId, search?.Trim(), Status(status), Referral(referral),
            speciality?.Trim(), department?.Trim(), doctorId, deptType?.Trim().ToUpperInvariant());
        return Ok(ApiResponse<DoctorExport>.Ok(data));
    }

    // the list's status filter: active / inactive / suspended (2484); referral: yes / no
    private static string? Status(string? s) => s?.Trim().ToLowerInvariant() is "active" or "inactive" or "suspended" ? s.Trim().ToLowerInvariant() : null;
    private static string? Referral(string? s) => s?.Trim().ToLowerInvariant() is "yes" or "no" ? s.Trim().ToLowerInvariant() : null;

    // ── GET /api/doctors/5 ───────────────────────────────────────────────────

    /// <summary>Get a single doctor by ID.</summary>
    [HttpGet("{id:int}")]
    [ProducesResponseType(typeof(ApiResponse<DoctorDetail>), 200)]
    [ProducesResponseType(typeof(ApiResponse<object>), 404)]
    public async Task<IActionResult> GetById(int id, [FromQuery] int? branchId, [FromQuery] int? companyId = null)
    {
        var data = await doctorService.GetByIdAsync(id, branchId, companyId);
        if (data is null)
            return NotFound(ApiResponse<object>.Fail($"Doctor {id} not found."));
        return Ok(ApiResponse<DoctorDetail>.Ok(data));
    }


    // ── POST /api/doctors ────────────────────────────────────────────────────

    /// <summary>Create a new doctor.</summary>
    [HttpPost]
    [ProducesResponseType(typeof(ApiResponse<object>), 201)]
    [ProducesResponseType(typeof(ApiResponse<object>), 400)]
    public async Task<IActionResult> Create([FromBody] DoctorCreateRequest request)
    {
        if (!ModelState.IsValid)
            return BadRequest(ApiResponse<object>.Fail("Invalid request data."));

        var newId = await doctorService.CreateAsync(request);
        return CreatedAtAction(nameof(GetById), new { id = newId },
            ApiResponse<object>.Ok(new { DoctorId = newId }, "Doctor created successfully."));
    }

    // ── PUT /api/doctors/5 ───────────────────────────────────────────────────

    /// <summary>Update an existing doctor.</summary>
    [HttpPut("{id:int}")]
    [ProducesResponseType(typeof(ApiResponse<object>), 200)]
    [ProducesResponseType(typeof(ApiResponse<object>), 404)]
    public async Task<IActionResult> Update(int id, [FromBody] DoctorUpdateRequest request)
    {
        if (id != request.DoctorId)
            return BadRequest(ApiResponse<object>.Fail("Route id and body DoctorId must match."));

        var updated = await doctorService.UpdateAsync(request);
        if (!updated)
            return NotFound(ApiResponse<object>.Fail($"Doctor {id} not found."));

        return Ok(ApiResponse<object>.Ok(new { DoctorId = id }, "Doctor updated successfully."));
    }

    // ── GET /api/doctors/linked ───────────────────────────────────────────────

    /// <summary>Get the doctor linked to the current user context.</summary>
    [HttpGet("linked")]
    [ProducesResponseType(typeof(ApiResponse<DoctorListItem>), 200)]
    [ProducesResponseType(typeof(ApiResponse<object>), 404)]
    public async Task<IActionResult> GetLinkedDoctor([FromQuery] int userId, [FromQuery] string? email, [FromQuery] string? displayName)
    {
        var doc = await doctorService.GetLinkedDoctorAsync(userId, email, displayName);
        if (doc is null)
            return NotFound(ApiResponse<object>.Fail("No linked doctor found for the given user."));
        return Ok(ApiResponse<DoctorListItem>.Ok(doc));
    }
}
