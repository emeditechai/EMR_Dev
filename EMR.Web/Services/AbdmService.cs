using System.Diagnostics;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Dapper;
using EMR.Web.Data;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.IdentityModel.Tokens;

namespace EMR.Web.Services;

/// <summary>ABDM credentials of a company (dbo.AbdmSettings, SQLScripts/2604).</summary>
public class AbdmSettings
{
    public int CompanyId { get; set; }
    public string Environment { get; set; } = AbdmEnvironments.Sandbox;
    public string? ClientId { get; set; }
    public string? ClientSecretEnc { get; set; }
    public DateTime? ModifiedDate { get; set; }
}

public static class AbdmEnvironments
{
    public const string Sandbox = "SANDBOX";
    public const string Production = "PRODUCTION";
}

/// <summary>Who is calling: every ABDM call is logged against the company, branch and user.</summary>
public readonly record struct AbdmCaller(int CompanyId, int? BranchId, int UserId);

/// <summary>One ABHA account found by mobile number (the ABHA number comes back masked).</summary>
public sealed record AbhaAccountChoice(int Index, string? AbhaNumber, string? Name, string? Gender);

/// <summary>The ABHA profile after the patient entered the OTP.</summary>
public sealed record AbhaProfile(
    string AbhaNumber, string? AbhaAddress, string? FirstName, string? MiddleName, string? LastName, string? Name,
    string? Gender, string? DateOfBirth, int? YearOfBirth, string? Mobile, string? Email, string? Address, string? Pincode,
    string? StateName, string? DistrictName, string? Status);

/// <summary>A patient login to ABDM after an OTP: the profile and the patient's ABDM token (kept only in memory, for the ABHA card).</summary>
public sealed record AbhaLogin(AbhaProfile Profile, string? UserToken);

/// <summary>
/// Result of creating an ABHA with an Aadhaar OTP. IsNew is false when the Aadhaar already had an ABHA (ABDM returns it).
/// MobileVerified is false when the mobile given for the ABHA is not the Aadhaar mobile: ABDM then wants an OTP to it.
/// </summary>
public sealed record AbhaEnrolment(string TxnId, AbhaLogin Login, bool IsNew, bool MobileVerified);

/// <summary>An ABDM call that did not work, with a message that can be shown to the desk.</summary>
public sealed class AbdmException(string message) : Exception(message);

/// <summary>
/// ABDM ABHA V3 for M1 Phase A: verify an ABHA number with an OTP to the patient (Aadhaar OTP or the ABHA mobile),
/// or find the ABHA by mobile number first. Aadhaar / mobile / OTP values are encrypted with ABDM's public key before
/// they leave, and are never logged or stored. Server addresses come from "Abdm" in appsettings (defaults below).
/// </summary>
public interface IAbdmService
{
    Task<AbdmSettings?> GetSettingsAsync(int companyId);
    Task SaveSettingsAsync(int companyId, string environment, string clientId, string? newSecret, int userId);

    /// <summary>Gets a session token with the given (or saved) credentials. Nothing is cached when testing typed values.</summary>
    Task<(bool Ok, string Message)> TestAsync(AbdmCaller caller, string environment, string clientId, string? secret);

    /// <summary>Sends an OTP for an ABHA number: method "aadhaar" (to the Aadhaar mobile) or "mobile" (to the ABHA mobile).</summary>
    Task<(string TxnId, string Message)> RequestOtpForAbhaNumberAsync(AbdmCaller caller, string abhaNumber, string method);

    /// <summary>Lists the ABHA accounts registered on a mobile number.</summary>
    Task<(string TxnId, IReadOnlyList<AbhaAccountChoice> Accounts)> SearchByMobileAsync(AbdmCaller caller, string mobile);

    /// <summary>Sends an OTP to the mobile for one account found by <see cref="SearchByMobileAsync"/>.</summary>
    Task<(string TxnId, string Message)> RequestOtpForSearchedAccountAsync(AbdmCaller caller, string txnId, int index);

    /// <summary>Checks the OTP and reads the profile. Scope is what the OTP was requested for.</summary>
    Task<AbhaLogin> VerifyOtpAsync(AbdmCaller caller, string txnId, string otp, string[] scope);

    // ── M1 Phase B: create ABHA with Aadhaar OTP ──

    /// <summary>Sends the Aadhaar OTP to create an ABHA. The Aadhaar number is encrypted for ABDM and never kept.</summary>
    Task<(string TxnId, string Message)> RequestEnrolOtpAsync(AbdmCaller caller, string aadhaar);

    /// <summary>Checks the Aadhaar OTP and creates the ABHA (or returns the one the Aadhaar already has).</summary>
    Task<AbhaEnrolment> EnrolByAadhaarAsync(AbdmCaller caller, string txnId, string otp, string mobile);

    /// <summary>Sends an OTP to the mobile given for the ABHA when it is not the Aadhaar mobile.</summary>
    Task<(string TxnId, string Message)> RequestEnrolMobileOtpAsync(AbdmCaller caller, string txnId, string mobile);

    /// <summary>Checks that mobile OTP; the mobile is then linked to the ABHA.</summary>
    Task<string> VerifyEnrolMobileOtpAsync(AbdmCaller caller, string txnId, string otp);

