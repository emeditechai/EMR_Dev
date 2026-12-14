using System.Net;
using System.Text.Json;
using Microsoft.AspNetCore.DataProtection;

namespace EMR.Web.Services.Campaigns;

/// <summary>Turns a campaign and one recipient into the email that is sent (and the preview / test email).</summary>
public static class CampaignMail
{
    public const string OptOutPurpose = "Campaign.OptOut.v1";
    /// <summary>The campaign picture is an inline part of the email: &lt;img src="cid:campaign-image"&gt; (SQLScripts/2665).</summary>
    public const string ImageCid = "campaign-image";

    /// <summary>Subject and full HTML (common layout, hospital in the header; patients get an unsubscribe line). With a
    /// picture (<paramref name="imagePlacement"/> TOP or BOTTOM) the email shows it above or below the message.</summary>
    public static (string Subject, string Html) Render(string subject, string htmlBody, IReadOnlyDictionary<string, string?> values,
                                                       string hospital, string? unsubscribeUrl, string? imagePlacement = null)
    {
        var htmlValues = values.ToDictionary(v => v.Key, v => (string?)WebUtility.HtmlEncode(v.Value ?? ""));
        var body = EmailTemplateDesigner.Fill(htmlBody, htmlValues);
        if (imagePlacement is "TOP" or "BOTTOM")
        {
            var img = $"<div style=\"margin:{(imagePlacement == "TOP" ? "0 0 18px" : "6px 0 18px")};\"><img src=\"cid:{ImageCid}\" alt=\"\" width=\"536\" "
                      + "style=\"display:block;width:100%;max-width:100%;height:auto;border:0;border-radius:8px;\" /></div>\n";
            body = imagePlacement == "TOP" ? img + body : body + "\n" + img;
        }
        var footer = unsubscribeUrl is null ? null
            : $"You are receiving this because you are a patient of {WebUtility.HtmlEncode(hospital)}. "
              + $"<a href=\"{WebUtility.HtmlEncode(unsubscribeUrl)}\" style=\"color:#644098;\">Unsubscribe</a> from these emails.";
        return (EmailTemplateDesigner.Fill(subject, values).Trim(), EmailLayout.Wrap(body, organisation: hospital, footerHtml: footer));
    }

    /// <summary>The picture as an inline part of one email (a new stream each time: a sent attachment is consumed).</summary>
    public static System.Net.Mail.Attachment InlineImage(byte[] data, string contentType, string fileName)
    {
        var a = new System.Net.Mail.Attachment(new MemoryStream(data), fileName, contentType) { ContentId = ImageCid };
        a.ContentDisposition!.Inline = true;
        return a;
    }

    public static string? UnsubscribeUrl(IDataProtectionProvider dp, string? baseUrl, int companyId, int campaignId, string email)
    {
        if (string.IsNullOrWhiteSpace(baseUrl)) return null;
        var token = dp.CreateProtector(OptOutPurpose).Protect($"{companyId}|{campaignId}|{email.Trim().ToLowerInvariant()}");
        return $"{baseUrl.TrimEnd('/')}/Campaign/Unsubscribe/{Uri.EscapeDataString(token)}";
    }

    /// <summary>The WhatsApp "stop these messages" link of a patient (the phone is kept as "tel:" + number).</summary>
    public static string? StopUrl(IDataProtectionProvider dp, string? baseUrl, int companyId, int campaignId, string phone) =>
        string.IsNullOrWhiteSpace(phone) ? null : UnsubscribeUrl(dp, baseUrl, companyId, campaignId, "tel:" + phone.Trim());
}

/// <summary>How fast one channel's campaign messages go out: at most <see cref="PerMinute"/> a minute, one by one with
/// <see cref="GapSeconds"/> between them. From appsettings Campaigns:{Channel}:PerMinute / GapSeconds; the channel's
/// default applies when the section is missing (e.g. a server that keeps its old appsettings.json).</summary>
public sealed record CampaignPace(int PerMinute, int GapSeconds)
{
    public static CampaignPace For(IConfiguration c, ICampaignChannel ch) =>
        new(Math.Clamp(c.GetValue($"Campaigns:{ch.Name}:PerMinute", ch.DefaultPace.PerMinute), 1, 600),
            Math.Clamp(c.GetValue($"Campaigns:{ch.Name}:GapSeconds", ch.DefaultPace.GapSeconds), 0, 60));
    /// <summary>Minutes to send <paramref name="messages"/> at this pace (a window takes a minute, or longer when the gaps add up to more).</summary>
    public int Minutes(int messages) => messages <= 0 ? 0 : (int)Math.Ceiling(Math.Ceiling(messages / (double)PerMinute) * Math.Max(1.0, PerMinute * GapSeconds / 60.0));
}

