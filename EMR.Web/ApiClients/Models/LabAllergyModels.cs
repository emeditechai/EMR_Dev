namespace EMR.Web.ApiClients.Models;

// Allergy testing, phase 1: masters (SQLScripts/2710)

public class LabAllergenItem
{
    public int Allergen_ID { get; set; }
    public string Allergen_Code { get; set; } = string.Empty;
    public string Allergen_Name { get; set; } = string.Empty;
    public string? Scientific_Name { get; set; }
    public string? Local_Name { get; set; }
    public string Allergen_Group { get; set; } = string.Empty;
    public string Antibody { get; set; } = "IgE";
    public int? Parent_Allergen_ID { get; set; }
    public string? Parent_Name { get; set; }
    public int Display_Order { get; set; }
    public bool Status { get; set; }
    public int Panel_Count { get; set; }
}

public class LabAllergenSaveRequest
{
    public int CompanyId { get; set; }
    public int? Id { get; set; }
    public string Code { get; set; } = string.Empty;
    public string Name { get; set; } = string.Empty;
    public string? Scientific_Name { get; set; }
    public string? Local_Name { get; set; }
    public string Group { get; set; } = string.Empty;
    public string Antibody { get; set; } = "IgE";
    public int? Parent_ID { get; set; }
    public int Display_Order { get; set; }
    public int? UserId { get; set; }
}

public class LabAllergyRuleSetItem
{
    public int Rule_Set_ID { get; set; }
    public int Root_ID { get; set; }
    public int Version_No { get; set; }
    public string Rule_Set_Name { get; set; } = string.Empty;
    public string Antibody { get; set; } = "IgE";
    public string? Technique { get; set; }
    public string? Kit_Name { get; set; }
    public string? Kit_Insert_Version { get; set; }
    public string? Analyser { get; set; }
    public int? Unit_ID { get; set; }
    public string? Unit_Name { get; set; }
    public decimal? Lowest_Reportable { get; set; }
    public decimal? Highest_Reportable { get; set; }
    public decimal? Positive_Cutoff { get; set; }
    public byte Decimals { get; set; }
    public bool Print_Class { get; set; }
    public string Version_Status { get; set; } = "Draft";
    public string? Review_Remarks { get; set; }
    public int? Prepared_By { get; set; }
    public int? Submitted_By { get; set; }
    public DateTime CreatedDate { get; set; }
    public DateTime? Submitted_Date { get; set; }
    public DateTime? Approved_Date { get; set; }
    public DateTime? Retired_Date { get; set; }
    public string? Prepared_By_Name { get; set; }
    public string? Submitted_By_Name { get; set; }
    public string? Approved_By_Name { get; set; }
    public string? Retired_By_Name { get; set; }
    public int Band_Count { get; set; }
    public int Panel_Count { get; set; }
    /// <summary>A draft or submitted version of the same rule set exists.</summary>
    public bool Has_Open_Version { get; set; }
    /// <summary>What still stops an open version from being submitted or approved.</summary>
    public string? Problem { get; set; }
    /// <summary>Hospital Settings &gt; LAB; when false, saving puts the version in force.</summary>
    public bool Approval_Required { get; set; } = true;
    public List<LabAllergyBandItem> Bands { get; set; } = [];
}

public class LabAllergyBandItem
{
    public string? Class_Code { get; set; }
    public decimal? Lower_Incl { get; set; }
    /// <summary>Not included; empty = no upper limit.</summary>
    public decimal? Upper_Excl { get; set; }
    public string? Label { get; set; }
    public string? Display_Colour { get; set; }
    public bool Is_Positive { get; set; }
}

public class LabAllergyRuleSetSaveRequest
{
    public int CompanyId { get; set; }
    public int? Id { get; set; }
    public string Name { get; set; } = string.Empty;
    public string Antibody { get; set; } = "IgE";
    public string? Technique { get; set; }
    public string? Kit_Name { get; set; }
    public string? Kit_Insert_Version { get; set; }
    public string? Analyser { get; set; }
    public int? Unit_ID { get; set; }
    public decimal? Lowest { get; set; }
    public decimal? Highest { get; set; }
    public decimal? Cutoff { get; set; }
    public byte Decimals { get; set; } = 2;
    public bool Print_Class { get; set; } = true;
    public List<LabAllergyBandItem> Bands { get; set; } = [];
    public int? UserId { get; set; }
}

public class LabAllergyCommentItem
{
    public int Comment_ID { get; set; }
    public string Trigger_Code { get; set; } = string.Empty;
    public string Language_Name { get; set; } = "English";
    public string Comment_Text { get; set; } = string.Empty;
    public int Print_Order { get; set; }
    public bool Is_Editable { get; set; }
    public bool Status { get; set; }
}

public class LabAllergyCommentSaveRequest
{
    public int CompanyId { get; set; }
    public int? Id { get; set; }
    public string Trigger { get; set; } = string.Empty;
    public string Language { get; set; } = "English";
    public string Text { get; set; } = string.Empty;
    public int Print_Order { get; set; } = 1;
    public bool Is_Editable { get; set; }
    public int? UserId { get; set; }
}

public class LabAllergyPanelItem
{
    public int Panel_ID { get; set; }
    public string Panel_Code { get; set; } = string.Empty;
    public string Panel_Name { get; set; } = string.Empty;
    public int Test_ID { get; set; }
    public string? Test_Code { get; set; }
    public string? Test_Name { get; set; }
    public bool Test_Status { get; set; }
    public int Rule_Set_Root_ID { get; set; }
    public string? Rule_Set_Name { get; set; }
    public string Antibody { get; set; } = "IgE";
    /// <summary>Version in force; empty = the rule set is not approved.</summary>
    public int? Approved_Version { get; set; }
    public string Report_Layout { get; set; } = "Grouped";
    public string? Disclaimer { get; set; }
    public bool Status { get; set; }
    public int Allergen_Count { get; set; }
    public List<LabAllergenItem> Allergens { get; set; } = [];
}

public class LabAllergyPanelSaveRequest
{
    public int CompanyId { get; set; }
    public int? Id { get; set; }
    public string Name { get; set; } = string.Empty;
    public int Test_ID { get; set; }
    public int Rule_Set_Root_ID { get; set; }
    public string Report_Layout { get; set; } = "Grouped";
    public string? Disclaimer { get; set; }
    /// <summary>In print order.</summary>
    public List<int> Allergen_IDs { get; set; } = [];
    public int? UserId { get; set; }
}

public class LabAllergyLookupItem
{
    public int Id { get; set; }
    public string Text { get; set; } = string.Empty;
    public string? Antibody { get; set; }
    public string? Allergen_Group { get; set; }
}

public class LabAllergyPanelLookups
{
    public List<LabAllergyLookupItem> Tests { get; set; } = [];
    public List<LabAllergyLookupItem> Rule_Sets { get; set; } = [];
    public List<LabAllergyLookupItem> Allergens { get; set; } = [];
}

/// <summary>A status change or an action on one record.</summary>
public class LabAllergyActionRequest
{
    public int CompanyId { get; set; }
    public bool Status { get; set; }
    public string? Remarks { get; set; }
    public int? UserId { get; set; }
}

public class LabAllergyStarterKitResult
{
    public int Allergens { get; set; }
    public int Rule_Sets { get; set; }
    public int Comments { get; set; }
    public int Panels { get; set; }
}
