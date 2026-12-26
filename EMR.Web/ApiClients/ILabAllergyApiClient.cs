using EMR.Web.ApiClients.Models;

namespace EMR.Web.ApiClients;

/// <summary>Allergy masters. A refusal of the API comes back as an <see cref="InvalidOperationException"/> with the sentence to show.</summary>
public interface ILabAllergyApiClient
{
    Task<List<LabAllergenItem>> GetAllergensAsync(int companyId, int? id = null, bool? status = null, string? group = null, string? search = null);
    Task<int> SaveAllergenAsync(LabAllergenSaveRequest req);
    Task<LabAllergyStarterKitResult> LoadStarterKitAsync(int companyId, int userId);

    Task<List<LabAllergyRuleSetItem>> GetRuleSetsAsync(int companyId, string? status = null, string? search = null);
    Task<LabAllergyRuleSetItem?> GetRuleSetAsync(int companyId, int id);
    /// <summary>Hospital Settings &gt; LAB: false when saving a rule set puts it in force at once.</summary>
    Task<bool> RuleSetApprovalRequiredAsync(int companyId);
    Task<int> SaveRuleSetAsync(LabAllergyRuleSetSaveRequest req);
    /// <param name="companyId">The user's company.</param>
    /// <param name="id">The version.</param>
    /// <param name="step">submit, approve, sendback, retire or delete.</param>
    /// <param name="userId">Who does it.</param>
    /// <param name="remarks">Needed to send back.</param>
    Task MoveRuleSetAsync(int companyId, int id, string step, int userId, string? remarks = null);
    Task<int> NewRuleSetVersionAsync(int companyId, int id, int userId);

    Task<List<LabAllergyCommentItem>> GetCommentsAsync(int companyId, int? id = null, bool? status = null, string? trigger = null, string? search = null);
    Task<int> SaveCommentAsync(LabAllergyCommentSaveRequest req);

    Task<List<LabAllergyPanelItem>> GetPanelsAsync(int companyId, bool? status = null, string? search = null);
    Task<LabAllergyPanelItem?> GetPanelAsync(int companyId, int id);
    Task<LabAllergyPanelLookups> GetPanelLookupsAsync(int companyId);
    Task<int> SavePanelAsync(LabAllergyPanelSaveRequest req);

    /// <param name="master">allergens, comments or panels.</param>
    /// <param name="companyId">The user's company.</param>
    /// <param name="id">The record.</param>
    /// <param name="status">Active or not.</param>
    /// <param name="userId">Who does it.</param>
    Task SetStatusAsync(string master, int companyId, int id, bool status, int userId);
    Task DeleteAsync(string master, int companyId, int id, int userId);
}
