using System.Data;
using Dapper;
using EMR.Shared.Security;
using Microsoft.Data.SqlClient;
using Microsoft.Extensions.Options;

namespace EMR.Web.Services.Licensing;

/// <summary>A company's place in the central company register (Central_Lic_DB.dbo.Central_Company, SQLScripts/2467).</summary>
public sealed class CentralCompanyStatus
{
    /// <summary>SYNCED (this company's row, same code, name and API address), OUTDATED (same code, older name / API address), CODE_CHANGED (this company's row holds an older code), NOT_PUSHED,
    /// CONFLICT (another installation / company holds the code) or UNAVAILABLE (central database not reachable).</summary>
    public string State { get; init; } = "UNAVAILABLE";
    public string Message { get; init; } = string.Empty;
    public string? CentralCompanyName { get; init; }
    public int? CentralCompanyId { get; init; }
    public string? ApiUrl { get; init; }
    /// <summary>The installation's web address stored centrally (SQLScripts/2473).</summary>
    public string? WebUrl { get; init; }
    /// <summary>The company's validity stored centrally (SQLScripts/2473).</summary>
    public DateTime? ValidFrom { get; init; }
    public DateTime? ValidTo { get; init; }
    public DateTime? CreatedDate { get; init; }
    public DateTime? ModifiedDate { get; init; }
    public bool CanPush => State is "NOT_PUSHED" or "CODE_CHANGED" or "OUTDATED";
}

/// <summary>Result of a push: Status CREATED / UPDATED / UNCHANGED / CONFLICT / UNAVAILABLE.</summary>
public sealed record CentralCompanyPushResult(string Status, string Message, int? CentralCompanyId = null)
{
    public bool Ok => Status is "CREATED" or "UPDATED" or "UNCHANGED";
}

/// <summary>
/// The central company register: every company of every eCare360 installation, Company Code unique across all of them.
/// Uses the licensing connection to the vendor's central database (same login, <see cref="LicensingOptions"/>) and only
/// its two procedures (usp_CentralCompany_Get / _Push). Never throws: when the central database cannot be reached the
/// application carries on and the company can be pushed later from its profile.
/// This installation is told apart by its DefaultConnection (server | database); the connection string is stored
/// ENC: encrypted (<see cref="ConnectionStringCrypto"/>) and, as asked, also decrypted (DecryptedConnectionString).
/// </summary>
public interface ICentralCompanyRegistry
{
    Task<CentralCompanyStatus> GetStatusAsync(int companyId, string companyCode, string? companyName = null);

    Task<CentralCompanyPushResult> PushAsync(int companyId, string companyCode, string companyName);

    /// <summary>For a new company: the message when another installation already holds the code; null when the code is
    /// free centrally or the central database cannot be reached (never blocks creation for that).</summary>
    Task<string?> CodeTakenElsewhereAsync(string companyCode);

    /// <summary>The Central_Company.ID of this installation's company (SQLScripts/2470 maps users to it). When the company
    /// is not registered yet (or its code / name / API address changed) and <paramref name="pushIfNeeded"/> is set, it is
    /// pushed first. Error is set when it cannot be mapped (code held by another installation, central DB unreachable).</summary>
    /// Unreachable is true when the central database could not be reached (as opposed to a company that cannot be mapped).
    Task<(int? CentralCompanyId, string? Error, bool Unreachable)> ResolveAsync(int companyId, string companyCode, string companyName, bool pushIfNeeded);

    /// <summary>This installation's key (server|database of DefaultConnection) - Central_Company.InstanceKey; central usernames
    /// are unique per installation (SQLScripts/2470).</summary>
    string InstanceKey { get; }

    /// <summary>SQLScripts/2488: what Company > Remove data would take from the central register - for "Delete the company"
    /// the company's row and its central users, for "Everything" the central rows of the company's users. Never throws.</summary>
    Task<CentralRemovalPreview> PreviewRemovalAsync(int companyId, bool deleteCompany, IReadOnlyCollection<int> userIds);

