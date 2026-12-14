using System.Data;
using System.Text.Json;
using Dapper;
using EMR.Api.Data;
using EMR.Api.Models;

namespace EMR.Api.Services;

/// <summary>Utility > Campaigns (SQLScripts/2299) over the usp_Campaign_* / usp_CampaignTemplate_* procedures.</summary>
public interface ICampaignService
{
    Task<CampaignListResult> ListAsync(int companyId, int branchId, bool allBranches);
    Task<CampaignDetailDto?> GetAsync(int campaignId, int companyId, int branchId, bool allBranches);
    Task<CampaignOptionsResult> OptionsAsync(int companyId);
    Task<CampaignAudienceSummary> AudienceAsync(CampaignAudienceRequest request);
    /// <summary>People by a search text (name, ID, phone, email), or by their ids (comma list: a saved selection).</summary>
    Task<List<CampaignPersonDto>> SearchAsync(int companyId, string audienceType, string? term, string? ids = null, int top = 50);
    /// <summary>Throws <see cref="ArgumentException"/> with a message for the user.</summary>
    Task<CampaignSaveResult> SaveAsync(CampaignSaveRequest request);
    Task<List<CampaignRecipientDto>> RecipientsAsync(int campaignId, int companyId, string? status, string? search, string? channel = null);
    Task<CampaignImageDto?> ImageGetAsync(int campaignId, int companyId);
    Task SenderSetMediaAsync(int campaignId, string? mediaUrl);
    Task<int> ActionAsync(CampaignActionRequest request);
    Task<CampaignTemplateDto?> TemplateGetAsync(int templateId, int companyId);
    Task<List<CampaignTemplateRowDto>> TemplateListAsync(int companyId, string audienceType);
    Task<int> TemplateSaveAsync(CampaignTemplateDto template);
    Task<int> TemplateDeleteAsync(int templateId, int companyId);
    Task<List<CampaignRunningDto>> SenderRunningAsync();
    /// <summary>The next messages of a campaign for one sending lane (E / W), claimed so no other sender takes them (2666).</summary>
    Task<List<CampaignPendingDto>> SenderNextAsync(int campaignId, int batch, string? channel = null);
    Task<bool> SenderMarkAsync(CampaignMarkRequest request);
    Task SenderFinishAsync(int campaignId);
    Task OptOutAsync(CampaignOptOutRequest request);
}

public class CampaignService(IDbConnectionFactory connectionFactory) : ICampaignService
{
    private const CommandType Sp = CommandType.StoredProcedure;

    private static string Type(string? t) => t is "U" or "D" ? t : "P";

    public async Task<CampaignListResult> ListAsync(int companyId, int branchId, bool allBranches)
    {
        using var db = connectionFactory.CreateConnection();
        using var multi = await db.QueryMultipleAsync("dbo.usp_Campaign_List", new { CompanyId = companyId, BranchId = branchId, AllBranches = allBranches }, commandType: Sp);
        return new CampaignListResult
        {
            Campaigns = (await multi.ReadAsync<CampaignRowDto>()).ToList(),
            Templates = (await multi.ReadAsync<CampaignTemplateRowDto>()).ToList()
        };
    }

    public async Task<CampaignDetailDto?> GetAsync(int campaignId, int companyId, int branchId, bool allBranches)
    {
        using var db = connectionFactory.CreateConnection();
        return await db.QueryFirstOrDefaultAsync<CampaignDetailDto>("dbo.usp_Campaign_Get",
            new { CampaignId = campaignId, CompanyId = companyId, BranchId = branchId, AllBranches = allBranches }, commandType: Sp);
    }

    public async Task<CampaignOptionsResult> OptionsAsync(int companyId)
    {
        using var db = connectionFactory.CreateConnection();
        using var multi = await db.QueryMultipleAsync("dbo.usp_Campaign_Options", new { CompanyId = companyId }, commandType: Sp);
        return new CampaignOptionsResult
        {
            Branches = (await multi.ReadAsync<CampaignBranchOption>()).ToList(),
            Roles = (await multi.ReadAsync<CampaignOption>()).ToList(),
            Specialities = (await multi.ReadAsync<CampaignOption>()).ToList()
        };
    }

