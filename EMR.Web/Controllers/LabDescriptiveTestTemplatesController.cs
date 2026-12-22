using EMR.Web.ApiClients;
using EMR.Web.ApiClients.Models;
using EMR.Web.Extensions;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Controllers;

[Authorize]
public class LabDescriptiveTestTemplatesController(
    ILabDescriptiveTestTemplateApiClient templateApiClient,
    ILabMasterDashboardService dashboardService,
    IAuditLogService auditLogService,
    ReportSectionService reportSections) : Controller
{
    // ── Section names (SQLScripts/2681): the hospital's own list, managed from the Index page ──
    [HttpGet]
    public async Task<IActionResult> SectionNames()
        => Json(await reportSections.ListAsync(User.GetCompanyId()));

    public record SectionNameInput(int SectionId, string? SectionName, int SortOrder, bool IsMandatory, bool IsActive);

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> SaveSectionName([FromBody] SectionNameInput m)
    {
        try
        {
            var r = await reportSections.SaveAsync(User.GetCompanyId(), m.SectionId, m.SectionName ?? "", m.SortOrder,
                m.IsMandatory, m.IsActive, User.GetUserId());
            await auditLogService.LogAsync("Report Section Name", m.SectionId == 0 ? "Create" : "Edit",
                $"Section '{m.SectionName}' saved" + (r.TemplatesRenamed > 0 ? $"; renamed in {r.TemplatesRenamed} template section(s)" : ""),
                User.GetUserId(), User.GetCurrentBranchId() ?? 1);
            return Json(new { ok = true, r.SectionId, r.TemplatesRenamed });
        }
        catch (Microsoft.Data.SqlClient.SqlException ex) when (ex.Number >= 50000)
        {
            return Json(new { ok = false, message = ex.Message });
        }
    }

    [HttpGet]
    public async Task<IActionResult> Index(bool? status = null, string? search = null)
    {
        var companyId = User.GetCompanyId();

        try
        {
            var items = (await templateApiClient.GetGroupedListAsync(status, search, companyId)).ToList();
            var dashboard = await dashboardService.GetDashboardAsync(companyId, "LabDescriptiveTestTemplates");

            var model = new LabDescriptiveTestTemplateIndexViewModel
            {
                Templates = items,
                SelectedStatus = status,
                SearchTerm = search,
                Dashboard = dashboard,
                StatusOptions = new List<SelectListItem>
                {
                    new() { Value = "true", Text = "Active Only", Selected = status == true },
                    new() { Value = "false", Text = "Inactive Only", Selected = status == false }
                }
            };

            return View(model);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = "Descriptive Test Template";
            return View("ApiDown");
        }
    }

    [HttpGet]
    public IActionResult Create()
    {
        var model = new LabDescriptiveTestTemplateFormViewModel
        {
            CompanyId = User.GetCompanyId(),
            IsActive = true,
            Section_Sequence = 1
        };

        return View(model);
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Create(LabDescriptiveTestTemplateFormViewModel model)
    {
        if (!ModelState.IsValid)
            return View(model);

        try
        {
            var req = new LabDescriptiveTestTemplateCreateRequestModel
            {
                Test_ID = model.Test_ID,
                Section_Name = model.Section_Name,
                Section_Sequence = model.Section_Sequence,
                Is_Mandatory = model.Is_Mandatory,
                Default_Content_Html = model.Default_Content_Html,
                Placeholder_Tags = model.Placeholder_Tags,
                Modality = model.Modality,
                Body_Part = model.Body_Part,
                Laterality = model.Laterality,
                Contrast_Required = model.Contrast_Required,
                Contrast_Agent = model.Contrast_Agent,
                Views_Projections = model.Views_Projections,
                Preparation_Instructions = model.Preparation_Instructions,
                CompanyId = User.GetCompanyId(),
                UserId = User.GetUserId()
            };

            var newId = await templateApiClient.CreateAsync(req);

            await auditLogService.LogAsync(
                "Create Descriptive Test Template",
                "Create",
                $"Created Descriptive Test Template '{model.Section_Name}' with ID #{newId}",
                User.GetUserId(),
                User.GetCurrentBranchId() ?? 1
            );

            TempData["SuccessMessage"] = $"Template section '{model.Section_Name}' created successfully.";
            return RedirectToAction(nameof(Index));
        }
        catch (InvalidOperationException ex)
        {
            ModelState.AddModelError(string.Empty, ex.Message);
            return View(model);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = "Create Descriptive Test Template";
            return View("ApiDown");
        }
    }

    // 2704: a test can have several named templates. id = any section of a template (the list sends its first one);
    // an old link may send a test's id, which opens the test's first template.
    private async Task<List<LabDescriptiveTestTemplateModel>> TemplateSectionsAsync(int id, bool testIdFallback = true)
    {
        LabDescriptiveTestTemplateModel? one = null;
        try { one = await templateApiClient.GetByIdAsync(id); }
        catch (HttpRequestException ex) when (ex.StatusCode == System.Net.HttpStatusCode.NotFound) { }
        if (one == null || one.CompanyId != User.GetCompanyId())
            return !testIdFallback ? [] : (await templateApiClient.GetByTestIdAsync(id)).Where(s => s.CompanyId == User.GetCompanyId())
                .OrderBy(s => s.Section_Sequence).ToList();
        return (await templateApiClient.GetListAsync(testId: one.Test_ID, companyId: one.CompanyId, templateName: one.Template_Name))
            .OrderBy(s => s.Section_Sequence).ToList();
    }

    private static string CopyName(string name, IEnumerable<string> taken)
    {
        var used = new HashSet<string>(taken, StringComparer.OrdinalIgnoreCase);
        var baseName = name.Length > 140 ? name[..140] : name;
        var candidate = $"{baseName} (copy)";
        for (var n = 2; used.Contains(candidate); n++) candidate = $"{baseName} (copy {n})";
        return candidate;
    }

    [HttpGet]
    public async Task<IActionResult> BatchCreate(int? copyFrom = null)
    {
        var model = new LabDescriptiveTestTemplateBatchFormViewModel
        {
            CompanyId = User.GetCompanyId(),
            Template_Name = "",
            Sections = []   // the user adds each section (Add Section)
        };

        // Copy: the new template starts with the other template's details and every section (with its content)
        if (copyFrom is > 0)
        {
            try
            {
                var src = await TemplateSectionsAsync(copyFrom.Value);
                if (src.Count > 0)
                {
                    var f = src[0];
                    var names = (await templateApiClient.GetListAsync(testId: f.Test_ID, companyId: f.CompanyId)).Select(x => x.Template_Name);
                    model.Test_ID = f.Test_ID;
                    model.Test_Name = $"{f.Test_Name} ({f.Test_Code})";
                    model.Template_Name = CopyName(f.Template_Name, names);
                    model.CopiedFrom = f.Template_Name;
                    model.Modality = f.Modality;
                    model.Body_Part = f.Body_Part;
                    model.Laterality = f.Laterality;
                    model.Contrast_Required = f.Contrast_Required;
                    model.Contrast_Agent = f.Contrast_Agent;
                    model.Views_Projections = f.Views_Projections;
                    model.Preparation_Instructions = f.Preparation_Instructions;
                    model.Sections = src.Where(x => x.IsActive).Select(x => new LabDescriptiveTestTemplateSectionViewModel
                    {
                        Section_Name = x.Section_Name,
                        Section_Sequence = x.Section_Sequence,
                        Is_Mandatory = x.Is_Mandatory,
                        Default_Content_Html = x.Default_Content_Html,
                        Placeholder_Tags = x.Placeholder_Tags,
                        IsActive = true
                    }).ToList();
                }
            }
            catch (HttpRequestException)
            {
                ViewData["PageName"] = "Create Template (Multi-Section)";
                return View("ApiDown");
            }
        }

        return View(model);
    }

    // The templates a test already has (for the Create page: names in use, and View)
    [HttpGet]
    public async Task<IActionResult> TestTemplates(int testId)
    {
        var rows = await templateApiClient.GetListAsync(testId: testId, companyId: User.GetCompanyId());
        return Json(rows.GroupBy(x => x.Template_Name, StringComparer.OrdinalIgnoreCase).Select(g =>
        {
            var first = g.OrderBy(x => x.Template_ID).First();
            return new
            {
                name = first.Template_Name,
                sections = g.Count(),
                viewUrl = Url.ActionEncrypted(nameof(Details), new { id = first.Template_ID }),
                copyUrl = Url.ActionEncrypted(nameof(BatchCreate), new { copyFrom = first.Template_ID })
            };
        }));
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> BatchCreate(LabDescriptiveTestTemplateBatchFormViewModel model)
    {
        if (model.Sections == null || model.Sections.Count == 0)
        {
            ModelState.AddModelError(string.Empty, "At least one section is required.");
            return View(model);
        }

        if (!ModelState.IsValid)
            return View(model);

        try
        {
            var req = new LabDescriptiveTestTemplateBatchCreateRequestModel
            {
                Test_ID = model.Test_ID,
                Template_Name = model.Template_Name?.Trim(),
                Modality = model.Modality,
                Body_Part = model.Body_Part,
                Laterality = model.Laterality,
                Contrast_Required = model.Contrast_Required,
                Contrast_Agent = model.Contrast_Agent,
                Views_Projections = model.Views_Projections,
                Preparation_Instructions = model.Preparation_Instructions,
                CompanyId = User.GetCompanyId(),
                UserId = User.GetUserId(),
                Sections = model.Sections.Select(s => new LabDescriptiveTestTemplateSectionRequestModel
                {
                    Section_Name = s.Section_Name,
                    Section_Sequence = s.Section_Sequence,
                    Is_Mandatory = s.Is_Mandatory,
                    Default_Content_Html = s.Default_Content_Html,
                    Placeholder_Tags = s.Placeholder_Tags
                }).ToList()
            };

            var ids = await templateApiClient.BatchCreateAsync(req);

            await auditLogService.LogAsync(
                "Batch Create Descriptive Test Template",
                "Create",
                $"Created template '{model.Template_Name}' ({ids.Count} sections) for Test ID #{model.Test_ID}",
                User.GetUserId(),
                User.GetCurrentBranchId() ?? 1
            );

            TempData["SuccessMessage"] = $"Template '{model.Template_Name?.Trim()}' created with {ids.Count} section(s).";
            return RedirectToAction(nameof(Index));
        }
        catch (InvalidOperationException ex)
        {
            ModelState.AddModelError(string.Empty, ex.Message);
            return View(model);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = "Create Template (Multi-Section)";
            return View("ApiDown");
        }
    }

    [HttpGet]
    public async Task<IActionResult> Edit(int id)
    {
        try
        {
            var sections = await TemplateSectionsAsync(id);
            if (sections.Count == 0)
            {
                TempData["ErrorMessage"] = "No template sections found for this test.";
                return RedirectToAction(nameof(Index));
            }

            var first = sections.First();
            var model = new LabDescriptiveTestTemplateBatchFormViewModel
            {
                CompanyId = first.CompanyId,
                Test_ID = first.Test_ID,
                Test_Name = first.Test_Name,
                Template_Name = first.Template_Name,
                OriginalTemplate_Name = first.Template_Name,
                Key_Template_ID = sections.Min(s => s.Template_ID),
                Modality = first.Modality,
                Body_Part = first.Body_Part,
                Laterality = first.Laterality,
                Contrast_Required = first.Contrast_Required,
                Contrast_Agent = first.Contrast_Agent,
                Views_Projections = first.Views_Projections,
                Preparation_Instructions = first.Preparation_Instructions,
                Sections = sections.OrderBy(s => s.Section_Sequence).Select(s => new LabDescriptiveTestTemplateSectionViewModel
                {
                    Template_ID = s.Template_ID,
                    Section_Name = s.Section_Name,
                    Section_Sequence = s.Section_Sequence,
                    Is_Mandatory = s.Is_Mandatory,
                    Default_Content_Html = s.Default_Content_Html,
                    Placeholder_Tags = s.Placeholder_Tags,
                    IsActive = s.IsActive
                }).ToList()
            };

            return View(model);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = "Edit Report Template";
            return View("ApiDown");
        }
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Edit(int id, LabDescriptiveTestTemplateBatchFormViewModel model, int[]? deletedTemplateIds = null)
    {
        if (model.Sections == null || model.Sections.Count == 0)
        {
            ModelState.AddModelError(string.Empty, "At least one section is required.");
            return View(model);
        }

        if (!ModelState.IsValid)
            return View(model);

        try
        {
            var req = new LabDescriptiveTestTemplateBatchUpdateRequestModel
            {
                Test_ID = model.Test_ID,
                Template_Name = model.Template_Name?.Trim(),
                OriginalTemplate_Name = model.OriginalTemplate_Name,
                Modality = model.Modality,
                Body_Part = model.Body_Part,
                Laterality = model.Laterality,
                Contrast_Required = model.Contrast_Required,
                Contrast_Agent = model.Contrast_Agent,
                Views_Projections = model.Views_Projections,
                Preparation_Instructions = model.Preparation_Instructions,
                UserId = User.GetUserId(),
                Sections = model.Sections.Select(s => new LabDescriptiveTestTemplateSectionUpdateRequestModel
                {
                    Template_ID = s.Template_ID,
                    Section_Name = s.Section_Name,
                    Section_Sequence = s.Section_Sequence,
                    Is_Mandatory = s.Is_Mandatory,
                    Default_Content_Html = s.Default_Content_Html,
                    Placeholder_Tags = s.Placeholder_Tags,
                    IsActive = s.IsActive
                }).ToList()
            };

            await templateApiClient.BatchUpdateAsync(req);

            // sections removed with the x on the Edit page (only ones that belong to this test)
            var removed = 0;
            if (deletedTemplateIds is { Length: > 0 })
            {
                var own = (await templateApiClient.GetListAsync(testId: model.Test_ID, companyId: User.GetCompanyId(), templateName: model.Template_Name?.Trim()))
                    .Select(s => s.Template_ID).ToHashSet();
                foreach (var tid in deletedTemplateIds.Distinct().Where(own.Contains))
                {
                    await templateApiClient.DeleteAsync(tid);
                    removed++;
                }
            }

            await auditLogService.LogAsync(
                "Batch Update Descriptive Test Template",
                "Edit",
                $"Updated template '{model.Template_Name}' ({model.Sections.Count} sections) for Test ID #{model.Test_ID}",
                User.GetUserId(),
                User.GetCurrentBranchId() ?? 1
            );

            TempData["SuccessMessage"] = $"{model.Sections.Count} template section(s) updated successfully." + (removed > 0 ? $" {removed} section(s) deleted." : "");
            return RedirectToAction(nameof(Index));
        }
        catch (InvalidOperationException ex)
        {
            ModelState.AddModelError(string.Empty, ex.Message);
            return View(model);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = "Edit Report Template";
            return View("ApiDown");
        }
    }

    [HttpGet]
    public async Task<IActionResult> Details(int id)
    {
        try
        {
            // the list's View button sends the template's first section id (2704); an older link may send the test's id
            var sections = await TemplateSectionsAsync(id);
            if (sections.Count == 0)
            {
                TempData["ErrorMessage"] = "Template not found.";
                return RedirectToAction(nameof(Index));
            }

            ViewBag.Sections = sections;
            return View(sections[0]);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = "Descriptive Test Template Details";
            return View("ApiDown");
        }
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> ToggleStatus(int id, bool isActive)
    {
        try
        {
            var req = new LabDescriptiveTestTemplateToggleStatusRequestModel
            {
                Template_ID = id,
                IsActive = isActive,
                UserId = User.GetUserId()
            };

            await templateApiClient.ToggleStatusAsync(req);

            await auditLogService.LogAsync(
                "Toggle Descriptive Test Template Status",
                "ToggleStatus",
                $"Toggled status for Template #{id} to {(isActive ? "Active" : "Inactive")}",
                User.GetUserId(),
                User.GetCurrentBranchId() ?? 1
            );

            TempData["SuccessMessage"] = "Status updated successfully.";
        }
        catch (Exception ex)
        {
            TempData["ErrorMessage"] = ex.Message;
        }

        return RedirectToAction(nameof(Index));
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> Delete(int id)
    {
        try
        {
            await templateApiClient.DeleteAsync(id);

            await auditLogService.LogAsync(
                "Delete Descriptive Test Template",
                "Delete",
                $"Deleted Descriptive Test Template #{id}",
                User.GetUserId(),
                User.GetCurrentBranchId() ?? 1
            );

            TempData["SuccessMessage"] = "Template deleted successfully.";
        }
        catch (Exception ex)
        {
            TempData["ErrorMessage"] = ex.Message;
        }

        return RedirectToAction(nameof(Index));
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public async Task<IActionResult> DeleteTemplate(int templateId)
    {
        try
        {
            var sectionList = await TemplateSectionsAsync(templateId, testIdFallback: false);

            if (sectionList.Count == 0)
            {
                TempData["ErrorMessage"] = "No template sections found for this test.";
                return RedirectToAction(nameof(Index));
            }

            foreach (var section in sectionList)
                await templateApiClient.DeleteAsync(section.Template_ID);

            await auditLogService.LogAsync(
                "Delete Descriptive Test Template (All Sections)",
                "Delete",
                $"Deleted template '{sectionList.First().Template_Name}' ({sectionList.Count} sections) for Test ID #{sectionList.First().Test_ID} ({sectionList.First().Test_Name})",
                User.GetUserId(),
                User.GetCurrentBranchId() ?? 1
            );

            TempData["SuccessMessage"] = $"Template '{sectionList.First().Template_Name}' ({sectionList.Count} sections) deleted.";
        }
        catch (Exception ex)
        {
            TempData["ErrorMessage"] = ex.Message;
        }

        return RedirectToAction(nameof(Index));
    }

    [HttpGet]
    public async Task<IActionResult> SearchRadiologyTests(string? term)
    {
        var companyId = User.GetCompanyId();
        var tests = await templateApiClient.GetRadiologyTestsAsync(companyId, term);
        return Json(tests.Select(t => new { id = t.Test_ID, text = $"{t.Test_Name} ({t.Test_Code})" }));
    }
}
