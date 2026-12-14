using System.Globalization;
using System.Security.Claims;
using System.Text;
using ClosedXML.Excel;
using EMR.Web.Extensions;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Services;

/// <summary>How a column's values are written: Excel number formats, and the CSV text.</summary>
public enum ExportKind { Text, Int, Money, Decimal, Percent, Date, DateTime, YesNo }

public sealed record ExportColumn(string Header, ExportKind Kind = ExportKind.Text, double? Width = null);

/// <summary>One sheet of an export: its columns and rows (one value per column, in column order).</summary>
public sealed class ExportSheet(string name, string title, IReadOnlyList<ExportColumn> columns)
{
    public string Name { get; } = name;
    public string Title { get; } = title;
    public IReadOnlyList<ExportColumn> Columns { get; } = columns;
    public List<object?[]> Rows { get; } = [];

    public ExportSheet Add(params object?[] values) { Rows.Add(values); return this; }

    public ExportSheet AddRange<T>(IEnumerable<T> items, Func<T, object?[]> row)
    {
        foreach (var x in items) Rows.Add(row(x));
        return this;
    }
}

/// <summary>
/// Server-side Excel (.xlsx, ClosedXML) and CSV download of a master list, with the filters that were on the screen.
/// Excel: a title, branch, filters, who and when above the table; a bold header with auto-filter, frozen; numbers and
/// dates as real Excel values. CSV: UTF-8 (with BOM, so Excel shows non-English text right), header + rows only,
/// ISO dates, plain numbers, text guarded against spreadsheet formulas. A CSV carries one sheet.
/// Used by the IPD / hospital master lists (Wards, Rooms, Beds, tariffs, packages, doctor visit charges, IPD LAB rates).
/// </summary>
public static class ListExport
{
    public const string ExcelMime = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet";
    public const string CsvMime = "text/csv";

    /// <summary>"csv" or "excel" (anything else is Excel).</summary>
    public static string Format(string? format) => string.Equals(format, "csv", StringComparison.OrdinalIgnoreCase) ? "csv" : "excel";

    /// <summary>"Label: value" for a filter that is set, nothing when blank.</summary>
    public static string? Filter(string label, object? value) =>
        value is null || (value is string s && string.IsNullOrWhiteSpace(s)) ? null : $"{label}: {value}";

    /// <summary>"Label: text of the selected option" for an id filter, from the page's own option list.</summary>
    public static string? Filter(string label, int? id, IEnumerable<SelectListItem>? options) =>
        id is null or 0 ? null
            : Filter(label, options?.FirstOrDefault(o => o.Value == id.Value.ToString(CultureInfo.InvariantCulture))?.Text ?? $"#{id}");

    /// <summary>The download: Excel workbook (every sheet) or CSV (sheet <paramref name="csvSheet"/>, the first by default).</summary>
    public static FileContentResult File(string? format, string fileBase, ClaimsPrincipal user, IEnumerable<string?> filters,
        IReadOnlyList<ExportSheet> sheets, int csvSheet = 0)
    {
        var stamp = DateTime.Now;
        var name = $"{Safe(fileBase)}_{stamp:yyyyMMdd_HHmm}";
        if (Format(format) == "csv")
            return new FileContentResult(Csv(sheets[Math.Clamp(csvSheet, 0, sheets.Count - 1)]), CsvMime) { FileDownloadName = name + ".csv" };

        var lines = filters.Where(f => !string.IsNullOrWhiteSpace(f)).ToList();
        var info = $"Branch: {user.FindFirstValue("BranchName") ?? "-"}"
                   + (lines.Count > 0 ? "  ·  " + string.Join("  ·  ", lines!) : "  ·  No filter (all records)");
        var by = $"Exported by {user.GetDisplayName()} on {stamp.ToString("dd-MMM-yyyy hh:mm tt", CultureInfo.InvariantCulture)}";
        return new FileContentResult(Excel(sheets, info, by), ExcelMime) { FileDownloadName = name + ".xlsx" };
    }

    // ── Excel ──────────────────────────────────────────────────────────────────────────────────
    private const int HeadRow = 5;

