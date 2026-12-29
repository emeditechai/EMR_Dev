using EMR.Web.Models.Entities;
using EMR.Web.Models.ViewModels;

namespace EMR.Web.ApiClients;

/// <summary>Pull LAB Investigations (SQLScripts/2722): how many LAB tests were added / linked.</summary>
public record EmrInvestigationPullResult(int LabTests, int Added, int Linked, int AlreadyLinked, int DuplicateNames);

/// <summary>A LAB test an EMR investigation can be linked to (SQLScripts/2724).</summary>
public record EmrLabTestOption(int LabTestId, string TestCode, string TestName, string? Category, bool IsActive);

public interface IOpdMasterApiClient
{
    Task<IEnumerable<ServiceMaster>> GetServicesAsync(int branchId);
    Task<IEnumerable<DoctorRoomMaster>> GetDoctorRoomsAsync(int branchId);
    Task<IEnumerable<RoomDoctorAssignmentViewModel>> GetRoomDoctorAssignmentsAsync(int branchId);
    Task<IEnumerable<OPDDoctorOptionDto>> GetOPDDoctorsAsync(int branchId);
    Task<IEnumerable<EmrInvestigationMaster>> GetEmrInvestigationsAsync(string? search = null);
    Task<IReadOnlyList<EmrLabTestOption>> GetEmrLabTestsAsync(int companyId, string? search = null, int? investigationId = null, int? labTestId = null);
    /// <summary>Links the EMR investigation to a LAB test (null = none); a refusal throws InvalidOperationException.</summary>
    Task SetEmrInvestigationLabTestAsync(int investigationId, int companyId, int userId, int? labTestId);
    Task<EmrInvestigationPullResult> PullEmrInvestigationsFromLabAsync(int companyId, int userId);
    Task<IEnumerable<EmrMedicationMaster>> GetEmrMedicationsAsync(string? search = null);
}
