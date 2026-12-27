using System.Net.Http.Json;
using System.Web;
using EMR.Web.ApiClients.Models;

namespace EMR.Web.ApiClients;

public class ServiceBookingApiClient(IHttpClientFactory factory) : IServiceBookingApiClient
{
    private readonly HttpClient _http = factory.CreateClient("EmrApi");

    public async Task<ServiceBookingPagedResult> GetPagedAsync(
        int? branchId, DateOnly? fromDate, DateOnly? toDate,
        int page, int pageSize, string? search, string? paymentFilter = null)
    {
        var qs = HttpUtility.ParseQueryString(string.Empty);
        if (branchId.HasValue)  qs["branchId"]  = branchId.ToString();
        if (fromDate.HasValue)  qs["fromDate"]   = fromDate.Value.ToString("yyyy-MM-dd");
        if (toDate.HasValue)    qs["toDate"]     = toDate.Value.ToString("yyyy-MM-dd");
        qs["page"]     = page.ToString();
        qs["pageSize"] = pageSize.ToString();
        if (!string.IsNullOrWhiteSpace(search)) qs["search"] = search;
        if (!string.IsNullOrWhiteSpace(paymentFilter)) qs["paymentStatus"] = paymentFilter;

        var url = "api/servicebookings?" + qs;
        var response = await _http.GetFromJsonAsync<ApiResponse<ServiceBookingPagedResult>>(url);
        return response?.Data ?? new ServiceBookingPagedResult();
    }

    public async Task<ServiceBookingDetail?> GetByIdAsync(int opdServiceId)
    {
        var response = await _http
            .GetFromJsonAsync<ApiResponse<ServiceBookingDetail>>($"api/servicebookings/{opdServiceId}");
        return response?.Data;
    }

    public async Task<PrescriptionPadInfo?> GetPrescriptionPadAsync(int opdServiceId, int? branchId)
    {
        var url = $"api/servicebookings/{opdServiceId}/prescription-pad" + (branchId.HasValue ? $"?branchId={branchId.Value}" : "");
        using var res = await _http.GetAsync(url);
        if (res.StatusCode == System.Net.HttpStatusCode.NotFound) return null;
        res.EnsureSuccessStatusCode();
        var response = await res.Content.ReadFromJsonAsync<ApiResponse<PrescriptionPadInfo>>();
        return response?.Data;
    }

    public async Task<bool> UpdateStatusAsync(int opdServiceId, string status, int userId)
    {
        var response = await _http.PutAsync($"api/servicebookings/{opdServiceId}/status?status={HttpUtility.UrlEncode(status)}&userId={userId}", null);
        if (!response.IsSuccessStatusCode) return false;
        
        var result = await response.Content.ReadFromJsonAsync<ApiResponse<bool>>();
        return result?.Data ?? false;
    }

    public async Task<DoctorDashboardQueueResult?> GetDoctorQueueAsync(int branchId, int? doctorId, DateOnly? date, DateOnly? toDate = null)
    {
        var qs = HttpUtility.ParseQueryString(string.Empty);
        qs["branchId"] = branchId.ToString();
        if (doctorId.HasValue && doctorId.Value > 0) qs["doctorId"] = doctorId.Value.ToString();
        if (date.HasValue) qs["date"] = date.Value.ToString("yyyy-MM-dd");
        if (date.HasValue && toDate.HasValue && toDate.Value > date.Value) qs["toDate"] = toDate.Value.ToString("yyyy-MM-dd");

        var url = "api/servicebookings/doctor-queue?" + qs;
        var response = await _http.GetFromJsonAsync<ApiResponse<DoctorDashboardQueueResult>>(url);
        return response?.Data;
    }
}
