using System.ComponentModel;
using System.Diagnostics;
using EMR.Api.Services.DoctorAi;
using ModelContextProtocol;
using ModelContextProtocol.Server;

namespace EMR.AiServer;

/// <summary>
/// The MCP tools of the eCare360 AI server: speech (Whisper) and the language model (GGUF through LLamaSharp), one copy
/// of each per server for every EMR instance. Any MCP client may call them; EMR.Api does for voice dictation, the
/// Hindi / Bengali translation and the Doctor AI suggestions.
/// </summary>
[McpServerToolType]
public sealed class AiTools(SpeechService speech, LlmService llm, ILogger<AiTools> log)
{
    public static readonly string Version = typeof(AiTools).Assembly.GetName().Version?.ToString(3) ?? "1.0.0";

    [McpServerTool(Name = AiServerDefaults.TranscribeTool, ReadOnly = true, Idempotent = true, OpenWorld = false, UseStructuredContent = true)]
    [Description("Transcribes one spoken phrase to English text with the local Whisper model. Hindi and Bengali speech is translated to English.")]
    public async Task<SpeechResult> TranscribeAudio(
        [Description("The phrase as base64 of a 16 kHz mono 16-bit PCM WAV file, at most about 30 seconds.")] string audioBase64,
        [Description("The spoken language: en, hi or bn. Default en.")] string? language = null,
        [Description("Words that help the spelling, such as the form field's name and medical terms.")] string? prompt = null,
        [Description("For hi / bn: true = Whisper translates to English (default); false = text in the spoken language's script.")] bool translate = true,
        CancellationToken cancellationToken = default)
    {
        byte[] wav;
        try { wav = Convert.FromBase64String(audioBase64); }
        catch (FormatException) { throw new McpException("The audio is not valid base64."); }
        if (!IsSpeechWav(wav)) throw new McpException("The audio must be a 16 kHz mono 16-bit PCM WAV file.");
        if (wav.Length > 4_000_000) throw new McpException("The phrase is too long: send at most about 30 seconds.");
        try { return await speech.TranscribeAsync(wav, language, prompt, cancellationToken, translate); }
        catch (Exception ex) when (ex is not (OperationCanceledException or McpException)) { throw Fail(ex, "transcribe_audio", "The speech engine failed on this phrase. Speak again."); }
    }

    [McpServerTool(Name = AiServerDefaults.GenerateTool, ReadOnly = true, Idempotent = true, OpenWorld = false, UseStructuredContent = true)]
    [Description("Answers with the local language model: a system and a user message through the model's chat template, optionally held to a "
        + "GBNF grammar. While it writes, progress notifications carry the new text in their message (send a progressToken to get them). "
        + "One answer runs at a time on the server; others wait up to waitSeconds.")]
    public async Task<LlmResult> GenerateText(
        [Description("The system message (instructions).")] string system,
        [Description("The user message.")] string prompt,
        [Description("Optional GBNF grammar (root rule 'root') the answer must follow, e.g. JSON of a fixed shape.")] string? grammar = null,
        [Description("The longest answer in tokens, 1 to 2048. Default 512.")] int maxTokens = 512,
        [Description("0 = always the most likely words (default); higher = more varied.")] float temperature = 0f,
        [Description("How long to wait behind other answers before giving up as busy, 1 to 600 seconds. Default 60.")] int waitSeconds = 60,
        IProgress<ProgressNotificationValue>? progress = null,
        CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(system) || string.IsNullOrWhiteSpace(prompt)) throw new McpException("Both the system and the user message are needed.");
        var sent = 0;
        var tokens = 0;
        var clock = Stopwatch.StartNew();
        void OnText(string text)
        {
            tokens++;
            // the new text about every quarter second: enough to show parts early without a notification per token
            if (progress == null || clock.ElapsedMilliseconds < 250 || text.Length <= sent) return;
            progress.Report(new ProgressNotificationValue { Progress = tokens, Message = text[sent..] });
            sent = text.Length;
            clock.Restart();
        }
        try
        {
            return await llm.CompleteAsync(system, prompt, string.IsNullOrWhiteSpace(grammar) ? null : grammar, Math.Clamp(maxTokens, 1, 2048),
                Math.Clamp(temperature, 0f, 2f), cancellationToken, OnText, TimeSpan.FromSeconds(Math.Clamp(waitSeconds, 1, 600)));
        }
        catch (Exception ex) when (ex is not (OperationCanceledException or McpException)) { throw Fail(ex, "generate_text", "The language model failed on this request. Try again."); }
    }

    [McpServerTool(Name = AiServerDefaults.WarmTool, Idempotent = true, OpenWorld = false, UseStructuredContent = true)]
    [Description("Loads the language model and reads the given system message into its cache in the background, so the next generate_text "
        + "with the same system message starts sooner. Returns at once; does nothing when the model is busy or not installed.")]
    public AiServerStatus WarmModel([Description("The system message the next requests will use.")] string system)
    {
        if (!string.IsNullOrWhiteSpace(system)) llm.Warm(system);
        return AiStatus();
    }

    [McpServerTool(Name = AiServerDefaults.StatusTool, ReadOnly = true, Idempotent = true, OpenWorld = false, UseStructuredContent = true)]
    [Description("The AI server's state: speech model, language model, loaded or not, busy, phrases served, model folder, cores and any setup problem.")]
    public AiServerStatus AiStatus() => Status(speech, llm);

    public static AiServerStatus Status(SpeechService speech, LlmService llm) =>
        speech.Status(Version) with { LlmModel = llm.ActiveLabel, LlmLoaded = llm.IsLoaded, LlmBusy = llm.IsBusy };

    // busy and not-set-up messages go to the doctor as they are; anything else is logged and said plainly
    private McpException Fail(Exception ex, string tool, string plain) => ex switch
    {
        AiBusyException => new McpException("BUSY: " + ex.Message),
        AiUnavailableException => new McpException(ex.Message),
        _ => Logged(ex, tool, plain)
    };

    private McpException Logged(Exception ex, string tool, string plain)
    {
        log.LogError(ex, "{Tool} failed", tool);
        return new McpException(plain);
    }

    private static bool IsSpeechWav(byte[] b) =>
        b.Length > 44 && b[0] == 'R' && b[1] == 'I' && b[2] == 'F' && b[3] == 'F' && b[8] == 'W' && b[9] == 'A' && b[10] == 'V' && b[11] == 'E'
        && BitConverter.ToInt16(b, 22) == 1 && BitConverter.ToInt32(b, 24) == 16000 && BitConverter.ToInt16(b, 34) == 16;
}
