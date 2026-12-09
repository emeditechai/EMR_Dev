using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace EMR.Api.Services.BillReader;

/// <summary>
/// Numbers as OCR prints them on Indian pharma bills: a decimal point read as a comma ("3,61", "4,799,70"), letters for
/// digits ("1,5]" "0,Q0" "S8.20"), a stray character. <see cref="Value"/> reads the number; <see cref="Variants"/> lists the
/// values one OCR slip away (a digit read as a look-alike, one digit too many), each with its cost, so the line maths can
/// choose the reading that adds up.
/// </summary>
public static class BillNumbers
{
    private static readonly CultureInfo In = CultureInfo.InvariantCulture;

    /// <summary>Digits read as letters / signs, in a token that is mostly digits.</summary>
    private static readonly Dictionary<char, char> AsDigit = new()
    {
        ['O'] = '0', ['o'] = '0', ['Q'] = '0', ['D'] = '0', ['U'] = '0',
        ['I'] = '1', ['l'] = '1', ['|'] = '1', [']'] = '1', ['}'] = '1', ['['] = '1', ['!'] = '1', ['i'] = '1',
        ['Z'] = '2', ['z'] = '2', ['S'] = '5', ['s'] = '5', ['$'] = '5', ['§'] = '5', ['G'] = '6', ['B'] = '8', ['g'] = '9', ['q'] = '9'
    };

    /// <summary>Digits OCR mixes up with each other (both directions), for repairs.</summary>
    private static readonly Dictionary<char, char[]> LookAlike = new()
    {
        ['0'] = ['8', '6', '9', '3'], ['1'] = ['7', '4', '3'], ['2'] = ['7', '3'], ['3'] = ['8', '9', '5', '2', '1'], ['4'] = ['1', '9', '2'],
        ['5'] = ['6', '8', '3'], ['6'] = ['5', '8', '0'], ['7'] = ['1', '2'], ['8'] = ['3', '6', '0', '5', '9'], ['9'] = ['8', '3', '0', '4']
    };

    /// <summary>The token's characters cleaned for a number (letters for digits fixed), or null when it is not a number.</summary>
    public static string? Clean(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var s = raw.Trim().Replace(EMR.Common.EmrCurrency.Symbol, "").Replace("Rs.", "").Replace("Rs", "").Trim('%', '/', '-', '+', '*', '=', ':', ';', '(', ')', '"', '\'', '`', '’', '‘', '«', '»');
        if (s.Length == 0) return null;
        var digits = s.Count(char.IsDigit);
        if (digits == 0 || digits < (s.Length - s.Count(c => c is '.' or ',')) * 0.6) return null;    // mostly digits
        var sb = new StringBuilder();
        foreach (var c in s)
            if (char.IsDigit(c) || c is '.' or ',') sb.Append(c);
            else if (AsDigit.TryGetValue(c, out var d)) sb.Append(d);
            else if (c is '-' or '—') sb.Append('.');    // "204-00"
        return sb.Length == 0 ? null : sb.ToString().Trim('.', ',');
    }

    /// <summary>
    /// The value: "4,799.70" / "4799.70" / "4,799,70" (comma as decimal before two digits at the end) / "3,61" / "10400".
    /// </summary>
    public static decimal? Value(string? raw)
    {
        var s = Clean(raw);
        if (string.IsNullOrEmpty(s)) return null;
        var lastSep = Math.Max(s.LastIndexOf('.'), s.LastIndexOf(','));
        if (lastSep >= 0)
        {
            var tail = s.Length - lastSep - 1;
            // the last separator before 1-2 digits is the decimal point; the others are thousands separators
            if (tail is 1 or 2) s = s[..lastSep].Replace(",", "").Replace(".", "") + "." + s[(lastSep + 1)..];
            else s = s.Replace(",", "").Replace(".", "");   // "1,000" "10.400" read as whole
        }
        return decimal.TryParse(s, NumberStyles.Number, In, out var v) ? v : null;
    }

    /// <summary>
    /// The value and the values one OCR slip away: each digit swapped for a look-alike (cost 1), one digit dropped (cost 1);
    /// up to two slips when <paramref name="maxCost"/> is 2. Same number of decimals as read.
    /// </summary>
    public static List<(decimal Value, int Cost)> Variants(string? raw, int maxCost = 1)
    {
        var res = new List<(decimal, int)>();
        var s = Clean(raw);
        if (s == null || Value(raw) is not decimal v0) return res;
        res.Add((v0, 0));
        if (maxCost <= 0) return res;
        var seen = new HashSet<decimal> { v0 };
        void Add(string t, int cost)
        {
            if (Value(t) is decimal v && v > 0 && seen.Add(v)) res.Add((v, cost));
        }
        var level = new List<string> { s };
        for (var cost = 1; cost <= maxCost; cost++)
        {
            var next = new List<string>();
            foreach (var t in level)
                for (var i = 0; i < t.Length; i++)
                {
                    if (!char.IsDigit(t[i])) continue;
                    if (LookAlike.TryGetValue(t[i], out var alts))
                        foreach (var a in alts) { var u = t[..i] + a + t[(i + 1)..]; next.Add(u); Add(u, cost); }
                    if (t.Count(char.IsDigit) > 2) { var u = t.Remove(i, 1); next.Add(u); Add(u, cost); }
                }
            level = next.Count > 4000 ? next.Take(4000).ToList() : next;
        }
        return res;
    }

