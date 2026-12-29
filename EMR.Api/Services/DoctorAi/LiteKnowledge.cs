using System.Globalization;
using System.Text.RegularExpressions;

namespace EMR.Api.Services.DoctorAi;

/// <summary>
/// What the Lite AI engine knows before it learns from this hospital (DOCTOR_AI_VOICE_PLAN.md §12): the symptoms it can read
/// in a note (English, Hinglish, Hindi script), common outpatient conditions with how often each symptom goes with them,
/// the usual first tests, and symptomatic adult medicines only. Antibiotics, steroids, anti-diabetics, anti-hypertensives
/// and controlled drugs are left out on purpose: those come only from the doctors' own past prescriptions.
/// </summary>
public static partial class LiteKnowledge
{
    public sealed record Symptom(string Key, string Label, Regex Pattern);
    public sealed record Med(string Name, string Dose, string Frequency, string Duration, string? Timing, string Reason);
    /// <summary>Signs: symptom key to the share of such patients (0-1) who have it.</summary>
    public sealed record Condition(string Name, Dictionary<string, double> Signs, string[] Tests, Med[] Medicines,
        string? Sex = null, int MinAge = 0, int MaxAge = 130);

    private static Symptom S(string key, string label, string pattern) =>
        new(key, label, new Regex(pattern, RegexOptions.IgnoreCase | RegexOptions.Compiled | RegexOptions.CultureInvariant));

