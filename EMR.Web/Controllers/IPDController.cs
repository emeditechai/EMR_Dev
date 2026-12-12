using System.Globalization;
using System.Text.Json;
using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>IPD > IPD Dashboard (SQLScripts/2423, 2648 usp_Api_Ipd_Dashboard + usp_Api_Ipd_DashboardMoney): census, beds by ward,
/// patients in the hospital now, admission advice from OPD.</summary>
[Authorize]
public class IPDController(IpdApiClient api, ILogger<IPDController> logger) : Controller
{
    public IActionResult Index() => User.GetCurrentBranchId() is null ? RedirectToAction("SelectBranch", "Account") : View();

    /// <summary>
    /// Census, beds by ward, patients in the hospital (no money: SQLScripts/2648) and the pending admission advice from OPD,
    /// read together. Page links are made here, encrypted (JavaScript cannot encrypt): a patient row opens the patient page,
    /// an advice row opens New Admission filled from the advice.
    /// </summary>
    [HttpGet]
    public Task<IActionResult> DashboardData() => Read(async () =>
    {
        var dashTask = api.SetsAsync("/dashboard");
        var adviceTask = AdviceAsync();
        var sets = await dashTask;
        var advice = await adviceTask;
        var patients = sets.ElementAtOrDefault(2);
        return new
        {
            tiles = sets.First(0), wards = sets.ElementAtOrDefault(1), patients, links = Url.IpdPatientLinks(patients, null),
            advice,
            adviceLinks = (advice?.Items() ?? []).Select(r => r.I("AdviceId")).Where(i => i > 0).Distinct()
                .ToDictionary(i => i.ToString(CultureInfo.InvariantCulture), i => Url.ActionEncrypted("New", "IpdAdmission", new { adviceId = i }))
        };
    });

    /// <summary>The advice list is extra: when it cannot be read the dashboard still opens (without the advice box).</summary>
    private async Task<JsonElement?> AdviceAsync()
    {
        try { return await api.GetAsync("/advice" + IpdApiClient.Q(("status", "PENDING"))); }
        catch (Exception ex) when (ex is InvalidOperationException or HttpRequestException)
        {
            logger.LogWarning(ex, "IPD dashboard: admission advice not read");
            return null;   // a default JsonElement cannot be serialised
        }
    }

    /// <summary>Bill / advance / balance of the patients in the hospital (SQLScripts/2648), fetched after the dashboard is drawn.</summary>
    [HttpGet]
    public Task<IActionResult> DashboardMoney() => Read(async () => await api.GetAsync("/dashboard/money"));

    private async Task<IActionResult> Read(Func<Task<object>> call)
    {
        try { return Json(new { success = true, data = await call() }); }
        catch (InvalidOperationException ex) { return Json(new { success = false, error = ex.Message }); }
        catch (HttpRequestException ex)
        {
            logger.LogWarning(ex, "IPD dashboard: API unreachable");
            return Json(new { success = false, error = "The EMR API is not reachable. Try again in a moment." });
        }
    }
}
