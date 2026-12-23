using EMR.Web.ApiClients.Models;

namespace EMR.Web.ApiClients;

public interface ILabDescriptiveTestTemplateApiClient
{
    Task<IEnumerable<LabDescriptiveTestTemplateModel>> GetListAsync(bool? status = null, string? search = null, int? testId = null, int? companyId = null, string? templateName = null);
    Task<LabDescriptiveTestTemplateModel?> GetByIdAsync(int id);
    Task<int> CreateAsync(LabDescriptiveTestTemplateCreateRequestModel req);
    Task<List<int>> BatchCreateAsync(LabDescriptiveTestTemplateBatchCreateRequestModel req);
    Task<bool> UpdateAsync(LabDescriptiveTestTemplateUpdateRequestModel req);
    Task<bool> ToggleStatusAsync(LabDescriptiveTestTemplateToggleStatusRequestModel req);
    Task<bool> DeleteAsync(int id);
    Task<IEnumerable<LabDescriptiveTestTemplateModel>> GetByTestIdAsync(int testId);
    Task<string?> GetImageReportTemplateUsedAsync(long sampleCollectionId, int testId);                                   // 2709
    Task SetImageReportTemplateUsedAsync(int labOrderId, long sampleCollectionId, int testId, string templateName, int? userId);   // 2709
    Task<bool> BatchUpdateAsync(LabDescriptiveTestTemplateBatchUpdateRequestModel req);
    Task<IEnumerable<LabDescriptiveTestTemplateGroupedModel>> GetGroupedListAsync(bool? status = null, string? search = null, int? companyId = null);
    Task<IEnumerable<RadiologyTestItemModel>> GetRadiologyTestsAsync(int? companyId = null, string? search = null);
}
