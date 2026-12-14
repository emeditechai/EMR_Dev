using EMR.Shared.Security;
using Dapper;
using EMR.Web.ApiClients;
using EMR.Web.Data;
using EMR.Web.Extensions;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Controllers;

[Authorize]
public class HospitalPackagesController(
    IHospitalPackageApiClient packageApiClient,
    IAuditLogService auditLogService,
    IDbConnectionFactory db) : Controller
{
    /// <summary>Package rules (SQLScripts/2632): room-category prices, length of stay, extra-day rates, limits per head, inclusions / exclusions.</summary>
    public sealed class PackageRulesForm
    {
        public sealed class RoomPrice { public int BedCategoryId { get; set; } public decimal? Amount { get; set; } }
        public sealed class Cap { public string Head { get; set; } = ""; public decimal? CapAmount { get; set; } }
        public int? IncludedWardDays { get; set; }
        public int? IncludedIcuDays { get; set; }
        public decimal? ExtraWardDayRate { get; set; }
        public decimal? ExtraIcuDayRate { get; set; }
        public List<RoomPrice> RoomPrices { get; set; } = [];
        public List<Cap> Caps { get; set; } = [];
        public string? Inclusions { get; set; }
        public string? Exclusions { get; set; }
        // 2633
        public int? AgeFrom { get; set; }
        public int? AgeTo { get; set; }
        public string? Gender { get; set; }
        public string? PayerTypes { get; set; }
        public bool ItemiseOnIcu { get; set; }
        public int? ItemiseAfterExtraDays { get; set; }
        public int? PreAdmitDays { get; set; }
        public int? PostDischargeDays { get; set; }
        public string? CoverHeads { get; set; }
        public string? HeadGstJson { get; set; }
    }
    private sealed record HeadGst(string Head, decimal GstPercent);
    private static string? Csv(string? v, params string[] allowed) =>
        string.Join(',', (v ?? "").Split(',').Select(x => x.Trim().ToUpperInvariant()).Where(allowed.Contains).Distinct()) is { Length: > 0 } s ? s : null;

    public sealed class AssistBody { public string? Question { get; set; } }

    /// <summary>AI Assist (ML.NET, offline): answers a question about filling the package page.</summary>
    [HttpPost, ValidateAntiForgeryToken]
    public IActionResult AssistAsk([FromBody] AssistBody b, [FromServices] EMR.Web.Services.PackageAssist.IPackageAssistant assistant)
        => Json(assistant.Ask(b?.Question ?? "", User.GetCompanyId(), User.GetUserId()));

    public sealed class AssistFeedbackBody { public long LogId { get; set; } public bool Helpful { get; set; } public int? CorrectEntryId { get; set; } }

    /// <summary>AI Assist learns (SQLScripts/2634): helpful / not helpful, with the right topic when not.</summary>
    [HttpPost, ValidateAntiForgeryToken]
    public IActionResult AssistFeedback([FromBody] AssistFeedbackBody b, [FromServices] EMR.Web.Services.PackageAssist.IPackageAssistant assistant)
        => Json(new { success = b is not null && assistant.Feedback(b.LogId, b.Helpful, b.CorrectEntryId, User.GetUserId()) });

    [HttpGet]
    public IActionResult AssistTopics([FromServices] EMR.Web.Services.PackageAssist.IPackageAssistant assistant)
    {
        var s = assistant.Stats();
        return Json(new { topics = assistant.Topics().Select(t => new { id = t.Id, title = t.Title }), stats = new { s.Topics, s.Seed, s.Learned, s.Asked } });
    }

    private static readonly HashSet<string> CapHeads = ["PHARMACY", "CONSUMABLE", "LAB", "RADIOLOGY", "SERVICE", "PROCEDURE", "OT", "DOCTOR"];

    private async Task SaveRulesAsync(int packageId, PackageRulesForm? r)
    {
        if (packageId <= 0 || r is null) return;
        static int? Days(int? d) => d is >= 0 ? d : null;
        static decimal? Rate(decimal? x) => x is > 0 ? x : null;
        static IEnumerable<string> Lines(string? t) => (t ?? "").Split('\n').Select(x => x.Trim()).Where(x => x.Length > 0).Select(x => x.Length > 300 ? x[..300] : x);
        using var con = db.CreateConnection();
        con.Open();
        using var tx = con.BeginTransaction();
        await con.ExecuteAsync(@"UPDATE dbo.HospitalPackageMaster SET IncludedWardDays = @w, IncludedIcuDays = @i, ExtraWardDayRate = @ew, ExtraIcuDayRate = @ei
                                 WHERE HospitalPackage_ID = @id",
            new { id = packageId, w = Days(r.IncludedWardDays), i = Days(r.IncludedIcuDays), ew = Rate(r.ExtraWardDayRate), ei = Rate(r.ExtraIcuDayRate) }, tx);
        await con.ExecuteAsync("DELETE dbo.HospitalPackageRoomPrice WHERE HospitalPackage_ID = @id; DELETE dbo.HospitalPackageCap WHERE HospitalPackage_ID = @id; DELETE dbo.HospitalPackageTerm WHERE HospitalPackage_ID = @id;",
            new { id = packageId }, tx);
        foreach (var p in r.RoomPrices.Where(p => p.BedCategoryId > 0 && p.Amount is > 0))
            await con.ExecuteAsync("INSERT dbo.HospitalPackageRoomPrice (HospitalPackage_ID, BedCategoryId, Amount) VALUES (@id, @c, @a)", new { id = packageId, c = p.BedCategoryId, a = p.Amount }, tx);
        foreach (var c in r.Caps.Where(c => CapHeads.Contains(c.Head) && c.CapAmount is >= 0).GroupBy(c => c.Head).Select(g => g.First()))
            await con.ExecuteAsync("INSERT dbo.HospitalPackageCap (HospitalPackage_ID, Head, CapAmount) VALUES (@id, @h, @a)", new { id = packageId, h = c.Head, a = c.CapAmount }, tx);
        var sort = 0;
        foreach (var t in Lines(r.Inclusions))
            await con.ExecuteAsync("INSERT dbo.HospitalPackageTerm (HospitalPackage_ID, TermType, TermText, Sort) VALUES (@id, 'I', @t, @s)", new { id = packageId, t, s = sort++ }, tx);
        foreach (var t in Lines(r.Exclusions))
            await con.ExecuteAsync("INSERT dbo.HospitalPackageTerm (HospitalPackage_ID, TermType, TermText, Sort) VALUES (@id, 'E', @t, @s)", new { id = packageId, t, s = sort++ }, tx);
        // 2633: who it applies to, complication rules, pre / post-operative cover, GST per head
        await con.ExecuteAsync(@"UPDATE dbo.HospitalPackageMaster SET AgeFrom = @af, AgeTo = @at, Gender = @g, PayerTypes = @pt, ItemiseOnIcu = @icu,
                                 ItemiseAfterExtraDays = @ia, PreAdmitDays = @pre, PostDischargeDays = @post, CoverHeads = @cov WHERE HospitalPackage_ID = @id",
            new { id = packageId, af = Days(r.AgeFrom), at = Days(r.AgeTo), g = r.Gender is "Male" or "Female" ? r.Gender : null,
                  pt = Csv(r.PayerTypes, "CASH", "INSURANCE", "CORPORATE"), icu = r.ItemiseOnIcu, ia = Days(r.ItemiseAfterExtraDays),
                  pre = r.PreAdmitDays is > 0 ? r.PreAdmitDays : null, post = r.PostDischargeDays is > 0 ? r.PostDischargeDays : null,
                  cov = Csv(r.CoverHeads, "LAB", "RADIOLOGY", "CONSULT") }, tx);
        await con.ExecuteAsync("DELETE dbo.HospitalPackageHeadGst WHERE HospitalPackage_ID = @id", new { id = packageId }, tx);
        List<HeadGst> gst = [];
        try { gst = System.Text.Json.JsonSerializer.Deserialize<List<HeadGst>>(r.HeadGstJson ?? "[]", new System.Text.Json.JsonSerializerOptions(System.Text.Json.JsonSerializerDefaults.Web)) ?? []; } catch (System.Text.Json.JsonException) { }
        foreach (var g in gst.Where(g => g.GstPercent is > 0 and <= 28 && CapHeads.Contains(g.Head) || g.Head is "BED" or "OTHER" && g.GstPercent is > 0 and <= 28).GroupBy(g => g.Head).Select(x => x.First()))
            await con.ExecuteAsync("INSERT dbo.HospitalPackageHeadGst (HospitalPackage_ID, Head, GstPercent) VALUES (@id, @h, @p)", new { id = packageId, h = g.Head, p = g.GstPercent }, tx);
        tx.Commit();
    }

    /// <summary>The rules for the View pop-up (room category names included).</summary>
    private async Task<object> ViewRulesAsync(int packageId)
    {
        using var con = db.CreateConnection();
        var head = await con.QueryFirstOrDefaultAsync<(int? W, int? I, decimal? EW, decimal? EI)>(
            "SELECT IncludedWardDays, IncludedIcuDays, ExtraWardDayRate, ExtraIcuDayRate FROM dbo.HospitalPackageMaster WHERE HospitalPackage_ID = @id", new { id = packageId });
        var prices = await con.QueryAsync<(string Name, decimal Amount)>(@"SELECT bc.CategoryName, r.Amount FROM dbo.HospitalPackageRoomPrice r
            JOIN dbo.BedCategoryMaster bc ON bc.BedCategoryId = r.BedCategoryId WHERE r.HospitalPackage_ID = @id ORDER BY bc.CategoryName", new { id = packageId });
        var caps = await con.QueryAsync<(string Head, decimal CapAmount)>("SELECT Head, CapAmount FROM dbo.HospitalPackageCap WHERE HospitalPackage_ID = @id", new { id = packageId });
        var terms = (await con.QueryAsync<(string T, string Text)>("SELECT TermType, TermText FROM dbo.HospitalPackageTerm WHERE HospitalPackage_ID = @id ORDER BY Sort, TermId", new { id = packageId })).ToList();
        return new
        {
            includedWardDays = head.W, includedIcuDays = head.I, extraWardDayRate = head.EW, extraIcuDayRate = head.EI,
            roomPrices = prices.Select(p => new { name = p.Name, amount = p.Amount }),
            caps = caps.Select(c => new { head = c.Head, capAmount = c.CapAmount }),
            inclusions = terms.Where(t => t.T == "I").Select(t => t.Text),
            exclusions = terms.Where(t => t.T == "E").Select(t => t.Text)
        };
    }

    private async Task<string> RulesJsonAsync(int packageId)
    {
        using var con = db.CreateConnection();
        var head = await con.QueryFirstOrDefaultAsync<(int? W, int? I, decimal? EW, decimal? EI)>(
            "SELECT IncludedWardDays, IncludedIcuDays, ExtraWardDayRate, ExtraIcuDayRate FROM dbo.HospitalPackageMaster WHERE HospitalPackage_ID = @id", new { id = packageId });
        var prices = await con.QueryAsync<(int BedCategoryId, decimal Amount)>("SELECT BedCategoryId, Amount FROM dbo.HospitalPackageRoomPrice WHERE HospitalPackage_ID = @id", new { id = packageId });
        var caps = await con.QueryAsync<(string Head, decimal CapAmount)>("SELECT Head, CapAmount FROM dbo.HospitalPackageCap WHERE HospitalPackage_ID = @id", new { id = packageId });
        var terms = (await con.QueryAsync<(string T, string Text)>("SELECT TermType, TermText FROM dbo.HospitalPackageTerm WHERE HospitalPackage_ID = @id ORDER BY Sort, TermId", new { id = packageId })).ToList();
        var x = await con.QueryFirstOrDefaultAsync("SELECT AgeFrom, AgeTo, Gender, PayerTypes, ItemiseOnIcu, ItemiseAfterExtraDays, PreAdmitDays, PostDischargeDays, CoverHeads FROM dbo.HospitalPackageMaster WHERE HospitalPackage_ID = @id", new { id = packageId });
        var hg = await con.QueryAsync<(string Head, decimal GstPercent)>("SELECT Head, GstPercent FROM dbo.HospitalPackageHeadGst WHERE HospitalPackage_ID = @id", new { id = packageId });
        return System.Text.Json.JsonSerializer.Serialize(new
        {
            ageFrom = (int?)x?.AgeFrom, ageTo = (int?)x?.AgeTo, gender = (string?)x?.Gender, payerTypes = (string?)x?.PayerTypes, itemiseOnIcu = (bool?)x?.ItemiseOnIcu ?? false,
            itemiseAfterExtraDays = (int?)x?.ItemiseAfterExtraDays, preAdmitDays = (int?)x?.PreAdmitDays, postDischargeDays = (int?)x?.PostDischargeDays, coverHeads = (string?)x?.CoverHeads,
            headGst = hg.Select(g => new { head = g.Head, gstPercent = g.GstPercent }),
            includedWardDays = head.W, includedIcuDays = head.I, extraWardDayRate = head.EW, extraIcuDayRate = head.EI,
            roomPrices = prices.Select(p => new { bedCategoryId = p.BedCategoryId, amount = p.Amount }),
            caps = caps.Select(c => new { head = c.Head, capAmount = c.CapAmount }),
            inclusions = terms.Where(t => t.T == "I").Select(t => t.Text),
            exclusions = terms.Where(t => t.T == "E").Select(t => t.Text)
        });
    }

    [HttpGet]
    public async Task<IActionResult> Index(string? packageType = null, bool? status = null, string? search = null)
    {
        var companyId = User.GetCompanyId();
        var branchId = User.GetCurrentBranchId() ?? 1;

        try
        {
            var packages = (await packageApiClient.GetListAsync(branchId, packageType, status, search, companyId)).ToList();
            var lookups = (await packageApiClient.GetMasterLookupsAsync(branchId, companyId)).ToList();

            var distinctTypes = new List<string>
            {
                "Maternity",
                "Cataract",
                "Surgery",
                "Cardiac",
                "ICU",
                "Wellness Hospitalization",
                "Orthopedic",
                "Laparoscopy",
                "Day Care",
                "General Inpatient"
            };

            // Merge any dynamic package types from existing packages
            foreach (var p in packages)
            {
                if (!string.IsNullOrWhiteSpace(p.Package_Type) && !distinctTypes.Contains(p.Package_Type, StringComparer.OrdinalIgnoreCase))
                {
                    distinctTypes.Add(p.Package_Type);
                }
            }

            var model = new HospitalPackageIndexViewModel
            {
                Packages = packages,
                SelectedBranchId = branchId,
                SelectedPackageType = packageType,
                SelectedStatus = status,
                SearchTerm = search,
                MasterLookups = lookups,
                PackageTypeOptions = distinctTypes.OrderBy(t => t).Select(t => new SelectListItem
                {
                    Value = t,
                    Text = t,
                    Selected = string.Equals(t, packageType, StringComparison.OrdinalIgnoreCase)
                }).ToList(),
                StatusOptions = new List<SelectListItem>
                {
                    new() { Value = "true", Text = "Active Only", Selected = status == true },
                    new() { Value = "false", Text = "Inactive Only", Selected = status == false }
                }
            };

            return View(model);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = "Hospital Package Master";
            return View("ApiDown");
        }
    }

    /// <summary>The list page's model (lookups, package types) - also used by the Create / Edit / Copy page.</summary>
    private async Task<HospitalPackageIndexViewModel> FormModelAsync()
    {
        var companyId = User.GetCompanyId();
        var branchId = User.GetCurrentBranchId() ?? 1;
        var lookups = (await packageApiClient.GetMasterLookupsAsync(branchId, companyId)).ToList();
        var types = new List<string> { "Maternity", "Cataract", "Surgery", "Cardiac", "ICU", "Wellness Hospitalization", "Orthopedic", "Laparoscopy", "Day Care", "General Inpatient" };
        return new HospitalPackageIndexViewModel
        {
            SelectedBranchId = branchId,
            MasterLookups = lookups,
            PackageTypeOptions = types.OrderBy(t => t).Select(t => new SelectListItem { Value = t, Text = t }).ToList()
        };
    }

    private async Task<IActionResult> FormPageAsync(string mode, int? id)
    {
        try
        {
            var model = await FormModelAsync();
            ViewBag.Mode = mode;
            using (var con = db.CreateConnection())
                ViewBag.BedCategories = (await con.QueryAsync<(int Id, string Name)>(
                    "SELECT BedCategoryId, CategoryName FROM dbo.BedCategoryMaster WHERE IsActive = 1 AND (BranchId = @b OR BranchId IS NULL) AND CompanyId = @c ORDER BY CategoryName",
                    new { b = User.GetCurrentBranchId() ?? 1, c = User.GetCompanyId() })).ToList();
            if (id is > 0)
            {
                var package = await packageApiClient.GetByIdAsync(id.Value);
                if (package is null) { TempData["Error"] = "Package not found."; return RedirectToAction(nameof(Index)); }
                ViewBag.PackageJson = System.Text.Json.JsonSerializer.Serialize(package, new System.Text.Json.JsonSerializerOptions(System.Text.Json.JsonSerializerDefaults.Web));
                ViewBag.RulesJson = await RulesJsonAsync(id.Value);
            }
            return View("Form", model);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = "Hospital Package Master";
            return View("ApiDown");
        }
    }

    /// <summary>New package (page; was a pop-up).</summary>
    [HttpGet]
    public Task<IActionResult> Create() => FormPageAsync("Create", null);

    /// <summary>Edit a package on its own page.</summary>
    [HttpGet]
    public Task<IActionResult> Edit(int id) => FormPageAsync("Edit", id);

    /// <summary>Copy: the package's header and lines in a new package (new code, saved as new).</summary>
    [HttpGet]
    public Task<IActionResult> Copy(int id) => FormPageAsync("Copy", id);

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Create(HospitalPackageSaveViewModel model, [Bind(Prefix = "Rules")] PackageRulesForm? rules)
    {
        var companyId = User.GetCompanyId();
        var branchId = User.GetCurrentBranchId() ?? 1;
        model.CompanyId = companyId;
        model.Branch_ID = branchId;

        if (model.ValidTo.HasValue && model.ValidTo.Value < model.ValidFrom)
        {
            TempData["Error"] = "Validity 'To Date' cannot be earlier than 'From Date'.";
            return RedirectToAction(nameof(Index));
        }

        var validDetails = model.Details?.Where(d => !string.IsNullOrWhiteSpace(d.ItemName)).ToList() ?? [];
        if (validDetails.Count == 0)
        {
            TempData["Error"] = "Please add at least one dynamic detail line item to the package.";
            return RedirectToAction(nameof(Index));
        }
        model.Details = validDetails;

        try
        {
            var newId = await packageApiClient.CreateAsync(model, User.GetUserId());
            await SaveRulesAsync(newId, rules);

            await auditLogService.LogAsync("MasterData", "HospitalPackage.Create",
                $"Created Hospital Package: {model.Package_Name} ({model.Package_Code}) [{model.Package_Type}] - Total: {model.TotalPackageAmount:C} [ID: {newId}]",
                branchId: branchId);

            TempData["Success"] = $"Hospital Package '{model.Package_Name}' created successfully.";
        }
        catch (Exception ex)
        {
            TempData["Error"] = "Failed to create package: " + ex.Message;
        }

        return RedirectToAction(nameof(Index));
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Edit(HospitalPackageSaveViewModel model, [Bind(Prefix = "Rules")] PackageRulesForm? rules)
    {
        var companyId = User.GetCompanyId();
        var branchId = User.GetCurrentBranchId() ?? model.Branch_ID;
        model.CompanyId = companyId;
        model.Branch_ID = branchId;

        if (model.ValidTo.HasValue && model.ValidTo.Value < model.ValidFrom)
        {
            TempData["Error"] = "Validity 'To Date' cannot be earlier than 'From Date'.";
            return RedirectToAction(nameof(Index));
        }

        var validDetails = model.Details?.Where(d => !string.IsNullOrWhiteSpace(d.ItemName)).ToList() ?? [];
        if (validDetails.Count == 0)
        {
            TempData["Error"] = "Please add at least one dynamic detail line item to the package.";
            return RedirectToAction(nameof(Index));
        }
        model.Details = validDetails;

        try
        {
            var updated = await packageApiClient.UpdateAsync(model.HospitalPackage_ID, model, User.GetUserId());
            await SaveRulesAsync(model.HospitalPackage_ID, rules);

            await auditLogService.LogAsync("MasterData", "HospitalPackage.Edit",
                $"Updated Hospital Package: {model.Package_Name} ({model.Package_Code}) [{model.Package_Type}] - Total: {model.TotalPackageAmount:C} [ID: {model.HospitalPackage_ID}]",
                branchId: branchId);

            TempData["Success"] = $"Hospital Package '{model.Package_Name}' updated successfully.";
        }
        catch (Exception ex)
        {
            TempData["Error"] = "Failed to update package: " + ex.Message;
        }

        return RedirectToAction(nameof(Index));
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> ToggleStatus(int id)
    {
        var branchId = User.GetCurrentBranchId() ?? 1;
        try
        {
            await packageApiClient.ToggleStatusAsync(id, User.GetUserId());

            await auditLogService.LogAsync("MasterData", "HospitalPackage.ToggleStatus",
                $"Toggled active status for Hospital Package [ID: {id}]",
                branchId: branchId);

            TempData["Success"] = "Hospital Package status updated successfully.";
        }
        catch (Exception ex)
        {
            TempData["Error"] = "Failed to update status: " + ex.Message;
        }

        return RedirectToAction(nameof(Index));
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Delete(int id)
    {
        var branchId = User.GetCurrentBranchId() ?? 1;
        try
        {
            await packageApiClient.DeleteAsync(id, User.GetUserId());

            await auditLogService.LogAsync("MasterData", "HospitalPackage.Delete",
                $"Deleted Hospital Package [ID: {id}]",
                branchId: branchId);

            TempData["Success"] = "Hospital Package deleted successfully.";
        }
        catch (Exception ex)
        {
            TempData["Error"] = "Failed to delete package: " + ex.Message;
        }

        return RedirectToAction(nameof(Index));
    }

    [HttpGet]
    public async Task<IActionResult> GetPackageJson(int id)
    {
        var package = await packageApiClient.GetByIdAsync(id);
        if (package is null) return NotFound();
        return Json(package);
    }

    [HttpGet]
    public async Task<IActionResult> GetPackageViewJson(int id)
    {
        var package = await packageApiClient.GetByIdAsync(id);
        if (package is null) return NotFound();

        return Json(new
        {
            hospitalPackage_ID = package.HospitalPackage_ID,
            package_Code = package.Package_Code,
            package_Name = package.Package_Name,
            package_Type = package.Package_Type,
            branchName = package.BranchName,
            branchCode = package.BranchCode,
            validFrom = package.ValidFrom.ToString("dd MMM yyyy"),
            validTo = package.ValidTo.HasValue ? package.ValidTo.Value.ToString("dd MMM yyyy") : "Ongoing / Open",
            totalPackageAmount = package.TotalPackageAmount,
            description = package.Description,
            rules = await ViewRulesAsync(package.HospitalPackage_ID),
            status = package.Status,
            detailsCount = package.Details.Count,
            heads = package.Details.Select(d => d.DetailHeadType).Distinct().ToList(),
            details = package.Details.OrderBy(d => d.DisplayOrder).Select(d => new
            {
                detailHeadType = d.DetailHeadType,
                itemCode = d.ItemCode,
                itemName = d.ItemName,
                quantity = d.Quantity,
                unitRate = d.UnitRate,
                amount = d.Amount,
                billingFrequency = d.BillingFrequency,
                isMandatory = d.IsMandatory,
                remarks = d.Remarks,
                displayOrder = d.DisplayOrder
            }).ToList()
        });
    }

    [HttpGet]
    public async Task<IActionResult> GetLookups(string? headType = null)
    {
        var branchId = User.GetCurrentBranchId();
        var companyId = User.GetCompanyId();
        var lookups = await packageApiClient.GetMasterLookupsAsync(branchId, companyId);

        if (!string.IsNullOrWhiteSpace(headType))
        {
            lookups = lookups.Where(l => string.Equals(l.DetailHeadType, headType, StringComparison.OrdinalIgnoreCase));
        }

        return Json(lookups);
    }

    // ── Export: the list as filtered on the screen, Excel or CSV, built on the server (Services/ListExport).
    //    Excel has a second sheet with every package's items; the CSV is the package list. ──
    [HttpGet, RequiresPermission("MASTER.HOSPITALPACKAGES", PermissionControls.Export)]
    public async Task<IActionResult> Export(string? format, string? packageType = null, bool? status = null, string? search = null)
    {
        var companyId = User.GetCompanyId();
        var branchId = User.GetCurrentBranchId() ?? 1;
        try
        {
            var packages = (await packageApiClient.GetListAsync(branchId, packageType, status, search, companyId)).ToList();
            var cur = EMR.Common.EmrCurrency.Symbol;
            var list = new ExportSheet("Packages", "Hospital Package Master", [
                new("Package Code"), new("Package Name"), new("Package Type"), new("Branch"), new("Valid From", ExportKind.Date), new("Valid To", ExportKind.Date),
                new($"Package Total ({cur})", ExportKind.Money), new("Detail Heads", ExportKind.Int), new("Items", ExportKind.Int), new("Description"), new("Status")])
                .AddRange(packages, p => [p.Package_Code, p.Package_Name, p.Package_Type, p.BranchName, p.ValidFrom, p.ValidTo, p.TotalPackageAmount,
                    p.DistinctHeadsCount, p.TotalDetailsCount, p.Description, p.Status ? "Active" : "Inactive"]);
            var sheets = new List<ExportSheet> { list };

            if (ListExport.Format(format) == "excel" && packages.Count > 0)
            {
                // the items of each package (a few calls at a time), in the list's order
                using var gate = new SemaphoreSlim(6);
                var full = await Task.WhenAll(packages.Select(async p =>
                {
                    await gate.WaitAsync();
                    try { return await packageApiClient.GetByIdAsync(p.HospitalPackage_ID); }
                    finally { gate.Release(); }
                }));
                var items = new ExportSheet("Package Items", "Hospital Package Items", [
                    new("Package Code"), new("Package Name"), new("Head Category"), new("Item Code"), new("Item / Head Description"),
                    new("Qty", ExportKind.Decimal), new($"Unit Rate ({cur})", ExportKind.Money), new($"Amount ({cur})", ExportKind.Money),
                    new("Frequency"), new("Mandatory", ExportKind.YesNo), new("Remarks")]);
                foreach (var pkg in full.Where(f => f is not null))
                    items.AddRange(pkg!.Details.OrderBy(d => d.DisplayOrder), d => [pkg.Package_Code, pkg.Package_Name, d.DetailHeadType, d.ItemCode, d.ItemName,
                        d.Quantity, d.UnitRate, d.Amount, d.BillingFrequency, d.IsMandatory, d.Remarks]);
                sheets.Add(items);
            }

            string?[] filters = [ListExport.Filter("Package type", packageType), ListExport.Filter("Status", status is null ? null : status.Value ? "Active" : "Inactive"),
                ListExport.Filter("Search", search)];
            await auditLogService.LogActivityAsync("IPD Masters", "MASTER.HOSPITALPACKAGES.Export", $"Hospital package list exported ({ListExport.Format(format)}, {packages.Count} packages)",
                User.GetUserId(), branchId, "IPD");
            return ListExport.File(format, "HospitalPackages", User, filters, sheets);
        }
        catch (HttpRequestException)
        {
            TempData["Error"] = "The list could not be exported: the EMR API is not reachable. Try again in a moment.";
            return this.RedirectToActionEncrypted(nameof(Index), new { packageType, status, search });
        }
    }
}
