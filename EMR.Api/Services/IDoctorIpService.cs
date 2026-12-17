using EMR.Api.Models;

namespace EMR.Api.Services;

public interface IDoctorIpService
{
    // ipFor: "Doctor" (default) or "Agent" (franchise, SQLScripts/2682)
    Task<IEnumerable<DoctorIpListItem>> GetListAsync(int? companyId, int? branchId, bool? status, string? search, string? ipFor = null);
    Task<DoctorIpDetail?> GetByIdAsync(int id, string? ipFor = null);
    Task<int> SaveAsync(DoctorIpSaveRequest req);
    Task ToggleStatusAsync(DoctorIpToggleStatusRequest req);
    Task DeleteAsync(int id, int? userId, string? ipFor = null);

    Task<IEnumerable<DoctorIpSpeciality>> GetSpecialitiesAsync(int? companyId);
    Task<IEnumerable<DoctorIpLookupItem>> GetDoctorsAsync(int specialityId, int? companyId);
    Task<IEnumerable<DoctorIpLookupItem>> GetFranchisesAsync(int? companyId, int? branchId);
    Task<IEnumerable<DoctorIpItem>> GetItemsAsync(int? companyId);

    Task<DoctorIpAccessStatus> GetAccessStatusAsync(int companyId, int userId);
    Task<DoctorIpVerifyCodeResult> VerifyAccessCodeAsync(DoctorIpVerifyCodeRequest req);
    Task SetAccessCodeAsync(DoctorIpSetCodeRequest req);
}