    public static readonly Symptom[] Symptoms =
    [
        S("fever", "fever", @"\bfever(ish)?\b|\bfebrile\b|\bpyrexia\b|\bbukhar\b|\bjwar\b|\btemperature raised\b|बुखार"),
        S("chills", "chills", @"\bchills?\b|\brigors?\b|\bshivering\b|\bkapkapi\b|कंपकंपी|ठंड लग"),
        S("cough", "cough", @"\bcough(ing)?\b|\bkhansi\b|\bkhasi\b|खांसी|खाँसी"),
        S("sputum", "sputum", @"\bsputum\b|\bphlegm\b|\bproductive cough\b|\bwet cough\b|\bbalgam\b|बलगम"),
        S("blood_sputum", "blood in sputum", @"\bh(a)?emoptysis\b|\bblood[- ](in|stained) (the )?(sputum|cough)\b|\bcoughing( up)? blood\b"),
        S("sore_throat", "sore throat", @"\bsore throat\b|\bthroat (pain|ache|irritation|congest\w*|is congested)\b|\bpain in (the )?throat\b|\bodynophagia\b|\bpainful swallowing\b|\bgale me[in]* (dard|kharash)\b|\btonsil\w*\b|गले में (दर्द|खराश)"),
        S("runny_nose", "runny / blocked nose", @"\brunny nose\b|\brhinorr?h(o)?ea\b|\b(blocked|stuffy) nose\b|\bnasal (congestion|blockage|discharge)\b|\bnose block\w*\b|\bcoryza\b|\b(common )?cold and cough\b|\bcough and cold\b|\bnazla\b|\bzukam\b|\bsardi\b|जुकाम|सर्दी"),
        S("sneezing", "sneezing", @"\bsneez\w*\b|\bcheenk\w*\b|छींक"),
        S("body_ache", "body ache", @"\bbody ?(ache|pain)s?\b|\bmyalgia\b|\bmuscle (pain|ache)s?\b|\bbadan dard\b|बदन (में )?दर्द|शरीर में दर्द"),
        S("headache", "headache", @"\bhead ?aches?\b|\bcephalgia\b|\bpain in (the )?head\b|\bsi?a?r (me[in]* )?dard\b|सि?र ?(में )?दर्द"),
        S("half_headache", "one-sided / throbbing headache", @"\b(one[- ]sided|unilateral|half[- ]sided|throbbing|pulsating|hemicranial?)( \w+)? head ?ache\b|\bmigraine\b|\bhead ?ache (on )?(one|left|right) side\b"),
        S("light_sensitive", "light / sound sensitivity", @"\bphotophobia\b|\bphonophobia\b|\b(light|sound) sensitiv\w*\b|\bsensitiv\w* to (light|sound)\b"),
        S("neck_stiff", "neck stiffness", @"\bneck (stiff\w*|rigidity)\b|\bstiff neck\b"),
        S("retro_orbital", "pain behind the eyes", @"\bretro[- ]?orbital pain\b|\bpain behind (the )?eyes?\b"),
        S("nausea", "nausea", @"\bnause\w*\b|\bji michl\w*\b|\bmatli\b|मतली|जी मिचला"),
        S("vomiting", "vomiting", @"\bvomit\w*\b|\bemesis\b|\bulti\b|उल्टी"),
        S("blood_vomit", "blood in vomit", @"\bh(a)?ematemesis\b|\bvomit\w* (of )?blood\b|\bblood in (the )?vomit\w*\b"),
        S("diarrhoea", "loose motions", @"\bdiarr?h(o)?ea\b|\bloose (motion|stool)s?\b|\bwatery (stool|motion)s?\b|\bdast\b|दस्त"),
        S("blood_stool", "blood in stool", @"\bblood in (the )?(stool|motion)s?\b|\bbloody (stool|diarr?h(o)?ea)\b|\bmel(a)?ena\b|\bdysentery\b|\bbleeding (per rectum|p/?r|while passing stool)\b|\bh(a)?ematochezia\b"),
        S("anal_pain", "pain / lump at the anus", @"\bpiles\b|\bh(a)?emorr?hoids?\b|\banal (pain|itching|mass|lump)\b|\bpain (while|during|on) (passing stool|defecation)\b|\bbawasir\b|बवासीर"),
        S("abdominal_pain", "abdominal pain", @"\b(abdominal|stomach|tummy|belly|loose abdominal) (\w+ )?(pain|ache|cramps?)\b|\bstomach ?ache\b|\bpain (in |over )?(the )?(\w+ )?(abdomen|stomach)\b|\bpain abdomen\b|\bpet (me[in]* )?dard\b|पेट ?(में )?दर्द"),
        S("rif_pain", "right lower abdominal pain", @"\bright (iliac|lower)( \w+)? (fossa|abdom\w*|quadrant)\b|\brif (pain|tender\w*)\b"),
        S("acidity", "acidity / upper abdominal burning", @"\bacidity\b|\bheart ?burn\b|\bepigastric (pain|burning|discomfort|tenderness)\b|\bacid reflux\b|\bsour (eructation|belch)\w*\b|\bburning (in|sensation in|over) (the )?(stomach|chest|epigast\w*|upper abdomen)\b|\bindigestion\b|\bdyspepsia\b|एसिडिटी|सीने में जलन"),
        S("bloating", "bloating / gas", @"\bbloat\w*\b|\bflatulence\b|\bgas(eous)? (problem|distension|trouble)\b|\bgas\b|\bbelching\b|गैस"),
        S("constipation", "constipation", @"\bconstipat\w*\b|\bhard stools?\b|\bkabz\b|\bqabz\b|कब्ज"),
        S("appetite_loss", "poor appetite", @"\b(loss of|poor|reduced|decreased|low) appetite\b|\banorexia\b|\bbhook na\w*\b|भूख (नहीं|कम)"),
        S("jaundice", "jaundice", @"\bjaundice\b|\bicter(us|ic)\b|\byellow(ish|ness)?( \w+){0,3} (eyes?|skin|urine|sclera)\b|\bpiliya\b|पीलिया"),
        S("dysuria", "burning urination", @"\bburning (micturition|urination|urine|while (passing )?urin\w*|during (micturition|urination))\b|\bdysuria\b|\bpain(ful)? (while|during|on)? ?(urinat\w*|micturition)\b|\bpeshab me[in]* jalan\b|पेशाब में जलन"),
        S("frequency", "frequent urination", @"\b(increased|frequent|urinary) (frequency|urination|micturition)( of (urine|urination|micturition))?\b|\bfrequency of (urine|urination|micturition)\b|\bpolyuria\b|\bnocturia\b|\bbar bar peshab\b|बार बार पेशाब"),
        S("urine_stream", "weak urine stream", @"\b(poor|weak|thin) (urinary |urine )?stream\b|\bhesitancy\b|\bincomplete (voiding|emptying)\b|\bdribbling\b"),
        S("blood_urine", "blood in urine", @"\bh(a)?ematuria\b|\bblood in (the )?urine\b|\bred(dish)? urine\b"),
        S("flank_pain", "flank pain", @"\bflank pain\b|\bloin (to groin )?pain\b|\brenal (colic|angle tenderness)\b|\bpain in (the )?(\w+ )?(flank|loin)\b"),
        S("thirst", "excess thirst", @"\b(excess\w*|increased) thirst\b|\bpolydipsia\b|\bthirsty\b|\bpyaas (zyada|jyada)\b|ज्यादा प्यास"),
        S("weight_loss", "weight loss", @"\bweight loss\b|\bloss of weight\b|\blosing weight\b|\blost weight\b|वजन (कम|घट)"),
        S("weight_gain", "weight gain", @"\bweight gain\b|\bgain(ed|ing)? (of )?weight\b|वजन बढ़"),
        S("fatigue", "tiredness / weakness", @"\bfatigue\b|\btired(ness)?\b|\bgenerali[sz]ed weakness\b|\bweakness\b|\bletharg\w*\b|\bmalaise\b|\bkamzori\b|\bthakan\b|कमजोरी|थकान"),
        S("pallor", "pallor", @"\bpallor\b|\bpale(ness)?\b|\ban(a)?emi(a|c)\b"),
        S("joint_pain", "joint pain", @"\bjoint (pain|ache)s?\b|\barthralgia\b|\bpolyarthralgia\b|\bpain in (the )?(\w+ )?joints?\b|\bjodo[n]? (me[in]* )?dard\b|जोड़ों (में|का) दर्द"),
        S("joint_swelling", "joint swelling", @"\bjoint swelling\b|\bswollen joints?\b|\bswelling (of|in|over) (the )?(\w+ )?(joints?|knees?|fingers|wrists?)\b"),
        S("morning_stiff", "morning stiffness", @"\bmorning stiffness\b|\bstiffness in (the )?morning\b"),
        S("knee_pain", "knee pain", @"\b(bilateral |both |left |right )?knees? (joint )?pain\b|\bpain in (the )?(\w+ )?knees?\b|\bghutn\w* (me[in]* )?dard\b|घुटन\w* (में )?दर्द"),
        S("toe_pain", "painful big toe", @"\b(big|great) toe\b|\bpodagra\b"),
        S("back_pain", "back pain", @"\b(low(er)? )?back ?(pain|ache)\b|\blumbago\b|\bpain in (the )?(\w+ )?back\b|\bkamar (me[in]* )?dard\b|कमर (में )?दर्द"),
        S("leg_radiation", "pain going down the leg", @"\bradiat\w*( \w+){0,3} (leg|thigh|buttock|limb)s?\b|\bsciatica\b|\bpain (going )?down (the )?(\w+ )?leg\b"),
        S("neck_pain", "neck pain", @"\bneck (pain|ache)\b|\bcervical (pain|spond\w*)\b|\bpain in (the )?neck\b|गर्दन (में )?दर्द"),
        S("arm_radiation", "pain / tingling down the arm", @"\bradiat\w*( \w+){0,3} arms?\b|\btingling( \w+){0,3} (arm|hand|finger)s?\b"),
        S("chest_pain", "chest pain", @"\bchest (pain|tightness|heaviness|discomfort)\b|\bangina\b|\bpain in (the )?(\w+ )?chest\b|\bseene me[in]* dard\b|सीने में दर्द|छाती में दर्द"),
        S("breathless", "breathlessness", @"\bbreathless\w*\b|\bshort(ness)? of breath\b|\bdyspn(o)?ea\b|\bdifficulty (in )?breathing\b|\bs\.?o\.?b\b|\bsaans (phool\w*|lene me[in]* (dikkat|taklif))\b|सांस (फूल|लेने में)|साँस (फूल|लेने में)"),
        S("wheeze", "wheeze", @"\bwheez\w*\b|\brhonchi\b|\basthma\w*\b"),
        S("sweating", "sweating", @"\b(sweating|diaphoresis|profuse sweat\w*)\b|पसीना"),
        S("palpitation", "palpitations", @"\bpalpitations?\b|\b(heart racing|racing heart)\b|\bghabrahat\b|घबराहट"),
        S("dizziness", "dizziness", @"\bdizz\w*\b|\bgiddiness\b|\bgiddy\b|\blight[- ]?headed\w*\b|\bchakkar\b|चक्कर"),
        S("vertigo", "spinning sensation", @"\bvertigo\b|\b(spinning|rotating) (sensation|feeling)\b|\broom (is )?spinning\b"),
        S("syncope", "fainting", @"\bsyncope\b|\bfaint(ed|ing)\b|\bloss of consciousness\b|\bblack ?outs?\b|\bbehosh\w*\b|बेहोश"),
        S("one_side_weak", "weakness of one side / slurred speech", @"\bslurred speech\b|\bfacial (droop|deviation|asymmetry)\b|\bhemi(paresis|plegia)\b|\bweakness (of|in|on) (the )?(one|left|right) (side|half|arm|leg|upper limb|lower limb)\b"),
        S("seizure", "seizure", @"\bseizures?\b|\bconvulsions?\b|\bfits\b|मिर्गी"),
        S("rash", "rash", @"\brash(es)?\b|\bskin (lesions?|eruptions?)\b|\bhives\b|\burticaria\b|\bwheals?\b"),
        S("itching", "itching", @"\bitch\w*\b|\bpruritus\b|\bkhujli\b|खुजली"),
        S("ring_lesion", "ring-shaped lesion", @"\bring[- ]?(shaped|worm|like)\b|\bannular (lesion|plaque)s?\b|\btinea\b|\bdaad\b|दाद"),
        S("pimples", "pimples", @"\bpimples?\b|\bacne\b|\bcomedones?\b|मुंहासे"),
        S("ear_pain", "ear pain", @"\bear ?(ache|pain)\b|\botalgia\b|\bpain in (the )?(\w+ )?ears?\b|\bkaan (me[in]* )?dard\b|कान (में )?दर्द"),
        S("ear_discharge", "ear discharge", @"\bear discharge\b|\botorr?h(o)?ea\b|\bdischarge from (the )?(\w+ )?ears?\b"),
        S("eye_red", "red eye", @"\bred(ness)?( \w+){0,3} eyes?\b|\bconjunctiv\w*\b|\beyes? (is |are )?red(ness)?\b|आंख\w* लाल"),
        S("eye_discharge", "eye discharge / watering", @"\beye discharge\b|\bwatering (of|from)( the)? eyes?\b|\bwatery eyes?\b|\bsticky eyes?\b|\bdischarge from (the )?(\w+ )?eyes?\b"),
        S("face_pain", "facial pain / heaviness", @"\bfac(e|ial) (pain|heaviness|pressure)\b|\bsinus(itis)?( pain)?\b"),
        S("toothache", "toothache", @"\btooth ?(ache|pain)\b|\bteeth pain\b|\bpain in (the )?(\w+ )?(tooth|teeth|gums?)\b|\bgum (swelling|pain)\b|\bdaa?nt (me[in]* )?dard\b|दांत (में )?दर्द"),
        S("tingling", "tingling / numbness", @"\btingling\b|\bnumb(ness)?\b|\bpar(a)?esthesia\b|\bpins and needles\b|झुनझुनी|सुन्न"),
        S("foot_swelling", "swelling of feet", @"\b(pedal|leg|foot|feet|ankle) (o)?edema\b|\bswelling (of|in|over) (the |both |bilateral )?(feet|foot|legs?|ankles?|lower limbs?)\b|\bswollen (feet|legs?|ankles?)\b|पैरों में सूजन"),
        S("orthopnoea", "breathless lying flat", @"\borthopn(o)?ea\b|\bp\.?n\.?d\b|\bbreathless\w* (on|while) lying\b"),
        S("cold_intolerance", "cold intolerance", @"\bcold intolerance\b|\bintoleran\w* to cold\b|\bfeel(s|ing)? (very |too )?cold\b"),
        S("heat_intolerance", "heat intolerance", @"\bheat intolerance\b|\bintoleran\w* to heat\b"),
        S("hair_fall", "hair fall", @"\bhair (fall|loss)\b|\balopecia\b|बाल (झड़|गिर)"),
        S("neck_swelling", "swelling in front of the neck", @"\bgoit(re|er)\b|\bthyroid (swelling|enlarge\w*)\b|\bneck swelling\b"),
        S("period_pain", "painful periods", @"\bdysmenorr?h(o)?ea\b|\bpain(ful)? (during |with )?(periods?|menses|menstruation)\b|\b(period|menstrual) (pain|cramps?)\b"),
        S("heavy_periods", "heavy periods", @"\bmenorrhagia\b|\bheavy (periods?|menses|menstrual (bleeding|flow))\b|\bexcess\w* (menstrual )?bleeding (during|in) periods?\b"),
        S("irregular_periods", "irregular / missed periods", @"\birregular (periods?|menses|cycles?|menstrual cycles?)\b|\boligomenorr?h(o)?ea\b|\bdelayed (periods?|menses)\b"),
        S("missed_period", "missed period", @"\bmissed (her )?(period|menses|cycle)s?\b|\bamenorr?h(o)?ea\b"),
        S("vaginal_discharge", "vaginal discharge", @"\b(vaginal|white|per vaginal|p/?v) discharge\b|\bleucorr?h(o)?ea\b"),
        S("anxiety", "anxiety", @"\banxi(ety|ous)\b|\bpanic\b|\bexcessive worry\b|\bnervous(ness)?\b"),
        S("poor_sleep", "poor sleep", @"\binsomnia\b|\b(poor|disturbed|lack of|reduced) sleep\b|\b(unable|difficulty) (to|in) sleep(ing)?\b|\bsleepless\w*\b|नींद (नहीं|न)"),
        S("low_mood", "low mood", @"\blow mood\b|\bdepress(ed|ion)\b|\bloss of interest\b|\bsad(ness)?\b|\bcrying spells?\b"),
        S("night_sweats", "night sweats", @"\bnight sweats?\b|\bevening rise of temperature\b"),
        S("high_bp", "high blood pressure", @"\b(high|raised|elevated|uncontrolled) (bp|b\.p\.?|blood pressure)\b|\bhypertensi(on|ve)\b|\bk/?c/?o htn\b|\bhtn\b"),
        S("high_sugar", "high blood sugar", @"\b(high|raised|elevated|uncontrolled) (blood )?(sugar|glucose)\b|\bhyperglyc(a)?emia\b|\bdiabet\w*\b|\bt2dm\b|\bdm\b"),
        S("injury", "injury", @"\binjur\w*\b|\btrauma\b|\bfall from\b|\bfell (down|from)\b|\baccident\b|\bsprain\w*\b|\btwist\w* (of )?(the )?(ankle|knee|wrist)\b|चोट"),
        S("long", "more than 3 weeks", @"(?!)"),      // set from the written duration, below
    ];

