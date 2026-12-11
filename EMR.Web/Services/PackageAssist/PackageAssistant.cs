using Dapper;
using Microsoft.Data.SqlClient;
using Microsoft.ML;
using Microsoft.ML.Data;
using Microsoft.ML.Transforms.Text;

namespace EMR.Web.Services.PackageAssist;

/// <summary>
/// AI Assist on the Hospital Package page: answers questions about filling a package (limits, exclusions, extra days ...)
/// offline with ML.NET. Each knowledge-base entry has several ways of asking; questions and entries are turned into
/// TF-IDF word + character n-gram vectors (FeaturizeText) and the closest entry by cosine similarity answers.
/// Learns from use (SQLScripts/2634): topics and phrasings live in AiAssistEntry / AiAssistPhrase (the built-in ones
/// are seeded on first start); every question goes to AiAssistLog; "helpful" adds the question as a LEARNED phrasing of
/// the topic it matched, "not this - it was X" adds it to topic X; the model is re-fitted at once.
/// </summary>
public interface IPackageAssistant
{
    PackageAssistAnswer Ask(string question, int? companyId = null, int? userId = null);
    bool Feedback(long logId, bool helpful, int? correctEntryId, int? userId);
    IReadOnlyList<(int Id, string Title)> Topics();
    (int Topics, int Seed, int Learned, int Asked) Stats();
}

public sealed record PackageAssistAnswer(string? Title, string Answer, string? Field, double Score, IReadOnlyList<string> Suggestions, long LogId = 0, int EntryId = 0);

public sealed class PackageAssistant : IPackageAssistant
{
    private sealed record Entry(string Title, string[] Asks, string Answer, string? Field);
    private sealed record Topic(int Id, string Title, string Answer, string? Field, List<string> Phrases);
    private const string Module = "PACKAGE";
    private sealed class Doc { public string Text { get; set; } = ""; }
    private sealed class Vec { [VectorType] public float[] Features { get; set; } = []; }

