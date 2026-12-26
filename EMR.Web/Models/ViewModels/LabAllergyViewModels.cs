using System.ComponentModel.DataAnnotations;
using System.Globalization;
using EMR.Web.ApiClients.Models;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Models.ViewModels;

/// <summary>Fixed lists of the allergy masters (the same values are checked in the database, SQLScripts/2710).</summary>
public static class LabAllergyLists
{
    public static readonly string[] Groups = ["Mites", "Pollens", "Moulds", "Animals", "Foods", "Insects", "Drugs", "Others"];
    public static readonly string[] Antibodies = ["IgE", "IgG4"];
    public static readonly string[] VersionStatuses = ["Draft", "Submitted", "Approved", "Retired"];
    public static readonly string[] Languages = ["English", "Hindi", "Bengali", "Tamil", "Telugu", "Marathi", "Gujarati", "Kannada", "Malayalam", "Odia", "Punjabi", "Assamese", "Urdu"];

    public static readonly (string Code, string Text)[] Triggers =
    [
        ("ANY_POSITIVE", "Any allergen is positive"),
        ("ALL_NEGATIVE", "All allergens are negative"),
        ("CLASS_PRINTED", "The class is printed"),
        ("FOOD_POSITIVE", "A food is positive"),
        ("IGG4", "IgG4 panel"),
        ("SKIN_CONTROL_FAILED", "Skin test control failed"),
        ("MANUAL", "Chosen by the doctor"),
    ];

    public static string TriggerText(string code) => Triggers.FirstOrDefault(t => t.Code == code).Text ?? code;

    public static string Number(decimal? v) => v?.ToString("0.###", CultureInfo.InvariantCulture) ?? "";

    public static string Range(LabAllergyBandItem b) => b.Upper_Excl is null ? $"{Number(b.Lower_Incl)} and above"
        : b.Lower_Incl == 0 ? $"Below {Number(b.Upper_Excl)}" : $"{Number(b.Lower_Incl)} to below {Number(b.Upper_Excl)}";

    /// <summary>Black or white text, whichever reads better on the band's colour.</summary>
    public static string TextOn(string? hex)
    {
        if (hex is not { Length: 7 } || !int.TryParse(hex.AsSpan(1), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var c)) return "#000000";
        return ((c >> 16) & 255) * 0.299 + ((c >> 8) & 255) * 0.587 + (c & 255) * 0.114 > 150 ? "#000000" : "#FFFFFF";
    }

    public static string StatusBadge(string status) => status switch
    {
        "Approved" => "bg-success-subtle text-success border border-success-subtle",
        "Submitted" => "bg-warning-subtle text-warning-emphasis border border-warning-subtle",
        "Retired" => "bg-secondary-subtle text-secondary border border-secondary-subtle",
        _ => "bg-info-subtle text-info-emphasis border border-info-subtle"
    };
}

public class LabAllergyIndexViewModel<T>
{
    public List<T> Items { get; set; } = [];
    public string? Status { get; set; }
    public string? Filter { get; set; }
    public string? Search { get; set; }
    public LabMasterDashboardViewModel Dashboard { get; set; } = new();
}

public class LabAllergenFormViewModel
{
    public int Allergen_ID { get; set; }

    [Required(ErrorMessage = "Allergen Code is required.")]
    [StringLength(20)]
    [Display(Name = "Allergen Code")]
    public string Allergen_Code { get; set; } = string.Empty;

    [Required(ErrorMessage = "Common Name is required.")]
    [StringLength(150)]
    [Display(Name = "Common Name")]
    public string Allergen_Name { get; set; } = string.Empty;

    [StringLength(150)]
    [Display(Name = "Scientific Name")]
    public string? Scientific_Name { get; set; }

    [StringLength(150)]
    [Display(Name = "Local-language Name")]
    public string? Local_Name { get; set; }

    [Required(ErrorMessage = "Allergen Group is required.")]
    [Display(Name = "Allergen Group")]
    public string Allergen_Group { get; set; } = string.Empty;

    [Required]
    [Display(Name = "Antibody")]
    public string Antibody { get; set; } = "IgE";

    [Display(Name = "Component of")]
    public int? Parent_Allergen_ID { get; set; }

