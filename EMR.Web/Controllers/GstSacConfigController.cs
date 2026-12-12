using Dapper;
using EMR.Shared.Security;
using EMR.Web.Data;
using EMR.Web.Extensions;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>
/// Settings > GST &amp; SAC Configuration (SETTINGS.GSTSAC, SQLScripts/2631): the one place for GST of the hospital's services.
/// Tax codes (SAC, GST %, exempt), each rate category's tax code (IPD heads, OPD, LAB, membership) with "apply GST" for
/// the categories billing can take it from (IPD now), item overrides, and the IPD GST settings of the branch.
/// Pharmacy keeps its HSN setup (Pharmacy Master > HSN &amp; GST Rate).
/// </summary>
[Authorize]
public class GstSacConfigController(IDbConnectionFactory db, IActionPermissionGuard permissionGuard, IAuditLogService audit) : Controller
{
    public const string Page = "SETTINGS.GSTSAC";

    public sealed class TaxCodeRow
    {
        public int TaxCodeId { get; set; }
        public string SacCode { get; set; } = "";
        public string Description { get; set; } = "";
        public decimal GstPercent { get; set; }
        public bool IsExempt { get; set; }
        public DateTime? ValidFrom { get; set; }
        public DateTime? ValidTo { get; set; }
        public bool IsActive { get; set; } = true;
    }

    public sealed class CategoryRow
    {
        public string CategoryCode { get; set; } = "";
        public string Module { get; set; } = "";
        public string Title { get; set; } = "";
        public bool GstFromConfig { get; set; }
        public int? TaxCodeId { get; set; }
        public bool ApplyGst { get; set; }
    }

    public sealed class OverrideRow
    {
        public int OverrideId { get; set; }
        public string CategoryCode { get; set; } = "";
        public string CategoryTitle { get; set; } = "";
        public string ItemCode { get; set; } = "";
        public string? ItemName { get; set; }
        public int TaxCodeId { get; set; }
        public string SacCode { get; set; } = "";
        public decimal GstPercent { get; set; }
        public bool IsExempt { get; set; }
    }

    public sealed class IpdSettingsRow
    {
        public string? GSTCode { get; set; }
        public decimal IpdRoomGstThreshold { get; set; }
        public bool PharmacyIpdGstExempt { get; set; }
        /// <summary>0 = this branch charges no GST on IPD bills (charges and room rent at 0 %).</summary>
        public bool IpdGstEnabled { get; set; } = true;
    }

    public sealed class PageModel
    {
        public List<TaxCodeRow> TaxCodes { get; set; } = [];
        public List<CategoryRow> Categories { get; set; } = [];
        public List<OverrideRow> Overrides { get; set; } = [];
        public IpdSettingsRow? Ipd { get; set; }
        public string? BranchName { get; set; }
        public bool CanEdit { get; set; }
    }

    public sealed class MappingForm
    {
        public List<CategoryRow> Rows { get; set; } = [];
    }

    private int CompanyId => User.GetCompanyId();
    private IActionResult Fail(string message) => Json(new { success = false, error = message });