    private static readonly Entry[] Kb =
    [
        new("Package code and name", ["what is package code", "how to name a package", "package name format", "code naming"],
            "Give a short unique code (e.g. PKG-SURG-02) and a name patients and insurers recognise, with the stay: \"Laparoscopic Appendicectomy Package (2 Days)\".", "formPackageCode"),
        new("Package type", ["what is package type", "category of package", "type surgery maternity"],
            "The type groups packages in lists and reports: Surgery, Maternity, Cataract, Cardiac, Wellness... Pick one or type a new one.", "formPackageTypeSelect"),
        new("Validity", ["valid from valid to", "when does package expire", "validity dates", "package expired cannot apply"],
            "A package can be chosen only for admissions dated inside Valid From - Valid To. Leave Valid To empty for no end date; revise rates by copying the package with new dates.", "formValidFrom"),
        new("Package amount", ["total package amount", "how is package price calculated", "package total", "price of package"],
            "The package amount is what a cash patient pays for everything included. It is usually the sum of the detail lines below; it can be lower (a package discount). Insurer / corporate agreed rates override it.", "formTotalPackageAmount"),
        new("Detail lines", ["what are detail lines", "how to add items to package", "head type", "billing frequency per day once", "what to put in details"],
            "List what the package includes, one line per item: head (Bed, Doctor fee, OT, Consumables, Pharmacy, Hospital services...), quantity and unit rate. A head listed here is covered: its charges are billed at 0 during the stay. Bed quantity = days included when no length of stay is set.", "detailsTable"),
        new("Pharmacy head", ["are medicines included", "pharmacy in package", "medicine cover", "drugs included"],
            "Add a Pharmacy / Medicines detail line to cover medicines, and usually set a Pharmacy limit in section 3 so expensive drugs above it are billed.", "detailsTable"),
        new("Price by room category", ["room category price", "private room different price", "price per room type", "deluxe room package rate", "semi private price"],
            "Set a package price for each room category; a cash patient pays the price of the room category of their bed. Leave a category empty to use the package amount. Insurer agreed rates still come first.", "rp-amt"),
        new("Length of stay", ["length of stay", "how many days included", "ward days included", "icu days included", "included days"],
            "Ward days and ICU days included in the package. Those days are billed at 0; days beyond them are extra days. Empty ward days = the Bed line's quantity.", "rIncWard"),
        new("Extra days", ["extra day rate", "patient stays longer", "beyond package days", "stay extended", "additional day charge"],
            "Days beyond the included stay are billed at the extra ward-day / ICU-day rate, one \"Extra day\" line per day. Without a rate they are billed at the room's tariff.", "rExWard"),
        new("Limits per head", ["what are limits", "cap on pharmacy", "consumable limit", "above package limit", "how do caps work", "limit exceeded", "maximum included amount"],
            "A limit is how much of a head the package includes, e.g. Pharmacy up to 3,000. Charges of that head above the limit are billed as an \"Above package limit\" line. Leave empty for no limit.", "cap-amt"),
        new("Inclusions and exclusions", ["inclusions exclusions", "what is excluded", "exceptions", "what is not covered", "how to write exclusions", "excluded items"],
            "Write one item per line. Inclusions say what the patient gets (surgery, OT, 2 days stay...); exclusions say what is charged extra (implants, blood, ICU, conversion to open surgery...). They appear on the package view and help avoid billing disputes.", "rInc"),
        new("Who it applies to", ["age limit", "gender only female", "who can take package", "payer type", "maternity male patient", "eligibility", "insurance only package"],
            "Age from / to, gender and payer types restrict who the package can be applied to. Admission refuses a package that does not fit, e.g. a maternity package (Female) for a male patient. Empty = everyone.", "rAgeFrom"),
        new("Complication rules", ["complication", "itemised billing", "item by item", "icu upgrade", "switch off package", "convert to itemised", "patient complicated", "patient moved to icu", "icu after surgery", "patient went to icu", "complication after surgery", "surgery complicated"],
            "Tick \"any ICU day\" or set a number of extra days: when it happens, the package is dropped and every charge is billed at its rate. Billing can also do it by hand on the admission's Package tab with a reason.", "rItemIcu"),
        new("GST per head", ["gst on package", "tax on package", "is package taxable", "gst percent head", "sac gst package", "charge gst", "gst", "tax", "do we charge gst on package", "gst applicable"],
            "Most healthcare packages are exempt: leave GST empty. For taxable (e.g. cosmetic) packages give each head its GST %; the package line gets the weighted GST. Nothing is charged if the branch has IPD GST switched off.", "gst-pct"),
        new("Pre / post-operative cover", ["pre operative tests", "follow up visits", "post discharge", "pre admission cover", "tests before surgery covered"],
            "Days before admission and after discharge in which lab tests, radiology or consultations are part of the package. LAB billing shows a \"package cover\" badge for such patients.", "rPre"),
        new("Copy a package", ["copy package", "duplicate", "new rates next year", "clone package"],
            "Use Copy on the package list: everything including the rules is copied with a new code, so you can change rates or dates without touching the original.", null),
    ];

    private readonly MLContext _ml = new(seed: 1);
    private readonly string _cs;
    private readonly object _gate = new();
    private ITransformer _model = null!;
    private List<Topic> _topics = [];
    private List<(int Topic, float[] V)> _vectors = [];

    public PackageAssistant(IConfiguration configuration)
    {
        _cs = configuration.GetConnectionString("DefaultConnection") ?? throw new InvalidOperationException("DefaultConnection not configured.");
        try { Seed(); Retrain(); }
        catch (SqlException) { RetrainFrom(Kb.Select((e, i) => new Topic(-(i + 1), e.Title, e.Answer, e.Field, e.Asks.ToList())).ToList()); }   // tables not created yet: built-in topics only
    }

    private static string Key(string title) => new string(title.ToUpperInvariant().Select(ch => char.IsLetterOrDigit(ch) ? ch : '_').ToArray()).Trim('_');