    /// <summary>A year read with a slipped first digits (3023, 2047 ...) put back in range.</summary>
    public static int? FixYear(int year, int min, int max)
    {
        if (year >= min && year <= max) return year;
        var s = year.ToString(In);
        if (s.Length != 4) return null;
        foreach (var (v, _) in Variants(s).Where(x => x.Cost == 1).OrderBy(x => Math.Abs((double)x.Value - (min + max) / 2.0)))
            if (v >= min && v <= max && v == Math.Floor(v)) return (int)v;
        return null;
    }
}

/// <summary>
/// GSTIN (15 characters: state code, PAN, entity, 'Z', check character). OCR slips are repaired by position (digits where
/// digits belong, letters where letters belong, the 14th is always Z) and confirmed by the check character.
/// </summary>
public static class BillGstin
{
    private const string Chars = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ";

    public static bool Valid(string g) =>
        g.Length == 15 && Regex.IsMatch(g, @"^[0-3][0-9][A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$") && Check(g[..14]) == g[14];

    /// <summary>The GSTIN check character of the first 14 characters.</summary>
    public static char Check(string first14)
    {
        var sum = 0;
        for (var i = 0; i < 14; i++)
        {
            var v = Chars.IndexOf(first14[i]);
            var p = v * (i % 2 == 0 ? 1 : 2);
            sum += p / 36 + p % 36;
        }
        return Chars[(36 - sum % 36) % 36];
    }

    private static readonly Dictionary<char, char> ToDigit = new() { ['O'] = '0', ['D'] = '0', ['Q'] = '0', ['I'] = '1', ['L'] = '1', ['Z'] = '2', ['S'] = '5', ['G'] = '6', ['B'] = '8', ['T'] = '7' };
    private static readonly Dictionary<char, char> ToLetter = new() { ['0'] = 'O', ['1'] = 'I', ['2'] = 'Z', ['5'] = 'S', ['6'] = 'G', ['8'] = 'B', ['7'] = 'T', ['4'] = 'A' };

    /// <summary>
    /// The GSTIN in a piece of text (spaces and punctuation removed), repaired; Confirmed = the check character agrees.
    /// </summary>
    public static (string? Gstin, bool Confirmed, bool Repaired) Find(string text)
    {
        var t = Regex.Replace(text.ToUpperInvariant(), @"[^A-Z0-9%]", "").Replace("%", "");
        for (var i = 0; i + 15 <= t.Length; i++)
        {
            var c = t.Substring(i, 15).ToCharArray();
            // the shape must be close: positions 3-7 mostly letters, 8-11 mostly digits
            if (c.Skip(2).Take(5).Count(char.IsLetter) < 4 || c.Skip(7).Take(4).Count(char.IsDigit) < 3) continue;
            var raw = new string(c);
            foreach (var k in new[] { 0, 1, 7, 8, 9, 10 }) if (!char.IsDigit(c[k]) && ToDigit.TryGetValue(c[k], out var d)) c[k] = d;
            foreach (var k in new[] { 2, 3, 4, 5, 6, 11 }) if (!char.IsLetter(c[k]) && ToLetter.TryGetValue(c[k], out var l)) c[k] = l;
            c[13] = 'Z';
            var g = new string(c);
            if (Valid(g)) return (g, true, g != raw);
            // one character still wrong: the check character, or a look-alike somewhere
            var fixedCheck = g[..14] + Check(g[..14]);
            if (Regex.IsMatch(fixedCheck, @"^[0-3][0-9][A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$"))
            {
                for (var k = 0; k < 14; k++)
                {
                    var alts = char.IsDigit(g[k]) ? (ToLetter.TryGetValue(g[k], out var a1) ? new[] { a1 } : []) : (ToDigit.TryGetValue(g[k], out var a2) ? new[] { a2 } : []);
                    foreach (var a in alts)
                    {
                        var cand = g[..k] + a + g[(k + 1)..];
                        if (Valid(cand)) return (cand, true, true);
                    }
                }
                return (g, false, g != raw);    // shape right, check character does not agree: shown for checking
            }
        }
        return (null, false, false);
    }
}
