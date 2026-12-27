using System.Text.RegularExpressions;

namespace EMR.Api.Services.DoctorAi;

/// <summary>
/// Voice dictation for an EMR field (DOCTOR_AI_VOICE_PLAN.md §2). English goes straight through the AI server's speech
/// model. Hindi / Hinglish and Bengali: the speech model writes what was said in its own script, and the AI server's
/// language model turns it into English clinical text - much better than Whisper's own translation. When the language
/// model is not installed or busy, Whisper translates instead.
/// </summary>
public sealed partial class DictationService(AiServerClient ai, AiModelStore store, ILogger<DictationService> log)
{
    private const string TranslatePrompt = """
        You turn a doctor's dictation in an Indian outpatient clinic into English clinical text for the patient's record.
        The dictation may be Hindi, Bengali or a mix with English (Hinglish), in any script.
        Translate faithfully: keep every finding, number, dose, duration and medicine name. Never add a symptom, finding
        or word that is not in the dictation; if a part is unclear, keep it as heard inside [brackets].
        Write short clinical English, the way a doctor writes a note. Reply with the English text only: no label, no
        heading, no field name, no explanation.
        """;

    public async Task<SpeechResult> TranscribeAsync(byte[] wav, string? language, string? fieldName, CancellationToken ct)
    {
        var lang = language is "hi" or "bn" ? language : "en";
        if (lang == "en" || store.Active(AiModelStore.Llm) == null)
            return await ai.TranscribeAsync(wav, lang, fieldName, ct);

        var native = await ai.TranscribeAsync(wav, lang, fieldName, ct, translate: false);
        if (string.IsNullOrWhiteSpace(native.Text) || IsMostlyLatin(native.Text) && LooksEnglish(native.Text)) return native;
        try
        {
            var field = string.IsNullOrWhiteSpace(fieldName) ? "" : $"(It is for the record's \"{fieldName.Trim()}\" field.)\n";
            // a doctor is waiting with the mic on: queue at most 20 s behind a suggestion, then let Whisper translate
            var answer = await ai.GenerateAsync(TranslatePrompt, field + "Dictation:\n" + native.Text, null, 220, 0f, ct, waitSeconds: 20);
            var english = Clean(answer.Text);
            if (english.Length > 0) return new SpeechResult(english, native.Model + " + " + answer.Model, native.Ms + answer.Ms, native.Text, lang);
        }
        catch (Exception ex) when (ex is AiBusyException or AiUnavailableException)
        {
            log.LogInformation("Dictation: language model not free ({Message}); Whisper translates", ex.Message);
        }
        // Whisper's own translation is the weakest English (tested: "vomiting" came out as "falling down"), so the
        // doctor sees what was heard under the field to check it
        var whisper = await ai.TranscribeAsync(wav, lang, fieldName, ct);
        return whisper with { Heard = native.Text, Language = lang, Ms = native.Ms + whisper.Ms };
    }

    [GeneratedRegex(@"^\s*(english( text)?|translation|chief complaints?|complaints?|history|diagnosis|advice|note)\s*:\s*", RegexOptions.IgnoreCase)]
    private static partial Regex Label();

    private static string Clean(string s) => Label().Replace(s.Trim().Trim('"', '“', '”'), "").Trim();

    private static bool IsMostlyLatin(string s)
    {
        var letters = s.Where(char.IsLetter).ToList();
        return letters.Count > 0 && letters.Count(c => c < 0x250) >= letters.Count * 0.9;
    }

    // Romanised Hindi ("bukhar hai") is Latin script but not English: only skip the model for plain English
    private static readonly HashSet<string> EnglishWords = new(StringComparer.OrdinalIgnoreCase)
        { "the", "and", "with", "for", "since", "days", "patient", "pain", "fever", "of", "is", "has", "no", "on", "in", "to", "complains", "history" };

    private static bool LooksEnglish(string s)
    {
        var words = Regex.Matches(s, "[A-Za-z]+").Select(m => m.Value).ToList();
        return words.Count > 0 && words.Count(EnglishWords.Contains) >= Math.Max(2, words.Count / 4);
    }
}
