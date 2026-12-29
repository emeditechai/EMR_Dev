using System.Collections.Generic;
using System.Net.Http;
using System.Net.Http.Json;
using System.Threading.Tasks;
using EMR.Web.Models.DTOs;
using EMR.Web.ApiClients.Models;

namespace EMR.Web.ApiClients
{
    public class LabOrderApiClient : ILabOrderApiClient
    {
        private readonly HttpClient httpClient;

        public LabOrderApiClient(IHttpClientFactory factory)
        {
            httpClient = factory.CreateClient("EmrApi");
        }

        public async Task<LabOrderResponseDto> CreateOrderAsync(LabOrderRequestDto request)
        {
            var response = await httpClient.PostAsJsonAsync("api/LabOrders", request);
            if (!response.IsSuccessStatusCode)
            {
                var errContent = await response.Content.ReadAsStringAsync();
                // a billing rule refused the order (e.g. a test not on the branch's rate list): pass its message on as it is
                if (response.StatusCode == System.Net.HttpStatusCode.BadRequest)
                {
                    try
                    {
                        using var doc = System.Text.Json.JsonDocument.Parse(errContent);
                        if (doc.RootElement.ValueKind == System.Text.Json.JsonValueKind.Object
                            && doc.RootElement.TryGetProperty("message", out var msg) && msg.GetString() is { Length: > 0 } text)
                            throw new InvalidOperationException(text);
                    }
                    catch (System.Text.Json.JsonException) { /* not a rule message */ }
                }
                throw new HttpRequestException($"API error ({(int)response.StatusCode} {response.ReasonPhrase}): {errContent}");
            }

            var result = await response.Content.ReadFromJsonAsync<ApiResponse<LabOrderResponseDto>>();
            return result?.Data;
        }

        public async Task<IEnumerable<AvailableInvestigationDto>> GetAvailableInvestigationsAsync(int branchId, int? departmentId, int? categoryId, int? subCategoryId, string? gender = null, int? ageInYears = null, string? rateType = "B2C", int? agentId = null)
        {
            string query = $"?branchId={branchId}";
            if (departmentId.HasValue) query += $"&departmentId={departmentId.Value}";
            if (categoryId.HasValue) query += $"&categoryId={categoryId.Value}";
            if (subCategoryId.HasValue) query += $"&subCategoryId={subCategoryId.Value}";
            if (!string.IsNullOrEmpty(gender)) query += $"&gender={Uri.EscapeDataString(gender)}";
            if (ageInYears.HasValue) query += $"&ageInYears={ageInYears.Value}";
            if (!string.IsNullOrEmpty(rateType)) query += $"&rateType={Uri.EscapeDataString(rateType)}";
            if (agentId.HasValue) query += $"&agentId={agentId.Value}";

            var response = await httpClient.GetAsync($"api/LabOrders/available-investigations{query}");
            response.EnsureSuccessStatusCode();

            return await response.Content.ReadFromJsonAsync<IEnumerable<AvailableInvestigationDto>>();
        }

        public async Task<PatientOpdContextDto> GetPatientOpdContextAsync(int companyId, int patientId) =>
            await httpClient.GetFromJsonAsync<PatientOpdContextDto>($"api/LabOrders/patient-opd-context?companyId={companyId}&patientId={patientId}") ?? new();

        public async Task<IEnumerable<DepartmentDto>> GetDepartmentsAsync()
        {
            var response = await httpClient.GetAsync("api/LabOrders/departments");
            response.EnsureSuccessStatusCode();
            return await response.Content.ReadFromJsonAsync<IEnumerable<DepartmentDto>>();
        }

        public async Task<IEnumerable<CategoryDto>> GetCategoriesAsync(int? departmentId = null)
        {
            var query = departmentId.HasValue ? $"?departmentId={departmentId}" : "";
            var response = await httpClient.GetAsync($"api/LabOrders/categories{query}");
            response.EnsureSuccessStatusCode();
            return await response.Content.ReadFromJsonAsync<IEnumerable<CategoryDto>>();
        }

        public async Task<IEnumerable<SubCategoryDto>> GetSubCategoriesAsync(int? categoryId = null)
        {
            var query = categoryId.HasValue ? $"?categoryId={categoryId}" : "";
            var response = await httpClient.GetAsync($"api/LabOrders/sub-categories{query}");
            response.EnsureSuccessStatusCode();
            return await response.Content.ReadFromJsonAsync<IEnumerable<SubCategoryDto>>();
        }

