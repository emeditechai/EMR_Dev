using EMR.Api.Models;

namespace EMR.Api.Services;

/// <summary>
/// Scheduled Doctor IP commission. Every few minutes it asks which branches are due: Hospital Settings mode
/// Automatic / Both, the branch's run time reached, and not yet run today (Doctor_IP_Commission_RunLog).
/// Franchise (Agent IP) commission is checked the same way with its own Hospital Settings mode and time
/// (AgentIpComputeMode / AgentIpAutoRunTime) and its own run log (Agent_IP_Commission_RunLog), SQLScripts/2690.
/// Times are the server's local time.
/// </summary>
public class DoctorIpCommissionBackgroundService(
    IServiceProvider serviceProvider,
    ILogger<DoctorIpCommissionBackgroundService> logger,
    IConfiguration configuration) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        if (!configuration.GetValue("DoctorIpCommission:Enabled", true))
        {
            logger.LogInformation("Doctor IP Commission scheduler is disabled in appsettings.");
            return;
        }

        var poll = TimeSpan.FromMinutes(Math.Clamp(configuration.GetValue("DoctorIpCommission:PollMinutes", 5), 1, 60));
        logger.LogInformation("Doctor IP Commission scheduler started; checking every {Minutes} minute(s).", poll.TotalMinutes);

        using var timer = new PeriodicTimer(poll);
        do
        {
            try
            {
                await RunDueBranchesAsync(agent: false);
                await RunDueBranchesAsync(agent: true);
            }
            catch (Exception ex)
            {
                logger.LogError(ex, "Doctor IP Commission scheduler: check failed.");
            }
        }
        while (await WaitAsync(timer, stoppingToken));
    }

    private static async Task<bool> WaitAsync(PeriodicTimer timer, CancellationToken token)
    {
        try { return await timer.WaitForNextTickAsync(token); }
        catch (OperationCanceledException) { return false; }
    }

    private async Task RunDueBranchesAsync(bool agent)
    {
        using var scope = serviceProvider.CreateScope();
        var service = scope.ServiceProvider.GetRequiredService<IDoctorIpCommissionService>();
        var now = DateTime.Now;

        var party = agent ? "Agent IP" : "Doctor IP";

        foreach (var branch in await service.GetDueBranchesAsync(now, agent))
        {
            var runId = await service.StartRunAsync(branch.Branch_ID, now, agent);
            if (runId == null) continue;   // another instance took today's run

            int items = 0, failed = 0;
            decimal commission = 0;
            string? message = null;
            var schedules = new List<DoctorIpCommissionDueSchedule>();
            try
            {
                schedules = (await service.GetDueSchedulesAsync(now, branch.Branch_ID, agent)).ToList();
                schedules.ForEach(s => s.Agent = agent);
                foreach (var s in schedules)
                {
                    try
                    {
                        var results = (await service.CalculateAsync(new DoctorIpCommissionCalculateRequest
                        {
                            Agent = s.Agent,
                            BranchId = s.Branch_ID,
                            DoctorId = s.Doctor_ID,
                            FromDate = s.Period_From,
                            ToDate = s.Period_To,
                            CompanyId = s.CompanyId,
                            UserId = null,
                            Source = "AUTO"
                        })).ToList();
                        items += results.Sum(r => r.Items_Computed);
                        commission += results.Sum(r => r.Total_Commission);
                    }
                    catch (Exception ex)
                    {
                        failed++;
                        message = ex.Message;
                        logger.LogError(ex, "{Party} Commission: branch {BranchId}, {DoctorId} ({Frequency}) failed.",
                            party, s.Branch_ID, s.Doctor_ID, s.Frequency_Of_Disbursal);
                    }
                }
            }
            catch (Exception ex)
            {
                failed++;
                message = ex.Message;
                logger.LogError(ex, "{Party} Commission: branch {BranchId} failed.", party, branch.Branch_ID);
            }

            await service.FinishRunAsync(runId.Value, schedules.Count, items, commission, failed,
                message is { Length: > 500 } ? message[..500] : message, agent);
            logger.LogInformation("{Party} Commission: branch {BranchId} scheduled run done - {Schedules} period(s) due, {Items} item(s), commission {Commission}, {Failed} failure(s).",
                party, branch.Branch_ID, schedules.Count, items, EMR.Common.EmrCurrency.Number(commission), failed);
        }
    }
}
