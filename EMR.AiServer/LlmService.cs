using System.Diagnostics;
using System.Text;
using LLama;
using LLama.Common;
using LLama.Exceptions;
using LLama.Native;
using LLama.Sampling;

using EMR.Api.Services.DoctorAi;

namespace EMR.AiServer;

/// <summary>
/// The language model of the AI server (DOCTOR_AI_VOICE_PLAN.md §3), shared by every EMR.Api on this server:
/// LLamaSharp (llama.cpp) with the active GGUF model of the common model folder. Loads on first use, unloads after 30
/// minutes without use; one answer at a time (a CPU runs one well, not two) - the others queue.
/// Speed on small servers: one context stays open and keeps the start of the last prompt (the fixed instructions) in its
/// cache, so the next answer reads only what is new - about half the prompt time; <see cref="Warm"/> loads the model and
/// reads the instructions while the doctor is still writing.
/// </summary>
public sealed class LlmService : IDisposable
{
    private static readonly TimeSpan Idle = TimeSpan.FromMinutes(30);
    private const uint ContextSize = 3072;

    private readonly AiModelStore store;
    private readonly ILogger<LlmService> log;
    private readonly int threads;
    private readonly SemaphoreSlim gate = new(1, 1);
    private readonly Timer timer;
    private LLamaWeights? weights;
    private ModelParams? parameters;
    private LLamaContext? context;                       // open while the model is loaded
    private readonly List<LLamaToken> cached = [];       // the tokens in the context's cache, in order
    private readonly LLamaBatch batch = new();
    private string? loadedPath;
    private DateTime lastUse = DateTime.UtcNow;

    private static int nativeConfigured;

    public LlmService(AiModelStore store, IConfiguration config, ILogger<LlmService> log)
    {
        this.store = store;
        this.log = log;
        threads = Math.Clamp(config.GetValue("Llm:Threads", Environment.ProcessorCount / 2), 2, 32);
        timer = new Timer(_ => UnloadIfIdle(), null, 60_000, 60_000);
    }

    // before the first native call: llama.cpp's own log only for warnings and errors (it is very chatty)
    private void ConfigureNative()
    {
        if (Interlocked.Exchange(ref nativeConfigured, 1) == 1) return;
        try
        {
            NativeLibraryConfig.All.WithLogCallback((level, message) =>
            {
                // its warnings are routine (context smaller than trained, kernels skipped): Debug; its errors: Warning
                if (level is LLamaLogLevel.Warning or LLamaLogLevel.Error && !string.IsNullOrWhiteSpace(message))
                    log.Log(level == LLamaLogLevel.Error ? LogLevel.Warning : LogLevel.Debug, "llama.cpp: {Message}", message.Trim());
            });
        }
        catch (Exception ex) { log.LogDebug(ex, "llama.cpp log callback not set"); }
    }

    public bool IsLoaded => weights != null;
    public bool IsBusy => gate.CurrentCount == 0;
    public string? ActiveLabel => store.Active(AiModelStore.Llm)?.Label;

    /// <summary>One answer: a system and a user message through the model's own chat template, optionally held to a
    /// GBNF grammar (JSON of a fixed shape). <paramref name="onText"/> sees the answer so far after every token (for
    /// showing parts early); <paramref name="wait"/> is how long to queue behind another answer (default 60 s).</summary>
    public async Task<LlmResult> CompleteAsync(string system, string user, string? gbnf, int maxTokens, float temperature, CancellationToken ct,
        Action<string>? onText = null, TimeSpan? wait = null)
    {
        var model = ActiveModel();
        if (!await gate.WaitAsync(wait ?? TimeSpan.FromSeconds(60), ct))
            throw new AiBusyException("The Doctor AI assistant is answering another doctor right now. Try again in a moment.");
        var sw = Stopwatch.StartNew();
        try
        {
            var loadMs = await EnsureLoadedAsync(store.PathOf(model), ct);
            var pipeline = new DefaultSamplingPipeline
            {
                Temperature = temperature,
                TopP = 0.9f,
                RepeatPenalty = 1.05f,
                Grammar = gbnf == null ? null : new Grammar(gbnf, "root")
            };
            var ctx = context!;
            var nPast = await PrefillAsync(Prompt(system, user), ct);
            var decoder = new StreamingTokenDecoder(ctx);
            var text = new StringBuilder();
            for (var i = 0; i < maxTokens && nPast < ContextSize - 1; i++)
            {
                ct.ThrowIfCancellationRequested();
                var token = pipeline.Sample(ctx.NativeHandle, batch.TokenCount - 1);
                if (token.IsEndOfGeneration(weights!.Vocab)) break;
                decoder.Add(token);
                text.Append(decoder.Read());
                onText?.Invoke(text.ToString());
                batch.Clear();
                batch.Add(token, nPast++, LLamaSeqId.Zero, true);
                await DecodeOrResetAsync(ct);
                cached.Add(token);
            }
            return new LlmResult(text.ToString().Trim(), model.Label, sw.ElapsedMilliseconds, loadMs);
        }
        catch
        {
            ResetCache();         // an answer cut off half-way: start the next one from an empty cache
            throw;
        }
        finally
        {
            lastUse = DateTime.UtcNow;
            gate.Release();
        }
    }

