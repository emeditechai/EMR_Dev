namespace EMR.Api.Services.DoctorAi;

// Shared by EMR.Api and EMR.AiServer (linked into EMR.AiServer.csproj): what crosses the MCP boundary.

/// <summary>One transcribed phrase. <paramref name="Heard"/>: for Hindi / Bengali, what was heard in its own script
/// (shown under the field so the doctor can check the English).</summary>
public sealed record SpeechResult(string Text, string Model, long Ms, string? Heard = null, string? Language = null);

/// <summary>One answer of the language model (<c>generate_text</c>). LoadMs: time spent loading the model first.</summary>
public sealed record LlmResult(string Text, string Model, long Ms, long LoadMs);

/// <summary>The AI server's state, from its <c>ai_status</c> tool: speech (ActiveModel …) and the language model (Llm…).</summary>
public sealed record AiServerStatus(string Version, string? ActiveModel, bool Loaded, int Busy, int Slots, long Served, string ModelsRoot,
    string? Problem, string? LlmModel = null, bool LlmLoaded = false, bool LlmBusy = false, int Cores = 0);

/// <summary>The AI feature cannot run here now (model not installed, switched off); the message is for the user.</summary>
public sealed class AiUnavailableException(string message) : Exception(message);

/// <summary>Every slot is taken by other requests; the message is for the user.</summary>
public sealed class AiBusyException(string message) : Exception(message);

public static class AiServerDefaults
{
    /// <summary>The AI server on the same machine (its IIS site listens on 127.0.0.1:5290; no appsettings change needed).</summary>
    public const string Url = "http://127.0.0.1:5290/mcp";
    public const string KeyHeader = "X-AiServer-Key";
    public const string TranscribeTool = "transcribe_audio", GenerateTool = "generate_text", WarmTool = "warm_model", StatusTool = "ai_status";
}
