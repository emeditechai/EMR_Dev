namespace EMR.Api.Models;

public class DailyCollectionRegisterItem
{
    // One receipt (EntryType = RECEIPT) or one refund paid out (EntryType = REFUND) in the period -
    // usp_Api_Report_DailyCollectionRegister (script 2192). Bill amounts describe the bill the receipt was taken against.
    public string EntryType { get; set; } = "RECEIPT";
    public int EntryId { get; set; }
    public int? PaymentHeaderId { get; set; }
    public DateTime PaymentDate { get; set; }
    public string? ReceiptNo { get; set; }
    public string? ModuleCode { get; set; }
    public int? ModuleRefId { get; set; }
    public string BillNo { get; set; } = string.Empty;
    public string? TokenNo { get; set; }
    public DateTime? BillDate { get; set; }
    /// <summary>'F' bill fully cancelled, 'P' partly cancelled, null not cancelled (script 2194).</summary>
    public string? CancellationType { get; set; }
    public string? PatientCode { get; set; }
    public string? PatientName { get; set; }
    public string? PhoneNumber { get; set; }
    public string? DoctorName { get; set; }

    public decimal BillAmount { get; set; }
    public decimal DiscountAmount { get; set; }
    public decimal GstAmount { get; set; }
    public decimal NetAmount { get; set; }
    public decimal BalanceDue { get; set; }
    public string? PaymentStatus { get; set; }

    /// <summary>The receipt's amount (or the refund's).</summary>
    public decimal Amount { get; set; }
    public string? PaymentMode { get; set; }
    public string? Reference { get; set; }
    public string? CollectedBy { get; set; }

    /// <summary>Petty cash rows (EntryType PETTYOUT / PETTYIN / PETTYEXP, script 2274): the effect on the till
    /// (minus given out, plus returned) and an expense paid from the float (information only).</summary>
    public decimal PettyCash { get; set; }
    public decimal PettyExpense { get; set; }
}

public class PatientRegisterItem
{
    public int PatientId { get; set; }
    public string PatientCode { get; set; } = string.Empty;
    public string PatientName { get; set; } = string.Empty;
    public string? PhoneNumber { get; set; }
    public string? Gender { get; set; }
    public int? Age { get; set; }
    public DateTime RegistrationDate { get; set; }
    public string? RelationName { get; set; }
    public string? ParentName { get; set; }
}

// ── Reports > LAB > B2C Collection Register (usp_Api_LabReport_B2CCollectionRegister) ──
public class B2CCollectionSummary
{
    public int ReceiptCount { get; set; }
    public decimal TotalCollection { get; set; }
    public int BillCount { get; set; }
    public int PatientCount { get; set; }
    public decimal AvgPerReceipt { get; set; }
    public decimal HighestReceipt { get; set; }
    public decimal CancelledBillCollection { get; set; }
    public int CancelledBillReceipts { get; set; }
    // 2255 Daily Collection Register: B2C and direct B2B receipts
    public decimal B2CCollection { get; set; }
    public decimal B2BCollection { get; set; }
    public int B2CReceipts { get; set; }
    public int B2BReceipts { get; set; }
}

public class B2CCollectionModeRow
{
    public int? PaymentMethodId { get; set; }
    public string PaymentMode { get; set; } = string.Empty;
    public int ReceiptCount { get; set; }
    public decimal Amount { get; set; }
}

public class B2CCollectionDayRow
{
    public DateTime CollectionDate { get; set; }
    public int ReceiptCount { get; set; }
    public decimal Amount { get; set; }
}

public class B2CCollectionCollectorRow
{
    public int? CollectedById { get; set; }
    public string CollectedBy { get; set; } = string.Empty;
    public int ReceiptCount { get; set; }
    public decimal Amount { get; set; }
}