    private static byte[] Excel(IEnumerable<ExportSheet> sheets, string info, string by)
    {
        using var wb = new XLWorkbook();
        foreach (var sh in sheets)
        {
            var ws = wb.Worksheets.Add(SheetName(sh.Name, wb));
            var n = Math.Max(sh.Columns.Count, 1);
            ws.Cell(1, 1).Value = sh.Title;
            ws.Range(1, 1, 1, n).Merge().Style.Font.SetBold().Font.SetFontSize(14).Font.SetFontColor(XLColor.FromHtml("#1E1B4B"));
            ws.Cell(2, 1).Value = info;
            ws.Range(2, 1, 2, n).Merge().Style.Font.SetFontColor(XLColor.FromHtml("#475569"));
            ws.Cell(3, 1).Value = $"{by}  ·  {sh.Rows.Count} record(s)";
            ws.Range(3, 1, 3, n).Merge().Style.Font.SetItalic().Font.SetFontSize(9).Font.SetFontColor(XLColor.FromHtml("#64748B"));

            for (var c = 0; c < sh.Columns.Count; c++)
            {
                var cell = ws.Cell(HeadRow, c + 1);
                cell.Value = sh.Columns[c].Header;
                if (sh.Columns[c].Kind is not (ExportKind.Text or ExportKind.YesNo or ExportKind.Date or ExportKind.DateTime))
                    cell.Style.Alignment.SetHorizontal(XLAlignmentHorizontalValues.Right);
            }
            var head = ws.Range(HeadRow, 1, HeadRow, n);
            head.Style.Font.SetBold().Font.SetFontColor(XLColor.White).Fill.SetBackgroundColor(XLColor.FromHtml("#4338CA"));

            var r = HeadRow + 1;
            foreach (var row in sh.Rows)
            {
                for (var c = 0; c < sh.Columns.Count; c++)
                {
                    var cell = ws.Cell(r, c + 1);
                    var v = c < row.Length ? row[c] : null;
                    switch (sh.Columns[c].Kind)
                    {
                        case ExportKind.Int when Num(v) is { } i: cell.Value = i; cell.Style.NumberFormat.Format = "#,##0"; break;
                        case ExportKind.Money when Num(v) is { } m: cell.Value = m; cell.Style.NumberFormat.Format = "#,##0.00"; break;
                        case ExportKind.Decimal when Num(v) is { } d: cell.Value = d; cell.Style.NumberFormat.Format = "General"; break;
                        case ExportKind.Percent when Num(v) is { } p: cell.Value = p; cell.Style.NumberFormat.Format = "0.00\"%\""; break;
                        case ExportKind.Date when v is DateTime dt: cell.Value = dt; cell.Style.DateFormat.Format = "dd-MMM-yyyy"; break;
                        case ExportKind.DateTime when v is DateTime dtt: cell.Value = dtt; cell.Style.DateFormat.Format = "dd-MMM-yyyy hh:mm AM/PM"; break;
                        case ExportKind.YesNo: cell.Value = v is true ? "Yes" : v is false ? "No" : Text(v); break;
                        default: cell.Value = Text(v); break;
                    }
                }
                if ((r - HeadRow) % 2 == 0) ws.Range(r, 1, r, n).Style.Fill.SetBackgroundColor(XLColor.FromHtml("#F8FAFC"));
                r++;
            }

            if (sh.Rows.Count == 0)
            {
                ws.Cell(r, 1).Value = "No records for the selected filters.";
                ws.Range(r, 1, r, n).Merge().Style.Font.SetItalic().Font.SetFontColor(XLColor.FromHtml("#94A3B8"));
            }
            else
            {
                ws.Range(HeadRow, 1, r - 1, n).SetAutoFilter();
                ws.Range(HeadRow, 1, r - 1, n).Style.Border.SetOutsideBorder(XLBorderStyleValues.Thin)
                  .Border.SetInsideBorder(XLBorderStyleValues.Hair).Border.SetOutsideBorderColor(XLColor.FromHtml("#CBD5E1"))
                  .Border.SetInsideBorderColor(XLColor.FromHtml("#E2E8F0"));
            }
            ws.SheetView.FreezeRows(HeadRow);

            ws.Columns(1, n).AdjustToContents(HeadRow, Math.Min(r, HeadRow + 500));
            for (var c = 0; c < sh.Columns.Count; c++)
            {
                var col = ws.Column(c + 1);
                col.Width = sh.Columns[c].Width ?? Math.Clamp(col.Width + 2, 8, 60);
            }
            ws.PageSetup.PageOrientation = XLPageOrientation.Landscape;
            ws.PageSetup.FitToPages(1, 0);
            ws.PageSetup.SetRowsToRepeatAtTop(HeadRow, HeadRow);
        }
        using var ms = new MemoryStream();
        wb.SaveAs(ms);
        return ms.ToArray();
    }

