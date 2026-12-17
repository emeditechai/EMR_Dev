using System.ComponentModel.DataAnnotations;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Models.ViewModels;

public class UserListItemViewModel
{
    public int Id { get; set; }

    /// <summary>Users.User_Type ('U' general, 'D' doctor, 'F' franchise, 'C' company) and the record a login belongs to.</summary>
    public string UserType { get; set; } = "U";
    public int? ReferenceUserId { get; set; }
    /// <summary>Name of the record the login belongs to (e.g. the doctor), for a login created from another master.</summary>
    public string? ReferenceName { get; set; }
    /// <summary>A login created from another master: its name, e-mail, phone, username and status are maintained there.</summary>
    public bool IsLinkedLogin => UserType != "U" && ReferenceUserId.HasValue;
    public string Username { get; set; } = string.Empty;
    public string EmployeeCode { get; set; } = string.Empty;
    public string FullName { get; set; } = string.Empty;
    public string Email { get; set; } = string.Empty;
    public bool IsActive { get; set; }
    public bool IsNursingStaff { get; set; }
    public bool IsPhlebotomist { get; set; }
    public bool IsPathologist { get; set; }
    public bool IsLabTechnician { get; set; }
    public bool IsLogisticsBoy { get; set; }
    public string Branches { get; set; } = string.Empty;
    public string DepartmentNames { get; set; } = string.Empty;
    public string? ProfilePicturePath { get; set; }
    /// <summary>True when a pathologist signature image has been uploaded.</summary>
    public bool HasSignature { get; set; }
    public int FailedLoginAttempts { get; set; }
    /// <summary>Set while the account is locked after wrong passwords (SQLScripts/2320).</summary>
    public DateTime? LockedUntil { get; set; }
}

/// <summary>Settings > User Master list, one page of users from the server (SQLScripts/2314).</summary>
public class UserListPageViewModel
{
    public List<UserListItemViewModel> Items { get; set; } = new();
    public int TotalUsers { get; set; }
    public int ActiveUsers { get; set; }
    public int InactiveUsers { get; set; }
    public int Pathologists { get; set; }
    public int PathologistsSigned { get; set; }
    public int LabTechnicians { get; set; }
    public int LockedUsers { get; set; }
    /// <summary>Users matching the filter (all pages).</summary>
    public int FilteredCount { get; set; }
    public int Page { get; set; } = 1;
    public int PageSize { get; set; } = 25;
    public string? Search { get; set; }
    public string? UserType { get; set; }
    public string? Status { get; set; }
    public string? Role { get; set; }
    /// <summary>2580: security role filter (Roles master) and the roles offered, with users holding each.</summary>
    public int? RoleId { get; set; }
    public List<(int Id, string Name, int Users)> Roles { get; set; } = new();
    public int TotalPages => PageSize > 0 ? Math.Max(1, (int)Math.Ceiling(FilteredCount / (double)PageSize)) : 1;
    public bool HasFilter => !string.IsNullOrWhiteSpace(Search) || !string.IsNullOrWhiteSpace(UserType) || !string.IsNullOrWhiteSpace(Status) || !string.IsNullOrWhiteSpace(Role) || RoleId.HasValue;
}

public class UserFormViewModel
{
    public int Id { get; set; }

    /// <summary>Users.User_Type ('U' general, 'D' doctor, 'F' franchise, 'C' company) and the record a login belongs to.</summary>
    public string UserType { get; set; } = "U";
    public int? ReferenceUserId { get; set; }
    /// <summary>Name of the record the login belongs to (e.g. the doctor), for a login created from another master.</summary>
    public string? ReferenceName { get; set; }
    /// <summary>A login created from another master: its name, e-mail, phone, username and status are maintained there.</summary>
    public bool IsLinkedLogin => UserType != "U" && ReferenceUserId.HasValue;

    [MaxLength(50)]
    [Display(Name = "Employee Code")]
    public string? EmployeeCode { get; set; }

    /// <summary>Shown read-only: the e-mail for users created since sign-in by e-mail (SQLScripts/2307).</summary>
    [MaxLength(100)]
    public string Username { get; set; } = string.Empty;

    /// <summary>The sign-in (SQLScripts/2307): required and unique in the whole application.</summary>
    [EmailAddress(ErrorMessage = "Enter a valid e-mail address.")]
    [MaxLength(100, ErrorMessage = "E-mail can be up to 100 characters.")]
    public string? Email { get; set; }

    /// <summary>The e-mail can be changed here: every login except a franchise / company one (a doctor's e-mail is kept in
    /// step with Doctor Master, SQLScripts/2307).</summary>
    public bool EmailEditable => !IsLinkedLogin || UserType == "D";

    [Display(Name = "Password")]
    [DataType(DataType.Password)]
    public string? Password { get; set; }

