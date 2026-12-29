using System.ComponentModel.DataAnnotations;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Models.ViewModels;

public class DoctorFormViewModel
{
    public int DoctorId { get; set; }

    [Required(ErrorMessage = "Prefix is required.")]
    [MaxLength(20)]
    [Display(Name = "Prefix")]
    public string NamePrefix { get; set; } = "Dr.";

    public List<SelectListItem> PrefixOptions { get; set; } = new()
    {
        new() { Value = "Dr.", Text = "Dr." },
        new() { Value = "Prof.", Text = "Prof." },
        new() { Value = "Mr.", Text = "Mr." },
        new() { Value = "Ms.", Text = "Ms." }
    };

    [Required(ErrorMessage = "Doctor Name is required.")]
    [MaxLength(150, ErrorMessage = "Maximum 150 characters allowed.")]
    [Display(Name = "Doctor Name")]
    public string FullName { get; set; } = string.Empty;

    [Required(ErrorMessage = "Gender is required.")]
    [Display(Name = "Gender")]
    public string Gender { get; set; } = string.Empty;

    [DataType(DataType.Date)]
    [Display(Name = "Date of Birth")]
    public DateTime? DateOfBirth { get; set; }

    // required or not by Hospital Settings > LAB > Doctor Email & Phone Mandatory (SQLScripts/2678) - checked in the controller
    [EmailAddress(ErrorMessage = "Enter a valid email address.")]
    [MaxLength(150)]
    [Display(Name = "Email ID")]
    public string? EmailId { get; set; }

    [RegularExpression(@"^(?:\+?91[\- ]?|0)?[6-9]\d{9}$", ErrorMessage = "Enter a valid 10-digit mobile number (starts with 6-9; +91 optional).")]
    [Display(Name = "Phone Number")]
    public string? PhoneNumber { get; set; }

    /// <summary>SQLScripts/2678: the signed-in branch's setting, filled by the server (never read from the post).</summary>
    public bool EmailPhoneMandatory { get; set; } = true;

    [MaxLength(80)]
    [Display(Name = "Medical License / MMC")]
    public string? MedicalLicenseNo { get; set; }

    /// <summary>SQLScripts/2685: printed under the doctor's signature on LAB / Microbiology / Image reports.</summary>
    [MaxLength(200, ErrorMessage = "Qualification can be up to 200 characters.")]
    [Display(Name = "Qualification")]
    public string? Qualification { get; set; }

    [Required(ErrorMessage = "Primary Speciality is required.")]
    [Display(Name = "Speciality (Primary)")]
    public int? PrimarySpecialityId { get; set; }

    [Display(Name = "Secondary Speciality")]
    public int? SecondarySpecialityId { get; set; }

    [DataType(DataType.Date)]
    [Display(Name = "Joining Date")]
    public DateTime? JoiningDate { get; set; }

    /// <summary>Master > General > Marketing Executive (SQLScripts/2440 / 2441): optional, an active executive.</summary>
    [Display(Name = "Marketing Executive")]
    public int? MarketingExecutiveId { get; set; }

    /// <summary>Active executives grouped by type (OPD / LAB / IPD / MED); an inactive one already on the doctor is added, marked.</summary>
    public List<SelectListItem> MarketingExecutiveOptions { get; set; } = new();

    [Display(Name = "Active")]
    public bool IsActive { get; set; } = true;

    [Display(Name = "Is Referral Doctor")]
    public bool IsReferralDoctor { get; set; }

    /// <summary>SQLScripts/2622: Resident Medical Officer - can be set only while an IPD-type department is selected.</summary>
    [Display(Name = "Is RMO")]
    public bool IsRMO { get; set; }

    /// <summary>SQLScripts/2622: on the hospital's payroll (salaried).</summary>
    [Display(Name = "Is Under Payroll")]
    public bool IsUnderPayroll { get; set; }

