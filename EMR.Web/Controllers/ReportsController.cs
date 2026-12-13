using EMR.Web.ApiClients;
using EMR.Web.ApiClients.Models;
using EMR.Web.Extensions;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

[Authorize]
public class ReportsController : Controller
{
    private readonly IReportApiClient _reportApi;
    private readonly EMR.Shared.Security.IActionPermissionGuard _permissionGuard;
    private readonly EMR.Web.Services.IAuditLogService _auditLog;

    public ReportsController(IReportApiClient reportApi, EMR.Shared.Security.IActionPermissionGuard permissionGuard,
        EMR.Web.Services.IAuditLogService auditLog)
    {
        _reportApi = reportApi;
        _permissionGuard = permissionGuard;
        _auditLog = auditLog;
    }

    [HttpGet]
    public IActionResult OPDReport()
    {
        return View();
    }

    [HttpGet]
    public IActionResult DailyCollection()
    {
        return View();
    }

    [HttpGet]
    public async Task<IActionResult> GetDailyCollectionData(string fromDate, string toDate, bool isDetailed)
    {
        var branchId = User.GetCurrentBranchId() ?? 1; // Fallback to 1 if not set
        var companyId = User.GetCompanyId();
        if (!DateTime.TryParse(fromDate, out var fDate)) fDate = DateTime.Today;
        if (!DateTime.TryParse(toDate, out var tDate)) tDate = DateTime.Today;

        // Reports > OPD > Daily Collection: OPD receipts only (LAB has its own collection register)
        var result = await _reportApi.GetDailyCollectionRegisterAsync(branchId, fDate, tDate, isDetailed, companyId, "OPD");
        if (result.IsSuccess)
        {
            return Json(new { success = true, data = result.Data });
        }
        return Json(new { success = false, message = result.ErrorMessage });
    }

    [HttpGet]
    public async Task<IActionResult> PatientRegister()
    {
        var branchId = User.GetCurrentBranchId() ?? 0;
        using var con = HttpContext.RequestServices.GetRequiredService<EMR.Web.Data.IDbConnectionFactory>().CreateConnection();
        ViewBag.BranchName = await Dapper.SqlMapper.ExecuteScalarAsync<string?>(con,
            "SELECT BranchName FROM dbo.Branchmaster WHERE BranchID = @branchId", new { branchId });
        ViewBag.CompanyName = User.GetCompanyName();
        ViewBag.CanSeeAllBranches = CanSeeAllCollections();
        return View();
    }

    /// <summary>Reports > Patient Register (SQLScripts/2283 usp_Report_PatientRegister). The current branch; every
    /// branch of the company only for an Administrator / super admin.</summary>
    [HttpGet]
    public async Task<IActionResult> GetPatientRegisterReport(DateTime? fromDate, DateTime? toDate, bool allBranches = false,
        string? scope = null, string? gender = null, int? ageFrom = null, int? ageTo = null, string? membership = null,
        string? status = "A", string? search = null)
    {
        var from = (fromDate ?? DateTime.Today).Date;
        var to = (toDate ?? DateTime.Today).Date;
        if (to < from) return Json(new { success = false, message = "To Date cannot be before From Date." });
        if ((to - from).TotalDays > 366) return Json(new { success = false, message = "Choose a period of at most one year." });
        if (ageFrom is < 0 || ageTo is < 0 || (ageFrom.HasValue && ageTo.HasValue && ageTo < ageFrom))
            return Json(new { success = false, message = "Check the age range." });

        int? branchId = allBranches && CanSeeAllCollections() ? null : User.GetCurrentBranchId() ?? 0;
        try
        {
            using var con = HttpContext.RequestServices.GetRequiredService<EMR.Web.Data.IDbConnectionFactory>().CreateConnection();
            var rows = await Dapper.SqlMapper.QueryAsync<PatientRegisterRow>(con, "dbo.usp_Report_PatientRegister", new
            {
                CompanyId = User.GetCompanyId(),
                BranchId = branchId,
                FromDate = from,
                ToDate = to,
                Scope = scope is "HEAD" or "DEP" ? scope : "ALL",
                Gender = gender is "Male" or "Female" or "Other" ? gender : null,
                AgeFrom = ageFrom,
                AgeTo = ageTo,
                Membership = membership is "Y" or "N" ? membership : null,
                Status = status is "A" or "I" ? status : null,
                Search = string.IsNullOrWhiteSpace(search) ? null : search.Trim()
            }, commandType: System.Data.CommandType.StoredProcedure, commandTimeout: 90);
            return Json(new { success = true, data = rows });
        }
        catch (Microsoft.Data.SqlClient.SqlException ex) when (ex.Number == 2812)
        {
            return Json(new { success = false, message = "Run SQLScripts/2283_patient_register_report.sql on this database first." });
        }
    }

    [HttpGet]
    public async Task<IActionResult> GetPatientRegisterData(string fromDate, string toDate, bool dependentOnly)
    {
        var branchId = User.GetCurrentBranchId() ?? 1; // Fallback to 1 if not set
        var companyId = User.GetCompanyId();
        if (!DateTime.TryParse(fromDate, out var fDate)) fDate = DateTime.Today;
        if (!DateTime.TryParse(toDate, out var tDate)) tDate = DateTime.Today;

        var result = await _reportApi.GetPatientRegisterAsync(branchId, fDate, tDate, dependentOnly, companyId);
        if (result.IsSuccess)
        {
            return Json(new { success = true, data = result.Data });
        }
        return Json(new { success = false, message = result.ErrorMessage });
    }

    // ── Reports > Consolidated Collection Register (SQLScripts/2597) ──
    // An Administrator (active role) or Super Admin sees every user's collection or one user's (2599); anyone else only
    // their own - the user always comes from the login and the procedure enforces it.

    /// <summary>The bill print of each entity's module (add a module here with its entity in the procedure).</summary>
    private static readonly Dictionary<string, (string Controller, string Action, string Param)> CollectionBillPrint = new(StringComparer.OrdinalIgnoreCase)
    {
        ["OPD"] = ("OPD", "PrintBill", "id"),
        ["LAB"] = ("LabOrderBooking", "PrintBill", "labOrderId"),
        ["PHR"] = ("PhSales", "Print", "id"),
        ["IPD"] = ("IpdAdmission", "PrintReceipt", "id"),   // the advance / payment receipt (PrintRefId = IpdAdvance)
    };

