using System.Diagnostics;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Vosk;

namespace EMR.Api.Services.DoctorAi;

/// <summary>
/// Lite voice dictation (DOCTOR_AI_VOICE_PLAN.md §12): the Vosk recogniser inside EMR.Api with a small Indian English /
/// Hindi model (about 40 MB each), for servers too small for Whisper. A phrase takes a fraction of a second on one core.
/// ML.NET has no speech recogniser, so this is the only native part of the Lite engine. Hindi stays in Hindi script;
/// there is no Bengali model. Medical words the small model cannot know are put right by <see cref="LiteWords"/>.
/// </summary>
public sealed class LiteSpeechService(AiModelStore store, ILogger<LiteSpeechService> log) : IDisposable
{
    private readonly Dictionary<string, (string Path, Model Model)> models = new();
    private readonly SemaphoreSlim slots = new(Math.Max(1, Environment.ProcessorCount / 2));
    private readonly Lock gate = new();
    private static readonly Lock nativeGate = new();
    private static bool nativeReady;

    /// <summary>Where this machine's Vosk library is (EMR.Api.csproj copies it), or null when there is none.</summary>
    private static string? NativeFolder => (OperatingSystem.IsWindows() ? "win-x64" : OperatingSystem.IsMacOS() ? "osx-universal" : OperatingSystem.IsLinux() ? "linux-x64" : null) is { } os
        && Path.Combine(AppContext.BaseDirectory, "vosk", os) is var p && Directory.Exists(p) ? p : null;

    /// <summary>Why Lite dictation cannot run on this machine, or null.</summary>
    public static string? Problem() => !Environment.Is64BitProcess
        ? "EMR.Api runs as a 32-bit process. Set \"Enable 32-Bit Applications\" to False on its IIS app pool."
        : NativeFolder == null ? "The speech library is missing from the EMR.Api folder (vosk). Publish EMR.Api again." : null;

    public List<string> Languages() => Problem() != null ? [] :
        new[] { (Kind: AiModelStore.LiteEn, Code: "en"), (Kind: AiModelStore.LiteHi, Code: "hi") }.Where(x => store.Active(x.Kind) != null).Select(x => x.Code).ToList();

    private static void LoadNative()
    {
        lock (nativeGate)
        {
            if (nativeReady) return;
            var folder = NativeFolder ?? throw new AiUnavailableException(Problem()!);
            // Windows: libvosk needs these three beside it; loaded first, so no PATH or system folder is involved
            if (OperatingSystem.IsWindows())
                foreach (var dll in new[] { "libwinpthread-1.dll", "libgcc_s_seh-1.dll", "libstdc++-6.dll" }) NativeLibrary.Load(Path.Combine(folder, dll));
            var handle = NativeLibrary.Load(Path.Combine(folder, OperatingSystem.IsWindows() ? "libvosk.dll" : OperatingSystem.IsMacOS() ? "libvosk.dylib" : "libvosk.so"));
            NativeLibrary.SetDllImportResolver(typeof(Model).Assembly, (name, _, _) => name.Contains("vosk", StringComparison.OrdinalIgnoreCase) ? handle : IntPtr.Zero);
            Vosk.Vosk.SetLogLevel(-1);
            nativeReady = true;
        }
    }

    private Model Load(string language)
    {
        var info = store.Active(language == "hi" ? AiModelStore.LiteHi : AiModelStore.LiteEn)
            ?? throw new AiUnavailableException($"The Lite {(language == "hi" ? "Hindi" : "English")} speech model is not downloaded yet (Hospital Settings > OPD > AI models).");
        var path = store.PathOf(info);
        lock (gate)
        {
            if (models.TryGetValue(language, out var m) && m.Path == path) return m.Model;
            LoadNative();
            var model = new Model(path);
            models[language] = (path, model);
            return model;
        }
    }

