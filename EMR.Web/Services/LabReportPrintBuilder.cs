using System.Globalization;
using EMR.Web.Models.DTOs;
using EMR.Web.Models.Entities;
using EMR.Web.Models.ViewModels;

namespace EMR.Web.Services;

/// <summary>
/// Builds the printable Lab Report model. Pure (no I/O) so the rules can be tested in isolation.
///
/// Rules
///  - Only tests that are Validated (status 3) or Approved (status 5) with a value are printed;
///    pending / submitted / draft / re-collect / rejected tests are left out.
///  - Scope (which tests print): "all" (default: validated + approved), "approved" (approved only, never watermarked) or
///    "pending" (validated but not yet approved only, always watermarked). Entry page prints the two separately
///    while a bill is part approved / part validated.
///  - "NOT APPROVED" watermark: shown when any printed test is validated but not yet approved.
///  - "Final Report": every test ON THIS REPORT is approved (the ones left out are simply not reported yet);
///    otherwise "Provisional Report". A report whose tests are all approved while other tests of the bill are
///    still to come is a final report for what it contains, so it is labelled "Final Report (Partial)".
///  - A new page starts for every Department + Test Category. Within a page: Package heading -> Profile
///    heading -> tests, and standalone investigations each get their own heading. A package or profile
///    is never split across sections: it is placed under the section of its first test.
/// </summary>
public static class LabReportPrintBuilder
{
    private const int StatusValidated = 3;
    private const int StatusApproved = 5;

    public const string ScopeAll = "all";
    public const string ScopeApproved = "approved";
    public const string ScopePending = "pending";

    /// <summary>Normalises a requested scope; anything unknown means "all" (the pre-existing behaviour).</summary>
    public static string NormalizeScope(string? scope) =>
        string.Equals(scope, ScopeApproved, StringComparison.OrdinalIgnoreCase) ? ScopeApproved
        : string.Equals(scope, ScopePending, StringComparison.OrdinalIgnoreCase) ? ScopePending
        : ScopeAll;

