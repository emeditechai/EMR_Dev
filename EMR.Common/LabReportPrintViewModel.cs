namespace EMR.Common;

/// <summary>Everything the printable Lab Report page needs (letterhead, patient/specimen/client boxes, results and signatories).</summary>
public class LabReportPrintViewModel
{
    // ── Letterhead ────────────────────────────────────────────────────────────
    public string HospitalName { get; set; } = "eMeditech Hospital";
    public string? HospitalType { get; set; }
    public string? HospitalLogoPath { get; set; }
    public string? HospitalAddress { get; set; }
    public string? HospitalPhone { get; set; }
    public string? HospitalEmail { get; set; }
    public string? HospitalWebsite { get; set; }
    public string? RegistrationNumber { get; set; }
    public string? NabhLine { get; set; }
    /// <summary>False = no letterhead header / footer, for pre-printed letterhead paper (in-app B2C report print,
    /// Hospital Settings > LAB > Required B2C Lab Report Print Header, SQLScripts/2206). Emailed / WhatsApp copies set it back to true.</summary>
    public bool ShowLetterhead { get; set; } = true;
    /// <summary>Franchise B2B bill: the franchise's Report Header Required (Franchise Master, script 2217); No = the
    /// report prints and is e-mailed without header / footer. Null for B2C and company B2B bills.</summary>
    public bool? FranchiseHeaderRequired { get; set; }
    public bool IsB2B { get; set; }

    // ── Utility > Print Templates (SQLScripts/2324) ───────────────────────────
    /// <summary>The branch whose Hospital Settings fill the letterhead (and whose Lab Report template applies).</summary>
    public int BranchId { get; set; }
    /// <summary>The branch's Lab Report template; null = the Classic letterhead and footer.</summary>
    public PrintLayout? PrintTemplate { get; set; }
    public Dictionary<string, string?> PrintValues { get; set; } = new(StringComparer.OrdinalIgnoreCase);
    /// <summary>The template's uploaded images, read from disk before the PDF is drawn (path -> bytes).</summary>
    public Dictionary<string, byte[]> PrintImages { get; set; } = new(StringComparer.OrdinalIgnoreCase);

    // ── Patient ───────────────────────────────────────────────────────────────
    public string PatientName { get; set; } = string.Empty;
    public string AgeGender { get; set; } = string.Empty;
    public string? PatientPhone { get; set; }
    public string? PatientCode { get; set; }
    public string? PatientAddress { get; set; }

    // ── Specimen ──────────────────────────────────────────────────────────────
    public int LabOrderId { get; set; }
    public string? BillNo { get; set; }
    public string? TokenNo { get; set; }
    public string? Barcodes { get; set; }
    /// <summary>When the bill was made (as on the LAB bill).</summary>
    public DateTime? BillDate { get; set; }
    public DateTime? Collected { get; set; }
    /// <summary>When the lab received the sample (<see cref="ReceivedAt"/>).</summary>
    public DateTime? Received { get; set; }
    public DateTime? Reported { get; set; }
    /// <summary>SQLScripts/2514: the Lab Serial No typed on the report entry page (printed before Report Status when set).</summary>
    public string? LabSerialNo { get; set; }

    // ── Client / Doctor ───────────────────────────────────────────────────────
    /// <summary>"Branch" (B2C billing), "Franchise" or "Company" (B2B) - drives the Client box labels.</summary>
    public string ClientLabel { get; set; } = "Branch";
    public string ClientBoxTitle => $"{ClientLabel} / Doctor Information";

    /// <summary>The Bill Date of every lab report: the bill's creation time; the order date (the booking time of an advance
    /// booking) only for an old row without one.</summary>
    public static DateTime? BillDateOf(DateTime? created, DateTime? ordered) =>
        created > DateTime.MinValue ? created : ordered > DateTime.MinValue ? ordered : null;

