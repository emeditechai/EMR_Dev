using EMR.Web.Models.Entities;
using EMR.Web.Models.ViewModels;

namespace EMR.Web.Services;

public interface IPatientService
{
    /// <summary>Returns all patients for a branch (list view).</summary>
    Task<IEnumerable<PatientListItemViewModel>> GetListForBranchAsync(int? branchId);

    /// <summary>Server-side paged patient list via usp_GetPatientListPaged.</summary>
    Task<PatientPagedListViewModel> GetPagedListAsync(int? branchId, int page, int pageSize, string? search);

    /// <summary>Returns a single patient entity by ID.</summary>
    Task<PatientMaster?> GetByIdAsync(int patientId);

    /// <summary>Quick search by phone number – returns matching patients for popup.</summary>
    Task<IEnumerable<PatientQuickSearchResult>> SearchAnyAsync(string term, int? branchId = null);
    Task<IEnumerable<PatientQuickSearchResult>> SearchByPhoneAsync(string phone, int? branchId = null);
    /// <summary>Patients whose saved ABHA number is this one (nn-nnnn-nnnn-nnnn); ABDM M1 verify dialog.</summary>
    Task<IEnumerable<PatientQuickSearchResult>> SearchByAbhaNumberAsync(string abhaNumber, int? branchId = null);

    /// <summary>Quick search by patient code.</summary>
    Task<IEnumerable<PatientQuickSearchResult>> SearchByCodeAsync(string code, int? branchId = null);

    /// <summary>Quick search by patient name (first/last/full).</summary>
    Task<IEnumerable<PatientQuickSearchResult>> SearchByNameAsync(string name, int? branchId = null);

    /// <summary>
    /// Creates a new patient + OPD bill with line items.
    /// Returns (PatientCode, OPDBillNo, TokenNo, NewPatientId, NewOPDServiceId).
    /// TokenNo is NULL for non-zero bills until full payment is confirmed.
    /// </summary>
    Task<(string PatientCode, string OPDBillNo, string? TokenNo, int NewPatientId, int NewOPDServiceId)>
        CreateAsync(PatientMaster patient, PatientOPDService opdBill, string lineItemsJson, int? userId);

    /// <summary>
    /// Updates patient demographics; creates a new OPD bill (or updates existing) with line items.
    /// Returns (OPDBillNo, TokenNo, NewOPDServiceId).
    /// TokenNo is NULL for non-zero bills until full payment is confirmed.
    /// </summary>
    Task<(string OPDBillNo, string? TokenNo, int NewOPDServiceId)>
        UpdateAsync(PatientMaster patient, PatientOPDService opdBill, string lineItemsJson, int? userId);

    /// <summary>Updates ONLY patient demographics (Sections 1 &amp; 2). No OPD bill row is touched.</summary>
    Task UpdateDemographicsAsync(PatientMaster patient, int? userId);

    /// <summary>Creates ONLY patient demographics and returns the new PatientId.</summary>
    Task<int> CreateDemographicsOnlyAsync(PatientMaster patient, int? userId);
    /// <summary>One "Self" per phone number in a company (every module); null = allowed, else the message for the user.</summary>
    Task<string?> SelfPhoneConflictAsync(int patientId, string? phone, int? relationId, int? companyId = null, int? branchId = null);

    /// <summary>Soft-deletes a patient.</summary>
    Task DeleteAsync(int patientId, int? userId);

    /// <summary>Returns the most recent PatientOPDService (bill header) for a patient, or null.</summary>
    Task<PatientOPDService?> GetLatestOPDServiceAsync(int patientId);

    /// <summary>Returns OPD doctors (Doctor with at least one OPD department).</summary>
    Task<IEnumerable<(int DoctorId, string FullName, int? PrimarySpecialityId, string Gender)>> GetOpdDoctorsAsync(int? branchId, int? departmentId = null, int? specialityId = null);

    /// <summary>Returns OPD Departments (Specialties).</summary>
    Task<IEnumerable<(int DeptId, string DeptName)>> GetOpdDepartmentsAsync();

    /// <summary>Returns services filtered by type ('Consulting' or 'Service').</summary>
    Task<IEnumerable<(int ServiceId, string ItemName, decimal ItemCharges, bool IsRegistration)>> GetServicesByTypeAsync(string serviceType, int? branchId);

    /// <summary>Returns paged/filtered OPD service bookings for the list page.</summary>
    Task<IEnumerable<ServiceBookingListItem>> GetServiceBookingsAsync(int? branchId, DateOnly? fromDate, DateOnly? toDate);

    /// <summary>Server-side paged service bookings via usp_GetServiceBookingsPaged.</summary>
    Task<ServiceBookingPagedListViewModel> GetServiceBookingsPagedAsync(
        int? branchId, DateOnly? fromDate, DateOnly? toDate, int page, int pageSize, string? search);

    /// <summary>Returns full detail of a single OPD bill (header + line items) for the View popup.</summary>
    Task<ServiceBookingDetailViewModel?> GetServiceBookingDetailAsync(int opdServiceId);

    /// <summary>Returns the display name for a given IdentificationTypeId, or null if not found.</summary>
    Task<string?> GetIdentificationTypeNameAsync(int identificationTypeId);

    /// <summary>
    /// Returns resolved display names for all picklist-ID fields on a patient
    /// (Religion, MaritalStatus, Occupation, Area, City, District, State, Country).
    /// </summary>
    Task<(string? ReligionName, string? MaritalStatusName, string? OccupationName, string? LanguageName,
          string? AreaName, string? CityName, string? DistrictName, string? StateName, string? CountryName)>
        GetDemographicNamesAsync(int patientId);

    /// <summary>
    /// Creates a new OPD bill + line items for an existing patient WITHOUT touching any patient demographic fields.
    /// Use this from NewServiceBooking so that patient data is never overwritten from the booking screen.
    /// </summary>
    Task<(string OPDBillNo, string? TokenNo, int NewOPDServiceId)>
        CreateServiceBookingOnlyAsync(PatientOPDService bill, string lineItemsJson, int? userId);

    /// <summary>
    /// Returns the date of the most recent Registration service booking for this patient, or null if none exists.
    /// Used to validate OPD Registration Charges Validity against Hospital Settings.
    /// </summary>
    Task<DateTime?> GetLastRegistrationDateAsync(int patientId);

    /// <summary>
    /// Returns all bookings for a specific doctor on a specific date (used for roster calendar hover summary).
    /// </summary>
    Task<IEnumerable<RosterBookingSummary>> GetBookingsByDoctorDateAsync(int doctorId, DateOnly date, int branchId);
    /// <summary>Doctor Roster: open (not Completed) bookings per doctor and day in a date range - the same rows the day pop-up lists.</summary>
    Task<IEnumerable<RosterBookingCount>> GetRosterBookingCountsAsync(int branchId, DateOnly from, DateOnly to);
    /// <summary>Service Master "Is Discountable" of the given services (script 2190); a missing id is not in the map.</summary>
    Task<Dictionary<int, bool>> GetServiceDiscountableMapAsync(IEnumerable<int> serviceIds);
}
