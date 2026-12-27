using System.Globalization;
using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using EMR.Web.ApiClients.Models;

namespace EMR.Web.Services;

/// <summary>
/// The body of the doctor's prescription (OPD/PrintPrescription): the EMR template's sections with the consultation's
/// values (EmrDataJson: field id -> value, as the Doctor Dashboard saves it), made ready to print. One reader for the
/// saved prescription and for the consultation popup's Print (the values on screen, not saved yet), so both print the same.
/// Medicines "id|name|dose|frequency|timing" become a table, tests "id|name" a list, a ticked checkbox "Yes"; text is
/// HTML-encoded by the view, rich text (Quill) is built here from encoded pieces.
/// </summary>
public static partial class PrescriptionPrintBody
{
    public sealed record Med(string Name, string Dose, string Frequency, string Timing);

    public sealed class Field
    {
        public string Label { get; init; } = "";
        /// <summary>text | html | image | meds | list</summary>
        public string Kind { get; init; } = "text";
        public string? Text { get; init; }
        public string? Html { get; init; }
        public string? ImageSrc { get; init; }
        public List<Med> Meds { get; init; } = [];
        public List<string> Items { get; init; } = [];
    }

    public sealed record Section(string Name, List<Field> Fields);

    /// <summary>The template's sections that have something to print, in template order.</summary>
    public static List<Section> Build(EmrTemplateInfo? template, string? emrDataJson)
    {
        var values = Values(emrDataJson);
        var result = new List<Section>();
        foreach (var sec in template?.Sections ?? [])
        {
            var fields = new List<Field>();
            foreach (var f in sec.Fields)
            {
                if (!values.TryGetValue(f.FieldId, out var raw)) continue;
                var field = Read(f, raw);
                if (field is not null) fields.Add(field);
            }
            if (fields.Count > 0) result.Add(new Section(sec.SectionName, fields));
        }
        return result;
    }

    /// <summary>EmrDataJson as field id -> text (a ticked checkbox "true", an unticked one left out).</summary>
    private static Dictionary<int, string> Values(string? json)
    {
        var map = new Dictionary<int, string>();
        if (string.IsNullOrWhiteSpace(json)) return map;
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return map;
            foreach (var p in doc.RootElement.EnumerateObject())
            {
                if (!int.TryParse(p.Name, out var id)) continue;
                var text = p.Value.ValueKind switch
                {
                    JsonValueKind.String => p.Value.GetString(),
                    JsonValueKind.True => "true",
                    JsonValueKind.Number => p.Value.GetRawText(),
                    JsonValueKind.Array => string.Join(",", p.Value.EnumerateArray()
                        .Where(e => e.ValueKind is JsonValueKind.String or JsonValueKind.Number)
                        .Select(e => e.ValueKind == JsonValueKind.String ? e.GetString() : e.GetRawText())),
                    _ => null
                };
                if (!string.IsNullOrWhiteSpace(text)) map[id] = text.Trim();
            }
        }
        catch (JsonException) { }
        return map;
    }

    private static Field? Read(EmrFieldInfo f, string val)
    {
        if (val is "N/A" or "None") return null;
        var label = f.FieldName;
        switch (f.FieldType)
        {
            case "Medication":
            {
                var meds = Items(val).Select(p => new Med(At(p, 1) ?? At(p, 0) ?? "", At(p, 2) ?? "", At(p, 3) ?? "", At(p, 4) ?? ""))
                    .Where(m => m.Name.Length > 0).ToList();
                return meds.Count == 0 ? null : new Field { Label = label, Kind = "meds", Meds = meds };
            }
            case "Investigation":
            {
                var names = Items(val).Select(p => At(p, 1) ?? At(p, 0) ?? "").Where(n => n.Length > 0).ToList();
                return names.Count == 0 ? null : new Field { Label = label, Kind = "list", Items = names };
            }
            case "FileUpload":
            {
                var files = val.Split(',').Select(x => x.Trim()).Where(x => x.Length > 0).ToList();
                return files.Count == 0 ? null : new Field { Label = label, Kind = "list", Items = files };
            }
            case "Paint" or "ImageUpload":
                return SafeImage().IsMatch(val) ? new Field { Label = label, Kind = "image", ImageSrc = val } : null;
            case "RichText":
                if (!val.StartsWith('{')) return new Field { Label = label, Text = val };
                var html = QuillToHtml(val);
                return string.IsNullOrWhiteSpace(html) ? null : new Field { Label = label, Kind = "html", Html = html };
            case "Checkbox":
                return val is "true" or "True" ? new Field { Label = label, Text = "Yes" } : null;
            case "Date":
                return new Field
                {
                    Label = label,
                    Text = DateTime.TryParseExact(val, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var d)
                        ? d.ToString("dd-MMM-yyyy", CultureInfo.InvariantCulture) : val
                };
            default:
                return new Field { Label = label, Text = val };
        }
    }

    /// <summary>A list field's items: "id|name|..." separated by commas (the Doctor Dashboard's format).</summary>
    private static IEnumerable<string[]> Items(string val) =>
        val.Split(',').Select(x => x.Trim()).Where(x => x.Length > 0).Select(x => x.Split('|'));

    private static string? At(string[] parts, int i) => parts.Length > i && !string.IsNullOrWhiteSpace(parts[i]) ? parts[i].Trim() : null;

    /// <summary>Quill delta JSON as HTML: bold / italic / underline / colour, every piece of text encoded.</summary>
    private static string QuillToHtml(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("ops", out var ops) || ops.ValueKind != JsonValueKind.Array) return WebUtility.HtmlEncode(json);
            var sb = new StringBuilder();
            foreach (var op in ops.EnumerateArray())
            {
                if (!op.TryGetProperty("insert", out var ins) || ins.ValueKind != JsonValueKind.String) continue;
                var segments = (ins.GetString() ?? "").Split('\n');
                for (var i = 0; i < segments.Length; i++)
                {
                    var chunk = WebUtility.HtmlEncode(segments[i]);
                    if (chunk.Length > 0 && op.TryGetProperty("attributes", out var at) && at.ValueKind == JsonValueKind.Object)
                    {
                        if (at.TryGetProperty("bold", out var b) && b.ValueKind == JsonValueKind.True) chunk = $"<strong>{chunk}</strong>";
                        if (at.TryGetProperty("italic", out var it) && it.ValueKind == JsonValueKind.True) chunk = $"<em>{chunk}</em>";
                        if (at.TryGetProperty("underline", out var u) && u.ValueKind == JsonValueKind.True) chunk = $"<u>{chunk}</u>";
                        if (at.TryGetProperty("color", out var c) && c.ValueKind == JsonValueKind.String && SafeColor().IsMatch(c.GetString() ?? ""))
                            chunk = $"<span style=\"color:{c.GetString()}\">{chunk}</span>";
                    }
                    sb.Append(chunk);
                    if (i < segments.Length - 1) sb.Append("<br/>");
                }
            }
            var html = sb.ToString();
            while (html.EndsWith("<br/>", StringComparison.Ordinal)) html = html[..^5];   // Quill's closing newline
            return html;
        }
        catch (JsonException) { return WebUtility.HtmlEncode(json); }
    }

    [GeneratedRegex(@"^data:image/(png|jpe?g|gif|webp);base64,[A-Za-z0-9+/=\s]+$")]
    private static partial Regex SafeImage();

    [GeneratedRegex(@"^(#[0-9a-fA-F]{3,8}|rgba?\(\s*\d{1,3}\s*,\s*\d{1,3}\s*,\s*\d{1,3}\s*(,\s*[\d.]+\s*)?\))$")]
    private static partial Regex SafeColor();
}
