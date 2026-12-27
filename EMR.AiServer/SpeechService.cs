using System.Diagnostics;
using System.Text;
using System.Text.RegularExpressions;
using EMR.Api.Services.DoctorAi;
using Whisper.net;
using Whisper.net.Logger;

namespace EMR.AiServer;

/// <summary>
/// Speech to text for EMR voice dictation (DOCTOR_AI_VOICE_PLAN.md §2): local Whisper (whisper.cpp through Whisper.net)
/// with the active speech model of the common model folder. This server is the only process that loads it: every
/// EMR.Api instance on the machine sends its phrases here, so the model sits in memory once. Loads on first use,
/// unloads after <c>Speech:IdleMinutes</c> (15) without use; English and Hindi / Bengali may use different models (ModelFor); <c>Speech:MaxParallel</c> phrases at a time (2).
/// Audio is never stored. Hindi and Bengali come back in their own script (translate: false; EMR.Api then has this
/// server's language model translate them) or, as a fallback, translated into English by Whisper itself.
/// </summary>
public sealed partial class SpeechService : IDisposable
{
    private static readonly string[] Languages = ["en", "hi", "bn"];

    private readonly AiModelStore store;
    private readonly ILogger<SpeechService> log;
    private readonly SemaphoreSlim gate;
    private readonly object sync = new();
    private readonly Timer timer;
    private readonly TimeSpan idle;
    private readonly int threads;
    private readonly bool flashAttention;
    private readonly Dictionary<string, (WhisperFactory Factory, DateTime LastUse, int InUse)> loaded = new();
    private long served;

    // macOS (developer machines) only: Whisper.net's netstandard2.0 build finds the library it pre-loaded by name, which
    // works on Windows and Linux; on macOS the install name (libwhisper.1.dylib) differs, so point "whisper" at the file.
    static SpeechService()
    {
        if (!OperatingSystem.IsMacOS()) return;
        var arch = System.Runtime.InteropServices.RuntimeInformation.ProcessArchitecture == System.Runtime.InteropServices.Architecture.Arm64 ? "arm64" : "x64";
        var path = Path.Combine(AppContext.BaseDirectory, "runtimes", "macos-" + arch, "libwhisper.dylib");
        if (!File.Exists(path)) return;
        try
        {
            System.Runtime.InteropServices.NativeLibrary.SetDllImportResolver(typeof(WhisperFactory).Assembly, (name, _, _) =>
                name == "whisper" ? System.Runtime.InteropServices.NativeLibrary.Load(path) : IntPtr.Zero);
        }
        catch (InvalidOperationException) { /* a resolver is set already */ }
    }

    public SpeechService(AiModelStore store, IConfiguration config, ILogger<SpeechService> log)
    {
        this.store = store;
        this.log = log;
        Slots = Math.Clamp(config.GetValue("Speech:MaxParallel", 2), 1, 8);
        gate = new SemaphoreSlim(Slots, Slots);
        threads = Math.Clamp(Environment.ProcessorCount / Slots, 2, 8);
        // flash attention: ~30 % faster on CPU with the same words (measured on 13 English / Hindi / Bengali phrases)
        flashAttention = config.GetValue("Speech:FlashAttention", true);
        idle = TimeSpan.FromMinutes(Math.Max(1, config.GetValue("Speech:IdleMinutes", 15)));
        LogProvider.AddLogger((level, message) =>
        {
            if (level is WhisperLogLevel.Error or WhisperLogLevel.Warning && !string.IsNullOrWhiteSpace(message))
                log.LogWarning("whisper.cpp: {Message}", message.Trim());
        });
        timer = new Timer(_ => UnloadIdle(), null, 60_000, 60_000);
    }

    public int Slots { get; }
    public int Busy => Slots - gate.CurrentCount;
    public long Served => Interlocked.Read(ref served);
    public bool IsLoaded { get { lock (sync) return loaded.Count > 0; } }

