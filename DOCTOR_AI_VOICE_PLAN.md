# EMR voice dictation + Doctor AI assistant

Started and built on 27 Dec 2026. There are two features:
- **Voice dictation** on chosen EMR template fields.
- **Doctor AI assistant** in the EMR consultation popup of the Doctor Dashboard.

Everything runs on the hospital's own server. There is no cloud AI service, and no audio or patient data leaves the
server.

## Decisions (user, 27 Dec 2026)

| Topic | Decision |
|---|---|
| Speech to text | Local **Whisper** on the server (Whisper.net 1.9.6, i.e. whisper.cpp). |
| Shared AI server | **One AI server per machine** that every IIS instance (Dev, SIT, Nova, …) uses, "like an MCP server". It is `EMR.AiServer`, a real MCP server (Streamable HTTP), hosted as an **IIS site like EMR.Api** (user, 27 Dec 2026; it was a Windows Service before). |
| Model files | **One common model folder per server**, outside every publish folder. Publishing never touches it. |
| LLM | Runs **in the AI server** next to Whisper (LLamaSharp 0.25.0, i.e. llama.cpp, with a GGUF model). User, 27 Dec 2026; it ran inside each EMR.Api before. EMR.Api has no native AI code now. |
| Server | **Windows Server x64 / IIS** compatible (see §7). It also runs on Mac and Linux for development. |
| Assistant, release 1 | Suggest diagnoses (+ red flags), suggest tests and medicines (matched to our masters, with allergy and duplicate checks), and learn each doctor's own habits. Not now: "dictate the whole visit". |
| Languages | Doctors speak English, Hindi / Hinglish or Bengali; the field is always written in **English**. |

Defaults chosen while building (change any time):
* Voice is switched on **per field** in the template designer. It is off for existing fields; a section button turns it on for all its text fields.
* The Doctor AI assistant has a **per-branch switch** in Hospital Settings > OPD, off by default.
* No new permission controls. The doctor endpoints need `OPD.DOCTORDASHBOARD`, and a doctor works only on their own bookings (administrators on any). Model administration needs `SETTINGS.HOSPITALSETTINGS` EDIT plus super admin / Administrator.

## Architecture

```
Browser (Doctor Dashboard popup)
   │  16 kHz WAV phrases, visit text            (https: needed for the microphone)
   ▼
EMR.Web  OPD/AiTranscribe, AiContext, AiHabits, AiSuggestStart + AiSuggestState (poll), AiWarm, AiAction
   │     AiModels/Status, Download, Activate, Test
   │  IDoctorAiApiClient (named HttpClient "EmrApiAi", token, 3 min)
   ▼
EMR.Api  api/ai/...  ── DictationService ─┐
   │                 └─ DoctorAiJobs ─► DoctorAiService ─┤
   │                                      │              └─► AiServerClient ──MCP (JSON-RPC, SSE progress)──┐
   │                                      └─► stored procedures (usp_Api_DoctorAi_*)                         │
   ▼                                                                                                          ▼
C:\eCare360\AiModels\   whisper\*.bin   llm\*.gguf   models.json         EMR.AiServer  IIS site, 127.0.0.1:5290/mcp
   (EMR.Api manages the files; the AI server loads them)                 SpeechService (Whisper) + LlmService (LLM)
```

## 1. Common model folder

* Path, first that is set:
  1. `AiModels:Path` (appsettings).
  2. The environment variable `EMR_AI_MODELS_PATH`.
  3. Default: **`C:\eCare360\AiModels`** on Windows, `~/eCare360/AiModels` on Mac / Linux.

  The server keeps its old appsettings.json, so no appsettings change is needed.