    [HttpGet]
    public async Task<IActionResult> Index()
    {
        using var con = db.CreateConnection();
        var branchId = User.GetCurrentBranchId();
        var m = new PageModel
        {
            TaxCodes = (await con.QueryAsync<TaxCodeRow>(
                "SELECT TaxCodeId, SacCode, Description, GstPercent, IsExempt, ValidFrom, ValidTo, IsActive FROM dbo.TaxCodeMaster WHERE CompanyId = @c ORDER BY SacCode, GstPercent",
                new { c = CompanyId })).ToList(),
            Categories = (await con.QueryAsync<CategoryRow>(@"
                SELECT g.CategoryCode, g.Module, g.Title, g.GstFromConfig, m.TaxCodeId, ISNULL(m.ApplyGst, 0) AS ApplyGst
                FROM dbo.GstCategory g LEFT JOIN dbo.GstCategoryMap m ON m.CategoryCode = g.CategoryCode AND m.CompanyId = @c
                ORDER BY g.Sort", new { c = CompanyId })).ToList(),
            Overrides = (await con.QueryAsync<OverrideRow>(@"
                SELECT o.OverrideId, o.CategoryCode, g.Title AS CategoryTitle, o.ItemCode, o.ItemName, o.TaxCodeId, t.SacCode, t.GstPercent, t.IsExempt
                FROM dbo.GstItemOverride o JOIN dbo.GstCategory g ON g.CategoryCode = o.CategoryCode
                JOIN dbo.TaxCodeMaster t ON t.TaxCodeId = o.TaxCodeId
                WHERE o.CompanyId = @c AND o.IsActive = 1 ORDER BY g.Sort, o.ItemCode", new { c = CompanyId })).ToList(),
            CanEdit = await permissionGuard.AllowsAsync(HttpContext, Page, "EDIT")
        };
        if (branchId is > 0)
        {
            m.Ipd = await con.QueryFirstOrDefaultAsync<IpdSettingsRow>(
                "SELECT GSTCode, IpdRoomGstThreshold, PharmacyIpdGstExempt, IpdGstEnabled FROM dbo.HospitalSettings WHERE BranchId = @b", new { b = branchId });
            m.BranchName = await con.ExecuteScalarAsync<string?>("SELECT BranchName FROM dbo.Branchmaster WHERE BranchID = @b", new { b = branchId });
        }
        return View(m);
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> SaveTaxCode([FromForm] TaxCodeRow r)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, Page, "EDIT")) return Fail(PermissionFilter.DeniedMessage);
        r.SacCode = (r.SacCode ?? "").Trim();
        r.Description = (r.Description ?? "").Trim();
        if (!System.Text.RegularExpressions.Regex.IsMatch(r.SacCode, @"^\d{4,8}$")) return Fail("SAC code must be 4 to 8 digits (e.g. 999311).");
        if (r.Description.Length == 0) return Fail("Enter a description.");
        if (r.IsExempt) r.GstPercent = 0;
        if (r.GstPercent is < 0 or > 28) return Fail("GST % must be between 0 and 28.");
        if (r.ValidFrom.HasValue && r.ValidTo.HasValue && r.ValidTo < r.ValidFrom) return Fail("Valid To must be on or after Valid From.");
        using var con = db.CreateConnection();
        var p = new { c = CompanyId, r.TaxCodeId, r.SacCode, r.Description, r.GstPercent, r.IsExempt, r.ValidFrom, r.ValidTo, r.IsActive, u = User.GetUserId() };
        if (r.TaxCodeId > 0)
            await con.ExecuteAsync(@"UPDATE dbo.TaxCodeMaster SET SacCode = @SacCode, Description = @Description, GstPercent = @GstPercent, IsExempt = @IsExempt,
                ValidFrom = @ValidFrom, ValidTo = @ValidTo, IsActive = @IsActive, ModifiedBy = @u, ModifiedDate = GETDATE()
                WHERE TaxCodeId = @TaxCodeId AND CompanyId = @c", p);
        else
            await con.ExecuteAsync(@"INSERT dbo.TaxCodeMaster (CompanyId, SacCode, Description, GstPercent, IsExempt, ValidFrom, ValidTo, IsActive, CreatedBy)
                VALUES (@c, @SacCode, @Description, @GstPercent, @IsExempt, @ValidFrom, @ValidTo, @IsActive, @u)", p);
        await audit.LogAsync("MasterData", "GstSac.TaxCode", $"Tax code {r.SacCode} - {r.Description} ({(r.IsExempt ? "exempt" : r.GstPercent + "%")}) saved", User.GetUserId(), User.GetCurrentBranchId());
        return Json(new { success = true });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> SaveMappings([FromBody] MappingForm form)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, Page, "EDIT")) return Fail(PermissionFilter.DeniedMessage);
        using var con = db.CreateConnection();
        var valid = (await con.QueryAsync<string>("SELECT CategoryCode FROM dbo.GstCategory WHERE GstFromConfig = 1")).ToHashSet();
        foreach (var r in form.Rows ?? [])
        {
            if (r.TaxCodeId is not > 0) r.TaxCodeId = null;
            var apply = r.ApplyGst && valid.Contains(r.CategoryCode) && r.TaxCodeId != null;
            await con.ExecuteAsync(@"
                IF NOT EXISTS (SELECT 1 FROM dbo.GstCategory WHERE CategoryCode = @cat) RETURN;
                IF @tax IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TaxCodeMaster WHERE TaxCodeId = @tax AND CompanyId = @c) RETURN;
                MERGE dbo.GstCategoryMap AS t USING (SELECT @c AS CompanyId, @cat AS CategoryCode) s
                ON t.CompanyId = s.CompanyId AND t.CategoryCode = s.CategoryCode
                WHEN MATCHED THEN UPDATE SET TaxCodeId = @tax, ApplyGst = @apply, ModifiedBy = @u, ModifiedDate = GETDATE()
                WHEN NOT MATCHED THEN INSERT (CompanyId, CategoryCode, TaxCodeId, ApplyGst, ModifiedBy, ModifiedDate) VALUES (@c, @cat, @tax, @apply, @u, GETDATE());",
                new { c = CompanyId, cat = r.CategoryCode, tax = r.TaxCodeId, apply, u = User.GetUserId() });
        }
        await audit.LogAsync("MasterData", "GstSac.Mappings", "GST & SAC category mappings saved", User.GetUserId(), User.GetCurrentBranchId());
        return Json(new { success = true });
    }

    /// <summary>Item exceptions: search the master of a category so the item code is exactly the one charges carry
    /// (Procedure Master, Hospital Service Master, Hospital Package Master; other heads: items already charged in IPD).</summary>
    [HttpGet]
    public async Task<IActionResult> SearchItems(string categoryCode, string? q)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, Page, "EDIT")) return Json(new { results = Array.Empty<object>() });
        q = (q ?? "").Trim(); var like = "%" + q.Replace("[", "[[]").Replace("%", "[%]").Replace("_", "[_]") + "%";
        var b = User.GetCurrentBranchId() ?? 1;
        var head = (categoryCode ?? "").StartsWith("IPD_") ? categoryCode![4..] : "";
        var sql = categoryCode switch
        {
            "IPD_PROCEDURE" => "SELECT TOP 30 ProcedureCode AS Code, ProcedureName AS Name, ProcedureCategory AS Info FROM dbo.ProcedureMaster WHERE BranchId = @b AND IsActive = 1 AND NULLIF(ProcedureCode, '') IS NOT NULL AND (ProcedureName LIKE @like OR ProcedureCode LIKE @like) ORDER BY ProcedureName",
            "IPD_SERVICE" => "SELECT TOP 30 ServiceCode AS Code, ServiceName AS Name, ServiceType AS Info FROM dbo.HospitalServiceMaster WHERE BranchId = @b AND IsActive = 1 AND NULLIF(ServiceCode, '') IS NOT NULL AND (ServiceName LIKE @like OR ServiceCode LIKE @like) ORDER BY ServiceName",
            "IPD_PACKAGE" => "SELECT TOP 30 Package_Code AS Code, Package_Name AS Name, Package_Type AS Info FROM dbo.HospitalPackageMaster WHERE Branch_ID = @b AND Status = 1 AND (Package_Name LIKE @like OR Package_Code LIKE @like) ORDER BY Package_Name",
            _ => @"SELECT TOP 30 c.ItemCode AS Code, MAX(c.ItemName) AS Name, CAST(N'charged before' AS NVARCHAR(50)) AS Info FROM dbo.IpdCharge c JOIN dbo.IpdAdmission a ON a.AdmissionId = c.AdmissionId
                   WHERE a.CompanyId = @co AND c.Head = @head AND NULLIF(c.ItemCode, '') IS NOT NULL AND (c.ItemName LIKE @like OR c.ItemCode LIKE @like)
                   GROUP BY c.ItemCode ORDER BY MAX(c.ItemName)"
        };
        using var con = db.CreateConnection();
        var rows = await con.QueryAsync<(string Code, string Name, string? Info)>(sql, new { b, co = CompanyId, head, like });
        return Json(new { results = rows.Select(r => new { id = r.Code, text = $"{r.Name} · {r.Code}", name = r.Name, info = r.Info }) });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> SaveOverride(string categoryCode, string itemCode, string? itemName, int taxCodeId)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, Page, "EDIT")) return Fail(PermissionFilter.DeniedMessage);
        itemCode = (itemCode ?? "").Trim();
        if (itemCode.Length == 0) return Fail("Enter the item code (as on the bill / master).");
        using var con = db.CreateConnection();
        var ok = await con.ExecuteScalarAsync<int>(@"SELECT CASE WHEN EXISTS (SELECT 1 FROM dbo.GstCategory WHERE CategoryCode = @cat)
                 AND EXISTS (SELECT 1 FROM dbo.TaxCodeMaster WHERE TaxCodeId = @tax AND CompanyId = @c) THEN 1 ELSE 0 END",
            new { cat = categoryCode, tax = taxCodeId, c = CompanyId });
        if (ok == 0) return Fail("Choose the category and the tax code.");
        await con.ExecuteAsync(@"
            MERGE dbo.GstItemOverride AS t USING (SELECT @c AS CompanyId, @cat AS CategoryCode, @code AS ItemCode) s
            ON t.CompanyId = s.CompanyId AND t.CategoryCode = s.CategoryCode AND t.ItemCode = s.ItemCode
            WHEN MATCHED THEN UPDATE SET ItemName = @name, TaxCodeId = @tax, IsActive = 1
            WHEN NOT MATCHED THEN INSERT (CompanyId, CategoryCode, ItemCode, ItemName, TaxCodeId, CreatedBy) VALUES (@c, @cat, @code, @name, @tax, @u);",
            new { c = CompanyId, cat = categoryCode, code = itemCode, name = string.IsNullOrWhiteSpace(itemName) ? null : itemName.Trim(), tax = taxCodeId, u = User.GetUserId() });
        await audit.LogAsync("MasterData", "GstSac.Override", $"GST override {categoryCode} / {itemCode} saved", User.GetUserId(), User.GetCurrentBranchId());
        return Json(new { success = true });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> DeleteOverride(int id)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, Page, "EDIT")) return Fail(PermissionFilter.DeniedMessage);
        using var con = db.CreateConnection();
        await con.ExecuteAsync("UPDATE dbo.GstItemOverride SET IsActive = 0 WHERE OverrideId = @id AND CompanyId = @c", new { id, c = CompanyId });
        await audit.LogAsync("MasterData", "GstSac.Override", $"GST override #{id} removed", User.GetUserId(), User.GetCurrentBranchId());
        return Json(new { success = true });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> SaveIpdSettings([FromForm] IpdSettingsRow r)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, Page, "EDIT")) return Fail(PermissionFilter.DeniedMessage);
        if (User.GetCurrentBranchId() is not > 0) return Fail("Select a branch first.");
        if (r.IpdRoomGstThreshold < 0) return Fail("The room-rent threshold cannot be negative.");
        var gstin = (r.GSTCode ?? "").Trim().ToUpperInvariant();
        if (gstin.Length > 0 && !System.Text.RegularExpressions.Regex.IsMatch(gstin, @"^\d{2}[A-Z0-9]{13}$")) return Fail("GSTIN must be 15 characters (state code + PAN + 3).");
        using var con = db.CreateConnection();
        await con.ExecuteAsync("UPDATE dbo.HospitalSettings SET GSTCode = @g, IpdRoomGstThreshold = @t, PharmacyIpdGstExempt = @p, IpdGstEnabled = @e WHERE BranchId = @b",
            new { g = gstin.Length == 0 ? null : gstin, t = r.IpdRoomGstThreshold, p = r.PharmacyIpdGstExempt, e = r.IpdGstEnabled, b = User.GetCurrentBranchId() });
        await audit.LogAsync("MasterData", "GstSac.IpdSettings", $"IPD GST settings saved (GST on IPD bills {(r.IpdGstEnabled ? "on" : "off")}, room threshold {r.IpdRoomGstThreshold}, pharmacy IPD exempt {r.PharmacyIpdGstExempt})", User.GetUserId(), User.GetCurrentBranchId());
        return Json(new { success = true });
    }
}