/// <summary>
/// Utility > Campaigns sender (SQLScripts/2299, 2665, 2666). Paced bulk sending that never blocks, the same for every
/// channel (<see cref="ICampaignChannel"/>: email, WhatsApp, ... - the vendor sits behind the channel, not in here):
/// <list type="bullet">
/// <item>One lane per channel, running side by side, so a slow channel never holds up another (or the page).</item>
/// <item>Each lane works in one-minute windows: it claims at most PerMinute messages (shared fairly between the campaigns
/// that are sending), sends them one by one with GapSeconds between them, then waits out the rest of the minute.
/// 1000 people at 10 a minute take about 100 minutes.</item>
/// <item>Rows are claimed in the database before sending (2666), so two app instances never send the same message.</item>
/// <item>All waiting is asynchronous; "Send now", Retry and a scheduled start wake the lanes at once.</item>
/// </list>
/// Data goes through EMR.Api (api/campaigns/sender/*, service token). Each message ends Sent, Failed (with the reason)
/// or Skipped; a cancelled campaign stops after the message in hand.
/// Settings: Campaigns:Enabled; Campaigns:Email:PerMinute (10) / GapSeconds (5); Campaigns:WhatsApp:PerMinute (10) / GapSeconds (6).
/// </summary>
public sealed class CampaignSenderService(IServiceProvider services, ILogger<CampaignSenderService> logger, IConfiguration config) : BackgroundService
{
    private static readonly TimeSpan Idle = TimeSpan.FromSeconds(20);
    /// <summary>The batch window: a minute (Campaigns:WindowSeconds only for testing).</summary>
    private TimeSpan Window => TimeSpan.FromSeconds(Math.Clamp(config.GetValue("Campaigns:WindowSeconds", 60), 5, 600));
    private readonly System.Collections.Concurrent.ConcurrentDictionary<char, SemaphoreSlim> wake = new();

    /// <summary>Starts the lanes now instead of at their next check (after Send now / Retry). Returns at once.</summary>
    public void Wake()
    {
        foreach (var s in wake.Values)
            try { if (s.CurrentCount == 0) s.Release(); } catch (SemaphoreFullException) { }
    }

    /// <summary>The pace of each channel by its letter (for the page's time estimates).</summary>
    public IReadOnlyDictionary<char, CampaignPace> Paces()
    {
        using var scope = services.CreateScope();
        return scope.ServiceProvider.GetServices<ICampaignChannel>().ToDictionary(c => c.Code, c => CampaignPace.For(config, c));
    }

    protected override Task ExecuteAsync(CancellationToken stoppingToken)
    {
        if (!config.GetValue("Campaigns:Enabled", true)) { logger.LogInformation("Campaign sender is disabled in appsettings."); return Task.CompletedTask; }
        List<char> codes;
        using (var scope = services.CreateScope()) codes = scope.ServiceProvider.GetServices<ICampaignChannel>().Select(c => c.Code).Distinct().ToList();
        return Task.WhenAll(codes.Select(code => Lane(code, wake.GetOrAdd(code, _ => new SemaphoreSlim(0, 1)), stoppingToken)));
    }