    /// <summary>
    /// Loads the model and reads <paramref name="system"/> into the cache in the background, so the doctor's first
    /// request does not wait for either. Does nothing when the model is busy or not installed; never fails loudly.
    /// </summary>
    public void Warm(string system)
    {
        if (store.Active(AiModelStore.Llm) is not { } model || AiRuntime.Problem() != null || !gate.Wait(0)) return;
        _ = Task.Run(async () =>
        {
            try
            {
                await EnsureLoadedAsync(store.PathOf(model), CancellationToken.None);
                await PrefillAsync(Prompt(system, ""), CancellationToken.None);
            }
            catch (Exception ex)
            {
                ResetCache();
                log.LogDebug(ex, "AI model warm-up skipped");
            }
            finally
            {
                lastUse = DateTime.UtcNow;
                gate.Release();
            }
        });
    }

    private AiModelInfo ActiveModel()
    {
        var model = store.Active(AiModelStore.Llm)
            ?? throw new AiUnavailableException("The Doctor AI assistant is not set up on this server yet: the AI model is not installed (Hospital Settings > OPD > AI models).");
        AiRuntime.EnsureCanRun();     // 64-bit app pool, Visual C++ runtime on Windows Server - before any native call
        return model;
    }

    private string Prompt(string system, string user)
    {
        var template = new LLamaTemplate(weights!) { AddAssistant = true };
        template.Add("system", system);
        template.Add("user", user);
        return Encoding.UTF8.GetString(template.Apply());
    }

    /// <summary>Reads the prompt into the context, reusing the part at its start that is still in the cache; returns
    /// the position after it. Called holding the gate.</summary>
    private async Task<int> PrefillAsync(string prompt, CancellationToken ct)
    {
        var ctx = context!;
        var tokens = ctx.Tokenize(prompt, special: true);
        if (tokens.Length + 16 >= ContextSize) throw new AiUnavailableException("The visit is too long for the assistant. Shorten the notes and try again.");
        // the longest start shared with what is cached; at least the last token is read again, for its next-token scores
        var keep = 0;
        while (keep < cached.Count && keep < tokens.Length - 1 && cached[keep].Equals(tokens[keep])) keep++;
        if (keep < cached.Count) ctx.NativeHandle.MemorySequenceRemove(LLamaSeqId.Zero, keep, -1);
        cached.RemoveRange(keep, cached.Count - keep);
        var rest = tokens.Skip(keep).ToList();
        try
        {
            var (result, _, past) = await ctx.DecodeAsync(rest, LLamaSeqId.Zero, batch, keep);
            if (result != DecodeResult.Ok) throw new LLamaDecodeError(result);
            cached.AddRange(rest);
            return past;
        }
        catch
        {
            ResetCache();
            throw;
        }
    }

    private async Task DecodeOrResetAsync(CancellationToken ct)
    {
        var result = await context!.DecodeAsync(batch, ct);
        if (result != DecodeResult.Ok) throw new LLamaDecodeError(result);
    }

    private void ResetCache()
    {
        cached.Clear();
        try { context?.NativeHandle.MemoryClear(true); } catch (Exception ex) { log.LogDebug(ex, "AI cache not cleared"); }
    }

    // called holding the gate: no answer is running on the old model
    private async Task<long> EnsureLoadedAsync(string path, CancellationToken ct)
    {
        if (weights != null && context != null && loadedPath == path) return 0;
        Unload();
        var sw = Stopwatch.StartNew();
        ConfigureNative();
        try
        {
            weights = await LoadAsync(path, ct);
            context = weights.CreateContext(parameters!);
        }
        catch (Exception ex) when (AiRuntime.IsNativeLoadFailure(ex))
        {
            Unload();
            log.LogError(ex, "AI model could not load from {Path}", path);
            throw new AiUnavailableException(AiRuntime.NativeLoadMessage("AI engine"));
        }
        loadedPath = path;
        log.LogInformation("AI model loaded from {Path} in {Ms} ms", path, sw.ElapsedMilliseconds);
        return sw.ElapsedMilliseconds;
    }

    private void Unload()
    {
        cached.Clear();
        context?.Dispose();
        context = null;
        weights?.Dispose();
        weights = null;
        loadedPath = null;
    }

    private async Task<LLamaWeights> LoadAsync(string path, CancellationToken ct)
    {
        parameters = new ModelParams(path)
        {
            ContextSize = ContextSize,
            UseMemorymap = true,
            GpuLayerCount = 0,                      // CPU: Windows Server has no GPU to count on; picks AVX-512 / AVX2 / AVX / no-AVX itself
            Threads = threads,                      // half the cores (Llm:Threads): IIS, SQL Server and speech keep the rest
            BatchSize = 512
        };
        return await LLamaWeights.LoadFromFileAsync(parameters, ct);
    }

    private void UnloadIfIdle()
    {
        if (weights == null || DateTime.UtcNow - lastUse <= Idle || !gate.Wait(0)) return;
        try
        {
            Unload();
            log.LogInformation("AI model unloaded (idle)");
        }
        finally { gate.Release(); }
    }

    public void Dispose()
    {
        timer.Dispose();
        Unload();
    }
}
