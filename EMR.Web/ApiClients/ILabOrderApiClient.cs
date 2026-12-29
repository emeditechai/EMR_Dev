using EMR.Web.ApiClients.Models;
using System.Collections.Generic;
using System.Threading.Tasks;
using EMR.Web.Models.DTOs;

namespace EMR.Web.ApiClients
{
    public interface ILabOrderApiClient
    {
        Task<LabOrderResponseDto> CreateOrderAsync(LabOrderRequestDto request);
        Task<IEnumerable<AvailableInvestigationDto>> GetAvailableInvestigationsAsync(int branchId, int? departmentId, int? categoryId, int? subCategoryId, string? gender = null, int? ageInYears = null, string? rateType = "B2C", int? agentId = null);
        /// <summary>The patient's last OPD bill and the EMR advised tests not billed yet (SQLScripts/2723).</summary>
        Task<PatientOpdContextDto> GetPatientOpdContextAsync(int companyId, int patientId);
        Task<IEnumerable<DepartmentDto>> GetDepartmentsAsync();
        Task<IEnumerable<CategoryDto>> GetCategoriesAsync(int? departmentId = null);
        Task<IEnumerable<SubCategoryDto>> GetSubCategoriesAsync(int? categoryId = null);
        Task<LabOrderPagedResult?> GetPagedOrdersAsync(int branchId, string? fromDate, string? toDate, string? search, int page = 1, int pageSize = 10, bool? isB2B = null, string? dateType = null, string? paymentFilter = null, string? agentType = null, int? agentId = null, int? createdBy = null, bool bookingOnly = false, string? source = null);
        Task<LabOrderDetailDto?> GetOrderDetailAsync(int labOrderId);
        Task<bool> CreateSampleCollectionAsync(int labOrderId, int branchId, int companyId, int? userId = null);
        /// <summary>LAB B2B: the partner's rate list is a government scheme -> Beneficiary ID mandatory (SQLScripts/2535).</summary>
        Task<LabB2BSchemeDto> GetB2BSchemeAsync(int branchId, string agentType, int agentId);
        /// <summary>Records the government scheme and Beneficiary ID on a saved B2B order (SQLScripts/2535).</summary>
        Task SetOrderSchemeAsync(int labOrderId, string? beneficiaryId);
        /// <summary>B2C discount "Referred by doctor": deducted from the referral doctor? Returns the refusal message or null (SQLScripts/2569).</summary>
        Task<string?> SetDiscDeductedFromDoctorAsync(int labOrderId, bool? value);
        /// <summary>Order lists: consent needed / on file for the given bills (SQLScripts/2553).</summary>
        Task<List<LabOrderConsentStatusDto>> GetConsentStatusAsync(IEnumerable<int> labOrderIds, int? branchId);
        /// <summary>Stores the path of a consent uploaded after billing; returns an error message or null (SQLScripts/2553).</summary>
        Task<string?> SaveConsentAsync(int labOrderId, string consentFilePath, int? branchId, int? userId);
        /// <summary>FORM F (PC-PNDT) fields of a bill; null when it does not need FORM F (SQLScripts/2554).</summary>
        Task<LabOrderFormFDto?> GetFormFAsync(int labOrderId, int? branchId);
        /// <summary>B2C bookings: can each be rescheduled, and why not (SQLScripts/2561).</summary>
        Task<List<LabOrderRescheduleInfoDto>> GetRescheduleInfoAsync(IEnumerable<int> labOrderIds, int branchId);
        Task<List<LabOrderRescheduleHistoryDto>> GetRescheduleHistoryAsync(int labOrderId, int branchId);
        /// <summary>Moves a B2C booking; returns the result, or the refusal message (SQLScripts/2561).</summary>
        Task<(LabOrderRescheduleResultDto? Result, string? Error)> RescheduleAsync(int labOrderId, int branchId, int userId, DateTime newBookingDate, string? reason, DateTime? expectedBookingDate);
        Task SetRescheduleNotifiedAsync(int rescheduleId, int branchId, string? whatsAppStatus, string? emailStatus, string? detail);
    }
}
