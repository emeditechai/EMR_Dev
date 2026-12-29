using System.Collections.Concurrent;
using System.Text.Json;

namespace EMR.Api.Services.DoctorAi;

/// <summary>A model file the server can use (DOCTOR_AI_VOICE_PLAN.md §1).</summary>
public sealed record AiModelInfo(string Key, string Kind, string File, string Url, int SizeMb, string Label, string Note, bool IsDefault);

/// <summary>
/// The common AI model folder of this server, shared by every EMR.Api instance hosted on it (Dev, SIT, Nova, …) and kept
/// outside every publish folder, so publishing never touches the models. Path, first that is set: appsettings
/// <c>AiModels:Path</c>, environment variable <c>EMR_AI_MODELS_PATH</c>, else <c>C:\eCare360\AiModels</c> on Windows and
/// <c>~/eCare360/AiModels</c> elsewhere (no appsettings change is needed on the server). <c>models.json</c> in the folder
/// says which model of each kind is active - one switch for every instance.
/// </summary>
public sealed class AiModelStore
{
    public const string Speech = "speech", Llm = "llm", LiteEn = "lite-en", LiteHi = "lite-hi";   // lite-*: folders, unpacked from a zip

    public static readonly AiModelInfo[] Catalogue =
    [
        new("whisper-small", Speech, "ggml-small-q5_1.bin", "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin",
            181, "Whisper small", "Recommended. English, Hindi and Bengali; fast on a server CPU.", true),
        new("whisper-turbo", Speech, "ggml-large-v3-turbo-q5_0.bin", "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin",
            547, "Whisper large-v3 turbo", "Best for Hindi / Bengali dictation; about 2x slower than small.", false),
        new("whisper-medium", Speech, "ggml-medium-q5_0.bin", "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium-q5_0.bin",
            514, "Whisper medium", "Better Hindi / Bengali than small, slower than turbo.", false),
        new("qwen3-4b", Llm, "Qwen3-4B-Instruct-2507-Q4_K_M.gguf", "https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF/resolve/main/Qwen3-4B-Instruct-2507-Q4_K_M.gguf",
            2381, "Qwen3 4B Instruct", "Recommended. Good clinical suggestions; Apache-2.0.", true),
        new("medgemma-4b", Llm, "medgemma-4b-it-Q4_K_M.gguf", "https://huggingface.co/unsloth/medgemma-4b-it-GGUF/resolve/main/medgemma-4b-it-Q4_K_M.gguf",
            2374, "MedGemma 4B", "Medical-tuned by Google (Health AI Developer Foundations terms).", false),
        new("qwen3-1.7b", Llm, "Qwen3-1.7B-Q4_K_M.gguf", "https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/resolve/main/Qwen3-1.7B-Q4_K_M.gguf",
            1056, "Qwen3 1.7B", "Fastest, for a slow server; weaker suggestions.", false),
        new("vosk-en-in", LiteEn, "vosk-model-small-en-in-0.4", "https://alphacephei.com/vosk/models/vosk-model-small-en-in-0.4.zip",
            36, "Lite voice - English (India)", "Needed for Lite dictation. About 120 MB of memory in use; Apache-2.0.", true),
        new("vosk-hi", LiteHi, "vosk-model-small-hi-0.22", "https://alphacephei.com/vosk/models/vosk-model-small-hi-0.22.zip",
            43, "Lite voice - Hindi", "Optional. Writes what is said in Hindi script; Apache-2.0.", true),
    ];

    private readonly ILogger<AiModelStore> log;
    private readonly IHttpClientFactory http;
    private readonly ConcurrentDictionary<string, Download> downloads = new();
    private (DateTime Stamp, Dictionary<string, string> Map) active = (DateTime.MinValue, new());

    /// <summary>Raised when the active model of a kind changes (the services unload the old one).</summary>
    public event Action<string>? ActiveChanged;

    public string Root { get; }

