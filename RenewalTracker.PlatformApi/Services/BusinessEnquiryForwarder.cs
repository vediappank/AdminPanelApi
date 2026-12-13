using System.Net.Http.Json;
using Microsoft.Extensions.DependencyInjection;
using RenewalTracker.Platform.Application.Interfaces;

namespace RenewalTracker.PlatformApi.Services;

/// <summary>
/// Forwards a genuine Bliss Point Group services enquiry (Family Visa, Business Setup, Digital Marketing,
/// Website Development, Travel & Tourism, general contact - anything that is not a Bliss Point CRM
/// product/demo/access request) into Business Panel's own Enquiries screen, so Bliss Point Group's own
/// CRM instance sees it too, not just the Admin Panel Website Leads inbox.
///
/// Calls BusinessPanelApi's api/public/enquiries/{tenantCode} (see BusinessPanelApi/Controllers/
/// PublicEnquiriesController.cs), authenticating with whichever tenant Admin Panel ▸ Settings ▸ Enquiry
/// routing currently designates as the receiver (dbo.PlatformEnquiryRouting, resolved fresh on every
/// call via IEnquirySettingsRepository/usp_PlatformEnquiryRouting_Resolve - not a static config value,
/// so a change made in Admin Panel takes effect immediately, no restart needed) - that tenant's OWN
/// "Website Form" key, the same self-service key any tenant generates from Business Panel > Enquiry
/// Sources, never a platform-wide secret. If nothing is configured yet, or the resolved tenant's
/// entitlement for this channel is off, this quietly no-ops (logged once).
///
/// Best-effort only: called from WebLeadNotifier.EnquiryReceivedAsync via RunInBackground, after the
/// website lead is already saved and the visitor already has their "thank you". A failure here is logged
/// and otherwise invisible - it must never affect anything the website visitor sees.
/// </summary>
public class BusinessEnquiryForwarder
{
    private readonly HttpClient _client;
    // IEnquirySettingsRepository is Scoped, but this class is a typed HttpClient owned by WebLeadNotifier,
    // which is a Singleton - taking the Scoped repository directly in the constructor would make the DI
    // container try to build it from the root provider and throw "Cannot resolve scoped service ... from
    // root provider." Instead we take IServiceScopeFactory (safe for a Singleton to hold) and open a short
    // scope per call, just to resolve IEnquirySettingsRepository fresh for that one routing lookup.
    private readonly IServiceScopeFactory _scopeFactory;
    private readonly ILogger<BusinessEnquiryForwarder> _logger;
    private bool _loggedMissingConfig;

    public BusinessEnquiryForwarder(HttpClient client, IServiceScopeFactory scopeFactory, ILogger<BusinessEnquiryForwarder> logger)
    {
        _client = client;
        _scopeFactory = scopeFactory;
        _logger = logger;
    }

    public async Task ForwardAsync(string referenceNo, string name, string mobile, string? email,
        string? enquirySubSource, string? notes, CancellationToken ct = default, string? serviceInterest = null)
    {
        using var scope = _scopeFactory.CreateScope();
        var settings = scope.ServiceProvider.GetRequiredService<IEnquirySettingsRepository>();
        var route = await settings.ResolveRoutingAsync("WebsiteForm", ct);
        if (string.IsNullOrWhiteSpace(route.TenantCode) || string.IsNullOrWhiteSpace(route.ApiKey))
        {
            if (!_loggedMissingConfig)
            {
                _logger.LogInformation("BusinessEnquiryForwarder: Enquiry routing is not configured yet (Admin Panel > Settings > " +
                    "Enquiry routing) - forwarding to Business Panel is skipped until a receiving tenant and Website Form key are set.");
                _loggedMissingConfig = true;
            }
            return;
        }
        if (!route.IsAllowed)
        {
            _logger.LogInformation("BusinessEnquiryForwarder: the Website Form channel is not enabled for tenant {TenantCode} - skipping {Reference}.",
                route.TenantCode, referenceNo);
            return;
        }

        var body = new { Name = name, Mobile = mobile, Email = email, EnquirySubSource = enquirySubSource, Notes = notes, ServiceInterest = serviceInterest };
        var request = new HttpRequestMessage(HttpMethod.Post, $"api/public/enquiries/{Uri.EscapeDataString(route.TenantCode)}")
        {
            Content = JsonContent.Create(body),
        };
        request.Headers.Add("X-Enquiry-Api-Key", route.ApiKey);

        var response = await _client.SendAsync(request, ct);
        if (!response.IsSuccessStatusCode)
        {
            var responseBody = await response.Content.ReadAsStringAsync(ct);
            _logger.LogWarning("BusinessEnquiryForwarder: Business Panel rejected {Reference}: {Status} {Body}",
                referenceNo, response.StatusCode, responseBody);
            return;
        }

        _logger.LogInformation("BusinessEnquiryForwarder: {Reference} forwarded to Business Panel.", referenceNo);
    }
}
