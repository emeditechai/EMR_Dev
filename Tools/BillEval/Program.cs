// Pharmacy "Read bill" evaluation (local reader): dotnet run --project Tools/BillEval [-- --file desun --company 1 --branch 1 --show]
// Each bill in samples/ has <name>.truth.json: the values printed on it. Scores: header fields, line count, per-line numbers
// (qty, rate, amount, batch, expiry, GST %) and the item each line is (expected Item Master id, or null = not in the master:
// the reader must leave it for the user, not guess). --show prints the reader's steps.
using System.Text.Json;
using EMR.Api.Data;
using EMR.Api.Services.BillReader;
using EMR.Shared.Security;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;

var root = FindRoot();
var dir = Path.Combine(root, "Tools", "BillEval", "samples");
var only = args.SkipWhile(a => a != "--file").Skip(1).FirstOrDefault();
var company = args.SkipWhile(a => a != "--company").Skip(1).Select(int.Parse).FirstOrDefault(1);
var branch = args.SkipWhile(a => a != "--branch").Skip(1).Select(int.Parse).FirstOrDefault(1);
var show = args.Contains("--show");

var config = new ConfigurationBuilder().AddJsonFile(Path.Combine(root, "EMR.Api", "appsettings.json"), optional: false).AddEnvironmentVariables().Build();
config.DecryptConnectionStrings();
var reader = new BillReaderService(new DbConnectionFactory(config), new BillTextSource(config, NullLogger<BillTextSource>.Instance), NullLogger<BillReaderService>.Instance);
var opts = new JsonSerializerOptions { PropertyNameCaseInsensitive = true, ReadCommentHandling = JsonCommentHandling.Skip };

if (args.Contains("--rows"))
{
    // the OCR words of a bill grouped into rows (what the parser sees)
    var src = new BillTextSource(config, NullLogger<BillTextSource>.Instance);
    var f = Directory.GetFiles(dir).First(x => Path.GetFileNameWithoutExtension(x).Equals(only ?? "desun", StringComparison.OrdinalIgnoreCase) && !x.EndsWith(".json"));
    var bt = await src.ReadAsync(File.ReadAllBytes(f), f, CancellationToken.None);
    var h = bt.Words.Select(w => w.H).OrderBy(x => x).ElementAt(bt.Words.Count / 2);
    var rows = new List<List<BillWord>>();
    foreach (var w in bt.Words.OrderBy(w => w.Yc))
    {
        var row = rows.LastOrDefault(r => Math.Abs(r.Average(x => x.Yc) - w.Yc) <= h * 0.55);
        if (row == null) rows.Add(row = []);
        row.Add(w);
    }
    foreach (var r in rows) Console.WriteLine($"{r.Average(x => x.Yc),6:0} | " + string.Join("  ", r.OrderBy(x => x.X0).Select(x => $"{x.Text}[{x.Confidence:0.0}]")));
    Console.WriteLine($"mean conf {bt.Words.Average(w => w.Confidence):0.00} words {bt.Words.Count}");
    return;
}

