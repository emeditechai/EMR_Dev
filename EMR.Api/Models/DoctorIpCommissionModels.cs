namespace EMR.Api.Models;

public class DoctorIpCommissionPendingItem
{
    public int Doctor_ID { get; set; }
    public string Doctor_Name { get; set; } = string.Empty;
    public string? Frequency_Of_Disbursal { get; set; }
    public int Pending_Orders { get; set; }
    public int Pending_Items { get; set; }
    public decimal Pending_Amount { get; set; }
    public decimal Estimated_Commission { get; set; }
    public int Omitted_Items { get; set; }
    public decimal Omitted_Amount { get; set; }
    public decimal Omitted_Commission { get; set; }
    public int Waiting_Items { get; set; }
    public int Waiting_Orders { get; set; }
    public decimal Waiting_Commission { get; set; }
    public DateTime First_Order_Date { get; set; }
    public DateTime Last_Order_Date { get; set; }
}

public class DoctorIpCommissionCalculateRequest
{
    /// <summary>True for Agent IP commission (LabOrder.AgentCommID); DoctorId is then the franchise.</summary>
    public bool Agent { get; set; }
    public int BranchId { get; set; }
    public int? DoctorId { get; set; }
    public DateTime FromDate { get; set; }
    public DateTime ToDate { get; set; }
    public int? CompanyId { get; set; }
    public int? UserId { get; set; }
    public string Source { get; set; } = "MANUAL";
}

public class DoctorIpCommissionCalculateResult
{
    public int Doctor_ID { get; set; }
    public string Doctor_Name { get; set; } = string.Empty;
    public int Orders_Computed { get; set; }
    public int Items_Computed { get; set; }
    public decimal Total_Commission { get; set; }
}

public class DoctorIpCommissionListItem
{
    public long Commission_Hdr_ID { get; set; }
    public int Doctor_ID { get; set; }
    public string Doctor_Name { get; set; } = string.Empty;
    public int Branch_ID { get; set; }
    public string? Branch_Name { get; set; }
    public int Doctor_IP_Hdr_ID { get; set; }
    public string? Frequency_Of_Disbursal { get; set; }
    public DateTime Period_From { get; set; }
    public DateTime Period_To { get; set; }
    public int Total_Orders { get; set; }
    public int Total_Items { get; set; }
    public decimal Total_Billed_Amount { get; set; }
    public decimal Total_Commission { get; set; }
    public DateTime Computed_Date { get; set; }
    public string Source { get; set; } = string.Empty;
    public string Computed_By_Name { get; set; } = string.Empty;
    public int Paid_Bills { get; set; }
    public int Unpaid_Bills { get; set; }
    public decimal Paid_Commission { get; set; }
    public decimal Unpaid_Commission { get; set; }
}

public class DoctorIpCommissionHeader
{
    public long Commission_Hdr_ID { get; set; }
    public int Doctor_ID { get; set; }
    public string Doctor_Name { get; set; } = string.Empty;
    public int Branch_ID { get; set; }
    public string? Branch_Name { get; set; }
    public int Doctor_IP_Hdr_ID { get; set; }
    public string? Frequency_Of_Disbursal { get; set; }
    public DateTime Period_From { get; set; }
    public DateTime Period_To { get; set; }
    public int Total_Orders { get; set; }
    public int Total_Items { get; set; }
    public decimal Total_Billed_Amount { get; set; }
    public decimal Total_Commission { get; set; }
    public DateTime Computed_Date { get; set; }
    public string Source { get; set; } = string.Empty;
    public string Computed_By_Name { get; set; } = string.Empty;
}

public class DoctorIpCommissionDetailItem
{
    public long Commission_Dtl_ID { get; set; }
    public int LabOrderId { get; set; }
    public string? BillNo { get; set; }
    public string? Patient_Name { get; set; }
    public string Item_Type { get; set; } = "Test";
    public long Test_ID { get; set; }
    public string? Test_Code { get; set; }
    public string Test_Name { get; set; } = string.Empty;
    public decimal Billed_Amount { get; set; }
    public decimal Commission_Rate { get; set; }
    public decimal Commission_Amount { get; set; }
    public DateTime Order_Date { get; set; }
    public bool Is_Paid { get; set; }
    public DateTime? Paid_Date { get; set; }
    public string? Paid_Reference { get; set; }
    public string? Paid_Remarks { get; set; }
    public string? Paid_By_Name { get; set; }
    /// <summary>Agent IP only (SQLScripts/2691): the item's rate and the discount taken off it before commission
    /// (Billed_Amount = rate - discount). Null for doctor rows and for agent rows computed before 2691.</summary>
    public decimal? Rate_Amount { get; set; }
    public decimal? Discount_Percent { get; set; }
    public decimal? Discount_Amount { get; set; }
}

