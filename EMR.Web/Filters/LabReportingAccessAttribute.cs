using EMR.Web.Services;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.AspNetCore.Mvc.ViewFeatures;

namespace EMR.Web.Filters;

/// <summary>
/// Lab Reporting Entry and Image Reporting (their screens, data and save calls) are open only to a user flagged
/// "Is Lab Technician" or "Is Pathologist" in User Master - a super admin, or a user holding the Administrator role, is
/// not checked (see <see cref="ILabReportingEligibility"/>). This applies whatever the page permissions say; both must pass.
/// Everyone else gets the Access Denied page, or a 403 JSON for the page's AJAX calls.
/// Print / print-log / audit-history actions are shared with other screens (Report Dispatch, Pathologist Dashboard)
/// and are not gated.
/// </summary>
[AttributeUsage(AttributeTargets.Method | AttributeTargets.Class)]
public sealed class LabReportingAccessAttribute : Attribute, IAsyncActionFilter
{
    public const string DeniedMessage =
        "Lab Reporting is available only to users marked as Lab Technician or Pathologist in User Master.";

    /// <summary>Branch Master > Is Lab = 0: the branch does no lab reporting (Lab Reporting Entry, Microbiology Reporting).</summary>
    public const string NotLabBranchMessage =
        "This branch is not a lab branch (Branch Master > Is Lab is off), so Lab Reporting and Microbiology Reporting cannot be done here. " +
        "Switch to a lab branch, or ask an administrator to turn on Is Lab for this branch.";
    private static readonly string[] LabBranchControllers = ["LabReporting", "MicrobiologyReporting"];

    public async Task OnActionExecutionAsync(ActionExecutingContext context, ActionExecutionDelegate next)
    {
        // the branch first: on a branch with Is Lab = 0 these screens are closed to everyone, administrators included
        var controllerName = context.ActionDescriptor.RouteValues.TryGetValue("controller", out var cn) ? cn ?? "" : "";
        if (LabBranchControllers.Contains(controllerName, StringComparer.OrdinalIgnoreCase))
        {
            var http = context.HttpContext;
            var branchId = EMR.Web.Extensions.ClaimsPrincipalExtensions.GetCurrentBranchId(http.User) ?? http.Session.GetInt32("SelectedBranchId");
            if (branchId is > 0)
            {
                var db = http.RequestServices.GetRequiredService<EMR.Web.Data.ApplicationDbContext>();
                var isLab = await Microsoft.EntityFrameworkCore.EntityFrameworkQueryableExtensions.FirstOrDefaultAsync(
                    db.BranchMasters.Where(b => b.BranchId == branchId).Select(b => (bool?)b.IsLab));
                if (isLab == false)
                {
                    Deny(context, NotLabBranchMessage, notLabBranch: true, userName: null);
                    return;
                }
            }
        }

        var eligibility = await context.HttpContext.RequestServices.GetRequiredService<ILabReportingEligibility>()
            .CheckAsync(context.HttpContext);
        if (eligibility.Allowed)
        {
            await next();
            return;
        }

        Deny(context, DeniedMessage, notLabBranch: false, userName: eligibility.UserName);
    }

    private static void Deny(ActionExecutingContext context, string message, bool notLabBranch, string? userName)
    {
        var action = context.ActionDescriptor.RouteValues.TryGetValue("action", out var a) ? a ?? string.Empty : string.Empty;
        bool wantsJson = action.EndsWith("Json", StringComparison.OrdinalIgnoreCase)
                         || action.EndsWith("ForDropdown", StringComparison.OrdinalIgnoreCase)
                         || context.HttpContext.Request.Headers.XRequestedWith == "XMLHttpRequest";
        if (wantsJson)
        {
            context.Result = new JsonResult(new { success = false, message }) { StatusCode = StatusCodes.Status403Forbidden };
            return;
        }

        var controller = context.Controller as Controller;
        context.Result = new ViewResult
        {
            ViewName = "~/Views/LabReporting/AccessDenied.cshtml",   // one page for both screens
            StatusCode = StatusCodes.Status403Forbidden,
            ViewData = new ViewDataDictionary(controller?.ViewData ?? new ViewDataDictionary(
                    new Microsoft.AspNetCore.Mvc.ModelBinding.EmptyModelMetadataProvider(), context.ModelState))
            {
                Model = new LabReportingDeniedViewModel { UserName = userName ?? "You", NotLabBranch = notLabBranch, Message = message }
            }
        };
    }
}

public class LabReportingDeniedViewModel
{
    public string UserName { get; set; } = string.Empty;
    /// <summary>The branch has Is Lab = 0 (Branch Master): the page says so instead of the user-flag text.</summary>
    public bool NotLabBranch { get; set; }
    public string? Message { get; set; }
}
