using System;
using System.Data;
using System.Linq;
using System.Threading.Tasks;
using Dapper;
using EMR.Api.Data;
using EMR.Api.Models;
using Microsoft.Data.SqlClient;

namespace EMR.Api.Services
{
    public class LabOrderService(IDbConnectionFactory db) : ILabOrderService
    {
        public async Task<LabOrderResponse> CreateOrderAsync(LabOrderRequest request, int userId)
        {
            if (request.Items == null || !request.Items.Any())
            {
                throw new ArgumentException("A laboratory bill cannot be created without at least one test investigation.");
            }

            if (request.Items.Any(x => x.InvestigationId <= 0))
            {
                throw new ArgumentException("Invalid test investigation item: Every test in the bill must have a valid InvestigationId (> 0).");
            }

            using var connection = db.CreateConnection();
            
            decimal totalAmount = request.Items.Sum(x => x.Price);

            var itemsTable = new DataTable();
            itemsTable.Columns.Add("InvestigationId", typeof(int));
            itemsTable.Columns.Add("Type", typeof(string));
            itemsTable.Columns.Add("Price", typeof(decimal));
            itemsTable.Columns.Add("IsUrgent", typeof(bool));
            itemsTable.Columns.Add("B2BRate", typeof(decimal));

            foreach (var item in request.Items)
            {
                var isPkg = item.IsPackage || string.Equals(item.Type, "P", StringComparison.OrdinalIgnoreCase);
                var itemType = isPkg ? "P" : (string.IsNullOrWhiteSpace(item.Type) ? "I" : item.Type.Trim().ToUpperInvariant());
                itemsTable.Rows.Add(item.InvestigationId, itemType, item.Price, item.IsUrgent, item.B2BRate.HasValue ? (object)item.B2BRate.Value : DBNull.Value);
            }

            var p = new DynamicParameters();
            p.Add("@PatientId", request.PatientId);
            p.Add("@BranchId", request.BranchId);
            p.Add("@CreatedBy", userId);
            p.Add("@TotalAmount", totalAmount);
            p.Add("@Items", itemsTable.AsTableValuedParameter("dbo.udt_LabOrderItem"));
            p.Add("@CollectionType", string.IsNullOrWhiteSpace(request.CollectionType) ? "Lab" : request.CollectionType);
            p.Add("@PhlebotomistId", request.PhlebotomistId);
            p.Add("@BookingDate", request.BookingDate);
            p.Add("@IsB2B", request.IsB2B);
            p.Add("@B2BAgentID", request.B2BAgentId);
            p.Add("@AgentType", request.AgentType);
            p.Add("@B2BTotal", request.B2BTotal);
            p.Add("@ReferralDoctorId", request.ReferralDoctorId is > 0 ? request.ReferralDoctorId : null);
            // misc charges (SQLScripts/2240): only ids and quantities - the procedure prices them from the master
            var miscTable = new DataTable();
            miscTable.Columns.Add("MiscChargeId", typeof(int));
            miscTable.Columns.Add("Quantity", typeof(int));
            foreach (var m in request.MiscCharges ?? [])
                if (m.MiscChargeId > 0) miscTable.Rows.Add(m.MiscChargeId, m.Quantity);
            p.Add("@MiscCharges", miscTable.AsTableValuedParameter("dbo.udt_LabOrderMiscCharge"));
            p.Add("@LabOrderId", dbType: DbType.Int32, direction: ParameterDirection.Output);
            p.Add("@BillNo", dbType: DbType.String, size: 50, direction: ParameterDirection.Output);
            p.Add("@TokenNo", dbType: DbType.String, size: 50, direction: ParameterDirection.Output);

            // 2453: the LMP date is checked before the bill exists, so a wrong date never leaves a half-saved bill
            if (request.LmpDate.HasValue)
                await connection.ExecuteAsync("dbo.usp_LabOrder_SetLmp",
                    new { PatientId = request.PatientId, Gender = request.PatientGender, LmpDate = request.LmpDate.Value.Date, ValidateOnly = true },
                    commandType: CommandType.StoredProcedure);

            // 2687: Com Agent of a B2C bill - checked before the bill exists, stored after (usp_CreateLabOrder is unchanged)
            int? agentCommId = !request.IsB2B && request.AgentCommId is > 0 ? request.AgentCommId : null;
            if (agentCommId.HasValue)
                await connection.ExecuteAsync("dbo.usp_LabOrder_SetAgentComm",
                    new { BranchId = request.BranchId, AgentCommId = agentCommId, ValidateOnly = true },
                    commandType: CommandType.StoredProcedure);

            await connection.ExecuteAsync("dbo.usp_CreateLabOrder", p, commandType: CommandType.StoredProcedure);

            int labOrderId = p.Get<int>("@LabOrderId");
            string billNo = p.Get<string>("@BillNo");
            string? tokenNo = p.Get<string?>("@TokenNo");

            // 2384: "Is Booking Req" - the order is marked and gets its booking number (usp_CreateLabOrder is unchanged)
            string? bookingNo = null;
            if (request.IsBookingRequired)
            {
                var bp = new DynamicParameters();
                bp.Add("@LabOrderId", labOrderId);
                bp.Add("@IsBookingRequired", true);
                bp.Add("@BookingNo", dbType: DbType.String, size: 30, direction: ParameterDirection.Output);
                await connection.ExecuteAsync("dbo.usp_LabOrder_SetBooking", bp, commandType: CommandType.StoredProcedure);
                bookingNo = bp.Get<string?>("@BookingNo");
            }

            // 2453: LMP date of a female patient's bill (the procedure stores nothing for anyone else)
            if (request.LmpDate.HasValue)
                await connection.ExecuteAsync("dbo.usp_LabOrder_SetLmp",
                    new { LabOrderId = labOrderId, Gender = request.PatientGender, LmpDate = request.LmpDate.Value.Date, ValidateOnly = false, UserId = userId },
                    commandType: CommandType.StoredProcedure);

            if (agentCommId.HasValue)
                await connection.ExecuteAsync("dbo.usp_LabOrder_SetAgentComm",
                    new { LabOrderId = labOrderId, BranchId = request.BranchId, AgentCommId = agentCommId, ValidateOnly = false },
                    commandType: CommandType.StoredProcedure);

            if (request.DueDate.HasValue)
            {
                await connection.ExecuteAsync("UPDATE dbo.LabOrder SET DueDate = @DueDate WHERE LabOrderId = @LabOrderId", new { DueDate = request.DueDate.Value, LabOrderId = labOrderId });
            }

            return new LabOrderResponse
            {
                LabOrderId = labOrderId,
                BillNo = billNo,
                TokenNo = tokenNo,
                BookingNo = bookingNo
            };
        }

