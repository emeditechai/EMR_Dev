namespace EMR.Web.Models.ViewModels;

public class PrintBillViewModel
{
    /// <summary>"A4" (default, portrait), "A5L" (A5 landscape) or "A4H" (A4 portrait, top half of each sheet; SQLScripts/2581) - Hospital Settings > LAB > LAB Bill Print Page Size.</summary>
    public string PageSize { get; set; } = "A4";

    // ── Hospital / Branch Info ────────────────────────────────────────────────
    public string? HospitalName { get; set; }
    public string? HospitalType { get; set; }
    public string? RegistrationNumber { get; set; }
    public string? HospitalAddress { get; set; }
    public string? HospitalPhone { get; set; }
    public string? HospitalEmergencyPhone { get; set; }
    public string? HospitalEmail { get; set; }
    public string? HospitalWebsite { get; set; }
    public string? HospitalGSTIN { get; set; }
    public string? HospitalLogoPath { get; set; }
    public string? BranchName { get; set; }
    public string? NabhStatus { get; set; }
    public string? NabhCertificateNo { get; set; }
    public DateTime? NabhValidFrom { get; set; }
    public DateTime? NabhValidTo { get; set; }

    // ── Patient Info ──────────────────────────────────────────────────────────
    public string? PatientName { get; set; }
    public string? PatientCode { get; set; }
    public string? BeneficiaryId { get; set; }   // LAB B2B government scheme order: LabOrder.Beneficiary_ID (SQLScripts/2535)
    public string? GovtSchemeName { get; set; }   // LabOrder.Govt_Scheme_Name (2535); null = not a scheme order
    public string? PhoneNumber { get; set; }
    public string? EmailId { get; set; }
    public string? Gender { get; set; }
    public DateTime? LmpDate { get; set; }   // 2453: last menstrual period (female patients)
    public int? Age { get; set; }
    public DateTime? DateOfBirth { get; set; }
    public string FormattedAge => EMR.Common.AgeCalculator.FormatAgePattern(DateOfBirth, Age);
    public string? Address { get; set; }

    // ── Order Info ────────────────────────────────────────────────────────────
    public int LabOrderId { get; set; }
    public string? BillNo { get; set; }
    public string? TokenNo { get; set; }
    public string? BookingNo { get; set; }   // 2384: with "Is Booking Req"
    public DateTime OrderDate { get; set; }
    public DateTime CreatedDate { get; set; }
    public DateTime? BookingDate { get; set; }
    public string? CollectionType { get; set; }
    public string? PhlebotomistName { get; set; }
    /// <summary>Referring doctor recorded on this bill; null = self / not referred.</summary>
    public string? ReferralDoctorName { get; set; }
    public string? CreatedByName { get; set; }
    public string? CreatedByUsername { get; set; }
    public string? PrintedByName { get; set; }
    public bool IsB2B { get; set; }
    /// <summary>False = no hospital header / footer: printed from the application on pre-printed letterhead
    /// (B2C bill, Hospital Settings > LAB > Required B2C Bill Print Header, SQLScripts/2206). The bill link sent by
    /// email / WhatsApp (PrintBillAnonymous) always keeps them.</summary>
    public bool ShowHeaderFooter { get; set; } = true;
    public string? PartnerName { get; set; }
    public string? PartnerCode { get; set; }

    // ── Payment Summary ───────────────────────────────────────────────────────
    public decimal GrossAmount { get; set; }
    public decimal DiscountAmount { get; set; }
    public decimal RoundOffAmount { get; set; }
    public decimal GrandTotal { get; set; }
    public decimal ReceivedAmount { get; set; }
    /// <summary>MRP of tests cancelled after billing (shown as "Less: Cancelled tests").</summary>
    public decimal CancelledAmount { get; set; }
    /// <summary>Money refunded on the bill (ReceivedAmount is already net of it).</summary>
    public decimal RefundedAmount { get; set; }
    // membership points (B2C LAB): points used as payment and points earned on this bill
    public string? MembershipCardNo { get; set; }
    public decimal PointsRedeemed { get; set; }
    public decimal PointsRedeemedAmount { get; set; }
    public decimal PointsEarned { get; set; }
    public decimal MembershipDiscountAmount { get; set; }   // plan benefits (SQLScripts/2241), besides the manual Discount
    // GST on misc charges (SQLScripts/2240): added on top of the bill
    public decimal MiscCgstAmount { get; set; }
    public decimal MiscSgstAmount { get; set; }
    public decimal MiscGstAmount => MiscCgstAmount + MiscSgstAmount;
    public decimal Balance { get; set; }
    public string PaymentStatus { get; set; } = "U";
    public bool IsActive { get; set; }

