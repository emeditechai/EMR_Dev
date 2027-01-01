using System.ComponentModel.DataAnnotations;

namespace EMR.Web.Models.Entities;

public class HospitalSettings
{
    public int Id { get; set; }

    public int CompanyId { get; set; } = 1;
    public int BranchId { get; set; }

    [MaxLength(200)]
    public string? HospitalName { get; set; }

    [MaxLength(100)]
    public string? HospitalType { get; set; }

    [MaxLength(100)]
    public string? RegistrationNumber { get; set; }

    [MaxLength(500)]
    public string? Address { get; set; }

    [MaxLength(20)]
    public string? ContactNumber1 { get; set; }

    [MaxLength(20)]
    public string? ContactNumber2 { get; set; }

    [MaxLength(50)]
    public string? EmergencyNumber { get; set; }

    [MaxLength(150)]
    public string? EmailAddress { get; set; }

    [MaxLength(200)]
    public string? Website { get; set; }

    [MaxLength(50)]
    public string? GSTCode { get; set; }

    [MaxLength(500)]
    public string? LogoPath { get; set; }
    // up to two NABL logos, kept exactly as uploaded (SQLScripts/2684)
    public string? NablLogoPath1 { get; set; }
    public string? NablLogoPath2 { get; set; }

    // ── Accreditation & Classification ───────────────────────────────────────
    [MaxLength(100)]
    public string? NabhStatus { get; set; }

    [MaxLength(100)]
    public string? NabhCertificateNo { get; set; }

    // hospital IDs printed on TPA / insurance claim forms (2670)
    [MaxLength(30)]
    public string? RohiniId { get; set; }

    [MaxLength(60)]
    public string? ClinicalEstRegNo { get; set; }

    [MaxLength(20)]
    public string? HospitalPan { get; set; }

    public DateTime? NabhValidFrom { get; set; }

    public DateTime? NabhValidTo { get; set; }

    public bool IsTeachingHospital { get; set; } = false;

    public TimeSpan? CheckInTime { get; set; }

    public TimeSpan? CheckOutTime { get; set; }


    // ── OPD Module Settings ──────────────────────────────────────────────────
    public int? OpdRegistrationValidityDays { get; set; }

    /// <summary>Yes: an OPD consultation can be billed without the Registration service even when the patient's registration
    /// has lapsed (it stays an optional line). No (default): the Registration service is mandatory with the consultation
    /// whenever Registration Charges Validity is set and the registration has lapsed. SQLScripts/2501.</summary>
    public bool OpdRegistrationChargesNotRequired { get; set; } = false;
    /// <summary>OPD bill print page (SQLScripts/2584), as the LAB bill's: "A4" (default, as before), "A5L" (A5 landscape) or
    /// "A4H" (A4 portrait, top half of each sheet, head part repeated).</summary>
    public string OpdBillPrintPageSize { get; set; } = "A4";

    public bool GlobalPatientSearchRequired { get; set; } = false;
    /// <summary>SQLScripts/2355: optional ABHA fields on OPD registration and LAB booking; per company, default off.</summary>
    public bool EnableAbha { get; set; } = false;
    /// <summary>SQLScripts/2355: optional Ayushman Card No. on OPD registration; per company, default off.</summary>
    public bool EnableAyushmanBharat { get; set; } = false;

    public bool EmailNotificationRequired { get; set; } = true;

    /// <summary>OPD follow-up reminders (e-mail + WhatsApp) 7 days and 1 day before the follow-up date set in the EMR
    /// (default No = no reminders). SQLScripts/2229.</summary>
    public bool OpdFollowUpNotificationRequired { get; set; } = false;

    /// <summary>OPD > Certificates: send the issued certificate (PDF) to the patient by WhatsApp and e-mail
    /// (default No). SQLScripts/2342.</summary>
    public bool OpdCertificateNotificationRequired { get; set; } = false;

