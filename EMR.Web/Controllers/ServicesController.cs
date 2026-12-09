using EMR.Web.ApiClients;
using EMR.Web.Extensions;
using EMR.Web.Models.Entities;
using EMR.Web.Models.ViewModels;
using EMR.Web.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Controllers;

[Authorize]
public class ServicesController(
    IServiceService serviceService, 
    IAuditLogService auditLogService,
    IOpdMasterApiClient opdApiClient) : Controller
{
    private static readonly List<string> ServiceTypes = ["Consulting", "Service"];

    public async Task<IActionResult> Index()
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return RedirectToAction("Login", "Account");

        try
        {
            var list = await opdApiClient.GetServicesAsync(branchId.Value);
            return View(list);
        }
        catch (HttpRequestException)
        {
            ViewData["PageName"] = "Service Master List";
            return View("ApiDown");
        }
    }

    [HttpGet]
    public IActionResult Create()
    {
        if (User.GetCurrentBranchId() is null) return RedirectToAction("Login", "Account");
        ViewBag.ServiceTypes = ServiceTypes;
        return View(new ServiceFormViewModel());
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Create(ServiceFormViewModel model)
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return RedirectToAction("Login", "Account");

        if (!string.IsNullOrWhiteSpace(model.ServiceType) && !ServiceTypes.Contains(model.ServiceType))
            ModelState.AddModelError(nameof(model.ServiceType), "Invalid service type selected.");

        var itemCode = model.ItemCode?.Trim().ToUpperInvariant() ?? string.Empty;
        if (!string.IsNullOrWhiteSpace(itemCode) &&
            await serviceService.ItemCodeExistsAsync(itemCode, branchId.Value))
            ModelState.AddModelError(nameof(model.ItemCode), "This Item Code already exists in the current branch.");

        // ConsultingType is required when ServiceType = 'Consulting'
        if (model.ServiceType == "Consulting")
        {
            if (string.IsNullOrWhiteSpace(model.ConsultingType))
                ModelState.AddModelError(nameof(model.ConsultingType), "Consulting Type is required for Consulting services.");
            else if (model.ConsultingType != "Walking" && model.ConsultingType != "Video")
                ModelState.AddModelError(nameof(model.ConsultingType), "Invalid Consulting Type.");
        }

        // IsRegistration is only valid for ServiceType = 'Service' and max one per branch
        if (model.IsRegistration)
        {
            if (model.ServiceType != "Service")
                ModelState.AddModelError(nameof(model.IsRegistration), "IsRegistration can only be set for Service type.");
            else if (await serviceService.IsRegistrationExistsAsync(branchId.Value))
                ModelState.AddModelError(nameof(model.IsRegistration), "A registration service already exists for this branch. Only one is allowed.");
        }

        if (model.IsGstRequired && (model.GstPercentage == null || model.GstPercentage <= 0))
        {
            ModelState.AddModelError(nameof(model.GstPercentage), "GST Percentage is required and must be greater than 0 when GST is enabled.");
        }

        if (!ModelState.IsValid)
        {
            ViewBag.ServiceTypes = ServiceTypes;
            return View(model);
        }

        await serviceService.CreateAsync(new ServiceMaster
        {
            ItemCode       = itemCode,
            ItemName       = model.ItemName.Trim(),
            ServiceType    = model.ServiceType,
            ItemCharges    = model.ItemCharges,
            IsRegistration = model.ServiceType == "Service" && model.IsRegistration,
            ConsultingType = model.ServiceType == "Consulting" ? model.ConsultingType : null,
            IsGstRequired  = model.IsGstRequired,
            GstPercentage  = model.IsGstRequired ? model.GstPercentage : null,
            IsDiscountable = model.IsDiscountable,
            BranchId       = branchId.Value,
            IsActive       = model.IsActive
        }, User.GetUserId());

        await auditLogService.LogAsync("MasterData", "Services.Create", $"Created service: {itemCode} - {model.ItemName.Trim()} ({model.ServiceType}) {EMR.Common.EmrCurrency.Symbol}{model.ItemCharges}{(model.IsDiscountable ? "" : ", not discountable")}");
        TempData["Success"] = "Service created successfully.";
        return RedirectToAction(nameof(Index));
    }

    [HttpGet]
    public async Task<IActionResult> Edit(int id)
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return RedirectToAction("Login", "Account");

        var entity = await serviceService.GetByIdAsync(id, branchId.Value);
        if (entity is null) return NotFound();

        ViewBag.ServiceTypes = ServiceTypes;
        return View(new ServiceFormViewModel
        {
            ServiceId      = entity.ServiceId,
            ItemCode       = entity.ItemCode,
            ItemName       = entity.ItemName,
            ServiceType    = entity.ServiceType,
            ItemCharges    = entity.ItemCharges,
            IsRegistration = entity.IsRegistration,
            ConsultingType = entity.ConsultingType,
            IsGstRequired  = entity.IsGstRequired,
            GstPercentage  = entity.GstPercentage,
            IsDiscountable = entity.IsDiscountable,
            IsActive       = entity.IsActive
        });
    }

    [HttpPost, ValidateAntiForgeryToken]
    public async Task<IActionResult> Edit(ServiceFormViewModel model)
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return RedirectToAction("Login", "Account");

        if (!string.IsNullOrWhiteSpace(model.ServiceType) && !ServiceTypes.Contains(model.ServiceType))
            ModelState.AddModelError(nameof(model.ServiceType), "Invalid service type selected.");

        var itemCode = model.ItemCode?.Trim().ToUpperInvariant() ?? string.Empty;
        if (!string.IsNullOrWhiteSpace(itemCode) &&
            await serviceService.ItemCodeExistsAsync(itemCode, branchId.Value, model.ServiceId))
            ModelState.AddModelError(nameof(model.ItemCode), "This Item Code already exists in the current branch.");

        // ConsultingType is required when ServiceType = 'Consulting'
        if (model.ServiceType == "Consulting")
        {
            if (string.IsNullOrWhiteSpace(model.ConsultingType))
                ModelState.AddModelError(nameof(model.ConsultingType), "Consulting Type is required for Consulting services.");
            else if (model.ConsultingType != "Walking" && model.ConsultingType != "Video")
                ModelState.AddModelError(nameof(model.ConsultingType), "Invalid Consulting Type.");
        }

        // IsRegistration is only valid for ServiceType = 'Service' and max one per branch
        if (model.IsRegistration)
        {
            if (model.ServiceType != "Service")
                ModelState.AddModelError(nameof(model.IsRegistration), "IsRegistration can only be set for Service type.");
            else if (await serviceService.IsRegistrationExistsAsync(branchId.Value, model.ServiceId))
                ModelState.AddModelError(nameof(model.IsRegistration), "A registration service already exists for this branch. Only one is allowed.");
        }

        if (model.IsGstRequired && (model.GstPercentage == null || model.GstPercentage <= 0))
        {
            ModelState.AddModelError(nameof(model.GstPercentage), "GST Percentage is required and must be greater than 0 when GST is enabled.");
        }

        if (!ModelState.IsValid)
        {
            ViewBag.ServiceTypes = ServiceTypes;
            return View(model);
        }

        await serviceService.UpdateAsync(new ServiceMaster
        {
            ServiceId      = model.ServiceId,
            ItemCode       = itemCode,
            ItemName       = model.ItemName.Trim(),
            ServiceType    = model.ServiceType,
            ItemCharges    = model.ItemCharges,
            IsRegistration = model.ServiceType == "Service" && model.IsRegistration,
            ConsultingType = model.ServiceType == "Consulting" ? model.ConsultingType : null,
            IsGstRequired  = model.IsGstRequired,
            GstPercentage  = model.IsGstRequired ? model.GstPercentage : null,
            IsDiscountable = model.IsDiscountable,
            BranchId       = branchId.Value,
            IsActive       = model.IsActive
        }, User.GetUserId());

        await auditLogService.LogAsync("MasterData", "Services.Edit", $"Updated service: {itemCode} - {model.ItemName.Trim()} ({model.ServiceType}) {EMR.Common.EmrCurrency.Symbol}{model.ItemCharges}{(model.IsDiscountable ? "" : ", not discountable")}");
        TempData["Success"] = "Service updated successfully.";
        return RedirectToAction(nameof(Index));
    }

    [HttpGet]
    public async Task<IActionResult> Details(int id)
    {
        var branchId = User.GetCurrentBranchId();
        if (branchId is null) return RedirectToAction("Login", "Account");

        var entity = await serviceService.GetByIdAsync(id, branchId.Value);
        if (entity is null) return NotFound();
        return View(entity);
    }
}
