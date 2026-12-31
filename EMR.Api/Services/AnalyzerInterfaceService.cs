using System.Data;
using System.Text.Json;
using Dapper;
using EMR.Api.Data;
using EMR.Api.Models;

namespace EMR.Api.Services;

public class AnalyzerInterfaceService(IDbConnectionFactory db) : IAnalyzerInterfaceService
{
    private const CommandType Sp = CommandType.StoredProcedure;

    // ── Connection master ────────────────────────────────────────────────────────────────────────

    public async Task<IEnumerable<AnalyzerConnectionDto>> GetConnectionsAsync(int companyId, int? branchId, bool? status, string? search)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<AnalyzerConnectionDto>("dbo.usp_Api_LabAnalyzerConnection_GetList",
            new { CompanyId = companyId, BranchId = branchId, Status = status, Search = Blank(search) }, commandType: Sp);
    }

    public async Task<AnalyzerConnectionDto?> GetConnectionAsync(int id)
    {
        using var con = db.CreateConnection();
        return await con.QueryFirstOrDefaultAsync<AnalyzerConnectionDto>("dbo.usp_Api_LabAnalyzerConnection_GetById",
            new { Connection_Id = id }, commandType: Sp);
    }

    public async Task<IEnumerable<AnalyzerOptionDto>> GetAnalyzerOptionsAsync(int companyId)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<AnalyzerOptionDto>("dbo.usp_Api_LabAnalyzerConnection_GetAnalyzerOptions",
            new { CompanyId = companyId }, commandType: Sp);
    }

    public async Task<int> SaveConnectionAsync(AnalyzerConnectionSaveRequest r)
    {
        using var con = db.CreateConnection();
        return await con.ExecuteScalarAsync<int>("dbo.usp_Api_LabAnalyzerConnection_Upsert", new
        {
            r.Connection_Id, r.CompanyId, r.BranchId, r.Connection_Name, r.Analyzer_ID, r.Transport, r.Host, r.Port, r.Serial_Port,
            r.Baud_Rate, r.Data_Bits, r.Parity, r.Stop_Bits, r.Direction, r.Driver_Profile, r.Profile_Overrides_Json, r.Log_Mode,
            r.Status, r.UserId
        }, commandType: Sp);
    }

    public async Task<bool?> ToggleConnectionStatusAsync(int id, int? userId)
    {
        using var con = db.CreateConnection();
        return await con.ExecuteScalarAsync<bool?>("dbo.usp_Api_LabAnalyzerConnection_ToggleStatus",
            new { Connection_Id = id, UserId = userId }, commandType: Sp);
    }

    public async Task<bool> DeleteConnectionAsync(int id, int? userId)
    {
        using var con = db.CreateConnection();
        return await con.ExecuteScalarAsync<int>("dbo.usp_Api_LabAnalyzerConnection_Delete",
            new { Connection_Id = id, UserId = userId }, commandType: Sp) > 0;
    }

    public async Task<AnalyzerConnectionCopyResult> CopyConnectionToBranchAsync(int sourceId, AnalyzerConnectionCopyRequest r)
    {
        using var con = db.CreateConnection();
        return await con.QueryFirstAsync<AnalyzerConnectionCopyResult>("dbo.usp_Api_LabAnalyzerConnection_CopyToBranch",
            new { SourceConnectionId = sourceId, TargetBranchId = r.TargetBranchId, NewName = Blank(r.NewName), CopyMappings = r.CopyMappings, r.UserId },
            commandType: Sp);
    }

    // ── Test mapping master ──────────────────────────────────────────────────────────────────────

    public async Task<IEnumerable<AnalyzerMappingDto>> GetMappingsAsync(int connectionId, string? search, bool? status)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<AnalyzerMappingDto>("dbo.usp_Api_LabAnalyzerMapping_GetList",
            new { ConnectionId = connectionId, Search = Blank(search), Status = status }, commandType: Sp);
    }

    public async Task<AnalyzerMappingDto?> GetMappingAsync(int id)
    {
        using var con = db.CreateConnection();
        return await con.QueryFirstOrDefaultAsync<AnalyzerMappingDto>("dbo.usp_Api_LabAnalyzerMapping_GetById",
            new { Mapping_Id = id }, commandType: Sp);
    }

    public async Task<IEnumerable<AnalyzerInvestigationOptionDto>> SearchInvestigationsAsync(int connectionId, string? search)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<AnalyzerInvestigationOptionDto>("dbo.usp_Api_LabAnalyzerMapping_SearchInvestigations",
            new { ConnectionId = connectionId, Search = Blank(search) }, commandType: Sp);
    }

    public async Task<int> SaveMappingAsync(AnalyzerMappingSaveRequest r)
    {
        using var con = db.CreateConnection();
        return await con.ExecuteScalarAsync<int>("dbo.usp_Api_LabAnalyzerMapping_Upsert", new
        {
            r.Mapping_Id, r.Connection_Id, r.Analyzer_Test_Code, r.Investigation_Id, r.Unit_Id, r.Multiplication_Factor,
            r.Decimal_Places, r.Send_In_Order, r.Print_Analyzer_Name, r.Status, r.UserId
        }, commandType: Sp);
    }

    public async Task<bool> DeleteMappingAsync(int id, int? userId)
    {
        using var con = db.CreateConnection();
        return await con.ExecuteScalarAsync<int>("dbo.usp_Api_LabAnalyzerMapping_Delete",
            new { Mapping_Id = id, UserId = userId }, commandType: Sp) > 0;
    }

    public async Task<List<AnalyzerMappingBulkResultRow>> BulkMappingsAsync(AnalyzerMappingBulkRequest r)
    {
        using var con = db.CreateConnection();
        var json = JsonSerializer.Serialize(r.Rows);
        var rows = await con.QueryAsync<AnalyzerMappingBulkResultRow>("dbo.usp_Api_LabAnalyzerMapping_BulkUpsert",
            new { ConnectionId = r.ConnectionId, RowsJson = json, r.Overwrite, r.ValidateOnly, r.UserId }, commandType: Sp);
        return rows.ToList();
    }

    public async Task<AnalyzerMappingCopyResult> CopyMappingsAsync(AnalyzerMappingCopyRequest r)
    {
        using var con = db.CreateConnection();
        return await con.QueryFirstAsync<AnalyzerMappingCopyResult>("dbo.usp_Api_LabAnalyzerMapping_Copy",
            new { r.SourceConnectionId, r.TargetConnectionId, r.Overwrite, r.UserId }, commandType: Sp);
    }

    // ── Agent side ───────────────────────────────────────────────────────────────────────────────

    public async Task<IEnumerable<AnalyzerOrderLineDto>> GetOrdersByBarcodeAsync(int connectionId, string barcode)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<AnalyzerOrderLineDto>("dbo.usp_Api_LabAnalyzer_GetOrdersByBarcode",
            new { ConnectionId = connectionId, Barcode = barcode }, commandType: Sp);
    }

    public async Task<AnalyzerSaveMessageResult> SaveMessageAsync(AnalyzerSaveMessageRequest r)
    {
        using var con = db.CreateConnection();
        var results = r.Results.Count > 0 ? JsonSerializer.Serialize(r.Results) : null;
        return await con.QueryFirstAsync<AnalyzerSaveMessageResult>("dbo.usp_Api_LabAnalyzer_SaveMessage", new
        {
            r.ConnectionId, r.AgentMessageGuid, r.Direction, r.MessageText, r.ParseStatus, r.ParseError, r.ReceivedAt, ResultsJson = results
        }, commandType: Sp);
    }

    // ── Result staging and raw message log ───────────────────────────────────────────────────────

    public async Task<AnalyzerResultPage> GetResultsAsync(int companyId, int? branchId, int? connectionId, string? status, string? search,
        DateTime? from, DateTime? to, int page, int pageSize)
    {
        using var con = db.CreateConnection();
        using var grid = await con.QueryMultipleAsync("dbo.usp_Api_LabAnalyzerResult_GetList", new
        {
            CompanyId = companyId, BranchId = branchId, ConnectionId = connectionId, Status = Blank(status), Search = Blank(search),
            FromDate = from, ToDate = to, PageNumber = page, PageSize = pageSize
        }, commandType: Sp);
        var result = new AnalyzerResultPage { TotalCount = await grid.ReadFirstAsync<int>() };
        result.Items = (await grid.ReadAsync<AnalyzerResultDto>()).ToList();
        foreach (var row in await grid.ReadAsync<(string Status, int Cnt)>()) result.StatusCounts[row.Status] = row.Cnt;
        return result;
    }

    public async Task<AnalyzerResultDto?> GetResultAsync(long id)
    {
        using var con = db.CreateConnection();
        return await con.QueryFirstOrDefaultAsync<AnalyzerResultDto>("dbo.usp_Api_LabAnalyzerResult_GetById",
            new { Result_Id = id }, commandType: Sp);
    }

    public async Task RejectResultAsync(long id, AnalyzerResultRejectRequest r)
    {
        using var con = db.CreateConnection();
        await con.ExecuteAsync("dbo.usp_Api_LabAnalyzerResult_Reject",
            new { Result_Id = id, r.Reason, r.UserId }, commandType: Sp);
    }

    public async Task<AnalyzerReprocessResult> ReprocessAsync(int connectionId)
    {
        using var con = db.CreateConnection();
        return await con.QueryFirstAsync<AnalyzerReprocessResult>("dbo.usp_Api_LabAnalyzerResult_Reprocess",
            new { ConnectionId = connectionId }, commandType: Sp);
    }

    public async Task<AnalyzerMessagePage> GetMessagesAsync(int companyId, int? branchId, int? connectionId, string? direction,
        string? parseStatus, DateTime? from, DateTime? to, int page, int pageSize)
    {
        using var con = db.CreateConnection();
        using var grid = await con.QueryMultipleAsync("dbo.usp_Api_LabAnalyzerMessage_GetList", new
        {
            CompanyId = companyId, BranchId = branchId, ConnectionId = connectionId, Direction = Blank(direction),
            ParseStatus = Blank(parseStatus), FromDate = from, ToDate = to, PageNumber = page, PageSize = pageSize
        }, commandType: Sp);
        var result = new AnalyzerMessagePage { TotalCount = await grid.ReadFirstAsync<int>() };
        result.Items = (await grid.ReadAsync<AnalyzerMessageDto>()).ToList();
        return result;
    }

    public async Task<AnalyzerMessageDetail?> GetMessageAsync(long id)
    {
        using var con = db.CreateConnection();
        using var grid = await con.QueryMultipleAsync("dbo.usp_Api_LabAnalyzerMessage_GetById",
            new { Message_Id = id }, commandType: Sp);
        var message = await grid.ReadFirstOrDefaultAsync<AnalyzerMessageDto>();
        if (message is null) return null;
        return new AnalyzerMessageDetail { Message = message, Results = (await grid.ReadAsync<AnalyzerMessageResultLine>()).ToList() };
    }

    private static string? Blank(string? s) => string.IsNullOrWhiteSpace(s) ? null : s.Trim();
}