    public static LabReportPrintViewModel Build(
        LabReportingOrderDetailDto detail,
        LabOrderDetailDto? order,
        LabReportPrintMetaDto? meta,
        HospitalSettings? settings,
        BranchMaster? billingBranch,
        string printedBy,
        DateTime now,
        string scope = ScopeAll,
        IReadOnlyList<LabReportSignoffLevelDto>? signoffLevels = null)
    {
        var items = detail.Items ?? new List<LabReportingItemDto>();
        var activeItems = items.Where(IsActiveTest).ToList();
        var included = IncludedItems(activeItems, scope);

        var sampleMeta = (meta?.Samples ?? new List<LabReportSampleMetaDto>())
            .GroupBy(s => s.SamplecollectionID)
            .ToDictionary(g => g.Key, g => g.First());

        // SQLScripts/2611: only the lab remarks marked "Print on Report"; a remark kept for the lab only is left out - and
        // its key is known, so the copy on the test row (GroupLabRemarks) is not printed in its place either
        var allRemarks = (detail.GroupRemarks ?? new List<LabReportGroupRemarkDto>())
            .Where(r => !string.IsNullOrWhiteSpace(r.GroupKey) && !string.IsNullOrWhiteSpace(r.LabRemarks)).ToList();
        var remarkKeys = new HashSet<string>(allRemarks.Select(r => r.GroupKey), StringComparer.OrdinalIgnoreCase);
        var remarksByKey = allRemarks.Where(r => r.PrintOnReport)
            .GroupBy(r => r.GroupKey, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(g => g.Key, g => g.First().LabRemarks!, StringComparer.OrdinalIgnoreCase);

        var summary = Summarize(detail, scope);

        var vm = new LabReportPrintViewModel
        {
            LabOrderId = detail.LabOrderId,
            BillNo = detail.BillNo,
            TokenNo = detail.TokenNo,
            IncludedTestCount = summary.IncludedTestCount,
            ExcludedTestCount = summary.ExcludedTestCount,
            IsFinal = summary.IsFinal,
            ShowNotApprovedWatermark = summary.ShowNotApprovedWatermark,
            PrintedBy = printedBy,
            PrintedOn = now
        };

        FillLetterhead(vm, settings);
        FillPatient(vm, detail, order);
        FillClient(vm, detail, order, meta, settings, billingBranch);
        // Pre-printed letterhead: Hospital Settings > LAB > Required B2C Lab Report Print Header (B2B always prints it)
        vm.ShowLetterhead = vm.IsB2B || (settings?.LabB2CReportPrintHeaderRequired ?? true);
        // Hospital Settings > LAB > Print Conditions of Reporting (SQLScripts/2615): the report's last page; default No
        vm.ShowConditions = settings?.LabReportConditionsPrintRequired ?? false;

        // ── Specimen timestamps ───────────────────────────────────────────────
        vm.Barcodes = string.Join(", ", included.Select(i => i.BarcodeNo).Where(b => !string.IsNullOrWhiteSpace(b)).Distinct());
        var collectedTimes = included
            .Where(i => i.Samplecollectiondate.HasValue)
            .Select(i => i.Samplecollectiondate!.Value.Date + (i.Samplecollectiontime ?? TimeSpan.Zero))
            .ToList();
        vm.Collected = collectedTimes.Count > 0 ? collectedTimes.Min() : null;

        var receivedTimes = included
            .Select(i => sampleMeta.TryGetValue(i.SamplecollectionID, out var m) ? m.ReceivedDate : null)
            .Where(d => d.HasValue)
            .Select(d => d!.Value)
            .ToList();

        var reportedTimes = included
            .Select(i => i.ApprovedDate ?? i.ValidatedDate)
            .Where(d => d.HasValue)
            .Select(d => d!.Value)
            .ToList();
        vm.Reported = reportedTimes.Count > 0 ? reportedTimes.Max() : null;
        vm.Received = LabReportPrintViewModel.ReceivedAt(receivedTimes.Count > 0 ? receivedTimes.Min() : null, vm.Collected, vm.Reported);

        vm.Sections = BuildSections(included, sampleMeta, remarksByKey, remarkKeys);
        vm.HasCritical = vm.Sections.SelectMany(s => s.Groups).SelectMany(g => g.Rows).Any(r => r.IsCritical);

        FillSignatories(vm, meta);
        FillLevelSignatories(vm, signoffLevels);
        FillProcessingLab(vm, meta, detail);

        return vm;
    }

    /// <summary>
    /// The tests this scope prints, laid out exactly as the report lays them out (Department > Category sections; a package,
    /// profile or standalone test per group, with its SampleIds) - LAB > Lab Report Dispatch lists them to tick the tests
    /// printed together on the same page.
    /// </summary>
    /// <summary>
    /// The Numeric Report Print test picker (SQLScripts/2613; Lab Report Dispatch, and Lab Report Entry with Custom Print, 2635):
    /// the tests the report prints in this scope, laid out as the report lays them out (Department > Category; a package /
    /// profile / standalone test each, with its SampleCollection ids).
    /// </summary>
    public static List<object> PickerSections(LabReportingOrderDetailDto detail, LabReportPrintMetaDto? meta, string scope)
    {
        var items = (detail.Items ?? new List<LabReportingItemDto>())
            .GroupBy(i => i.SamplecollectionID).ToDictionary(g => g.Key, g => g.First());
        return PrintableSections(detail, meta, scope).Select(sec => (object)new
        {
            department = sec.DepartmentName,
            category = sec.CategoryName,
            // 2690: a profile with NABL and other tests is listed twice under its own name - its NABL tests (NABL Group Print)
            // and its other tests (printed apart with the same profile heading); ticking both prints the profile whole
            tests = sec.Groups.SelectMany(g => g.NablPart == null
                    ? new[] { (g, g.SampleIds, g.IsNabl) }
                    : new[] { (g, g.NablPart.SampleIds, true), (g, g.SampleIds.Except(g.NablPart.SampleIds).ToList(), false) })
                .Select(x =>
            {
                var (g, ids, isNabl) = x;
                var first = ids.Count > 0 ? items.GetValueOrDefault(ids[0]) : null;
                var approved = ids.Count(id => items.GetValueOrDefault(id)?.ReportStatusId == 5);
                return new
                {
                    title = g.Title ?? g.PackageHeading ?? first?.PackageName ?? "Tests",
                    package = string.IsNullOrWhiteSpace(first?.PackageName) || first!.PackageName == "—" ? null : first.PackageName,
                    sampleIds = ids,
                    parameters = ids.Count,
                    approved,
                    validated = ids.Count - approved,
                    nabl = isNabl,   // 2690: NABL Group Print
                    split = g.NablPart != null   // 2690: part of a profile (its NABL tests, or its other tests)
                };
            }).ToList()
        }).ToList();
    }

    /// <summary>
    /// Numeric Report Print > NABL Group Print (SQLScripts/2690): only the NABL accredited tests are printed (sections marked
    /// IsNabl, with NABL Logo 1 beside the signatures), in the report's Department / Category order; a test that is not NABL
    /// accredited (Investigation Master flag of the test itself - also inside a profile, whose heading then prints with its
    /// NABL tests only) is left out.
    /// False (nothing changed) when none of the printed tests is NABL accredited.
    /// </summary>
    public static bool ApplyNablGroups(LabReportPrintViewModel vm)
    {
        if (!vm.Sections.Any(s => s.Groups.Any(g => g.IsNabl || g.NablPart != null))) return false;
        vm.Sections = vm.Sections
            .Select(s => new LabReportSection
            {
                DepartmentName = s.DepartmentName, CategoryName = s.CategoryName, IsNabl = true,
                // a profile with NABL and other tests keeps its heading with the NABL tests only
                Groups = s.Groups.Select(g => g.IsNabl ? g : g.NablPart).OfType<LabReportGroup>().ToList()
            })
            .Where(s => s.Groups.Count > 0).ToList();
        // the preview's "n test(s) on this report" counts only the NABL tests printed
        vm.IncludedTestCount = vm.Sections.SelectMany(s => s.Groups).Sum(g => g.SampleIds.Count);
        vm.NablGroupPrint = true;
        return true;
    }

    /// <summary>"12,15,18" -> the SampleCollection ids of the tests ticked in the test picker; null = the whole report.</summary>
    public static List<long>? ParseSampleIds(string? tests)
    {
        if (string.IsNullOrWhiteSpace(tests)) return null;
        return tests.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(t => long.TryParse(t, out var v) ? v : 0).Where(v => v > 0).Distinct().Take(2000).ToList();
    }

    public static List<LabReportSection> PrintableSections(LabReportingOrderDetailDto detail, LabReportPrintMetaDto? meta, string scope = ScopeAll)
    {
        var included = IncludedItems((detail.Items ?? new List<LabReportingItemDto>()).Where(IsActiveTest).ToList(), scope);
        var sampleMeta = (meta?.Samples ?? new List<LabReportSampleMetaDto>())
            .GroupBy(s => s.SamplecollectionID)
            .ToDictionary(g => g.Key, g => g.First());
        return BuildSections(included, sampleMeta, new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase),
            new HashSet<string>(StringComparer.OrdinalIgnoreCase));
    }

