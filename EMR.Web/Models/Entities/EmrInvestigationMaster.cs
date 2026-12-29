using System.ComponentModel.DataAnnotations;
using System.ComponentModel.DataAnnotations.Schema;

namespace EMR.Web.Models.Entities;

[Table("EmrInvestigationMaster", Schema = "dbo")]
public class EmrInvestigationMaster
{
    [Key]
    public int InvestigationId { get; set; }

    [Required, MaxLength(200)]
    public string InvestigationName { get; set; } = string.Empty;

    [MaxLength(100)]
    public string? Category { get; set; }

    [MaxLength(50)]
    public string? Unit { get; set; }

    [MaxLength(100)]
    public string? NormalRange { get; set; }

    [MaxLength(500)]
    public string? Description { get; set; }

    public bool IsActive { get; set; } = true;

    public DateTime CreatedDate { get; set; } = DateTime.Now;
    public int CreatedBy { get; set; } = 0;
    public DateTime? ModifiedDate { get; set; }
    public int? ModifiedBy { get; set; }

    // the linked LAB test (SQLScripts/2722): filled by the list procedure / the Edit page,
    // saved by "Pull LAB Investigations" and usp_Api_EmrInvestigation_SetLabTest (2724) - never by EF
    [NotMapped] public int? LabTestId { get; set; }
    [NotMapped] public string? LabTestCode { get; set; }
    [NotMapped] public string? LabTestName { get; set; }
    [NotMapped] public bool LabTestActive { get; set; }
    /// <summary>Edit form: the LAB test field was on the page (it is left out when the API did not answer: keep the link).</summary>
    [NotMapped] public bool LabTestShown { get; set; }
}
