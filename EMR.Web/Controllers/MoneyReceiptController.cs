using System.Data;
using Dapper;
using EMR.Shared.Security;
using EMR.Web.Data;
using EMR.Web.Extensions;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;

namespace EMR.Web.Controllers;

/// <summary>
/// Money Receipt (A5 landscape, laid out like the bill print) for a payment collected against an OPD / LAB bill that was saved with a balance due
/// (SQLScripts/2204). Offered by the payment modal after a due collection; the first payment at billing keeps its
/// bill print and a B2B settlement keeps LabOrderBooking/PrintSettlementReceipt. Allowed by the VIEW of any page that
/// collects a due; the receipt must belong to the login branch unless Super Admin.
/// </summary>
[Authorize]
public class MoneyReceiptController(
    IDbConnectionFactory db,
    ApplicationDbContext dbContext,
    IPrintTemplateRuntime printTemplates,
    ILogger<MoneyReceiptController> logger) : Controller
{
    [HttpGet]
    [RequiresPermission("OPD.DASHBOARD", "VIEW")]
    [RequiresPermission("OPD.SERVICEBOOKING", "VIEW")]
    [RequiresPermission("OPD.PATIENTREGISTRATION", "VIEW")]
    [RequiresPermission("LAB.LABORDERBOOKING.B2CORDERLIST", "VIEW")]
    [RequiresPermission("LAB.LABORDERBOOKING.B2CBOOKING", "VIEW")]
    [RequiresPermission("LAB.LABORDERBOOKING.B2BBOOKING", "VIEW")]
    [RequiresPermission("LAB.LABORDERBOOKING.B2BREGISTRATION", "VIEW")]
    [RequiresPermission("LAB.LABREPORTDISPATCH", "COLLECT_PAYMENT")]   // 2466: Collect Payment on Report Dispatch
    public async Task<IActionResult> Print(string receiptNo)
    {
        receiptNo = (receiptNo ?? string.Empty).Trim();
        if (receiptNo.Length == 0 || receiptNo.Length > 50)
            return View(new MoneyReceiptViewModel { Message = "Receipt number is required." });

        int? branchId = User.IsSuperAdmin() ? null : (User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId"));
        if (branchId == null && !User.IsSuperAdmin())
            return View(new MoneyReceiptViewModel { ReceiptNo = receiptNo, Message = "Please select a branch first." });

        MoneyReceiptViewModel? vm;
        List<MoneyReceiptLine> lines;
        bool isDue, branchAllowed;
        int receiptBranchId;
        try
        {
            using var con = db.CreateConnection();
            using var grid = await con.QueryMultipleAsync("dbo.usp_MoneyReceipt_Get",
                new { ReceiptNo = receiptNo, BranchId = branchId }, commandType: CommandType.StoredProcedure);
            var head = await grid.ReadFirstOrDefaultAsync();
            if (head == null || head.ReceiptNo == null)
                return View(new MoneyReceiptViewModel { ReceiptNo = receiptNo, Message = $"Receipt {receiptNo} was not found." });
            lines = (await grid.ReadAsync<MoneyReceiptLine>()).ToList();

            isDue          = (bool)head.IsDueCollection;
            branchAllowed  = (bool)head.BranchAllowed;
            receiptBranchId = (int)(head.BranchId ?? 0);
            vm = new MoneyReceiptViewModel
            {
                ReceiptNo      = (string)head.ReceiptNo,
                ReceiptOn      = (DateTime)head.ReceiptOn,
                ModuleCode     = (string?)head.ModuleCode ?? string.Empty,
                BranchName     = (string?)head.BranchName,
                BillNo         = (string?)head.BillNo,
                BillDate       = (DateTime?)head.BillDate,
                TokenNo        = (string?)head.TokenNo,
                BookingNo      = (string?)head.BookingNo,   // 2384
                PatientCode    = (string?)head.PatientCode,
                PatientName    = (string?)head.PatientName,
                PatientPhone   = (string?)head.PatientPhone,
                NetAmount      = (decimal)head.NetAmount,
                PaidBefore     = (decimal)head.PaidBefore,
                Amount         = (decimal)head.Amount,
                BalanceAfter   = (decimal)head.BalanceAfter,
                ReceivedByName = (string?)head.ReceivedByName,
                Lines          = lines,
                GrossAmount    = (decimal?)head.GrossAmount ?? 0m,
                DiscountAmount = (decimal?)head.DiscountAmount ?? 0m,
                DiscountType   = (string?)head.DiscountType,
                DiscountValue  = (decimal?)head.DiscountValue,
                RoundOffAmount = (decimal?)head.RoundOffAmount ?? 0m,
                DiscountReason = (string?)head.DiscountReason,
                DiscountApprovedByName = (string?)head.DiscountApprovedByName,
                DiscountOnThisReceipt  = (bool?)head.DiscountOnThisReceipt ?? false
            };

            // membership points of the bill this receipt belongs to (B2C LAB)
            if (vm.ModuleCode == "LAB")
            {
                var mem = await con.QueryFirstOrDefaultAsync<(string? CardNo, decimal Earned, decimal Balance)>(@"
                    SELECT TOP 1 c.CardNo, ISNULL(ph.PointsEarned, 0), ISNULL(c.PointsBalance, 0)
                    FROM dbo.PaymentDetail pd
                    JOIN dbo.PaymentHeader ph ON ph.PaymentHeaderId = pd.PaymentHeaderId
                    JOIN dbo.MembershipCard c ON c.CardId = ph.MembershipCardId
                    WHERE pd.ReceiptNo = @ReceiptNo", new { ReceiptNo = receiptNo });
                if (mem.CardNo != null)
                {
                    vm.MembershipCardNo = mem.CardNo;
                    vm.PointsEarned     = mem.Earned;
                    vm.PointsBalance    = mem.Balance;
                }
            }
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Money receipt {ReceiptNo} could not be loaded", receiptNo);
            return View(new MoneyReceiptViewModel { ReceiptNo = receiptNo, Message = "The receipt could not be loaded. Please try again." });
        }

        if (!branchAllowed)
            return View(new MoneyReceiptViewModel { ReceiptNo = receiptNo, Message = $"Receipt {receiptNo} belongs to another branch." });
        if (!isDue)
            return View(new MoneyReceiptViewModel { ReceiptNo = receiptNo,
                Message = $"Receipt {receiptNo} is not a due collection. A Money Receipt is printed only for a payment collected against a bill's balance due; print the bill instead." });

        var settings = await dbContext.HospitalSettings.Where(s => s.BranchId == receiptBranchId && s.IsActive).FirstOrDefaultAsync()
                       ?? await dbContext.HospitalSettings.FirstOrDefaultAsync(s => s.IsActive);
        vm.HospitalName       = settings?.HospitalName ?? "eMeditech Hospital";
        vm.HospitalAddress    = settings?.Address;
        vm.HospitalPhone      = settings?.ContactNumber1;
        vm.HospitalEmail      = settings?.EmailAddress;
        vm.HospitalGSTIN      = settings?.GSTCode;
        vm.HospitalLogoPath   = settings?.LogoPath;
        vm.RegistrationNumber = settings?.RegistrationNumber;
        vm.HospitalType           = settings?.HospitalType;
        vm.HospitalEmergencyPhone = settings?.EmergencyNumber;
        vm.HospitalWebsite        = settings?.Website;
        vm.NabhStatus             = settings?.NabhStatus;
        vm.NabhCertificateNo      = settings?.NabhCertificateNo;
        // a due collection is a B2C payment: LAB follows the B2C bill's letterhead setting, as the bill print does
        vm.ShowHeaderFooter = vm.ModuleCode != "LAB" || (settings?.LabB2CBillPrintHeaderRequired ?? true);
        vm.PrintedByName    = User.FindFirst("DisplayName")?.Value ?? User.Identity?.Name;
        // printed on the LAB bill's paper (Hospital Settings > LAB > LAB Bill Print Page Size)
        vm.PageSize = settings?.LabBillPrintPageSize is "A5L" or "A4H" ? settings.LabBillPrintPageSize : "A4";

        // Utility > Print Templates (SQLScripts/2324): the branch's Bill template header / footer, as on the bill
        try
        {
            await printTemplates.ApplyToBillAsync(ViewData, User, receiptBranchId, new PrintDocInfo
            {
                DocNo     = vm.ReceiptNo,
                DocDate   = vm.ReceiptOn.ToString("dd-MMM-yyyy hh:mm tt"),
                TokenNo   = vm.TokenNo,
                CopyLabel = "Original",
                PrintedBy = vm.PrintedByName,
                CreatedBy = vm.ReceivedByName
            }, null);
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "Print template for money receipt {ReceiptNo} not applied; classic header used", receiptNo);
        }

        return View(vm);
    }
}