    /// <summary>The print-state rules on their own: what prints, whether it is final, and whether it is watermarked.</summary>
    public static (int IncludedTestCount, int ExcludedTestCount, bool IsFinal, bool ShowNotApprovedWatermark) Summarize(LabReportingOrderDetailDto detail, string scope = ScopeAll)
    {
        var activeItems = (detail.Items ?? new List<LabReportingItemDto>()).Where(IsActiveTest).ToList();
        var included = IncludedItems(activeItems, scope);

        // Final / provisional describes what is printed, exactly like the watermark: a report carrying only
        // approved tests is final, even when other tests of the bill have not been reported yet.
        return (
            included.Count,
            activeItems.Count - included.Count,
            included.Count > 0 && included.All(i => i.ReportStatusId == StatusApproved),
            included.Any(i => i.ReportStatusId != StatusApproved));
    }

    private static List<LabReportingItemDto> IncludedItems(List<LabReportingItemDto> activeItems, string scope = ScopeAll)
    {
        scope = NormalizeScope(scope);
        return activeItems
            .Where(i => HasValue(i) && scope switch
            {
                ScopeApproved => i.ReportStatusId == StatusApproved,
                ScopePending => i.ReportStatusId == StatusValidated,
                _ => i.ReportStatusId == StatusValidated || i.ReportStatusId == StatusApproved
            })
            .ToList();
    }

