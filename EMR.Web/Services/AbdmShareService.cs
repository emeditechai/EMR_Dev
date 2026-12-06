using System.Text.Json;
using Dapper;
using EMR.Web.Data;

namespace EMR.Web.Services;

/// <summary>One profile a patient shared by scanning a branch's QR code (dbo.AbdmPatientShare, SQLScripts/2606).</summary>
public sealed class AbdmShare
{
    public long ShareId { get; set; }
    public int CompanyId { get; set; }
    public int BranchId { get; set; }
    public string Environment { get; set; } = "";
    public string? CounterId { get; set; }
    public int TokenNumber { get; set; }
    public string? AbhaNumber { get; set; }
    public string? AbhaAddress { get; set; }
    public string? PatientName { get; set; }
    public string? Gender { get; set; }
    public string? DateOfBirth { get; set; }
    public int? YearOfBirth { get; set; }
    public string? Mobile { get; set; }
    public string? Address { get; set; }
    public string? District { get; set; }
    public string? State { get; set; }
    public string? Pincode { get; set; }
    public string Status { get; set; } = "";
    public DateTime ReceivedOn { get; set; }
    public DateTime ExpiresOn { get; set; }
    public bool? TokenSentOk { get; set; }
}

/// <summary>The branch a QR code belongs to, found from what ABDM sent.</summary>
public sealed record AbdmShareTarget(int BranchId, int CompanyId, string BranchCode, bool AbhaOn);

public interface IAbdmShareService
{
    /// <summary>
    /// The branch whose QR code was scanned: the branch with this HFR ID, or - when branches share one HFR ID - the one whose
    /// code is the counter on the QR. Null when no branch matches.
    /// </summary>
    Task<AbdmShareTarget?> FindBranchAsync(string hipId, string? counterId);

    /// <summary>Queues the profile and gives a token (the same token again when the same ABHA shares within 30 minutes).</summary>
    Task<AbdmShare> ReceiveAsync(AbdmShareTarget target, string environment, string hipId, string? counterId, string? requestId, JsonElement patient);

    Task MarkTokenSentAsync(long shareId, bool ok);

    /// <summary>Shares waiting at a branch (not used, not expired), oldest token first.</summary>
    Task<IReadOnlyList<AbdmShare>> WaitingAsync(int branchId);

    /// <summary>Takes a waiting share of this branch for a form; null when it is gone (used, dismissed, expired or another branch).</summary>
    Task<AbdmShare?> TakeAsync(long shareId, int branchId, int userId);

    Task<bool> DismissAsync(long shareId, int branchId, int userId);

    /// <summary>The profile as the ABHA dialog fills the form with it.</summary>
    static AbhaProfile ToProfile(AbdmShare s)
    {
        var parts = (s.PatientName ?? "").Split(' ', StringSplitOptions.RemoveEmptyEntries);
        return new AbhaProfile(IAbdmService.FormatAbhaNumber(s.AbhaNumber) ?? s.AbhaNumber ?? "", s.AbhaAddress,
            parts.FirstOrDefault(), parts.Length > 2 ? string.Join(' ', parts[1..^1]) : null, parts.Length > 1 ? parts[^1] : null,
            s.PatientName, s.Gender, s.DateOfBirth, s.YearOfBirth, s.Mobile, null,
            string.Join(", ", new[] { s.Address, s.District, s.State }.Where(x => !string.IsNullOrWhiteSpace(x))),
            s.Pincode, s.State, s.District, null);
    }
}

public sealed class AbdmShareService(IDbConnectionFactory db) : IAbdmShareService
{
    public const int ExpirySeconds = 30 * 60;

    public async Task<AbdmShareTarget?> FindBranchAsync(string hipId, string? counterId)
    {
        using var con = db.CreateConnection();
        var rows = (await con.QueryAsync<AbdmShareTarget>(@"
            SELECT b.BranchID AS BranchId, b.CompanyId, b.BranchCode,
                   CAST(ISNULL((SELECT TOP 1 hs.EnableAbha FROM dbo.HospitalSettings hs WHERE hs.BranchId = b.BranchID), 0) AS BIT) AS AbhaOn
              FROM dbo.Branchmaster b
             WHERE b.IsActive = 1 AND UPPER(LTRIM(RTRIM(b.HfrId))) = UPPER(LTRIM(RTRIM(@hipId)))",
            new { hipId })).ToList();
        if (rows.Count <= 1) return rows.FirstOrDefault();
        // several branches under one HFR ID: the counter on the QR code is the branch code
        return rows.FirstOrDefault(r => string.Equals(r.BranchCode, counterId?.Trim(), StringComparison.OrdinalIgnoreCase));
    }