* Layout: `whisper\` and `llm\` hold the model files. `models.json` names the active model of each kind, e.g.
  `{"speech":"whisper-small","llm":"qwen3-4b"}`. It is one switch for every instance on the server.
* Catalogue (`AiModelStore`; files from huggingface.co ggerganov/whisper.cpp and unsloth):

  | Key | Kind | File | Size | Use |
  |---|---|---|---|---|
  | whisper-small | speech | ggml-small-q5_1.bin | 181 MB | default; English dictation |
  | whisper-turbo | speech | ggml-large-v3-turbo-q5_0.bin | 547 MB | **Hindi / Bengali** (transcribes in Devanagari / Bengali script) |
  | whisper-medium | speech | ggml-medium-q5_0.bin | 514 MB | optional |
  | qwen3-4b | llm | Qwen3-4B-Instruct-2507-Q4_K_M.gguf | 2.3 GB | default; Apache-2.0 |
  | medgemma-4b | llm | medgemma-4b-it-Q4_K_M.gguf | 2.3 GB | medical-tuned (Google HAI-DEF terms) |
  | qwen3-1.7b | llm | Qwen3-1.7B-Q4_K_M.gguf | 1.0 GB | small servers, weaker answers |

* There are two ways to get the models:
  * The setup script (§7) downloads whisper-small, whisper-turbo and qwen3-4b.
  * Hospital Settings > OPD > "AI models on this server" (administrators) offers Download, Use this and Test.
    * Downloads are resumable `.part` files, with one downloader per server.
    * The first model of a kind becomes active.
    * With no internet, copy the files into `whisper\` / `llm\`; they are picked up by themselves.
* A file counts as installed when it is at least 97 % of the catalogue size.

## 2. AI server (EMR.AiServer)

* A small ASP.NET Core app (`EMR.AiServer/`, net9.0), hosted in IIS as the site **"eCare360 AI Server"**:
  * app pool `eCare360AiServer`: No Managed Code, 64-bit, AlwaysRunning, idle time-out 0, no timed recycle, so the
    models stay loaded; the site has preload on;
  * in-process hosting (`web.config`), binding **`http://127.0.0.1:5290`** only, never on the network;
  * `urlCompression` is off in its `web.config`: IIS compressing `text/event-stream` would hold back the progress
    stream;
  * errors go to the Windows Application log, source `EMR.AiServer`.
* `GET /` returns a status JSON (both models, loaded, busy, cores). `/mcp` is the MCP endpoint
  (ModelContextProtocol.AspNetCore 2.4.1, stateless Streamable HTTP).
* MCP tools:
  * `transcribe_audio(audioBase64, language, prompt, translate = true)` takes a 16 kHz mono 16-bit WAV, at most 4 MB.
    It returns `{text, model, ms, heard, language}`.
  * `generate_text(system, prompt, grammar?, maxTokens = 512, temperature = 0, waitSeconds = 60)` returns
    `{text, model, ms, loadMs}`. With a progress token it sends MCP progress notifications about every 250 ms, each
    with the new text, so a caller can use the answer while it is still being written.
  * `warm_model(system)` loads the language model and reads the system prompt ahead, in the background.
  * `ai_status()` returns the same JSON as `GET /`.
  * Errors come back as MCP errors; when busy they start with "BUSY: ".
* **Speech** (`SpeechService`): each Whisper model loads once and unloads after `Speech:IdleMinutes` (15).
  `Speech:MaxParallel` (2, 1–8) transcriptions run at a time, threads = cores / slots. Flash attention is on
  (`Speech:FlashAttention`), about 30 % faster with the same words.
* **Language model** (`LlmService`):
  * one answer at a time; callers wait up to `waitSeconds`, then get "BUSY";
  * context 3072, threads = cores / 2 (2–32, `Llm:Threads`), memory-mapped model, unloads after 30 idle minutes;
  * it keeps its context between answers and reuses the longest common start (the fixed system prompt), so only the
    visit text is read again: the prompt part took half the time in tests.
* Optional shared key: `AiServer:Key` in EMR.AiServer and EMR.Api; it is sent as the `X-AiServer-Key` header.
  `AiServer:Url` in EMR.Api overrides the default `http://127.0.0.1:5290/mcp`.