    public static readonly Dictionary<string, Symptom> ByKey = Symptoms.ToDictionary(s => s.Key);

    private static readonly Med Paracetamol = new("Paracetamol 500 mg", "1 tab", "1-0-1", "3 days", "After Food", "Pain / fever relief");
    private static readonly Med Ors = new("ORS sachet", "1 sachet in 1 L water", "after each loose stool", "2 days", null, "Replaces fluid and salts");
    private static readonly Med Omeprazole = new("Omeprazole 20 mg", "1 cap", "1-0-0", "14 days", "Before Food", "Reduces acid");
    private static readonly Med Ondansetron = new("Ondansetron 4 mg", "1 tab", "SOS", "2 days", null, "For vomiting");
    private static readonly Med Levocetirizine = new("Levocetirizine 5 mg", "1 tab", "0-0-1", "5 days", null, "Allergy relief; can cause sleepiness");

    private static Condition C(string name, string signs, string tests, Med[]? meds = null, string? sex = null, int min = 0, int max = 130) =>
        new(name, signs.Split(' ', StringSplitOptions.RemoveEmptyEntries).Select(x => x.Split(':'))
                .ToDictionary(x => x[0], x => double.Parse(x[1], CultureInfo.InvariantCulture)),
            tests.Split('|', StringSplitOptions.RemoveEmptyEntries), meds ?? [], sex, min, max);

