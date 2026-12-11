using System.Collections.Concurrent;
using Dapper;

namespace EMR.Common;

/// <summary>A company's currency (SQLScripts/2624: CurrencyMaster, CompanyMaster.CurrencyId, vw_CompanyCurrency).</summary>
public sealed record CurrencyInfo(string Code, string Name, string Symbol, int Decimals, string Culture, bool SymbolAfter = false,
    string? MajorUnit = null, string? MinorUnit = null)
{
    /// <summary>India / INR - what the application showed before currencies existed, and the fallback.</summary>
    public static readonly CurrencyInfo Inr = new("INR", "Indian Rupee", "₹", 2, "en-IN", false, "Rupees", "Paise");

    /// <summary>.NET format for an amount in this currency: "N2", "N0", "N3".</summary>
    public string N => "N" + Decimals;

    /// <summary>Word for the whole unit in amounts in words: "Rupees", "Dollars"; else the currency's name.</summary>
    public string MajorUnitName => string.IsNullOrWhiteSpace(MajorUnit) ? Name : MajorUnit!;

    /// <summary>The symbol placed before or after an already formatted amount ("₹1,234.50", "1,234 ₫").</summary>
    public string Wrap(string formatted) => SymbolAfter ? formatted + " " + Symbol : Symbol + formatted;
}

/// <summary>
/// The signed-in user's company currency, for showing amounts (MULTI_CURRENCY_PLAN.md). Views, scripts and C# use
/// <see cref="Symbol"/> instead of a hard-coded "₹"; pages get <c>window.emrCurrency</c> from _Layout.
/// Static so it can be used anywhere (Razor, string building, PDFs); EMR.Web and EMR.Api call <see cref="Configure"/> at
/// start-up. Each company's currency is read once from vw_CompanyCurrency and cached for 1 minute. Without a
/// signed-in user (jobs, anonymous pages) the first company's currency is used; when nothing is set up, INR.
/// </summary>
public static class EmrCurrency
{
    private static IDbConnections? _db;
    private static Func<int?>? _companyId;
    private static Func<int?>? _branchId;
    private static readonly ConcurrentDictionary<(int Company, int Branch), (CurrencyInfo Info, DateTime Until)> Cache = new();
    // short, so a currency changed on the Company / Branch screen reaches the other app (web / API) within a minute
    private static readonly TimeSpan Ttl = TimeSpan.FromMinutes(1);

    /// <param name="currentBranchId">The working branch: a branch with its own currency (Branchmaster.CurrencyId) shows its
    /// amounts in that currency; otherwise the company's.</param>
    public static void Configure(IDbConnections db, Func<int?> currentCompanyId, Func<int?>? currentBranchId = null)
    {
        _db = db;
        _companyId = currentCompanyId;
        _branchId = currentBranchId;
    }

    /// <summary>The current company's currency.</summary>
    public static CurrencyInfo Current => For(Safe(_companyId), Safe(_branchId));

    public static string Symbol => Current.Symbol;
    public static string Code => Current.Code;
    public static int Decimals => Current.Decimals;
    public static string Culture => Current.Culture;
    public static bool SymbolAfter => Current.SymbolAfter;

    /// <summary>.NET number format for a money amount: "N" + the currency's decimals (N2 for INR, N0 for JPY, N3 for KWD).</summary>
    public static string N => Current.N;

    /// <summary>Just the number of an amount, with the currency's decimals and grouping ("1,234.50").</summary>
    public static string Number(decimal amount) =>
        amount.ToString(Current.N, System.Globalization.CultureInfo.GetCultureInfo(Current.Culture));
    public static string Number(decimal? amount) => Number(amount ?? 0m);
    public static string Number(double amount) => Number((decimal)amount);
    public static string Number(int amount) => Number((decimal)amount);
    public static string Number(long amount) => Number((decimal)amount);

    /// <summary>"Rupees" / "Dollars" ... for amounts in words.</summary>
    public static string MajorUnitName => Current.MajorUnitName;

