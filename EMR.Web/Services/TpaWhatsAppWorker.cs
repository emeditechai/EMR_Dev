using System.Data;
using Dapper;
using EMR.Web.Data;

namespace EMR.Web.Services;

/// <summary>
/// TPA status messages to the patient (SQLScripts/2698, Hospital Settings > IPD > TPA "WhatsApp the Patient at Each TPA
/// Status", off by default). Every 5 minutes between 08:00 and 21:00, usp_IpdTpa_NotifyDue finds the insured admissions
/// whose TPA status changed (pre-auth sent, query, approved, enhancement sent, final sent / approved, rejected), records
/// each change once and claims the ones to send; they go through the branch's WhatsApp set-up (IWhatsAppService) and are
/// marked SENT / FAILED on dbo.IpdTpaNotify. A case seen for the first time when the switch is turned on is recorded
/// without a message, so switching it on does not message every open case.
/// </summary>
public sealed class TpaWhatsAppWorker(IServiceScopeFactory scopeFactory, ILogger<TpaWhatsAppWorker> logger) : BackgroundService
{
    private static readonly TimeSpan Interval = TimeSpan.FromMinutes(5);
    private const int SendFromHour = 8, SendUntilHour = 21;

    private sealed class Due
    {
        public int NotifyId { get; set; }
        public int AdmissionId { get; set; }
        public int BranchId { get; set; }
        public string? Mobile { get; set; }
        public string EventCode { get; set; } = "";
        public int? LanguageId { get; set; }
        public string? PatientName { get; set; }
        public string? IpNo { get; set; }
        public string? HospitalName { get; set; }
        public string? TpaName { get; set; }
        public decimal? ApprovedAmount { get; set; }
        public string? TpaRefNo { get; set; }
        public string? PreAuthNo { get; set; }
    }

    private const int English = 1;   // LanguageMaster 'en'

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        try { await Task.Delay(TimeSpan.FromMinutes(2), stoppingToken); } catch (OperationCanceledException) { return; }
        while (!stoppingToken.IsCancellationRequested)
        {
            var hour = DateTime.Now.Hour;
            if (hour >= SendFromHour && hour < SendUntilHour)
            {
                try { await RunOnceAsync(stoppingToken); }
                catch (Exception ex) when (!stoppingToken.IsCancellationRequested) { logger.LogError(ex, "[IPD-TPA-WA] Run failed"); }
            }
            try { await Task.Delay(Interval, stoppingToken); } catch (OperationCanceledException) { return; }
        }
    }

    public async Task<int> RunOnceAsync(CancellationToken ct = default)
    {
        using var scope = scopeFactory.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<IDbConnectionFactory>();
        var whatsApp = scope.ServiceProvider.GetRequiredService<IWhatsAppService>();
        using var con = db.CreateConnection();
        var due = (await con.QueryAsync<Due>("dbo.usp_IpdTpa_NotifyDue", new { Take = 30 }, commandType: CommandType.StoredProcedure)).ToList();
        var sent = 0;
        foreach (var d in due)
        {
            ct.ThrowIfCancellationRequested();
            string state, detail, text = "";
            try
            {
                // SQLScripts/2699: Settings > Notification Templates - the patient's language, else the (editable) English text
                var values = new Dictionary<string, string?>
                {
                    ["PatientName"] = d.PatientName, ["IpNo"] = d.IpNo, ["HospitalName"] = d.HospitalName, ["TpaName"] = d.TpaName ?? "your insurer / TPA",
                    ["ApprovedAmount"] = d.ApprovedAmount is > 0 ? EMR.Common.EmrCurrency.Format(d.ApprovedAmount.Value) : null,
                    ["TpaRefNo"] = d.TpaRefNo, ["PreAuthNo"] = d.PreAuthNo
                };
                var english = await NotifyLanguage.WhatsAppAsync(con, d.BranchId, d.EventCode, English, values,
                    $"Dear {d.PatientName}, there is an update on your insurance (cashless) request. IP No. {d.IpNo} - {d.HospitalName}", logger);
                text = d.LanguageId is > 0 and not English ? await NotifyLanguage.WhatsAppAsync(con, d.BranchId, d.EventCode, d.LanguageId, values, english, logger) : english;
                var res = await whatsApp.SendTextMessageAsync(d.Mobile!, text, d.BranchId, "IPDTPA", d.AdmissionId);
                state = res.Success ? "SENT" : "FAILED";
                detail = res.Success ? $"Sent to {d.Mobile}" : (res.ErrorMessage ?? "WhatsApp did not accept the message.");
                if (res.Success) sent++;
            }
            catch (Exception ex) { state = "FAILED"; detail = ex.Message; }
            await con.ExecuteAsync("dbo.usp_IpdTpa_NotifyMark", new { d.NotifyId, State = state, Detail = detail, MessageText = text }, commandType: CommandType.StoredProcedure);
        }
        if (due.Count > 0) logger.LogInformation("[IPD-TPA-WA] {Sent} of {Due} TPA status message(s) sent", sent, due.Count);
        return sent;
    }
}
