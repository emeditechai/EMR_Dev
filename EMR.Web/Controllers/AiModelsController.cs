using EMR.Shared.Security;
using EMR.Web.ApiClients;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>
/// "AI models on this server" in Hospital Settings > OPD (DOCTOR_AI_VOICE_PLAN.md §1): the models in the server's common
/// folder, shared by every instance - so administrators only, on top of the Hospital Settings edit right.
/// </summary>
[Authorize]
[RequiresPermission("SETTINGS.HOSPITALSETTINGS", "EDIT")]
public class AiModelsController(IDoctorAiApiClient api, IAdministratorCheck administratorCheck) : Controller
{
    private ContentResult Pass(ApiPassThrough r) =>
        new() { Content = r.Json, ContentType = "application/json", StatusCode = r.Status is >= 200 and < 600 ? r.Status : 200 };

    private async Task<bool> AllowedAsync() => await administratorCheck.IsSuperAdminOrAdministratorAsync(HttpContext);

    private static ContentResult NotAdmin() =>
        new() { Content = "{\"success\":false,\"message\":\"Only an administrator can manage the server's AI models.\"}", ContentType = "application/json", StatusCode = 403 };

    [HttpGet]
    public async Task<IActionResult> Status(CancellationToken ct) =>
        await AllowedAsync() ? Pass(await api.GetAsync("api/ai/models", ct)) : NotAdmin();

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Download(string key, CancellationToken ct) =>
        await AllowedAsync() ? Pass(await api.PostJsonAsync($"api/ai/models/{Uri.EscapeDataString(key ?? "")}/download", "{}", ct)) : NotAdmin();

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Activate(string key, CancellationToken ct) =>
        await AllowedAsync() ? Pass(await api.PostJsonAsync($"api/ai/models/{Uri.EscapeDataString(key ?? "")}/activate", "{}", ct)) : NotAdmin();

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Test(string? engine, CancellationToken ct) =>
        await AllowedAsync() ? Pass(await api.PostJsonAsync(engine == "LITE" ? "api/ai/models/test-lite" : "api/ai/models/test", "{}", ct)) : NotAdmin();
}
