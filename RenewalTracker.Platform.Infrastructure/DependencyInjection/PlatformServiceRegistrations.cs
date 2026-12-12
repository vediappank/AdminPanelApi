using Microsoft.Extensions.DependencyInjection;
using RenewalTracker.Platform.Application.Interfaces;
using RenewalTracker.Platform.Infrastructure.Auth;
using RenewalTracker.Platform.Infrastructure.Repositories;
using RenewalTracker.Platform.Infrastructure.Services;

namespace RenewalTracker.Platform.Infrastructure.DependencyInjection;

/// <summary>
/// Registers the platform-operator identity system used by the Platform
/// Panel (platform-admin-ui) - entirely separate from RenewalTracker.Api's
/// tenant-user services (ICurrentUserService/IJwtTokenService/IAuthService),
/// which this project has no reference to at all. See PlatformUser,
/// AppClaimTypes.PlatformUserId, and RequirePlatformAuthAttribute.
/// </summary>
public static class PlatformServiceRegistrations
{
    public static void Register(IServiceCollection services)
    {
        services.AddScoped<ICurrentPlatformUserService, PlatformCurrentUserService>();
        services.AddScoped<IPlatformJwtTokenService, PlatformJwtTokenService>();
        services.AddScoped<IPlatformAuthService, PlatformAuthService>();
        services.AddScoped<IPlatformUserAdminService, PlatformUserAdminService>();
        // one e-mail / one mobile per tenant contact and platform user
        services.AddScoped<IPlatformContactUniquenessService, PlatformContactUniquenessService>();

        // Website Leads - Dapper over the dbo.usp_Web* stored procedures.
        services.AddScoped<IWebLeadRepository, WebLeadRepository>();

        // Website Settings - social links etc. the website reads at runtime (dbo.usp_WebSetting_*).
        services.AddScoped<IWebSettingRepository, WebSettingRepository>();

        // Website Blog - posts and categories shown on the website (dbo.BlogPost / dbo.BlogCategory).
        services.AddScoped<IBlogRepository, BlogRepository>();

        // Website chatbot questions and answers (dbo.WebsiteChatbotQa).
        services.AddScoped<IChatbotQaRepository, ChatbotQaRepository>();

        // Enquiries admin settings - per-tenant entitlements + the shared website/chat routing setting
        // (dbo.TenantEnquirySettings / dbo.PlatformEnquiryRouting).
        services.AddScoped<IEnquirySettingsRepository, EnquirySettingsRepository>();
    }
}