    public static readonly Condition[] Conditions =
    [
        C("Upper respiratory tract infection", "runny_nose:.8 cough:.7 sore_throat:.6 sneezing:.5 fever:.45 headache:.25 body_ache:.25", "", [Paracetamol, Levocetirizine]),
        C("Acute pharyngitis / tonsillitis", "sore_throat:.97 fever:.6 headache:.2 cough:.2 body_ache:.15", "CBC", [Paracetamol]),
        C("Viral fever", "fever:.98 body_ache:.75 headache:.55 fatigue:.4 chills:.25 cough:.2 nausea:.15 sore_throat:.15 joint_pain:.15", "CBC|Platelet Count", [Paracetamol]),
        C("Dengue fever", "fever:.99 body_ache:.7 headache:.6 retro_orbital:.5 joint_pain:.5 rash:.35 nausea:.35 vomiting:.3 fatigue:.4 abdominal_pain:.15", "CBC|Platelet Count|Dengue NS1 antigen", [Paracetamol]),
        C("Malaria", "fever:.98 chills:.9 sweating:.5 headache:.5 body_ache:.4 vomiting:.25 fatigue:.3", "Malaria parasite test|CBC|Peripheral Blood Smear", [Paracetamol]),
        C("Enteric fever (typhoid)", "fever:.98 abdominal_pain:.5 headache:.45 appetite_loss:.5 constipation:.25 diarrhoea:.25 fatigue:.4 long:.1", "CBC|Blood Culture & Sensitivity|Liver Function Test", [Paracetamol]),
        C("Lower respiratory tract infection / pneumonia", "cough:.95 fever:.85 sputum:.65 breathless:.5 chest_pain:.35 chills:.25", "Chest X-ray PA view|CBC|CRP", [Paracetamol]),
        C("Acute bronchitis", "cough:.98 sputum:.6 wheeze:.25 fever:.2 sore_throat:.2 breathless:.15", "Chest X-ray PA view"),
        C("Bronchial asthma", "breathless:.9 wheeze:.85 cough:.65 chest_pain:.2 long:.3", "Spirometry|Chest X-ray PA view"),
        C("COPD exacerbation", "breathless:.95 cough:.85 sputum:.65 wheeze:.5 long:.6", "Chest X-ray PA view|Spirometry|ECG", null, null, 40),
        C("Pulmonary tuberculosis (to rule out)", "cough:.95 long:.9 weight_loss:.65 night_sweats:.55 fever:.6 sputum:.5 blood_sputum:.35 appetite_loss:.4 fatigue:.4", "Chest X-ray PA view|Sputum AFB|ESR"),
        C("Allergic rhinitis", "sneezing:.9 runny_nose:.85 itching:.35 eye_discharge:.3 long:.35 headache:.1", "", [Levocetirizine]),
        C("Acute sinusitis", "face_pain:.85 runny_nose:.7 headache:.65 fever:.3 cough:.15", "", [Paracetamol]),
        C("Acute gastroenteritis", "diarrhoea:.95 vomiting:.65 abdominal_pain:.55 nausea:.4 fever:.3 fatigue:.25", "Serum Electrolytes|Stool routine", [Ors, Ondansetron]),
        C("Dysentery", "blood_stool:.95 diarrhoea:.9 abdominal_pain:.7 fever:.45", "Stool routine|CBC", [Ors]),
        C("Acid peptic disease / GERD", "acidity:.92 abdominal_pain:.4 bloating:.4 nausea:.3 chest_pain:.12 vomiting:.12 long:.2", "", [Omeprazole]),
        C("Functional dyspepsia / gas", "bloating:.92 abdominal_pain:.4 acidity:.4 constipation:.25 appetite_loss:.15", "", [Omeprazole]),
        C("Constipation", "constipation:.98 abdominal_pain:.35 bloating:.4 anal_pain:.15 long:.3", "TSH"),
        C("Haemorrhoids", "anal_pain:.9 blood_stool:.65 constipation:.5", "CBC"),
        C("Gallstone disease / biliary colic", "abdominal_pain:.95 nausea:.5 vomiting:.45 jaundice:.2 fever:.2 bloating:.2", "Ultrasound abdomen|Liver Function Test", null, null, 18),
        C("Acute appendicitis (to rule out)", "rif_pain:.9 abdominal_pain:.9 vomiting:.55 fever:.5 nausea:.45 appetite_loss:.45", "Ultrasound abdomen|CBC"),
        C("Acute hepatitis", "jaundice:.95 appetite_loss:.6 nausea:.5 fatigue:.55 fever:.35 abdominal_pain:.35 vomiting:.35", "Liver Function Test|HBsAg|Ultrasound abdomen"),
        C("Urinary tract infection", "dysuria:.95 frequency:.6 abdominal_pain:.35 fever:.35 blood_urine:.12", "Urine routine|Urine culture"),
        C("Pyelonephritis", "flank_pain:.85 fever:.92 dysuria:.6 chills:.5 vomiting:.35 frequency:.3", "Urine routine|Urine culture|CBC|Renal Function Test", [Paracetamol]),
        C("Renal / ureteric stone", "flank_pain:.95 vomiting:.45 blood_urine:.45 dysuria:.35 nausea:.35 abdominal_pain:.3", "Ultrasound KUB|Urine routine|Renal Function Test", [Paracetamol], null, 15),
        C("Benign prostatic enlargement", "urine_stream:.9 frequency:.8 dysuria:.12 long:.5", "Ultrasound KUB|PSA|Urine routine", null, "M", 45),
        C("Type 2 diabetes mellitus", "high_sugar:.8 thirst:.6 frequency:.6 weight_loss:.35 fatigue:.4 tingling:.25 long:.3", "HbA1c|Fasting Blood Glucose|Renal Function Test|Lipid Profile", null, null, 25),
        C("Hypertension", "high_bp:.97 headache:.3 dizziness:.25 palpitation:.12", "ECG|Renal Function Test|Lipid Profile|Urine routine", null, null, 25),
        C("Migraine", "headache:.9 half_headache:.85 light_sensitive:.6 nausea:.55 vomiting:.35 long:.2", "", [Paracetamol, Ondansetron], null, 12),
        C("Tension-type headache", "headache:.98 neck_pain:.3 poor_sleep:.3 anxiety:.3 long:.25", "", [Paracetamol], null, 12),
        C("Vertigo (BPPV / vestibular)", "vertigo:.95 dizziness:.6 nausea:.45 vomiting:.3", "", null, null, 15),
        C("Iron deficiency anaemia", "fatigue:.85 pallor:.8 dizziness:.35 breathless:.3 palpitation:.25 hair_fall:.2 heavy_periods:.2 long:.3", "CBC|Serum Ferritin|Peripheral Blood Smear"),
        C("Hypothyroidism", "fatigue:.75 weight_gain:.75 cold_intolerance:.5 constipation:.4 hair_fall:.45 irregular_periods:.2 neck_swelling:.15 long:.4", "Thyroid Function Test", null, null, 10),
        C("Hyperthyroidism", "weight_loss:.75 palpitation:.75 heat_intolerance:.55 sweating:.45 anxiety:.4 neck_swelling:.35 long:.3", "Thyroid Function Test|ECG", null, null, 10),
        C("Osteoarthritis of the knee", "knee_pain:.96 joint_pain:.4 joint_swelling:.25 long:.6", "X-ray knee AP / lateral", [Paracetamol], null, 40),
        C("Rheumatoid arthritis", "joint_pain:.95 morning_stiff:.8 joint_swelling:.75 fatigue:.3 long:.7", "RA Factor|ESR|CRP|CBC", [Paracetamol], null, 16),
        C("Gout", "toe_pain:.85 joint_pain:.7 joint_swelling:.65", "Serum Uric Acid|Renal Function Test", [Paracetamol], null, 25),
        C("Mechanical low back pain", "back_pain:.98 injury:.12 long:.25", "", [Paracetamol], null, 15),
        C("Lumbar radiculopathy (sciatica)", "back_pain:.9 leg_radiation:.9 tingling:.5 long:.35", "X-ray lumbosacral spine", [Paracetamol], null, 18),
        C("Cervical spondylosis", "neck_pain:.96 arm_radiation:.5 tingling:.35 headache:.25 dizziness:.2 long:.4", "X-ray cervical spine", [Paracetamol], null, 30),
        C("Soft tissue injury / sprain", "injury:.98 joint_pain:.35 joint_swelling:.4 knee_pain:.2 back_pain:.12", "X-ray of the injured part", [Paracetamol]),
        C("Acute coronary syndrome (to rule out)", "chest_pain:.96 sweating:.6 breathless:.45 arm_radiation:.45 palpitation:.2 nausea:.25 syncope:.1", "ECG|Troponin", null, null, 25),
        C("Heart failure", "breathless:.95 foot_swelling:.75 orthopnoea:.6 fatigue:.4 cough:.25 palpitation:.2 long:.3", "ECG|Echocardiography|Chest X-ray PA view|Renal Function Test", null, null, 30),
        C("Acute urticaria / allergy", "rash:.9 itching:.92", "", [Levocetirizine]),
        C("Fungal skin infection (tinea)", "ring_lesion:.95 itching:.88 rash:.5 long:.2", "", [Levocetirizine]),
        C("Acne vulgaris", "pimples:.99 long:.3", "", null, null, 11, 50),
        C("Otitis media", "ear_pain:.92 fever:.45 ear_discharge:.45 runny_nose:.3", "", [Paracetamol]),
        C("Conjunctivitis", "eye_red:.95 eye_discharge:.75 itching:.35", ""),
        C("Dental caries / dental abscess", "toothache:.98 fever:.12 face_pain:.12", "Dental X-ray", [Paracetamol]),
        C("Primary dysmenorrhoea", "period_pain:.97 abdominal_pain:.5 back_pain:.2 nausea:.15", "Ultrasound pelvis", [Paracetamol], "F", 11, 50),
        C("Abnormal uterine bleeding", "heavy_periods:.95 fatigue:.35 pallor:.3 irregular_periods:.35", "CBC|Ultrasound pelvis|TSH", null, "F", 11, 60),
        C("Polycystic ovary syndrome", "irregular_periods:.95 weight_gain:.55 pimples:.4 hair_fall:.3 long:.4", "Ultrasound pelvis|TSH|Serum Prolactin", null, "F", 13, 45),
        C("Pregnancy (to confirm)", "missed_period:.97 nausea:.5 vomiting:.4 fatigue:.25", "Urine pregnancy test|Ultrasound pelvis", null, "F", 13, 52),
        C("Vaginitis", "vaginal_discharge:.97 itching:.55 dysuria:.2", "Urine routine|High vaginal swab", null, "F", 12, 70),
        C("Anxiety disorder", "anxiety:.92 palpitation:.55 poor_sleep:.5 sweating:.25 breathless:.2", "TSH|ECG", null, null, 12),
        C("Depressive disorder", "low_mood:.95 poor_sleep:.6 fatigue:.5 appetite_loss:.4 long:.4", "TSH|CBC", null, null, 12),
        C("Peripheral neuropathy", "tingling:.96 high_sugar:.35 fatigue:.15 long:.4", "HbA1c|Vitamin B12", null, null, 25),
        C("Stroke / TIA (to rule out)", "one_side_weak:.97 headache:.25 dizziness:.25 high_bp:.4 syncope:.12", "CT brain plain|Random blood sugar|ECG", null, null, 25),
    ];

