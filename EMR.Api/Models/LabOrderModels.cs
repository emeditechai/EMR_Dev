using System;
using System.Collections.Generic;

namespace EMR.Api.Models
{
    public class LabOrderRequest
    {
        public int PatientId { get; set; }
        public int BranchId { get; set; }
        public string CollectionType { get; set; } = "Lab";
        public int? PhlebotomistId { get; set; }
        public DateTime? BookingDate { get; set; }
        public bool IsBookingRequired { get; set; }   // 2384: booking number BK<Branch><FY><seq>
        public DateTime? DueDate { get; set; }
        public DateTime? LmpDate { get; set; }        // 2453: last menstrual period (stored for a Female patient only)
        public string? PatientGender { get; set; }    // 2453: the gender on the booking form
        public bool IsB2B { get; set; }
        public int? B2BAgentId { get; set; }
        public string? AgentType { get; set; } // 'F' or 'C'
        public decimal? B2BTotal { get; set; }
        public int? ReferralDoctorId { get; set; }
        /// <summary>2687: Com Agent of a B2C bill (LabFranchiseMaster.Franchise_ID with an IP for Agent in the branch) - LabOrder.AgentCommID.</summary>
        public int? AgentCommId { get; set; }
        public int? CreatedBy { get; set; }
        public List<LabOrderItemRequest> Items { get; set; } = new();
        /// <summary>Misc charges (Misc Charges Master, SQLScripts/2240): priced from the master by usp_CreateLabOrder.</summary>
        public List<LabOrderMiscChargeRequest> MiscCharges { get; set; } = new();
    }

    public class LabOrderMiscChargeRequest
    {
        public int MiscChargeId { get; set; }
        public int Quantity { get; set; } = 1;
    }

    public class LabOrderItemRequest
    {
        private int _investigationId;

        [System.Text.Json.Serialization.JsonPropertyName("investigationId")]
        public int InvestigationId
        {
            get => _investigationId;
            set => _investigationId = value;
        }

        [System.Text.Json.Serialization.JsonPropertyName("id")]
        public int? Id
        {
            get => _investigationId;
            set
            {
                if (value.HasValue && value.Value > 0 && _investigationId <= 0)
                {
                    _investigationId = value.Value;
                }
            }
        }

        public string? Type { get; set; } // 'P' or 'I'
        public bool IsPackage { get; set; }
        public decimal Price { get; set; }
        public decimal? B2BRate { get; set; }
        public decimal DiscountAmount { get; set; }
        public bool IsUrgent { get; set; }
    }

    public class LabOrderResponse
    {
        public int LabOrderId { get; set; }
        public string BillNo { get; set; } = string.Empty;
        public string? TokenNo { get; set; }
        public string? BookingNo { get; set; }          // 2384
    }

    public class AvailableInvestigationDto
    {
        public int InvestigationId { get; set; }
        public string TestCode { get; set; }
        public string TestName { get; set; }
        public string TATHours { get; set; }
        public decimal MRP { get; set; }
        public decimal? B2BRate { get; set; }
        public bool IsProfileTest { get; set; }
        public int? ProfileId { get; set; }
        public string? ProfileCode { get; set; }
        public string? SampleType { get; set; }
        public string? Method { get; set; }
        public bool IsDiscountAllowed { get; set; }
        public bool IsPackage { get; set; }
        public bool IsOutsourced { get; set; }
    }

    public class DepartmentDto
    {
        public int DepartmentId { get; set; }
        public string DepartmentName { get; set; } = string.Empty;
    }

    public class CategoryDto
    {
        public int CategoryId { get; set; }
        public string CategoryName { get; set; } = string.Empty;
    }

    public class SubCategoryDto
    {
        public int SubCategoryId { get; set; }
        public string SubCategoryName { get; set; } = string.Empty;
    }