    // ═════════════════════════ header / patient / client ═════════════════════════

    private static void FillLetterhead(LabReportPrintViewModel vm, HospitalSettings? s)
    {
        if (s == null) return;
        vm.BranchId = s.BranchId;   // its Print Templates Lab Report template (SQLScripts/2324)
        if (!string.IsNullOrWhiteSpace(s.HospitalName)) vm.HospitalName = s.HospitalName;
        if (!string.IsNullOrWhiteSpace(s.HospitalType)) vm.HospitalType = s.HospitalType;
        vm.HospitalLogoPath = s.LogoPath;
        vm.NablLogoPath = s.NablLogoPath1;   // 2684 / 2690: NABL Logo 1, printed on the NABL pages of NABL Group Print
        vm.HospitalAddress = s.Address;
        vm.HospitalPhone = s.ContactNumber1;
        vm.HospitalEmail = s.EmailAddress;
        vm.HospitalWebsite = s.Website;
        vm.RegistrationNumber = s.RegistrationNumber;
        // "Not Applied" / "None" is not worth printing on a report letterhead
        var nabh = s.NabhStatus?.Trim();
        bool showNabh = !string.IsNullOrWhiteSpace(nabh)
            && !new[] { "not applied", "n/a", "na", "none", "not applicable" }.Contains(nabh!.ToLowerInvariant());
        if (showNabh)
        {
            vm.NabhLine = string.IsNullOrWhiteSpace(s.NabhCertificateNo)
                ? $"NABH: {s.NabhStatus}"
                : $"NABH: {s.NabhStatus} (Cert. No. {s.NabhCertificateNo})";
        }
    }

    private static void FillPatient(LabReportPrintViewModel vm, LabReportingOrderDetailDto detail, LabOrderDetailDto? order)
    {
        vm.PatientName = order?.PatientName ?? detail.PatientName;
        vm.PatientCode = order?.PatientCode ?? detail.PatientCode;
        vm.PatientPhone = order?.PhoneNumber ?? detail.PhoneNumber;
        vm.PatientAddress = order?.Address ?? detail.Address;
        vm.BillDate = LabReportPrintViewModel.BillDateOf(order?.CreatedDate, order?.OrderDate ?? detail.OrderDate);
        // Referring doctor recorded on the bill; "Self" when the patient was not referred.
        var refDoctor = order?.ReferralDoctorName ?? detail.ReferralDoctorName;
        vm.RefDoctor = string.IsNullOrWhiteSpace(refDoctor) ? "Self" : refDoctor.Trim();

        var gender = order?.Gender ?? detail.Gender;
        var age = order != null && !string.IsNullOrWhiteSpace(order.FormattedAge)
            ? order.FormattedAge
            : (detail.Age.HasValue ? $"{detail.Age} Y" : string.Empty);
        vm.AgeGender = string.IsNullOrWhiteSpace(age)
            ? (gender ?? "—")
            : (string.IsNullOrWhiteSpace(gender) ? age : $"{age} /{gender}");
    }

