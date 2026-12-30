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
    /// pad's (<see cref="PrintPatientFields.Rx"/>), REPORT = the lab report's (<see cref="PrintPatientFields.Report"/>).</summary>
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
        Doc = doc is "RX" or "REPORT" ? doc : null,
        PairsPerRow = doc == "REPORT" ? 3 : 0,
        Title = null,
        Items = PrintPatientFields.For(doc).Select(f => new PrintInfoItem { Key = f.Key, Show = f.ShownByDefault, Bold = f.Bold, HideWhenEmpty = f.HideWhenEmpty }).ToList(),
        // the lab report's three boxes side by side (patient | specimen | centre): the specimen column is one longer
        Rows = doc == "REPORT" ? ReportRows() : null
    };

    private static List<PrintInfoRow> ReportRows() => new (string? Patient, string? Specimen, string? Centre)[]
    {
        ("rpName", "rpBillNo", "rpCentreCode"), ("rpAgeGender", "rpBillDate", "rpCentreName"), ("rpMobile", "rpCollected", "rpCentreAddress"),
        ("rpPatientId", "rpReceived", "rpCentrePhone"), ("rpAddress", "rpReported", "rpRefDoctor"), (null, "rpStatus", null)
    }.Select(r => new PrintInfoRow { Cells = [new() { Key = r.Patient }, new() { Key = r.Specimen }, new() { Key = r.Centre }] }).ToList();

    /// <summary>Unknown details dropped, a duplicate kept once, details added to the catalogue later appended (hidden).</summary>
    public static PrintPatientInfo? Normalize(PrintPatientInfo? p)
    {
        if (p is null) return null;
        // the kind: given, else from the details it holds (an RX section holds the rx* details)
        p.Doc = p.Doc is "RX" or "REPORT" ? p.Doc
              : (p.Items ?? []).Any(i => i?.Key?.StartsWith("rx", StringComparison.OrdinalIgnoreCase) == true) ? "RX"
              : (p.Items ?? []).Any(i => i?.Key?.StartsWith("rp", StringComparison.OrdinalIgnoreCase) == true) ? "REPORT" : null;
        var catalogue = PrintPatientFields.For(p.Doc);
        bool Known(string? k) => catalogue.Any(f => string.Equals(f.Key, k, StringComparison.OrdinalIgnoreCase));
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        // a Lab Report template saved before the Bill Date existed gets it once, under the Bill No; saved again in the
        // designer it knows the detail, so taking it off there is kept
        var addBillDate = p.Doc == "REPORT" && !(p.Items ?? []).Any(i => string.Equals(i?.Key, "rpBillDate", StringComparison.OrdinalIgnoreCase));
        p.Items = (p.Items ?? []).Where(i => i is not null && Known(i.Key) && seen.Add(i.Key!)).ToList();
        foreach (var f in catalogue.Where(f => !seen.Contains(f.Key)))
            p.Items.Add(new PrintInfoItem { Key = f.Key, Show = false, Bold = f.Bold, HideWhenEmpty = f.HideWhenEmpty });
        foreach (var i in p.Items)
        {
            i.Label = string.IsNullOrWhiteSpace(i.Label) ? null : i.Label.Trim()[..Math.Min(i.Label.Trim().Length, 60)];
            i.DateTime = PrintPatientFields.Find(i.Key)?.IsDateTime == true && i.DateTime?.Trim().ToUpperInvariant() is "DATE" or "TIME" ? i.DateTime.Trim().ToUpperInvariant() : null;
        }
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
        if (addBillDate) AddBillDate(p);
        p.Size = p.Size <= 0 ? 0 : Math.Clamp(p.Size, 6, 11);
        p.Title = string.IsNullOrWhiteSpace(p.Title) ? null : p.Title.Trim()[..Math.Min(p.Title.Trim().Length, 80)];
        return p;
    }

    /// <summary>
    /// Bill Date right under the Bill No, in its column: the details under it (Collected, Received ...) go one place down, up
    /// to the first empty place of the column, else on a new row. It prints date / time as the Collected date does. A
    /// template that does not print the Bill No is left as it is.
    /// </summary>
    private static void AddBillDate(PrintPatientInfo p)
    {
        const string key = "rpBillDate";
        var pairs = p.PairsPerRow > 0 ? p.PairsPerRow : 3;
        var rows = PrintPatientInfoView.GridOf(p, pairs);
        int at = -1, col = 0, span = 1;
        for (var r = 0; r < rows.Count && at < 0; r++)
        {
            var c = 0;
            foreach (var cell in rows[r].Cells)
            {
                if (string.Equals(cell.Key, "rpBillNo", StringComparison.OrdinalIgnoreCase)) { at = r; col = c; span = cell.Span; break; }
                c += cell.Span;
            }
        }
        if (at < 0) return;
        PrintInfoCell? InColumn(PrintInfoRow row)
        {
            var c = 0;
            foreach (var cell in row.Cells) { if (c == col) return cell.Span == span ? cell : null; c += cell.Span; }
            return null;
        }
        string? carry = key;
        var i = at + 1;
        for (; i < rows.Count && carry is not null; i++)
        {
            if (InColumn(rows[i]) is not { } cell) break;          // the column ends here (a detail across it): a row of its own above
            (cell.Key, carry) = (carry, cell.Key);
        }
        if (carry is not null)
        {
            var cells = Enumerable.Range(0, col).Select(_ => new PrintInfoCell()).ToList();
            cells.Add(new PrintInfoCell { Key = carry, Span = span });
            cells.AddRange(Enumerable.Range(0, Math.Max(0, pairs - col - span)).Select(_ => new PrintInfoCell()));
            rows.Insert(i, new PrintInfoRow { Cells = cells });
        }
        p.PairsPerRow = pairs;
        p.Rows = rows;
        var item = p.Items.First(x => string.Equals(x.Key, key, StringComparison.OrdinalIgnoreCase));
        item.Show = true;
        item.DateTime = p.Items.FirstOrDefault(x => string.Equals(x.Key, "rpCollected", StringComparison.OrdinalIgnoreCase))?.DateTime;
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
    /// <summary>A date-time detail (<see cref="PrintPatientField.IsDateTime"/>): null = date and time (default), DATE = the
    /// date only, TIME = the time only.</summary>
    public string? DateTime { get; set; }
}