int ok = 0, total = 0;
foreach (var truthFile in Directory.GetFiles(dir, "*.truth.json").OrderBy(f => f))
{
    var name = Path.GetFileName(truthFile).Replace(".truth.json", "");
    if (only != null && !name.Equals(only, StringComparison.OrdinalIgnoreCase)) continue;
    var t = JsonSerializer.Deserialize<Truth>(File.ReadAllText(truthFile), opts)!;
    var file = Path.Combine(dir, t.File);
    var sw = System.Diagnostics.Stopwatch.StartNew();
    var r = await reader.ReadAsync(company, branch, File.ReadAllBytes(file), t.File, CancellationToken.None);
    Console.WriteLine($"\n=== {name} ({r.Source}, {r.Pages} page(s), {sw.ElapsedMilliseconds} ms)");
    int fOk = 0, fAll = 0;
    void Check(string what, object? want, object? got)
    {
        if (want is null) return;
        fAll++;
        var good = Same(want, got);
        if (good) fOk++;
        if (!good || show) Console.WriteLine($"  {(good ? " ok " : "MISS")} {what,-26} want {Fmt(want),-18} got {Fmt(got)}");
    }
    Check("supplier GSTIN", t.SupplierGstin, r.SupplierGstin);
    Check("invoice no", t.InvoiceNo, r.InvoiceNo.Value);
    Check("invoice date", t.InvoiceDate, r.InvoiceDate.Value?.ToString("yyyy-MM-dd"));
    Check("invoice amount", t.InvoiceAmount, r.InvoiceAmount.Value);
    Check("line count", t.Lines.Count, r.Lines.Count);
    for (var i = 0; i < t.Lines.Count; i++)
    {
        var w = t.Lines[i];
        var g = i < r.Lines.Count ? r.Lines[i] : null;
        var p = $"L{i + 1} {w.Text}";
        Check(p + " qty", w.Qty, g?.BillQty ?? g?.Qty.Value);
        Check(p + " rate", w.Rate, g?.BillRate ?? g?.Rate.Value);
        Check(p + " amount", w.Amount, g?.Amount.Value);
        Check(p + " batch", w.Batch, g?.BatchNo.Value);
        Check(p + " expiry", w.Expiry, g?.ExpiryDate.Value?.ToString("yyyy-MM"));
        Check(p + " gst %", w.Gst, g?.GstPercent.Value);
        fAll++;
        var itemOk = g != null && g.ItemId == w.ItemId;
        if (itemOk) fOk++;
        if (!itemOk || show) Console.WriteLine($"  {(itemOk ? " ok " : "MISS")} {p + " item",-26} want {(w.ItemId?.ToString() ?? "none"),-18} got {(g?.ItemId?.ToString() ?? "none")} {g?.ItemName} ({g?.MatchScore:0.00} {g?.MatchedBy})");
    }
    Console.WriteLine($"  -> {fOk}/{fAll} fields right ({100.0 * fOk / Math.Max(1, fAll):0}%)");
    if (show)
        foreach (var s in r.Steps)
        {
            Console.WriteLine($"  [{s.Status,-4}] {s.Title}: {s.Summary}");
            foreach (var d in s.Details) Console.WriteLine($"         - {d}");
        }
    ok += fOk; total += fAll;
}
Console.WriteLine($"\nALL: {ok}/{total} fields right ({100.0 * ok / Math.Max(1, total):0}%)");

static bool Same(object want, object? got)
{
    if (got is null) return false;
    if (want is JsonElement je) want = je.ValueKind == JsonValueKind.Number ? je.GetDecimal() : je.ToString();
    if (decimal.TryParse(want.ToString(), out var a) && decimal.TryParse(got.ToString(), out var b)) return Math.Abs(a - b) < 0.011m;
    return string.Equals(want.ToString()?.Trim(), got.ToString()?.Trim(), StringComparison.OrdinalIgnoreCase);
}
static string Fmt(object? o) => o switch { null => "-", JsonElement je => je.ToString(), _ => o.ToString() ?? "-" };
static string FindRoot()
{
    var d = new DirectoryInfo(AppContext.BaseDirectory);
    while (d is not null && !File.Exists(Path.Combine(d.FullName, "EMR.Api", "EMR.Api.csproj"))) d = d.Parent;
    return d?.FullName ?? Directory.GetCurrentDirectory();
}

sealed class Truth
{
    public string File { get; set; } = "";
    public string? SupplierGstin { get; set; }
    public string? InvoiceNo { get; set; }
    public string? InvoiceDate { get; set; }
    public decimal? InvoiceAmount { get; set; }
    public List<TruthLine> Lines { get; set; } = [];
}
sealed class TruthLine
{
    public string Text { get; set; } = "";
    public decimal? Qty { get; set; }
    public decimal? Rate { get; set; }
    public decimal? Amount { get; set; }
    public string? Batch { get; set; }
    public string? Expiry { get; set; }
    public decimal? Gst { get; set; }
    public int? ItemId { get; set; }
}
