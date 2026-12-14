namespace EMR.Api.Models;

// Utility > Campaigns (SQLScripts/2299): api/campaigns over the usp_Campaign_* procedures.

/// <summary>Who a campaign goes to. Mode ALL, FILTER or PICK (Ids).</summary>
public class CampaignAudienceFilter
{
    public string Mode { get; set; } = "ALL";
    public int? BranchId { get; set; }
    public string? Gender { get; set; }
    public int? AgeFrom { get; set; }
    public int? AgeTo { get; set; }
    public DateTime? VisitFrom { get; set; }
    public DateTime? VisitTo { get; set; }
    public DateTime? RegisteredFrom { get; set; }
    public DateTime? RegisteredTo { get; set; }
    public int? RoleId { get; set; }
    public int? SpecialityId { get; set; }
    public string? DoctorKind { get; set; }
    public List<int> Ids { get; set; } = [];
}

public class CampaignPersonDto
{
    public int RefId { get; set; }
    public string? Name { get; set; }
    public string? FirstName { get; set; }
    public string? Email { get; set; }
    public string? Code { get; set; }
    public string? Phone { get; set; }
    public string? Extra { get; set; }
    public bool OptedOut { get; set; }
}

public class CampaignAudienceRequest
{
    public int CompanyId { get; set; }
    public string AudienceType { get; set; } = "P";
    /// <summary>EMAIL, WHATSAPP or BOTH (2665).</summary>
    public string Channel { get; set; } = "EMAIL";
    public CampaignAudienceFilter Filter { get; set; } = new();
}

/// <summary>What a selection covers: everyone, who can be reached (on at least one channel of the campaign), the
/// messages per channel, and why the others cannot be reached.</summary>
public class CampaignAudienceSummary
{
    public int Total { get; set; }
    public int Reachable { get; set; }
    public int NoEmail { get; set; }
    public int Unsubscribed { get; set; }
    public int SharedEmail { get; set; }
    public int EmailReachable { get; set; }
    public int WhatsAppReachable { get; set; }
    public int NoPhone { get; set; }
    public int WhatsAppStopped { get; set; }
    public int SharedPhone { get; set; }
    public List<CampaignPersonDto> Sample { get; set; } = [];
}

public class CampaignRowDto
{
    public int CampaignId { get; set; }
    public string Name { get; set; } = "";
    public string AudienceType { get; set; } = "P";
    public string Channel { get; set; } = "EMAIL";
    public string Status { get; set; } = "";
    public string Subject { get; set; } = "";
    public DateTime CreatedDate { get; set; }
    public DateTime? ScheduledAt { get; set; }
    public DateTime? StartedAt { get; set; }
    public DateTime? CompletedAt { get; set; }
    public int BranchId { get; set; }
    public string? BranchName { get; set; }
    public string? CreatedByName { get; set; }
    public bool HasImage { get; set; }
    public int Total { get; set; }
    public int Sent { get; set; }
    public int Failed { get; set; }
    public int Skipped { get; set; }
    public int Pending { get; set; }
}

public class CampaignDetailDto : CampaignRowDto
{
    public string DesignJson { get; set; } = "";
    public string HtmlBody { get; set; } = "";
    public string? WhatsAppText { get; set; }
    public string SelectionMode { get; set; } = "ALL";
    public string? FilterJson { get; set; }
    public int? TemplateId { get; set; }
    public string? HospitalName { get; set; }
    public string? SenderEmail { get; set; }
    public string? WhatsAppSender { get; set; }
    public string? ImageFileName { get; set; }
    public string? ImagePlacement { get; set; }
    public int? ImageSize { get; set; }
    public int EmailTotal { get; set; }
    public int EmailSent { get; set; }
    public int EmailFailed { get; set; }
    public int EmailPending { get; set; }
    public int WhatsAppTotal { get; set; }
    public int WhatsAppSent { get; set; }
    public int WhatsAppFailed { get; set; }
    public int WhatsAppPending { get; set; }
}

public class CampaignTemplateRowDto
{
    public int TemplateId { get; set; }
    public string Name { get; set; } = "";
    public string AudienceType { get; set; } = "P";
    public string Subject { get; set; } = "";
    public bool IsActive { get; set; }
    public DateTime CreatedDate { get; set; }
    public DateTime? ModifiedDate { get; set; }
    public int Used { get; set; }
}

public class CampaignListResult
{
    public List<CampaignRowDto> Campaigns { get; set; } = [];
    public List<CampaignTemplateRowDto> Templates { get; set; } = [];
}

public class CampaignBranchOption
{
    public int Id { get; set; }
    public string Name { get; set; } = "";
    public bool IsHo { get; set; }
    public string? SenderEmail { get; set; }
    /// <summary>The WhatsApp account the branch sends with (number or name); null = none.</summary>
    public string? WhatsAppSender { get; set; }
    public string? HospitalName { get; set; }
}

public class CampaignOption
{
    public int Id { get; set; }
    public string Name { get; set; } = "";
}