    /// <summary>
    /// Client box. B2C billing: the billing Branch (code / name / address / phone).
    /// B2B billing: the Franchise or Company the order was billed to (labels follow the partner type).
    /// </summary>
    private static void FillClient(LabReportPrintViewModel vm, LabReportingOrderDetailDto detail, LabOrderDetailDto? order,
                                   LabReportPrintMetaDto? meta, HospitalSettings? settings, BranchMaster? branch)
    {
        var partner = meta?.Client;
        if (partner != null || order?.IsB2B == true)
        {
            var isFranchise = partner != null
                ? string.Equals(partner.ClientType, "FRANCHISE", StringComparison.OrdinalIgnoreCase)
                : !string.Equals(order?.AgentType, "C", StringComparison.OrdinalIgnoreCase);

            vm.IsB2B = true;
            vm.ClientLabel = isFranchise ? "Franchise" : "Company";
            vm.ClientCode = partner?.Code ?? order?.AgentCode;
            vm.ClientName = partner?.Name ?? order?.AgentName;
            vm.ClientAddress = partner?.Address;   // franchises have no address on record
            vm.ClientPhone = partner?.Phone;
            return;
        }

        vm.ClientLabel = "Branch";
        vm.ClientCode = branch?.BranchCode;
        vm.ClientName = branch?.BranchName ?? order?.BranchName ?? detail.BranchName;
        vm.ClientAddress = !string.IsNullOrWhiteSpace(settings?.Address) ? settings!.Address : branch?.Address;
        vm.ClientPhone = settings?.ContactNumber1;
    }

    private static void FillSignatories(LabReportPrintViewModel vm, LabReportPrintMetaDto? meta)
    {
        if (meta?.Signatories == null) return;

        List<LabReportSignatory> Pick(string role) => meta.Signatories
            .Where(s => string.Equals(s.SignRole, role, StringComparison.OrdinalIgnoreCase) && !string.IsNullOrWhiteSpace(s.FullName))
            .GroupBy(s => s.UserId)
            .Select(g => g.First())
            .Select(s => new LabReportSignatory
            {
                Name = s.FullName!,
                Qualification = !string.IsNullOrWhiteSpace(s.Qualification) ? s.Qualification!.Trim() : s.IsPathologist ? "Pathologist" : null,   // 2685
                RegistrationNo = !string.IsNullOrWhiteSpace(s.RegistrationNo) ? s.RegistrationNo : s.CertificationNo
            })
            .ToList();

        vm.ValidatedBy = Pick("VALIDATED");
        vm.ApprovedBy = Pick("APPROVED");
    }

    /// <summary>The approval-flow levels already signed, in order, each printed as its own signature block.</summary>
    private static void FillLevelSignatories(LabReportPrintViewModel vm, IReadOnlyList<LabReportSignoffLevelDto>? levels)
    {
        if (levels == null || levels.Count == 0) return;

        vm.LevelSignatories = levels
            .Where(l => !string.IsNullOrWhiteSpace(l.FullName))
            .OrderBy(l => l.LevelNo)
            .Select(l => new LabReportLevelSignatory
            {
                LevelNo = l.LevelNo,
                TotalLevels = l.TotalLevels,
                LevelTitle = string.IsNullOrWhiteSpace(l.LevelTitle) ? $"Signatory {l.LevelNo}" : l.LevelTitle,
                IsFinalLevel = l.IsFinalLevel,
                Name = l.FullName!,
                Qualification = !string.IsNullOrWhiteSpace(l.Qualification) ? l.Qualification!.Trim() : l.IsPathologist ? "Pathologist" : null,   // 2685
                RegistrationNo = l.RegistrationNo,
                SignedOn = l.SignedOn
            })
            .ToList();
    }

    private static void FillProcessingLab(LabReportPrintViewModel vm, LabReportPrintMetaDto? meta, LabReportingOrderDetailDto detail)
    {
        var lab = meta?.ProcessingLab;
        if (lab == null)
        {
            vm.ProcessingLabName = detail.BranchName;
            return;
        }

        vm.ProcessingLabName = lab.BranchName;
        vm.ProcessingLabAddress = string.Join(", ", new[] { lab.Address, lab.City, lab.State, lab.Pincode }
            .Where(p => !string.IsNullOrWhiteSpace(p)));
    }

    // ═════════════════════════ results: sections / groups / rows ═════════════════════════

    private sealed class Unit
    {
        public string Key = string.Empty;
        public string? PackageName;
        public string DepartmentName = "General";
        public string CategoryName = "Other";
        public int CategoryOrder = 9999;
        public int SubCategoryOrder = 9999;   // SQLScripts/2623: the lowest of its tests
        public List<SubGroup> SubGroups = new();
    }

