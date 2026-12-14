using System.ComponentModel.DataAnnotations;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Models.ViewModels;

/// <summary>A ward type of dbo.WardType (SQLScripts/2663), from EMR.Api GET api/ipd-masters/ward-types.</summary>
public class WardTypeItemViewModel
{
    public int WardTypeId { get; set; }
    public string WardTypeName { get; set; } = string.Empty;
    public int SortOrder { get; set; }
    public bool IsActive { get; set; }
    public int Wards { get; set; }
}

public class WardListItemViewModel
{
    public int WardId { get; set; }
    public string WardCode { get; set; } = string.Empty;
    public string WardName { get; set; } = string.Empty;
    public int FloorId { get; set; }
    public string FloorName { get; set; } = string.Empty;
    public string? BuildingName { get; set; }
    public int DepartmentId { get; set; }
    public string DepartmentName { get; set; } = string.Empty;
    public string WardType { get; set; } = string.Empty;
    public string Gender { get; set; } = string.Empty;
    public int Capacity { get; set; }
    public bool IsIsolationWard { get; set; }
    public int TotalNursingStations { get; set; }
    public bool IsActive { get; set; }
    public DateTime CreatedDate { get; set; }
}

public class WardFormViewModel
{
    public int WardId { get; set; }

    public int CompanyId { get; set; } = 1;

    [Display(Name = "Branch")]
    public int? BranchId { get; set; }

    [Required(ErrorMessage = "Floor is required.")]
    [Display(Name = "Floor")]
    public int? FloorId { get; set; }

    [Required(ErrorMessage = "IPD Department is required.")]
    [Display(Name = "Department (IPD)")]
    public int? DepartmentId { get; set; }

    [Required(ErrorMessage = "Ward Code is required.")]
    [MaxLength(5, ErrorMessage = "Ward Code cannot exceed 5 characters.")]
    [RegularExpression(@"^[A-Za-z0-9\-_]+$", ErrorMessage = "Only alphanumeric characters and hyphens allowed.")]
    [Display(Name = "Ward Code (Max 5 Digits/Chars)")]
    public string WardCode { get; set; } = string.Empty;

    [Required(ErrorMessage = "Ward Name is required.")]
    [MaxLength(150, ErrorMessage = "Maximum 150 characters allowed.")]
    [Display(Name = "Ward Name")]
    public string WardName { get; set; } = string.Empty;

    [Required(ErrorMessage = "Ward Type is required.")]
    [MaxLength(50)]
    [Display(Name = "Ward Type")]
    public string WardType { get; set; } = "General Ward";

    [Required(ErrorMessage = "Gender restriction is required.")]
    [MaxLength(20)]
    [Display(Name = "Gender Suitability")]
    public string Gender { get; set; } = "Unisex / All";

    [Required(ErrorMessage = "Bed capacity is required.")]
    [Range(1, 500, ErrorMessage = "Capacity must be between 1 and 500.")]
    [Display(Name = "Bed Capacity")]
    public int Capacity { get; set; } = 10;

    [Display(Name = "Isolation Ward")]
    public bool IsIsolationWard { get; set; } = false;

    [Range(0, 54750, ErrorMessage = "The age is 0 to 54,750 days.")]
    [Display(Name = "Minimum age (days)")]
    public int? MinAgeDays { get; set; }

    [Range(0, 54750, ErrorMessage = "The age is 0 to 54,750 days.")]
    [Display(Name = "Maximum age (days)")]
    public int? MaxAgeDays { get; set; }

    [MaxLength(500, ErrorMessage = "Maximum 500 characters allowed.")]
    [Display(Name = "Description / Location Notes")]
    public string? Description { get; set; }

    [Display(Name = "Active")]
    public bool IsActive { get; set; } = true;

    // Visiting hours (SQLScripts/2630): saved through EMR.Api with the ward; printed on the patient's visiting card
    [Range(1, 20, ErrorMessage = "Visitors at a time must be 1 to 20 (leave it empty for no limit).")]
    [Display(Name = "Visitors at a time")]
    public int? VisitorsAtATime { get; set; }

