using System.ComponentModel.DataAnnotations;

namespace EMR.Web.Models.Entities;

public class CompanyMaster
{
    [Key]
    public int CompanyId { get; set; }

    [Required]
    [MaxLength(50)]
    public string CompanyCode { get; set; } = string.Empty;

    [Required]
    [MaxLength(200)]
    public string CompanyName { get; set; } = string.Empty;

    [MaxLength(200)]
    public string? LegalName { get; set; }

    [MaxLength(50)]
    public string? RegistrationNumber { get; set; }

    [MaxLength(50)]
    public string? GSTIN { get; set; }

    [MaxLength(50)]
    public string? PAN { get; set; }

    [MaxLength(200)]
    [EmailAddress]
    public string? Email { get; set; }

    [MaxLength(50)]
    public string? Phone { get; set; }

    [MaxLength(200)]
    public string? Website { get; set; }

    [MaxLength(500)]
    public string? LogoPath { get; set; }

    [MaxLength(500)]
    public string? Address { get; set; }

    [MaxLength(100)]
    public string? Country { get; set; }

    [MaxLength(100)]
    public string? State { get; set; }

    [MaxLength(100)]
    public string? City { get; set; }

    [MaxLength(20)]
    public string? Pincode { get; set; }

    public bool IsActive { get; set; } = true;

    /// <summary>One ABDM HFR ID for every branch (SQLScripts/2605): saving it on a branch writes it to all, new branches get it.</summary>
    public bool HfrSameForAllBranches { get; set; }
    public int? CreatedBy { get; set; }
    /// <summary>Web sign-in of the company's users is allowed only from Valid From to Valid To (both included), SQLScripts/2472.</summary>
    [System.ComponentModel.DataAnnotations.Schema.Column(TypeName = "date")]
    public DateTime ValidFrom { get; set; } = DateTime.Today;
    [System.ComponentModel.DataAnnotations.Schema.Column(TypeName = "date")]
    public DateTime ValidTo { get; set; } = DateTime.Today.AddYears(1);

    public DateTime CreatedDate { get; set; } = DateTime.Now;
    public int? ModifiedBy { get; set; }
    public DateTime? ModifiedDate { get; set; }

    public ICollection<BranchMaster> Branches { get; set; } = new List<BranchMaster>();
    public ICollection<User> Users { get; set; } = new List<User>();
    public ICollection<Role> Roles { get; set; } = new List<Role>();
}
