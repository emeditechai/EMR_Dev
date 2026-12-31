using QuestPDF.Fluent;
using QuestPDF.Helpers;
using QuestPDF.Infrastructure;

namespace EMR.Common;

/// <summary>
/// Lab Report PDF (QuestPDF). Layout follows the reference lab-report template:
/// letterhead, Patient / Specimen / Client boxes, a Test | Result | Bio. Ref. Range | Unit | Method table,
/// note and comment, "End Of Report" sign-off, and a Conditions of Reporting page.
///
/// Every Department + Test Category section is its own PDF page group, so it always starts on a new page - unless
/// vm.SamePage is set (tests ticked to print together): then the sections follow one another on the same page.
/// The header, footer ("Page X of Y") and the NOT APPROVED watermark repeat on every page.
/// </summary>
public class LabReportPdfDocument : IDocument
{
    private const float Line = 0.7f;
    private static readonly string Ink = "#111111";
    private static readonly string Navy = "#0f3d6b";
    private static readonly string Grey = "#475569";
    private static readonly string Amber = "#b45309";
    private static readonly string Crimson = "#b91c1c";
    private static readonly string Green = "#166534";

    private readonly LabReportPrintViewModel vm;
    private readonly byte[]? logo;
    private readonly bool includeConditions;

    static LabReportPdfDocument()
    {
        // QuestPDF Community licence (free for organisations under the licence's revenue threshold).
        QuestPDF.Settings.License = LicenseType.Community;
    }

    public LabReportPdfDocument(LabReportPrintViewModel vm, byte[]? logo, bool includeConditions = true)
    {
        this.vm = vm;
        this.logo = logo;
        this.includeConditions = includeConditions;
    }

    /// <summary>Renders the report. If the logo image is unreadable the report is rendered again without it.</summary>
    public static byte[] Generate(LabReportPrintViewModel vm, byte[]? logo, bool includeConditions = true)
    {
        try
        {
            return new LabReportPdfDocument(vm, logo, includeConditions).GeneratePdf();
        }
        catch when (vm.NablLogo != null)
        {
            // an unreadable NABL logo (SQLScripts/2690) never stops the report: drawn again without it (then without the logo too)
            vm.NablLogo = null;
            return Generate(vm, logo, includeConditions);
        }
        catch when (logo != null)
        {
            return new LabReportPdfDocument(vm, null, includeConditions).GeneratePdf();
        }
    }

