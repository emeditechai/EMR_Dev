namespace EMR.Web.ApiClients.Models;

/// <summary>LAB B2C booking (SQLScripts/2723): the patient's last OPD bill and the EMR advised tests not billed yet.</summary>
public class PatientOpdContextDto
{
    public PatientLastOpdBillDto? LastBill { get; set; }
    public List<EmrAdvisedTestDto> Tests { get; set; } = [];
}

public class PatientLastOpdBillDto
{
    public string OpdBillNo { get; set; } = "";
    public DateTime? VisitDate { get; set; }
    public string? DoctorName { get; set; }
    public bool EmrDone { get; set; }
}

public class EmrAdvisedTestDto
{
    public int InvestigationId { get; set; }
    public string InvestigationName { get; set; } = "";
    /// <summary>The linked LAB test; null = no active LAB test is linked.</summary>
    public int? LabTestId { get; set; }
    public string? OpdBillNo { get; set; }
    public DateTime? AdvisedOn { get; set; }
    public string? DoctorName { get; set; }
}
