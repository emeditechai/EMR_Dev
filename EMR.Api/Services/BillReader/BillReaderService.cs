using System.Collections.Concurrent;
using System.Data;
using Dapper;
using EMR.Api.Data;

namespace EMR.Api.Services.BillReader;

public interface IBillReaderService
{
    Task<BillReadResult> ReadAsync(int companyId, int branchId, byte[] file, string fileName, CancellationToken ct);
    Task<int> LearnAsync(int companyId, int? supplierId, string pairsJson, int? userId = null);
}

/// <summary>
/// Reads a supplier's bill (SQLScripts/2367): text (BillTextSource) -> layout (BillParser, ML heading model) -> supplier by GSTIN
/// or name, items by learnt names / code / ML similarity (BillItemMatcher), GST from the Item Master when the bill does not show it.
/// The matcher of a company is cached and rebuilt after 10 minutes or when the users teach it new names.
/// </summary>
public sealed class BillReaderService(IDbConnectionFactory db, BillTextSource source, ILogger<BillReaderService> logger) : IBillReaderService
{
    private sealed record ItemRow(int ItemId, string ItemCode, string ItemName, string? Strength, string? PackSize, string? GenericName, string? ManufacturerName, string? Barcode, decimal GstPercent, int ConversionQty);
    private sealed record SupplierRow(int SupplierId, string SupplierName, string? Gstin, string? DrugLicenceNo, string? Phone);
    private sealed record AliasRow(int SupplierId, string BillText, int ItemId, int Hits);
    private sealed record Catalog(BillItemMatcher Matcher, Dictionary<int, ItemRow> Items, List<SupplierRow> Suppliers);

    private static readonly ConcurrentDictionary<int, Catalog> Cache = new();

    private async Task<Catalog> CatalogAsync(int companyId)
    {
        if (Cache.TryGetValue(companyId, out var c) && (DateTime.UtcNow - c.Matcher.Built).TotalMinutes < 10) return c;
        using var con = db.CreateConnection();
        using var m = await con.QueryMultipleAsync("dbo.usp_Api_PhBill_Catalog", new { CompanyId = companyId }, commandType: CommandType.StoredProcedure);
        var items = (await m.ReadAsync<ItemRow>()).ToList();
        var sups = (await m.ReadAsync<SupplierRow>()).ToList();
        var aliases = (await m.ReadAsync<AliasRow>()).ToList();
        var matcher = new BillItemMatcher(items.Select(i => (i.ItemId, i.ItemCode, i.ItemName, i.Strength, i.PackSize, i.GenericName, i.Barcode)),
                                          aliases.OrderBy(a => a.Hits).Select(a => (a.SupplierId, a.BillText, a.ItemId)));
        c = new Catalog(matcher, items.ToDictionary(i => i.ItemId), sups);
        Cache[companyId] = c;
        return c;
    }