    public async Task<SpeechResult> TranscribeAsync(byte[] wav, string? language, LiteWords words, CancellationToken ct)
    {
        if (language == "bn") throw new AiUnavailableException("Lite AI has no Bengali dictation. Speak in English or Hindi, or use Full AI (Hospital Settings > OPD).");
        var lang = language == "hi" ? "hi" : "en";
        if (Problem() is { } p) throw new AiUnavailableException(p);
        if (!await slots.WaitAsync(TimeSpan.FromSeconds(15), ct)) throw new AiBusyException("Voice dictation is busy. Try again in a moment.");
        try
        {
            var sw = Stopwatch.StartNew();
            var heard = await Task.Run(() =>
            {
                using var r = new VoskRecognizer(Load(lang), 16000f);
                var pcm = Pcm(wav);
                r.AcceptWaveform(Quiet, Quiet.Length);           // a phrase cut close to its first word loses that word
                r.AcceptWaveform(pcm, pcm.Length);
                r.AcceptWaveform(Quiet, Quiet.Length);
                using var json = JsonDocument.Parse(r.FinalResult());
                return json.RootElement.GetProperty("text").GetString()?.Trim() ?? "";
            }, ct);
            if (heard is "" or "the" or "huh" or "uh" or "a") return new SpeechResult("", "Lite voice", sw.ElapsedMilliseconds, null, lang);   // breath / noise
            if (lang == "hi") return new SpeechResult(heard, "Lite voice (Hindi)", sw.ElapsedMilliseconds, null, lang);
            var (text, corrected) = words.Correct(heard);
            // a word was put right: the doctor sees what was heard, to check it
            return new SpeechResult(text, "Lite voice (English)", sw.ElapsedMilliseconds, corrected ? heard : null, lang);
        }
        catch (Exception ex) when (AiRuntime.IsNativeLoadFailure(ex))
        {
            log.LogError(ex, "Lite voice: the Vosk library did not load");
            throw new AiUnavailableException("Lite voice could not start on this server (the speech library did not load).");
        }
        finally { slots.Release(); }
    }

    private static readonly byte[] Quiet = new byte[16000 * 2 * 3 / 10];      // 0.3 s

    // the samples of the "data" chunk
    private static byte[] Pcm(byte[] wav)
    {
        for (var i = 12; i + 8 <= wav.Length;)
        {
            var size = BitConverter.ToInt32(wav, i + 4);
            if (Encoding.ASCII.GetString(wav, i, 4) == "data") return wav[(i + 8)..Math.Min(wav.Length, i + 8 + Math.Max(0, size))];
            if (size < 0) break;
            i += 8 + size + (size & 1);
        }
        return wav[44..];
    }

    public void Dispose()
    {
        lock (gate) { foreach (var m in models.Values) m.Model.Dispose(); models.Clear(); }
        slots.Dispose();
    }
}

/// <summary>
/// Puts right what a small speech model writes for medical words it does not know ("met form in" is metformin): one to
/// four heard words are compared by their consonants with the hospital's generic medicine names and common clinical terms.
/// Strict on purpose - a wrong medicine is worse than a misspelt one. Also "five hundred milligram" to "500 mg".
/// </summary>
public sealed partial class LiteWords
{
    private static readonly string[] Terms =
    [
        "micturition", "dysuria", "dyspnoea", "epigastric", "gastritis", "pharyngitis", "tonsillitis", "bronchitis", "sinusitis", "conjunctivitis",
        "crepitations", "rhonchi", "haematuria", "hypothyroidism", "hyperthyroidism", "dyslipidaemia", "gastroenteritis", "osteoarthritis",
        "spondylosis", "photophobia", "orthopnoea", "splenomegaly", "hepatomegaly", "lymphadenopathy", "myalgia", "arthralgia", "dyspepsia",
    ];
    private static readonly string[] CommonMedicines =
    [
        "paracetamol", "metformin", "azithromycin", "amoxicillin", "amlodipine", "telmisartan", "pantoprazole", "omeprazole", "rabeprazole", "ondansetron",
        "domperidone", "levocetirizine", "cetirizine", "montelukast", "salbutamol", "ibuprofen", "diclofenac", "aceclofenac", "ciprofloxacin", "ofloxacin",
        "metronidazole", "cefixime", "ceftriaxone", "doxycycline", "atorvastatin", "rosuvastatin", "losartan", "atenolol", "metoprolol", "glimepiride",
        "sitagliptin", "levothyroxine", "furosemide", "prednisolone", "clopidogrel", "ranitidine", "fluconazole", "albendazole", "ivermectin", "dicyclomine",
    ];
    // words that are never part of a misheard medicine
    private static readonly HashSet<string> Clinical = new(StringComparer.OrdinalIgnoreCase)
    {
        "fever", "pain", "cough", "ache", "headache", "vomiting", "nausea", "body", "chest", "abdomen", "abdominal", "throat", "patient", "patients", "since", "days", "day",
        "weeks", "months", "years", "tablet", "capsule", "syrup", "injection", "milligram", "daily", "twice", "thrice", "once", "food", "blood", "pressure", "sugar",
        "diabetes", "hypertension", "swelling", "burning", "severe", "mild", "history", "normal", "clear", "soft", "tender", "left", "right", "hundred", "with", "and", "after", "before",
        "complains", "loose", "motion", "motions", "breathing", "difficulty", "pulse", "heart", "respiratory", "general", "condition", "review", "week", "month",
    };

