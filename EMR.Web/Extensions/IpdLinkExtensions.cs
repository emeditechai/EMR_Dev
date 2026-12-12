using System.Globalization;
using System.Text.Json;
using EMR.Web.ApiClients;
using Microsoft.AspNetCore.Mvc;

namespace EMR.Web.Extensions;

/// <summary>Links to the IPD patient page, encrypted (CLAUDE.md, QUERY_STRING_ENCRYPTION_ARCHITECTURE.md):
/// /IpdAdmission/Patient?q=token(id, tab) instead of /IpdAdmission/Patient/9?tab=billing.</summary>
public static class IpdLinkExtensions
{
    /// <summary>The patient page, opened on a tab (null = Overview). Built on the fixed path, so it is the same from any
    /// page, the patient page included.</summary>
    public static string IpdPatientUrl(this IUrlHelper url, int admissionId, string? tab = null) =>
        url.ContentEncrypted("~/IpdAdmission/Patient", new { id = admissionId, tab });

    /// <summary>Admission id -> patient page link (on a tab) for every row of a JSON set, for scripts that open the
    /// patient from a row (they cannot encrypt).</summary>
    public static Dictionary<string, string> IpdPatientLinks(this IUrlHelper url, JsonElement rows, string? tab, string idField = "AdmissionId") =>
        rows.Items().Select(r => r.I(idField)).Where(i => i > 0).Distinct()
            .ToDictionary(i => i.ToString(CultureInfo.InvariantCulture), i => url.IpdPatientUrl(i, tab));
}
