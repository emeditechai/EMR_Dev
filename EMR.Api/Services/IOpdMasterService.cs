using EMR.Api.Models;

namespace EMR.Api.Services;

public interface IOpdMasterService
{
    Task<IEnumerable<ServiceListItem>> GetServicesAsync(int branchId);
    Task<IEnumerable<DoctorRoomListItem>> GetDoctorRoomsAsync(int branchId);
    Task<IEnumerable<RoomDoctorAssignmentListItem>> GetRoomDoctorAssignmentsAsync(int branchId);
    Task<IEnumerable<OPDDoctorOptionDto>> GetOPDDoctorsAsync(int branchId);
    Task<IEnumerable<EmrInvestigationListItem>> GetEmrInvestigationsAsync(string? search = null);
    Task<IEnumerable<EmrLabTestOption>> GetEmrLabTestsAsync(int companyId, string? search, int? investigationId, int? labTestId);
    Task SetEmrInvestigationLabTestAsync(int investigationId, EmrInvestigationLabTestRequest req);
    Task<EmrInvestigationPullResult> PullEmrInvestigationsFromLabAsync(int companyId, int userId);
    Task<IEnumerable<EmrMedicationListItem>> GetEmrMedicationsAsync(string? search = null);
}
