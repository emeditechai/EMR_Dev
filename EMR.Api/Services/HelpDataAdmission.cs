using System.Data;
using System.Globalization;
using System.Text.RegularExpressions;
using Dapper;
using EMR.Api.Models;

namespace EMR.Api.Services;

/// <summary>
/// Ask eMedi: an IPD number (SQLScripts/2718). "IP/HO/2627/000017", or the number of an IPD bill, medicine indent,
/// pharmacy issue, advance / refund receipt, claim or gate pass, answers with that admission's live data - patient, status,
/// day of stay, ward / bed, consultant, payer, the bill so far / advance / balance (as Current Billing Estimation) - and the
/// workflow steps still to do, each linking to its tab on the IPD patient page. Read only; IPD data scope only.
/// </summary>
public static partial class HelpData
{
    public const string Admission = "ADMISSION";

    // <prefix>/<branch code>/[<FY>/]<000001> (usp_Ipd_NextNumber; the IP prefix is set per branch, the FY part may be off)
    [GeneratedRegex(@"(?<![A-Z0-9/])[A-Z][A-Z0-9]{0,9}\s*/\s*[A-Z0-9][A-Z0-9-]{0,19}\s*/\s*(?:\d{4}\s*/\s*)?\d{6}(?![\d/])", RegexOptions.IgnoreCase)]
    private static partial Regex IpdDocNoRegex();

    /// <summary>The IPD document number in the question (spaces removed, upper case), or null.</summary>
    private static string? IpdDocNo(string raw) =>
        IpdDocNoRegex().Match(raw) is { Success: true } m ? Regex.Replace(m.Value, @"\s+", "").ToUpperInvariant() : null;

    private static readonly Dictionary<string, string> MatchNames = new(StringComparer.OrdinalIgnoreCase)
    {
        ["BILL"] = "IPD bill", ["INDENT"] = "medicine indent", ["ISSUE"] = "pharmacy issue", ["RECEIPT"] = "advance receipt",
        ["REFUND"] = "refund", ["CLAIM"] = "insurance claim", ["GATEPASS"] = "gate pass"
    };

    private static string StatusText(string? s) => s switch
    {
        "ADMITTED" => "Admitted", "DISCHARGE_ADVISED" => "Discharge advised", "BILL_FINAL" => "Final bill made, not yet discharged",
        "DISCHARGED" => "Discharged", "CANCELLED" => "Admission cancelled", _ => s ?? "—"
    };

