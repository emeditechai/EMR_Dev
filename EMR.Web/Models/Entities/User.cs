using System.ComponentModel.DataAnnotations;

namespace EMR.Web.Models.Entities;

public class User
{
    public int Id { get; set; }

    [Required]
    [MaxLength(100)]
    public string Username { get; set; } = string.Empty;

    [MaxLength(200)]
    public string? Email { get; set; }

    /// <summary>The user's row in the central user register (Central_Lic_DB.dbo.Central_Users.ID, SQLScripts/2470 / 2471).</summary>
    public long? CentralUserID { get; set; }

    [Required]
    public string PasswordHash { get; set; } = string.Empty;

    [MaxLength(255)]
    public string? Salt { get; set; }

    [MaxLength(100)]
    public string? FirstName { get; set; }

    [MaxLength(100)]
    public string? LastName { get; set; }

    [MaxLength(20)]
    public string? PhoneNumber { get; set; }

    [MaxLength(20)]
    public string? Phone { get; set; }

    [MaxLength(200)]
    public string? FullName { get; set; }

    [MaxLength(300)]
    public string? ProfilePicturePath { get; set; }

    /// <summary>File name of the pathologist's signature image, stored in App_Data/signatures (not a public path).</summary>
    [MaxLength(300)]
    public string? SignaturePath { get; set; }

    [MaxLength(100)]
    public string? Role { get; set; }

    [MaxLength(250)]
    public string? DepartmentIds { get; set; }

    /// <summary>CSV of LabTestCategoryMaster.Category_ID a pathologist is authorised to sign off.</summary>
    [MaxLength(500)]
    public string? PathologistCategoryIds { get; set; }

    public DateTime? DateOfJoining { get; set; }
    public DateTime? DateOfBirth { get; set; }

    [MaxLength(500)]
    public string? Address { get; set; }

    [MaxLength(20)]
    public string? Pincode { get; set; }

    public int? CountryId { get; set; }
    public CountryMaster? Country { get; set; }

    public int? StateId { get; set; }
    public StateMaster? State { get; set; }

    public int? CityId { get; set; }
    public CityMaster? City { get; set; }

    public bool IsActive { get; set; } = true;
    /// <summary>Break-glass account outside the permission model. Set only in the database - never bind from a form.</summary>
    public bool IsSuperAdmin { get; private set; }
    public bool IsNursingStaff { get; set; }
    public bool IsPhlebotomist { get; set; }
    public bool IsPathologist { get; set; }
    public bool IsLabTechnician { get; set; }
    public bool IsLogisticsBoy { get; set; }
    public bool IsVehicleAvailable { get; set; }

    [MaxLength(50)]
    public string? VehicleRegNo { get; set; }

    [MaxLength(100)]
    public string? CertificationNo { get; set; }

    [MaxLength(100)]
    public string? RegistrationNo { get; set; }
    /// <summary>Pathologist's qualification, printed under the signature on LAB reports (SQLScripts/2686).</summary>
    [MaxLength(200)]
    public string? Qualification { get; set; }
    public int? ShiftSlotId { get; set; }
    public ShiftMaster? ShiftSlot { get; set; }
    public int? AssignedZoneId { get; set; }
    public AreaMaster? AssignedZone { get; set; }
    public decimal? DailyCollectionTarget { get; set; }

    public int? LabTechnicianShiftSlotId { get; set; }
    public ShiftMaster? LabTechnicianShiftSlot { get; set; }

    [MaxLength(250)]
    public string? AnalyzerTrainedOn { get; set; }
    public bool IsLockedOut { get; set; }
    public int FailedLoginAttempts { get; set; }
    public DateTime? LastLoginDate { get; set; }
    public DateTime CreatedDate { get; set; } = DateTime.Now;
    public DateTime? LastModifiedDate { get; set; }
    public bool MustChangePassword { get; set; }
    public DateTime? PasswordLastChanged { get; set; }
    public bool RequiresMFA { get; set; }


    public int? CompanyId { get; set; } = 1;
    public CompanyMaster? Company { get; set; }

    /// <summary>What the login is (column User_Type): see <see cref="UserTypes"/>. 'U' for users created in User Master.</summary>
    public string UserType { get; set; } = UserTypes.General;
    /// <summary>
    /// The record a login created from another master belongs to (column ReferenceUserID): the DoctorId for a doctor
    /// login, the franchise / corporate id for 'F' / 'C'; null for a general user.
    /// </summary>
    public int? ReferenceUserId { get; set; }

    /// <summary>The user this user reports to - any user of the same company (SQLScripts/2305); null = nobody.</summary>
    public int? ReportsToUserId { get; set; }

    public ICollection<UserBranch> UserBranches { get; set; } = new List<UserBranch>();
    public ICollection<UserRole> UserRoles { get; set; } = new List<UserRole>();
}

/// <summary>Users.User_Type values (SQLScripts/2197).</summary>
public static class UserTypes
{
    public const string General = "U";    // created in User Master
    public const string Doctor = "D";     // created from Doctor Master; ReferenceUserID = DoctorMaster.DoctorId
    public const string Franchise = "F";  // ReferenceUserID = LabFranchiseMaster.Franchise_ID
    public const string Company = "C";    // ReferenceUserID = CorporateMaster.Corporate_ID

    public static string Label(string? type) => type switch
    {
        Doctor => "Doctor",
        Franchise => "Franchise",
        Company => "Company",
        _ => "General"
    };
}
