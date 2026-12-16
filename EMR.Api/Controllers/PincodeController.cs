using System.Security.Claims;
using System.Text.Json;
using EMR.Api.Models;
using EMR.Api.Services;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Api.Controllers;

/// <summary>
/// Pincode -> Country / State / District / City / Area for patient registration (OPD, LAB B2C) - SQLScripts/2680.
/// The masters answer first (AreaMaster.Pincode). A PIN not known yet is asked once from India Post
/// (api.postalpincode.in: free, no key; only the PIN is sent) and its post offices are matched into the masters
/// (usp_Api_Pincode_Import), so the next lookup is local. India Post not reachable: an empty answer, the user picks by hand.
/// </summary>
[ApiController]
[Route("api/pincode")]
[Produces("application/json")]
public class PincodeController(IIpdProcService procs, IHttpClientFactory httpFactory, ILogger<PincodeController> logger) : ControllerBase
{
    [HttpGet("{pincode}")]
    public async Task<IActionResult> Lookup(string pincode)
    {
        if (!int.TryParse(User.FindFirstValue(ClaimTypes.NameIdentifier), out var userId) || userId <= 0)
            return BadRequest(ApiResponse.Fail("A signed-in user is needed."));
        pincode = (pincode ?? "").Trim();
        if (pincode.Length != 6 || !pincode.All(char.IsAsciiDigit) || pincode[0] == '0')
            return BadRequest(ApiResponse.Fail("Enter a 6-digit pincode."));

        // taken in full before: the masters answer
        var rows = await procs.RowsAsync("dbo.usp_Api_Pincode_Lookup", new { Pincode = pincode });
        if (rows.Count > 0 && rows[0].TryGetValue("Complete", out var done) && done is true)
            return Ok(ApiResponse<object>.Ok(new { source = "master", rows }));

        // not known, or only some areas typed in Area Master: India Post once, the missing post offices are added
        var postOffices = await IndiaPostAsync(pincode);
        if (postOffices is null)   // India Post not reachable / no such PIN: what the masters have (may be nothing)
            return Ok(ApiResponse<object>.Ok(new { source = rows.Count > 0 ? "master" : "none", rows }));
        var merged = await procs.RowsAsync("dbo.usp_Api_Pincode_Import", new { Pincode = pincode, UserId = userId, PostOffices = postOffices });
        if (merged.Count > 0) rows = merged;
        return Ok(ApiResponse<object>.Ok(new { source = rows.Count > 0 ? "indiapost" : "none", rows }));
    }

    /// <summary>The post offices of the PIN as a JSON array, or null (unknown PIN / service not reachable).</summary>
    private async Task<string?> IndiaPostAsync(string pincode)
    {
        try
        {
            var http = httpFactory.CreateClient("Geocoding");
            http.Timeout = TimeSpan.FromSeconds(8);
            using var res = await http.GetAsync($"https://api.postalpincode.in/pincode/{pincode}");
            if (!res.IsSuccessStatusCode) return null;
            using var doc = JsonDocument.Parse(await res.Content.ReadAsStringAsync());
            if (doc.RootElement.ValueKind != JsonValueKind.Array || doc.RootElement.GetArrayLength() == 0) return null;
            var first = doc.RootElement[0];
            if (!first.TryGetProperty("Status", out var status) || status.GetString() != "Success") return null;
            if (!first.TryGetProperty("PostOffice", out var list) || list.ValueKind != JsonValueKind.Array || list.GetArrayLength() == 0) return null;
            return list.GetRawText();
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or JsonException)
        {
            logger.LogWarning(ex, "India Post pincode lookup failed for {Pincode}", pincode);
            return null;
        }
    }
}
