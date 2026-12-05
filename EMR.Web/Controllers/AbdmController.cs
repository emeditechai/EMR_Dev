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
/// ABDM M1 Phase A (SQLScripts/2604): the ABHA "Verify" dialog of OPD registration, IPD admission and LAB B2C / B2B booking.
/// Works only while Hospital Settings > OPD > Enable ABHA is on. The ABDM transaction stays on the server (the page holds a
/// random handle tied to the user), so the page cannot swap in another patient's transaction or skip the OTP.
/// </summary>
[Authorize]
[RequiresPermission("OPD.PATIENTREGISTRATION")]
[RequiresPermission("IPD.ADMISSION")]
[RequiresPermission("LAB.LABORDERBOOKING.B2CBOOKING")]
[RequiresPermission("LAB.LABORDERBOOKING.B2BBOOKING")]
public class AbdmController(IAbdmService abdm, IGovernmentIdFeatures governmentIds, IMemoryCache cache, IAuditLogService auditLogService,
    IPatientService patientService, ApplicationDbContext dbContext) : Controller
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
    }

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
                Scope = ["abha-login", "search-abha", "mobile-verify"]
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
        if (p is null || !p.OtpSent) return Fail("The OTP has expired. Send a new OTP.");
        if (++p.Tries > MaxOtpTries)
        {
            cache.Remove(Key(handle!));
            return Fail("Too many wrong OTPs. Send a new OTP.");
        }
        try
        {
            var profile = await abdm.VerifyOtpAsync(Caller, p.TxnId, otp ?? "", p.Scope);
            cache.Remove(Key(handle!));
            await abdm.RecordVerificationAsync(Caller, profile, p.Method);
            await auditLogService.LogAsync("Verify", "ABHA",
                $"ABHA {profile.AbhaNumber} verified with ABDM ({p.Method})", User.GetUserId(), User.GetCurrentBranchId());

            // Patients already saved with this ABHA number, searched like the page's own patient search (this branch, or
            // all branches when Global Patient Search is on), so the form can load the patient instead of a new one.
            var branchId = User.GetCurrentBranchId();
            var global = await dbContext.HospitalSettings.Where(s => s.BranchId == branchId)
                .Select(s => s.GlobalPatientSearchRequired).FirstOrDefaultAsync();
            var patients = await patientService.SearchByAbhaNumberAsync(profile.AbhaNumber, global ? null : branchId);
            return Json(new
            {
                success = true,
                message = "ABHA verified with ABDM.",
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
        catch (AbdmException ex)
        {
            return Fail(ex.Message + (p.Tries < MaxOtpTries ? "" : " Send a new OTP."));
        }
    }
}