    /// <summary>The Received date of every lab report: as recorded (Sample Transfer > Receive); a sample tested where it was
    /// collected is never received, so 5 minutes after its collection - but never
    /// later than the Reported date (a report approved within those 5 minutes). A recorded time prints as it is.</summary>
    public static DateTime? ReceivedAt(DateTime? received, DateTime? collected, DateTime? reported)
    {
        if (received.HasValue || collected is null) return received;
        var assumed = collected.Value.AddMinutes(5);
        return reported < assumed ? reported : assumed;
    }

    /// <summary>
    /// Utility > Print Templates, Lab Report: the values of the designed Patient Information section
    /// (<see cref="PrintPatientFields.Report"/>) - the same figures the Patient / Specimen / Centre boxes print.
    /// </summary>
    public Dictionary<string, string?> PatientInfoValues()
    {
        static string? D(DateTime? d) => d?.ToString("dd/MMM/yyyy HH:mm");
        return new(StringComparer.OrdinalIgnoreCase)
        {
            ["rpName"] = PatientName, ["rpAgeGender"] = AgeGender, ["rpMobile"] = PatientPhone, ["rpPatientId"] = PatientCode, ["rpAddress"] = PatientAddress,
            ["rpBillNo"] = BillNo, ["rpBillDate"] = D(BillDate), ["rpCollected"] = D(Collected), ["rpReceived"] = D(Received), ["rpReported"] = D(Reported),
            ["rpLabSerial"] = string.IsNullOrWhiteSpace(LabSerialNo) ? null : LabSerialNo.Trim(), ["rpStatus"] = ReportStatusText,
            ["rpCentreCode"] = ClientCode, ["rpCentreName"] = ClientName, ["rpCentreAddress"] = ClientAddress, ["rpCentrePhone"] = ClientPhone,
            ["rpRefDoctor"] = RefDoctor, ["rpToken"] = TokenNo, ["rpBarcodes"] = Barcodes
        };
    }

    /// <summary>The centre labels as the report's own box names them ("Branch Code", "Partner Name" ...).</summary>
    public Dictionary<string, string> PatientInfoLabels() => new(StringComparer.OrdinalIgnoreCase)
    {
        ["rpCentreCode"] = $"{ClientLabel} Code", ["rpCentreName"] = $"{ClientLabel} Name", ["rpCentreAddress"] = $"{ClientLabel} Add.", ["rpCentrePhone"] = $"{ClientLabel} No."
    };

    /// <summary>The report status in green when final, amber while pending (as the status box prints it).</summary>
    public Dictionary<string, string> PatientInfoColors() => new(StringComparer.OrdinalIgnoreCase) { ["rpStatus"] = IsFinal ? "#166534" : "#b45309" };
    public string? ClientCode { get; set; }
    public string? ClientName { get; set; }
    public string? ClientAddress { get; set; }
    public string? ClientPhone { get; set; }
    public string RefDoctor { get; set; } = "Self";

    // ── Report state ──────────────────────────────────────────────────────────
    /// <summary>True when every active test of the order is approved (=> "Final Report").</summary>
    public bool IsFinal { get; set; }
    /// <summary>True when any test on the printout is validated but not yet approved (=> "NOT APPROVED" watermark).</summary>
    public bool ShowNotApprovedWatermark { get; set; }
    /// <summary>
    /// Final once every test printed here is approved. "(Partial)" is added while other tests of the same bill are
    /// still to be reported, so a final report never implies the whole bill is complete.
    /// </summary>
    public string ReportStatusText => IsFinal
        ? (ExcludedTestCount > 0 ? "Final Report (Partial)" : "Final Report")
        : "Provisional Report";
    public bool HasCritical { get; set; }
    public int IncludedTestCount { get; set; }
    /// <summary>Active tests that are not on this printout yet (pending / submitted / re-collect / rejected).</summary>
    public int ExcludedTestCount { get; set; }

    public List<LabReportSection> Sections { get; set; } = new();

    /// <summary>
    /// False (default) = every Department / Test Category starts on a new page. True = the sections follow one another on
    /// the same page (LAB > Lab Report Dispatch > Numeric Report Print > the tests ticked to print together).
    /// </summary>
    public bool SamePage { get; set; }