    // ── reading a note ──────────────────────────────────────────────────────────────────────────────────────────
    // "no fever", "denies cough or vomiting": from the word to the end of the clause ("but" / "has" ends it)
    [GeneratedRegex(@"\b(no|not|denies|denied|without|nil|never|negative for|no h/?o)\b(?:(?!\b(but|has|having|with|since|and has)\b)[^.;,\n]){0,40}$", RegexOptions.IgnoreCase)]
    private static partial Regex NegatedBefore();
    [GeneratedRegex(@"^\s*[:\-–]?\s*(absent|nil|no\b|negative|nahi|नहीं)", RegexOptions.IgnoreCase)]
    private static partial Regex NegatedAfter();
    [GeneratedRegex(@"\b(\d{1,3}|one|two|three|four|five|six|seven|eight|nine|ten|few|several|many)\s*(?:-\s*\d+\s*)?(day|week|wk|month|year|yr|din|hafte|mahine|saal|दिन|हफ्ते|महीने|साल)", RegexOptions.IgnoreCase)]
    private static partial Regex Duration();

    private static readonly Dictionary<string, int> NumberWords = new(StringComparer.OrdinalIgnoreCase)
        { ["one"] = 1, ["two"] = 2, ["three"] = 3, ["four"] = 4, ["five"] = 5, ["six"] = 6, ["seven"] = 7, ["eight"] = 8, ["nine"] = 9, ["ten"] = 10, ["few"] = 3, ["several"] = 4, ["many"] = 5 };