    /// <summary>SQLScripts/2484: a suspended doctor needs a reason (asked in a popup, checked by the server).</summary>
    [Display(Name = "Is Suspended")]
    public bool IsSuspended { get; set; }

    [Display(Name = "Reason for suspension"), StringLength(500)]
    public string? SuspendReason { get; set; }

    /// <summary>Shown on the Edit page: when and by whom the doctor was suspended.</summary>
    public DateTime? SuspendedAt { get; set; }
    public string? SuspendedByName { get; set; }

    // ── Login Account Section ─────────────────────────────────────────────────
    /// <summary>Flag: if true, create/update a linked User login account for this doctor.</summary>
    [Display(Name = "Is Login Required")]
    public bool IsLoginRequired { get; set; }

    /// <summary>FK to Users.Id — populated when editing a doctor that already has a login.</summary>
    public int? LinkedUserId { get; set; }

    /// <summary>
    /// The doctor's own login (Users.User_Type = 'D', ReferenceUserID = DoctorId), whether switched on or not.
    /// Set by the server only; a switched-off login is re-activated, never duplicated.
    /// </summary>
    public int? LoginAccountId { get; set; }

    /// <summary>Login username for the doctor's system account.</summary>
    [MaxLength(100)]
    [Display(Name = "Username")]
    public string? LoginUsername { get; set; }

    /// <summary>Plain-text password — hashed before persisting. Optional on edit.</summary>
    [DataType(DataType.Password)]
    [Display(Name = "Password")]
    public string? LoginPassword { get; set; }

    /// <summary>Confirmation of the password — validated client & server side.</summary>
    [DataType(DataType.Password)]
    [Display(Name = "Confirm Password")]
    public string? LoginConfirmPassword { get; set; }

    public List<int> SelectedBranchIds { get; set; } = [];
    public List<int> SelectedDepartmentIds { get; set; } = [];

    public bool CanAssignMultipleBranches { get; set; }
    public int CurrentBranchId { get; set; }
    public string CurrentBranchName { get; set; } = string.Empty;

    public List<SelectListItem> BranchOptions { get; set; } = [];
    public List<SelectListItem> SpecialityOptions { get; set; } = [];
    public List<SelectListItem> DepartmentOptions { get; set; } = [];
    /// <summary>The IPD-type departments among DepartmentOptions (Is RMO is offered only with one of them selected).</summary>
    public List<int> IpdDepartmentIds { get; set; } = [];
}

/// <summary>Master > Doctor Master list, one page of doctors from the server (SQLScripts/2315).</summary>
public class DoctorListPageViewModel
{
    public List<DoctorListItemViewModel> Items { get; set; } = new();
    public int TotalDoctors { get; set; }
    public int ActiveDoctors { get; set; }
    public int InactiveDoctors { get; set; }
    public int OpdDoctors { get; set; }
    public int WithFees { get; set; }
    public int FilteredCount { get; set; }
    public int Page { get; set; } = 1;
    public int PageSize { get; set; } = 25;
    public string? Search { get; set; }
    public string? Status { get; set; }
    public string? Referral { get; set; }
    public string? Speciality { get; set; }
    public string? Department { get; set; }
    /// <summary>2469: OPD / LAB / IPD / MED - doctors having a department of that type.</summary>
    public string? DeptType { get; set; }
    public int? DoctorId { get; set; }
    public List<string> Specialities { get; set; } = new();
    /// <summary>Department name and its type (OPD / IPD / LAB) for the filter labels.</summary>
    public List<(string Name, string Type)> Departments { get; set; } = new();
    public int TotalPages => PageSize > 0 ? Math.Max(1, (int)Math.Ceiling(FilteredCount / (double)PageSize)) : 1;
    public bool HasFilter => !string.IsNullOrWhiteSpace(Search) || !string.IsNullOrWhiteSpace(Status) || !string.IsNullOrWhiteSpace(Referral)
                             || !string.IsNullOrWhiteSpace(Speciality) || !string.IsNullOrWhiteSpace(Department) || !string.IsNullOrWhiteSpace(DeptType) || DoctorId is > 0;
}

