using System.Net.Http.Json;
using EMR.Web.ApiClients.Models;

namespace EMR.Web.ApiClients;

/// <summary>Outcome of a write: Ok, the id it returned, and the message to show (the API's rule text when it was refused).</summary>
public record AnalyzerApiOutcome(bool Ok, string Message, int Id = 0);

public interface IAnalyzerInterfaceApiClient
{
    Task<List<AnalyzerConnectionDto>> GetConnectionsAsync(int companyId, int? branchId, bool? status, string? search);
    Task<AnalyzerConnectionDto?> GetConnectionAsync(int id);
    Task<List<AnalyzerOptionDto>> GetAnalyzerOptionsAsync(int companyId);
    Task<AnalyzerApiOutcome> SaveConnectionAsync(AnalyzerConnectionSaveRequest request);
    Task<AnalyzerApiOutcome> ToggleConnectionStatusAsync(int id, int? userId);
    Task<AnalyzerApiOutcome> DeleteConnectionAsync(int id, int? userId);
    Task<(AnalyzerApiOutcome Outcome, AnalyzerConnectionCopyResult? Result)> CopyConnectionToBranchAsync(int id, AnalyzerConnectionCopyRequest request);

    Task<List<AnalyzerMappingDto>> GetMappingsAsync(int connectionId, string? search, bool? status);
    Task<AnalyzerMappingDto?> GetMappingAsync(int id);
    Task<List<AnalyzerInvestigationOptionDto>> SearchInvestigationsAsync(int connectionId, string? search);
    Task<AnalyzerApiOutcome> SaveMappingAsync(AnalyzerMappingSaveRequest request);
    Task<AnalyzerApiOutcome> DeleteMappingAsync(int id, int? userId);
    Task<(AnalyzerApiOutcome Outcome, List<AnalyzerMappingBulkResultRow> Rows)> BulkMappingsAsync(AnalyzerMappingBulkRequest request);
    Task<(AnalyzerApiOutcome Outcome, AnalyzerMappingCopyResult? Result)> CopyMappingsAsync(AnalyzerMappingCopyRequest request);

    Task<AnalyzerResultPage> GetResultsAsync(int companyId, int? branchId, int? connectionId, string? status, string? search,
        DateTime? from, DateTime? to, int page, int pageSize);
    Task<AnalyzerResultDto?> GetResultAsync(long id);
    Task<AnalyzerApiOutcome> RejectResultAsync(long id, string reason, int userId);
    Task<(AnalyzerApiOutcome Outcome, AnalyzerReprocessResult? Result)> ReprocessAsync(int connectionId);
    Task<AnalyzerMessagePage> GetMessagesAsync(int companyId, int? branchId, int? connectionId, string? direction, string? parseStatus,
        DateTime? from, DateTime? to, int page, int pageSize);
    Task<AnalyzerMessageDetail?> GetMessageAsync(long id);
}

public class AnalyzerInterfaceApiClient(IHttpClientFactory factory, ILogger<AnalyzerInterfaceApiClient> logger) : IAnalyzerInterfaceApiClient
{
    private HttpClient http => factory.CreateClient("EmrApi");

    private const string Conn = "/api/lab/analyzer-connections";
    private const string Map = "/api/lab/analyzer-test-mappings";
    private const string Itf = "/api/lab/analyzer-interface";

    // ── connections ──────────────────────────────────────────────────────────────────────────────

    public Task<List<AnalyzerConnectionDto>> GetConnectionsAsync(int companyId, int? branchId, bool? status, string? search)
        => GetListAsync<AnalyzerConnectionDto>($"{Conn}?companyId={companyId}{Q("branchId", branchId)}{Q("status", status)}{Q("search", search)}");

    public Task<AnalyzerConnectionDto?> GetConnectionAsync(int id) => GetOneAsync<AnalyzerConnectionDto>($"{Conn}/{id}");

