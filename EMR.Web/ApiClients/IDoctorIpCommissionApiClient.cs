using EMR.Web.ApiClients.Models;

namespace EMR.Web.ApiClients;

public interface IDoctorIpCommissionApiClient
{
    Task<IEnumerable<DoctorIpCommissionPendingModel>> GetPendingAsync(int branchId, int? doctorId, DateTime? fromDate, DateTime? toDate, int? companyId, bool agent = false);
    Task<IEnumerable<DoctorIpCommissionCalculateResultModel>> CalculateAsync(DoctorIpCommissionCalculateRequestModel req);
    Task<IEnumerable<DoctorIpCommissionPendingTestModel>> GetPendingTestsAsync(int branchId, int doctorId, DateTime fromDate, DateTime toDate, int? companyId, bool agent = false);
    Task<DoctorIpCommissionOmitResultModel> SetOmittedAsync(DoctorIpCommissionOmitRequestModel req);
    Task<DoctorIpCommissionSetPaidResultModel> SetPaidAsync(DoctorIpCommissionSetPaidRequestModel req);
    Task<IEnumerable<DoctorIpCommissionListModel>> GetListAsync(int? branchId, int? doctorId, DateTime? fromDate, DateTime? toDate, int? companyId, bool agent = false);
    Task<DoctorIpCommissionDetailModel?> GetDetailAsync(long id, bool agent = false);
}
