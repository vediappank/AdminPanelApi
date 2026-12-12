using Microsoft.AspNetCore.Mvc;
using RenewalTracker.Platform.Application.DTOs.EnquirySettings;
using RenewalTracker.Platform.Application.Interfaces;
using RenewalTracker.PlatformApi.Filters;

namespace RenewalTracker.PlatformApi.Controllers;

/// <summary>
/// Settings ▸ Enquiry routing - which ONE tenant's Business Panel receives the enquiries from Bliss
/// Point Group's own public website (blisspointworld.com) and chat assistant (Blissy Assist), and that
/// tenant's own Website Form / Website Chat keys (generated from ITS OWN Business Panel > Enquiry
/// Sources screen and pasted here once). Read by AdminPanelApi's own BusinessEnquiryForwarder
/// (WebLeadNotifier) and by ChatBotApi's BusinessEnquiryForwarder (usp_PlatformEnquiryRouting_Resolve) -
/// see DatabaseScripts/EnquirySettings_SuperAdminPanel.sql and claude/enquiries-design.md.
/// Surfaced from a tenant's Control Center ▸ Enquiries tab rather than its own standalone page, since
/// setting it only makes sense from the one tenant being designated as the receiver.
/// </summary>
[ApiController]
[Route("api/platform/settings/enquiry-routing")]
[RequirePlatformModule("TENANTS_LIST", "TENANT_MODULES")]
[WebLeadExceptionFilter]
public class PlatformEnquiryRoutingController : ControllerBase
{
    private readonly IEnquirySettingsRepository _repo;
    private readonly ICurrentPlatformUserService _currentUser;

    public PlatformEnquiryRoutingController(IEnquirySettingsRepository repo, ICurrentPlatformUserService currentUser)
    {
        _repo = repo;
        _currentUser = currentUser;
    }

    private string Me => string.IsNullOrWhiteSpace(_currentUser.Email) ? $"user#{_currentUser.PlatformUserId}" : _currentUser.Email;

    [HttpGet]
    public async Task<ActionResult<PlatformEnquiryRoutingDto>> Get(CancellationToken ct) =>
        Ok(await _repo.GetRoutingAsync(ct));

    /// <summary>Leave a key out (null) to keep it as-is; send an empty string to clear it.</summary>
    [HttpPut]
    public async Task<ActionResult<PlatformEnquiryRoutingDto>> Save([FromBody] PlatformEnquiryRoutingSaveRequest request, CancellationToken ct) =>
        Ok(await _repo.SaveRoutingAsync(request, Me, ct));
}
