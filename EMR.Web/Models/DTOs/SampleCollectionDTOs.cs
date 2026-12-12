using System;
using System.Collections.Generic;

namespace EMR.Web.Models.DTOs
{
    public class SampleCollectionStatsDto
    {
        public int TotalOrders { get; set; }
        public int PendingOrders { get; set; }
        public int PartialOrders { get; set; }
        public int CollectedOrders { get; set; }
    }

    public class SampleCollectionHeaderDto
    {
        public int LabOrderId { get; set; }
        public int BranchId { get; set; }
        public int PatientId { get; set; }
        public string PatientCode { get; set; } = string.Empty;
        public string PatientName { get; set; } = string.Empty;
        public int? Age { get; set; }
        public string? Gender { get; set; }
        public string? PhoneNumber { get; set; }
        public DateTime OrderDate { get; set; }
        public DateTime? BookingDateTime { get; set; }
        public string BillNo { get; set; } = string.Empty;
        public string? TokenNo { get; set; }
        public bool IsUrgent { get; set; }
        public string CollectionType { get; set; } = "Lab";
        public string? HomeVisitStatus { get; set; }   // 2390: latest home visit
        public bool CanCollect { get; set; } = true;   // 2390: false = Home Collection not handed over yet
        public int WithPhlebotomistCount { get; set; }   // 2418: tubes the app collected, not handed over yet
        public int? PhlebotomistId { get; set; }
        public string? PhlebotomistName { get; set; }
        public string PaymentStatus { get; set; } = "U";
        public decimal TotalPaid { get; set; }
        public decimal BalanceDue { get; set; }
        public decimal TotalAmount { get; set; }
        public string ContainerTypes { get; set; } = string.Empty;
        public int TotalTests { get; set; }
        public int CollectedCount { get; set; }
        public int PendingCount { get; set; }
        public int ReCollectCount { get; set; }
        public int RejectedCount { get; set; }
        public string OverallStatus { get; set; } = "Pending";
        // B2B partner info
        public bool IsB2B { get; set; }
        public string? PartnerName { get; set; }
        // SQLScripts/2640: an IPD order (LabOrder.IsIPD, IPD Patient tab), its IP no. and the bed now
        public bool IsIPD { get; set; }
        public string? IpNo { get; set; }
        public int? AdmissionId { get; set; }
        public string? WardBed { get; set; }
    }

    public class SampleCollectionHeaderListResult
    {
        public SampleCollectionStatsDto Stats { get; set; } = new();
        public List<SampleCollectionHeaderDto> Headers { get; set; } = new();
    }

    public class SampleCollectionOrderDetailDto
    {
        public int LabOrderId { get; set; }
        public int BranchId { get; set; }
        public int PatientId { get; set; }
        public string PatientCode { get; set; } = string.Empty;
        public string PatientName { get; set; } = string.Empty;
        public int? Age { get; set; }
        public string? Gender { get; set; }
        public System.DateTime? LmpDate { get; set; }   // 2453: last menstrual period (female patients)
        public string? PhoneNumber { get; set; }
        public string? EmailId { get; set; }
        public string? Address { get; set; }
        public DateTime OrderDate { get; set; }
        public DateTime? BookingDateTime { get; set; }
        /// <summary>Earliest collection time allowed: when the bill was made, or its booking time when earlier (SQLScripts/2203).</summary>
        public DateTime? EarliestCollectionOn { get; set; }
        public string BillNo { get; set; } = string.Empty;
        public string? TokenNo { get; set; }
        public bool IsUrgent { get; set; }
        public string CollectionType { get; set; } = "Lab";
        public string? HomeVisitStatus { get; set; }   // 2390
        public string? CollectionHoldReason { get; set; }   // 2390: why it cannot be collected yet (null = it can)
        public int? PhlebotomistId { get; set; }
        public string? PhlebotomistName { get; set; }
        public string PaymentStatus { get; set; } = "U";
        public decimal TotalPaid { get; set; }
        public decimal BalanceDue { get; set; }
        public decimal TotalAmount { get; set; }
        // B2B partner info
        public bool IsB2B { get; set; }
        public string? AgentType { get; set; }
        public int? B2BAgentId { get; set; }
        public string? PartnerName { get; set; }
        // SQLScripts/2640: an IPD order (LabOrder.IsIPD, IPD Patient tab), its IP no. and the bed now
        public bool IsIPD { get; set; }
        public string? IpNo { get; set; }
        public int? AdmissionId { get; set; }
        public string? WardBed { get; set; }
        public List<SampleCollectionItemDto> Items { get; set; } = new();
    }

    public class SampleCollectionItemDto
    {
        public long SamplecollectionID { get; set; }
        public int Laborderid { get; set; }
        public int InvestigationID { get; set; }
        public string TestCode { get; set; } = string.Empty;
        public string TestName { get; set; } = string.Empty;
        public string ProfileOrPackageName { get; set; } = string.Empty;
        public int? ProfileId { get; set; }
        public string? ProfileName { get; set; }
        public int? PackageId { get; set; }
        public string? PackageName { get; set; }
        public int? SampleTypeId { get; set; }
        public string SampleTypeName { get; set; } = string.Empty;
        public string ContainerType { get; set; } = string.Empty;
        public bool IsFastingRequired { get; set; }
        public string? BarcodeNo { get; set; }
        /// <summary>True for a Franchise (PreprintedBarcode = Yes) order's rows: no system barcode was ever generated - the operator enters the franchise's own pre-printed sticker here instead.</summary>
        public bool RequiresManualBarcode { get; set; }
        public bool AwaitingHandover { get; set; }       // 2418: collected by the phlebotomist, not handed over yet
        public int CollectionstatusID { get; set; }
        public string StatusName { get; set; } = string.Empty;
        public string StatusCode { get; set; } = string.Empty;
        public string BadgeClass { get; set; } = "badge-secondary";
        public DateTime? Samplecollectiondate { get; set; }
        public TimeSpan? Samplecollectiontime { get; set; }
        public string? FormattedCollectionDateTime { get; set; }
        public bool Iscancelled { get; set; }
        public bool IsOutsourced { get; set; }
        public bool IsoutSource { get; set; }
        public int? RejectionReasonId { get; set; }
        public string? RejectionReason { get; set; }
    }

    public class SampleCollectionStatusMasterDto
    {
        public int StatusID { get; set; }
        public string StatusCode { get; set; } = string.Empty;
        public string StatusName { get; set; } = string.Empty;
        public string BadgeClass { get; set; } = "badge-secondary";
        public int DisplayOrder { get; set; }
        public bool IsActive { get; set; }
    }

    public class UpdateSampleCollectionStatusRequestDto
    {
        public long SampleCollectionId { get; set; }
        public int? LabOrderId { get; set; }
        public int CollectionstatusID { get; set; }
        public DateTime? SampleCollectionDate { get; set; }
        public TimeSpan? SampleCollectionTime { get; set; }
    }

    public class CollectAllSamplesRequestDto
    {
        public int LabOrderId { get; set; }
    }

    public class UpdateProfileSampleCollectionStatusRequestDto
    {
        public int LabOrderId { get; set; }
        public int? ProfileId { get; set; }
        public string? ProfileName { get; set; }
        public int CollectionstatusID { get; set; }
        public DateTime? SampleCollectionDate { get; set; }
        public TimeSpan? SampleCollectionTime { get; set; }
    }
}
