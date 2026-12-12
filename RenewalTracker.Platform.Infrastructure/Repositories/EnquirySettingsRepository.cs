using System.Data;
using Dapper;
using Microsoft.Data.SqlClient;
using Microsoft.Extensions.Configuration;
using RenewalTracker.Platform.Application.DTOs.EnquirySettings;
using RenewalTracker.Platform.Application.Interfaces;

namespace RenewalTracker.Platform.Infrastructure.Repositories;

/// <summary>Dapper over dbo.usp_TenantEnquirySettings_* / dbo.usp_PlatformEnquiryRouting_* - same
/// "DefaultConnection" (SuperAdminPanel) as WebSettingRepository/WebLeadRepository.</summary>
public class EnquirySettingsRepository : IEnquirySettingsRepository
{
    private const int CommandTimeoutSeconds = 30;
    private readonly string _connectionString;

    public EnquirySettingsRepository(IConfiguration configuration)
    {
        _connectionString = configuration.GetConnectionString("DefaultConnection")
            ?? throw new InvalidOperationException("Connection string 'DefaultConnection' is not configured.");
    }

    public async Task<TenantEnquirySettingsDto> GetTenantSettingsAsync(int tenantId, CancellationToken ct = default)
    {
        await using var cn = new SqlConnection(_connectionString);
        return await cn.QuerySingleAsync<TenantEnquirySettingsDto>(new CommandDefinition("dbo.usp_TenantEnquirySettings_Get",
            new { TenantId = tenantId }, commandType: CommandType.StoredProcedure, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
    }

    public async Task<TenantEnquirySettingsDto> SaveTenantSettingsAsync(int tenantId, TenantEnquirySettingsSaveRequest request, string changedBy, CancellationToken ct = default)
    {
        await using var cn = new SqlConnection(_connectionString);
        try
        {
            return await cn.QuerySingleAsync<TenantEnquirySettingsDto>(new CommandDefinition("dbo.usp_TenantEnquirySettings_Save", new
            {
                TenantId = tenantId,
                request.EnquiriesEnabled,
                request.WebsiteFormEnabled,
                request.WebsiteChatEnabled,
                request.FacebookEnabled,
                request.WhatsAppEnabled,
                request.LinkedInEnabled,
                ChangedBy = changedBy.Length > 100 ? changedBy[..100] : changedBy,
            }, commandType: CommandType.StoredProcedure, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
        }
        catch (SqlException ex) when (ex.Number >= 50000)
        {
            throw new WebLeadException(ex.Number == 50404 ? 404 : 400, ex.Message, ex);
        }
    }

    public async Task<PlatformEnquiryRoutingDto> GetRoutingAsync(CancellationToken ct = default)
    {
        await using var cn = new SqlConnection(_connectionString);
        return await cn.QuerySingleAsync<PlatformEnquiryRoutingDto>(new CommandDefinition("dbo.usp_PlatformEnquiryRouting_Get",
            commandType: CommandType.StoredProcedure, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
    }

    public async Task<PlatformEnquiryRoutingDto> SaveRoutingAsync(PlatformEnquiryRoutingSaveRequest request, string changedBy, CancellationToken ct = default)
    {
        await using var cn = new SqlConnection(_connectionString);
        try
        {
            return await cn.QuerySingleAsync<PlatformEnquiryRoutingDto>(new CommandDefinition("dbo.usp_PlatformEnquiryRouting_Save", new
            {
                TenantCode = string.IsNullOrWhiteSpace(request.TenantCode) ? null : request.TenantCode.Trim(),
                request.WebsiteFormApiKey,
                request.WebsiteChatApiKey,
                ChangedBy = changedBy.Length > 100 ? changedBy[..100] : changedBy,
            }, commandType: CommandType.StoredProcedure, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
        }
        catch (SqlException ex) when (ex.Number >= 50000)
        {
            throw new WebLeadException(ex.Number == 50404 ? 404 : 400, ex.Message, ex);
        }
    }

    public async Task<EnquiryRoutingResolutionDto> ResolveRoutingAsync(string channel, CancellationToken ct = default)
    {
        await using var cn = new SqlConnection(_connectionString);
        return await cn.QuerySingleAsync<EnquiryRoutingResolutionDto>(new CommandDefinition("dbo.usp_PlatformEnquiryRouting_Resolve",
            new { Channel = channel }, commandType: CommandType.StoredProcedure, commandTimeout: CommandTimeoutSeconds, cancellationToken: ct));
    }
}
