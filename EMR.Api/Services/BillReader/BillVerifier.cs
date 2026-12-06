using System.Globalization;
using System.Text.RegularExpressions;

namespace EMR.Api.Services.BillReader;

/// <summary>
/// After the layout is read, the bill checks itself - every figure on a pharma bill is tied to others:
/// <list type="bullet">
/// <item>each line: quantity x rate (less discount) = amount. The row's numbers are tried in every role, and with the slips
/// OCR makes (a decimal comma, a look-alike digit, one digit too many); the reading that adds up with the fewest changes
/// wins, and every change is reported.</item>
/// <item>the line amounts add up to the printed gross; tax and round-off make the net.</item>
/// <item>GST %: from the bill's own columns, its HSN summary, or - per HSN code - the rates that make the printed total tax.</item>
/// </list>
/// Nothing here guesses silently: what was corrected or could not be confirmed is listed in the steps for the user.
/// </summary>
public static class BillVerifier
{
    private static readonly CultureInfo In = CultureInfo.InvariantCulture;
    private static readonly decimal[] GstRates = [0m, 5m, 12m, 18m, 28m];
    private static readonly HashSet<string> NotNumbers = ["ITEM", "MFG", "PACK"];

    public sealed class Report
    {
        public List<string> LineMaths { get; } = [];
        public int Balanced, Corrected, Unbalanced, Dropped;
        public List<string> Totals { get; } = [];
        public string TotalsStatus = "INFO";
        public List<string> Gst { get; } = [];
        public string GstStatus = "INFO";
        public bool AmountsIncludeGst;
    }

    public static Report Verify(BillReadResult res)
    {
        var rep = new Report();
        foreach (var l in res.Lines.ToList())
        {
            var solved = SolveLine(l, rep);
            // a row with no product evidence (no maths, no batch, no expiry, hardly any name) is not a product: totals, carried-over lines
            if (!solved && l.BatchNo.Value == null && l.ExpiryDate.Value == null
                && (l.BillText.Count(char.IsLetter) < 4 || Regex.IsMatch(l.BillText, @"^(GR[O0]S|TOTAL|SUB|NET|ROUND|LESS|ADD|DISC|TAX|CGST|SGST|IGST|AMOUNT|CARRIED|B/F|C/F)", RegexOptions.IgnoreCase)))
            {
                res.Lines.Remove(l); rep.Dropped++;
                rep.LineMaths.Add($"Row \"{Short(l.BillText)}\" left out: no quantity x rate = amount, batch or expiry on it.");
            }
        }
        for (var i = 0; i < res.Lines.Count; i++) res.Lines[i].Row = i + 1;
        Totals(res, rep);
        Gst(res, rep);
        return rep;
    }

    private static string Short(string s) => s.Length > 40 ? s[..40] + "…" : s;
    private static string M(decimal v) => v.ToString(v == Math.Floor(v) && v < 1000 ? "0.##" : "#,##0.00", In);

    // ── one line ──────────────────────────────────────────────────────────────────────────────────────────────
    private sealed record Num(BillToken Tok, List<(decimal Value, int Cost)> Vars);