    /// <summary>An image of the Print Templates layout: the branch logo, or an uploaded image read beforehand.</summary>
    private byte[]? TemplateImage(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) return null;
        if (string.Equals(path, vm.HospitalLogoPath, StringComparison.OrdinalIgnoreCase)) return logo;
        return vm.PrintImages.GetValueOrDefault(path);
    }

    public DocumentMetadata GetMetadata() => new()
    {
        Title = $"Lab Report {vm.BillNo}",
        Author = vm.HospitalName,
        Subject = vm.ReportStatusText
    };

    public DocumentSettings GetSettings() => DocumentSettings.Default;

    public void Compose(IDocumentContainer container)
    {
        if (vm.NablGroupPrint)
        {
            // NABL Group Print (SQLScripts/2690): only the NABL accredited tests (the builder drops the others), one page group,
            // sections one after another, NABL Logo 1 beside the signatures
            var parts = new[] { vm.Sections.Where(x => x.IsNabl).ToList(), vm.Sections.Where(x => !x.IsNabl).ToList() };
            var last = vm.Sections.Count > 0 ? vm.Sections[^1] : null;
            foreach (var part in parts.Where(p => p.Count > 0))
            {
                bool nabl = part[0].IsNabl;
                container.Page(page => ComposePage(page, c => c.Column(col =>
                {
                    for (int i = 0; i < part.Count; i++)
                    {
                        var section = part[i];
                        col.Item().PaddingTop(i == 0 ? 0 : 4).Element(x => ComposeSection(x, section, ReferenceEquals(section, last)));
                    }
                }), nabl));
            }
        }
        else
        if (vm.SamePage && vm.Sections.Count > 1)
        {
            // one page group: each section's Department > Category banner heads its tests, with no page break in between
            container.Page(page => ComposePage(page, c => c.Column(col =>
            {
                for (int i = 0; i < vm.Sections.Count; i++)
                {
                    var section = vm.Sections[i];
                    bool isLast = i == vm.Sections.Count - 1;
                    col.Item().PaddingTop(i == 0 ? 0 : 4).Element(x => ComposeSection(x, section, isLast));
                }
            })));
        }
        else
        for (int i = 0; i < vm.Sections.Count; i++)
        {
            var section = vm.Sections[i];
            bool isLast = i == vm.Sections.Count - 1;
            container.Page(page => ComposeSectionPage(page, section, isLast));
        }

        var conditions = vm.Conditions ?? DefaultConditions.ToList();
        // Hospital Settings > LAB > Print Conditions of Reporting (SQLScripts/2615): only when the branch switches it on
        if (includeConditions && vm.ShowConditions && conditions.Count > 0)
            container.Page(page => ComposeConditionsPage(page, conditions));
    }

    // ═════════════════════════════ page frame ═════════════════════════════

    private void ConfigurePage(PageDescriptor page)
    {
        page.Size(PageSizes.A4);
        page.MarginHorizontal(10, Unit.Millimetre);
        page.MarginTop(8, Unit.Millimetre);
        page.MarginBottom(8, Unit.Millimetre);
        page.DefaultTextStyle(t => t.FontSize(8.5f).FontColor(Ink));
    }

    private void ComposeSectionPage(PageDescriptor page, LabReportSection section, bool isLast) =>
        ComposePage(page, c => ComposeSection(c, section, isLast));

    private void ComposePage(PageDescriptor page, Action<IContainer> content, bool nabl = false)
    {
        ConfigurePage(page);
        page.Header().Element(ComposeHeader);
        page.Content().Element(content);
        // The signature panel lives in the footer so it repeats on EVERY page of the report.
        page.Footer().Element(c => ComposeFooter(c, withSignatures: true, nablLogo: nabl ? vm.NablLogo : null));

        if (vm.ShowNotApprovedWatermark)
            page.Foreground().Element(ComposeWatermark);
    }

    // ═════════════════════════════ header (repeats on every page) ═════════════════════════════

    private void ComposeHeader(IContainer container)
    {
        container.Column(col =>
        {
            // Pre-printed letterhead paper (in-app B2C print, Required B2C Lab Report Print Header = No): the letterhead
            // area stays blank (the duplicate flag is still printed). Emailed / WhatsApp copies always have it.
            if (!vm.ShowLetterhead)
            {
                col.Item().Height(30, Unit.Millimetre).AlignBottom().AlignRight().Element(c =>
                {
                    if (vm.IsDuplicate)
                        c.Border(0.6f).BorderColor(Crimson).PaddingHorizontal(3).PaddingVertical(1)
                            .Text($"DUPLICATE COPY · Print #{vm.PrintSequence}").FontSize(6.5f).Bold().FontColor(Crimson).LetterSpacing(0.05f);
                });
            }
            else if (vm.PrintTemplate is not null)
            {
                // Utility > Print Templates (SQLScripts/2324): the branch's Lab Report template replaces the letterhead
                col.Item().PaddingBottom(4).Element(c => PrintBandPdf.Compose(c, vm.PrintTemplate.Header, vm.PrintValues, TemplateImage, isFooter: false));
                if (vm.IsDuplicate)
                    col.Item().PaddingBottom(2).AlignRight().Border(0.6f).BorderColor(Crimson).PaddingHorizontal(3).PaddingVertical(1)
                        .Text($"DUPLICATE COPY · Print #{vm.PrintSequence}").FontSize(6.5f).Bold().FontColor(Crimson).LetterSpacing(0.05f);
            }
            else
            // Letterhead
            col.Item().PaddingBottom(4).BorderBottom(1.6f).BorderColor(Navy).Row(row =>
            {
                if (logo != null)
                    row.ConstantItem(64).PaddingRight(6).Height(40).AlignMiddle().Image(logo).FitArea();

                row.RelativeItem().Column(name =>
                {
                    name.Item().Text(vm.HospitalName).FontSize(15).ExtraBold().FontColor(Navy);
                    if (!string.IsNullOrWhiteSpace(vm.HospitalType))
                        name.Item().Text(vm.HospitalType.ToUpperInvariant()).FontSize(7.5f).FontColor(Grey).LetterSpacing(0.06f);
                    if (!string.IsNullOrWhiteSpace(vm.NabhLine))
                        name.Item().PaddingTop(1).Text(vm.NabhLine).FontSize(7).SemiBold().FontColor(Navy);
                });

                row.RelativeItem().AlignRight().Column(addr =>
                {
                    void Line(string? text) { if (!string.IsNullOrWhiteSpace(text)) addr.Item().AlignRight().Text(text).FontSize(7.5f).FontColor(Grey); }
                    Line(vm.HospitalAddress);
                    Line(string.IsNullOrWhiteSpace(vm.HospitalPhone) ? null : $"Tel: {vm.HospitalPhone}");
                    Line(vm.HospitalEmail);
                    Line(vm.HospitalWebsite);
                    Line(string.IsNullOrWhiteSpace(vm.RegistrationNumber) ? null : $"Reg. No.: {vm.RegistrationNumber}");

                    // Reprint of a bill already printed once: flagged small, as required for a duplicate copy.
                    if (vm.IsDuplicate)
                        addr.Item().PaddingTop(2).AlignRight().Border(0.6f).BorderColor(Crimson).PaddingHorizontal(3).PaddingVertical(1)
                            .Text($"DUPLICATE COPY · Print #{vm.PrintSequence}").FontSize(6.5f).Bold().FontColor(Crimson).LetterSpacing(0.05f);
                });
            });

            // Utility > Print Templates, Lab Report: the template's designed Patient Information section replaces the boxes
            if (vm.PrintTemplate?.PatientInfo is { Doc: "REPORT" } designed)
                col.Item().PaddingTop(4).Element(c => PatientGrid(c, designed));
            else
            // Patient / Specimen / Client boxes
            col.Item().PaddingTop(4).Border(1.1f).Row(row =>
            {
                row.RelativeItem().BorderRight(1.1f).Element(c => InfoBox(c, "Patient Information", new[]
                {
                    ("Name", vm.PatientName, false),
                    ("Age/Gender", vm.AgeGender, false),
                    ("Mobile No", Or(vm.PatientPhone), false),
                    ("Patient ID", Or(vm.PatientCode), false),
                    ("Address", Or(vm.PatientAddress), false)
                }));

                // SQLScripts/2514: the Lab Serial No (when entered) before Report Status
                var specimen = new List<(string, string, bool)>
                {
                    ("Bill No", Or(vm.BillNo), false),
                    ("Bill Date", Dt(vm.BillDate), false),
                    ("Collected", Dt(vm.Collected), false),
                    ("Received", Dt(vm.Received), false),
                    ("Reported", Dt(vm.Reported), false)
                };
                if (!string.IsNullOrWhiteSpace(vm.LabSerialNo)) specimen.Add(("Lab Serial No", vm.LabSerialNo!.Trim(), false));
                specimen.Add(("Report Status", vm.ReportStatusText, true));
                row.RelativeItem().BorderRight(1.1f).Element(c => InfoBox(c, "Specimen Information", specimen.ToArray()));

                row.RelativeItem().Element(c => InfoBox(c, vm.ClientBoxTitle, new[]
                {
                    ($"{vm.ClientLabel} Code", Or(vm.ClientCode), false),
                    ($"{vm.ClientLabel} Name", Or(vm.ClientName), false),
                    ($"{vm.ClientLabel} Add.", Or(vm.ClientAddress), false),
                    ($"{vm.ClientLabel} No.", Or(vm.ClientPhone), false),
                    ("Ref Doctor", vm.RefDoctor, false)
                }));
            });

            // Column headings
            col.Item().PaddingTop(4).Table(table =>
            {
                Columns(table);
                foreach (var h in new[] { "Test Name", "Result", "Bio. Ref. Range", "Unit", "Method" })
                {
                    table.Cell().Background("#d9d9d9").Border(Line).BorderColor(Ink)
                        .PaddingVertical(4).AlignCenter().Text(h).Bold().FontSize(9);
                }
            });
        });
    }

    /// <summary>
    /// The designed Patient Information section (EMR.Common PrintPatientInfo, kind REPORT): the same layout the designer
    /// shows - places N a row (label and value), a detail several places wide, gaps; details the report does not have are
    /// left out and the rest move up when Auto adjust is on.
    /// </summary>
    private void PatientGrid(IContainer container, PrintPatientInfo info)
    {
        var view = new PrintPatientInfoView
        {
            Info = info, Values = vm.PatientInfoValues(), AutoPairs = 3, Labels = vm.PatientInfoLabels(), Colors = vm.PatientInfoColors()
        };
        var pairs = view.Pairs;
        var rows = view.Layout();
        var size = info.Size > 0 ? (float)info.Size : 7.5f;
        var lbl = pairs switch { 1 => 25f, 2 => 18f, 3 => 11.5f, _ => 9f };
        var val = (100f - lbl * pairs) / pairs;
        container.Border(1.1f).Padding(3).Table(table =>
        {
            table.ColumnsDefinition(c => { for (var i = 0; i < pairs; i++) { c.RelativeColumn(lbl); c.RelativeColumn(val); } });
            if (!string.IsNullOrWhiteSpace(info.Title))
                table.Cell().Row(1).Column(1).ColumnSpan((uint)(pairs * 2)).PaddingBottom(2).BorderBottom(0.8f).BorderColor("#999999").Text(info.Title).Bold().FontSize(size + 1);
            var line = string.IsNullOrWhiteSpace(info.Title) ? 0u : 1u;
            foreach (var row in rows)
            {
                line++;
                var at = 1u;
                foreach (var p in row)
                {
                    var c = at;
                    at += (uint)(p.Span * 2);
                    if (p.Joined) continue;   // taken by the detail above
                    if (p.Label is null) { table.Cell().Row(line).Column(c).ColumnSpan((uint)(p.Span * 2)); continue; }
                    table.Cell().Row(line).Column(c).RowSpan((uint)p.RowSpan).PaddingTop(1).PaddingRight(2).Text(p.Label).FontSize(size).FontColor("#333333");
                    var t = table.Cell().Row(line).Column(c + 1).RowSpan((uint)p.RowSpan).ColumnSpan((uint)(p.Span * 2 - 1)).PaddingTop(1).PaddingRight(4).Text($": {p.Value}").FontSize(size);
                    if (p.Bold) t.Bold(); else t.SemiBold();
                    if (p.Color is not null) t.FontColor(p.Color).Bold();
                    else if (p.Red) t.FontColor("#cc0000").Bold();
                }
            }
        });
    }

    private void InfoBox(IContainer container, string title, (string Label, string Value, bool IsStatus)[] rows)
    {
        container.Padding(3).Column(col =>
        {
            col.Item().PaddingBottom(2).BorderBottom(0.8f).BorderColor("#999999").Text(title).Bold().FontSize(8.5f);
            foreach (var (label, value, isStatus) in rows)
            {
                col.Item().PaddingTop(1).Row(r =>
                {
                    r.ConstantItem(58).Text(label).FontSize(7.5f).FontColor("#333333");
                    var txt = r.RelativeItem().Text($": {value}").FontSize(7.5f).SemiBold();
                    if (isStatus) txt.FontColor(vm.IsFinal ? Green : Amber);
                });
            }
        });
    }

    // ═════════════════════════════ content ═════════════════════════════

    private static void Columns(TableDescriptor table)
    {
        table.ColumnsDefinition(c =>
        {
            c.RelativeColumn(31);
            c.RelativeColumn(14);
            c.RelativeColumn(20);
            c.RelativeColumn(9);
            c.RelativeColumn(26);
        });
    }

    private void ComposeSection(IContainer container, LabReportSection section, bool isLast)
    {
        container.Column(col =>
        {
            // Department > Category banner: drawn with the first group (never alone on a page), or alone when there is no group
            void Banner(IContainer c) => c.PaddingTop(6).PaddingBottom(1).Text(t =>
            {
                t.Span(section.DepartmentName.ToUpperInvariant()).Bold().FontSize(8).FontColor(Navy).LetterSpacing(0.06f);
                t.Span("  ›  ").FontSize(8).FontColor("#94a3b8");
                t.Span(section.CategoryName.ToUpperInvariant()).Bold().FontSize(8).FontColor(Navy).LetterSpacing(0.06f);
            });
            if (section.Groups.Count == 0) col.Item().Element(Banner);

            // SQLScripts/2391: when the report ends with an external document, its last page also carries the sign-off
            // (End Of Report), so no page is left holding only that line
            var lastGroup = section.Groups.Count > 0 ? section.Groups[^1] : null;
            var endsWithDocument = isLast && lastGroup is not null && lastGroup.ExternalDocuments.Count > 0 && lastGroup.ExternalDocuments[^1].Pages.Count > 0;

            foreach (var group in section.Groups)
            {
                // the last group of the report carries the sign-off with its last rows, so "End Of Report" never stands on a
                // page of its own (a blank-looking last page) when the page before is full
                var carriesSignOff = isLast && !endsWithDocument && ReferenceEquals(group, lastGroup) && group.ExternalDocuments.Count == 0;
                var first = ReferenceEquals(group, section.Groups[0]);
                void Body(IContainer c) => c.Column(g =>
                {
                    if (first) g.Item().Element(Banner);
                    g.Item().Element(x => ComposeGroup(x, group, carriesSignOff));
                });
                // Small groups are kept together on one page; long ones (e.g. a big CBC profile) may flow across pages. The group
                // carrying the sign-off flows too (its last rows are already kept with the sign-off), so a group with long notes is
                // never pushed whole to the next page, leaving the page before blank.
                // A group with a long comment flows as well (it may be longer than a page).
                if (group.Rows.Count <= 14 && group.NoteLines <= 25 && !carriesSignOff)
                    col.Item().PreventPageBreak().Element(Body);
                else
                    col.Item().Element(Body);

                // SQLScripts/2391: the external documents of this group's approved tests, right below it - each page on a
                // page of its own, under this report's header / footer
                foreach (var ext in group.ExternalDocuments)
                    ComposeExternalDocument(col, ext, endsWithDocument && ReferenceEquals(ext, lastGroup!.ExternalDocuments[^1]) ? ComposeSignOff : null);
            }

            if (isLast && !endsWithDocument && (lastGroup is null || lastGroup.ExternalDocuments.Count > 0))
                col.Item().PaddingTop(10).Element(ComposeSignOff);
        });
    }

    private const float SignOffReserve = 70;

    /// <param name="signOff">Drawn under the last page (fitted with room left for it) when the report ends here.</param>
    private static void ComposeExternalDocument(ColumnDescriptor col, LabReportExternalDoc ext, Action<IContainer>? signOff = null)
    {
        if (ext.Pages.Count == 0)
        {
            if (!string.IsNullOrWhiteSpace(ext.Note))
                col.Item().PaddingTop(4).Border(0.5f).BorderColor("#cbd5e1").Background("#f8fafc").Padding(4)
                    .Text($"{ext.TestName}: {ext.Note}").Italic().FontSize(8);
            return;
        }
        for (var i = 0; i < ext.Pages.Count; i++)
        {
            col.Item().PageBreak();
            col.Item().PaddingBottom(3).Text(t =>
            {
                t.Span("External report · ").FontSize(7.5f).FontColor("#64748b");
                t.Span(ext.TestName).Bold().FontSize(7.5f);
                t.Span(ext.Pages.Count > 1 ? $" · page {i + 1} of {ext.Pages.Count}" : "").FontSize(7.5f).FontColor("#64748b");
            });
            if (signOff is not null && i == ext.Pages.Count - 1)
            {
                // the page is fitted with room left at the bottom for the sign-off (End Of Report and its notes)
                var page = ext.Pages[i];
                col.Item().Layers(l =>
                {
                    l.PrimaryLayer().PaddingBottom(SignOffReserve).AlignCenter().Image(page).FitArea();
                    l.Layer().AlignBottom().Element(signOff);
                });
            }
            else
                col.Item().AlignCenter().Image(ext.Pages[i]).FitArea();
        }
    }

    /// <summary>How many last rows of the report's last group are kept on the page of the sign-off.</summary>
    private const int SignOffRows = 3;
    /// <summary>Notes and comments longer than this flow on their own; shorter ones stay with the sign-off.</summary>
    private const int SignOffMaxNotes = 12;

    private void ComposeGroup(IContainer container, LabReportGroup group, bool withSignOff = false)
    {
        container.Column(col =>
        {
            if (!string.IsNullOrWhiteSpace(group.PackageHeading))
            {
                col.Item().PaddingTop(5).Background("#eef2f7").Border(Line).BorderColor(Ink).Padding(3)
                    .Text($"Package: {group.PackageHeading}").Bold().FontSize(9.5f).FontColor(Navy);
            }

            if (!string.IsNullOrWhiteSpace(group.Title))
            {
                col.Item().PaddingTop(7).PaddingBottom(2).EnsureSpace(60).Text(t =>
                {
                    t.Span(group.Title).Bold().FontSize(10);
                    if (!string.IsNullOrWhiteSpace(group.SampleType))
                        t.Span($" , {group.SampleType}").Italic().FontSize(9);
                });
            }

            // the report's last group: its last rows (and its notes, when short) are kept with the sign-off on one page, so
            // "End Of Report" never stands alone on a new page; very long notes flow first and the sign-off follows them
            var keepNotes = !withSignOff || group.NoteLines <= SignOffMaxNotes;
            var tail = withSignOff && keepNotes ? Math.Min(SignOffRows, group.Rows.Count) : 0;
            var head = group.Rows.Count - tail;

            if (head > 0)
                col.Item().BorderTop(Line).BorderLeft(Line).BorderColor(Ink).Table(table =>
                {
                    Columns(table);
                    for (var i = 0; i < head; i++)
                        AddRow(table, group.Rows[i]);
                });

            if (!withSignOff)
            {
                if (group.NoteLines > 0) col.Item().Element(c => ComposeNotes(c, group));
                return;
            }
            if (!keepNotes) col.Item().Element(c => ComposeNotes(c, group));

            col.Item().ShowEntire().Column(t =>
            {
                if (tail > 0)
                    t.Item().Element(c => head == 0 ? c.BorderTop(Line).BorderColor(Ink) : c).BorderLeft(Line).BorderColor(Ink).Table(table =>
                    {
                        Columns(table);
                        for (var i = head; i < group.Rows.Count; i++)
                            AddRow(table, group.Rows[i]);
                    });
                if (keepNotes && group.NoteLines > 0) t.Item().Element(c => ComposeNotes(c, group));
                t.Item().PaddingTop(10).Element(ComposeSignOff);
            });
        });
    }

    private static void ComposeNotes(IContainer container, LabReportGroup group)
    {
        container.BorderLeft(Line).BorderRight(Line).BorderBottom(Line).BorderColor(Ink)
            .PaddingHorizontal(6).PaddingVertical(4).Column(n =>
            {
                void Block(string title, List<string> lines, bool gap)
                {
                    if (lines.Count == 0) return;
                    n.Item().PaddingTop(gap ? 4 : 0).Text(title).Bold().FontSize(8.5f);
                    foreach (var line in lines)
                        n.Item().PaddingTop(1).Row(r =>
                        {
                            r.ConstantItem(9).Text("•");
                            r.RelativeItem().Text(line).FontSize(8.5f);
                        });
                }
                // the lab's remarks (marked Print on Report) first, in their own block
                Block("Lab Remarks:", group.LabRemarks, false);

                // SQLScripts/2726: "Note" (range source / guidelines), then "Comment", of the Reference Range Master
                var gap = group.LabRemarks.Count > 0;
                foreach (var note in group.RangeNotes)
                    n.Item().PaddingTop(gap && ReferenceEquals(note, group.RangeNotes[0]) ? 4 : 0).Text(t =>
                    {
                        t.Span("Note: ").Bold().FontSize(8.5f);
                        t.Span(note).FontSize(8.5f);
                    });
                if (group.Comments.Count == 0) return;
                n.Item().PaddingTop(gap || group.RangeNotes.Count > 0 ? 4 : 0).EnsureSpace(24).Text("Comment:").Bold().FontSize(8.5f);
                foreach (var comment in group.Comments)
                {
                    if (comment.TestName is not null)
                        n.Item().PaddingTop(2).EnsureSpace(24).Text(comment.TestName).Bold().FontSize(8.5f);
                    ReportRichText.Compose(n, comment.Blocks, 8.5f);
                }
            });
    }

    private void AddRow(TableDescriptor table, LabReportRow row)
    {
        IContainer Cell() => table.Cell().BorderBottom(Line).BorderRight(Line).BorderColor(Ink).PaddingHorizontal(4).PaddingVertical(3).AlignMiddle();

        // Written report (Microbiology descriptive parameter): the test name, then its text across the whole row.
        if (row.IsNarrative)
        {
            table.Cell().ColumnSpan(5).BorderBottom(Line).BorderRight(Line).BorderColor(Ink).PaddingHorizontal(6).PaddingVertical(4).Column(col =>
            {
                col.Item().PaddingBottom(2).Text(t =>
                {
                    t.Span(row.TestName).Bold().FontSize(9.5f);
                    if (vm.ShowNotApprovedWatermark && !row.IsApproved)
                        t.Span(" ‡").Bold().FontColor(Amber);
                });
                foreach (var line in row.Result.Split('\n'))
                {
                    // a section heading of the template ("MICROSCOPY FINDINGS:") is printed bold
                    bool heading = line.EndsWith(':') && line.Length <= 48 && line == line.ToUpperInvariant();
                    var text = col.Item().PaddingTop(heading ? 3 : 0).Text(line).FontSize(9);
                    if (heading) text.Bold();
                }
            });
            return;
        }

        // Test name (‡ = validated but not yet approved, only on provisional copies)
        // and, under it, the analyser it was performed on when the test is mapped to one
        Cell().Column(col =>
        {
            col.Item().Text(t =>
            {
                t.Span(row.TestName).FontSize(9);
                if (vm.ShowNotApprovedWatermark && !row.IsApproved)
                    t.Span(" ‡").Bold().FontColor(Amber);
            });
            if (row.PerformedOn.Length > 0)
                col.Item().PaddingTop(1).Text($"Investigation was performed on {row.PerformedOn}").FontSize(7.5f).Italic();
        });

        // Result (+ H / L / * flag)
        var result = Cell();
        if (row.IsLongText)
            result.AlignLeft().Text(row.Result).FontSize(9);
        else
            result.AlignCenter().Text(t =>
            {
                var main = t.Span(row.Result).FontSize(9.5f);
                if (row.IsAbnormal) main.Bold();
                if (row.IsCritical) main.FontColor(Crimson);
                if (!string.IsNullOrEmpty(row.FlagText))
                {
                    var flag = t.Span($"  {row.FlagText}").Bold().FontSize(9);
                    if (row.IsCritical) flag.FontColor(Crimson);
                }
            });

        // Bio. Ref. Range: the Special Remarks of the matched range when it has them, else its low / high values
        var range = row.RefRemark.Length > 0 ? row.RefRemark : string.IsNullOrEmpty(row.RefRange) ? "—" : row.RefRange;
        Cell().Text(t => { t.AlignCenter(); t.Span(range).FontSize(row.RefRemark.Length > 0 ? 8 : 9); });
        Cell().AlignCenter().Text(row.Unit).FontSize(9);
        Cell().AlignCenter().Text(row.Method).FontSize(8.5f);
    }

    private void ComposeSignOff(IContainer container)
    {
        container.ShowEntire().Column(col =>
        {
            if (vm.HasCritical)
                col.Item().PaddingBottom(2).Text("If Values are marked with * , they are critical values.").Bold().FontSize(9);

            if (vm.ShowNotApprovedWatermark)
                col.Item().PaddingBottom(2).Text("‡ Validated, awaiting final approval. This copy is not valid for clinical or legal use until approved.")
                    .Bold().FontSize(8.5f).FontColor(Amber);

            col.Item().PaddingVertical(6).AlignCenter().Text("*** End Of Report ***").Bold().FontSize(9.5f);
            // the signatures are drawn by the page footer, so they appear on every page of the report
        });
    }

    /// <summary>
    /// One approval level of the Pathologist Approval Flow: the uploaded signature above the rule, then the
    /// signatory's name, designation, registration number and when they signed - as a lab report is expected to read.
    /// </summary>
    private void LevelSignatory(IContainer container, LabReportLevelSignatory p)
    {
        container.PaddingRight(14).Column(col =>
        {
            // the signature image sits on the rule; the height is fixed so every block lines up
            col.Item().Height(26).AlignBottom().AlignLeft().Element(sig =>
            {
                if (p.SignatureImage is { Length: > 0 })
                    sig.MaxHeight(26).MaxWidth(110).Image(p.SignatureImage).FitArea();
                else
                    sig.Text(string.Empty);
            });

            // the rule under the signature; no "SIGNATORY 1 (1/1)" caption - the name, qualification and Reg. No. say who signed
            col.Item().PaddingTop(1).LineHorizontal(0.7f).LineColor("#999999");

            col.Item().PaddingTop(2).Text(p.Name).Bold().FontSize(9);
            if (!string.IsNullOrWhiteSpace(p.Qualification)) col.Item().Text(p.Qualification).FontSize(8);
            if (!string.IsNullOrWhiteSpace(p.RegistrationNo)) col.Item().Text($"Reg. No.: {p.RegistrationNo}").FontSize(8);
            if (p.SignedOn.HasValue)
                col.Item().Text($"Signed: {p.SignedOn.Value:dd/MMM/yyyy HH:mm}").FontSize(7).FontColor(Grey);
        });
    }

    private void Signatories(IContainer container, string role, List<LabReportSignatory> people, string emptyText)
    {
        container.PaddingRight(14).Column(col =>
        {
            col.Item().Height(26).Text(string.Empty);
            col.Item().PaddingTop(1).BorderBottom(0.7f).BorderColor("#999999")
                .PaddingBottom(2).Text(role.ToUpperInvariant()).FontSize(7).FontColor(Grey).LetterSpacing(0.06f);

            if (people.Count == 0)
            {
                col.Item().Text(emptyText).FontSize(8).Italic().FontColor(emptyText == "—" ? Ink : Amber);
                return;
            }

            foreach (var p in people)
            {
                col.Item().PaddingTop(2).Text(p.Name).Bold().FontSize(9);
                if (!string.IsNullOrWhiteSpace(p.Qualification)) col.Item().Text(p.Qualification).FontSize(8);
                if (!string.IsNullOrWhiteSpace(p.RegistrationNo)) col.Item().Text($"Reg. No.: {p.RegistrationNo}").FontSize(8);
            }
        });
    }

    // ═════════════════════════════ footer (repeats on every page) ═════════════════════════════

    /// <summary>
    /// The repeating page footer. On report pages it carries the signature panel, so a signature appears on every
    /// page; the Conditions of Reporting page passes <paramref name="withSignatures"/> = false.
    /// </summary>
    private void ComposeFooter(IContainer container, bool withSignatures = false, byte[]? nablLogo = null)
    {
        container.Column(col =>
        {
            if (withSignatures)
            {
                col.Item().PaddingBottom(4).Row(row =>
                {
                    // NABL Group Print (SQLScripts/2690): NABL Logo 1 at the left of the signatures, on the NABL pages only
                    if (nablLogo != null)
                    {
                        // about the height of a signature block (as the reference report): 60 pt high, kept in proportion, at most
                        // 190 pt wide; the column is as wide as the logo so the signatures keep their room
                        var w = vm.NablLogoAspect > 0 ? (float)Math.Clamp(60 * vm.NablLogoAspect, 40, 190) : 190f;
                        row.ConstantItem(w + 14).PaddingRight(14).AlignBottom().Height(60).AlignLeft().AlignMiddle().Image(nablLogo).FitArea();
                    }

                    if (vm.LevelSignatories.Count > 0)
                    {
                        foreach (var level in vm.LevelSignatories)
                            row.RelativeItem().Element(c => LevelSignatory(c, level));

                        // keep the blocks at their natural width when only one or two levels signed
                        for (var i = vm.LevelSignatories.Count; i < 3; i++)
                            row.RelativeItem().Text(string.Empty);
                    }
                    else
                    {
                        row.RelativeItem().Element(c => Signatories(c, "Approved by", vm.ApprovedBy, "Approval pending"));
                        row.RelativeItem().Text(string.Empty);
                        row.RelativeItem().Text(string.Empty);
                    }
                });
            }

            // Pre-printed letterhead (in-app B2C print, Required B2C Lab Report Print Header = No): no footer lines,
            // the bottom strip stays blank for the letterhead's own footer. The signatures above are still printed.
            if (!vm.ShowLetterhead)
            {
                col.Item().Height(15, Unit.Millimetre);
                return;
            }

            // Utility > Print Templates (SQLScripts/2324): the template's footer under the signatures
            if (vm.PrintTemplate is not null)
            {
                col.Item().Element(c => PrintBandPdf.Compose(c, vm.PrintTemplate.Footer, vm.PrintValues, TemplateImage, isFooter: true));
                return;
            }

            var lab = vm.ProcessingLabName ?? vm.HospitalName;
            var address = string.IsNullOrWhiteSpace(vm.ProcessingLabAddress) ? string.Empty : $", {vm.ProcessingLabAddress}";

            col.Item().BorderTop(0.8f).BorderColor(Ink).PaddingTop(2)
                .Text($"This test has been performed at {lab}{address}").FontSize(7.5f).SemiBold();

            col.Item().Row(row =>
            {
                row.RelativeItem().Text($"Printed on {vm.PrintedOn:dd/MMM/yyyy HH:mm} by {vm.PrintedBy}  |  Bill {vm.BillNo}")
                    .FontSize(7).FontColor(Grey);
                row.ConstantItem(90).AlignRight().Text(t =>
                {
                    t.DefaultTextStyle(s => s.FontSize(7.5f).FontColor(Grey));
                    t.Span("Page ");
                    t.CurrentPageNumber();
                    t.Span(" of ");
                    t.TotalPages();
                });
            });
        });
    }

    // ═════════════════════════════ watermark (every page of a provisional copy) ═════════════════════════════

    private static void ComposeWatermark(IContainer container)
    {
        var faint = Color.FromARGB(48, 220, 38, 38);

        container.AlignCenter().AlignMiddle().Rotate(-32).Border(5).BorderColor(faint).Padding(8).Column(col =>
        {
            col.Item().AlignCenter().Text("PROVISIONAL").FontSize(64).ExtraBold().FontColor(faint).LetterSpacing(0.08f);
            col.Item().AlignCenter().Text("NOT FOR MEDICO-LEGAL PURPOSES").FontSize(13).Bold().FontColor(faint).LetterSpacing(0.15f);
        });
    }

    // ═════════════════════════════ conditions of reporting ═════════════════════════════

    /// <summary>Used only when the company has never configured Conditions of Reporting in the master.</summary>
    private static readonly string[] DefaultConditions =
    {
        "The contents of this report are to be forwarded to the referring doctor only, for the purpose of assisting in diagnosis and management of the patient.",
        "Test results relate only to the specimen submitted for testing.",
        "Unless the collection time is specified, the date printed is the date the sample was received.",
        "Notes and comments, where given, appear below the test. Results should be interpreted together with clinical findings and other investigations.",
        "A requested test may not be performed, or may be reported as \"QTY. NOT ADEQUATE\", \"TEST NOT PERFORMED\" or \"INCONCLUSIVE\", when the specimen is insufficient, unsuitable (haemolysed / clotted / lipaemic) or incorrectly labelled. The reason is stated on the report.",
        "A \"PROVISIONAL\" report means some results are not yet authenticated. A provisional copy carries a NOT APPROVED mark and is not valid for clinical or legal use until the final report is issued.",
        "Values marked with * are critical values. H and L indicate results above and below the reference range.",
        "A repeat investigation may be possible as per the laboratory's sample retention policy.",
        "Laboratory results depend on sample quality, assay technology, equipment and method specificity. Isolated laboratory results are not the final diagnosis of disease.",
        "Results may be delayed for reasons beyond the laboratory's control. If a result does not fit the clinical picture, please contact the laboratory for a retest.",
        "Reports are meant to assist in diagnosing medical conditions and are not for forensic or medico-legal purposes."
    };

    private void ComposeConditionsPage(PageDescriptor page, List<string> conditions)
    {
        ConfigurePage(page);
        page.Footer().Element(c => ComposeFooter(c, withSignatures: false));
        if (vm.ShowNotApprovedWatermark)
            page.Foreground().Element(ComposeWatermark);

        page.Content().PaddingTop(10).Column(col =>
        {
            col.Item().PaddingHorizontal(60).Border(1.3f).BorderColor(Ink).PaddingVertical(7)
                .AlignCenter().Text("Conditions of Reporting").Bold().FontSize(16);

            col.Item().PaddingTop(16).Column(list =>
            {
                for (int i = 0; i < conditions.Count; i++)
                {
                    list.Item().PaddingBottom(5).Row(r =>
                    {
                        r.ConstantItem(20).Text($"{i + 1}.").FontSize(9.5f);
                        r.RelativeItem().Text(conditions[i]).FontSize(9.5f).LineHeight(1.35f);
                    });
                }
            });

            col.Item().PaddingTop(18).AlignCenter().Column(lab =>
            {
                lab.Item().AlignCenter().Text(vm.HospitalName).Bold().FontSize(12);
                if (!string.IsNullOrWhiteSpace(vm.HospitalAddress)) lab.Item().AlignCenter().Text(vm.HospitalAddress).FontSize(9.5f);
                var contact = string.Join("  |  ", new[] { vm.HospitalPhone == null ? null : $"Tel: {vm.HospitalPhone}", vm.HospitalEmail }
                    .Where(x => !string.IsNullOrWhiteSpace(x)));
                if (contact.Length > 0) lab.Item().AlignCenter().Text(contact).FontSize(9.5f);
            });
        });
    }

    // ═════════════════════════════ helpers ═════════════════════════════

    private static string Or(string? v) => string.IsNullOrWhiteSpace(v) ? "—" : v;
    private static string Dt(DateTime? d) => d.HasValue ? d.Value.ToString("dd/MMM/yyyy HH:mm") : "—";
}