    public class LabOrderStatsDto
    {
        public int TotalOrders { get; set; }
        public decimal TotalAmount { get; set; }
        public decimal B2BTotalAmount { get; set; }
        public int PaidCount { get; set; }
        public int UnpaidCount { get; set; }
        /// <summary>2654: of TotalOrders, the bills ordered from IPD Patient (B2C Order List, Source ALL / IPD).</summary>
        public int IpdOrders { get; set; }
    }

    public class LabOrderListItemDto
    {
        public int LabOrderId { get; set; }
        public int PatientId { get; set; }
        public int BranchId { get; set; }
        public DateTime OrderDate { get; set; }
        public string? BillNo { get; set; }
        public string? TokenNo { get; set; }
        public string? BookingNo { get; set; }          // 2384
        public bool IsBookingRequired { get; set; }
        public bool IsUrgent { get; set; }
        public decimal TotalAmount { get; set; }
        public bool IsB2B { get; set; }
        public int? B2BAgentId { get; set; }
        public string? AgentType { get; set; }
        public string? AgentName { get; set; }
        public string? AgentCode { get; set; }
        public decimal? B2BTotal { get; set; }
        public int? ReferralDoctorId { get; set; }
        public string CollectionType { get; set; } = "Lab";
        public int? PhlebotomistId { get; set; }
        public string? PhlebotomistName { get; set; }
        public string? ReferralDoctorName { get; set; }
        public DateTime? BookingDate { get; set; }
        public bool IsActive { get; set; }
        public DateTime CreatedDate { get; set; }
        public int? CreatedBy { get; set; }
        public string? PatientCode { get; set; }
        public string? PatientName { get; set; }
        public string? PhoneNumber { get; set; }
        public string? Gender { get; set; }
        public DateTime? DateOfBirth { get; set; }
        public int? Age { get; set; }
        public int? PaymentHeaderId { get; set; }
        public string PaymentStatus { get; set; } = "U";
        public decimal TotalPaid { get; set; }
        public decimal BalanceDue { get; set; }
        public string? CreatedByName { get; set; }
        public string? CreatedByUsername { get; set; }
        public int ItemCount { get; set; }
        public string? TestNamesSummary { get; set; }
        /// <summary>Tests already signed off (Report Approve). &gt;0 means the report can be printed, even partially.</summary>
        public int ApprovedTestCount { get; set; }
        /// <summary>2654: ordered from IPD Patient (LabOrder.IsIPD; bill IPD/...), charged to the IP bill.</summary>
        public bool IsIPD { get; set; }
        /// <summary>2654: the admission's IP No of an IPD bill.</summary>
        public string? IpNo { get; set; }
        public int TotalCount { get; set; }
    }

    public class LabOrderPagedResult
    {
        public LabOrderStatsDto Stats { get; set; } = new();
        public List<LabOrderListItemDto> Items { get; set; } = new();
        public int TotalCount { get; set; }
        public int Page { get; set; }
        public int PageSize { get; set; }
    }

