using EMR.Shared.Security;
using EMR.Web.Data;
using EMR.Web.Extensions;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;

namespace EMR.Web.Controllers;

/// <summary>
/// ABDM M1 (SQLScripts/2604): the ABHA dialog of OPD registration, IPD admission and LAB B2C / B2B booking - verify an ABHA
/// (Phase A) or create one with the patient's Aadhaar OTP, with ABHA Address and ABHA card (Phase B). Works only while
/// Hospital Settings > OPD > Enable ABHA is on. The Aadhaar number is passed to ABDM encrypted and is never kept. The ABDM transaction stays on the server (the page holds a
/// random handle tied to the user), so the page cannot swap in another patient's transaction or skip the OTP.
/// </summary>
[Authorize]
[RequiresPermission("OPD.PATIENTREGISTRATION")]
[RequiresPermission("IPD.ADMISSION")]
[RequiresPermission("LAB.LABORDERBOOKING.B2CBOOKING")]
[RequiresPermission("LAB.LABORDERBOOKING.B2BBOOKING")]
public class AbdmController(IAbdmService abdm, IGovernmentIdFeatures governmentIds, IMemoryCache cache, IAuditLogService auditLogService,
    IPatientService patientService, ApplicationDbContext dbContext, IAbdmShareService shares) : Controller
{
    private const int MaxOtpTries = 3;

    private sealed class Pending
    {
        public int UserId { get; init; }
        public int CompanyId { get; init; }
        public string TxnId { get; set; } = "";
        public string[] Scope { get; set; } = [];
        public string Method { get; init; } = "";
        public bool OtpSent { get; set; }
        public int Tries { get; set; }
        // create ABHA: the mobile given for the ABHA, and the ABHA once ABDM has created it
        public string Mobile { get; set; } = "";
        public AbhaLogin? Login { get; set; }
        public bool IsNew { get; set; }
    }

    /// <summary>The patient's ABDM login after an OTP, kept only for downloading the ABHA card (ABDM's token lasts 30 minutes).</summary>
    private sealed record CardLogin(int UserId, int CompanyId, string UserToken);

    private AbdmCaller Caller => new(User.GetCompanyId(), User.GetCurrentBranchId(), User.GetUserId());
    private static string Key(string handle) => "Abdm:Pending:" + handle;

    private string Keep(Pending p)
    {
        var handle = Guid.NewGuid().ToString("N");
        cache.Set(Key(handle), p, TimeSpan.FromMinutes(10));
        return handle;
    }

    private Pending? Find(string? handle) =>
        !string.IsNullOrEmpty(handle) && cache.TryGetValue(Key(handle), out Pending? p) && p is not null
        && p.UserId == User.GetUserId() && p.CompanyId == User.GetCompanyId() ? p : null;

    private async Task<IActionResult?> GuardAsync() =>
        (await governmentIds.GetAsync(HttpContext)).Abha ? null
            : Json(new { success = false, message = "ABHA is switched off in Hospital Settings." });

    private static JsonResult Fail(string message) => new(new { success = false, message });

    private static string CardKey(string handle) => "Abdm:Card:" + handle;

    private string? KeepCard(string? userToken)
    {
        if (string.IsNullOrEmpty(userToken)) return null;
        var handle = Guid.NewGuid().ToString("N");
        cache.Set(CardKey(handle), new CardLogin(User.GetUserId(), User.GetCompanyId(), userToken), TimeSpan.FromMinutes(25));
        return handle;
    }

    /// <summary>
    /// After a verified or created ABHA: records it, writes the audit log and answers with the profile and the patients already
    /// saved with this ABHA number, searched like the page's own patient search (this branch, or all branches when Global
    /// Patient Search is on), so the form can load the patient instead of a new one.
    /// </summary>
    private async Task<IActionResult> DoneAsync(AbhaLogin login, string method, string message, bool created)
    {
        var profile = login.Profile;
        await abdm.RecordVerificationAsync(Caller, profile, method);
        await auditLogService.LogAsync(created ? "Create" : "Verify", "ABHA",
            created ? $"ABHA {profile.AbhaNumber} created with ABDM (Aadhaar OTP)" : $"ABHA {profile.AbhaNumber} verified with ABDM ({method})",
            User.GetUserId(), User.GetCurrentBranchId());

        var branchId = User.GetCurrentBranchId();
        var global = await dbContext.HospitalSettings.Where(s => s.BranchId == branchId)
            .Select(s => s.GlobalPatientSearchRequired).FirstOrDefaultAsync();
        var patients = await patientService.SearchByAbhaNumberAsync(profile.AbhaNumber, global ? null : branchId);
        return Json(new
        {
            success = true,
            stage = "done",
            message,
            created,
            cardHandle = KeepCard(login.UserToken),
            profile = new
            {
                profile.AbhaNumber, profile.AbhaAddress, profile.FirstName, profile.MiddleName, profile.LastName, profile.Name,
                gender = profile.Gender switch { "M" => "Male", "F" => "Female", "O" or "T" => "Other", _ => profile.Gender },
                profile.DateOfBirth, profile.YearOfBirth, profile.Mobile, profile.Email, profile.Address, profile.Pincode,
                profile.StateName, profile.DistrictName, profile.Status
            },
            patients = patients.Select(x => new { x.PatientId, x.PatientCode, x.FullName, x.PhoneNumber, x.Gender, x.DateOfBirth })
        });
    }

    /// <summary>Whether the ABHA number typed on the form was verified with ABDM (badge next to the field).</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AbhaStatusJson(string? abhaNumber)
    {
        if (await GuardAsync() is { } off) return off;
        var v = await abdm.GetVerificationAsync(User.GetCompanyId(), abhaNumber ?? "");
        return Json(new { success = true, verified = v is not null, verifiedOn = v?.VerifiedOn, verifiedBy = v?.VerifiedBy, name = v?.Name });
    }

    /// <summary>Step 1 (by ABHA number): OTP to the Aadhaar mobile ("aadhaar") or to the mobile linked to the ABHA ("mobile").</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AbhaRequestOtpJson(string? abhaNumber, string? method)
    {
        if (await GuardAsync() is { } off) return off;
        method = method == "aadhaar" ? "aadhaar" : "mobile";
        try
        {
            var (txnId, message) = await abdm.RequestOtpForAbhaNumberAsync(Caller, abhaNumber ?? "", method);
            var handle = Keep(new Pending
            {
                UserId = User.GetUserId(), CompanyId = User.GetCompanyId(), TxnId = txnId, OtpSent = true,
                Method = method == "aadhaar" ? "AADHAAR_OTP" : "MOBILE_OTP",
                Scope = method == "aadhaar" ? ["abha-login", "aadhaar-verify"] : ["abha-login", "mobile-verify"]
            });
            return Json(new { success = true, handle, message });
        }
        catch (AbdmException ex) { return Fail(ex.Message); }
    }

    /// <summary>Step 1 (by mobile): the ABHA accounts on a mobile number, for the desk to pick one.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AbhaSearchMobileJson(string? mobile)
    {
        if (await GuardAsync() is { } off) return off;
        try
        {
            var (txnId, accounts) = await abdm.SearchByMobileAsync(Caller, mobile ?? "");
            var handle = Keep(new Pending
            {
                UserId = User.GetUserId(), CompanyId = User.GetCompanyId(), TxnId = txnId, Method = "MOBILE_SEARCH",
                Scope = ["abha-login", "mobile-verify"]   // verify scope; search-abha goes only on the OTP request
            });
            return Json(new { success = true, handle, accounts = accounts.Select(a => new { a.Index, a.AbhaNumber, a.Name, a.Gender }) });
        }
        catch (AbdmException ex) { return Fail(ex.Message); }
    }

    /// <summary>Step 2 (by mobile): OTP to that mobile for the chosen account.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AbhaSelectAccountJson(string? handle, int index)
    {
        if (await GuardAsync() is { } off) return off;
        var p = Find(handle);
        if (p is null || p.Method != "MOBILE_SEARCH") return Fail("The search has expired. Search the mobile number again.");
        try
        {
            var (txnId, message) = await abdm.RequestOtpForSearchedAccountAsync(Caller, p.TxnId, index);
            p.TxnId = txnId;
            p.OtpSent = true;
            p.Tries = 0;
            return Json(new { success = true, handle, message });
        }
        catch (AbdmException ex) { return Fail(ex.Message); }
    }

    /// <summary>Last step: the OTP the patient received. On success the verification is recorded and the profile returned to fill the form.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AbhaVerifyOtpJson(string? handle, string? otp)
    {
        if (await GuardAsync() is { } off) return off;
        var p = Find(handle);
        if (p is null || !p.OtpSent || p.Method == "AADHAAR_ENROL") return Fail("The OTP has expired. Send a new OTP.");
        if (++p.Tries > MaxOtpTries)
        {
            cache.Remove(Key(handle!));
            return Fail("Too many wrong OTPs. Send a new OTP.");
        }
        try
        {
            var login = await abdm.VerifyOtpAsync(Caller, p.TxnId, otp ?? "", p.Scope);
            cache.Remove(Key(handle!));
            return await DoneAsync(login, p.Method, "ABHA verified with ABDM.", created: false);
        }
        catch (AbdmException ex)
        {
            return Fail(ex.Message + (p.Tries < MaxOtpTries ? "" : " Send a new OTP."));
        }
    }

    // ── M1 Phase B: create ABHA with the patient's Aadhaar OTP ───────────────────────────────

    /// <summary>Create step 1: the patient agreed to ABDM's consent; OTP to the mobile linked to their Aadhaar.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AbhaEnrolOtpJson(string? aadhaar, string? mobile, bool consent)
    {
        if (await GuardAsync() is { } off) return off;
        if (!consent) return Fail("The patient has to agree to the consent before the OTP is sent.");
        var phone = IAbdmService.MobileDigits(mobile);
        if (phone is null) return Fail("Enter the patient's 10-digit mobile number for the ABHA.");
        try
        {
            var (txnId, message) = await abdm.RequestEnrolOtpAsync(Caller, aadhaar ?? "");
            var handle = Keep(new Pending
            {
                UserId = User.GetUserId(), CompanyId = User.GetCompanyId(), TxnId = txnId, OtpSent = true,
                Method = "AADHAAR_ENROL", Mobile = phone
            });
            return Json(new { success = true, handle, message });
        }
        catch (AbdmException ex) { return Fail(ex.Message); }
    }

    /// <summary>
    /// Create step 2: the Aadhaar OTP. ABDM creates the ABHA (or returns the one this Aadhaar already has). Next: an OTP to the
    /// mobile when it is not the Aadhaar mobile, then the ABHA Address for a new ABHA, otherwise done.
    /// </summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AbhaEnrolVerifyJson(string? handle, string? otp)
    {
        if (await GuardAsync() is { } off) return off;
        var p = Find(handle);
        if (p is null || p.Method != "AADHAAR_ENROL" || !p.OtpSent || p.Login is not null) return Fail("The OTP has expired. Send a new OTP.");
        if (++p.Tries > MaxOtpTries)
        {
            cache.Remove(Key(handle!));
            return Fail("Too many wrong OTPs. Send a new OTP.");
        }
        try
        {
            var e = await abdm.EnrolByAadhaarAsync(Caller, p.TxnId, otp ?? "", p.Mobile);
            p.TxnId = e.TxnId;
            p.Login = e.Login;
            p.IsNew = e.IsNew;
            p.Tries = 0;
            p.OtpSent = false;
            var already = e.IsNew ? "" : "This Aadhaar already has an ABHA: " + e.Login.Profile.AbhaNumber + ". ";
            if (!e.MobileVerified)
            {
                var (txnId, message) = await abdm.RequestEnrolMobileOtpAsync(Caller, p.TxnId, p.Mobile);
                p.TxnId = txnId;
                p.OtpSent = true;
                return Json(new { success = true, stage = "mobile", handle, message = already + "The mobile is not the Aadhaar mobile. " + message });
            }
            return await NextAfterMobileAsync(p, handle!, already);
        }
        catch (AbdmException ex)
        {
            return Fail(ex.Message + (p.Login is not null || p.Tries < MaxOtpTries ? "" : " Send a new OTP."));
        }
    }

    /// <summary>Create step 3 (only when the mobile is not the Aadhaar mobile): the OTP sent to that mobile.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AbhaEnrolMobileJson(string? handle, string? otp)
    {
        if (await GuardAsync() is { } off) return off;
        var p = Find(handle);
        if (p is null || p.Login is null || !p.OtpSent) return Fail("The OTP has expired. Start again.");
        if (++p.Tries > MaxOtpTries) return Fail("Too many wrong OTPs. Skip the mobile, or start again.");
        try
        {
            p.TxnId = await abdm.VerifyEnrolMobileOtpAsync(Caller, p.TxnId, otp ?? "");
            p.OtpSent = false;
            p.Login = p.Login with { Profile = p.Login.Profile with { Mobile = p.Mobile } };
            return await NextAfterMobileAsync(p, handle!, "Mobile verified. ");
        }
        catch (AbdmException ex) { return Fail(ex.Message); }
    }

    /// <summary>Leaves the mobile unverified (the ABHA keeps the Aadhaar mobile) and goes on.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AbhaEnrolSkipMobileJson(string? handle)
    {
        if (await GuardAsync() is { } off) return off;
        var p = Find(handle);
        if (p is null || p.Login is null) return Fail("The ABHA session has expired. Start again.");
        p.OtpSent = false;
        try { return await NextAfterMobileAsync(p, handle!, "Mobile left as on Aadhaar. "); }
        catch (AbdmException ex) { return Fail(ex.Message); }
    }

    /// <summary>A new ABHA without an ABHA Address gets suggestions to choose from; otherwise it is done.</summary>
    private async Task<IActionResult> NextAfterMobileAsync(Pending p, string handle, string said)
    {
        if (p.IsNew && string.IsNullOrEmpty(p.Login!.Profile.AbhaAddress))
        {
            IReadOnlyList<string> suggestions;
            try { suggestions = await abdm.AbhaAddressSuggestionsAsync(Caller, p.TxnId); }
            catch (AbdmException) { suggestions = []; }
            var production = (await abdm.GetSettingsAsync(User.GetCompanyId()))?.Environment == AbdmEnvironments.Production;
            return Json(new
            {
                success = true, stage = "address", handle, suggestions, suffix = production ? "@abdm" : "@sbx",
                abhaNumber = p.Login.Profile.AbhaNumber,
                message = said + "ABHA " + p.Login.Profile.AbhaNumber + " created. Choose the ABHA Address."
            });
        }
        cache.Remove(Key(handle));
        return await DoneAsync(p.Login!, "AADHAAR_ENROL", said + (p.IsNew ? "ABHA created with ABDM." : "ABHA found with ABDM."), created: p.IsNew);
    }

    /// <summary>Create step 4: the ABHA Address the patient chose (name only; ABDM adds @sbx / @abdm). Skipping it is allowed.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AbhaEnrolAddressJson(string? handle, string? address, bool skip)
    {
        if (await GuardAsync() is { } off) return off;
        var p = Find(handle);
        if (p is null || p.Login is null) return Fail("The ABHA session has expired. The ABHA is created: verify it to add the address later.");
        try
        {
            var said = "ABHA created with ABDM.";
            if (!skip)
            {
                var full = await abdm.CreateAbhaAddressAsync(Caller, p.TxnId, address ?? "");
                p.Login = p.Login with { Profile = p.Login.Profile with { AbhaAddress = full } };
                said = "ABHA and ABHA Address created with ABDM.";
            }
            cache.Remove(Key(handle!));
            return await DoneAsync(p.Login, "AADHAAR_ENROL", said, created: true);
        }
        catch (AbdmException ex) { return Fail(ex.Message); }
    }

    /// <summary>The ABHA card of the patient just verified or created (only within ABDM's 30-minute login), to print or save.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AbhaCard(string? cardHandle)
    {
        if (await GuardAsync() is { } off) return off;
        if (string.IsNullOrEmpty(cardHandle) || !cache.TryGetValue(CardKey(cardHandle), out CardLogin? c) || c is null
            || c.UserId != User.GetUserId() || c.CompanyId != User.GetCompanyId())
            return Fail("The ABHA card can be downloaded only just after the OTP. Verify the ABHA again to get it.");
        try
        {
            var (content, type) = await abdm.AbhaCardAsync(Caller, c.UserToken);
            return File(content, type, "ABHA-card" + (type.Contains("pdf") ? ".pdf" : type.Contains("jpeg") ? ".jpg" : ".png"));
        }
        catch (AbdmException ex) { return Fail(ex.Message); }
    }

    // ── M1 Phase B: Scan and Share - the desk's queue (SQLScripts/2606) ──────────────────────

    /// <summary>Profiles patients shared by scanning this branch's QR code, waiting for the desk (token order).</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AbhaShareQueueJson()
    {
        if (await GuardAsync() is { } off) return off;
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return Fail("Select a branch first.");
        var list = await shares.WaitingAsync(branchId.Value);
        return Json(new
        {
            success = true,
            shares = list.Select(x => new
            {
                x.ShareId, x.TokenNumber, x.PatientName, x.AbhaNumber, x.AbhaAddress, x.Gender, x.YearOfBirth,
                mobileLast4 = x.Mobile is { Length: >= 4 } m ? m[^4..] : null,
                receivedOn = x.ReceivedOn.ToString("HH:mm"), x.TokenSentOk
            })
        });
    }

    /// <summary>Takes a share for the form: the profile comes from ABDM through the patient's own app, so it counts as verified.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AbhaShareUseJson(long shareId)
    {
        if (await GuardAsync() is { } off) return off;
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return Fail("Select a branch first.");
        var share = await shares.TakeAsync(shareId, branchId.Value, User.GetUserId());
        if (share is null) return Fail("This token is no longer waiting (used, dismissed or expired).");
        var profile = IAbdmShareService.ToProfile(share);
        if (IAbdmService.FormatAbhaNumber(profile.AbhaNumber) is null)
            return Fail("The shared profile has no ABHA number.");
        return await DoneAsync(new AbhaLogin(profile, null), "SCAN_SHARE",
            $"Token {share.TokenNumber}: profile shared by the patient through ABDM.", created: false);
    }

    /// <summary>Removes a share from the queue (e.g. scanned by mistake).</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> AbhaShareDismissJson(long shareId)
    {
        if (await GuardAsync() is { } off) return off;
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return Fail("Select a branch first.");
        return await shares.DismissAsync(shareId, branchId.Value, User.GetUserId())
            ? Json(new { success = true }) : Fail("This token is no longer waiting.");
    }
}