* Decoding settings for speech: greedy (temperature 0, no temperature fallback), no context, single segment.
* The speech prompt is the field's name in sentence case plus common OPD medicine and test names, for English output only.
  * Whisper copies the prompt's style: "Chief Complaint." gave "Patient Complains of Fever … Drycoff".
  * The prompt has no example doses or symptoms, because Whisper could copy them into the note.
* Why a separate site: each model is held once per machine for every IIS instance (one LLM is 3–4 GB of RAM), and a
  crash in native code cannot take down EMR.Api.

## 3. Voice dictation

**Template designer** (EMR Templates Create / Edit / Copy; `emr-template-ai.js`, `template-ai.css`):
* Each Text / Multi-line / Rich Text field row gets a **Voice** toggle.
* Text and Select fields get an **AI role** with these choices: Auto (worked out from the field and section name,
  shown as "Auto · Complaint"), Complaint, History, Examination, Diagnosis, Advice / plan, Not for AI. Investigation
  and Medication fields have fixed roles.
* The section header has a "Voice on all text fields" button.
* The controls sit in their own column before "Required", so rows stay one line from 1024 px up.

**Consultation popup** (`doctor-ai.js`, `doctor-ai-worklet.js`, `doctor-ai.css`):
* A mic button sits in the label of each voice field. Alt+M toggles it; Esc stops.
* The status line shows a red dot, "Listening", level bars, a timer, the language chip (English / Hindi /
  Bengali, remembered in this browser) and Stop.
* Each phrase is written at the cursor about 1 s after the doctor pauses. Recording stops after 45 s of silence.
* For Hindi / Bengali, a **"Heard" line** under the field shows what the speech engine heard, in the original script,
  so the doctor can check the English.
* Errors are one dismissible line under the field (microphone blocked, server not running, busy). There are no popups.
* Audio capture:
  * AudioWorklet at 16 kHz.
  * Energy-based pause detection: 300 ms pre-roll, the phrase ends after 800 ms of quiet, at least 360 ms of
    speech, at most 25 s.
  * Each phrase is sent as PCM16 WAV.
  * Audio is transcribed in memory and discarded.

**Languages** (`DictationService` in EMR.Api):
* **English**: Whisper small, about 0.5 s per phrase.
* **Hindi / Bengali**:
  1. Whisper turbo writes the phrase in the original script.
  2. The LLM translates it to English clinical text. The translation must be faithful: it never adds findings, and
     unclear words go in [brackets].
  3. The result carries the original as `heard`.
* **Fallback**: if the LLM is busy for over 20 s or not installed, Whisper's own translation is used, still with the
  Heard line. It is the weakest English (it heard "vomiting" as "falling down"). Turbo cannot translate, so the
  fallback uses small / medium.

Flow: `doctor-ai.js` → EMR.Web `POST /OPD/AiTranscribe` → EMR.Api `POST api/ai/voice/transcribe` → `DictationService`
→ `AiServerClient` → EMR.AiServer `transcribe_audio` (and `generate_text` for the translation).

## 4. Doctor AI assistant

* The "Doctor AI" pill in the popup header opens a side panel (380 px; the popup widens, and from 1200 px up the form
  shifts). The panel never blocks typing or saving, and it stays silent when the branch switch is off or a model is
  missing.
* **Red flags** are rules, run in the browser at once:
  * BP ≥ 180/110 or systolic < 90.
  * SpO₂ < 92 %.
  * Temperature ≥ 103 °F / 39.4 °C.
  * Pulse > 120 or < 50.
  * Glucose < 70 or > 300.
  * A medicine that clashes with Known Allergies (with drug families, e.g. penicillin → amoxicillin).
  * The same medicine twice.

  Flags also show as one line under the vitals card.
* **Your usual** is learned from the doctor's own past consultations, with no LLM:
  * It weights the words of the complaint and history (IDF) against past visits.
  * It shows the top 4 diagnoses, 6 tests and 5 medicines with counts and the usual dose / frequency / timing.
  * One click adds an item.
