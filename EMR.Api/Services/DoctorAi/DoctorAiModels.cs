namespace EMR.Api.Services.DoctorAi;

public sealed record DoctorAiCaller(int CompanyId, int BranchId, int UserId);

/// <summary>Who the patient is and what this server can do, for the consultation popup.</summary>
public sealed class DoctorAiContext
{
    public bool Enabled { get; set; }                 // Hospital Settings > OPD > Doctor AI assistant (this branch)
    public string Engine { get; set; } = "FULL";      // Hospital Settings > OPD > AI engine: FULL (AI server) | LITE (ML.NET + small speech model)
    /// <summary>The languages voice dictation understands with this engine: en, hi, bn.</summary>
    public List<string> VoiceLanguages { get; set; } = [];
    public bool AssistantReady { get; set; }          // an AI model is installed on this server
    public bool VoiceReady { get; set; }              // a speech model is installed on this server
    public string? AssistantModel { get; set; }
    public string? VoiceModel { get; set; }
    public int? PatientId { get; set; }
    public int? AgeYears { get; set; }
    public int? AgeMonths { get; set; }
    public string? Gender { get; set; }
    public string? KnownAllergies { get; set; }
    public string? Speciality { get; set; }
    /// <summary>Medicine words that clash with the known allergies (the allergy words and their drug families).</summary>
    public List<string> AllergyTerms { get; set; } = [];
}

/// <summary>What the doctor has in the consultation popup so far.</summary>
public sealed class DoctorAiVisit
{
    public int OpdServiceId { get; set; }
    public int DoctorId { get; set; }
    public string? Complaint { get; set; }
    public string? History { get; set; }
    public string? Exam { get; set; }
    public string? Diagnosis { get; set; }
    public string? Advice { get; set; }
    public DoctorAiVitals? Vitals { get; set; }
    public List<DoctorAiPicked>? Tests { get; set; }
    public List<DoctorAiPicked>? Medicines { get; set; }
    /// <summary>The "Procedure" choices of the template's medicine field (After Food, …): the model picks from these.</summary>
    public List<string>? TimingOptions { get; set; }
}

public sealed class DoctorAiVitals
{
    public string? Bp { get; set; }
    public string? Pulse { get; set; }
    public string? Temp { get; set; }
    public string? SpO2 { get; set; }
    public string? Weight { get; set; }
    public string? Glucose { get; set; }
}

public sealed record DoctorAiPicked(int? Id, string? Name);

/// <summary>One suggestion: a diagnosis (free text), a test or a medicine (matched to the EMR masters when possible).</summary>
public sealed class DoctorAiItem
{
    public string Kind { get; set; } = "";            // DIAGNOSIS | TEST | MEDICINE
    public int? ItemId { get; set; }                  // EmrInvestigationMaster / EmrMedicationMaster id; null = not in the master
    public string Name { get; set; } = "";            // the master's name when matched, else what was suggested
    public string? Suggested { get; set; }            // what the model / the history said, when it differs from Name
    public string? Detail { get; set; }               // generic / strength / category
    public string? Reason { get; set; }
    public string? Likelihood { get; set; }           // diagnoses: high | medium | low
    public string? Dose { get; set; }
    public string? Frequency { get; set; }
    public string? Duration { get; set; }
    public string? Timing { get; set; }
    public int? Count { get; set; }                   // habits: in how many of the doctor's similar visits
    public bool AllergyClash { get; set; }
}

public sealed class DoctorAiHabits
{
    public int Visits { get; set; }                   // the doctor's saved consultations looked at
    public int Similar { get; set; }                  // of those, like this one (0 when nothing is written yet)
    public string? Basis { get; set; }                // the shared words ("fever, cough"); null = overall usual
    public List<DoctorAiItem> Diagnoses { get; set; } = [];
    public List<DoctorAiItem> Tests { get; set; } = [];
    public List<DoctorAiItem> Medicines { get; set; } = [];
}

public sealed class DoctorAiSuggestion
{
    public long? LogId { get; set; }
    public string Model { get; set; } = "";
    public long Ms { get; set; }
    public List<DoctorAiItem> Diagnoses { get; set; } = [];
    public List<DoctorAiItem> Tests { get; set; } = [];
    public List<DoctorAiItem> Medicines { get; set; } = [];
    public List<string> Cautions { get; set; } = [];
}

public sealed class DoctorAiActionRequest
{
    public long? LogId { get; set; }
    public int? DoctorId { get; set; }
    public int? OpdServiceId { get; set; }
    public string Source { get; set; } = "AI";        // AI | HABIT
    public string ItemKind { get; set; } = "";        // DIAGNOSIS | TEST | MEDICINE
    public int? ItemId { get; set; }
    public string ItemName { get; set; } = "";
    public string Action { get; set; } = "ADDED";     // ADDED | DISMISSED
}
