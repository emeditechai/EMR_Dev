using System.Data;
using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Dapper;
using EMR.Api.Data;
using Microsoft.Extensions.Caching.Memory;

namespace EMR.Api.Services.DoctorAi;

public interface IDoctorAiService
{
    Task<DoctorAiContext?> ContextAsync(DoctorAiCaller c, int opdServiceId, int doctorId);
    Task<DoctorAiHabits> HabitsAsync(DoctorAiCaller c, DoctorAiVisit visit);
    /// <param name="onPartial">Called once with the diagnoses as soon as the model has written them (before tests and
    /// medicines), so the popup can show them early on slow servers.</param>
    Task<DoctorAiSuggestion> SuggestAsync(DoctorAiCaller c, DoctorAiVisit visit, CancellationToken ct, Action<DoctorAiSuggestion>? onPartial = null);
    Task<long> ActionAsync(DoctorAiCaller c, DoctorAiActionRequest a);
    /// <summary>Has the AI server load the model and read the fixed instructions in the background (when the popup opens).</summary>
    Task WarmAsync(DoctorAiCaller c, string engine, CancellationToken ct);
    /// <summary>The branch's AI engine (Hospital Settings > OPD): FULL or LITE.</summary>
    Task<string> EngineAsync(DoctorAiCaller c);
    /// <summary>One phrase to text with the Lite voice engine.</summary>
    Task<SpeechResult> LiteTranscribeAsync(DoctorAiCaller c, byte[] wav, string? language, CancellationToken ct);
    /// <summary>Hospital Settings: trains the Lite model and answers a sample visit.</summary>
    Task<LlmResult> LiteTestAsync(DoctorAiCaller c);
}

