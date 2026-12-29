using System.Text.Json;
using System.Text.RegularExpressions;
using EMR.Shared.Security;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Models.Entities;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using EMR.Web.Services.Geography;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>
/// IPD > New Admission, Admission List and the IPD Patient workspace (SQLScripts/2422-2424).
/// The patient is found / registered through the Patient Master service exactly as OPD and LAB do (phone first);
/// everything of the admission goes Web -> EMR.Api api/ipd -> stored procedures.
/// </summary>
[Authorize]
public class IpdAdmissionController(
    IpdApiClient api,
    IPatientService patientService,
    IStateService stateService,
    IDistrictService districtService,
    ICityService cityService,
    IAreaService areaService,
    IAuditLogService auditLogService,
    IActionPermissionGuard permissionGuard,
    IPrintTemplateRuntime printRuntime,
    IWebHostEnvironment env,
    ILogger<IpdAdmissionController> logger) : Controller
{
    public const string AdmissionPage = "IPD.ADMISSION";
    public const string PatientPage = "IPD.PATIENT";
    private static readonly string[] LookupNames =
    [
        "doctors", "referralDoctors", "departments", "tariffCategories", "insurances", "corporates", "schemes", "packages", "consents",
        "paymentModes", "settings", "bedCategories", "relations", "idTypes", "religions", "occupations", "maritalStatuses", "languages", "countries"
    ];

    private IActionResult Fail(string message) => Json(new { success = false, error = message });

    private async Task<IActionResult> ApiJson(Func<Task<object>> call)
    {
        try { return Json(new { success = true, data = await call() }); }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex)
        {
            logger.LogWarning(ex, "IPD API unreachable");
            return Fail("The EMR API is not reachable. Try again in a moment.");
        }
    }

    /// <summary>A write procedure's row: { Success, Error, ... } -> the page's { success, error, data }.</summary>
    private static (bool Ok, string? Error, JsonElement Row) Outcome(JsonElement row) =>
        row.ValueKind == JsonValueKind.Object && row.B("Success") ? (true, null, row)
            : (false, row.ValueKind == JsonValueKind.Object && row.S("Error") is { Length: > 0 } e ? e : "The request could not be completed.", row);

    private async Task<IActionResult> WriteJson(Func<Task<JsonElement>> call, Func<JsonElement, Task>? onSuccess = null)
    {
        try
        {
            var (ok, error, row) = Outcome(await call());
            if (!ok) return Fail(error!);
            if (onSuccess != null) await onSuccess(row);
            return Json(new { success = true, data = row });
        }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        catch (HttpRequestException ex)
        {
            logger.LogWarning(ex, "IPD API unreachable");
            return Fail("The EMR API is not reachable. Nothing was saved; try again in a moment.");
        }
    }

    private static object NamedSets(List<JsonElement> sets, string[] names) =>
        names.Select((n, i) => (n, i)).ToDictionary(x => x.n, x => x.i < sets.Count ? (object)sets[x.i] : Array.Empty<object>());

    // ═════════════════════════════════════════════════════════════════════════════════════════════════════════
    //  New Admission
    // ═════════════════════════════════════════════════════════════════════════════════════════════════════════
    [HttpGet]
    public async Task<IActionResult> New(int? patientId, int? opdServiceId, int? estimateId, int? bedId, int? adviceId)
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        // admission advised from OPD (SQLScripts/2438): the form is filled from the advice
        if (adviceId is > 0)
        {
            try
            {
                var adv = (await api.GetAsync("/advice" + IpdApiClient.Q(("status", "PENDING")))).Items().FirstOrDefault(x => x.I("AdviceId") == adviceId);
                if (adv.ValueKind == System.Text.Json.JsonValueKind.Object)
                {
                    patientId = adv.I("PatientId"); opdServiceId = adv.NI("OpdServiceId");
                    ViewBag.Advice = new { AdviceId = adv.I("AdviceId"), DoctorId = adv.NI("DoctorId"), DepartmentId = adv.NI("DepartmentId"), Reason = adv.S("Reason"),
                                           Diagnosis = adv.S("Diagnosis"), DiagnosisCode = adv.S("DiagnosisCode"), Urgency = adv.S("Urgency") };
                }
                else TempData["Error"] = "The admission advice is no longer pending.";
            }
            catch (HttpRequestException) { /* the form opens empty */ }
        }
        ViewBag.PatientId = patientId is > 0 && await patientService.GetByIdAsync(patientId.Value) != null ? patientId : null;
        ViewBag.OpdServiceId = opdServiceId;
        ViewBag.BedId = bedId;   // "Admit to this bed" from the Bed Board
        ViewBag.EstimateId = estimateId;
        ViewBag.CanBackdate = await permissionGuard.AllowsAsync(HttpContext, AdmissionPage, "BACKDATE");
        ViewBag.CanWaiveAdvance = await permissionGuard.AllowsAsync(HttpContext, AdmissionPage, "WAIVE_ADVANCE");
        ViewBag.Abha = (await HttpContext.RequestServices.GetRequiredService<IGovernmentIdFeatures>().GetAsync(HttpContext)).Abha;
        return View();
    }

    [HttpGet]
    public Task<IActionResult> Lookups() => ApiJson(async () => NamedSets(await api.SetsAsync("/lookups"), LookupNames));

    /// <summary>The same lookups for the workspace (edit admission), under the IPD Patient page.</summary>
    [HttpGet]
    public Task<IActionResult> PatientLookups() => Lookups();

    [HttpGet]
    public Task<IActionResult> Beds(int? tariffCategoryId) => ApiJson(async () => await api.GetAsync("/beds" + IpdApiClient.Q(("tariffCategoryId", tariffCategoryId))));

    [HttpGet]
    public Task<IActionResult> PatientStatus(int patientId) => ApiJson(async () =>
        NamedSets(await api.SetsAsync($"/patients/{patientId}/status"), ["open", "estimates", "previous"]));

    [HttpGet]
    public Task<IActionResult> PatientEstimates(int patientId) => PatientStatus(patientId);

    /// <summary>ICD-10 codes by code or words (SQLScripts/2433): provisional diagnosis on admission and edit.</summary>
    [HttpGet]
    public Task<IActionResult> IcdSearch(string? q) => ApiJson(async () => await api.GetAsync("/icd" + IpdApiClient.Q(("q", q))));

    [HttpGet]
    public Task<IActionResult> ConsentPreview(int consentId) => ApiJson(async () => await api.GetAsync($"/consent-templates/{consentId}"));

    [HttpGet]
    public Task<IActionResult> PatientConsentPreview(int consentId) => ConsentPreview(consentId);

    // ── patient search: the Patient Master searches of OPD / LAB (Global Patient Search setting honoured) ──
    private async Task<int?> SearchBranchAsync()
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return null;
        var settings = await printRuntime.SettingsAsync(branchId.Value);
        return settings?.GlobalPatientSearchRequired == true ? null : branchId;
    }

    [HttpGet]
    public async Task<IActionResult> SearchPatientByPhone(string phone) =>
        string.IsNullOrWhiteSpace(phone) || phone.Trim().Length < 3 ? Json(Array.Empty<object>())
            : Json(await patientService.SearchByPhoneAsync(phone.Trim(), await SearchBranchAsync()));

    [HttpGet]
    public async Task<IActionResult> SearchPatientByCode(string code) =>
        string.IsNullOrWhiteSpace(code) || code.Trim().Length < 2 ? Json(Array.Empty<object>())
            : Json(await patientService.SearchByCodeAsync(code.Trim(), await SearchBranchAsync()));

    [HttpGet]
    public async Task<IActionResult> SearchPatientByName(string name) =>
        string.IsNullOrWhiteSpace(name) || name.Trim().Length < 2 ? Json(Array.Empty<object>())
            : Json(await patientService.SearchByNameAsync(name.Trim(), await SearchBranchAsync()));

    [HttpGet]
    public async Task<IActionResult> GetPatientDetails(int id)
    {
        var p = await patientService.GetByIdAsync(id);
        if (p is null) return NotFound();
        var (y, m, d) = p.DateOfBirth.HasValue ? EMR.Common.AgeCalculator.FromDateOfBirth(p.DateOfBirth.Value) : (0, 0, 0);
        var split = PatientAddress.Split(p.Address);
        return Json(new
        {
            p.PatientId, p.PatientCode, p.PhoneNumber, p.SecondaryPhoneNumber, p.Salutation, p.FirstName, p.MiddleName, p.LastName, p.Gender,
            p.EmailId, p.GuardianName, p.IdentificationTypeId, p.IdentificationNumber, p.IdentificationFilePath, p.AbhaNumber, p.AbhaAddress, p.BeneficiaryId,
            p.PhotoPath, p.BloodGroup, p.KnownAllergies, p.Remarks, p.DateOfBirth,
            AgeYears = p.DateOfBirth.HasValue ? y : (int?)null, AgeMonths = p.DateOfBirth.HasValue ? m : (int?)null, AgeDays = p.DateOfBirth.HasValue ? d : (int?)null,
            p.ReligionId, p.MaritalStatusId, p.OccupationId, p.LanguageId, p.CountryId, p.StateId, p.DistrictId, p.CityId, p.AreaId,
            Address = split.Address, Pincode = p.Pincode ?? split.Pincode, p.RelationId
        });
    }

    [HttpGet]
    public async Task<IActionResult> GetStatesByCountry(int countryId) =>
        Json((await stateService.GetByCountryAsync(countryId)).Where(s => s.IsActive).Select(s => new { s.StateId, s.StateName }));

    [HttpGet]
    public async Task<IActionResult> GetDistrictsByState(int stateId) =>
        Json((await districtService.GetByStateAsync(stateId)).Where(d => d.IsActive).Select(d => new { d.DistrictId, d.DistrictName }));

    [HttpGet]
    public async Task<IActionResult> GetCitiesByDistrict(int districtId) =>
        Json((await cityService.GetByDistrictAsync(districtId)).Where(c => c.IsActive).Select(c => new { c.CityId, c.CityName }));

    [HttpGet]
    public async Task<IActionResult> GetAreasByCity(int cityId) =>
        Json((await areaService.GetByCityAsync(cityId)).Where(a => a.IsActive).Select(a => new { a.AreaId, a.AreaName }));

    // Pincode -> Country / State / District / City / Area for the admission form (SQLScripts/2680, as OPD/LookupPincode)
    [HttpGet]
    public async Task<IActionResult> LookupPincode(string? pincode, [FromServices] PincodeApiClient pincodes)
    {
        pincode = (pincode ?? "").Trim();
        if (pincode.Length != 6 || !pincode.All(char.IsAsciiDigit) || pincode[0] == '0')
            return Json(new { success = false, message = "Enter a 6-digit pincode." });
        try
        {
            return Json(new { success = true, data = await pincodes.LookupAsync(pincode) });
        }
        catch (Exception ex) when (ex is HttpRequestException or InvalidOperationException or TaskCanceledException)
        {
            return Json(new { success = false, message = "The pincode could not be looked up now. Choose the city and area from the lists." });
        }
    }

    // ── save ────────────────────────────────────────────────────────────────────────────────────────────────
    private async Task<string?> SaveUploadAsync(IFormFile? file, string folder, string[] allowed)
    {
        if (file is null || file.Length == 0) return null;
        var ext = Path.GetExtension(file.FileName).ToLowerInvariant();
        if (!allowed.Contains(ext)) throw new InvalidOperationException($"{file.FileName}: only {string.Join(", ", allowed)} files can be uploaded.");
        if (file.Length > 10 * 1024 * 1024) throw new InvalidOperationException($"{file.FileName} is larger than 10 MB.");
        var dir = Path.Combine(env.WebRootPath, "uploads", folder);
        Directory.CreateDirectory(dir);
        var name = $"{Guid.NewGuid()}{ext}";
        await using (var stream = new FileStream(Path.Combine(dir, name), FileMode.Create)) await file.CopyToAsync(stream);
        return $"/uploads/{folder}/{name}";
    }

    /// <summary>A signature drawn on the pad (PNG data URL) saved as a file; null when none was drawn.</summary>
    private async Task<string?> SaveSignatureAsync(string? dataUrl)
    {
        if (string.IsNullOrWhiteSpace(dataUrl)) return null;
        var m = Regex.Match(dataUrl, "^data:image/png;base64,(?<b>[A-Za-z0-9+/=]+)$");
        if (!m.Success) return null;
        var bytes = Convert.FromBase64String(m.Groups["b"].Value);
        if (bytes.Length == 0 || bytes.Length > 2 * 1024 * 1024) return null;
        var dir = Path.Combine(env.WebRootPath, "uploads", "ipd", "signatures");
        Directory.CreateDirectory(dir);
        var name = $"{Guid.NewGuid()}.png";
        await System.IO.File.WriteAllBytesAsync(Path.Combine(dir, name), bytes);
        return $"/uploads/ipd/signatures/{name}";
    }

    private static string? Validate(IpdAdmissionForm m)
    {
        var phone = Regex.Replace(m.PhoneNumber ?? "", "\\D", "");
        if (phone.Length != 10) return "Enter the patient's 10-digit mobile number.";
        if (string.IsNullOrWhiteSpace(m.FirstName)) return "Enter the patient's first name.";
        if (string.IsNullOrWhiteSpace(m.LastName)) return "Enter the patient's last name.";
        if (string.IsNullOrWhiteSpace(m.Gender)) return "Choose the patient's gender.";
        if (m.RelationId is null or <= 0) return "Choose the relation (who owns the mobile number).";
        if (m.AgeMonths is > 12) return "Month cannot exceed 12.";
        if (m.AgeDays is > 30) return "Days cannot exceed 30.";
        if (m.AgeYears is < 0 or > 150) return "Years must be between 0 and 150.";
        if (!m.DateOfBirth.HasValue && (m.AgeYears ?? 0) + (m.AgeMonths ?? 0) + (m.AgeDays ?? 0) <= 0) return "Enter the patient's age or date of birth.";
        if (!string.IsNullOrWhiteSpace(m.AbhaNumber) && Regex.Replace(m.AbhaNumber, "\\D", "").Length != 14) return "ABHA Number must have 14 digits.";
        if (m.AdmittingDoctorId <= 0) return "Choose the admitting doctor.";
        if (m.ConsultantDoctorId <= 0) return "Choose the consultant (treating doctor).";
        if (m.TariffCategoryId <= 0) return "Choose the tariff category.";
        if (m.BedId <= 0) return "Choose a bed.";
        return null;
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    [RequestSizeLimit(40 * 1024 * 1024)]
    public async Task<IActionResult> Save([FromForm] IpdAdmissionForm model, IFormFile? profilePictureFile, IFormFile? identificationFile, IFormFile? payerCardFile)
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return Fail("Please select a branch first.");
        if (Validate(model) is { } invalid) return Fail(invalid);

        bool canBackdate = await permissionGuard.AllowsAsync(HttpContext, AdmissionPage, "BACKDATE");
        bool canWaive = await permissionGuard.AllowsAsync(HttpContext, AdmissionPage, "WAIVE_ADVANCE");

        string? cardPath, sigPath, witnessSigPath;
        try
        {
            if (await SaveUploadAsync(identificationFile, "identifications", [".pdf", ".jpg", ".jpeg", ".png"]) is { } idPath) model.IdentificationFilePath = idPath;
            if (await SaveUploadAsync(profilePictureFile, "patients", [".jpg", ".jpeg", ".png", ".gif"]) is { } photo) model.PhotoPath = photo;
            cardPath = await SaveUploadAsync(payerCardFile, "ipd/payer", [".pdf", ".jpg", ".jpeg", ".png"]);
            sigPath = await SaveSignatureAsync(model.ConsentSignature);
            witnessSigPath = await SaveSignatureAsync(model.WitnessSignature);
        }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }

        // age / date of birth, as OPD / LAB registration
        if ((model.AgeYears ?? 0) + (model.AgeMonths ?? 0) + (model.AgeDays ?? 0) > 0)
            model.DateOfBirth = EMR.Common.AgeCalculator.ToDateOfBirth(model.AgeYears ?? 0, model.AgeMonths ?? 0, model.AgeDays ?? 0);

        // ── the patient: Patient Master, exactly like OPD / LAB (an existing patient's phone is changed only in Patient Master) ──
        PatientMaster? existing = null;
        if (model.PatientId > 0)
        {
            existing = await patientService.GetByIdAsync(model.PatientId);
            if (existing is null) return Fail("The selected patient does not belong to this company. Search the patient again.");
            if (!string.IsNullOrWhiteSpace(existing.PhoneNumber)) model.PhoneNumber = existing.PhoneNumber;
        }
        var patient = new PatientMaster
        {
            PatientId = model.PatientId, FirstName = model.FirstName!.Trim(), MiddleName = model.MiddleName?.Trim(), LastName = model.LastName!.Trim(),
            PhoneNumber = Regex.Replace(model.PhoneNumber ?? "", "\\D", ""), SecondaryPhoneNumber = model.SecondaryPhoneNumber, EmailId = model.EmailId,
            Gender = model.Gender, DateOfBirth = model.DateOfBirth, RelationId = model.RelationId, Salutation = model.Salutation,
            PhotoPath = string.IsNullOrWhiteSpace(model.PhotoPath) ? existing?.PhotoPath : model.PhotoPath,
            IdentificationFilePath = string.IsNullOrWhiteSpace(model.IdentificationFilePath) ? existing?.IdentificationFilePath : model.IdentificationFilePath,
            IdentificationTypeId = model.IdentificationTypeId, IdentificationNumber = model.IdentificationNumber,
            AbhaNumber = string.IsNullOrWhiteSpace(model.AbhaNumber) ? null : Regex.Replace(model.AbhaNumber, "\\D", ""), AbhaAddress = model.AbhaAddress,
            ReligionId = model.ReligionId, GuardianName = model.GuardianName, CountryId = model.CountryId, StateId = model.StateId,
            DistrictId = model.DistrictId, CityId = model.CityId, AreaId = model.AreaId, Address = model.Address,
            Pincode = string.IsNullOrWhiteSpace(model.Pincode) ? null : model.Pincode.Trim(),
            HomeCollectionAddress = existing?.HomeCollectionAddress, Latitude = existing?.Latitude, Longitude = existing?.Longitude,
            OccupationId = model.OccupationId, MaritalStatusId = model.MaritalStatusId, LanguageId = model.LanguageId, BloodGroup = model.BloodGroup,
            KnownAllergies = model.KnownAllergies, Remarks = model.PatientRemarks, BranchId = branchId, CompanyId = User.GetCompanyId(), IsActive = true
        };

        int patientId;
        try
        {
            if (model.PatientId <= 0)
            {
                patientId = await patientService.CreateDemographicsOnlyAsync(patient, User.GetUserId());
                await auditLogService.LogAsync("IPD", "Patient.Create", $"Registered patient {patient.FirstName} {patient.LastName} for IPD admission.");
            }
            else
            {
                patientId = model.PatientId;
                await patientService.UpdateDemographicsAsync(patient, User.GetUserId());
            }
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "IPD admission: patient save failed");
            return Fail("The patient could not be saved: " + ex.Message);
        }

        // payer card upload goes on the primary payer
        var payers = model.PayersJson;
        if (cardPath != null && !string.IsNullOrWhiteSpace(payers))
        {
            try
            {
                var list = JsonSerializer.Deserialize<List<Dictionary<string, object?>>>(payers) ?? [];
                if (list.Count > 0) { list[0]["CardFilePath"] = cardPath; payers = JsonSerializer.Serialize(list); }
            }
            catch (JsonException) { return Fail("The payer details are not valid. Reload the page and try again."); }
        }

        string? consent = model.ConsentId is > 0
            ? JsonSerializer.Serialize(new
            {
                ConsentId = model.ConsentId, SignedByName = model.ConsentSignedByName, SignedByRelation = model.ConsentSignedByRelation,
                WitnessName = model.ConsentWitnessName, SignaturePath = sigPath, WitnessSignaturePath = witnessSigPath
            })
            : null;

        try
        {
            var row = await api.PostAsync("/admissions", new
            {
                model.RequestKey, PatientId = patientId, model.AdmissionAt, model.AdmissionType, model.AdmissionSource, model.OpdServiceId,
                model.ReferralDoctorId, model.AdmittingDoctorId, model.ConsultantDoctorId, model.DepartmentId, model.ProvisionalDiagnosis, model.DiagnosisCode,
                model.ReasonForAdmission, model.ExpectedDischargeAt, model.BedId, model.TariffCategoryId, model.PayerType, model.PackageId, model.EstimateId,
                model.Remarks, Payers = payers, Attendants = model.AttendantsJson, model.IsMlc, Mlc = model.MlcJson, Consent = consent,
                Payments = model.PaymentsJson, CanWaiveAdvance = canWaive, model.AdvanceWaiveReason, CanBackdate = canBackdate
            });
            var (ok, error, r) = Outcome(row);
            if (!ok) return Json(new { success = false, error, patientId });   // the patient stays saved: a retry reuses it
            var admissionId = r.I("AdmissionId");
            if (!r.B("Existing"))
                await auditLogService.LogActivityAsync(eventType: "IPD Admission", actionName: "IPD.Admit",
                    description: $"Admitted {patient.FirstName} {patient.LastName}, {r.S("IpNo")}" + (r.S("ReceiptNo") is { Length: > 0 } rn ? $", advance receipt {rn}" : ""),
                    userId: User.GetUserId(), branchId: branchId, moduleCode: "IPD", referenceNo: r.S("IpNo"), referenceId: admissionId,
                    patientCode: existing?.PatientCode);
            // the patient's visiting cards (SQLScripts/2630): one per attendant up to the ward's limit; the admission stands if this fails
            var cards = 0;
            try
            {
                var vc = await api.PostAsync($"/admissions/{admissionId}/visitor-cards/auto", new { });
                if (vc.B("Success")) cards = vc.I("ActiveCards");
            }
            catch (Exception ex) when (ex is InvalidOperationException or HttpRequestException) { logger.LogWarning(ex, "Visiting cards not issued for admission {Id}", admissionId); }
            var advanceId = r.NI("AdvanceId");
            return Json(new
            {
                success = true, admissionId, ipNo = r.S("IpNo"), receiptNo = r.S("ReceiptNo"), advanceId, patientId,
                url = Url.ActionEncrypted(nameof(Patient), new { id = admissionId }),
                // the prints, encrypted (CLAUDE.md)
                face = Url.ActionEncrypted(nameof(PrintFaceSheet), new { id = admissionId }),
                band = Url.ActionEncrypted(nameof(PrintWristband), new { id = admissionId }),
                receipt = advanceId is int aid ? Url.ActionEncrypted(nameof(PrintReceipt), new { id = aid }) : null,
                cards, cardsUrl = cards > 0 ? Url.ActionEncrypted(nameof(PrintVisitorCard), new { id = admissionId }) : null
            });
        }
        catch (InvalidOperationException ex) { return Json(new { success = false, error = ex.Message, patientId }); }
        catch (HttpRequestException ex)
        {
            logger.LogWarning(ex, "IPD API unreachable on admission save");
            return Json(new { success = false, error = "The EMR API is not reachable. The admission was not saved; try again in a moment.", patientId });
        }
    }

    // ═════════════════════════════════════════════════════════════════════════════════════════════════════════
    //  Admission List
    // ═════════════════════════════════════════════════════════════════════════════════════════════════════════
    [HttpGet]
    public IActionResult Index() => User.GetCurrentBranchId() is null ? RedirectToAction("SelectBranch", "Account") : View();

    [HttpGet]
    public Task<IActionResult> ListData(string? status, DateTime? fromDate, DateTime? toDate, string? search, int? wardId, string? payerType, int page = 1, int pageSize = 25,
        int? consultantId = null, int? departmentId = null, string? flag = null, string? sort = null, bool withSummary = true, bool withLookups = true) =>
        ApiJson(async () =>
        {
            // tiles and filter lists only when the page asks for them (SQLScripts/2626)
            var sets = await api.SetsAsync(ListUrl(status, fromDate, toDate, search, wardId, payerType, page, pageSize, consultantId, departmentId, flag, sort)
                + $"&withSummary={(withSummary ? "true" : "false")}&withLookups={(withLookups ? "true" : "false")}");
            var named = (Dictionary<string, object>)NamedSets(sets, ["rows", "total", "summary", "wards", "consultants", "departments"]);
            // the row links, encrypted (CLAUDE.md): open patient, its tabs, prints
            named["links"] = sets.ElementAtOrDefault(0).Items().ToDictionary(r => r.I("AdmissionId").ToString(), r =>
            {
                var id = r.I("AdmissionId");
                string Tab(string t) => Url.ActionEncrypted("Patient", "IpdAdmission", new { id, tab = t });
                return new
                {
                    open = Url.ActionEncrypted("Patient", "IpdAdmission", new { id }), billing = Tab("billing"), advance = Tab("advance"), indent = Tab("indent"), bed = Tab("bed"),
                    face = Url.ActionEncrypted("PrintFaceSheet", "IpdAdmission", new { id }), wrist = Url.ActionEncrypted("PrintWristband", "IpdAdmission", new { id })
                };
            });
            named["export"] = Url.ActionEncrypted("ListExport", "IpdAdmission", new
            {
                status, fromDate = fromDate?.ToString("yyyy-MM-dd"), toDate = toDate?.ToString("yyyy-MM-dd"), search, wardId, payerType, consultantId, departmentId, flag, sort
            });
            return named;
        });

    private static string ListUrl(string? status, DateTime? fromDate, DateTime? toDate, string? search, int? wardId, string? payerType, int page, int pageSize,
        int? consultantId, int? departmentId, string? flag, string? sort) =>
        "/admissions" + IpdApiClient.Q(("status", status), ("fromDate", fromDate?.ToString("yyyy-MM-dd")), ("toDate", toDate?.ToString("yyyy-MM-dd")), ("search", search),
            ("wardId", wardId), ("payerType", payerType), ("page", page), ("pageSize", pageSize), ("consultantId", consultantId), ("departmentId", departmentId),
            ("flag", flag), ("sort", sort));

    /// <summary>The list as filtered and sorted on screen (all pages, up to 2000 admissions) as an Excel sheet.</summary>
    [HttpGet]
    public async Task<IActionResult> ListExport(string? status, DateTime? fromDate, DateTime? toDate, string? search, int? wardId, string? payerType,
        int? consultantId = null, int? departmentId = null, string? flag = null, string? sort = null)
    {
        List<JsonElement> sets;
        try { sets = await api.SetsAsync(ListUrl(status, fromDate, toDate, search, wardId, payerType, 1, 2000, consultantId, departmentId, flag, sort)); }
        catch (Exception ex) when (ex is InvalidOperationException or HttpRequestException) { TempData["Error"] = "The list could not be exported: " + ex.Message; return RedirectToAction(nameof(Index)); }
        var rows = sets.ElementAtOrDefault(0).Items();
        using var wb = new ClosedXML.Excel.XLWorkbook();
        var ws = wb.Worksheets.Add("Admissions");
        string[] head = ["IP No.", "Admitted", "UHID", "Patient", "Age", "Gender", "Mobile", "Ward", "Bed", "ICU", "Consultant", "Department", "Payer", "Tariff",
                         "Package", "MLC", "Day", "Expected discharge", "Bill so far", "Advance", "Balance", "Advance cover %", "Deposit alert", "Status"];
        for (var i = 0; i < head.Length; i++) ws.Cell(1, i + 1).Value = head[i];
        var r = 2;
        foreach (var x in rows)
        {
            object?[] v = [x.S("IpNo"), x.D("AdmissionAt"), x.S("PatientCode"), x.S("PatientName"), x.S("AgeText"), x.S("Gender"), x.S("PhoneNumber"), x.S("WardName"),
                x.S("BedNumber"), x.B("IsIcu") ? "Yes" : "", x.S("ConsultantDoctorName"), x.S("DepartmentName"), x.S("PayerType"), x.S("TariffCategoryName"),
                x.S("PackageName"), x.B("IsMlc") ? "Yes" : "", x.I("DayCount"), x.D("ExpectedDischargeAt"), x.M("BillNow"), x.M("NetAdvance"), x.M("BalanceDue"),
                x.NI("AdvanceCoverPct"), x.B("DepositAlert") ? "Yes" : "", x.S("Status").Replace('_', ' ')];
            for (var c = 0; c < v.Length; c++)
                ws.Cell(r, c + 1).Value = v[c] switch
                {
                    DateTime dt => dt, decimal m => m, int n => n, null => "", var o => o.ToString()
                };
            r++;
        }
        var hdr = ws.Range(1, 1, 1, head.Length);
        hdr.Style.Font.Bold = true; hdr.Style.Fill.BackgroundColor = ClosedXML.Excel.XLColor.FromHtml("#E2E8F0");
        ws.Columns(2, 2).Style.DateFormat.Format = "dd-MMM-yyyy hh:mm AM/PM";
        ws.Columns(18, 18).Style.DateFormat.Format = "dd-MMM-yyyy hh:mm AM/PM";
        ws.Columns(19, 21).Style.NumberFormat.Format = "#,##0.00";
        ws.SheetView.FreezeRows(1);
        ws.RangeUsed()?.SetAutoFilter();
        ws.Columns().AdjustToContents(1, Math.Min(r, 200));
        using var ms = new MemoryStream();
        wb.SaveAs(ms);
        await auditLogService.LogActivityAsync(eventType: "IPD Admission", actionName: "IPD.ListExport", description: $"Admission list exported ({rows.Count} rows)",
            userId: User.GetUserId(), branchId: User.GetCurrentBranchId(), moduleCode: "IPD", referenceId: 0);
        return File(ms.ToArray(), "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", $"Admissions_{DateTime.Now:yyyyMMdd_HHmm}.xlsx");
    }

    // ═════════════════════════════════════════════════════════════════════════════════════════════════════════
    //  IPD Patient workspace
    // ═════════════════════════════════════════════════════════════════════════════════════════════════════════
    private async Task<IpdPatientView?> LoadPatientAsync(int id)
    {
        var sets = await api.SetsAsync($"/admissions/{id}");
        var header = sets.First(0);
        if (!header.Has() || header.I("BranchId") != (User.GetCurrentBranchId() ?? 0)) return null;
        return new IpdPatientView
        {
            Header = header, Payers = sets.ElementAtOrDefault(1).Items(), Attendants = sets.ElementAtOrDefault(2).Items(), Mlc = sets.First(3),
            Consents = sets.ElementAtOrDefault(4).Items(), Movements = sets.ElementAtOrDefault(5).Items(), Advances = sets.ElementAtOrDefault(6).Items(),
            Documents = sets.ElementAtOrDefault(7).Items(), Log = sets.ElementAtOrDefault(8).Items()
        };
    }

    [HttpGet]
    public async Task<IActionResult> Patient(int id, string? tab)
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("SelectBranch", "Account");
        try
        {
            var model = await LoadPatientAsync(id);
            if (model is null) return NotFound();
            model.Tab = string.IsNullOrWhiteSpace(tab) ? "overview" : tab;
            foreach (var c in new[] { "EDIT", "CHANGE_TARIFF", "ADVANCE", "REFUND", "CONSENT", "DOCUMENT", "DOCUMENT_DELETE", "CANCEL", "TRANSFER", "CHARGE", "CHARGE_CANCEL", "RATE_EDIT", "DISCOUNT", "PACKAGE", "FINAL_BILL", "BILL_BACKDATE", "BILL_CANCEL", "LAB_ORDER", "LAB_CANCEL", "LAB_COLLECT", "LAB_REPORT", "PH_ISSUE", "PH_RETURN", "PH_INDENT", "PH_RECEIVE",
                                       "OT_BOOK", "OT_CHECKLIST", "OT_PROGRESS", "OT_ANAESTHESIA", "OT_NOTE", "OT_NOTE_SIGN", "OT_IMPLANT", "OT_CHARGE", "ICU_CHART", "ICU_CORRECT", "PREAUTH",
                                       "DISCHARGE_ADVISE", "CLEAR_PHARMACY", "CLEAR_LAB", "CLEAR_NURSING", "CLEAR_TPA", "DISCHARGE_SUMMARY", "DISCHARGE_SUMMARY_SIGN", "DISCHARGE_SUMMARY_ONBEHALF", "DISCHARGE_LAMA", "DEATH_RECORD", "GATEPASS", "GATEPASS_CREDIT", "FOLLOWUP",
                                       "CLIN_ASSESS", "CLIN_ASSESS_ONBEHALF", "CLIN_NOTE", "CLIN_ORDER", "CLIN_COUNTERSIGN", "CLIN_COUNTERSIGN_SKIP", "CLIN_CONSULT", "CLIN_CORRECT", "NURS_ASSESS", "NURS_CHART", "NURS_MAR", "NURS_HANDOVER", "NURS_INCIDENT", "ORDER_DONE",
                                       "DISCOUNT_HIGH", "INTERIM_BILL", "BILL_ADJUST", "BILL_ADJUST_CANCEL", "GATEPASS_STALE_BILL", "DISCHARGE_REOPEN", "ALLERGY", "CODE_STATUS", "ISOLATION",
                                       "ORDER_VERIFY", "ESCALATE", "ESCALATION_ACK", "MED_RECON", "TRANSFUSION", "RESTRAINT", "NEWBORN", "VISIT_CARD" })   // LAB_COLLECT, LAB_REPORT: IPD LAB orders (SQLScripts/2637)   // VISIT_CARD: visiting cards (SQLScripts/2630)   // flow-gap fixes (SQLScripts/2576)   // Clinical / Nursing tabs (SQLScripts/2565)   // Discharge tab (SQLScripts/2558)   // PREAUTH: Insurance / TPA tab (SQLScripts/2542)
                ViewData["Can" + c] = await permissionGuard.AllowsAsync(HttpContext, PatientPage, c);
            ViewData["CanEstimate"] = await permissionGuard.AllowsAsync(HttpContext, IpdEstimationController.EstimationPage, "VIEW");
            ViewData["CanAdmBackdate"] = await permissionGuard.AllowsAsync(HttpContext, AdmissionPage, "BACKDATE");   // 2688: Edit Admission time
            // 2698: TPA status chip in the header (Hospital Settings > IPD > TPA); empty when switched off
            try { ViewData["TpaChip"] = (await api.SetsAsync($"/tpa-desk/chips?admissionId={id}")).ElementAtOrDefault(0).Items().FirstOrDefault(); }
            catch (Exception ex) when (ex is HttpRequestException or InvalidOperationException) { ViewData["TpaChip"] = null; }
            return View(model);
        }
        catch (HttpRequestException) { ViewData["PageName"] = "IPD Patient"; return View("ApiDown"); }
        catch (InvalidOperationException ex) { TempData["Error"] = ex.Message; return RedirectToAction(nameof(Index)); }
    }

    [HttpGet]
    public Task<IActionResult> PatientData(int id) => ApiJson(async () =>
        NamedSets(await api.SetsAsync($"/admissions/{id}"), ["header", "payers", "attendants", "mlc", "consents", "movements", "advances", "documents", "log"]));

    /// <summary>The admission's journey as one workflow (SQLScripts/2644) for the bar on the patient page and the "Go" in
    /// validation messages. CanAct: the user holds one of the step's controls ("PAGE:CONTROL" = another page), so a "Go" is
    /// offered only to someone allowed to do the step; the step itself is checked again where it is done.
    /// SQLScripts/2711: a step only certain people can do (the countersign: the doctors of the orders) is not offered to a login
    /// that is not one of them (ActorIsMe = 0); Actors names them for the "Waiting for" line.</summary>
    [HttpGet]
    public Task<IActionResult> Workflow(int id) => ApiJson(async () =>
    {
        var rows = (await api.SetsAsync($"/admissions/{id}/workflow")).ElementAtOrDefault(0).Items();
        var allowed = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
        async Task<bool> CanAny(string controls)
        {
            foreach (var c in controls.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
            {
                if (!allowed.TryGetValue(c, out var ok))
                {
                    var p = c.Split(':');
                    allowed[c] = ok = p.Length == 2 ? await permissionGuard.AllowsAsync(HttpContext, p[0], p[1]) : await permissionGuard.AllowsAsync(HttpContext, PatientPage, c);
                }
                if (ok) return true;
            }
            return false;
        }
        var steps = new List<object>(rows.Count);
        foreach (var r in rows)
            steps.Add(new
            {
                seq = r.I("Seq"), stage = r.S("Stage"), key = r.S("StepKey"), title = r.S("Title"), state = r.S("State"), detail = r.S("Detail"),
                doneAt = r.D("DoneAt"), amount = r.Prop("Amount") is null ? (decimal?)null : r.M("Amount"), tab = r.S("Tab"),
                canAct = (r.Prop("ActorIsMe") is null || r.B("ActorIsMe")) && await CanAny(r.S("Controls")),
                actors = r.Prop("Actors") is null ? null : r.S("Actors"),
                canSkip = r.Prop("SkipControl") is not null && await CanAny(r.S("SkipControl"))   // SQLScripts/2712: the countersign can be skipped with a reason
            });
        return new { steps, bedBoard = Url.ActionEncrypted("Index", "IpdBeds", new { tab = "housekeeping", admissionId = id }) };
    });

    public sealed class UpdateBody
    {
        public string AdmissionType { get; set; } = "ELECTIVE";
        public string AdmissionSource { get; set; } = "DIRECT";
        public int? ReferralDoctorId { get; set; }
        public int AdmittingDoctorId { get; set; }
        public int ConsultantDoctorId { get; set; }
        public int? DepartmentId { get; set; }
        public string? ProvisionalDiagnosis { get; set; }
        public string? DiagnosisCode { get; set; }
        public string? ReasonForAdmission { get; set; }
        public DateTime? ExpectedDischargeAt { get; set; }
        public int TariffCategoryId { get; set; }
        public string PayerType { get; set; } = "CASH";
        public int? PackageId { get; set; }
        public string? Remarks { get; set; }
        public string? Payers { get; set; }
        public string? Attendants { get; set; }
        public bool IsMlc { get; set; }
        public string? Mlc { get; set; }
        public string? PackageReason { get; set; }
        public DateTime? AdmissionAt { get; set; }          // 2688: null = unchanged
        public string? AdmissionAtReason { get; set; }
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Update(int id, [FromBody] UpdateBody b)
    {
        var canTariff = await permissionGuard.AllowsAsync(HttpContext, PatientPage, "CHANGE_TARIFF");
        var canPackage = await permissionGuard.AllowsAsync(HttpContext, PatientPage, "PACKAGE");
        // 2688: an admission time more than 30 minutes back needs the Backdate permission, as a new admission
        var canBackdate = b.AdmissionAt.HasValue && await permissionGuard.AllowsAsync(HttpContext, AdmissionPage, "BACKDATE");
        return await WriteJson(() => api.PostAsync($"/admissions/{id}/update", new
        {
            b.AdmissionType, b.AdmissionSource, b.ReferralDoctorId, b.AdmittingDoctorId, b.ConsultantDoctorId, b.DepartmentId, b.ProvisionalDiagnosis,
            b.DiagnosisCode, b.ReasonForAdmission, b.ExpectedDischargeAt, b.TariffCategoryId, b.PayerType, b.PackageId, b.Remarks, b.Payers, b.Attendants,
            b.IsMlc, b.Mlc, CanChangeTariff = canTariff, CanChangePackage = canPackage, b.PackageReason,
            b.AdmissionAt, b.AdmissionAtReason, CanBackdate = canBackdate
        }), _ => auditLogService.LogActivityAsync(eventType: "IPD Admission", actionName: "IPD.Edit",
            description: $"Admission {id} details updated." + (b.AdmissionAt.HasValue ? $" Admission time set to {b.AdmissionAt:dd-MMM-yyyy hh:mm tt}: {b.AdmissionAtReason}" : ""),
            userId: User.GetUserId(), branchId: User.GetCurrentBranchId(), moduleCode: "IPD", referenceId: id));
    }

    public sealed class CancelBody { public string? Reason { get; set; } public string? RefundMethod { get; set; } public string? RefundRefNo { get; set; } }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Cancel(int id, [FromBody] CancelBody b)
    {
        // an advance still held is paid back in the same step: that needs the Refund permission too
        if (!string.IsNullOrWhiteSpace(b.RefundMethod) && !await permissionGuard.AllowsAsync(HttpContext, PatientPage, "REFUND"))
            return Fail("An advance is held on this admission and you are not allowed to refund it. Ask a user with the Refund permission.");
        return await WriteJson(() => api.PostAsync($"/admissions/{id}/cancel", new { b.Reason, b.RefundMethod, b.RefundRefNo }),
            _ => auditLogService.LogActivityAsync(eventType: "IPD Admission", actionName: "IPD.Cancel", description: $"Admission {id} cancelled: {b.Reason}",
                userId: User.GetUserId(), branchId: User.GetCurrentBranchId(), moduleCode: "IPD", referenceId: id));
    }

    public sealed class AdvanceBody { public string? Payments { get; set; } public string? Remarks { get; set; } public string? DiscType { get; set; } public decimal DiscValue { get; set; } public string? DiscReason { get; set; } public bool RoundOff { get; set; } }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AddAdvance(int id, [FromBody] AdvanceBody b)
    {
        // a discount on settlement needs the Discount control of the IPD Patient page (checked again by the procedure)
        var canDiscount = await permissionGuard.AllowsAsync(HttpContext, PatientPage, "DISCOUNT");
        var canHigh = await permissionGuard.AllowsAsync(HttpContext, PatientPage, "DISCOUNT_HIGH");   // above the branch's discount limit (2571)
        return await WriteJson(() => api.PostAsync($"/admissions/{id}/advance", new { Payments = b.Payments ?? "[]", b.Remarks, b.DiscType, b.DiscValue, b.DiscReason, b.RoundOff, CanDiscount = canDiscount, CanDiscountHigh = canHigh }),
            r => auditLogService.LogActivityAsync(eventType: "IPD Billing", actionName: "IPD.Advance",
                description: $"Receipt {r.S("ReceiptNo")} on admission {id}." + (r.M("Adjusted") > 0 ? $" Discount / round off {r.M("Adjusted").Rs()}" + (string.IsNullOrWhiteSpace(b.DiscReason) ? "" : $" ({b.DiscReason})") : ""),
                userId: User.GetUserId(), branchId: User.GetCurrentBranchId(), moduleCode: "IPD", referenceNo: r.S("ReceiptNo"), referenceId: id));
    }

    [HttpGet]
    public Task<IActionResult> AdvancePreview(int id, string? discType, decimal discValue = 0, bool roundOff = false) =>
        ApiJson(async () => (object)await api.GetAsync($"/admissions/{id}/advance-preview" + IpdApiClient.Q(("discType", discType), ("discValue", discValue), ("roundOff", roundOff))));

    public sealed class RefundBody { public decimal Amount { get; set; } public string? Method { get; set; } public string? RefNo { get; set; } public string? Reason { get; set; } }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public Task<IActionResult> RefundAdvance(int id, [FromBody] RefundBody b) =>
        WriteJson(() => api.PostAsync($"/admissions/{id}/refund", new { b.Amount, Method = b.Method ?? "", b.RefNo, b.Reason }),
            r => auditLogService.LogActivityAsync(eventType: "IPD Billing", actionName: "IPD.Refund", description: $"Advance refund {r.S("DocNo")} " + EMR.Common.EmrCurrency.Symbol + "{EMR.Common.EmrCurrency.Number(b.Amount)} on admission {id}: {b.Reason}",
                userId: User.GetUserId(), branchId: User.GetCurrentBranchId(), moduleCode: "IPD", referenceNo: r.S("DocNo"), referenceId: id));

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> SaveConsent(int id, [FromForm] int consentId, [FromForm] string? signedByName, [FromForm] string? signedByRelation,
        [FromForm] string? witnessName, [FromForm] string? signature, [FromForm] string? witnessSignature, [FromForm] int? otBookingId = null)
    {
        var sig = await SaveSignatureAsync(signature);
        var wsig = await SaveSignatureAsync(witnessSignature);
        return await WriteJson(() => api.PostAsync($"/admissions/{id}/consents", new
        {
            ConsentId = consentId, SignedByName = signedByName, SignedByRelation = signedByRelation, WitnessName = witnessName, SignaturePath = sig, WitnessSignaturePath = wsig,
            OtBookingId = otBookingId is > 0 ? otBookingId : null   // 2492: a surgical / anaesthesia consent of an OT booking
        }));
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> UploadDocument(int id, IFormFile? file, [FromForm] string? docType, [FromForm] string? title, [FromForm] string? remarks)
    {
        string? path;
        try { path = await SaveUploadAsync(file, "ipd/documents", [".pdf", ".jpg", ".jpeg", ".png", ".doc", ".docx"]); }
        catch (InvalidOperationException ex) { return Fail(ex.Message); }
        if (path is null) return Fail("Choose the file to upload.");
        return await WriteJson(() => api.PostAsync($"/admissions/{id}/documents", new { DocType = docType, Title = title, FilePath = path, Remarks = remarks }));
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public Task<IActionResult> RemoveDocument(int documentId) => WriteJson(() => api.PostAsync($"/documents/{documentId}/remove", new { }));

    // ═════════════════════════════════════════════════════════════════════════════════════════════════════════
    //  Visiting cards (SQLScripts/2630): the hours of the patient's current ward (Ward Master); issue / cancel = VISIT_CARD
    // ═════════════════════════════════════════════════════════════════════════════════════════════════════════
    [HttpGet]
    public Task<IActionResult> VisitorCards(int id) => ApiJson(async () =>
    {
        var s = await api.SetsAsync($"/admissions/{id}/visitor-cards");
        return new
        {
            info = s.First(0),
            cards = s.ElementAtOrDefault(1).Items().Select(c => new
            {
                row = c, print = c.S("Status") == "ACTIVE" ? Url.ActionEncrypted(nameof(PrintVisitorCard), new { id, cardId = c.I("CardId") }) : null
            }),
            slots = s.ElementAtOrDefault(2), attendants = s.ElementAtOrDefault(3),
            printAll = Url.ActionEncrypted(nameof(PrintVisitorCard), new { id })
        };
    });

    public sealed class VisitorCardBody { public string? HolderName { get; set; } public string? Relation { get; set; } public string? Phone { get; set; } }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> IssueVisitorCard(int id, [FromBody] VisitorCardBody b)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, PatientPage, "VISIT_CARD")) return Fail(PermissionFilter.DeniedMessage);
        return await WriteJson(() => api.PostAsync($"/admissions/{id}/visitor-cards", new { b.HolderName, b.Relation, b.Phone }),
            r => auditLogService.LogActivityAsync(eventType: "IPD Admission", actionName: "IPD.VisitorCard",
                description: $"Visiting card {r.S("CardNo")} issued" + (string.IsNullOrWhiteSpace(b.HolderName) ? "" : $" to {b.HolderName.Trim()}"),
                userId: User.GetUserId(), branchId: User.GetCurrentBranchId(), moduleCode: "IPD", referenceNo: r.S("CardNo"), referenceId: id));
    }

    public sealed class VisitorCardCancelBody { public int CardId { get; set; } public string? Reason { get; set; } }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> CancelVisitorCard(int id, [FromBody] VisitorCardCancelBody b)
    {
        if (!await permissionGuard.AllowsAsync(HttpContext, PatientPage, "VISIT_CARD")) return Fail(PermissionFilter.DeniedMessage);
        return await WriteJson(() => api.PostAsync($"/visitor-cards/{b.CardId}/cancel", new { b.Reason }),
            _ => auditLogService.LogActivityAsync(eventType: "IPD Admission", actionName: "IPD.VisitorCardCancel",
                description: $"Visiting card {b.CardId} of admission {id} cancelled: {b.Reason}",
                userId: User.GetUserId(), branchId: User.GetCurrentBranchId(), moduleCode: "IPD", referenceId: id));
    }

    // ═════════════════════════════════════════════════════════════════════════════════════════════════════════
    //  Prints
    // ═════════════════════════════════════════════════════════════════════════════════════════════════════════
    private Task PreparePrintAsync(string? docNo, string? docDate) =>
        IpdPrint.PrepareAsync(this, printRuntime, logger, User.GetCurrentBranchId() ?? 0,
            new PrintDocInfo { DocNo = docNo, DocDate = docDate, CopyLabel = "Original", PrintedBy = this.PrintedBy() });

    [HttpGet]
    public async Task<IActionResult> PrintFaceSheet(int id)
    {
        try
        {
            var model = await LoadPatientAsync(id);
            if (model is null) return NotFound();
            await PreparePrintAsync(model.Header.S("IpNo"), model.Header.Dt("AdmissionAt"));
            return View(model);
        }
        catch (HttpRequestException) { ViewData["PageName"] = "Admission Form"; return View("ApiDown"); }
    }

    [HttpGet]
    public async Task<IActionResult> PrintWristband(int id)
    {
        try
        {
            var model = await LoadPatientAsync(id);
            if (model is null) return NotFound();
            await PreparePrintAsync(model.Header.S("IpNo"), model.Header.Dt("AdmissionAt"));
            return View(model);
        }
        catch (HttpRequestException) { ViewData["PageName"] = "Wristband"; return View("ApiDown"); }
    }

    /// <summary>The active visiting cards of the admission (or one card), with the visiting hours of the patient's current ward.</summary>
    [HttpGet]
    public async Task<IActionResult> PrintVisitorCard(int id, int? cardId)
    {
        try
        {
            var s = await api.SetsAsync($"/admissions/{id}/visitor-cards");
            var info = s.First(0);
            if (!info.Has()) return NotFound();
            var cards = s.ElementAtOrDefault(1).Items().Where(c => c.S("Status") == "ACTIVE" && (cardId is null || c.I("CardId") == cardId)).ToList();
            await PreparePrintAsync(info.S("IpNo"), info.Dt("AdmissionAt"));
            return View(new IpdPrintView
            {
                Title = "Visiting card", DocNo = info.S("IpNo"), Header = info, Rows = cards, Rows2 = s.ElementAtOrDefault(2).Items(), PrintedBy = this.PrintedBy()
            });
        }
        catch (HttpRequestException) { ViewData["PageName"] = "Visiting card"; return View("ApiDown"); }
    }

    [HttpGet]
    public async Task<IActionResult> PrintConsent(int id)
    {
        try
        {
            var sets = await api.SetsAsync($"/consents/{id}");
            var doc = sets.First(0); var header = sets.First(1);
            if (!doc.Has() || !header.Has() || header.I("BranchId") != (User.GetCurrentBranchId() ?? 0)) return NotFound();
            await PreparePrintAsync(header.S("IpNo"), doc.Dt("SignedAt"));
            return View(new IpdPrintView { Title = doc.S("ConsentType"), DocNo = header.S("IpNo"), Header = header, Doc = doc });
        }
        catch (HttpRequestException) { ViewData["PageName"] = "Consent"; return View("ApiDown"); }
    }

    [HttpGet]
    public async Task<IActionResult> PrintReceipt(int id)
    {
        try
        {
            var sets = await api.SetsAsync($"/advances/{id}");
            var doc = sets.First(0); var header = sets.First(1);
            if (!doc.Has() || !header.Has() || header.I("BranchId") != (User.GetCurrentBranchId() ?? 0)) return NotFound();
            var refund = doc.S("Kind") == "REFUND";
            await PreparePrintAsync(doc.S("DocNo"), doc.Dt("CreatedDate"));
            return View(new IpdPrintView
            {
                Title = refund ? "Advance Refund Voucher" : doc.S("Kind") switch { "SETTLE" => "Payment Receipt", "ADJUST" => "Settlement Note", _ => "Advance Receipt" }, DocNo = doc.S("DocNo"), Header = header, Doc = doc,
                Rows = sets.ElementAtOrDefault(2).Items(), PrintedBy = this.PrintedBy()
            });
        }
        catch (HttpRequestException) { ViewData["PageName"] = "Receipt"; return View("ApiDown"); }
    }
}
