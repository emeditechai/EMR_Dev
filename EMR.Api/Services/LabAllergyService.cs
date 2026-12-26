using System.Data;
using System.Text.Json;
using Dapper;
using EMR.Api.Data;
using EMR.Api.Models;

namespace EMR.Api.Services;

public class LabAllergyService(IDbConnectionFactory db) : ILabAllergyService
{
    private const CommandType Proc = CommandType.StoredProcedure;

    public async Task<IEnumerable<LabAllergenItem>> GetAllergensAsync(int companyId, int? id, bool? status, string? group, string? search)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<LabAllergenItem>("usp_Api_LabAllergyAllergen_GetList",
            new { CompanyId = companyId, Id = id, Status = status, Group = group, Search = search }, commandType: Proc);
    }

    public async Task<int> SaveAllergenAsync(LabAllergenSaveRequest req)
    {
        using var con = db.CreateConnection();
        return await con.ExecuteScalarAsync<int>("usp_Api_LabAllergyAllergen_Save", req, commandType: Proc);
    }

    public async Task<LabAllergyStarterKitResult> LoadStarterKitAsync(int companyId, int? userId)
    {
        using var con = db.CreateConnection();
        return await con.QuerySingleAsync<LabAllergyStarterKitResult>("usp_Lab_Allergy_LoadStarterKit", new { CompanyId = companyId, UserId = userId }, commandType: Proc);
    }

    public async Task<IEnumerable<LabAllergyRuleSetItem>> GetRuleSetsAsync(int companyId, string? status, string? search)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<LabAllergyRuleSetItem>("usp_Api_LabAllergyRuleSet_GetList",
            new { CompanyId = companyId, Version_Status = status, Search = search }, commandType: Proc);
    }

    public async Task<LabAllergyRuleSetItem?> GetRuleSetAsync(int companyId, int id)
    {
        using var con = db.CreateConnection();
        using var multi = await con.QueryMultipleAsync("usp_Api_LabAllergyRuleSet_GetList", new { CompanyId = companyId, Id = id }, commandType: Proc);
        var item = await multi.ReadFirstOrDefaultAsync<LabAllergyRuleSetItem>();
        if (item != null) item.Bands = (await multi.ReadAsync<LabAllergyBandItem>()).ToList();
        return item;
    }

    public async Task<bool> RuleSetApprovalRequiredAsync(int companyId)
    {
        using var con = db.CreateConnection();
        return await con.ExecuteScalarAsync<bool>("SELECT dbo.ufn_Lab_AllergyApprovalRequired(@companyId)", new { companyId });
    }

    public async Task<int> SaveRuleSetAsync(LabAllergyRuleSetSaveRequest req)
    {
        using var con = db.CreateConnection();
        return await con.ExecuteScalarAsync<int>("usp_Api_LabAllergyRuleSet_Save", new
        {
            req.CompanyId, req.Id, req.Name, req.Antibody, req.Technique, req.Kit_Name, req.Kit_Insert_Version, req.Analyser, req.Unit_ID,
            req.Lowest, req.Highest, req.Cutoff, req.Decimals, req.Print_Class, Bands = JsonSerializer.Serialize(req.Bands), req.UserId
        }, commandType: Proc);
    }

    public async Task MoveRuleSetAsync(int companyId, int id, string action, string? remarks, int? userId)
    {
        using var con = db.CreateConnection();
        await con.ExecuteAsync("usp_Api_LabAllergyRuleSet_Move", new { CompanyId = companyId, Id = id, Action = action, Remarks = remarks, UserId = userId }, commandType: Proc);
    }

    public async Task<int> NewRuleSetVersionAsync(int companyId, int id, int? userId)
    {
        using var con = db.CreateConnection();
        return await con.ExecuteScalarAsync<int>("usp_Api_LabAllergyRuleSet_NewVersion", new { CompanyId = companyId, Id = id, UserId = userId }, commandType: Proc);
    }

    public async Task<IEnumerable<LabAllergyCommentItem>> GetCommentsAsync(int companyId, int? id, bool? status, string? trigger, string? search)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<LabAllergyCommentItem>("usp_Api_LabAllergyComment_GetList",
            new { CompanyId = companyId, Id = id, Status = status, Trigger = trigger, Search = search }, commandType: Proc);
    }

    public async Task<int> SaveCommentAsync(LabAllergyCommentSaveRequest req)
    {
        using var con = db.CreateConnection();
        return await con.ExecuteScalarAsync<int>("usp_Api_LabAllergyComment_Save", req, commandType: Proc);
    }

    public async Task<IEnumerable<LabAllergyPanelItem>> GetPanelsAsync(int companyId, bool? status, string? search)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<LabAllergyPanelItem>("usp_Api_LabAllergyPanel_GetList", new { CompanyId = companyId, Status = status, Search = search }, commandType: Proc);
    }

    public async Task<LabAllergyPanelItem?> GetPanelAsync(int companyId, int id)
    {
        using var con = db.CreateConnection();
        using var multi = await con.QueryMultipleAsync("usp_Api_LabAllergyPanel_GetList", new { CompanyId = companyId, Id = id }, commandType: Proc);
        var item = await multi.ReadFirstOrDefaultAsync<LabAllergyPanelItem>();
        if (item != null) item.Allergens = (await multi.ReadAsync<LabAllergenItem>()).ToList();
        return item;
    }

    public async Task<LabAllergyPanelLookups> GetPanelLookupsAsync(int companyId)
    {
        using var con = db.CreateConnection();
        using var multi = await con.QueryMultipleAsync("usp_Api_LabAllergyPanel_Lookups", new { CompanyId = companyId }, commandType: Proc);
        return new LabAllergyPanelLookups
        {
            Tests = (await multi.ReadAsync<LabAllergyLookupItem>()).ToList(),
            Rule_Sets = (await multi.ReadAsync<LabAllergyLookupItem>()).ToList(),
            Allergens = (await multi.ReadAsync<LabAllergyLookupItem>()).ToList()
        };
    }

    public async Task<int> SavePanelAsync(LabAllergyPanelSaveRequest req)
    {
        using var con = db.CreateConnection();
        return await con.ExecuteScalarAsync<int>("usp_Api_LabAllergyPanel_Save", new
        {
            req.CompanyId, req.Id, req.Name, req.Test_ID, req.Rule_Set_Root_ID, req.Report_Layout, req.Disclaimer,
            Allergen_IDs = JsonSerializer.Serialize(req.Allergen_IDs), req.UserId
        }, commandType: Proc);
    }

    public async Task SetStatusAsync(string master, int companyId, int id, bool status, int? userId)
    {
        using var con = db.CreateConnection();
        await con.ExecuteAsync($"usp_Api_LabAllergy{ProcPart(master)}_SetStatus", new { CompanyId = companyId, Id = id, Status = status, UserId = userId }, commandType: Proc);
    }

    public async Task DeleteAsync(string master, int companyId, int id, int? userId)
    {
        using var con = db.CreateConnection();
        await con.ExecuteAsync($"usp_Api_LabAllergy{ProcPart(master)}_Delete", new { CompanyId = companyId, Id = id, UserId = userId }, commandType: Proc);
    }

    private static string ProcPart(string master) => master switch
    {
        "allergens" => "Allergen",
        "comments" => "Comment",
        "panels" => "Panel",
        _ => throw new ArgumentException("Unknown allergy master.", nameof(master))
    };
}
