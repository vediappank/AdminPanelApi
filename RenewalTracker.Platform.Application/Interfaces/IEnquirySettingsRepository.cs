using RenewalTracker.Platform.Application.DTOs.EnquirySettings;

namespace RenewalTracker.Platform.Application.Interfaces;

/// <summary>
/// Enquiries admin settings (dbo.TenantEnquirySettings, dbo.PlatformEnquiryRouting) - see
/// DatabaseScripts/EnquirySettings_SuperAdminPanel.sql and claude/enquiries-design.md.
/// Dapper over dbo.usp_TenantEnquirySettings_* / dbo.usp_PlatformEnquiryRouting_*.
/// </summary>
public interface IEnquirySettingsRepository
{
    /// <summary>A tenant with no saved row yet reads back as fully enabled.</summary>
    Task<TenantEnquirySettingsDto> GetTenantSettingsAsync(int tenantId, CancellationToken ct = default);

    /// <summary>Throws WebLeadException(404) if the tenant does not exist.</summary>
    Task<TenantEnquirySettingsDto> SaveTenantSettingsAsync(int tenantId, TenantEnquirySettingsSaveRequest request, string changedBy, CancellationToken ct = default);

    Task<PlatformEnquiryRoutingDto> GetRoutingAsync(CancellationToken ct = default);

    /// <summary>Null fields are left unchanged; an empty string clears that key. Throws
    /// WebLeadException(404) if a TenantCode is given that does not exist.</summary>
    Task<PlatformEnquiryRoutingDto> SaveRoutingAsync(PlatformEnquiryRoutingSaveRequest request, string changedBy, CancellationToken ct = default);

    /// <summary>For a forwarder, not the admin screen: which tenant + key to use for one channel
    /// ("WebsiteForm" or "WebsiteChat"), and whether that tenant is currently allowed to use it.</summary>
    Task<EnquiryRoutingResolutionDto> ResolveRoutingAsync(string channel, CancellationToken ct = default);
}