public class B2CCollectionReceiptRow
{
    public int PaymentDetailId { get; set; }
    public string? ReceiptNo { get; set; }
    public DateTime ReceiptDate { get; set; }
    public decimal PaidAmount { get; set; }
    public int? PaymentMethodId { get; set; }
    public string PaymentMode { get; set; } = string.Empty;
    public string? PaymentReference { get; set; }
    public string? BankName { get; set; }
    public int LabOrderId { get; set; }
    public string? BillNo { get; set; }
    public string? TokenNo { get; set; }
    public DateTime BillDate { get; set; }
    public string? PatientCode { get; set; }
    public string? PatientName { get; set; }
    public string? PhoneNumber { get; set; }
    public decimal BillNetAmount { get; set; }
    public decimal BillGrossAmount { get; set; }      // 2271
    public decimal BillDiscountAmount { get; set; }   // 2271
    public decimal BillCancelledAmount { get; set; }  // 2378: net of the discount taken back
    public decimal BillRoundOff { get; set; }         // 2378
    public decimal BillRefundedAmount { get; set; }   // 2378
    public string? CancelState { get; set; }          // 2378: PARTIAL | FULL | null
    public decimal BillTotalPaid { get; set; }
    public decimal BillBalanceDue { get; set; }
    public string PaymentStatus { get; set; } = "U";
    public bool IsBillActive { get; set; }
    public int? CollectedById { get; set; }
    public string CollectedBy { get; set; } = string.Empty;
    public string BillingType { get; set; } = "B2C";      // 2255: B2C | B2B
    public string? PartnerName { get; set; }
}

public class B2CCollectionPaymentMethod
{
    public int PaymentMethodId { get; set; }
    public string MethodName { get; set; } = string.Empty;
}

public class B2CCollectionRegisterResult
{
    public B2CCollectionSummary Summary { get; set; } = new();
    public List<B2CCollectionModeRow> ByMode { get; set; } = new();
    public List<B2CCollectionDayRow> ByDay { get; set; } = new();
    public List<B2CCollectionCollectorRow> ByCollector { get; set; } = new();
    public List<B2CCollectionReceiptRow> Receipts { get; set; } = new();
    public List<B2CCollectionPaymentMethod> PaymentMethods { get; set; } = new();
    public List<B2CCollectionCashHandoverRow> CashHandover { get; set; } = new();
    public List<B2CCollectionPettyMovementRow> PettyMovements { get; set; } = new();
    public List<B2CCollectionPettyCounterRow> PettyCounters { get; set; } = new();
    public List<B2CCollectionRefundRow> Refunds { get; set; } = new();
}

// 2270: cancellations and refunds behind the cash hand-over
public class B2CCollectionRefundRow
{
    public int CancellationId { get; set; }
    public string? CancellationNo { get; set; }
    public DateTime CancellationDate { get; set; }
    public string CancellationType { get; set; } = string.Empty;   // Full | Partial
    public decimal CancelledAmount { get; set; }
    public decimal DiscountAdjusted { get; set; }     // 2271: discount taken back with the cancelled items
    public string? Reason { get; set; }
    public int? CancelledById { get; set; }
    public string CancelledBy { get; set; } = string.Empty;
    public int LabOrderId { get; set; }
    public string? BillNo { get; set; }
    public string? TokenNo { get; set; }
    public string BillingType { get; set; } = "B2C";
    public string? PatientCode { get; set; }
    public string? PatientName { get; set; }
    public string? ItemsCancelled { get; set; }
    public int? RefundId { get; set; }
    public decimal? RefundAmount { get; set; }
    public string? RefundMode { get; set; }
    public DateTime? RefundDate { get; set; }
    public int? RefundedById { get; set; }
    public string? RefundedBy { get; set; }
    public bool IsCashRefund { get; set; }
    public bool RefundInPeriod { get; set; }
    public string RefundStatus { get; set; } = string.Empty;       // Refunded | Refunded earlier | Refund pending
}

// 2269: cash hand-over with petty cash (Daily Collection Register)
public class B2CCollectionCashHandoverRow
{
    public int? PersonId { get; set; }
    public string PersonName { get; set; } = string.Empty;
    public decimal CashCollected { get; set; }
    public decimal CashRefunds { get; set; }
    public decimal ToPettyCash { get; set; }
    public decimal PettyExpenses { get; set; }   // 2596: approved petty expenses entered by the person
    public decimal FromPettyCash { get; set; }
    public decimal NetCash { get; set; }
}

public class B2CCollectionPettyMovementRow
{
    public string Movement { get; set; } = string.Empty;
    public string Kind { get; set; } = string.Empty;      // ISSUE | REPLENISH | RETURN | EXPENSE
    public DateTime TxnDate { get; set; }
    public string? CounterName { get; set; }
    public string? VoucherNo { get; set; }
    public decimal Amount { get; set; }
    public decimal CashEffect { get; set; }                // 2596: on the cash to hand over: issue / replenish > 0, expense / return < 0
    public string? PayeeName { get; set; }
    public string? Detail { get; set; }
    public int? PersonId { get; set; }
    public string PersonName { get; set; } = string.Empty;
}

