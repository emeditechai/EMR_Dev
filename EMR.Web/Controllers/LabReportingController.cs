using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Http;
using System.Threading.Tasks;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using EMR.Web.ApiClients;
using EMR.Web.ApiClients.Models;
using EMR.Web.Extensions;
using EMR.Web.Models.DTOs;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;

using System.Linq;
using Microsoft.AspNetCore.Mvc.Rendering;
using Microsoft.EntityFrameworkCore;

namespace EMR.Web.Controllers
{
    [Authorize]
    public class LabReportingController(
        ILabReportingApiClient labReportingApiClient,
        ILabCriticalApiClient labCriticalApiClient,
        ILabOrderApiClient labOrderApiClient,
        ISampleCollectionApiClient sampleCollectionApiClient,
        ILabSampleRejectionReasonApiClient rejectionReasonApiClient,
        IAuditLogService auditLogService,
        EMR.Web.Data.ApplicationDbContext dbContext,
        Microsoft.AspNetCore.Hosting.IWebHostEnvironment env,
        ILabReportingConditionApiClient conditionApiClient,
        ILabReportPdfService reportPdfService,
        ILabReportEmailService labReportEmailService,
        ILabReportWhatsAppService labReportWhatsAppService,
        ILabFormulaParameterApiClient labFormulaApiClient,
        IQueryStringEncryptionService encryptionService,
        EMR.Shared.Security.IActionPermissionGuard permissionGuard,
        ILabParameterOptionApiClient parameterOptionApiClient) : Controller
    {
        [HttpGet]
        [EMR.Web.Filters.LabReportingAccess]
        public async Task<IActionResult> Index(
            DateTime? fromDate,
            DateTime? toDate,
            string? dateFilterType = "CollectionDate",
            string? statusFilter = "All",
            string? search = null,
            int? departmentId = null,
            int? categoryId = null,
            int? subCategoryId = null)
        {
            int branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;

            var today = DateTime.Today;
            var effectiveFrom = fromDate ?? today;
            var effectiveTo = toDate.HasValue
                ? (toDate.Value.TimeOfDay == TimeSpan.Zero ? toDate.Value.Date.AddDays(1).AddSeconds(-1) : toDate.Value)
                : today.AddDays(1).AddSeconds(-1);

            // Department Access (User Master): only orders / tests of the user's LAB departments
            var scope = await GetLabDepartmentScopeAsync();
            if (departmentId.HasValue && !scope.Allows(departmentId)) departmentId = null;

            // The orders and the card counts are loaded by the page itself (GetHeadersJson) right after it opens, so the
            // list is not read here as well (it was read twice per visit). Filter lists load together.
            var categoriesTask = GetScopedCategoriesAsync(departmentId, scope);
            var subCategoriesTask = labOrderApiClient.GetSubCategoriesAsync(categoryId);
            await Task.WhenAll(categoriesTask, subCategoriesTask);

            var departmentOptions = scope.Departments
                .Select(x => new SelectListItem { Value = x.Value, Text = x.Text })
                .ToList();

            var categoryOptions = categoriesTask.Result
                .Select(x => new SelectListItem { Value = x.CategoryId.ToString(), Text = x.CategoryName })
                .ToList();

            var subCategoryOptions = subCategoriesTask.Result
                .Select(x => new SelectListItem { Value = x.SubCategoryId.ToString(), Text = x.SubCategoryName })
                .ToList();

            var viewModel = new LabReportingDashboardViewModel
            {
                BranchId = branchId,
                FromDate = effectiveFrom,
                ToDate = effectiveTo,
                DateFilterType = dateFilterType ?? "CollectionDate",
                StatusFilter = statusFilter ?? "All",
                Search = search,
                DepartmentId = departmentId,
                CategoryId = categoryId,
                SubCategoryId = subCategoryId,
                DepartmentOptions = departmentOptions,
                CategoryOptions = categoryOptions,
                SubCategoryOptions = subCategoryOptions,
                DepartmentScopeRestricted = scope.Restricted,
                DepartmentScopeNames = scope.Departments.Select(d => d.Text).ToList()
            };

            return View(viewModel);
        }

        [HttpGet]
        [EMR.Web.Filters.LabReportingAccess]
        public async Task<IActionResult> GetCategoriesForDropdown(int? departmentId)
        {
            var scope = await GetLabDepartmentScopeAsync();
            if (departmentId.HasValue && !scope.Allows(departmentId)) return Json(Array.Empty<object>());
            var categories = await GetScopedCategoriesAsync(departmentId, scope);
            return Json(categories.Select(c => new { value = c.CategoryId, text = c.CategoryName }));
        }

        [HttpGet]
        [EMR.Web.Filters.LabReportingAccess]
        public async Task<IActionResult> GetSubCategoriesForDropdown(int? categoryId)
        {
            var subCategories = await labOrderApiClient.GetSubCategoriesAsync(categoryId);
            return Json(subCategories.Select(s => new { value = s.SubCategoryId, text = s.SubCategoryName }));
        }

        /// <summary>
        /// Hospital Settings > LAB > "Pathologist approval required" for the current branch. When it is on, a report
        /// is approved only from the Pathologist Dashboard, so this screen neither shows nor accepts an approval.
        /// </summary>
        private async Task<bool> PathologistApprovalRequiredAsync()
        {
            var branchId = CurrentBranchId();
            return await dbContext.HospitalSettings
                .AsNoTracking()
                .Where(s => s.BranchId == branchId)
                .Select(s => (bool?)s.PathologistApprovalRequired)
                .FirstOrDefaultAsync() ?? false;
        }

        /// <summary>Hospital Settings > LAB > Custom Print on LAB Report Print Button for the current branch (SQLScripts/2635).</summary>
        private async Task<bool> CustomPrintAsync()
        {
            var branchId = CurrentBranchId();
            return await dbContext.HospitalSettings
                .AsNoTracking()
                .Where(s => s.BranchId == branchId)
                .Select(s => (bool?)s.LabReportCustomPrint)
                .FirstOrDefaultAsync() ?? true;
        }

        /// <summary>
        /// The branch whose samples the Report Entry screen works on. On a partially transferred bill each branch
        /// only sees its own tests: the ones it kept, plus the ones transferred to it and received.
        /// </summary>
        private int CurrentBranchId()
            => User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;

        /// <summary>
        /// LAB departments the logged-in user may report on: User Master > Department Access (Users.DepartmentIds)
        /// limited to active departments of Type LAB. Super admin is not restricted (Ids = null).
        /// </summary>
        private sealed record LabDepartmentScope(bool Restricted, HashSet<int> Ids, List<SelectListItem> Departments)
        {
            /// <summary>Value for the list procedure: null = unrestricted, "" = no department.</summary>
            public string? Csv => Restricted ? string.Join(",", Ids.OrderBy(i => i)) : null;
            public bool Allows(int? departmentId) => !Restricted || (departmentId.HasValue && Ids.Contains(departmentId.Value));
        }

        private LabDepartmentScope? _labScope;

        private async Task<LabDepartmentScope> GetLabDepartmentScopeAsync()
        {
            if (_labScope != null) return _labScope;

            var labDepartments = (await labOrderApiClient.GetDepartmentsAsync()).ToList();   // active, Type = LAB
            if (User.IsSuperAdmin())
            {
                return _labScope = new LabDepartmentScope(false, labDepartments.Select(d => d.DepartmentId).ToHashSet(),
                    labDepartments.Select(d => new SelectListItem(d.DepartmentName, d.DepartmentId.ToString())).ToList());
            }

            var userId = User.GetUserId();
            var csv = await dbContext.Users.AsNoTracking().Where(u => u.Id == userId).Select(u => u.DepartmentIds).FirstOrDefaultAsync();
            var granted = (csv ?? string.Empty).Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .Select(s => int.TryParse(s, out var id) ? id : 0).Where(id => id > 0).ToHashSet();
            var allowed = labDepartments.Where(d => granted.Contains(d.DepartmentId)).ToList();

            return _labScope = new LabDepartmentScope(true, allowed.Select(d => d.DepartmentId).ToHashSet(),
                allowed.Select(d => new SelectListItem(d.DepartmentName, d.DepartmentId.ToString())).ToList());
        }

        /// <summary>
        /// Calculated parameters of this order (Lab Master &gt; Lab Formula Component), keyed by test code.
        /// The hint shows the formula with test names instead of codes where the test is on the order.
        /// </summary>
        private Task<Dictionary<string, LabFormulaTargetInfo>> GetFormulaTargetsAsync(int labOrderId, LabReportingOrderDetailDto detail)
            => LoadFormulaTargetsAsync(labFormulaApiClient, User.GetCompanyId(), labOrderId, detail);

        /// <summary>The order's calculated parameters (Lab Master > Lab Formula Component), by target test code.</summary>
        internal static async Task<Dictionary<string, LabFormulaTargetInfo>> LoadFormulaTargetsAsync(
            ILabFormulaParameterApiClient labFormulaApiClient, int companyId, int labOrderId, LabReportingOrderDetailDto detail)
        {
            var targets = new Dictionary<string, LabFormulaTargetInfo>(StringComparer.OrdinalIgnoreCase);
            try
            {
                var formulas = await labFormulaApiClient.GetForOrderAsync(labOrderId, companyId);
                var names = detail.Items
                    .Where(i => !string.IsNullOrWhiteSpace(i.TestCode))
                    .GroupBy(i => i.TestCode!, StringComparer.OrdinalIgnoreCase)
                    .ToDictionary(g => g.Key, g => g.First().TestName, StringComparer.OrdinalIgnoreCase);

                foreach (var f in formulas)
                {
                    var hint = System.Text.RegularExpressions.Regex.Replace(f.FormulaExpression ?? "", @"\[([^\]]+)\]",
                        m => names.TryGetValue(m.Groups[1].Value.Trim(), out var n) ? n : m.Groups[1].Value.Trim());
                    targets[f.TargetTestCode] = new LabFormulaTargetInfo
                    {
                        TestCode = f.TargetTestCode,
                        TestName = f.TargetTestName,
                        Expression = f.FormulaExpression ?? string.Empty,
                        Hint = hint,
                        RoundingPrecision = f.RoundingPrecision,
                        ValidityCondition = f.ValidityCondition
                    };
                }
            }
            catch (HttpRequestException)
            {
                // the page still works: without the configuration nothing is auto-calculated
            }
            return targets;
        }

        /// <summary>
        /// Report Entry calls this while the technician types: every calculated parameter of the order is
        /// worked out on the server from its configured formula, never in the browser.
        /// </summary>
        [HttpPost]
        [EMR.Web.Filters.LabReportingAccess]
        public async Task<IActionResult> CalculateFormulasJson([FromBody] LabFormulaEvaluateRequestModel request)
        {
            if (request == null || request.LabOrderId <= 0)
                return Json(new { success = false, message = "A valid lab order is required." });

            try
            {
                request.CompanyId = User.GetCompanyId();
                var results = await labFormulaApiClient.EvaluateAsync(request);
                return Json(new { success = true, results });
            }
            catch (HttpRequestException)
            {
                return Json(new { success = false, message = "The calculation service is not reachable. Please retry." });
            }
        }

        /// <summary>Keeps only the tests of the user's departments on a reporting detail (Entry page / JSON).</summary>
        private static void ApplyDepartmentScope(LabReportingOrderDetailDto detail, LabDepartmentScope scope)
        {
            if (!scope.Restricted || detail.Items == null) return;
            detail.Items = detail.Items.Where(i => scope.Allows(i.DepartmentID)).ToList();
        }

        /// <summary>The Reporting Types reported on Lab Report Entry: Numeric, and (SQLScripts/2619) Select and Text tests that
        /// are not part of a Microbiology profile - those are given to this page by ufn_Lab_ReportingTypeKey.</summary>
        private static readonly HashSet<string> LabEntryReportingTypes = new(StringComparer.OrdinalIgnoreCase) { "Numeric", "Select", "Text" };

        private static bool IsReportingType(LabReportingItemDto i, string type) =>
            string.Equals((i.ReportingType ?? "Numeric").Trim(), type, StringComparison.OrdinalIgnoreCase);

        /// <summary>Keeps only the tests reported on Lab Report Entry (Numeric, Select, Text - see LabEntryReportingTypes).</summary>
        private static void FilterNumericReportingOnly(LabReportingOrderDetailDto? detail)
        {
            if (detail?.Items == null) return;
            detail.Items = detail.Items
                .Where(i => LabEntryReportingTypes.Contains((i.ReportingType ?? "Numeric").Trim()))
                .ToList();
        }

        /// <summary>Categories of the chosen department, or of all the user's departments when none is chosen.</summary>
        private async Task<List<CategoryDto>> GetScopedCategoriesAsync(int? departmentId, LabDepartmentScope scope)
        {
            if (!scope.Restricted || departmentId.HasValue)
                return (await labOrderApiClient.GetCategoriesAsync(departmentId)).ToList();

            var list = new List<CategoryDto>();
            foreach (var id in scope.Ids)
                list.AddRange(await labOrderApiClient.GetCategoriesAsync(id));
            return list.GroupBy(c => c.CategoryId).Select(g => g.First()).OrderBy(c => c.CategoryName).ToList();
        }

        [HttpGet]
        [EMR.Web.Filters.LabReportingAccess]
        public async Task<IActionResult> Entry(int labOrderId)
        {
            if (labOrderId <= 0)
                return RedirectToAction(nameof(Index));

            var detail = await labReportingApiClient.GetDetailAsync(labOrderId, CurrentBranchId(), "Numeric");
            if (detail == null)
            {
                TempData["ErrorMessage"] = "Reporting order details not found or no eligible collected in-house tests.";
                return RedirectToAction(nameof(Index));
            }

            // Department Access: only the tests of the user's LAB departments are shown / editable
            var scope = await GetLabDepartmentScopeAsync();
            ApplyDepartmentScope(detail, scope);
            if (scope.Restricted && detail.Items.Count == 0)
            {
                TempData["ErrorMessage"] = "This order has no test in your departments (User Master > Department Access).";
                return RedirectToAction(nameof(Index));
            }

            // Lab Report Entry belongs only to Numeric Report tests
            FilterNumericReportingOnly(detail);

            // Microbiology (Reporting Type Template) tests of the bill are reported on Microbiology Report Entry:
            // a bill with only those opens there (links from Un-Authorize, reports ...), a mixed bill links to it.
            async Task<bool> HasTemplateTestsAsync()
            {
                try
                {
                    var template = await labReportingApiClient.GetDetailAsync(labOrderId, CurrentBranchId(), LabReportTypes.Template);
                    return template?.Items is { Count: > 0 };
                }
                catch (HttpRequestException) { return false; /* the link is a convenience only */ }
            }

            if (detail.Items.Count == 0)
            {
                if (await HasTemplateTestsAsync())
                    return this.RedirectToActionEncrypted("Entry", "MicrobiologyReporting", new { labOrderId });
                TempData["ErrorMessage"] = "This order does not contain any eligible Numeric report tests.";
                return RedirectToAction(nameof(Index));
            }

            // The page's other data are independent of each other: loaded together (same API calls as before), so the page
            // waits for the slowest one instead of all of them in a row. The database settings below stay one at a time.
            var companyId = User.GetCompanyId();
            var branchForSerial = CurrentBranchId();
            var templateTask = HasTemplateTestsAsync();
            var statusesTask = labReportingApiClient.GetStatusesAsync();
            var sampleStatusesTask = sampleCollectionApiClient.GetStatusesAsync();
            var rejectionReasonsTask = rejectionReasonApiClient.GetListAsync(status: true, companyId: companyId);
            // B2B partner (Franchise / Company) for the banner; display-only, so a failure must never block the page.
            async Task<LabReportClientDto?> B2BClientAsync()
            {
                try { return (await labReportingApiClient.GetPrintMetaAsync(labOrderId))?.Client; }
                catch { return null; /* banner-only */ }
            }
            var b2bClientTask = B2BClientAsync();
            var formulaTask = GetFormulaTargetsAsync(labOrderId, detail);
            // SQLScripts/2514: Lab Serial No (one per lab order on this page) while the branch requires it
            var labSerialTask = HttpContext.RequestServices.GetRequiredService<LabSerialNoApiClient>().GetAsync(labOrderId, LabSerialNoApiClient.Lab, branchForSerial);
            // SQLScripts/2619: answers of the Select tests answered from the Lab Parameter Options (none for an all-Numeric bill)
            var picklistTask = MicrobiologyReportingController.LoadPicklistOptionsAsync(parameterOptionApiClient, companyId, detail.Items);
            await Task.WhenAll(templateTask, statusesTask, sampleStatusesTask, rejectionReasonsTask, b2bClientTask, formulaTask, labSerialTask, picklistTask);

            if (templateTask.Result)
                ViewData["RelatedReportLink"] = ("MicrobiologyReporting", "Microbiology Report Entry", "This bill also has microbiology tests");
            ViewData["FormulaTargets"] = formulaTask.Result;

            var viewModel = new LabReportingEntryPageViewModel
            {
                PathologistApprovalRequired = await PathologistApprovalRequiredAsync(),
                CustomPrint = await CustomPrintAsync(),
                B2BClient = b2bClientTask.Result,
                Detail = detail,
                Statuses = statusesTask.Result,
                SampleCollectionStatuses = sampleStatusesTask.Result,
                RejectionReasons = rejectionReasonsTask.Result.ToList(),
                PicklistOptions = picklistTask.Result
            };

            var labSerial = labSerialTask.Result;
            ViewBag.LabSerialRequired = labSerial.Required;
            ViewBag.LabSerialNo = labSerial.LabSerialNo;
            return View(viewModel);
        }

        [HttpGet]
        [EMR.Web.Filters.LabReportingAccess]
        public async Task<IActionResult> GetHeadersJson(
            DateTime? fromDate,
            DateTime? toDate,
            string? dateFilterType = "CollectionDate",
            string? statusFilter = "All",
            string? search = null,
            int? departmentId = null,
            int? categoryId = null,
            int? subCategoryId = null,
            string? patientSource = null)
        {
            int branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;

            var today = DateTime.Today;
            var effectiveFrom = fromDate ?? today;
            var effectiveTo = toDate.HasValue
                ? (toDate.Value.TimeOfDay == TimeSpan.Zero ? toDate.Value.Date.AddDays(1).AddSeconds(-1) : toDate.Value)
                : today.AddDays(1).AddSeconds(-1);

            var scope = await GetLabDepartmentScopeAsync();
            if (departmentId.HasValue && !scope.Allows(departmentId)) departmentId = null;

            var headerResult = await labReportingApiClient.GetHeaderListAsync(
                branchId, effectiveFrom, effectiveTo, dateFilterType, statusFilter, search, departmentId, categoryId, subCategoryId, scope.Csv, reportingType: "Numeric", patientSource: patientSource);
            // Save Draft is no longer part of the flow (entry starts at Submit): the "Draft" bucket now means
            // "some tests further along than others on this bill", shown as In Progress as on Image Reporting.
            LabImageReportingController.RelabelDraftAsInProgress(headerResult);

            var encMap = headerResult.Headers.ToDictionary(
                h => h.LabOrderId,
                h => encryptionService.EncryptParameters(new Dictionary<string, string?> { ["labOrderId"] = h.LabOrderId.ToString() }));

            return Json(new
            {
                success = true,
                stats = headerResult.Stats,
                headers = headerResult.Headers,
                encMap
            });
        }

        [HttpGet]
        [EMR.Web.Filters.LabReportingAccess]
        public async Task<IActionResult> GetDetailJson(int labOrderId)
        {
            if (labOrderId <= 0)
                return Json(new { success = false, message = "Valid LabOrderId is required." });

            var detail = await labReportingApiClient.GetDetailAsync(labOrderId, CurrentBranchId(), "Numeric");
            if (detail == null)
                return Json(new { success = false, message = "Reporting details not found." });

            var scope = await GetLabDepartmentScopeAsync();
            ApplyDepartmentScope(detail, scope);
            if (scope.Restricted && detail.Items.Count == 0)
                return Json(new { success = false, message = "This order has no test in your departments (User Master > Department Access)." });

            FilterNumericReportingOnly(detail);
            if (detail.Items.Count == 0)
                return Json(new { success = false, message = "This order does not contain any eligible Numeric report tests." });

            var statuses = await labReportingApiClient.GetStatusesAsync();

            return Json(new
            {
                success = true,
                detail = detail,
                statuses = statuses
            });
        }

        // ── Delta check trend (SQLScripts/2295) ─────────────────────────────────────────────────────────────
        /// <summary>The patient's last 5 earlier results of a test (same rule as the row's "Previous" value: other orders,
        /// active entries with a value, newest first) for the trend popup on Lab Report Entry.</summary>
        [HttpGet]
        [EMR.Web.Filters.LabReportingAccess]
        public async Task<IActionResult> DeltaHistoryJson(int labOrderId, int investigationId)
        {
            if (labOrderId <= 0 || investigationId <= 0) return Json(new { success = false, message = "Invalid request." });
            try
            {
                var con = dbContext.Database.GetDbConnection();
                var rows = await Dapper.SqlMapper.QueryAsync<DeltaHistoryRow>(con, @"
                    DECLARE @PatientId INT = (SELECT PatientId FROM dbo.LabOrder WHERE LabOrderId = @labOrderId);
                    SELECT TOP 5 prev_led.TestValue AS Value, prev_lo.OrderDate, prev_lo.BillNo,
                           COALESCE(NULLIF(prev_u.Unit_Symbol, ''), prev_u.Unit_Name, '') AS Unit,
                           prev_led.ReportStatusId AS StatusId
                      FROM dbo.labentrydetails prev_led
                      JOIN dbo.LabOrder prev_lo ON prev_lo.LabOrderId = prev_led.LabOrderId
                      LEFT JOIN dbo.LabInvestigationMaster prev_lim ON prev_lim.Test_ID = prev_led.InvestigationID
                      LEFT JOIN dbo.LabUnitMaster prev_u ON prev_u.Unit_ID = prev_lim.Unit_ID
                     WHERE @PatientId IS NOT NULL
                       AND prev_led.PatientId = @PatientId
                       AND prev_led.InvestigationID = @investigationId
                       AND prev_led.LabOrderId <> @labOrderId
                       AND prev_led.IsActive = 1
                       AND prev_led.TestValue IS NOT NULL AND LTRIM(RTRIM(prev_led.TestValue)) <> ''
                     ORDER BY prev_lo.OrderDate DESC, prev_led.LabEntryDetailId DESC",
                    new { labOrderId, investigationId });
                return Json(new
                {
                    success = true,
                    items = rows.Select(r => new
                    {
                        value = r.Value?.Trim(),
                        date = r.OrderDate?.ToString("dd MMM yyyy"),
                        time = r.OrderDate?.ToString("hh:mm tt"),
                        billNo = r.BillNo,
                        unit = r.Unit,
                        approved = r.StatusId == 5
                    })
                });
            }
            catch (Exception)
            {
                return Json(new { success = false, message = "Previous results could not be loaded." });
            }
        }

        private sealed class DeltaHistoryRow
        {
            public string? Value { get; set; }
            public DateTime? OrderDate { get; set; }
            public string? BillNo { get; set; }
            public string? Unit { get; set; }
            public int? StatusId { get; set; }
        }

        // ── Reflex test suggestions (SQLScripts/2289; AI features switch) ─────────────────────────────────
        /// <summary>Follow-up tests the order's entered results call for, per Master > Lab Master > Reflex Rules.</summary>
        [HttpGet]
        [EMR.Web.Filters.LabReportingAccess]
        [EMR.Shared.Security.RequiresPermission("LAB.LABREPORTING", "REFLEX")]
        public async Task<IActionResult> ReflexSuggestions(int labOrderId,
            [FromServices] EMR.Web.Services.IAiBillingFeatures aiFeatures,
            [FromServices] EMR.Web.Services.Reflex.ILabReflexService reflex)
        {
            if (labOrderId <= 0 || !await aiFeatures.IsEnabledAsync(HttpContext)) return Json(new { success = false, enabled = false });
            try
            {
                return Json(new { success = true, enabled = true, items = await reflex.GetSuggestionsAsync(User.GetCompanyId(), labOrderId) });
            }
            catch (Exception)
            {
                return Json(new { success = false, enabled = true });   // reporting goes on without suggestions
            }
        }

        /// <summary>Advise (A) or dismiss (D) a reflex suggestion. A recommendation only: bill, order and report are unchanged.</summary>
        [HttpPost]
        [ValidateAntiForgeryToken]
        [EMR.Web.Filters.LabReportingAccess]
        [EMR.Shared.Security.RequiresPermission("LAB.LABREPORTING", "REFLEX")]
        public async Task<IActionResult> ReflexAction(int labOrderId, int ruleId, string? status, string? note,
            [FromServices] EMR.Web.Services.IAiBillingFeatures aiFeatures,
            [FromServices] EMR.Web.Services.Reflex.ILabReflexService reflex)
        {
            if (labOrderId <= 0 || ruleId <= 0 || status is not ("A" or "D")) return Json(new { success = false, message = "Invalid request." });
            if (!await aiFeatures.IsEnabledAsync(HttpContext)) return Json(new { success = false, message = "AI features are switched off for this branch." });
            var error = await reflex.RecordAsync(User.GetCompanyId(), CurrentBranchId(), User.GetUserId(), labOrderId, ruleId, status[0], note);
            if (error is not null) return Json(new { success = false, message = error });
            await auditLogService.LogAsync("LAB", "LAB.ReflexTest",
                $"Reflex rule #{ruleId} {(status == "A" ? "advised" : "dismissed")} on lab order #{labOrderId}.");
            return Json(new { success = true });
        }

        [HttpPost]
        [EMR.Web.Filters.LabReportingAccess]
        public async Task<IActionResult> SaveEntryJson([FromBody] SaveLabReportingRequestDto request)
        {
            if (request == null || request.LabOrderId <= 0)
                return Json(new { success = false, message = "Invalid request payload." });

            if (request.ReportStatusId <= 0)
                return Json(new { success = false, message = "Invalid ReportStatusId." });

            // SQLScripts/2514: the Lab Serial No is required (server side) while the branch setting is Yes, and kept per lab order
            var serialError = await HttpContext.RequestServices.GetRequiredService<LabSerialNoApiClient>()
                .SaveAsync(request.LabOrderId, LabSerialNoApiClient.Lab, CurrentBranchId(), request.LabSerialNo);
            if (serialError != null)
                return Json(new { success = false, code = "LAB_SERIAL_NO", message = serialError });

            // Validating and approving are actions of their own (Settings > Security > this page).
            if (request.ReportStatusId == 3
                && !await permissionGuard.AllowsAsync(HttpContext, "LAB.LABREPORTING", EMR.Shared.Security.PermissionControls.Validate))
                return Json(new { success = false, code = "FORBIDDEN", message = "You do not have permission to validate reports." });
            if (request.ReportStatusId == 5
                && !await permissionGuard.AllowsAsync(HttpContext, "LAB.LABREPORTING", EMR.Shared.Security.PermissionControls.Approve))
                return Json(new { success = false, code = "FORBIDDEN", message = "You do not have permission to approve reports." });

            // With pathologist approval switched on, only the Pathologist Dashboard may approve.
            if (request.ReportStatusId == 5 && await PathologistApprovalRequiredAsync())
                return Json(new
                {
                    success = false,
                    message = "Pathologist approval is required for this branch. Approve the report from the Pathologist Dashboard."
                });

            // LF-05 (SQLScripts/2254): a parameter with a rejected internal QC run (no corrective action yet) cannot be validated / approved
            if (request.ReportStatusId is 3 or 5)
            {
                var iqcBlock = await EMR.Web.Controllers.Quality.IqcGate.BlockAsync(HttpContext, request.LabOrderId,
                    (request.Entries ?? new()).Where(e => !string.IsNullOrWhiteSpace(e.TestValue)).Select(e => e.SamplecollectionID));
                if (iqcBlock != null)
                    return Json(new { success = false, code = "IQC_REJECTED", message = iqcBlock });
            }

            // NABL: a Critical / Panic result needs its communication recorded before it is approved (SQLScripts/2202)
            if (request.ReportStatusId == 5)
            {
                var criticalBlock = await labCriticalApiClient.GetSignoffBlockAsync(CurrentBranchId(), request.LabOrderId,
                    (request.Entries ?? new()).Select(e => e.SamplecollectionID), "ENTRY", User.GetUserId(), User.IsSuperAdmin());
                if (criticalBlock != null)
                    return Json(new { success = false, code = "CRITICAL_COMM_REQUIRED", message = criticalBlock });
            }

            var enteredEntries = request.Entries?.Where(e => !string.IsNullOrWhiteSpace(e.TestValue)).ToList() ?? new List<LabReportingItemValueDto>();
            if (enteredEntries.Count == 0)
            {
                return Json(new
                {
                    success = false,
                    message = "Please enter at least one test result value before proceeding."
                });
            }

            // Best-effort "before" snapshot so the audit trail can record exactly which tests changed.
            LabReportingOrderDetailDto? detailBeforeSave = null;
            try { detailBeforeSave = await labReportingApiClient.GetDetailAsync(request.LabOrderId, CurrentBranchId(), "Numeric"); }
            catch { /* audit-only; must never block the save */ }
            if (detailBeforeSave != null) FilterNumericReportingOnly(detailBeforeSave);

            // Department Access: results may be saved only for tests of the user's LAB departments.
            // The check needs the order's tests, so a restricted user cannot save when they could not be loaded.
            var saveScope = await GetLabDepartmentScopeAsync();
            if (saveScope.Restricted)
            {
                if (detailBeforeSave?.Items == null)
                    return Json(new { success = false, message = "Could not verify your department access for this order. Please retry." });

                var inScope = detailBeforeSave.Items.Where(i => saveScope.Allows(i.DepartmentID)).Select(i => i.SamplecollectionID).ToHashSet();
                if (enteredEntries.Any(e => !inScope.Contains(e.SamplecollectionID)))
                    return Json(new
                    {
                        success = false,
                        message = "You can save results only for tests of your departments (User Master > Department Access)."
                    });
            }

            // A test that was transferred to another branch and approved there is shown here read-only:
            // this branch must never write to it, whatever the page posted.
            if (detailBeforeSave?.Items != null)
            {
                var foreignIds = detailBeforeSave.Items.Where(i => i.IsReadOnlyForBranch)
                                                       .Select(i => i.SamplecollectionID).ToHashSet();
                if (foreignIds.Count > 0)
                {
                    var blocked = enteredEntries.Where(e => foreignIds.Contains(e.SamplecollectionID)).ToList();
                    if (blocked.Count > 0)
                    {
                        enteredEntries = enteredEntries.Where(e => !foreignIds.Contains(e.SamplecollectionID)).ToList();
                        request.Entries = request.Entries?.Where(e => !foreignIds.Contains(e.SamplecollectionID)).ToList();

                        if (enteredEntries.Count == 0)
                            return Json(new
                            {
                                success = false,
                                message = "These tests were processed at the branch the sample was transferred to and cannot be changed here."
                            });
                    }
                }
            }

            // Each row is checked against the order as stored, by its Reference Range Type (SQLScripts/2619):
            //  - Qualitative / Impression range (type 2 / 3): the answer must be one of the range's values; no H / L / Abnormal flag.
            //  - Numeric (type 1): a Reference Range must be configured for this patient - unchanged values saved before
            //    this rule existed are left alone so existing reports can still be approved. The page's flag is kept.
            //  - Select (no type 2 / 3 range): the answer must be one of the Lab Parameter Options; its flag comes from the option.
            //  - Text (no type 3 range): a written narrative, like Microbiology Report Entry.
            if (detailBeforeSave?.Items != null)
            {
                var itemsById = detailBeforeSave.Items.GroupBy(i => i.SamplecollectionID).ToDictionary(g => g.Key, g => g.First());
                var options = await MicrobiologyReportingController.LoadPicklistOptionsAsync(parameterOptionApiClient, User.GetCompanyId(), detailBeforeSave.Items);
                var missingRange = new List<string>();
                var invalidPick = new List<string>();
                var emptyNarrative = new List<string>();

                foreach (var e in enteredEntries)
                {
                    if (!itemsById.TryGetValue(e.SamplecollectionID, out var item)) continue;
                    var value = e.TestValue?.Trim() ?? string.Empty;
                    var unchanged = string.Equals(value, item.TestValue?.Trim(), StringComparison.Ordinal);
                    e.InvestigationID = item.InvestigationID;
                    e.ReportingType = string.IsNullOrWhiteSpace(item.ReportingType) ? "Numeric" : item.ReportingType.Trim();

                    if (LabRangeAnswers.IsPick(item))
                    {
                        var answer = LabRangeAnswers.Match(item, value);
                        if (answer == null && !unchanged) { invalidPick.Add(item.TestName); continue; }
                        if (answer != null) { e.TestValue = answer; e.AbnormalFlag = null; }
                        else e.AbnormalFlag = item.AbnormalFlag;   // a result saved before the range became Qualitative / Impression keeps its flag
                        e.TemplateHtml = null;
                    }
                    else if (IsReportingType(item, "Select"))
                    {
                        var match = options.TryGetValue(item.InvestigationID, out var list)
                            ? list.FirstOrDefault(o => string.Equals(o.Text.Trim(), value, StringComparison.OrdinalIgnoreCase))
                            : null;
                        if (match == null)
                        {
                            // a value saved before an option was renamed / retired stays as it is
                            if (!unchanged) { invalidPick.Add(item.TestName); continue; }
                            e.AbnormalFlag = item.AbnormalFlag;
                        }
                        else
                        {
                            e.TestValue = match.Text;
                            e.AbnormalFlag = match.IsAbnormal ? "Abnormal" : "Normal";
                        }
                        e.TemplateHtml = null;
                    }
                    else if (IsReportingType(item, "Text"))
                    {
                        // narrative: the text lives in Template_Html; TestValue only marks the row as reported
                        var text = string.IsNullOrWhiteSpace(e.TemplateHtml) ? string.Empty : LabReportPrintBuilder.HtmlToText(e.TemplateHtml);
                        if (text.Length == 0 && string.IsNullOrWhiteSpace(item.TemplateHtml)) { emptyNarrative.Add(item.TestName); continue; }
                        e.TestValue = "Report Entered";
                        e.AbnormalFlag = null;
                    }
                    else
                    {
                        if (!item.RefRangeId.HasValue && !unchanged) missingRange.Add(item.TestName);
                        e.TemplateHtml = null;
                    }
                }

                if (missingRange.Count > 0)
                {
                    return Json(new
                    {
                        success = false,
                        message = "Need to configure Reference Range first for: " + string.Join(", ", missingRange.Distinct()) + ". Result cannot be entered or submitted until then."
                    });
                }
                if (invalidPick.Count > 0)
                    return Json(new { success = false, message = "Choose a value from the list for: " + string.Join(", ", invalidPick.Distinct()) + "." });
                if (emptyNarrative.Count > 0)
                    return Json(new { success = false, message = "Write the report text for: " + string.Join(", ", emptyNarrative.Distinct()) + "." });
            }

            bool success = await labReportingApiClient.SaveEntryAsync(request);
            string statusName = request.ReportStatusId switch
            {
                1 => "saved as Draft",
                2 => "saved and submitted",
                3 => "validated",
                4 => "marked for re-collection",
                5 => "approved",
                _ => "saved"
            };

            if (success && request.ReportStatusId == 5)
            {
                // Every approval is recorded with the route it came through, so the printed signature can follow it.
                try
                {
                    await labReportingApiClient.RecordEntryApprovalAsync(
                        request.LabOrderId,
                        enteredEntries.Select(e => e.SamplecollectionID),
                        User.GetUserId(),
                        CurrentBranchId());
                }
                catch (HttpRequestException) { /* never block the save */ }

                // The whole bill may be final now: email / WhatsApp the patient's report (background, when enabled).
                labReportEmailService.QueueIfFinal(request.LabOrderId, User, LabReportEmailTriggers.EntryApproval);
                labReportWhatsAppService.QueueIfFinal(request.LabOrderId, User, LabReportEmailTriggers.EntryApproval);
            }

            if (success)
            {
                try
                {
                    var detail = await labReportingApiClient.GetDetailAsync(request.LabOrderId, CurrentBranchId());
                    string actionName = request.ReportStatusId switch
                    {
                        1 => "LAB.ReportDraftSaved",
                        2 => "LAB.ReportEntryCompleted",
                        3 => "LAB.ReportValidated",
                        4 => "LAB.ReportReCollected",
                        5 => "LAB.ReportApproved",
                        _ => "LAB.ReportSaved"
                    };

                    var testChanges = BuildReportTestChanges(detailBeforeSave, detail);
                    var baseDescription = $"Lab test report {statusName} for patient {detail?.PatientName} ({detail?.PatientCode}). Order: {detail?.BillNo}, Token: {detail?.TokenNo}. Entered results for {request.Entries?.Count ?? 0} test parameter(s).";

                    await auditLogService.LogActivityAsync(
                        eventType: "Lab Reporting",
                        actionName: actionName,
                        description: AppendTestSummary(baseDescription, testChanges),
                        userId: User.GetUserId(),
                        branchId: User.GetCurrentBranchId(),
                        moduleCode: "LAB",
                        referenceNo: detail?.BillNo,
                        referenceId: request.LabOrderId,
                        patientCode: detail?.PatientCode,
                        metadata: new {
                            request.LabOrderId,
                            detail?.BillNo,
                            detail?.TokenNo,
                            request.ReportStatusId,
                            statusName,
                            ResultCount = request.Entries?.Count ?? 0,
                            ChangedTestCount = testChanges.Count,
                            Tests = testChanges
                        });
                }
                catch
                {
                    // Non-blocking logging
                }
            }

            return Json(new
            {
                success = success,
                message = success ? $"Report results {statusName}." : "Failed to save report entries."
            });
        }

        [HttpPost]
        [EMR.Web.Filters.LabReportingAccess]
        public async Task<IActionResult> UpdateSampleStatusJson([FromBody] UpdateLabSampleStatusRequestDto request)
        {
            if (request == null || request.LabOrderId <= 0 || request.CollectionStatusId <= 0)
                return Json(new { success = false, message = "Invalid request payload." });

            // Best-effort "before" snapshot: the update clears entered results on re-collect/reject,
            // so this is the only chance to record which tests (and values) were affected.
            LabReportingOrderDetailDto? detailBeforeStatusChange = null;
            try { detailBeforeStatusChange = await labReportingApiClient.GetDetailAsync(request.LabOrderId, CurrentBranchId(), "Numeric"); }
            catch { /* audit-only; must never block the update */ }
            if (detailBeforeStatusChange != null) FilterNumericReportingOnly(detailBeforeStatusChange);

            // Department Access: the sample status may be changed only for tests of the user's LAB departments.
            var statusScope = await GetLabDepartmentScopeAsync();
            if (statusScope.Restricted)
            {
                if (detailBeforeStatusChange?.Items == null)
                    return Json(new { success = false, message = "Could not verify your department access for this order. Please retry." });

                var affected = detailBeforeStatusChange.Items.Where(i =>
                    (request.SampleCollectionId.HasValue && i.SamplecollectionID == request.SampleCollectionId.Value)
                    || (!request.SampleCollectionId.HasValue && request.ProfileId.HasValue && i.ProfileId == request.ProfileId.Value)
                    || (!request.SampleCollectionId.HasValue && !request.ProfileId.HasValue
                        && request.InvestigationId.HasValue && i.InvestigationID == request.InvestigationId.Value)).ToList();
                if (affected.Count == 0 || affected.Any(i => !statusScope.Allows(i.DepartmentID)))
                    return Json(new
                    {
                        success = false,
                        message = "You can change the sample status only for tests of your departments (User Master > Department Access)."
                    });
            }

            // Same rule for the sample status: the branch that only transferred the sample out cannot
            // re-collect or reject a test that the target branch has already produced and approved.
            if (detailBeforeStatusChange?.Items != null)
            {
                var targeted = detailBeforeStatusChange.Items.Where(i =>
                    (request.SampleCollectionId.HasValue && i.SamplecollectionID == request.SampleCollectionId.Value)
                    || (!request.SampleCollectionId.HasValue && request.ProfileId.HasValue && i.ProfileId == request.ProfileId.Value)
                    || (!request.SampleCollectionId.HasValue && !request.ProfileId.HasValue
                        && request.InvestigationId.HasValue && i.InvestigationID == request.InvestigationId.Value)).ToList();

                if (targeted.Count > 0 && targeted.All(i => i.IsReadOnlyForBranch))
                    return Json(new
                    {
                        success = false,
                        message = "This sample was transferred to another branch and processed there. Its status cannot be changed from this branch."
                    });
            }

            bool success = await labReportingApiClient.UpdateSampleStatusAsync(request);
            if (success)
            {
                try
                {
                    string statusDesc = request.CollectionStatusId switch
                    {
                        1 => "Pending",
                        2 => "Collected",
                        3 => "Re-Collect",
                        4 => "Rejected",
                        _ => "Updated"
                    };

                    var affectedTests = BuildSampleStatusTests(detailBeforeStatusChange, request, statusDesc);
                    var statusDescription = $"Sample status changed to {statusDesc} for LabOrderId {request.LabOrderId} (Reason: {request.RejectionReason ?? "N/A"}).";

                    await auditLogService.LogActivityAsync(
                        eventType: "Lab Reporting Sample Status",
                        actionName: "LAB.SampleStatusChanged",
                        description: AppendTestSummary(statusDescription, affectedTests),
                        userId: User.GetUserId(),
                        branchId: User.GetCurrentBranchId(),
                        moduleCode: "LAB",
                        referenceNo: detailBeforeStatusChange?.BillNo,
                        referenceId: request.LabOrderId,
                        patientCode: detailBeforeStatusChange?.PatientCode,
                        metadata: new
                        {
                            BillNo = detailBeforeStatusChange?.BillNo,
                            StatusName = statusDesc,
                            AffectedTestCount = affectedTests.Count,
                            Tests = affectedTests,
                            request.LabOrderId,
                            request.ProfileId,
                            request.InvestigationId,
                            request.SampleCollectionId,
                            request.CollectionStatusId,
                            request.RejectionReasonId,
                            request.RejectionReason
                        });
                }
                catch
                {
                    // Non-blocking
                }
            }

            return Json(new
            {
                success = success,
                message = success ? "Sample status updated successfully." : "Failed to update sample status."
            });
        }

        /// <summary>
        /// Lab Report as a PDF (QuestPDF). Shown inline in the Print modal on the Entry page, or downloaded with download=true.
        /// Prints Validated + Approved tests; a "NOT APPROVED" watermark is applied while any printed test is not yet approved.
        /// Each Department / Test Category starts on a new page.
        /// </summary>
        /// reportingType: omitted / "Numeric" = the Lab Report (as always); "Template" = the Microbiology Report;
        /// "auto" (the shared print modal on list pages) = whichever the bill can print, the Lab Report first -
        /// X-Report-Available then names every report of the bill so the modal can offer the other one.
        [HttpGet]
        /// tests / samePage (SQLScripts/2635, Custom Print): only the tests ticked in the test picker (SampleCollection ids) -
        /// samePage = one after another on the same page, else each Test Category on a new page. Without tests: as always.
        public async Task<IActionResult> PrintReportPdf(int labOrderId, bool download = false, bool conditions = true, string? scope = null, string? reportingType = null,
            string? tests = null, bool samePage = false, bool nabl = false)
        {
            if (labOrderId <= 0)
                return BadRequest(new { message = "Valid LabOrderId is required." });
            var sampleIds = LabReportPrintBuilder.ParseSampleIds(tests);
            if (sampleIds is { Count: 0 })
                return BadRequest(new { message = "Tick at least one test to print." });

            try
            {
                scope = LabReportPrintBuilder.NormalizeScope(scope);
                var available = new List<string>();
                string reportType;
                if (string.Equals(reportingType, "auto", StringComparison.OrdinalIgnoreCase))
                {
                    available = await reportPdfService.GetPrintableReportTypesAsync(labOrderId, scope);
                    reportType = available.FirstOrDefault() ?? LabReportTypes.Numeric;
                }
                else
                {
                    reportType = LabReportTypes.Normalize(reportingType);
                }

                var vm = await reportPdfService.BuildAsync(labOrderId, User, scope, reportType, sampleIds);
                if (vm == null)
                    return NotFound(new { message = "Lab report details not found." });
                vm.SamePage = samePage && sampleIds != null;

                if (vm.IncludedTestCount == 0)
                    return Conflict(new
                    {
                        message = scope switch
                        {
                            LabReportPrintBuilder.ScopeApproved => "Nothing to print yet. Approve at least one test to print the approved report.",
                            LabReportPrintBuilder.ScopePending => "There is no validated (not yet approved) test to print.",
                            _ => "Nothing to print yet. Validate at least one test to print a report."
                        }
                    });

                // 2690: NABL Group Print - only the NABL accredited tests, with NABL Logo 1
                if (nabl)
                {
                    if (!LabReportPrintBuilder.ApplyNablGroups(vm))
                        return Conflict(new { message = "None of the tests to print is NABL accredited (Investigation Master > NABL Accredited Test). Use Default Print." });
                    vm.NablLogo = reportPdfService.LoadNablLogo(vm.NablLogoPath);
                    vm.NablLogoAspect = reportPdfService.ImageAspect(vm.NablLogo);
                }

                var pdf = LabReportPdfDocument.Generate(vm, reportPdfService.LoadLogo(vm.HospitalLogoPath), conditions);

                var safeBill = new string((vm.BillNo ?? $"Order{labOrderId}").Select(ch => char.IsLetterOrDigit(ch) ? ch : '-').ToArray());
                var fileName = $"{LabReportTypes.FilePrefix(reportType)}_{safeBill}{(vm.ShowNotApprovedWatermark ? "_NOT-APPROVED" : "")}.pdf";

                Response.Headers["X-Report-Scope"] = scope;
                Response.Headers["X-Report-Type"] = reportType;
                Response.Headers["X-Report-Available"] = string.Join(",", available);
                Response.Headers.CacheControl = "no-store";
                Response.Headers["X-Report-Status"] = vm.IsFinal ? "final" : "provisional";
                Response.Headers["X-Report-Watermark"] = vm.ShowNotApprovedWatermark ? "1" : "0";
                Response.Headers["X-Report-Tests"] = vm.IncludedTestCount.ToString();
                Response.Headers["Access-Control-Expose-Headers"] = "X-Report-Status, X-Report-Watermark, X-Report-Tests, X-Report-Scope, X-Report-Type, X-Report-Available";

                if (download)
                    return File(pdf, "application/pdf", fileName);

                Response.Headers.ContentDisposition = $"inline; filename=\"{fileName}\"";
                return File(pdf, "application/pdf");
            }
            catch (HttpRequestException)
            {
                return StatusCode(503, new { message = "The reporting service is unreachable. Please try again." });
            }
        }

        /// <summary>
        /// Custom Print's test picker on Lab Report Entry (SQLScripts/2635; the picker of Lab Report Dispatch, 2613): the tests the
        /// report prints in this scope, Department > Category, each with its SampleCollection ids.
        /// </summary>
        [HttpGet]
        public async Task<IActionResult> GetReportTestsJson(int labOrderId, string? scope = null)
        {
            if (labOrderId <= 0) return Json(new { success = false, message = "Valid LabOrderId is required." });
            scope = LabReportPrintBuilder.NormalizeScope(scope);
            try
            {
                var detail = await labReportingApiClient.GetDetailAsync(labOrderId, null, LabReportTypes.Numeric);
                if (detail == null) return Json(new { success = false, message = "Lab report details not found." });
                LabReportPrintMetaDto? meta = null;
                try { meta = await labReportingApiClient.GetPrintMetaAsync(labOrderId); }
                catch (HttpRequestException) { /* sections fall back to the tests' own department */ }
                return Json(new { success = true, billNo = detail.BillNo, sections = LabReportPrintBuilder.PickerSections(detail, meta, scope) });
            }
            catch (HttpRequestException)
            {
                return Json(new { success = false, message = "The reporting service is unreachable. Please try again." });
            }
        }

        /// <summary>Records that the report was printed (called by the Print modal when the user clicks Print).</summary>
        [HttpPost]
        public async Task<IActionResult> LogReportPrintedJson(int labOrderId, string? scope = null, string? reportingType = null)
        {
            if (labOrderId <= 0)
                return Json(new { success = false });

            var reportType = LabReportTypes.Normalize(reportingType);
            try
            {
                var detail = await labReportingApiClient.GetDetailAsync(labOrderId, null, reportType);
                if (detail == null) return Json(new { success = false });

                scope = LabReportPrintBuilder.NormalizeScope(scope);
                var summary = LabReportPrintBuilder.Summarize(detail, scope);
                var kind = summary.ShowNotApprovedWatermark ? "Provisional copy (NOT APPROVED watermark)"
                         : summary.IsFinal ? "Final report" : "Provisional report";

                await auditLogService.LogActivityAsync(
                    eventType: "Lab Reporting",
                    actionName: "LAB.ReportPrinted",
                    description: $"{LabReportTypes.Title(reportType)} printed{LabReportTypes.Marker(reportType)} - {kind}{(scope == LabReportPrintBuilder.ScopePending ? " " + LabReportPdfService.PendingCopyMarker : scope == LabReportPrintBuilder.ScopeApproved ? " (approved tests only)" : "")} - for patient {detail.PatientName} ({detail.PatientCode}). Order: {detail.BillNo}, Token: {detail.TokenNo}. {summary.IncludedTestCount} test(s) on the printout.",
                    userId: User.GetUserId(),
                    branchId: User.GetCurrentBranchId(),
                    moduleCode: "LAB",
                    referenceNo: detail.BillNo,
                    referenceId: detail.LabOrderId,
                    patientCode: detail.PatientCode,
                    metadata: new
                    {
                        detail.LabOrderId,
                        detail.BillNo,
                        Scope = scope,
                        ReportType = reportType,
                        IsFinal = summary.IsFinal,
                        NotApprovedWatermark = summary.ShowNotApprovedWatermark,
                        TestsPrinted = summary.IncludedTestCount,
                        TestsNotPrinted = summary.ExcludedTestCount
                    });

                return Json(new { success = true });
            }
            catch
            {
                // Audit only - never surface an error to the print flow
                return Json(new { success = false });
            }
        }

        /// <summary>Full activity trail (booking, payment, collection, transfer, reporting) for one Lab Order / Bill.</summary>
        [HttpGet]
        public async Task<IActionResult> GetAuditHistoryJson(int labOrderId)
        {
            if (labOrderId <= 0)
                return Json(new { success = false, message = "Valid LabOrderId is required." });

            try
            {
                var rows = await labReportingApiClient.GetActivityHistoryAsync(labOrderId);
                var events = rows.Select(r => new
                {
                    eventDate = r.EventDate,
                    source = r.Source,
                    eventType = r.EventType,
                    actionName = r.ActionName,
                    description = r.Description,
                    userName = string.IsNullOrWhiteSpace(r.UserName) ? "System" : r.UserName,
                    branchName = r.BranchName,
                    ipAddress = r.IpAddress,
                    metadata = ParseMetadata(r.MetadataJson)
                }).ToList();

                return Json(new { success = true, events });
            }
            catch (HttpRequestException)
            {
                return Json(new { success = false, message = "Unable to load audit history right now. The service is unreachable." });
            }
        }


        /// <summary>
        /// The bill's journey from booking to report delivery for the Audit History modal: every stage with where it
        /// stands (done / in progress / waiting / needs attention), when and by whom - worked out from the order itself,
        /// so a stage shows even when no activity was recorded for it. Read-only.
        /// </summary>
        [HttpGet]
        public async Task<IActionResult> GetOrderWorkflowJson(int labOrderId)
        {
            if (labOrderId <= 0) return Json(new { success = false, message = "Valid LabOrderId is required." });
            return Json(await EMR.Common.LabOrderWorkflow.BuildAsync(dbContext.Database.GetDbConnection(), labOrderId));
        }

        // ── Audit helpers ────────────────────────────────────────────────────────

        private const int AuditValueMaxLength = 200;

        /// <summary>One test line inside an audit entry's metadata ("Tests" array). Unused members stay null.</summary>
        internal sealed record AuditTestEntry
        {
            public long SampleCollectionId { get; init; }
            public int InvestigationId { get; init; }
            public string? TestName { get; init; }
            public string? ProfileName { get; init; }
            public string Change { get; init; } = string.Empty;
            public string? FromStatus { get; init; }
            public string? ToStatus { get; init; }
            public bool? ValueChanged { get; init; }
            public string? OldValue { get; init; }
            public string? NewValue { get; init; }
            public string? OldRemarks { get; init; }
            public string? NewRemarks { get; init; }
            public string? Flag { get; init; }
            public string? ClearedValue { get; init; }
            public string? ClearedReportStatus { get; init; }
            public string? Reason { get; init; }
        }

        private static string ReportStatusLabel(int statusId) => statusId switch
        {
            0 => "Pending Entry",
            1 => "Draft",
            2 => "Submitted",
            3 => "Validated",
            4 => "Re-collected",
            5 => "Approved",
            _ => $"Status {statusId}"
        };

        private static string CollectionStatusLabel(int statusId) => statusId switch
        {
            1 => "Pending",
            2 => "Collected",
            3 => "Re-Collect",
            4 => "Rejected",
            _ => $"Status {statusId}"
        };

        private static string AuditNorm(string? value, int max = AuditValueMaxLength)
        {
            var v = (value ?? string.Empty).Trim();
            return v.Length > max ? v[..max] + "…" : v;
        }

        private static string? AuditProfileName(LabReportingItemDto i) =>
            !string.IsNullOrWhiteSpace(i.ProfilePackageName) ? i.ProfilePackageName
            : !string.IsNullOrWhiteSpace(i.ProfileName) ? i.ProfileName
            : i.PackageName;

        /// <summary>Compares the order before/after a save and lists only the tests whose value, remarks or status changed.</summary>
        internal static List<AuditTestEntry> BuildReportTestChanges(LabReportingOrderDetailDto? before, LabReportingOrderDetailDto? after)
        {
            var changes = new List<AuditTestEntry>();
            if (before?.Items == null || after?.Items == null) return changes;

            var beforeBySample = before.Items
                .GroupBy(i => i.SamplecollectionID)
                .ToDictionary(g => g.Key, g => g.First());

            foreach (var a in after.Items)
            {
                if (!beforeBySample.TryGetValue(a.SamplecollectionID, out var b)) continue;

                var oldValue = (b.TestValue ?? string.Empty).Trim();
                var newValue = (a.TestValue ?? string.Empty).Trim();
                var oldRemarks = (b.Remarks ?? string.Empty).Trim();
                var newRemarks = (a.Remarks ?? string.Empty).Trim();
                var oldStatus = oldValue.Length == 0 ? 0 : b.ReportStatusId;
                var newStatus = newValue.Length == 0 ? 0 : a.ReportStatusId;

                var valueChanged = !string.Equals(oldValue, newValue, StringComparison.Ordinal);
                var remarksChanged = !string.Equals(oldRemarks, newRemarks, StringComparison.Ordinal);
                var statusChanged = oldStatus != newStatus;
                if (!valueChanged && !remarksChanged && !statusChanged) continue;

                string change;
                if (newValue.Length == 0 && oldValue.Length > 0) change = "Cleared";
                else if (statusChanged) change = ReportStatusLabel(newStatus);
                else change = "Edited";

                changes.Add(new AuditTestEntry
                {
                    SampleCollectionId = a.SamplecollectionID,
                    InvestigationId = a.InvestigationID,
                    TestName = a.TestName,
                    ProfileName = AuditProfileName(a),
                    Change = change,
                    FromStatus = ReportStatusLabel(oldStatus),
                    ToStatus = ReportStatusLabel(newStatus),
                    ValueChanged = valueChanged,
                    OldValue = AuditNorm(oldValue),
                    NewValue = AuditNorm(newValue),
                    OldRemarks = remarksChanged ? AuditNorm(oldRemarks) : null,
                    NewRemarks = remarksChanged ? AuditNorm(newRemarks) : null,
                    Flag = a.AbnormalFlag
                });
            }

            return changes;
        }

        /// <summary>Lists the tests targeted by a sample status change, with the result/status that existed before it (re-collect/reject clears results).</summary>
        internal static List<AuditTestEntry> BuildSampleStatusTests(LabReportingOrderDetailDto? before, UpdateLabSampleStatusRequestDto request, string newStatusLabel)
        {
            var tests = new List<AuditTestEntry>();
            if (before?.Items == null) return tests;

            IEnumerable<LabReportingItemDto> scope;
            if (request.SampleCollectionId.HasValue)
                scope = before.Items.Where(i => i.SamplecollectionID == request.SampleCollectionId.Value);
            else if (request.ProfileId.HasValue)
                scope = before.Items.Where(i => i.ProfileId == request.ProfileId.Value);
            else if (request.InvestigationId.HasValue)
                scope = before.Items.Where(i => i.InvestigationID == request.InvestigationId.Value);
            else
                return tests;

            foreach (var i in scope)
            {
                var hadValue = !string.IsNullOrWhiteSpace(i.TestValue);
                tests.Add(new AuditTestEntry
                {
                    SampleCollectionId = i.SamplecollectionID,
                    InvestigationId = i.InvestigationID,
                    TestName = i.TestName,
                    ProfileName = AuditProfileName(i),
                    Change = newStatusLabel,
                    FromStatus = CollectionStatusLabel(i.CollectionstatusID),
                    ToStatus = newStatusLabel,
                    ClearedValue = hadValue ? AuditNorm(i.TestValue) : null,
                    ClearedReportStatus = hadValue ? ReportStatusLabel(i.ReportStatusId) : null,
                    Reason = AuditNorm(request.RejectionReason)
                });
            }

            return tests;
        }

        /// <summary>Appends "Tests: a, b, c" to a description, keeping it within the AuditLogs.Description limit (2000).</summary>
        internal static string AppendTestSummary(string description, List<AuditTestEntry> tests)
        {
            if (tests.Count == 0) return description;

            var names = tests
                .Select(t => t.TestName)
                .Where(n => !string.IsNullOrWhiteSpace(n))
                .ToList();

            var suffix = $" Tests affected ({tests.Count}): {string.Join(", ", names)}.";
            const int limit = 1900;
            if (description.Length + suffix.Length > limit)
                suffix = suffix[..Math.Max(0, limit - description.Length - 1)] + "…";

            return description + suffix;
        }

        private static System.Text.Json.JsonElement? ParseMetadata(string? json)
        {
            if (string.IsNullOrWhiteSpace(json)) return null;
            try
            {
                using var doc = System.Text.Json.JsonDocument.Parse(json);
                return doc.RootElement.Clone();
            }
            catch
            {
                return null;
            }
        }
    }
}