    public async Task<BillReadResult> ReadAsync(int companyId, int branchId, byte[] file, string fileName, CancellationToken ct)
    {
        var started = DateTime.UtcNow;
        using var text = await source.ReadAsync(file, fileName, ct);
        var res = BillParser.Parse(text);
        res.OcrConfidence = text.Words.Count == 0 ? 0 : Math.Round(text.Words.Average(w => w.Confidence), 2);
        var columnsFound = res.Columns.ToList();
        var rowsRead = res.Lines.Count;
        var check = BillVerifier.Verify(res);           // line maths, totals, GST from the bill
        var cat = await CatalogAsync(companyId);

        // supplier: GSTIN first, then the name printed on top (character similarity)
        string supplierHow;
        if (res.SupplierGstin != null && cat.Suppliers.FirstOrDefault(s => string.Equals(s.Gstin?.Trim(), res.SupplierGstin, StringComparison.OrdinalIgnoreCase)) is { } byGst)
        { res.SupplierId = BillField<int?>.Of(byGst.SupplierId, 0.98); res.SupplierName = byGst.SupplierName; supplierHow = $"Supplier {byGst.SupplierName} found by its GSTIN."; }
        else if (res.SupplierName is { Length: > 2 } printed)
        {
            var best = cat.Suppliers.Select(s => (s, score: Similar(printed, s.SupplierName))).OrderByDescending(x => x.score).FirstOrDefault();
            if (best.s != null && best.score >= 0.55) { res.SupplierId = BillField<int?>.Of(best.s.SupplierId, Math.Min(0.8, best.score)); res.SupplierName = best.s.SupplierName; supplierHow = $"Supplier {best.s.SupplierName} found by the name printed (\"{printed}\") - check it."; }
            else { res.Notes.Add($"Supplier \"{printed}\" is not in the Supplier Master: pick the supplier."); supplierHow = $"\"{printed}\" is not in the Supplier Master{(res.SupplierGstin != null ? $" (GSTIN {res.SupplierGstin})" : "")}: pick the supplier, or add it to the Supplier Master."; }
        }
        else supplierHow = "The supplier's name was not found: pick the supplier.";
        var sid = res.SupplierId.Value ?? 0;
        if (res.Source == "OCR") foreach (var l in res.Lines) if (l.BatchNo.Value != null) l.BatchNo.Confidence = Math.Min(l.BatchNo.Confidence, 0.6);   // O / 0, I / 1 in batch numbers

        var gstFromMaster = 0;
        foreach (var l in res.Lines)
        {
            if (l.BillText.Length == 0) { l.MatchedBy = "NONE"; continue; }
            var (id, name, score, by, alts) = cat.Matcher.Match(l.BillText, sid);
            l.ItemId = id; l.ItemName = name; l.MatchScore = Math.Round(score, 2); l.MatchedBy = by; l.Alternatives = alts.Select(a => new BillAlternative(a.Item1, a.Item2, a.Item3)).ToList();
            if (id is int iid && cat.Items.TryGetValue(iid, out var it) && l.GstPercent.Value == null)
            { l.GstPercent = BillField<decimal?>.Of(it.GstPercent, 0.6); gstFromMaster++; }   // from the Item Master's HSN - the bill did not show it
        }

        // the bill counts pieces (QTY (pcs)), the form counts packs: quantity / pack size, rate x pack size
        var units = new List<string>();
        if (res.QtyInPieces)
            foreach (var l in res.Lines.Where(l => l.ItemId != null && l.Qty.Value is > 0))
            {
                var conv = cat.Items[l.ItemId!.Value].ConversionQty;
                if (conv <= 1) continue;
                l.BillQty = l.Qty.Value; l.BillRate = l.Rate.Value;
                var packs = l.Qty.Value!.Value / conv;
                l.Qty = BillField<decimal?>.Of(Math.Round(packs, 3), packs == Math.Round(packs) ? l.Qty.Confidence : 0.5);
                if (l.Rate.Value is decimal r) l.Rate = BillField<decimal?>.Of(Math.Round(r * conv, 2), l.Rate.Confidence);
                if (l.FreeQty.Value is > 0) l.FreeQty = BillField<decimal?>.Of(Math.Round(l.FreeQty.Value!.Value / conv, 3), 0.6);
                units.Add($"{l.ItemName}: {l.BillQty:0.##} pieces x {l.BillRate:0.00} = {l.Qty.Value:0.###} pack(s) of {conv} x {l.Rate.Value:0.00}"
                          + (packs == Math.Round(packs) ? "" : " - not whole packs: check the quantity"));
            }
        BillVerifier.NetAmount(res, check);

        var ids = res.Lines.Where(l => l.ItemId != null).Select(l => l.ItemId!.Value).Distinct().ToList();
        if (ids.Count > 0)
        {
            using var con = db.CreateConnection();
            res.Items = (await con.QueryAsync("dbo.usp_Api_PhBill_ItemInfo", new { CompanyId = companyId, BranchId = branchId, Ids = string.Join(',', ids) }, commandType: CommandType.StoredProcedure))
                        .Select(r => (IDictionary<string, object?>)(IDictionary<string, object>)r).ToList();
        }
        res.Steps = Steps(res, text, columnsFound, rowsRead, check, supplierHow, gstFromMaster, units);
        logger.LogInformation("Bill read ({Source}, {Pages} page(s)): {Lines} lines, {Matched} matched, in {Ms} ms",
            res.Source, res.Pages, res.Lines.Count, res.Lines.Count(l => l.ItemId != null), (int)(DateTime.UtcNow - started).TotalMilliseconds);
        return res;
    }

