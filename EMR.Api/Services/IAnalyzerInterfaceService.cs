using EMR.Api.Models;

namespace EMR.Api.Services;

public interface IAnalyzerInterfaceService
{
    // Connection master
    Task<IEnumerable<AnalyzerConnectionDto>> GetConnectionsAsync(int companyId, int? branchId, bool? status, string? search);
    Task<AnalyzerConnectionDto?> GetConnectionAsync(int id);
    Task<IEnumerable<AnalyzerOptionDto>> GetAnalyzerOptionsAsync(int companyId);
    Task<int> SaveConnectionAsync(AnalyzerConnectionSaveRequest request);
    Task<bool?> ToggleConnectionStatusAsync(int id, int? userId);
    Task<bool> DeleteConnectionAsync(int id, int? userId);
    Task<AnalyzerConnectionCopyResult> CopyConnectionToBranchAsync(int sourceId, AnalyzerConnectionCopyRequest request);

    // Test mapping master
    Task<IEnumerable<AnalyzerMappingDto>> GetMappingsAsync(int connectionId, string? search, bool? status);
    Task<AnalyzerMappingDto?> GetMappingAsync(int id);
    Task<IEnumerable<AnalyzerInvestigationOptionDto>> SearchInvestigationsAsync(int connectionId, string? search);
    Task<int> SaveMappingAsync(AnalyzerMappingSaveRequest request);
    Task<bool> DeleteMappingAsync(int id, int? userId);
    Task<List<AnalyzerMappingBulkResultRow>> BulkMappingsAsync(AnalyzerMappingBulkRequest request);
    Task<AnalyzerMappingCopyResult> CopyMappingsAsync(AnalyzerMappingCopyRequest request);

    // Agent side
    Task<IEnumerable<AnalyzerOrderLineDto>> GetOrdersByBarcodeAsync(int connectionId, string barcode);
    Task<AnalyzerSaveMessageResult> SaveMessageAsync(AnalyzerSaveMessageRequest request);

    // Result staging and raw message log
    Task<AnalyzerResultPage> GetResultsAsync(int companyId, int? branchId, int? connectionId, string? status, string? search,
        DateTime? from, DateTime? to, int page, int pageSize);
    Task<AnalyzerResultDto?> GetResultAsync(long id);
    Task RejectResultAsync(long id, AnalyzerResultRejectRequest request);
    Task<AnalyzerReprocessResult> ReprocessAsync(int connectionId);
    Task<AnalyzerMessagePage> GetMessagesAsync(int companyId, int? branchId, int? connectionId, string? direction, string? parseStatus,
        DateTime? from, DateTime? to, int page, int pageSize);
    Task<AnalyzerMessageDetail?> GetMessageAsync(long id);
}