    private static bool SolveLine(BillLine l, Report rep)
    {
        // the row's numbers, whatever column the headings put them in - but not the batch, the HSN code or a date
        var nums = l.Tokens.Where(t => !NotNumbers.Contains(t.Field) && !Regex.IsMatch(t.Text, @"\d{1,2}[\./\-,]\d{1,2}[\./\-,]\d{2,4}")
                                       && !(l.BatchNo.Value is string b0 && t.Text.ToUpperInvariant().Contains(b0)) && t.Text.Count(char.IsLetter) <= 1
                                       && !(l.Hsn != null && BillNumbers.Clean(t.Text) == l.Hsn))
                           .Select(t => new Num(t, BillNumbers.Variants(t.Text, t.Confidence < 0.6 ? 2 : 1)))
                           .Where(n => n.Vars.Count > 0).OrderBy(n => n.Tok.Box.X0).ToList();
        if (nums.Count < 3)
        {
            // too few numbers for the maths: keep what the columns gave
            return Check(l);
        }
        (decimal Q, decimal R, decimal A, decimal D, decimal G, int Cost, Num Qn, Num Rn, Num An, Num? Dn)? best = null;
        double bestScore = double.MaxValue;
        for (var ai = nums.Count - 1; ai >= Math.Max(2, nums.Count - 2); ai--)        // the amount: the right-most number (or the one before)
        {
            var an = nums[ai];
            for (var qi = 0; qi < ai; qi++)
                for (var ri = 0; ri < ai; ri++)
                {
                    if (qi == ri) continue;
                    var qn = nums[qi]; var rn = nums[ri];
                    // a discount: a small value between them and the amount ("0.00", "10"), else none
                    var discs = new List<(decimal D, int Cost, Num? N)> { (0m, 0, null) };
                    foreach (var dn in nums.Where((n, k) => k != qi && k != ri && k < ai))
                    {
                        if (BillNumbers.Value(dn.Tok.Text) == 0) continue;            // a printed 0.00 is no discount - never "corrected" into one
                        foreach (var (v, c) in dn.Vars.Where(x => x.Value <= 60)) discs.Add((v, c, dn));
                    }
                    // a zero ("0.00") is a discount, never a quantity or a rate
                    if (BillNumbers.Value(qn.Tok.Text) == 0 || BillNumbers.Value(rn.Tok.Text) == 0) continue;
                    // the rates, sorted: for a quantity and an amount the rate needed is looked up, not tried one by one
                    var rates = rn.Vars.Where(x => x.Value >= 0.1m).OrderBy(x => x.Value).ToList();
                    var rateKeys = rates.Select(x => x.Value).ToList();
                    foreach (var (qv, qc) in qn.Vars)
                    {
                        if (qv <= 0 || qv > 100000 || qv != Math.Round(qv) && qv * 2 != Math.Round(qv * 2)) continue;   // whole (or half) quantity
                        foreach (var (av, ac) in an.Vars)
                            foreach (var (dv, dc, dn) in discs)
                                foreach (var g in new decimal?[] { null }.Concat(GstRates.Where(x => x > 0).Select(x => (decimal?)x)))
                                {
                                    if (g != null && qc + ac + dc > 0) continue;
                                    var k = qv * (1 - dv / 100) * (g is decimal g1 ? 1 + g1 / 100 : 1);
                                    if (k <= 0) continue;
                                    var target = av / k; var eps = 0.006m / k;
                                    var at = rateKeys.BinarySearch(target - eps);
                                    for (var ix = at < 0 ? ~at : at; ix < rates.Count && rates[ix].Value <= target + eps; ix++)
                                    {
                                        var (rv, rc) = rates[ix];
                                        var net = qv * rv * (1 - dv / 100);
                                        var want = g is decimal gg ? Math.Round(net * (1 + gg / 100), 2) : Math.Round(net, 2);
                                        if (Math.Abs(want - av) > 0.005m) continue;                           // exact to the paisa
                                        var cost = qc + rc + ac + dc;
                                        if (cost > 2 || (g != null && cost > 0)) continue;     // at most two slips; GST included only as read
                                        // prefer: the columns the headings named, a rate with decimals, no GST-included reading, no discount
                                        var score = cost + (rn.Tok.Field == "QTY" ? 0.4 : 0) + (qn.Tok.Field == "RATE" ? 0.4 : 0) + (an.Tok.Field is "QTY" or "RATE" ? 0.4 : 0)
                                                    + (g != null ? 0.6 : 0) + (dv > 0 ? 0.3 : 0) + (ai != nums.Count - 1 ? 0.3 : 0) + (qv != Math.Round(qv) ? 0.5 : 0);
                                        if (score < bestScore) { bestScore = score; best = (qv, rv, av, dv, g ?? -1, cost, qn, rn, an, dn); }
                                    }
                                }
                    }
                }
        }
        if (best is not { } b) return Check(l);

        var changes = new[] { (b.Qn, b.Q, "quantity"), (b.Rn, b.R, "rate"), (b.An, b.A, "amount") }
                      .Where(x => BillNumbers.Value(x.Item1.Tok.Text) != x.Item2).Select(x => $"{x.Item3} \"{x.Item1.Tok.Text}\" → {M(x.Item2)}").ToList();
        var conf = b.Cost == 0 ? 0.96 : b.Cost == 1 ? 0.8 : 0.66;
        l.Qty = BillField<decimal?>.Of(b.Q, conf); l.Rate = BillField<decimal?>.Of(b.R, conf); l.Amount = BillField<decimal?>.Of(b.A, conf);
        l.DiscPercent = BillField<decimal?>.Of(b.D, b.Dn == null ? 0.7 : conf);
        if (b.G >= 0) { l.GstPercent = BillField<decimal?>.Of(b.G, 0.8); rep.AmountsIncludeGst = true; }
        var eq = $"{M(b.Q)} × {M(b.R)}{(b.D > 0 ? $" less {M(b.D)}%" : "")}{(b.G >= 0 ? $" + GST {M(b.G)}%" : "")} = {M(b.A)}";
        if (changes.Count == 0) { rep.Balanced++; rep.LineMaths.Add($"Line {l.Row} {Short(l.BillText)}: {eq} ✓"); }
        else
        {
            rep.Corrected++;
            rep.LineMaths.Add($"Line {l.Row} {Short(l.BillText)}: {eq} ✓ after correcting {string.Join(", ", changes)} - check it.");
            l.Notes.Add("Corrected so that quantity x rate = amount: " + string.Join(", ", changes) + ".");
        }
        return true;
    }