    private static string Via(string by) => by switch { "LEARNT" => "learnt from earlier bills", "CODE" => "by code", _ => "by name" };

    /// <summary>The review panel: what each step found, green / amber / red.</summary>
    private static List<BillStep> Steps(BillReadResult res, BillText text, List<string> columns, int rowsRead, BillVerifier.Report check, string supplierHow,
                                        int gstFromMaster, List<string> units)
    {
        var steps = new List<BillStep>();
        BillStep Add(string key, string title, string status, string summary, IEnumerable<string>? details = null)
        { var s = new BillStep { Key = key, Title = title, Status = status, Summary = summary, Details = details?.ToList() ?? [] }; steps.Add(s); return s; }

        // 1 reading the file
        if (res.Source == "PDF_TEXT") Add("READ", "Read the bill", "OK", $"Digital PDF: text taken as it is ({text.Words.Count} words, {res.Pages} page(s)).");
        else
        {
            var q = res.OcrConfidence;
            Add("READ", "Read the bill", q >= 0.75 ? "OK" : "WARN",
                $"Photo / scan read with OCR: {text.Words.Count} words, {res.Pages} page(s), clarity {q:P0}."
                + (q < 0.75 ? " The picture is not very clear - every figure was checked against the bill's own maths below." : ""),
                res.Notes.Where(n => n.StartsWith("The photo") || n.StartsWith("The page") || n.StartsWith("The PDF") || n.StartsWith("Only")));
        }
        // 2 supplier
        var gst = res.SupplierGstin == null ? "GSTIN not found on the bill."
                : res.GstinConfirmed ? $"GSTIN {res.SupplierGstin}{(res.GstinRepaired ? " (characters misread by OCR were corrected)" : "")} - check digit correct ✓"
                : $"GSTIN read as {res.SupplierGstin} but its check digit does not agree - check it.";
        Add("SUPPLIER", "Supplier", res.SupplierId.Value != null && res.SupplierId.Confidence >= 0.9 ? "OK" : res.SupplierId.Value != null ? "WARN" : "FAIL", supplierHow, [gst]);
        // 3 bill no / date
        var inv = new List<string>();
        inv.Add(res.InvoiceNo.Value != null ? $"Bill no. {res.InvoiceNo.Value}" : "Bill no. not found - type it.");
        inv.Add(res.InvoiceDate.Value is DateTime d ? $"Bill date {d:dd-MMM-yyyy}{(res.InvoiceDate.Confidence < 0.75 ? " - check it" : "")}" : "Bill date not found - enter it.");
        Add("INVOICE", "Bill no. and date", res.InvoiceNo.Value != null && res.InvoiceDate.Value != null ? (res.Source == "OCR" ? "WARN" : "OK") : "FAIL",
            string.Join(" · ", inv), res.Source == "OCR" && res.InvoiceNo.Value != null ? ["Read by OCR: compare the bill no. with the paper bill."] : null);
        // 4 item table
        Add("TABLE", "Item table", res.Lines.Count > 0 ? "OK" : "FAIL",
            res.Lines.Count > 0 ? $"{res.Lines.Count} product line(s) read{(check.Dropped > 0 ? $" ({check.Dropped} other row(s) left out)" : "")}." : "No product lines could be read.",
            (columns.Count > 0 ? new[] { "Columns: " + string.Join(", ", columns.Select(c => c.Split(':')[0].ToLowerInvariant())) } : [])
            .Concat(res.QtyInPieces ? ["The quantity column counts pieces (tablets / capsules), not packs."] : []));
        // 5 line maths
        Add("MATHS", "Quantity x rate = amount", check.Unbalanced > 0 || res.Lines.Any(l => l.Notes.Any(n => n.StartsWith("Quantity x rate does not"))) ? "FAIL" : check.Corrected > 0 ? "WARN" : "OK",
            $"{check.Balanced} line(s) add up as read" + (check.Corrected > 0 ? $", {check.Corrected} add up after correcting OCR slips" : "")
            + (res.Lines.Count(l => l.Notes.Any(n => n.StartsWith("Quantity x rate does not"))) is var bad and > 0 ? $", {bad} do not add up - check them" : "") + ".",
            check.LineMaths);
        // 6 totals
        Add("TOTALS", "Totals", check.TotalsStatus == "INFO" ? "WARN" : check.TotalsStatus,
            res.InvoiceAmount.Value is decimal net ? $"Net amount {net:#,##0.00}" + (res.InvoiceAmount.Confidence < 0.75 ? " - check it" : " ✓") : "Totals not found.", check.Totals);
        // 7 GST
        Add("GST", "GST %", gstFromMaster > 0 || check.GstStatus == "WARN" ? "WARN" : "OK",
            gstFromMaster > 0 ? $"{gstFromMaster} line(s) take the Item Master's GST % (not readable on the bill)." : "GST % taken from the bill.", check.Gst);
        // 8 items
        var matched = res.Lines.Where(l => l.ItemId != null).ToList();
        var weak = matched.Where(l => l.MatchScore < 0.75 && l.MatchedBy != "LEARNT" && l.MatchedBy != "CODE").ToList();
        var none = res.Lines.Where(l => l.ItemId == null).ToList();
        Add("ITEMS", "Items", none.Count > 0 ? "FAIL" : weak.Count > 0 ? "WARN" : "OK",
            $"{matched.Count} of {res.Lines.Count} matched to the Item Master" + (weak.Count > 0 ? $", {weak.Count} to check" : "") + (none.Count > 0 ? $", {none.Count} not found - pick them" : "") + ".",
            res.Lines.Select(l => l.ItemId != null
                ? $"\"{l.BillText}\" → {l.ItemName} ({l.MatchScore:P0}, {Via(l.MatchedBy)})"
                : $"\"{l.BillText}\" → not in the Item Master" + (l.Alternatives.Count > 0 ? $" (nearest: {string.Join(", ", l.Alternatives.Take(2).Select(a => a.ItemName))})" : "")));
        if (units.Count > 0) Add("UNITS", "Pieces to packs", "WARN", $"{units.Count} line(s) converted from pieces to packs - check the quantities.", units);
        return steps;
    }