        public async Task<LabOrderPagedResult?> GetPagedOrdersAsync(int branchId, string? fromDate, string? toDate, string? search, int page = 1, int pageSize = 10, bool? isB2B = null, string? dateType = null, string? paymentFilter = null, string? agentType = null, int? agentId = null, int? createdBy = null, bool bookingOnly = false, string? source = null)
        {
            string query = $"?branchId={branchId}&pageNumber={page}&pageSize={pageSize}";
            if (!string.IsNullOrEmpty(fromDate)) query += $"&fromDate={fromDate}";
            if (!string.IsNullOrEmpty(toDate)) query += $"&toDate={toDate}";
            if (!string.IsNullOrEmpty(search)) query += $"&search={System.Uri.EscapeDataString(search)}";
            if (isB2B.HasValue) query += $"&isB2B={isB2B.Value}";
            if (!string.IsNullOrEmpty(dateType)) query += $"&dateType={System.Uri.EscapeDataString(dateType)}";
            if (!string.IsNullOrEmpty(paymentFilter)) query += $"&paymentFilter={System.Uri.EscapeDataString(paymentFilter)}";
            if (!string.IsNullOrEmpty(agentType)) query += $"&agentType={System.Uri.EscapeDataString(agentType)}";
            if (agentId is > 0) query += $"&agentId={agentId.Value}";
            if (createdBy is > 0) query += $"&createdBy={createdBy.Value}";
            if (bookingOnly) query += "&bookingOnly=true";   // SQLScripts/2609
            if (!string.IsNullOrEmpty(source)) query += $"&source={System.Uri.EscapeDataString(source)}";   // SQLScripts/2654

            var response = await httpClient.GetAsync($"api/LabOrders/paged{query}");
            response.EnsureSuccessStatusCode();
            return await response.Content.ReadFromJsonAsync<LabOrderPagedResult>();
        }

        public async Task<LabOrderDetailDto?> GetOrderDetailAsync(int labOrderId)
        {
            var response = await httpClient.GetAsync($"api/LabOrders/{labOrderId}");
            if (!response.IsSuccessStatusCode) return null;
            return await response.Content.ReadFromJsonAsync<LabOrderDetailDto>();
        }

        public async Task<LabB2BSchemeDto> GetB2BSchemeAsync(int branchId, string agentType, int agentId)
        {
            var response = await httpClient.GetAsync($"api/LabOrders/b2b-scheme?branchId={branchId}&agentType={System.Uri.EscapeDataString(agentType)}&agentId={agentId}");
            response.EnsureSuccessStatusCode();   // the caller decides: a failed check must not let a scheme bill through
            return await response.Content.ReadFromJsonAsync<LabB2BSchemeDto>() ?? new LabB2BSchemeDto();
        }

        public async Task<List<LabOrderConsentStatusDto>> GetConsentStatusAsync(IEnumerable<int> labOrderIds, int? branchId)
        {
            var ids = string.Join(",", labOrderIds);
            if (ids.Length == 0) return new List<LabOrderConsentStatusDto>();
            var url = $"api/LabOrders/consent-status?ids={System.Uri.EscapeDataString(ids)}" + (branchId is > 0 ? $"&branchId={branchId}" : "");
            return await httpClient.GetFromJsonAsync<List<LabOrderConsentStatusDto>>(url) ?? new List<LabOrderConsentStatusDto>();
        }

        public async Task<LabOrderFormFDto?> GetFormFAsync(int labOrderId, int? branchId)
        {
            var response = await httpClient.GetAsync($"api/LabOrders/{labOrderId}/form-f" + (branchId is > 0 ? $"?branchId={branchId}" : ""));
            if (response.StatusCode == System.Net.HttpStatusCode.NotFound) return null;
            response.EnsureSuccessStatusCode();
            return await response.Content.ReadFromJsonAsync<LabOrderFormFDto>();
        }