    /// <summary>
    /// An amount in words in the company currency: "Rupees One Lakh Twenty Three Thousand and Fifty Paise Only" (Indian
    /// Lakh / Crore for INR, NPR, BTN; Thousand / Million / Billion otherwise). <paramref name="withUnit"/> false leaves the
    /// major unit out ("One Hundred and Fifty Paise Only", "Zero" for nothing) as the bill prints write it;
    /// <paramref name="wholeOnly"/> drops the fraction.
    /// </summary>
    public static string InWords(decimal amount, bool withUnit = true, bool wholeOnly = false) => InWords(amount, Current, withUnit, wholeOnly);

    public static string InWords(decimal amount, CurrencyInfo c, bool withUnit = true, bool wholeOnly = false)
    {
        var neg = amount < 0; amount = Math.Abs(amount);
        var whole = (long)Math.Floor(amount);
        var scale = (long)Math.Pow(10, Math.Max(0, c.Decimals));
        var minor = wholeOnly || c.Decimals == 0 ? 0 : (long)Math.Round((amount - whole) * scale);
        if (minor >= scale) { whole += 1; minor -= scale; }
        var indian = c.Culture == "en-IN";
        var prefix = withUnit ? c.MajorUnitName + " " : "";
        if (whole == 0 && minor == 0) return withUnit ? prefix + "Zero Only" : "Zero";
        var text = prefix + (neg ? "Minus " : "") + Words(whole, indian);
        if (minor > 0)
            text += " and " + (string.IsNullOrWhiteSpace(c.MinorUnit) ? $"{minor}/{scale}" : Words(minor, indian) + " " + c.MinorUnit);
        return text.Trim() + " Only";
    }

    private static readonly string[] Ones = ["", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten", "Eleven",
        "Twelve", "Thirteen", "Fourteen", "Fifteen", "Sixteen", "Seventeen", "Eighteen", "Nineteen"];
    private static readonly string[] Tens = ["", "", "Twenty", "Thirty", "Forty", "Fifty", "Sixty", "Seventy", "Eighty", "Ninety"];

    private static string Two(long n) => n < 20 ? Ones[n] : Tens[n / 10] + (n % 10 > 0 ? " " + Ones[n % 10] : "");
    private static string Three(long n) => ((n >= 100 ? Ones[n / 100] + " Hundred" : "") + (n % 100 > 0 ? (n >= 100 ? " " : "") + Two(n % 100) : "")).Trim();

    private static string Words(long n, bool indian)
    {
        if (n == 0) return "Zero";
        var parts = new List<string>();
        if (indian)
        {
            if (n >= 10000000) { parts.Add(Words(n / 10000000, true) + " Crore"); n %= 10000000; }
            if (n >= 100000) { parts.Add(Two(n / 100000) + " Lakh"); n %= 100000; }
            if (n >= 1000) { parts.Add(Two(n / 1000) + " Thousand"); n %= 1000; }
        }
        else
        {
            foreach (var (size, name) in new[] { (1_000_000_000_000L, "Trillion"), (1_000_000_000L, "Billion"), (1_000_000L, "Million"), (1_000L, "Thousand") })
                if (n >= size) { parts.Add(Three(n / size) + " " + name); n %= size; }
        }
        if (n > 0) parts.Add(Three(n));
        return string.Join(" ", parts);
    }

    private static readonly System.Text.RegularExpressions.Regex RupeeBeforeAmount =
        new(@"(?:\bRs\.?|\bINR|₹)\s?(?=[\d{])", System.Text.RegularExpressions.RegexOptions.Compiled);

    /// <summary>
    /// A WhatsApp / e-mail text in the company currency, at the moment it is sent: "{Currency}" becomes the symbol (any
    /// template may use it); for a company not in INR, a rupee sign written before an amount ("Rs. 500", "₹{Amount}",
    /// "INR 500") becomes the company's symbol. INR messages are not touched otherwise.
    /// </summary>
    public static string ApplyToMessage(string? text)
    {
        if (string.IsNullOrEmpty(text)) return text ?? string.Empty;
        var c = Current;
        var s = text.Replace("{Currency}", c.Symbol).Replace("{CurrencyCode}", c.Code);
        if (c.Code != "INR") s = RupeeBeforeAmount.Replace(s, c.Symbol + (c.Symbol.Length > 1 ? " " : ""));
        return s;
    }