    public async Task<int> LearnAsync(int companyId, int? supplierId, string pairsJson, int? userId = null)
    {
        using var con = db.CreateConnection();
        var n = await con.ExecuteScalarAsync<int>("dbo.usp_Api_PhBill_Learn", new { CompanyId = companyId, SupplierId = supplierId, Pairs = pairsJson, UserId = userId }, commandType: CommandType.StoredProcedure);
        Cache.TryRemove(companyId, out _);   // the next bill uses what was just learnt
        return n;
    }

    /// <summary>Dice similarity of character bigrams (ignoring "PVT LTD", "PHARMA" ...).</summary>
    private static double Similar(string a, string b)
    {
        static HashSet<string> G(string s)
        {
            s = System.Text.RegularExpressions.Regex.Replace(s.ToUpperInvariant(), @"\b(PVT|LTD|LIMITED|PRIVATE|PHARMA|PHARMACEUTICALS?|DISTRIBUTORS?|AGENCIES|AGENCY|M/S|AND|&)\b|[^A-Z0-9]", "");
            var g = new HashSet<string>();
            for (var i = 0; i < s.Length - 1; i++) g.Add(s.Substring(i, 2));
            return g;
        }
        var x = G(a); var y = G(b);
        return x.Count + y.Count == 0 ? 0 : 2.0 * x.Intersect(y).Count() / (x.Count + y.Count);
    }
}
