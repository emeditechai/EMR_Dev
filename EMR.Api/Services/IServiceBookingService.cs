using EMR.Api.Models;

namespace EMR.Api.Services;

public interface IServiceBookingService
{
    Task<ServiceBookingPagedResult> GetPagedAsync(
        int? branchId, DateTime? fromDate, DateTime? toDate,
        int page, int pageSize, string? search, string? paymentFilter = null);

    Task<ServiceBookingDetail?> GetByIdAsync(int opdServiceId);
    Task<PrescriptionPadInfo?> GetPrescriptionPadAsync(int opdServiceId, int? branchId);
    Task<bool> UpdateStatusAsync(int opdServiceId, string status, int userId);
    /// <summary>The doctor's queue for one visit date, or From (date) - To (toDate) with toDate (SQLScripts/2715).</summary>
    Task<DoctorDashboardQueueResult> GetDoctorDashboardQueueAsync(int branchId, int? doctorId, DateTime? date, DateTime? toDate = null);
}