    public class LabOrderDetailDto
    {
        public int LabOrderId { get; set; }
        public int PatientId { get; set; }
        public int BranchId { get; set; }
        public string? BranchName { get; set; }
        public DateTime OrderDate { get; set; }
        public string? BillNo { get; set; }
        public string? TokenNo { get; set; }
        public string? BookingNo { get; set; }          // 2384
        public bool IsBookingRequired { get; set; }
        public bool IsUrgent { get; set; }
        public decimal TotalAmount { get; set; }
        public bool IsB2B { get; set; }
        public int? B2BAgentId { get; set; }
        public string? AgentType { get; set; }
        public string? AgentName { get; set; }
        public string? AgentCode { get; set; }
        public decimal? B2BTotal { get; set; }
        public int? ReferralDoctorId { get; set; }
        public string CollectionType { get; set; } = "Lab";
        public int? PhlebotomistId { get; set; }
        public string? PhlebotomistName { get; set; }
        public string? ReferralDoctorName { get; set; }
        /// <summary>Marketing executive tagged on the referral doctor (Doctor Master, SQLScripts/2442).</summary>
        public string? MarketingExecutiveName { get; set; }
        public string? MarketingExecutiveType { get; set; }
        public DateTime? BookingDate { get; set; }
        public bool IsActive { get; set; }
        public DateTime CreatedDate { get; set; }
        public string? CreatedByName { get; set; }
        public string? CreatedByUsername { get; set; }
        public string? PatientCode { get; set; }
        public string? BeneficiaryId { get; set; }   // LAB B2B government scheme order: LabOrder.Beneficiary_ID (SQLScripts/2535)
        public string? GovtSchemeName { get; set; }   // LabOrder.Govt_Scheme_Name (2535); null = not a scheme order
        public string? PatientName { get; set; }
        public string? PhoneNumber { get; set; }
        public string? EmailId { get; set; }
        public string? Gender { get; set; }
        public System.DateTime? LmpDate { get; set; }   // 2453: last menstrual period (female patients)
        public DateTime? DateOfBirth { get; set; }
        public int? Age { get; set; }
        public string? Address { get; set; }
        public int? PaymentHeaderId { get; set; }
        public string PaymentStatus { get; set; } = "U";
        public decimal TotalPaid { get; set; }
        public decimal BalanceDue { get; set; }
        public decimal NetAmount { get; set; }
        public decimal DiscountAmount { get; set; }
        public decimal RoundOffAmount { get; set; }
        /// <summary>Why the discount was given, who approved it and who entered it (null for bills discounted before these were recorded).</summary>
        public string? DiscountReason { get; set; }
        public string? DiscountApprovedByName { get; set; }
        public string? DiscountEnteredByName { get; set; }
        public DateTime? DiscountApprovedDate { get; set; }
        public List<LabOrderItemDetailDto> Items { get; set; } = new();
        public List<LabOrderPaymentDetailDto> Payments { get; set; } = new();
    }

    public class LabOrderItemDetailDto
    {
        public int LabOrderItemId { get; set; }
        public int LabOrderId { get; set; }
        public int InvestigationId { get; set; }
        public string? Type { get; set; }
        public string? TestCode { get; set; }
        public string? TestName { get; set; }
        /// <summary>NABL accredited test / profile (SQLScripts/2683): the bill shows "(NABL)" after the name.</summary>
        public bool IsNabl { get; set; }
        public string? SampleType { get; set; }
        public string? TATHours { get; set; }
        public string? DepartmentName { get; set; }
        public string? CategoryName { get; set; }
        public string? SubCategoryName { get; set; }
        public decimal Price { get; set; }
        public decimal? B2BRate { get; set; }
        public bool IsUrgent { get; set; }
        public decimal DiscountAmount { get; set; }
        public decimal NetAmount { get; set; }
        public bool IsActive { get; set; }
    }

    public class LabOrderPaymentDetailDto
    {
        public int PaymentDetailId { get; set; }
        public string? MethodName { get; set; }
        public string? MethodCode { get; set; }
        public decimal PaidAmount { get; set; }
        public DateTime PaymentDate { get; set; }
        public string? ReceiptNo { get; set; }
        public string? TransactionRef { get; set; }
        public string? ChequeNo { get; set; }
        public string? BankName { get; set; }
        public string? UPIRefNo { get; set; }
        public string? CardLast4 { get; set; }
        public string? Notes { get; set; }
        public string? ReceivedByName { get; set; }
        public bool IsDueCollection { get; set; }
    }

    // LAB B2B government scheme (SQLScripts/2535)
    public class LabB2BSchemeDto
    {
        public int? RateCard_ID { get; set; }
        public bool IsGovtScheme { get; set; }
        public string? SchemeName { get; set; }
    }

    /// <summary>SQLScripts/2569: discount deducted from the referral doctor (null = not a doctor-referral discount).</summary>
    public class LabOrderDiscDeductedRequest
    {
        public bool? Value { get; set; }
    }

    public class LabOrderSchemeRequest
    {
        public string? BeneficiaryId { get; set; }
    }