        public async Task<string?> SaveConsentAsync(int labOrderId, string consentFilePath, int? branchId, int? userId)
        {
            var response = await httpClient.PostAsJsonAsync($"api/LabOrders/{labOrderId}/consent",
                new { ConsentFilePath = consentFilePath, BranchId = branchId, UserId = userId });
            if (response.IsSuccessStatusCode) return null;
            try
            {
                var body = await response.Content.ReadFromJsonAsync<Dictionary<string, object>>();
                return body?.GetValueOrDefault("message")?.ToString() ?? "The consent could not be saved.";
            }
            catch { return "The consent could not be saved."; }
        }

        public async Task<List<LabOrderRescheduleInfoDto>> GetRescheduleInfoAsync(IEnumerable<int> labOrderIds, int branchId)
        {
            var ids = string.Join(",", labOrderIds);
            if (ids.Length == 0 || branchId <= 0) return new List<LabOrderRescheduleInfoDto>();
            return await httpClient.GetFromJsonAsync<List<LabOrderRescheduleInfoDto>>(
                $"api/LabOrders/reschedule-info?ids={System.Uri.EscapeDataString(ids)}&branchId={branchId}") ?? new List<LabOrderRescheduleInfoDto>();
        }

        public async Task<List<LabOrderRescheduleHistoryDto>> GetRescheduleHistoryAsync(int labOrderId, int branchId) =>
            await httpClient.GetFromJsonAsync<List<LabOrderRescheduleHistoryDto>>($"api/LabOrders/{labOrderId}/reschedules?branchId={branchId}")
            ?? new List<LabOrderRescheduleHistoryDto>();

        public async Task<(LabOrderRescheduleResultDto? Result, string? Error)> RescheduleAsync(int labOrderId, int branchId, int userId,
            System.DateTime newBookingDate, string? reason, System.DateTime? expectedBookingDate)
        {
            var response = await httpClient.PostAsJsonAsync($"api/LabOrders/{labOrderId}/reschedule", new
            {
                BranchId = branchId, UserId = userId, NewBookingDate = newBookingDate, Reason = reason, ExpectedBookingDate = expectedBookingDate
            });
            if (response.IsSuccessStatusCode)
                return (await response.Content.ReadFromJsonAsync<LabOrderRescheduleResultDto>(), null);
            try
            {
                var body = await response.Content.ReadFromJsonAsync<Dictionary<string, object>>();
                return (null, body?.GetValueOrDefault("message")?.ToString() ?? "The booking could not be rescheduled.");
            }
            catch { return (null, "The booking could not be rescheduled."); }
        }

        public async Task SetRescheduleNotifiedAsync(int rescheduleId, int branchId, string? whatsAppStatus, string? emailStatus, string? detail)
        {
            var response = await httpClient.PostAsJsonAsync($"api/LabOrders/reschedules/{rescheduleId}/notified",
                new { BranchId = branchId, WhatsAppStatus = whatsAppStatus, EmailStatus = emailStatus, Detail = detail });
            response.EnsureSuccessStatusCode();
        }

        public async Task SetOrderSchemeAsync(int labOrderId, string? beneficiaryId)
        {
            var response = await httpClient.PostAsJsonAsync($"api/LabOrders/{labOrderId}/scheme", new { BeneficiaryId = beneficiaryId });
            response.EnsureSuccessStatusCode();
        }

        public async Task<string?> SetDiscDeductedFromDoctorAsync(int labOrderId, bool? value)
        {
            var response = await httpClient.PostAsJsonAsync($"api/LabOrders/{labOrderId}/disc-deducted-from-doctor", new { Value = value });
            if (response.StatusCode == System.Net.HttpStatusCode.Conflict)
            {
                // the API answers the refusal as a JSON string: show the text, not the quotes
                var text = await response.Content.ReadAsStringAsync();
                try { return System.Text.Json.JsonSerializer.Deserialize<string>(text) ?? text; } catch { return text.Trim('"'); }
            }
            response.EnsureSuccessStatusCode();
            return null;
        }

        public async Task<bool> CreateSampleCollectionAsync(int labOrderId, int branchId, int companyId, int? userId = null)
        {
            try
            {
                var url = $"api/LabOrders/{labOrderId}/sample-collection?branchId={branchId}&companyId={companyId}" + (userId.HasValue ? $"&userId={userId.Value}" : "");
                var response = await httpClient.PostAsync(url, null);
                return response.IsSuccessStatusCode;
            }
            catch
            {
                return false;
            }
        }
    }
}