    /// <summary>SQLScripts/2487 / 2488: makes the central removals queued by Company > Remove data (dbo.CentralRegisterRemoval,
    /// written in the same transaction as the removal). Stops at the first failure (the central database unreachable): the
    /// rest stay queued for the next call. Never throws.</summary>
    Task<CentralRemovalSummary> ProcessRemovalsAsync(int top = 20);
}

/// <summary>Central rows Company > Remove data would take (Available = false: the central register could not be read).</summary>
public sealed record CentralRemovalPreview(bool Available, int Companies, int Users, string? CompanyCode, string? Message);

/// <summary>Result of making the queued central removals: Pending = still queued afterwards (the central database could not take them).</summary>
public sealed record CentralRemovalSummary(int Done, int Companies, int Users, int Pending, string? Error)
{
    public static readonly CentralRemovalSummary None = new(0, 0, 0, 0, null);
}

public sealed class CentralCompanyRegistry(
    IOptions<LicensingOptions> options,
    IConfiguration configuration,
    IHttpContextAccessor httpContextAccessor,
    ILogger<CentralCompanyRegistry> logger) : ICentralCompanyRegistry
{
    private readonly LicensingOptions _o = options.Value;

    private bool Configured => !string.IsNullOrWhiteSpace(_o.CentralUsername) && !string.IsNullOrEmpty(_o.CentralPassword);

    private SqlConnection Open() => new(_o.CentralConnectionString);

    private int Timeout => Math.Max(5, _o.RemoteConnectionTimeoutSeconds * 2);

    /// <summary>server|database of this installation's application database, lower case.</summary>
    public string InstanceKey
    {
        get
        {
            var b = new SqlConnectionStringBuilder(configuration.GetConnectionString("DefaultConnection") ?? string.Empty);
            var server = new string((b.DataSource ?? string.Empty).Trim().ToLowerInvariant().Replace("tcp:", string.Empty)
                                    .Where(c => !char.IsWhiteSpace(c)).ToArray());
            return $"{server}|{(b.InitialCatalog ?? string.Empty).Trim().ToLowerInvariant()}";
        }
    }

    /// <summary>This instance's DefaultConnection in plain text (decrypted when appsettings holds it ENC:).</summary>
    private string DecryptedConnectionString
    {
        get
        {
            var cs = configuration.GetConnectionString("DefaultConnection") ?? string.Empty;
            if (!cs.StartsWith(ConnectionStringCrypto.Prefix, StringComparison.Ordinal)) return cs;
            try { return ConnectionStringCrypto.Decrypt(cs); } catch { return string.Empty; }
        }
    }

    private string EncryptedConnectionString
    {
        get
        {
            var cs = configuration.GetConnectionString("DefaultConnection") ?? string.Empty;
            return cs.StartsWith(ConnectionStringCrypto.Prefix, StringComparison.Ordinal) ? cs : ConnectionStringCrypto.Encrypt(cs);
        }
    }

    /// <summary>
    /// This installation's EMR.Api address as published centrally, no trailing slash. Taken from the host the application runs on:
    /// ApiSettings:BaseUrl (what this web application calls) when it is a public address; when it is a local one (a server whose
    /// web application calls its API on localhost) the API's scheme and port on the host this application is reached at -
    /// Licensing:AppUrl, else the current request (e.g. web https://ecare.hospital.in, API http://localhost:9011 ->
    /// http://ecare.hospital.in:9011). On a laptop (local web address) it stays local. Licensing:PublicApiUrl, when set, overrides it.
    /// </summary>
    private string? ApiUrl
    {
        get
        {
            if (!string.IsNullOrWhiteSpace(_o.PublicApiUrl)) return _o.PublicApiUrl.Trim().TrimEnd('/');
            var api = configuration["ApiSettings:BaseUrl"]?.Trim().TrimEnd('/');
            if (string.IsNullOrEmpty(api)) return null;
            if (!IsLocalAddress(api)) return api;
            var web = WebUrl;
            if (web is null || IsLocalAddress(web) || !Uri.TryCreate(web, UriKind.Absolute, out var w) || !Uri.TryCreate(api, UriKind.Absolute, out var a)) return api;
            return new UriBuilder(a) { Host = w.Host }.Uri.GetLeftPart(UriPartial.Path).TrimEnd('/');
        }
    }

    /// <summary>A local address: localhost, *.localhost, 127.x.x.x, ::1 or 0.0.0.0 - reachable only on the machine itself.</summary>
    internal static bool IsLocalAddress(string? url)
    {
        if (string.IsNullOrWhiteSpace(url) || !Uri.TryCreate(url.Trim(), UriKind.Absolute, out var u)) return false;
        var host = u.Host.Trim('[', ']').ToLowerInvariant();
        if (host == "localhost" || host.EndsWith(".localhost", StringComparison.Ordinal) || host == "0.0.0.0") return true;
        return System.Net.IPAddress.TryParse(host, out var ip) && System.Net.IPAddress.IsLoopback(ip);
    }

    /// <summary>
    /// The addresses this push / status check stands for. The laptop and the hosted server can share the application database
    /// (the same InstanceKey, so the same central row): a local address never replaces a hosted (public) one stored centrally -
    /// the hosted server's addresses are kept - while a hosted address always replaces a local one. A local address is stored
    /// only while the register holds no hosted address (an installation used on a laptop only).
    /// Api null / Web null = keep what is stored. KeptHosted: a local run kept the hosted addresses.
    /// </summary>
    private (string? Api, string? Web, bool KeptHosted) Effective(string? storedApi, string? storedWeb)
    {
        string? api = ApiUrl, web = WebUrl;
        var kept = false;
        if (IsLocalAddress(api) && !string.IsNullOrWhiteSpace(storedApi) && !IsLocalAddress(storedApi)) { api = storedApi; kept = true; }
        if (IsLocalAddress(web) && !string.IsNullOrWhiteSpace(storedWeb) && !IsLocalAddress(storedWeb)) { web = null; kept = true; }
        return (api, web, kept);
    }

    /// <summary>
    /// SQLScripts/2473: this installation's web address - Licensing:AppUrl when configured (the address the licence is bound
    /// to), else the address the current request reached the application at (scheme://host[:port][/base]); null when neither
    /// is known (a background sync), so a push keeps the address stored centrally. Lower case, no trailing slash.
    /// </summary>
    private string? WebUrl
    {
        get
        {
            if (!string.IsNullOrWhiteSpace(_o.AppUrl)) return _o.AppUrl.Trim().TrimEnd('/').ToLowerInvariant();
            var req = httpContextAccessor.HttpContext?.Request;
            if (req is null || !req.Host.HasValue) return null;
            return $"{req.Scheme}://{req.Host.Value}{req.PathBase.Value}".TrimEnd('/').ToLowerInvariant();
        }
    }

    private sealed class ValidityRow { public DateTime? ValidFrom { get; set; } public DateTime? ValidTo { get; set; } }

    /// <summary>SQLScripts/2472 / 2474: the company's Valid From / Valid To in the application database (null when not readable,
    /// so a push keeps the dates stored centrally).</summary>
    private async Task<(DateTime? From, DateTime? To)> ValidityAsync(int companyId)
    {
        try
        {
            await using var app = new SqlConnection(configuration.GetConnectionString("DefaultConnection"));
            var v = await app.QueryFirstOrDefaultAsync<ValidityRow>("dbo.usp_Company_CentralGet", new { CompanyId = companyId },
                commandType: CommandType.StoredProcedure);
            return (v?.ValidFrom?.Date, v?.ValidTo?.Date);
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Central company register: validity of company {CompanyId} not read", companyId);
            return (null, null);
        }
    }

    private const string Unreachable = "The central company register could not be reached. The company works normally; push it again later.";

    private sealed class Row
    {
        public string Match { get; set; } = "";
        public int ID { get; set; }
        public string CompanyCode { get; set; } = "";
        public string CompanyName { get; set; } = "";
        public int ApplicationCompanyID { get; set; }
        public string? ApiUrl { get; set; }
        public string? WebUrl { get; set; }
        public DateTime? ValidFrom { get; set; }
        public DateTime? ValidTo { get; set; }
        public bool SameInstance { get; set; }
        public DateTime CreatedDate { get; set; }
        public DateTime? ModifiedDate { get; set; }
    }

    private sealed class PushRow
    {
        public string Status { get; set; } = "";
        public string Message { get; set; } = "";
        public int? ID { get; set; }
    }

    private async Task<List<Row>> GetRowsAsync(string code, int? companyId)
    {
        await using var cn = Open();
        return (await cn.QueryAsync<Row>("dbo.usp_CentralCompany_Get",
            new { CompanyCode = code, InstanceKey, ApplicationCompanyID = companyId },
            commandType: CommandType.StoredProcedure, commandTimeout: Timeout)).ToList();
    }

    public async Task<CentralCompanyStatus> GetStatusAsync(int companyId, string companyCode, string? companyName = null)
    {
        if (!Configured) return new CentralCompanyStatus { State = "UNAVAILABLE", Message = "The central licence database is not configured on this server." };
        var code = (companyCode ?? string.Empty).Trim().ToUpperInvariant();
        try
        {
            var rows = await GetRowsAsync(code, companyId);
            var byCode = rows.FirstOrDefault(r => r.Match == "CODE");
            var own = rows.FirstOrDefault(r => r.Match == "INSTANCE");
            if (byCode is not null && byCode.SameInstance && byCode.ApplicationCompanyID == companyId)
            {
                // the name, the API address or the web address changed here and was not pushed yet (e.g. the central server was down);
                // the web address only counts when it is known now (a request or Licensing:AppUrl)
                var (api, web, keptHosted) = Effective(byCode.ApiUrl, byCode.WebUrl);
                var (from, to) = await ValidityAsync(companyId);
                var stale = (companyName is not null && !string.Equals(byCode.CompanyName, companyName.Trim(), StringComparison.Ordinal))
                            || !string.Equals(byCode.ApiUrl ?? "", api ?? "", StringComparison.OrdinalIgnoreCase)
                            || (web is not null && !string.Equals(byCode.WebUrl ?? "", web, StringComparison.OrdinalIgnoreCase))
                            || (from is not null && byCode.ValidFrom?.Date != from) || (to is not null && byCode.ValidTo?.Date != to);
                return new CentralCompanyStatus { State = stale ? "OUTDATED" : "SYNCED", CentralCompanyName = byCode.CompanyName, ApiUrl = byCode.ApiUrl, WebUrl = byCode.WebUrl,
                    ValidFrom = byCode.ValidFrom, ValidTo = byCode.ValidTo,
                    CentralCompanyId = byCode.ID, CreatedDate = byCode.CreatedDate, ModifiedDate = byCode.ModifiedDate,
                    Message = (stale ? "Registered centrally, but the name, validity, API or web address there is out of date. Push to update it." : "In the central company register.")
                              + (keptHosted ? " This copy runs on a local address, so the hosted server's web and API addresses are kept." : "") };
            }
            // another installation's company: nothing about it is shown (SQLScripts/2491)
            if (byCode is not null)
                return new CentralCompanyStatus { State = "CONFLICT",
                    CentralCompanyName = byCode.SameInstance ? byCode.CompanyName : null, CreatedDate = byCode.SameInstance ? byCode.CreatedDate : null,
                    Message = byCode.SameInstance
                        ? $"Code {code} is registered centrally for another company of this installation ({byCode.CompanyName})."
                        : $"Company code {code} is not available. Company codes must be unique - change this company's code to push it." };
            if (own is not null)
                return new CentralCompanyStatus { State = "CODE_CHANGED", CentralCompanyId = own.ID, CentralCompanyName = own.CompanyName, WebUrl = own.WebUrl, CreatedDate = own.CreatedDate, ModifiedDate = own.ModifiedDate,
                    Message = $"Registered centrally under the old code {own.CompanyCode}. Push to update it to {code}." };
            return new CentralCompanyStatus { State = "NOT_PUSHED", Message = "Not in the central company register yet." };
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Central company register: status of company {CompanyId} ({Code}) not read", companyId, code);
            return new CentralCompanyStatus { State = "UNAVAILABLE", Message = Unreachable };
        }
    }

    public async Task<CentralCompanyPushResult> PushAsync(int companyId, string companyCode, string companyName)
    {
        if (!Configured) return new("UNAVAILABLE", "The central licence database is not configured on this server.");
        var code = (companyCode ?? string.Empty).Trim().ToUpperInvariant();
        try
        {
            var (validFrom, validTo) = await ValidityAsync(companyId);
            // what the register holds for this company now (same installation): a local run must not overwrite hosted addresses
            var rows = await GetRowsAsync(code, companyId);
            var stored = rows.FirstOrDefault(x => x.Match == "CODE" && x.SameInstance && x.ApplicationCompanyID == companyId) ?? rows.FirstOrDefault(x => x.Match == "INSTANCE");
            var (api, web, keptHosted) = Effective(stored?.ApiUrl, stored?.WebUrl);
            if (keptHosted)
                logger.LogInformation("Central company register: company {CompanyId} ({Code}) pushed from a local address - hosted addresses kept ({Api}, {Web})", companyId, code, stored?.ApiUrl, stored?.WebUrl);
            await using var cn = Open();
            var r = await cn.QueryFirstAsync<PushRow>("dbo.usp_CentralCompany_Push",
                new { CompanyCode = code, CompanyName = (companyName ?? string.Empty).Trim(), ApplicationCompanyID = companyId,
                      ConnectionString = EncryptedConnectionString, InstanceKey, ApiUrl = api, DecryptedConnectionString, WebUrl = web,
                      ValidFrom = validFrom, ValidTo = validTo },
                commandType: CommandType.StoredProcedure, commandTimeout: Timeout);
            if (r.Status == "CONFLICT")
                logger.LogWarning("Central company register: company {CompanyId} ({Code}) not pushed - {Message}", companyId, code, r.Message);
            var note = r.Status == "CONFLICT" ? "" : (keptHosted ? " Run from a local address: the hosted server's web and API addresses were kept." : "");
            return new(r.Status, r.Message + note, r.Status == "CONFLICT" ? null : r.ID);
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Central company register: company {CompanyId} ({Code}) not pushed", companyId, code);
            return new("UNAVAILABLE", Unreachable);
        }
    }

    public async Task<string?> CodeTakenElsewhereAsync(string companyCode)
    {
        if (!Configured) return null;
        var code = (companyCode ?? string.Empty).Trim().ToUpperInvariant();
        if (code.Length == 0) return null;
        try
        {
            var byCode = (await GetRowsAsync(code, null)).FirstOrDefault(r => r.Match == "CODE");
            return byCode is { SameInstance: false }
                ? "This company code is not available. Company codes must be unique - choose a different code."
                : null;
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Central company register: code {Code} not checked", code);
            return null;
        }
    }

    // ── SQLScripts/2487 / 2488: removal from the central register ─────────────────────────────────────────────────
    private sealed class RemoveCompanyRow { public string Status { get; set; } = ""; public string? CompanyCode { get; set; } public int Companies { get; set; } public int Users { get; set; } }
    private sealed class RemoveUsersRow { public string Status { get; set; } = ""; public int Users { get; set; } }
    private sealed class QueueRow
    {
        public int RemovalId { get; set; }
        public string Kind { get; set; } = "";
        public int ApplicationCompanyID { get; set; }
        public string? CompanyCode { get; set; }
        public string? ApplicationUserIDs { get; set; }
        public int? RequestedBy { get; set; }
        public string? RequestedByName { get; set; }
        public string? Reason { get; set; }           // SQLScripts/2489: why the users were deleted
    }

    private static string UserIdsJson(IEnumerable<int> ids) => "[" + string.Join(",", ids.Distinct()) + "]";

    public async Task<CentralRemovalPreview> PreviewRemovalAsync(int companyId, bool deleteCompany, IReadOnlyCollection<int> userIds)
    {
        if (!Configured) return new(false, 0, 0, null, "The central licence database is not configured on this server.");
        try
        {
            await using var cn = Open();
            if (deleteCompany)
            {
                var c = await cn.QueryFirstAsync<RemoveCompanyRow>("dbo.usp_CentralCompany_Remove",
                    new { InstanceKey, ApplicationCompanyID = companyId, Preview = true },
                    commandType: CommandType.StoredProcedure, commandTimeout: Timeout);
                // users registered under another central company row (an old push) are matched by their application ID too
                var extra = userIds.Count == 0 ? 0 : (await cn.QueryFirstAsync<RemoveUsersRow>("dbo.usp_CentralUser_RemoveByApp",
                    new { InstanceKey, ApplicationUserIDs = UserIdsJson(userIds), Preview = true },
                    commandType: CommandType.StoredProcedure, commandTimeout: Timeout)).Users;
                return new(true, c.Companies, Math.Max(c.Users, extra), c.CompanyCode, null);
            }
            if (userIds.Count == 0) return new(true, 0, 0, null, null);
            var u = await cn.QueryFirstAsync<RemoveUsersRow>("dbo.usp_CentralUser_RemoveByApp",
                new { InstanceKey, ApplicationUserIDs = UserIdsJson(userIds), Preview = true },
                commandType: CommandType.StoredProcedure, commandTimeout: Timeout);
            return new(true, 0, u.Users, null, null);
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Central company register: removal preview of company {CompanyId} not read", companyId);
            return new(false, 0, 0, null, "The central register could not be reached - its rows are removed automatically once it can be.");
        }
    }

    // one run at a time in this application (the profile request and the background sync may both start one)
    private readonly SemaphoreSlim _removalGate = new(1, 1);

    public async Task<CentralRemovalSummary> ProcessRemovalsAsync(int top = 20)
    {
        await _removalGate.WaitAsync();
        try { return await ProcessRemovalsCoreAsync(top); }
        finally { _removalGate.Release(); }
    }

    private async Task<CentralRemovalSummary> ProcessRemovalsCoreAsync(int top)
    {
        List<QueueRow> queue;
        try
        {
            await using var app = new SqlConnection(configuration.GetConnectionString("DefaultConnection"));
            queue = (await app.QueryAsync<QueueRow>("dbo.usp_CentralRegisterRemoval_Pending", new { Top = top },
                commandType: CommandType.StoredProcedure)).ToList();
        }
        catch (Exception ex)
        {
            // script 2487 not applied yet, or the application database busy: nothing to do now
            logger.LogDebug(ex, "Central register removals: queue not read");
            return CentralRemovalSummary.None;
        }
        if (queue.Count == 0) return CentralRemovalSummary.None;
        if (!Configured) return new(0, 0, 0, queue.Count, "The central licence database is not configured on this server.");

        int done = 0, companies = 0, users = 0;
        foreach (var q in queue)
        {
            string message;
            try
            {
                await using var cn = Open();
                int c = 0, u = 0;
                // kept in the central delete audit (Central_Delete_Audit, SQLScripts/2488) with the deleted rows
                var audit = new
                {
                    DeletedBy = q.RequestedByName is { Length: > 0 } n ? $"{n} (user #{q.RequestedBy})" : q.RequestedBy is int id ? $"user #{id}" : "eCare360",
                    DeletedFrom = WebUrl,
                    Reference = $"{InstanceKey} removal #{q.RemovalId} ({q.Kind}, company #{q.ApplicationCompanyID} {q.CompanyCode})"
                };
                if (q.Kind == "COMPANY")
                {
                    var r = await cn.QueryFirstAsync<RemoveCompanyRow>("dbo.usp_CentralCompany_Remove",
                        new { InstanceKey, ApplicationCompanyID = q.ApplicationCompanyID, Preview = false, audit.DeletedBy, audit.DeletedFrom, audit.Reference },
                        commandType: CommandType.StoredProcedure, commandTimeout: Timeout);
                    c = r.Companies; u = r.Users;
                }
                if (!string.IsNullOrWhiteSpace(q.ApplicationUserIDs))
                {
                    var r = await cn.QueryFirstAsync<RemoveUsersRow>("dbo.usp_CentralUser_RemoveByApp",
                        new { InstanceKey, ApplicationUserIDs = q.ApplicationUserIDs, Preview = false, audit.DeletedBy, audit.DeletedFrom, audit.Reference,
                              Reason = q.Kind == "COMPANY" ? "COMPANY_DELETED" : q.Reason ?? "USER_DELETED" },
                        commandType: CommandType.StoredProcedure, commandTimeout: Timeout);
                    u += r.Users;
                }
                companies += c; users += u;
                message = q.Kind == "COMPANY"
                    ? (c > 0 ? $"Central company {q.CompanyCode} removed with {u} central user(s)." : $"Company was not in the central register; {u} central user(s) removed.")
                    : $"{u} central user(s) removed ({q.Reason ?? "USER_DELETED"}).";
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "Central register removal {RemovalId} ({Kind}, company {CompanyId}) not made - kept queued", q.RemovalId, q.Kind, q.ApplicationCompanyID);
                await MarkRemovalAsync(q.RemovalId, false, ex.Message);
                return new(done, companies, users, queue.Count - done,
                    "The central register could not be reached - the removal is queued and is retried automatically.");
            }
            await MarkRemovalAsync(q.RemovalId, true, message);
            done++;
            logger.LogInformation("Central register removal {RemovalId}: {Message}", q.RemovalId, message);
        }
        return new(done, companies, users, 0, null);
    }

    private async Task MarkRemovalAsync(int removalId, bool done, string message)
    {
        try
        {
            await using var app = new SqlConnection(configuration.GetConnectionString("DefaultConnection"));
            await app.ExecuteAsync("dbo.usp_CentralRegisterRemoval_Done", new { RemovalId = removalId, Done = done, Message = message },
                commandType: CommandType.StoredProcedure);
        }
        catch (Exception ex)
        {
            // central rows already gone stay gone; the next run repeats the call harmlessly (NOT_FOUND) and marks it done
            logger.LogWarning(ex, "Central register removal {RemovalId}: status not saved", removalId);
        }
    }

    public async Task<(int? CentralCompanyId, string? Error, bool Unreachable)> ResolveAsync(int companyId, string companyCode, string companyName, bool pushIfNeeded)
    {
        if (!Configured) return (null, "The central licence database is not configured on this server.", true);
        var st = await GetStatusAsync(companyId, companyCode, companyName);
        if (st.State == "SYNCED" && st.CentralCompanyId is > 0) return (st.CentralCompanyId, null, false);
        if (st.State == "UNAVAILABLE") return (null, st.Message, true);
        if (st.State == "CONFLICT") return (null, st.Message, false);
        if (!pushIfNeeded) return (st.CentralCompanyId, st.CentralCompanyId is > 0 ? null : st.Message, false);
        var r = await PushAsync(companyId, companyCode, companyName);
        return r.Ok && r.CentralCompanyId is > 0 ? (r.CentralCompanyId, null, false) : (null, r.Message, r.Status == "UNAVAILABLE");
    }
}
