using EMR.Web.ApiClients.Models;

namespace EMR.Web.ApiClients;

public interface IDoctorApiClient
{
    /// <summary>Doctor Details > Audit History (SQLScripts/2679): the doctor's recorded changes, newest first.</summary>
    Task<System.Text.Json.JsonElement> GetHistoryAsync(int doctorId);
    Task<PagedResult<DoctorListItem>> GetListAsync(int? branchId = null, string? searchQuery = null, int pageNumber = 1, int pageSize = 10, int? companyId = null);
    /// <summary>Doctor Master list, paged and filtered on the server (SQLScripts/2315).</summary>
    /// <summary>Doctor Master Excel / CSV download (2668): every doctor matching the list's filters, with their fees.</summary>
    Task<DoctorExport> ExportAsync(int? companyId, int? branchId, string? search, string? status, string? referral,
        string? speciality, string? department, int? doctorId, string? deptType);
    Task<DoctorPagedList> GetPagedListAsync(int? companyId, int? branchId, string? search, string? status, string? referral,
        string? speciality, string? department, int? doctorId, int pageNumber, int pageSize, string? deptType = null);
    Task<DoctorDetail?>        GetByIdAsync(int doctorId, int? branchId = null, int? companyId = null);
    Task<int?>                 CreateAsync(DoctorCreateRequest request);
    Task<bool>                 UpdateAsync(DoctorUpdateRequest request);
    Task<DoctorListItem?>      GetLinkedDoctorAsync(int userId, string? email, string? displayName);
}

