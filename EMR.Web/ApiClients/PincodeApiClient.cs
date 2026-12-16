using System.Net.Http.Json;
using System.Text.Json;
using EMR.Web.ApiClients.Models;

namespace EMR.Web.ApiClients;

/// <summary>Pincode -> Country / State / District / City / Area (EMR.Api api/pincode, SQLScripts/2680).</summary>
public class PincodeApiClient(IHttpClientFactory factory)
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    public async Task<JsonElement> LookupAsync(string pincode)
    {
        using var res = await factory.CreateClient("EmrApi").GetAsync("api/pincode/" + Uri.EscapeDataString(pincode));
        ApiResponse<JsonElement>? body = null;
        try { body = await res.Content.ReadFromJsonAsync<ApiResponse<JsonElement>>(Json); } catch (JsonException) { }
        if (!res.IsSuccessStatusCode || body is not { Success: true })
            throw new InvalidOperationException(body?.Message is { Length: > 0 } m ? m : $"Pincode lookup failed ({(int)res.StatusCode}).");
        return body.Data;
    }
}