/// <summary>A detail of the Patient Information section.</summary>
/// <param name="Docs">LAB, OPD or both - the bills that have it (the designer says so).</param>
/// <param name="Red">Printed in red, as the booking / appointment time is on the bills.</param>
public record PrintPatientField(string Key, string Label, string Docs, bool ShownByDefault, bool Bold, bool HideWhenEmpty, bool Red, string Sample)
{
    /// <summary>A date and time: the template can print both (default), the date only or the time only.</summary>
    public bool IsDateTime => PrintPatientFields.DateTimeKeys.Contains(Key);
}

public static class PrintPatientFields
{
    /// <summary>The details that print a date and a time ("01-Dec-2026 11:12 AM", "01/Dec/2026 10:15").</summary>
    public static readonly HashSet<string> DateTimeKeys = new(StringComparer.OrdinalIgnoreCase)
        { "billDate", "bookingDate", "appointment", "rxVisitDate", "rpBillDate", "rpCollected", "rpReceived", "rpReported" };

    /// <summary>
    /// A date-time value as the template asks: DATE = the date part, TIME = the time part (with AM / PM), else as is.
    /// Every date-time detail prints "date time", so the date is the first word; a value without a time keeps its date.
    /// </summary>
    public static string Part(string value, string? mode)
    {
        if (mode is not ("DATE" or "TIME") || string.IsNullOrWhiteSpace(value) || value == "—") return value;
        var v = value.Trim();
        var cut = v.IndexOf(' ');
        if (cut < 0) return mode == "DATE" ? v : "—";
        return mode == "DATE" ? v[..cut] : v[(cut + 1)..].Trim();
    }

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

