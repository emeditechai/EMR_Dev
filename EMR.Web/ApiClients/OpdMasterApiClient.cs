using System.Net.Http.Json;
using EMR.Web.ApiClients.Models;
using EMR.Web.Models.Entities;
using EMR.Web.Models.ViewModels;

namespace EMR.Web.ApiClients;

public class OpdMasterApiClient(IHttpClientFactory factory) : IOpdMasterApiClient
{
    private readonly HttpClient _http = factory.CreateClient("EmrApi");

    public async Task<IEnumerable<ServiceMaster>> GetServicesAsync(int branchId)
    {
        var response = await _http.GetFromJsonAsync<ApiResponse<List<ServiceMaster>>>($"api/opd-masters/services?branchId={branchId}");
        return response?.Data ?? [];
    }

    public async Task<IEnumerable<DoctorRoomMaster>> GetDoctorRoomsAsync(int branchId)
    {
        var response = await _http.GetFromJsonAsync<ApiResponse<List<DoctorRoomMaster>>>($"api/opd-masters/doctor-rooms?branchId={branchId}");
        return response?.Data ?? [];
    }

    public async Task<IEnumerable<RoomDoctorAssignmentViewModel>> GetRoomDoctorAssignmentsAsync(int branchId)
    {
        var response = await _http.GetFromJsonAsync<ApiResponse<List<RoomDoctorAssignmentViewModel>>>($"api/opd-masters/room-doctor-assignments?branchId={branchId}");
        return response?.Data ?? [];
    }

    public async Task<IEnumerable<OPDDoctorOptionDto>> GetOPDDoctorsAsync(int branchId)
    {
        var response = await _http.GetFromJsonAsync<ApiResponse<List<OPDDoctorOptionDto>>>($"api/opd-masters/opd-doctors?branchId={branchId}");
        return response?.Data ?? [];
    }

    public async Task<IEnumerable<EmrInvestigationMaster>> GetEmrInvestigationsAsync(string? search = null)
    {
        var url = "api/opd-masters/emr-investigations" + (!string.IsNullOrWhiteSpace(search) ? $"?search={Uri.EscapeDataString(search)}" : string.Empty);
        var response = await _http.GetFromJsonAsync<ApiResponse<List<EmrInvestigationMaster>>>(url);
        return response?.Data ?? [];
    }

    public async Task<IReadOnlyList<EmrLabTestOption>> GetEmrLabTestsAsync(int companyId, string? search = null, int? investigationId = null, int? labTestId = null)
    {
        var url = $"api/opd-masters/emr-investigations/lab-tests?companyId={companyId}"
            + (string.IsNullOrWhiteSpace(search) ? "" : $"&search={Uri.EscapeDataString(search)}")
            + (investigationId is > 0 ? $"&investigationId={investigationId}" : "") + (labTestId is > 0 ? $"&labTestId={labTestId}" : "");
        return (await _http.GetFromJsonAsync<ApiResponse<List<EmrLabTestOption>>>(url))?.Data ?? [];
    }

    public async Task SetEmrInvestigationLabTestAsync(int investigationId, int companyId, int userId, int? labTestId)
    {
        var res = await _http.PutAsJsonAsync($"api/opd-masters/emr-investigations/{investigationId}/lab-test", new { companyId, userId, labTestId });
        if (res.StatusCode == System.Net.HttpStatusCode.BadRequest)
            throw new InvalidOperationException((await res.Content.ReadFromJsonAsync<ApiResponse<object>>())?.Message ?? "The LAB test could not be linked.");
        res.EnsureSuccessStatusCode();
    }

    public async Task<EmrInvestigationPullResult> PullEmrInvestigationsFromLabAsync(int companyId, int userId)
    {
        var res = await _http.PostAsJsonAsync("api/opd-masters/emr-investigations/pull-from-lab", new { companyId, userId });
        if (res.StatusCode is System.Net.HttpStatusCode.Conflict or System.Net.HttpStatusCode.BadRequest)
            throw new InvalidOperationException((await res.Content.ReadFromJsonAsync<ApiResponse<object>>())?.Message ?? "The LAB investigations could not be pulled.");
        res.EnsureSuccessStatusCode();
        return (await res.Content.ReadFromJsonAsync<ApiResponse<EmrInvestigationPullResult>>())?.Data
            ?? throw new InvalidOperationException("The LAB investigations could not be pulled.");
    }

    public async Task<IEnumerable<EmrMedicationMaster>> GetEmrMedicationsAsync(string? search = null)
    {
        var url = "api/opd-masters/emr-medications" + (!string.IsNullOrWhiteSpace(search) ? $"?search={Uri.EscapeDataString(search)}" : string.Empty);
        var response = await _http.GetFromJsonAsync<ApiResponse<List<EmrMedicationMaster>>>(url);
        return response?.Data ?? [];
    }
}