    /// <summary>B2B tax invoice shows the branch's UPI payment QR (Settings > Payment QR Configuration) while a balance is due
    /// (default No). SQLScripts/2452.</summary>
    public bool ShowQrOnB2BInvoice { get; set; } = false;

    /// <summary>OPD / LAB Day Closing (SQLScripts/2275): Yes = payments are refused while the user has earlier days of that
    /// module not closed; No (default) = the user is only warned at login.</summary>
    public bool DayClosingBlockBilling { get; set; } = false;

    /// <summary>OPD / LAB Day Closing (SQLScripts/2275): Yes = a user with the Verify permission may verify their own closing;
    /// No (default) = a second person checks the cash.</summary>
    public bool DayClosingAllowSelfVerify { get; set; } = false;

    /// <summary>OPD / LAB Day Closing (SQLScripts/2313): Yes (default) = a pop-up after login when earlier days' cash is not
    /// closed; No = no pop-up (the bell notification stays).</summary>
    public bool DayClosingLoginReminder { get; set; } = true;

    // ── Pharmacy (SQLScripts/2343): one pharmacy per branch - licence details (Hospital Information) and parameters (MED tab) ──
    public bool PharmacyEnabled { get; set; } = false;
    public string? PharmacyName { get; set; }
    public string? PharmacyDrugLicence20B { get; set; }
    public DateTime? PharmacyDrugLicence20BValidTo { get; set; }
    public string? PharmacyDrugLicence21B { get; set; }
    public DateTime? PharmacyDrugLicence21BValidTo { get; set; }
    public string? PharmacyGstin { get; set; }
    public string? PharmacistName { get; set; }
    public string? PharmacistRegNo { get; set; }
    public string? PharmacyNdpsLicenceNo { get; set; }
    public string? PharmacyContactNo { get; set; }
    public bool PharmacyAllowNegativeStock { get; set; } = false;
    public int PharmacyMinShelfLifeSaleDays { get; set; } = 30;
    public int PharmacyMinShelfLifeIpdDays { get; set; } = 0;
    public int PharmacyMinShelfLifeGrnDays { get; set; } = 90;
    public int PharmacyNearExpiryAlertDays { get; set; } = 90;
    public int PharmacySaleReturnDays { get; set; } = 7;
    public bool PharmacyLooseReturnAllowed { get; set; } = false;
    [Microsoft.EntityFrameworkCore.Precision(5, 2)]
    public decimal PharmacyMaxManualDiscountPercent { get; set; } = 10m;
    public bool PharmacyIpdGstExempt { get; set; } = true;
    public bool PharmacyBlockDischargeOnPendingIndent { get; set; } = true;
    public string PharmacyTtoBillingMode { get; set; } = "IPD";

