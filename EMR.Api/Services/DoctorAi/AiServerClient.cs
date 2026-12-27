using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace EMR.Api.Services.DoctorAi;

/// <summary>
/// The server's one AI server (EMR.AiServer, an MCP server, DOCTOR_AI_VOICE_PLAN.md): speech for voice dictation and the
/// language model for the Doctor AI suggestions and the Hindi / Bengali translation. The models sit in memory once for
/// Dev, SIT, Nova … on the same machine instead of in every EMR.Api.
/// The calls are MCP <c>tools/call</c> over Streamable HTTP (JSON-RPC 2.0; the server is stateless, so no session),
/// spoken here directly with HttpClient (a small client; the MCP client SDK's .NET 11 packages are kept out of EMR.Api).
/// <c>AiServer:Url</c> (default http://127.0.0.1:5290/mcp, so the IIS server needs no appsettings change) and an
/// optional <c>AiServer:Key</c> sent as the X-AiServer-Key header.
/// </summary>
public sealed class AiServerClient(IConfiguration config, IHttpClientFactory http, ILogger<AiServerClient> log)
{
    private const string ProtocolVersion = "2025-06-18";
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private long nextId;

    public string Url { get; } = config["AiServer:Url"] is { Length: > 0 } u ? u : AiServerDefaults.Url;

    // shown under the field, in the assistant and in Hospital Settings: on the Windows server it is an IIS site; on a
    // developer's Mac / Linux machine EMR.AiServer is started by hand
    private static readonly string NotRunning = OperatingSystem.IsWindows()
        ? "The AI server is not running. Ask the administrator to start the \"eCare360 AI Server\" site in IIS (Tools/AiModels/setup-ai-models.ps1 creates it)."
        : "The AI server is not running. Start it on this computer: dotnet run --project EMR.AiServer";

    public async Task<SpeechResult> TranscribeAsync(byte[] wav, string? language, string? prompt, CancellationToken ct, bool translate = true) =>
        (await CallAsync(AiServerDefaults.TranscribeTool, new JsonObject
        {
            ["audioBase64"] = Convert.ToBase64String(wav),
            ["language"] = language,
            ["prompt"] = prompt,
            ["translate"] = translate
        }, TimeSpan.FromSeconds(120), ct)).Deserialize<SpeechResult>(Json) ?? new SpeechResult("", "", 0);

    /// <summary>
    /// One answer of the server's language model. <paramref name="onText"/> sees the answer so far while it is written
    /// (from the tool's progress notifications); <paramref name="waitSeconds"/>: how long to queue behind other answers.
    /// </summary>
    public async Task<LlmResult> GenerateAsync(string system, string prompt, string? grammar, int maxTokens, float temperature, CancellationToken ct,
        Action<string>? onText = null, int waitSeconds = 60)
    {
        var arguments = new JsonObject
        {
            ["system"] = system,
            ["prompt"] = prompt,
            ["grammar"] = grammar,
            ["maxTokens"] = maxTokens,
            ["temperature"] = temperature,
            ["waitSeconds"] = waitSeconds
        };
        // the wait in the queue plus the answer itself (a 4B model writes a few tokens a second on a small server)
        var timeout = TimeSpan.FromSeconds(waitSeconds + 30 + maxTokens / 2);
        var text = new StringBuilder();
        var result = await CallAsync(AiServerDefaults.GenerateTool, arguments, timeout, ct,
            onText == null ? null : delta => { text.Append(delta); onText(text.ToString()); });
        return result.Deserialize<LlmResult>(Json) ?? throw new AiUnavailableException("The AI server sent an empty answer.");
    }

    /// <summary>Asks the server to load the language model and read <paramref name="system"/> in the background. Silent.</summary>
    public async Task WarmAsync(string system, CancellationToken ct)
    {
        try { await CallAsync(AiServerDefaults.WarmTool, new JsonObject { ["system"] = system }, TimeSpan.FromSeconds(5), ct); }
        catch (Exception ex) when (ex is AiUnavailableException or AiBusyException or OperationCanceledException) { log.LogDebug(ex, "AI warm-up skipped"); }
    }

    /// <summary>The AI server's state, or null with the reason when it cannot be reached.</summary>
    public async Task<(AiServerStatus? Status, string? Error)> StatusAsync(CancellationToken ct)
    {
        try { return ((await CallAsync(AiServerDefaults.StatusTool, new JsonObject(), TimeSpan.FromSeconds(5), ct)).Deserialize<AiServerStatus>(Json), null); }
        catch (Exception ex) when (ex is AiUnavailableException or AiBusyException) { return (null, ex.Message); }
    }