    public async Task<AbdmShare> ReceiveAsync(AbdmShareTarget target, string environment, string hipId, string? counterId, string? requestId, JsonElement patient)
    {
        var p = Read(patient);
        using var con = db.CreateConnection();
        // Token per branch per day; the same ABHA sharing again before its token lapses keeps that token.
        return await con.QuerySingleAsync<AbdmShare>(@"
            SET XACT_ABORT ON;
            BEGIN TRAN;
            DECLARE @today DATE = CAST(GETDATE() AS DATE), @id BIGINT;
            SELECT TOP 1 @id = ShareId FROM dbo.AbdmPatientShare WITH (UPDLOCK, HOLDLOCK)
             WHERE BranchId = @BranchId AND TokenDate = @today AND Status = N'WAITING' AND ExpiresOn > GETDATE()
               AND ((@AbhaNumber IS NOT NULL AND AbhaNumber = @AbhaNumber) OR (@AbhaNumber IS NULL AND AbhaAddress = @AbhaAddress))
             ORDER BY ShareId DESC;
            IF @id IS NOT NULL
                UPDATE dbo.AbdmPatientShare
                   SET RequestId = @RequestId, PatientName = @PatientName, Gender = @Gender, DateOfBirth = @DateOfBirth,
                       YearOfBirth = @YearOfBirth, Mobile = @Mobile, Address = @Address, District = @District, State = @State,
                       Pincode = @Pincode, ExpiresOn = DATEADD(SECOND, @Expiry, GETDATE()), TokenSentOk = NULL
                 WHERE ShareId = @id;
            ELSE
            BEGIN
                DECLARE @token INT = ISNULL((SELECT MAX(TokenNumber) FROM dbo.AbdmPatientShare WITH (UPDLOCK, HOLDLOCK)
                                             WHERE BranchId = @BranchId AND TokenDate = @today), 0) + 1;
                INSERT dbo.AbdmPatientShare (CompanyId, BranchId, Environment, HipId, CounterId, RequestId, TokenNumber, TokenDate,
                       AbhaNumber, AbhaAddress, PatientName, Gender, DateOfBirth, YearOfBirth, Mobile, Address, District, State, Pincode, ExpiresOn)
                VALUES (@CompanyId, @BranchId, @Environment, @HipId, @CounterId, @RequestId, @token, @today,
                       @AbhaNumber, @AbhaAddress, @PatientName, @Gender, @DateOfBirth, @YearOfBirth, @Mobile, @Address, @District, @State, @Pincode,
                       DATEADD(SECOND, @Expiry, GETDATE()));
                SET @id = SCOPE_IDENTITY();
            END
            COMMIT;
            SELECT * FROM dbo.AbdmPatientShare WHERE ShareId = @id;",
            new
            {
                target.CompanyId, target.BranchId, Environment = environment, HipId = Cut(hipId, 30), CounterId = Cut(counterId, 50),
                RequestId = Cut(requestId, 50), p.AbhaNumber, p.AbhaAddress, p.PatientName, p.Gender, p.DateOfBirth, p.YearOfBirth,
                p.Mobile, p.Address, p.District, p.State, p.Pincode, Expiry = ExpirySeconds
            });
    }

    public async Task MarkTokenSentAsync(long shareId, bool ok)
    {
        using var con = db.CreateConnection();
        await con.ExecuteAsync("UPDATE dbo.AbdmPatientShare SET TokenSentOk = @ok WHERE ShareId = @shareId", new { shareId, ok });
    }