        private async Task<string> GetNextSequenceAsync(IDbConnection connection, IDbTransaction transaction, string prefix)
        {
            var p = new DynamicParameters();
            p.Add("@Prefix", prefix);
            p.Add("@NextSequence", dbType: DbType.Int32, direction: ParameterDirection.Output);

            await connection.ExecuteAsync("usp_GetNextSequence", p, transaction, commandType: CommandType.StoredProcedure);

            int seq = p.Get<int>("@NextSequence");
            return $"{prefix}{seq:D4}";
        }

        public async Task<IEnumerable<LabOrderConsentStatusDto>> GetConsentStatusAsync(string labOrderIds, int? branchId)
        {
            using var connection = db.CreateConnection();
            return await connection.QueryAsync<LabOrderConsentStatusDto>("dbo.usp_LabOrder_ConsentStatus",
                new { LabOrderIds = labOrderIds, BranchId = branchId }, commandType: CommandType.StoredProcedure);
        }

        public async Task<LabOrderFormFDto?> GetFormFAsync(int labOrderId, int? branchId)
        {
            using var connection = db.CreateConnection();
            return await connection.QueryFirstOrDefaultAsync<LabOrderFormFDto>("dbo.usp_LabOrder_FormF",
                new { LabOrderId = labOrderId, BranchId = branchId }, commandType: CommandType.StoredProcedure);
        }

        public async Task<IEnumerable<LabOrderRescheduleInfoDto>> GetRescheduleInfoAsync(string labOrderIds, int branchId)
        {
            using var connection = db.CreateConnection();
            return await connection.QueryAsync<LabOrderRescheduleInfoDto>("dbo.usp_Api_LabOrder_RescheduleInfo",
                new { LabOrderIds = labOrderIds, BranchId = branchId }, commandType: CommandType.StoredProcedure);
        }

