using System.Data;
using System.Net;
using Dapper;
using Microsoft.AspNetCore.Html;
using EMR.Web.Data;

namespace EMR.Web.Services;

/// <summary>The hospital's list of report section names (Clinical History, Findings ...) used by Descriptive Test Templates (SQLScripts/2681).</summary>
public class ReportSectionService(IDbConnectionFactory db)
{
    public record Saved(int SectionId, int TemplatesRenamed);
    public record Section(int SectionId, string SectionName, int SortOrder, bool IsMandatory, bool IsActive, int UsedIn);

    public async Task<List<Section>> ListAsync(int companyId, bool activeOnly = false)
    {
        using var con = db.CreateConnection();
        var rows = await con.QueryAsync<Section>("dbo.usp_LabReportSection_List",
            new { CompanyId = companyId, ActiveOnly = activeOnly }, commandType: CommandType.StoredProcedure);
        return rows.ToList();
    }

    /// <summary>Adds (id 0) or changes a section. A rename also renames it in every template; returns how many template sections were renamed.</summary>
    public async Task<Saved> SaveAsync(int companyId, int sectionId, string name, int sortOrder,
        bool isMandatory, bool isActive, int? userId)
    {
        using var con = db.CreateConnection();
        return await con.QuerySingleAsync<Saved>("dbo.usp_LabReportSection_Save",
            new { CompanyId = companyId, SectionId = sectionId, SectionName = name, SortOrder = sortOrder,
                  IsMandatory = isMandatory, IsActive = isActive, UserId = userId },
            commandType: CommandType.StoredProcedure);
    }

    /// <summary>The options of a Section Name dropdown. A name the list does not have (an old or inactive one) is still shown and kept selected, so saving never blanks it.</summary>
    public static IHtmlContent Options(IEnumerable<Section> list, string? current)
    {
        var sb = new System.Text.StringBuilder("<option value=\"\">-- Select Section --</option>");
        var names = list.Where(x => x.IsActive || x.SectionName == current).Select(x => (x.SectionName, x.SectionId)).ToList();
        if (!string.IsNullOrWhiteSpace(current) && !names.Any(x => x.SectionName == current)) names.Add((current, 0));
        foreach (var (n, id) in names)
        {
            var e = WebUtility.HtmlEncode(n);
            sb.Append("<option value=\"").Append(e).Append("\" data-id=\"").Append(id).Append('"').Append(n == current ? " selected" : "").Append('>').Append(e).Append("</option>");
        }
        return new HtmlString(sb.ToString());
    }
}