    /// <summary>One MCP tools/call; returns the tool's structured result. With <paramref name="onProgress"/>, asks for
    /// progress notifications and hands each one's message to it as the server streams them.</summary>
    private async Task<JsonNode> CallAsync(string tool, JsonObject arguments, TimeSpan timeout, CancellationToken ct, Action<string>? onProgress = null)
    {
        var id = Interlocked.Increment(ref nextId);
        var parameters = new JsonObject { ["name"] = tool, ["arguments"] = arguments };
        if (onProgress != null) parameters["_meta"] = new JsonObject { ["progressToken"] = $"p{id}" };
        var body = new JsonObject { ["jsonrpc"] = "2.0", ["id"] = id, ["method"] = "tools/call", ["params"] = parameters };
        using var req = new HttpRequestMessage(HttpMethod.Post, Url) { Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json") };
        req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("text/event-stream"));
        req.Headers.Add("MCP-Protocol-Version", ProtocolVersion);
        if (config["AiServer:Key"] is { Length: > 0 } key) req.Headers.Add(AiServerDefaults.KeyHeader, key);

        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(timeout);
        string text;
        try
        {
            using var res = await http.CreateClient("AiServer").SendAsync(req, HttpCompletionOption.ResponseHeadersRead, cts.Token);
            if (res.StatusCode == System.Net.HttpStatusCode.Unauthorized)
                throw new AiUnavailableException("The AI server refused EMR.Api: AiServer:Key differs between EMR.Api and EMR.AiServer.");
            res.EnsureSuccessStatusCode();
            text = res.Content.Headers.ContentType?.MediaType == "text/event-stream"
                ? await ReadEventsAsync(await res.Content.ReadAsStreamAsync(cts.Token), id, onProgress, cts.Token)
                : await res.Content.ReadAsStringAsync(cts.Token);
        }
        catch (Exception ex) when (ex is HttpRequestException || ex is OperationCanceledException && !ct.IsCancellationRequested)
        {
            log.LogWarning(ex, "AI server {Url}: {Tool} failed", Url, tool);
            throw new AiUnavailableException(ex is HttpRequestException ? NotRunning
                : tool == AiServerDefaults.TranscribeTool ? "The AI server did not answer in time. Speak again." : "The AI server did not answer in time. Try again.");
        }

        var reply = JsonNode.Parse(text) ?? throw new AiUnavailableException("The AI server sent an empty answer.");
        if (reply["error"] is { } error)
            throw new AiUnavailableException("The AI server could not do this: " + (string?)error["message"]);
        var result = reply["result"] ?? throw new AiUnavailableException("The AI server sent no result.");
        var firstText = result["content"]?.AsArray().FirstOrDefault(c => (string?)c?["type"] == "text")?["text"]?.GetValue<string>();
        if (result["isError"]?.GetValue<bool>() == true)
        {
            var message = firstText ?? "The AI server could not do this.";
            if (message.StartsWith("BUSY: ", StringComparison.Ordinal)) throw new AiBusyException(message[6..]);
            throw new AiUnavailableException(message);
        }
        return result["structuredContent"]
            ?? (firstText != null ? JsonNode.Parse(firstText) : null)
            ?? throw new AiUnavailableException("The AI server sent no result.");
    }

    /// <summary>Reads Server-Sent Events ("event: message" / "data: {...}") as they arrive: progress notifications go to
    /// <paramref name="onProgress"/>; returns the JSON-RPC response with this id.</summary>
    private static async Task<string> ReadEventsAsync(Stream stream, long id, Action<string>? onProgress, CancellationToken ct)
    {
        using var reader = new StreamReader(stream, Encoding.UTF8);
        var data = new StringBuilder();
        while (await reader.ReadLineAsync(ct) is { } line)
        {
            if (line.StartsWith("data:", StringComparison.Ordinal)) { data.Append(line.AsSpan(5).TrimStart()); continue; }
            if (line.Length > 0 || data.Length == 0) continue;
            // a blank line ends one event
            var json = data.ToString();
            data.Clear();
            JsonObject? msg;
            try { msg = JsonNode.Parse(json) as JsonObject; }
            catch (JsonException) { continue; }
            if (msg == null) continue;
            if (msg["id"] is { } mid && mid.ToString() == id.ToString()) return json;
            if ((string?)msg["method"] == "notifications/progress" && (string?)msg["params"]?["message"] is { Length: > 0 } delta) onProgress?.Invoke(delta);
        }
        if (data.Length > 0 && JsonNode.Parse(data.ToString()) is JsonObject last && last["id"]?.ToString() == id.ToString()) return data.ToString();
        throw new AiUnavailableException("The AI server's answer could not be read.");
    }
}