        public async Task<LabOrderRescheduleResultDto?> RescheduleAsync(int labOrderId, LabOrderRescheduleRequest request)
        {
            using var connection = db.CreateConnection();
            return await connection.QueryFirstOrDefaultAsync<LabOrderRescheduleResultDto>("dbo.usp_Api_LabOrder_Reschedule",
                new
                {
                    LabOrderId = labOrderId, request.BranchId, request.UserId, NewBookingDate = request.NewBookingDate,
                    Reason = request.Reason, ExpectedBookingDate = request.ExpectedBookingDate
                },
                commandType: CommandType.StoredProcedure);
        }

        public async Task<IEnumerable<LabOrderRescheduleHistoryDto>> GetRescheduleHistoryAsync(int labOrderId, int branchId)
        {
            using var connection = db.CreateConnection();
            return await connection.QueryAsync<LabOrderRescheduleHistoryDto>("dbo.usp_Api_LabOrder_RescheduleHistory",
                new { LabOrderId = labOrderId, BranchId = branchId }, commandType: CommandType.StoredProcedure);
        }

        public async Task SetRescheduleNotifiedAsync(int rescheduleId, LabOrderRescheduleNotifiedRequest request)
        {
            using var connection = db.CreateConnection();
            await connection.ExecuteAsync("dbo.usp_Api_LabOrder_RescheduleNotified",
                new { RescheduleId = rescheduleId, request.BranchId, request.WhatsAppStatus, request.EmailStatus, request.Detail },
                commandType: CommandType.StoredProcedure);
        }

        public async Task SaveConsentAsync(int labOrderId, string consentFilePath, int? branchId, int? userId)
        {
            using var connection = db.CreateConnection();
            await connection.ExecuteAsync("dbo.usp_LabOrder_SaveConsent",
                new { LabOrderId = labOrderId, ConsentFilePath = consentFilePath, BranchId = branchId, UserId = userId },
                commandType: CommandType.StoredProcedure);
        }

        public async Task<IEnumerable<AvailableInvestigationDto>> GetAvailableInvestigationsAsync(int branchId, int? departmentId, int? categoryId, int? subCategoryId, string? gender = null, int? ageInYears = null, string? rateType = "B2C", int? agentId = null)
        {
            using var connection = db.CreateConnection();
            return await connection.QueryAsync<AvailableInvestigationDto>(
                "dbo.usp_GetAvailableInvestigations",
                new { BranchId = branchId, DepartmentId = departmentId, CategoryId = categoryId, SubCategoryId = subCategoryId, Gender = gender, AgeInYears = ageInYears, RateType = rateType ?? "B2C", AgentId = agentId },
                commandType: CommandType.StoredProcedure
            );
        }

        public async Task<PatientOpdContextDto> GetPatientOpdContextAsync(int companyId, int patientId)
        {
            using var connection = db.CreateConnection();
            using var grid = await connection.QueryMultipleAsync("dbo.usp_Api_LabBooking_PatientOpdContext",
                new { CompanyId = companyId, PatientId = patientId }, commandType: CommandType.StoredProcedure);
            return new PatientOpdContextDto
            {
                LastBill = await grid.ReadFirstOrDefaultAsync<PatientLastOpdBillDto>(),
                Tests = (await grid.ReadAsync<EmrAdvisedTestDto>()).ToList()
            };
        }

        public async Task<IEnumerable<DepartmentDto>> GetDepartmentsAsync()
        {
            using var connection = db.CreateConnection();
            return await connection.QueryAsync<DepartmentDto>("dbo.usp_GetLabDepartments", commandType: CommandType.StoredProcedure);
        }

        public async Task<IEnumerable<CategoryDto>> GetCategoriesAsync(int? departmentId = null)
        {
            using var connection = db.CreateConnection();
            return await connection.QueryAsync<CategoryDto>("dbo.usp_GetLabCategories", new { DepartmentId = departmentId }, commandType: CommandType.StoredProcedure);
        }

        public async Task<IEnumerable<SubCategoryDto>> GetSubCategoriesAsync(int? categoryId = null)
        {
            using var connection = db.CreateConnection();
            return await connection.QueryAsync<SubCategoryDto>("dbo.usp_GetLabSubCategories", new { CategoryId = categoryId }, commandType: CommandType.StoredProcedure);
        }