    /// <summary>Adds missing built-in topics / phrasings; never overwrites answers edited in the database.</summary>
    private void Seed()
    {
        using var con = new SqlConnection(_cs);
        foreach (var e in Kb)
        {
            var id = con.ExecuteScalar<int?>("SELECT EntryId FROM dbo.AiAssistEntry WHERE Module = @Module AND EntryKey = @k", new { Module, k = Key(e.Title) })
                     ?? con.ExecuteScalar<int>("INSERT dbo.AiAssistEntry (Module, EntryKey, Title, Answer, Field) OUTPUT INSERTED.EntryId VALUES (@Module, @k, @t, @a, @f)",
                            new { Module, k = Key(e.Title), t = e.Title, a = e.Answer, f = e.Field });
            foreach (var p in e.Asks)
                con.Execute("IF NOT EXISTS (SELECT 1 FROM dbo.AiAssistPhrase WHERE EntryId = @id AND PhraseText = @p) INSERT dbo.AiAssistPhrase (EntryId, PhraseText, Source) VALUES (@id, @p, 'SEED')", new { id, p });
        }
    }

    private void Retrain()
    {
        using var con = new SqlConnection(_cs);
        var rows = con.Query<(int Id, string Title, string Answer, string? Field)>("SELECT EntryId, Title, Answer, Field FROM dbo.AiAssistEntry WHERE Module = @Module AND IsActive = 1", new { Module }).ToList();
        var ph = con.Query<(int Id, string Text)>("SELECT p.EntryId, p.PhraseText FROM dbo.AiAssistPhrase p JOIN dbo.AiAssistEntry e ON e.EntryId = p.EntryId WHERE e.Module = @Module", new { Module })
                    .ToLookup(x => x.Id, x => x.Text);
        RetrainFrom(rows.Select(r => new Topic(r.Id, r.Title, r.Answer, r.Field, ph[r.Id].ToList())).ToList());
    }

    private void RetrainFrom(List<Topic> topics)
    {
        var docs = topics.SelectMany(t => t.Phrases.Append(t.Title).Append(t.Answer)).Select(x => new Doc { Text = x }).ToList();
        var opts = new TextFeaturizingEstimator.Options
        {
            CaseMode = TextNormalizingEstimator.CaseMode.Lower,
            KeepDiacritics = false, KeepPunctuations = false, KeepNumbers = true,
            StopWordsRemoverOptions = new StopWordsRemovingEstimator.Options { Language = TextFeaturizingEstimator.Language.English },
            WordFeatureExtractor = new WordBagEstimator.Options { NgramLength = 2, UseAllLengths = true, Weighting = NgramExtractingEstimator.WeightingCriteria.TfIdf },
            CharFeatureExtractor = new WordBagEstimator.Options { NgramLength = 4, UseAllLengths = false, Weighting = NgramExtractingEstimator.WeightingCriteria.TfIdf },
            Norm = TextFeaturizingEstimator.NormFunction.L2
        };
        lock (_gate)
        {
            _model = _ml.Transforms.Text.FeaturizeText("Features", opts, nameof(Doc.Text)).Fit(_ml.Data.LoadFromEnumerable(docs));
            _topics = topics;
            _vectors = [];
            for (var i = 0; i < topics.Count; i++)
                foreach (var t in topics[i].Phrases.Append(topics[i].Title))
                    _vectors.Add((i, Embed(t)));
        }
    }

    private float[] Embed(string text)
    {
        var dv = _model.Transform(_ml.Data.LoadFromEnumerable([new Doc { Text = text }]));
        return _ml.Data.CreateEnumerable<Vec>(dv, reuseRowObject: false).First().Features;
    }

