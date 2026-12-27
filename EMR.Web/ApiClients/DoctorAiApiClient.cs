using System.Net.Http.Headers;
using System.Text;

namespace EMR.Web.ApiClients;

/// <summary>EMR.Api's answer passed through as it is ({ success, message, data }), with its HTTP status.</summary>
public sealed record ApiPassThrough(int Status, string Json);

/// <summary>
/// Voice dictation and the Doctor AI assistant on EMR.Api (api/ai/..., DOCTOR_AI_VOICE_PLAN.md). A thin pass-through:
/// the consultation popup reads EMR.Api's JSON directly, so the shapes live in one place (EMR.Api).
/// </summary>
public interface IDoctorAiApiClient
{
    Task<ApiPassThrough> GetAsync(string path, CancellationToken ct);
    Task<ApiPassThrough> PostJsonAsync(string path, string json, CancellationToken ct);
    Task<ApiPassThrough> TranscribeAsync(IFormFile audio, string? language, string? prompt, CancellationToken ct);
}

public sealed class DoctorAiApiClient(IHttpClientFactory factory, ILogger<DoctorAiApiClient> log) : IDoctorAiApiClient
{
    private HttpClient Client => factory.CreateClient("EmrApiAi");      // 3-minute limit (Program.cs)

    public Task<ApiPassThrough> GetAsync(string path, CancellationToken ct) =>
        SendAsync(() => new HttpRequestMessage(HttpMethod.Get, path), ct);

    public Task<ApiPassThrough> PostJsonAsync(string path, string json, CancellationToken ct) =>
        SendAsync(() => new HttpRequestMessage(HttpMethod.Post, path) { Content = new StringContent(json, Encoding.UTF8, "application/json") }, ct);

    public async Task<ApiPassThrough> TranscribeAsync(IFormFile audio, string? language, string? prompt, CancellationToken ct)
    {
        using var ms = new MemoryStream();
        await audio.CopyToAsync(ms, ct);
        var bytes = ms.ToArray();
        return await SendAsync(() =>
        {
            var form = new MultipartFormDataContent();
            var part = new ByteArrayContent(bytes);
            part.Headers.ContentType = new MediaTypeHeaderValue("audio/wav");
            form.Add(part, "audio", "phrase.wav");
            if (!string.IsNullOrWhiteSpace(language)) form.Add(new StringContent(language), "language");
            if (!string.IsNullOrWhiteSpace(prompt)) form.Add(new StringContent(prompt), "prompt");
            return new HttpRequestMessage(HttpMethod.Post, "api/ai/voice/transcribe") { Content = form };
        }, ct);
    }

    private async Task<ApiPassThrough> SendAsync(Func<HttpRequestMessage> build, CancellationToken ct)
    {
        try
        {
            using var req = build();
            using var res = await Client.SendAsync(req, ct);
            var json = await res.Content.ReadAsStringAsync(ct);
            if (string.IsNullOrWhiteSpace(json) || json.TrimStart()[0] != '{')
                json = Fail(res.IsSuccessStatusCode ? "The assistant sent no answer." : $"The assistant is not available ({(int)res.StatusCode}).");
            return new ApiPassThrough((int)res.StatusCode, json);
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException && !ct.IsCancellationRequested)
        {
            log.LogWarning(ex, "Doctor AI: EMR.Api call failed");
            return new ApiPassThrough(200, Fail(ex is TaskCanceledException
                ? "The assistant took too long on this server. Try again."
                : "The assistant is not reachable right now."));
        }
    }

    private static string Fail(string message) =>
        System.Text.Json.JsonSerializer.Serialize(new { success = false, message });
}