    [HttpGet]
    public IActionResult ConsolidatedCollection()
    {
        ViewBag.CanSeeAllCollections = CanSeeAllCollections();
        return View();
    }

    [HttpGet]
    public async Task<IActionResult> GetConsolidatedCollectionData(string fromDate, string toDate, string? entities, int? collectedBy)
    {
        var branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;
        if (!DateTime.TryParse(fromDate, out var fDate)) fDate = DateTime.Today;
        if (!DateTime.TryParse(toDate, out var tDate)) tDate = DateTime.Today;
        if (tDate < fDate) (fDate, tDate) = (tDate, fDate);
        if ((tDate - fDate).TotalDays > 366)
            return Json(new { success = false, message = "Please select a date range of up to one year." });

        var query = new Dictionary<string, string?>
        {
            ["branchId"] = branchId.ToString(),
            ["fromDate"] = fDate.ToString("yyyy-MM-dd"),
            ["toDate"] = tDate.ToString("yyyy-MM-dd"),
            ["entities"] = entities,
            ["userId"] = User.GetUserId().ToString(),
            ["isSuperAdmin"] = User.IsSuperAdmin() ? "true" : "false",
            ["isAdmin"] = CanSeeAllCollections() ? "true" : "false",
            ["collectedBy"] = CanSeeAllCollections() ? (collectedBy is > 0 ? collectedBy.ToString() : null) : User.GetUserId().ToString()
        };
        var result = await _reportApi.GetConsolidatedCollectionRawAsync(query);
        if (!result.IsSuccess)
            return Json(new { success = false, message = result.ErrorMessage ?? "Unable to load the report." });

        // each receipt / refund row gets its bill print link (encrypted ?q=, CLAUDE.md)
        var data = System.Text.Json.Nodes.JsonNode.Parse(result.Data!)!.AsObject();
        foreach (var set in new[] { "receipts", "refunds" })
        {
            if (data[set] is not System.Text.Json.Nodes.JsonArray rows) continue;
            foreach (var row in rows.OfType<System.Text.Json.Nodes.JsonObject>())
            {
                var module = row["ModuleCode"]?.GetValue<string>();
                var refId = row["PrintRefId"]?.GetValue<int>();   // the document each module prints (IPD: the receipt)
                if (module is not null && refId is > 0 && CollectionBillPrint.TryGetValue(module, out var print))
                    row["PrintUrl"] = Url.ActionEncrypted(print.Action, print.Controller, new Dictionary<string, object?> { [print.Param] = refId });
            }
        }
        return Json(new { success = true, data });
    }

    // ── Reports > LAB > Daily Collection Register (B2C + direct B2B receipts, SQLScripts/2255) ──
    /// <summary>Administrator (active role) or super admin sees every user's collections; others only their own.</summary>
    private bool CanSeeAllCollections() =>
        User.IsSuperAdmin() || string.Equals(User.GetActiveRole(), "Administrator", StringComparison.OrdinalIgnoreCase);

    [HttpGet]
    public IActionResult LabB2CCollectionRegister()
    {
        ViewBag.CanSeeAllCollections = CanSeeAllCollections();
        return View();
    }

    [HttpGet]
    public async Task<IActionResult> GetLabB2CCollectionRegisterData(string fromDate, string toDate, int? paymentMethodId, int? collectedBy, string? search, string? billingType)
    {
        var branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;
        if (!DateTime.TryParse(fromDate, out var fDate)) fDate = DateTime.Today;
        if (!DateTime.TryParse(toDate, out var tDate)) tDate = DateTime.Today;
        if (tDate < fDate) (fDate, tDate) = (tDate, fDate);
        if ((tDate - fDate).TotalDays > 366)
            return Json(new { success = false, message = "Please select a date range of up to one year." });

        var seeAll = CanSeeAllCollections();
        var result = await _reportApi.GetLabB2CCollectionRegisterAsync(branchId, fDate, tDate, paymentMethodId,
            seeAll ? collectedBy : User.GetUserId(), search, User.GetUserId(), seeAll, User.IsSuperAdmin(),
            string.IsNullOrWhiteSpace(billingType) ? null : billingType.Trim().ToUpperInvariant());
        if (result.IsSuccess)
        {
            return Json(new { success = true, data = result.Data, scope = seeAll ? "ALL" : "SELF" });
        }
        return Json(new { success = false, message = result.ErrorMessage ?? "Unable to load the collection register." });
    }

    // ── Reports > LAB > Discount Register ────────────────────────────────────
    [HttpGet]
    public IActionResult LabDiscountRegister()
    {
        ViewBag.CanSeeAllCollections = CanSeeAllCollections();
        return View();
    }

    [HttpGet]
    public async Task<IActionResult> GetLabDiscountRegisterData(string fromDate, string toDate, string? billingType, int? approvedBy, int? enteredBy, string? search)
    {
        var branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;
        if (!DateTime.TryParse(fromDate, out var fDate)) fDate = DateTime.Today;
        if (!DateTime.TryParse(toDate, out var tDate)) tDate = DateTime.Today;
        if (tDate < fDate) (fDate, tDate) = (tDate, fDate);
        if ((tDate - fDate).TotalDays > 366)
            return Json(new { success = false, message = "Please select a date range of up to one year." });

        var seeAll = CanSeeAllCollections();
        var result = await _reportApi.GetLabDiscountRegisterAsync(branchId, fDate, tDate, billingType, approvedBy,
            seeAll ? enteredBy : User.GetUserId(), search, User.GetUserId(), seeAll, User.IsSuperAdmin());
        if (result.IsSuccess)
            return Json(new { success = true, data = result.Data, scope = seeAll ? "ALL" : "SELF" });
        return Json(new { success = false, message = result.ErrorMessage ?? "Unable to load the discount register." });
    }