    [Display(Name = "Confirm Password")]
    [DataType(DataType.Password)]
    [Compare(nameof(Password), ErrorMessage = "Passwords do not match.")]
    public string? ConfirmPassword { get; set; }

    [Required]
    [MaxLength(100)]
    [Display(Name = "First Name")]
    public string FirstName { get; set; } = string.Empty;

    [Required]
    [MaxLength(100)]
    [Display(Name = "Last Name")]
    public string LastName { get; set; } = string.Empty;

    [Phone]
    [Display(Name = "Phone Number")]
    public string? PhoneNumber { get; set; }

    [Display(Name = "Profile Picture")]
    public IFormFile? ProfilePictureFile { get; set; }

    public string? ExistingProfilePicturePath { get; set; }

    /// <summary>Pathologist signature upload (.png / .jpg / .jpeg, up to 2 MB).</summary>
    [Display(Name = "Signature")]
    public IFormFile? SignatureFile { get; set; }

    /// <summary>The stored signature file name (empty = none). Never posted back as a path the user controls.</summary>
    public string? ExistingSignaturePath { get; set; }

    /// <summary>Tick to delete the stored signature.</summary>
    public bool RemoveSignature { get; set; }

    public bool IsActive { get; set; } = true;

    [Display(Name = "Is Nursing Staff")]
    public bool IsNursingStaff { get; set; }

    [Display(Name = "Is Phlebotomist")]
    public bool IsPhlebotomist { get; set; }

    [Display(Name = "Is Pathologist")]
    public bool IsPathologist { get; set; }

    [Display(Name = "Is Lab Technician")]
    public bool IsLabTechnician { get; set; }

    [Display(Name = "Is Logistics Boy")]
    public bool IsLogisticsBoy { get; set; }

    [Display(Name = "Is Vehicle Available")]
    public bool IsVehicleAvailable { get; set; }

    [MaxLength(50)]
    [Display(Name = "Vehicle Reg No")]
    public string? VehicleRegNo { get; set; }

    [DataType(DataType.Date)]
    [Display(Name = "Date of Joining")]
    public DateTime? DateOfJoining { get; set; }

    [DataType(DataType.Date)]
    [Display(Name = "Date of Birth")]
    public DateTime? DateOfBirth { get; set; }

    [MaxLength(500)]
    [Display(Name = "Address")]
    public string? Address { get; set; }

    [MaxLength(20)]
    [Display(Name = "Pincode")]
    public string? Pincode { get; set; }

    [Display(Name = "Country")]
    public int? CountryId { get; set; }

    [Display(Name = "State")]
    public int? StateId { get; set; }

    [Display(Name = "City")]
    public int? CityId { get; set; }

    [MaxLength(100)]
    [Display(Name = "Certification No")]
    public string? CertificationNo { get; set; }

    [MaxLength(100)]
    [Display(Name = "Registration No")]
    public string? RegistrationNo { get; set; }

    /// <summary>SQLScripts/2686: printed under the pathologist's signature on LAB / Microbiology / Image reports.</summary>
    [MaxLength(200, ErrorMessage = "Qualification can be up to 200 characters.")]
    [Display(Name = "Qualification")]
    public string? Qualification { get; set; }

    [Display(Name = "Shift Slot")]
    public int? ShiftSlotId { get; set; }

    [Display(Name = "Assigned Zone")]
    public int? AssignedZoneId { get; set; }

    /// <summary>Every area the phlebotomist covers (SQLScripts/2389); AssignedZoneId is the main one of these.</summary>
    [Display(Name = "Assigned Zones")]
    public List<int> AssignedZoneIds { get; set; } = new();

    [Display(Name = "Daily Collection Target")]
    [Range(0, 999999999.99, ErrorMessage = "Daily collection target must be a positive value.")]
    public decimal? DailyCollectionTarget { get; set; }

    [Display(Name = "Lab Shift")]
    public int? LabTechnicianShiftSlotId { get; set; }

    [MaxLength(250)]
    [Display(Name = "Analyzer Trained On")]
    public string? AnalyzerTrainedOn { get; set; }

    public List<SelectListItem> CountryOptions { get; set; } = new();
    public List<SelectListItem> StateOptions { get; set; } = new();
    public List<SelectListItem> CityOptions { get; set; } = new();
    public List<SelectListItem> ShiftSlotOptions { get; set; } = new();
    public List<SelectListItem> AssignedZoneOptions { get; set; } = new();
    public List<SelectListItem> LabShiftSlotOptions { get; set; } = new();
    public List<SelectListItem> LabAnalyzerOptions { get; set; } = new();

    public List<int> SelectedBranchIds { get; set; } = new();
    public List<int> SelectedRoleIds { get; set; } = new();
    /// <summary>Roles per branch, posted as "branchId:roleId" pairs.</summary>
    public List<string> SelectedBranchRoles { get; set; } = new();
    public List<int> SelectedDepartmentIds { get; set; } = new();

