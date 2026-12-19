using System.Data;
using Dapper;
using EMR.Api.Data;
using EMR.Api.Models;

namespace EMR.Api.Services;

/// <summary>
/// Doctor IP commission (referral doctor) and Agent IP commission (LabOrder.AgentCommID, SQLScripts/2689). The agent
/// procedures return the doctor column names (Doctor_ID = franchise), so both share these models.
/// </summary>
public class DoctorIpCommissionService(IDbConnectionFactory db) : IDoctorIpCommissionService
{
    private static string Sp(bool agent, string name) => (agent ? "usp_AgentIpCommission_" : "usp_DoctorIpCommission_") + name;

    public async Task<IEnumerable<DoctorIpCommissionPendingItem>> GetPendingAsync(int branchId, int? doctorId, DateTime? fromDate, DateTime? toDate, int? companyId, bool agent = false)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<DoctorIpCommissionPendingItem>(Sp(agent, "GetPending"),
            new { BranchId = branchId, DoctorId = doctorId, FromDate = fromDate, ToDate = toDate, CompanyId = companyId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<DoctorIpCommissionCalculateResult>> CalculateAsync(DoctorIpCommissionCalculateRequest req)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<DoctorIpCommissionCalculateResult>(Sp(req.Agent, "Calculate"),
            new { req.BranchId, req.DoctorId, req.FromDate, req.ToDate, req.CompanyId, req.UserId, req.Source },
            commandType: CommandType.StoredProcedure, commandTimeout: 120);
    }

    public async Task<IEnumerable<DoctorIpCommissionPendingTest>> GetPendingTestsAsync(int branchId, int doctorId, DateTime fromDate, DateTime toDate, int? companyId, bool agent = false)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<DoctorIpCommissionPendingTest>(Sp(agent, "GetPendingTests"),
            new { BranchId = branchId, DoctorId = doctorId, FromDate = fromDate.Date, ToDate = toDate.Date, CompanyId = companyId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<DoctorIpCommissionOmitResult> SetOmittedAsync(DoctorIpCommissionOmitRequest req)
    {
        using var con = db.CreateConnection();
        return await con.QueryFirstAsync<DoctorIpCommissionOmitResult>(Sp(req.Agent, "SetOmitted"),
            new
            {
                req.BranchId, req.DoctorId, FromDate = req.FromDate.Date, ToDate = req.ToDate.Date, req.CompanyId, req.UserId,
                OmitIds = string.Join(",", req.OmitIds), IncludeIds = string.Join(",", req.IncludeIds), req.Reason
            },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<DoctorIpCommissionSetPaidResult> SetPaidAsync(DoctorIpCommissionSetPaidRequest req)
    {
        using var con = db.CreateConnection();
        return await con.QueryFirstAsync<DoctorIpCommissionSetPaidResult>(Sp(req.Agent, "SetPaid"),
            new
            {
                CommissionHdrId = req.Commission_Hdr_ID, LabOrderIdsJson = System.Text.Json.JsonSerializer.Serialize(req.LabOrderIds),
                req.IsPaid, PaidDate = req.PaidDate?.Date, req.Reference, req.Remarks, req.UserId
            },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<DoctorIpCommissionListItem>> GetListAsync(int? branchId, int? doctorId, DateTime? fromDate, DateTime? toDate, int? companyId, bool agent = false)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<DoctorIpCommissionListItem>(Sp(agent, "GetList"),
            new { BranchId = branchId, DoctorId = doctorId, FromDate = fromDate, ToDate = toDate, CompanyId = companyId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task<DoctorIpCommissionDetail?> GetDetailAsync(long commissionHdrId, bool agent = false)
    {
        using var con = db.CreateConnection();
        using var multi = await con.QueryMultipleAsync(Sp(agent, "GetDetail"),
            new { CommissionHdrId = commissionHdrId }, commandType: CommandType.StoredProcedure);
        var header = await multi.ReadFirstOrDefaultAsync<DoctorIpCommissionHeader>();
        if (header == null) return null;
        var details = (await multi.ReadAsync<DoctorIpCommissionDetailItem>()).ToList();
        return new DoctorIpCommissionDetail { Header = header, Details = details };
    }

    public async Task<IEnumerable<DoctorIpCommissionDueSchedule>> GetDueSchedulesAsync(DateTime today, int? branchId = null, bool agent = false)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<DoctorIpCommissionDueSchedule>(Sp(agent, "GetDueSchedules"),
            new { Today = today.Date, BranchId = branchId }, commandType: CommandType.StoredProcedure);
    }

    public async Task<IEnumerable<DoctorIpCommissionDueBranch>> GetDueBranchesAsync(DateTime now, bool agent = false)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<DoctorIpCommissionDueBranch>(Sp(agent, "GetDueBranches"),
            new { Now = now }, commandType: CommandType.StoredProcedure);
    }

    public async Task<long?> StartRunAsync(int branchId, DateTime runDate, bool agent = false)
    {
        using var con = db.CreateConnection();
        return await con.QueryFirstOrDefaultAsync<long?>(Sp(agent, "StartRun"),
            new { BranchId = branchId, RunDate = runDate.Date }, commandType: CommandType.StoredProcedure);
    }

    public async Task FinishRunAsync(long runId, int schedulesDue, int itemsComputed, decimal totalCommission, int failedCount, string? message, bool agent = false)
    {
        using var con = db.CreateConnection();
        await con.ExecuteAsync(Sp(agent, "FinishRun"),
            new { RunId = runId, SchedulesDue = schedulesDue, ItemsComputed = itemsComputed, TotalCommission = totalCommission, FailedCount = failedCount, Message = message },
            commandType: CommandType.StoredProcedure);
    }
}