    /// <summary>
    /// Discount Register as Excel or PDF, built on the server: bill by bill with each bill's tests and their discount.
    /// Same data, scope and filters as <see cref="GetLabDiscountRegisterData"/>; drillKey / drillName narrow it to one
    /// summary group (the Detail tab after clicking a Summary line).
    /// </summary>
    [HttpGet]
    public async Task<IActionResult> ExportLabDiscountRegister(string format, string fromDate, string toDate, string? billingType, int? approvedBy,
        int? enteredBy, string? search, string? drillKey, string? drillName)
    {
        var pdf = string.Equals(format, "pdf", StringComparison.OrdinalIgnoreCase);
        if (!pdf && !string.Equals(format, "excel", StringComparison.OrdinalIgnoreCase))
            return BadRequest(new { success = false, message = "Choose Excel or PDF." });

        var branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;
        if (!DateTime.TryParse(fromDate, out var fDate)) fDate = DateTime.Today;
        if (!DateTime.TryParse(toDate, out var tDate)) tDate = DateTime.Today;
        if (tDate < fDate) (fDate, tDate) = (tDate, fDate);
        if ((tDate - fDate).TotalDays > 366)
            return BadRequest(new { success = false, message = "Please select a date range of up to one year." });

        var seeAll = CanSeeAllCollections();
        var result = await _reportApi.GetLabDiscountRegisterAsync(branchId, fDate, tDate, billingType, approvedBy,
            seeAll ? enteredBy : User.GetUserId(), search, User.GetUserId(), seeAll, User.IsSuperAdmin());
        if (!result.IsSuccess || result.Data is null)
            return StatusCode(StatusCodes.Status502BadGateway, new { success = false, message = result.ErrorMessage ?? "Unable to load the discount register." });

        var data = result.Data;
        var bills = data.Bills.Where(b => InDiscountGroup(b, drillKey, drillName)).ToList();

        var filters = new List<string>();
        if (!string.IsNullOrWhiteSpace(billingType)) filters.Add("Type: " + billingType);
        if (approvedBy is > 0) filters.Add("Approved by: " + (data.ByApprover.FirstOrDefault(g => g.ApprovedById == approvedBy)?.GroupName ?? "#" + approvedBy));
        if (seeAll && enteredBy is > 0) filters.Add("Entered by: " + (data.ByEnteredBy.FirstOrDefault(g => g.EnteredById == enteredBy)?.GroupName ?? "#" + enteredBy));
        if (!string.IsNullOrWhiteSpace(search)) filters.Add($"Search: \"{search.Trim()}\"");
        if (!string.IsNullOrWhiteSpace(drillKey) && drillName != null)
            filters.Add(drillKey switch { "byApprover" => "Approved by", "byReason" => "Reason", "byEnteredBy" => "Entered by", _ => "Bill date" } + ": " +
                        (drillKey == "byDate" && DateTime.TryParse(drillName, out var dd) ? dd.ToString("dd MMM yyyy") : drillName));

        var info = new EMR.Web.Services.Reports.DiscountRegisterExportInfo(
            User.FindFirst("BranchName")?.Value ?? User.FindFirst("BranchCode")?.Value ?? string.Empty,
            fDate, tDate, filters, User.GetDisplayName(), DateTime.Now, seeAll);
        var name = $"Discount_Register_{fDate:yyyy-MM-dd}_to_{tDate:yyyy-MM-dd}";
        return pdf
            ? File(EMR.Web.Services.Reports.LabDiscountRegisterExport.BuildPdf(data, bills, info), "application/pdf", name + ".pdf")
            : File(EMR.Web.Services.Reports.LabDiscountRegisterExport.BuildExcel(data, bills, info),
                   "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", name + ".xlsx");
    }

    // a bill belongs to a Summary group when its key matches (as on the page)
    private static bool InDiscountGroup(DiscountRegisterBillRow b, string? key, string? name)
    {
        if (string.IsNullOrWhiteSpace(key) || name is null) return true;
        return key switch
        {
            "byApprover" => (string.IsNullOrEmpty(b.ApprovedBy) ? "Not recorded" : b.ApprovedBy) == name,
            "byReason" => (string.IsNullOrEmpty(b.DiscountReason) ? "Not recorded" : b.DiscountReason) == name,
            "byEnteredBy" => (b.EnteredBy ?? string.Empty) == name,
            "byDate" => b.BillDate.ToString("yyyy-MM-dd") == name,
            _ => true
        };
    }