    /// <summary>Lab Test Categories a pathologist may sign off; always a subset of the granted departments.</summary>
    [Display(Name = "Test Categories")]
    public List<int> SelectedTestCategoryIds { get; set; } = new();

    /// <summary>Categories of the user's current departments, used to render the assignment dropdown.</summary>
    public List<TestCategoryOptionItem> TestCategoryOptions { get; set; } = new();

    public List<SelectListItem> BranchOptions { get; set; } = new();

    /// <summary>Reports To: the user this user reports to (SQLScripts/2305).</summary>
    [Display(Name = "Reports To")]
    public int? ReportsToUserId { get; set; }
    public List<SelectListItem> ReportsToOptions { get; set; } = new();
    public List<SelectListItem> DepartmentOptions { get; set; } = new();
    public List<BranchRoleGroup> BranchRoleGroups { get; set; } = new();
}

/// <summary>One assignable Lab Test Category, grouped under its department.</summary>
public class TestCategoryOptionItem
{
    public int CategoryId { get; set; }
    public string CategoryName { get; set; } = string.Empty;
    public int? DepartmentId { get; set; }
    public string DepartmentName { get; set; } = string.Empty;
}

public class BranchRoleGroup
{
    public int BranchId { get; set; }
    public string BranchName { get; set; } = string.Empty;
    public List<RoleItem> Roles { get; set; } = new();
}

public class RoleItem
{
    public int Id { get; set; }
    public string Name { get; set; } = string.Empty;
}

public class UserDetailsViewModel
{
    public int Id { get; set; }

    /// <summary>Reports To (SQLScripts/2305): the name of the user this user reports to.</summary>
    public string? ReportsToName { get; set; }

    /// <summary>Users.User_Type ('U' general, 'D' doctor, 'F' franchise, 'C' company) and the record a login belongs to.</summary>
    public string UserType { get; set; } = "U";
    public int? ReferenceUserId { get; set; }
    /// <summary>Name of the record the login belongs to (e.g. the doctor), for a login created from another master.</summary>
    public string? ReferenceName { get; set; }
    /// <summary>A login created from another master: its name, e-mail, phone, username and status are maintained there.</summary>
    public bool IsLinkedLogin => UserType != "U" && ReferenceUserId.HasValue;
    public string Username { get; set; } = string.Empty;
    public string EmployeeCode { get; set; } = string.Empty;
    public string? Email { get; set; }
    public string FirstName { get; set; } = string.Empty;
    public string LastName { get; set; } = string.Empty;
    public string? PhoneNumber { get; set; }
    public DateTime? DateOfJoining { get; set; }
    public DateTime? DateOfBirth { get; set; }
    public string? Address { get; set; }
    public string? Pincode { get; set; }
    public string? CountryName { get; set; }
    public string? StateName { get; set; }
    public string? CityName { get; set; }
    public bool IsActive { get; set; }
    public bool IsNursingStaff { get; set; }
    public bool IsPhlebotomist { get; set; }
    public bool IsPathologist { get; set; }
    public bool IsLabTechnician { get; set; }
    public bool IsLogisticsBoy { get; set; }

    public bool IsVehicleAvailable { get; set; }
    public string? VehicleRegNo { get; set; }

    public string? CertificationNo { get; set; }
    public string? RegistrationNo { get; set; }
    public string? Qualification { get; set; }   // SQLScripts/2686
    public List<string> PathologistCategoryNames { get; set; } = new();
    public int? ShiftSlotId { get; set; }
    public string? ShiftSlotName { get; set; }
    public int? AssignedZoneId { get; set; }
    public string? AssignedZoneName { get; set; }
    public decimal? DailyCollectionTarget { get; set; }

    public int? LabTechnicianShiftSlotId { get; set; }
    public string? LabTechnicianShiftSlotName { get; set; }
    public string? AnalyzerTrainedOn { get; set; }

    public bool IsLockedOut { get; set; }
    public DateTime? LastLoginDate { get; set; }
    public DateTime CreatedDate { get; set; }
    public DateTime? LastModifiedDate { get; set; }
    public string? ProfilePicturePath { get; set; }
    public bool HasSignature { get; set; }
    public List<string> Branches { get; set; } = new();
    public List<string> DepartmentNames { get; set; } = new();
    public List<BranchRoleDetailItem> BranchRoleMappings { get; set; } = new();
}

public class BranchRoleDetailItem
{
    public string BranchName { get; set; } = string.Empty;
    public string? EmployeeCode { get; set; }
    public List<string> Roles { get; set; } = new();
}

/// <summary>Views/Users/_UserTypeBadge: the user type and the record a login belongs to.</summary>
public record UserTypeBadgeModel(string UserType, int? ReferenceUserId, string? ReferenceName);
