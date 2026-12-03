namespace EMR.Common;

/// <summary>
/// Utility > Print Templates, Bill templates: the bill's Patient Information section (the grid under the bill title),
/// designed with the template - which details show, in which order, with which label, how many label / value pairs a
/// row. Null on a template (<see cref="PrintLayout.PatientInfo"/>) = the bills' own grid as before. The LAB bill
/// (LabOrderBooking/PrintBill) and the OPD bill (OPD/PrintBill) print the details they have; a detail a bill does not
/// have (an OPD bill has no "Referred By") is left out. Drawn by Views/Shared/_PrintPatientInfo.cshtml.
/// </summary>
public class PrintPatientInfo
{
    /// <summary>The template kind the section belongs to: null / BILL = the bills' details, RX = the Dr. Prescription
    /// pad's (<see cref="PrintPatientFields.Rx"/>).</summary>
    public string? Doc { get; set; }
    /// <summary>Every detail with its own settings (label, bold, leave out when empty) and whether it is printed. Without
    /// <see cref="Rows"/> the printed ones go row by row in this order.</summary>
    public List<PrintInfoItem> Items { get; set; } = [];
    /// <summary>The grid as designed on the page: each row <see cref="PairsPerRow"/> places wide, a place holding a detail
    /// (or nothing - a gap) and as many places wide as its Span. Null = the printed <see cref="Items"/> in order.</summary>
    public List<PrintInfoRow>? Rows { get; set; }
    /// <summary>Auto adjust: a detail a bill does not have (an OPD bill has no Referred By) or leaves out when empty - the
    /// details after it flow up in reading order to fill its place, onto the row before too. A row ended early with empty
    /// places, an empty place between details and each detail's width are kept. Off = its place stays empty.</summary>
    public bool CloseGaps { get; set; } = true;
    /// <summary>Label / value pairs a row: 0 = as the page size suits (A4: 2, A5 / A4 half page: 3), else 1 - 4.</summary>
    public int PairsPerRow { get; set; }
    /// <summary>A heading row over the grid (e.g. "Patient Information"); empty = none.</summary>
    public string? Title { get; set; }
    /// <summary>Text size in pt; 0 = the bill's own (A4 7.9 pt, half sheet 7.1 pt).</summary>
    public decimal Size { get; set; }

    /// <summary>Every known detail, the bills' current ones shown - the starting point of a template's section.</summary>
    public static PrintPatientInfo Default(string? doc = null) => new()
    {
        Doc = doc == "RX" ? "RX" : null,
        Items = PrintPatientFields.For(doc).Select(f => new PrintInfoItem { Key = f.Key, Show = f.ShownByDefault, Bold = f.Bold, HideWhenEmpty = f.HideWhenEmpty }).ToList()
    };

    /// <summary>Unknown details dropped, a duplicate kept once, details added to the catalogue later appended (hidden).</summary>
    public static PrintPatientInfo? Normalize(PrintPatientInfo? p)
    {
        if (p is null) return null;
        // the kind: given, else from the details it holds (an RX section holds the rx* details)
        p.Doc = p.Doc == "RX" || (p.Doc is null && (p.Items ?? []).Any(i => i?.Key?.StartsWith("rx", StringComparison.OrdinalIgnoreCase) == true)) ? "RX" : null;
        var catalogue = PrintPatientFields.For(p.Doc);
        bool Known(string? k) => catalogue.Any(f => string.Equals(f.Key, k, StringComparison.OrdinalIgnoreCase));
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        p.Items = (p.Items ?? []).Where(i => i is not null && Known(i.Key) && seen.Add(i.Key!)).ToList();
        foreach (var f in catalogue.Where(f => !seen.Contains(f.Key)))
            p.Items.Add(new PrintInfoItem { Key = f.Key, Show = false, Bold = f.Bold, HideWhenEmpty = f.HideWhenEmpty });
        foreach (var i in p.Items)
            i.Label = string.IsNullOrWhiteSpace(i.Label) ? null : i.Label.Trim()[..Math.Min(i.Label.Trim().Length, 60)];
        p.PairsPerRow = Math.Clamp(p.PairsPerRow, 0, 4);
        if (p.Rows is not null)
        {
            // the grid: known details once each, every row exactly PairsPerRow places wide; an item is printed when it is placed
            if (p.PairsPerRow == 0) p.PairsPerRow = Math.Clamp(p.Rows.Select(r => (r?.Cells ?? []).Sum(c => Math.Max(1, c?.Span ?? 1))).DefaultIfEmpty(3).Max(), 1, 4);
            var placed = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var rows = new List<PrintInfoRow>();
            foreach (var r in p.Rows.Where(r => r is not null))
            {
                var cells = new List<PrintInfoCell>();
                var used = 0;
                foreach (var c in (r.Cells ?? []).Where(c => c is not null))
                {
                    if (used >= p.PairsPerRow) break;
                    var key = Known(c.Key) ? PrintPatientFields.Find(c.Key)?.Key : null;
                    if (key is not null && !placed.Add(key)) key = null;   // a detail is placed once
                    var span = Math.Clamp(c.Span, 1, p.PairsPerRow - used);
                    cells.Add(new PrintInfoCell { Key = key, Span = span });
                    used += span;
                }
                while (used < p.PairsPerRow) { cells.Add(new PrintInfoCell()); used++; }
                rows.Add(new PrintInfoRow { Cells = cells });
            }
            p.Rows = rows;
            foreach (var i in p.Items) i.Show = placed.Contains(i.Key!);
        }
        p.Size = p.Size <= 0 ? 0 : Math.Clamp(p.Size, 6, 11);
        p.Title = string.IsNullOrWhiteSpace(p.Title) ? null : p.Title.Trim()[..Math.Min(p.Title.Trim().Length, 80)];
        return p;
    }
}