    // ── Reports > LAB: Billing Register, Outstanding Dues, Patient-wise Orders, Cancellation & Refund ──
    // One page each (Views/Reports/Lab*.cshtml + wwwroot/js/lab-report.js), one data action for all of them.
    private static readonly Dictionary<string, string[]> LabReportFilters = new(StringComparer.OrdinalIgnoreCase)
    {
        ["billing-register"]    = new[] { "billingType", "paymentStatus", "createdBy" },
        ["outstanding-dues"]    = new[] { "ageBucket", "createdBy" },
        ["patient-orders"]      = new[] { "reportStatus", "createdBy" },
        ["cancellation-refund"] = new[] { "cancellationType", "refundStatus", "cancelledBy", "billingType" },
        ["membership-points"]   = new[] { "txnType", "planId", "createdBy" },
        ["ref-doctor-billing"]  = new[] { "doctorIds", "billingType", "paymentStatus" },   // SQLScripts/2379
        ["marketing-business"]  = new[] { "executiveIds", "execType", "billingType" },     // SQLScripts/2443
        // B2B partner-account reports: branch-wide for every user of the branch
        ["b2b-partner-billing"] = new[] { "partnerType", "partner", "paymentMethod" },
        ["b2b-billing-report"]  = new[] { "partnerType", "partner", "paymentMethod" },   // SQLScripts/2340
        ["franchise-wallet"]    = new[] { "transactionType", "franchiseId" },
        ["b2b-outstanding"]     = new[] { "partnerType", "ageBucket" },
        // Sample stage (LR-10 / LR-11 / LR-12)
        ["samples-pending"]     = new[] { "collectionType", "waitBand", "pendingStatus", "createdBy", "phlebotomistId" },
        ["sample-rejection"]    = new[] { "outcome", "reasonId", "collectedBy" },
        ["sample-transfer"]     = new[] { "direction", "transferStatus", "otherBranchId" },
        ["outsourced-tests"]    = new[] { "outsourceStatus", "outsideLab" },
        // LR-03, LR-14 to LR-18 (SQLScripts/2201)
        ["cashier-closing"]     = new[] { "paymentMethodId", "collectedBy" },
        ["work-pending"]        = new[] { "stage", "waitBand", "departmentId" },
        ["turnaround"]          = new[] { "tatStatus", "departmentId" },
        ["critical-values"]     = new[] { "severity", "resultStatus", "communication", "departmentId" },
        ["delta-check"]         = new[] { "deltaLimit", "direction", "departmentId" },
        ["abnormal-results"]    = new[] { "signal", "departmentId" },
        // LR-19 / LR-20 / LR-22 (SQLScripts/2209)
        ["sign-off"]            = new[] { "show", "level", "source", "pathologistId", "departmentId" },
        ["dispatch-print"]      = new[] { "dispatchStatus", "billingType", "printedBy" },
        ["unauthorized"]        = new[] { "withdrawAction", "outcome", "amended", "unapprovedBy", "departmentId" },
        // LR-24 / LR-26 / LR-27 (SQLScripts/2210)
        ["revenue-trend"]       = new[] { "billingType", "createdBy" },
        ["test-revenue"]        = new[] { "kind", "billingType", "departmentId", "createdBy" },   // LR-23 (SQLScripts/2267)
        ["patient-analytics"]   = new[] { "patientType", "ageBand", "gender", "createdBy" },
        ["staff-productivity"]  = new[] { "activity", "staffId" },
        // Quality & Compliance BOM & costing (SQLScripts/2248)
        // LF-06 equipment and EQAS register (SQLScripts/2253)
        ["iqc-runs"]              = new[] { "runStatus", "analyzerId", "testId" },   // LF-05, SQLScripts/2254
        ["equipment-due"]         = new[] { "dueState", "typeId", "departmentId" },
        ["equipment-downtime"]    = new[] { "breakdownStatus", "typeId" },
        ["eqas-performance"]      = new[] { "performance", "programId" },
        ["capa-register"]         = new[] { "capaStatus", "sourceType" },
        ["bom-consumption"]       = new[] { "runType", "departmentId", "itemId" },   // SQLScripts/2249
        ["bom-register"]          = new[] { "appliesTo", "departmentId", "categoryId" },
        ["bom-coverage"]          = new[] { "coverage", "departmentId" },
        ["item-where-used"]       = new[] { "usage", "categoryId", "itemId" },
        ["bom-item-stock"]        = new[] { "stockStatus", "usage", "categoryId", "storeId" },   // SQLScripts/2652
        ["bom-history"]           = new[] { "eventType", "departmentId", "changedBy" },
        ["test-cost-sheet"]       = new[] { "kind", "departmentId" },
        ["price-vs-cost"]         = new[] { "kind", "marginBand", "departmentId" },
        ["margin-alert"]          = new[] { "threshold", "kind", "departmentId" },
        ["package-profitability"] = new[] { "kind" },
        ["sample-kit-cost"]       = new[] { "kitStatus" },
        ["analyzer-cost"]         = new[] { "analyzerId", "departmentId" },
        ["price-impact"]          = new[] { "changePct", "itemId", "categoryId" },
        ["dept-cost-summary"]     = new[] { "kind" },
    };

    private IActionResult LabReportPage(string viewName)
    {
        ViewBag.CanSeeAllCollections = CanSeeAllCollections();
        return View(viewName);
    }

    [HttpGet] public IActionResult LabBillingRegister() => LabReportPage("LabBillingRegister");
    [HttpGet] public IActionResult LabRefDoctorBilling() => LabReportPage("LabRefDoctorBilling");   // SQLScripts/2379
    [HttpGet] public IActionResult LabMarketingBusiness() => LabReportPage("LabMarketingBusiness");   // SQLScripts/2443
    [HttpGet] public IActionResult LabOutstandingDues() => LabReportPage("LabOutstandingDues");
    [HttpGet] public IActionResult LabPatientOrders() => LabReportPage("LabPatientOrders");
    [HttpGet] public IActionResult LabCancellationRefund() => LabReportPage("LabCancellationRefund");
    [HttpGet] public IActionResult LabMembershipPoints() => LabReportPage("LabMembershipPoints");
    [HttpGet] public IActionResult LabB2BPartnerBilling() => LabReportPage("LabB2BPartnerBilling");
    [HttpGet] public IActionResult LabB2BBillingReport() => LabReportPage("LabB2BBillingReport");
    [HttpGet] public IActionResult LabFranchiseWallet() => LabReportPage("LabFranchiseWallet");
    [HttpGet] public IActionResult LabB2BOutstanding() => LabReportPage("LabB2BOutstanding");
    [HttpGet] public IActionResult LabSamplesPending() => LabReportPage("LabSamplesPending");
    [HttpGet] public IActionResult LabSampleRejection() => LabReportPage("LabSampleRejection");
    [HttpGet] public IActionResult LabSampleTransfer() => LabReportPage("LabSampleTransfer");
    [HttpGet] public IActionResult LabOutsourcedTests() => LabReportPage("LabOutsourcedTests");
    [HttpGet] public IActionResult LabCashierClosing() => LabReportPage("LabCashierClosing");
    [HttpGet] public IActionResult LabWorkPending() => LabReportPage("LabWorkPending");
    [HttpGet] public IActionResult LabTurnaroundTime() => LabReportPage("LabTurnaroundTime");
    [HttpGet]
    public async Task<IActionResult> LabCriticalValues([FromServices] EMR.Web.Data.ApplicationDbContext db)
    {
        // Communication columns only when the branch uses the feature (Hospital Settings > LAB, SQLScripts/2202);
        // rows then offer "Record communication" to users allowed the page's CRITICAL_COMM control
        var branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;
        var enabled = await Microsoft.EntityFrameworkCore.EntityFrameworkQueryableExtensions.FirstOrDefaultAsync(
            db.HospitalSettings.Where(s => s.BranchId == branchId).Select(s => (bool?)s.CriticalValueCommunicationRequired)) ?? false;
        ViewBag.CriticalCommEnabled = enabled;
        ViewBag.CanRecordCritical = enabled && await _permissionGuard.AllowsAsync(HttpContext, "REPORTS.LABCRITICAL", "CRITICAL_COMM");
        return LabReportPage("LabCriticalValues");
    }
    [HttpGet] public IActionResult LabDeltaCheck() => LabReportPage("LabDeltaCheck");
    [HttpGet] public IActionResult LabAbnormalResults() => LabReportPage("LabAbnormalResults");
    [HttpGet] public IActionResult LabSignOff() => LabReportPage("LabSignOff");
    [HttpGet] public IActionResult LabDispatchPrint() => LabReportPage("LabDispatchPrint");
    [HttpGet] public IActionResult LabUnauthorized() => LabReportPage("LabUnauthorized");
    [HttpGet] public IActionResult LabRevenueTrend() => LabReportPage("LabRevenueTrend");
    [HttpGet] public IActionResult LabTestRevenue() => LabReportPage("LabTestRevenue");
    [HttpGet] public IActionResult LabPatientAnalytics() => LabReportPage("LabPatientAnalytics");
    [HttpGet] public IActionResult LabStaffProductivity() => LabReportPage("LabStaffProductivity");