    public Task<List<AnalyzerOptionDto>> GetAnalyzerOptionsAsync(int companyId)
        => GetListAsync<AnalyzerOptionDto>($"{Conn}/analyzer-options?companyId={companyId}");

    public Task<AnalyzerApiOutcome> SaveConnectionAsync(AnalyzerConnectionSaveRequest r)
        => r.Connection_Id > 0 ? WriteAsync(() => http.PutAsJsonAsync($"{Conn}/{r.Connection_Id}", r))
                               : WriteAsync(() => http.PostAsJsonAsync(Conn, r));

    public Task<AnalyzerApiOutcome> ToggleConnectionStatusAsync(int id, int? userId)
        => WriteAsync(() => http.PostAsync($"{Conn}/{id}/toggle-status{(userId.HasValue ? "?userId=" + userId : "")}", null));

    public Task<AnalyzerApiOutcome> DeleteConnectionAsync(int id, int? userId)
        => WriteAsync(() => http.DeleteAsync($"{Conn}/{id}{(userId.HasValue ? "?userId=" + userId : "")}"));

    public async Task<(AnalyzerApiOutcome, AnalyzerConnectionCopyResult?)> CopyConnectionToBranchAsync(int id, AnalyzerConnectionCopyRequest request)
        => await WriteWithResultAsync<AnalyzerConnectionCopyResult>(() => http.PostAsJsonAsync($"{Conn}/{id}/copy-to-branch", request));

    // ── mappings ─────────────────────────────────────────────────────────────────────────────────

    public Task<List<AnalyzerMappingDto>> GetMappingsAsync(int connectionId, string? search, bool? status)
        => GetListAsync<AnalyzerMappingDto>($"{Map}?connectionId={connectionId}{Q("search", search)}{Q("status", status)}");

    public Task<AnalyzerMappingDto?> GetMappingAsync(int id) => GetOneAsync<AnalyzerMappingDto>($"{Map}/{id}");

    public Task<List<AnalyzerInvestigationOptionDto>> SearchInvestigationsAsync(int connectionId, string? search)
        => GetListAsync<AnalyzerInvestigationOptionDto>($"{Map}/investigations?connectionId={connectionId}{Q("search", search)}");

    public Task<AnalyzerApiOutcome> SaveMappingAsync(AnalyzerMappingSaveRequest r)
        => r.Mapping_Id > 0 ? WriteAsync(() => http.PutAsJsonAsync($"{Map}/{r.Mapping_Id}", r))
                            : WriteAsync(() => http.PostAsJsonAsync(Map, r));

    public Task<AnalyzerApiOutcome> DeleteMappingAsync(int id, int? userId)
        => WriteAsync(() => http.DeleteAsync($"{Map}/{id}{(userId.HasValue ? "?userId=" + userId : "")}"));

    public async Task<(AnalyzerApiOutcome, List<AnalyzerMappingBulkResultRow>)> BulkMappingsAsync(AnalyzerMappingBulkRequest request)
    {
        var (outcome, rows) = await WriteWithResultAsync<List<AnalyzerMappingBulkResultRow>>(() => http.PostAsJsonAsync($"{Map}/bulk", request));
        return (outcome, rows ?? new List<AnalyzerMappingBulkResultRow>());
    }

    public async Task<(AnalyzerApiOutcome, AnalyzerMappingCopyResult?)> CopyMappingsAsync(AnalyzerMappingCopyRequest request)
        => await WriteWithResultAsync<AnalyzerMappingCopyResult>(() => http.PostAsJsonAsync($"{Map}/copy", request));

    // ── results and raw messages ─────────────────────────────────────────────────────────────────

    public async Task<AnalyzerResultPage> GetResultsAsync(int companyId, int? branchId, int? connectionId, string? status, string? search,
        DateTime? from, DateTime? to, int page, int pageSize)
        => await GetOneAsync<AnalyzerResultPage>($"{Itf}/results?companyId={companyId}{Q("branchId", branchId)}{Q("connectionId", connectionId)}" +
               $"{Q("status", status)}{Q("search", search)}{Q("from", from?.ToString("s"))}{Q("to", to?.ToString("s"))}&page={page}&pageSize={pageSize}")
           ?? new AnalyzerResultPage();

