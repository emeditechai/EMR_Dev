using System.Text.Json;
using EMR.Web.Extensions;
using EMR.Web.Services;
using EMR.Web.Services.Notifications;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>Pharmacy > Inventory > Opening Stock (PHARMACY.OPENINGSTOCK, SQLScripts/2649): the stock held on the day the pharmacy
/// (or a new store) starts using the module. Each line brings a new batch (item, batch no, expiry, MRP, purchase rate, quantity).
/// Same maker-checker flow as Stock Adjustment: draft -> submit -> approve, where approval creates the batches, brings the stock in
/// (ledger OPEN) and posts Dr Pharmacy Inventory / Cr Opening Balance Difference.</summary>
public class PhOpeningStockController(IPharmacyInventoryService inventory, IPharmacyPurchaseService purchase, INotificationService n, IAuditLogService a)
    : PharmacyInventoryControllerBase(inventory, n, a)
{
    private const string Kind = "OPENING", Module = "PHARMACY.OPENINGSTOCK", Title = "Opening Stock";

    [HttpGet]
    public async Task<IActionResult> Index(string? status)
    {
        ViewBag.Kind = Kind; ViewBag.Title = Title; ViewBag.Status = status; ViewBag.Page = Module;
        ViewBag.Opening = await Inventory.OpeningStatusAsync(CompanyId, BranchId);
        return View("~/Views/PharmacyInventory/Adjustments.cshtml", await Inventory.AdjustmentsAsync(CompanyId, BranchId, Kind, status));
    }

    [HttpGet]
    public async Task<IActionResult> Form(int id = 0)
    {
        var d = id > 0 ? await Inventory.GetOpeningAsync(CompanyId, BranchId, id) : new PhInvDoc { Kind = Kind };
        if (d == null || d.Kind != Kind) return NotFound();
        ViewBag.Stores = await Inventory.StoresAsync(CompanyId, BranchId, "ANY");
        ViewBag.Page = Module; ViewBag.Title = Title; ViewBag.UserId = UserId;
        ViewBag.Approvers = await Inventory.MatrixApproversAsync(CompanyId, Module, BranchId);
        return View("~/Views/PharmacyInventory/OpeningForm.cshtml", d);
    }

    /// <summary>Items for a line (all active stocked items, in stock or not).</summary>
    [HttpGet]
    public async Task<IActionResult> ItemSearch(string? q) =>
        Json(string.IsNullOrWhiteSpace(q) || q.Trim().Length < 2 ? [] : await purchase.ItemSearchAsync(CompanyId, BranchId, q.Trim()));

    /// <summary>Items by code / barcode for a file of opening stock (the rows are read in the browser).</summary>
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Resolve([FromForm] string? codes)
    {
        var list = string.IsNullOrWhiteSpace(codes) ? [] : JsonSerializer.Deserialize<List<string>>(codes) ?? [];
        return Json(list.Count == 0 ? [] : await Inventory.OpeningItemsAsync(CompanyId, BranchId, list));
    }

    /// <summary>Called by the page (fetch): answers { id, error, url } so a refused line is marked without losing what was typed.</summary>
    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Save([FromForm] string? json)
    {
        PhInvDoc? d;
        try { d = string.IsNullOrWhiteSpace(json) ? null : JsonSerializer.Deserialize<PhInvDoc>(json, Json); }
        catch (JsonException) { d = null; }
        if (d == null) return Json(new { id = 0, error = "Nothing to save." });
        d.Kind = Kind;
        var (id, err) = await Inventory.SaveOpeningAsync(CompanyId, BranchId, d, UserId);
        if (err != null) return Json(new { id = 0, error = err });
        await LogAsync("OpeningSave", $"{Title} #{id} saved ({d.Lines.Count} lines)");
        TempData["Success"] = "Saved as draft.";
        return Json(new { id, error = (string?)null, url = Url.ActionEncrypted(nameof(Form), new { id }) });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Submit(int id)
    {
        var err = await Inventory.AdjustmentActionAsync(CompanyId, BranchId, id, "submit", null, UserId);
        if (err == null)
        {
            await LogAsync("OpeningSubmit", $"{Title} #{id} submitted");
            await NotifyApproversAsync(Module, $"{Title} to approve", $"{User.Identity?.Name} submitted pharmacy opening stock for approval.", Url.ActionEncrypted(nameof(Form), new { id })!, id);
        }
        return Back(err, "Submitted for approval.", new { id });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Approve(int id, string? remarks)
    {
        var err = await ApproverCheckAsync(Module) ?? await Inventory.AdjustmentActionAsync(CompanyId, BranchId, id, "approve", remarks, UserId);
        if (err == null) await LogAsync("OpeningApprove", $"{Title} #{id} approved: batches created, stock in, books posted");
        return Back(err, "Approved: the stock is in and posted to the books.", new { id });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Reject(int id, string? remarks)
    {
        var err = await ApproverCheckAsync(Module) ?? await Inventory.AdjustmentActionAsync(CompanyId, BranchId, id, "reject", remarks, UserId);
        if (err == null) await LogAsync("OpeningReject", $"{Title} #{id} rejected: {remarks}");
        return Back(err, "Rejected.", new { id });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Cancel(int id, string? remarks) => Back(await Inventory.AdjustmentActionAsync(CompanyId, BranchId, id, "cancel", remarks, UserId), "Cancelled.", new { id });

    [HttpGet]
    public async Task<IActionResult> Print(int id)
    {
        var d = await Inventory.GetOpeningAsync(CompanyId, BranchId, id);
        if (d == null) return NotFound();
        ViewBag.Header = await purchase.BranchHeaderAsync(BranchId);
        return View("~/Views/PharmacyInventory/Print.cshtml", d);
    }
}