    private async Task<List<CampaignPersonDto>> PeopleAsync(int companyId, string audienceType, CampaignAudienceFilter f, string? search, int top)
    {
        var mode = f.Mode is "FILTER" or "PICK" ? f.Mode : "ALL";
        if (mode == "PICK" && f.Ids.Count == 0) return [];
        using var db = connectionFactory.CreateConnection();
        return (await db.QueryAsync<CampaignPersonDto>("dbo.usp_Campaign_AudienceList", new
        {
            CompanyId = companyId, AudienceType = Type(audienceType), Mode = mode,
            Ids = mode == "PICK" ? string.Join(",", f.Ids.Distinct()) : null,
            f.BranchId, Gender = string.IsNullOrWhiteSpace(f.Gender) ? null : f.Gender, f.AgeFrom, f.AgeTo,
            VisitFrom = f.VisitFrom?.Date, VisitTo = f.VisitTo?.Date, RegisteredFrom = f.RegisteredFrom?.Date, RegisteredTo = f.RegisteredTo?.Date,
            f.RoleId, f.SpecialityId, DoctorKind = f.DoctorKind is "C" or "R" ? f.DoctorKind : null,
            Search = string.IsNullOrWhiteSpace(search) ? null : search.Trim(), Top = top
        }, commandType: Sp, commandTimeout: 120)).ToList();
    }

    private static bool ValidEmail(string? e) => !string.IsNullOrWhiteSpace(e) && System.Net.Mail.MailAddress.TryCreate(e.Trim(), out _);

    private static string Channel(string? c) => c?.ToUpperInvariant() is "WHATSAPP" or "BOTH" ? c.ToUpperInvariant() : "EMAIL";
    private static bool HasEmail(string channel) => channel is "EMAIL" or "BOTH";
    private static bool HasWhatsApp(string channel) => channel is "WHATSAPP" or "BOTH";

