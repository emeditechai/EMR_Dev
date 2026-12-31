using System.Globalization;
using System.Net;
using System.Text.RegularExpressions;
using QuestPDF.Fluent;
using QuestPDF.Infrastructure;

namespace EMR.Common;

/// <summary>Formatted text of the Word-style editor, read for a QuestPDF document.</summary>
public class RichRun
{
    public string Text { get; set; } = string.Empty;
    public bool Bold { get; set; }
    public bool Italic { get; set; }
    public bool Underline { get; set; }
    public bool Strike { get; set; }
    public bool Sub { get; set; }
    public bool Sup { get; set; }
    public string? Color { get; set; }
}

public class RichCell
{
    public int ColSpan { get; set; } = 1;
    public int RowSpan { get; set; } = 1;
    public List<RichBlock> Blocks { get; set; } = [];
}

/// <summary>A paragraph / list item, a picture, a line or a table.</summary>
public class RichBlock
{
    public List<RichRun> Runs { get; set; } = [];
    public int Indent { get; set; }
    public string? Marker { get; set; }
    public string? Align { get; set; }
    public bool Heading { get; set; }
    public bool Rule { get; set; }
    public byte[]? Picture { get; set; }
    public float? PictureWidth { get; set; }
    public List<List<RichCell>>? Table { get; set; }

    public bool IsText => !Rule && Picture is null && Table is null;
}