    /// <summary>
    /// Lab Report (template kind REPORT): what the report's Patient / Specimen / Centre boxes print, as one designed grid.
    /// The default order puts the three boxes side by side, three a row (patient | specimen | centre). Keys start with "rp".
    /// The centre labels follow the bill ("Branch Code", "Partner Code" ...) unless the template gives its own.
    /// </summary>
    public static readonly IReadOnlyList<PrintPatientField> Report =
    [
        new("rpName",          "Name",            "REPORT", true,  true,  false, false, "Mr. Sample Patient"),
        new("rpBillNo",        "Bill No",         "REPORT", true,  true,  false, false, "LAB/HO2627000296"),
        new("rpCentreCode",    "Centre Code",     "REPORT", true,  false, false, false, "HO"),
        new("rpAgeGender",     "Age/Gender",      "REPORT", true,  false, false, false, "35 Y / Male"),
        new("rpBillDate",      "Bill Date",       "REPORT", true,  false, false, false, "01/Dec/2026 10:05"),
        new("rpCollected",     "Collected",       "REPORT", true,  false, false, false, "01/Dec/2026 10:15"),
        new("rpCentreName",    "Centre Name",     "REPORT", true,  false, false, false, "Head Office"),
        new("rpMobile",        "Mobile No",       "REPORT", true,  false, false, false, "9800000000"),
        new("rpReceived",      "Received",        "REPORT", true,  false, false, false, "01/Dec/2026 11:02"),
        new("rpCentreAddress", "Centre Add.",     "REPORT", true,  false, false, false, "12, College Street, Kolkata"),
        new("rpPatientId",     "Patient ID",      "REPORT", true,  false, false, false, "PHO2627000003"),
        new("rpReported",      "Reported",        "REPORT", true,  false, false, false, "01/Dec/2026 16:40"),
        new("rpCentrePhone",   "Centre No.",      "REPORT", true,  false, false, false, "9830000000"),
        new("rpAddress",       "Address",         "REPORT", true,  false, false, false, "12, Sample Road, Kolkata"),
        new("rpStatus",        "Report Status",   "REPORT", true,  true,  false, false, "Final Report"),
        new("rpRefDoctor",     "Ref Doctor",      "REPORT", true,  true,  false, false, "Dr. Sample Doctor"),
        new("rpLabSerial",     "Lab Serial No",   "REPORT", false, false, true,  false, "LS/26/00045"),
        new("rpToken",         "Token No",        "REPORT", false, false, true,  false, "LAB-HO-0001"),
        new("rpBarcodes",      "Sample Barcode",  "REPORT", false, false, true,  false, "100045, 100046"),
    ];

    /// <summary>The details of a template kind: RX = the prescription pad's, REPORT = the lab report's, anything else = the bills'.</summary>
    public static IReadOnlyList<PrintPatientField> For(string? doc) => doc == "RX" ? Rx : doc == "REPORT" ? Report : All;

    public static PrintPatientField? Find(string? key) =>
        All.FirstOrDefault(f => string.Equals(f.Key, key, StringComparison.OrdinalIgnoreCase))
        ?? Rx.FirstOrDefault(f => string.Equals(f.Key, key, StringComparison.OrdinalIgnoreCase))
        ?? Report.FirstOrDefault(f => string.Equals(f.Key, key, StringComparison.OrdinalIgnoreCase));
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
    /// <summary>A label a document gives a detail when the template keeps the catalogue's (the lab report's "Branch Code" /
    /// "Partner Code").</summary>
    public Dictionary<string, string> Labels { get; set; } = new(StringComparer.OrdinalIgnoreCase);
    /// <summary>A value's own colour (hex) - the lab report's status: green when final, amber while pending.</summary>
    public Dictionary<string, string> Colors { get; set; } = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>The pairs a row as printed.</summary>
    public int Pairs => Info.PairsPerRow > 0 ? Info.PairsPerRow : AutoPairs;

    /// <summary>
    /// The places as printed, row by row (one layout for the bills, the prescription pad, the lab report PDF and the
    /// designer). Label null = a gap. In design mode (or Auto adjust off) the grid exactly as designed; otherwise a detail
    /// the document does not have (or leaves out when empty) gives its place to those after it, in reading order.
    /// </summary>
    public List<List<PrintInfoPlace>> Layout()
    {
        var rows = Places();
        if (Info.Doc == "REPORT" && !DesignMode) JoinGapsBelow(rows);
        return rows;
    }

    /// <summary>Lab report: a detail with an empty place right under it takes that place too, so a long value (the address)
    /// runs beside the next row instead of pushing it down.</summary>
    private static void JoinGapsBelow(List<List<PrintInfoPlace>> rows)
    {
        for (var r = 0; r < rows.Count - 1; r++)
        {
            var at = 0;
            for (var i = 0; i < rows[r].Count; i++)
            {
                var p = rows[r][i];
                if (p.Label is not null)
                {
                    var below = rows[r + 1];
                    var c = 0;
                    var g = 0;
                    while (g < below.Count && c + below[g].Span <= at) c += below[g++].Span;
                    if (g < below.Count && below[g].Label is null && !below[g].Joined && c <= at && c + below[g].Span >= at + p.Span)
                    {
                        // the gap split: before | taken | after
                        var gap = below[g];
                        var parts = new List<PrintInfoPlace>();
                        if (at > c) parts.Add(gap with { Span = at - c });
                        parts.Add(gap with { Span = p.Span, Joined = true });
                        if (c + gap.Span > at + p.Span) parts.Add(gap with { Span = c + gap.Span - at - p.Span });
                        below.RemoveAt(g);
                        below.InsertRange(g, parts);
                        rows[r][i] = p with { RowSpan = 2 };
                    }
                }
                at += p.Span;
            }
        }
    }