    private readonly List<(string Word, string Sound, bool Medicine)> lexicon = [];

    public LiteWords(IEnumerable<string> medicines)
    {
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        void Add(string w, bool med)
        {
            w = w.Trim().ToLowerInvariant();
            if (w.Length < 7 || !w.All(char.IsLetter) || !seen.Add(w)) return;
            var sound = Sound(w);
            if (sound.Length >= 4) lexicon.Add((w, sound, med));
        }
        foreach (var m in CommonMedicines.Concat(medicines.SelectMany(m => Letters().Matches(m).Select(x => x.Value)))) Add(m, true);
        foreach (var t in Terms) Add(t, false);
    }

    /// <summary>The consonants as they sound: sounds a small model mixes up (p/b/f/v, t/d, l/r, k/g) are one letter.</summary>
    internal static string Sound(string s)
    {
        var x = s.ToLowerInvariant().Replace("ph", "f").Replace("ck", "k").Replace("tion", "xn").Replace("sh", "x").Replace("ch", "x");
        var b = new StringBuilder();
        for (var i = 0; i < x.Length; i++)
        {
            var next = i + 1 < x.Length ? x[i + 1] : ' ';
            var c = x[i] switch
            {
                'p' or 'b' or 'f' or 'v' => 'P', 't' or 'd' => 'T', 'l' or 'r' => 'R', 'k' or 'q' or 'g' => 'K',
                'c' => next is 'e' or 'i' or 'y' ? 'S' : 'K', 's' or 'z' => 'S', 'x' or 'j' => 'X', 'm' => 'M', 'n' => 'N', _ => '\0'
            };
            if (c != '\0' && (b.Length == 0 || b[^1] != c)) b.Append(c);
        }
        return b.ToString();
    }

    public (string Text, bool Corrected) Correct(string heard)
    {
        var words = heard.Split(' ', StringSplitOptions.RemoveEmptyEntries).ToList();
        var corrected = false;
        for (var i = 0; i < words.Count; i++)
        {
            (string Word, int Take, double Score) best = ("", 0, 0);
            for (var take = 1; take <= 4 && i + take <= words.Count; take++)
            {
                var part = words.GetRange(i, take);
                if (Clinical.Contains(part[^1]) || part.Any(Numbers.ContainsKey)) break;
                var joined = string.Concat(part);
                if (joined.Length < 6 || take == 1 && lexicon.Any(l => l.Word == joined)) continue;
                var sound = Sound(joined);
                foreach (var (word, target, medicine) in lexicon)
                {
                    if (Math.Abs(joined.Length - word.Length) > 5) continue;
                    var apart = Distance(sound, target);
                    var alike = 1 - Distance(joined, word) / (double)Math.Max(joined.Length, word.Length);
                    // exact by sound, or one sound off in a long word where the sentence speaks of a medicine
                    var near = i > 0 && MedicineCue().IsMatch(words[i - 1]) || i + take < words.Count && (Numbers.ContainsKey(words[i + take]) || MedicineCue().IsMatch(words[i + take]));
                    var ok = apart == 0 ? target.Length >= 5 && alike >= (medicine && near && target.Length >= 6 ? .3 : .4) || alike >= .7 && (!medicine || near)
                           : apart == 1 && target.Length >= 6 && alike >= .4 && (!medicine || near) && (medicine || alike >= .55);
                    var score = alike - apart * .15;
                    if (ok && score > best.Score) best = (word, take, score);
                }
            }
            if (best.Take == 0) continue;
            words.RemoveRange(i, best.Take);
            words.Insert(i, best.Word);
            corrected = true;
        }
        var text = Misheard(string.Join(' ', words), ref corrected);
        text = Dose(text);
        return (text.Length > 0 ? char.ToUpperInvariant(text[0]) + text[1..] : text, corrected);
    }

    private static string Misheard(string text, ref bool corrected)
    {
        // the commonest complaint a small model has no word for
        var fixedText = Burning().Replace(text, "burning micturition");
        fixedText = KnownCase().Replace(fixedText, "known case of");
        corrected |= fixedText != text;
        return fixedText;
    }

