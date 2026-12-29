using System.Diagnostics;
using Microsoft.ML;
using Microsoft.ML.Data;

namespace EMR.Api.Services.DoctorAi;

/// <summary>One past consultation the Lite model learns from: what was written, and what the doctor did.</summary>
public sealed record LiteVisit(string Text, List<string> Diagnoses, List<string> Tests, List<LiteKnowledge.Med> Medicines);

/// <summary>What the Lite model suggests, before it is matched to the masters.</summary>
public sealed record LiteAnswer(List<LiteDiagnosis> Diagnoses, List<(string Name, string Reason)> Tests, List<LiteKnowledge.Med> Medicines, List<string> Cautions);
public sealed record LiteDiagnosis(string Name, string Likelihood, string Reason, double P);

/// <summary>
/// The Lite AI model (DOCTOR_AI_VOICE_PLAN.md §12): an ML.NET classifier (SDCA maximum entropy) from the symptoms in the
/// note to the condition. It learns from <see cref="LiteKnowledge"/> and from this hospital's saved consultations, in
/// memory, in about a second; an answer takes a few milliseconds. No AI server, no model file, no internet.
/// </summary>
public sealed class LiteModel
{
    public const string Label = "Lite AI (ML.NET)";
    private const int KnowledgeSamples = 70, MinHospitalVisits = 5;

    private sealed class Row { public string Label { get; set; } = ""; public float[] Features { get; set; } = []; }
    private sealed class Prediction { [ColumnName("Score")] public float[] Score { get; set; } = []; }

    private readonly PredictionEngine<Row, Prediction> engine;
    private readonly Lock gate = new();                       // a PredictionEngine is not thread safe
    private readonly string[] labels;
    private readonly Dictionary<string, int> slots;           // feature (symptom, or a word this hospital often writes) to column
    private readonly Dictionary<string, LiteKnowledge.Condition> conditions;
    private readonly HashSet<string> learned;                 // conditions known only from this hospital's visits

    public int HospitalVisits { get; }
    public long TrainMs { get; }

    private LiteModel(PredictionEngine<Row, Prediction> engine, string[] labels, Dictionary<string, int> slots,
        Dictionary<string, LiteKnowledge.Condition> conditions, HashSet<string> learned, int visits, long ms)
    {
        this.engine = engine; this.labels = labels; this.slots = slots; this.conditions = conditions; this.learned = learned;
        HospitalVisits = visits; TrainMs = ms;
    }

    private static string Key(string s) => new(s.ToLowerInvariant().Where(char.IsLetterOrDigit).ToArray());

    /// <summary>The built-in condition a written diagnosis means ("Viral fever", "acute gastroenteritis"), or null.</summary>
    private static LiteKnowledge.Condition? Known(string diagnosis)
    {
        var k = Key(diagnosis);
        if (k.Length < 4) return null;
        return LiteKnowledge.Conditions.FirstOrDefault(c => Key(c.Name) == k)
            ?? LiteKnowledge.Conditions.FirstOrDefault(c => c.Name.Split('/', '(').Select(Key).Any(p => p.Length >= 4 && p == k));
    }