public class B2CCollectionPettyCounterRow
{
    public int CounterId { get; set; }
    public string CounterName { get; set; } = string.Empty;
    public decimal FloatAmount { get; set; }
    public decimal Balance { get; set; }
    public decimal ToReplenish { get; set; }
    public bool IsLow { get; set; }
}

// ── Reports > LAB > Discount Register (usp_Api_LabReport_DiscountRegister) ──
public class DiscountRegisterSummary
{
    public int BillCount { get; set; }
    public decimal TotalDiscount { get; set; }
    public decimal GrossOfDiscountedBills { get; set; }
    public decimal DiscountPercent { get; set; }
    public decimal HighestDiscount { get; set; }
    public int WithoutReasonCount { get; set; }
    public decimal WithoutReasonAmount { get; set; }
}

public class DiscountRegisterGroupRow
{
    public int? ApprovedById { get; set; }
    public int? EnteredById { get; set; }
    public string GroupName { get; set; } = string.Empty;
    public int BillCount { get; set; }
    public decimal DiscountAmount { get; set; }
    public decimal GrossAmount { get; set; }
}

public class DiscountRegisterBillRow
{
    public int LabOrderId { get; set; }
    public string? BillNo { get; set; }
    public string? TokenNo { get; set; }
    public DateTime BillDate { get; set; }
    public string BillingType { get; set; } = "B2C";
    public string? PatientCode { get; set; }
    public string? PatientName { get; set; }
    public string? PhoneNumber { get; set; }
    public decimal GrossAmount { get; set; }
    public string? DiscountType { get; set; }
    public decimal? DiscountValue { get; set; }
    public decimal DiscountAmount { get; set; }
    public decimal DiscountPercent { get; set; }
    public decimal NetAmount { get; set; }
    public decimal PaidAmount { get; set; }
    public decimal BalanceDue { get; set; }
    public string PaymentStatus { get; set; } = "U";
    public bool IsBillActive { get; set; }
    public string? DiscountReason { get; set; }
    public int? ApprovedById { get; set; }
    public string? ApprovedBy { get; set; }
    public DateTime? ApprovedDate { get; set; }
    public int? EnteredById { get; set; }
    public string? EnteredBy { get; set; }
}

public class DiscountRegisterResult
{
    public DiscountRegisterSummary Summary { get; set; } = new();
    public List<DiscountRegisterGroupRow> ByApprover { get; set; } = new();
    public List<DiscountRegisterGroupRow> ByReason { get; set; } = new();
    public List<DiscountRegisterGroupRow> ByEnteredBy { get; set; } = new();
    public List<DiscountRegisterGroupRow> ByDate { get; set; } = new();
    public List<DiscountRegisterBillRow> Bills { get; set; } = new();
    public List<DiscountRegisterLineRow> Lines { get; set; } = new();
}

/// <summary>Discount Register, Detail tab: one test of a discounted bill (RS7, script 2223).</summary>
public class DiscountRegisterLineRow
{
    public int LabOrderId { get; set; }
    public int LabOrderItemId { get; set; }
    public string? ItemName { get; set; }
    public string? ItemType { get; set; }
    public string? HeadName { get; set; }          // the department, or "Packages"
    public decimal Mrp { get; set; }
    public string? LineDiscountType { get; set; }  // "P" / "F" for a department-wise discount
    public decimal? LineDiscountValue { get; set; }
    public decimal DiscountAmount { get; set; }
    public decimal NetAmount { get; set; }
    public bool IsActive { get; set; }
}

// ── Reports > LAB: generic result of the registered LAB report procedures ──
public class LabReportResult
{
    public Dictionary<string, object?> Summary { get; set; } = new();
    public List<Dictionary<string, object?>> Groups { get; set; } = new();
    public List<Dictionary<string, object?>> Rows { get; set; } = new();
    public List<Dictionary<string, object?>> Options { get; set; } = new();
    /// <summary>Optional fifth result set: line detail of the rows (e.g. the tests of each cancellation, SQLScripts/2235).</summary>
    public List<Dictionary<string, object?>> Lines { get; set; } = new();
}