    /// <summary>A line the maths could not settle: checked as read, marked when it does not add up.</summary>
    private static bool Check(BillLine l)
    {
        if (l.Qty.Value is > 0 && l.Rate.Value is > 0 && l.Amount.Value is > 0)
        {
            var net = l.Qty.Value.Value * l.Rate.Value.Value * (1 - (l.DiscPercent.Value ?? 0) / 100);
            if (Math.Abs(net - l.Amount.Value.Value) <= Math.Max(0.02m, l.Amount.Value.Value * 0.01m)) return true;
        }
        l.Qty.Confidence = Math.Min(l.Qty.Confidence, 0.5); l.Rate.Confidence = Math.Min(l.Rate.Confidence, 0.5); l.Amount.Confidence = Math.Min(l.Amount.Confidence, 0.5);
        l.Notes.Add("Quantity x rate does not match the amount on the bill: check them.");
        return false;
    }

    // ── totals ────────────────────────────────────────────────────────────────────────────────────────────────
    private static decimal? Pick(string? raw, decimal target, int maxCost, out int cost)
    {
        cost = 0;
        foreach (var (v, c) in BillNumbers.Variants(raw, maxCost).OrderBy(x => x.Cost))
            if (Math.Abs(v - target) <= 0.011m) { cost = c; return v; }
        return null;
    }

    private static void Totals(BillReadResult res, Report rep)
    {
        if (res.Lines.Count == 0) return;
        var sum = res.Lines.Sum(l => l.Amount.Value ?? 0);
        res.LinesTotal = sum;
        res.RawTotals.TryGetValue("GROSS", out var gRaw);
        var gross = Pick(gRaw, sum, 1, out var gc);
        if (gross != null)
        {
            res.GrossAmount = gross;
            rep.Totals.Add($"Lines add up to {M(sum)} = the bill's gross amount{(gc > 0 ? $" (printed \"{gRaw}\", one digit misread)" : "")} ✓");
            rep.TotalsStatus = "OK";
            foreach (var l in res.Lines) { l.Amount.Confidence = Math.Max(l.Amount.Confidence, 0.9); }
        }
        else if (gRaw != null)
        {
            res.GrossAmount = BillNumbers.Value(gRaw);
            rep.Totals.Add($"Lines add up to {M(sum)}; the bill's gross reads \"{gRaw}\" - they do not agree: check the lines.");
            rep.TotalsStatus = "WARN";
        }
        else rep.Totals.Add($"Lines add up to {M(sum)} (no gross / sub total found on the bill to compare).");
    }