    public static LiteModel Train(IReadOnlyList<LiteVisit> visits, Func<string, IEnumerable<string>> words)
    {
        var sw = Stopwatch.StartNew();
        var conditions = LiteKnowledge.Conditions.ToDictionary(c => c.Name, StringComparer.OrdinalIgnoreCase);
        var slots = new Dictionary<string, int>();
        foreach (var s in LiteKnowledge.Symptoms) slots[s.Key] = slots.Count;

        // the hospital's own diagnoses: a known condition, or a new one once it was made often enough
        var seen = visits.SelectMany(v => v.Diagnoses.Distinct(StringComparer.OrdinalIgnoreCase).Select(d => (Visit: v, Name: Known(d)?.Name ?? d.Trim())))
            .GroupBy(x => x.Name, StringComparer.OrdinalIgnoreCase).Where(g => g.Count() >= MinHospitalVisits).ToList();
        var learned = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var g in seen)
        {
            var n = g.Count();
            // what these visits usually got: in at least 40 % of them
            var tests = g.SelectMany(x => x.Visit.Tests.Distinct(StringComparer.OrdinalIgnoreCase)).GroupBy(t => t, StringComparer.OrdinalIgnoreCase)
                .Where(t => t.Count() >= Math.Max(2, n * 0.4)).OrderByDescending(t => t.Count()).Select(t => t.Key).Take(4).ToArray();
            var meds = g.SelectMany(x => x.Visit.Medicines.DistinctBy(m => m.Name.ToLowerInvariant())).GroupBy(m => m.Name, StringComparer.OrdinalIgnoreCase)
                .Where(m => m.Count() >= Math.Max(2, n * 0.4)).OrderByDescending(m => m.Count())
                .Select(m => m.GroupBy(x => (x.Dose, x.Frequency, x.Timing)).OrderByDescending(x => x.Count()).First().First()
                    with { Reason = $"Usual here: in {m.Count()} of {n} such visits" }).Take(4).ToArray();
            if (conditions.TryGetValue(g.Key, out var known))
                conditions[g.Key] = known with { Tests = tests.Concat(known.Tests).Distinct(StringComparer.OrdinalIgnoreCase).Take(4).ToArray(), Medicines = meds.Length > 0 ? meds : known.Medicines };
            else { conditions[g.Key] = new LiteKnowledge.Condition(g.Key, new(), tests, meds); learned.Add(g.Key); }
        }

        // words these visits often use that are no known symptom (a speciality's own terms)
        foreach (var w in seen.SelectMany(g => g).Select(x => x.Visit).Distinct().SelectMany(v => words(v.Text).Distinct())
                     .GroupBy(w => w).Where(g => g.Count() >= MinHospitalVisits && LiteKnowledge.Read(g.Key).Count == 0)
                     .OrderByDescending(g => g.Count()).Take(300).Select(g => "w:" + g.Key)) slots.TryAdd(w, slots.Count);

        var rows = new List<Row>();
        void Add(string label, IEnumerable<string> features)
        {
            var x = new float[slots.Count];
            var any = false;
            foreach (var f in features) if (slots.TryGetValue(f, out var i)) { x[i] = 1; any = true; }
            if (any) rows.Add(new Row { Label = label, Features = x });
        }
        var random = new Random(7);                           // the same data gives the same model
        foreach (var c in LiteKnowledge.Conditions)
        {
            var top = c.Signs.MaxBy(s => s.Value).Key;
            for (var i = 0; i < KnowledgeSamples; i++) Add(c.Name, c.Signs.Where(s => random.NextDouble() < s.Value).Select(s => s.Key));
            // notes are often one or two words: the leading symptom alone, and with each other sign
            for (var i = 0; i < 6; i++) Add(c.Name, [top]);
            foreach (var s in c.Signs) if (s.Value >= .3) Add(c.Name, [top, s.Key]);
        }
        foreach (var g in seen)
            foreach (var (visit, _) in g.Take(400)) Add(g.Key, LiteKnowledge.Read(visit.Text).Concat(words(visit.Text).Select(w => "w:" + w)));