    public Task<AnalyzerResultDto?> GetResultAsync(long id) => GetOneAsync<AnalyzerResultDto>($"{Itf}/results/{id}");

    public Task<AnalyzerApiOutcome> RejectResultAsync(long id, string reason, int userId)
        => WriteAsync(() => http.PostAsJsonAsync($"{Itf}/results/{id}/reject", new AnalyzerResultRejectRequest { Reason = reason, UserId = userId }));

    public async Task<(AnalyzerApiOutcome, AnalyzerReprocessResult?)> ReprocessAsync(int connectionId)
        => await WriteWithResultAsync<AnalyzerReprocessResult>(() => http.PostAsync($"{Itf}/connections/{connectionId}/reprocess", null));

    public async Task<AnalyzerMessagePage> GetMessagesAsync(int companyId, int? branchId, int? connectionId, string? direction, string? parseStatus,
        DateTime? from, DateTime? to, int page, int pageSize)
        => await GetOneAsync<AnalyzerMessagePage>($"{Itf}/messages?companyId={companyId}{Q("branchId", branchId)}{Q("connectionId", connectionId)}" +
               $"{Q("direction", direction)}{Q("parseStatus", parseStatus)}{Q("from", from?.ToString("s"))}{Q("to", to?.ToString("s"))}&page={page}&pageSize={pageSize}")
           ?? new AnalyzerMessagePage();

    public Task<AnalyzerMessageDetail?> GetMessageAsync(long id) => GetOneAsync<AnalyzerMessageDetail>($"{Itf}/messages/{id}");

    // ── plumbing ─────────────────────────────────────────────────────────────────────────────────

    private static string Q(string name, object? value)
        => value is null || (value is string s && string.IsNullOrWhiteSpace(s)) ? "" : $"&{name}={Uri.EscapeDataString(Convert.ToString(value, System.Globalization.CultureInfo.InvariantCulture) ?? "")}";

    private async Task<List<T>> GetListAsync<T>(string url)
    {
        try { return await http.GetFromJsonAsync<List<T>>(url) ?? new List<T>(); }
        catch (Exception ex) { logger.LogError(ex, "Analyzer interface API GET {Url} failed.", url); return new List<T>(); }
    }

    private async Task<T?> GetOneAsync<T>(string url) where T : class
    {
        try { return await http.GetFromJsonAsync<T>(url); }
        catch (Exception ex) { logger.LogError(ex, "Analyzer interface API GET {Url} failed.", url); return null; }
    }

    private async Task<AnalyzerApiOutcome> WriteAsync(Func<Task<HttpResponseMessage>> call)
        => (await WriteWithResultAsync<Written>(call)).Outcome;

    private async Task<(AnalyzerApiOutcome Outcome, T? Result)> WriteWithResultAsync<T>(Func<Task<HttpResponseMessage>> call) where T : class
    {
        try
        {
            using var response = await call();
            if (response.IsSuccessStatusCode)
            {
                var body = await response.Content.ReadFromJsonAsync<T>();
                var written = body as Written;
                return (new AnalyzerApiOutcome(true, written?.Message ?? "Saved.", written?.Id ?? 0), body);
            }
            var error = await response.Content.ReadFromJsonAsync<Written>();
            return (new AnalyzerApiOutcome(false, error?.Message ?? $"The request failed ({(int)response.StatusCode})."), null);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Analyzer interface API write failed.");
            return (new AnalyzerApiOutcome(false, "The server could not be reached. Please try again."), null);
        }
    }

    private class Written
    {
        public int Id { get; set; }
        public bool? Status { get; set; }
        public string? Message { get; set; }
    }
}
