using EMR.Api.Models;

namespace EMR.Api.Services;

public interface IDoctorIpCommissionService
{
    Task<IEnumerable<DoctorIpCommissionPendingItem>> GetPendingAsync(int branchId, int? doctorId, DateTime? fromDate, DateTime? toDate, int? companyId, bool agent = false);
    Task<IEnumerable<DoctorIpCommissionCalculateResult>> CalculateAsync(DoctorIpCommissionCalculateRequest req);
    Task<IEnumerable<DoctorIpCommissionPendingTest>> GetPendingTestsAsync(int branchId, int doctorId, DateTime fromDate, DateTime toDate, int? companyId, bool agent = false);
    Task<DoctorIpCommissionOmitResult> SetOmittedAsync(DoctorIpCommissionOmitRequest req);
    Task<DoctorIpCommissionSetPaidResult> SetPaidAsync(DoctorIpCommissionSetPaidRequest req);
    Task<IEnumerable<DoctorIpCommissionListItem>> GetListAsync(int? branchId, int? doctorId, DateTime? fromDate, DateTime? toDate, int? companyId, bool agent = false);
    Task<DoctorIpCommissionDetail?> GetDetailAsync(long commissionHdrId, bool agent = false);
    Task<IEnumerable<DoctorIpCommissionDueSchedule>> GetDueSchedulesAsync(DateTime today, int? branchId = null, bool agent = false);
    /// <param name="agent">true: franchise (Agent IP) run - own Hospital Settings mode / time and run log (SQLScripts/2690).</param>
    Task<IEnumerable<DoctorIpCommissionDueBranch>> GetDueBranchesAsync(DateTime now, bool agent = false);
    Task<long?> StartRunAsync(int branchId, DateTime runDate, bool agent = false);
    Task FinishRunAsync(long runId, int schedulesDue, int itemsComputed, decimal totalCommission, int failedCount, string? message, bool agent = false);
}