    /// <summary>ABHA Address suggestions for the new ABHA (without the @sbx / @abdm part).</summary>
    Task<IReadOnlyList<string>> AbhaAddressSuggestionsAsync(AbdmCaller caller, string txnId);

    /// <summary>Creates the patient's ABHA Address and makes it the preferred one; returns it in full (name@sbx).</summary>
    Task<string> CreateAbhaAddressAsync(AbdmCaller caller, string txnId, string address);

    /// <summary>The ABHA card (image or PDF, as ABDM sends it) for a patient logged in with an OTP.</summary>
    Task<(byte[] Content, string ContentType)> AbhaCardAsync(AbdmCaller caller, string userToken);

    // ── M1 Phase B: Scan and Share (gateway side) ──

    /// <summary>The ABDM gateway's signing keys, to check that a call to eCare really came from ABDM. Refresh after a key miss.</summary>
    Task<IReadOnlyList<SecurityKey>> GatewaySigningKeysAsync(AbdmCaller caller, bool refresh);

    /// <summary>Sends the token number for a profile the patient shared (patient-share/v3/on-share). True when ABDM took it.</summary>
    Task<bool> SendShareTokenAsync(AbdmCaller caller, string requestId, string? abhaAddress, string? context, int tokenNumber, int expirySeconds);

    /// <summary>ABDM's "share profile" address a branch's QR code points to (with hip-id and counter-id added).</summary>
    string ShareProfileUrl(string environment);

    /// <summary>Records a verification; the patient shows as verified while its ABHA number matches one.</summary>
    Task RecordVerificationAsync(AbdmCaller caller, AbhaProfile profile, string method);

    /// <summary>Last verification of an ABHA number in the company's current ABDM environment, or null.</summary>
    Task<(DateTime VerifiedOn, string? VerifiedBy, string? Name)?> GetVerificationAsync(int companyId, string abhaNumber);

    /// <summary>"nn-nnnn-nnnn-nnnn" when the text has exactly 14 digits, otherwise null.</summary>
    static string? FormatAbhaNumber(string? value)
    {
        var digits = new string((value ?? "").Where(char.IsDigit).ToArray());
        return digits.Length == 14 ? $"{digits[..2]}-{digits[2..6]}-{digits[6..10]}-{digits[10..]}" : null;
    }

    /// <summary>12 digits, not starting with 0 or 1, with a valid Verhoeff check digit (UIDAI's own check).</summary>
    static bool IsValidAadhaar(string digits)
    {
        if (digits.Length != 12 || digits[0] is '0' or '1' || !digits.All(char.IsDigit)) return false;
        int[,] d =
        {
            {0,1,2,3,4,5,6,7,8,9},{1,2,3,4,0,6,7,8,9,5},{2,3,4,0,1,7,8,9,5,6},{3,4,0,1,2,8,9,5,6,7},{4,0,1,2,3,9,5,6,7,8},
            {5,9,8,7,6,0,4,3,2,1},{6,5,9,8,7,1,0,4,3,2},{7,6,5,9,8,2,1,0,4,3},{8,7,6,5,9,3,2,1,0,4},{9,8,7,6,5,4,3,2,1,0}
        };
        int[,] p =
        {
            {0,1,2,3,4,5,6,7,8,9},{1,5,7,6,2,8,3,0,9,4},{5,8,0,3,7,9,6,1,4,2},{8,9,1,6,0,4,3,5,2,7},
            {9,4,5,3,1,2,6,8,7,0},{4,2,8,6,5,7,3,9,0,1},{2,7,9,3,8,0,6,4,1,5},{7,0,4,6,9,1,3,2,5,8}
        };
        var c = 0;
        for (var i = 0; i < 12; i++) c = d[c, p[i % 8, digits[11 - i] - '0']];
        return c == 0;
    }

    /// <summary>10-digit Indian mobile from what was typed (+91 / 91 / 0 prefixes dropped), or null.</summary>
    static string? MobileDigits(string? value)
    {
        var digits = new string((value ?? "").Where(char.IsDigit).ToArray());
        if (digits.Length == 12 && digits.StartsWith("91")) digits = digits[2..];
        if (digits.Length == 11 && digits.StartsWith('0')) digits = digits[1..];
        return digits.Length == 10 && digits[0] >= '6' ? digits : null;
    }
}