    /// <summary>The admission answer; null when no admission has that number (the caller then tries it as a bill).</summary>
    private static async Task<HelpAnswer?> AdmissionAsync(IDbConnection db, HelpAskRequest r, string number, DateTime now)
    {
        const CommandType sp = CommandType.StoredProcedure;
        var rows = (await db.QueryAsync<IpdLookupRow>("dbo.usp_HelpData_IpdLookup", new { r.CompanyId, r.BranchId, Text = number }, commandType: sp)).ToList();
        if (rows.Count == 0) return null;
        var m = rows[0];
        var id = m.AdmissionId;

        // the bill so far, advance and balance: the same figures as Current Billing Estimation
        IpdLiveTotals? t = null;
        string? ward = null, bed = null, consultant = null, payer = null, ageSex = null;
        using (var sets = await db.QueryMultipleAsync("dbo.usp_Api_IpdEstimate_Live", new { r.CompanyId, AdmissionId = id, AsOf = now, ProjectTo = (DateTime?)null }, commandType: sp))
        {
            var h = await sets.ReadFirstOrDefaultAsync<IpdLiveHeader>();
            await sets.ReadAsync();   // heads
            t = await sets.ReadFirstOrDefaultAsync<IpdLiveTotals>();
            if (h is not null)
            {
                ward = h.WardName; bed = h.BedNumber;
                consultant = string.IsNullOrWhiteSpace(h.ConsultantDoctorName) ? null
                    : Regex.IsMatch(h.ConsultantDoctorName, @"^\s*dr\b", RegexOptions.IgnoreCase) ? h.ConsultantDoctorName.Trim() : "Dr " + h.ConsultantDoctorName.Trim();
                var type = string.IsNullOrWhiteSpace(h.PayerType) ? "Cash" : CultureInfo.InvariantCulture.TextInfo.ToTitleCase(h.PayerType.Trim().ToLowerInvariant());
                payer = string.Equals(type, "Cash", StringComparison.OrdinalIgnoreCase) || string.IsNullOrWhiteSpace(h.PayerName)
                    ? type : $"{type} · {h.PayerName}{(string.IsNullOrWhiteSpace(h.PolicyNo) ? "" : " · policy " + h.PolicyNo)}";
                ageSex = string.Join(" / ", new[] { h.AgeText, h.Gender }.Where(x => !string.IsNullOrWhiteSpace(x)));
            }
        }

        // the workflow: steps to do now, then the ones waiting for them (IPD patient page > Workflow)
        var steps = (await db.QueryAsync<IpdStepRow>("dbo.usp_Api_IpdWorkflow_Get",
            new { r.CompanyId, BranchId = r.BranchId ?? m.BranchId, AdmissionId = id, UserId = r.UserId ?? 0 }, commandType: sp)).ToList();
        var todo = steps.Where(s => s.State == "TODO").ToList();
        var wait = steps.Where(s => s.State == "WAIT").ToList();

        var day = Math.Max(1, (int)Math.Floor(((m.DischargeAt ?? now) - m.AdmissionAt).TotalDays) + 1);
        var status = StatusText(m.Status);
        var found = m.MatchKind == "ADMISSION" ? "" : $" (from {MatchNames.GetValueOrDefault(m.MatchKind, m.MatchKind.ToLowerInvariant())} {m.MatchNo})";
        var place = string.Join(" · ", new[] { ward, bed }.Where(x => !string.IsNullOrWhiteSpace(x)));

        var text = $"{m.PatientName} - {status.ToLowerInvariant()}{(m.IsOpen ? $", day {day} of stay" : m.DischargeAt is { } d ? $" on {d:dd MMM yyyy}" : "")}" +
                   $"{(m.IsOpen && place != "" ? $", {place}" : "")}{(string.IsNullOrWhiteSpace(consultant) ? "" : $", under {consultant}")}.";
        if (todo.Count > 0) text += $" Pending: {todo[0].Title}{(todo.Count > 1 ? $" (+{todo.Count - 1} more)" : "")}.";
        else if (m.IsOpen && wait.Count > 0) text += $" Next: {wait[0].Title}.";
        else if (!m.IsOpen) text += " All steps are done.";

        var facts = new List<HelpDataFact>
        {
            new() { Label = "IP no.", Value = m.IpNo + found },
            new() { Label = "Patient", Value = string.Join(" · ", new[] { m.PatientName, m.PatientCode, ageSex }.Where(x => !string.IsNullOrWhiteSpace(x))) },
            new() { Label = "Status", Value = status, Tone = m.Status switch { "DISCHARGED" => "good", "CANCELLED" => "bad", "ADMITTED" => null, _ => "warn" } },
            new() { Label = "Admitted", Value = $"{Date(m.AdmissionAt)}{(m.IsOpen ? $" · day {day}" : "")}" },
        };
        if (m.DischargeAt is not null) facts.Add(new() { Label = "Discharged", Value = $"{Date(m.DischargeAt)} · {day} day(s)" });
        if (m.IsOpen && place != "") facts.Add(new() { Label = "Ward / bed", Value = place });
        if (!string.IsNullOrWhiteSpace(consultant)) facts.Add(new() { Label = "Consultant", Value = consultant });
        if (!string.IsNullOrWhiteSpace(payer)) facts.Add(new() { Label = "Payer", Value = payer });
        if (t is not null && m.Status != "CANCELLED")
        {
            facts.Add(new() { Label = m.FinalBillNo is null ? "Bill so far" : "Bill amount", Value = Money(t.BillNow) });
            facts.Add(new() { Label = m.IsOpen ? "Advance" : "Advance / paid", Value = Money(t.NetAdvance), Tone = t.NetAdvance > 0 ? "good" : null });
            if (t.PayerShare > 0) facts.Add(new() { Label = "Payer share", Value = Money(t.PayerShare) });
            if (t.RefundDue > 0) facts.Add(new() { Label = "Refund due", Value = Money(t.RefundDue), Tone = "warn" });
            else facts.Add(new() { Label = "Balance due", Value = Money(t.BalanceDue), Tone = t.BalanceDue > 0 ? "bad" : "good" });
        }
        if (m.FinalBillNo is not null) facts.Add(new() { Label = "Final bill", Value = $"{m.FinalBillNo} · {Money(m.FinalBillNet ?? 0)}" });
        if (m.OpenIndentLines > 0) facts.Add(new() { Label = "Medicines awaiting pharmacy", Value = $"{m.OpenIndentLines} indent line(s)", Tone = "warn" });
        if (m.AwaitingReceive > 0) facts.Add(new() { Label = "Issued, not received in ward", Value = $"{m.AwaitingReceive} item(s)", Tone = "warn" });
        if (r.BranchId is null && m.BranchName is not null) facts.Insert(1, new() { Label = "Branch", Value = m.BranchName });

        var patient = $"/IpdAdmission/Patient?id={id}";
        string StepUrl(IpdStepRow s) => string.IsNullOrWhiteSpace(s.Tab) ? $"/IpdBeds/Index?tab=housekeeping&admissionId={id}" : $"{patient}&tab={Uri.EscapeDataString(s.Tab)}";
        var next = todo.Concat(m.IsOpen ? wait.Take(Math.Max(0, 6 - todo.Count)) : []).ToList();

        var a = new HelpAnswer
        {
            Found = true, Kind = "DATA", Code = "DATA:ADMISSION", Title = $"{m.IpNo} · {m.PatientName}", Text = text,
            Data = new HelpDataView
            {
                Facts = facts,
                Actions =
                [
                    new() { Title = "Open IPD patient", Url = patient, Icon = "bi-person-vcard", Primary = true },
                    new() { Title = "Current Billing Estimation", Url = $"/IpdEstimation/Patient?id={id}", Icon = "bi-calculator" },
                    new() { Title = "Medicines", Url = $"{patient}&tab=indent", Icon = "bi-capsule" },
                    new() { Title = "Billing", Url = $"{patient}&tab=billing", Icon = "bi-receipt" },
                    new() { Title = "Discharge", Url = $"{patient}&tab=discharge", Icon = "bi-box-arrow-right" }
                ]
            }
        };
        if (next.Count > 0)
        {
            a.Data.Columns = ["Next to do", "Status", "Note"];
            a.Data.Rows = next.Select(s => new HelpDataRow
            {
                Cells = [s.Title ?? s.StepKey ?? "", s.State == "TODO" ? (s.ActorIsMe == true ? "To do · you" : "To do") : "Waiting", s.Detail ?? ""],
                Url = StepUrl(s)
            }).ToList();
        }
        if (rows.Count > 1)
            a.Data.Note = "Also found: " + string.Join(", ", rows.Skip(1).Select(x => $"{x.IpNo} ({x.PatientName})")) + ".";
        return a;
    }

