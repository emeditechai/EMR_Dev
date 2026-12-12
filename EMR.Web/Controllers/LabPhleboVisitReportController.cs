using System.Data;
using Dapper;
using EMR.Web.Data;
using EMR.Web.Extensions;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;

namespace EMR.Web.Controllers;

/// <summary>
/// LAB > Phlebotomist Visit Report (SQLScripts/2649). Per phlebotomist: visits, collected, skipped, not visited, patient not
/// available, cancelled, revisits, days on duty and payable km; and every visit with what happened to it and the reasons the
/// phlebotomist gave (skip, not available, day-end close). Read only; the rules are in usp_Lab_PhleboVisitReport.
/// </summary>
[Authorize]
public class LabPhleboVisitReportController(IDbConnectionFactory db) : Controller
{
    [HttpGet]
    public IActionResult Index()
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        return View();
    }

    // Branch filter: a super admin sees every active branch of the company; anyone else only the branches given to them
    // in User Master (UserBranches). branchId 0 = all of those; nothing sent = the branch chosen at sign-in.
    [HttpGet]
    public async Task<IActionResult> Data(DateTime? fromDate, DateTime? toDate, int? phlebotomistId, int? branchId)
    {
        var current = User.GetCurrentBranchId();
        if (current is null) return Json(new { success = false, message = "Select a branch first." });
        var from = (fromDate ?? DateTime.Today).Date;
        var to = (toDate ?? from).Date;
        if ((to - from).TotalDays > 92) return Json(new { success = false, message = "Choose at most three months." });
        try
        {
            using var con = db.CreateConnection();
            var branches = (await con.QueryAsync<BranchOption>(User.IsSuperAdmin()
                    ? "SELECT BranchID AS Id, BranchName AS Name FROM dbo.Branchmaster WHERE CompanyId = @CompanyId AND IsActive = 1 ORDER BY BranchName"
                    : """
                      SELECT DISTINCT b.BranchID AS Id, b.BranchName AS Name
                        FROM dbo.UserBranches ub JOIN dbo.Branchmaster b ON b.BranchID = ub.BranchID
                       WHERE ub.UserId = @UserId AND ub.IsActive = 1 AND b.IsActive = 1
                       ORDER BY b.BranchName
                      """,
                new { CompanyId = User.GetCompanyId(), UserId = User.GetUserId() })).ToList();
            if (branches.All(b => b.Id != current.Value)) branches.Insert(0, new BranchOption(current.Value, "This branch"));

            var chosen = branchId ?? current.Value;
            if (chosen != 0 && branches.All(b => b.Id != chosen))
                return Json(new { success = false, message = "You do not have access to that branch." });
            var branchIds = string.Join(',', chosen == 0 ? branches.Select(b => b.Id) : new[] { chosen });

            var phlebotomists = await con.QueryAsync("dbo.usp_Lab_PhleboVisitReport_Phlebotomists",
                new { BranchIds = branchIds }, commandType: CommandType.StoredProcedure);
            using var grid = await con.QueryMultipleAsync("dbo.usp_Lab_PhleboVisitReport",
                new { BranchIds = branchIds, FromDate = from, ToDate = to, PhlebotomistId = phlebotomistId is > 0 ? phlebotomistId : null },
                commandType: CommandType.StoredProcedure);
            var summary = await grid.ReadAsync();
            var visits = await grid.ReadAsync();
            return Json(new { success = true, branches, branchId = chosen, phlebotomists, summary, visits });
        }
        catch (SqlException ex) when (ex.Number == 50000)
        {
            return Json(new { success = false, message = ex.Message });
        }
    }

    private sealed record BranchOption(int Id, string Name);
}