    /// <summary>
    /// SQLScripts/2690, Numeric Report Print > NABL Group Print: only the NABL accredited tests are printed, with
    /// <see cref="NablLogo"/> beside the signatures; the Department / Category sections follow one another on the same page.
    /// </summary>
    public bool NablGroupPrint { get; set; }
    /// <summary>Hospital Settings > NABL Logo 1 (SQLScripts/2684) and its image, read before the PDF is drawn.</summary>
    public string? NablLogoPath { get; set; }
    public byte[]? NablLogo { get; set; }
    /// <summary>Width / height of <see cref="NablLogo"/> (0 = unknown) - its column beside the signatures is as wide as the logo.</summary>
    public double NablLogoAspect { get; set; }

    /// <summary>Hospital Settings > LAB > Print Conditions of Reporting (SQLScripts/2615): the "Conditions of Reporting" page
    /// at the end of the report. Default No (not printed).</summary>
    public bool ShowConditions { get; set; }

    /// <summary>
    /// Conditions of Reporting from the master (company / branch wise).
    /// null = never configured, so the PDF uses its built-in text; empty = configured but all inactive, so the page is omitted.
    /// </summary>
    public List<string>? Conditions { get; set; }

    // ── Sign-off / footer ─────────────────────────────────────────────────────
    public List<LabReportSignatory> ValidatedBy { get; set; } = new();
    public List<LabReportSignatory> ApprovedBy { get; set; } = new();
    /// <summary>
    /// The Pathologist Approval Flow levels already signed, in level order. Each one prints its own signature
    /// block (image, name, designation, registration number) at the foot of the report.
    /// </summary>
    public List<LabReportLevelSignatory> LevelSignatories { get; set; } = new();
    public string? ProcessingLabName { get; set; }
    public string? ProcessingLabAddress { get; set; }
    /// <summary>1 = original, 2+ = reprint of the same bill (prints a DUPLICATE marker).</summary>
    public int PrintSequence { get; set; } = 1;
    public bool IsDuplicate => PrintSequence > 1;
    public string PrintedBy { get; set; } = string.Empty;
    public DateTime PrintedOn { get; set; } = DateTime.Now;
}

/// <summary>One department + test category. Every section starts on a new printed page.</summary>
public class LabReportSection
{
    public string DepartmentName { get; set; } = string.Empty;
    public string CategoryName { get; set; } = string.Empty;
    public List<LabReportGroup> Groups { get; set; } = new();
    /// <summary>NABL Group Print (SQLScripts/2690): the section holds only NABL accredited tests.</summary>
    public bool IsNabl { get; set; }
}

/// <summary>A package heading, a profile heading, or a standalone investigation, with its result rows.</summary>
/// <summary>LAB > External Document Upload (SQLScripts/2391): a document uploaded for an approved test, merged into the
/// report right below that test - its pages as images, under the report's own header and footer.</summary>
public class LabReportExternalDoc
{
    public string TestName { get; set; } = string.Empty;
    public string FileName { get; set; } = string.Empty;
    /// <summary>One image (png / jpg bytes) per page.</summary>
    public List<byte[]> Pages { get; set; } = new();
    /// <summary>Shown instead of pages when the document cannot be drawn (e.g. Word files, or the FTP server is unreachable).</summary>
    public string? Note { get; set; }
}

public class LabReportGroup
{
    /// <summary>External documents of this group's approved tests (SQLScripts/2391), printed right after the group.</summary>
    public List<LabReportExternalDoc> ExternalDocuments { get; set; } = new();