public class CampaignOptionsResult
{
    public List<CampaignBranchOption> Branches { get; set; } = [];
    public List<CampaignOption> Roles { get; set; } = [];
    public List<CampaignOption> Specialities { get; set; } = [];
}

/// <summary>Save a draft, or send now / schedule (the recipients are fixed then).</summary>
public class CampaignSaveRequest
{
    public int CampaignId { get; set; }
    public int CompanyId { get; set; }
    /// <summary>The "send from" branch: its mail settings send the emails.</summary>
    public int BranchId { get; set; }
    public int UserId { get; set; }
    public string Name { get; set; } = "";
    public string AudienceType { get; set; } = "P";
    public int? TemplateId { get; set; }
    public string Subject { get; set; } = "";
    public string DesignJson { get; set; } = "";
    public string HtmlBody { get; set; } = "";
    /// <summary>EMAIL, WHATSAPP or BOTH.</summary>
    public string Channel { get; set; } = "EMAIL";
    /// <summary>The WhatsApp message with {{fields}} (made from the design by EMR.Web).</summary>
    public string? WhatsAppText { get; set; }
    public CampaignAudienceFilter Filter { get; set; } = new();
    public string? BaseUrl { get; set; }
    /// <summary>draft, send or schedule.</summary>
    public string Action { get; set; } = "draft";
    public DateTime? ScheduledAt { get; set; }
    /// <summary>KEEP, SET (Image* below), REMOVE or COPY (the picture of ImageCopyFrom).</summary>
    public string ImageAction { get; set; } = "KEEP";
    public string? ImageFileName { get; set; }
    public string? ImageContentType { get; set; }
    public byte[]? ImageData { get; set; }
    /// <summary>TOP or BOTTOM of the email.</summary>
    public string ImagePlacement { get; set; } = "TOP";
    public int? ImageCopyFrom { get; set; }
}

/// <summary>A campaign's picture (JPEG / PNG).</summary>
public class CampaignImageDto
{
    public int CampaignId { get; set; }
    public string FileName { get; set; } = "";
    public string ContentType { get; set; } = "";
    public byte[] Data { get; set; } = [];
    public int SizeBytes { get; set; }
    public string Placement { get; set; } = "TOP";
    public string? MediaUrl { get; set; }
    public DateTime? MediaUrlAt { get; set; }
}

public class CampaignMediaRequest
{
    public string? MediaUrl { get; set; }
}

public class CampaignSaveResult
{
    public int CampaignId { get; set; }
    public int Queued { get; set; }
    public int Skipped { get; set; }
}

public class CampaignRecipientDto
{
    public string? Name { get; set; }
    public string? Email { get; set; }
    public string? Phone { get; set; }
    /// <summary>E email, W WhatsApp.</summary>
    public string Channel { get; set; } = "E";
    public string Status { get; set; } = "P";
    public string? Message { get; set; }
    public DateTime? SentAt { get; set; }
    public int Attempts { get; set; }
}

public class CampaignActionRequest
{
    public int CampaignId { get; set; }
    public int CompanyId { get; set; }
    public int UserId { get; set; }
    /// <summary>CANCEL, RETRY or DELETE.</summary>
    public string Action { get; set; } = "";
}

public class CampaignTemplateDto
{
    public int TemplateId { get; set; }
    public int CompanyId { get; set; }
    public int UserId { get; set; }
    public string Name { get; set; } = "";
    public string AudienceType { get; set; } = "P";
    public string Subject { get; set; } = "";
    public string DesignJson { get; set; } = "";
    public bool IsActive { get; set; } = true;
}

// ── the sender (EMR.Web background service, service token) ──
public class CampaignRunningDto
{
    public int CampaignId { get; set; }
    public int CompanyId { get; set; }
    public int BranchId { get; set; }
    public string AudienceType { get; set; } = "P";
    public string Channel { get; set; } = "EMAIL";
    public string Subject { get; set; } = "";
    public string HtmlBody { get; set; } = "";
    public string? WhatsAppText { get; set; }
    public string? BaseUrl { get; set; }
    public string HospitalName { get; set; } = "";
    public bool HasImage { get; set; }
    public string? ImagePlacement { get; set; }
}

public class CampaignPendingDto
{
    public long RecipientId { get; set; }
    /// <summary>E email, W WhatsApp.</summary>
    public string Channel { get; set; } = "E";
    public string? Email { get; set; }
    public string? Phone { get; set; }
    public string? FieldsJson { get; set; }
}

public class CampaignMarkRequest
{
    public long RecipientId { get; set; }
    /// <summary>S sent, F failed.</summary>
    public string Status { get; set; } = "S";
    public string? Message { get; set; }
}

public class CampaignOptOutRequest
{
    public int CompanyId { get; set; }
    public int? CampaignId { get; set; }
    public string? Email { get; set; }
    /// <summary>Stops campaign WhatsApp messages to this phone (2665).</summary>
    public string? Phone { get; set; }
}
