using EMR.Web.ApiClients.Models;

namespace EMR.Web.Models;

/// <summary>
/// The doctor's prescription from the EMR consultation (Views/OPD/PrintPrescription). The hospital's own details come
/// from the Dr. Prescription print template or Hospital Settings (ViewBag), never from here.
/// </summary>
public class PrintPrescriptionViewModel
{
    public ServiceBookingDetail Booking { get; set; } = null!;
    public DoctorDetail Doctor { get; set; } = null!;
    public VitalRow? Vitals { get; set; }
    public EmrConsultationResponse? EmrData { get; set; }
}

/// <summary>The consultation popup's Print: the values on screen, printed with the same page before they are saved.</summary>
public class PrescriptionDraftForm
{
    public int OpdServiceId { get; set; }
    public int DoctorId { get; set; }
    public string? EmrDataJson { get; set; }
    public int? ReferToSpecialityId { get; set; }
    public string? ReferToSpecialityName { get; set; }
    public int? ReferToDoctorId { get; set; }
    public string? ReferToDoctorName { get; set; }
    public DateTime? FollowUpDate { get; set; }
}