    /// <summary>Set only on the first group of a package - printed as a package banner above it.</summary>
    public string? PackageHeading { get; set; }
    /// <summary>Profile / investigation heading. Null for tests that sit directly under a package.</summary>
    public string? Title { get; set; }
    public string? SampleType { get; set; }
    public List<LabReportRow> Rows { get; set; } = new();
    /// <summary>"Note" under the group: Range Source / Reference Guidelines of the matched ranges (SQLScripts/2726).</summary>
    public List<string> RangeNotes { get; set; } = new();
    /// <summary>"Comment" under the group: the Comment of the Reference Range Master, then remarks typed on Report Entry.</summary>
    public List<LabReportComment> Comments { get; set; } = new();
    /// <summary>About how many lines are printed under the table (0: nothing, no label is drawn).</summary>
    public int NoteLines => LabRemarks.Count + RangeNotes.Count + Comments.Sum(c => ReportRichText.Lines(c.Blocks) + (c.TestName is null ? 0 : 1));
    /// <summary>SQLScripts/2611: the test's / profile's Lab Remarks marked "Print on Report" - printed in their own block above
    /// the note and comment.</summary>
    public List<string> LabRemarks { get; set; } = new();
    /// <summary>The SampleCollection ids of the group's tests (the dispatch desk's test picker sends them back to print).</summary>
    public List<long> SampleIds { get; set; } = new();
    /// <summary>SQLScripts/2690: every test of the group is NABL accredited (each test's own Investigation Master flag).</summary>
    public bool IsNabl { get; set; }
    /// <summary>SQLScripts/2690: a profile with NABL and other tests - the same heading with its NABL tests only (NABL Group Print).</summary>
    public LabReportGroup? NablPart { get; set; }
}

public class LabReportRow
{
    /// <summary>The test (Investigation Master id) - an external document uploaded for it prints below its group (SQLScripts/2391).</summary>
    public int InvestigationId { get; set; }
    public string TestName { get; set; } = string.Empty;
    /// <summary>The analyser the test is mapped to (SQLScripts/2729), printed under the test name; empty when not mapped.</summary>
    public string PerformedOn { get; set; } = string.Empty;
    public string Result { get; set; } = string.Empty;
    /// <summary>"H", "L", "*" (critical) or a combination such as "* H"; empty when normal.</summary>
    public string FlagText { get; set; } = string.Empty;
    public bool IsAbnormal { get; set; }
    public bool IsCritical { get; set; }
    public string RefRange { get; set; } = string.Empty;
    /// <summary>The Special Remarks of the matched reference range (Reference Range Master): any range that has them prints them in "Bio. Ref. Range" instead of its low / high values.</summary>
    public string RefRemark { get; set; } = string.Empty;
    public string Unit { get; set; } = string.Empty;
    public string Method { get; set; } = string.Empty;
    /// <summary>False when the row is validated but not yet approved.</summary>
    public bool IsApproved { get; set; }
    public bool IsLongText { get; set; }
    /// <summary>A written (descriptive) report: printed full width under the test name, not in the Result column.</summary>
    public bool IsNarrative { get; set; }

    /// <summary>A comma separated remark, one part per line; the comma inside a number (4,000) is kept.</summary>
    public static string RemarkLines(string? remark) =>
        string.Join("\n", System.Text.RegularExpressions.Regex.Split(remark ?? string.Empty, @"(?<!\d),|,(?!\d)|[\r\n]+")
            .Select(x => x.Trim()).Where(x => x.Length > 0));
}

public class LabReportSignatory
{
    public string Name { get; set; } = string.Empty;
    public string? Qualification { get; set; }
    public string? RegistrationNo { get; set; }
}

/// <summary>One signed approval level of the Pathologist Approval Flow, with the signatory's signature image.</summary>
public class LabReportLevelSignatory
{
    public int LevelNo { get; set; }
    public int TotalLevels { get; set; }
    public string? LevelTitle { get; set; }
    public bool IsFinalLevel { get; set; }
    public string Name { get; set; } = string.Empty;
    public string? Qualification { get; set; }
    public string? RegistrationNo { get; set; }
    /// <summary>When the level was signed; null for a signatory configured in Hospital Settings (never signed).</summary>
    public DateTime? SignedOn { get; set; }
    /// <summary>The uploaded signature image (png/jpg); null when the pathologist has not uploaded one.</summary>
    public byte[]? SignatureImage { get; set; }
}