        public async Task<LabOrderPagedResult> GetPagedOrdersAsync(int branchId, DateTime? fromDate, DateTime? toDate, string? search, int pageNumber, int pageSize, bool? isB2B = null, string? dateType = null, string? paymentFilter = null, string? agentType = null, int? agentId = null, int? createdBy = null, bool bookingOnly = false, string? source = null)
        {
            using var connection = db.CreateConnection();
            using var multi = await connection.QueryMultipleAsync(
                "dbo.usp_LabOrder_GetPagedList",
                new
                {
                    BranchId = branchId,
                    FromDate = fromDate,
                    ToDate = toDate,
                    Search = search,
                    PageNumber = pageNumber,
                    PageSize = pageSize,
                    IsB2B = isB2B,
                    DateType = dateType is "B" or "C" ? dateType : null,  // script 2220; anything else = order date
                    PaymentFilter = paymentFilter is "DUE" or "PARTIAL" or "PAID" or "PCAN" or "FCAN" ? paymentFilter : null,  // script 2233
                    AgentType = agentType is "F" or "C" ? agentType : null,                                                 // script 2234
                    AgentId = agentId is > 0 ? agentId : null,
                    CreatedBy = createdBy is > 0 ? createdBy : null,                                                       // script 2258
                    BookingOnly = bookingOnly,                                                                             // script 2609
                    Source = source?.ToUpperInvariant() is "ALL" or "IPD" or "B2C" ? source.ToUpperInvariant() : null      // script 2654
                },
                commandType: CommandType.StoredProcedure
            );

            var stats = await multi.ReadFirstOrDefaultAsync<LabOrderStatsDto>() ?? new LabOrderStatsDto();
            var items = (await multi.ReadAsync<LabOrderListItemDto>()).ToList();
            int totalCount = items.FirstOrDefault()?.TotalCount ?? 0;

            return new LabOrderPagedResult
            {
                Stats = stats,
                Items = items,
                TotalCount = totalCount,
                Page = pageNumber,
                PageSize = pageSize
            };
        }

        public async Task<LabOrderDetailDto?> GetOrderDetailAsync(int labOrderId)
        {
            using var connection = db.CreateConnection();
            using var multi = await connection.QueryMultipleAsync(
                "dbo.usp_LabOrder_GetDetail",
                new { LabOrderId = labOrderId },
                commandType: CommandType.StoredProcedure
            );

            var detail = await multi.ReadFirstOrDefaultAsync<LabOrderDetailDto>();
            if (detail == null) return null;

            detail.Items = (await multi.ReadAsync<LabOrderItemDetailDto>()).ToList();
            detail.Payments = (await multi.ReadAsync<LabOrderPaymentDetailDto>()).ToList();

            return detail;
        }

        public async Task<int> CreateSampleCollectionAsync(int labOrderId, int branchId, int companyId, int userId)
        {
            using var connection = db.CreateConnection();
            return await connection.QuerySingleOrDefaultAsync<int>(
                "dbo.usp_CreateSampleCollectionFromLabOrder",
                new
                {
                    LabOrderId = labOrderId,
                    BranchId = branchId,
                    CompanyId = companyId,
                    CreatedBy = userId
                },
                commandType: CommandType.StoredProcedure
            );
        }
    
        // ── LAB B2B government scheme (SQLScripts/2535) ─────────────────────────────
        public async Task<LabB2BSchemeDto> GetB2BSchemeAsync(int branchId, string agentType, int agentId)
        {
            using var connection = db.CreateConnection();
            return await connection.QueryFirstOrDefaultAsync<LabB2BSchemeDto>("dbo.usp_Api_LabB2B_SchemeCard",
                new { BranchId = branchId, AgentType = agentType, AgentId = agentId }, commandType: CommandType.StoredProcedure)
                ?? new LabB2BSchemeDto();
        }

        public async Task<string?> SetOrderSchemeAsync(int labOrderId, string? beneficiaryId)
        {
            using var connection = db.CreateConnection();
            return await connection.QueryFirstOrDefaultAsync<string?>("dbo.usp_Api_LabOrder_SetScheme",
                new { LabOrderId = labOrderId, BeneficiaryId = string.IsNullOrWhiteSpace(beneficiaryId) ? null : beneficiaryId.Trim() },
                commandType: CommandType.StoredProcedure);
        }

        public async Task<int> SetDiscDeductedFromDoctorAsync(int labOrderId, bool? value)
        {
            using var connection = db.CreateConnection();
            return await connection.QueryFirstOrDefaultAsync<int>("dbo.usp_Api_LabOrder_SetDiscDeductedFromDoctor",
                new { LabOrderId = labOrderId, Value = value }, commandType: CommandType.StoredProcedure);
        }
    }
}
