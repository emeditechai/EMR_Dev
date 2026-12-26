using System.Net;
using System.Net.Http.Json;
using EMR.Web.ApiClients.Models;

namespace EMR.Web.ApiClients;

public class LabAllergyApiClient(IHttpClientFactory factory) : ILabAllergyApiClient
{
    private const string Root = "api/lab-allergy";
    private HttpClient Client => factory.CreateClient("EmrApi");

    public async Task<List<LabAllergenItem>> GetAllergensAsync(int companyId, int? id, bool? status, string? group, string? search)
        => await GetAsync<List<LabAllergenItem>>("allergens", companyId, ("id", id?.ToString()), ("status", Bool(status)), ("group", group), ("search", search)) ?? [];

    public Task<int> SaveAllergenAsync(LabAllergenSaveRequest req) => PostAsync<int>("allergens", req);

    public Task<LabAllergyStarterKitResult> LoadStarterKitAsync(int companyId, int userId)
        => PostAsync<LabAllergyStarterKitResult>("starter-kit", new LabAllergyActionRequest { CompanyId = companyId, UserId = userId });

    public async Task<List<LabAllergyRuleSetItem>> GetRuleSetsAsync(int companyId, string? status, string? search)
        => await GetAsync<List<LabAllergyRuleSetItem>>("rule-sets", companyId, ("status", status), ("search", search)) ?? [];

    public Task<LabAllergyRuleSetItem?> GetRuleSetAsync(int companyId, int id) => GetAsync<LabAllergyRuleSetItem>($"rule-sets/{id}", companyId);

    public Task<bool> RuleSetApprovalRequiredAsync(int companyId) => GetAsync<bool>("rule-sets/approval-required", companyId);

    public Task<int> SaveRuleSetAsync(LabAllergyRuleSetSaveRequest req) => PostAsync<int>("rule-sets", req);

    public Task MoveRuleSetAsync(int companyId, int id, string step, int userId, string? remarks)
        => PostAsync<bool>($"rule-sets/{id}/move/{step}", new LabAllergyActionRequest { CompanyId = companyId, UserId = userId, Remarks = remarks });

    public Task<int> NewRuleSetVersionAsync(int companyId, int id, int userId)
        => PostAsync<int>($"rule-sets/{id}/new-version", new LabAllergyActionRequest { CompanyId = companyId, UserId = userId });

    public async Task<List<LabAllergyCommentItem>> GetCommentsAsync(int companyId, int? id, bool? status, string? trigger, string? search)
        => await GetAsync<List<LabAllergyCommentItem>>("comments", companyId, ("id", id?.ToString()), ("status", Bool(status)), ("trigger", trigger), ("search", search)) ?? [];

    public Task<int> SaveCommentAsync(LabAllergyCommentSaveRequest req) => PostAsync<int>("comments", req);

    public async Task<List<LabAllergyPanelItem>> GetPanelsAsync(int companyId, bool? status, string? search)
        => await GetAsync<List<LabAllergyPanelItem>>("panels", companyId, ("status", Bool(status)), ("search", search)) ?? [];

    public Task<LabAllergyPanelItem?> GetPanelAsync(int companyId, int id) => GetAsync<LabAllergyPanelItem>($"panels/{id}", companyId);

    public async Task<LabAllergyPanelLookups> GetPanelLookupsAsync(int companyId) => await GetAsync<LabAllergyPanelLookups>("panels/lookups", companyId) ?? new();

    public Task<int> SavePanelAsync(LabAllergyPanelSaveRequest req) => PostAsync<int>("panels", req);

    public Task SetStatusAsync(string master, int companyId, int id, bool status, int userId)
        => PostAsync<bool>($"{master}/{id}/status", new LabAllergyActionRequest { CompanyId = companyId, Status = status, UserId = userId });

    public async Task DeleteAsync(string master, int companyId, int id, int userId)
        => await ReadAsync<bool>(await Client.DeleteAsync($"{Root}/{master}/{id}?companyId={companyId}&userId={userId}"));

    private static string? Bool(bool? v) => v?.ToString().ToLowerInvariant();

    private async Task<T?> GetAsync<T>(string path, int companyId, params (string Key, string? Value)[] query)
    {
        var qs = string.Concat(query.Where(q => !string.IsNullOrWhiteSpace(q.Value)).Select(q => $"&{q.Key}={Uri.EscapeDataString(q.Value!)}"));
        var res = await Client.GetFromJsonAsync<ApiResponse<T>>($"{Root}/{path}?companyId={companyId}{qs}");
        return res is null ? default : res.Data;
    }

    private async Task<T> PostAsync<T>(string path, object body) => await ReadAsync<T>(await Client.PostAsJsonAsync($"{Root}/{path}", body));

    private static async Task<T> ReadAsync<T>(HttpResponseMessage res)
    {
        if (res.StatusCode == HttpStatusCode.BadRequest)
        {
            var err = await res.Content.ReadFromJsonAsync<ApiResponse<object>>();
            throw new InvalidOperationException(string.IsNullOrWhiteSpace(err?.Message) ? "The request was refused. Check the values." : err.Message);
        }
        res.EnsureSuccessStatusCode();
        var ok = await res.Content.ReadFromJsonAsync<ApiResponse<T>>();
        return ok!.Data!;
    }
}