    // ── IPD (SQLScripts/2422) ──
    public string IpdNumberPrefix { get; set; } = "IP";
    public bool IpdNumberResetYearly { get; set; } = true;
    public string IpdBedChargeMode { get; set; } = "CALENDAR";
    public int IpdDischargeGraceHour { get; set; } = 12;
    public int IpdHourlyGraceHours { get; set; } = 2;
    public int? IpdDefaultTariffCategoryId { get; set; }
    [Microsoft.EntityFrameworkCore.Precision(18, 2)]
    public decimal IpdRoomGstThreshold { get; set; } = 5000m;
    public int IpdMinAdvanceDays { get; set; } = 0;
    public int IpdDepositAlertPercent { get; set; } = 80;
    public int IpdEstimateValidityDays { get; set; } = 7;
    public int IpdDefaultDischargeHour { get; set; } = 11;
    public bool IpdBlockWardGenderMismatch { get; set; } = true;
    public bool IpdConsentRequired { get; set; } = false;
    public string IpdReleaseBedTo { get; set; } = "CLEANING";
    public int IpdReservationHoldHours { get; set; } = 24;
    /// <summary>SQLScripts/2643: Yes = bed days after the final bill's up-to time stop the gate pass; No = the gate pass goes on the final bill, those days are not charged.</summary>
    public bool IpdGatePassStaleBillCheck { get; set; } = true;
    /// <summary>SQLScripts/2693: TPA / insurance clocks and checks (Insurance Desk); the TPA master's own hours / days win.</summary>
    public int TpaIntimationHours { get; set; } = 24;
    public int TpaPreAuthSlaMinutes { get; set; } = 60;
    public int TpaFinalSlaMinutes { get; set; } = 180;
    public int TpaClaimSubmitDays { get; set; } = 15;
    public int TpaQueryReplyDays { get; set; } = 7;
    public int TpaWarnPercent { get; set; } = 80;
    public bool TpaPreAuthChecks { get; set; } = true;
    public bool TpaRedFlagCheck { get; set; } = true;
    /// <summary>SQLScripts/2697: optional TPA parts, off by default.</summary>
    public bool TpaNonPayableCheck { get; set; }
    public bool TpaRoomProportionate { get; set; }
    public bool TpaApprovalHeads { get; set; }
    public bool TpaImplants { get; set; }
    public bool TpaDoctorQuery { get; set; }
    public bool TpaSentLog { get; set; }
    public bool TpaPrints { get; set; }
    public bool TpaRemittanceUpload { get; set; }
    /// <summary>SQLScripts/2698: more optional TPA parts, off by default.</summary>
    public bool TpaMouLedger { get; set; }
    public bool TpaSecondaryPayer { get; set; }
    public bool TpaDoctorFeeAdjust { get; set; }
    public bool TpaClaimReopen { get; set; }
    public bool TpaPatientWhatsApp { get; set; }
    public bool TpaStatusChip { get; set; }
    public bool TpaClaimPdf { get; set; }
    public bool TpaDayCareCycles { get; set; }
    public bool PharmacyRoundOffBill { get; set; } = true;
    public string PharmacyBillPrintFormat { get; set; } = "A4";
    public bool PharmacyBillNotificationRequired { get; set; } = false;
    /// <summary>SQLScripts/2346: Yes = approving a purchase order posts the stock (no separate GRN); No (default) = stock comes in on the GRN.</summary>
    public bool PharmacyGrnNotRequired { get; set; } = false;
    // Pharmacy round 2 (SQLScripts/2402)
    public bool PharmacyAutoReorderEnabled { get; set; } = false;
    /// <summary>SQLScripts/2538: raise purchase indents by the Auto Indent Rules right after stock goes out.</summary>
    public bool PharmacyAutoIndentEnabled { get; set; } = false;
    public int PharmacyReorderSalesDays { get; set; } = 30;
    public int PharmacyReorderSafetyDays { get; set; } = 3;
    public int PharmacyReorderCoverDays { get; set; } = 15;
    public bool PharmacySchemeAutoApply { get; set; } = true;
    public bool PharmacyGs1ScanEnabled { get; set; } = true;
    public bool PharmacyCountBlind { get; set; } = true;
    public decimal PharmacyCountRecountPercent { get; set; } = 5m;
    public int PharmacyCycleCountDays { get; set; } = 30;
    public decimal PharmacyAbcAPercent { get; set; } = 70m;
    public decimal PharmacyAbcBPercent { get; set; } = 90m;
    public int PharmacySlowMovingDays { get; set; } = 60;
    public int PharmacyDeadStockDays { get; set; } = 180;
    public bool PharmacySplitPaymentEnabled { get; set; } = true;
    public bool PharmacySubstituteSuggest { get; set; } = true;
    public bool PharmacyRxLinkEnabled { get; set; } = true;
    public bool PharmacyClinicalChecksEnabled { get; set; } = true;
    public bool PharmacyMajorInteractionBlock { get; set; } = false;
    public bool PharmacyRefillReminderEnabled { get; set; } = false;
    public int PharmacyRefillReminderDaysBefore { get; set; } = 2;
    public bool PharmacyLoyaltyEnabled { get; set; } = false;
    public decimal PharmacyLoyaltyEarnPer100 { get; set; } = 1m;
    public decimal PharmacyLoyaltyPointValue { get; set; } = 1m;
    public int PharmacyLoyaltyMinRedeem { get; set; } = 100;
    public decimal PharmacyLoyaltyMaxRedeemPercent { get; set; } = 20m;
    public int PharmacyLoyaltyExpiryDays { get; set; } = 365;
    public string PharmacyLoyaltyType { get; set; } = "POINTS";          // SQLScripts/2407: POINTS | DISCOUNT
    public decimal PharmacyLoyaltyDiscountPercent { get; set; } = 5m;
    // loyalty wallet (SQLScripts/2409)
    public decimal PharmacyLoyaltyEarnPercent { get; set; } = 1m;
    public string PharmacyLoyaltyEarnBasis { get; set; } = "NET";
    public decimal PharmacyLoyaltyMinBillToEarn { get; set; } = 0m;
    public decimal PharmacyLoyaltyMaxEarnPerBill { get; set; } = 0m;
    public bool PharmacyLoyaltyEarnOnRedeemBill { get; set; } = true;
    public int PharmacyLoyaltyLockInDays { get; set; } = 0;
    public decimal PharmacyLoyaltyMinBillToRedeem { get; set; } = 0m;
    public bool PharmacyLoyaltyRedeemOtp { get; set; } = false;
    public bool PharmacyLoyaltyWalkinByMobile { get; set; } = false;
    public bool PharmacyLoyaltyNotifyWhatsApp { get; set; } = true;
    public int PharmacyLoyaltyExpiryReminderDays { get; set; } = 7;

