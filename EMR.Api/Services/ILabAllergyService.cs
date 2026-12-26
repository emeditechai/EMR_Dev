using EMR.Api.Models;

namespace EMR.Api.Services;

/// <summary>Allergy masters (SQLScripts/2710): allergens, rule sets, comments, panels. Every call is limited to one company.</summary>
public interface ILabAllergyService
{
    Task<IEnumerable<LabAllergenItem>> GetAllergensAsync(int companyId, int? id, bool? status, string? group, string? search);
    Task<int> SaveAllergenAsync(LabAllergenSaveRequest req);
    Task<LabAllergyStarterKitResult> LoadStarterKitAsync(int companyId, int? userId);

    Task<IEnumerable<LabAllergyRuleSetItem>> GetRuleSetsAsync(int companyId, string? status, string? search);
    Task<LabAllergyRuleSetItem?> GetRuleSetAsync(int companyId, int id);
    /// <summary>Hospital Settings &gt; LAB: does a rule set need approval in this company?</summary>
    Task<bool> RuleSetApprovalRequiredAsync(int companyId);
    Task<int> SaveRuleSetAsync(LabAllergyRuleSetSaveRequest req);
    Task MoveRuleSetAsync(int companyId, int id, string action, string? remarks, int? userId);
    Task<int> NewRuleSetVersionAsync(int companyId, int id, int? userId);

    Task<IEnumerable<LabAllergyCommentItem>> GetCommentsAsync(int companyId, int? id, bool? status, string? trigger, string? search);
    Task<int> SaveCommentAsync(LabAllergyCommentSaveRequest req);

    Task<IEnumerable<LabAllergyPanelItem>> GetPanelsAsync(int companyId, bool? status, string? search);
    Task<LabAllergyPanelItem?> GetPanelAsync(int companyId, int id);
    Task<LabAllergyPanelLookups> GetPanelLookupsAsync(int companyId);
    Task<int> SavePanelAsync(LabAllergyPanelSaveRequest req);

    /// <param name="master">allergens, comments or panels.</param>
    Task SetStatusAsync(string master, int companyId, int id, bool status, int? userId);
    Task DeleteAsync(string master, int companyId, int id, int? userId);
}