    public AiModelStore(IConfiguration config, IHttpClientFactory http, ILogger<AiModelStore> log)
    {
        this.http = http;
        this.log = log;
        Root = config["AiModels:Path"] is { Length: > 0 } p ? p
             : Environment.GetEnvironmentVariable("EMR_AI_MODELS_PATH") is { Length: > 0 } e ? e
             : OperatingSystem.IsWindows() ? @"C:\eCare360\AiModels"
             : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "eCare360", "AiModels");
    }

    public static AiModelInfo? Find(string? key) => Catalogue.FirstOrDefault(m => m.Key == key);
    public string PathOf(AiModelInfo m) => Path.Combine(Root, IsLite(m) ? "vosk" : m.Kind == Speech ? "whisper" : "llm", m.File);
    private static bool IsLite(AiModelInfo m) => m.Kind is LiteEn or LiteHi;

    /// <summary>The whole file is there (at least 97 % of the catalogue size; Hugging Face sizes are rounded).</summary>
    public bool IsPresent(AiModelInfo m)
    {
        if (IsLite(m)) return File.Exists(Path.Combine(PathOf(m), "am", "final.mdl")) && Directory.Exists(Path.Combine(PathOf(m), "graph"));
        var f = new FileInfo(PathOf(m));
        return f.Exists && f.Length >= m.SizeMb * 1024L * 1024L * 97 / 100;
    }

    /// <summary>The active model of a kind: the one models.json names if its file is there, else the default, else any
    /// model of that kind that is there; null when none is installed.</summary>
    public AiModelInfo? Active(string kind)
    {
        var chosen = Find(ActiveMap().GetValueOrDefault(kind));
        if (chosen != null && chosen.Kind == kind && IsPresent(chosen)) return chosen;
        return Catalogue.Where(m => m.Kind == kind && IsPresent(m)).OrderByDescending(m => m.IsDefault).FirstOrDefault();
    }

    private string ActivePath => Path.Combine(Root, "models.json");

    private Dictionary<string, string> ActiveMap()
    {
        try
        {
            var f = new FileInfo(ActivePath);
            if (!f.Exists) return new();
            if (f.LastWriteTimeUtc == active.Stamp) return active.Map;
            // share Delete too: on Windows another instance may replace the file while this one reads it
            using var stream = new FileStream(f.FullName, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            var map = JsonSerializer.Deserialize<Dictionary<string, string>>(stream) ?? new();
            active = (f.LastWriteTimeUtc, map);
            return map;
        }
        catch (Exception ex) { log.LogWarning(ex, "AI models: {Path} could not be read", ActivePath); return active.Map; }
    }

    /// <summary>Makes a model the active one of its kind for every instance on this server.</summary>
    public void SetActive(AiModelInfo m)
    {
        if (!IsPresent(m)) throw new InvalidOperationException($"{m.Label} is not downloaded yet.");
        Directory.CreateDirectory(Root);
        var map = new Dictionary<string, string>(ActiveMap()) { [m.Kind] = m.Key };
        var tmp = ActivePath + "." + Environment.ProcessId + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(map, new JsonSerializerOptions { WriteIndented = true }));
        for (var attempt = 1; ; attempt++)
        {
            try { File.Move(tmp, ActivePath, true); break; }
            catch (IOException) when (attempt < 10) { Thread.Sleep(100); }   // Windows: another instance is reading it
        }
        ActiveChanged?.Invoke(m.Kind);
    }

    // ── download (from Hugging Face into the common folder, resumable) ───────────────────────────────────────────
    private sealed class Download
    {
        public long Done, Total;
        public string? Error;
        public bool Running;
    }

    /// <summary>Status of every catalogue model on this server.</summary>
    public object Status() => new
    {
        root = Root,
        models = Catalogue.Select(m =>
        {
            downloads.TryGetValue(m.Key, out var d);
            var part = new FileInfo(PathOf(m) + ".part");
            // a .part file still growing, but not by this instance: another instance on the server is downloading it
            var elsewhere = d is not { Running: true } && part.Exists && part.LastWriteTimeUtc > DateTime.UtcNow.AddSeconds(-45);
            return new
            {
                key = m.Key, kind = m.Kind, label = m.Label, note = m.Note, file = m.File, sizeMb = m.SizeMb, isDefault = m.IsDefault,
                present = IsPresent(m),
                active = Active(m.Kind)?.Key == m.Key,
                downloading = d is { Running: true } || elsewhere,
                percent = d is { Running: true, Total: > 0 } ? (int)(d.Done * 100 / d.Total)
                        : elsewhere ? (int)(part.Length * 100 / (m.SizeMb * 1024L * 1024L)) : (int?)null,
                error = d?.Error
            };
        })
    };

    /// <summary>Starts downloading a model in the background (no-op when it is there or already downloading).</summary>
    public void StartDownload(AiModelInfo m)
    {
        if (IsPresent(m)) return;
        var d = downloads.GetOrAdd(m.Key, _ => new Download());
        lock (d)
        {
            if (d.Running) return;
            d.Running = true; d.Error = null;
        }
        _ = Task.Run(async () =>
        {
            try { await DownloadAsync(m, d); }
            catch (Exception ex)
            {
                log.LogError(ex, "AI models: download of {File} failed", m.File);
                d.Error = ex is UnauthorizedAccessException
                    ? $"The server may not write to {Root}. Run Tools/AiModels/setup-ai-models.ps1 as administrator once, or give IIS_IUSRS modify rights on that folder."
                    : ex is IOException && ex.Message.Contains("being used", StringComparison.OrdinalIgnoreCase)
                        ? "Another instance on this server is downloading this model. It will be ready for all instances when that finishes."
                        : "The download failed: " + ex.Message;
            }
            finally { d.Running = false; }
        });
    }

    private async Task DownloadAsync(AiModelInfo m, Download d)
    {
        var target = PathOf(m);
        Directory.CreateDirectory(Path.GetDirectoryName(target)!);
        var partPath = target + ".part";
        // FileShare.None: one downloader per file on the whole server, whichever instance started first
        await using (var part = new FileStream(partPath, FileMode.OpenOrCreate, FileAccess.Write, FileShare.None, 1 << 20, useAsync: true))
        {
            part.Seek(0, SeekOrigin.End);
            var client = http.CreateClient("AiModels");
            client.Timeout = Timeout.InfiniteTimeSpan;
            using var req = new HttpRequestMessage(HttpMethod.Get, m.Url);
            req.Headers.UserAgent.ParseAdd("eCare360-AiModels/1.0");
            if (part.Length > 0) req.Headers.Range = new System.Net.Http.Headers.RangeHeaderValue(part.Length, null);
            using var res = await client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead);
            if (res.StatusCode == System.Net.HttpStatusCode.OK && part.Length > 0) { part.SetLength(0); part.Seek(0, SeekOrigin.Begin); }   // no resume: start over
            res.EnsureSuccessStatusCode();
            d.Total = part.Length + (res.Content.Headers.ContentLength ?? m.SizeMb * 1024L * 1024L);
            d.Done = part.Length;
            await using var src = await res.Content.ReadAsStreamAsync();
            var buf = new byte[1 << 20];
            int n;
            while ((n = await src.ReadAsync(buf)) > 0)
            {
                await part.WriteAsync(buf.AsMemory(0, n));
                d.Done += n;
            }
        }
        if (IsLite(m))
        {
            // unpacked beside the target and moved in one step, so a half-unpacked model is never used
            var temp = target + ".unpack";
            if (Directory.Exists(temp)) Directory.Delete(temp, true);
            System.IO.Compression.ZipFile.ExtractToDirectory(partPath, temp);
            if (Directory.Exists(target)) Directory.Delete(target, true);
            Directory.Move(Path.Combine(temp, m.File), target);
            Directory.Delete(temp, true);
            File.Delete(partPath);
        }
        else File.Move(partPath, target, true);
        log.LogInformation("AI models: {File} downloaded to {Root}", m.File, Root);
        if (Find(ActiveMap().GetValueOrDefault(m.Kind)) is null) SetActive(m);   // the first model of its kind becomes the active one
    }
}