    /// <summary>A mobile number WhatsApp can be sent to (the first one when several are written), or null. Works for any
    /// country: "+" or "00" keeps the international number; anything else is a national number (a leading 0 trunk prefix
    /// is fine) and gets the sending branch's country code from its WhatsApp settings when sent. 7-15 digits (E.164).</summary>
    public static string? NormalPhone(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var t = raw.Split([',', '/', ';', '|'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).FirstOrDefault() ?? "";
        var plus = t.StartsWith('+');
        var d = new string(t.Where(char.IsDigit).ToArray());
        if (!plus && d.StartsWith("00") && d.Length >= 10) { d = d[2..]; plus = true; }
        var significant = d.TrimStart('0');
        if (significant.Length < 7 || d.Length > 15 || significant.Distinct().Count() == 1) return null;
        return plus ? "+" + d : d;
    }

    /// <summary>The same phone written with or without the country code / trunk 0 compares equal (its last 9 digits).</summary>
    private static string PhoneKey(string phone) { var d = new string(phone.Where(char.IsDigit).ToArray()).TrimStart('0'); return d.Length > 9 ? d[^9..] : d; }

    private const string NoEmail = "No email address", Unsubscribed = "Unsubscribed from campaign emails", SameEmail = "Same email as another recipient",
                         NoPhone = "No valid mobile number", Stopped = "Stopped campaign WhatsApp messages", SamePhone = "Same mobile number as another recipient";

    /// <summary>One message of the campaign: a person on a channel (E email / W WhatsApp) with the reason it is not sent (null = sent).</summary>
    private sealed record Message(CampaignPersonDto P, char Channel, string? Address, string? Skip);

    private async Task<HashSet<string>> StoppedPhonesAsync(int companyId)
    {
        using var db = connectionFactory.CreateConnection();
        return (await db.QueryAsync<string>("dbo.usp_Campaign_OptOutPhones", new { CompanyId = companyId }, commandType: Sp))
            .Where(p => !string.IsNullOrWhiteSpace(p)).Select(PhoneKey).ToHashSet();
    }

    /// <summary>Everyone of the selection on each channel of the campaign, with the reason a message is not sent.</summary>
    private static List<Message> Classify(List<CampaignPersonDto> people, string channel, HashSet<string> stoppedPhones)
    {
        var emails = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var phones = new HashSet<string>();
        var list = new List<Message>(people.Count * (channel == "BOTH" ? 2 : 1));
        foreach (var p in people)
        {
            if (HasEmail(channel))
            {
                var e = p.Email?.Trim();
                list.Add(new Message(p, 'E', e, !ValidEmail(e) ? NoEmail : p.OptedOut ? Unsubscribed : !emails.Add(e!) ? SameEmail : null));
            }
            if (HasWhatsApp(channel))
            {
                var ph = NormalPhone(p.Phone);
                list.Add(new Message(p, 'W', ph ?? p.Phone?.Trim(),
                    ph is null ? NoPhone : stoppedPhones.Contains(PhoneKey(ph)) ? Stopped : !phones.Add(PhoneKey(ph)) ? SamePhone : null));
            }
        }
        return list;
    }

    public async Task<CampaignAudienceSummary> AudienceAsync(CampaignAudienceRequest request)
    {
        var channel = Channel(request.Channel);
        var people = await PeopleAsync(request.CompanyId, request.AudienceType, request.Filter, null, 100_000);
        var c = Classify(people, channel, HasWhatsApp(channel) ? await StoppedPhonesAsync(request.CompanyId) : []);
        var reached = c.Where(x => x.Skip is null).Select(x => x.P.RefId).ToHashSet();
        return new CampaignAudienceSummary
        {
            Total = people.Count,
            Reachable = reached.Count,
            EmailReachable = c.Count(x => x.Channel == 'E' && x.Skip is null),
            WhatsAppReachable = c.Count(x => x.Channel == 'W' && x.Skip is null),
            NoEmail = c.Count(x => x.Skip == NoEmail),
            Unsubscribed = c.Count(x => x.Skip == Unsubscribed),
            SharedEmail = c.Count(x => x.Skip == SameEmail),
            NoPhone = c.Count(x => x.Skip == NoPhone),
            WhatsAppStopped = c.Count(x => x.Skip == Stopped),
            SharedPhone = c.Count(x => x.Skip == SamePhone),
            Sample = people.Where(p => reached.Contains(p.RefId)).Take(8).ToList()
        };
    }

    public Task<List<CampaignPersonDto>> SearchAsync(int companyId, string audienceType, string? term, string? ids = null, int top = 50)
    {
        var list = (ids ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(x => int.TryParse(x, out var n) ? n : 0).Where(n => n > 0).Distinct().Take(5000).ToList();
        return list.Count > 0
            ? PeopleAsync(companyId, audienceType, new CampaignAudienceFilter { Mode = "PICK", Ids = list }, null, list.Count)
            : PeopleAsync(companyId, audienceType, new CampaignAudienceFilter(), term, Math.Clamp(top, 1, 200));
    }

    /// <summary>The merge field values of one person (Hospital Name is added by the sender from the sending branch).</summary>
    private static Dictionary<string, string?> Fields(string type, CampaignPersonDto p) => type switch
    {
        "P" => new() { ["Name"] = p.Name, ["FirstName"] = p.FirstName, ["PatientCode"] = p.Code },
        "U" => new() { ["Name"] = p.Name, ["FirstName"] = p.FirstName, ["LoginId"] = p.Code },
        _ => new() { ["Name"] = p.Name, ["FirstName"] = p.FirstName, ["Speciality"] = p.Extra }
    };

    public async Task<CampaignSaveResult> SaveAsync(CampaignSaveRequest r)
    {
        var type = Type(r.AudienceType);
        var channel = Channel(r.Channel);
        var action = r.Action is "send" or "schedule" ? r.Action : "draft";
        if (string.IsNullOrWhiteSpace(r.Name)) throw new ArgumentException("Give the campaign a name.");
        if (HasEmail(channel) && string.IsNullOrWhiteSpace(r.Subject)) throw new ArgumentException("Enter the subject line.");
        if (r.BranchId <= 0) throw new ArgumentException("Choose the branch the campaign is sent from.");
        if (action == "schedule" && (r.ScheduledAt is null || r.ScheduledAt < DateTime.Now.AddMinutes(1)))
            throw new ArgumentException("Choose a send time in the future.");
        var imageAction = r.ImageAction?.ToUpperInvariant() is "SET" or "REMOVE" or "COPY" ? r.ImageAction.ToUpperInvariant() : "KEEP";
        if (imageAction == "SET")
        {
            if (r.ImageData is not { Length: > 0 } || r.ImageContentType is not ("image/jpeg" or "image/png"))
                throw new ArgumentException("The picture must be a JPEG or PNG image.");
            if (r.ImageData.Length > 5 * 1024 * 1024) throw new ArgumentException("The picture is too large (at most 5 MB).");
        }

        string? recipientsJson = null;
        int queued = 0, skipped = 0;
        if (action != "draft")
        {
            if (HasEmail(channel) && string.IsNullOrWhiteSpace(r.HtmlBody)) throw new ArgumentException("The message is empty.");
            if (HasWhatsApp(channel) && string.IsNullOrWhiteSpace(r.WhatsAppText)) throw new ArgumentException("The WhatsApp message is empty.");
            var c = Classify(await PeopleAsync(r.CompanyId, type, r.Filter, null, 100_000), channel,
                             HasWhatsApp(channel) ? await StoppedPhonesAsync(r.CompanyId) : []);
            queued = c.Count(x => x.Skip is null);
            skipped = c.Count - queued;
            if (queued == 0)
                throw new ArgumentException(channel switch
                {
                    "WHATSAPP" => "None of the selected people can get this WhatsApp message (no valid mobile number, or they stopped campaign messages).",
                    "BOTH" => "None of the selected people can get this campaign (no email address or mobile number, or they unsubscribed).",
                    _ => "None of the selected people can receive this email (no email address, or unsubscribed)."
                });
            recipientsJson = JsonSerializer.Serialize(c.Select(x => new
            {
                refId = x.P.RefId, name = x.P.Name, channel = x.Channel.ToString(),
                email = x.Channel == 'E' ? x.Address : x.P.Email?.Trim(),
                phone = x.Channel == 'W' ? x.Address : NormalPhone(x.P.Phone) ?? x.P.Phone?.Trim(),
                fieldsJson = JsonSerializer.Serialize(Fields(type, x.P)),
                status = x.Skip is null ? "P" : "X", message = x.Skip
            }));
        }

        using var db = connectionFactory.CreateConnection();
        try
        {
            var id = await db.ExecuteScalarAsync<int>("dbo.usp_Campaign_Save", new
            {
                r.CampaignId, r.CompanyId, r.BranchId, Name = r.Name.Trim(), AudienceType = type, r.TemplateId, Subject = (r.Subject ?? "").Trim(),
                r.DesignJson, HtmlBody = r.HtmlBody ?? "", SelectionMode = r.Filter.Mode is "FILTER" or "PICK" ? r.Filter.Mode : "ALL",
                FilterJson = JsonSerializer.Serialize(r.Filter, new JsonSerializerOptions(JsonSerializerDefaults.Web)), r.BaseUrl,
                Status = action switch { "send" => "SENDING", "schedule" => "SCHEDULED", _ => "DRAFT" },
                ScheduledAt = action == "schedule" ? r.ScheduledAt : null, r.UserId, RecipientsJson = recipientsJson,
                Channel = channel, WhatsAppText = HasWhatsApp(channel) || !string.IsNullOrWhiteSpace(r.WhatsAppText) ? r.WhatsAppText : null,
                ImageAction = imageAction,
                ImageFileName = imageAction == "SET" ? Path.GetFileName(r.ImageFileName ?? "image") is { Length: > 0 } fn ? (fn.Length > 200 ? fn[^200..] : fn) : "image" : null,
                ImageContentType = imageAction == "SET" ? r.ImageContentType : null,
                ImageData = imageAction == "SET" ? r.ImageData : null,
                ImagePlacement = r.ImagePlacement?.ToUpperInvariant() == "BOTTOM" ? "BOTTOM" : "TOP",
                ImageCopyFrom = imageAction == "COPY" ? r.ImageCopyFrom : null
            }, commandType: Sp, commandTimeout: 120);
            return new CampaignSaveResult { CampaignId = id, Queued = queued, Skipped = skipped };
        }
        catch (Microsoft.Data.SqlClient.SqlException ex) when (ex.Number is 51001 or 51002)
        {
            throw new ArgumentException(ex.Message);
        }
    }

    public async Task<List<CampaignRecipientDto>> RecipientsAsync(int campaignId, int companyId, string? status, string? search, string? channel = null)
    {
        using var db = connectionFactory.CreateConnection();
        return (await db.QueryAsync<CampaignRecipientDto>("dbo.usp_Campaign_Recipients", new
        {
            CampaignId = campaignId, CompanyId = companyId, Status = status is "S" or "F" or "X" or "P" ? status : null,
            Search = string.IsNullOrWhiteSpace(search) ? null : search.Trim(), Channel = channel is "E" or "W" ? channel : null
        }, commandType: Sp)).ToList();
    }

    public async Task<CampaignImageDto?> ImageGetAsync(int campaignId, int companyId)
    {
        using var db = connectionFactory.CreateConnection();
        return await db.QueryFirstOrDefaultAsync<CampaignImageDto>("dbo.usp_Campaign_Image_Get", new { CampaignId = campaignId, CompanyId = companyId }, commandType: Sp);
    }

    public async Task SenderSetMediaAsync(int campaignId, string? mediaUrl)
    {
        using var db = connectionFactory.CreateConnection();
        await db.ExecuteAsync("dbo.usp_Campaign_Image_SetMedia", new { CampaignId = campaignId, MediaUrl = mediaUrl is { Length: > 1000 } ? null : mediaUrl }, commandType: Sp);
    }

    public async Task<int> ActionAsync(CampaignActionRequest r)
    {
        using var db = connectionFactory.CreateConnection();
        return await db.ExecuteScalarAsync<int>("dbo.usp_Campaign_Action",
            new { r.CampaignId, r.CompanyId, Action = r.Action.ToUpperInvariant(), r.UserId }, commandType: Sp);
    }

    public async Task<CampaignTemplateDto?> TemplateGetAsync(int templateId, int companyId)
    {
        using var db = connectionFactory.CreateConnection();
        return await db.QueryFirstOrDefaultAsync<CampaignTemplateDto>("dbo.usp_CampaignTemplate_Get", new { TemplateId = templateId, CompanyId = companyId }, commandType: Sp);
    }

    public async Task<List<CampaignTemplateRowDto>> TemplateListAsync(int companyId, string audienceType)
    {
        using var db = connectionFactory.CreateConnection();
        return (await db.QueryAsync<CampaignTemplateRowDto>("dbo.usp_CampaignTemplate_List", new { CompanyId = companyId, AudienceType = Type(audienceType) }, commandType: Sp)).ToList();
    }

    public async Task<int> TemplateSaveAsync(CampaignTemplateDto t)
    {
        if (string.IsNullOrWhiteSpace(t.Name)) throw new ArgumentException("Give the template a name.");
        if (string.IsNullOrWhiteSpace(t.Subject)) throw new ArgumentException("Enter the subject line.");
        using var db = connectionFactory.CreateConnection();
        try
        {
            return await db.ExecuteScalarAsync<int>("dbo.usp_CampaignTemplate_Save", new
            {
                t.TemplateId, t.CompanyId, Name = t.Name.Trim(), AudienceType = Type(t.AudienceType), Subject = t.Subject.Trim(), t.DesignJson, t.IsActive, t.UserId
            }, commandType: Sp);
        }
        catch (Microsoft.Data.SqlClient.SqlException ex) when (ex.Number == 51011)
        {
            throw new ArgumentException(ex.Message);
        }
    }

    public async Task<int> TemplateDeleteAsync(int templateId, int companyId)
    {
        using var db = connectionFactory.CreateConnection();
        return await db.ExecuteScalarAsync<int>("dbo.usp_CampaignTemplate_Delete", new { TemplateId = templateId, CompanyId = companyId }, commandType: Sp);
    }

    public async Task<List<CampaignRunningDto>> SenderRunningAsync()
    {
        using var db = connectionFactory.CreateConnection();
        return (await db.QueryAsync<CampaignRunningDto>("dbo.usp_Campaign_SenderRunning", commandType: Sp)).ToList();
    }

    public async Task<List<CampaignPendingDto>> SenderNextAsync(int campaignId, int batch, string? channel = null)
    {
        using var db = connectionFactory.CreateConnection();
        return (await db.QueryAsync<CampaignPendingDto>("dbo.usp_Campaign_SenderNext",
            new { CampaignId = campaignId, Batch = Math.Clamp(batch, 1, 500), Channel = channel is "E" or "W" ? channel : null }, commandType: Sp)).ToList();
    }

    public async Task<bool> SenderMarkAsync(CampaignMarkRequest r)
    {
        using var db = connectionFactory.CreateConnection();
        var msg = r.Message is { Length: > 500 } ? r.Message[..500] : r.Message;
        return await db.ExecuteScalarAsync<bool?>("dbo.usp_Campaign_SenderMark",
            new { r.RecipientId, Status = r.Status == "S" ? "S" : "F", Message = msg }, commandType: Sp) ?? false;
    }

    public async Task SenderFinishAsync(int campaignId)
    {
        using var db = connectionFactory.CreateConnection();
        await db.ExecuteAsync("dbo.usp_Campaign_SenderFinish", new { CampaignId = campaignId }, commandType: Sp);
    }

    public async Task OptOutAsync(CampaignOptOutRequest r)
    {
        using var db = connectionFactory.CreateConnection();
        await db.ExecuteAsync("dbo.usp_Campaign_OptOut", new { r.CompanyId, r.Email, r.CampaignId, Phone = NormalPhone(r.Phone) }, commandType: Sp);
    }
}