    // Quality & Compliance > BOM & costing reports (SQLScripts/2248): company masters, the same for every user of the branch
    // LF-06 equipment and EQAS register (SQLScripts/2253): branch masters, the same for every user of the branch
    [HttpGet] public IActionResult LabIqcRuns() => LabReportPage("LabIqcRuns");   // LF-05, SQLScripts/2254
    [HttpGet] public IActionResult LabEquipmentDue() => LabReportPage("LabEquipmentDue");
    [HttpGet] public IActionResult LabEquipmentDowntime() => LabReportPage("LabEquipmentDowntime");
    [HttpGet] public IActionResult LabEqasPerformance() => LabReportPage("LabEqasPerformance");
    [HttpGet] public IActionResult LabCapaRegister() => LabReportPage("LabCapaRegister");
    [HttpGet] public IActionResult LabBomConsumption() => LabReportPage("LabBomConsumption");
    [HttpGet] public IActionResult LabBomRegister() => LabReportPage("LabBomRegister");
    [HttpGet] public IActionResult LabBomCoverage() => LabReportPage("LabBomCoverage");
    [HttpGet] public IActionResult LabItemWhereUsed() => LabReportPage("LabItemWhereUsed");
    [HttpGet] public IActionResult LabBomItemStock() => LabReportPage("LabBomItemStock");   // SQLScripts/2652
    [HttpGet] public IActionResult LabBomHistory() => LabReportPage("LabBomHistory");
    [HttpGet] public IActionResult LabTestCostSheet() => LabReportPage("LabTestCostSheet");
    [HttpGet] public IActionResult LabPriceVsCost() => LabReportPage("LabPriceVsCost");
    [HttpGet] public IActionResult LabMarginAlert() => LabReportPage("LabMarginAlert");
    [HttpGet] public IActionResult LabPackageProfitability() => LabReportPage("LabPackageProfitability");
    [HttpGet] public IActionResult LabSampleKitCost() => LabReportPage("LabSampleKitCost");
    [HttpGet] public IActionResult LabAnalyzerCost() => LabReportPage("LabAnalyzerCost");
    [HttpGet] public IActionResult LabPriceImpact() => LabReportPage("LabPriceImpact");
    [HttpGet] public IActionResult LabDeptCostSummary() => LabReportPage("LabDeptCostSummary");

    /// <summary>LF-18 Owner MIS & Test Revenue: one management view of the lab for a period (revenue view; cost comes with LF-07).</summary>
    [HttpGet]
    public IActionResult LabOwnerMis() => View();

    [HttpGet]
    public async Task<IActionResult> GetLabOwnerMisData(string fromDate, string toDate, string? scope)
    {
        var branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;
        if (!DateTime.TryParse(fromDate, out var fDate)) fDate = DateTime.Today;
        if (!DateTime.TryParse(toDate, out var tDate)) tDate = DateTime.Today;
        if (tDate < fDate) (fDate, tDate) = (tDate, fDate);
        if ((tDate - fDate).TotalDays > 366)
            return Json(new { success = false, message = "Please select a date range of up to one year." });

        // who is asking always comes from the login; "all" covers only the branches the user works in
        var query = new Dictionary<string, string?>
        {
            ["branchId"] = branchId.ToString(),
            ["fromDate"] = fDate.ToString("yyyy-MM-dd"),
            ["toDate"] = tDate.ToString("yyyy-MM-dd"),
            ["allBranches"] = string.Equals(scope, "all", StringComparison.OrdinalIgnoreCase) ? "true" : "false",
            ["userId"] = User.GetUserId().ToString(),
            ["isSuperAdmin"] = User.IsSuperAdmin() ? "true" : "false"
        };
        var result = await _reportApi.GetLabOwnerMisRawAsync(query);
        if (!result.IsSuccess)
            return Json(new { success = false, message = result.ErrorMessage ?? "Unable to load the report." });
        return Content("{\"success\":true,\"data\":" + result.Data + "}", "application/json");
    }

    /// <summary>Monthly Business Growth: month-wise growth or loss of the lab (SQLScripts/2546).</summary>
    [HttpGet]
    public IActionResult LabMonthlyGrowth() => View();

    [HttpGet]
    public Task<IActionResult> GetLabMonthlyGrowthData(string fromMonth, string toMonth, string? scope)
        => MonthlyGrowthDataAsync(fromMonth, toMonth, scope, _reportApi.GetLabMonthlyGrowthRawAsync);

    /// <summary>OPD Monthly Business Growth: month-wise growth or loss of the OPD (SQLScripts/2547).</summary>
    [HttpGet]
    public IActionResult OpdMonthlyGrowth() => View();

