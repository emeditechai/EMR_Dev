using System.Net.Http.Json;
using EMR.Web.ApiClients;
using EMR.Web.Data;
using EMR.Web.Models.DTOs;
using EMR.Web.Extensions;
using EMR.Web.Models.Entities;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Storage;

namespace EMR.Web.Controllers;

[Authorize]
public class HospitalSettingsController(
    ApplicationDbContext dbContext,
    IAuditLogService auditLogService,
    IWebHostEnvironment webHostEnvironment,
    ILabDefaultSignatoryApiClient signatoryApiClient,
    ILabFtpService labFtpService,
    IAppApkService appApkService,
    IAbdmService abdmService) : Controller
{
    // ── ABDM credentials for ABHA verification (OPD tab, SQLScripts/2604) ─────────────────────
    // One set per company, saved on their own (not with the main form). The secret is encrypted and never sent back.

    [HttpGet]
    [EMR.Shared.Security.RequiresPermission("SETTINGS.HOSPITALSETTINGS", EMR.Shared.Security.PermissionControls.View)]
    public async Task<IActionResult> AbdmSettings()
    {
        var s = await abdmService.GetSettingsAsync(User.GetCompanyId());
        return Json(new
        {
            success = true,
            environment = s?.Environment ?? AbdmEnvironments.Sandbox,
            clientId = s?.ClientId,
            hasSecret = !string.IsNullOrEmpty(s?.ClientSecretEnc),
            modifiedDate = s?.ModifiedDate
        });
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    [EMR.Shared.Security.RequiresPermission("SETTINGS.HOSPITALSETTINGS", EMR.Shared.Security.PermissionControls.Edit)]
    public async Task<IActionResult> SaveAbdmSettings(string? environment, string? clientId, string? clientSecret)
    {
        var (env, id, error) = ReadAbdmForm(environment, clientId);
        if (error is not null) return Json(new { success = false, message = error });
        var saved = await abdmService.GetSettingsAsync(User.GetCompanyId());
        if (string.IsNullOrEmpty(clientSecret) && string.IsNullOrEmpty(saved?.ClientSecretEnc))
            return Json(new { success = false, message = "Enter the ABDM client secret." });

        await abdmService.SaveSettingsAsync(User.GetCompanyId(), env, id!, clientSecret?.Trim(), User.GetUserId());
        await auditLogService.LogAsync("Update", "HospitalSettings",
            $"ABDM credentials saved ({env}, client {id})", User.GetUserId(), User.GetCurrentBranchId());
        return Json(new { success = true, message = "ABDM credentials saved for all branches." });
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    [EMR.Shared.Security.RequiresPermission("SETTINGS.HOSPITALSETTINGS", EMR.Shared.Security.PermissionControls.Edit)]
    public async Task<IActionResult> TestAbdmSettings(string? environment, string? clientId, string? clientSecret)
    {
        var (env, id, error) = ReadAbdmForm(environment, clientId);
        if (error is not null) return Json(new { success = false, message = error });
        var (ok, message) = await abdmService.TestAsync(
            new AbdmCaller(User.GetCompanyId(), User.GetCurrentBranchId(), User.GetUserId()), env, id!, clientSecret?.Trim());
        return Json(new { success = ok, message });
    }

    private static (string Env, string? ClientId, string? Error) ReadAbdmForm(string? environment, string? clientId)
    {
        var env = environment == AbdmEnvironments.Production ? AbdmEnvironments.Production : AbdmEnvironments.Sandbox;
        var id = clientId?.Trim();
        if (string.IsNullOrEmpty(id)) return (env, null, "Enter the ABDM client ID.");
        if (id.Length > 100) return (env, null, "The client ID is too long.");
        return (env, id, null);
    }

    // ── FTP credentials for external lab report documents (Lab tab, SQLScripts/2354) ─────────
    // Saved on their own (not with the main form). The password is encrypted and never sent back to the page.

    [HttpGet]
    public async Task<IActionResult> FtpSettings()
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return Json(new { success = false, message = "No active branch." });
        var own = await labFtpService.GetOwnAsync(branchId.Value);
        var used = own ?? await labFtpService.GetForBranchAsync(User.GetCompanyId(), branchId.Value);
        return Json(new
        {
            success = true,
            own = own is not null,
            inheritedFromBranchId = own is null ? used?.BranchId : null,
            host = used?.Host, port = used?.Port ?? 21, userName = used?.UserName,
            rootFolder = used?.RootFolder ?? "emedidoc/reports", usePassive = used?.UsePassive ?? true, useFtps = used?.UseFtps ?? false,
            hasPassword = !string.IsNullOrEmpty(own?.PasswordEnc), modifiedDate = own?.ModifiedDate
        });
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> SaveFtpSettings(string? host, int? port, string? userName, string? password, string? rootFolder,
        bool usePassive, bool useFtps)
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return Json(new { success = false, message = "No active branch." });
        var (settings, error) = await ReadFtpForm(branchId.Value, host, port, userName, rootFolder, usePassive, useFtps);
        if (error is not null) return Json(new { success = false, message = error });
        var own = await labFtpService.GetOwnAsync(branchId.Value);
        if (string.IsNullOrEmpty(password) && string.IsNullOrEmpty(own?.PasswordEnc))
            return Json(new { success = false, message = "Enter the FTP password." });

        await labFtpService.SaveAsync(settings!, password, User.GetUserId());
        await auditLogService.LogAsync("Update", "HospitalSettings",
            $"FTP credentials for report documents saved (host {settings!.Host}, user {settings.UserName})", User.GetUserId(), branchId);
        return Json(new { success = true, message = "FTP credentials saved." });
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> TestFtpSettings(string? host, int? port, string? userName, string? password, string? rootFolder,
        bool usePassive, bool useFtps)
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return Json(new { success = false, message = "No active branch." });
        var (settings, error) = await ReadFtpForm(branchId.Value, host, port, userName, rootFolder, usePassive, useFtps);
        if (error is not null) return Json(new { success = false, message = error });
        if (string.IsNullOrEmpty(password))
        {
            var stored = await labFtpService.GetOwnAsync(branchId.Value);
            if (string.IsNullOrEmpty(stored?.PasswordEnc)) return Json(new { success = false, message = "Enter the FTP password." });
            settings!.PasswordEnc = stored.PasswordEnc;
        }
        var (ok, message) = await labFtpService.TestAsync(settings!, password);
        return Json(new { success = ok, message });
    }

    // ── FTP server for App (APK) Upload (Lab tab, SQLScripts/2393): its own credentials, same pattern as above ─────────

    [HttpGet]
    public async Task<IActionResult> AppFtpSettings()
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return Json(new { success = false, message = "No active branch." });
        var own = await appApkService.GetFtpAsync(User.GetCompanyId(), branchId.Value, ownOnly: true);
        var used = own ?? await appApkService.GetFtpAsync(User.GetCompanyId(), branchId.Value, ownOnly: false);
        return Json(new
        {
            success = true,
            own = own is not null,
            inheritedFromBranchId = own is null ? used?.BranchId : null,
            host = used?.Host, port = used?.Port ?? 21, userName = used?.UserName,
            rootFolder = used?.RootFolder ?? "emedidoc/apps", usePassive = used?.UsePassive ?? true, useFtps = used?.UseFtps ?? false,
            hasPassword = !string.IsNullOrEmpty(own?.PasswordEnc), modifiedDate = own?.ModifiedDate
        });
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> SaveAppFtpSettings(string? host, int? port, string? userName, string? password, string? rootFolder,
        bool usePassive, bool useFtps)
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return Json(new { success = false, message = "No active branch." });
        var (settings, error) = await ReadFtpForm(branchId.Value, host, port, userName, rootFolder, usePassive, useFtps);
        if (error is not null) return Json(new { success = false, message = error });
        var own = await appApkService.GetFtpAsync(User.GetCompanyId(), branchId.Value, ownOnly: true);
        if (string.IsNullOrEmpty(password) && string.IsNullOrEmpty(own?.PasswordEnc))
            return Json(new { success = false, message = "Enter the FTP password." });

        await appApkService.SaveFtpAsync(settings!, password, User.GetUserId());
        await auditLogService.LogAsync("Update", "HospitalSettings",
            $"FTP credentials for App (APK) upload saved (host {settings!.Host}, user {settings.UserName})", User.GetUserId(), branchId);
        return Json(new { success = true, message = "FTP credentials saved." });
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> TestAppFtpSettings(string? host, int? port, string? userName, string? password, string? rootFolder,
        bool usePassive, bool useFtps)
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return Json(new { success = false, message = "No active branch." });
        var (settings, error) = await ReadFtpForm(branchId.Value, host, port, userName, rootFolder, usePassive, useFtps);
        if (error is not null) return Json(new { success = false, message = error });
        if (string.IsNullOrEmpty(password))
        {
            var stored = await appApkService.GetFtpAsync(User.GetCompanyId(), branchId.Value, ownOnly: true);
            if (string.IsNullOrEmpty(stored?.PasswordEnc)) return Json(new { success = false, message = "Enter the FTP password." });
            settings!.PasswordEnc = stored.PasswordEnc;
        }
        var (ok, message) = await labFtpService.TestAsync(settings!, password);
        return Json(new { success = ok, message });
    }

    [HttpGet]
    public async Task<IActionResult> ApkReleases()
    {
        var rows = await appApkService.ListAsync(User.GetCompanyId());
        return Json(new { success = true, rows });
    }

    private const long MaxApkBytes = 300L * 1024 * 1024;

    /// <summary>Uploads an Android app (.apk) to the App FTP: &lt;Root&gt;/&lt;App&gt;/&lt;Version&gt;/App_vVersion_yyyyMMddHHmmss.apk,
    /// kept in the version history as the app's Latest.</summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    [RequestSizeLimit(MaxApkBytes + 1024 * 1024)]
    [RequestFormLimits(MultipartBodyLengthLimit = MaxApkBytes + 1024 * 1024)]
    public async Task<IActionResult> UploadApk(IFormFile? file, string? appName, string? versionName, int? versionCode, string? releaseNotes)
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return Json(new { success = false, message = "No active branch." });
        appName = appName?.Trim(); versionName = versionName?.Trim();
        if (string.IsNullOrWhiteSpace(appName) || appName.Length > 100) return Json(new { success = false, message = "Enter the app name (e.g. Phlebotomist App)." });
        if (string.IsNullOrWhiteSpace(versionName) || versionName.Length > 50) return Json(new { success = false, message = "Enter the version (e.g. 1.0.3)." });
        if (versionCode is < 0) return Json(new { success = false, message = "The version code must be a positive number." });
        if (releaseNotes?.Length > 1000) return Json(new { success = false, message = "Release notes can be up to 1000 characters." });
        if (file is null || file.Length == 0) return Json(new { success = false, message = "Choose the .apk file." });
        if (!string.Equals(Path.GetExtension(file.FileName), ".apk", StringComparison.OrdinalIgnoreCase))
            return Json(new { success = false, message = "Only an Android app file (.apk) can be uploaded here." });
        if (file.Length > MaxApkBytes) return Json(new { success = false, message = "The file is larger than 300 MB." });

        var settings = await appApkService.GetFtpAsync(User.GetCompanyId(), branchId.Value, ownOnly: false);
        if (settings is null || string.IsNullOrEmpty(settings.PasswordEnc))
            return Json(new { success = false, message = "Save the FTP credentials for App (APK) upload first." });

        // an APK is a zip archive: it starts with "PK\x03\x04"
        await using var stream = new MemoryStream();
        await file.CopyToAsync(stream);
        var bytes = stream.GetBuffer();
        if (stream.Length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4B || bytes[2] != 0x03 || bytes[3] != 0x04)
            return Json(new { success = false, message = "The file is not a valid Android app (.apk)." });
        var sha = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(stream.ToArray())).ToLowerInvariant();

        var fileName = labFtpService.SafeName($"{appName}_v{versionName}_{DateTime.Now:yyyyMMddHHmmss}") + ".apk";
        string path;
        try
        {
            stream.Position = 0;
            using var cts = new CancellationTokenSource(TimeSpan.FromMinutes(10));
            path = await labFtpService.UploadAsync(settings, [appName, versionName], fileName, stream, cts.Token);
        }
        catch (Exception ex)
        {
            return Json(new { success = false, message = "The FTP upload failed: " + ex.Message });
        }

        // Utility > App Downloads serves the web server's copy (the FTP server is slow for a large file)
        try
        {
            var cacheFile = AppDownloadsController.CacheFile(webHostEnvironment.ContentRootPath, sha);
            Directory.CreateDirectory(Path.GetDirectoryName(cacheFile)!);
            await System.IO.File.WriteAllBytesAsync(cacheFile, stream.ToArray());
        }
        catch { /* the first download fills it instead */ }

        var id = await appApkService.SaveReleaseAsync(new AppApkRelease
        {
            BranchId = branchId.Value, AppName = appName, VersionName = versionName, VersionCode = versionCode,
            OriginalFileName = Path.GetFileName(file.FileName), FileName = fileName, FilePath = path,
            FileSizeBytes = file.Length, Sha256 = sha, ReleaseNotes = releaseNotes
        }, User.GetCompanyId(), User.GetUserId());
        await auditLogService.LogAsync("Create", "HospitalSettings",
            $"App (APK) uploaded: {appName} v{versionName}{(versionCode is null ? "" : $" ({versionCode})")} - {path}", User.GetUserId(), branchId);
        return Json(new { success = true, apkId = id, path, message = $"{appName} v{versionName} uploaded and marked Latest." });
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> SetLatestApk(int apkId)
    {
        try { await appApkService.SetLatestAsync(User.GetCompanyId(), apkId, User.GetUserId()); }
        catch (Microsoft.Data.SqlClient.SqlException ex) { return Json(new { success = false, message = ex.Message }); }
        await auditLogService.LogAsync("Update", "HospitalSettings", $"App (APK) release #{apkId} marked Latest", User.GetUserId(), User.GetCurrentBranchId());
        return Json(new { success = true, message = "Marked as the latest release." });
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> RemoveApk(int apkId)
    {
        try { await appApkService.RemoveAsync(User.GetCompanyId(), apkId, User.GetUserId()); }
        catch (Microsoft.Data.SqlClient.SqlException ex) { return Json(new { success = false, message = ex.Message }); }
        await auditLogService.LogAsync("Delete", "HospitalSettings", $"App (APK) release #{apkId} removed from the list", User.GetUserId(), User.GetCurrentBranchId());
        return Json(new { success = true, message = "Removed from the list (the file stays on the FTP server)." });
    }

    private async Task<(Services.LabFtpSettings? Settings, string? Error)> ReadFtpForm(int branchId, string? host, int? port,
        string? userName, string? rootFolder, bool usePassive, bool useFtps)
    {
        host = host?.Trim().Replace("ftp://", "", StringComparison.OrdinalIgnoreCase).TrimEnd('/');
        if (string.IsNullOrWhiteSpace(host) || host.Length > 200 || host.Any(char.IsWhiteSpace))
            return (null, "Enter a valid FTP host name or IP address.");
        if (port is < 1 or > 65535) return (null, "Port must be between 1 and 65535.");
        if (string.IsNullOrWhiteSpace(userName)) return (null, "Enter the FTP user ID.");
        rootFolder = (rootFolder ?? "").Trim().Replace('\\', '/').Trim('/');
        if (rootFolder.Contains("..") || rootFolder.Length > 300) return (null, "Enter a valid root folder (e.g. emedidoc/reports).");
        var companyId = await dbContext.BranchMasters.Where(b => b.BranchId == branchId).Select(b => b.CompanyId).FirstOrDefaultAsync();
        return (new Services.LabFtpSettings
        {
            CompanyId = companyId == 0 ? User.GetCompanyId() : companyId, BranchId = branchId, Host = host,
            Port = port ?? 21, UserName = userName.Trim(), RootFolder = rootFolder, UsePassive = usePassive, UseFtps = useFtps
        }, null);
    }

    // ── Default report signatories (Level 1..3) ──────────────────────────────
    // Configured when "Pathologist Approval Required" is switched off, so a released report still has named
    // signatories. Stored server-side only for now; no report or approval behaviour is changed by them yet.

    private const long MaxSignatureBytes = 2 * 1024 * 1024;

    private string SignatureRoot => Path.Combine(webHostEnvironment.ContentRootPath, "App_Data", "signatures");

    /// <summary>"png" / "jpg" from the file's first bytes (never from its name or the browser's content type).</summary>
    private static async Task<string?> DetectSignatureTypeAsync(IFormFile file)
    {
        var header = new byte[8];
        await using var stream = file.OpenReadStream();
        var read = await stream.ReadAsync(header.AsMemory(0, header.Length));
        if (read >= 8 && header[0] == 0x89 && header[1] == 0x50 && header[2] == 0x4E && header[3] == 0x47
            && header[4] == 0x0D && header[5] == 0x0A && header[6] == 0x1A && header[7] == 0x0A) return "png";
        if (read >= 3 && header[0] == 0xFF && header[1] == 0xD8 && header[2] == 0xFF) return "jpg";
        return null;
    }

    /// <summary>Saves an uploaded signature and returns its stored file name, or null when there is nothing to save.</summary>
    private async Task<string?> SaveSignatureAsync(IFormFile? file)
    {
        if (file is null || file.Length == 0) return null;

        var ext = Path.GetExtension(file.FileName).ToLowerInvariant();
        if (ext is not (".png" or ".jpg" or ".jpeg"))
            throw new InvalidOperationException("Signature must be a .png, .jpg or .jpeg file.");
        if (file.Length > MaxSignatureBytes)
            throw new InvalidOperationException("Signature image size must be up to 2 MB.");

        var type = await DetectSignatureTypeAsync(file)
                   ?? throw new InvalidOperationException("The selected file is not a valid PNG or JPEG image.");

        Directory.CreateDirectory(SignatureRoot);
        var name = $"sig_{Guid.NewGuid():N}.{type}";
        await using var target = System.IO.File.Create(Path.Combine(SignatureRoot, name));
        await file.CopyToAsync(target);
        return name;
    }

    [HttpGet]
    public async Task<IActionResult> GetSignatoriesJson()
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return Json(new { success = false, message = "No active branch found." });

        try
        {
            var result = await signatoryApiClient.GetListAsync(branchId.Value, User.GetCompanyId());
            return Json(new { success = true, signatories = result.Signatories, candidates = result.Candidates, departments = result.Departments });
        }
        catch (HttpRequestException)
        {
            return Json(new { success = false, message = "The service is unreachable. Please try again." });
        }
    }

    /// <summary>
    /// Saves department-wise signatories (up to 3 slots per department).
    /// Form keys: userId_&lt;deptId&gt;_&lt;slot&gt;, signature_&lt;deptId&gt;_&lt;slot&gt;
    /// </summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    [RequestSizeLimit(16 * 1024 * 1024)]
    public async Task<IActionResult> SaveSignatoriesJson()
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return Json(new { success = false, message = "No active branch found." });

        var items = new List<LabDefaultSignatoryItem>();

        try
        {
            // Form keys are: userId_<deptId>_<slot>   e.g.  userId_3_1, userId_3_2
            foreach (var key in Request.Form.Keys)
            {
                if (!key.StartsWith("userId_")) continue;

                var tail = key["userId_".Length..];                   // "3_1"
                var parts = tail.Split('_');
                if (parts.Length != 2) continue;
                if (!int.TryParse(parts[0], out var deptId) || deptId <= 0) continue;
                if (!int.TryParse(parts[1], out var slot)   || slot is < 1 or > 3) continue;

                var raw = Request.Form[key].ToString();
                if (!int.TryParse(raw, out var userId) || userId <= 0) continue;  // slot left empty

                items.Add(new LabDefaultSignatoryItem
                {
                    DepartmentId  = deptId,
                    SlotNo        = slot,
                    UserId        = userId,
                    SignaturePath = await SaveSignatureAsync(
                        Request.Form.Files[$"signature_{deptId}_{slot}"])
                });
            }
        }
        catch (InvalidOperationException ex)
        {
            return Json(new { success = false, message = ex.Message });
        }

        try
        {
            var (saved, error) = await signatoryApiClient.SaveAsync(new LabDefaultSignatorySaveRequest
            {
                BranchId = branchId.Value,
                CompanyId = User.GetCompanyId(),
                UserId = User.GetUserId(),
                Items = items
            });

            if (error != null) return Json(new { success = false, message = error });

            try
            {
                await auditLogService.LogActivityAsync(
                    eventType: "Hospital Settings",
                    actionName: "LAB.ReportSignatoriesSaved",
                    description: $"Default lab report signatories configured ({saved} level(s)) for the branch.",
                    userId: User.GetUserId(),
                    branchId: branchId,
                    moduleCode: "LAB",
                    metadata: new { BranchId = branchId, Items = items });
            }
            catch { /* audit only */ }

            return Json(new
            {
                success = true,
                savedCount = saved,
                message = saved == 0
                    ? "No signatory configured. The report will fall back to the approval signatures."
                    : $"{saved} signatory level(s) saved."
            });
        }
        catch (HttpRequestException)
        {
            return Json(new { success = false, message = "The service is unreachable. Please try again." });
        }
    }

    [HttpGet]
    public async Task<IActionResult> Index()
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null)
        {
            TempData["Error"] = "No active branch found. Please select a branch first.";
            return RedirectToAction("Index", "Dashboard");
        }

        var branch = await dbContext.BranchMasters.FindAsync(branchId.Value);
        // Copy from Head Office (SQLScripts/2318) is offered only on a branch
        ViewBag.IsHeadOffice = branch?.IsHOBranch ?? false;
        ViewBag.HeadOfficeName = branch is null ? null : await dbContext.BranchMasters
            .Where(b => b.CompanyId == branch.CompanyId && b.IsHOBranch).Select(b => b.BranchName).FirstOrDefaultAsync();
        var settings = await dbContext.HospitalSettings
            .FirstOrDefaultAsync(x => x.BranchId == branchId.Value);

        if (settings is null)
        {
            var governmentIds = await GovernmentIdOptionsAsync();
            var empty = new HospitalSettingsViewModel
            {
                BranchId = branchId.Value,
                BranchName = branch?.BranchName ?? string.Empty,
                EnableAbha = governmentIds.Abha,
                EnableAyushmanBharat = governmentIds.AyushmanBharat,
                BillChangeApprovalRequired = await BillChangeApprovalForCompanyAsync(),
                PhoneApprovalRequired = await PhoneApprovalForCompanyAsync(),
                AllergyRuleApprovalRequired = await AllergyRuleApprovalForCompanyAsync()
            };
            return View(empty);
        }

        var model = MapToViewModel(settings, branch?.BranchName ?? string.Empty);
        model.PhoneApprovalRequired = await PhoneApprovalForCompanyAsync();
        model.AllergyRuleApprovalRequired = await AllergyRuleApprovalForCompanyAsync();
        return View(model);
    }

    /// <summary>
    /// Copy from Head Office (SQLScripts/2318): every Hospital Settings value of the head office onto the branch signed in
    /// to (not on the head office itself). The branch's previous values go to the audit log.
    /// </summary>
    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> CopyFromHeadOffice([FromServices] IHttpClientFactory httpFactory)
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) { TempData["Error"] = "No active branch found."; return RedirectToAction(nameof(Index)); }
        try
        {
            var http = httpFactory.CreateClient("EmrApi");
            var res = await http.PostAsJsonAsync("api/hospital-settings/copy-from-ho", new { targetBranchId = branchId.Value, userId = User.GetUserId() });
            System.Text.Json.JsonElement body = default;
            try { body = await res.Content.ReadFromJsonAsync<System.Text.Json.JsonElement>(); } catch (System.Text.Json.JsonException) { }
            var ok = res.IsSuccessStatusCode && body.ValueKind == System.Text.Json.JsonValueKind.Object
                     && body.TryGetProperty("success", out var sv) && sv.GetBoolean();
            if (!ok)
            {
                TempData["Error"] = body.ValueKind == System.Text.Json.JsonValueKind.Object && body.TryGetProperty("message", out var m)
                    ? m.GetString() : "The settings could not be copied - nothing was changed.";
                return RedirectToAction(nameof(Index));
            }
            var data = body.GetProperty("data");
            var source = data.TryGetProperty("sourceBranchName", out var sn) ? sn.GetString() : "Head Office";
            var previous = data.TryGetProperty("previousValuesJson", out var pv) && pv.ValueKind == System.Text.Json.JsonValueKind.String ? pv.GetString() : null;
            // the branch's previous values go into the metadata (no length limit), so they can be restored if needed
            await auditLogService.LogActivityAsync(
                eventType: "Update",
                actionName: "HospitalSettings.CopyFromHeadOffice",
                description: $"Hospital settings of branch {branchId} copied from {source} ({(data.TryGetProperty("columnsCopied", out var cc) ? cc.GetInt32() : 0)} settings). Previous values are in the metadata.",
                userId: User.GetUserId(),
                branchId: branchId,
                moduleCode: "SETTINGS",
                metadata: new { SourceBranch = source, PreviousValues = previous is null ? (System.Text.Json.JsonElement?)null : System.Text.Json.JsonDocument.Parse(previous).RootElement });
            TempData["Success"] = $"All settings copied from {source}. Review them and use Edit Settings for anything this branch needs different (address, contacts, logo).";
        }
        catch (HttpRequestException)
        {
            TempData["Error"] = "The API is not reachable - nothing was copied.";
        }
        return RedirectToAction(nameof(Index));
    }

    [HttpGet]
    public async Task<IActionResult> Edit()
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null)
        {
            TempData["Error"] = "No active branch found.";
            return RedirectToAction("Index", "Dashboard");
        }

        var branch = await dbContext.BranchMasters.FindAsync(branchId.Value);
        var settings = await dbContext.HospitalSettings
            .FirstOrDefaultAsync(x => x.BranchId == branchId.Value);

        if (settings is null)
        {
            var governmentIds = await GovernmentIdOptionsAsync();
            return View(new HospitalSettingsViewModel
            {
                BranchId = branchId.Value,
                BranchName = branch?.BranchName ?? string.Empty,
                EnableAbha = governmentIds.Abha,
                EnableAyushmanBharat = governmentIds.AyushmanBharat,
                BillChangeApprovalRequired = await BillChangeApprovalForCompanyAsync(),
                PhoneApprovalRequired = await PhoneApprovalForCompanyAsync(),
                AllergyRuleApprovalRequired = await AllergyRuleApprovalForCompanyAsync(),
                IsActive = true
            });
        }

        var editModel = MapToViewModel(settings, branch?.BranchName ?? string.Empty);
        editModel.PhoneApprovalRequired = await PhoneApprovalForCompanyAsync();
        editModel.AllergyRuleApprovalRequired = await AllergyRuleApprovalForCompanyAsync();
        return View(editModel);
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Edit(HospitalSettingsViewModel model)
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null)
            return RedirectToAction("Index", "Dashboard");

        // Ensure the model is always tied to the session branch (no tampering)
        model.BranchId = branchId.Value;

        ValidateLogoFile(model);
        ValidateNablLogos(model);
        model.DoctorIpComputeMode = string.IsNullOrWhiteSpace(model.DoctorIpComputeMode) ? "Manual" : model.DoctorIpComputeMode;
        if (model.DoctorIpComputeMode != "Manual" && !TimeSpan.TryParse(model.DoctorIpAutoRunTime, out _))
            ModelState.AddModelError(nameof(model.DoctorIpAutoRunTime), "Enter the scheduled time for the automatic Doctor IP commission run.");
        model.AgentIpComputeMode = string.IsNullOrWhiteSpace(model.AgentIpComputeMode) ? "Manual" : model.AgentIpComputeMode;
        if (model.AgentIpComputeMode != "Manual" && !TimeSpan.TryParse(model.AgentIpAutoRunTime, out _))
            ModelState.AddModelError(nameof(model.AgentIpAutoRunTime), "Enter the scheduled time for the automatic franchise commission run.");

        if (!ModelState.IsValid)
        {
            var br = await dbContext.BranchMasters.FindAsync(branchId.Value);
            model.BranchName = br?.BranchName ?? string.Empty;
            return View(model);
        }

        var userId = User.GetUserId();
        var existing = await dbContext.HospitalSettings
            .FirstOrDefaultAsync(x => x.BranchId == branchId.Value);

        if (existing is null)
        {
            var entity = MapToEntity(model, userId, User.GetCompanyId());
            entity.LogoPath = await SaveLogoFileAsync(model.LogoFile, entity.LogoPath);
            entity.NablLogoPath1 = await SaveNablLogoAsync(model.NablLogoFile1, null, false);
            entity.NablLogoPath2 = await SaveNablLogoAsync(model.NablLogoFile2, null, false);
            dbContext.HospitalSettings.Add(entity);

            await dbContext.SaveChangesAsync();
            await SaveGovernmentIdOptionsForCompanyAsync(model);
            await SaveBillChangeApprovalForCompanyAsync(model);
            await SavePhoneApprovalForCompanyAsync(model);
            await SaveAllergyRuleApprovalForCompanyAsync(model);
            await auditLogService.LogAsync("Create", "HospitalSettings",
                $"Hospital settings created for branch {branchId}", userId, branchId);
            TempData["Success"] = "Hospital settings saved successfully.";
        }
        else
        {
            existing.HospitalName = model.HospitalName;
            existing.HospitalType = model.HospitalType;
            existing.RegistrationNumber = model.RegistrationNumber;
            existing.Address = model.Address;
            existing.ContactNumber1 = model.ContactNumber1;
            existing.ContactNumber2 = model.ContactNumber2;
            existing.EmergencyNumber = model.EmergencyNumber;
            existing.EmailAddress = model.EmailAddress;
            existing.Website = model.Website;
            existing.GSTCode = model.GSTCode;
            existing.LogoPath = await SaveLogoFileAsync(model.LogoFile, existing.LogoPath);
            existing.NablLogoPath1 = await SaveNablLogoAsync(model.NablLogoFile1, existing.NablLogoPath1, model.RemoveNablLogo1);
            existing.NablLogoPath2 = await SaveNablLogoAsync(model.NablLogoFile2, existing.NablLogoPath2, model.RemoveNablLogo2);
            existing.NabhStatus = model.NabhStatus;
            existing.NabhCertificateNo = model.NabhCertificateNo;
            existing.RohiniId = model.RohiniId?.Trim();
            existing.ClinicalEstRegNo = model.ClinicalEstRegNo?.Trim();
            existing.HospitalPan = model.HospitalPan?.Trim().ToUpperInvariant();
            existing.NabhValidFrom = DateTime.TryParse(model.NabhValidFrom, out var nvf) ? nvf : null;
            existing.NabhValidTo = DateTime.TryParse(model.NabhValidTo, out var nvt) ? nvt : null;
            existing.IsTeachingHospital = model.IsTeachingHospital;
            existing.CheckInTime = TimeSpan.TryParse(model.CheckInTime, out var cin) ? cin : null;
            existing.CheckOutTime = TimeSpan.TryParse(model.CheckOutTime, out var cout) ? cout : null;
            existing.OpdRegistrationValidityDays = model.OpdRegistrationValidityDays;
            existing.OpdRegistrationChargesNotRequired = model.OpdRegistrationChargesNotRequired;
            existing.OpdBillPrintPageSize = model.OpdBillPrintPageSize is "A5L" or "A4H" ? model.OpdBillPrintPageSize : "A4";
            existing.GlobalPatientSearchRequired = model.GlobalPatientSearchRequired;
            existing.EnableAbha = model.EnableAbha;
            existing.EnableAyushmanBharat = model.EnableAyushmanBharat;
            existing.EmailNotificationRequired = model.EmailNotificationRequired;
            existing.LabEmailNotificationRequired = model.LabEmailNotificationRequired;
            existing.IsSampleCollectionMandatory = model.IsSampleCollectionMandatory;
            existing.BarcodeGenerateAtBilling = model.BarcodeGenerateAtBilling;
            existing.B2BBarcodeSeparateSequence = model.B2BBarcodeSeparateSequence;
            existing.EnableAiBillingFeatures = model.EnableAiBillingFeatures;
            EMR.Web.Services.AiBillingFeatures.Invalidate(HttpContext.RequestServices.GetRequiredService<Microsoft.Extensions.Caching.Memory.IMemoryCache>(), existing.BranchId);
            existing.EnableAskAiFeatures = model.EnableAskAiFeatures;
            existing.EnableDoctorAiAssistant = model.EnableDoctorAiAssistant;
            existing.DoctorAiEngine = model.DoctorAiEngine == "LITE" ? "LITE" : "FULL";
            EMR.Web.Services.AskAiFeatures.Invalidate(HttpContext.RequestServices.GetRequiredService<Microsoft.Extensions.Caching.Memory.IMemoryCache>(), existing.BranchId);
            existing.TokenGenerateOnDuePayment = model.TokenGenerateOnDuePayment;
            existing.LabReportEmailNotificationRequired = model.LabReportEmailNotificationRequired;
            existing.PathologistApprovalRequired = model.PathologistApprovalRequired;
            existing.ShowLabReportPrintOnList = model.ShowLabReportPrintOnList;
            existing.CriticalValueCommunicationRequired = model.CriticalValueCommunicationRequired;
            existing.CriticalValueInformMinutes = model.CriticalValueInformMinutes;
            existing.LabB2CBillPrintHeaderRequired = model.LabB2CBillPrintHeaderRequired;
            existing.LabBillPrintPageSize = model.LabBillPrintPageSize is "A5L" or "A4H" ? model.LabBillPrintPageSize : "A4";
            existing.LabB2CReportPrintHeaderRequired = model.LabB2CReportPrintHeaderRequired;
            existing.LabReportConditionsPrintRequired = model.LabReportConditionsPrintRequired;
            existing.DoctorIpComputeMode = model.DoctorIpComputeMode;
            existing.DoctorIpIncludeUnpaidBills = model.DoctorIpIncludeUnpaidBills;
            existing.AgentIpCommissionAfterDiscount = model.AgentIpCommissionAfterDiscount;
            existing.NoDoctorIpIfAgentIp = model.NoDoctorIpIfAgentIp;
            existing.AgentIpComputeMode = model.AgentIpComputeMode;
            existing.AgentIpAutoRunTime = model.AgentIpComputeMode != "Manual" && TimeSpan.TryParse(model.AgentIpAutoRunTime, out var agRun) ? agRun : null;
            existing.MembershipCardNoPrefix = string.IsNullOrWhiteSpace(model.MembershipCardNoPrefix) ? "MC" : model.MembershipCardNoPrefix.Trim().ToUpperInvariant();
            existing.MembershipCardWhatsAppRequired = model.MembershipCardWhatsAppRequired;
            existing.MembershipCardEmailRequired = model.MembershipCardEmailRequired;
            existing.MembershipCardAutoSendOnIssue = model.MembershipCardAutoSendOnIssue;
            existing.MembershipRenewalWindowDays = model.MembershipRenewalWindowDays;
            existing.MembershipDiscountWithManualDiscount = model.MembershipDiscountWithManualDiscount;
            existing.MembershipRedeemOtpRequired = model.MembershipRedeemOtpRequired;
            existing.MembershipPointsExpiryTime = TimeSpan.TryParse(model.MembershipPointsExpiryTime, out var expAt) ? expAt : new TimeSpan(1, 0, 0);
            existing.MembershipRenewalReminderEnabled = model.MembershipRenewalReminderEnabled;
            existing.MembershipRenewalReminderDays = NormalizeReminderDays(model.MembershipRenewalReminderDays);
            existing.MembershipRenewalReminderTime = TimeSpan.TryParse(model.MembershipRenewalReminderTime, out var remAt) ? remAt : new TimeSpan(10, 0, 0);
            existing.MembershipRenewalReminderTemplate = string.IsNullOrWhiteSpace(model.MembershipRenewalReminderTemplate) ? HospitalSettings.DefaultMembershipRenewalReminderMessage : model.MembershipRenewalReminderTemplate.Trim();
            existing.MembershipCardMessageTemplate = string.IsNullOrWhiteSpace(model.MembershipCardMessageTemplate) ? HospitalSettings.DefaultMembershipCardMessage : model.MembershipCardMessageTemplate.Trim();
            existing.DoctorIpAutoRunTime = model.DoctorIpComputeMode != "Manual" && TimeSpan.TryParse(model.DoctorIpAutoRunTime, out var ipRun) ? ipRun : null;
            existing.LabPatientPortalRequired = model.LabPatientPortalRequired;
            existing.IsPhlebotomistAppRequired = model.IsPhlebotomistAppRequired;
            existing.ShowSamplesWithPhlebotomist = model.ShowSamplesWithPhlebotomist;   // SQLScripts/2731
            existing.AllowPrintLabReportInDue = model.AllowPrintLabReportInDue;   // SQLScripts/2464
            existing.IsLabSerialNoReq = model.IsLabSerialNoReq;                   // SQLScripts/2513
            existing.LabReportCustomPrint = model.LabReportCustomPrint;           // SQLScripts/2635
            existing.DoctorEmailPhoneMandatory = model.DoctorEmailPhoneMandatory; // SQLScripts/2678
            existing.OpdFollowUpNotificationRequired = model.OpdFollowUpNotificationRequired;
            existing.OpdCertificateNotificationRequired = model.OpdCertificateNotificationRequired;
            existing.ShowQrOnB2BInvoice = model.ShowQrOnB2BInvoice;   // SQLScripts/2452
            existing.DayClosingBlockBilling = model.DayClosingBlockBilling;
            existing.DayClosingAllowSelfVerify = model.DayClosingAllowSelfVerify;
            existing.DayClosingLoginReminder = model.DayClosingLoginReminder;
            existing.PharmacyEnabled = model.PharmacyEnabled;
            existing.PharmacyName = model.PharmacyName;
            existing.PharmacyDrugLicence20B = model.PharmacyDrugLicence20B;
            existing.PharmacyDrugLicence20BValidTo = model.PharmacyDrugLicence20BValidTo;
            existing.PharmacyDrugLicence21B = model.PharmacyDrugLicence21B;
            existing.PharmacyDrugLicence21BValidTo = model.PharmacyDrugLicence21BValidTo;
            existing.PharmacyGstin = string.IsNullOrWhiteSpace(model.PharmacyGstin) ? null : model.PharmacyGstin.Trim().ToUpperInvariant();
            existing.PharmacistName = model.PharmacistName;
            existing.PharmacistRegNo = model.PharmacistRegNo;
            existing.PharmacyNdpsLicenceNo = model.PharmacyNdpsLicenceNo;
            existing.PharmacyContactNo = model.PharmacyContactNo;
            existing.PharmacyAllowNegativeStock = model.PharmacyAllowNegativeStock;
            existing.PharmacyMinShelfLifeSaleDays = model.PharmacyMinShelfLifeSaleDays;
            existing.PharmacyMinShelfLifeIpdDays = model.PharmacyMinShelfLifeIpdDays;
            existing.PharmacyMinShelfLifeGrnDays = model.PharmacyMinShelfLifeGrnDays;
            existing.PharmacyNearExpiryAlertDays = model.PharmacyNearExpiryAlertDays;
            existing.PharmacySaleReturnDays = model.PharmacySaleReturnDays;
            existing.PharmacyLooseReturnAllowed = model.PharmacyLooseReturnAllowed;
            existing.PharmacyMaxManualDiscountPercent = model.PharmacyMaxManualDiscountPercent;
            existing.PharmacyIpdGstExempt = model.PharmacyIpdGstExempt;
            existing.PharmacyBlockDischargeOnPendingIndent = model.PharmacyBlockDischargeOnPendingIndent;
            existing.PharmacyTtoBillingMode = model.PharmacyTtoBillingMode == "SALE" ? "SALE" : "IPD";
            // IPD (SQLScripts/2422)
            existing.IpdNumberPrefix = string.IsNullOrWhiteSpace(model.IpdNumberPrefix) ? "IP" : model.IpdNumberPrefix.Trim().ToUpperInvariant();
            existing.IpdNumberResetYearly = model.IpdNumberResetYearly;
            existing.IpdBedChargeMode = (model.IpdBedChargeMode is "HOURLY24" or "CHECKINOUT" ? model.IpdBedChargeMode : "CALENDAR");
            existing.IpdDischargeGraceHour = Math.Clamp(model.IpdDischargeGraceHour, 0, 23);
            existing.IpdHourlyGraceHours = Math.Clamp(model.IpdHourlyGraceHours, 0, 12);
            existing.IpdDefaultTariffCategoryId = model.IpdDefaultTariffCategoryId is > 0 ? model.IpdDefaultTariffCategoryId : null;
            existing.IpdRoomGstThreshold = Math.Max(0, model.IpdRoomGstThreshold);
            existing.IpdMinAdvanceDays = Math.Clamp(model.IpdMinAdvanceDays, 0, 60);
            existing.IpdDepositAlertPercent = Math.Clamp(model.IpdDepositAlertPercent, 10, 100);
            existing.IpdEstimateValidityDays = Math.Clamp(model.IpdEstimateValidityDays, 1, 90);
            existing.IpdDefaultDischargeHour = Math.Clamp(model.IpdDefaultDischargeHour, 0, 23);
            existing.IpdBlockWardGenderMismatch = model.IpdBlockWardGenderMismatch;
            existing.IpdConsentRequired = model.IpdConsentRequired;
            existing.IpdReleaseBedTo = model.IpdReleaseBedTo == "AVAILABLE" ? "AVAILABLE" : "CLEANING";
            existing.IpdReservationHoldHours = Math.Clamp(model.IpdReservationHoldHours, 1, 168);
            existing.IpdGatePassStaleBillCheck = model.IpdGatePassStaleBillCheck;   // SQLScripts/2643
            existing.TpaIntimationHours = Math.Clamp(model.TpaIntimationHours, 1, 168);   // SQLScripts/2693
            existing.TpaPreAuthSlaMinutes = Math.Clamp(model.TpaPreAuthSlaMinutes, 15, 1440);
            existing.TpaFinalSlaMinutes = Math.Clamp(model.TpaFinalSlaMinutes, 15, 1440);
            existing.TpaClaimSubmitDays = Math.Clamp(model.TpaClaimSubmitDays, 1, 180);
            existing.TpaQueryReplyDays = Math.Clamp(model.TpaQueryReplyDays, 1, 60);
            existing.TpaWarnPercent = Math.Clamp(model.TpaWarnPercent, 50, 100);
            existing.TpaPreAuthChecks = model.TpaPreAuthChecks;
            existing.TpaRedFlagCheck = model.TpaRedFlagCheck;
            existing.TpaNonPayableCheck = model.TpaNonPayableCheck;   // 2697
            existing.TpaRoomProportionate = model.TpaRoomProportionate;   // 2697
            existing.TpaApprovalHeads = model.TpaApprovalHeads;   // 2697
            existing.TpaImplants = model.TpaImplants;   // 2697
            existing.TpaDoctorQuery = model.TpaDoctorQuery;   // 2697
            existing.TpaSentLog = model.TpaSentLog;   // 2697
            existing.TpaPrints = model.TpaPrints;   // 2697
            existing.TpaRemittanceUpload = model.TpaRemittanceUpload;   // 2697
            existing.TpaMouLedger = model.TpaMouLedger;   // 2698
            existing.TpaSecondaryPayer = model.TpaSecondaryPayer;   // 2698
            existing.TpaDoctorFeeAdjust = model.TpaDoctorFeeAdjust;   // 2698
            existing.TpaClaimReopen = model.TpaClaimReopen;   // 2698
            existing.TpaPatientWhatsApp = model.TpaPatientWhatsApp;   // 2698
            existing.TpaStatusChip = model.TpaStatusChip;   // 2698
            existing.TpaClaimPdf = model.TpaClaimPdf;   // 2698
            existing.TpaDayCareCycles = model.TpaDayCareCycles;   // 2698
            existing.PharmacyRoundOffBill = model.PharmacyRoundOffBill;
            existing.PharmacyBillPrintFormat = model.PharmacyBillPrintFormat is "A5" or "80MM" ? model.PharmacyBillPrintFormat : "A4";
            existing.PharmacyBillNotificationRequired = model.PharmacyBillNotificationRequired;
            existing.PharmacyGrnNotRequired = model.PharmacyGrnNotRequired;
            existing.PharmacyAutoReorderEnabled = model.PharmacyAutoReorderEnabled;
            existing.PharmacyAutoIndentEnabled = model.PharmacyAutoIndentEnabled;
            existing.PharmacyReorderSalesDays = Math.Clamp(model.PharmacyReorderSalesDays, 1, 180);
            existing.PharmacyReorderSafetyDays = Math.Clamp(model.PharmacyReorderSafetyDays, 0, 60);
            existing.PharmacyReorderCoverDays = Math.Clamp(model.PharmacyReorderCoverDays, 1, 120);
            existing.PharmacySchemeAutoApply = model.PharmacySchemeAutoApply;
            existing.PharmacyGs1ScanEnabled = model.PharmacyGs1ScanEnabled;
            existing.PharmacyCountBlind = model.PharmacyCountBlind;
            existing.PharmacyCountRecountPercent = Math.Clamp(model.PharmacyCountRecountPercent, 0m, 100m);
            existing.PharmacyCycleCountDays = Math.Clamp(model.PharmacyCycleCountDays, 1, 365);
            existing.PharmacyAbcAPercent = Math.Clamp(model.PharmacyAbcAPercent, 1m, 99m);
            existing.PharmacyAbcBPercent = Math.Clamp(model.PharmacyAbcBPercent, 1m, 99m);
            existing.PharmacySlowMovingDays = Math.Clamp(model.PharmacySlowMovingDays, 7, 365);
            existing.PharmacyDeadStockDays = Math.Clamp(model.PharmacyDeadStockDays, 30, 730);
            existing.PharmacySplitPaymentEnabled = model.PharmacySplitPaymentEnabled;
            existing.PharmacySubstituteSuggest = model.PharmacySubstituteSuggest;
            existing.PharmacyRxLinkEnabled = model.PharmacyRxLinkEnabled;
            existing.PharmacyClinicalChecksEnabled = model.PharmacyClinicalChecksEnabled;
            existing.PharmacyMajorInteractionBlock = model.PharmacyMajorInteractionBlock;
            existing.PharmacyRefillReminderEnabled = model.PharmacyRefillReminderEnabled;
            existing.PharmacyRefillReminderDaysBefore = Math.Clamp(model.PharmacyRefillReminderDaysBefore, 0, 15);
            existing.PharmacyLoyaltyEnabled = model.PharmacyLoyaltyEnabled;
            existing.PharmacyLoyaltyEarnPer100 = Math.Clamp(model.PharmacyLoyaltyEarnPer100, 0m, 100m);
            existing.PharmacyLoyaltyPointValue = Math.Clamp(model.PharmacyLoyaltyPointValue, 0m, 100m);
            existing.PharmacyLoyaltyMinRedeem = Math.Clamp(model.PharmacyLoyaltyMinRedeem, 0, 100000);
            existing.PharmacyLoyaltyMaxRedeemPercent = Math.Clamp(model.PharmacyLoyaltyMaxRedeemPercent, 0m, 100m);
            existing.PharmacyLoyaltyExpiryDays = Math.Clamp(model.PharmacyLoyaltyExpiryDays, 0, 3650);
            existing.PharmacyLoyaltyType = model.PharmacyLoyaltyType == "DISCOUNT" ? "DISCOUNT" : "POINTS";
            existing.PharmacyLoyaltyDiscountPercent = Math.Clamp(model.PharmacyLoyaltyDiscountPercent, 0m, 100m);
            existing.PharmacyLoyaltyEarnPercent = Math.Clamp(model.PharmacyLoyaltyEarnPercent, 0m, 100m);
            existing.PharmacyLoyaltyEarnBasis = model.PharmacyLoyaltyEarnBasis == "DISCOUNTABLE" ? "DISCOUNTABLE" : "NET";
            existing.PharmacyLoyaltyMinBillToEarn = Math.Clamp(model.PharmacyLoyaltyMinBillToEarn, 0m, 1000000m);
            existing.PharmacyLoyaltyMaxEarnPerBill = Math.Clamp(model.PharmacyLoyaltyMaxEarnPerBill, 0m, 1000000m);
            existing.PharmacyLoyaltyEarnOnRedeemBill = model.PharmacyLoyaltyEarnOnRedeemBill;
            existing.PharmacyLoyaltyLockInDays = Math.Clamp(model.PharmacyLoyaltyLockInDays, 0, 90);
            existing.PharmacyLoyaltyMinBillToRedeem = Math.Clamp(model.PharmacyLoyaltyMinBillToRedeem, 0m, 1000000m);
            existing.PharmacyLoyaltyRedeemOtp = model.PharmacyLoyaltyRedeemOtp;
            existing.PharmacyLoyaltyWalkinByMobile = model.PharmacyLoyaltyWalkinByMobile;
            existing.PharmacyLoyaltyNotifyWhatsApp = model.PharmacyLoyaltyNotifyWhatsApp;
            existing.PharmacyLoyaltyExpiryReminderDays = Math.Clamp(model.PharmacyLoyaltyExpiryReminderDays, 0, 60);
            existing.LoginRetryCount = model.LoginRetryCount;
            existing.LoginAlertCount = model.LoginAlertCount;
            existing.WbhsEmpanelmentCode = CleanCode(model.WbhsEmpanelmentCode);
            existing.PndtRegistrationNo = string.IsNullOrWhiteSpace(model.PndtRegistrationNo) ? null : model.PndtRegistrationNo.Trim();
            existing.IsActive = model.IsActive;
            existing.LastModifiedDate = DateTime.Now;
            existing.LastModifiedBy = userId;

            await dbContext.SaveChangesAsync();
            await SaveGovernmentIdOptionsForCompanyAsync(model);
            await SaveBillChangeApprovalForCompanyAsync(model);
            await SavePhoneApprovalForCompanyAsync(model);
            await SaveAllergyRuleApprovalForCompanyAsync(model);
            await auditLogService.LogAsync("Update", "HospitalSettings",
                $"Hospital settings updated for branch {branchId}", userId, branchId);
            TempData["Success"] = "Hospital settings updated successfully.";
        }

        return RedirectToAction(nameof(Index));
    }

    // ── Helpers ────────────────────────────────────────────────────────────

    private Task<EMR.Web.Services.GovernmentIdOptions> GovernmentIdOptionsAsync() =>
        HttpContext.RequestServices.GetRequiredService<EMR.Web.Services.IGovernmentIdFeatures>().GetAsync(HttpContext);

    // Bill change approval is one setting for all branches of the company (SQLScripts/2382)
    private async Task<bool> BillChangeApprovalForCompanyAsync()
    {
        var companyId = User.GetCompanyId();
        return await dbContext.HospitalSettings.Where(s => s.CompanyId == companyId)
            .Select(s => (bool?)s.BillChangeApprovalRequired).FirstOrDefaultAsync() ?? true;
    }

    private async Task SaveBillChangeApprovalForCompanyAsync(HospitalSettingsViewModel model)
    {
        var companyId = User.GetCompanyId();
        await dbContext.HospitalSettings.Where(s => s.CompanyId == companyId).ExecuteUpdateAsync(u => u
            .SetProperty(s => s.BillChangeApprovalRequired, model.BillChangeApprovalRequired));
    }

    // Phone approval for the Phlebotomist / Marketing app is one setting for all branches of the company
    // (PhleboSettings.RequireDeviceApproval, SQLScripts/2646). Until 2646 is run the screen shows "Yes" and saving it does nothing.
    private async Task<bool> PhoneApprovalForCompanyAsync()
    {
        const string sql = """
            IF COL_LENGTH('dbo.PhleboSettings', 'RequireDeviceApproval') IS NULL
                SELECT CAST(1 AS BIT);
            ELSE
                EXEC sys.sp_executesql N'SELECT ISNULL((SELECT RequireDeviceApproval FROM dbo.PhleboSettings WHERE CompanyId = @c), CAST(1 AS BIT));',
                     N'@c INT', @c = @CompanyId;
            """;
        var con = dbContext.Database.GetDbConnection();
        var opened = con.State != System.Data.ConnectionState.Open;
        if (opened) await con.OpenAsync();
        try
        {
            await using var cmd = con.CreateCommand();
            cmd.CommandText = sql;
            cmd.Transaction = dbContext.Database.CurrentTransaction?.GetDbTransaction();
            var p = cmd.CreateParameter();
            p.ParameterName = "@CompanyId";
            p.Value = User.GetCompanyId();
            cmd.Parameters.Add(p);
            return await cmd.ExecuteScalarAsync() is not bool b || b;
        }
        finally
        {
            if (opened) await con.CloseAsync();
        }
    }

    // Turning approval off also approves the phones waiting now; a phone the office revoked stays blocked
    private async Task SavePhoneApprovalForCompanyAsync(HospitalSettingsViewModel model)
    {
        var before = await PhoneApprovalForCompanyAsync();
        if (before == model.PhoneApprovalRequired) return;
        await dbContext.Database.ExecuteSqlRawAsync("""
            IF COL_LENGTH('dbo.PhleboSettings', 'RequireDeviceApproval') IS NOT NULL
                EXEC sys.sp_executesql N'
                    IF NOT EXISTS (SELECT 1 FROM dbo.PhleboSettings WHERE CompanyId = @c) INSERT dbo.PhleboSettings (CompanyId) VALUES (@c);
                    UPDATE dbo.PhleboSettings SET RequireDeviceApproval = @r, ModifiedBy = @u, ModifiedDate = GETDATE() WHERE CompanyId = @c;
                    IF @r = 0
                        UPDATE dbo.PhleboDevice SET Status = ''APPROVED'', ApprovedDate = GETDATE() WHERE CompanyId = @c AND Status = ''PENDING'';
                    -- approval on: one approved phone per user, the most recently used (SQLScripts/2669)
                    IF @r = 1 AND OBJECT_ID(''dbo.usp_Phlebo_Device_OneApprovedPerUser'', ''P'') IS NOT NULL
                        EXEC dbo.usp_Phlebo_Device_OneApprovedPerUser @CompanyId = @c;',
                     N'@c INT, @r BIT, @u INT', @c = {0}, @r = {1}, @u = {2};
            """, User.GetCompanyId(), model.PhoneApprovalRequired, User.GetUserId());
        await auditLogService.LogAsync("Update", "HospitalSettings",
            $"Phone approval for the phlebotomist app turned {(model.PhoneApprovalRequired ? "on" : "off")}", User.GetUserId(), User.GetCurrentBranchId());
    }

    // Allergy rule set approval is one setting for all branches of the company (SQLScripts/2710)
    private Task<bool> AllergyRuleApprovalForCompanyAsync() =>
        dbContext.Database.SqlQueryRaw<bool>("SELECT dbo.ufn_Lab_AllergyApprovalRequired({0}) AS Value", User.GetCompanyId()).SingleAsync();

    private async Task SaveAllergyRuleApprovalForCompanyAsync(HospitalSettingsViewModel model)
    {
        var before = await AllergyRuleApprovalForCompanyAsync();
        await dbContext.Database.ExecuteSqlRawAsync("""
            UPDATE h SET AllergyRuleApprovalRequired = {1} FROM dbo.HospitalSettings h JOIN dbo.Branchmaster b ON b.BranchID = h.BranchID
             WHERE b.CompanyId = {0} AND h.AllergyRuleApprovalRequired <> {1};
            """, User.GetCompanyId(), model.AllergyRuleApprovalRequired);
        if (before != model.AllergyRuleApprovalRequired)
            await auditLogService.LogAsync("Update", "HospitalSettings",
                $"Allergy rule set approval turned {(model.AllergyRuleApprovalRequired ? "on" : "off")}", User.GetUserId(), User.GetCurrentBranchId());
    }

    // ABHA / Ayushman Bharat are one setting for all branches of the company (SQLScripts/2355)
    private async Task SaveGovernmentIdOptionsForCompanyAsync(HospitalSettingsViewModel model)
    {
        var companyId = User.GetCompanyId();
        await dbContext.HospitalSettings.Where(s => s.CompanyId == companyId).ExecuteUpdateAsync(u => u
            .SetProperty(s => s.EnableAbha, model.EnableAbha)
            .SetProperty(s => s.EnableAyushmanBharat, model.EnableAyushmanBharat));
        EMR.Web.Services.GovernmentIdFeatures.Invalidate(
            HttpContext.RequestServices.GetRequiredService<Microsoft.Extensions.Caching.Memory.IMemoryCache>(), companyId);
    }

    private static HospitalSettingsViewModel MapToViewModel(HospitalSettings s, string branchName) =>
        new()
        {
            Id = s.Id,
            BranchId = s.BranchId,
            BranchName = branchName,
            HospitalName = s.HospitalName,
            HospitalType = s.HospitalType,
            RegistrationNumber = s.RegistrationNumber,
            Address = s.Address,
            ContactNumber1 = s.ContactNumber1,
            ContactNumber2 = s.ContactNumber2,
            EmergencyNumber = s.EmergencyNumber,
            EmailAddress = s.EmailAddress,
            Website = s.Website,
            GSTCode = s.GSTCode,
            LogoPath = s.LogoPath,
            NablLogoPath1 = s.NablLogoPath1,
            NablLogoPath2 = s.NablLogoPath2,
            NabhStatus = s.NabhStatus,
            NabhCertificateNo = s.NabhCertificateNo,
            RohiniId = s.RohiniId,
            ClinicalEstRegNo = s.ClinicalEstRegNo,
            HospitalPan = s.HospitalPan,
            NabhValidFrom = s.NabhValidFrom?.ToString("yyyy-MM-dd"),
            NabhValidTo = s.NabhValidTo?.ToString("yyyy-MM-dd"),
            IsTeachingHospital = s.IsTeachingHospital,
            CheckInTime = s.CheckInTime.HasValue
                ? s.CheckInTime.Value.ToString(@"hh\:mm") : null,
            CheckOutTime = s.CheckOutTime.HasValue
                ? s.CheckOutTime.Value.ToString(@"hh\:mm") : null,
            OpdRegistrationValidityDays = s.OpdRegistrationValidityDays,
            OpdRegistrationChargesNotRequired = s.OpdRegistrationChargesNotRequired,
            OpdBillPrintPageSize = s.OpdBillPrintPageSize is "A5L" or "A4H" ? s.OpdBillPrintPageSize : "A4",
            GlobalPatientSearchRequired = s.GlobalPatientSearchRequired,
            EnableAbha = s.EnableAbha,
            EnableAyushmanBharat = s.EnableAyushmanBharat,
            BillChangeApprovalRequired = s.BillChangeApprovalRequired,
            EmailNotificationRequired = s.EmailNotificationRequired,
            LabEmailNotificationRequired = s.LabEmailNotificationRequired,
            IsSampleCollectionMandatory = s.IsSampleCollectionMandatory,
            BarcodeGenerateAtBilling = s.BarcodeGenerateAtBilling,
            B2BBarcodeSeparateSequence = s.B2BBarcodeSeparateSequence,
            EnableAiBillingFeatures = s.EnableAiBillingFeatures,
            EnableAskAiFeatures = s.EnableAskAiFeatures,
            EnableDoctorAiAssistant = s.EnableDoctorAiAssistant,
            DoctorAiEngine = s.DoctorAiEngine == "LITE" ? "LITE" : "FULL",
            TokenGenerateOnDuePayment = s.TokenGenerateOnDuePayment,
            LabReportEmailNotificationRequired = s.LabReportEmailNotificationRequired,
            PathologistApprovalRequired = s.PathologistApprovalRequired,
            ShowLabReportPrintOnList = s.ShowLabReportPrintOnList,
            CriticalValueCommunicationRequired = s.CriticalValueCommunicationRequired,
            CriticalValueInformMinutes = s.CriticalValueInformMinutes,
            LabB2CBillPrintHeaderRequired = s.LabB2CBillPrintHeaderRequired,
            LabBillPrintPageSize = s.LabBillPrintPageSize is "A5L" or "A4H" ? s.LabBillPrintPageSize : "A4",
            LabB2CReportPrintHeaderRequired = s.LabB2CReportPrintHeaderRequired,
            LabReportConditionsPrintRequired = s.LabReportConditionsPrintRequired,
            DoctorIpComputeMode = string.IsNullOrWhiteSpace(s.DoctorIpComputeMode) ? "Manual" : s.DoctorIpComputeMode,
            DoctorIpIncludeUnpaidBills = s.DoctorIpIncludeUnpaidBills,
            AgentIpCommissionAfterDiscount = s.AgentIpCommissionAfterDiscount,
            NoDoctorIpIfAgentIp = s.NoDoctorIpIfAgentIp,
            AgentIpComputeMode = string.IsNullOrWhiteSpace(s.AgentIpComputeMode) ? "Manual" : s.AgentIpComputeMode,
            AgentIpAutoRunTime = s.AgentIpAutoRunTime.HasValue ? s.AgentIpAutoRunTime.Value.ToString(@"hh\:mm") : null,
            MembershipCardNoPrefix = string.IsNullOrWhiteSpace(s.MembershipCardNoPrefix) ? "MC" : s.MembershipCardNoPrefix,
            MembershipCardWhatsAppRequired = s.MembershipCardWhatsAppRequired,
            MembershipCardEmailRequired = s.MembershipCardEmailRequired,
            MembershipCardAutoSendOnIssue = s.MembershipCardAutoSendOnIssue,
            MembershipRenewalWindowDays = s.MembershipRenewalWindowDays,
            MembershipDiscountWithManualDiscount = s.MembershipDiscountWithManualDiscount,
            MembershipRedeemOtpRequired = s.MembershipRedeemOtpRequired,
            MembershipPointsExpiryTime = s.MembershipPointsExpiryTime.ToString(@"hh\:mm"),
            MembershipRenewalReminderEnabled = s.MembershipRenewalReminderEnabled,
            MembershipRenewalReminderDays = s.MembershipRenewalReminderDays,
            MembershipRenewalReminderTime = s.MembershipRenewalReminderTime.ToString(@"hh\:mm"),
            MembershipRenewalReminderTemplate = s.MembershipRenewalReminderTemplate,
            MembershipCardMessageTemplate = s.MembershipCardMessageTemplate,
            DoctorIpAutoRunTime = s.DoctorIpAutoRunTime.HasValue ? s.DoctorIpAutoRunTime.Value.ToString(@"hh\:mm") : null,
            LabPatientPortalRequired = s.LabPatientPortalRequired,
            IsPhlebotomistAppRequired = s.IsPhlebotomistAppRequired,
            ShowSamplesWithPhlebotomist = s.ShowSamplesWithPhlebotomist,
            AllowPrintLabReportInDue = s.AllowPrintLabReportInDue,
            IsLabSerialNoReq = s.IsLabSerialNoReq,
            LabReportCustomPrint = s.LabReportCustomPrint,
            DoctorEmailPhoneMandatory = s.DoctorEmailPhoneMandatory,
            OpdFollowUpNotificationRequired = s.OpdFollowUpNotificationRequired,
            OpdCertificateNotificationRequired = s.OpdCertificateNotificationRequired,
            ShowQrOnB2BInvoice = s.ShowQrOnB2BInvoice,
            DayClosingBlockBilling = s.DayClosingBlockBilling,
            DayClosingAllowSelfVerify = s.DayClosingAllowSelfVerify,
            DayClosingLoginReminder = s.DayClosingLoginReminder,
            PharmacyEnabled = s.PharmacyEnabled,
            PharmacyName = s.PharmacyName,
            PharmacyDrugLicence20B = s.PharmacyDrugLicence20B,
            PharmacyDrugLicence20BValidTo = s.PharmacyDrugLicence20BValidTo,
            PharmacyDrugLicence21B = s.PharmacyDrugLicence21B,
            PharmacyDrugLicence21BValidTo = s.PharmacyDrugLicence21BValidTo,
            PharmacyGstin = s.PharmacyGstin,
            PharmacistName = s.PharmacistName,
            PharmacistRegNo = s.PharmacistRegNo,
            PharmacyNdpsLicenceNo = s.PharmacyNdpsLicenceNo,
            PharmacyContactNo = s.PharmacyContactNo,
            PharmacyAllowNegativeStock = s.PharmacyAllowNegativeStock,
            PharmacyMinShelfLifeSaleDays = s.PharmacyMinShelfLifeSaleDays,
            PharmacyMinShelfLifeIpdDays = s.PharmacyMinShelfLifeIpdDays,
            PharmacyMinShelfLifeGrnDays = s.PharmacyMinShelfLifeGrnDays,
            PharmacyNearExpiryAlertDays = s.PharmacyNearExpiryAlertDays,
            PharmacySaleReturnDays = s.PharmacySaleReturnDays,
            PharmacyLooseReturnAllowed = s.PharmacyLooseReturnAllowed,
            PharmacyMaxManualDiscountPercent = s.PharmacyMaxManualDiscountPercent,
            PharmacyIpdGstExempt = s.PharmacyIpdGstExempt,
            PharmacyBlockDischargeOnPendingIndent = s.PharmacyBlockDischargeOnPendingIndent,
            PharmacyTtoBillingMode = s.PharmacyTtoBillingMode,
            IpdNumberPrefix = s.IpdNumberPrefix, IpdNumberResetYearly = s.IpdNumberResetYearly, IpdBedChargeMode = s.IpdBedChargeMode,
            IpdDischargeGraceHour = s.IpdDischargeGraceHour, IpdHourlyGraceHours = s.IpdHourlyGraceHours, IpdDefaultTariffCategoryId = s.IpdDefaultTariffCategoryId,
            IpdRoomGstThreshold = s.IpdRoomGstThreshold, IpdMinAdvanceDays = s.IpdMinAdvanceDays, IpdDepositAlertPercent = s.IpdDepositAlertPercent,
            IpdEstimateValidityDays = s.IpdEstimateValidityDays, IpdDefaultDischargeHour = s.IpdDefaultDischargeHour,
            IpdBlockWardGenderMismatch = s.IpdBlockWardGenderMismatch, IpdConsentRequired = s.IpdConsentRequired,
            IpdReleaseBedTo = s.IpdReleaseBedTo, IpdReservationHoldHours = s.IpdReservationHoldHours,
            IpdGatePassStaleBillCheck = s.IpdGatePassStaleBillCheck,
            TpaIntimationHours = s.TpaIntimationHours, TpaPreAuthSlaMinutes = s.TpaPreAuthSlaMinutes, TpaFinalSlaMinutes = s.TpaFinalSlaMinutes,
            TpaClaimSubmitDays = s.TpaClaimSubmitDays, TpaQueryReplyDays = s.TpaQueryReplyDays, TpaWarnPercent = s.TpaWarnPercent,
            TpaPreAuthChecks = s.TpaPreAuthChecks, TpaRedFlagCheck = s.TpaRedFlagCheck,
            TpaNonPayableCheck = s.TpaNonPayableCheck, TpaRoomProportionate = s.TpaRoomProportionate, TpaApprovalHeads = s.TpaApprovalHeads, TpaImplants = s.TpaImplants, TpaDoctorQuery = s.TpaDoctorQuery, TpaSentLog = s.TpaSentLog, TpaPrints = s.TpaPrints, TpaRemittanceUpload = s.TpaRemittanceUpload,
            TpaMouLedger = s.TpaMouLedger, TpaSecondaryPayer = s.TpaSecondaryPayer, TpaDoctorFeeAdjust = s.TpaDoctorFeeAdjust, TpaClaimReopen = s.TpaClaimReopen, TpaPatientWhatsApp = s.TpaPatientWhatsApp, TpaStatusChip = s.TpaStatusChip, TpaClaimPdf = s.TpaClaimPdf, TpaDayCareCycles = s.TpaDayCareCycles,
            PharmacyRoundOffBill = s.PharmacyRoundOffBill,
            PharmacyBillPrintFormat = s.PharmacyBillPrintFormat,
            PharmacyBillNotificationRequired = s.PharmacyBillNotificationRequired,
            PharmacyGrnNotRequired = s.PharmacyGrnNotRequired,
            PharmacyAutoReorderEnabled = s.PharmacyAutoReorderEnabled,
            PharmacyAutoIndentEnabled = s.PharmacyAutoIndentEnabled,
            PharmacyReorderSalesDays = s.PharmacyReorderSalesDays,
            PharmacyReorderSafetyDays = s.PharmacyReorderSafetyDays,
            PharmacyReorderCoverDays = s.PharmacyReorderCoverDays,
            PharmacySchemeAutoApply = s.PharmacySchemeAutoApply,
            PharmacyGs1ScanEnabled = s.PharmacyGs1ScanEnabled,
            PharmacyCountBlind = s.PharmacyCountBlind,
            PharmacyCountRecountPercent = s.PharmacyCountRecountPercent,
            PharmacyCycleCountDays = s.PharmacyCycleCountDays,
            PharmacyAbcAPercent = s.PharmacyAbcAPercent,
            PharmacyAbcBPercent = s.PharmacyAbcBPercent,
            PharmacySlowMovingDays = s.PharmacySlowMovingDays,
            PharmacyDeadStockDays = s.PharmacyDeadStockDays,
            PharmacySplitPaymentEnabled = s.PharmacySplitPaymentEnabled,
            PharmacySubstituteSuggest = s.PharmacySubstituteSuggest,
            PharmacyRxLinkEnabled = s.PharmacyRxLinkEnabled,
            PharmacyClinicalChecksEnabled = s.PharmacyClinicalChecksEnabled,
            PharmacyMajorInteractionBlock = s.PharmacyMajorInteractionBlock,
            PharmacyRefillReminderEnabled = s.PharmacyRefillReminderEnabled,
            PharmacyRefillReminderDaysBefore = s.PharmacyRefillReminderDaysBefore,
            PharmacyLoyaltyEnabled = s.PharmacyLoyaltyEnabled,
            PharmacyLoyaltyEarnPer100 = s.PharmacyLoyaltyEarnPer100,
            PharmacyLoyaltyPointValue = s.PharmacyLoyaltyPointValue,
            PharmacyLoyaltyMinRedeem = s.PharmacyLoyaltyMinRedeem,
            PharmacyLoyaltyMaxRedeemPercent = s.PharmacyLoyaltyMaxRedeemPercent,
            PharmacyLoyaltyExpiryDays = s.PharmacyLoyaltyExpiryDays,
            PharmacyLoyaltyType = s.PharmacyLoyaltyType,
            PharmacyLoyaltyDiscountPercent = s.PharmacyLoyaltyDiscountPercent,
            PharmacyLoyaltyEarnPercent = s.PharmacyLoyaltyEarnPercent,
            PharmacyLoyaltyEarnBasis = s.PharmacyLoyaltyEarnBasis,
            PharmacyLoyaltyMinBillToEarn = s.PharmacyLoyaltyMinBillToEarn,
            PharmacyLoyaltyMaxEarnPerBill = s.PharmacyLoyaltyMaxEarnPerBill,
            PharmacyLoyaltyEarnOnRedeemBill = s.PharmacyLoyaltyEarnOnRedeemBill,
            PharmacyLoyaltyLockInDays = s.PharmacyLoyaltyLockInDays,
            PharmacyLoyaltyMinBillToRedeem = s.PharmacyLoyaltyMinBillToRedeem,
            PharmacyLoyaltyRedeemOtp = s.PharmacyLoyaltyRedeemOtp,
            PharmacyLoyaltyWalkinByMobile = s.PharmacyLoyaltyWalkinByMobile,
            PharmacyLoyaltyNotifyWhatsApp = s.PharmacyLoyaltyNotifyWhatsApp,
            PharmacyLoyaltyExpiryReminderDays = s.PharmacyLoyaltyExpiryReminderDays,
            LoginRetryCount = s.LoginRetryCount,
            LoginAlertCount = s.LoginAlertCount,
            WbhsEmpanelmentCode = s.WbhsEmpanelmentCode,
            PndtRegistrationNo = s.PndtRegistrationNo,
            IsActive = s.IsActive,
            CreatedDate = s.CreatedDate,
            LastModifiedDate = s.LastModifiedDate
        };

    private static HospitalSettings MapToEntity(HospitalSettingsViewModel m, int userId, int companyId = 1) =>
        new()
        {
            CompanyId = companyId,
            BranchId = m.BranchId,
            HospitalName = m.HospitalName,
            HospitalType = m.HospitalType,
            RegistrationNumber = m.RegistrationNumber,
            Address = m.Address,
            ContactNumber1 = m.ContactNumber1,
            ContactNumber2 = m.ContactNumber2,
            EmergencyNumber = m.EmergencyNumber,
            EmailAddress = m.EmailAddress,
            Website = m.Website,
            GSTCode = m.GSTCode,
            LogoPath = m.LogoPath,
            NabhStatus = m.NabhStatus,
            NabhCertificateNo = m.NabhCertificateNo,
            RohiniId = m.RohiniId?.Trim(),
            ClinicalEstRegNo = m.ClinicalEstRegNo?.Trim(),
            HospitalPan = m.HospitalPan?.Trim().ToUpperInvariant(),
            NabhValidFrom = DateTime.TryParse(m.NabhValidFrom, out var nvf) ? nvf : null,
            NabhValidTo = DateTime.TryParse(m.NabhValidTo, out var nvt) ? nvt : null,
            IsTeachingHospital = m.IsTeachingHospital,
            CheckInTime = TimeSpan.TryParse(m.CheckInTime, out var cin) ? cin : null,
            CheckOutTime = TimeSpan.TryParse(m.CheckOutTime, out var cout) ? cout : null,
            OpdRegistrationValidityDays = m.OpdRegistrationValidityDays,
            OpdRegistrationChargesNotRequired = m.OpdRegistrationChargesNotRequired,
            OpdBillPrintPageSize = m.OpdBillPrintPageSize is "A5L" or "A4H" ? m.OpdBillPrintPageSize : "A4",
            GlobalPatientSearchRequired = m.GlobalPatientSearchRequired,
            EnableAbha = m.EnableAbha,
            EnableAyushmanBharat = m.EnableAyushmanBharat,
            EmailNotificationRequired = m.EmailNotificationRequired,
            LabEmailNotificationRequired = m.LabEmailNotificationRequired,
            IsSampleCollectionMandatory = m.IsSampleCollectionMandatory,
            BarcodeGenerateAtBilling = m.BarcodeGenerateAtBilling,
            B2BBarcodeSeparateSequence = m.B2BBarcodeSeparateSequence,
            EnableAiBillingFeatures = m.EnableAiBillingFeatures,
            EnableAskAiFeatures = m.EnableAskAiFeatures,
            EnableDoctorAiAssistant = m.EnableDoctorAiAssistant,
            DoctorAiEngine = m.DoctorAiEngine == "LITE" ? "LITE" : "FULL",
            TokenGenerateOnDuePayment = m.TokenGenerateOnDuePayment,
            LabReportEmailNotificationRequired = m.LabReportEmailNotificationRequired,
            PathologistApprovalRequired = m.PathologistApprovalRequired,
            ShowLabReportPrintOnList = m.ShowLabReportPrintOnList,
            CriticalValueCommunicationRequired = m.CriticalValueCommunicationRequired,
            CriticalValueInformMinutes = m.CriticalValueInformMinutes,
            LabB2CBillPrintHeaderRequired = m.LabB2CBillPrintHeaderRequired,
            LabBillPrintPageSize = m.LabBillPrintPageSize is "A5L" or "A4H" ? m.LabBillPrintPageSize : "A4",
            LabB2CReportPrintHeaderRequired = m.LabB2CReportPrintHeaderRequired,
            LabReportConditionsPrintRequired = m.LabReportConditionsPrintRequired,
            DoctorIpComputeMode = m.DoctorIpComputeMode,
            DoctorIpIncludeUnpaidBills = m.DoctorIpIncludeUnpaidBills,
            AgentIpCommissionAfterDiscount = m.AgentIpCommissionAfterDiscount,
            NoDoctorIpIfAgentIp = m.NoDoctorIpIfAgentIp,
            AgentIpComputeMode = string.IsNullOrWhiteSpace(m.AgentIpComputeMode) ? "Manual" : m.AgentIpComputeMode,
            AgentIpAutoRunTime = m.AgentIpComputeMode != "Manual" && TimeSpan.TryParse(m.AgentIpAutoRunTime, out var agRun) ? agRun : null,
            MembershipCardNoPrefix = string.IsNullOrWhiteSpace(m.MembershipCardNoPrefix) ? "MC" : m.MembershipCardNoPrefix.Trim().ToUpperInvariant(),
            MembershipCardWhatsAppRequired = m.MembershipCardWhatsAppRequired,
            MembershipCardEmailRequired = m.MembershipCardEmailRequired,
            MembershipCardAutoSendOnIssue = m.MembershipCardAutoSendOnIssue,
            MembershipRenewalWindowDays = m.MembershipRenewalWindowDays,
            MembershipDiscountWithManualDiscount = m.MembershipDiscountWithManualDiscount,
            MembershipRedeemOtpRequired = m.MembershipRedeemOtpRequired,
            MembershipPointsExpiryTime = TimeSpan.TryParse(m.MembershipPointsExpiryTime, out var expAt) ? expAt : new TimeSpan(1, 0, 0),
            MembershipRenewalReminderEnabled = m.MembershipRenewalReminderEnabled,
            MembershipRenewalReminderDays = NormalizeReminderDays(m.MembershipRenewalReminderDays),
            MembershipRenewalReminderTime = TimeSpan.TryParse(m.MembershipRenewalReminderTime, out var remAt) ? remAt : new TimeSpan(10, 0, 0),
            MembershipRenewalReminderTemplate = string.IsNullOrWhiteSpace(m.MembershipRenewalReminderTemplate) ? HospitalSettings.DefaultMembershipRenewalReminderMessage : m.MembershipRenewalReminderTemplate.Trim(),
            MembershipCardMessageTemplate = string.IsNullOrWhiteSpace(m.MembershipCardMessageTemplate) ? HospitalSettings.DefaultMembershipCardMessage : m.MembershipCardMessageTemplate.Trim(),
            DoctorIpAutoRunTime = m.DoctorIpComputeMode != "Manual" && TimeSpan.TryParse(m.DoctorIpAutoRunTime, out var ipRun) ? ipRun : null,
            LabPatientPortalRequired = m.LabPatientPortalRequired,
            IsPhlebotomistAppRequired = m.IsPhlebotomistAppRequired,
            ShowSamplesWithPhlebotomist = m.ShowSamplesWithPhlebotomist,
            AllowPrintLabReportInDue = m.AllowPrintLabReportInDue,
            IsLabSerialNoReq = m.IsLabSerialNoReq,
            LabReportCustomPrint = m.LabReportCustomPrint,
            DoctorEmailPhoneMandatory = m.DoctorEmailPhoneMandatory,
            OpdFollowUpNotificationRequired = m.OpdFollowUpNotificationRequired,
            OpdCertificateNotificationRequired = m.OpdCertificateNotificationRequired,
            ShowQrOnB2BInvoice = m.ShowQrOnB2BInvoice,
            DayClosingBlockBilling = m.DayClosingBlockBilling,
            DayClosingAllowSelfVerify = m.DayClosingAllowSelfVerify,
            DayClosingLoginReminder = m.DayClosingLoginReminder,
            PharmacyEnabled = m.PharmacyEnabled,
            PharmacyName = m.PharmacyName,
            PharmacyDrugLicence20B = m.PharmacyDrugLicence20B,
            PharmacyDrugLicence20BValidTo = m.PharmacyDrugLicence20BValidTo,
            PharmacyDrugLicence21B = m.PharmacyDrugLicence21B,
            PharmacyDrugLicence21BValidTo = m.PharmacyDrugLicence21BValidTo,
            PharmacyGstin = string.IsNullOrWhiteSpace(m.PharmacyGstin) ? null : m.PharmacyGstin.Trim().ToUpperInvariant(),
            PharmacistName = m.PharmacistName,
            PharmacistRegNo = m.PharmacistRegNo,
            PharmacyNdpsLicenceNo = m.PharmacyNdpsLicenceNo,
            PharmacyContactNo = m.PharmacyContactNo,
            PharmacyAllowNegativeStock = m.PharmacyAllowNegativeStock,
            PharmacyMinShelfLifeSaleDays = m.PharmacyMinShelfLifeSaleDays,
            PharmacyMinShelfLifeIpdDays = m.PharmacyMinShelfLifeIpdDays,
            PharmacyMinShelfLifeGrnDays = m.PharmacyMinShelfLifeGrnDays,
            PharmacyNearExpiryAlertDays = m.PharmacyNearExpiryAlertDays,
            PharmacySaleReturnDays = m.PharmacySaleReturnDays,
            PharmacyLooseReturnAllowed = m.PharmacyLooseReturnAllowed,
            PharmacyMaxManualDiscountPercent = m.PharmacyMaxManualDiscountPercent,
            PharmacyIpdGstExempt = m.PharmacyIpdGstExempt,
            PharmacyBlockDischargeOnPendingIndent = m.PharmacyBlockDischargeOnPendingIndent,
            PharmacyTtoBillingMode = m.PharmacyTtoBillingMode == "SALE" ? "SALE" : "IPD",
            IpdNumberPrefix = string.IsNullOrWhiteSpace(m.IpdNumberPrefix) ? "IP" : m.IpdNumberPrefix.Trim().ToUpperInvariant(),
            IpdNumberResetYearly = m.IpdNumberResetYearly, IpdBedChargeMode = (m.IpdBedChargeMode is "HOURLY24" or "CHECKINOUT" ? m.IpdBedChargeMode : "CALENDAR"),
            IpdDischargeGraceHour = Math.Clamp(m.IpdDischargeGraceHour, 0, 23), IpdHourlyGraceHours = Math.Clamp(m.IpdHourlyGraceHours, 0, 12),
            IpdDefaultTariffCategoryId = m.IpdDefaultTariffCategoryId is > 0 ? m.IpdDefaultTariffCategoryId : null, IpdRoomGstThreshold = Math.Max(0, m.IpdRoomGstThreshold),
            IpdMinAdvanceDays = Math.Clamp(m.IpdMinAdvanceDays, 0, 60), IpdDepositAlertPercent = Math.Clamp(m.IpdDepositAlertPercent, 10, 100),
            IpdEstimateValidityDays = Math.Clamp(m.IpdEstimateValidityDays, 1, 90), IpdDefaultDischargeHour = Math.Clamp(m.IpdDefaultDischargeHour, 0, 23),
            IpdBlockWardGenderMismatch = m.IpdBlockWardGenderMismatch, IpdConsentRequired = m.IpdConsentRequired,
            IpdReleaseBedTo = m.IpdReleaseBedTo == "AVAILABLE" ? "AVAILABLE" : "CLEANING", IpdReservationHoldHours = Math.Clamp(m.IpdReservationHoldHours, 1, 168),
            IpdGatePassStaleBillCheck = m.IpdGatePassStaleBillCheck,
            TpaIntimationHours = Math.Clamp(m.TpaIntimationHours, 1, 168), TpaPreAuthSlaMinutes = Math.Clamp(m.TpaPreAuthSlaMinutes, 15, 1440),
            TpaFinalSlaMinutes = Math.Clamp(m.TpaFinalSlaMinutes, 15, 1440), TpaClaimSubmitDays = Math.Clamp(m.TpaClaimSubmitDays, 1, 180),
            TpaQueryReplyDays = Math.Clamp(m.TpaQueryReplyDays, 1, 60), TpaWarnPercent = Math.Clamp(m.TpaWarnPercent, 50, 100),
            TpaPreAuthChecks = m.TpaPreAuthChecks, TpaRedFlagCheck = m.TpaRedFlagCheck,
            TpaNonPayableCheck = m.TpaNonPayableCheck, TpaRoomProportionate = m.TpaRoomProportionate, TpaApprovalHeads = m.TpaApprovalHeads, TpaImplants = m.TpaImplants, TpaDoctorQuery = m.TpaDoctorQuery, TpaSentLog = m.TpaSentLog, TpaPrints = m.TpaPrints, TpaRemittanceUpload = m.TpaRemittanceUpload,
            TpaMouLedger = m.TpaMouLedger, TpaSecondaryPayer = m.TpaSecondaryPayer, TpaDoctorFeeAdjust = m.TpaDoctorFeeAdjust, TpaClaimReopen = m.TpaClaimReopen, TpaPatientWhatsApp = m.TpaPatientWhatsApp, TpaStatusChip = m.TpaStatusChip, TpaClaimPdf = m.TpaClaimPdf, TpaDayCareCycles = m.TpaDayCareCycles,
            PharmacyRoundOffBill = m.PharmacyRoundOffBill,
            PharmacyBillPrintFormat = m.PharmacyBillPrintFormat is "A5" or "80MM" ? m.PharmacyBillPrintFormat : "A4",
            PharmacyBillNotificationRequired = m.PharmacyBillNotificationRequired,
            PharmacyGrnNotRequired = m.PharmacyGrnNotRequired,
            PharmacyAutoReorderEnabled = m.PharmacyAutoReorderEnabled,
            PharmacyAutoIndentEnabled = m.PharmacyAutoIndentEnabled,
            PharmacyReorderSalesDays = Math.Clamp(m.PharmacyReorderSalesDays, 1, 180),
            PharmacyReorderSafetyDays = Math.Clamp(m.PharmacyReorderSafetyDays, 0, 60),
            PharmacyReorderCoverDays = Math.Clamp(m.PharmacyReorderCoverDays, 1, 120),
            PharmacySchemeAutoApply = m.PharmacySchemeAutoApply,
            PharmacyGs1ScanEnabled = m.PharmacyGs1ScanEnabled,
            PharmacyCountBlind = m.PharmacyCountBlind,
            PharmacyCountRecountPercent = Math.Clamp(m.PharmacyCountRecountPercent, 0m, 100m),
            PharmacyCycleCountDays = Math.Clamp(m.PharmacyCycleCountDays, 1, 365),
            PharmacyAbcAPercent = Math.Clamp(m.PharmacyAbcAPercent, 1m, 99m),
            PharmacyAbcBPercent = Math.Clamp(m.PharmacyAbcBPercent, 1m, 99m),
            PharmacySlowMovingDays = Math.Clamp(m.PharmacySlowMovingDays, 7, 365),
            PharmacyDeadStockDays = Math.Clamp(m.PharmacyDeadStockDays, 30, 730),
            PharmacySplitPaymentEnabled = m.PharmacySplitPaymentEnabled,
            PharmacySubstituteSuggest = m.PharmacySubstituteSuggest,
            PharmacyRxLinkEnabled = m.PharmacyRxLinkEnabled,
            PharmacyClinicalChecksEnabled = m.PharmacyClinicalChecksEnabled,
            PharmacyMajorInteractionBlock = m.PharmacyMajorInteractionBlock,
            PharmacyRefillReminderEnabled = m.PharmacyRefillReminderEnabled,
            PharmacyRefillReminderDaysBefore = Math.Clamp(m.PharmacyRefillReminderDaysBefore, 0, 15),
            PharmacyLoyaltyEnabled = m.PharmacyLoyaltyEnabled,
            PharmacyLoyaltyEarnPer100 = Math.Clamp(m.PharmacyLoyaltyEarnPer100, 0m, 100m),
            PharmacyLoyaltyPointValue = Math.Clamp(m.PharmacyLoyaltyPointValue, 0m, 100m),
            PharmacyLoyaltyMinRedeem = Math.Clamp(m.PharmacyLoyaltyMinRedeem, 0, 100000),
            PharmacyLoyaltyMaxRedeemPercent = Math.Clamp(m.PharmacyLoyaltyMaxRedeemPercent, 0m, 100m),
            PharmacyLoyaltyExpiryDays = Math.Clamp(m.PharmacyLoyaltyExpiryDays, 0, 3650),
            PharmacyLoyaltyType = m.PharmacyLoyaltyType == "DISCOUNT" ? "DISCOUNT" : "POINTS",
            PharmacyLoyaltyDiscountPercent = Math.Clamp(m.PharmacyLoyaltyDiscountPercent, 0m, 100m),
            PharmacyLoyaltyEarnPercent = Math.Clamp(m.PharmacyLoyaltyEarnPercent, 0m, 100m),
            PharmacyLoyaltyEarnBasis = m.PharmacyLoyaltyEarnBasis == "DISCOUNTABLE" ? "DISCOUNTABLE" : "NET",
            PharmacyLoyaltyMinBillToEarn = Math.Clamp(m.PharmacyLoyaltyMinBillToEarn, 0m, 1000000m),
            PharmacyLoyaltyMaxEarnPerBill = Math.Clamp(m.PharmacyLoyaltyMaxEarnPerBill, 0m, 1000000m),
            PharmacyLoyaltyEarnOnRedeemBill = m.PharmacyLoyaltyEarnOnRedeemBill,
            PharmacyLoyaltyLockInDays = Math.Clamp(m.PharmacyLoyaltyLockInDays, 0, 90),
            PharmacyLoyaltyMinBillToRedeem = Math.Clamp(m.PharmacyLoyaltyMinBillToRedeem, 0m, 1000000m),
            PharmacyLoyaltyRedeemOtp = m.PharmacyLoyaltyRedeemOtp,
            PharmacyLoyaltyWalkinByMobile = m.PharmacyLoyaltyWalkinByMobile,
            PharmacyLoyaltyNotifyWhatsApp = m.PharmacyLoyaltyNotifyWhatsApp,
            PharmacyLoyaltyExpiryReminderDays = Math.Clamp(m.PharmacyLoyaltyExpiryReminderDays, 0, 60),
            LoginRetryCount = m.LoginRetryCount,
            LoginAlertCount = m.LoginAlertCount,
            WbhsEmpanelmentCode = CleanCode(m.WbhsEmpanelmentCode),
            PndtRegistrationNo = string.IsNullOrWhiteSpace(m.PndtRegistrationNo) ? null : m.PndtRegistrationNo.Trim(),
            IsActive = m.IsActive,
            CreatedDate = DateTime.Now,
            CreatedBy = userId
        };



    // free-text code: trimmed, blank stored as NULL, never longer than the column (NVARCHAR(50), SQLScripts/2533)
    private static string? CleanCode(string? code)
    {
        code = code?.Trim();
        return string.IsNullOrEmpty(code) ? null : code.Length > 50 ? code[..50] : code;
    }

    private void ValidateLogoFile(HospitalSettingsViewModel model)
    {
        if (model.LogoFile is null || model.LogoFile.Length == 0)
        {
            return;
        }

        var ext = Path.GetExtension(model.LogoFile.FileName).ToLowerInvariant();
        var allowed = new[] { ".png", ".jpg", ".jpeg" };
        if (!allowed.Contains(ext))
        {
            ModelState.AddModelError(nameof(model.LogoFile), "Supported formats: png, jpg, jpeg.");
        }

        const long maxBytes = 2 * 1024 * 1024;
        if (model.LogoFile.Length > maxBytes)
        {
            ModelState.AddModelError(nameof(model.LogoFile), "Logo file size must be up to 2 MB.");
        }
    }

    // NABL logo (SQLScripts/2684): png / jpg / jpeg up to 2 MB, and the content must really be such an image
    private static readonly string[] NablLogoExts = [".png", ".jpg", ".jpeg"];
    private void ValidateNablLogos(HospitalSettingsViewModel model)
    {
        foreach (var (file, key) in new[] { (model.NablLogoFile1, nameof(model.NablLogoFile1)), (model.NablLogoFile2, nameof(model.NablLogoFile2)) })
        {
            if (file is null || file.Length == 0) continue;
            var ext = Path.GetExtension(file.FileName).ToLowerInvariant();
            if (!NablLogoExts.Contains(ext)) { ModelState.AddModelError(key, "NABL logo: png, jpg or jpeg only."); continue; }
            if (file.Length > 2 * 1024 * 1024) { ModelState.AddModelError(key, "NABL logo must be up to 2 MB."); continue; }
            if (!LooksLikePngOrJpeg(file)) ModelState.AddModelError(key, "This file is not a png / jpg image.");
        }
    }

    private static bool LooksLikePngOrJpeg(IFormFile file)
    {
        Span<byte> head = stackalloc byte[8];
        using var s = file.OpenReadStream();
        var n = s.Read(head);
        if (n >= 8 && head[0] == 0x89 && head[1] == 0x50 && head[2] == 0x4E && head[3] == 0x47) return true;   // PNG
        return n >= 3 && head[0] == 0xFF && head[1] == 0xD8 && head[2] == 0xFF;                                 // JPEG
    }

    /// <summary>
    /// Saves a NABL logo byte for byte (no resize, no re-encode: the printed logo keeps its actual size and quality).
    /// No new file: keeps the current one, or clears it when Remove is ticked. The old file is deleted only when no
    /// other branch uses it (Copy from Head Office copies the path, not the file).
    /// </summary>
    private async Task<string?> SaveNablLogoAsync(IFormFile? file, string? existingPath, bool remove)
    {
        if (file is null || file.Length == 0)
        {
            if (!remove || string.IsNullOrWhiteSpace(existingPath)) return existingPath;
            await DeleteLogoIfUnusedAsync(existingPath);
            return null;
        }
        var ext = Path.GetExtension(file.FileName).ToLowerInvariant();
        var fileName = $"nabl_logo_{Guid.NewGuid():N}{ext}";
        var saveDir = Path.Combine(webHostEnvironment.WebRootPath, "uploads", "logos");
        Directory.CreateDirectory(saveDir);
        await using (var stream = new FileStream(Path.Combine(saveDir, fileName), FileMode.Create))
        {
            await file.CopyToAsync(stream);
        }
        await DeleteLogoIfUnusedAsync(existingPath);
        return $"/uploads/logos/{fileName}";
    }

    private async Task DeleteLogoIfUnusedAsync(string? relativePath)
    {
        if (string.IsNullOrWhiteSpace(relativePath)) return;
        var branchId = User.GetCurrentBranchId();
        var usedElsewhere = await dbContext.HospitalSettings.AsNoTracking()
            .AnyAsync(x => x.BranchId != branchId
                        && (x.LogoPath == relativePath || x.NablLogoPath1 == relativePath || x.NablLogoPath2 == relativePath));
        if (!usedElsewhere) DeleteFileIfExists(relativePath);
    }

    private async Task<string?> SaveLogoFileAsync(IFormFile? file, string? existingPath)
    {
        if (file is null || file.Length == 0)
        {
            return existingPath;
        }

        var ext = Path.GetExtension(file.FileName).ToLowerInvariant();
        var fileName = $"hospital_logo_{Guid.NewGuid():N}{ext}";
        var relativePath = $"/uploads/logos/{fileName}";
        var saveDir = Path.Combine(webHostEnvironment.WebRootPath, "uploads", "logos");
        Directory.CreateDirectory(saveDir);
        var savePath = Path.Combine(saveDir, fileName);

        await using (var stream = new FileStream(savePath, FileMode.Create))
        {
            await file.CopyToAsync(stream);
        }

        await DeleteLogoIfUnusedAsync(existingPath);   // a branch copied from Head Office may share the file
        return relativePath;
    }

    private void DeleteFileIfExists(string? relativePath)
    {
        if (string.IsNullOrWhiteSpace(relativePath)) return;

        var cleanPath = relativePath.TrimStart('/').Replace('/', Path.DirectorySeparatorChar);
        var physicalPath = Path.Combine(webHostEnvironment.WebRootPath, cleanPath);
        if (System.IO.File.Exists(physicalPath))
        {
            System.IO.File.Delete(physicalPath);
        }
    }

    /// <summary>"30, 15,1,15" -> "30,15,1": distinct days 0..365, largest first; empty falls back to 30,15,1.</summary>
    private static string NormalizeReminderDays(string? value)
    {
        var days = (value ?? string.Empty).Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(v => int.TryParse(v, out var d) ? d : -1)
            .Where(d => d is >= 0 and <= 365)
            .Distinct().OrderByDescending(d => d).ToList();
        return days.Count == 0 ? "30,15,1" : string.Join(",", days);
    }
}
