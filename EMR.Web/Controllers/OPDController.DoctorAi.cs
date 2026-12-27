using System.Text.Json.Nodes;
using EMR.Shared.Security;
using EMR.Web.ApiClients;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>
/// Voice dictation and the Doctor AI assistant in the EMR consultation popup of the Doctor Dashboard
/// (DOCTOR_AI_VOICE_PLAN.md). Whoever may open the Doctor Dashboard may use them; a doctor only for the patients in
/// their own queue, and always as themselves (administrators: any doctor) - the same rules as the consultation itself.
/// </summary>
public partial class OPDController
{
    private const string DoctorDashboardPage = "OPD.DOCTORDASHBOARD";

    private ContentResult PassThrough(ApiPassThrough r) =>
        new() { Content = r.Json, ContentType = "application/json", StatusCode = r.Status is >= 200 and < 600 ? r.Status : 200 };

    private ContentResult AiFail(string message) =>
        new() { Content = System.Text.Json.JsonSerializer.Serialize(new { success = false, message }), ContentType = "application/json", StatusCode = 200 };

    /// <summary>The doctor the request may act as for this visit, or null when the visit is not theirs.</summary>
    private async Task<int?> AiDoctorForAsync(int opdServiceId, int doctorId)
    {
        if (opdServiceId <= 0 || !await MayWorkOnBookingAsync(opdServiceId)) return null;
        if (await administratorCheck.IsSuperAdminOrAdministratorAsync(HttpContext)) return doctorId;
        return (await OwnDoctorAsync())?.DoctorId;
    }

    /// <summary>One spoken phrase (16 kHz mono WAV from the browser) to text for an EMR field.</summary>
    [HttpPost, ValidateAntiForgeryToken, RequiresPermission(DoctorDashboardPage)]
    [RequestSizeLimit(4_000_000)]
    public async Task<IActionResult> AiTranscribe(IFormFile? audio, string? language, string? prompt, CancellationToken ct)
    {
        if (audio is null || audio.Length < 44) return AiFail("No audio was received.");
        return PassThrough(await doctorAiApi.TranscribeAsync(audio, language, prompt, ct));
    }

    [HttpGet, RequiresPermission(DoctorDashboardPage)]
    public async Task<IActionResult> AiContext(int opdServiceId, int doctorId, CancellationToken ct)
    {
        if (await AiDoctorForAsync(opdServiceId, doctorId) is not { } asDoctor) return AiFail("This patient is not in your queue.");
        return PassThrough(await doctorAiApi.GetAsync($"api/ai/doctor/context?opdServiceId={opdServiceId}&doctorId={asDoctor}", ct));
    }

    [HttpPost, ValidateAntiForgeryToken, RequiresPermission(DoctorDashboardPage)]
    public Task<IActionResult> AiHabits(CancellationToken ct) => AiVisitCallAsync("api/ai/doctor/habits", ct);

    [HttpPost, ValidateAntiForgeryToken, RequiresPermission(DoctorDashboardPage)]
    public Task<IActionResult> AiSuggest(CancellationToken ct) => AiVisitCallAsync("api/ai/doctor/suggest", ct);

    /// <summary>Starts the suggestions as a job; the popup then checks on it with <see cref="AiSuggestState"/>.</summary>
    [HttpPost, ValidateAntiForgeryToken, RequiresPermission(DoctorDashboardPage)]
    public Task<IActionResult> AiSuggestStart(CancellationToken ct) => AiVisitCallAsync("api/ai/doctor/suggest/start", ct);

    /// <summary>The job's state; EMR.Api answers only the user who started it.</summary>
    [HttpGet, RequiresPermission(DoctorDashboardPage)]
    public async Task<IActionResult> AiSuggestState(string? jobId, CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(jobId) || jobId.Length > 64 || !jobId.All(char.IsLetterOrDigit)) return AiFail("Ask for suggestions again.");
        return PassThrough(await doctorAiApi.GetAsync($"api/ai/doctor/suggest/{jobId}", ct));
    }

    /// <summary>The popup opened: the AI server gets the model ready while the doctor writes.</summary>
    [HttpPost, ValidateAntiForgeryToken, RequiresPermission(DoctorDashboardPage)]
    public Task<IActionResult> AiWarm(CancellationToken ct) => AiVisitCallAsync("api/ai/doctor/warm", ct);

    /// <summary>A suggestion the doctor added or dismissed (the audit of SQLScripts/2714).</summary>
    [HttpPost, ValidateAntiForgeryToken, RequiresPermission(DoctorDashboardPage)]
    public async Task<IActionResult> AiAction(CancellationToken ct)
    {
        var body = await ReadJsonAsync(ct);
        if (body is null) return AiFail("Nothing to record.");
        var opd = (int?)body["opdServiceId"] ?? 0;
        if (await AiDoctorForAsync(opd, (int?)body["doctorId"] ?? 0) is not { } asDoctor) return AiFail("This patient is not in your queue.");
        body["doctorId"] = asDoctor;
        return PassThrough(await doctorAiApi.PostJsonAsync("api/ai/doctor/action", body.ToJsonString(), ct));
    }

    // the visit body ({ opdServiceId, doctorId, complaint, … }) with the doctor fixed to whom the request may act as
    private async Task<IActionResult> AiVisitCallAsync(string path, CancellationToken ct)
    {
        var body = await ReadJsonAsync(ct);
        if (body is null) return AiFail("Nothing to look at yet.");
        var opd = (int?)body["opdServiceId"] ?? 0;
        if (await AiDoctorForAsync(opd, (int?)body["doctorId"] ?? 0) is not { } asDoctor) return AiFail("This patient is not in your queue.");
        body["doctorId"] = asDoctor;
        return PassThrough(await doctorAiApi.PostJsonAsync(path, body.ToJsonString(), ct));
    }

    private async Task<JsonObject?> ReadJsonAsync(CancellationToken ct)
    {
        try { return await System.Text.Json.JsonSerializer.DeserializeAsync<JsonObject>(Request.Body, cancellationToken: ct); }
        catch (System.Text.Json.JsonException) { return null; }
    }
}
