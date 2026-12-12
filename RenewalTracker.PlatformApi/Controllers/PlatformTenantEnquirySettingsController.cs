using Microsoft.AspNetCore.Mvc;
using RenewalTracker.Platform.Application.DTOs.EnquirySettings;
using RenewalTracker.Platform.Application.Interfaces;
using RenewalTracker.PlatformApi.Filters;

namespace RenewalTracker.PlatformApi.Controllers;

/// <summary>
/// Tenants ▸ a tenant's Control Center ▸ Enquiries tab - which Enquiry channels Admin Panel allows
/// this tenant's Business Panel to use (dbo.TenantEnquirySettings). Read by BusinessPanelApi itself
/// (EnquirySourceKeysController/PublicEnquiriesController, via the same SuperAdminPanel connection its
/// TenantDirectory already uses) to actually gate Generate/forward - these are not just a display.
/// See DatabaseScripts/EnquirySettings_SuperAdminPanel.sql and claude/enquiries-design.md.
/// Gated the same as the Tenant Module screen (TENANTS_LIST or TENANT_MODULES).
/// </summary>
[ApiController]
[Route("api/platform/tenants/{tenantId:int}/enquiry-settings")]
[RequirePlatformModule("TENANTS_LIST", "TENANT_MODULES")]
[WebLeadExceptionFilter]
public class PlatformTenantEnquirySettingsController : ControllerBase
{
    private readonly IEnquirySettingsRepository _repo;
    private readonly ICurrentPlatformUserService _currentUser;

    public PlatformTenantEnquirySettingsController(IEnquirySettingsRepository repo, ICurrentPlatformUserService currentUser)
    {
        _repo = repo;
        _currentUser = currentUser;
    }

    private string Me => string.IsNullOrWhiteSpace(_currentUser.Email) ? $"user#{_currentUser.PlatformUserId}" : _currentUser.Email;

    [HttpGet]
    public async Task<ActionResult<TenantEnquirySettingsDto>> Get(int tenantId, CancellationToken ct) =>
        Ok(await _repo.GetTenantSettingsAsync(tenantId, ct));

    [HttpPut]
    public async Task<ActionResult<TenantEnquirySettingsDto>> Save(int tenantId, [FromBody] TenantEnquirySettingsSaveRequest request, CancellationToken ct) =>
        Ok(await _repo.SaveTenantSettingsAsync(tenantId, request, Me, ct));
}
