using EMR.Web.Data;
using EMR.Web.Extensions;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using System.Text.RegularExpressions;

namespace EMR.Web.Controllers;

/// <summary>
/// Settings > ABDM Facility IDs (SQLScripts/2605, page SETTINGS.ABDMFACILITY): the Health Facility Registry (HFR) ID of each
/// branch of a company, kept apart from Branch Master. Either one ID for every branch (CompanyMaster.HfrSameForAllBranches:
/// saved on all branches, new branches get it) or an ID per branch. Who may open it and save is set in Roles & Permissions
/// (VIEW / EDIT); a super admin picks the company, anyone else works on their own company only.
/// </summary>
[Authorize]
public class AbdmFacilityController(ApplicationDbContext dbContext, IAuditLogService auditLogService, IAbdmService abdm) : Controller
{
    public const string PageCode = "SETTINGS.ABDMFACILITY";

    private static readonly Regex HfrFormat = new("^[A-Z0-9-]{6,30}$", RegexOptions.Compiled);

    public sealed class BranchRow
    {
        public int BranchId { get; set; }
        public string BranchName { get; set; } = "";
        public string BranchCode { get; set; } = "";
        public bool IsHOBranch { get; set; }
        public bool IsLab { get; set; }
        public bool IsActive { get; set; }
        public string? HfrId { get; set; }
        /// <summary>Scan and Share (SQLScripts/2606): ABDM's share-profile address for this branch and its QR code (PNG data URI).</summary>
        public string? ShareUrl { get; set; }
        public string? QrImage { get; set; }
    }

    public sealed class PageModel
    {
        public int CompanyId { get; set; }
        public string CompanyName { get; set; } = "";
        public bool SameForAll { get; set; }
        public string? SharedHfrId { get; set; }
        public List<BranchRow> Branches { get; set; } = [];
        /// <summary>Company name and its page address (encrypted ?q=), for the super admin's company list.</summary>
        public List<(int Id, string Name, string Url)> Companies { get; set; } = [];
        public string? Error { get; set; }
    }

    private int CompanyFor(int? requested) =>
        User.IsSuperAdmin() && requested is > 0 ? requested.Value : User.GetCompanyId();

    [HttpGet]
    public async Task<IActionResult> Index(int? companyId = null)
    {
        var model = await LoadAsync(CompanyFor(companyId));
        return model is null ? NotFound() : View(model);
    }

    private async Task<PageModel?> LoadAsync(int companyId)
    {
        var company = await dbContext.CompanyMasters.AsNoTracking()
            .Where(c => c.CompanyId == companyId)
            .Select(c => new { c.CompanyId, c.CompanyName, c.HfrSameForAllBranches })
            .FirstOrDefaultAsync();
        if (company is null) return null;

        var branches = await dbContext.BranchMasters.AsNoTracking()
            .Where(b => b.CompanyId == companyId)
            .OrderByDescending(b => b.IsHOBranch).ThenByDescending(b => b.IsActive).ThenBy(b => b.BranchName)
            .Select(b => new BranchRow
            {
                BranchId = b.BranchId, BranchName = b.BranchName, BranchCode = b.BranchCode,
                IsHOBranch = b.IsHOBranch, IsLab = b.IsLab, IsActive = b.IsActive, HfrId = b.HfrId
            })
            .ToListAsync();

        // Scan and Share QR code of each branch with an HFR ID; the counter is the branch code, so branches under one
        // HFR ID still reach their own desk.
        var env = (await abdm.GetSettingsAsync(companyId))?.Environment ?? AbdmEnvironments.Sandbox;
        foreach (var b in branches.Where(b => !string.IsNullOrEmpty(b.HfrId)))
        {
            b.ShareUrl = $"{abdm.ShareProfileUrl(env)}?hip-id={Uri.EscapeDataString(b.HfrId!)}&counter-id={Uri.EscapeDataString(b.BranchCode)}";
            b.QrImage = UpiQr.PngDataUri(b.ShareUrl, 10);
        }

        var model = new PageModel
        {
            CompanyId = company.CompanyId,
            CompanyName = company.CompanyName,
            SameForAll = company.HfrSameForAllBranches,
            Branches = branches,
            // the shared ID: the Head Office's, else the first branch that has one
            SharedHfrId = branches.Where(b => !string.IsNullOrEmpty(b.HfrId)).Select(b => b.HfrId).FirstOrDefault()
        };
        if (User.IsSuperAdmin())
        {
            var companies = await dbContext.CompanyMasters.AsNoTracking().Where(c => c.IsActive)
                .OrderBy(c => c.CompanyName).Select(c => new { c.CompanyId, c.CompanyName }).ToListAsync();
            model.Companies = companies
                .Select(c => (c.CompanyId, c.CompanyName, Url.ActionEncrypted(nameof(Index), new { companyId = c.CompanyId })))
                .ToList();
        }
        return model;
    }

