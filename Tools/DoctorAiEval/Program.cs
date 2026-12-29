using System.Diagnostics;
using System.Text.RegularExpressions;
using EMR.Api.Services.DoctorAi;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging.Abstractions;

// ── 1. visits as doctors write them: text | age | sex | expected condition(s), any of them ──
string[] cases =
[
    "c/o fever with bodyache x 2 days, headache|30|M|Viral fever;Dengue",
    "Running nose, sneezing and cough since yesterday. No fever|25|F|Upper resp;Allergic rhin",
    "pain in throat, difficulty swallowing, fever 101. tonsils enlarged|19|F|pharyngitis",
    "loose motions 6 episodes since morning with vomiting|34|M|gastroenteritis",
    "Blood in stool with loose motion, cramps, fever|41|M|Dysentery",
    "Burning micturition, increased frequency of urination|28|F|Urinary tract",
    "fever with chills, burning urine and right flank pain|36|F|Pyelonephritis",
    "Severe left flank pain radiating to groin, vomiting, blood in urine|38|M|stone",
    "heartburn and sour belching after meals for 2 months|45|M|Acid peptic",
    "gas problem and bloating after food|50|F|dyspepsia",
    "chest pain with sweating and pain radiating to left arm|58|M|coronary",
    "Breathlessness on exertion, swelling of both feet, orthopnea|66|M|Heart failure",
    "wheezing and shortness of breath at night, h/o asthma|22|F|asthma",
    "cough for 2 months with weight loss and evening rise of temperature|40|M|tuberculosis",
    "high fever, cough with yellow sputum, breathlessness|60|M|pneumonia",
    "throbbing headache on left side with photophobia and nausea|31|F|Migraine",
    "room spinning on turning head, nausea|52|F|Vertigo",
    "pain in both knees while climbing stairs since 1 year|62|F|Osteoarthritis",
    "joint pain in fingers with morning stiffness and swollen joints for 3 months|44|F|Rheumatoid",
    "sudden severe pain in big toe with swelling of joint|48|M|Gout",
    "low back pain radiating to right leg with tingling|46|M|radiculopathy",
    "backache after lifting weight|35|M|back pain",
    "neck pain with tingling in right hand|50|M|Cervical",
    "itchy rash all over body after eating prawns|27|F|urticaria",
    "ring shaped itchy lesion in groin|33|M|Fungal",
    "earache and fever, h/o cold|6|M|Otitis",
    "red eyes with watery discharge|12|F|Conjunctivitis",
    "tooth pain with gum swelling|39|M|Dental",
    "excess thirst, passing urine frequently, tired. FBS high sugar|51|M|diabetes",
    "tiredness, weight gain, constipation and hair fall|37|F|Hypothyroid",
    "weight loss, palpitations, heat intolerance|32|F|Hyperthyroid",
    "generalised weakness, looks pale, giddiness|29|F|anaemia",
    "yellow eyes, dark urine, loss of appetite and nausea|26|M|hepatitis",
    "irregular periods with weight gain and acne|23|F|Polycystic",
    "painful periods with lower abdominal cramps|18|F|dysmenorr",
    "white discharge with itching|30|F|Vaginitis",
    "poor stream of urine, nocturia, dribbling|68|M|prostatic",
    "fever with chills and rigor, sweating, alternate days|24|M|Malaria",
    "fever with pain behind eyes, joint pain and rash|21|M|Dengue",
    "right iliac fossa pain with vomiting and fever|20|M|appendicitis",
    "slurred speech and weakness of right side since morning|64|M|Stroke",
    "anxious, palpitations, unable to sleep|34|F|Anxiety",
    "sad mood, loss of interest, disturbed sleep for 2 months|43|F|Depressive",
    "facial heaviness, blocked nose and headache|29|M|sinusitis",
    "do din se bukhar aur badan dard|30|M|Viral fever;Dengue",
    "पेट में दर्द, दस्त और उल्टी|30|M|gastroenteritis",
    "missed period for 6 weeks with nausea|26|F|Pregnancy",
    "hard stools, passes motion once in 4 days|55|F|Constipation",
];

var words = (string t) => Regex.Matches(t.ToLowerInvariant(), "[a-z]{3,}").Select(m => m.Value);
var model = LiteModel.Train([], words);
LiteAnswer? Ask(LiteModel m, string text, int? age, string? sex, bool pregnant = false) => m.Suggest(text, [], age, sex, pregnant, words(text), ["After Food", "Before Food"]);
int top1 = 0, top3 = 0;
var sw = Stopwatch.StartNew();
foreach (var c in cases)
{
    var p = c.Split('|');
    var a = Ask(model, p[0], int.Parse(p[1]), p[2]);
    bool Is(int n) => a != null && a.Diagnoses.Take(n).Any(d => p[3].Split(';').Any(e => d.Name.Contains(e, StringComparison.OrdinalIgnoreCase)));
    if (Is(1)) top1++; if (Is(3)) top3++;
    if (!Is(1)) Console.WriteLine($"  {(Is(3) ? "2nd-3rd" : "MISSED ")} {p[0]} => {(a == null ? "nothing" : string.Join("; ", a.Diagnoses.Select(d => $"{d.Name} {d.P:0.00}")))}");
}
Console.WriteLine($"Conditions: first {top1}/{cases.Length}, in the first three {top3}/{cases.Length}. Training {model.TrainMs} ms, {sw.ElapsedMilliseconds / (double)cases.Length:0.0} ms an answer.");

