namespace EMR.Api.Models;

public class InsuranceTPAListItemDto
{
    public int InsuranceTPA_ID { get; set; }
    public int CompanyId { get; set; }
    public int Branch_ID { get; set; }
    public string? BranchName { get; set; }
    public string? BranchCode { get; set; }
    public string Type { get; set; } = string.Empty; // 'Insurance Company', 'TPA'
    public string Name { get; set; } = string.Empty;
    public string Code { get; set; } = string.Empty;
    public string? SchemeName { get; set; }
    public string PolicyPrefix { get; set; } = string.Empty;
    public string NetworkCategory { get; set; } = string.Empty; // 'Cashless', 'Reimbursement', 'Both'
    public bool AuthorizationRequired { get; set; }
    public string? ContactPerson { get; set; }
    public string? ContactNumber { get; set; }
    public string? Email { get; set; }
    public bool Status { get; set; }
    public int? CreatedBy { get; set; }
    public DateTime CreatedDate { get; set; }
    public int? ModifiedBy { get; set; }
    public DateTime? ModifiedDate { get; set; }

    // payer rules (2670)
    public string PayerType { get; set; } = "RETAIL";        // RETAIL / GROUP / PSU / GOVT
    public int? TariffCategoryId { get; set; }
    public string? IrdaiRegNo { get; set; }
    public string? HospitalProviderId { get; set; }
    public string? PortalUrl { get; set; }
    public string? PreAuthEmail { get; set; }
    public string? ClaimEmail { get; set; }
    public string? TollFreeNo { get; set; }
    public string? EscalationName { get; set; }
    public string? EscalationPhone { get; set; }
    public string? EscalationEmail { get; set; }
    public string? Gstin { get; set; }
    public string? Pan { get; set; }
    public int IntimationHours { get; set; } = 24;
    public int QueryReplyDays { get; set; } = 7;
    public int ClaimSubmitDays { get; set; } = 15;
    public decimal MouDiscountPct { get; set; }
    public decimal TdsPct { get; set; } = 10;
    public string RoomRentRule { get; set; } = "NONE";       // NONE / PCT_SI / FIXED / ROOM_TYPE
    public decimal? RoomRentPctSI { get; set; }
    public decimal? IcuRentPctSI { get; set; }
    public decimal? RoomRentCapAmount { get; set; }
    public int? EligibleBedCategoryId { get; set; }
    public DateTime? AgreementFrom { get; set; }
    public DateTime? AgreementTo { get; set; }
    public string? TariffCategoryName { get; set; }
}

public class InsuranceTPADetailDto : InsuranceTPAListItemDto
{
}

public class InsuranceTPASaveRequest
{
    public int? InsuranceTPA_ID { get; set; }
    public int CompanyId { get; set; } = 1;
    public int Branch_ID { get; set; }
    public string Type { get; set; } = "Insurance Company";
    public string Name { get; set; } = string.Empty;
    public string Code { get; set; } = string.Empty;
    public string? SchemeName { get; set; }
    public string? PolicyPrefix { get; set; }
    public string NetworkCategory { get; set; } = "Both";
    public bool AuthorizationRequired { get; set; } = true;
    public string? ContactPerson { get; set; }
    public string? ContactNumber { get; set; }
    public string? Email { get; set; }
    public bool Status { get; set; } = true;
    public int? UserId { get; set; }

    // payer rules (2670)
    public string PayerType { get; set; } = "RETAIL";        // RETAIL / GROUP / PSU / GOVT
    public int? TariffCategoryId { get; set; }
    public string? IrdaiRegNo { get; set; }
    public string? HospitalProviderId { get; set; }
    public string? PortalUrl { get; set; }
    public string? PreAuthEmail { get; set; }
    public string? ClaimEmail { get; set; }
    public string? TollFreeNo { get; set; }
    public string? EscalationName { get; set; }
    public string? EscalationPhone { get; set; }
    public string? EscalationEmail { get; set; }
    public string? Gstin { get; set; }
    public string? Pan { get; set; }
    public int IntimationHours { get; set; } = 24;
    public int QueryReplyDays { get; set; } = 7;
    public int ClaimSubmitDays { get; set; } = 15;
    public decimal MouDiscountPct { get; set; }
    public decimal TdsPct { get; set; } = 10;
    public string RoomRentRule { get; set; } = "NONE";       // NONE / PCT_SI / FIXED / ROOM_TYPE
    public decimal? RoomRentPctSI { get; set; }
    public decimal? IcuRentPctSI { get; set; }
    public decimal? RoomRentCapAmount { get; set; }
    public int? EligibleBedCategoryId { get; set; }
    public DateTime? AgreementFrom { get; set; }
    public DateTime? AgreementTo { get; set; }
}

/// <summary>Saves one list of a payer (LINKS / DOCS / PACKAGES); Json is the whole list.</summary>
public class InsuranceTpaRuleListRequest
{
    public string Part { get; set; } = string.Empty;
    public string Json { get; set; } = "[]";
    public int? UserId { get; set; }
}
