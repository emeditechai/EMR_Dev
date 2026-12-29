using System.Security.Claims;
using EMR.Api.Models;
using EMR.Api.Services.DoctorAi;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Api.Controllers;

/// <summary>
/// Voice dictation and the Doctor AI assistant (DOCTOR_AI_VOICE_PLAN.md). Everything runs on this server, in its one AI
/// server (EMR.AiServer, an MCP server shared by every instance): Whisper for speech and a GGUF language model, both from
/// the common model folder. EMR.Api builds the prompts, reads the masters and keeps the audit.
/// </summary>
[ApiController]
[Route("api/ai")]
[Produces("application/json")]
public class AiController(AiServerClient ai, DictationService dictation, DoctorAiJobs jobs, AiModelStore store, IDoctorAiService doctorAi,
    ILogger<AiController> log) : ControllerBase
{
    private DoctorAiCaller? Caller()
    {
        if (!int.TryParse(User.FindFirstValue(ClaimTypes.NameIdentifier), out var userId) || userId <= 0) return null;
        if (!int.TryParse(User.FindFirstValue("BranchId"), out var branchId) || branchId <= 0) return null;
        var companyId = int.TryParse(User.FindFirstValue("CompanyId"), out var c) && c > 0 ? c : 1;
        return new DoctorAiCaller(companyId, branchId, userId);
    }

    private async Task<IActionResult> Run(Func<DoctorAiCaller, Task<IActionResult>> work)
    {
        if (Caller() is not { } c) return BadRequest(ApiResponse.Fail("The assistant needs a signed-in user with a selected branch."));
        try { return await work(c); }
        catch (AiUnavailableException ex) { return Ok(ApiResponse.Fail(ex.Message)); }
        catch (AiBusyException ex) { return StatusCode(503, ApiResponse.Fail(ex.Message)); }
        catch (OperationCanceledException) when (HttpContext.RequestAborted.IsCancellationRequested) { return new EmptyResult(); }
    }

    // ── voice ───────────────────────────────────────────────────────────────────────────────────────────────────
    /// <summary>One spoken phrase (16 kHz mono 16-bit WAV, up to about 30 s) to English text. The audio is not kept.</summary>
    [HttpPost("voice/transcribe")]
    [RequestSizeLimit(4_000_000)]
    public Task<IActionResult> Transcribe(IFormFile? audio, [FromForm] string? language, [FromForm] string? prompt) => Run(async c =>
    {
        if (audio == null || audio.Length < 44) return BadRequest(ApiResponse.Fail("No audio was received."));
        using var ms = new MemoryStream((int)audio.Length);
        await audio.CopyToAsync(ms, HttpContext.RequestAborted);
        var wav = ms.ToArray();
        if (!IsSpeechWav(wav)) return BadRequest(ApiResponse.Fail("The audio must be 16 kHz mono 16-bit WAV."));
        var result = await doctorAi.EngineAsync(c) == "LITE"
            ? await doctorAi.LiteTranscribeAsync(c, wav, language, HttpContext.RequestAborted)
            : await dictation.TranscribeAsync(wav, language, prompt, HttpContext.RequestAborted);
        return Ok(ApiResponse<SpeechResult>.Ok(result));
    });

    private static bool IsSpeechWav(byte[] b) =>
        b.Length > 44 && b[0] == 'R' && b[1] == 'I' && b[2] == 'F' && b[3] == 'F' && b[8] == 'W' && b[9] == 'A' && b[10] == 'V' && b[11] == 'E'
        && BitConverter.ToInt16(b, 22) == 1 && BitConverter.ToInt32(b, 24) == 16000 && BitConverter.ToInt16(b, 34) == 16;

    // ── Doctor AI assistant ─────────────────────────────────────────────────────────────────────────────────────
    [HttpGet("doctor/context")]
    public Task<IActionResult> Context(int opdServiceId, int doctorId) => Run(async c =>
        await doctorAi.ContextAsync(c, opdServiceId, doctorId) is { } ctx
            ? Ok(ApiResponse<DoctorAiContext>.Ok(ctx))
            : Ok(ApiResponse.Fail("This visit was not found in the selected branch.")));

    [HttpPost("doctor/habits")]
    public Task<IActionResult> Habits([FromBody] DoctorAiVisit visit) => Run(async c =>
    {
        var ctx = await doctorAi.ContextAsync(c, visit.OpdServiceId, visit.DoctorId);
        if (ctx is not { Enabled: true }) return Ok(ApiResponse.Fail("The Doctor AI assistant is switched off for this branch."));
        return Ok(ApiResponse<DoctorAiHabits>.Ok(await doctorAi.HabitsAsync(c, visit)));
    });

    [HttpPost("doctor/suggest")]
    public Task<IActionResult> Suggest([FromBody] DoctorAiVisit visit) => Run(async c =>
        Ok(ApiResponse<DoctorAiSuggestion>.Ok(await doctorAi.SuggestAsync(c, visit, HttpContext.RequestAborted))));

    /// <summary>Starts a suggestion as a job (the popup checks on it with <see cref="SuggestState"/>): no request waits
    /// for the model, so slow servers and proxy time-outs do not matter.</summary>
    [HttpPost("doctor/suggest/start")]
    public Task<IActionResult> SuggestStart([FromBody] DoctorAiVisit visit) => Run(async c =>
    {
        var ctx = await doctorAi.ContextAsync(c, visit.OpdServiceId, visit.DoctorId);
        if (ctx == null) return Ok(ApiResponse.Fail("This visit was not found in the selected branch."));
        if (!ctx.Enabled) return Ok(ApiResponse.Fail("The Doctor AI assistant is switched off for this branch (Hospital Settings > OPD)."));
        if (string.IsNullOrWhiteSpace(visit.Complaint) && string.IsNullOrWhiteSpace(visit.History) && string.IsNullOrWhiteSpace(visit.Diagnosis)
            && string.IsNullOrWhiteSpace(visit.Exam))
            return Ok(ApiResponse.Fail("Write the complaint (or a diagnosis) first, then ask for suggestions."));
        return Ok(ApiResponse<object>.Ok(new { jobId = jobs.Start(c, visit) }));
    });

    [HttpGet("doctor/suggest/{jobId}")]
    public Task<IActionResult> SuggestState(string jobId) => Run(c => Task.FromResult<IActionResult>(
        jobs.Get(c, jobId) is { } state
            ? Ok(ApiResponse<DoctorAiJobState>.Ok(state))
            : Ok(ApiResponse.Fail("These suggestions are no longer available. Ask again."))));

    /// <summary>The consultation popup opened: the AI server loads the model and reads the instructions meanwhile.</summary>
    [HttpPost("doctor/warm")]
    public Task<IActionResult> Warm([FromBody] DoctorAiVisit visit) => Run(async c =>
    {
        var ctx = await doctorAi.ContextAsync(c, visit.OpdServiceId, visit.DoctorId);
        if (ctx is { Enabled: true }) await doctorAi.WarmAsync(c, ctx.Engine, HttpContext.RequestAborted);
        return Ok(ApiResponse.Ok("ok"));
    });

    [HttpPost("doctor/action")]
    public Task<IActionResult> Action([FromBody] DoctorAiActionRequest action) => Run(async c =>
        Ok(ApiResponse<long>.Ok(await doctorAi.ActionAsync(c, action))));

    // ── the server's models (EMR.Web lets administrators only) ──────────────────────────────────────────────────
    [HttpGet("models")]
    public async Task<IActionResult> Models()
    {
        var (server, error) = await ai.StatusAsync(HttpContext.RequestAborted);
        return Ok(ApiResponse<object>.Ok(new
        {
            status = store.Status(),
            llmLoaded = server?.LlmLoaded ?? false,
            speechServer = new { url = ai.Url, running = server != null, state = server, error },
            machine = AiRuntime.Info(),
            liteProblem = LiteSpeechService.Problem()
        }));
    }

    [HttpPost("models/{key}/download")]
    public IActionResult Download(string key)
    {
        if (AiModelStore.Find(key) is not { } m) return NotFound(ApiResponse.Fail("Unknown model."));
        store.StartDownload(m);
        return Ok(ApiResponse.Ok($"{m.Label} is downloading to {store.Root}."));
    }

    [HttpPost("models/{key}/activate")]
    public IActionResult Activate(string key)
    {
        if (AiModelStore.Find(key) is not { } m) return NotFound(ApiResponse.Fail("Unknown model."));
        try { store.SetActive(m); }
        catch (Exception ex) when (ex is InvalidOperationException or IOException or UnauthorizedAccessException)
        {
            return Ok(ApiResponse.Fail(ex.Message));
        }
        return Ok(ApiResponse.Ok($"{m.Label} is now used by every instance on this server."));
    }

    /// <summary>Trains the Lite model (ML.NET) and answers a sample visit: shows the speed on this server.</summary>
    [HttpPost("models/test-lite")]
    public Task<IActionResult> TestLite() => Run(async c => Ok(ApiResponse<LlmResult>.Ok(await doctorAi.LiteTestAsync(c))));

    /// <summary>A short answer from the AI server's language model: proves it loads and shows the speed on this server.</summary>
    [HttpPost("models/test")]
    public async Task<IActionResult> Test()
    {
        try
        {
            var r = await ai.GenerateAsync("You are a test. Answer in at most five words.", "Say that the assistant is ready.", null, 16, 0f, HttpContext.RequestAborted);
            return Ok(ApiResponse<LlmResult>.Ok(r));
        }
        catch (Exception ex) when (ex is AiUnavailableException or AiBusyException) { return Ok(ApiResponse.Fail(ex.Message)); }
        catch (Exception ex)
        {
            log.LogError(ex, "AI model test failed");
            return Ok(ApiResponse.Fail("The model could not run on this server: " + ex.Message));
        }
    }
}
