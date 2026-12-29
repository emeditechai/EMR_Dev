using System.Text.RegularExpressions;

namespace EMR.Common;

/// <summary>A saved Investigation / Medication list of the EMR: "id|name|...,id|name|...". A name may itself have commas
/// ("Thyroid Profile (T3, T4, TSH)", pulled from LAB), so a comma ends an item only when a new "id|" follows it.
/// The same rule is in DoctorDashboard.js.</summary>
public static partial class EmrListValue
{
    [GeneratedRegex(@",(?=[^,|]*\|)")]
    private static partial Regex NextItem();

    public static string[] Split(string? value) =>
        string.IsNullOrWhiteSpace(value) ? []
        : (value.Contains('|') ? NextItem().Split(value) : value.Split(',')).Select(x => x.Trim()).Where(x => x.Length > 0).ToArray();
}