    // ── numbers with a unit: "five hundred milligram" → "500 mg", "three days" → "3 days" ─────────────────────────
    private static readonly Dictionary<string, int> Numbers = new(StringComparer.OrdinalIgnoreCase)
    {
        ["one"] = 1, ["two"] = 2, ["three"] = 3, ["four"] = 4, ["five"] = 5, ["six"] = 6, ["seven"] = 7, ["eight"] = 8, ["nine"] = 9, ["ten"] = 10, ["eleven"] = 11,
        ["twelve"] = 12, ["thirteen"] = 13, ["fourteen"] = 14, ["fifteen"] = 15, ["sixteen"] = 16, ["seventeen"] = 17, ["eighteen"] = 18, ["nineteen"] = 19, ["twenty"] = 20,
        ["thirty"] = 30, ["forty"] = 40, ["fifty"] = 50, ["sixty"] = 60, ["seventy"] = 70, ["eighty"] = 80, ["ninety"] = 90, ["hundred"] = 100, ["thousand"] = 1000,
    };
    private static readonly Dictionary<string, string> Units = new(StringComparer.OrdinalIgnoreCase)
    {
        ["milligram"] = "mg", ["milligrams"] = "mg", ["microgram"] = "mcg", ["micrograms"] = "mcg", ["gram"] = "g", ["grams"] = "g", ["milliliter"] = "ml", ["milliliters"] = "ml",
        ["millilitre"] = "ml", ["ml"] = "ml", ["mg"] = "mg", ["day"] = "day", ["days"] = "days", ["week"] = "week", ["weeks"] = "weeks", ["month"] = "month", ["months"] = "months", ["year"] = "year",
        ["years"] = "years", ["hours"] = "hours", ["percent"] = "%", ["degree"] = "°", ["times"] = "times", ["tablet"] = "tablet", ["tablets"] = "tablets",
    };

    private static string Dose(string text)
    {
        var w = text.Split(' ');
        var output = new List<string>();
        for (var i = 0; i < w.Length; i++)
        {
            var j = i;
            while (j < w.Length && Numbers.ContainsKey(w[j])) j++;
            // plain cardinals only ("six fifty" stays as spoken: it may be 650 or 6 and 50)
            if (j > i && j < w.Length && Units.TryGetValue(w[j], out var unit) && Value(w[i..j]) is { } n) { output.Add(n.ToString()); output.Add(unit); i = j; }
            else if (j > i) { output.AddRange(w[i..j]); i = j - 1; }      // not a plain number: the whole of it stays as spoken
            else output.Add(w[i]);
        }
        return string.Join(' ', output);
    }

    private static int? Value(string[] parts)
    {
        int total = 0, current = 0, last = int.MaxValue;
        foreach (var p in parts)
        {
            var n = Numbers[p];
            if (n is 100 or 1000)
            {
                if (current >= 100 && n == 100) return null;
                current = Math.Max(1, current) * n;
                if (n == 1000) { total += current; current = 0; }
                last = n;
            }
            else
            {
                if (last < 20 || last < 100 && n >= 10) return null;
                current += n; last = n;
            }
        }
        return total + current;
    }

    private static int Distance(string a, string b)
    {
        var d = Enumerable.Range(0, b.Length + 1).ToArray();
        for (var i = 1; i <= a.Length; i++)
        {
            var diagonal = d[0];
            d[0] = i;
            for (var j = 1; j <= b.Length; j++)
            {
                var up = d[j];
                d[j] = Math.Min(Math.Min(d[j] + 1, d[j - 1] + 1), diagonal + (a[i - 1] == b[j - 1] ? 0 : 1));
                diagonal = up;
            }
        }
        return d[^1];
    }

    [GeneratedRegex(@"[A-Za-z]{7,}")]
    private static partial Regex Letters();
    [GeneratedRegex(@"^(tablets?|capsules?|syrup|injection|milligrams?|mg|on|taking|took|gram|daily|twice|thrice|once)$", RegexOptions.IgnoreCase)]
    private static partial Regex MedicineCue();
    [GeneratedRegex(@"\bburning (my tuition|mixture( issue)?( and)?|me tuition|nutrition|mick\w* \w+|material)\b(?= and| since| for| with| pain|$)?", RegexOptions.IgnoreCase)]
    private static partial Regex Burning();
    [GeneratedRegex(@"^(none|noone|noun) case of\b", RegexOptions.IgnoreCase)]
    private static partial Regex KnownCase();
}
