using EMR.Web.ApiClients;
using Microsoft.AspNetCore.DataProtection;

namespace EMR.Web.Services.Campaigns;

/// <summary>
/// Utility > Campaigns (SQLScripts/2665, 2666): a channel a campaign message goes out on. The sender
/// (<see cref="CampaignSenderService"/>) only knows this contract - batching, pacing, claiming and results are the same for
/// every channel - so the vendor behind a channel can change without touching the sender: email goes through
/// <see cref="IEmailService"/> (any SMTP server), WhatsApp through <see cref="IWhatsAppService"/> (the provider set up in
/// Settings > WhatsApp). A new channel (e.g. SMS) is one more implementation registered in Program.cs.
/// </summary>
public interface ICampaignChannel
{
    /// <summary>The recipient row's channel letter (CampaignRecipient.Channel): E email, W WhatsApp.</summary>
    char Code { get; }
    /// <summary>For logs and settings: Campaigns:{Name}:PerMinute / GapSeconds.</summary>
    string Name { get; }
    /// <summary>Default pace when appsettings has none.</summary>
    CampaignPace DefaultPace { get; }
    /// <summary>Sends one message. <paramref name="asset"/> is kept per campaign by the caller (picture, upload link).</summary>
    Task<(bool Ok, string Message)> SendAsync(CampaignRunning campaign, CampaignPending recipient, IReadOnlyDictionary<string, string?> values,
                                              CampaignAsset asset, CancellationToken token);
}

/// <summary>What a channel may keep for one campaign between messages: the picture and, where the channel needs it, the
/// provider's link to the uploaded picture.</summary>
public sealed class CampaignAsset
{
    public CampaignImage? Image { get; init; }
    public string? MediaUrl { get; set; }
    public string? MediaError { get; set; }
    /// <summary>The country code of the sending branch's WhatsApp settings (looked up once per campaign).</summary>
    public string? CountryCode { get; set; }
}

/// <summary>Which channels a campaign uses (Campaign.Channel EMAIL / WHATSAPP / BOTH).</summary>
public static class CampaignChannelSet
{
    public static bool Includes(string? campaignChannel, char code) => (campaignChannel?.ToUpperInvariant() ?? "EMAIL") switch
    {
        "BOTH" => code is 'E' or 'W',
        "WHATSAPP" => code == 'W',
        _ => code == 'E'
    };
}

/// <summary>Email: the campaign HTML in the common layout, the picture inline, patients get an unsubscribe link; sent with
/// the SMTP settings of the campaign's "send from" branch.</summary>
public sealed class CampaignEmailChannel(IEmailService email, IDataProtectionProvider dp) : ICampaignChannel
{
    public char Code => 'E';
    public string Name => "Email";
    public CampaignPace DefaultPace => new(10, 5);

    public async Task<(bool Ok, string Message)> SendAsync(CampaignRunning c, CampaignPending r, IReadOnlyDictionary<string, string?> values,
                                                           CampaignAsset asset, CancellationToken token)
    {
        if (string.IsNullOrWhiteSpace(r.Email)) return (false, "No email address.");
        var unsubscribe = c.AudienceType == "P" ? CampaignMail.UnsubscribeUrl(dp, c.BaseUrl, c.CompanyId, c.CampaignId, r.Email) : null;
        var image = asset.Image;
        var (subject, html) = CampaignMail.Render(c.Subject, c.HtmlBody, values, c.HospitalName, unsubscribe, image?.Placement);
        return await email.SendEmailAsync(c.BranchId, r.Email.Trim(), subject, html,
            image is null ? null : [CampaignMail.InlineImage(image.Data, image.ContentType, image.FileName)]);
    }
}

/// <summary>WhatsApp: the campaign text with the picture as an image message (text as its caption; a text longer than a
/// caption goes first on its own); patients get a "stop" link. The picture is uploaded to the provider once per campaign.</summary>
public sealed class CampaignWhatsAppChannel(IWhatsAppService whatsApp, ICampaignApiClient api, IDataProtectionProvider dp,
                                            ILogger<CampaignWhatsAppChannel> logger) : ICampaignChannel
{
    public char Code => 'W';
    public string Name => "WhatsApp";
    public CampaignPace DefaultPace => new(10, 6);

    public async Task<(bool Ok, string Message)> SendAsync(CampaignRunning c, CampaignPending r, IReadOnlyDictionary<string, string?> values,
                                                           CampaignAsset asset, CancellationToken token)
    {
        if (string.IsNullOrWhiteSpace(r.Phone)) return (false, "No mobile number.");
        asset.CountryCode ??= (await whatsApp.GetActiveConfigAsync(c.BranchId))?.DefaultCountryCode ?? "";
        var to = CampaignWhatsApp.InternationalPhone(r.Phone, asset.CountryCode);
        if (asset.Image is not null && asset.MediaUrl is null && asset.MediaError is null) await UploadAsync(c, asset);
        if (asset.MediaError is not null) return (false, asset.MediaError);

        var stop = c.AudienceType == "P" ? CampaignMail.StopUrl(dp, c.BaseUrl, c.CompanyId, c.CampaignId, r.Phone) : null;
        var text = CampaignWhatsApp.Render(c.WhatsAppText ?? "", values, stop);
        if (text.Length > CampaignWhatsApp.MaxText) text = text[..CampaignWhatsApp.MaxText];
        var refId = c.CampaignId > 0 ? c.CampaignId : (int?)null;
        WhatsAppSendResult sent;
        if (asset.MediaUrl is not null && text.Length > CampaignWhatsApp.MaxCaption)
        {
            sent = await whatsApp.SendTextMessageAsync(to, text, c.BranchId, "CAMPAIGN", refId);
            if (sent.Success) sent = await whatsApp.SendTextMessageAsync(to, "", c.BranchId, "CAMPAIGN", refId, imageUrl: asset.MediaUrl);
        }
        else sent = await whatsApp.SendTextMessageAsync(to, text, c.BranchId, "CAMPAIGN", refId, imageUrl: asset.MediaUrl);
        return (sent.Success, sent.Success ? "" : sent.ErrorMessage ?? "WhatsApp did not accept the message.");
    }

    /// <summary>Uploads the picture once; the link is kept on the campaign and reused for some hours (provider links expire).</summary>
    private async Task UploadAsync(CampaignRunning c, CampaignAsset asset)
    {
        var image = asset.Image!;
        if (!string.IsNullOrWhiteSpace(image.MediaUrl) && image.MediaUrlAt > DateTime.Now.AddHours(-12)) { asset.MediaUrl = image.MediaUrl; return; }
        var url = await whatsApp.UploadMediaAsync(image.Data, image.ContentType, c.BranchId);
        if (string.IsNullOrWhiteSpace(url))
        {
            logger.LogWarning("Campaign {Id}: the picture could not be uploaded to WhatsApp.", c.CampaignId);
            asset.MediaError = "The picture could not be uploaded to WhatsApp (check Settings > WhatsApp). Use Retry failed to send again.";
            return;
        }
        asset.MediaUrl = url;
        if (c.CampaignId > 0) await api.SenderMediaAsync(c.CampaignId, url);
    }
}