    /// <summary>
    /// Which model hears this phrase. English: the active model (Whisper small by default - fastest). Hindi / Bengali in
    /// their own script: large-v3 turbo when it is installed (by far the best there), else medium, else the active one.
    /// Hindi / Bengali translated by Whisper itself: not turbo (it was trained without translation).
    /// </summary>
    private AiModelInfo? ModelFor(string lang, bool translate)
    {
        var active = store.Active(AiModelStore.Speech);
        AiModelInfo? Installed(string key) => AiModelStore.Find(key) is { } m && store.IsPresent(m) ? m : null;
        if (lang == "en") return active;
        if (!translate) return Installed("whisper-turbo") ?? Installed("whisper-medium") ?? active;
        return active?.Key == "whisper-turbo" ? Installed("whisper-medium") ?? Installed("whisper-small") ?? active : active;
    }

    /// <summary>One phrase (a 16 kHz mono 16-bit WAV, at most about 30 s) to English text.</summary>
    /// <param name="language">What the doctor speaks: en, hi or bn.</param>
    /// <param name="prompt">Words that help the spelling (the field's name, medical words).</param>
    public async Task<SpeechResult> TranscribeAsync(byte[] wav, string? language, string? prompt, CancellationToken ct, bool translate = true)
    {
        var lang = Languages.Contains(language) ? language! : "en";
        var model = ModelFor(lang, translate)
            ?? throw new AiUnavailableException("Voice dictation is not set up on this server yet: the speech model is not installed (Hospital Settings > OPD > AI models).");
        AiRuntime.EnsureCanRun();
        if (!await gate.WaitAsync(TimeSpan.FromSeconds(20), ct))
            throw new AiBusyException("Voice dictation is busy with other doctors right now. Speak again in a moment.");
        var sw = Stopwatch.StartNew();
        var path = store.PathOf(model);
        try
        {
            var builder = Acquire(path).CreateBuilder()
                .WithLanguage(lang)
                .WithThreads(threads)
                .WithNoContext()
                .WithSingleSegment()
                .WithTemperature(0f)
                .WithTemperatureInc(0f);      // no retries at higher temperatures: they only add seconds and invent words
            if (lang != "en" && translate) builder = builder.WithTranslate();   // spoken Hindi / Bengali, written in English
            builder = builder.WithPrompt(Prompt(prompt, lang != "en" && !translate));
            await using var processor = builder.Build();
            using var audio = new MemoryStream(wav, writable: false);
            var text = new StringBuilder();
            await foreach (var segment in processor.ProcessAsync(audio, ct))
                text.Append(segment.Text);
            Interlocked.Increment(ref served);
            return new SpeechResult(Clean(text.ToString()), model.Label, sw.ElapsedMilliseconds, Language: lang);
        }
        finally
        {
            Release(path);
            gate.Release();
        }
    }

    // Whisper's initial prompt steers spelling and style: the field's name first, then common OPD medicine and test
    // names. Whisper writes like the prompt, so the name goes in sentence case - "Chief Complaint." made it write
    // "Patient Complains of Fever ... Drycoff and Bodyache"; "Chief complaint." gives "fever ... dry cough and body
    // ache". Names only: no example doses or symptoms, which Whisper could copy into the note.
    private const string Vocabulary =
        "Paracetamol, Ibuprofen, Diclofenac, Aceclofenac, Amoxicillin, Amoxiclav, Azithromycin, Cefixime, Ciprofloxacin, Doxycycline, "
        + "Metronidazole, Pantoprazole, Omeprazole, Rabeprazole, Domperidone, Ondansetron, Cetirizine, Levocetirizine, Montelukast, "
        + "Salbutamol, Metformin, Glimepiride, Amlodipine, Telmisartan, Atorvastatin, Ecosprin, Thyroxine, ORS, CBC, LFT, KFT, TSH, HbA1c, "
        + "ESR, CRP, ECG, X-ray, USG, mg, BD, TDS, OD, SOS.";