    private static double Cos(float[] a, float[] b)
    {
        double d = 0, na = 0, nb = 0;
        for (var i = 0; i < a.Length; i++) { d += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i]; }
        return na == 0 || nb == 0 ? 0 : d / Math.Sqrt(na * nb);
    }

    public PackageAssistAnswer Ask(string question, int? companyId = null, int? userId = null)
    {
        question = (question ?? "").Trim();
        if (question.Length > 300) question = question[..300];
        if (question.Length < 2) return new(null, "Ask about any field, e.g. \"how do limits work?\"", null, 0, _topics.Take(5).Select(e => e.Title).ToList());
        PackageAssistAnswer result;
        lock (_gate)   // transforms are not thread-safe; the model may be re-fitted
        {
            var q = Embed(question);
            var ranked = _vectors.GroupBy(v => v.Topic).Select(g => (T: _topics[g.Key], Score: g.Max(v => Cos(q, v.V)))).OrderByDescending(x => x.Score).ToList();
            var best = ranked[0];
            result = best.Score < 0.12
                ? new(null, "I am not sure. Try one of these topics, or rephrase with the field name.", null, best.Score, ranked.Take(4).Select(x => x.T.Title).ToList())
                : new(best.T.Title, best.T.Answer, best.T.Field, Math.Round(best.Score, 2), ranked.Skip(1).Take(3).Select(x => x.T.Title).ToList(), 0, best.T.Id);
        }
        try
        {
            using var con = new SqlConnection(_cs);
            var logId = con.ExecuteScalar<long>(@"INSERT dbo.AiAssistLog (Module, Question, MatchedEntryId, Score, CompanyId, UserId) OUTPUT INSERTED.LogId
                                                 VALUES (@Module, @question, @e, @s, @companyId, @userId)",
                new { Module, question, e = result.EntryId > 0 ? result.EntryId : (int?)null, s = (decimal)Math.Min(1, result.Score), companyId, userId });
            result = result with { LogId = logId };
        }
        catch (SqlException) { /* learning tables missing: answer without learning */ }
        return result;
    }

    /// <summary>Feedback on an answer: helpful = the question becomes a phrasing of the matched topic; otherwise of the
    /// topic the user picked (correctEntryId). The model is re-fitted when it learned something.</summary>
    public bool Feedback(long logId, bool helpful, int? correctEntryId, int? userId)
    {
        using var con = new SqlConnection(_cs);
        var log = con.QueryFirstOrDefault<(string Question, int? Matched, bool? Helpful)>("SELECT Question, MatchedEntryId, Helpful FROM dbo.AiAssistLog WHERE LogId = @logId AND Module = @Module", new { logId, Module });
        if (log.Question is null || log.Helpful is not null) return false;   // unknown, or feedback already given
        int? teach = helpful ? log.Matched : correctEntryId is > 0 && _topics.Any(t => t.Id == correctEntryId) ? correctEntryId : null;
        con.Execute("UPDATE dbo.AiAssistLog SET Helpful = @helpful, CorrectEntryId = @c WHERE LogId = @logId", new { logId, helpful, c = helpful ? null : correctEntryId });
        if (teach is null || log.Question.Length < 3) return true;
        var added = con.Execute(@"IF NOT EXISTS (SELECT 1 FROM dbo.AiAssistPhrase WHERE EntryId = @teach AND PhraseText = @q)
                                  INSERT dbo.AiAssistPhrase (EntryId, PhraseText, Source, CreatedBy) VALUES (@teach, @q, 'LEARNED', @userId)",
            new { teach, q = log.Question, userId });
        if (added > 0) Retrain();
        return true;
    }

    public IReadOnlyList<(int Id, string Title)> Topics()
    {
        lock (_gate) return _topics.Where(t => t.Id > 0).Select(t => (t.Id, t.Title)).ToList();
    }

    public (int Topics, int Seed, int Learned, int Asked) Stats()
    {
        using var con = new SqlConnection(_cs);
        return con.QueryFirst<(int, int, int, int)>(@"SELECT (SELECT COUNT(*) FROM dbo.AiAssistEntry WHERE Module = @Module AND IsActive = 1),
            (SELECT COUNT(*) FROM dbo.AiAssistPhrase p JOIN dbo.AiAssistEntry e ON e.EntryId = p.EntryId WHERE e.Module = @Module AND p.Source = 'SEED'),
            (SELECT COUNT(*) FROM dbo.AiAssistPhrase p JOIN dbo.AiAssistEntry e ON e.EntryId = p.EntryId WHERE e.Module = @Module AND p.Source = 'LEARNED'),
            (SELECT COUNT(*) FROM dbo.AiAssistLog WHERE Module = @Module)", new { Module });
    }
}
