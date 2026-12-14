using System.Net;
using System.Text;
using System.Text.RegularExpressions;

namespace EMR.Web.Services.Campaigns;

/// <summary>
/// Utility > Campaigns (SQLScripts/2665): the WhatsApp message of a campaign. Made from the email design (heading in
/// bold, the message with WhatsApp formatting *bold* _italic_ ~strike~, lists as bullets, links written out, the detail
/// rows as "Label: Value", the note as a quote, closing and signature) unless the user wrote a WhatsApp version.
/// The {{fields}} stay in the text and are filled per recipient.
/// </summary>
public static partial class CampaignWhatsApp
{
    /// <summary>WhatsApp allows 4096 characters in a message and 1024 in a picture's caption.</summary>
    public const int MaxText = 4096, MaxCaption = 1024;

    public static string Text(EmailTemplateDesign d) =>
        !string.IsNullOrWhiteSpace(d.WhatsAppText) ? Clean(d.WhatsAppText) : FromDesign(d);

    public static string FromDesign(EmailTemplateDesign d)
    {
        var parts = new List<string>();
        if (!string.IsNullOrWhiteSpace(d.Heading)) parts.Add(Wrap("*", d.Heading.Trim()));
        var message = FromHtml(d.Message);
        if (message.Length > 0) parts.Add(message);
        var rows = d.Rows.Where(r => !string.IsNullOrWhiteSpace(r.Label) || !string.IsNullOrWhiteSpace(r.Value))
            .Select(r => string.IsNullOrWhiteSpace(r.Label) ? r.Value.Trim()
                       : $"{r.Label.Trim()}: {(r.Highlight ? Wrap("*", r.Value.Trim()) : r.Value.Trim())}").ToList();
        if (rows.Count > 0) parts.Add(string.Join("\n", rows));
        if (!string.IsNullOrWhiteSpace(d.NoteText))
            parts.Add(string.Join("\n", d.NoteText.Trim().Replace("\r\n", "\n").Split('\n').Select(l => "> " + l.Trim())));
        var closing = string.Join("\n", new[] { d.Closing?.Trim(), string.IsNullOrWhiteSpace(d.Signature) ? null : Wrap("*", d.Signature.Trim()) }
            .Where(x => !string.IsNullOrWhiteSpace(x)));
        if (closing.Length > 0) parts.Add(closing);
        return Clean(string.Join("\n\n", parts));
    }

    /// <summary>The rich message (as the email designer keeps it) in WhatsApp formatting.</summary>
    public static string FromHtml(string? html)
    {
        var s = EmailTemplateDesigner.Sanitize(html);
        if (s.Length == 0) return "";
        // numbered lists, then bullets
        s = OlRegex().Replace(s, m => { var n = 0; return LiRegex().Replace(m.Groups[1].Value, _ => $"{++n}. ") + "\n"; });
        s = Regex.Replace(s, @"<li>", "• ");
        s = Regex.Replace(s, @"</li>", "\n");
        s = Regex.Replace(s, @"</?ul[^>]*>", "\n");
        s = Regex.Replace(s, @"<p[^>]*>", "");
        s = s.Replace("</p>", "\n\n").Replace("<br/>", "\n");
        s = Regex.Replace(s, @"</?u>", "");
        for (var i = 0; i < 3 && InlineRegex().IsMatch(s); i++)   // nested (bold italic) one level at a time
            s = InlineRegex().Replace(s, m => Wrap(m.Groups[1].Value switch { "strong" => "*", "em" => "_", _ => "~" }, m.Groups[2].Value));
        s = LinkRegex().Replace(s, m =>
        {
            var href = WebUtility.HtmlDecode(m.Groups[1].Value);
            var text = Regex.Replace(m.Groups[2].Value, "<[^>]+>", "").Trim();
            if (href.Length == 0) return text;
            var shown = href.StartsWith("mailto:", StringComparison.OrdinalIgnoreCase) || href.StartsWith("tel:", StringComparison.OrdinalIgnoreCase)
                ? href[(href.IndexOf(':') + 1)..] : href;
            return text.Length == 0 || string.Equals(WebUtility.HtmlDecode(text), shown, StringComparison.OrdinalIgnoreCase) ? shown : $"{text} ({shown})";
        });
        s = Regex.Replace(s, "<[^>]+>", "");
        s = Regex.Replace(s, @"(\S[*_~]) +([,.!?;:])", "$1$2");   // "*Name* ," -> "*Name*,"
        return Clean(WebUtility.HtmlDecode(s));
    }

    /// <summary>Fills the {{fields}} (plain values) and adds the patients' "stop" link.</summary>
    public static string Render(string text, IReadOnlyDictionary<string, string?> values, string? stopUrl) =>
        EmailTemplateDesigner.Fill(text, values).Trim() + (stopUrl is null ? "" : $"\n\nTo stop these messages: {stopUrl}");

    /// <summary>A campaign number in international form (+country code + number) for any country, so the WhatsApp service
    /// sends it as it is (its own formatting, used by the OPD / LAB messages, is not changed). "+..." stays; "00..." is
    /// international; a number already starting with the branch's country code (11+ digits) gets a "+"; anything else is
    /// national: the trunk 0 goes and the branch's country code is added. e.g. with +971: 0501234567 -> +971501234567;
    /// with +44: 07700900123 -> +447700900123; with +1: 2025550123 -> +12025550123; with +91: 9007524092 -> +919007524092.</summary>
    public static string InternationalPhone(string raw, string? countryCode)
    {
        var first = raw.Split([',', '/', ';', '|'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).FirstOrDefault() ?? "";
        var digits = Regex.Replace(first, @"\D", "");
        if (digits.Length == 0) return raw;
        if (first.StartsWith('+')) return "+" + digits;
        if (digits.StartsWith("00") && digits.Length >= 10) return "+" + digits[2..];
        var cc = Regex.Replace(string.IsNullOrWhiteSpace(countryCode) ? "91" : countryCode, @"\D", "");
        var national = digits.TrimStart('0');
        return national.StartsWith(cc) && national.Length >= 11 ? "+" + national : "+" + cc + national;
    }

    /// <summary>*bold* etc. only works with no space inside the markers: spaces move outside.</summary>
    private static string Wrap(string marker, string inner)
    {
        var t = inner.Trim();
        if (t.Length == 0) return inner;
        var lead = inner[..(inner.Length - inner.TrimStart().Length)];
        var trail = inner[inner.TrimEnd().Length..];
        return lead + marker + t + marker + trail;
    }

    private static string Clean(string s)
    {
        s = s.Replace(' ', ' ').Replace("\r\n", "\n");
        var sb = new StringBuilder();
        foreach (var line in s.Split('\n')) sb.Append(line.TrimEnd()).Append('\n');
        return Regex.Replace(sb.ToString(), @"\n{3,}", "\n\n").Trim();
    }

    [GeneratedRegex(@"<ol[^>]*>(.*?)</ol>", RegexOptions.Singleline)]
    private static partial Regex OlRegex();
    [GeneratedRegex(@"<li>")]
    private static partial Regex LiRegex();
    [GeneratedRegex(@"<(strong|em|s)>(.*?)</\1>", RegexOptions.Singleline)]
    private static partial Regex InlineRegex();
    [GeneratedRegex(@"<a(?: href=""([^""]*)"")?[^>]*>(.*?)</a>", RegexOptions.Singleline)]
    private static partial Regex LinkRegex();
}