    /// <summary>One channel's loop: a window of paced sends, then the rest of the minute (or idle until woken).</summary>
    private async Task Lane(char code, SemaphoreSlim signal, CancellationToken token)
    {
        await Task.Yield();
        var assets = new Dictionary<int, CampaignAsset>();
        while (!token.IsCancellationRequested)
        {
            var started = DateTime.UtcNow;
            var sent = 0;
            try { sent = await WindowAsync(code, assets, token); }
            catch (OperationCanceledException) when (token.IsCancellationRequested) { break; }
            catch (Exception ex) { logger.LogWarning(ex, "Campaign sender (lane {Lane}): window failed.", code); }

            try
            {
                if (sent == 0) await signal.WaitAsync(Idle, token);   // nothing to send: sleep until woken (or the next check, for scheduled campaigns)
                else
                {
                    // something sent: keep the pace - the next window starts a window after this one started; a Wake()
                    // meanwhile does not cut this short (it only ends an idle wait), so the per-minute limit always holds
                    var wait = Window - (DateTime.UtcNow - started);
                    if (wait > TimeSpan.Zero) await Task.Delay(wait, token);
                }
            }
            catch (OperationCanceledException) { break; }
        }
    }

    /// <summary>One minute's batch of one lane; returns how many messages were tried.</summary>
    private async Task<int> WindowAsync(char code, Dictionary<int, CampaignAsset> assets, CancellationToken token)
    {
        using var scope = services.CreateScope();
        var sp = scope.ServiceProvider;
        var api = sp.GetRequiredService<EMR.Web.ApiClients.ICampaignApiClient>();
        var channel = sp.GetServices<ICampaignChannel>().First(c => c.Code == code);
        var pace = CampaignPace.For(config, channel);

        var running = (await api.SenderRunningAsync())   // also starts scheduled campaigns whose time has come
            .Where(c => CampaignChannelSet.Includes(c.Channel, code)).ToList();
        foreach (var gone in assets.Keys.Except(running.Select(c => c.CampaignId)).ToList()) assets.Remove(gone);
        if (running.Count == 0) return 0;

        // this minute's budget, shared fairly: each campaign gets its part, taken in turns
        var share = (int)Math.Ceiling(pace.PerMinute / (double)running.Count);
        var queues = new List<(EMR.Web.ApiClients.CampaignRunning C, Queue<EMR.Web.ApiClients.CampaignPending> Q)>();
        foreach (var c in running)
        {
            var rows = await api.SenderNextAsync(c.CampaignId, share, code.ToString());
            if (rows.Count > 0) queues.Add((c, new Queue<EMR.Web.ApiClients.CampaignPending>(rows)));
            else await api.SenderFinishAsync(c.CampaignId);   // completes it when nothing of any channel is left
        }

        var stopped = new HashSet<int>();
        var tried = 0;
        while (tried < pace.PerMinute && queues.Any(q => q.Q.Count > 0 && !stopped.Contains(q.C.CampaignId)))
        {
            foreach (var (c, q) in queues)
            {
                if (q.Count == 0 || stopped.Contains(c.CampaignId) || tried >= pace.PerMinute) continue;
                token.ThrowIfCancellationRequested();
                if (tried > 0 && pace.GapSeconds > 0) await Task.Delay(TimeSpan.FromSeconds(pace.GapSeconds), token);   // the few seconds between messages
                var r = q.Dequeue();
                tried++;
                if (!assets.TryGetValue(c.CampaignId, out var asset))
                    assets[c.CampaignId] = asset = new CampaignAsset { Image = c.HasImage ? await api.SenderImageAsync(c.CampaignId, c.CompanyId) : null };
                var values = Fields(r.FieldsJson);
                values["HospitalName"] = c.HospitalName;
                (bool Ok, string Message) result;
                try { result = await channel.SendAsync(c, r, values, asset, token); }
                catch (Exception ex) when (ex is not OperationCanceledException) { result = (false, ex.Message); }
                if (!await api.SenderMarkAsync(r.RecipientId, result.Ok, result.Ok ? null : result.Message))
                    stopped.Add(c.CampaignId);   // cancelled meanwhile: its claimed rows were skipped by the cancel
            }
        }
        foreach (var (c, _) in queues) await api.SenderFinishAsync(c.CampaignId);
        if (tried > 0) logger.LogInformation("Campaign sender ({Channel}): {Count} message(s) this minute.", channel.Name, tried);
        return tried;
    }

    private static Dictionary<string, string?> Fields(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return [];
        try { return JsonSerializer.Deserialize<Dictionary<string, string?>>(json) ?? []; } catch (JsonException) { return []; }
    }
}
