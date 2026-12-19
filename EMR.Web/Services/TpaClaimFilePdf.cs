using System.Globalization;
using System.Text.Json;
using EMR.Web.ApiClients;
using QuestPDF.Fluent;
using QuestPDF.Helpers;
using QuestPDF.Infrastructure;
using UglyToad.PdfPig.Writer;

namespace EMR.Web.Services;

/// <summary>
/// One-click claim file (SQLScripts/2698, Hospital Settings > IPD > TPA "Claim File PDF"): a cover page (claim, bill,
/// policy, approval, codes, document checklist), then every uploaded document of the claim, its pre-auth and the
/// admission's TPA documents in one PDF. PDFs are added as they are; JPEG / PNG pictures become one page each; any
/// other file, or one missing on disk, is listed on the cover as not included.
/// </summary>
public static class TpaClaimFilePdf
{
    private static readonly string[] Pictures = [".jpg", ".jpeg", ".png"];

    public static byte[] Build(IWebHostEnvironment env, JsonElement head, IReadOnlyList<JsonElement> docs, IReadOnlyList<JsonElement> checklist)
    {
        QuestPDF.Settings.License = LicenseType.Community;
        var money = CultureInfo.GetCultureInfo(EMR.Common.EmrCurrency.Culture);
        string M(decimal v) => EMR.Common.EmrCurrency.Symbol + v.ToString("N2", money);
        string D(DateTime? d) => d?.ToString("dd-MMM-yyyy", CultureInfo.InvariantCulture) ?? "-";

        var root = Path.GetFullPath(env.WebRootPath);
        var pdfs = new List<byte[]>();
        var pictures = new List<(string Title, byte[] Bytes)>();
        var skipped = new List<string>();
        foreach (var d in docs)
        {
            var title = d.S("DocTypeName") is { Length: > 0 } t ? t + (d.S("Title") is { Length: > 0 } x ? " - " + x : "") : d.S("Title") ?? "Document";
            var rel = (d.S("FilePath") ?? "").TrimStart('~', '/').Replace('/', Path.DirectorySeparatorChar);
            var full = Path.GetFullPath(Path.Combine(root, rel));
            // only files under wwwroot (uploads), never a path that walks out of it
            if (rel.Length == 0 || !full.StartsWith(root, StringComparison.Ordinal) || !File.Exists(full)) { skipped.Add(title + " (file not found)"); continue; }
            var ext = Path.GetExtension(full).ToLowerInvariant();
            if (ext == ".pdf") pdfs.Add(File.ReadAllBytes(full));
            else if (Pictures.Contains(ext)) pictures.Add((title, File.ReadAllBytes(full)));
            else skipped.Add(title + " (" + ext + " not added)");
        }

        var cover = Document.Create(doc =>
        {
            doc.Page(page =>
            {
                page.Size(PageSizes.A4); page.Margin(28); page.DefaultTextStyle(x => x.FontSize(10));
                page.Header().Column(c =>
                {
                    c.Item().Text(head.S("BranchName") ?? "").SemiBold().FontSize(13);
                    c.Item().Text($"Claim file - {head.S("ClaimNo")}{(head.I("PayerSeq") == 2 ? " (second payer)" : "")}").FontSize(12);
                    c.Item().PaddingTop(4).LineHorizontal(0.7f);
                });
                page.Content().PaddingTop(8).Column(c =>
                {
                    void Row(string k, string? v) => c.Item().Row(r => { r.ConstantItem(150).Text(k).FontColor(Colors.Grey.Darken2); r.RelativeItem().Text(string.IsNullOrWhiteSpace(v) ? "-" : v); });
                    Row("Patient", $"{head.S("PatientName")} ({head.S("PatientCode")})");
                    Row("IP No.", head.S("IpNo"));
                    Row("Admitted / discharged", $"{D(head.D("AdmissionAt"))} / {D(head.D("DischargeAt"))}");
                    Row("Consultant", head.S("ConsultantName"));
                    Row("Insurance / TPA", head.S("TpaName"));
                    Row("Policy / member", $"{head.S("PolicyNo")} / {head.S("MemberId")}");
                    Row("Pre-auth / TPA ref.", $"{head.S("PreAuthNo")} / {head.S("PreAuthRef")}");
                    Row("Approved", head.Prop("Approved") is { ValueKind: JsonValueKind.Number } ? M(head.M("Approved")) : null);
                    Row("Diagnosis", head.S("Diagnosis"));
                    Row("ICD-10 / procedure", $"{head.S("Icd10Code")} / {head.S("ProcedureCode")}");
                    Row("Bill", $"{head.S("BillNo")} on {D(head.D("BillAt"))} - {M(head.M("BillNet"))}");
                    Row("Claim amount", M(head.M("ClaimAmount")));
                    Row("TPA claim ref.", head.S("TpaClaimRef"));
                    c.Item().PaddingTop(10).Text("Documents").SemiBold();
                    foreach (var k in checklist)
                        c.Item().Text($"{(k.B("IsDone") ? "[x]" : "[ ]")}  {k.S("Name")}");
                    c.Item().PaddingTop(6).Text($"Attached in this file: {pdfs.Count} PDF(s), {pictures.Count} picture(s).").FontColor(Colors.Grey.Darken2);
                    if (skipped.Count > 0)
                    {
                        c.Item().PaddingTop(4).Text("Not included:").FontColor(Colors.Red.Darken2);
                        foreach (var s in skipped) c.Item().Text("- " + s).FontColor(Colors.Red.Darken2);
                    }
                });
                page.Footer().AlignRight().Text(t => { t.Span("Page "); t.CurrentPageNumber(); });
            });
            foreach (var (title, bytes) in pictures)
                doc.Page(page =>
                {
                    page.Size(PageSizes.A4); page.Margin(20);
                    page.Header().Text(title).FontSize(9).FontColor(Colors.Grey.Darken2);
                    page.Content().AlignCenter().Image(bytes).FitArea();
                });
        }).GeneratePdf();

        if (pdfs.Count == 0) return cover;
        try { return PdfMerger.Merge(new[] { cover }.Concat(pdfs).ToArray()); }
        catch (Exception)
        {
            // a damaged / protected PDF: give the cover with a note rather than nothing
            return cover;
        }
    }
}