    /// <summary>
    /// The symbol for a PDF: the PDF fonts have no Arabic-script or Bengali letters (د.إ, ر.س, ৳ ...), so such a symbol is
    /// written as the currency code ("AED "); symbols the fonts have (₹ $ € £ ¥ ₫ ₦ Kč zł ...) stay.
    /// </summary>
    public static string PdfSymbol => PdfSafe(Current);

    public static string PdfSafe(CurrencyInfo c) =>
        c.Symbol.All(ch => ch < 0x0590 || (ch >= 0x1E00 && ch < 0x2C00)) ? c.Symbol : c.Code + " ";

    /// <summary><see cref="Format(decimal)"/> for a PDF (see <see cref="PdfSymbol"/>).</summary>
    public static string PdfFormat(decimal amount)
    {
        var c = Current;
        var n = amount.ToString(c.N, System.Globalization.CultureInfo.GetCultureInfo(c.Culture));
        var sym = PdfSafe(c).TrimEnd();
        return c.SymbolAfter ? n + " " + sym : sym + (sym.Length > 1 && !c.Symbol.Equals(sym) ? " " : "") + n;
    }
    public static string PdfFormat(decimal? amount) => PdfFormat(amount ?? 0m);

    /// <summary>
    /// The Bootstrap icon for money in this currency: ₹ for the rupees, $ for dollars, € £ ¥, a cash note otherwise -
    /// instead of a hard-coded "bi-currency-rupee".
    /// </summary>
    public static string IconClass => IconFor(Current.Code);

    public static string IconFor(string code) => code switch
    {
        "INR" or "NPR" or "PKR" or "LKR" or "MUR" or "SCR" => "bi-currency-rupee",
        "USD" or "AUD" or "CAD" or "SGD" or "NZD" or "HKD" or "XCD" or "BSD" or "BBD" or "BZD" or "BND" or "FJD" or "GYD"
            or "JMD" or "LRD" or "NAD" or "SBD" or "SRD" or "TTD" or "TWD" => "bi-currency-dollar",
        "EUR" => "bi-currency-euro",
        "GBP" => "bi-currency-pound",
        "JPY" or "CNY" => "bi-currency-yen",
        _ => "bi-cash"
    };

    /// <summary>An icon class stored as the rupee icon (menus, masters) shown as the company currency's icon.</summary>
    public static string? MapIcon(string? icon) =>
        icon is null || !icon.Contains("bi-currency-rupee") ? icon : icon.Replace("bi-currency-rupee", IconClass);

    /// <summary>The symbol before / after an already formatted amount.</summary>
    public static string Wrap(string formatted) => Current.Wrap(formatted);

    /// <summary>
    /// Numbers of this request in the company currency's grouping (en-IN 12,34,567.00 for INR; en-US otherwise): the
    /// current culture keeps its own dates and text, only its number format is the currency's. Called once per request.
    /// </summary>
    public static void ApplyNumberFormat()
    {
        var c = Current;
        var now = System.Globalization.CultureInfo.CurrentCulture;
        var target = System.Globalization.CultureInfo.GetCultureInfo(c.Culture).NumberFormat;
        if (now.NumberFormat.NumberGroupSizes.SequenceEqual(target.NumberGroupSizes)
            && now.NumberFormat.NumberGroupSeparator == target.NumberGroupSeparator
            && now.NumberFormat.NumberDecimalSeparator == target.NumberDecimalSeparator) return;
        var culture = (System.Globalization.CultureInfo)now.Clone();
        culture.NumberFormat = (System.Globalization.NumberFormatInfo)target.Clone();
        System.Globalization.CultureInfo.CurrentCulture = culture;
    }

    /// <summary>"₹1,234.50" - the symbol and the amount with the currency's decimals and number format.</summary>
    public static string Format(decimal amount) => Format(amount, Current);

