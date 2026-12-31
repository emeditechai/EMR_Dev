using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Html;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

/// <summary>
/// Help Center > Patient Flow Chart: the OPD and LAB flow from booking to report dispatch, to present to a
/// client, and its PDF. No data is read: the charts and the PDF are the files of EMR.Web/PatientFlow, both made by
/// Docs/PatientFlow/build_flowchart.py - change the flow there and run it.
/// </summary>
[Authorize]
[EMR.Shared.Security.PublicEndpoint]   // part of the help: for everyone who is signed in, whatever their role
public class PatientFlowController(IWebHostEnvironment env) : Controller
{
    private string FileOf(string name) => Path.Combine(env.ContentRootPath, "PatientFlow", name);

    [HttpGet]
    public async Task<IActionResult> Index()
    {
        var charts = FileOf("charts.html");
        if (!System.IO.File.Exists(charts)) return NotFound("The flow chart file is missing on the server (PatientFlow/charts.html).");
        // the page addresses in the charts start at the site root: add the folder when the site runs in one
        var html = await System.IO.File.ReadAllTextAsync(charts);
        return View(new HtmlString(html.Replace("href=\"/", $"href=\"{Request.PathBase}/")));
    }

    [HttpGet]
    public IActionResult ExportPdf()
    {
        var pdf = FileOf("patient-flow.pdf");
        return System.IO.File.Exists(pdf)
            ? PhysicalFile(pdf, "application/pdf", "OPD and LAB Patient Flow.pdf")
            : NotFound("The PDF file is missing on the server (PatientFlow/patient-flow.pdf).");
    }
}