    /// <summary>The symptoms written in a note; negated ones ("no fever") are left out.</summary>
    public static HashSet<string> Read(string? text)
    {
        var found = new HashSet<string>();
        if (string.IsNullOrWhiteSpace(text)) return found;
        foreach (var s in Symptoms)
            foreach (Match m in s.Pattern.Matches(text))
            {
                if (NegatedBefore().IsMatch(text[..m.Index]) || NegatedAfter().IsMatch(text[(m.Index + m.Length)..])) continue;
                found.Add(s.Key);
                break;
            }
        if (found.Contains("half_headache")) found.Add("headache");
        if (found.Contains("vertigo")) found.Add("dizziness");
        if (found.Contains("blood_sputum")) found.Add("cough");
        if (found.Contains("rif_pain")) found.Add("abdominal_pain");
        if (found.Count > 0)
            foreach (Match m in Duration().Matches(text))
            {
                var n = int.TryParse(m.Groups[1].Value, out var i) ? i : NumberWords.GetValueOrDefault(m.Groups[1].Value, 1);
                var unit = m.Groups[2].Value.ToLowerInvariant();
                var days = unit is "day" or "din" or "दिन" ? n : unit is "week" or "wk" or "hafte" or "हफ्ते" ? n * 7 : n * 30;
                if (days >= 21) { found.Add("long"); break; }
            }
        return found;
    }