    private sealed class SubGroup
    {
        public string Key = string.Empty;
        public string? Title;
        public List<LabReportingItemDto> Items = new();
    }

    private static List<LabReportSection> BuildSections(
        List<LabReportingItemDto> included,
        Dictionary<long, LabReportSampleMetaDto> sampleMeta,
        Dictionary<string, string> remarksByKey, HashSet<string> remarkKeys)
    {
        // 1. Top-level units (package | profile | standalone test) in first-appearance order.
        var units = new List<Unit>();
        var unitByKey = new Dictionary<string, Unit>();

        foreach (var item in included)
        {
            string unitKey;
            string subKey;
            string? subTitle;
            string? packageName = null;

            bool hasPackage = HasName(item.PackageName);
            bool hasProfile = HasName(item.ProfileName);
            string profKey = $"PRF_{item.ProfileId?.ToString() ?? item.ProfileName}";

            if (hasPackage)
            {
                unitKey = $"PKG_{item.PackageId?.ToString() ?? item.PackageName}";
                packageName = item.PackageName;
                subKey = hasProfile ? profKey : $"{unitKey}#direct";
                subTitle = hasProfile ? item.ProfileName : null;
            }
            else if (hasProfile)
            {
                unitKey = profKey;
                subKey = profKey;
                subTitle = item.ProfileName;
            }
            else
            {
                unitKey = $"INV_{item.InvestigationID}";
                subKey = unitKey;
                subTitle = item.TestName;
            }

            if (!unitByKey.TryGetValue(unitKey, out var unit))
            {
                // A unit's home section is decided by its FIRST test so a profile/package is never split.
                sampleMeta.TryGetValue(item.SamplecollectionID, out var m);
                unit = new Unit
                {
                    Key = unitKey,
                    PackageName = packageName,
                    DepartmentName = string.IsNullOrWhiteSpace(m?.DepartmentName) ? (item.DepartmentName ?? "General") : m!.DepartmentName!,
                    CategoryName = string.IsNullOrWhiteSpace(m?.CategoryName) ? "Other" : m!.CategoryName!,
                    CategoryOrder = m?.CategoryOrder ?? 9999
                };
                unitByKey[unitKey] = unit;
                units.Add(unit);
            }

            var sub = unit.SubGroups.FirstOrDefault(s => s.Key == subKey);
            if (sub == null)
            {
                sub = new SubGroup { Key = subKey, Title = subTitle };
                unit.SubGroups.Add(sub);
            }
            sub.Items.Add(item);
            unit.SubCategoryOrder = Math.Min(unit.SubCategoryOrder, item.SubCategoryOrder);
        }

        // 2. Sections: Department -> Category (display order), each one starts a new printed page.
        var sections = new List<LabReportSection>();
        var ordered = units
            .Select((u, idx) => (u, idx))
            .OrderBy(x => x.u.DepartmentName, StringComparer.OrdinalIgnoreCase)
            .ThenBy(x => x.u.CategoryOrder)
            .ThenBy(x => x.u.CategoryName, StringComparer.OrdinalIgnoreCase)
            .ThenBy(x => x.u.SubCategoryOrder)   // SQLScripts/2623: Test Sub Category Display Order
            .ThenBy(x => x.idx);

        foreach (var (unit, _) in ordered)
        {
            var section = sections.FirstOrDefault(s =>
                string.Equals(s.DepartmentName, unit.DepartmentName, StringComparison.OrdinalIgnoreCase) &&
                string.Equals(s.CategoryName, unit.CategoryName, StringComparison.OrdinalIgnoreCase));
            if (section == null)
            {
                section = new LabReportSection { DepartmentName = unit.DepartmentName, CategoryName = unit.CategoryName };
                sections.Add(section);
            }

            bool firstOfPackage = true;
            foreach (var sub in unit.SubGroups)
            {
                // 2690: each test follows its own Investigation Master "NABL Accredited Test" flag, also inside a profile
                bool IsNablItem(LabReportingItemDto i) => sampleMeta.TryGetValue(i.SamplecollectionID, out var nm) && nm.IsNabl;
                var group = MakeGroup(sub, unit.PackageName != null && firstOfPackage ? unit.PackageName : null);
                group.IsNabl = sub.Items.Count > 0 && sub.Items.All(IsNablItem);
                if (!group.IsNabl && sub.Items.Any(IsNablItem))
                {
                    // a profile with NABL and other tests: NABL Group Print prints the profile heading with its NABL tests only
                    var nablSub = new SubGroup { Key = sub.Key, Title = sub.Title, Items = sub.Items.Where(IsNablItem).ToList() };
                    group.NablPart = MakeGroup(nablSub, group.PackageHeading);
                    group.NablPart.IsNabl = true;
                }
                firstOfPackage = false;
                section.Groups.Add(group);
            }

            LabReportGroup MakeGroup(SubGroup sub, string? packageHeading)
            {
                return new LabReportGroup
                {
                    PackageHeading = packageHeading,
                    Title = sub.Title,
                    SampleType = string.Join(" / ", sub.Items
                        .Select(i => i.SampleTypeName)
                        .Where(n => !string.IsNullOrWhiteSpace(n))
                        .Select(n => n!.Trim().ToUpperInvariant())
                        .Distinct()),
                    Rows = sub.Items.Select(BuildRow).ToList(),
                    Notes = BuildNotes(sub),
                    LabRemarks = BuildLabRemarks(sub, remarksByKey, remarkKeys),
                    SampleIds = sub.Items.Select(i => i.SamplecollectionID).ToList()
                };
            }

            // Package-level lab remark goes under the last group of the package.
            if (unit.PackageName != null && remarksByKey.TryGetValue(unit.Key, out var pkgRemark) && section.Groups.Count > 0)
            {
                section.Groups[^1].LabRemarks.AddRange(SplitLines(pkgRemark));
            }
        }

        return sections;
    }