    // ── Line Items ────────────────────────────────────────────────────────────
    public List<PrintBillLineItem> LineItems { get; set; } = new();

    // ── Payment Methods ───────────────────────────────────────────────────────
    public List<PrintBillPaymentRow> Payments { get; set; } = new();

    // ── Computed ──────────────────────────────────────────────────────────────
    public string AmountInWords => EMR.Common.EmrCurrency.InWords(ReceivedAmount, withUnit: false);   // company currency (MULTI_CURRENCY_PLAN.md)

    private static string ConvertToWords(decimal amount)
    {
        if (amount == 0) return "Zero";
        var rupees = (long)Math.Floor(amount);
        var paise = (int)Math.Round((amount - rupees) * 100);
        var result = RupeesToWords(rupees);
        if (paise > 0) result += $" and {TwoDigitWords(paise)} Paise";
        return result + " Only";
    }

    private static readonly string[] Ones = { "", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine",
        "Ten", "Eleven", "Twelve", "Thirteen", "Fourteen", "Fifteen", "Sixteen", "Seventeen", "Eighteen", "Nineteen" };
    private static readonly string[] Tens = { "", "", "Twenty", "Thirty", "Forty", "Fifty", "Sixty", "Seventy", "Eighty", "Ninety" };

    private static string TwoDigitWords(int n)
    {
        if (n < 20) return Ones[n];
        return (Tens[n / 10] + (n % 10 > 0 ? " " + Ones[n % 10] : "")).Trim();
    }

    private static string RupeesToWords(long n)
    {
        if (n == 0) return "Zero";
        if (n < 0) return "Minus " + RupeesToWords(-n);
        var result = "";
        if (n >= 10000000) { result += RupeesToWords(n / 10000000) + " Crore "; n %= 10000000; }
        if (n >= 100000)   { result += RupeesToWords(n / 100000)   + " Lakh ";  n %= 100000;   }
        if (n >= 1000)     { result += RupeesToWords(n / 1000)     + " Thousand "; n %= 1000;   }
        if (n >= 100)      { result += Ones[n / 100] + " Hundred "; n %= 100; }
        if (n > 0)         { result += TwoDigitWords((int)n); }
        return result.Trim();
    }
}

public class PrintBillLineItem
{
    public string? TestCode { get; set; }
    public string? TestName { get; set; }
    public string? SampleType { get; set; }
    public decimal MRP { get; set; }
    public decimal DiscountAmount { get; set; }
    public decimal Total => MRP - DiscountAmount;
    public bool IsActive { get; set; }
}

public class PrintBillPaymentRow
{
    public string? MethodName { get; set; }
    public decimal PaidAmount { get; set; }
    public string? TransactionRef { get; set; }
    public string? ReceiptNo { get; set; }
    public DateTime? PaymentDate { get; set; }
    public string? ChequeNo { get; set; }
    public string? BankName { get; set; }
    public string? UPIRefNo { get; set; }
    public string? CardLast4 { get; set; }
    public string? ReceivedByName { get; set; }
    public bool IsDueCollection { get; set; }

    /// <summary>Mode details for the receipts table: UPI ref, card, cheque, bank, transaction ref.</summary>
    public string ModeDetails => string.Join(", ", new[]
    {
        string.IsNullOrWhiteSpace(UPIRefNo) ? null : "UPI Ref " + UPIRefNo.Trim(),
        string.IsNullOrWhiteSpace(CardLast4) ? null : "Card xxxx " + CardLast4.Trim(),
        string.IsNullOrWhiteSpace(ChequeNo) ? null : "Cheque No " + ChequeNo.Trim(),
        string.IsNullOrWhiteSpace(BankName) ? null : BankName.Trim(),
        string.IsNullOrWhiteSpace(TransactionRef) ? null : "Ref " + TransactionRef.Trim()
    }.Where(x => x != null));
}