    public static string Format(decimal? amount) => Format(amount ?? 0m, Current);
    public static string Format(double amount) => Format((decimal)amount, Current);
    public static string Format(int amount) => Format((decimal)amount, Current);
    public static string Format(long amount) => Format((decimal)amount, Current);
    public static string Format(double? amount) => Format((decimal)(amount ?? 0), Current);
    public static string Format(int? amount) => Format((decimal)(amount ?? 0), Current);

    public static string Format(decimal amount, CurrencyInfo c)
    {
        var culture = System.Globalization.CultureInfo.GetCultureInfo(c.Culture);
        return c.Wrap(amount.ToString(c.N, culture));
    }

    /// <summary>A company's currency (0 or null: the first company's); with a branch, that branch's currency.</summary>
    public static CurrencyInfo For(int? companyId, int? branchId = null)
    {
        var key = (companyId is > 0 ? companyId.Value : 0, branchId is > 0 ? branchId.Value : 0);
        if (Cache.TryGetValue(key, out var hit) && hit.Until > DateTime.UtcNow) return hit.Info;
        var info = Load(key.Item1, key.Item2);
        Cache[key] = (info, DateTime.UtcNow.Add(Ttl));
        return info;
    }

    /// <summary>Forget the cached currencies (after a company's country / currency is changed).</summary>
    public static void Reset() => Cache.Clear();

    private static int? Safe(Func<int?>? f)
    {
        try { return f?.Invoke(); } catch { return null; }
    }

    private static CurrencyInfo Load(int companyId, int branchId)
    {
        if (_db is null) return CurrencyInfo.Inr;
        try
        {
            using var con = _db.CreateConnection();
            var row = con.QueryFirstOrDefault<(string? Code, string? Name, string? Symbol, byte? Decimals, string? Position, string? Major, string? Minor)>(@"
                IF OBJECT_ID(N'dbo.vw_CompanyCurrency', N'V') IS NULL SELECT CAST(NULL AS CHAR(3)), CAST(NULL AS NVARCHAR(100)), CAST(NULL AS NVARCHAR(10)), CAST(NULL AS TINYINT), CAST(NULL AS CHAR(1)), CAST(NULL AS NVARCHAR(30)), CAST(NULL AS NVARCHAR(30))
                ELSE IF @branch > 0 AND OBJECT_ID(N'dbo.vw_BranchCurrency', N'V') IS NOT NULL
                     AND EXISTS (SELECT 1 FROM dbo.vw_BranchCurrency WHERE BranchId = @branch AND CurrencyCode IS NOT NULL)
                    SELECT TOP 1 CurrencyCode, CurrencyName, Symbol, DecimalPlaces, SymbolPosition, MajorUnitName, MinorUnitName
                    FROM dbo.vw_BranchCurrency WHERE BranchId = @branch
                ELSE SELECT TOP 1 CurrencyCode, CurrencyName, Symbol, DecimalPlaces, SymbolPosition, MajorUnitName, MinorUnitName
                     FROM dbo.vw_CompanyCurrency
                     WHERE CurrencyCode IS NOT NULL AND (@id = 0 OR CompanyId = @id)
                     ORDER BY CompanyId", new { id = companyId, branch = branchId });
            if (string.IsNullOrWhiteSpace(row.Code) || string.IsNullOrWhiteSpace(row.Symbol)) return CurrencyInfo.Inr;
            var code = row.Code.Trim();
            return new CurrencyInfo(code, row.Name ?? code, row.Symbol, row.Decimals ?? 2, CultureFor(code), row.Position == "A", row.Major, row.Minor);
        }
        catch
        {
            return CurrencyInfo.Inr;   // showing amounts must never fail a page
        }
    }

    /// <summary>Number grouping for the currency: Indian (12,34,567.00) for the rupee area, else international.</summary>
    private static string CultureFor(string code) => code switch
    {
        "INR" or "NPR" or "BTN" => "en-IN",
        _ => "en-US"
    };
}