    private static string SheetName(string name, XLWorkbook wb)
    {
        var s = new string(name.Where(ch => "[]:*?/\\".IndexOf(ch) < 0).ToArray()).Trim();
        if (s.Length == 0) s = "Sheet";
        if (s.Length > 31) s = s[..31];
        var baseName = s;
        for (var i = 2; wb.Worksheets.Contains(s); i++) s = (baseName.Length > 27 ? baseName[..27] : baseName) + " " + i;
        return s;
    }

    // ── CSV ────────────────────────────────────────────────────────────────────────────────────
    private static byte[] Csv(ExportSheet sh)
    {
        var sb = new StringBuilder();
        sb.AppendLine(string.Join(",", sh.Columns.Select(c => Quote(c.Header))));
        foreach (var row in sh.Rows)
        {
            var cells = new string[sh.Columns.Count];
            for (var c = 0; c < cells.Length; c++)
            {
                var v = c < row.Length ? row[c] : null;
                cells[c] = sh.Columns[c].Kind switch
                {
                    ExportKind.Int => Num(v)?.ToString("0", CultureInfo.InvariantCulture) ?? Quote(Text(v)),
                    ExportKind.Money => Num(v)?.ToString("0.00", CultureInfo.InvariantCulture) ?? Quote(Text(v)),
                    ExportKind.Decimal or ExportKind.Percent => Num(v)?.ToString("0.####", CultureInfo.InvariantCulture) ?? Quote(Text(v)),
                    ExportKind.Date => v is DateTime d ? d.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) : Quote(Text(v)),
                    ExportKind.DateTime => v is DateTime t ? t.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture) : Quote(Text(v)),
                    ExportKind.YesNo => v is true ? "Yes" : v is false ? "No" : Quote(Text(v)),
                    _ => Quote(Guard(Text(v)))
                };
            }
            sb.AppendLine(string.Join(",", cells));
        }
        var preamble = Encoding.UTF8.GetPreamble();
        var body = Encoding.UTF8.GetBytes(sb.ToString());
        return [.. preamble, .. body];
    }

    private static string Quote(string s) =>
        s.IndexOfAny([',', '"', '\n', '\r']) >= 0 || s.StartsWith(' ') || s.EndsWith(' ') ? "\"" + s.Replace("\"", "\"\"") + "\"" : s;

    // a text cell starting with = + - @ (or tab / CR) would run as a formula when the CSV is opened: keep it as text
    private static string Guard(string s) => s.Length > 0 && "=+-@\t\r".IndexOf(s[0]) >= 0 ? "'" + s : s;

    // ── values ─────────────────────────────────────────────────────────────────────────────────
    private static decimal? Num(object? v) => v switch
    {
        null => null,
        decimal m => m,
        int i => i,
        long l => l,
        short s => s,
        double d => (decimal)d,
        float f => (decimal)f,
        _ => null
    };

    private static string Text(object? v) => v switch
    {
        null => "",
        DateTime d => d.TimeOfDay == TimeSpan.Zero ? d.ToString("dd-MMM-yyyy", CultureInfo.InvariantCulture) : d.ToString("dd-MMM-yyyy hh:mm tt", CultureInfo.InvariantCulture),
        bool b => b ? "Yes" : "No",
        IFormattable f => f.ToString(null, CultureInfo.InvariantCulture),
        _ => v.ToString()?.Trim() ?? ""
    };

    private static string Safe(string s) => new(s.Select(ch => char.IsLetterOrDigit(ch) || ch is '_' or '-' ? ch : '_').ToArray());
}

/// <summary>Model of Views/Shared/_ListExportButtons: the page's EXPORT permission and the filters on the screen.</summary>
public sealed record ListExportButtons(string Permission, object? Route = null, string Action = "Export");
