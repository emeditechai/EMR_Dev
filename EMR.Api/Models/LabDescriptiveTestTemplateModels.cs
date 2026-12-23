namespace EMR.Api.Models;

public class LabDescriptiveTestTemplateListItem
{
    public int Template_ID { get; set; }
    public int Test_ID { get; set; }
    public string Test_Name { get; set; } = string.Empty;
    public string Test_Code { get; set; } = string.Empty;
    public string Template_Name { get; set; } = "Default";   // 2704: a test can have several named templates
    public string Section_Name { get; set; } = string.Empty;
    public int Section_Sequence { get; set; }
    public bool Is_Mandatory { get; set; }
    public string? Default_Content_Html { get; set; }
    public string? Placeholder_Tags { get; set; }
    public string? Modality { get; set; }
    public string? Body_Part { get; set; }
    public string? Laterality { get; set; }
    public bool Contrast_Required { get; set; }
    public string? Contrast_Agent { get; set; }
    public string? Views_Projections { get; set; }
    public string? Preparation_Instructions { get; set; }
    public bool IsActive { get; set; }
    public int CompanyId { get; set; }
    public int? CreatedBy { get; set; }
    public DateTime CreatedDate { get; set; }
    public int? ModifiedBy { get; set; }
    public DateTime? ModifiedDate { get; set; }
}

public class LabDescriptiveTestTemplateCreateRequest
{
    public int Test_ID { get; set; }
    public string Section_Name { get; set; } = string.Empty;
    public int Section_Sequence { get; set; } = 1;
    public bool Is_Mandatory { get; set; }
    public string? Default_Content_Html { get; set; }
    public string? Placeholder_Tags { get; set; }
    public string? Modality { get; set; }
    public string? Body_Part { get; set; }
    public string? Laterality { get; set; }
    public bool Contrast_Required { get; set; }
    public string? Contrast_Agent { get; set; }
    public string? Views_Projections { get; set; }
    public string? Preparation_Instructions { get; set; }
    public string? Template_Name { get; set; }   // 2704
    public int CompanyId { get; set; } = 1;
    public int? UserId { get; set; }
}

public class LabDescriptiveTestTemplateUpdateRequest
{
    public int Template_ID { get; set; }
    public int Test_ID { get; set; }
    public string Section_Name { get; set; } = string.Empty;
    public int Section_Sequence { get; set; } = 1;
    public bool Is_Mandatory { get; set; }
    public string? Default_Content_Html { get; set; }
    public string? Placeholder_Tags { get; set; }
    public string? Modality { get; set; }
    public string? Body_Part { get; set; }
    public string? Laterality { get; set; }
    public bool Contrast_Required { get; set; }
    public string? Contrast_Agent { get; set; }
    public string? Views_Projections { get; set; }
    public string? Preparation_Instructions { get; set; }
    public string? Template_Name { get; set; }   // 2704
    public bool IsActive { get; set; }
    public int? UserId { get; set; }
}

public class LabDescriptiveTestTemplateToggleStatusRequest
{
    public int Template_ID { get; set; }
    public bool IsActive { get; set; }
    public int? UserId { get; set; }
}

public class LabDescriptiveTestTemplateBatchCreateRequest
{
    public int Test_ID { get; set; }
    public string? Modality { get; set; }
    public string? Body_Part { get; set; }
    public string? Laterality { get; set; }
    public bool Contrast_Required { get; set; }
    public string? Contrast_Agent { get; set; }
    public string? Views_Projections { get; set; }
    public string? Preparation_Instructions { get; set; }
    public string? Template_Name { get; set; }   // 2704
    public int CompanyId { get; set; } = 1;
    public int? UserId { get; set; }
    public List<LabDescriptiveTestTemplateSectionRequest> Sections { get; set; } = [];
}

public class LabDescriptiveTestTemplateSectionRequest
{
    public string Section_Name { get; set; } = string.Empty;
    public int Section_Sequence { get; set; } = 1;
    public bool Is_Mandatory { get; set; }
    public string? Default_Content_Html { get; set; }
    public string? Placeholder_Tags { get; set; }
}

public class LabDescriptiveTestTemplateBatchUpdateRequest
{
    public int Test_ID { get; set; }
    public string? Modality { get; set; }
    public string? Body_Part { get; set; }
    public string? Laterality { get; set; }
    public bool Contrast_Required { get; set; }
    public string? Contrast_Agent { get; set; }
    public string? Views_Projections { get; set; }
    public string? Preparation_Instructions { get; set; }
    public string? Template_Name { get; set; }            // 2704: new name (rename when it differs)
    public string? OriginalTemplate_Name { get; set; }    // 2704: the name the template had when the page opened
    public int? UserId { get; set; }
    public List<LabDescriptiveTestTemplateSectionUpdateRequest> Sections { get; set; } = [];
}

public class LabDescriptiveTestTemplateSectionUpdateRequest
{
    public int Template_ID { get; set; }
    public string Section_Name { get; set; } = string.Empty;
    public int Section_Sequence { get; set; } = 1;
    public bool Is_Mandatory { get; set; }
    public string? Default_Content_Html { get; set; }
    public string? Placeholder_Tags { get; set; }
    public bool IsActive { get; set; } = true;
}

public class LabDescriptiveTestTemplateGroupedItem
{
    public int Test_ID { get; set; }
    public string Test_Name { get; set; } = string.Empty;
    public string Test_Code { get; set; } = string.Empty;
    public string Template_Name { get; set; } = "Default";   // 2704
    public int Key_Template_ID { get; set; }                 // 2704: the template's first section, used as its id
    public int TemplateCount { get; set; }                   // 2704: templates this test has
    public string? Modality { get; set; }
    public string? Body_Part { get; set; }
    public int SectionCount { get; set; }
    public bool IsActive { get; set; }
}

public class RadiologyTestItem
{
    public int Test_ID { get; set; }
    public string Test_Code { get; set; } = string.Empty;
    public string Test_Name { get; set; } = string.Empty;
}

/// <summary>2709: the template last used for a saved Lab Image report (shown again in the editor's Template picker).</summary>
public class LabImageReportTemplateUsedRequest
{
    public int LabOrderId { get; set; }
    public long SampleCollectionId { get; set; }
    public int TestId { get; set; }
    public string? TemplateName { get; set; }
    public int? UserId { get; set; }
}