/// <summary>
/// The Doctor AI assistant of the OPD consultation popup (DOCTOR_AI_VOICE_PLAN.md §3): the doctor's own habits learned
/// from their saved consultations, and suggestions from the local language model, matched to the EMR Investigation /
/// Medication masters so one click adds them. Suggestions only: the doctor decides, every answer is logged
/// (SQLScripts/2714).
/// </summary>
public sealed partial class DoctorAiService(IDbConnectionFactory db, AiServerClient ai, AiModelStore store, IMemoryCache cache, LiteSpeechService liteSpeech,
    ILogger<DoctorAiService> log) : IDoctorAiService
{
    // ── context ─────────────────────────────────────────────────────────────────────────────────────────────────
    public async Task<DoctorAiContext?> ContextAsync(DoctorAiCaller c, int opdServiceId, int doctorId)
    {
        using var con = db.CreateConnection();
        var row = await con.QueryFirstOrDefaultAsync<DoctorAiContext>("dbo.usp_Api_DoctorAi_Context",
            new { c.CompanyId, c.BranchId, OpdServiceId = opdServiceId, DoctorId = doctorId }, commandType: CommandType.StoredProcedure);
        if (row == null) return null;
        row.AllergyTerms = AllergyTerms(row.KnownAllergies);
        if (row.Engine == Lite)
        {
            row.VoiceLanguages = liteSpeech.Languages();
            row.VoiceReady = row.VoiceLanguages.Count > 0;
            row.VoiceModel = row.VoiceReady ? "Lite voice" : null;
            row.AssistantReady = true;                        // ML.NET: nothing to install
            row.AssistantModel = LiteModel.Label;
            return row;
        }
        row.VoiceLanguages = ["en", "hi", "bn"];
        var speech = store.Active(AiModelStore.Speech);
        var model = store.Active(AiModelStore.Llm);
        row.VoiceReady = speech != null;
        row.VoiceModel = speech?.Label;
        row.AssistantReady = model != null;
        row.AssistantModel = model?.Label;
        return row;
    }

    // ── Lite engine (§12): ML.NET in this process ────────────────────────────────────────────────────────────────
    private const string Lite = "LITE";

    public async Task<string> EngineAsync(DoctorAiCaller c)
    {
        using var con = db.CreateConnection();
        return await con.ExecuteScalarAsync<string>("dbo.usp_Api_DoctorAi_Engine", new { c.BranchId }, commandType: CommandType.StoredProcedure) ?? "FULL";
    }

    public async Task<SpeechResult> LiteTranscribeAsync(DoctorAiCaller c, byte[] wav, string? language, CancellationToken ct)
    {
        var words = (await cache.GetOrCreateAsync($"doctorai:litewords:{c.CompanyId}", async e =>
        {
            e.AbsoluteExpirationRelativeToNow = TimeSpan.FromHours(1);
            using var con = db.CreateConnection();
            return new LiteWords((await con.QueryAsync<string>("dbo.usp_Api_DoctorAi_MedicineWords", new { c.CompanyId }, commandType: CommandType.StoredProcedure)).AsList());
        }))!;
        return await liteSpeech.TranscribeAsync(wav, language, words, ct);
    }

    // one model per company, trained once and again every 12 hours (new consultations); others wait for the first training
    private static readonly System.Collections.Concurrent.ConcurrentDictionary<int, (DateTime At, Lazy<Task<LiteModel>> Model)> LiteModels = new();

    private async Task<LiteModel> LiteModelAsync(int companyId)
    {
        var entry = LiteModels.AddOrUpdate(companyId, _ => (DateTime.UtcNow, Fresh()),
            (_, old) => DateTime.UtcNow - old.At > TimeSpan.FromHours(12) ? (DateTime.UtcNow, Fresh()) : old);
        try { return await entry.Model.Value; }
        catch { LiteModels.TryRemove(new(companyId, entry)); throw; }      // the next request tries again

        Lazy<Task<LiteModel>> Fresh() => new(async () =>
        {
            using var con = db.CreateConnection();
            var rows = await con.QueryAsync<(int, int, string, string, string?, string?, string?)>("dbo.usp_Api_DoctorAi_DoctorHistory",
                new { CompanyId = companyId, DoctorId = (int?)null, Top = 4000 }, commandType: CommandType.StoredProcedure, commandTimeout: 90);
            var visits = Visits(rows).Where(v => v.Diagnoses.Count > 0 && v.Text.Length > 0)
                .Select(v => new LiteVisit(v.Text.ToString(), v.Diagnoses, v.Tests.Select(t => t.Name).ToList(),
                    v.Medicines.Select(m => new LiteKnowledge.Med(m.Name, m.Dose ?? "", m.Freq ?? "", "", m.Proc, "")).ToList())).ToList();
            var model = await Task.Run(() => LiteModel.Train(visits, Words));
            log.LogInformation("Doctor AI Lite: model trained in {Ms} ms ({Visits} hospital visits)", model.TrainMs, model.HospitalVisits);
            return model;
        });
    }

    public async Task<LlmResult> LiteTestAsync(DoctorAiCaller c)
    {
        var fresh = !LiteModels.ContainsKey(c.CompanyId);
        var load = Stopwatch.StartNew();
        var model = await LiteModelAsync(c.CompanyId);
        var loadMs = fresh ? load.ElapsedMilliseconds : 0;
        var sw = Stopwatch.StartNew();
        var a = model.Suggest("burning micturition and frequency of urine for 3 days", [], 35, null, false, [], null);
        return new LlmResult($"Burning urination, 3 days: {a?.Diagnoses.FirstOrDefault()?.Name}. Learned from {model.HospitalVisits} visits here.", LiteModel.Label, sw.ElapsedMilliseconds, loadMs);
    }

    private static readonly Regex PregnantRegex = new(@"(?<!\b(not|no|non)[ -])\b(pregnan\w*|gravid\w*|lactating|breast ?feeding)\b", RegexOptions.IgnoreCase | RegexOptions.Compiled);

    // the same JSON the language model writes, so matching to the masters, allergies and the log are shared
    private async Task<string> LiteAnswerAsync(DoctorAiCaller c, DoctorAiContext ctx, DoctorAiVisit v)
    {
        var text = StripHtml(string.Join(". ", new[] { v.Complaint, v.History, v.Exam, v.Diagnosis }.Where(x => !string.IsNullOrWhiteSpace(x))));
        var signs = new HashSet<string>();
        double? Num(string? s) => Regex.Match(s ?? "", @"\d+(\.\d+)?") is { Success: true } m ? double.Parse(m.Value, System.Globalization.CultureInfo.InvariantCulture) : null;
        if (Num(v.Vitals?.Temp) is { } t && (t is >= 100.4 and < 115 || t is >= 38 and < 45)) signs.Add("fever");
        if (Regex.Match(v.Vitals?.Bp ?? "", @"(\d{2,3})\s*/\s*(\d{2,3})") is { Success: true } bp && (int.Parse(bp.Groups[1].Value) >= 140 || int.Parse(bp.Groups[2].Value) >= 90)) signs.Add("high_bp");
        if (Num(v.Vitals?.Glucose) is >= 200) signs.Add("high_sugar");
        var gender = Gender(ctx.Gender);
        var model = await LiteModelAsync(c.CompanyId);
        // under 2 years only the months are certain; both missing = not recorded
        var age = ctx.AgeYears ?? (ctx.AgeMonths is { } months ? months / 12 : (int?)null);
        var pregnant = gender != "male" && (PregnantRegex.IsMatch(text) || LiteKnowledge.Read(text).Contains("missed_period"));
        var a = model.Suggest(text, signs, age, gender switch { "male" => "M", "female" => "F", _ => null }, pregnant, Words(text), v.TimingOptions)
            ?? throw new AiUnavailableException("Lite AI found no symptom it knows in this visit. Write it in plain words, for example \"fever and dry cough for 3 days\".");
        return JsonSerializer.Serialize(new Raw(
            a.Diagnoses.Select(d => new RawDx(d.Name, d.Likelihood, d.Reason)).ToList(), a.Tests.Select(x => new RawTest(x.Name, x.Reason)).ToList(),
            a.Medicines.Select(m => new RawMed(m.Name, m.Dose, m.Frequency, m.Duration, m.Timing, m.Reason)).ToList(), a.Cautions));
    }

    // Drug families, so an allergy to the family name also flags its members (and the reverse).
    private static readonly Dictionary<string, string[]> DrugFamilies = new(StringComparer.OrdinalIgnoreCase)
    {
        ["penicillin"] = ["penicillin", "amoxicillin", "amoxycillin", "ampicillin", "amoxiclav", "clavulan", "cloxacillin", "piperacillin", "flucloxacillin"],
        ["cephalosporin"] = ["cephalexin", "cefalexin", "cefixime", "cefuroxime", "ceftriaxone", "cefpodoxime", "cefadroxil", "cefotaxime", "cefdinir"],
        ["sulfa"] = ["sulfa", "sulpha", "sulfamethoxazole", "cotrimoxazole", "co-trimoxazole", "sulfasalazine"],
        ["nsaid"] = ["nsaid", "ibuprofen", "diclofenac", "aceclofenac", "naproxen", "aspirin", "mefenamic", "ketorolac", "etoricoxib", "nimesulide", "piroxicam"],
        ["aspirin"] = ["aspirin", "acetylsalicylic"],
        ["macrolide"] = ["azithromycin", "clarithromycin", "erythromycin"],
        ["quinolone"] = ["ciprofloxacin", "levofloxacin", "ofloxacin", "norfloxacin", "moxifloxacin"],
        ["paracetamol"] = ["paracetamol", "acetaminophen"],
        ["opioid"] = ["tramadol", "codeine", "morphine", "tapentadol"],
    };
    private static readonly HashSet<string> NoAllergyWords = new(StringComparer.OrdinalIgnoreCase)
        { "no", "known", "allergy", "allergies", "allergic", "nil", "none", "nkda", "nka", "drug", "drugs", "food", "to", "and", "of", "not", "any" };

    public static List<string> AllergyTerms(string? allergies)
    {
        if (string.IsNullOrWhiteSpace(allergies) || NoneRegex().IsMatch(allergies)) return [];
        var terms = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var w in WordRegex().Matches(allergies.ToLowerInvariant()).Select(m => m.Value))
        {
            if (w.Length < 4 || NoAllergyWords.Contains(w)) continue;
            var stem = w.TrimEnd('s');
            terms.Add(stem);
            foreach (var (family, members) in DrugFamilies)
                if (stem.StartsWith(family, StringComparison.OrdinalIgnoreCase) || members.Any(m => m.Equals(stem, StringComparison.OrdinalIgnoreCase)))
                    foreach (var m in members.Append(family)) terms.Add(m);
        }
        return terms.ToList();
    }

    [GeneratedRegex(@"^\s*(no|nil|none|nkda|nka|no known( drug)? allerg(y|ies)|not known|na|n/a|-)\s*\.?\s*$", RegexOptions.IgnoreCase)]
    private static partial Regex NoneRegex();
    [GeneratedRegex(@"[a-z][a-z\-]+")]
    private static partial Regex WordRegex();

    private static bool Clashes(IEnumerable<string> allergyTerms, params string?[] names) =>
        allergyTerms.Any(t => names.Any(n => n != null && n.Contains(t, StringComparison.OrdinalIgnoreCase)));

    // ── habits: what this doctor usually does for visits like this one ──────────────────────────────────────────
    private sealed record PastItem(int? Id, string Name, string? Dose, string? Freq, string? Proc);
    private sealed class PastVisit
    {
        public HashSet<string> Words = new();
        public StringBuilder Text = new();                    // complaint and history as written
        public List<string> Diagnoses = new();
        public List<PastItem> Tests = new();
        public List<PastItem> Medicines = new();
    }

    private async Task<List<PastVisit>> HistoryAsync(int companyId, int doctorId)
    {
        return (await cache.GetOrCreateAsync($"doctorai:history:{companyId}:{doctorId}", async e =>
        {
            e.AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(20);
            using var con = db.CreateConnection();
            var rows = await con.QueryAsync<(int ConsultationId, int FieldId, string FieldName, string FieldType, string? AiRole, string? SectionName, string? Value)>(
                "dbo.usp_Api_DoctorAi_DoctorHistory", new { CompanyId = companyId, DoctorId = doctorId, Top = 800 },
                commandType: CommandType.StoredProcedure, commandTimeout: 60);
            return Visits(rows);
        }))!;
    }

    private static List<PastVisit> Visits(IEnumerable<(int ConsultationId, int FieldId, string FieldName, string FieldType, string? AiRole, string? SectionName, string? Value)> rows)
    {
            var visits = new Dictionary<int, PastVisit>();
            foreach (var r in rows)
            {
                if (string.IsNullOrWhiteSpace(r.Value)) continue;
                var v = visits.TryGetValue(r.ConsultationId, out var pv) ? pv : visits[r.ConsultationId] = new PastVisit();
                switch (EmrAiRoles.Resolve(r.AiRole, r.FieldName, r.FieldType, r.SectionName))
                {
                    case "COMPLAINT" or "HISTORY":
                        v.Words.UnionWith(Words(r.Value));
                        v.Text.Append(StripHtml(r.Value)).Append(". ");
                        break;
                    case "DIAGNOSIS":
                        v.Words.UnionWith(Words(r.Value));
                        v.Diagnoses.AddRange(SplitList(StripHtml(r.Value)).Where(d => d.Length is >= 3 and <= 80));
                        break;
                    case "INVESTIGATION":
                        v.Tests.AddRange(EMR.Common.EmrListValue.Split(r.Value).Select(ParseItem).OfType<PastItem>());
                        break;
                    case "MEDICATION":
                        v.Medicines.AddRange(EMR.Common.EmrListValue.Split(r.Value).Select(ParseItem).OfType<PastItem>());
                        break;
                }
            }
            return visits.Values.Where(v => v.Diagnoses.Count + v.Tests.Count + v.Medicines.Count > 0).ToList();
    }

    // "id|name" (tests) or "id|name|dose|frequency|procedure" (medicines), as DoctorDashboard.js saves them
    private static PastItem? ParseItem(string raw)
    {
        var p = raw.Split('|');
        if (p.Length < 2 || string.IsNullOrWhiteSpace(p[1])) return null;
        string? At(int i) => p.Length > i && !string.IsNullOrWhiteSpace(p[i]) ? p[i].Trim() : null;
        return new PastItem(int.TryParse(p[0], out var id) && id > 0 ? id : null, p[1].Trim(), At(2), At(3), At(4));
    }

    public async Task<DoctorAiHabits> HabitsAsync(DoctorAiCaller c, DoctorAiVisit visit)
    {
        var history = await HistoryAsync(c.CompanyId, visit.DoctorId);
        var result = new DoctorAiHabits { Visits = history.Count };
        if (history.Count == 0) return result;

        // how much each past visit is like this one: shared words, rarer words count more
        var now = Words(string.Join(' ', visit.Complaint, visit.History, visit.Diagnosis));
        var df = new Dictionary<string, int>();
        foreach (var w in history.SelectMany(v => v.Words)) df[w] = df.GetValueOrDefault(w) + 1;
        double Idf(string w) => Math.Log(1.0 + history.Count / (double)Math.Max(1, df.GetValueOrDefault(w)));
        var weighted = history.Select(v => (Visit: v, Score: now.Count == 0 ? 1.0 : now.Where(v.Words.Contains).Sum(Idf))).Where(x => x.Score > 0).ToList();
        if (now.Count > 0 && weighted.Count > 0)
        {
            result.Similar = weighted.Count;
            result.Basis = string.Join(", ", now.Where(w => df.ContainsKey(w)).OrderByDescending(w => df[w]).Take(3));
        }
        else weighted = history.Select(v => (Visit: v, Score: 1.0)).ToList();   // nothing written yet / nothing alike: overall usual

        var picked = new HashSet<string>(
            (visit.Tests ?? []).Concat(visit.Medicines ?? []).Select(p => p.Id?.ToString() ?? p.Name ?? ""), StringComparer.OrdinalIgnoreCase);
        var minCount = weighted.Count >= 6 ? 2 : 1;

        List<DoctorAiItem> Top(string kind, Func<PastVisit, IEnumerable<PastItem>> items, int take) => weighted
            .SelectMany(x => items(x.Visit).DistinctBy(i => i.Id?.ToString() ?? i.Name.ToLowerInvariant()).Select(i => (Item: i, x.Score)))
            .GroupBy(x => x.Item.Id?.ToString() ?? x.Item.Name.ToLowerInvariant())
            .Where(g => !picked.Contains(g.Key) && !picked.Contains(g.First().Item.Name) && g.Count() >= minCount)
            .OrderByDescending(g => g.Sum(x => x.Score)).ThenByDescending(g => g.Count())
            .Take(take)
            .Select(g =>
            {
                var first = g.First().Item;
                string? Usual(Func<PastItem, string?> f) => g.Select(x => f(x.Item)).Where(s => s != null)
                    .GroupBy(s => s!, StringComparer.OrdinalIgnoreCase).OrderByDescending(s => s.Count()).Select(s => s.Key).FirstOrDefault();
                return new DoctorAiItem
                {
                    Kind = kind, ItemId = first.Id, Name = first.Name, Count = g.Count(),
                    Dose = Usual(i => i.Dose), Frequency = Usual(i => i.Freq), Timing = Usual(i => i.Proc)
                };
            }).ToList();

        var written = Words(visit.Diagnosis ?? "");
        result.Diagnoses = weighted
            .SelectMany(x => x.Visit.Diagnoses.Distinct(StringComparer.OrdinalIgnoreCase).Select(d => (Name: d, x.Score)))
            .GroupBy(x => x.Name, StringComparer.OrdinalIgnoreCase)
            .Where(g => g.Count() >= minCount && !(written.Count > 0 && Words(g.Key).All(written.Contains)))
            .OrderByDescending(g => g.Sum(x => x.Score)).ThenByDescending(g => g.Count())
            .Take(4)
            .Select(g => new DoctorAiItem { Kind = "DIAGNOSIS", Name = g.First().Name, Count = g.Count() }).ToList();
        result.Tests = Top("TEST", v => v.Tests, 6);
        result.Medicines = Top("MEDICINE", v => v.Medicines, 5);
        return result;
    }

    // ── suggestions from the language model ─────────────────────────────────────────────────────────────────────
    private const string SystemPrompt = """
        You are a clinical decision-support assistant for a doctor in an outpatient clinic in India.
        You only suggest; the doctor examines the patient and decides. Use only the facts given and standard, current,
        evidence-based outpatient practice (Indian and WHO guidelines). Be conservative.
        - diagnoses: the most likely 1 to 3, most likely first.
        - tests: only tests that would change management, 0 to 4, common names (e.g. "CBC", "Urine routine", "Chest X-ray PA view").
        - medicines: 0 to 4 generic names with strength, one per drug (never the same drug twice under two names), dose
          suited to the age and weight, frequency as a pattern like "1-0-1", and duration. Avoid antibiotics unless clearly
          needed. Never suggest a medicine the patient is allergic to or one already prescribed.
        - cautions: red flags, referral needs, interactions or dose cautions; empty when none.
        Every reason: at most 10 words, and only from the facts given - never mention a finding that is not written.
        Reply only with the JSON, compact on one line.
        """;

    public async Task WarmAsync(DoctorAiCaller c, string engine, CancellationToken ct)
    {
        if (engine == Lite) await LiteModelAsync(c.CompanyId);
        else await ai.WarmAsync(SystemPrompt, ct);
    }

    public async Task<DoctorAiSuggestion> SuggestAsync(DoctorAiCaller c, DoctorAiVisit visit, CancellationToken ct, Action<DoctorAiSuggestion>? onPartial = null)
    {
        var context = await ContextAsync(c, visit.OpdServiceId, visit.DoctorId)
            ?? throw new AiUnavailableException("This visit was not found in the selected branch.");
        if (!context.Enabled)
            throw new AiUnavailableException("The Doctor AI assistant is switched off for this branch (Hospital Settings > OPD).");
        if (string.IsNullOrWhiteSpace(visit.Complaint) && string.IsNullOrWhiteSpace(visit.History) && string.IsNullOrWhiteSpace(visit.Diagnosis)
            && string.IsNullOrWhiteSpace(visit.Exam))
            throw new AiUnavailableException("Write the complaint (or a diagnosis) first, then ask for suggestions.");

        var prompt = Prompt(context, visit);
        var sw = Stopwatch.StartNew();
        var result = new DoctorAiSuggestion();
        string? raw = null;
        try
        {
            if (context.Engine == Lite)
            {
                result.Model = LiteModel.Label;
                raw = await LiteAnswerAsync(c, context, visit);
                await FillAsync(c, result, raw, context, visit);
                result.Ms = sw.ElapsedMilliseconds;
                result.LogId = await LogAsync(c, visit, context, result.Model, prompt, raw, (int)result.Ms, true, null);
                return result;
            }
            // the answer's order is fixed (diagnoses, tests, medicines, cautions): once "tests" starts, the diagnoses are complete
            var partialSent = false;
            void OnText(string text)
            {
                if (partialSent || onPartial == null) return;
                var at = text.IndexOf("\"tests\":", StringComparison.Ordinal);
                if (at < 0) return;
                partialSent = true;
                try
                {
                    var head = text[..at].TrimEnd().TrimEnd(',') + "}";
                    var dx = JsonSerializer.Deserialize<Raw>(head)?.diagnoses;
                    onPartial(new DoctorAiSuggestion { Model = store.Active(AiModelStore.Llm)?.Label ?? "", Diagnoses = Diagnoses(dx) });
                }
                catch (JsonException) { /* shown with the rest at the end */ }
            }
            var answer = await ai.GenerateAsync(SystemPrompt, prompt, Grammar(visit.TimingOptions), 520, 0f, ct,   // greedy: same facts, same answer
                OnText, waitSeconds: 180);      // queued behind another doctor: the popup polls, no request is held open
            raw = answer.Text;
            result.Model = answer.Model;
            await FillAsync(c, result, raw, context, visit);
            result.Ms = sw.ElapsedMilliseconds;
            result.LogId = await LogAsync(c, visit, context, result.Model, prompt, raw, (int)result.Ms, true, null);
            return result;
        }
        catch (Exception ex) when (ex is not (AiUnavailableException or AiBusyException or OperationCanceledException))
        {
            log.LogError(ex, "Doctor AI: suggestion failed for OPD service {Id}", visit.OpdServiceId);
            await LogAsync(c, visit, context, result.Model, prompt, raw, (int)sw.ElapsedMilliseconds, false, ex.Message);
            throw new AiUnavailableException("The assistant could not prepare suggestions this time. Try again.");
        }
    }

    private static string Prompt(DoctorAiContext ctx, DoctorAiVisit v)
    {
        var s = new StringBuilder();
        var age = ctx.AgeYears is >= 2 ? $"{ctx.AgeYears} years" : ctx.AgeMonths is { } m ? $"{m} months" : "not recorded";
        s.AppendLine($"Patient: {Gender(ctx.Gender)}, age {age}.");
        if (!string.IsNullOrWhiteSpace(ctx.Speciality)) s.AppendLine($"Clinic: {ctx.Speciality}.");
        s.AppendLine($"Known allergies: {(string.IsNullOrWhiteSpace(ctx.KnownAllergies) ? "not recorded" : Clip(ctx.KnownAllergies, 200))}.");
        var vit = v.Vitals;
        if (vit != null)
        {
            var parts = new List<string>();
            void Add(string label, string? value, string unit) { if (!string.IsNullOrWhiteSpace(value)) parts.Add($"{label} {Clip(value, 20)}{unit}"); }
            Add("BP", vit.Bp, " mmHg"); Add("pulse", vit.Pulse, "/min"); Add("temperature", vit.Temp, " °F"); Add("SpO2", vit.SpO2, "%");
            Add("weight", vit.Weight, " kg"); Add("blood glucose", vit.Glucose, " mg/dL");
            if (parts.Count > 0) s.AppendLine("Vitals: " + string.Join(", ", parts) + ".");
        }
        void Line(string label, string? text) { if (!string.IsNullOrWhiteSpace(text)) s.AppendLine($"{label}: {Clip(StripHtml(text), 900)}"); }
        Line("Chief complaint", v.Complaint);
        Line("History", v.History);
        Line("Examination", v.Exam);
        Line("Doctor's diagnosis so far", v.Diagnosis);
        var tests = (v.Tests ?? []).Select(t => t.Name).Where(n => !string.IsNullOrWhiteSpace(n)).ToList();
        var meds = (v.Medicines ?? []).Select(t => t.Name).Where(n => !string.IsNullOrWhiteSpace(n)).ToList();
        if (tests.Count > 0) s.AppendLine("Tests already ordered: " + Clip(string.Join(", ", tests), 400) + ".");
        if (meds.Count > 0) s.AppendLine("Medicines already prescribed: " + Clip(string.Join(", ", meds), 400) + ".");
        return s.ToString();
    }

    private static string Gender(string? g) => g?.Trim().ToUpperInvariant() switch
    {
        "M" or "MALE" => "male", "F" or "FEMALE" => "female", null or "" => "gender not recorded", _ => g.Trim().ToLowerInvariant()
    };

    /// <summary>GBNF: the answer is always this JSON, nothing else (the model cannot drift into prose). Whitespace must allow
    /// the model's usual indentation: too little and it closes every list early to get out.</summary>
    private static string Grammar(List<string>? timings)
    {
        var options = (timings ?? []).Select(t => t.Trim()).Where(t => t.Length is > 0 and <= 40 && !t.Contains('"') && !t.Contains('\\'))
            .Distinct(StringComparer.OrdinalIgnoreCase).Take(20).ToList();
        var timing = options.Count == 0 ? "str" : "\"\\\"\\\"\" | " + string.Join(" | ", options.Select(o => "\"\\\"" + o + "\\\"\""));
        return $$"""
            root ::= "{" ws "\"diagnoses\":" ws dxs "," ws "\"tests\":" ws tests "," ws "\"medicines\":" ws meds "," ws "\"cautions\":" ws strs ws "}"
            dxs ::= "[" ws dx ( "," ws dx ){0,2} ws "]"
            dx ::= "{" ws "\"name\":" ws str "," ws "\"likelihood\":" ws lik "," ws "\"reason\":" ws str ws "}"
            lik ::= "\"high\"" | "\"medium\"" | "\"low\""
            tests ::= "[" ws ( test ( "," ws test ){0,3} )? ws "]"
            test ::= "{" ws "\"name\":" ws str "," ws "\"reason\":" ws str ws "}"
            meds ::= "[" ws ( med ( "," ws med ){0,3} )? ws "]"
            med ::= "{" ws "\"name\":" ws str "," ws "\"dose\":" ws str "," ws "\"frequency\":" ws str "," ws "\"duration\":" ws str "," ws "\"timing\":" ws timing "," ws "\"reason\":" ws str ws "}"
            timing ::= {{timing}}
            strs ::= "[" ws ( str ( "," ws str ){0,3} )? ws "]"
            str ::= "\"" chr{0,120} "\""
            chr ::= [^"\\\x00-\x1f] | "\\" ["\\/nt]
            ws ::= [ \t\n]{0,24}
            """;
    }

    private sealed record Raw(List<RawDx>? diagnoses, List<RawTest>? tests, List<RawMed>? medicines, List<string>? cautions);
    private sealed record RawDx(string? name, string? likelihood, string? reason);
    private sealed record RawTest(string? name, string? reason);
    private sealed record RawMed(string? name, string? dose, string? frequency, string? duration, string? timing, string? reason);

    private async Task FillAsync(DoctorAiCaller c, DoctorAiSuggestion result, string raw, DoctorAiContext ctx, DoctorAiVisit visit)
    {
        var parsed = JsonSerializer.Deserialize<Raw>(raw) ?? throw new FormatException("empty answer");
        result.Diagnoses = Diagnoses(parsed.diagnoses);
        result.Cautions = (parsed.cautions ?? []).Where(x => !string.IsNullOrWhiteSpace(x)).Select(x => x.Trim()).Take(4).ToList();

        var ordered = new HashSet<string>((visit.Tests ?? []).Concat(visit.Medicines ?? []).Where(p => p.Id != null).Select(p => p.Id!.Value.ToString()));
        var tests = (parsed.tests ?? []).Where(t => !string.IsNullOrWhiteSpace(t.name)).Take(4).ToList();
        // a medicine the model itself hedges ("not indicated", "avoid unless …") is not a suggestion; nor is a sedative,
        // sleeping pill or opioid (a 4B model offered lorazepam "for headache and vomiting" in testing)
        var meds = (parsed.medicines ?? []).Where(m => !string.IsNullOrWhiteSpace(m.name) && !Hedged().IsMatch(m.reason ?? "") && !Controlled().IsMatch(m.name!))
            .Take(4).ToList();

        // candidates from the masters: a few search words per suggested name
        var words = new List<object>();
        for (var i = 0; i < tests.Count; i++)
            foreach (var w in TestSearchWords(tests[i].name!)) words.Add(new { i, k = "TEST", t = w });
        for (var i = 0; i < meds.Count; i++)
            foreach (var w in MedSearchWords(meds[i].name!)) words.Add(new { i, k = "MED", t = w });
        var candidates = new List<(int ItemIndex, string Kind, int ItemId, string ItemName, string? Generic, string? Strength, string? Category)>();
        if (words.Count > 0)
        {
            using var con = db.CreateConnection();
            candidates = (await con.QueryAsync<(int, string, int, string, string?, string?, string?)>("dbo.usp_Api_DoctorAi_MatchItems",
                new { c.CompanyId, Items = JsonSerializer.Serialize(words) }, commandType: CommandType.StoredProcedure)).ToList();
        }

        for (var i = 0; i < tests.Count; i++)
        {
            var t = tests[i];
            var best = candidates.Where(x => x.Kind == "TEST" && x.ItemIndex == i)
                .Select(x => (x, Score: TestScore(t.name!, x.ItemName))).Where(x => x.Score >= 0.5)
                .OrderByDescending(x => x.Score).ThenBy(x => x.x.ItemName.Length).Select(x => x.x).FirstOrDefault();
            if (best.ItemId > 0 && ordered.Contains(best.ItemId.ToString())) continue;
            if (best.ItemId > 0 && result.Tests.Any(x => x.ItemId == best.ItemId)) continue;
            result.Tests.Add(new DoctorAiItem
            {
                Kind = "TEST", ItemId = best.ItemId > 0 ? best.ItemId : null, Name = best.ItemId > 0 ? best.ItemName : t.name!.Trim(),
                Suggested = best.ItemId > 0 && !best.ItemName.Equals(t.name, StringComparison.OrdinalIgnoreCase) ? t.name : null,
                Detail = best.Category, Reason = t.reason?.Trim()
            });
        }
        for (var i = 0; i < meds.Count; i++)
        {
            var m = meds[i];
            var generic = MedSearchWords(m.name!).FirstOrDefault() ?? m.name!;
            var strength = StrengthRegex().Match(m.name + " " + m.dose).Value.Replace(" ", "");
            var best = candidates.Where(x => x.Kind == "MED" && x.ItemIndex == i)
                .Select(x => (x, Score: (Contains(x.ItemName, generic) || Contains(x.Generic, generic) ? 1 : 0)
                                       + (strength.Length > 0 && (Contains((x.ItemName + x.Strength).Replace(" ", ""), strength)) ? 1 : 0)))
                .Where(x => x.Score >= 1).OrderByDescending(x => x.Score).ThenBy(x => x.x.ItemName.Length).Select(x => x.x).FirstOrDefault();
            if (best.ItemId > 0 && ordered.Contains(best.ItemId.ToString())) continue;
            var drug = Generic(generic);
            if (result.Medicines.Any(x => best.ItemId > 0 && x.ItemId == best.ItemId || Generic(MedSearchWords(x.Suggested ?? x.Name).FirstOrDefault() ?? x.Name) == drug)) continue;
            result.Medicines.Add(new DoctorAiItem
            {
                Kind = "MEDICINE", ItemId = best.ItemId > 0 ? best.ItemId : null, Name = best.ItemId > 0 ? best.ItemName : m.name!.Trim(),
                Suggested = best.ItemId > 0 && !best.ItemName.Equals(m.name, StringComparison.OrdinalIgnoreCase) ? m.name : null,
                Detail = best.ItemId > 0 ? string.Join(" · ", new[] { best.Generic, best.Strength }.Where(x => !string.IsNullOrWhiteSpace(x))) : null,
                Dose = Blank(m.dose), Frequency = Blank(m.frequency), Duration = Blank(m.duration), Timing = Blank(m.timing),
                Reason = m.reason?.Trim(),
                AllergyClash = Clashes(ctx.AllergyTerms, m.name, best.ItemName, best.Generic)
            });
        }
        if (result.Medicines.Any(x => x.AllergyClash))
            result.Cautions.Insert(0, "A suggested medicine may clash with the patient's known allergies - it is marked; do not add it without checking.");
    }

    // one name per drug: the same medicine under its other name is a duplicate
    private static readonly Dictionary<string, string> DrugSynonyms = new(StringComparer.OrdinalIgnoreCase)
    {
        ["acetaminophen"] = "paracetamol", ["salbutamol"] = "albuterol", ["amoxycillin"] = "amoxicillin", ["frusemide"] = "furosemide",
        ["adrenaline"] = "epinephrine", ["co-amoxiclav"] = "amoxiclav", ["clavulanate"] = "amoxiclav", ["glibenclamide"] = "glyburide",
        ["acetylsalicylic"] = "aspirin", ["ecosprin"] = "aspirin", ["lignocaine"] = "lidocaine", ["cotrimoxazole"] = "co-trimoxazole",
    };
    private static string Generic(string word) => DrugSynonyms.TryGetValue(word, out var g) ? g : word.ToLowerInvariant();

    private static string? Blank(string? s) => string.IsNullOrWhiteSpace(s) ? null : s.Trim();
    private static bool Contains(string? hay, string needle) => hay != null && hay.Contains(needle, StringComparison.OrdinalIgnoreCase);

    [GeneratedRegex(@"\b(not indicated|not needed|not required|not recommended|avoid|unless|only if|contraindicated|do not)\b", RegexOptions.IgnoreCase)]
    private static partial Regex Hedged();

    // never suggested by the assistant: benzodiazepines, Z-drugs, opioids, barbiturates and other controlled drugs
    [GeneratedRegex(@"\b(alprazolam|lorazepam|clonazepam|diazepam|chlordiazepoxide|nitrazepam|midazolam|etizolam|clobazam|zolpidem|zopiclone|eszopiclone|"
        + @"tramadol|tapentadol|codeine|morphine|fentanyl|oxycodone|hydrocodone|pethidine|meperidine|pentazocine|buprenorphine|methadone|"
        + @"dextropropoxyphene|phenobarbit\w*|butalbital|ketamine|methylphenidate|modafinil|armodafinil)\b", RegexOptions.IgnoreCase)]
    private static partial Regex Controlled();

    private static List<DoctorAiItem> Diagnoses(List<RawDx>? diagnoses) =>
        (diagnoses ?? []).Where(d => !string.IsNullOrWhiteSpace(d.name)).DistinctBy(d => d.name!.Trim().ToLowerInvariant()).Take(3)
            .Select(d => new DoctorAiItem { Kind = "DIAGNOSIS", Name = d.name!.Trim(), Likelihood = d.likelihood, Reason = d.reason?.Trim() }).ToList();

    [GeneratedRegex(@"\d+(\.\d+)?\s?(mg|mcg|g|ml|iu|%)", RegexOptions.IgnoreCase)]
    private static partial Regex StrengthRegex();

    // Common test short forms, both ways, so "CBC" finds "Complete Blood Count (CBC)" and the reverse.
    private static readonly (string Short, string Long)[] TestAliases =
    [
        ("cbc", "complete blood count"), ("cbc", "haemogram"), ("cbc", "hemogram"), ("lft", "liver function"), ("kft", "kidney function"),
        ("rft", "renal function"), ("kft", "renal function"), ("tft", "thyroid function"), ("tsh", "thyroid stimulating"), ("fbs", "fasting blood sugar"),
        ("fbs", "fasting blood glucose"), ("ppbs", "post prandial"), ("rbs", "random blood sugar"), ("hba1c", "glycated"), ("hba1c", "glycosylated"),
        ("esr", "erythrocyte sedimentation"), ("crp", "c-reactive"), ("crp", "c reactive"), ("ecg", "electrocardiogram"), ("ekg", "electrocardiogram"),
        ("usg", "ultrasound"), ("usg", "ultrasonography"), ("cxr", "chest x-ray"), ("x-ray", "xray"), ("urine r/e", "urine routine"), ("ure", "urine routine"),
        ("lipid", "lipid profile"), ("bun", "blood urea"), ("hb", "haemoglobin"), ("hb", "hemoglobin"), ("ns1", "dengue"), ("widal", "typhoid"),
        ("mp", "malaria"), ("mp", "malarial parasite"), ("rat", "rapid antigen"), ("abg", "arterial blood gas"), ("echo", "echocardiography"),
    ];
    private static readonly HashSet<string> TestStop = new(StringComparer.OrdinalIgnoreCase)
        { "test", "tests", "level", "levels", "serum", "blood", "profile", "view", "routine", "and", "with", "for", "the", "total", "count", "examination", "analysis" };

    private static List<string> TestSearchWords(string name)
    {
        var n = name.ToLowerInvariant();
        var words = new List<string>();
        foreach (var (s, l) in TestAliases)
        {
            if (Regex.IsMatch(n, $@"(^|[^a-z0-9]){Regex.Escape(s)}($|[^a-z0-9])")) { words.Add(l); words.Add(s); }
            else if (n.Contains(l)) { words.Add(s); words.Add(l); }
        }
        words.AddRange(Regex.Matches(n, @"[a-z0-9][a-z0-9\-/]+").Select(m => m.Value).Where(w => w.Length >= 3 && !TestStop.Contains(w))
            .OrderByDescending(w => w.Length).Take(2));
        words.Add(n.Length > 60 ? n[..60] : n);
        return words.Distinct().Take(5).ToList();
    }

    private static double TestScore(string suggested, string master)
    {
        string Norm(string s)
        {
            var x = " " + s.ToLowerInvariant() + " ";
            foreach (var (sh, lo) in TestAliases) x = x.Replace(" " + sh + " ", " " + lo + " ").Replace("(" + sh + ")", " " + lo + " ");
            return x;
        }
        var a = Regex.Matches(Norm(suggested), @"[a-z0-9]+").Select(m => m.Value).Where(w => !TestStop.Contains(w)).ToHashSet();
        var b = Regex.Matches(Norm(master), @"[a-z0-9]+").Select(m => m.Value).Where(w => !TestStop.Contains(w)).ToHashSet();
        if (a.Count == 0 || b.Count == 0) return suggested.Equals(master, StringComparison.OrdinalIgnoreCase) ? 1 : 0;
        return a.Intersect(b).Count() / (double)Math.Min(a.Count, b.Count);
    }

    private static readonly HashSet<string> MedStop = new(StringComparer.OrdinalIgnoreCase)
        { "tab", "tablet", "tablets", "cap", "capsule", "capsules", "syrup", "syp", "inj", "injection", "drops", "cream", "ointment", "gel", "oral",
          "suspension", "sr", "er", "xr", "plus", "and", "with" };

    private static List<string> MedSearchWords(string name) =>
        Regex.Matches(name.ToLowerInvariant(), @"[a-z][a-z\-]+").Select(m => m.Value).Where(w => w.Length >= 4 && !MedStop.Contains(w)).Take(2).ToList();

    private async Task<long?> LogAsync(DoctorAiCaller c, DoctorAiVisit v, DoctorAiContext ctx, string model, string input, string? output, int ms, bool ok, string? error)
    {
        try
        {
            using var con = db.CreateConnection();
            return await con.ExecuteScalarAsync<long>("dbo.usp_Api_DoctorAi_Log", new
            {
                c.CompanyId, c.BranchId, c.UserId, v.DoctorId, OpdServiceId = v.OpdServiceId, PatientId = ctx.PatientId ?? 0, Kind = "SUGGEST",
                Model = Clip(model, 120), InputJson = input, OutputJson = output, DurationMs = ms, Success = ok, Error = error == null ? null : Clip(error, 400)
            }, commandType: CommandType.StoredProcedure);
        }
        catch (Exception ex) { log.LogWarning(ex, "Doctor AI: the log row could not be written"); return null; }
    }

    public async Task<long> ActionAsync(DoctorAiCaller c, DoctorAiActionRequest a)
    {
        using var con = db.CreateConnection();
        return await con.ExecuteScalarAsync<long>("dbo.usp_Api_DoctorAi_Action", new
        {
            c.CompanyId, c.BranchId, c.UserId, a.LogId, a.DoctorId, a.OpdServiceId,
            Source = a.Source == "HABIT" ? "HABIT" : "AI",
            ItemKind = a.ItemKind is "DIAGNOSIS" or "TEST" or "MEDICINE" ? a.ItemKind : "TEST",
            a.ItemId, ItemName = Clip(a.ItemName, 200), Action = a.Action == "DISMISSED" ? "DISMISSED" : "ADDED"
        }, commandType: CommandType.StoredProcedure);
    }

    // ── text helpers ────────────────────────────────────────────────────────────────────────────────────────────
    private static readonly HashSet<string> Stop = new(StringComparer.OrdinalIgnoreCase)
    {
        "the", "and", "with", "for", "from", "since", "days", "day", "weeks", "week", "months", "month", "years", "year", "hours", "patient", "complaint",
        "complaints", "history", "c/o", "has", "had", "have", "was", "were", "not", "nil", "none", "known", "all", "any", "also", "on", "off", "of", "to",
        "in", "at", "is", "are", "no", "yes", "left", "right", "both", "mild", "moderate", "severe", "present", "absent", "normal", "times", "time",
        "since", "last", "past", "today", "yesterday", "night", "morning", "evening", "after", "before", "taking", "took", "same", "very", "some"
    };

    private static HashSet<string> Words(string? text)
    {
        var set = new HashSet<string>();
        if (string.IsNullOrWhiteSpace(text)) return set;
        foreach (Match m in WordRegex().Matches(StripHtml(text).ToLowerInvariant()))
        {
            var w = m.Value.Trim('-');
            if (w.Length < 3 || Stop.Contains(w)) continue;
            if (w.Length > 4 && w.EndsWith('s') && !w.EndsWith("ss") && !w.EndsWith("is")) w = w[..^1];
            set.Add(w);
        }
        return set;
    }

    private static IEnumerable<string> SplitList(string text) =>
        Regex.Split(text, @"[,;\n]+|\s+\d+[.)]\s+").Select(s => s.Trim(' ', '.', '-', '•')).Where(s => s.Length > 0);

    private static string StripHtml(string s) => s.Contains('<') ? System.Net.WebUtility.HtmlDecode(Regex.Replace(s, "<[^>]+>", " ")) : s;
    private static string Clip(string s, int max) => s.Length <= max ? s : s[..max];
}