    [HttpGet]
    public Task<IActionResult> GetOpdMonthlyGrowthData(string fromMonth, string toMonth, string? scope)
        => MonthlyGrowthDataAsync(fromMonth, toMonth, scope, _reportApi.GetOpdMonthlyGrowthRawAsync);

    /// <summary>Pharmacy Monthly Business Growth: month-wise growth or loss of the pharmacy (SQLScripts/2548).</summary>
    [HttpGet]
    public IActionResult PharmacyMonthlyGrowth() => View();

    [HttpGet]
    public Task<IActionResult> GetPharmacyMonthlyGrowthData(string fromMonth, string toMonth, string? scope)
        => MonthlyGrowthDataAsync(fromMonth, toMonth, scope, _reportApi.GetPharmacyMonthlyGrowthRawAsync);

    private async Task<IActionResult> MonthlyGrowthDataAsync(string fromMonth, string toMonth, string? scope,
        Func<IDictionary<string, string?>, Task<ReportApiResult<string>>> fetch)
    {
        var branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;
        // inputs are yyyy-MM (month pickers); a full date is accepted too
        static DateTime? Month(string? s) =>
            DateTime.TryParseExact(s, "yyyy-MM", System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.None, out var d) ? d
            : DateTime.TryParse(s, out d) ? new DateTime(d.Year, d.Month, 1) : null;
        var today = new DateTime(DateTime.Today.Year, DateTime.Today.Month, 1);
        var fMonth = Month(fromMonth) ?? today.AddMonths(-11);
        var tMonth = Month(toMonth) ?? today;
        if (tMonth < fMonth) (fMonth, tMonth) = (tMonth, fMonth);
        if ((tMonth.Year - fMonth.Year) * 12 + tMonth.Month - fMonth.Month > 23)
            return Json(new { success = false, message = "Please select up to 24 months." });

        var query = new Dictionary<string, string?>
        {
            ["branchId"] = branchId.ToString(),
            ["fromMonth"] = fMonth.ToString("yyyy-MM-dd"),
            ["toMonth"] = tMonth.ToString("yyyy-MM-dd"),
            ["allBranches"] = string.Equals(scope, "all", StringComparison.OrdinalIgnoreCase) ? "true" : "false",
            ["userId"] = User.GetUserId().ToString(),
            ["isSuperAdmin"] = User.IsSuperAdmin() ? "true" : "false"
        };
        var result = await fetch(query);
        if (!result.IsSuccess)
            return Json(new { success = false, message = result.ErrorMessage ?? "Unable to load the report." });
        return Content("{\"success\":true,\"data\":" + result.Data + "}", "application/json");
    }

    // ── LR-13 Outsourced Test Register: Mark sent / Mark result received ──
    // Each is its own control of the page (Settings > Security); the procedure validates the test and the dates.
    private const string OutsourcedPage = "REPORTS.LABOUTSOURCED";

    public sealed class OutsourceActionInput
    {
        public int LabOrderId { get; set; }
        public string SampleIds { get; set; } = string.Empty;
        public string? BillNo { get; set; }
        public string? TestName { get; set; }
        public string? OutsideLab { get; set; }
        public string? ExternalRefNo { get; set; }
        public DateTime? ActionOn { get; set; }
        public string? Remarks { get; set; }
    }

    [HttpPost]
    [ValidateAntiForgeryToken]
    public Task<IActionResult> MarkOutsourceSent([FromBody] OutsourceActionInput input) =>
        OutsourceActionAsync("sent", "OUTSOURCE_SEND", input);

    [HttpPost]
    [ValidateAntiForgeryToken]
    public Task<IActionResult> MarkOutsourceReceived([FromBody] OutsourceActionInput input) =>
        OutsourceActionAsync("received", "OUTSOURCE_RESULT", input);

    private async Task<IActionResult> OutsourceActionAsync(string action, string control, OutsourceActionInput input)
    {
        if (input == null || input.LabOrderId <= 0 || string.IsNullOrWhiteSpace(input.SampleIds))
            return Json(new { success = false, message = "Select the outsourced test first." });
        if (!await _permissionGuard.AllowsAsync(HttpContext, OutsourcedPage, control))
            return Json(new { success = false, code = "FORBIDDEN", message = action == "sent"
                ? "You do not have permission to mark samples as sent to an outside lab."
                : "You do not have permission to record outside-lab results." });

        var branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;
        var result = await _reportApi.LabOutsourceActionAsync(action, new LabOutsourceActionModel
        {
            BranchId = branchId, LabOrderId = input.LabOrderId, SampleIds = input.SampleIds,
            OutsideLab = input.OutsideLab, ExternalRefNo = input.ExternalRefNo, ActionOn = input.ActionOn, Remarks = input.Remarks,
            UserId = User.GetUserId(), IsSuperAdmin = User.IsSuperAdmin()
        });
        if (!result.IsSuccess)
            return Json(new { success = false, message = result.ErrorMessage ?? "The action was not accepted." });

        try
        {
            await _auditLog.LogActivityAsync(
                eventType: "Lab Outsourcing",
                actionName: action == "sent" ? "LAB.OutsourceSent" : "LAB.OutsourceResultReceived",
                description: action == "sent"
                    ? $"{input.TestName} of bill {input.BillNo} sent to outside lab {input.OutsideLab}{(string.IsNullOrWhiteSpace(input.ExternalRefNo) ? "" : $" (ref {input.ExternalRefNo})")}."
                    : $"Outside-lab result of {input.TestName} of bill {input.BillNo} received.",
                userId: User.GetUserId(),
                branchId: branchId,
                moduleCode: "LAB",
                referenceNo: input.BillNo,
                referenceId: input.LabOrderId,
                metadata: new { input.LabOrderId, input.SampleIds, input.TestName, input.OutsideLab, input.ExternalRefNo, input.ActionOn, input.Remarks });
        }
        catch { /* audit only */ }

        return Json(new { success = true, message = action == "sent" ? "Marked as sent to the outside lab." : "Outside-lab result recorded." });
    }

