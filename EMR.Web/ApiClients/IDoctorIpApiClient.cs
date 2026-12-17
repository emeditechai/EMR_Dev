using EMR.Web.ApiClients.Models;

namespace EMR.Web.ApiClients;

public interface IDoctorIpApiClient
{
    // ipFor: "Doctor" (default) or "Agent" (franchise, SQLScripts/2682)
    Task<IEnumerable<DoctorIpListModel>> GetListAsync(int? companyId, int? branchId, bool? status = null, string? search = null, string? ipFor = null);
    Task<DoctorIpDetailModel?> GetByIdAsync(int id, string? ipFor = null);
    Task<int> SaveAsync(DoctorIpSaveRequestModel req);
    Task ToggleStatusAsync(DoctorIpToggleStatusRequestModel req);
    Task DeleteAsync(int id, int? userId, string? ipFor = null);

    Task<IEnumerable<DoctorIpSpecialityModel>> GetSpecialitiesAsync(int? companyId);
    Task<IEnumerable<DoctorIpLookupModel>> GetDoctorsAsync(int specialityId, int? companyId);
    Task<IEnumerable<DoctorIpLookupModel>> GetFranchisesAsync(int? companyId, int? branchId);
    Task<IEnumerable<DoctorIpItemModel>> GetItemsAsync(int? companyId);

    Task<DoctorIpAccessStatusModel> GetAccessStatusAsync(int companyId, int userId);
    Task<DoctorIpVerifyCodeResultModel> VerifyAccessCodeAsync(DoctorIpVerifyCodeRequestModel req);
    Task SetAccessCodeAsync(DoctorIpSetCodeRequestModel req);
}
