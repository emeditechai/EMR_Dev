using System.Security.Claims;
using Dapper;
using EMR.Api.Models;
using EMR.Api.Services;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Api.Controllers;

/// <summary>
/// Reports > IPD (SQLScripts/2586-2587, as Reports > Pharmacy). Each report is one stored procedure answering three result sets:
/// tiles, the requested page of rows (pageSize 0 = all rows, for export) and totals with TotalRows. Only the reports listed here
/// can be run. The company comes from the token; the branch is the one EMR.Web asks for (null = all branches, Super Admin only).
/// </summary>
[ApiController]
[Route("api/ipd/reports")]
[Produces("application/json")]
public class IpdReportsController(IIpdProcService ipd) : ControllerBase
{
    private static readonly Dictionary<string, string> Procs = new(StringComparer.OrdinalIgnoreCase)
    {
        // A. Admissions & Census (SQLScripts/2587): these also take the ward and the referring doctor
        ["admission-register"] = "dbo.usp_IpdRpt_AdmissionRegister",
        ["discharge-register"] = "dbo.usp_IpdRpt_DischargeRegister",
        ["daily-census"] = "dbo.usp_IpdRpt_DailyCensus",
        ["bed-occupancy"] = "dbo.usp_IpdRpt_BedOccupancy",
        ["current-inpatients"] = "dbo.usp_IpdRpt_CurrentInpatients",
        ["transfer-register"] = "dbo.usp_IpdRpt_TransferRegister",
        ["readmission-register"] = "dbo.usp_IpdRpt_ReadmissionRegister",
        ["lama-register"] = "dbo.usp_IpdRpt_LamaRegister",
        ["mlc-register"] = "dbo.usp_IpdRpt_MlcRegister",
        ["death-register"] = "dbo.usp_IpdRpt_DeathRegister",
        ["referral-register"] = "dbo.usp_IpdRpt_ReferralRegister",
        ["department-stats"] = "dbo.usp_IpdRpt_DepartmentStats",
        // B. Billing & Collection (SQLScripts/2586)
        ["collection-register"] = "dbo.usp_IpdRpt_CollectionRegister",
        ["collection-summary"] = "dbo.usp_IpdRpt_CollectionSummary",
        ["advance-register"] = "dbo.usp_IpdRpt_AdvanceRegister",
        ["refund-register"] = "dbo.usp_IpdRpt_RefundRegister",
        ["billing-register"] = "dbo.usp_IpdRpt_BillingRegister",
        ["discount-register"] = "dbo.usp_IpdRpt_DiscountRegister",
        ["bill-cancellations"] = "dbo.usp_IpdRpt_BillCancellations",
        ["charge-cancellations"] = "dbo.usp_IpdRpt_ChargeCancellations",
        ["bill-adjustments"] = "dbo.usp_IpdRpt_BillAdjustments",
        ["outstanding-dues"] = "dbo.usp_IpdRpt_OutstandingDues",
        ["credit-discharges"] = "dbo.usp_IpdRpt_CreditDischarges",
        ["head-revenue"] = "dbo.usp_IpdRpt_HeadRevenue",
        ["item-revenue"] = "dbo.usp_IpdRpt_ItemRevenue",
        ["package-utilisation"] = "dbo.usp_IpdRpt_PackageUtilisation",
        ["running-bills"] = "dbo.usp_IpdRpt_RunningBills",
        ["gst-summary"] = "dbo.usp_IpdRpt_GstSummary",
    };

    /// <summary>Section A reports: their procedures also take @WardId and @ReferrerId (section B's do not).</summary>
    private static readonly HashSet<string> WithWard = new(StringComparer.OrdinalIgnoreCase)
    {
        "admission-register", "discharge-register", "daily-census", "bed-occupancy", "current-inpatients", "transfer-register",
        "readmission-register", "lama-register", "mlc-register", "death-register", "referral-register", "department-stats",
    };

    private int CompanyId => int.TryParse(User.FindFirstValue("CompanyId"), out var c) && c > 0 ? c : 1;
    private IActionResult Sets(List<List<IDictionary<string, object?>>> sets) => Ok(ApiResponse<List<List<IDictionary<string, object?>>>>.Ok(sets));

    /// <summary>Filter lists: 1 users, 2 payment modes, 3 branches, 4 IPD departments, 5 consultants, 6 bill heads, 7 payers, 8 wards, 9 referral doctors.</summary>
    [HttpGet("lookups")]
    public async Task<IActionResult> Lookups([FromQuery] int? branchId) =>
        Sets(await ipd.SetsAsync("dbo.usp_IpdRpt_Lookups", new { CompanyId, BranchId = branchId }, 9));

    [HttpGet("{key}")]
    public async Task<IActionResult> Run(string key, [FromQuery] int? branchId, [FromQuery] DateTime from, [FromQuery] DateTime to,
        [FromQuery] int page = 1, [FromQuery] int pageSize = 50, [FromQuery] int? userId = null, [FromQuery] string? mode = null, [FromQuery] string? payer = null,
        [FromQuery] int? departmentId = null, [FromQuery] int? doctorId = null, [FromQuery] string? head = null, [FromQuery] string? search = null, [FromQuery] string? option = null,
        [FromQuery] int? wardId = null, [FromQuery] int? referrerId = null)
    {
        if (!Procs.TryGetValue(key, out var proc)) return NotFound(ApiResponse<object>.Fail("Unknown report."));
        if (to < from) return BadRequest(ApiResponse<object>.Fail("The 'to' date is before the 'from' date."));
        var args = new DynamicParameters(new
        {
            CompanyId, BranchId = branchId, From = from.Date, To = to.Date, Page = Math.Max(1, page), PageSize = Math.Clamp(pageSize, 0, 500),
            UserId = userId, Mode = mode, Payer = payer, DepartmentId = departmentId, DoctorId = doctorId, Head = head, Search = search, Option = option
        });
        if (WithWard.Contains(key)) { args.Add("WardId", wardId); args.Add("ReferrerId", referrerId); }
        var sets = await ipd.SetsAsync(proc, args, 3);
        return Sets(sets);
    }
}
