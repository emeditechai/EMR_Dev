using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Models.ViewModels;

public class LabRateCardIndexViewModel
{
    public bool IsHOBranch { get; set; }
    public int? Branch_ID { get; set; }
    public SelectList? BranchList { get; set; }
}

public class LabRateCardFormViewModel
{
    public int? RateCard_ID { get; set; }
    public int CompanyId { get; set; } = 1;
    public bool IsHOBranch { get; set; }
    
    // Header
    public int? Branch_ID { get; set; }
    public SelectList? BranchList { get; set; }
    public int? B2CIdentity_ID { get; set; }
    public SelectList? FranchiseList { get; set; }
    public SelectList? CorporateList { get; set; }
    public string Rate_Type { get; set; } = "B2C";
    /// <summary>IPD lists only: the tariff category (a TPA's rate card) the list is for; empty = every payer.</summary>
    public int? TariffCategoryId { get; set; }
    public SelectList? TariffCategoryList { get; set; }
    public DateTime Effective_From { get; set; } = DateTime.Today;
    public DateTime Effective_To { get; set; } = new DateTime(2099, 12, 31);
    public bool Status { get; set; } = true;

    /// <summary>Government scheme rate list (e.g. WBHS): a scheme code against each test.</summary>
    public bool Is_Govt_Scheme { get; set; }
    [System.ComponentModel.DataAnnotations.MaxLength(100)]
    public string? Scheme_Name { get; set; }

    // Dropdowns for Copy functionality
    public SelectList? SourceBranchList { get; set; }
    public SelectList? SourceCorporateList { get; set; }

    // Dropdowns for Category filtering
    public SelectList? DepartmentList { get; set; }
    public SelectList? CategoryList { get; set; }
    public SelectList? SubCategoryList { get; set; }

    // JSON payload of Details for binding to frontend grid
    public string DetailsJson { get; set; } = "[]";
}