    private List<List<PrintInfoPlace>> Places()
    {
        var info = Info; var design = DesignMode; var pairs = Pairs;
        var items = info.Items.Where(i => i.Key is not null).GroupBy(i => i.Key!, StringComparer.OrdinalIgnoreCase).ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);
        // one place as printed: null Label = a gap; Key "missing" = the document does not have it
        PrintInfoPlace Place(string? key)
        {
            var f = PrintPatientFields.Find(key);
            if (f is null) return new(null, "", false, false, null, 1, -1);
            items.TryGetValue(f.Key, out var it);
            var label = it?.Label ?? (Labels.TryGetValue(f.Key, out var dl) ? dl : f.Label);
            if (!Values.TryGetValue(f.Key, out var v)) return design ? new(label, "—", false, false, f.Key, 1, -1) : new(null, "", false, false, "missing", 1, -1);
            if (string.IsNullOrWhiteSpace(v) && (it?.HideWhenEmpty ?? false) && !design) return new(null, "", false, false, "missing", 1, -1);
            var shown = string.IsNullOrWhiteSpace(v) ? "—" : f.IsDateTime ? PrintPatientFields.Part(v!, it?.DateTime) : v!;
            return new(label, shown, it?.Bold ?? false, f.Red, f.Key, 1, -1) { Color = Colors.TryGetValue(f.Key, out var col) ? col : null };
        }
        var rows = new List<List<PrintInfoPlace>>();
        var grid = GridOf(info, pairs);
        if (design || !info.CloseGaps)
        {
            // the grid exactly as designed (a detail the document does not have is an empty place; an empty row is left out)
            foreach (var r in grid)
            {
                var row = new List<PrintInfoPlace>();
                for (var c = 0; c < r.Cells.Count; c++)
                {
                    var p = Place(r.Cells[c].Key);
                    row.Add(p with { Key = p.Key == "missing" ? null : p.Key, Span = Math.Max(1, r.Cells[c].Span), Col = c });
                }
                if (!design && row.All(x => x.Label is null)) continue;
                rows.Add(row);
            }
            return rows;
        }
        // the details flow in reading order; those after one the document does not have move up to fill its place (onto
        // the row before, too). Kept as designed: a row ended early with empty places (a row break), an empty place between
        // details, a detail's width (one that no longer fits goes on to the next row). Nothing missing = the designed grid.
        // Lab report: an empty place at the start of a row is kept too, unless a detail missing before it moved the rest up.
        var flow = new List<(PrintInfoPlace P, bool Break, bool Lead)>();
        var moved = false;
        foreach (var r in grid)
        {
            var last = r.Cells.FindLastIndex(x => PrintPatientFields.Find(x.Key) is not null);
            for (var c = 0; c <= last; c++)
            {
                var p = Place(r.Cells[c].Key);
                if (p.Key == "missing") { moved = true; continue; }
                flow.Add((p with { Span = Math.Clamp(r.Cells[c].Span, 1, pairs) }, false, info.Doc == "REPORT" && !moved));
            }
            if (last < r.Cells.Count - 1) { flow.Add((new(null, "", false, false, null, 0, -1), true, false)); moved = false; }
        }
        var cur = new List<PrintInfoPlace>();
        var used = 0;
        void EndRow()
        {
            if (used == 0) return;
            if (used < pairs) cur.Add(new(null, "", false, false, null, pairs - used, -1));
            if (cur.Any(x => x.Label is not null)) rows.Add(cur);
            cur = []; used = 0;
        }
        foreach (var (x, brk, lead) in flow)
        {
            if (brk) { EndRow(); continue; }
            if (x.Label is null && used == 0 && !lead) continue;          // no empty place at the start of a row
            if (used + x.Span > pairs) EndRow();
            if (x.Label is null && used == 0 && !lead) continue;
            cur.Add(x);
            used += x.Span;
            if (used == pairs) EndRow();
        }
        EndRow();
        return rows;
    }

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

/// <summary>A place of the printed grid: Label null = a gap; Span places wide; Col = its place in the designed row (-1 when moved).</summary>
public record PrintInfoPlace(string? Label, string Value, bool Bold, bool Red, string? Key, int Span, int Col)
{
    public string? Color { get; init; }
    /// <summary>Rows high (2 = it takes the empty place under it too, lab report).</summary>
    public int RowSpan { get; init; } = 1;
    /// <summary>A gap taken by the detail above it: nothing to draw.</summary>
    public bool Joined { get; init; }
}
