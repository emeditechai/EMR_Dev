using QuestPDF.Fluent;

namespace EMR.Common;

/// <summary>A comment of the report: the test it belongs to (only in a profile) and its formatted text.</summary>
public class LabReportComment
{
    public string? TestName { get; set; }
    public List<RichBlock> Blocks { get; set; } = [];
}

/// <summary>What one test brings to the "Note" and "Comment" printed under its table.</summary>
public record LabReportNoteSource(string TestName, bool IsNarrative, string? RangeSource, string? CommentHtml, string? Remarks, string? SpecialRemarks);

/// <summary>
/// SQLScripts/2726: "Note" (Range Source / Reference Guidelines) and "Comment" of the Reference Range Master under a test,
/// numeric or written (Microbiology, Descriptive). One place for the EMR.Web and the patient app reports. A blank value adds nothing, so its label is not printed.
/// </summary>
public static class LabReportNotes
{
    public static void Fill(LabReportGroup group, IReadOnlyList<LabReportNoteSource> tests)
    {
        var many = tests.Count > 1;

        // Note: once when every test has the same source, else with the names of its tests
        var sources = tests.Where(t => !string.IsNullOrWhiteSpace(t.RangeSource))
            .GroupBy(t => t.RangeSource!.Trim(), StringComparer.OrdinalIgnoreCase).ToList();
        foreach (var s in sources)
            group.RangeNotes.Add(sources.Count == 1 && s.Count() == tests.Count ? s.Key : $"{Names(s)}: {s.Key}");

        // Comment: of the master, the same text once
        foreach (var c in tests.Where(t => !string.IsNullOrWhiteSpace(t.CommentHtml)).GroupBy(t => t.CommentHtml!.Trim()))
        {
            var blocks = ReportRichText.Parse(c.Key);
            if (blocks.Count > 0) group.Comments.Add(new LabReportComment { TestName = many ? Names(c) : null, Blocks = blocks });
        }

        // a remark typed on Report Entry is not lost; the range's Special Remarks (filled in there by default) print in Bio. Ref. Range
        foreach (var t in tests)
        {
            var remark = t.Remarks?.Trim();
            if (string.IsNullOrEmpty(remark)) continue;
            if (!t.IsNarrative && string.Equals(remark, t.SpecialRemarks?.Trim(), StringComparison.OrdinalIgnoreCase)) continue;
            group.Comments.Add(new LabReportComment { TestName = many ? t.TestName : null, Blocks = ReportRichText.FromText(remark) });
        }
    }

    /// <summary>
    /// The Descriptive (image) report page: "Note" and "Comment" of one test as safe HTML, one string per block so a long
    /// comment can run on to the next sheet. Empty when both are blank.
    /// </summary>
    public static List<string> ToHtml(string? rangeSource, string? commentHtml)
    {
        var parts = new List<string>();
        if (!string.IsNullOrWhiteSpace(rangeSource))
            parts.Add($"<div><b>Note:</b> {System.Net.WebUtility.HtmlEncode(rangeSource.Trim())}</div>");
        var blocks = ReportRichText.Parse(commentHtml);
        for (var i = 0; i < blocks.Count; i++)
            parts.Add(i == 0 ? $"<div><b>Comment:</b>{ReportRichText.ToHtml(blocks[i])}</div>" : ReportRichText.ToHtml(blocks[i]));
        return parts;
    }

    /// <summary>The same two in a PDF that is not the LAB report (the patient app's Descriptive report).</summary>
    public static void Compose(ColumnDescriptor col, string? rangeSource, string? commentHtml, float size)
    {
        if (!string.IsNullOrWhiteSpace(rangeSource))
            col.Item().Text(t =>
            {
                t.Span("Note: ").Bold().FontSize(size);
                t.Span(rangeSource.Trim()).FontSize(size);
            });
        var blocks = ReportRichText.Parse(commentHtml);
        if (blocks.Count == 0) return;
        col.Item().EnsureSpace(24).Text("Comment:").Bold().FontSize(size);
        ReportRichText.Compose(col, blocks, size);
    }

    private static string Names(IEnumerable<LabReportNoteSource> tests) => string.Join(", ", tests.Select(t => t.TestName).Distinct());
}