    // ── GST ───────────────────────────────────────────────────────────────────────────────────────────────────
    private static void Gst(BillReadResult res, Report rep)
    {
        if (res.Lines.Count == 0) return;
        var fromBill = res.Lines.Count(l => l.GstPercent.Value != null);
        if (fromBill == res.Lines.Count) { rep.Gst.Add("GST % read from the bill's columns for every line."); rep.GstStatus = "OK"; }

        // the HSN summary: a row whose taxable value is a line amount gives that line's rate
        var bySummary = 0;
        foreach (var h in res.HsnSummary)
            foreach (var l in res.Lines.Where(l => l.GstPercent.Value == null && l.Amount.Value is decimal a))
            {
                if (Pick(h.Taxable.ToString(In), l.Amount.Value!.Value, 1, out _) == null) continue;
                if (!GstRates.Contains(h.GstPercent)) continue;
                l.GstPercent = BillField<decimal?>.Of(h.GstPercent, 0.9); bySummary++;
                break;
            }
        if (bySummary > 0) { rep.Gst.Add($"GST % of {bySummary} line(s) taken from the bill's HSN summary."); rep.GstStatus = "OK"; }

        // the rest: per HSN code, the rates that make the printed total tax
        var open = res.Lines.Where(l => l.GstPercent.Value == null && l.Amount.Value is > 0).ToList();
        res.RawTotals.TryGetValue("TAX", out var taxRaw);
        if (open.Count > 0 && taxRaw != null && !rep.AmountsIncludeGst)
        {
            var known = res.Lines.Except(open).Sum(l => (l.Amount.Value ?? 0) * (l.GstPercent.Value ?? 0) / 100);
            var groups = open.GroupBy(l => l.Hsn ?? $"#{l.Row}").Select(g => (Key: g.Key, Lines: g.ToList(), Amount: g.Sum(x => x.Amount.Value!.Value))).ToList();
            if (groups.Count <= 6)
            {
                var taxVars = BillNumbers.Variants(taxRaw, 1);
                var fits = new List<(decimal[] Rates, int Cost, decimal Tax)>();
                foreach (var combo in Combos(groups.Count))
                {
                    var tax = known + groups.Select((g, k) => g.Amount * combo[k] / 100).Sum();
                    foreach (var (tv, tc) in taxVars)
                        if (Math.Abs(Math.Round(tax, 2) - tv) <= Math.Max(0.06m, tv * 0.001m)) { fits.Add((combo, tc, tv)); break; }
                }
                // one clear answer (the cheapest reading of the tax; if several rate sets fit, it is not decided here)
                var cheapest = fits.Count == 0 ? null : fits.Where(f => f.Cost == fits.Min(x => x.Cost)).ToList();
                if (cheapest is { Count: 1 })
                {
                    var f = cheapest[0];
                    for (var k = 0; k < groups.Count; k++)
                        foreach (var l in groups[k].Lines) l.GstPercent = BillField<decimal?>.Of(f.Rates[k], 0.82);
                    res.TaxAmount = f.Tax;
                    rep.Gst.Add($"GST % worked out from the bill's total tax {M(f.Tax)}{(f.Cost > 0 ? $" (printed \"{taxRaw}\")" : "")}: "
                                + string.Join(", ", groups.Select((g, k) => $"{(g.Key.StartsWith('#') ? "line " + g.Key[1..] : "HSN " + g.Key)} {M(f.Rates[k])}%")) + " - check it.");
                    rep.GstStatus = rep.GstStatus == "OK" ? "OK" : "WARN";
                }
                else if (cheapest is { Count: > 1 })
                    rep.Gst.Add($"The bill's total tax ({taxRaw}) fits more than one set of GST rates; the Item Master's rate is used - check it.");
            }
        }
        var missing = res.Lines.Count(l => l.GstPercent.Value == null);
        if (missing > 0) { rep.Gst.Add($"{missing} line(s): GST % not on the bill - the Item Master's rate is used."); rep.GstStatus = "WARN"; }
    }

    private static IEnumerable<decimal[]> Combos(int n)
    {
        var rates = new[] { 0m, 5m, 12m, 18m };
        var idx = new int[n];
        while (true)
        {
            yield return idx.Select(i => rates[i]).ToArray();
            var k = 0;
            while (k < n && ++idx[k] == rates.Length) { idx[k] = 0; k++; }
            if (k == n) yield break;
        }
    }

    /// <summary>
    /// The net amount: the printed net read with one slip, matching lines + tax + round-off; else worked out from them.
    /// </summary>
    public static void NetAmount(BillReadResult res, Report rep)
    {
        if (res.Lines.Count == 0) return;
        var gross = res.GrossAmount ?? res.LinesTotal ?? 0;
        var tax = rep.AmountsIncludeGst ? 0 : res.TaxAmount ?? res.Lines.Sum(l => Math.Round((l.Amount.Value ?? 0) * (l.GstPercent.Value ?? 0) / 100, 2));
        var disc = BillNumbers.Value(res.RawTotals.GetValueOrDefault("DISC")) is decimal dd && dd < gross ? dd : 0;
        var computed = gross - disc + tax;
        res.RawTotals.TryGetValue("NET", out var netRaw);
        res.RawTotals.TryGetValue("ROUND", out var roundRaw);
        // the printed net, one slip away, within a rupee of the computed total (round-off)
        decimal? found = null; var fc = 0;
        foreach (var (v, c) in BillNumbers.Variants(netRaw, 1).OrderBy(x => x.Cost))
            if (Math.Abs(v - computed) <= 1m) { found = v; fc = c; break; }
        if (found != null)
        {
            res.InvoiceAmount = BillField<decimal?>.Of(found, fc == 0 ? 0.92 : 0.8);
            res.RoundOff = found - computed;
            rep.Totals.Add($"Net amount {M(found.Value)}{(fc > 0 ? $" (printed \"{netRaw}\")" : "")} = gross {M(gross)}{(disc > 0 ? $" - discount {M(disc)}" : "")} + tax {M(tax)} + round off {M(found.Value - computed)} ✓");
        }
        else
        {
            res.InvoiceAmount = BillField<decimal?>.Of(Math.Round(computed, 2), 0.55);
            rep.Totals.Add($"Net amount could not be read clearly{(netRaw != null ? $" (\"{netRaw}\")" : "")}: worked out as gross {M(gross)}{(disc > 0 ? $" - discount {M(disc)}" : "")} + tax {M(tax)} = {M(computed)}"
                           + (roundRaw != null ? $" (round off on the bill reads \"{roundRaw}\")" : "") + " - check it against the bill.");
            if (rep.TotalsStatus == "OK") rep.TotalsStatus = "WARN";
        }
    }
}