    private static string Prompt(string? field, bool nativeScript)
    {
        var p = string.IsNullOrWhiteSpace(field) ? "" : SentenceCase(field.Trim().TrimEnd('.')) + ". ";
        if (!nativeScript) p += Vocabulary;          // an English list would push Hindi / Bengali output into English
        return p.Length > 800 ? p[..800] : p;
    }

    // "Chief Complaint" -> "Chief complaint": only plain capitalised words; HPI, ENT, HbA1c, SpO2 and "Vitamin A" stay
    private static string SentenceCase(string text)
    {
        var words = text.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        for (var i = 1; i < words.Length; i++)
        {
            var w = words[i];
            if (w.Length > 1 && char.IsUpper(w[0]) && w.Skip(1).All(c => !char.IsLetter(c) || char.IsLower(c)))
                words[i] = char.ToLowerInvariant(w[0]) + w[1..];
        }
        return string.Join(' ', words);
    }

    public AiServerStatus Status(string version) =>
        new(version, store.Active(AiModelStore.Speech)?.Label, IsLoaded, Busy, Slots, Served, store.Root, AiRuntime.Problem(), Cores: Environment.ProcessorCount);

    /// <summary>The model's factory, loaded once for every request; counted as in use until <see cref="Release"/>.</summary>
    private WhisperFactory Acquire(string path)
    {
        lock (sync)
        {
            if (loaded.TryGetValue(path, out var entry))
            {
                loaded[path] = (entry.Factory, DateTime.UtcNow, entry.InUse + 1);
                return entry.Factory;
            }
            var sw = Stopwatch.StartNew();
            WhisperFactory factory;
            try { factory = WhisperFactory.FromPath(path, new WhisperFactoryOptions { UseFlashAttention = flashAttention }); }
            catch (Exception ex) when (AiRuntime.IsNativeLoadFailure(ex))
            {
                log.LogError(ex, "Speech model could not load from {Path}", path);
                throw new AiUnavailableException(AiRuntime.NativeLoadMessage("speech engine"));
            }
            loaded[path] = (factory, DateTime.UtcNow, 1);
            log.LogInformation("Speech model loaded from {Path} in {Ms} ms", path, sw.ElapsedMilliseconds);
            return factory;
        }
    }

    private void Release(string path)
    {
        lock (sync)
            if (loaded.TryGetValue(path, out var entry))
                loaded[path] = (entry.Factory, DateTime.UtcNow, Math.Max(0, entry.InUse - 1));
    }

    // models not used for the idle time are unloaded (never while a phrase runs on them)
    private void UnloadIdle()
    {
        lock (sync)
            foreach (var (path, entry) in loaded.ToList())
                if (entry.InUse == 0 && DateTime.UtcNow - entry.LastUse > idle)
                {
                    entry.Factory.Dispose();
                    loaded.Remove(path);
                    log.LogInformation("Speech model {Path} unloaded (idle)", path);
                }
    }

    // Whisper marks silence / noise as "[BLANK_AUDIO]", "(coughing)" … and on near-silence it may "hear" a stock phrase
    [GeneratedRegex(@"\[[^\]]*\]|\([^)]*\)|\*[^*]*\*")]
    private static partial Regex Annotations();
    private static readonly HashSet<string> StockPhrases = new(StringComparer.OrdinalIgnoreCase)
        { "you", "thank you", "thank you.", "thanks for watching!", "thanks for watching.", "thank you for watching.", "bye.", "okay.", "." };

    private static string Clean(string raw)
    {
        var t = Annotations().Replace(raw, " ");
        t = Regex.Replace(t, @"\s+", " ").Trim();
        return StockPhrases.Contains(t) ? "" : t;
    }

    public void Dispose()
    {
        timer.Dispose();
        lock (sync)
        {
            foreach (var entry in loaded.Values) entry.Factory.Dispose();
            loaded.Clear();
        }
    }
}