    /// <summary>Danger signs in what is written: shown as cautions, whatever the model thinks.</summary>
    public static List<string> RedFlags(HashSet<string> s, int? age)
    {
        var f = new List<string>();
        bool Has(params string[] k) => k.All(s.Contains);
        if (s.Contains("chest_pain") && (s.Contains("sweating") || s.Contains("breathless") || s.Contains("arm_radiation") || age >= 40))
            f.Add("Chest pain: do an ECG now and rule out a heart attack.");
        if (s.Contains("one_side_weak")) f.Add("Possible stroke: refer to emergency at once.");
        if (Has("headache", "neck_stiff") || Has("fever", "neck_stiff")) f.Add("Neck stiffness with fever / headache: rule out meningitis.");
        if (s.Contains("blood_vomit")) f.Add("Vomiting blood: urgent referral.");
        if (s.Contains("rif_pain")) f.Add("Right lower abdominal pain: rule out appendicitis; surgical opinion.");
        if (s.Contains("blood_sputum")) f.Add("Blood in sputum: chest X-ray and sputum for TB.");
        if (s.Contains("seizure")) f.Add("Seizure: check blood sugar and refer.");
        if (s.Contains("syncope")) f.Add("Fainting: ECG and blood sugar.");
        if (Has("abdominal_pain", "missed_period")) f.Add("Abdominal pain with a missed period: rule out ectopic pregnancy.");
        if (s.Contains("fever") && (Has("retro_orbital") || Has("rash") || Has("joint_pain")))
            f.Add("Possible dengue: avoid aspirin / NSAIDs until it is excluded; watch the platelets.");
        return f.Take(3).ToList();
    }
}