* **AI suggestions** come from the LLM, on the button:
  * 1–3 diagnoses with likelihood and reason, 0–4 tests, 0–4 generic medicines.
  * The output is JSON forced by a GBNF grammar, with greedy decoding.
  * Tests and medicines are matched to the EMR masters (`usp_Api_DoctorAi_MatchItems`).
  * Unmatched items have no Add button. Hedged medicines ("only if…") are dropped. Allergy clashes are marked and
    cannot be added.
  * One click adds to the template's Investigation / Medication / Diagnosis field, with dose / frequency / timing
    mapped to the template's own options.
  * The panel scrolls to the answer.
  * Opening the panel warms the model (`AiWarm` → `warm_model`), so the first answer does not wait for loading.
  * **Runs as a job** (`DoctorAiJobs` in EMR.Api): `AiSuggestStart` returns a job id and the popup asks
    `AiSuggestState` every second. No request is held open, so a slow server cannot run into an HTTP time-out.
    The diagnoses are shown as soon as the model has written them (it writes them first), with
    "tests and medicines next". A job the popup stops asking about for 30 s is cancelled; a new Suggest cancels the
    doctor's previous job.
  * **Controlled drugs are never suggested** (benzodiazepines, Z-drugs, opioids, barbiturates, ketamine, stimulants):
    a fixed name filter after the model (the 4B model suggested Lorazepam for headache and vomiting in a test).
* Every suggestion shown, added or dismissed is logged (`DoctorAiSuggestionLog`, `DoctorAiSuggestionAction`).

Flow: EMR.Web `OPDController.DoctorAi.cs` (`AiContext`, `AiHabits`, `AiSuggestStart`, `AiSuggestState`, `AiWarm`,
`AiAction`) → EMR.Api `api/ai/doctor/*` → `DoctorAiJobs` → `DoctorAiService` → `usp_Api_DoctorAi_Context`,
`_DoctorHistory`, `_MatchItems`, `_Log`, `_Action` + EMR.AiServer `generate_text`.

## 5. Hospital Settings

* OPD tab > **AI Assist**: the "Enable Doctor AI Assistant" switch per branch (`HospitalSettings.EnableDoctorAiAssistant`).
* **AI models on this server**, for super admin / Administrator only (`AiModelsController` → `api/ai/models`). It shows:
  * the model folder;
  * server checks (64-bit, AVX2, Visual C++ runtime);
  * the AI server state: speech model, language model (loaded / answering), and a note when the server has 4 cores
    or fewer;
  * each model with Download / progress / Use this / In use;
  * a Test button;
  * problems as one clear line, e.g. "Visual C++ runtime missing … run the setup script".

## 6. Template field ids (fix made while planning)

Saving an EMR template used to delete and re-create every section and field. Field ids changed, and consultations saved
with the old ids lost their values. Template edits now **keep** field ids: changed fields are updated, new ones are
added, and removed ones are switched off. "Your usual" relies on this.

## 7. Windows Server deployment

Prerequisites, all checked by the app and installed by the script:
* Windows Server x64 with IIS and the ASP.NET Core 9 Hosting Bundle (already there for EMR.Api).
* **64-bit** IIS app pools.
* The **Microsoft Visual C++ 2015–2022 x64 runtime**.

LLamaSharp picks the AVX-512 / AVX2 / AVX / no-AVX build by itself, and Whisper has a no-AVX build for old CPUs.