/// <summary>
/// Reads the editor's HTML (paragraphs, bold / italic / underline, lists, tables, embedded pictures) and draws it in a PDF.
/// Nothing is fetched or run: scripts, styles and pictures linked from other sites are left out.
/// </summary>
public static class ReportRichText
{
    private const RegexOptions Rx = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
    private static readonly Regex Token = new(@"<!--.*?(?:-->|$)|<!\[?[^>]*>|<(?<close>/)?(?<tag>[a-z][a-z0-9:]*)(?<attrs>(?:""[^""]*""|'[^']*'|[^>""'])*)>|(?<text>[^<]+|<)",
        Rx | RegexOptions.Singleline | RegexOptions.Compiled);
    private static readonly HashSet<string> Void = ["br", "hr", "img", "col", "input", "meta", "link", "wbr"];
    private static readonly HashSet<string> Skip = ["script", "style", "head", "title", "iframe", "object", "svg", "noscript", "template"];
    private static readonly HashSet<string> BlockTags = ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "section", "article", "header", "footer", "address", "dl", "dt", "dd", "figure", "figcaption"];

    private sealed class Node
    {
        public string Tag = string.Empty;
        public string Attrs = string.Empty;
        public string? Text;
        public List<Node> Children = [];
    }

    private sealed record Style(bool Bold = false, bool Italic = false, bool Underline = false, bool Strike = false, bool Sub = false, bool Sup = false, string? Color = null, string? Align = null);

    // ───────────── reading ─────────────

    /// <summary>The printable blocks; an empty list when nothing is written (also for "&lt;p&gt;&lt;br&gt;&lt;/p&gt;").</summary>
    public static List<RichBlock> Parse(string? html) =>
        string.IsNullOrWhiteSpace(html) ? [] : new Reader().Read(Tree(html).Children, new Style(), 0);

    /// <summary>Plain lines (a remark typed on Report Entry) as blocks.</summary>
    public static List<RichBlock> FromText(string? text) =>
        (text ?? string.Empty).Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(l => new RichBlock { Runs = [new RichRun { Text = l }] }).ToList();

    private static Node Tree(string html)
    {
        var root = new Node();
        var open = new List<Node> { root };
        foreach (Match m in Token.Matches(html))
        {
            if (m.Groups["text"].Success) { open[^1].Children.Add(new Node { Text = m.Value }); continue; }
            if (!m.Groups["tag"].Success) continue;   // comment / doctype
            var tag = m.Groups["tag"].Value.ToLowerInvariant();
            if (m.Groups["close"].Success)
            {
                var at = open.FindLastIndex(n => n.Tag == tag);
                if (at > 0) open.RemoveRange(at, open.Count - at);
                continue;
            }
            // tags the editor may leave open: the next one closes them
            if (tag is "li") CloseOpen(open, tag, "ul", "ol");
            else if (tag is "td" or "th") { CloseOpen(open, "td", "tr", "table"); CloseOpen(open, "th", "tr", "table"); }
            else if (tag is "tr") CloseOpen(open, "tr", "table");
            else if (tag is "p") CloseOpen(open, "p", "td", "th", "li", "div");

            var node = new Node { Tag = tag, Attrs = m.Groups["attrs"].Value };
            open[^1].Children.Add(node);
            if (!Void.Contains(tag) && !node.Attrs.EndsWith('/') && open.Count < 200) open.Add(node);
        }
        return root;
    }

    private static void CloseOpen(List<Node> open, string tag, params string[] within)
    {
        for (var i = open.Count - 1; i > 0; i--)
        {
            if (within.Contains(open[i].Tag)) return;
            if (open[i].Tag == tag) { open.RemoveRange(i, open.Count - i); return; }
        }
    }

    private static string? Attr(Node n, string name)
    {
        var m = Regex.Match(n.Attrs, @"(?:^|\s)" + name + @"\s*=\s*(?:""([^""]*)""|'([^']*)'|([^\s""'>]+))", Rx);
        return m.Success ? WebUtility.HtmlDecode(m.Groups[1].Value + m.Groups[2].Value + m.Groups[3].Value) : null;
    }

    private static string? Css(string? style, string name)
    {
        if (string.IsNullOrEmpty(style)) return null;
        var m = Regex.Match(style, @"(?:^|;)\s*" + name + @"\s*:\s*([^;]+)", Rx);
        return m.Success ? m.Groups[1].Value.Trim().ToLowerInvariant() : null;
    }

    private static Style Apply(Style s, Node n)
    {
        s = n.Tag switch
        {
            "b" or "strong" or "th" or "h1" or "h2" or "h3" or "h4" or "h5" or "h6" => s with { Bold = true },
            "i" or "em" => s with { Italic = true },
            "u" or "ins" => s with { Underline = true },
            "s" or "strike" or "del" => s with { Strike = true },
            "sub" => s with { Sub = true, Sup = false },
            "sup" => s with { Sup = true, Sub = false },
            "center" => s with { Align = "center" },
            _ => s
        };
        var css = Attr(n, "style");
        if (Css(css, "font-weight") is { } w)
            s = s with { Bold = w.StartsWith("bold") || (int.TryParse(w, out var k) && k >= 600) };
        if (Css(css, "font-style") is { } fs) s = s with { Italic = fs.StartsWith("italic") || fs.StartsWith("oblique") };
        if ((Css(css, "text-decoration-line") ?? Css(css, "text-decoration")) is { } td)
            s = s with { Underline = s.Underline || td.Contains("underline"), Strike = s.Strike || td.Contains("line-through") };
        if ((Css(css, "text-align") ?? Attr(n, "align")?.ToLowerInvariant()) is { } al) s = s with { Align = al };
        if ((Css(css, "color") ?? (n.Tag == "font" ? Attr(n, "color") : null)) is { } c) s = s with { Color = Hex(c) };
        return s;
    }

    /// <summary>#rrggbb of a CSS colour; null (the report's own ink) for other forms and for a colour too light for white paper.</summary>
    private static string? Hex(string css)
    {
        int r, g, b;
        var m = Regex.Match(css, @"^#([0-9a-f]{6}|[0-9a-f]{3})$", Rx);
        if (m.Success)
        {
            var h = m.Groups[1].Value;
            if (h.Length == 3) h = string.Concat(h.Select(x => $"{x}{x}"));
            r = Convert.ToInt32(h[..2], 16); g = Convert.ToInt32(h[2..4], 16); b = Convert.ToInt32(h[4..6], 16);
        }
        else
        {
            m = Regex.Match(css, @"^rgba?\(\s*(\d{1,3})[\s,]+(\d{1,3})[\s,]+(\d{1,3})", Rx);
            if (!m.Success) return null;
            r = Math.Min(255, int.Parse(m.Groups[1].Value)); g = Math.Min(255, int.Parse(m.Groups[2].Value)); b = Math.Min(255, int.Parse(m.Groups[3].Value));
        }
        return 0.299 * r + 0.587 * g + 0.114 * b > 190 ? null : $"#{r:x2}{g:x2}{b:x2}";
    }

    private sealed class Reader
    {
        private readonly List<RichBlock> blocks = [];
        private RichBlock? cur;
        private string? marker;

        public List<RichBlock> Read(List<Node> nodes, Style style, int indent)
        {
            Walk(nodes, style, indent);
            Flush();
            return blocks;
        }

        private void Flush()
        {
            if (cur is null) return;
            // no blank ends, and nothing at all for an empty paragraph
            while (cur.Runs.Count > 0 && string.IsNullOrWhiteSpace(cur.Runs[0].Text)) cur.Runs.RemoveAt(0);
            while (cur.Runs.Count > 0 && string.IsNullOrWhiteSpace(cur.Runs[^1].Text)) cur.Runs.RemoveAt(cur.Runs.Count - 1);
            if (cur.Runs.Count > 0)
            {
                cur.Runs[0].Text = cur.Runs[0].Text.TrimStart();
                cur.Runs[^1].Text = cur.Runs[^1].Text.TrimEnd();
                blocks.Add(cur);
            }
            else if (cur.Marker is not null) marker ??= cur.Marker;
            cur = null;
        }

        private void Add(string text, Style s, int indent, bool heading = false)
        {
            if (cur is null)
            {
                if (string.IsNullOrWhiteSpace(text)) return;
                cur = new RichBlock { Indent = indent, Marker = marker, Align = s.Align, Heading = heading };
                marker = null;
            }
            if (text != "\n" && cur.Runs.Count > 0 && cur.Runs[^1].Text is { Length: > 0 } last && char.IsWhiteSpace(last[^1])) text = text.TrimStart(' ');
            if (text.Length == 0) return;
            cur.Runs.Add(new RichRun { Text = text, Bold = s.Bold, Italic = s.Italic, Underline = s.Underline, Strike = s.Strike, Sub = s.Sub, Sup = s.Sup, Color = s.Color });
        }

        private void Walk(List<Node> nodes, Style style, int indent, bool heading = false)
        {
            foreach (var n in nodes)
            {
                if (n.Text is not null)
                {
                    Add(Regex.Replace(WebUtility.HtmlDecode(n.Text).Replace('\u00a0', ' ').Replace("\u200b", "").Replace("\ufeff", ""), @"\s+", " "), style, indent, heading);
                    continue;
                }
                if (Skip.Contains(n.Tag) || Css(Attr(n, "style"), "display") == "none") continue;
                var s = Apply(style, n);
                switch (n.Tag)
                {
                    case "br":
                        if (cur is not null) Add("\n", s, indent, heading);
                        break;
                    case "hr":
                        Flush();
                        blocks.Add(new RichBlock { Rule = true });
                        break;
                    case "img":
                        Picture(n, s);
                        break;
                    case "ul" or "ol":
                        Flush();
                        var no = int.TryParse(Attr(n, "start"), out var st) ? st : 1;
                        foreach (var li in n.Children)
                        {
                            if (li.Tag == "li")
                            {
                                marker = n.Tag == "ol" ? $"{no++}." : "•";
                                Walk(li.Children, Apply(s, li), indent + 1);
                                Flush();
                                marker = null;
                            }
                            else if (li.Text is null) Walk([li], s, indent);
                        }
                        break;
                    case "table":
                        Flush();
                        Table(n, s with { Align = null });
                        break;
                    case var t when BlockTags.Contains(t):
                        Flush();
                        Walk(n.Children, s, t == "blockquote" ? indent + 1 : indent, heading || (t.Length == 2 && t[0] == 'h'));
                        Flush();
                        break;
                    default:
                        Walk(n.Children, s, indent, heading);
                        break;
                }
            }
        }

        private void Picture(Node n, Style s)
        {
            var m = Regex.Match(Attr(n, "src") ?? string.Empty, @"^\s*data:image/(?:png|jpe?g|webp);base64,(.+)$", Rx | RegexOptions.Singleline);
            if (!m.Success) return;
            byte[] bytes;
            try
            {
                bytes = Convert.FromBase64String(m.Groups[1].Value);
                QuestPDF.Infrastructure.Image.FromBinaryData(bytes);   // a damaged picture is left out, the report still prints
            }
            catch { return; }
            Flush();
            var w = Regex.Match(Css(Attr(n, "style"), "width") ?? Attr(n, "width") ?? string.Empty, @"^([\d.]+)(px)?$", Rx);
            blocks.Add(new RichBlock
            {
                Picture = bytes, Align = s.Align,
                PictureWidth = w.Success && float.TryParse(w.Groups[1].Value, NumberStyles.Float, CultureInfo.InvariantCulture, out var px) && px > 0 ? px * 0.75f : null
            });
        }

        private void Table(Node table, Style s)
        {
            var rows = new List<List<RichCell>>();
            void Rows(Node parent)
            {
                foreach (var c in parent.Children)
                {
                    if (c.Tag is "tbody" or "thead" or "tfoot") { Rows(c); continue; }
                    if (c.Tag == "caption") { Walk(c.Children, s with { Bold = true }, 0); Flush(); continue; }
                    if (c.Tag != "tr") continue;
                    var cells = c.Children.Where(x => x.Tag is "td" or "th").Select(x => new RichCell
                    {
                        ColSpan = int.TryParse(Attr(x, "colspan"), out var cs) ? Math.Clamp(cs, 1, 20) : 1,
                        RowSpan = int.TryParse(Attr(x, "rowspan"), out var rs) ? Math.Clamp(rs, 1, 50) : 1,
                        Blocks = new Reader().Read(x.Children, Apply(Apply(s, c), x), 0)
                    }).ToList();
                    if (cells.Count > 0) rows.Add(cells);
                }
            }
            Rows(table);
            if (rows.Any(r => r.Any(c => c.Blocks.Count > 0))) blocks.Add(new RichBlock { Table = rows });
        }
    }

    /// <summary>One block as clean HTML for a print page: rebuilt from what was read, so no script or outside link gets through.</summary>
    public static string ToHtml(RichBlock b)
    {
        if (b.Rule) return "<hr>";
        var align = b.Align switch { "center" => "text-align:center;", "right" or "end" => "text-align:right;", "justify" => "text-align:justify;", _ => "" };
        if (b.Picture is not null)
        {
            var type = b.Picture is [0x89, ..] ? "png" : b.Picture is [0xFF, 0xD8, ..] ? "jpeg" : "webp";
            var width = Math.Clamp(b.PictureWidth ?? 300, 10, 500).ToString("0.#", CultureInfo.InvariantCulture);
            return $"<div style=\"{align}\"><img alt=\"\" style=\"max-width:{width}pt;max-height:220pt\" src=\"data:image/{type};base64,{Convert.ToBase64String(b.Picture)}\"></div>";
        }
        if (b.Table is not null)
        {
            var t = new System.Text.StringBuilder("<table style=\"width:100%;border-collapse:collapse;margin:3pt 0\">");
            foreach (var row in b.Table)
            {
                t.Append("<tr>");
                foreach (var c in row)
                    t.Append($"<td colspan=\"{c.ColSpan}\" rowspan=\"{c.RowSpan}\" style=\"border:0.5pt solid #64748b;padding:2pt 3pt\">").Append(string.Concat(c.Blocks.Select(ToHtml))).Append("</td>");
                t.Append("</tr>");
            }
            return t.Append("</table>").ToString();
        }

        var text = new System.Text.StringBuilder();
        foreach (var r in b.Runs)
        {
            var css = (r.Bold ? "font-weight:700;" : "") + (r.Italic ? "font-style:italic;" : "")
                + (r.Underline || r.Strike ? $"text-decoration:{(r.Underline ? "underline" : "")}{(r.Strike ? " line-through" : "")};" : "") + (r.Color is null ? "" : $"color:{r.Color};");
            var words = WebUtility.HtmlEncode(r.Text).Replace("\n", "<br>");
            if (r.Sub) words = $"<sub>{words}</sub>";
            if (r.Sup) words = $"<sup>{words}</sup>";
            text.Append(css.Length > 0 ? $"<span style=\"{css}\">{words}</span>" : words);
        }
        var left = Math.Min(b.Indent, 6) * 12;
        return b.Marker is null
            ? $"<div style=\"margin:1pt 0 1pt {left}pt;{align}{(b.Heading ? "font-size:1.1em;" : "")}\">{text}</div>"
            : $"<div style=\"margin:1pt 0 1pt {left - 12}pt;display:flex;{align}\"><span style=\"flex:0 0 {(b.Marker == "•" ? 10 : 16)}pt\">{b.Marker}</span><span>{text}</span></div>";
    }

    // ───────────── drawing ─────────────

    /// <summary>About how many printed lines the blocks take (to decide what is kept together on a page).</summary>
    public static int Lines(IEnumerable<RichBlock> blocks) => blocks.Sum(b =>
        b.Rule ? 1
        : b.Picture is not null ? 14
        : b.Table is not null ? b.Table.Sum(r => r.Max(c => Math.Max(1, Lines(c.Blocks))) + 1)
        : string.Concat(b.Runs.Select(r => r.Text)).Split('\n').Sum(l => 1 + l.Length / 115));

    public static void Compose(ColumnDescriptor col, IReadOnlyList<RichBlock> blocks, float size)
    {
        foreach (var b in blocks)
        {
            if (b.Rule) { col.Item().PaddingVertical(3).LineHorizontal(0.5f).LineColor("#94a3b8"); continue; }
            if (b.Picture is not null)
            {
                var box = col.Item().PaddingVertical(3);
                box = b.Align switch { "center" => box.AlignCenter(), "right" => box.AlignRight(), _ => box.AlignLeft() };
                box.MaxHeight(220).MaxWidth(Math.Clamp(b.PictureWidth ?? 300, 10, 500)).Image(b.Picture).FitArea();
                continue;
            }
            if (b.Table is not null) { col.Item().PaddingVertical(3).Element(c => ComposeTable(c, b.Table, size)); continue; }

            var item = col.Item().PaddingTop(b.Heading ? 3 : 1).PaddingLeft(Math.Max(0, Math.Min(b.Indent, 6) - (b.Marker is null ? 0 : 1)) * 10);
            if (b.Marker is null) { item.Text(t => Runs(t, b, size)); continue; }
            item.Row(r =>
            {
                r.ConstantItem(b.Marker == "•" ? 9 : 15).Text(b.Marker).FontSize(size);
                r.RelativeItem().Text(t => Runs(t, b, size));
            });
        }
    }

    private static void Runs(TextDescriptor t, RichBlock b, float size)
    {
        if (b.Align == "center") t.AlignCenter();
        else if (b.Align is "right" or "end") t.AlignRight();
        else if (b.Align == "justify") t.Justify();
        foreach (var r in b.Runs)
        {
            var span = t.Span(r.Text).FontSize(b.Heading ? size + 1 : size);
            if (r.Bold) span.Bold();
            if (r.Italic) span.Italic();
            if (r.Underline) span.Underline();
            if (r.Strike) span.Strikethrough();
            if (r.Sub) span.Subscript();
            if (r.Sup) span.Superscript();
            if (r.Color is not null) span.FontColor(r.Color);
        }
    }

    private static void ComposeTable(IContainer container, List<List<RichCell>> rows, float size)
    {
        // each cell gets its own place, so joined cells and uneven rows are drawn as in the editor
        var taken = new HashSet<(int Row, int Col)>();
        var placed = new List<(int Row, int Col, int RowSpan, RichCell Cell)>();
        for (var r = 0; r < rows.Count; r++)
        {
            var c = 0;
            foreach (var cell in rows[r])
            {
                while (taken.Contains((r, c))) c++;
                var span = 1;
                while (span < cell.ColSpan && !taken.Contains((r, c + span))) span++;
                cell.ColSpan = span;
                var down = Math.Min(cell.RowSpan, rows.Count - r);
                for (var y = 0; y < down; y++) for (var x = 0; x < span; x++) taken.Add((r + y, c + x));
                placed.Add((r, c, down, cell));
                c += span;
            }
        }
        var cols = taken.Max(x => x.Col) + 1;
        container.Table(t =>
        {
            t.ColumnsDefinition(d => { for (var i = 0; i < cols; i++) d.RelativeColumn(); });
            foreach (var (row, column, down, cell) in placed)
                t.Cell().Row((uint)row + 1).Column((uint)column + 1).RowSpan((uint)down).ColumnSpan((uint)cell.ColSpan)
                    .Border(0.5f).BorderColor("#64748b").PaddingHorizontal(3).PaddingVertical(2).Column(x => Compose(x, cell.Blocks, size));
        });
    }
}