// ── 2. safety ──
var failed = 0;
void Check(string what, bool ok) { if (!ok) { failed++; Console.WriteLine("  FAILED " + what); } }
Check("nonsense gives nothing", Ask(model, "aaas", 30, "M") == null);
Check("negated only gives nothing", Ask(model, "no fever, denies cough or vomiting", 30, "M") == null);
Check("negation reads the rest", LiteKnowledge.Read("no fever but cough present").SetEquals(["cough"]));
Check("no medicine for a child", Ask(model, "fever and cough", 5, "M")!.Medicines.Count == 0);
Check("no medicine without an age", Ask(model, "fever and cough", null, "M")!.Medicines.Count == 0);
Check("no medicine in pregnancy", Ask(model, "fever and cough", 25, "F", true)!.Medicines.Count == 0);
Check("no paracetamol with jaundice", Ask(model, "fever with jaundice", 30, "M")!.Medicines.All(m => !m.Name.StartsWith("Paracetamol")));
Check("no male patient with a female condition", Ask(model, "lower abdominal pain and white discharge", 30, "M")?.Diagnoses.All(d => !d.Name.Contains("Vaginitis")) ?? true);
Check("one symptom is never high", Ask(model, "cough", 30, "M")!.Diagnoses.All(d => d.Likelihood != "high"));
Check("ACS warns for an ECG", Ask(model, "chest pain with sweating", 55, "M")!.Cautions.Any(x => x.Contains("ECG")));
// learns from the hospital: 8 visits with an own diagnosis and medicine
var own = LiteModel.Train(Enumerable.Range(0, 8).Select(i => new LiteVisit("smile designing consult, enamel discolouration", ["Dental fluorosis"], ["Dental X-ray"],
    [new("Fluoride gel", "apply", "0-0-1", "", null, "")])).ToList(), words);
Check("learns the hospital's own diagnosis", Ask(own, "enamel discolouration", 30, "F") is { } o && o.Diagnoses[0].Name == "Dental fluorosis" && o.Medicines[0].Name == "Fluoride gel");
Check("still knows the rest", Ask(own, "burning micturition", 30, "F")!.Diagnoses[0].Name.StartsWith("Urinary"));

// ── 3. medical words in dictation ──
var fix = new LiteWords([]);
foreach (var (heard, want) in new[]
{
    ("known case of type two diabetes on met form in", "metformin"), ("hypertension on met foreman", "metformin"),
    ("tablet far say tomorrow five hundred milligram twice daily", "paracetamol 500 mg"), ("tablet pair are sit armor five hundred milligram", "paracetamol 500 mg"),
    ("burning my tuition since yesterday", "burning micturition"), ("fever for three days", "3 days"), ("tablet six fifty milligram", "six fifty"),
}) Check($"'{heard}' => '{fix.Correct(heard).Text}'", fix.Correct(heard).Text.Contains(want, StringComparison.OrdinalIgnoreCase));
// ordinary speech must stay as spoken
foreach (var plain in new[]
{
    "fever and body ache with dry cough", "patient complains of severe headache with nausea and vomiting", "throat is congested chest is clear abdomen soft and non tender",
    "pain is more in the morning and better after walking", "no history of diabetes or hypertension in the family", "she is taking medicine from another doctor for blood pressure",
    "advised to drink plenty of water and take rest at home", "follow up after one week with the reports", "swelling over the left ankle after a fall from the stairs",
    "father had a heart attack at the age of fifty five", "appetite is normal and sleep is disturbed", "he works in a factory and smokes ten cigarettes a day",
    "come back immediately if there is bleeding or difficulty in breathing", "avoid oily and spicy food and walk for thirty minutes every day",
    "tablet to be taken after breakfast for the pressure problem", "taking treatment from the local doctor without much benefit",
}) { var (t, changed) = fix.Correct(plain); Check($"changed plain speech: '{plain}' => '{t}'", !changed); }
Console.WriteLine($"Checks failed: {failed}");

// ── 4. recordings (optional) ──
if (args.Length > 0)
{
    var store = new AiModelStore(new ConfigurationBuilder().AddEnvironmentVariables().Build(), null!, NullLogger<AiModelStore>.Instance);
    using var speech = new LiteSpeechService(store, NullLogger<LiteSpeechService>.Instance);
    Console.WriteLine("Languages: " + string.Join(", ", speech.Languages()) + " " + LiteSpeechService.Problem());
    foreach (var f in Directory.GetFiles(args[0], "*.wav").Order())
    {
        var r = await speech.TranscribeAsync(File.ReadAllBytes(f), Path.GetFileName(f)[..2], fix, default);
        Console.WriteLine($"  {Path.GetFileName(f)} {r.Ms} ms: {r.Text}{(r.Heard == null ? "" : $"   [heard: {r.Heard}]")}");
    }
}
return failed;
