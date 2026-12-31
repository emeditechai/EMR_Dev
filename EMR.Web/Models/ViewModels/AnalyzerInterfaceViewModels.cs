using System.ComponentModel.DataAnnotations;
using EMR.Web.ApiClients.Models;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Models.ViewModels;

public class AnalyzerConnectionIndexViewModel
{
    public List<AnalyzerConnectionDto> Items { get; set; } = new();
    public int? FilterBranchId { get; set; }
    public bool? FilterStatus { get; set; }
    public string? SearchTerm { get; set; }
    public List<SelectListItem> BranchOptions { get; set; } = new();
    public List<SelectListItem> StatusOptions { get; set; } = new();

    public int TotalCount => Items.Count;
    public int ActiveCount => Items.Count(x => x.Status);
    public int SerialCount => Items.Count(x => x.Transport == "SERIAL");
    public int BiDirectionalCount => Items.Count(x => x.Direction == "BI");
}

public class AnalyzerConnectionFormViewModel : IValidatableObject
{
    public int Connection_Id { get; set; }
    public string? Connection_Code { get; set; }

    [Required(ErrorMessage = "Branch is required.")]
    [Display(Name = "Branch")]
    public int BranchId { get; set; }

    [Required(ErrorMessage = "Connection name is required.")]
    [MaxLength(150, ErrorMessage = "Connection name cannot exceed 150 characters.")]
    [Display(Name = "Connection name")]
    public string Connection_Name { get; set; } = string.Empty;

    [Range(1, int.MaxValue, ErrorMessage = "Analyser is required.")]
    [Display(Name = "Analyser")]
    public int Analyzer_ID { get; set; }

    [Required] [Display(Name = "Transport")]
    public string Transport { get; set; } = "TCP_SERVER";

    [MaxLength(200)] [Display(Name = "Host / IP address")]
    public string? Host { get; set; }

    [Range(1, 65535, ErrorMessage = "Port must be between 1 and 65535.")]
    public int? Port { get; set; }

    [MaxLength(50)] [Display(Name = "Serial (COM) port")]
    public string? Serial_Port { get; set; }

    [Display(Name = "Baud rate")]
    public int? Baud_Rate { get; set; } = 9600;

    [Display(Name = "Data bits")]
    public byte? Data_Bits { get; set; } = 8;

    public string? Parity { get; set; } = "N";

    [Display(Name = "Stop bits")]
    public byte? Stop_Bits { get; set; } = 1;

    [Required] public string Direction { get; set; } = "UNI";

    [MaxLength(100)] [Display(Name = "Driver profile")]
    public string? Driver_Profile { get; set; }

    [Display(Name = "Profile overrides (JSON)")]
    public string? Profile_Overrides_Json { get; set; }

    [Required] [Display(Name = "Log mode")]
    public string Log_Mode { get; set; } = "ERRORS";

    public bool Status { get; set; } = true;

    public List<SelectListItem> BranchOptions { get; set; } = new();
    public List<SelectListItem> AnalyzerOptions { get; set; } = new();

    public IEnumerable<ValidationResult> Validate(ValidationContext context)
    {
        if (Transport == "TCP_CLIENT" && string.IsNullOrWhiteSpace(Host))
            yield return new ValidationResult("Host / IP address is required when the agent connects to the analyser.", new[] { nameof(Host) });
        if (Transport is "TCP_SERVER" or "TCP_CLIENT" && Port is null)
            yield return new ValidationResult("Port is required for a TCP connection.", new[] { nameof(Port) });
        if (Transport == "SERIAL" && string.IsNullOrWhiteSpace(Serial_Port))
            yield return new ValidationResult("Serial (COM) port is required.", new[] { nameof(Serial_Port) });
        if (!string.IsNullOrWhiteSpace(Profile_Overrides_Json))
        {
            ValidationResult? bad = null;
            try { System.Text.Json.JsonDocument.Parse(Profile_Overrides_Json); }
            catch (System.Text.Json.JsonException) { bad = new ValidationResult("Profile overrides must be valid JSON.", new[] { nameof(Profile_Overrides_Json) }); }
            if (bad != null) yield return bad;
        }
    }
}

public class AnalyzerMappingIndexViewModel
{
    public AnalyzerConnectionDto Connection { get; set; } = new();
    public List<AnalyzerMappingDto> Items { get; set; } = new();
    public string? SearchTerm { get; set; }
    public List<SelectListItem> UnitOptions { get; set; } = new();
    public List<SelectListItem> OtherConnectionOptions { get; set; } = new();   // copy-from / copy-to targets, grouped by branch
    public int ActiveCount => Items.Count(x => x.Status);
    public int SentInOrderCount => Items.Count(x => x.Send_In_Order);
}

public class AnalyzerMappingSelectViewModel
{
    public List<AnalyzerConnectionDto> Items { get; set; } = new();
    public string? SearchTerm { get; set; }
}

public class AnalyzerMappingBulkViewModel
{
    public AnalyzerConnectionDto Connection { get; set; } = new();
    public string RowsText { get; set; } = string.Empty;
    public bool Overwrite { get; set; }
    public bool Previewed { get; set; }
    public List<AnalyzerMappingBulkResultRow> Rows { get; set; } = new();
    public int ValidCount => Rows.Count(r => r.Outcome is "INSERTED" or "UPDATED");
    public int ErrorCount => Rows.Count(r => r.Outcome == "ERROR");
    public int SkippedCount => Rows.Count(r => r.Outcome == "SKIPPED");
}

public class AnalyzerResultIndexViewModel
{
    public AnalyzerResultPage Page { get; set; } = new();
    public int? FilterBranchId { get; set; }
    public int? FilterConnectionId { get; set; }
    public string? FilterStatus { get; set; }
    public string? SearchTerm { get; set; }
    public DateTime? FromDate { get; set; }
    public DateTime? ToDate { get; set; }
    public int PageNumber { get; set; } = 1;
    public int PageSize { get; set; } = 50;
    public List<SelectListItem> BranchOptions { get; set; } = new();
    public List<SelectListItem> ConnectionOptions { get; set; } = new();
    public List<SelectListItem> StatusOptions { get; set; } = new();
    public int TotalPages => Math.Max(1, (int)Math.Ceiling(Page.TotalCount / (double)PageSize));
    public int Count(string status) => Page.StatusCounts.TryGetValue(status, out var n) ? n : 0;
}

public class AnalyzerMessageIndexViewModel
{
    public AnalyzerMessagePage Page { get; set; } = new();
    public int? FilterBranchId { get; set; }
    public int? FilterConnectionId { get; set; }
    public string? FilterDirection { get; set; }
    public string? FilterParseStatus { get; set; }
    public DateTime? FromDate { get; set; }
    public DateTime? ToDate { get; set; }
    public int PageNumber { get; set; } = 1;
    public int PageSize { get; set; } = 50;
    public List<SelectListItem> BranchOptions { get; set; } = new();
    public List<SelectListItem> ConnectionOptions { get; set; } = new();
    public int TotalPages => Math.Max(1, (int)Math.Ceiling(Page.TotalCount / (double)PageSize));
}