    [Range(0, 10, ErrorMessage = "Visiting cards per patient must be 0 to 10.")]
    [Display(Name = "Visiting cards per patient")]
    public int CardsPerPatient { get; set; } = 2;

    [MaxLength(1000, ErrorMessage = "Maximum 1000 characters allowed.")]
    [Display(Name = "Rules printed on the visiting card")]
    public string? VisitingRules { get; set; }

    /// <summary>JSON array of slots: [{ name, from: "HH:mm", to: "HH:mm", days: "MON,TUE" | null }]</summary>
    public string? VisitingSlotsJson { get; set; }

    /// <summary>False when Edit could not load the visiting hours (API down): the post then leaves them as they are.</summary>
    public bool VisitingLoaded { get; set; } = true;

    // Dropdown SelectLists
    public IEnumerable<SelectListItem> FloorOptions { get; set; } = new List<SelectListItem>();
    public IEnumerable<SelectListItem> DepartmentOptions { get; set; } = new List<SelectListItem>();
    public IEnumerable<SelectListItem> WardTypeOptions { get; set; } = new List<SelectListItem>();
    public IEnumerable<SelectListItem> GenderOptions { get; set; } = new List<SelectListItem>();
}

public class WardDetailsViewModel
{
    public int WardId { get; set; }
    public int CompanyId { get; set; }
    public int? BranchId { get; set; }
    public int FloorId { get; set; }
    public string FloorName { get; set; } = string.Empty;
    public string FloorCode { get; set; } = string.Empty;
    public string? BuildingName { get; set; }
    public int DepartmentId { get; set; }
    public string DepartmentName { get; set; } = string.Empty;
    public string DepartmentCode { get; set; } = string.Empty;
    public string WardCode { get; set; } = string.Empty;
    public string WardName { get; set; } = string.Empty;
    public string WardType { get; set; } = string.Empty;
    public string Gender { get; set; } = string.Empty;
    public int Capacity { get; set; }
    public bool IsIsolationWard { get; set; }
    public string? Description { get; set; }
    public bool IsActive { get; set; }
    public DateTime CreatedDate { get; set; }
    public DateTime? ModifiedDate { get; set; }
    public int? CreatedBy { get; set; }
    public int? ModifiedBy { get; set; }
    public List<NursingStationListItemViewModel> NursingStations { get; set; } = new();
}

/// <summary>Visiting hours of a ward (SQLScripts/2630), for Ward Master > Details.</summary>
public class WardVisitingView
{
    public bool IsSet { get; set; }
    public int? VisitorsAtATime { get; set; }
    public int CardsPerPatient { get; set; } = 2;
    public string? Rules { get; set; }
    public List<WardVisitingSlot> Slots { get; set; } = new();
}

public class WardVisitingSlot
{
    public string Name { get; set; } = string.Empty;
    public string From { get; set; } = string.Empty;
    public string To { get; set; } = string.Empty;
    public string? Days { get; set; }

    private static readonly string[] Order = ["MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"];

    /// <summary>"Every day", "Mon - Fri", "Sat, Sun"</summary>
    public static string DaysText(string? days)
    {
        if (string.IsNullOrWhiteSpace(days)) return "Every day";
        var on = days.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).Select(d => d.ToUpperInvariant()).ToHashSet();
        var idx = Order.Select((d, i) => (d, i)).Where(x => on.Contains(x.d)).Select(x => x.i).ToList();
        if (idx.Count == 7) return "Every day";
        static string Name(int i) => char.ToUpper(Order[i][0]) + Order[i][1..].ToLower();
        if (idx.Count >= 3 && idx[^1] - idx[0] == idx.Count - 1) return $"{Name(idx[0])} - {Name(idx[^1])}";
        return string.Join(", ", idx.Select(Name));
    }

    /// <summary>"10:00" -> "10:00 AM"</summary>
    public static string TimeText(string hhmm) =>
        TimeSpan.TryParse(hhmm, out var t) ? DateTime.Today.Add(t).ToString("hh:mm tt") : hhmm;
}
