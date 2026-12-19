using EMR.Web.ApiClients.Models;
using Microsoft.AspNetCore.Mvc.Rendering;

namespace EMR.Web.Models.ViewModels;

public class DoctorIpCommissionIndexViewModel
{
    public List<DoctorIpCommissionPendingModel> PendingItems { get; set; } = [];
    public List<DoctorIpCommissionListModel> ComputedItems { get; set; } = [];
    public int? SelectedDoctorId { get; set; }
    public DateTime FromDate { get; set; }
    public DateTime ToDate { get; set; }
    public string ActiveTab { get; set; } = "pending";
    public string? BranchName { get; set; }
    public int UnlockMinutesLeft { get; set; }
    public string ComputeMode { get; set; } = "Manual";
    public TimeSpan? AutoRunTime { get; set; }
    public List<SelectListItem> DoctorOptions { get; set; } = [];

    /// <summary>Agent IP commission page (AgentIpCommissionController): the party is the B2C bill's Com Agent (franchise).</summary>
    public bool IsAgent { get; set; }
    /// <summary>Agent page: Hospital Settings > LAB "Franchise commission after discount" (SQLScripts/2691).</summary>
    public bool CommissionAfterDiscount { get; set; }
    public string Title => IsAgent ? "Franchise (Agent IP) Commission" : "Doctor IP Commission";
    public string Party => IsAgent ? "Agent" : "Doctor";
    public string PermissionPage => IsAgent ? "MASTER.AGENTIP_COMMISSION" : "MASTER.DOCTORIP_COMMISSION";
}
