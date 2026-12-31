using EMR.Web.ApiClients;
using EMR.Web.Data;
using EMR.Web.Extensions;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Rendering;
using Microsoft.EntityFrameworkCore;

namespace EMR.Web.Controllers;

/// <summary>Results received from the analysers (review queue) and the raw message log. Accepting into the report entry is a later phase.</summary>
[Authorize]
public class AnalyzerResultsController(
    IAnalyzerInterfaceApiClient client,
    ApplicationDbContext dbContext,
    IAuditLogService auditLogService) : Controller
{
    private static readonly string[] Statuses = { "PENDING_REVIEW", "UNMAPPED", "NO_ORDER", "REJECTED", "SUPERSEDED", "ACCEPTED" };

    [HttpGet]
    public async Task<IActionResult> Index(int? branchId, int? connectionId, string? status, string? search, DateTime? from, DateTime? to, int page = 1)
    {
        branchId ??= User.GetCurrentBranchId();
        var model = new AnalyzerResultIndexViewModel
        {
            FilterBranchId = branchId, FilterConnectionId = connectionId, FilterStatus = status, SearchTerm = search,
            FromDate = from, ToDate = to, PageNumber = Math.Max(1, page),
            BranchOptions = await BranchOptionsAsync(branchId),
            ConnectionOptions = await ConnectionOptionsAsync(branchId, connectionId),
            StatusOptions = Statuses.Select(s => new SelectListItem { Value = s, Text = s.Replace('_', ' '), Selected = s == status }).ToList()
        };
        model.Page = await client.GetResultsAsync(User.GetCompanyId(), branchId, connectionId, status, search, from,
            to?.Date.AddDays(1), model.PageNumber, model.PageSize);
        return View(model);
    }

    [HttpGet]
    public async Task<IActionResult> Details(long id)
    {
        var item = await client.GetResultAsync(id);
        return item is null || item.CompanyId != User.GetCompanyId() ? NotFound() : View(item);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Reject(long id, string reason)
    {
        var item = await client.GetResultAsync(id);
        if (item is null || item.CompanyId != User.GetCompanyId()) return NotFound();

        var outcome = await client.RejectResultAsync(id, reason ?? string.Empty, User.GetUserId());
        if (outcome.Ok) await auditLogService.LogActivityAsync("Lab", "AnalyzerResults.Reject", $"Rejected analyser result #{id} (barcode {item.Sample_Barcode}, {item.Analyzer_Test_Code}): {reason}", referenceId: id);
        TempData[outcome.Ok ? "Success" : "Error"] = outcome.Ok ? "Result rejected." : outcome.Message;
        return this.RedirectToActionEncrypted(nameof(Details), new { id });
    }

    /// <summary>After a code was mapped or an order arrived late: try the connection's unmapped / no-order results again.</summary>
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Reprocess(int connectionId)
    {
        var connection = await client.GetConnectionAsync(connectionId);
        if (connection is null || connection.CompanyId != User.GetCompanyId()) return NotFound();

        var (outcome, result) = await client.ReprocessAsync(connectionId);
        if (outcome.Ok && result is not null)
        {
            await auditLogService.LogActivityAsync("Lab", "AnalyzerResults.Reprocess", $"Reprocessed results of connection #{connectionId}: {result.Resolved} matched, {result.StillOpen} still open", referenceId: connectionId);
            TempData["Success"] = $"{result.Resolved} result(s) matched, {result.StillOpen} still unmatched.";
        }
        else TempData["Error"] = outcome.Message;
        return this.RedirectToActionEncrypted(nameof(Index), new { connectionId });
    }

    [HttpGet]
    public async Task<IActionResult> Messages(int? branchId, int? connectionId, string? direction, string? parseStatus, DateTime? from, DateTime? to, int page = 1)
    {
        branchId ??= User.GetCurrentBranchId();
        var model = new AnalyzerMessageIndexViewModel
        {
            FilterBranchId = branchId, FilterConnectionId = connectionId, FilterDirection = direction, FilterParseStatus = parseStatus,
            FromDate = from, ToDate = to, PageNumber = Math.Max(1, page),
            BranchOptions = await BranchOptionsAsync(branchId),
            ConnectionOptions = await ConnectionOptionsAsync(branchId, connectionId)
        };
        model.Page = await client.GetMessagesAsync(User.GetCompanyId(), branchId, connectionId, direction, parseStatus, from,
            to?.Date.AddDays(1), model.PageNumber, model.PageSize);
        return View(model);
    }

    [HttpGet]
    public async Task<IActionResult> MessageDetails(long id)
    {
        var item = await client.GetMessageAsync(id);
        return item is null || item.Message.CompanyId != User.GetCompanyId() ? NotFound() : View(item);
    }

    private async Task<List<SelectListItem>> BranchOptionsAsync(int? selectedId)
    {
        var companyId = User.GetCompanyId();
        return await dbContext.BranchMasters
            .Where(b => b.IsActive && b.CompanyId == companyId)
            .OrderBy(b => b.BranchName)
            .Select(b => new SelectListItem { Value = b.BranchId.ToString(), Text = b.BranchName, Selected = selectedId.HasValue && b.BranchId == selectedId.Value })
            .ToListAsync();
    }

    private async Task<List<SelectListItem>> ConnectionOptionsAsync(int? branchId, int? selectedId)
        => (await client.GetConnectionsAsync(User.GetCompanyId(), branchId, null, null))
            .Select(c => new SelectListItem { Value = c.Connection_Id.ToString(), Text = c.Connection_Name, Selected = c.Connection_Id == selectedId })
            .ToList();
}
