using EMR.Web.ApiClients;
using EMR.Web.Data;
using EMR.Web.Extensions;
using EMR.Web.Models.Entities;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;

namespace EMR.Web.Controllers;

[Authorize]
public class EmrInvestigationsController(
    ApplicationDbContext db, 
    IAuditLogService auditLog,
    IOpdMasterApiClient opdApiClient) : Controller
{
    // ── LIST ──────────────────────────────────────────────
    public async Task<IActionResult> Index(string? search)
    {
        try
        {
            var list = await opdApiClient.GetEmrInvestigationsAsync(search);
            ViewBag.Search = search;
            return View(list);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = "EMR Investigation Master List";
            return View("ApiDown");
        }
    }

    // ── JSON AUTO-SUGGEST ENDPOINT ────────────────────────
    [HttpGet]
    public async Task<IActionResult> Search(string? q)
    {
        var items = await db.EmrInvestigationMasters
            .AsNoTracking()
            .Where(x => x.IsActive && (string.IsNullOrEmpty(q) || x.InvestigationName.Contains(q) || (x.Category != null && x.Category.Contains(q))))
            .OrderBy(x => string.IsNullOrEmpty(q) || x.InvestigationName.StartsWith(q) ? 0 : 1)   // names that begin with it first
            .ThenBy(x => x.InvestigationName)
            .Take(20)
            .Select(x => new
            {
                id = x.InvestigationId,
                text = x.InvestigationName,
                category = x.Category ?? "",
                unit = x.Unit ?? ""
            })
            .ToListAsync();

        return Json(items);
    }

    // ── PULL LAB INVESTIGATIONS (SQLScripts/2722) ─────────
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> PullFromLab()
    {
        try
        {
            var r = await opdApiClient.PullEmrInvestigationsFromLabAsync(User.GetCompanyId(), GetUserId());
            var text = r.LabTests == 0 ? "The LAB Investigation Master has no active test."
                : r.Added + r.Linked == 0 ? $"Everything is up to date: {r.AlreadyLinked} LAB investigations are already linked."
                : $"LAB investigations pulled: {r.Added} added, {r.Linked} linked by name, {r.AlreadyLinked} already linked.";
            if (r.DuplicateNames > 0) text += $" {r.DuplicateNames} skipped: the same name is more than once in the LAB master.";
            await auditLog.LogAsync("PullFromLab", "EmrInvestigations", text);
            TempData["Success"] = text;
        }
        catch (InvalidOperationException ex) { TempData["Error"] = ex.Message; }
        catch (HttpRequestException) { TempData["Error"] = "The LAB investigations could not be pulled. Please try again."; }
        return RedirectToAction(nameof(Index));
    }

    // ── CREATE ────────────────────────────────────────────
    [HttpGet]
    public IActionResult Create() => View(new EmrInvestigationMaster());

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Create(EmrInvestigationMaster model)
    {
        if (!ModelState.IsValid) return View(model);

        // Duplicate check
        if (await db.EmrInvestigationMasters.AnyAsync(x => x.InvestigationName == model.InvestigationName.Trim()))
        {
            ModelState.AddModelError(nameof(model.InvestigationName), "An investigation with this name already exists.");
            return View(model);
        }

        var userId = GetUserId();
        model.InvestigationName = model.InvestigationName.Trim();
        model.CreatedBy = userId;
        model.CreatedDate = DateTime.Now;
        model.IsActive = true;

        db.EmrInvestigationMasters.Add(model);
        await db.SaveChangesAsync();

        await auditLog.LogAsync("Create", "EmrInvestigations", $"Created investigation: {model.InvestigationName}");
        TempData["Success"] = $"Investigation '{model.InvestigationName}' created successfully.";
        return RedirectToAction(nameof(Index));
    }

    // ── EDIT ──────────────────────────────────────────────
    [HttpGet]
    public async Task<IActionResult> Edit(int id)
    {
        var item = await db.EmrInvestigationMasters.FindAsync(id);
        if (item is null) return NotFound();
        await FillLabTestAsync(item, saved: true);
        return View(item);
    }

    /// <summary>The LAB test search of the Edit page (SQLScripts/2724).</summary>
    [HttpGet]
    public async Task<IActionResult> LabTests(string? q)
    {
        try { return Json(await opdApiClient.GetEmrLabTestsAsync(User.GetCompanyId(), q)); }
        catch (HttpRequestException) { return Json(Array.Empty<object>()); }
    }

    // code and name of the linked LAB test: the saved link, or the one just chosen when the form is shown again
    private async Task FillLabTestAsync(EmrInvestigationMaster m, bool saved)
    {
        try
        {
            var t = saved ? (await opdApiClient.GetEmrLabTestsAsync(User.GetCompanyId(), investigationId: m.InvestigationId)).FirstOrDefault()
                : m.LabTestId is > 0 ? (await opdApiClient.GetEmrLabTestsAsync(User.GetCompanyId(), labTestId: m.LabTestId)).FirstOrDefault() : null;
            (m.LabTestId, m.LabTestCode, m.LabTestName, m.LabTestActive) = (t?.LabTestId, t?.TestCode, t?.TestName, t?.IsActive ?? false);
            m.LabTestShown = true;
        }
        catch (HttpRequestException) { m.LabTestShown = false; }   // the page works without it; the link stays as it is
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Edit(EmrInvestigationMaster model)
    {
        if (!ModelState.IsValid) { await FillLabTestAsync(model, saved: false); return View(model); }

        var item = await db.EmrInvestigationMasters.FindAsync(model.InvestigationId);
        if (item is null) return NotFound();

        // Duplicate name check (exclude self)
        if (await db.EmrInvestigationMasters.AnyAsync(x => x.InvestigationName == model.InvestigationName.Trim() && x.InvestigationId != model.InvestigationId))
        {
            ModelState.AddModelError(nameof(model.InvestigationName), "An investigation with this name already exists.");
            await FillLabTestAsync(model, saved: false);
            return View(model);
        }

        // the LAB link first: when it is refused nothing is saved
        if (model.LabTestShown)
        {
            try { await opdApiClient.SetEmrInvestigationLabTestAsync(item.InvestigationId, User.GetCompanyId(), GetUserId(), model.LabTestId is > 0 ? model.LabTestId : null); }
            catch (Exception ex) when (ex is InvalidOperationException or HttpRequestException)
            {
                ModelState.AddModelError(nameof(model.LabTestId), ex is InvalidOperationException ? ex.Message : "The LAB test could not be linked. Please try again.");
                await FillLabTestAsync(model, saved: false);
                return View(model);
            }
        }

        item.InvestigationName = model.InvestigationName.Trim();
        item.Category = model.Category?.Trim();
        item.Unit = model.Unit?.Trim();
        item.NormalRange = model.NormalRange?.Trim();
        item.Description = model.Description?.Trim();
        item.IsActive = model.IsActive;
        item.ModifiedBy = GetUserId();
        item.ModifiedDate = DateTime.Now;

        await db.SaveChangesAsync();
        await auditLog.LogAsync("Edit", "EmrInvestigations", $"Updated investigation: {item.InvestigationName}");
        TempData["Success"] = $"Investigation '{item.InvestigationName}' updated successfully.";
        return RedirectToAction(nameof(Index));
    }

    // ── TOGGLE ACTIVE ─────────────────────────────────────
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> ToggleActive(int id)
    {
        var item = await db.EmrInvestigationMasters.FindAsync(id);
        if (item is null) return Json(new { success = false });

        item.IsActive = !item.IsActive;
        item.ModifiedDate = DateTime.Now;
        item.ModifiedBy = GetUserId();
        await db.SaveChangesAsync();

        return Json(new { success = true, isActive = item.IsActive });
    }

    private int GetUserId()
    {
        var claim = User.FindFirst(System.Security.Claims.ClaimTypes.NameIdentifier);
        return claim != null ? int.Parse(claim.Value) : 0;
    }
}