    /// <summary>
    /// The Lab Remarks of the test / profile marked "Print on Report" (SQLScripts/2611) - their own block above the
    /// interpretation. Same GroupKey scheme the Entry page uses: PRF_&lt;id|name&gt; / INV_&lt;id&gt;.
    /// </summary>
    private static List<string> BuildLabRemarks(SubGroup sub, Dictionary<string, string> remarksByKey, HashSet<string> remarkKeys)
    {
        var groupKey = sub.Key.StartsWith("PRF_", StringComparison.Ordinal)
            ? sub.Key
            : $"INV_{sub.Items[0].InvestigationID}";
        if (remarksByKey.TryGetValue(groupKey, out var groupRemark)) return SplitLines(groupRemark).ToList();
        if (remarkKeys.Contains(groupKey)) return [];   // a remark of its own, not to be printed
        // an older entry without a remark of its own: the copy on the test row
        var fallback = sub.Items.Select(i => i.GroupLabRemarks).FirstOrDefault(r => !string.IsNullOrWhiteSpace(r));
        return string.IsNullOrWhiteSpace(fallback) ? [] : SplitLines(fallback).ToList();
    }

    /// <summary>The interpretation: each test's own remarks / interpretation text.</summary>
    private static List<string> BuildNotes(SubGroup sub)
    {
        var notes = new List<string>();

        // Per-test remarks / interpretation
        foreach (var item in sub.Items)
        {
            var remark = item.Remarks?.Trim();
            if (string.IsNullOrWhiteSpace(remark)) continue;

            var line = sub.Items.Count > 1 ? $"{item.TestName}: {remark}" : remark;
            if (!notes.Contains(line, StringComparer.OrdinalIgnoreCase)) notes.Add(line);
        }

        return notes;
    }