public class PrintInfoRow
{
    public List<PrintInfoCell> Cells { get; set; } = [];
}

/// <summary>A place of the grid: a detail (Key) or a gap (Key null), Span places wide (a place = a label and its value).</summary>
public class PrintInfoCell
{
    public string? Key { get; set; }
    public int Span { get; set; } = 1;
}

public class PrintInfoItem
{
    /// <summary>One of <see cref="PrintPatientFields.All"/>.</summary>
    public string? Key { get; set; }
    /// <summary>Own label; null = the catalogue's.</summary>
    public string? Label { get; set; }
    public bool Show { get; set; } = true;
    /// <summary>The value in bold.</summary>
    public bool Bold { get; set; }
    /// <summary>Left out when the bill has no value for it (else printed as "—").</summary>
    public bool HideWhenEmpty { get; set; }
}

/// <summary>A detail of the Patient Information section.</summary>
/// <param name="Docs">LAB, OPD or both - the bills that have it (the designer says so).</param>
/// <param name="Red">Printed in red, as the booking / appointment time is on the bills.</param>
public record PrintPatientField(string Key, string Label, string Docs, bool ShownByDefault, bool Bold, bool HideWhenEmpty, bool Red, string Sample);

public static class PrintPatientFields
{
    /// <summary>In the bills' current order (the A4 LAB bill: left column, right column, row by row).</summary>
    public static readonly IReadOnlyList<PrintPatientField> All =
    [
        new("patientName",    "Name",                "LAB OPD", true,  true,  false, false, "Mr. Sample Patient"),
        new("mobile",         "Mobile No",           "LAB OPD", true,  false, false, false, "9800000000"),
        new("billNo",         "Bill No",             "LAB OPD", true,  true,  false, false, "LAB/HO2627000296"),
        new("doctor",         "Consulting Doctor",   "OPD",     true,  true,  false, false, "Dr. Sample Doctor"),
        new("email",          "Email ID",            "LAB",     true,  false, false, false, "patient@example.com"),
        new("receiptNo",      "Receipt No",          "LAB OPD", true,  false, false, false, "HO262700000046"),
        new("appointment",    "Appointment",         "OPD",     true,  false, false, true,  "01-Dec-2026 10:00 AM"),
        new("address",        "Address",             "LAB",     true,  false, false, false, "12, Sample Road, Kolkata"),
        new("ageGender",      "Age / Gender",        "LAB OPD", true,  false, false, false, "35 Year 02 Month / Male"),
        new("tokenNo",        "Token No",            "LAB OPD", true,  true,  false, false, "LAB-HO-0001"),
        new("billedBy",       "Billed By",           "LAB OPD", true,  false, false, false, "Head Office"),
        new("patientId",      "Patient ID",          "LAB OPD", true,  false, false, false, "PHO2627000003"),
        new("beneficiaryId",  "Beneficiary ID",      "LAB",     true,  true,  true,  false, "WBHS123456 (WBHS)"),
        new("billDate",       "Bill Date",           "LAB OPD", true,  false, false, false, "01-Dec-2026 11:12 AM"),
        new("createdBy",      "Created By",          "LAB OPD", true,  false, false, false, "Front Desk"),
        new("bookingDate",    "Booking Date & Time", "LAB",     true,  false, false, true,  "01-Dec-2026 11:12 AM"),
        new("collectionType", "Collection Type",     "LAB",     true,  false, false, false, "Lab"),
        new("referredBy",     "Referred By",         "LAB",     true,  true,  false, false, "Dr. Sample Doctor"),
        new("phlebotomist",   "Phlebotomist",        "LAB",     true,  false, true,  false, "Sample Collector"),
        new("bookingCentre",  "Booking Centre",      "LAB",     true,  false, false, false, "Head Office"),
        new("partnerName",    "Partner Name",        "LAB",     true,  true,  true,  false, "Sample Partner Lab (P001)"),
    ];