    /// <summary>
    /// Daily Billing Register as Excel or PDF, built on the server (SQLScripts/2385): Detail = bill by bill with its test
    /// and misc-charge lines; Summary = the chosen grouping. Same data, scope and filters as the page (GetLabReportData);
    /// drillField / drillValue narrow it to the Summary line opened in Detail.
    /// </summary>
    [HttpGet]
    public async Task<IActionResult> ExportLabBillingRegister(string format, string fromDate, string toDate, string? search,
        string? billingType, string? paymentStatus, string? createdBy, string? view, string? group, string? drillField, string? drillValue)
    {
        var pdf = string.Equals(format, "pdf", StringComparison.OrdinalIgnoreCase);
        if (!pdf && !string.Equals(format, "excel", StringComparison.OrdinalIgnoreCase))
            return BadRequest(new { success = false, message = "Choose Excel or PDF." });

        var branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;
        if (!DateTime.TryParse(fromDate, out var fDate)) fDate = DateTime.Today;
        if (!DateTime.TryParse(toDate, out var tDate)) tDate = DateTime.Today;
        if (tDate < fDate) (fDate, tDate) = (tDate, fDate);
        if ((tDate - fDate).TotalDays > 366)
            return BadRequest(new { success = false, message = "Please select a date range of up to one year." });

        var seeAll = CanSeeAllCollections();
        var query = new Dictionary<string, string?>
        {
            ["branchId"] = branchId.ToString(), ["fromDate"] = fDate.ToString("yyyy-MM-dd"), ["toDate"] = tDate.ToString("yyyy-MM-dd"),
            ["search"] = search, ["userId"] = User.GetUserId().ToString(),
            ["isAdmin"] = seeAll ? "true" : "false", ["isSuperAdmin"] = User.IsSuperAdmin() ? "true" : "false",
            ["billingType"] = billingType, ["paymentStatus"] = paymentStatus, ["createdBy"] = createdBy
        };
        var result = await _reportApi.RunLabReportRawAsync("billing-register", query);
        if (!result.IsSuccess || string.IsNullOrWhiteSpace(result.Data))
            return StatusCode(StatusCodes.Status502BadGateway, new { success = false, message = result.ErrorMessage ?? "Unable to load the billing register." });

        using var json = System.Text.Json.JsonDocument.Parse(result.Data);
        List<Dictionary<string, System.Text.Json.JsonElement>> Set(string name) =>
            json.RootElement.TryGetProperty(name, out var a) && a.ValueKind == System.Text.Json.JsonValueKind.Array
                ? a.EnumerateArray().Select(x => x.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.Clone())).ToList() : new();
        var rows = Set("rows");
        var lines = Set("lines");
        var groups = Set("groups");
        var S = EMR.Web.Services.Reports.LabBillingRegisterExport.S;
        if (!string.IsNullOrWhiteSpace(drillField) && drillValue != null)
            rows = rows.Where(r => S(r, drillField) == drillValue).ToList();
        var ids = rows.Select(r => S(r, "LabOrderId")).ToHashSet();
        lines = lines.Where(l => ids.Contains(S(l, "LabOrderId"))).ToList();

        var groupKey = group is "byDate" or "byPaymentStatus" or "byBillingType" or "byCreatedBy" ? group : "byDate";
        var groupLabel = groupKey switch { "byPaymentStatus" => "Payment status", "byBillingType" => "Billing type", "byCreatedBy" => "Billed by", _ => "Bill date" };
        var filters = new List<string>();
        if (!string.IsNullOrWhiteSpace(billingType)) filters.Add("Billing: " + billingType);
        if (!string.IsNullOrWhiteSpace(paymentStatus)) filters.Add("Payment: " + paymentStatus);
        if (seeAll && !string.IsNullOrWhiteSpace(createdBy)) filters.Add("Billed by: " + (rows.FirstOrDefault() is { } fr ? S(fr, "CreatedBy") : "#" + createdBy));
        if (!string.IsNullOrWhiteSpace(search)) filters.Add($"Search: \"{search.Trim()}\"");
        if (!string.IsNullOrWhiteSpace(drillField) && drillValue != null) filters.Add($"{drillField}: {drillValue}");

