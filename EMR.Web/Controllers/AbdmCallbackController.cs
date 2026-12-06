using System.Text.Json;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.IdentityModel.JsonWebTokens;
using Microsoft.IdentityModel.Tokens;

namespace EMR.Web.Controllers;

/// <summary>
/// Calls from ABDM to eCare (the "bridge URL" registered with ABDM points at this site). M1 Phase B, Scan and Share
/// (SQLScripts/2606): the patient scans a branch's QR code with the ABHA app, ABDM posts their profile here, eCare queues it
/// for that branch's desk and answers ABDM with a token number (on-share).
/// Open to the internet but only for ABDM: the call must carry a token signed by the ABDM gateway, checked against the
/// gateway's published keys. Nothing is answered to a caller that fails that check.
/// </summary>
[AllowAnonymous]
[IgnoreAntiforgeryToken]
public class AbdmCallbackController(
    IAbdmService abdm,
    IAbdmShareService shares,
    IServiceScopeFactory scopes,
    IWebHostEnvironment environment,
    IConfiguration configuration,
    ILogger<AbdmCallbackController> logger) : Controller
{
    /// <summary>Patient profile share: { intent, metaData: { hipId, context }, profile: { patient: { ... } } }.</summary>
    [HttpPost("api/v3/hip/patient/share")]
    public async Task<IActionResult> PatientShare()
    {
        var requestId = Request.Headers["REQUEST-ID"].ToString();
        JsonElement body;
        try { body = (await JsonDocument.ParseAsync(Request.Body)).RootElement.Clone(); }
        catch (JsonException) { return BadRequest(Error("The request is not valid JSON.")); }

        var meta = Prop(body, "metaData") ?? Prop(body, "metadata");
        var hipId = (meta is { } m ? Str(m, "hipId") : null) ?? Request.Headers["X-HIP-ID"].ToString();
        var counterId = meta is { } m2 ? Str(m2, "context") : null;
        var patient = Prop(body, "profile") is { } pr ? Prop(pr, "patient") : null;
        if (string.IsNullOrWhiteSpace(hipId) || patient is not { ValueKind: JsonValueKind.Object })
            return BadRequest(Error("hipId and profile.patient are required."));

        var target = await shares.FindBranchAsync(hipId, counterId);
        if (target is null)
        {
            logger.LogWarning("ABDM profile share for unknown HFR ID {HipId} / counter {Counter}", hipId, counterId);
            return NotFound(Error("No facility with this HIP ID and counter."));
        }
        var caller = new AbdmCaller(target.CompanyId, target.BranchId, 0);

        if (!await FromAbdmAsync(caller))
            return Unauthorized(Error("The call is not signed by the ABDM gateway."));
        if (!target.AbhaOn)
            return StatusCode(StatusCodes.Status403Forbidden, Error("ABHA is switched off at this facility."));

        var env = (await abdm.GetSettingsAsync(target.CompanyId))?.Environment ?? AbdmEnvironments.Sandbox;
        var share = await shares.ReceiveAsync(target, env, hipId, counterId, requestId, patient.Value);

        // ABDM wants 202 at once and the token in a separate call (on-share).
        _ = Task.Run(async () =>
        {
            try
            {
                using var scope = scopes.CreateScope();
                var svc = scope.ServiceProvider.GetRequiredService<IAbdmService>();
                var queue = scope.ServiceProvider.GetRequiredService<IAbdmShareService>();
                var ok = await svc.SendShareTokenAsync(caller, string.IsNullOrEmpty(requestId) ? Guid.NewGuid().ToString() : requestId,
                    share.AbhaAddress, counterId, share.TokenNumber, AbdmShareService.ExpirySeconds);
                await queue.MarkTokenSentAsync(share.ShareId, ok);
            }
            catch (Exception ex) { logger.LogError(ex, "Could not send the Scan and Share token for share {ShareId}", share.ShareId); }
        });
        return StatusCode(StatusCodes.Status202Accepted);
    }

    /// <summary>
    /// The Authorization header must be a token signed by the ABDM gateway (keys from the gateway, cached; fetched again once
    /// when the key is not known). Only on a developer's machine can Abdm:AllowUnsignedCallbacks skip this, for testing.
    /// </summary>
    private async Task<bool> FromAbdmAsync(AbdmCaller caller)
    {
        if (environment.IsDevelopment() && configuration.GetValue<bool>("Abdm:AllowUnsignedCallbacks")) return true;
        var header = Request.Headers.Authorization.ToString();
        if (!header.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase)) return false;
        var jwt = header["Bearer ".Length..].Trim();
        for (var attempt = 0; attempt < 2; attempt++)
        {
            IReadOnlyList<SecurityKey> keys;
            try { keys = await abdm.GatewaySigningKeysAsync(caller, refresh: attempt > 0); }
            catch (AbdmException ex) { logger.LogWarning("ABDM gateway keys could not be read: {Message}", ex.Message); return false; }
            var result = await new JsonWebTokenHandler().ValidateTokenAsync(jwt, new TokenValidationParameters
            {
                IssuerSigningKeys = keys,
                ValidateIssuerSigningKey = true,
                ValidateIssuer = false,
                ValidateAudience = false,
                ValidateLifetime = true,
                ClockSkew = TimeSpan.FromMinutes(2)
            });
            if (result.IsValid) return true;
            if (result.Exception is not SecurityTokenSignatureKeyNotFoundException) return false;
        }
        return false;
    }

    private static object Error(string message) => new { error = new { code = "EMR-ABDM", message } };

    private static JsonElement? Prop(JsonElement e, string name)
    {
        if (e.ValueKind != JsonValueKind.Object) return null;
        foreach (var x in e.EnumerateObject())
            if (string.Equals(x.Name, name, StringComparison.OrdinalIgnoreCase)) return x.Value;
        return null;
    }

    private static string? Str(JsonElement e, string name) =>
        Prop(e, name) is { ValueKind: JsonValueKind.String } v && v.GetString() is { Length: > 0 } s ? s.Trim() : null;
}
