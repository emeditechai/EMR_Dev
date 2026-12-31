using EMR.Web.ApiClients;
using EMR.Web.ApiClients.Models;
using EMR.Web.Data;
using EMR.Web.Extensions;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Rendering;
using Microsoft.EntityFrameworkCore;

namespace EMR.Web.Controllers;

/// <summary>Lab analyser interface: one connection per analyser per branch (how the lab PC reaches the machine).</summary>
[Authorize]
public class AnalyzerConnectionsController(
    IAnalyzerInterfaceApiClient client,
    ApplicationDbContext dbContext,
    IAuditLogService auditLogService) : Controller
{
    [HttpGet]
    public async Task<IActionResult> Index(int? branchId, bool? status, string? search)
    {
        var items = await client.GetConnectionsAsync(User.GetCompanyId(), branchId, status, search);
        return View(new AnalyzerConnectionIndexViewModel
        {
            Items = items,
            FilterBranchId = branchId,
            FilterStatus = status,
            SearchTerm = search,
            BranchOptions = await BranchOptionsAsync(branchId),
            StatusOptions = new List<SelectListItem>
            {
                new() { Value = "true", Text = "Active", Selected = status == true },
                new() { Value = "false", Text = "Inactive", Selected = status == false }
            }
        });
    }

    [HttpGet]
    public async Task<IActionResult> Create()
    {
        var model = new AnalyzerConnectionFormViewModel { BranchId = User.GetCurrentBranchId() ?? 0 };
        await FillOptionsAsync(model);
        return View(model);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Create(AnalyzerConnectionFormViewModel model)
    {
        if (!ModelState.IsValid) { await FillOptionsAsync(model); return View(model); }

        var outcome = await client.SaveConnectionAsync(ToRequest(model, 0));
        if (outcome.Ok)
        {
            await auditLogService.LogActivityAsync("MasterData", "AnalyzerConnections.Create",
                $"Created analyser connection: {model.Connection_Name} (ID: {outcome.Id})", referenceId: outcome.Id);
            TempData["Success"] = $"Connection '{model.Connection_Name}' created.";
            return this.RedirectToActionEncrypted(nameof(Index), null);
        }
        ModelState.AddModelError(string.Empty, outcome.Message);
        await FillOptionsAsync(model);
        return View(model);
    }

    [HttpGet]
    public async Task<IActionResult> Edit(int id)
    {
        var item = await client.GetConnectionAsync(id);
        if (item is null || item.CompanyId != User.GetCompanyId()) return NotFound();

        var model = new AnalyzerConnectionFormViewModel
        {
            Connection_Id = item.Connection_Id, Connection_Code = item.Connection_Code, BranchId = item.BranchId,
            Connection_Name = item.Connection_Name, Analyzer_ID = item.Analyzer_ID, Transport = item.Transport, Host = item.Host,
            Port = item.Port, Serial_Port = item.Serial_Port, Baud_Rate = item.Baud_Rate ?? 9600, Data_Bits = item.Data_Bits ?? 8,
            Parity = item.Parity ?? "N", Stop_Bits = item.Stop_Bits ?? 1, Direction = item.Direction, Driver_Profile = item.Driver_Profile,
            Profile_Overrides_Json = item.Profile_Overrides_Json, Log_Mode = item.Log_Mode, Status = item.Status
        };
        await FillOptionsAsync(model);
        return View(model);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Edit(int id, AnalyzerConnectionFormViewModel model)
    {
        if (id != model.Connection_Id) return BadRequest();
        if (!await OwnAsync(id)) return NotFound();
        if (!ModelState.IsValid) { await FillOptionsAsync(model); return View(model); }

        var outcome = await client.SaveConnectionAsync(ToRequest(model, id));
        if (outcome.Ok)
        {
            await auditLogService.LogActivityAsync("MasterData", "AnalyzerConnections.Edit",
                $"Updated analyser connection: {model.Connection_Name} (ID: {id})", referenceId: id);
            TempData["Success"] = $"Connection '{model.Connection_Name}' updated.";
            return this.RedirectToActionEncrypted(nameof(Index), null);
        }
        ModelState.AddModelError(string.Empty, outcome.Message);
        await FillOptionsAsync(model);
        return View(model);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> ToggleStatus(int id)
    {
        if (!await OwnAsync(id)) return NotFound();
        var outcome = await client.ToggleConnectionStatusAsync(id, User.GetUserId());
        if (outcome.Ok) await auditLogService.LogActivityAsync("MasterData", "AnalyzerConnections.ToggleStatus", $"Toggled status of analyser connection #{id}", referenceId: id);
        else TempData["Error"] = outcome.Message;
        return this.RedirectToActionEncrypted(nameof(Index), null);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Delete(int id)
    {
        if (!await OwnAsync(id)) return NotFound();
        var outcome = await client.DeleteConnectionAsync(id, User.GetUserId());
        if (outcome.Ok)
        {
            await auditLogService.LogActivityAsync("MasterData", "AnalyzerConnections.Delete", $"Deleted analyser connection #{id} and its test mapping", referenceId: id);
            TempData["Success"] = "Connection deleted.";
        }
        else TempData["Error"] = outcome.Message;
        return this.RedirectToActionEncrypted(nameof(Index), null);
    }

    /// <summary>Copy this connection (and, optionally, its test mapping) to another branch of the company. The copy starts inactive.</summary>
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> CopyToBranch(int id, int targetBranchId, string? newName, bool copyMappings = true)
    {
        if (!await OwnAsync(id)) return NotFound();
        if (!await BranchInCompanyAsync(targetBranchId)) return NotFound();

        var (outcome, result) = await client.CopyConnectionToBranchAsync(id, new AnalyzerConnectionCopyRequest
        {
            TargetBranchId = targetBranchId, NewName = newName, CopyMappings = copyMappings, UserId = User.GetUserId()
        });
        if (!outcome.Ok || result is null)
        {
            TempData["Error"] = outcome.Message;
            return this.RedirectToActionEncrypted(nameof(Index), null);
        }
        await auditLogService.LogActivityAsync("MasterData", "AnalyzerConnections.CopyToBranch",
            $"Copied analyser connection #{id} to branch #{targetBranchId} as #{result.Id} ({result.MappingsCopied} test codes)", referenceId: result.Id);
        TempData["Success"] = $"Connection copied to the other branch with {result.MappingsCopied} test code(s). It is inactive: set its host / COM port, then activate it.";
        return this.RedirectToActionEncrypted(nameof(Edit), new { id = result.Id });
    }

    private AnalyzerConnectionSaveRequest ToRequest(AnalyzerConnectionFormViewModel m, int id) => new()
    {
        Connection_Id = id,
        CompanyId = User.GetCompanyId() > 0 ? User.GetCompanyId() : 1,
        BranchId = m.BranchId,
        Connection_Name = m.Connection_Name.Trim(),
        Analyzer_ID = m.Analyzer_ID,
        Transport = m.Transport,
        Host = m.Host,
        Port = m.Port,
        Serial_Port = m.Serial_Port,
        Baud_Rate = m.Baud_Rate,
        Data_Bits = m.Data_Bits,
        Parity = m.Parity,
        Stop_Bits = m.Stop_Bits,
        Direction = m.Direction,
        Driver_Profile = m.Driver_Profile,
        Profile_Overrides_Json = m.Profile_Overrides_Json,
        Log_Mode = m.Log_Mode,
        Status = m.Status,
        UserId = User.GetUserId()
    };

    private async Task<bool> OwnAsync(int id) => (await client.GetConnectionAsync(id))?.CompanyId == User.GetCompanyId();

    private async Task<bool> BranchInCompanyAsync(int branchId)
        => await dbContext.BranchMasters.AnyAsync(b => b.IsActive && b.BranchId == branchId && b.CompanyId == User.GetCompanyId());

    private async Task FillOptionsAsync(AnalyzerConnectionFormViewModel model)
    {
        model.BranchOptions = await BranchOptionsAsync(model.BranchId);
        model.AnalyzerOptions = (await client.GetAnalyzerOptionsAsync(User.GetCompanyId()))
            .Select(a => new SelectListItem { Value = a.Analyzer_ID.ToString(), Text = $"{a.Analyzer_Name} ({a.Interface_Protocol})", Selected = a.Analyzer_ID == model.Analyzer_ID })
            .ToList();
    }

    private async Task<List<SelectListItem>> BranchOptionsAsync(int? selectedId)
    {
        var companyId = User.GetCompanyId();
        return await dbContext.BranchMasters
            .Where(b => b.IsActive && b.CompanyId == companyId)
            .OrderBy(b => b.BranchName)
            .Select(b => new SelectListItem
            {
                Value = b.BranchId.ToString(),
                Text = $"{b.BranchName} ({b.BranchCode})",
                Selected = selectedId.HasValue && b.BranchId == selectedId.Value
            })
            .ToListAsync();
    }
}