        var info = new EMR.Web.Services.Reports.BillingRegisterExportInfo(
            User.FindFirst("BranchName")?.Value ?? User.FindFirst("BranchCode")?.Value ?? string.Empty,
            fDate, tDate, filters, User.GetDisplayName(), DateTime.Now, seeAll);
        var v = string.Equals(view, "summary", StringComparison.OrdinalIgnoreCase) ? "summary" : "detail";
        var name = $"Daily_Billing_Register_{v}_{fDate:yyyy-MM-dd}_to_{tDate:yyyy-MM-dd}";
        return pdf
            ? File(EMR.Web.Services.Reports.LabBillingRegisterExport.BuildPdf(rows, lines, groups, v, groupKey, groupLabel, info), "application/pdf", name + ".pdf")
            : File(EMR.Web.Services.Reports.LabBillingRegisterExport.BuildExcel(rows, lines, groups, v, groupKey, groupLabel, info),
                   "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", name + ".xlsx");
    }

    [HttpGet]
    public Task<IActionResult> GetLabReportData(string report, string fromDate, string toDate, string? search)
        => RegisterDataAsync(LabReportFilters, _reportApi.RunLabReportRawAsync, report, fromDate, toDate, search);

    // ── Reports > OPD registers (OPD Reports Roadmap, SQLScripts/2211): same page, script and rules as the LAB ones ──
    private static readonly Dictionary<string, string[]> OpdReportFilters = new(StringComparer.OrdinalIgnoreCase)
    {
        ["billing-register"]    = new[] { "paymentStatus", "doctorId", "createdBy" },
        ["cashier-closing"]     = new[] { "paymentMethodId", "collectedBy" },
        ["outstanding-dues"]    = new[] { "ageBucket", "doctorId", "createdBy" },
        ["discount-register"]   = new[] { "reasonStatus", "approvedBy", "doctorId", "enteredBy" },
        ["cancellation-refund"] = new[] { "cancellationType", "refundStatus", "cancelledBy" },
        // OR-24 / OR-25 / OR-26 (SQLScripts/2212)
        ["revenue-trend"]          = new[] { "visitMode", "doctorId", "createdBy" },
        ["patient-analytics"]      = new[] { "patientType", "ageBand", "gender", "doctorId", "createdBy" },
        ["speciality-performance"] = new[] { "visitMode", "specialityId", "doctorId" },
        // OR-31 to OR-36 doctor payout (SQLScripts/2214)
        ["doctor-share"]           = new[] { "lineType", "settleStatus", "doctorId" },
        ["doctor-payout"]          = new[] { "status", "paymentMode", "doctorId" },
        ["doctor-payable"]         = new[] { "stage", "ageBucket", "doctorId" },
        ["doctor-statement"]       = new[] { "entryType", "doctorId" },
        ["doctor-tds"]             = new[] { "panStatus", "doctorId" },
        ["doctor-revenue-share"]   = new[] { "ruleStatus", "specialityId", "doctorId" },
    };

    [HttpGet] public IActionResult OpdBillingRegister() => LabReportPage("OpdBillingRegister");
    [HttpGet] public IActionResult OpdCashierClosing() => LabReportPage("OpdCashierClosing");
    [HttpGet] public IActionResult OpdOutstandingDues() => LabReportPage("OpdOutstandingDues");
    [HttpGet] public IActionResult OpdDiscountRegister() => LabReportPage("OpdDiscountRegister");
    [HttpGet] public IActionResult OpdCancellationRefund() => LabReportPage("OpdCancellationRefund");
    [HttpGet] public IActionResult OpdRevenueTrend() => LabReportPage("OpdRevenueTrend");
    [HttpGet] public IActionResult OpdPatientAnalytics() => LabReportPage("OpdPatientAnalytics");
    [HttpGet] public IActionResult OpdSpecialityPerformance() => LabReportPage("OpdSpecialityPerformance");
    [HttpGet] public IActionResult OpdDoctorShareRegister() => LabReportPage("OpdDoctorShareRegister");
    [HttpGet] public IActionResult OpdDoctorPayoutRegister() => LabReportPage("OpdDoctorPayoutRegister");
    [HttpGet] public IActionResult OpdDoctorPayable() => LabReportPage("OpdDoctorPayable");
    [HttpGet] public IActionResult OpdDoctorStatement() => LabReportPage("OpdDoctorStatement");
    [HttpGet] public IActionResult OpdDoctorTdsRegister() => LabReportPage("OpdDoctorTdsRegister");
    [HttpGet] public IActionResult OpdDoctorRevenueShare() => LabReportPage("OpdDoctorRevenueShare");

    [HttpGet]
    public Task<IActionResult> GetOpdReportData(string report, string fromDate, string toDate, string? search)
        => RegisterDataAsync(OpdReportFilters, _reportApi.RunOpdReportRawAsync, report, fromDate, toDate, search);

    /// <summary>One data action shape for every register: only known reports and their own filters are passed on.</summary>
    private async Task<IActionResult> RegisterDataAsync(Dictionary<string, string[]> known,
        Func<string, IDictionary<string, string?>, Task<ReportApiResult<string>>> run,
        string report, string fromDate, string toDate, string? search)
    {
        if (string.IsNullOrWhiteSpace(report) || !known.TryGetValue(report, out var filters))
            return Json(new { success = false, message = "Unknown report." });

        var branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;
        if (!DateTime.TryParse(fromDate, out var fDate)) fDate = DateTime.Today;
        if (!DateTime.TryParse(toDate, out var tDate)) tDate = DateTime.Today;
        if (tDate < fDate) (fDate, tDate) = (tDate, fDate);
        if ((tDate - fDate).TotalDays > 366)
            return Json(new { success = false, message = "Please select a date range of up to one year." });

        // who is asking always comes from the login, never from the page
        var seeAll = CanSeeAllCollections();
        var query = new Dictionary<string, string?>
        {
            ["branchId"] = branchId.ToString(),
            ["fromDate"] = fDate.ToString("yyyy-MM-dd"),
            ["toDate"] = tDate.ToString("yyyy-MM-dd"),
            ["search"] = search,
            ["userId"] = User.GetUserId().ToString(),
            ["isAdmin"] = seeAll ? "true" : "false",
            ["isSuperAdmin"] = User.IsSuperAdmin() ? "true" : "false"
        };
        foreach (var f in filters) query[f] = Request.Query[f].ToString();

        var result = await run(report, query);
        if (!result.IsSuccess)
            return Json(new { success = false, message = result.ErrorMessage ?? "Unable to load the report." });
        return Content("{\"success\":true,\"scope\":\"" + (seeAll ? "ALL" : "SELF") + "\",\"data\":" + result.Data + "}", "application/json");
    }
}

/// <summary>A row of dbo.usp_Report_PatientRegister (SQLScripts/2283).</summary>
public class PatientRegisterRow
{
    public int PatientId { get; set; }
    public string? PatientCode { get; set; }
    public DateTime RegistrationDate { get; set; }
    public string? PatientName { get; set; }
    public string? Gender { get; set; }
    public DateTime? DateOfBirth { get; set; }
    public int? AgeYears { get; set; }
    public string? PhoneNumber { get; set; }
    public string? SecondaryPhoneNumber { get; set; }
    public string? EmailId { get; set; }
    public string? BloodGroup { get; set; }
    public int? RelationId { get; set; }
    public string? RelationName { get; set; }
    public bool IsHead { get; set; }
    public int? HeadPatientId { get; set; }
    public string? HeadCode { get; set; }
    public string? HeadName { get; set; }
    public int FamilyCount { get; set; }
    public string? Address { get; set; }
    public string? AreaName { get; set; }
    public string? CityName { get; set; }
    public string? DistrictName { get; set; }
    public string? StateName { get; set; }
    public string? BranchName { get; set; }
    public string? RegisteredBy { get; set; }
    public string? ReferralDoctor { get; set; }
    public int? CardId { get; set; }
    public string? CardNo { get; set; }
    public string? PlanName { get; set; }
    public string? CardStatus { get; set; }
    public int OpdVisits { get; set; }
    public int LabBills { get; set; }
    public DateTime? LastVisit { get; set; }
    public bool IsActive { get; set; }
}