    /// <summary>SQLScripts/2320: wrong passwords allowed before the account is locked for 10 minutes; 0 (default) = no lock.</summary>
    public int LoginRetryCount { get; set; }

    /// <summary>SQLScripts/2383: wrong passwords after which the user gets a WhatsApp security alert; 0 (default) = no alert.</summary>
    public int LoginAlertCount { get; set; }

    /// <summary>SQLScripts/2533: the branch's WBHS (West Bengal Health Scheme) empanelment code; null = not set.</summary>
    public string? WbhsEmpanelmentCode { get; set; }

    /// <summary>SQLScripts/2554: the branch's PC-PNDT registration no., printed on FORM F; null = use RegistrationNumber.</summary>
    public string? PndtRegistrationNo { get; set; }

    public bool LabEmailNotificationRequired { get; set; } = true;
    public bool IsSampleCollectionMandatory { get; set; } = true;
    public bool BarcodeGenerateAtBilling { get; set; } = false;
    /// <summary>SQLScripts/2536: B2B sample barcodes in a separate sequence (setting only for now).</summary>
    public bool B2BBarcodeSeparateSequence { get; set; } = false;
    /// <summary>LAB billing AI features (AI prescription assist, Smart ID Scan) for this branch (SQLScripts/2286). Off = billing as before.</summary>
    public bool EnableAiBillingFeatures { get; set; } = false;
    /// <summary>The AI Help Assistant (Ask AI on the Home dashboard and in the Help Center) for this branch (SQLScripts/2302).</summary>
    public bool EnableAskAiFeatures { get; set; } = false;
    /// <summary>The Doctor AI assistant in the OPD consultation popup for this branch (SQLScripts/2714, DOCTOR_AI_VOICE_PLAN.md).
    /// Voice dictation does not depend on it (per template field).</summary>
    public bool EnableDoctorAiAssistant { get; set; } = false;
    /// <summary>The engine behind the Doctor AI assistant and voice dictation of this branch (SQLScripts/2721): FULL = the AI
    /// server (Whisper + language model), LITE = ML.NET and a small speech model inside EMR.Api, for small servers.</summary>
    [MaxLength(10)]
    public string DoctorAiEngine { get; set; } = "FULL";
    /// <summary>When true a B2C Lab bill gets its Token No even while a payment is still due (default: only when fully paid).</summary>
    public bool TokenGenerateOnDuePayment { get; set; } = false;
    /// <summary>SQLScripts/2382: Yes (default) = bill changes from the phlebotomist app wait on LAB > Bill Change Approval; No = test changes apply at once, discounts still wait. One setting for all branches of the company.</summary>
    public bool BillChangeApprovalRequired { get; set; } = true;
    /// <summary>Email the finished LAB report to the patient (default No).</summary>
    public bool LabReportEmailNotificationRequired { get; set; } = false;
    /// <summary>A pathologist must approve LAB reports (default No).</summary>
    public bool PathologistApprovalRequired { get; set; } = false;
    /// <summary>Show a "Print" action against each report row in LAB listing screens (default No).</summary>
    public bool ShowLabReportPrintOnList { get; set; } = false;
    /// <summary>Critical / Panic results need a "who was informed" record before final approval (default No = approval as before). SQLScripts/2202.</summary>
    public bool CriticalValueCommunicationRequired { get; set; } = false;
    /// <summary>Critical / Panic result: target minutes from result entry to informing the doctor / patient (empty = 30). SQLScripts/2202.</summary>
    public int? CriticalValueInformMinutes { get; set; }
    /// <summary>B2C LAB bill prints the hospital letterhead (default Yes; No = blank space for pre-printed letterhead). SQLScripts/2206.</summary>
    public bool LabB2CBillPrintHeaderRequired { get; set; } = true;
    /// <summary>LAB bill print page (SQLScripts/2292): "A4" (portrait, as before) "A5L" (A5 landscape - half an A4 sheet) or "A4H" (A4 portrait, top half of each sheet, header repeated; 2581).</summary>
    public string LabBillPrintPageSize { get; set; } = "A4";
    /// <summary>Printed B2C LAB report carries the hospital letterhead (default Yes; No = blank space for pre-printed letterhead). SQLScripts/2206.</summary>
    public bool LabB2CReportPrintHeaderRequired { get; set; } = true;
    /// <summary>Printed LAB report (Lab / Microbiology report PDF) ends with the "Conditions of Reporting" page (default No). SQLScripts/2615.</summary>
    public bool LabReportConditionsPrintRequired { get; set; } = false;
    /// <summary>How Doctor IP commission is computed: Manual (screen), Automatic (scheduled job) or Both.</summary>
    [System.ComponentModel.DataAnnotations.MaxLength(10)]
    public string DoctorIpComputeMode { get; set; } = "Manual";

