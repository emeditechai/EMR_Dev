using System.Data;
using Dapper;
using EMR.Api.Data;
using EMR.Api.Models;

namespace EMR.Api.Services;

public class LabDescriptiveTestTemplateService(IDbConnectionFactory db) : ILabDescriptiveTestTemplateService
{
    public async Task<IEnumerable<LabDescriptiveTestTemplateListItem>> GetListAsync(bool? status, string? search, int? testId, int? companyId, string? templateName = null)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<LabDescriptiveTestTemplateListItem>(
            "usp_Api_LabDescriptiveTestTemplate_GetList",
            new { Status = status, Search = search, TestId = testId, CompanyId = companyId, TemplateName = templateName },
            commandType: CommandType.StoredProcedure
        );
    }

    public async Task<LabDescriptiveTestTemplateListItem?> GetByIdAsync(int id)
    {
        using var con = db.CreateConnection();
        return await con.QueryFirstOrDefaultAsync<LabDescriptiveTestTemplateListItem>(
            "usp_Api_LabDescriptiveTestTemplate_GetById",
            new { Template_ID = id },
            commandType: CommandType.StoredProcedure
        );
    }

    public async Task<int> CreateAsync(LabDescriptiveTestTemplateCreateRequest req)
    {
        using var con = db.CreateConnection();
        var p = new DynamicParameters();
        p.Add("@Test_ID", req.Test_ID);
        p.Add("@Section_Name", req.Section_Name);
        p.Add("@Section_Sequence", req.Section_Sequence);
        p.Add("@Is_Mandatory", req.Is_Mandatory);
        p.Add("@Default_Content_Html", req.Default_Content_Html);
        p.Add("@Placeholder_Tags", req.Placeholder_Tags);
        p.Add("@Modality", req.Modality);
        p.Add("@Body_Part", req.Body_Part);
        p.Add("@Laterality", req.Laterality);
        p.Add("@Contrast_Required", req.Contrast_Required);
        p.Add("@Contrast_Agent", req.Contrast_Agent);
        p.Add("@Views_Projections", req.Views_Projections);
        p.Add("@Preparation_Instructions", req.Preparation_Instructions);
        p.Add("@CompanyId", req.CompanyId);
        p.Add("@UserId", req.UserId);
        p.Add("@Template_Name", req.Template_Name);
        p.Add("@NewId", dbType: DbType.Int32, direction: ParameterDirection.Output);

        await con.ExecuteAsync("usp_Api_LabDescriptiveTestTemplate_Create", p, commandType: CommandType.StoredProcedure);
        return p.Get<int>("@NewId");
    }

    public async Task<List<int>> BatchCreateAsync(LabDescriptiveTestTemplateBatchCreateRequest req)
    {
        using var con = db.CreateConnection();
        con.Open();
        using var tx = con.BeginTransaction();

        var ids = new List<int>();
        var first = true;
        foreach (var section in req.Sections)
        {
            var p = new DynamicParameters();
            p.Add("@Test_ID", req.Test_ID);
            p.Add("@Section_Name", section.Section_Name);
            p.Add("@Section_Sequence", section.Section_Sequence);
            p.Add("@Is_Mandatory", section.Is_Mandatory);
            p.Add("@Default_Content_Html", section.Default_Content_Html);
            p.Add("@Placeholder_Tags", section.Placeholder_Tags);
            p.Add("@Modality", req.Modality);
            p.Add("@Body_Part", req.Body_Part);
            p.Add("@Laterality", req.Laterality);
            p.Add("@Contrast_Required", req.Contrast_Required);
            p.Add("@Contrast_Agent", req.Contrast_Agent);
            p.Add("@Views_Projections", req.Views_Projections);
            p.Add("@Preparation_Instructions", req.Preparation_Instructions);
            p.Add("@CompanyId", req.CompanyId);
            p.Add("@UserId", req.UserId);
            p.Add("@Template_Name", req.Template_Name);
            p.Add("@IsNewTemplate", first);   // 2704: the template name must be new for the test
            first = false;
            p.Add("@NewId", dbType: DbType.Int32, direction: ParameterDirection.Output);

            await con.ExecuteAsync("usp_Api_LabDescriptiveTestTemplate_Create", p, transaction: tx, commandType: CommandType.StoredProcedure);
            ids.Add(p.Get<int>("@NewId"));
        }

        tx.Commit();
        return ids;
    }

    public async Task UpdateAsync(LabDescriptiveTestTemplateUpdateRequest req)
    {
        using var con = db.CreateConnection();
        await con.ExecuteAsync(
            "usp_Api_LabDescriptiveTestTemplate_Update",
            new
            {
                Template_ID = req.Template_ID,
                Test_ID = req.Test_ID,
                Section_Name = req.Section_Name,
                Section_Sequence = req.Section_Sequence,
                Is_Mandatory = req.Is_Mandatory,
                Default_Content_Html = req.Default_Content_Html,
                Placeholder_Tags = req.Placeholder_Tags,
                Modality = req.Modality,
                Body_Part = req.Body_Part,
                Laterality = req.Laterality,
                Contrast_Required = req.Contrast_Required,
                Contrast_Agent = req.Contrast_Agent,
                Views_Projections = req.Views_Projections,
                Preparation_Instructions = req.Preparation_Instructions,
                IsActive = req.IsActive,
                UserId = req.UserId,
                Template_Name = req.Template_Name
            },
            commandType: CommandType.StoredProcedure
        );
    }

    public async Task ToggleStatusAsync(LabDescriptiveTestTemplateToggleStatusRequest req)
    {
        using var con = db.CreateConnection();
        await con.ExecuteAsync(
            "usp_Api_LabDescriptiveTestTemplate_ToggleStatus",
            new
            {
                Template_ID = req.Template_ID,
                IsActive = req.IsActive,
                UserId = req.UserId
            },
            commandType: CommandType.StoredProcedure
        );
    }

    public async Task DeleteAsync(int id)
    {
        using var con = db.CreateConnection();
        await con.ExecuteAsync(
            "usp_Api_LabDescriptiveTestTemplate_Delete",
            new { Template_ID = id },
            commandType: CommandType.StoredProcedure
        );
    }

    // Used by reporting: the test's first template only (the one whose oldest section was created first).
    // 2704: a test can have several named templates; reporting does not choose between them yet.
    public async Task<IEnumerable<LabDescriptiveTestTemplateListItem>> GetByTestIdAsync(int testId)
    {
        using var con = db.CreateConnection();
        var all = (await con.QueryAsync<LabDescriptiveTestTemplateListItem>(
            "usp_Api_LabDescriptiveTestTemplate_GetList",
            new { Status = (bool?)null, Search = (string?)null, TestId = testId, CompanyId = (int?)null, TemplateName = (string?)null },
            commandType: CommandType.StoredProcedure
        )).ToList();
        if (all.Count == 0) return all;
        var firstName = all.OrderBy(x => x.Template_ID).First().Template_Name;
        return all.Where(x => string.Equals(x.Template_Name, firstName, StringComparison.OrdinalIgnoreCase)).ToList();
    }

    // 2709: the template last used for a saved Lab Image report
    public async Task<string?> GetImageReportTemplateUsedAsync(long sampleCollectionId, int testId)
    {
        using var con = db.CreateConnection();
        return await con.QueryFirstOrDefaultAsync<string?>(
            "usp_Api_LabImageReportTemplateUsed_Get",
            new { SampleCollectionId = sampleCollectionId, TestId = testId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task SetImageReportTemplateUsedAsync(LabImageReportTemplateUsedRequest req)
    {
        using var con = db.CreateConnection();
        await con.ExecuteAsync(
            "usp_Api_LabImageReportTemplateUsed_Set",
            new { req.LabOrderId, req.SampleCollectionId, req.TestId, req.TemplateName, req.UserId },
            commandType: CommandType.StoredProcedure);
    }

    public async Task BatchUpdateAsync(LabDescriptiveTestTemplateBatchUpdateRequest req)
    {
        using var con = db.CreateConnection();
        con.Open();
        using var tx = con.BeginTransaction();

        // 2704: rename the template first (unique per test), then save its sections under the new name
        var name = string.IsNullOrWhiteSpace(req.Template_Name) ? req.OriginalTemplate_Name : req.Template_Name.Trim();
        if (!string.IsNullOrWhiteSpace(req.OriginalTemplate_Name) && !string.IsNullOrWhiteSpace(name) && name != req.OriginalTemplate_Name)
        {
            await con.ExecuteAsync("usp_Api_LabDescriptiveTestTemplate_Rename",
                new { Test_ID = req.Test_ID, OldName = req.OriginalTemplate_Name, NewName = name, UserId = req.UserId },
                transaction: tx, commandType: CommandType.StoredProcedure);
        }

        foreach (var section in req.Sections)
        {
            await con.ExecuteAsync(
                "usp_Api_LabDescriptiveTestTemplate_Update",
                new
                {
                    Template_ID = section.Template_ID,
                    Test_ID = req.Test_ID,
                    Section_Name = section.Section_Name,
                    Section_Sequence = section.Section_Sequence,
                    Is_Mandatory = section.Is_Mandatory,
                    Default_Content_Html = section.Default_Content_Html,
                    Placeholder_Tags = section.Placeholder_Tags,
                    Modality = req.Modality,
                    Body_Part = req.Body_Part,
                    Laterality = req.Laterality,
                    Contrast_Required = req.Contrast_Required,
                    Contrast_Agent = req.Contrast_Agent,
                    Views_Projections = req.Views_Projections,
                    Preparation_Instructions = req.Preparation_Instructions,
                    IsActive = section.IsActive,
                    UserId = req.UserId,
                    Template_Name = name
                },
                transaction: tx,
                commandType: CommandType.StoredProcedure
            );
        }

        tx.Commit();
    }

    public async Task<IEnumerable<LabDescriptiveTestTemplateGroupedItem>> GetGroupedListAsync(bool? status, string? search, int? companyId)
    {
        using var con = db.CreateConnection();
        var allItems = await con.QueryAsync<LabDescriptiveTestTemplateListItem>(
            "usp_Api_LabDescriptiveTestTemplate_GetList",
            new { Status = status, Search = search, TestId = (int?)null, CompanyId = companyId, TemplateName = (string?)null },
            commandType: CommandType.StoredProcedure
        );

        // 2704: one row per template (test + template name)
        var perTest = allItems.GroupBy(x => x.Test_ID)
            .ToDictionary(g => g.Key, g => g.Select(x => x.Template_Name).Distinct(StringComparer.OrdinalIgnoreCase).Count());
        return allItems.GroupBy(x => (x.Test_ID, Name: x.Template_Name.ToUpperInvariant())).Select(g =>
        {
            var first = g.OrderBy(x => x.Template_ID).First();
            return new LabDescriptiveTestTemplateGroupedItem
            {
                Test_ID = first.Test_ID,
                Test_Name = first.Test_Name,
                Test_Code = first.Test_Code,
                Template_Name = first.Template_Name,
                Key_Template_ID = first.Template_ID,
                TemplateCount = perTest[first.Test_ID],
                Modality = first.Modality,
                Body_Part = first.Body_Part,
                SectionCount = g.Count(),
                IsActive = g.All(s => s.IsActive)
            };
        });
    }

    public async Task<IEnumerable<RadiologyTestItem>> GetRadiologyTestsAsync(int? companyId, string? search)
    {
        using var con = db.CreateConnection();
        return await con.QueryAsync<RadiologyTestItem>(
            "usp_Api_LabDescriptiveTestTemplate_GetRadiologyTests",
            new { CompanyId = companyId, Search = search },
            commandType: CommandType.StoredProcedure
        );
    }
}