1. Run SQL 2713 and 2714.
2. Publish EMR.Api and EMR.Web as usual (no AI libraries in them, no appsettings change).
3. Publish the AI server (about 23 MB; `Tools/AiModels/AiNatives.targets` keeps only the Windows x64 AI libraries,
   `-p:EmrAiAllPlatforms=true` keeps every platform) into an `aiserver` folder next to the setup script, **portable**
   (not `-r win-x64`, which flattens LLamaSharp's CPU-level folders and fails with NETSDK1152):
   `dotnet publish EMR.AiServer -c Release -p:UseAppHost=false -o <publish>\aiserver`
4. On the server, as administrator, run `setup-ai-models.ps1` from the folder that holds `aiserver` (PowerShell 5.1
   or 7). It:
   * checks 64-bit Windows;
   * installs the VC++ runtime;
   * creates `C:\eCare360\AiModels` (IIS_IUSRS modify);
   * downloads the three default models (about 3.1 GB, resumable);
   * writes `models.json`;
   * removes the "eCare360 AI Server" **Windows Service** of the first version, if there is one;
   * stops the app pool, copies `aiserver` into `C:\eCare360\AiServer` (keeping the server's own appsettings.json);
   * creates or updates the app pool and the site (127.0.0.1:5290), starts them and checks `http://127.0.0.1:5290/`;
   * warns about 32-bit app pools;
   * ends with "Done", or with a red "NOT finished" list (exit code 1) when the files are missing, the port is taken
     by another site, the site does not answer, or a model did not download.

   Options: `-ModelsPath`, `-AiServerPath`, `-Models`, `-Port`, `-SkipDownload`, `-SkipAiServer`.
5. Recycle the EMR.Api app pools.
6. Hospital Settings > OPD: switch on AI Assist per branch. In EMR Templates, switch on Voice per field.

Updating the AI server later: publish a new `aiserver` folder next to the script and run the script again with
`-SkipDownload` (it stops the pool, copies, starts). By hand: stop the `eCare360AiServer` app pool, copy over
`C:\eCare360\AiServer`, start it.

## 8. Technical notes

* **LLamaSharp 0.25.0, not 1.x.** 1.1.2 has only a netstandard2.0 build for .NET 9. It brought .NET 11 builds of
  System.Text.Json, System.Diagnostics.DiagnosticSource and Microsoft.Extensions.Logging.Abstractions, which broke
  `HttpClient` (`MissingMethodException`). 0.25.0 targets net8.0 and leaves the framework's own copies in place.
* **EMR.Api calls the AI server with plain JSON-RPC** (`tools/call` over HttpClient, read line by line as SSE so the
  progress notifications arrive live). The MCP client SDK is not used, for the same assembly-version reason.
* **Tried and not used** (speed on CPU):
  * LLM flash attention: no gain on CPU and it changed answers.
  * Whisper with a shorter audio window (`audio_ctx`): 3–4× faster, but "Headache" became "Hedek".
  * Whisper base.en: 3× faster, but "Cough" became "Quof".
  * Qwen3-1.7B as the default: it writes longer JSON and ran out of tokens; it stays an option for small servers.
* **ModelContextProtocol.AspNetCore 2.4.1**: 2.5.0 needs net10.
* **Mac development**:
  * The native libraries reference `libX.1.dylib`, so `AiNatives.targets` copies the `.1` names after build.
  * Whisper.net's netstandard build needs a `DllImportResolver` on macOS only (in `SpeechService`).
  * Windows and Linux need neither.

## 9. Test results (27 Dec 2026, Apple Silicon Mac, CPU only; server CPUs differ)

* **Dictation**, browser end to end (AudioWorklet → pause detection → WAV → MCP → field):
  * English: "Patient complains of fever for 3 days with dry cough and body ache, taking Paracetamol 650mg twice
    daily." (~0.5 s per phrase)
  * Hindi through EMR.Api (turbo + LLM): "Fever for 3 days with dry cough and body pain." from Hinglish, about 4 s.
* **Translation** (8 Hindi / Bengali samples): the current prompt was kept.
  * Word lists in the prompt made the 4B model swap unlisted symptoms for listed ones (abdominal pain → fever), so
    they were dropped.
  * A remaining weakness is uncommon or misheard words (झनझनाहट "tingling" → "crackling sensation"). The Heard line
    is the check.
* **Suggestions** after the move to the AI server (job + early diagnoses, 2 threads): diagnoses after 2–5 s, all done
  after 6–8 s. Before: 8–13 s each:
  * Fever → acute viral pharyngitis, CBC, Paracetamol 500 mg 1-0-1.
  * Burning micturition → acute cystitis, urine routine.
  * Diabetic numbness → diabetic neuropathy.
* **UI**: checked in headless Chrome with mock data: popup, panel, template designer at 1600 / 1280 / 1024 / 700 px,
  and the model panel in normal and error states.
* **First server** (Windows Server 2022, 2 vCPUs, AVX2): about 10× slower than the Mac. A suggestion took 80+ s
  before the move, which ran into EMR.Web's 100 s HTTP time-out ("not reachable"); that is why suggestions became jobs.
* **Publish**: EMR.AiServer win-x64 has only the win-x64 Whisper and llama libraries; EMR.Api has none.

## 10. SQL

| Script | What |
|---|---|
| 2713 | `EmrTemplateFields.VoiceEnabled`, `AiRole`; `usp_Company_CopyLabMasters` copies them |
| 2714 | `HospitalSettings.EnableDoctorAiAssistant`; `DoctorAiSuggestionLog`, `DoctorAiSuggestionAction`; `usp_Api_DoctorAi_Context`, `_DoctorHistory`, `_MatchItems`, `_Log`, `_Action` |

Not built yet: `Tools/DoctorAiEval` (sample cases and timing for speech and suggestions).

## 11. Risks and limits

* **Speed on CPU**: a 4B model answers in about 6–8 s on a fast CPU with 2 threads. On a 2-vCPU server expect about
  30–60 s (diagnoses earlier), and dictation that is several times slower than on a desktop: **8 or more cores** are
  recommended. Suggestions run only on the button and show a timer. Qwen3-1.7B is the fast option.
* **Small-model accuracy**: suggestions are grounded to our masters, labelled "suggestions only", added only on a click,
  and logged.
* **Hindi / Bengali**: translation by a local 4B model can get an unclear word wrong. The Heard line shows the original.
* **Microphone**: needs https (or localhost).
* **Resources**: disk about 3.1 GB for the defaults. RAM about 3–4 GB while the LLM is loaded plus about 1 GB with
  Whisper small + turbo, all in the one AI server whatever the number of EMR instances. Models load on first use
  after a restart (a few seconds; opening the Doctor AI panel warms the LLM).

## 12. Lite AI engine (29 Dec 2026)

A second engine for servers too small for Whisper and a language model. Chosen per branch in Hospital Settings > OPD >
**AI Engine** (`HospitalSettings.DoctorAiEngine`: `FULL` = everything above, the default; `LITE` = this section). Both
engines use the same popup, the same matching to the EMR masters, allergy marking, controlled-drug filter and audit log.

| | Lite AI | Full AI |
|---|---|---|
| Runs in | EMR.Api (no AI server) | EMR.AiServer |
| Suggestions | ML.NET classifier: symptoms to condition | language model (GGUF) |
| Voice | Vosk small models: English (India), Hindi (stays in Hindi script); no Bengali | Whisper + translation to English |
| Downloads | about 36 MB (English) + 43 MB (Hindi), voice only | 2.5 GB and more |

- **ML.NET has no speech recogniser**, so Lite voice is Vosk (Apache-2.0, offline, .NET package), not ML.NET.
- `LiteKnowledge.cs`: symptoms (English, Hinglish, Hindi script, "no fever" is understood), about 60 outpatient conditions,
  first tests, danger signs. **A doctor should review this list.** Its medicines are symptomatic only (paracetamol, ORS,
  omeprazole, ondansetron, levocetirizine); none for a child under 12, an unrecorded age or a pregnancy.
- `LiteDoctorAi.cs`: trained in memory from that list and from the company's saved consultations (a diagnosis made in 5 or
  more visits; its tests and medicines when in 40 % of them); again every 12 hours. Nothing is stored or sent anywhere.
- `LiteSpeech.cs`: one phrase = a fraction of a second on one core, about 120 MB of memory per language. `LiteWords` puts misheard
  medicine names right by sound ("met form in" = metformin); the doctor then sees "heard:" under the field to check.
- The Vosk libraries are copied by EMR.Api.csproj into `vosk/win-x64` (also when published from a Mac).
- Measure after any change: `dotnet run -c Release --project Tools/DoctorAiEval [folder of en*.wav / hi*.wav]`.