    [Range(0, 99999)]
    [Display(Name = "Display Order")]
    public int Display_Order { get; set; }

    public List<SelectListItem> ParentOptions { get; set; } = [];
}

public class LabAllergyRuleSetFormViewModel
{
    public int Rule_Set_ID { get; set; }
    public int Version_No { get; set; } = 1;
    public string? Review_Remarks { get; set; }
    /// <summary>Hospital Settings &gt; LAB, read each time the form is shown.</summary>
    public bool ApprovalRequired { get; set; } = true;

    [Required(ErrorMessage = "Rule Set Name is required.")]
    [StringLength(150)]
    [Display(Name = "Rule Set Name")]
    public string Rule_Set_Name { get; set; } = string.Empty;

    [Required]
    [Display(Name = "Antibody")]
    public string Antibody { get; set; } = "IgE";

    [StringLength(100)]
    [Display(Name = "Technique")]
    public string? Technique { get; set; }

    [StringLength(150)]
    [Display(Name = "Kit")]
    public string? Kit_Name { get; set; }

    [StringLength(50)]
    [Display(Name = "Kit Insert Version")]
    public string? Kit_Insert_Version { get; set; }

    [StringLength(100)]
    [Display(Name = "Analyser")]
    public string? Analyser { get; set; }

    [Display(Name = "Unit")]
    public int? Unit_ID { get; set; }

    [Range(0, 999999)]
    [Display(Name = "Lowest Reportable")]
    public decimal? Lowest_Reportable { get; set; }

    [Range(0, 999999)]
    [Display(Name = "Highest Reportable")]
    public decimal? Highest_Reportable { get; set; }

    [Range(0, 999999)]
    [Display(Name = "Positive Cut-off")]
    public decimal? Positive_Cutoff { get; set; }

    [Range(0, 3)]
    [Display(Name = "Decimals")]
    public byte Decimals { get; set; } = 2;

    [Display(Name = "Print the class on the report")]
    public bool Print_Class { get; set; } = true;

    public List<LabAllergyBandItem> Bands { get; set; } = [];
    public List<SelectListItem> UnitOptions { get; set; } = [];
}

public class LabAllergyCommentFormViewModel
{
    public int Comment_ID { get; set; }

    [Required(ErrorMessage = "Choose when the comment prints.")]
    [Display(Name = "Print When")]
    public string Trigger_Code { get; set; } = string.Empty;

    [Required]
    [StringLength(30)]
    [Display(Name = "Language")]
    public string Language_Name { get; set; } = "English";

    [Required(ErrorMessage = "Comment is required.")]
    [StringLength(500, ErrorMessage = "Comment cannot exceed 500 characters.")]
    [Display(Name = "Comment")]
    public string Comment_Text { get; set; } = string.Empty;

    [Range(1, 999)]
    [Display(Name = "Print Order")]
    public int Print_Order { get; set; } = 1;

    [Display(Name = "May be changed on a report")]
    public bool Is_Editable { get; set; }
}

public class LabAllergyPanelFormViewModel
{
    public int Panel_ID { get; set; }
    public string? Panel_Code { get; set; }
    public bool Status { get; set; }

    [Required(ErrorMessage = "Panel Name is required.")]
    [StringLength(150)]
    [Display(Name = "Panel Name")]
    public string Panel_Name { get; set; } = string.Empty;

    [Required(ErrorMessage = "Test is required.")]
    [Display(Name = "Test")]
    public int? Test_ID { get; set; }

    [Required(ErrorMessage = "Rule Set is required.")]
    [Display(Name = "Rule Set")]
    public int? Rule_Set_Root_ID { get; set; }

    [Required]
    [Display(Name = "Report Layout")]
    public string Report_Layout { get; set; } = "Grouped";

    [StringLength(500, ErrorMessage = "Disclaimer cannot exceed 500 characters.")]
    [Display(Name = "Disclaimer")]
    public string? Disclaimer { get; set; }

    /// <summary>In print order.</summary>
    public List<int> Allergen_IDs { get; set; } = [];

    public LabAllergyPanelLookups Lookups { get; set; } = new();
    /// <summary>The chosen allergens with their names, in print order.</summary>
    public List<LabAllergyLookupItem> Chosen { get; set; } = [];
}