        var ml = new MLContext(seed: 7);
        var schema = SchemaDefinition.Create(typeof(Row));
        schema["Features"].ColumnType = new VectorDataViewType(NumberDataViewType.Single, slots.Count);
        var data = ml.Data.LoadFromEnumerable(rows, schema);
        var model = ml.Transforms.Conversion.MapValueToKey("Label")
            .Append(ml.MulticlassClassification.Trainers.SdcaMaximumEntropy("Label", "Features", l2Regularization: 0.0005f, maximumNumberOfIterations: 60))
            .Fit(data);
        VBuffer<ReadOnlyMemory<char>> names = default;
        model.GetOutputSchema(data.Schema)["Score"].Annotations.GetValue("SlotNames", ref names);
        var engine = ml.Model.CreatePredictionEngine<Row, Prediction>(model, inputSchemaDefinition: schema);
        return new LiteModel(engine, names.DenseValues().Select(n => n.ToString()).ToArray(), slots, conditions, learned,
            seen.SelectMany(g => g).Select(x => x.Visit).Distinct().Count(), sw.ElapsedMilliseconds);
    }

    /// <summary>Null when no symptom is recognised. <paramref name="age"/> null = not recorded.</summary>
    public LiteAnswer? Suggest(string text, HashSet<string> extraSigns, int? age, string? sex, bool pregnant, IEnumerable<string> words, IReadOnlyList<string>? timings)
    {
        var signs = LiteKnowledge.Read(text);
        signs.UnionWith(extraSigns);
        var features = signs.Concat(words.Select(w => "w:" + w)).Where(slots.ContainsKey).ToList();
        if (features.All(f => f == "long")) return null;
        var x = new float[slots.Count];
        foreach (var f in features) x[slots[f]] = 1;
        float[] score;
        lock (gate) score = engine.Predict(new Row { Features = x }).Score;

        var possible = score.Select((p, i) => (Condition: conditions[labels[i]], P: (double)p))
            .Where(r => (r.Condition.Sex == null || sex == null || r.Condition.Sex == sex) && (age == null || age >= r.Condition.MinAge && age <= r.Condition.MaxAge)
                        && (learned.Contains(r.Condition.Name) || r.Condition.Signs.Keys.Any(k => k != "long" && signs.Contains(k)))).ToList();
        var total = possible.Sum(r => r.P);
        if (total <= 0) return null;
        var ranked = possible.Select(r => (r.Condition, P: r.P / total)).OrderByDescending(r => r.P).ToList();
        var best = ranked.Where((r, i) => i == 0 || r.P >= 0.10).Take(3).ToList();

        var real = signs.Count(s => s != "long");
        List<LiteDiagnosis> dx = best.Select(r =>
        {
            var fits = r.Condition.Signs.Where(s => s.Key != "long" && signs.Contains(s.Key)).OrderByDescending(s => s.Value).Select(s => LiteKnowledge.ByKey[s.Key].Label).Take(4).ToList();
            var likelihood = r.P >= 0.55 && real >= 2 ? "high" : r.P >= 0.25 ? "medium" : "low";      // one symptom alone is never "high"
            return new LiteDiagnosis(r.Condition.Name, likelihood, fits.Count > 0 ? "Fits: " + string.Join(", ", fits) : "From similar visits here", r.P);
        }).ToList();

        // tests: of the likely conditions, the first one's first
        var tests = best.SelectMany((r, i) => r.Condition.Tests.Take(i == 0 ? 4 : 2).Select(t => (Name: t, Reason: "For " + r.Condition.Name)))
            .DistinctBy(t => t.Name.ToLowerInvariant()).Take(4).ToList();

        var cautions = LiteKnowledge.RedFlags(signs, age);
        List<LiteKnowledge.Med> meds = [];
        if (age is null or < 12) { if (best[0].Condition.Medicines.Length > 0) cautions.Add(age == null ? "Age not recorded: no medicine is suggested." : "Child: medicines are not suggested - the dose goes by weight."); }
        else if (pregnant) cautions.Add("Pregnancy: no medicine is suggested.");
        else
            meds = best[0].Condition.Medicines
                .Where(m => !(m.Name.StartsWith("Paracetamol", StringComparison.OrdinalIgnoreCase) && signs.Contains("jaundice")))
                .Where(m => !(m.Name.StartsWith("Ondansetron", StringComparison.OrdinalIgnoreCase) && !signs.Contains("vomiting") && !signs.Contains("nausea")))
                .Select(m => m with { Timing = m.Timing != null && timings?.Contains(m.Timing, StringComparer.OrdinalIgnoreCase) == true ? m.Timing : null }).ToList();
        return new LiteAnswer(dx, tests, meds, cautions);
    }
}
