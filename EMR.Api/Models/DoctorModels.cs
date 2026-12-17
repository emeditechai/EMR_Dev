namespace EMR.Api.Models;

// ── Doctor list row ──────────────────────────────────────────────────────────
public class DoctorListItem
{
    public int     DoctorId              { get; set; }
    public int     CompanyId             { get; set; } = 1;
    public string MedicalLicenseNo { get; set; } = string.Empty;
    public int? PrimarySpecialityId { get; set; }
    public string PrimarySpeciality { get; set; } = string.Empty;
    public string  FullName              { get; set; } = string.Empty;
    public string? Gender                { get; set; }
    public string? PrimarySpecialityName { get; set; }
    public string? DepartmentNames       { get; set; }
    public string? PhoneNumber           { get; set; }
    public string? EmailId               { get; set; }
    public bool    IsActive              { get; set; }
    public string? ConsultingFeeNames    { get; set; }
    /// <summary>True when doctor has at least one OPD-type department mapped.</summary>
    public bool    HasOPDDept            { get; set; }
    public bool    IsReferralDoctor      { get; set; }
    public bool    IsSuspended            { get; set; }   // SQLScripts/2484
    public string? SuspendReason          { get; set; }
    /// <summary>Marketing executive tagged on the doctor (SQLScripts/2441).</summary>
    public string? MarketingExecutiveName { get; set; }
    public string? MarketingExecutiveType { get; set; }
    
    public int     TotalCount            { get; set; }
}

// ── Doctor full detail ───────────────────────────────────────────────────────
public class DoctorDetail
{
    public int      DoctorId              { get; set; }
    public int      CompanyId             { get; set; } = 1;
    public string   FullName              { get; set; } = string.Empty;
    public string   Gender                { get; set; } = string.Empty;
    public DateTime? DateOfBirth          { get; set; }
    public string   EmailId              { get; set; } = string.Empty;
    public string   PhoneNumber          { get; set; } = string.Empty;
    public string?  MedicalLicenseNo     { get; set; }
    public int      PrimarySpecialityId  { get; set; }
    public string?  PrimarySpeciality    { get; set; }
    public int?     SecondarySpecialityId { get; set; }
    public string?  SecondarySpeciality  { get; set; }
    public DateTime? JoiningDate         { get; set; }
    public bool     IsActive             { get; set; }
    public int      CreatedBranchId      { get; set; }
    public DateTime CreatedDate          { get; set; }
    public DateTime? ModifiedDate        { get; set; }
    public List<int> BranchIds           { get; set; } = [];
    public List<int> DepartmentIds       { get; set; } = [];
}

// ── Create / Update request ──────────────────────────────────────────────────
public class DoctorCreateRequest
{
    public int      CompanyId             { get; set; } = 1;
    public string   FullName              { get; set; } = string.Empty;
    public string   Gender                { get; set; } = string.Empty;
    public DateTime? DateOfBirth          { get; set; }
    public string   EmailId               { get; set; } = string.Empty;
    public string   PhoneNumber           { get; set; } = string.Empty;
    public string?  MedicalLicenseNo      { get; set; }
    public int      PrimarySpecialityId   { get; set; }
    public int?     SecondarySpecialityId { get; set; }
    public DateTime? JoiningDate          { get; set; }
    public bool     IsActive              { get; set; } = true;
    public int      CreatedBranchId       { get; set; }
    public List<int> BranchIds            { get; set; } = [];
    public List<int> DepartmentIds        { get; set; } = [];
    public int?     RequestedByUserId     { get; set; }
}


public class DoctorUpdateRequest : DoctorCreateRequest
{
    public int DoctorId { get; set; }
}

/// <summary>Master > Doctor Master list, paged on the server (SQLScripts/2315).</summary>
public class DoctorPagedList
{
    public int TotalDoctors { get; set; }
    public int ActiveDoctors { get; set; }
    public int InactiveDoctors { get; set; }
    public int OpdDoctors { get; set; }
    public int WithFees { get; set; }
    public int FilteredCount { get; set; }
    public int Page { get; set; }
    public int PageSize { get; set; }
    public List<DoctorListItem> Items { get; set; } = [];
    public List<string> Specialities { get; set; } = [];
    public List<DoctorDeptOption> Departments { get; set; } = [];
}

public class DoctorDeptOption
{
    public string Name { get; set; } = "";
    public string Type { get; set; } = "";
}

/// <summary>Doctor Master Excel / CSV download (SQLScripts/2668): every doctor that matches the list's filters, and their fees.</summary>
public class DoctorExport
{
    public List<DoctorExportRow> Doctors { get; set; } = [];
    public List<DoctorExportFee> Fees { get; set; } = [];
}

public class DoctorExportRow
{
    public int DoctorId { get; set; }
    public string FullName { get; set; } = "";
    public string? Gender { get; set; }
    public DateTime? DateOfBirth { get; set; }
    public string? PhoneNumber { get; set; }
    public string? EmailId { get; set; }
    public string? MedicalLicenseNo { get; set; }
    public string? Qualification { get; set; }   // SQLScripts/2685
    public string? PrimarySpeciality { get; set; }
    public string? SecondarySpeciality { get; set; }
    public string Departments { get; set; } = "";
    public string Branches { get; set; } = "";
    public bool IsReferralDoctor { get; set; }
    public bool IsRMO { get; set; }
    public bool IsUnderPayroll { get; set; }
    public string? MarketingExecutiveName { get; set; }
    public string? MarketingExecutiveType { get; set; }
    public bool IsActive { get; set; }
    public bool IsSuspended { get; set; }
    public string? SuspendReason { get; set; }
    public DateTime? SuspendedAt { get; set; }
    public DateTime? JoiningDate { get; set; }
    public DateTime CreatedDate { get; set; }
}

public class DoctorExportFee
{
    public int DoctorId { get; set; }
    public string DoctorName { get; set; } = "";
    public string ServiceName { get; set; } = "";
    public decimal Amount { get; set; }
    public string? BranchName { get; set; }
    public int? GraceTime { get; set; }
}