    private sealed class IpdLookupRow
    {
        public int AdmissionId { get; set; } public int BranchId { get; set; } public string? BranchName { get; set; } public string IpNo { get; set; } = "";
        public string MatchKind { get; set; } = ""; public string MatchNo { get; set; } = ""; public string? Status { get; set; } public bool IsOpen { get; set; }
        public DateTime AdmissionAt { get; set; } public DateTime? DischargeAt { get; set; } public string? PatientName { get; set; } public string? PatientCode { get; set; }
        public string? FinalBillNo { get; set; } public decimal? FinalBillNet { get; set; } public DateTime? FinalBillAt { get; set; }
        public int OpenIndentLines { get; set; } public int AwaitingReceive { get; set; }
    }
    private sealed class IpdLiveHeader
    {
        public string? Gender { get; set; } public string? AgeText { get; set; } public string? ConsultantDoctorName { get; set; } public string? BedNumber { get; set; }
        public string? WardName { get; set; } public string? PayerType { get; set; } public string? PayerName { get; set; } public string? PolicyNo { get; set; }
    }
    private sealed class IpdLiveTotals
    {
        public decimal BillNow { get; set; } public decimal NetAdvance { get; set; } public decimal PayerShare { get; set; } public decimal BalanceDue { get; set; } public decimal RefundDue { get; set; }
    }
    private sealed class IpdStepRow
    {
        public int Seq { get; set; } public string? StepKey { get; set; } public string? Title { get; set; } public string? State { get; set; } public string? Detail { get; set; }
        public string? Tab { get; set; } public bool? ActorIsMe { get; set; }
    }
}
