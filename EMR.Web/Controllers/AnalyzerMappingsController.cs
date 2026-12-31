using System.Globalization;
using System.Text;
using EMR.Web.ApiClients;
using EMR.Web.ApiClients.Models;
using EMR.Web.Extensions;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Controllers;

/// <summary>Analyser test-code mapping of one connection: one by one, in bulk (paste / CSV), or copied from another connection or branch.</summary>
[Authorize]
public class AnalyzerMappingsController(
    IAnalyzerInterfaceApiClient client,
    ILabUnitApiClient unitClient,
    IAuditLogService auditLogService) : Controller
{
    private const string BulkHeader = "AnalyzerTestCode,TestCode,UnitName,Factor,Decimals,SendInOrder,PrintAnalyserName";

    [HttpGet]
    public async Task<IActionResult> Index(int? connectionId, string? search)
    {
        // from the menu there is no connection yet: pick one (the signed-in branch's first)
        if (connectionId is null)
        {
            var branchId = User.GetCurrentBranchId();
            var all = await client.GetConnectionsAsync(User.GetCompanyId(), null, null, search);
            return View("Select", new AnalyzerMappingSelectViewModel
            {
                SearchTerm = search,
                Items = all.OrderByDescending(c => c.BranchId == branchId).ThenBy(c => c.BranchName).ThenBy(c => c.Connection_Name).ToList()
            });
        }

        var connection = await OwnConnectionAsync(connectionId.Value);
        if (connection is null) return NotFound();

        var others = (await client.GetConnectionsAsync(User.GetCompanyId(), null, null, null))
            .Where(c => c.Connection_Id != connection.Connection_Id && c.MappingCount > 0)
            .OrderByDescending(c => c.Analyzer_ID == connection.Analyzer_ID).ThenBy(c => c.BranchName).ThenBy(c => c.Connection_Name)
            .Select(c => new SelectListItem { Value = c.Connection_Id.ToString(), Text = $"{c.BranchName} - {c.Connection_Name} / {c.Analyzer_Name} ({c.MappingCount} codes)" })
            .ToList();

        return View(new AnalyzerMappingIndexViewModel
        {
            Connection = connection,
            Items = await client.GetMappingsAsync(connection.Connection_Id, search, null),
            SearchTerm = search,
            UnitOptions = await UnitOptionsAsync(),
            OtherConnectionOptions = others
        });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Save(int connectionId, int mappingId, string analyzerTestCode, int investigationId, int? unitId,
        decimal? factor, byte? decimals, bool sendInOrder = false, bool status = true, bool? printAnalyzerName = null)
    {
        if (await OwnConnectionAsync(connectionId) is null) return NotFound();
        if (mappingId > 0 && (await client.GetMappingAsync(mappingId))?.Connection_Id != connectionId) return NotFound();

        var outcome = await client.SaveMappingAsync(new AnalyzerMappingSaveRequest
        {
            Mapping_Id = mappingId, Connection_Id = connectionId, Analyzer_Test_Code = analyzerTestCode ?? string.Empty,
            Investigation_Id = investigationId, Unit_Id = unitId, Multiplication_Factor = factor ?? 1, Decimal_Places = decimals,
            Send_In_Order = sendInOrder, Print_Analyzer_Name = printAnalyzerName, Status = status, UserId = User.GetUserId()
        });
        if (outcome.Ok)
        {
            await auditLogService.LogActivityAsync("MasterData", mappingId > 0 ? "AnalyzerMappings.Edit" : "AnalyzerMappings.Create",
                $"{(mappingId > 0 ? "Updated" : "Added")} analyser test mapping {analyzerTestCode} on connection #{connectionId}", referenceId: connectionId);
            TempData["Success"] = outcome.Message;
        }
        else TempData["Error"] = outcome.Message;
        return this.RedirectToActionEncrypted(nameof(Index), new { connectionId });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Delete(int id, int connectionId)
    {
        if (await OwnConnectionAsync(connectionId) is null) return NotFound();
        if ((await client.GetMappingAsync(id))?.Connection_Id != connectionId) return NotFound();
        var outcome = await client.DeleteMappingAsync(id, User.GetUserId());
        if (outcome.Ok) await auditLogService.LogActivityAsync("MasterData", "AnalyzerMappings.Delete", $"Deleted analyser test mapping #{id} on connection #{connectionId}", referenceId: connectionId);
        TempData[outcome.Ok ? "Success" : "Error"] = outcome.Message;
        return this.RedirectToActionEncrypted(nameof(Index), new { connectionId });
    }

    /// <summary>Investigation picker for the add / edit dialog (posted, because a script cannot build an encrypted URL).</summary>
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> SearchInvestigations(int connectionId, string? term)
    {
        if (await OwnConnectionAsync(connectionId) is null) return NotFound();
        var rows = await client.SearchInvestigationsAsync(connectionId, term);
        return Json(rows.Select(r => new { id = r.Investigation_Id, code = r.Test_Code, name = r.Test_Name, mapped = r.AlreadyMapped }));
    }

    // ── bulk ─────────────────────────────────────────────────────────────────────────────────────

    [HttpGet]
    public async Task<IActionResult> Bulk(int connectionId)
    {
        var connection = await OwnConnectionAsync(connectionId);
        return connection is null ? NotFound() : View(new AnalyzerMappingBulkViewModel { Connection = connection });
    }

    /// <summary>Header + example rows to fill in Excel and paste (or save as CSV and upload).</summary>
    [HttpGet]
    public async Task<IActionResult> BulkTemplate(int connectionId, bool withData = false)
    {
        if (await OwnConnectionAsync(connectionId) is null) return NotFound();
        var sb = new StringBuilder(BulkHeader).Append("\r\n");
        if (withData)
            foreach (var m in await client.GetMappingsAsync(connectionId, null, null))
                sb.Append(string.Join(',', Csv(m.Analyzer_Test_Code), Csv(m.Test_Code), Csv(m.Unit_Name),
                    m.Multiplication_Factor.ToString(CultureInfo.InvariantCulture), m.Decimal_Places?.ToString() ?? "", m.Send_In_Order ? "true" : "false", m.Print_Analyzer_Name ? "true" : "false")).Append("\r\n");
        else
            sb.Append("GLU,BIO001,mg/dL,1,0,true,true\r\n");
        return File(Encoding.UTF8.GetPreamble().Concat(Encoding.UTF8.GetBytes(sb.ToString())).ToArray(), "text/csv", $"analyzer_mapping_{connectionId}.csv");
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Bulk(int connectionId, string? rowsText, IFormFile? file, bool overwrite, string step = "preview")
    {
        var connection = await OwnConnectionAsync(connectionId);
        if (connection is null) return NotFound();

        var text = rowsText ?? string.Empty;
        if (file is { Length: > 0 })
        {
            if (file.Length > 1_000_000) { TempData["Error"] = "The file is too large (limit 1 MB)."; return this.RedirectToActionEncrypted(nameof(Bulk), new { connectionId }); }
            using var reader = new StreamReader(file.OpenReadStream(), Encoding.UTF8, true);
            text = await reader.ReadToEndAsync();
        }

        var rows = ParseRows(text);
        var model = new AnalyzerMappingBulkViewModel { Connection = connection, RowsText = text, Overwrite = overwrite, Previewed = true };
        if (rows.Count == 0) { ModelState.AddModelError(string.Empty, "Paste at least one row (analyser test code, investigation test code ...)."); model.Previewed = false; return View(model); }
        if (rows.Count > 2000) { ModelState.AddModelError(string.Empty, "At most 2000 rows can be uploaded at a time."); model.Previewed = false; return View(model); }

        var apply = step == "apply";
        var (outcome, result) = await client.BulkMappingsAsync(new AnalyzerMappingBulkRequest
        {
            ConnectionId = connectionId, Rows = rows, Overwrite = overwrite, ValidateOnly = !apply, UserId = User.GetUserId()
        });
        if (!outcome.Ok) { ModelState.AddModelError(string.Empty, outcome.Message); model.Previewed = false; return View(model); }

        model.Rows = result;
        if (apply)
        {
            await auditLogService.LogActivityAsync("MasterData", "AnalyzerMappings.Bulk",
                $"Bulk mapping on connection #{connectionId}: {model.ValidCount} saved, {model.SkippedCount} skipped, {model.ErrorCount} with errors", referenceId: connectionId);
            TempData["Success"] = $"{model.ValidCount} mapping(s) saved, {model.SkippedCount} skipped, {model.ErrorCount} rejected.";
            return this.RedirectToActionEncrypted(nameof(Index), new { connectionId });
        }
        return View(model);
    }

    // ── copy ─────────────────────────────────────────────────────────────────────────────────────

    /// <summary>Copy the mapping of another connection (any branch of the company) into this one.</summary>
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> CopyFrom(int connectionId, int sourceConnectionId, bool overwrite)
    {
        if (await OwnConnectionAsync(connectionId) is null || await OwnConnectionAsync(sourceConnectionId) is null) return NotFound();

        var (outcome, result) = await client.CopyMappingsAsync(new AnalyzerMappingCopyRequest
        {
            SourceConnectionId = sourceConnectionId, TargetConnectionId = connectionId, Overwrite = overwrite, UserId = User.GetUserId()
        });
        if (outcome.Ok && result is not null)
        {
            await auditLogService.LogActivityAsync("MasterData", "AnalyzerMappings.Copy",
                $"Copied mapping from connection #{sourceConnectionId} to #{connectionId}: {result.Inserted} added, {result.Updated} updated, {result.Skipped} kept", referenceId: connectionId);
            TempData["Success"] = $"Copied: {result.Inserted} added, {result.Updated} updated, {result.Skipped} already there and kept.";
        }
        else TempData["Error"] = outcome.Message;
        return this.RedirectToActionEncrypted(nameof(Index), new { connectionId });
    }

    // ── helpers ──────────────────────────────────────────────────────────────────────────────────

    private async Task<AnalyzerConnectionDto?> OwnConnectionAsync(int id)
    {
        var c = await client.GetConnectionAsync(id);
        return c is not null && c.CompanyId == User.GetCompanyId() ? c : null;
    }

    private async Task<List<SelectListItem>> UnitOptionsAsync()
        => (await unitClient.GetListAsync(true, null, User.GetCompanyId()))
            .OrderBy(u => u.Unit_Name)
            .Select(u => new SelectListItem { Value = u.Unit_ID.ToString(), Text = u.Unit_Name })
            .ToList();

    private static string Csv(string? s) => s is null ? "" : s.Contains(',') || s.Contains('"') ? $"\"{s.Replace("\"", "\"\"")}\"" : s;

    /// <summary>Lines of: analyser code, test code, unit name, factor, decimals, send-in-order, print-analyser-name. Tab (pasted from Excel) or comma separated.</summary>
    private static List<AnalyzerMappingBulkRow> ParseRows(string text)
    {
        var rows = new List<AnalyzerMappingBulkRow>();
        foreach (var raw in text.Split('\n'))
        {
            var line = raw.TrimEnd('\r', ' ');
            if (string.IsNullOrWhiteSpace(line)) continue;
            var cells = (line.Contains('\t') ? line.Split('\t') : SplitCsv(line)).Select(c => c.Trim()).ToArray();
            if (rows.Count == 0 && cells[0].Replace(" ", "").Equals("AnalyzerTestCode", StringComparison.OrdinalIgnoreCase)) continue;   // header
            string? Cell(int i) => i < cells.Length && cells[i].Length > 0 ? cells[i] : null;
            rows.Add(new AnalyzerMappingBulkRow
            {
                AnalyzerTestCode = Cell(0), TestCode = Cell(1), UnitName = Cell(2),
                Factor = decimal.TryParse(Cell(3), NumberStyles.Number, CultureInfo.InvariantCulture, out var f) ? f : null,
                Decimals = int.TryParse(Cell(4), out var d) ? d : null,
                SendInOrder = !(Cell(5) is { } s && s.ToLowerInvariant() is "false" or "0" or "no" or "n"),
                PrintAnalyzerName = Cell(6) is { } p ? p.ToLowerInvariant() is not ("false" or "0" or "no" or "n") : null
            });
        }
        return rows;
    }

    private static IEnumerable<string> SplitCsv(string line)
    {
        var sb = new StringBuilder();
        var quoted = false;
        for (var i = 0; i < line.Length; i++)
        {
            var ch = line[i];
            if (ch == '"') { if (quoted && i + 1 < line.Length && line[i + 1] == '"') { sb.Append('"'); i++; } else quoted = !quoted; }
            else if (ch == ',' && !quoted) { yield return sb.ToString(); sb.Clear(); }
            else sb.Append(ch);
        }
        yield return sb.ToString();
    }
}
