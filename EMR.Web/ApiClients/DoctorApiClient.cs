using System.Net.Http.Json;
using EMR.Web.ApiClients.Models;

namespace EMR.Web.ApiClients;

public class DoctorApiClient : IDoctorApiClient
{
    private readonly HttpClient _http;

    public DoctorApiClient(IHttpClientFactory factory)
    {
        _http = factory.CreateClient("EmrApi");
    }

    public async Task<DoctorPagedList> GetPagedListAsync(int? companyId, int? branchId, string? search, string? status, string? referral,
        string? speciality, string? department, int? doctorId, int pageNumber, int pageSize, string? deptType = null)
    {
        var q = new List<string> { $"pageNumber={pageNumber}", $"pageSize={pageSize}" };
        if (companyId is > 0) q.Add($"companyId={companyId}");
        if (branchId.HasValue) q.Add($"branchId={branchId}");
        if (doctorId is > 0) q.Add($"doctorId={doctorId}");
        void Add(string k, string? v) { if (!string.IsNullOrWhiteSpace(v)) q.Add($"{k}={Uri.EscapeDataString(v.Trim())}"); }
        Add("search", search); Add("status", status); Add("referral", referral); Add("speciality", speciality); Add("department", department); Add("deptType", deptType);
        var response = await _http.GetFromJsonAsync<ApiResponse<DoctorPagedList>>("api/doctors/paged?" + string.Join("&", q));
        return response?.Data ?? new DoctorPagedList();
    }

    public async Task<DoctorExport> ExportAsync(int? companyId, int? branchId, string? search, string? status, string? referral,
        string? speciality, string? department, int? doctorId, string? deptType)
    {
        var q = new List<string>();
        if (companyId is > 0) q.Add($"companyId={companyId}");
        if (branchId.HasValue) q.Add($"branchId={branchId}");
        if (doctorId is > 0) q.Add($"doctorId={doctorId}");
        void Add(string k, string? v) { if (!string.IsNullOrWhiteSpace(v)) q.Add($"{k}={Uri.EscapeDataString(v.Trim())}"); }
        Add("search", search); Add("status", status); Add("referral", referral); Add("speciality", speciality); Add("department", department); Add("deptType", deptType);
        var response = await _http.GetFromJsonAsync<ApiResponse<DoctorExport>>("api/doctors/export" + (q.Count > 0 ? "?" + string.Join("&", q) : ""));
        return response?.Data ?? new DoctorExport();
    }

    public async Task<PagedResult<DoctorListItem>> GetListAsync(int? branchId = null, string? searchQuery = null, int pageNumber = 1, int pageSize = 10, int? companyId = null)
    {
        var url = "api/doctors";
        var queryParams = new List<string>();
        
        if (companyId.HasValue && companyId.Value > 0)
            queryParams.Add($"companyId={companyId.Value}");

        if (branchId.HasValue)
            queryParams.Add($"branchId={branchId.Value}");
            
        if (!string.IsNullOrEmpty(searchQuery))
            queryParams.Add($"searchQuery={Uri.EscapeDataString(searchQuery)}");
            
        queryParams.Add($"pageNumber={pageNumber}");
        queryParams.Add($"pageSize={pageSize}");

        if (queryParams.Any())
            url += "?" + string.Join("&", queryParams);

        var response = await _http.GetFromJsonAsync<ApiResponse<PagedResult<DoctorListItem>>>(url);
        return response?.Data ?? new PagedResult<DoctorListItem>();
    }

    public async Task<DoctorDetail?> GetByIdAsync(int doctorId, int? branchId = null, int? companyId = null)
    {
        var queryParams = new List<string>();
        if (branchId.HasValue) queryParams.Add($"branchId={branchId.Value}");
        if (companyId.HasValue && companyId.Value > 0) queryParams.Add($"companyId={companyId.Value}");

        var url = $"api/doctors/{doctorId}";
        if (queryParams.Any()) url += "?" + string.Join("&", queryParams);

        var response = await _http.GetFromJsonAsync<ApiResponse<DoctorDetail>>(url);
        return response?.Data;
    }


    public async Task<int?> CreateAsync(DoctorCreateRequest request)
    {
        var httpResponse = await _http.PostAsJsonAsync("api/doctors", request);
        if (!httpResponse.IsSuccessStatusCode)
            return null;

        var result = await httpResponse.Content.ReadFromJsonAsync<ApiResponse<int>>();
        return result?.Success == true ? result.Data : null;
    }

    public async Task<bool> UpdateAsync(DoctorUpdateRequest request)
    {
        var httpResponse = await _http.PutAsJsonAsync($"api/doctors/{request.DoctorId}", request);
        if (!httpResponse.IsSuccessStatusCode)
            return false;

        var result = await httpResponse.Content.ReadFromJsonAsync<ApiResponse<object>>();
        return result?.Success == true;
    }

    public async Task<System.Text.Json.JsonElement> GetHistoryAsync(int doctorId)
    {
        using var res = await _http.GetAsync($"api/doctors/{doctorId}/history");
        ApiResponse<System.Text.Json.JsonElement>? body = null;
        try { body = await res.Content.ReadFromJsonAsync<ApiResponse<System.Text.Json.JsonElement>>(); } catch (System.Text.Json.JsonException) { }
        if (!res.IsSuccessStatusCode || body is not { Success: true })
            throw new InvalidOperationException(body?.Message is { Length: > 0 } m ? m : $"Doctor history could not be loaded ({(int)res.StatusCode}).");
        return body.Data;
    }

    public async Task<DoctorListItem?> GetLinkedDoctorAsync(int userId, string? email, string? displayName)
    {
        var url = $"api/doctors/linked?userId={userId}";
        if (!string.IsNullOrEmpty(email)) url += $"&email={Uri.EscapeDataString(email)}";
        if (!string.IsNullOrEmpty(displayName)) url += $"&displayName={Uri.EscapeDataString(displayName)}";

        var response = await _http.GetAsync(url);
        if (!response.IsSuccessStatusCode)
        {
            return null;
        }

        var res = await response.Content.ReadFromJsonAsync<ApiResponse<DoctorListItem>>();
        return res?.Data;
    }
}