    /// <summary>Dr. Prescription pad (template kind RX): the visit's details, as the pad prints them (OPD/PrintPrescriptionPad).
    /// Keys start with "rx" so a section is never mixed with the bills' details. rxBarcode prints the visit no as a barcode.</summary>
    public static readonly IReadOnlyList<PrintPatientField> Rx =
    [
        new("rxRegId",        "Registration ID", "RX", true,  false, false, false, "PKOL2627000001"),
        new("rxVisitId",      "Visit ID",        "RX", true,  false, false, false, "OPD/HO2627000134"),
        new("rxVisitDate",    "Visit Date",      "RX", true,  false, false, false, "03-Dec-2026 11:00 AM"),
        new("rxName",         "Patient Name",    "RX", true,  true,  false, false, "MR. SAMPLE PATIENT"),
        new("rxAge",          "Age",             "RX", true,  false, false, false, "35 Y"),
        new("rxSex",          "Sex",             "RX", true,  false, false, false, "Male"),
        new("rxAddress",      "Address",         "RX", true,  false, false, false, "12, Sample Road, Kolkata"),
        new("rxToken",        "Token No.",       "RX", true,  false, false, false, "HO-0005"),
        new("rxPhone",        "Phone No.",       "RX", true,  false, false, false, "9800000000"),
        new("rxConsultant",   "Consultant",      "RX", true,  true,  false, false, "DR. SAMPLE DOCTOR"),
        new("rxConsultantNo", "Consultant No.",  "RX", true,  false, true,  false, "WBMC 12345"),
        new("rxDepartment",   "Department",      "RX", true,  false, false, false, "General Medicine"),
        new("rxBarcode",      "Barcode",         "RX", true,  false, true,  false, "OPD/HO2627000134"),
        new("rxBillNo",       "Bill No",         "RX", false, false, true,  false, "OPD/HO2627000134"),
    ];

    /// <summary>The details of a template kind: RX = the prescription pad's, anything else = the bills'.</summary>
    public static IReadOnlyList<PrintPatientField> For(string? doc) => doc == "RX" ? Rx : All;

    public static PrintPatientField? Find(string? key) =>
        All.FirstOrDefault(f => string.Equals(f.Key, key, StringComparison.OrdinalIgnoreCase))
        ?? Rx.FirstOrDefault(f => string.Equals(f.Key, key, StringComparison.OrdinalIgnoreCase));
}

/// <summary>Model of Views/Shared/_PrintPatientInfo.cshtml.</summary>
public class PrintPatientInfoView
{
    public PrintPatientInfo Info { get; set; } = PrintPatientInfo.Default();
    /// <summary>The bill's details by key (<see cref="PrintPatientFields"/>); a key the bill does not have is absent.</summary>
    public Dictionary<string, string?> Values { get; set; } = new(StringComparer.OrdinalIgnoreCase);
    /// <summary>Pairs a row when the section says 0 (as the page size suits).</summary>
    public int AutoPairs { get; set; } = 2;
    /// <summary>Designer canvas: the section is selectable (path "p"), and every shown detail is drawn.</summary>
    public bool DesignMode { get; set; }
    public bool Selected { get; set; }
    /// <summary>Designer: the template has no section of its own yet (the bills print their own grid).</summary>
    public bool NotCustomised { get; set; }
    /// <summary>Designer: the selected place ("p.r1.c2") or the section ("p").</summary>
    public string? SelectedPath { get; set; }

    /// <summary>The grid to print: the designed rows, or the printed items row by row (<paramref name="pairs"/> a row).</summary>
    public static List<PrintInfoRow> GridOf(PrintPatientInfo info, int pairs)
    {
        if (info.Rows is { Count: > 0 }) return info.Rows;
        var shown = info.Items.Where(i => i.Show && PrintPatientFields.Find(i.Key) is not null).ToList();
        var rows = new List<PrintInfoRow>();
        for (var i = 0; i < shown.Count; i += pairs)
        {
            var cells = shown.Skip(i).Take(pairs).Select(x => new PrintInfoCell { Key = x.Key }).ToList();
            while (cells.Count < pairs) cells.Add(new PrintInfoCell());
            rows.Add(new PrintInfoRow { Cells = cells });
        }
        return rows;
    }
}