    // Membership card (script 2224): card number prefix and how the soft copy reaches the patient
    public string MembershipCardNoPrefix { get; set; } = "MC";
    public bool MembershipCardWhatsAppRequired { get; set; } = true;
    public bool MembershipCardEmailRequired { get; set; } = true;
    public bool MembershipCardAutoSendOnIssue { get; set; } = true;
    /// <summary>A card can be renewed from this many days before it expires (script 2225).</summary>
    public int MembershipRenewalWindowDays { get; set; } = 30;

    // What lab billing will follow for a member's bill (script 2227)
    /// <summary>No: a bill takes the membership discount OR a manual discount. Yes: a manual discount may be added on top.</summary>
    public bool MembershipDiscountWithManualDiscount { get; set; } = false;
    public bool MembershipRedeemOtpRequired { get; set; } = true;
    public TimeSpan MembershipPointsExpiryTime { get; set; } = new(1, 0, 0);

    // Renewal reminder e-mails, sent by MembershipRenewalReminderBackgroundService (script 2226)
    public bool MembershipRenewalReminderEnabled { get; set; } = true;
    /// <summary>Days before expiry, comma separated (0 = on the last day).</summary>
    public string MembershipRenewalReminderDays { get; set; } = "30,15,1";
    public TimeSpan MembershipRenewalReminderTime { get; set; } = new(10, 0, 0);
    public string MembershipRenewalReminderTemplate { get; set; } = DefaultMembershipRenewalReminderMessage;
    public const string DefaultMembershipRenewalReminderMessage =
        "Dear {PatientName}, your {PlanName} membership card {CardNo} at {HospitalName} expires {DaysLeft}, on {ValidTo}. Renew it at any of our centres to keep your benefits and carry your {Points} points forward to the new card.";
    public string MembershipCardMessageTemplate { get; set; } = DefaultMembershipCardMessage;
    public const string DefaultMembershipCardMessage =
        "Dear {PatientName}, welcome to the {PlanName} membership of {HospitalName}. Your card number is {CardNo}, valid from {ValidFrom} to {ValidTo}. Your membership card is attached.";
    /// <summary>Time of day the scheduled Doctor IP commission job runs (Automatic / Both).</summary>
    public TimeSpan? DoctorIpAutoRunTime { get; set; }
    /// <summary>Doctor IP: include lab bills that are not fully paid (default No = they wait for the next cycle after payment). SQLScripts/2534.</summary>
    public bool DoctorIpIncludeUnpaidBills { get; set; } = false;
    /// <summary>Agent IP (franchise / Com Agent) commission on the rate less the bill's discount (default No = on the rate). SQLScripts/2691.</summary>
    public bool AgentIpCommissionAfterDiscount { get; set; } = false;
    /// <summary>No referral doctor (Doctor IP) commission on a B2C bill that has a franchise (LabOrder.AgentCommID); default No = both are calculated. SQLScripts/2707, 2708.</summary>
    public bool NoDoctorIpIfAgentIp { get; set; } = false;
    /// <summary>How franchise (Agent IP) commission is computed: Manual / Automatic / Both, separate from Doctor IP. SQLScripts/2691.</summary>
    [System.ComponentModel.DataAnnotations.MaxLength(10)]
    public string AgentIpComputeMode { get; set; } = "Manual";
    /// <summary>Time of day the scheduled franchise commission job runs (Automatic / Both).</summary>
    public TimeSpan? AgentIpAutoRunTime { get; set; }
    /// <summary>B2C LAB booking creates the patient's Patient Portal login and e-mails the credentials, as OPD does
    /// (default No = LAB never creates portal logins). B2B is never affected. SQLScripts/2219.</summary>
    public bool LabPatientPortalRequired { get; set; }
    /// <summary>SQLScripts/2395: the branch uses the Phlebotomist App for home collection (default No).</summary>
    public bool IsPhlebotomistAppRequired { get; set; }
    /// <summary>SQLScripts/2731: Sample Collection shows the tests each phlebotomist has collected and not handed over yet
    /// (default Yes). Works only when <see cref="IsPhlebotomistAppRequired"/> is Yes.</summary>
    public bool ShowSamplesWithPhlebotomist { get; set; } = true;
    /// <summary>SQLScripts/2464: a B2C bill with a balance due may still print its lab report (default No = blocked).</summary>
    public bool AllowPrintLabReportInDue { get; set; }
    /// <summary>SQLScripts/2513: Is Lab Serial No Req (default No).</summary>
    public bool IsLabSerialNoReq { get; set; }
    /// <summary>SQLScripts/2635: Report Dispatch's report Print button opens the custom print picker (tests / same page);
    /// No = it prints the whole report straight away (default Yes).</summary>
    public bool LabReportCustomPrint { get; set; } = true;
    /// <summary>SQLScripts/2678: Doctor Master needs Email ID and Phone Number (default Yes); No = both optional.</summary>
    public bool DoctorEmailPhoneMandatory { get; set; } = true;

    public bool IsActive { get; set; } = true;

    public DateTime CreatedDate { get; set; } = DateTime.Now;
    public int? CreatedBy { get; set; }
    public DateTime? LastModifiedDate { get; set; }
    public int? LastModifiedBy { get; set; }

    public BranchMaster? Branch { get; set; }
}
