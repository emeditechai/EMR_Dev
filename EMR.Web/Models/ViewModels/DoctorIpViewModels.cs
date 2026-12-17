using System.ComponentModel.DataAnnotations;
using EMR.Web.ApiClients.Models;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Models.ViewModels;

public class DoctorIpIndexViewModel
{
    public List<DoctorIpListModel> Items { get; set; } = [];
    public bool? SelectedStatus { get; set; }
    public string? SearchTerm { get; set; }
    public string? BranchName { get; set; }
    public int UnlockMinutesLeft { get; set; }
    public bool IsSuperAdmin { get; set; }
    public List<SelectListItem> StatusOptions { get; set; } = [];
    /// <summary>"Doctor", "Agent" or null (both).</summary>
    public string? SelectedIpFor { get; set; }
}

public class DoctorIpFormViewModel : IValidatableObject
{
    /// <summary>Doctor_IP_Hdr_ID, or Agent_IP_Hdr_ID when <see cref="Ip_For"/> is "Agent".</summary>
    public int Doctor_IP_Hdr_ID { get; set; }

    /// <summary>"Doctor" (referral doctor, Doctor_IP_Hdr) or "Agent" (franchise, Agent_IP_Hdr - SQLScripts/2682).</summary>
    [Display(Name = "IP For")]
    public string Ip_For { get; set; } = "Doctor";
    public bool IsAgent => string.Equals(Ip_For, "Agent", StringComparison.OrdinalIgnoreCase);

    [Display(Name = "Speciality")]
    public int Speciality_ID { get; set; }

    [Display(Name = "Referral Doctor")]
    public int Doctor_ID { get; set; }

    [Display(Name = "Franchise")]
    public int Franchise_ID { get; set; }

    public int Branch_ID { get; set; }
    public string? Branch_Name { get; set; }

    [Required(ErrorMessage = "Effective From is required.")]
    [DataType(DataType.Date)]
    [Display(Name = "Effective From")]
    public DateTime Effective_From { get; set; } = DateTime.Today;

    [Required(ErrorMessage = "Effective To is required.")]
    [DataType(DataType.Date)]
    [Display(Name = "Effective To")]
    public DateTime Effective_To { get; set; } = new DateTime(DateTime.Today.Year, 12, 31);

    [Required(ErrorMessage = "Frequency of Disbursal is required.")]
    [Display(Name = "Frequency of Disbursal")]
    public string Frequency_Of_Disbursal { get; set; } = "Monthly";

    [Display(Name = "Active")]
    public bool IsActive { get; set; } = true;

    /// <summary>Grid rows as JSON: [{Test_ID, Commission_Rate, ...display fields}].</summary>
    public string DetailsJson { get; set; } = "[]";

    public string? CopiedFrom { get; set; }

    public List<SelectListItem> SpecialityOptions { get; set; } = [];
    public List<SelectListItem> DoctorOptions { get; set; } = [];
    public List<SelectListItem> FranchiseOptions { get; set; } = [];
    public List<SelectListItem> DepartmentOptions { get; set; } = [];
    public List<SelectListItem> CopySourceOptions { get; set; } = [];

    public IEnumerable<ValidationResult> Validate(ValidationContext validationContext)
    {
        if (IsAgent)
        {
            if (Franchise_ID <= 0) yield return new ValidationResult("Franchise is required.", [nameof(Franchise_ID)]);
        }
        else
        {
            if (Speciality_ID <= 0) yield return new ValidationResult("Speciality is required.", [nameof(Speciality_ID)]);
            if (Doctor_ID <= 0) yield return new ValidationResult("Doctor is required.", [nameof(Doctor_ID)]);
        }
    }
}

public class DoctorIpUnlockViewModel
{
    [Required(ErrorMessage = "Enter the access code.")]
    [Display(Name = "Access Code")]
    public string Code { get; set; } = string.Empty;

    public string? ReturnUrl { get; set; }
    public bool IsConfigured { get; set; }
    public bool IsLockedOut { get; set; }
    public int LockedMinutesLeft { get; set; }
    public int AttemptsLeft { get; set; }
    public bool IsSuperAdmin { get; set; }
}

public class DoctorIpSetCodeViewModel
{
    public bool IsConfigured { get; set; }

    [Display(Name = "Current Access Code")]
    public string? CurrentCode { get; set; }

    [Required(ErrorMessage = "Enter the new access code.")]
    [StringLength(100, MinimumLength = 6, ErrorMessage = "The access code must be at least 6 characters.")]
    [Display(Name = "New Access Code")]
    public string NewCode { get; set; } = string.Empty;

    [Required(ErrorMessage = "Confirm the new access code.")]
    [Compare(nameof(NewCode), ErrorMessage = "The codes do not match.")]
    [Display(Name = "Confirm New Access Code")]
    public string ConfirmCode { get; set; } = string.Empty;
}
