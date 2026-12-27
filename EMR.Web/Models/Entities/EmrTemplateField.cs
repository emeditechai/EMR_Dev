using System.ComponentModel.DataAnnotations;
using System.ComponentModel.DataAnnotations.Schema;

namespace EMR.Web.Models.Entities;

[Table("EmrTemplateFields", Schema = "dbo")]
public class EmrTemplateField
{
    [Key]
    public int FieldId { get; set; }
    public int CompanyId { get; set; } = 1;   // company-wise

    public int SectionId { get; set; }

    [Required, MaxLength(100)]
    public string FieldName { get; set; } = string.Empty;

    [Required, MaxLength(50)]
    public string FieldType { get; set; } = "Text"; // Text, TextArea, Select, MultiSelect, Number, Checkbox, Date, ImageUpload, Paint, FileUpload, RichText

    public string? OptionsJson { get; set; } // JSON array of choices for Select/MultiSelect

    public bool IsRequired { get; set; } = false;
    public int DisplayOrder { get; set; } = 0;

    /// <summary>The doctor may dictate into this field in the EMR consultation (SQLScripts/2713, local Whisper).</summary>
    public bool VoiceEnabled { get; set; }

    /// <summary>What the field holds for the Doctor AI assistant (SQLScripts/2713); null = Auto from name and type.</summary>
    [MaxLength(20)]
    public string? AiRole { get; set; }
    public bool IsActive { get; set; } = true;

    public int? CreatedBy { get; set; }
    public DateTime CreatedDate { get; set; } = DateTime.Now;

    [ForeignKey("SectionId")]
    public EmrTemplateSection? Section { get; set; }
}
