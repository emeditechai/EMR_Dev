using System;
using System.Threading.Tasks;
using Microsoft.AspNetCore.Mvc;
using EMR.Api.Models;
using EMR.Api.Services;

namespace EMR.Api.Controllers
{
    [ApiController]
    [Route("api/[controller]")]
    public class LabReportingController(ILabReportingService labReportingService) : ControllerBase
    {
        [HttpGet("headers")]
        public async Task<IActionResult> GetHeaderList(
            [FromQuery] int branchId,
            [FromQuery] DateTime? fromDate,
            [FromQuery] DateTime? toDate,
            [FromQuery] string? dateFilterType = "BookingDate",
            [FromQuery] string? statusFilter = "All",
            [FromQuery] string? search = null,
            [FromQuery] int? departmentId = null,
            [FromQuery] int? categoryId = null,
            [FromQuery] int? subCategoryId = null,
            [FromQuery] bool restrictDepartments = false,
            [FromQuery] string? allowedDepartmentIds = null,
            [FromQuery] string? reportingType = "Numeric",
            [FromQuery] string? patientSource = null)
        {
            if (branchId <= 0) return BadRequest("BranchId is required.");

            if (toDate.HasValue && toDate.Value.TimeOfDay == TimeSpan.Zero)
            {
                toDate = toDate.Value.Date.AddDays(1).AddSeconds(-1);
            }

            var result = await labReportingService.GetHeaderListAsync(
                branchId, fromDate, toDate, dateFilterType, statusFilter, search, departmentId, categoryId, subCategoryId,
                // Department Access of the user: restricted with no ids means "no department" (nothing listed)
                restrictDepartments ? (allowedDepartmentIds ?? string.Empty) : null,
                reportingType, patientSource);
            return Ok(result);
        }

        [HttpGet("detail/{labOrderId}")]
        public async Task<IActionResult> GetDetail(int labOrderId, [FromQuery] int? branchId = null, [FromQuery] string? reportingType = "Numeric")
        {
            if (labOrderId <= 0) return BadRequest("Valid LabOrderId is required.");

            var result = await labReportingService.GetDetailAsync(labOrderId, branchId, reportingType);
            if (result == null) return NotFound("Lab Order reporting details not found.");

            return Ok(result);
        }

        [HttpGet("signoff-panel/{labOrderId:int}")]
        public async Task<IActionResult> GetSignoffPanel(int labOrderId, [FromQuery] int? branchId = null, [FromQuery] int? departmentId = null, [FromQuery] string? reportingType = null)
        {
            if (labOrderId <= 0) return BadRequest("Valid LabOrderId is required.");
            return Ok(await labReportingService.GetSignoffPanelAsync(labOrderId, branchId, departmentId, reportingType));
        }

        public class RecordEntryApprovalRequest
        {
            public int LabOrderId { get; set; }
            public List<long> SampleCollectionIds { get; set; } = [];
            public int UserId { get; set; }
            public int? BranchId { get; set; }
        }

        [HttpPost("record-entry-approval")]
        public async Task<IActionResult> RecordEntryApproval([FromBody] RecordEntryApprovalRequest request)
        {
            if (request == null || request.LabOrderId <= 0 || request.UserId <= 0)
                return BadRequest(new { message = "LabOrderId and UserId are required." });

            var count = await labReportingService.RecordEntryApprovalAsync(
                request.LabOrderId, request.SampleCollectionIds, request.UserId, request.BranchId);
            return Ok(new { recordedCount = count });
        }

        [HttpGet("statuses")]
        public async Task<IActionResult> GetStatuses()
        {
            var result = await labReportingService.GetStatusesAsync();
            return Ok(result);
        }

        [HttpGet("activity-history/{labOrderId}")]
        public async Task<IActionResult> GetActivityHistory(int labOrderId)
        {
            if (labOrderId <= 0) return BadRequest("Valid LabOrderId is required.");

            var result = await labReportingService.GetActivityHistoryAsync(labOrderId);
            return Ok(result);
        }

        [HttpGet("print-meta/{labOrderId}")]
        public async Task<IActionResult> GetPrintMeta(int labOrderId)
        {
            if (labOrderId <= 0) return BadRequest("Valid LabOrderId is required.");

            var result = await labReportingService.GetPrintMetaAsync(labOrderId);
            return Ok(result);
        }

        [HttpPost("save-entry")]
        public async Task<IActionResult> SaveEntry([FromBody] SaveLabReportingRequestDto request)
        {
            if (request.LabOrderId <= 0)
                return BadRequest("Valid LabOrderId is required.");
            if (request.ReportStatusId <= 0)
                return BadRequest("Valid ReportStatusId is required.");

            var userIdClaim = User.FindFirst("UserId")?.Value;
            int userId = int.TryParse(userIdClaim, out var uid) ? uid : 1;

            try
            {
                int count = await labReportingService.SaveEntryAsync(request, userId);
                return Ok(new { isSuccess = true, count });
            }
            catch (Exception ex)
            {
                return StatusCode(500, new { isSuccess = false, message = ex.Message });
            }
        }

        [HttpPost("update-sample-status")]
        public async Task<IActionResult> UpdateSampleStatus([FromBody] UpdateLabSampleStatusRequestDto request)
        {
            if (request == null || request.LabOrderId <= 0 || request.CollectionStatusId <= 0)
                return BadRequest("Invalid request parameters.");

            var userIdClaim = User.FindFirst("UserId")?.Value;
            int userId = int.TryParse(userIdClaim, out var uid) ? uid : 1;

            try
            {
                int count = await labReportingService.UpdateSampleStatusAsync(request, userId);
                return Ok(new { isSuccess = true, count });
            }
            catch (Exception ex)
            {
                return StatusCode(500, new { isSuccess = false, message = ex.Message });
            }
        }
    }
}
