using System;
using System.Collections.Generic;
using System.Linq;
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
using EMR.Web.Data;
using Dapper;

namespace EMR.Web.Controllers
{
    [Authorize]
    public class SampleCollectionController(
        ISampleCollectionApiClient sampleCollectionApiClient,
        ILabFranchiseBarcodeApiClient barcodeApiClient,
        IAuditLogService auditLogService,
        IDbConnectionFactory db) : Controller
    {
        /// <summary>A franchise login works only on the orders it created or that are for its own franchise
        /// (SQLScripts/2266); every other login: all orders of the branch (null).</summary>
        private int? OwnOrdersOnly => User.IsFranchiseUser() ? User.GetUserId() : null;

        private const string NotYoursMessage = "This order is not available to you.";

        /// <summary>False when a franchise login names an order (or a sample of one) that is not its own.</summary>
        private async Task<bool> MayUseAsync(int? labOrderId, long? sampleCollectionId = null)
        {
            if (OwnOrdersOnly is not int userId) return true;
            using var con = db.CreateConnection();
            return await con.ExecuteScalarAsync<int>(@"
                SELECT COUNT(1) FROM dbo.LabOrder lo
                WHERE (lo.LabOrderId = @labOrderId
                       OR lo.LabOrderId = (SELECT sc.Laborderid FROM dbo.SampleCollection sc WHERE sc.samplecollectionID = @sampleCollectionId))
                  AND (lo.CreatedBy = @userId OR (lo.AgentType = 'F' AND lo.B2BAgentID = @franchiseId))",
                new { labOrderId, sampleCollectionId, userId, franchiseId = User.GetFranchiseId() }) > 0;
        }

        /// <summary>
        /// Franchise (Preprinted Barcode) rows must have their own barcode validated and written
        /// (see ValidateFranchiseBarcodeJson) before they can be collected - the collection SPs
        /// themselves are untouched and would otherwise silently fall back to a system barcode.
        /// Returns an error message, or null if the collection is allowed to proceed.
        /// </summary>
        private static string? BlockedByMissingPreprintedBarcode(SampleCollectionOrderDetailDto? detail, long samplecollectionId)
        {
            var item = detail?.Items.FirstOrDefault(x => x.SamplecollectionID == samplecollectionId);
            if (item != null && item.RequiresManualBarcode && string.IsNullOrWhiteSpace(item.BarcodeNo))
                return $"Enter and validate the pre-printed barcode for '{item.TestName}' before collecting this sample.";
            return null;
        }

        private static string? BlockedByMissingPreprintedBarcodeForGroup(SampleCollectionOrderDetailDto? detail, int? profileId, string? profileName)
        {
            var missing = detail?.Items.FirstOrDefault(x =>
                x.RequiresManualBarcode && string.IsNullOrWhiteSpace(x.BarcodeNo)
                && ((profileId.HasValue && x.ProfileId == profileId) || (!profileId.HasValue && !string.IsNullOrEmpty(profileName) && x.ProfileName == profileName)));
            if (missing != null)
                return $"Enter and validate the pre-printed barcode for '{missing.TestName}' before collecting this group.";
            return null;
        }

        [HttpPost]
        public async Task<IActionResult> ValidateFranchiseBarcodeJson([FromBody] ValidateConsumeBarcodeRequestModel request)
        {
            if (request == null || string.IsNullOrWhiteSpace(request.BarcodeNo) || request.Franchise_ID <= 0
                || request.LabOrderId <= 0 || request.SamplecollectionID <= 0)
                return Json(new { success = false, message = "Invalid request parameters." });
            if (!await MayUseAsync(request.LabOrderId, request.SamplecollectionID))
                return Json(new { success = false, message = NotYoursMessage });

            request.UserId = User.GetUserId();
            var result = await barcodeApiClient.ValidateAndConsumeAsync(request);

            if (result.Success)
            {
                await auditLogService.LogAsync(
                    "LAB",
                    "LAB.FranchiseBarcodeAssignedToSample",
                    $"Pre-printed barcode {result.BarcodeNo} assigned to sample #{request.SamplecollectionID} of Order #{request.LabOrderId}.",
                    User.GetUserId());
            }

            return Json(new { success = result.Success, message = result.Message, barcodeNo = result.BarcodeNo });
        }
        [HttpGet]
        public async Task<IActionResult> Index(
            DateTime? fromDate,
            DateTime? toDate,
            string? dateFilterType = "BookingDate",
            string? statusFilter = "All",
            string? search = null,
            string? collectionType = null)   // 2390: Lab / Home Collection; empty = all
        {
            int branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;

            var today = DateTime.Today;
            var effectiveFrom = fromDate ?? today;
            var effectiveTo = toDate.HasValue
                ? (toDate.Value.TimeOfDay == TimeSpan.Zero ? toDate.Value.Date.AddDays(1).AddSeconds(-1) : toDate.Value)
                : today.AddDays(1).AddSeconds(-1);

            var headerResult = await sampleCollectionApiClient.GetHeaderListAsync(
                branchId, effectiveFrom, effectiveTo, dateFilterType, statusFilter, search, OwnOrdersOnly, collectionType);

            var statuses = await sampleCollectionApiClient.GetStatusesAsync();

            var viewModel = new SampleCollectionDashboardViewModel
            {
                BranchId = branchId,
                FromDate = effectiveFrom,
                ToDate = effectiveTo,
                DateFilterType = dateFilterType ?? "BookingDate",
                StatusFilter = statusFilter ?? "All",
                Search = search,
                CollectionType = collectionType,
                Stats = headerResult.Stats,
                Headers = headerResult.Headers,
                Statuses = statuses
            };

            return View(viewModel);
        }

        [HttpGet]
        public async Task<IActionResult> GetHeadersJson(
            DateTime? fromDate,
            DateTime? toDate,
            string? dateFilterType = "BookingDate",
            string? statusFilter = "All",
            string? search = null,
            string? collectionType = null)   // 2390: Lab / Home Collection; empty = all
        {
            int branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;

            var today = DateTime.Today;
            var effectiveFrom = fromDate ?? today;
            var effectiveTo = toDate.HasValue
                ? (toDate.Value.TimeOfDay == TimeSpan.Zero ? toDate.Value.Date.AddDays(1).AddSeconds(-1) : toDate.Value)
                : today.AddDays(1).AddSeconds(-1);

            var headerResult = await sampleCollectionApiClient.GetHeaderListAsync(
                branchId, effectiveFrom, effectiveTo, dateFilterType, statusFilter, search, OwnOrdersOnly, collectionType);

            return Json(new
            {
                success = true,
                stats = headerResult.Stats,
                headers = headerResult.Headers
            });
        }

        /// <summary>The tests each phlebotomist has collected on a home visit and not handed over to the lab yet, whatever the
        /// date filter (SQLScripts/2731). Empty when Hospital Settings > LAB > Show Samples with Phlebotomist is No or the
        /// branch does not use the Phlebotomist App.</summary>
        [HttpGet]
        public async Task<IActionResult> WithPhlebotomistsJson()
        {
            int branchId = User.GetCurrentBranchId() ?? HttpContext.Session.GetInt32("SelectedBranchId") ?? 1;
            using var con = db.CreateConnection();
            using var multi = await con.QueryMultipleAsync("dbo.usp_SampleCollection_WithPhlebotomists",
                new { BranchId = branchId, CreatedBy = OwnOrdersOnly }, commandType: System.Data.CommandType.StoredProcedure);
            var isOn = await multi.ReadFirstAsync<bool>();
            return Json(new { success = true, isOn, tests = await multi.ReadAsync() });
        }

        [HttpGet]
        public async Task<IActionResult> GetDetailJson(int labOrderId)
        {
            if (labOrderId <= 0)
                return Json(new { success = false, message = "Invalid LabOrderId." });
            if (!await MayUseAsync(labOrderId))
                return Json(new { success = false, message = NotYoursMessage });

            var detail = await sampleCollectionApiClient.GetDetailAsync(labOrderId);
            if (detail == null)
                return Json(new { success = false, message = "Sample collection order detail not found." });

            var statuses = await sampleCollectionApiClient.GetStatusesAsync();

            return Json(new
            {
                success = true,
                detail = detail,
                statuses = statuses
            });
        }

        [HttpPost]
        public async Task<IActionResult> UpdateStatusJson([FromBody] UpdateSampleCollectionStatusRequestDto request)
        {
            if (request == null || request.SampleCollectionId <= 0 || request.CollectionstatusID <= 0)
                return Json(new { success = false, message = "Invalid request parameters." });
            if (!await MayUseAsync(request.LabOrderId, request.SampleCollectionId))
                return Json(new { success = false, message = NotYoursMessage });

            if (request.CollectionstatusID == 2 && request.LabOrderId.HasValue && request.LabOrderId.Value > 0)
            {
                var detail = await sampleCollectionApiClient.GetDetailAsync(request.LabOrderId.Value);
                if (detail != null)
                {
                    // 2390: Home Collection - only after the phlebotomist has handed the samples over
                    // 2732: a tube already handed over (Collected here) is the lab's, even while a further visit is open
                    if (!string.IsNullOrWhiteSpace(detail.CollectionHoldReason)
                        && detail.Items.FirstOrDefault(x => x.SamplecollectionID == request.SampleCollectionId)?.CollectionstatusID != 2)
                        return Json(new { success = false, message = detail.CollectionHoldReason });
                    var tooEarly = CollectionBeforeBooking(detail, request.SampleCollectionDate, request.SampleCollectionTime);
                    if (tooEarly != null)
                        return Json(new { success = false, message = tooEarly });

                    var missingBarcode = BlockedByMissingPreprintedBarcode(detail, request.SampleCollectionId);
                    if (missingBarcode != null)
                        return Json(new { success = false, message = missingBarcode });
                }
            }

            bool isSuccess = await sampleCollectionApiClient.UpdateStatusAsync(request);

            if (isSuccess && request.LabOrderId.HasValue && request.LabOrderId.Value > 0)
            {
                try
                {
                    var detail = await sampleCollectionApiClient.GetDetailAsync(request.LabOrderId.Value);
                    if (detail != null)
                    {
                        var item = detail.Items.FirstOrDefault(x => x.SamplecollectionID == request.SampleCollectionId);
                        string testName = item?.TestName ?? $"Sample #{request.SampleCollectionId}";
                        string actionName = request.CollectionstatusID == 2 ? "LAB.SampleCollected" : (request.CollectionstatusID == 3 ? "LAB.SampleRejected" : "LAB.SampleStatusUpdated");
                        string descAction = request.CollectionstatusID == 2 ? "Sample collected" : (request.CollectionstatusID == 3 ? "Sample rejected" : "Sample status changed");
                        string barcodeText = !string.IsNullOrEmpty(item?.BarcodeNo) ? $", Barcode: {item.BarcodeNo}" : "";

                        await auditLogService.LogActivityAsync(
                            eventType: "Sample Collection",
                            actionName: actionName,
                            description: $"{descAction} for test '{testName}' (Patient: {detail.PatientName}, {detail.PatientCode}). Order: {detail.BillNo}, Token: {detail.TokenNo}{barcodeText}.",
                            userId: User.GetUserId(),
                            branchId: User.GetCurrentBranchId(),
                            moduleCode: "LAB",
                            referenceNo: detail.BillNo,
                            referenceId: detail.LabOrderId,
                            patientCode: detail.PatientCode,
                            metadata: new {
                                detail.LabOrderId,
                                detail.BillNo,
                                detail.TokenNo,
                                request.SampleCollectionId,
                                request.CollectionstatusID,
                                item?.BarcodeNo,
                                item?.SampleTypeName,
                                item?.ContainerType
                            });
                    }
                }
                catch
                {
                    // Non-blocking logging
                }
            }

            return Json(new
            {
                success = isSuccess,
                message = isSuccess ? "Status updated successfully." : "Failed to update status."
            });
        }

        [HttpPost]
        public async Task<IActionResult> UpdateProfileStatusJson([FromBody] UpdateProfileSampleCollectionStatusRequestDto request)
        {
            if (request == null || request.LabOrderId <= 0 || request.CollectionstatusID <= 0 || (request.ProfileId == null && string.IsNullOrEmpty(request.ProfileName)))
                return Json(new { success = false, message = "Invalid profile request parameters." });
            if (!await MayUseAsync(request.LabOrderId))
                return Json(new { success = false, message = NotYoursMessage });

            SampleCollectionOrderDetailDto? detail = null;
            if (request.CollectionstatusID == 2)
            {
                detail = await sampleCollectionApiClient.GetDetailAsync(request.LabOrderId);
                if (detail != null)
                {
                    // 2390: Home Collection - only after the phlebotomist has handed the samples over
                    // 2732: a profile whose tubes are all handed over (Collected here) is the lab's, even while a further visit is open
                    if (!string.IsNullOrWhiteSpace(detail.CollectionHoldReason)
                        && !detail.Items.Where(x => request.ProfileId.HasValue ? x.ProfileId == request.ProfileId : x.ProfileName == request.ProfileName)
                                        .All(x => x.CollectionstatusID == 2))
                        return Json(new { success = false, message = detail.CollectionHoldReason });
                    var tooEarly = CollectionBeforeBooking(detail, request.SampleCollectionDate, request.SampleCollectionTime);
                    if (tooEarly != null)
                        return Json(new { success = false, message = tooEarly });

                    var missingBarcode = BlockedByMissingPreprintedBarcodeForGroup(detail, request.ProfileId, request.ProfileName);
                    if (missingBarcode != null)
                        return Json(new { success = false, message = missingBarcode });
                }
            }

            int count = await sampleCollectionApiClient.UpdateProfileStatusAsync(request);

            if (count > 0)
            {
                try
                {
                    detail ??= await sampleCollectionApiClient.GetDetailAsync(request.LabOrderId);
                    if (detail != null)
                    {
                        string profName = request.ProfileName ?? $"Profile #{request.ProfileId}";
                        string actionName = request.CollectionstatusID == 2 ? "LAB.ProfileSamplesCollected" : "LAB.ProfileStatusUpdated";
                        await auditLogService.LogActivityAsync(
                            eventType: "Sample Collection",
                            actionName: actionName,
                            description: $"{count} sample(s) collected for {profName} for patient {detail.PatientName} ({detail.PatientCode}). Order: {detail.BillNo}, Token: {detail.TokenNo}.",
                            userId: User.GetUserId(),
                            branchId: User.GetCurrentBranchId(),
                            moduleCode: "LAB",
                            referenceNo: detail.BillNo,
                            referenceId: detail.LabOrderId,
                            patientCode: detail.PatientCode,
                            metadata: new {
                                detail.LabOrderId,
                                detail.BillNo,
                                detail.TokenNo,
                                request.ProfileId,
                                request.ProfileName,
                                request.CollectionstatusID,
                                UpdatedCount = count
                            });
                    }
                }
                catch
                {
                    // Non-blocking logging
                }
            }

            return Json(new
            {
                success = count > 0,
                count = count,
                message = count > 0 ? $"Updated {count} sample(s) for this profile." : "No samples were updated."
            });
        }

        [HttpPost]
        public async Task<IActionResult> CollectAllJson([FromBody] CollectAllSamplesRequestDto request)
        {
            if (request == null || request.LabOrderId <= 0)
                return Json(new { success = false, message = "Invalid LabOrderId." });
            if (!await MayUseAsync(request.LabOrderId))
                return Json(new { success = false, message = NotYoursMessage });

            var detail = await sampleCollectionApiClient.GetDetailAsync(request.LabOrderId);
            if (detail != null)
            {
                var pendingItems = detail.Items.Where(x => x.CollectionstatusID != 2).ToList();
                if (!pendingItems.Any())
                {
                    return Json(new { success = false, message = "All samples for this order are already collected." });
                }

                // 2390: Home Collection - only after the phlebotomist has handed the samples over
                if (!string.IsNullOrWhiteSpace(detail.CollectionHoldReason))
                    return Json(new { success = false, message = detail.CollectionHoldReason });

                var tooEarly = CollectionBeforeBooking(detail, null, null);
                if (tooEarly != null)
                    return Json(new { success = false, message = tooEarly });

                var missingBarcode = pendingItems.FirstOrDefault(x => x.RequiresManualBarcode && string.IsNullOrWhiteSpace(x.BarcodeNo));
                if (missingBarcode != null)
                    return Json(new { success = false, message = $"Enter and validate the pre-printed barcode for '{missingBarcode.TestName}' before collecting all samples." });
            }

            int count = await sampleCollectionApiClient.CollectAllAsync(request.LabOrderId);

            if (count > 0 && detail != null)
            {
                try
                {
                    await auditLogService.LogActivityAsync(
                        eventType: "Sample Collection",
                        actionName: "LAB.AllSamplesCollected",
                        description: $"All pending samples ({count}) collected for patient {detail.PatientName} ({detail.PatientCode}). Order: {detail.BillNo}, Token: {detail.TokenNo}.",
                        userId: User.GetUserId(),
                        branchId: User.GetCurrentBranchId(),
                        moduleCode: "LAB",
                        referenceNo: detail.BillNo,
                        referenceId: detail.LabOrderId,
                        patientCode: detail.PatientCode,
                        metadata: new {
                            detail.LabOrderId,
                            detail.BillNo,
                            detail.TokenNo,
                            CollectedCount = count
                        });
                }
                catch
                {
                    // Non-blocking logging
                }
            }

            return Json(new
            {
                success = count > 0,
                count = count,
                message = count > 0 ? $"{count} sample(s) marked as Collected." : "Failed to collect samples."
            });
        }

        [HttpGet]
        public async Task<IActionResult> PrintBarcode(int labOrderId, string? barcodeNo = null, int? sampleTypeId = null)
        {
            if (labOrderId <= 0)
                return BadRequest("Invalid LabOrderId.");
            if (!await MayUseAsync(labOrderId))
                return Forbid();

            var detail = await sampleCollectionApiClient.GetDetailAsync(labOrderId);
            if (detail == null)
                return NotFound("Lab order details not found.");

            var labels = new List<BarcodeLabelPrintViewModel>();

            // Only print labels for collected samples that have generated BarcodeNo
            var itemsQuery = detail.Items.Where(x => !string.IsNullOrEmpty(x.BarcodeNo));
            if (!string.IsNullOrEmpty(barcodeNo))
                itemsQuery = itemsQuery.Where(x => x.BarcodeNo == barcodeNo);
            if (sampleTypeId.HasValue && sampleTypeId > 0)
                itemsQuery = itemsQuery.Where(x => x.SampleTypeId == sampleTypeId.Value);

            var groups = itemsQuery.GroupBy(x => x.BarcodeNo!);

            foreach (var g in groups)
            {
                var first = g.First();
                labels.Add(new BarcodeLabelPrintViewModel
                {
                    LabOrderId = detail.LabOrderId,
                    BillNo = detail.BillNo,
                    TokenNo = detail.TokenNo,
                    PatientCode = detail.PatientCode,
                    PatientName = detail.PatientName,
                    Age = detail.Age,
                    Gender = detail.Gender,
                    BarcodeNo = g.Key,
                    SampleTypeName = first.SampleTypeName,
                    ContainerType = first.ContainerType,
                    CollectionDateTime = first.FormattedCollectionDateTime ?? DateTime.Now.ToString("dd-MMM-yyyy HH:mm"),
                    ProfileOrPackageName = first.ProfileName ?? first.PackageName ?? first.ProfileOrPackageName,
                    TestNames = g.Select(x => x.TestName).Distinct().ToList()
                });
            }

            return View("PrintBarcodeLabel", labels);
        }

    /// <summary>
    /// Collection date &amp; time (to the minute): not earlier than the bill - when it was made, or its booking time
    /// when that is earlier (a back-dated bill) - and not in the future. A booking slot later than now (a home
    /// collection booked for this evening) does not hold the collection back. A missing date/time means "now".
    /// Returns the error message, or null when the collection time is acceptable. The stored procedures enforce the
    /// same rule (SQLScripts/2203); this gives the user the message before the round trip.
    /// </summary>
    private static string? CollectionBeforeBooking(SampleCollectionOrderDetailDto detail, DateTime? collectionDate, TimeSpan? collectionTime)
    {
        var earliest = detail.EarliestCollectionOn ?? detail.BookingDateTime ?? detail.OrderDate;
        var now = DateTime.Now;
        var collectAt = (collectionDate ?? now).Date + (collectionTime ?? now.TimeOfDay);

        static DateTime ToMinute(DateTime d) => new(d.Year, d.Month, d.Day, d.Hour, d.Minute, 0);

        if (ToMinute(collectAt) < ToMinute(earliest))
            return $"Sample collection date and time ({collectAt:dd-MMM-yyyy HH:mm}) cannot be earlier than the bill date and time ({earliest:dd-MMM-yyyy HH:mm}).";
        if (collectAt > now.AddMinutes(5))
            return $"Sample collection date and time ({collectAt:dd-MMM-yyyy HH:mm}) cannot be in the future.";
        return null;
    }
    }
}