    public async Task<IReadOnlyList<AbdmShare>> WaitingAsync(int branchId)
    {
        using var con = db.CreateConnection();
        return (await con.QueryAsync<AbdmShare>(@"
            SELECT * FROM dbo.AbdmPatientShare
             WHERE BranchId = @branchId AND Status = N'WAITING' AND ExpiresOn > GETDATE()
             ORDER BY TokenDate, TokenNumber", new { branchId })).ToList();
    }

    public async Task<AbdmShare?> TakeAsync(long shareId, int branchId, int userId)
    {
        using var con = db.CreateConnection();
        return await con.QueryFirstOrDefaultAsync<AbdmShare>(@"
            UPDATE dbo.AbdmPatientShare SET Status = N'USED', UsedBy = @userId, UsedOn = GETDATE()
            OUTPUT inserted.*
             WHERE ShareId = @shareId AND BranchId = @branchId AND Status = N'WAITING' AND ExpiresOn > GETDATE();",
            new { shareId, branchId, userId });
    }

    public async Task<bool> DismissAsync(long shareId, int branchId, int userId)
    {
        using var con = db.CreateConnection();
        return await con.ExecuteAsync(@"
            UPDATE dbo.AbdmPatientShare SET Status = N'DISMISSED', UsedBy = @userId, UsedOn = GETDATE()
             WHERE ShareId = @shareId AND BranchId = @branchId AND Status = N'WAITING';", new { shareId, branchId, userId }) > 0;
    }

    // ── the patient part of ABDM's call (names differ between versions; case does not matter) ─────────────

    private sealed record Shared(string? AbhaNumber, string? AbhaAddress, string? PatientName, string? Gender, string? DateOfBirth,
        int? YearOfBirth, string? Mobile, string? Address, string? District, string? State, string? Pincode);

    private static Shared Read(JsonElement p)
    {
        var addr = Prop(p, "address") is { ValueKind: JsonValueKind.Object } a ? a : default;
        var day = Int(p, "dayOfBirth"); var month = Int(p, "monthOfBirth"); var year = Int(p, "yearOfBirth");
        string? dob = null;
        if (day is > 0 && month is > 0 && year is > 0)
        {
            try { dob = new DateTime(year.Value, month.Value, day.Value).ToString("yyyy-MM-dd"); } catch (ArgumentOutOfRangeException) { }
        }
        var mobile = new string((Str(p, "phoneNumber") ?? Str(p, "mobile") ?? "").Where(char.IsDigit).ToArray());
        if (mobile.Length > 10) mobile = mobile[^10..];
        var gender = Str(p, "gender");
        return new Shared(
            IAbdmService.FormatAbhaNumber(Str(p, "abhaNumber") ?? Str(p, "healthIdNumber")) ?? Cut(Str(p, "abhaNumber"), 20),
            Cut(Str(p, "abhaAddress") ?? Str(p, "healthId"), 100),
            Cut(Str(p, "name"), 200),
            gender is null ? null : Cut(gender, 10),
            dob, year,
            mobile.Length == 0 ? null : mobile,
            Cut(addr.ValueKind == JsonValueKind.Object ? Str(addr, "line") : Str(p, "address"), 500),
            Cut(addr.ValueKind == JsonValueKind.Object ? Str(addr, "district") : Str(p, "districtName"), 100),
            Cut(addr.ValueKind == JsonValueKind.Object ? Str(addr, "state") : Str(p, "stateName"), 100),
            Cut(addr.ValueKind == JsonValueKind.Object ? Str(addr, "pincode") ?? Str(addr, "pinCode") : Str(p, "pincode"), 10));
    }

    private static JsonElement? Prop(JsonElement e, string name)
    {
        if (e.ValueKind != JsonValueKind.Object) return null;
        foreach (var x in e.EnumerateObject())
            if (string.Equals(x.Name, name, StringComparison.OrdinalIgnoreCase)) return x.Value;
        return null;
    }

    private static string? Str(JsonElement e, string name) => Prop(e, name) is { } v
        ? v.ValueKind switch { JsonValueKind.String => v.GetString() is { Length: > 0 } s ? s.Trim() : null, JsonValueKind.Number => v.GetRawText(), _ => null }
        : null;

    private static int? Int(JsonElement e, string name) => int.TryParse(Str(e, name), out var i) ? i : null;

    private static string? Cut(string? s, int max) => s is null ? null : s.Length <= max ? s : s[..max];
}