public class DoctorListItemViewModel
{
    public int DoctorId { get; set; }
    public string FullName { get; set; } = string.Empty;
    public string PrimarySpecialityName { get; set; } = string.Empty;
    public string DepartmentNames { get; set; } = string.Empty;
    public string PhoneNumber { get; set; } = string.Empty;
    public string EmailId { get; set; } = string.Empty;
    public bool IsActive { get; set; }
    /// <summary>Comma-separated "ItemName (₹Charges)" for all mapped consulting fees.</summary>
    public string ConsultingFeeNames { get; set; } = string.Empty;
    /// <summary>True when doctor has at least one OPD-type department mapped.</summary>
    public bool HasOPDDept { get; set; }
    public bool IsReferralDoctor { get; set; }
    /// <summary>SQLScripts/2484.</summary>
    public bool IsSuspended { get; set; }
    public string? SuspendReason { get; set; }
    /// <summary>Marketing executive tagged on the doctor (SQLScripts/2441), shown as a tag.</summary>
    public string? MarketingExecutiveName { get; set; }
    public string? MarketingExecutiveType { get; set; }
}

public class ConsultingFeeItemDto
{
    public int MappingId   { get; set; }
    public int ServiceId   { get; set; }
    public string ItemCode  { get; set; } = string.Empty;
    public string ItemName  { get; set; } = string.Empty;
    public decimal ItemCharges { get; set; }
    public string? ConsultingType { get; set; }
    public int? GraceTime { get; set; }
}

public class ConsultingServiceOptionDto
{
    public int ServiceId    { get; set; }
    public string ItemCode   { get; set; } = string.Empty;
    public string ItemName   { get; set; } = string.Empty;
    public decimal ItemCharges { get; set; }
    public string? ConsultingType { get; set; }
    public string Label => $"{ItemCode} — {ItemName} ({EMR.Common.EmrCurrency.Format(ItemCharges)})";
}

public class DoctorDetailsViewModel
{
    public int DoctorId { get; set; }
    public string FullName { get; set; } = string.Empty;
    public string Gender { get; set; } = string.Empty;
    public DateTime? DateOfBirth { get; set; }
    public string EmailId { get; set; } = string.Empty;
    public string PhoneNumber { get; set; } = string.Empty;
    public string? MedicalLicenseNo { get; set; }
    public string? Qualification { get; set; }   // SQLScripts/2685

    public int PrimarySpecialityId { get; set; }
    public string PrimarySpecialityName { get; set; } = string.Empty;

    public int? SecondarySpecialityId { get; set; }
    public string? SecondarySpecialityName { get; set; }

    public DateTime? JoiningDate { get; set; }
    public bool IsActive { get; set; }
    public bool IsReferralDoctor { get; set; }
    public bool IsRMO { get; set; }            // SQLScripts/2622
    public bool IsUnderPayroll { get; set; }   // SQLScripts/2622

    // Suspension (SQLScripts/2484)
    public bool IsSuspended { get; set; }
    public string? SuspendReason { get; set; }
    public DateTime? SuspendedAt { get; set; }
    public string? SuspendedByName { get; set; }

    // Marketing executive (SQLScripts/2441)
    public string? MarketingExecutiveName { get; set; }
    public string? MarketingExecutiveCode { get; set; }
    public string? MarketingExecutiveType { get; set; }
    public string? MarketingExecutivePhone { get; set; }
    public bool MarketingExecutiveActive { get; set; }

    public List<string> BranchNames { get; set; } = [];
    public List<string> DepartmentNames { get; set; } = [];
    public List<ConsultingFeeItemDto> ConsultingFees { get; set; } = [];

    public int? LinkedUserId { get; set; }
    public string? LoginUsername { get; set; }
    public bool IsLoginActive { get; set; }

    public DateTime CreatedDate { get; set; }
    public DateTime? ModifiedDate { get; set; }
}
