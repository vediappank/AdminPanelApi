namespace RenewalTracker.Platform.Application.DTOs.EnquirySettings;

/// <summary>One tenant's Enquiries entitlements (dbo.TenantEnquirySettings) - what Admin Panel allows
/// that tenant's Business Panel to use. A tenant with no row yet reads as fully enabled (see
/// usp_TenantEnquirySettings_Get) - existing tenants are never silently cut off by adding this feature.</summary>
public class TenantEnquirySettingsDto
{
    public int TenantId { get; set; }
    public bool EnquiriesEnabled { get; set; }
    public bool WebsiteFormEnabled { get; set; }
    public bool WebsiteChatEnabled { get; set; }
    public bool FacebookEnabled { get; set; }
    public bool WhatsAppEnabled { get; set; }
    public bool LinkedInEnabled { get; set; }
    public DateTime? ModifiedDate { get; set; }
    public string? ModifiedBy { get; set; }
}

/// <summary>PUT api/platform/tenants/{tenantId}/enquiry-settings.</summary>
public class TenantEnquirySettingsSaveRequest
{
    public bool EnquiriesEnabled { get; set; } = true;
    public bool WebsiteFormEnabled { get; set; } = true;
    public bool WebsiteChatEnabled { get; set; } = true;
    public bool FacebookEnabled { get; set; } = true;
    public bool WhatsAppEnabled { get; set; } = true;
    public bool LinkedInEnabled { get; set; } = true;
}

/// <summary>Where Bliss Point Group's own public website + chat assistant forward their enquiries
/// (dbo.PlatformEnquiryRouting - a single row). Keys are never echoed back in plaintext once saved -
/// only whether one is set.</summary>
public class PlatformEnquiryRoutingDto
{
    public string? TenantCode { get; set; }
    public string? TenantName { get; set; }
    public bool HasWebsiteFormKey { get; set; }
    public bool HasWebsiteChatKey { get; set; }
    public DateTime? ModifiedDate { get; set; }
    public string? ModifiedBy { get; set; }
}

/// <summary>PUT api/platform/settings/enquiry-routing. Leave a key null to keep it unchanged; send an
/// empty string to clear it.</summary>
public class PlatformEnquiryRoutingSaveRequest
{
    public string? TenantCode { get; set; }
    public string? WebsiteFormApiKey { get; set; }
    public string? WebsiteChatApiKey { get; set; }
}

/// <summary>Result of usp_PlatformEnquiryRouting_Resolve - what a forwarder (AdminPanelApi's own
/// BusinessEnquiryForwarder, ChatBotApi's) needs to call BusinessPanelApi's public enquiries endpoint,
/// or to know it should quietly skip forwarding.</summary>
public class EnquiryRoutingResolutionDto
{
    public string? TenantCode { get; set; }
    public string? ApiKey { get; set; }
    public bool IsAllowed { get; set; }
}
