using System.ComponentModel.DataAnnotations;
using System.ComponentModel.DataAnnotations.Schema;

namespace EMR.Web.Models.Entities;

[Table("DoctorMaster", Schema = "dbo")]
public class DoctorMaster
{
    [Key]
    public int DoctorId { get; set; }
    public int CompanyId { get; set; } = 1;

    [Required, MaxLength(20)]
    public string NamePrefix { get; set; } = "Dr.";

    [Required, MaxLength(150)]
    public string FullName { get; set; } = string.Empty;

    [Required, MaxLength(20)]
    public string Gender { get; set; } = string.Empty;

    public DateTime? DateOfBirth { get; set; }

    [Required, MaxLength(150)]
    public string EmailId { get; set; } = string.Empty;

    [Required, MaxLength(20)]
    public string PhoneNumber { get; set; } = string.Empty;

    [MaxLength(80)]
    public string? MedicalLicenseNo { get; set; }
    /// <summary>e.g. "MBBS, MD (Pathology)" - printed under the doctor's signature on LAB reports (SQLScripts/2685).</summary>
    public string? Qualification { get; set; }

    public int PrimarySpecialityId { get; set; }
    public int? SecondarySpecialityId { get; set; }
    public DateTime? JoiningDate { get; set; }

    public bool IsActive { get; set; } = true;

    /// <summary>Doctor Master "Is Referral Doctor" (default No).</summary>
    public bool IsReferralDoctor { get; set; }

    /// <summary>SQLScripts/2622: Resident Medical Officer - only with an IPD-type department (else saved as No).</summary>
    public bool IsRMO { get; set; }

    /// <summary>SQLScripts/2622: on the hospital's payroll (salaried).</summary>
    public bool IsUnderPayroll { get; set; }

    /// <summary>Doctor Master "Is Suspended" (SQLScripts/2484): a reason is required; who / when are recorded.</summary>
    public bool IsSuspended { get; set; }
    public string? SuspendReason { get; set; }
    public int? SuspendedBy { get; set; }
    public DateTime? SuspendedAt { get; set; }
    public int CreatedBranchId { get; set; }

    /// <summary>Optional FK to Users.Id — set when the doctor is given a login account.</summary>
    public int? LinkedUserId { get; set; }

    public int? CreatedBy { get; set; }
    public DateTime CreatedDate { get; set; } = DateTime.Now;
    public int? ModifiedBy { get; set; }
    public DateTime? ModifiedDate { get; set; }
}