    /// <summary>
    /// Saves the company's choice and the IDs. One ID for all: written to every branch (active or not). Per branch: each
    /// branch gets what was typed for it (blank clears it).
    /// </summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Save(int companyId, bool sameForAll, string? sharedHfrId, int[]? branchIds, string?[]? hfrIds)
    {
        companyId = CompanyFor(companyId);
        var company = await dbContext.CompanyMasters.FirstOrDefaultAsync(c => c.CompanyId == companyId);
        if (company is null) return NotFound();
        var branches = await dbContext.BranchMasters.Where(b => b.CompanyId == companyId).ToListAsync();

        static string? Clean(string? v) => string.IsNullOrWhiteSpace(v) ? null : v.Trim().ToUpperInvariant();

        var wanted = new Dictionary<int, string?>();
        if (sameForAll)
        {
            var shared = Clean(sharedHfrId);
            if (shared is null || !HfrFormat.IsMatch(shared))
                return await Invalid(companyId, "Enter the HFR ID to use for all branches: 6 to 30 letters or digits, as issued by ABDM (e.g. IN2710000123).");
            foreach (var b in branches) wanted[b.BranchId] = shared;
        }
        else
        {
            branchIds ??= [];
            hfrIds ??= [];
            for (var i = 0; i < branchIds.Length; i++)
            {
                var id = Clean(i < hfrIds.Length ? hfrIds[i] : null);
                var branch = branches.FirstOrDefault(b => b.BranchId == branchIds[i]);
                if (branch is null) continue;
                if (id is not null && !HfrFormat.IsMatch(id))
                    return await Invalid(companyId, $"{branch.BranchName}: the HFR ID must be 6 to 30 letters or digits, as issued by ABDM (e.g. IN2710000123).");
                wanted[branch.BranchId] = id;
            }
        }

        var changes = new List<string>();
        foreach (var b in branches)
        {
            if (!wanted.TryGetValue(b.BranchId, out var id) || b.HfrId == id) continue;
            changes.Add($"{b.BranchCode}: {b.HfrId ?? "none"} -> {id ?? "none"}");
            b.HfrId = id;
            b.ModifiedBy = User.GetUserId();
            b.ModifiedDate = DateTime.Now;
        }
        if (company.HfrSameForAllBranches != sameForAll)
        {
            changes.Add(sameForAll ? "one HFR ID for all branches" : "HFR ID branch by branch");
            company.HfrSameForAllBranches = sameForAll;
            company.ModifiedBy = User.GetUserId();
            company.ModifiedDate = DateTime.Now;
        }

        if (changes.Count > 0)
        {
            await dbContext.SaveChangesAsync();
            await auditLogService.LogAsync("MasterData", "AbdmFacility.Save",
                $"ABDM facility IDs of {company.CompanyName}: {string.Join("; ", changes)}", branchId: User.GetCurrentBranchId());
            TempData["Success"] = "ABDM facility IDs saved.";
        }
        else TempData["Success"] = "Nothing changed.";

        return this.RedirectToActionEncrypted(nameof(Index), new { companyId });
    }

    private async Task<IActionResult> Invalid(int companyId, string error)
    {
        var model = await LoadAsync(companyId);
        if (model is null) return NotFound();
        model.Error = error;
        return View(nameof(Index), model);
    }
}