public class DoctorIpCommissionDetail
{
    public DoctorIpCommissionHeader Header { get; set; } = new();
    public List<DoctorIpCommissionDetailItem> Details { get; set; } = [];
}

public class DoctorIpCommissionDueBranch
{
    public int Branch_ID { get; set; }
    public string Compute_Mode { get; set; } = string.Empty;
    public TimeSpan Run_Time { get; set; }
}

public class DoctorIpCommissionDueSchedule
{
    public int Doctor_IP_Hdr_ID { get; set; }
    public int Doctor_ID { get; set; }
    public int Branch_ID { get; set; }
    public int CompanyId { get; set; }
    public string Frequency_Of_Disbursal { get; set; } = string.Empty;
    public DateTime Period_From { get; set; }
    public DateTime Period_To { get; set; }
    /// <summary>Set by the scheduler: an Agent IP (Doctor_ID is then the franchise).</summary>
    public bool Agent { get; set; }
}

/// <summary>A pending lab order item of a doctor, for choosing the tests before the commission is calculated.</summary>
public class DoctorIpCommissionPendingTest
{
    public int LabOrderItemId { get; set; }
    public int LabOrderId { get; set; }
    public string? BillNo { get; set; }
    public DateTime Order_Date { get; set; }
    public string? Patient_Name { get; set; }
    public string Item_Type { get; set; } = "Test";
    public long Test_ID { get; set; }
    public string? Test_Code { get; set; }
    public string Test_Name { get; set; } = string.Empty;
    public decimal Billed_Amount { get; set; }
    public decimal Commission_Rate { get; set; }
    public decimal Commission_Amount { get; set; }
    public bool Is_Omitted { get; set; }
    public string? Omit_Reason { get; set; }
    public bool Is_Bill_Paid { get; set; }
    public decimal Bill_Balance_Due { get; set; }
    public bool Is_Waiting_Payment { get; set; }
    public DateTime? Omitted_On { get; set; }
    public string? Omitted_By_Name { get; set; }
    /// <summary>Agent IP only (SQLScripts/2691): the item's rate and the discount taken off it before commission
    /// (Billed_Amount = rate - discount). Null for doctor rows and for agent rows computed before 2691.</summary>
    public decimal? Rate_Amount { get; set; }
    public decimal? Discount_Percent { get; set; }
    public decimal? Discount_Amount { get; set; }
}

/// <summary>Omit / restore pending items of one doctor in a period (LabOrderItemIds).</summary>
public class DoctorIpCommissionOmitRequest
{
    /// <summary>True for Agent IP commission (LabOrder.AgentCommID); DoctorId is then the franchise.</summary>
    public bool Agent { get; set; }
    public int BranchId { get; set; }
    public int DoctorId { get; set; }
    public DateTime FromDate { get; set; }
    public DateTime ToDate { get; set; }
    public int? CompanyId { get; set; }
    public int? UserId { get; set; }
    public List<int> OmitIds { get; set; } = [];
    public List<int> IncludeIds { get; set; } = [];
    public string? Reason { get; set; }
}

public class DoctorIpCommissionOmitResult
{
    public int Omitted_Count { get; set; }
    public int Restored_Count { get; set; }
}

public class DoctorIpCommissionSetPaidRequest
{
    /// <summary>True for Agent IP commission (LabOrder.AgentCommID); DoctorId is then the franchise.</summary>
    public bool Agent { get; set; }
    public long Commission_Hdr_ID { get; set; }
    public List<int> LabOrderIds { get; set; } = [];
    public bool IsPaid { get; set; }
    public DateTime? PaidDate { get; set; }
    public string? Reference { get; set; }
    public string? Remarks { get; set; }
    public int? UserId { get; set; }
}

public class DoctorIpCommissionSetPaidResult
{
    public int Updated_Bills { get; set; }
    public decimal Updated_Commission { get; set; }
}