    private static LabReportRow BuildRow(LabReportingItemDto item)
    {
        var (flagText, abnormal, critical) = ResolveFlag(item);
        var result = (item.TestValue ?? string.Empty).Trim();
        // A narrative (descriptive) result is kept as formatted text in Template_Html; TestValue only says "Report Entered".
        if (IsNarrative(item))
            result = HtmlToText(item.TemplateHtml!);

        return new LabReportRow
        {
            InvestigationId = item.InvestigationID,
            TestName = item.TestName,
            Result = result,
            FlagText = flagText,
            IsAbnormal = abnormal,
            IsCritical = critical,
            RefRange = string.IsNullOrWhiteSpace(item.ReferenceRange) ? string.Empty : item.ReferenceRange.Trim(),
            Unit = item.UnitName?.Trim() ?? string.Empty,
            Method = item.MethodName?.Trim() ?? string.Empty,
            IsApproved = item.ReportStatusId == StatusApproved,
            IsLongText = result.Length > 40 || result.Contains('\n'),
            IsNarrative = IsNarrative(item)
        };
    }

    /// <summary>H / L from the stored flag (or computed from the reference limits), and "*" for critical values.</summary>
    internal static (string FlagText, bool IsAbnormal, bool IsCritical) ResolveFlag(LabReportingItemDto item)
    {
        var raw = (item.AbnormalFlag ?? string.Empty).Trim();
        // A picklist answer (Reporting Type Select) is flagged from its option's Is_Abnormal, not from a range.
        if (raw.Equals("Abnormal", StringComparison.OrdinalIgnoreCase))
            return ("A", true, false);
        // 'Panic' is the most severe critical value: printed with the same "*" marking.
        bool critical = raw.Equals("Critical", StringComparison.OrdinalIgnoreCase)
                     || raw.Equals("Panic", StringComparison.OrdinalIgnoreCase);

        string direction = raw.Equals("H", StringComparison.OrdinalIgnoreCase) ? "H"
                         : raw.Equals("L", StringComparison.OrdinalIgnoreCase) ? "L"
                         : string.Empty;

        // A Qualitative / Impression answer (Reference Range Type 2 / 3, SQLScripts/2619) is never H / L, even if it reads as a number.
        if (direction.Length == 0 && item.ReferenceRangeType <= 1 &&
            decimal.TryParse(item.TestValue, NumberStyles.Any, CultureInfo.InvariantCulture, out var value))
        {
            if (item.HighValue.HasValue && value > item.HighValue.Value) direction = "H";
            else if (item.LowValue.HasValue && value < item.LowValue.Value) direction = "L";
        }

        var text = critical
            ? (direction.Length > 0 ? $"* {direction}" : "*")
            : direction;

        return (text, direction.Length > 0 || critical, critical);
    }

    // ═════════════════════════ helpers ═════════════════════════

    /// <summary>A result written in the rich-text editor (any type other than Numeric / Select).</summary>
    private static bool IsNarrative(LabReportingItemDto i) =>
        !string.IsNullOrWhiteSpace(i.TemplateHtml)
        && !string.Equals(i.ReportingType?.Trim(), "Numeric", StringComparison.OrdinalIgnoreCase)
        && !string.Equals(i.ReportingType?.Trim(), "Select", StringComparison.OrdinalIgnoreCase);

    /// <summary>Editor HTML to printable text: one line per paragraph / list item / line break, entities decoded.</summary>
    internal static string HtmlToText(string html)
    {
        var text = System.Text.RegularExpressions.Regex.Replace(html, @"<\s*(br|/p|/div|/li|/h[1-6]|/tr)\s*/?>", "\n", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
        text = System.Text.RegularExpressions.Regex.Replace(text, @"<\s*li[^>]*>", "\u2022 ", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
        text = System.Text.RegularExpressions.Regex.Replace(text, "<[^>]+>", string.Empty);
        text = System.Net.WebUtility.HtmlDecode(text);
        return string.Join("\n", SplitLines(text));
    }

    private static bool IsActiveTest(LabReportingItemDto i) => i.CollectionstatusID != 3 && i.CollectionstatusID != 4;
    private static bool HasValue(LabReportingItemDto i) => !string.IsNullOrWhiteSpace(i.TestValue);
    private static bool HasName(string? n) => !string.IsNullOrWhiteSpace(n) && n != "—";

    private static IEnumerable<string> SplitLines(string text) =>
        text.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries)
            .Select(l => l.Trim())
            .Where(l => l.Length > 0);
}