public sealed class AbdmService(
    IDbConnectionFactory db,
    IDataProtectionProvider protection,
    IHttpClientFactory httpClients,
    IMemoryCache cache,
    IConfiguration configuration,
    ILogger<AbdmService> logger) : IAbdmService
{
    public const string HttpClientName = "Abdm";
    private readonly IDataProtector protector = protection.CreateProtector("EMR.AbdmSettings.ClientSecret.v1");

    // Sandbox addresses were checked against the sandbox on 2026-12-05; production ones are ABDM's published live hosts.
    private string GatewayUrl(string env) => configuration[$"Abdm:{Env(env)}:GatewayUrl"]
        ?? (env == AbdmEnvironments.Production ? "https://live.abdm.gov.in/api/hiecm/gateway/v3" : "https://dev.abdm.gov.in/api/hiecm/gateway/v3");
    private string AbhaUrl(string env) => configuration[$"Abdm:{Env(env)}:AbhaUrl"]
        ?? (env == AbdmEnvironments.Production ? "https://abha.abdm.gov.in/abha/api/v3" : "https://abhasbx.abdm.gov.in/abha/api/v3");
    private string HiecmUrl(string env) => configuration[$"Abdm:{Env(env)}:HiecmUrl"]
        ?? (env == AbdmEnvironments.Production ? "https://live.abdm.gov.in/api/hiecm" : "https://dev.abdm.gov.in/api/hiecm");
    private string CertsUrl(string env) => configuration[$"Abdm:{Env(env)}:CertsUrl"] ?? GatewayUrl(env) + "/certs";
    public string ShareProfileUrl(string env) => configuration[$"Abdm:{Env(env)}:ShareProfileUrl"]
        ?? (env == AbdmEnvironments.Production ? "https://phr.abdm.gov.in/share-profile" : "https://phrsbx.abdm.gov.in/share-profile");
    private static string Env(string env) => env == AbdmEnvironments.Production ? "Production" : "Sandbox";
    private static string CmId(string env) => env == AbdmEnvironments.Production ? "abdm" : "sbx";

    // ── settings ─────────────────────────────────────────────────────────────────────────────

    public async Task<AbdmSettings?> GetSettingsAsync(int companyId)
    {
        using var con = db.CreateConnection();
        return await con.QueryFirstOrDefaultAsync<AbdmSettings>(
            "SELECT CompanyId, Environment, ClientId, ClientSecretEnc, ModifiedDate FROM dbo.AbdmSettings WHERE CompanyId = @companyId",
            new { companyId });
    }

    public async Task SaveSettingsAsync(int companyId, string environment, string clientId, string? newSecret, int userId)
    {
        var enc = string.IsNullOrEmpty(newSecret) ? null : protector.Protect(newSecret);
        using var con = db.CreateConnection();
        await con.ExecuteAsync(@"
            MERGE dbo.AbdmSettings AS t
            USING (SELECT @companyId AS CompanyId) AS src ON t.CompanyId = src.CompanyId
            WHEN MATCHED THEN UPDATE SET Environment = @environment, ClientId = @clientId,
                 ClientSecretEnc = COALESCE(@enc, t.ClientSecretEnc), ModifiedBy = @userId, ModifiedDate = GETDATE()
            WHEN NOT MATCHED THEN INSERT (CompanyId, Environment, ClientId, ClientSecretEnc, ModifiedBy)
                 VALUES (@companyId, @environment, @clientId, @enc, @userId);",
            new { companyId, environment, clientId, enc, userId });
        cache.Remove(TokenKey(companyId));
    }

    private async Task<(AbdmSettings Settings, string Secret)> RequireSettingsAsync(int companyId)
    {
        var s = await GetSettingsAsync(companyId);
        if (s is null || string.IsNullOrWhiteSpace(s.ClientId) || string.IsNullOrEmpty(s.ClientSecretEnc))
            throw new AbdmException("ABDM is not set up. Save the ABDM client ID and secret in Hospital Settings > OPD.");
        try { return (s, protector.Unprotect(s.ClientSecretEnc)); }
        catch (CryptographicException) { throw new AbdmException("The saved ABDM secret cannot be read on this server. Save it again in Hospital Settings > OPD."); }
    }

    // ── session token and public key ─────────────────────────────────────────────────────────

    private static string TokenKey(int companyId) => "Abdm:Token:" + companyId;

    public async Task<(bool Ok, string Message)> TestAsync(AbdmCaller caller, string environment, string clientId, string? secret)
    {
        try
        {
            if (string.IsNullOrEmpty(secret)) secret = (await RequireSettingsAsync(caller.CompanyId)).Secret;
            var (token, _) = await NewSessionAsync(caller, environment, clientId, secret);
            using var rsa = await PublicKeyAsync(caller, environment, token);
            return (true, $"Connected to ABDM {(environment == AbdmEnvironments.Production ? "production" : "sandbox")}. The ABHA service answered.");
        }
        catch (AbdmException ex) { return (false, ex.Message); }
    }

    private async Task<string> TokenAsync(AbdmCaller caller, AbdmSettings s, string secret)
    {
        if (cache.TryGetValue(TokenKey(caller.CompanyId), out string? token) && token is not null) return token;
        (token, var expiresIn) = await NewSessionAsync(caller, s.Environment, s.ClientId!, secret);
        cache.Set(TokenKey(caller.CompanyId), token, TimeSpan.FromSeconds(Math.Max(60, expiresIn - 120)));
        return token;
    }

    private async Task<(string Token, int ExpiresIn)> NewSessionAsync(AbdmCaller caller, string env, string clientId, string secret)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, GatewayUrl(env) + "/sessions");
        request.Headers.Add("X-CM-ID", CmId(env));
        request.Content = Json(new { clientId, clientSecret = secret, grantType = "client_credentials" });
        var json = await SendAsync(caller with { UserId = 0 }, env, "sessions", request);
        var token = Str(json, "accessToken");
        if (string.IsNullOrEmpty(token)) throw new AbdmException("ABDM did not return a session token. Check the client ID and secret.");
        return (token, Int(json, "expiresIn") ?? 1200);
    }

    private async Task<RSA> PublicKeyAsync(AbdmCaller caller, string env, string token)
    {
        var key = "Abdm:PublicKey:" + env;
        if (!cache.TryGetValue(key, out string? pem) || pem is null)
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, AbhaUrl(env) + "/profile/public/certificate");
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            var json = await SendAsync(caller, env, "profile/public/certificate", request);
            pem = Str(json, "publicKey") ?? throw new AbdmException("ABDM did not return its public key.");
            cache.Set(key, pem, TimeSpan.FromHours(12));
        }
        var rsa = RSA.Create();
        rsa.ImportSubjectPublicKeyInfo(Convert.FromBase64String(pem), out _);
        return rsa;
    }

    /// <summary>RSA/ECB/OAEPWithSHA-1AndMGF1Padding, as ABDM expects for Aadhaar, mobile, OTP and login IDs.</summary>
    private static string Encrypt(RSA rsa, string value) =>
        Convert.ToBase64String(rsa.Encrypt(Encoding.UTF8.GetBytes(value), RSAEncryptionPadding.OaepSHA1));

    private async Task<(AbdmSettings S, string Token, RSA Rsa)> ReadyAsync(AbdmCaller caller)
    {
        var (s, secret) = await RequireSettingsAsync(caller.CompanyId);
        var token = await TokenAsync(caller, s, secret);
        return (s, token, await PublicKeyAsync(caller, s.Environment, token));
    }

    // ── ABHA verification ────────────────────────────────────────────────────────────────────

    public async Task<(string TxnId, string Message)> RequestOtpForAbhaNumberAsync(AbdmCaller caller, string abhaNumber, string method)
    {
        var formatted = IAbdmService.FormatAbhaNumber(abhaNumber) ?? throw new AbdmException("ABHA Number must have 14 digits.");
        var aadhaar = method == "aadhaar";
        var (s, token, rsa) = await ReadyAsync(caller);
        using var _ = rsa;
        var json = await PostAsync(caller, s.Environment, token, "profile/login/request/otp", new
        {
            scope = aadhaar ? new[] { "abha-login", "aadhaar-verify" } : new[] { "abha-login", "mobile-verify" },
            loginHint = "abha-number",
            loginId = Encrypt(rsa, formatted),
            otpSystem = aadhaar ? "aadhaar" : "abdm"
        });
        return (Str(json, "txnId") ?? throw new AbdmException("ABDM did not start the OTP request."),
                Str(json, "message") ?? "OTP sent.");
    }

    public async Task<(string TxnId, IReadOnlyList<AbhaAccountChoice> Accounts)> SearchByMobileAsync(AbdmCaller caller, string mobile)
    {
        var digits = IAbdmService.MobileDigits(mobile) ?? throw new AbdmException("Enter the 10-digit mobile number.");
        var (s, token, rsa) = await ReadyAsync(caller);
        using var _ = rsa;
        var json = await PostAsync(caller, s.Environment, token, "profile/account/abha/search",
            new { scope = new[] { "search-abha" }, mobile = Encrypt(rsa, digits) });

        // The answer is a list of { txnId, ABHA: [ { index, ABHANumber, name, gender } ] }.
        var first = json.ValueKind == JsonValueKind.Array ? json.EnumerateArray().FirstOrDefault() : json;
        var txnId = Str(first, "txnId") ?? throw new AbdmException("No ABHA is registered on this mobile number.");
        var accounts = new List<AbhaAccountChoice>();
        if (Prop(first, "ABHA") is { ValueKind: JsonValueKind.Array } list)
            foreach (var a in list.EnumerateArray())
                accounts.Add(new AbhaAccountChoice(Int(a, "index") ?? accounts.Count + 1, Str(a, "ABHANumber"), Str(a, "name"), Str(a, "gender")));
        if (accounts.Count == 0) throw new AbdmException("No ABHA is registered on this mobile number.");
        return (txnId, accounts);
    }

    public async Task<(string TxnId, string Message)> RequestOtpForSearchedAccountAsync(AbdmCaller caller, string txnId, int index)
    {
        var (s, token, rsa) = await ReadyAsync(caller);
        using var _ = rsa;
        var json = await PostAsync(caller, s.Environment, token, "profile/login/request/otp", new
        {
            scope = new[] { "abha-login", "search-abha", "mobile-verify" },
            loginHint = "index",
            loginId = Encrypt(rsa, index.ToString()),
            otpSystem = "abdm",
            txnId
        });
        return (Str(json, "txnId") ?? txnId, Str(json, "message") ?? "OTP sent.");
    }

    public async Task<AbhaLogin> VerifyOtpAsync(AbdmCaller caller, string txnId, string otp, string[] scope)
    {
        var code = OtpDigits(otp);
        var (s, token, rsa) = await ReadyAsync(caller);
        using var _ = rsa;
        var json = await PostAsync(caller, s.Environment, token, "profile/login/verify", new
        {
            scope,
            authData = new { authMethods = new[] { "otp" }, otp = new { txnId, otpValue = Encrypt(rsa, code) } }
        });
        if (!string.Equals(Str(json, "authResult"), "success", StringComparison.OrdinalIgnoreCase))
            throw new AbdmException(Str(json, "message") ?? "The OTP did not match.");
        var userToken = Str(json, "token") ?? throw new AbdmException("ABDM did not return the patient's login.");

        using var request = new HttpRequestMessage(HttpMethod.Get, AbhaUrl(s.Environment) + "/profile/account");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        request.Headers.TryAddWithoutValidation("X-token", "Bearer " + userToken);
        var p = await SendAsync(caller, s.Environment, "profile/account", request);
        return new AbhaLogin(ReadProfile(p), userToken);
    }

    private static string OtpDigits(string? otp)
    {
        var code = Regex.Replace(otp ?? "", "\\D", "");
        return code.Length is >= 4 and <= 8 ? code : throw new AbdmException("Enter the OTP the patient received.");
    }

    /// <summary>The profile as /profile/account or the ABHAProfile of an enrolment returns it (names and date formats differ).</summary>
    private static AbhaProfile ReadProfile(JsonElement p)
    {
        var number = IAbdmService.FormatAbhaNumber(Str(p, "ABHANumber") ?? Str(p, "healthIdNumber"))
                     ?? throw new AbdmException("ABDM did not return an ABHA number.");
        var day = Int(p, "dayOfBirth"); var month = Int(p, "monthOfBirth"); var year = Int(p, "yearOfBirth");
        string? dob = null;
        if (day is > 0 && month is > 0 && year is > 0)
        {
            try { dob = new DateTime(year.Value, month.Value, day.Value).ToString("yyyy-MM-dd"); } catch (ArgumentOutOfRangeException) { }
        }
        if (dob is null && (Str(p, "dateOfBirth") ?? Str(p, "dob")) is { } raw
            && DateTime.TryParseExact(raw, new[] { "dd-MM-yyyy", "yyyy-MM-dd", "dd/MM/yyyy", "d-M-yyyy" }, null,
                System.Globalization.DateTimeStyles.None, out var d))
        {
            dob = d.ToString("yyyy-MM-dd");
            year ??= d.Year;
        }
        var address = Str(p, "preferredAbhaAddress")
                      ?? (Prop(p, "phrAddress") is { ValueKind: JsonValueKind.Array } phr ? phr.EnumerateArray().Select(x => x.GetString()).FirstOrDefault(x => !string.IsNullOrEmpty(x)) : null);
        var first = Str(p, "firstName"); var middle = Str(p, "middleName"); var last = Str(p, "lastName");
        var name = Str(p, "name") ?? string.Join(' ', new[] { first, middle, last }.Where(x => !string.IsNullOrEmpty(x)));
        return new AbhaProfile(number, address, first, middle, last, string.IsNullOrEmpty(name) ? null : name,
            Str(p, "gender"), dob, year, Str(p, "mobile"), Str(p, "email"), Str(p, "address"), Str(p, "pincode") ?? Str(p, "pinCode"),
            Str(p, "stateName"), Str(p, "districtName"), Str(p, "abhaStatus"));
    }

    // ── M1 Phase B: create ABHA with Aadhaar OTP ─────────────────────────────────────────────

    public async Task<(string TxnId, string Message)> RequestEnrolOtpAsync(AbdmCaller caller, string aadhaar)
    {
        var digits = Regex.Replace(aadhaar ?? "", "\\D", "");
        if (!IAbdmService.IsValidAadhaar(digits)) throw new AbdmException("This is not a valid Aadhaar number. Check the 12 digits.");
        var (s, token, rsa) = await ReadyAsync(caller);
        using var _ = rsa;
        var json = await PostAsync(caller, s.Environment, token, "enrollment/request/otp", new
        {
            txnId = "",
            scope = new[] { "abha-enrol" },
            loginHint = "aadhaar",
            loginId = Encrypt(rsa, digits),
            otpSystem = "aadhaar"
        });
        return (Str(json, "txnId") ?? throw new AbdmException("ABDM did not start the Aadhaar OTP."),
                Str(json, "message") ?? "OTP sent to the Aadhaar mobile.");
    }

    public async Task<AbhaEnrolment> EnrolByAadhaarAsync(AbdmCaller caller, string txnId, string otp, string mobile)
    {
        var code = OtpDigits(otp);
        var phone = IAbdmService.MobileDigits(mobile) ?? throw new AbdmException("Enter the patient's 10-digit mobile number for the ABHA.");
        var (s, token, rsa) = await ReadyAsync(caller);
        using var _ = rsa;
        // The mobile goes as plain digits here (ABDM's format for this call); only the OTP is encrypted.
        var json = await PostAsync(caller, s.Environment, token, "enrollment/enrol/byAadhaar", new
        {
            authData = new { authMethods = new[] { "otp" }, otp = new { txnId, otpValue = Encrypt(rsa, code), mobile = phone } },
            consent = new { code = "abha-enrollment", version = "1.4" }
        });
        var profileJson = Prop(json, "ABHAProfile") is { ValueKind: JsonValueKind.Object } pj ? pj
            : throw new AbdmException(Str(json, "message") ?? "ABDM did not create the ABHA.");
        var profile = ReadProfile(profileJson);
        var userToken = Prop(json, "tokens") is { ValueKind: JsonValueKind.Object } t ? Str(t, "token") : null;
        var isNew = Prop(json, "isNew") is { ValueKind: JsonValueKind.True or JsonValueKind.False } n ? n.GetBoolean() : true;
        // ABDM puts the mobile on the profile only when it is the Aadhaar mobile; otherwise it has to be verified by OTP.
        var verified = IAbdmService.MobileDigits(profile.Mobile) == phone;
        return new AbhaEnrolment(Str(json, "txnId") ?? txnId, new AbhaLogin(profile, userToken), isNew, verified);
    }

    public async Task<(string TxnId, string Message)> RequestEnrolMobileOtpAsync(AbdmCaller caller, string txnId, string mobile)
    {
        var phone = IAbdmService.MobileDigits(mobile) ?? throw new AbdmException("Enter the 10-digit mobile number.");
        var (s, token, rsa) = await ReadyAsync(caller);
        using var _ = rsa;
        var json = await PostAsync(caller, s.Environment, token, "enrollment/request/otp", new
        {
            txnId,
            scope = new[] { "abha-enrol", "mobile-verify" },
            loginHint = "mobile",
            loginId = Encrypt(rsa, phone),
            otpSystem = "abdm"
        });
        return (Str(json, "txnId") ?? txnId, Str(json, "message") ?? "OTP sent to the mobile.");
    }

    public async Task<string> VerifyEnrolMobileOtpAsync(AbdmCaller caller, string txnId, string otp)
    {
        var code = OtpDigits(otp);
        var (s, token, rsa) = await ReadyAsync(caller);
        using var _ = rsa;
        var json = await PostAsync(caller, s.Environment, token, "enrollment/auth/byAbdm", new
        {
            scope = new[] { "abha-enrol", "mobile-verify" },
            authData = new { authMethods = new[] { "otp" }, otp = new { txnId, otpValue = Encrypt(rsa, code) } }
        });
        if (!string.Equals(Str(json, "authResult"), "success", StringComparison.OrdinalIgnoreCase))
            throw new AbdmException(Str(json, "message") ?? "The OTP did not match.");
        return Str(json, "txnId") ?? txnId;
    }

    public async Task<IReadOnlyList<string>> AbhaAddressSuggestionsAsync(AbdmCaller caller, string txnId)
    {
        var (s, token, rsa) = await ReadyAsync(caller);
        rsa.Dispose();
        using var request = new HttpRequestMessage(HttpMethod.Get, AbhaUrl(s.Environment) + "/enrollment/enrol/suggestion");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        request.Headers.TryAddWithoutValidation("Transaction_Id", txnId);
        var json = await SendAsync(caller, s.Environment, "enrollment/enrol/suggestion", request);
        return Prop(json, "abhaAddressList") is { ValueKind: JsonValueKind.Array } list
            ? list.EnumerateArray().Select(x => x.GetString()).Where(x => !string.IsNullOrWhiteSpace(x)).Select(x => x!).Distinct().ToList()
            : [];
    }

    public async Task<string> CreateAbhaAddressAsync(AbdmCaller caller, string txnId, string address)
    {
        var name = (address ?? "").Trim();
        var at = name.IndexOf('@');
        if (at >= 0) name = name[..at];
        // ABDM's rule: 8 to 18 letters or digits, with at most one dot and one underscore, not at the start or end.
        if (!Regex.IsMatch(name, "^[A-Za-z0-9](?!.*\\..*\\.)(?!.*_.*_)[A-Za-z0-9._]{6,16}[A-Za-z0-9]$"))
            throw new AbdmException("ABHA Address: 8 to 18 letters or digits; one dot and one underscore are allowed, not at the start or end.");
        var (s, token, rsa) = await ReadyAsync(caller);
        rsa.Dispose();
        var json = await PostAsync(caller, s.Environment, token, "enrollment/enrol/abha-address",
            new { txnId, abhaAddress = name, preferred = 1 });
        return Str(json, "preferredAbhaAddress") ?? name + "@" + CmId(s.Environment);
    }

    public async Task<(byte[] Content, string ContentType)> AbhaCardAsync(AbdmCaller caller, string userToken)
    {
        var (s, token, rsa) = await ReadyAsync(caller);
        rsa.Dispose();
        using var request = new HttpRequestMessage(HttpMethod.Get, AbhaUrl(s.Environment) + "/profile/account/abha-card");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        request.Headers.TryAddWithoutValidation("X-token", "Bearer " + userToken);
        var (bytes, type) = await SendRawAsync(caller, s.Environment, "profile/account/abha-card", request);
        if (bytes.Length == 0) throw new AbdmException("ABDM did not send the ABHA card.");
        return (bytes, type ?? "image/png");
    }

    // ── M1 Phase B: Scan and Share (gateway side) ────────────────────────────────────────────

    public async Task<IReadOnlyList<SecurityKey>> GatewaySigningKeysAsync(AbdmCaller caller, bool refresh)
    {
        var (s, secret) = await RequireSettingsAsync(caller.CompanyId);
        var key = "Abdm:GatewayKeys:" + s.Environment;
        if (!refresh && cache.TryGetValue(key, out IReadOnlyList<SecurityKey>? keys) && keys is { Count: > 0 }) return keys;
        var token = await TokenAsync(caller, s, secret);
        using var request = new HttpRequestMessage(HttpMethod.Get, CertsUrl(s.Environment));
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        request.Headers.Add("X-CM-ID", CmId(s.Environment));
        var (bytes, _) = await SendRawAsync(caller with { UserId = 0 }, s.Environment, "gateway/certs", request);
        keys = new JsonWebKeySet(Encoding.UTF8.GetString(bytes)).GetSigningKeys().ToList();
        if (keys.Count == 0) throw new AbdmException("ABDM did not return its signing keys.");
        cache.Set(key, keys, TimeSpan.FromHours(6));
        return keys;
    }

    public async Task<bool> SendShareTokenAsync(AbdmCaller caller, string requestId, string? abhaAddress, string? context, int tokenNumber, int expirySeconds)
    {
        try
        {
            var (s, secret) = await RequireSettingsAsync(caller.CompanyId);
            var token = await TokenAsync(caller, s, secret);
            using var request = new HttpRequestMessage(HttpMethod.Post, HiecmUrl(s.Environment) + "/patient-share/v3/on-share")
            {
                Content = Json(new
                {
                    acknowledgement = new
                    {
                        abhaAddress,
                        status = "SUCCESS",
                        profile = new { context, tokenNumber = tokenNumber.ToString(), expiry = expirySeconds.ToString() }
                    },
                    response = new { requestId }
                })
            };
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            request.Headers.Add("X-CM-ID", CmId(s.Environment));
            await SendRawAsync(caller, s.Environment, "patient-share/v3/on-share", request);
            return true;
        }
        catch (AbdmException) { return false; }   // logged in AbdmApiLog; the desk still sees the share
    }

    public async Task RecordVerificationAsync(AbdmCaller caller, AbhaProfile profile, string method)
    {
        var s = await GetSettingsAsync(caller.CompanyId);
        var mobile = Regex.Replace(profile.Mobile ?? "", "\\D", "");
        using var con = db.CreateConnection();
        await con.ExecuteAsync(@"
            INSERT dbo.AbdmAbhaVerification (CompanyId, BranchId, Environment, AbhaNumber, AbhaAddress, PatientName, Gender, DateOfBirth, MobileLast4, Method, VerifiedBy)
            VALUES (@CompanyId, @BranchId, @env, @AbhaNumber, @AbhaAddress, @name, @Gender, @dob, @last4, @method, @UserId);",
            new
            {
                caller.CompanyId, caller.BranchId, caller.UserId, env = s?.Environment ?? AbdmEnvironments.Sandbox,
                profile.AbhaNumber, AbhaAddress = Cut(profile.AbhaAddress, 100), name = Cut(profile.Name, 200), Gender = Cut(profile.Gender, 10),
                dob = profile.DateOfBirth ?? profile.YearOfBirth?.ToString(), last4 = mobile.Length >= 4 ? mobile[^4..] : null, method
            });
    }

    public async Task<(DateTime VerifiedOn, string? VerifiedBy, string? Name)?> GetVerificationAsync(int companyId, string abhaNumber)
    {
        var formatted = IAbdmService.FormatAbhaNumber(abhaNumber);
        if (formatted is null) return null;
        using var con = db.CreateConnection();
        var row = await con.QueryFirstOrDefaultAsync<VerificationRow>(@"
            SELECT TOP 1 v.VerifiedOn, COALESCE(u.FullName, u.Username) AS VerifiedBy, v.PatientName AS Name
              FROM dbo.AbdmAbhaVerification v
              JOIN dbo.AbdmSettings s ON s.CompanyId = v.CompanyId AND s.Environment = v.Environment
              LEFT JOIN dbo.Users u ON u.Id = v.VerifiedBy
             WHERE v.CompanyId = @companyId AND v.AbhaNumber = @formatted
             ORDER BY v.VerifiedOn DESC",
            new { companyId, formatted });
        return row is null ? null : (row.VerifiedOn, row.VerifiedBy, row.Name);
    }

    private sealed class VerificationRow
    {
        public DateTime VerifiedOn { get; set; }
        public string? VerifiedBy { get; set; }
        public string? Name { get; set; }
    }

    // ── HTTP ─────────────────────────────────────────────────────────────────────────────────

    private async Task<JsonElement> PostAsync(AbdmCaller caller, string env, string token, string api, object body)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, AbhaUrl(env) + "/" + api) { Content = Json(body) };
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        return await SendAsync(caller, env, api, request);
    }

    private static StringContent Json(object body) => new(JsonSerializer.Serialize(body), Encoding.UTF8, "application/json");

    /// <summary>Sends and reads the answer as JSON (see <see cref="SendRawAsync"/>).</summary>
    private async Task<JsonElement> SendAsync(AbdmCaller caller, string env, string api, HttpRequestMessage request)
    {
        var (bytes, _) = await SendRawAsync(caller, env, api, request);
        return Parse(bytes);
    }

    private static JsonElement Parse(byte[] bytes)
    {
        if (bytes.Length == 0) return default;
        try { return JsonDocument.Parse(bytes).RootElement.Clone(); } catch (JsonException) { return default; }
    }

    /// <summary>Sends with REQUEST-ID / TIMESTAMP, logs the call (without the body) and turns ABDM errors into <see cref="AbdmException"/>.</summary>
    private async Task<(byte[] Bytes, string? ContentType)> SendRawAsync(AbdmCaller caller, string env, string api, HttpRequestMessage request)
    {
        var requestId = Guid.NewGuid().ToString();
        request.Headers.Add("REQUEST-ID", requestId);
        request.Headers.Add("TIMESTAMP", DateTime.UtcNow.ToString("yyyy-MM-ddTHH:mm:ss.fffZ"));
        var watch = Stopwatch.StartNew();
        int? status = null;
        string? error = null, note = null;
        try
        {
            using var response = await httpClients.CreateClient(HttpClientName).SendAsync(request);
            status = (int)response.StatusCode;
            var bytes = await response.Content.ReadAsByteArrayAsync();
            var type = response.Content.Headers.ContentType?.MediaType;
            var json = type is null || type.Contains("json") ? Parse(bytes) : default;
            if (!response.IsSuccessStatusCode)
            {
                error = ErrorText(json, status.Value);
                throw new AbdmException(error);
            }
            // ABDM's own short answer (e.g. "OTP sent to mobile number ending with ******1234"), kept for the desk to check
            // where an OTP went. Any longer run of digits (an Aadhaar or mobile number) is masked to its last 4.
            if (json.ValueKind == JsonValueKind.Object && Str(json, "message") is { Length: > 0 } said)
                note = Regex.Replace(said, "\\d{5,}", m => new string('*', m.Length - 4) + m.Value[^4..]);
            return (bytes, type);
        }
        catch (TaskCanceledException) { error = "ABDM did not answer in time. Try again."; throw new AbdmException(error); }
        catch (HttpRequestException ex) { error = "ABDM could not be reached: " + ex.Message; throw new AbdmException(error); }
        finally
        {
            await LogAsync(caller, env, api, requestId, status, error is null, error ?? note, (int)watch.ElapsedMilliseconds);
        }
    }

    /// <summary>ABDM answers either { error: { code, message } }, { code, message } or { field: "problem", timestamp }.</summary>
    private static string ErrorText(JsonElement json, int status)
    {
        if (json.ValueKind == JsonValueKind.Object)
        {
            if (Prop(json, "error") is { ValueKind: JsonValueKind.Object } e && Str(e, "message") is { Length: > 0 } m1)
                return Str(e, "code") == "ABDM-1114" ? "ABDM has no ABHA for these details. Check the number with the patient." : Clean(m1);
            if (Str(json, "message") is { Length: > 0 } m2) return Clean(m2);
            var fields = json.EnumerateObject()
                .Where(p => p.Name != "timestamp" && p.Value.ValueKind == JsonValueKind.String)
                .Select(p => p.Value.GetString()).ToList();
            if (fields.Count > 0) return Clean(string.Join("; ", fields));
        }
        return status switch
        {
            401 => "ABDM refused the credentials (401). Check the client ID and secret.",
            403 => "ABDM refused the request (403).",
            429 => "Too many requests to ABDM. Wait a minute and try again.",
            >= 500 => $"ABDM is not working right now ({status}). Try again later.",
            _ => $"ABDM returned an error ({status})."
        };
    }

    private static string Clean(string message) =>
        Regex.Replace(Regex.Replace(message, "^ABDM-\\d+:\\s*", ""), "\\d{5,}", m => new string('*', m.Length - 4) + m.Value[^4..]).Trim();

    private async Task LogAsync(AbdmCaller caller, string env, string api, string requestId, int? status, bool ok, string? message, int ms)
    {
        try
        {
            using var con = db.CreateConnection();
            await con.ExecuteAsync(@"
                INSERT dbo.AbdmApiLog (CompanyId, BranchId, UserId, Environment, Api, RequestId, HttpStatus, Success, Message, DurationMs)
                VALUES (@CompanyId, @BranchId, @userId, @env, @api, @requestId, @status, @ok, @error, @ms);",
                new { caller.CompanyId, caller.BranchId, userId = caller.UserId > 0 ? caller.UserId : (int?)null, env, api, requestId,
                      status, ok, error = Cut(message, 500), ms });
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Could not write the ABDM call log for {Api}", api);
        }
    }

    // ── JSON helpers (ABDM is not consistent about the case of names) ─────────────────────────

    private static JsonElement? Prop(JsonElement e, string name)
    {
        if (e.ValueKind != JsonValueKind.Object) return null;
        foreach (var p in e.EnumerateObject())
            if (string.Equals(p.Name, name, StringComparison.OrdinalIgnoreCase)) return p.Value;
        return null;
    }

    private static string? Str(JsonElement e, string name) => Prop(e, name) is { } v
        ? v.ValueKind switch { JsonValueKind.String => v.GetString() is { Length: > 0 } s ? s.Trim() : null, JsonValueKind.Number => v.GetRawText(), _ => null }
        : null;

    private static int? Int(JsonElement e, string name) => int.TryParse(Str(e, name), out var i) ? i : null;

    private static string? Cut(string? s, int max) => s is null ? null : s.Length <= max ? s : s[..max];
}
