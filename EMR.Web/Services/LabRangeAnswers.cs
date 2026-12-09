using EMR.Web.Models.DTOs;

namespace EMR.Web.Services;

/// <summary>
/// SQLScripts/2619: the Reference Range Type of a test's matched range decides how its result is entered.
/// 1 Quantitative - a number checked against Min / Max (as before); 2 Qualitative - an answer from the range's
/// Qualitative_Values; 3 Impression - an answer from the range's Impression_Text. Both lists are comma separated.
/// Used by Lab / Microbiology Report Entry (the dropdown) and by their saves (the answer must be one of these).
/// </summary>
public static class LabRangeAnswers
{
    public const int Quantitative = 1;
    public const int Qualitative = 2;
    public const int Impression = 3;

    /// <summary>The answers to choose from, in the order configured; empty for a Quantitative range (or no range).</summary>
    public static List<string> For(LabReportingItemDto item)
    {
        var source = item.ReferenceRangeType switch
        {
            Qualitative => item.QualitativeValues,
            Impression => item.ImpressionText,
            _ => null
        };
        if (string.IsNullOrWhiteSpace(source)) return new List<string>();

        return source.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                     .Distinct(StringComparer.OrdinalIgnoreCase)
                     .ToList();
    }

    /// <summary>True when the result is chosen from the range's answers (Qualitative / Impression with answers).</summary>
    public static bool IsPick(LabReportingItemDto item) => For(item).Count > 0;

    /// <summary>The configured answer matching a posted value (case-insensitive), or null when it is not one of them.</summary>
    public static string? Match(LabReportingItemDto item, string? value)
    {
        var v = value?.Trim();
        if (string.IsNullOrEmpty(v)) return null;
        return For(item).FirstOrDefault(a => string.Equals(a, v, StringComparison.OrdinalIgnoreCase));
    }
}