    /// <summary>Order lists: consent needed for the bill, and what is on file (SQLScripts/2553).</summary>
    public class LabOrderConsentStatusDto
    {
        public int LabOrderId { get; set; }
        public bool ConsentRequired { get; set; }
        public string? ConsentTests { get; set; }
        public string? ConsentFilePath { get; set; }
        public string? ConsentRemarks { get; set; }
        /// <summary>SQLScripts/2554: a consent test for females - FORM F (PC-PNDT) can be printed.</summary>
        public bool FormFRequired { get; set; }
    }

    /// <summary>FORM F (PC-PNDT) fields of a B2C bill (SQLScripts/2554).</summary>
    public class LabOrderFormFDto
    {
        public int LabOrderId { get; set; }
        public string? BillNo { get; set; }
        public DateTime BillDate { get; set; }
        public string? ClinicName { get; set; }
        public string? ClinicAddress { get; set; }
        public string? RegistrationNo { get; set; }
        public string? ClinicPhone { get; set; }
        public string? Place { get; set; }
        public string? PatientCode { get; set; }
        public string? PatientName { get; set; }
        public string? Salutation { get; set; }
        public string? Gender { get; set; }
        public int? AgeYears { get; set; }
        public string? GuardianName { get; set; }
        public string? GuardianRelation { get; set; }
        public string? PatientAddress { get; set; }
        public string? PhoneNumber { get; set; }
        public string? ReferredBy { get; set; }
        public DateTime? LmpDate { get; set; }
        public int? PregnancyDays { get; set; }
        public string? Procedures { get; set; }
    }

    public class LabOrderConsentRequest
    {
        public string? ConsentFilePath { get; set; }
        public int? BranchId { get; set; }
        public int? UserId { get; set; }
    }

    /// <summary>B2C Order List: can the booking be rescheduled, and why not (SQLScripts/2561).</summary>
    public class LabOrderRescheduleInfoDto
    {
        public int LabOrderId { get; set; }
        public DateTime? BookingDate { get; set; }
        public int TotalTests { get; set; }
        public int EnteredTests { get; set; }
        public string? HomeVisitStatus { get; set; }
        public int RescheduleCount { get; set; }
        public DateTime? LastRescheduledAt { get; set; }
        public bool CanReschedule { get; set; }
        public string? WhyNot { get; set; }
    }

    public class LabOrderRescheduleRequest
    {
        public int BranchId { get; set; }
        public int UserId { get; set; }
        public DateTime NewBookingDate { get; set; }
        public string? Reason { get; set; }
        /// <summary>The booking time the user saw: a change by someone else in between is refused.</summary>
        public DateTime? ExpectedBookingDate { get; set; }
    }

    /// <summary>The rescheduled booking, with what the patient message needs.</summary>
    public class LabOrderRescheduleResultDto
    {
        public int RescheduleId { get; set; }
        public int LabOrderId { get; set; }
        public string? BillNo { get; set; }
        public string? BookingNo { get; set; }
        public string? TokenNo { get; set; }
        public string? OldTokenNo { get; set; }
        public DateTime OldBookingDate { get; set; }
        public DateTime NewBookingDate { get; set; }
        public string? CollectionType { get; set; }
        public int? HomeVisitId { get; set; }
        public int PatientId { get; set; }
        public string? PatientName { get; set; }
        public string? PhoneNumber { get; set; }
        public string? EmailId { get; set; }
        public string? BranchName { get; set; }
    }

    public class LabOrderRescheduleHistoryDto
    {
        public int RescheduleId { get; set; }
        public DateTime OldBookingDate { get; set; }
        public DateTime NewBookingDate { get; set; }
        public string? OldTokenNo { get; set; }
        public string? NewTokenNo { get; set; }
        public string? Reason { get; set; }
        public string? WhatsAppStatus { get; set; }
        public string? EmailStatus { get; set; }
        public DateTime CreatedDate { get; set; }
        public string? CreatedByName { get; set; }
    }

    public class LabOrderRescheduleNotifiedRequest
    {
        public int BranchId { get; set; }
        public string? WhatsAppStatus { get; set; }
        public string? EmailStatus { get; set; }
        public string? Detail { get; set; }
    }
}
