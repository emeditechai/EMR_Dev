namespace EMR.Api.Services;

/// <summary>
/// What an EMR template field holds for the Doctor AI assistant (SQLScripts/2713). The template designer may set it;
/// empty = Auto, worked out here from the field's type and name, so existing templates work without any setup.
/// </summary>
public static class EmrAiRoles
{
    public const string Complaint = "COMPLAINT", History = "HISTORY", Exam = "EXAM", Diagnosis = "DIAGNOSIS",
                        Investigation = "INVESTIGATION", Medication = "MEDICATION", Advice = "ADVICE", None = "NONE";

    private static readonly HashSet<string> All = [Complaint, History, Exam, Diagnosis, Investigation, Medication, Advice, None];

    // name words per role, checked in this order (the first hit wins)
    private static readonly (string Role, string[] Words)[] ByName =
    [
        (Complaint, ["complaint", "presenting", "c/o", "reason for visit"]),
        (Diagnosis, ["diagnos", "impression", "assessment", "icd"]),
        (Advice, ["advice", "advise", "plan", "instruction", "follow", "diet", "counsel", "remark", "note"]),
        (Exam, ["exam", "finding", "systemic", "general", "cvs", "respiratory", "abdomen", "cns", "local", "vital", "sign"]),
        (History, ["history", "illness", "symptom", "duration", "episode", "onset", "allerg", "habit", "smok", "alcohol", "social", "family", "occupation"])
    ];

    /// <summary>The stored role when it is a known one, otherwise the Auto role: the type, then the field's name, then
    /// its section's name ("Pallor" in "General Examination" = EXAM).</summary>
    public static string Resolve(string? stored, string? fieldName, string? fieldType, string? sectionName = null)
    {
        var s = stored?.Trim().ToUpperInvariant();
        if (!string.IsNullOrEmpty(s) && All.Contains(s)) return s;
        if (fieldType == "Investigation") return Investigation;
        if (fieldType == "Medication") return Medication;
        if (fieldType is not ("Text" or "TextArea" or "RichText" or "Select" or "MultiSelect")) return None;
        return ByWords(fieldName) ?? ByWords(sectionName) ?? None;
    }

    private static string? ByWords(string? text)
    {
        var n = (text ?? "").ToLowerInvariant();
        if (n.Length == 0) return null;
        foreach (var (role, words) in ByName)
            if (words.Any(n.Contains)) return role;
        return null;
    }
}
