using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using RenewalTracker.Platform.Application.Interfaces;
using RenewalTracker.Platform.Domain.Entities;
using RenewalTracker.Platform.Infrastructure.Data;
using RenewalTracker.Platform.Infrastructure.Services;
using RenewalTracker.PlatformApi.Filters;
using RenewalTracker.PlatformApi.Services;

namespace RenewalTracker.PlatformApi.Controllers;

/// <summary>
/// Tenant Control Center - the tenant's own database (dbo.TenantDatabases, kept up to date
/// automatically by TenantDatabaseService) plus the database on/off switch and the
/// maintenance buttons. Admin role / owner actions live on the Business side and are not
/// served here yet.
///   GET  api/platform/tenants/{id}/control
///   PUT  api/platform/tenants/{id}/database/enabled   { enabled }
///   POST api/platform/tenants/{id}/database/migrate | seed | backup
///   GET  api/platform/tenants/{id}/database/progress   (tables, master data and scripts: done / not done)
///   POST api/platform/tenants/{id}/database/verify     (operator confirms - provisioning complete)
///   PUT  api/platform/tenants/{id}/database/options    { databaseMode, databaseName, dbUser, dbPassword, runNow }  (Automatic / Manual)
///   GET  api/platform/tenants/database-defaults?tenantCode=   (Provision tenant form: default mode, suggested name, SQL login)
///   GET  api/platform/tenants/{id}/branding           company name + logo the Business Panel shows after login
///   PUT  api/platform/tenants/{id}/branding           { companyName, logoDataUrl }
/// </summary>
[ApiController]
[Route("api/platform/tenants/{tenantId:int}")]
[RequirePlatformModule("TENANTS_LIST", "TENANT_MODULES", "TENANT_MODULE_CATALOG")]
public class PlatformTenantControlController : ControllerBase
{
    private readonly PlatformDbContext _db;
    private readonly ITenantDatabaseService _databases;
    private readonly ICurrentPlatformUserService _currentUser;
    private readonly ILogger<PlatformTenantControlController> _logger;

    public PlatformTenantControlController(PlatformDbContext db, ITenantDatabaseService databases, ICurrentPlatformUserService currentUser,
        ILogger<PlatformTenantControlController> logger)
    {
        _db = db;
        _databases = databases;
        _currentUser = currentUser;
        _logger = logger;
    }

    public class TenantControlDto
    {
        public int TenantId { get; set; }
        public string? DatabaseName { get; set; }
        /// <summary>"Automatic" (the API creates the database) or "Manual" (created by you, e.g. in Plesk).</summary>
        public string? DatabaseMode { get; set; }
        /// <summary>True while the database step is not done yet - mode and name can still be changed.</summary>
        public bool CanChangeDatabase { get; set; }
        /// <summary>The SQL login the API uses - in Manual mode it must own the database you create, unless the
        /// database's own user is entered (DbUser).</summary>
        public string? SqlLogin { get; set; }
        /// <summary>Manual mode: the database's own SQL user (e.g. created by Plesk) the apps open it with. Null = SqlLogin.</summary>
        public string? DbUser { get; set; }
        /// <summary>A password is saved for DbUser (the password itself is never sent back).</summary>
        public bool HasDbPassword { get; set; }
        /// <summary>TenantDatabase:CredentialKey is set - a database user's password can be saved.</summary>
        public bool CanStoreDbPassword { get; set; }
        public string? ServerName { get; set; }
        /// <summary>Another SQL Server for this company's database (null = same server as the Admin Panel).</summary>
        public string? DbServer { get; set; }
        /// <summary>The Admin Panel's own SQL Server, shown as "Same server as the Admin Panel".</summary>
        public string? AdminServer { get; set; }
        /// <summary>Branch filter on / off (null = not set up yet or unknown), whether the database user may turn it on, branches.</summary>
        public bool? BranchFilterOn { get; set; }
        public bool? BranchFilterOwner { get; set; }
        public int? BranchCount { get; set; }
        public string? SchemaVersion { get; set; }
        public string? SeedVersion { get; set; }
        public DateTime? LastBackupDate { get; set; }
        public DateTime? DatabaseCreatedDate { get; set; }
        public bool IsDatabaseEnabled { get; set; }
        public int? ProvisioningStep { get; set; }
        /// <summary>Set only when the last run stopped with an error (Status = Failed).</summary>
        public string? ProvisioningError { get; set; }
        /// <summary>The last run finished, but reported something to check (e.g. a changed script, a missing master-data table).</summary>
        public string? ProvisioningWarning { get; set; }
        /// <summary>True while the background worker is building / updating the database (Pending or Running).</summary>
        public bool IsProvisioning { get; set; }
        /// <summary>True when the database is ready but no owner login was entered (tenants created before this) -
        /// use Complete provisioning to enter one.</summary>
        public bool OwnerMissing { get; set; }
        public string? OwnerFullName { get; set; }
        public string? OwnerEmail { get; set; }
        /// <summary>Every step done - waiting for the operator's Verify.</summary>
        public bool AwaitingVerification { get; set; }
        public DateTime? VerifiedDate { get; set; }
        public string? VerifiedBy { get; set; }
        /// <summary>Tenant row created (date and time).</summary>
        public DateTime? TenantCreatedDate { get; set; }
        /// <summary>Start / finish time of each step, 0..7.</summary>
        public List<TenantProvisioningStepInfo> Steps { get; set; } = new();
    }

    public class SetEnabledRequest
    {
        public bool Enabled { get; set; }
    }

    public class SetDatabaseOptionsRequest
    {
        public string? DatabaseMode { get; set; }
        public string? DatabaseName { get; set; }
        /// <summary>Manual: the database's own SQL user. Null = keep, "" = none (use the API's login).</summary>
        public string? DbUser { get; set; }
        /// <summary>Its password - empty = keep the saved one (same user). Stored encrypted.</summary>
        public string? DbPassword { get; set; }
        /// <summary>Manual: SQL Server of the database when it is not the Admin Panel's. Null = keep, "" = same server.</summary>
        public string? DbServer { get; set; }
        /// <summary>True = start provisioning straight away with the new choice (Run again).</summary>
        public bool RunNow { get; set; }
    }

    public class SetBrandingRequest
    {
        /// <summary>Shown in the Business Panel header. Empty = the tenant's name.</summary>
        public string? CompanyName { get; set; }
        /// <summary>Logo as a data URL (data:image/png;base64,...), max 300 KB. Empty = no logo (Bliss Point logo shown).</summary>
        public string? LogoDataUrl { get; set; }
        /// <summary>PDF template per document: classic / modern / elegant / minimal. Null = keep the current one.</summary>
        public string? QuotationTemplate { get; set; }
        public string? InvoiceTemplate { get; set; }
        public string? ReceiptTemplate { get; set; }
    }

    public class BrandingResult
    {
        public bool Success { get; set; }
        public string? Message { get; set; }
        public TenantBranding? Branding { get; set; }
    }

    public class DatabaseActionResult
    {
        public bool Success { get; set; }
        public string? Message { get; set; }
        public TenantControlDto? Control { get; set; }
    }

    public class DatabaseOperationLogEntry
    {
        public string Action { get; set; } = string.Empty;
        public string? Detail { get; set; }
        public bool Success { get; set; }
        public string? Message { get; set; }
        public string? PerformedBy { get; set; }
        public DateTime PerformedDate { get; set; }
    }

    [HttpGet("control")]
    public async Task<ActionResult<TenantControlDto>> Get(int tenantId)
    {
        var control = await LoadAsync(tenantId);
        return control == null ? NotFound(new { message = "Tenant not found." }) : Ok(control);
    }

    [HttpPut("database/enabled")]
    public async Task<ActionResult<TenantControlDto>> SetEnabled(int tenantId, SetEnabledRequest request)
    {
        var tenant = await _db.Tenants.FirstOrDefaultAsync(t => t.TenantId == tenantId);
        if (tenant == null) return NotFound(new { message = "Tenant not found." });

        tenant.IsActive = request.Enabled;
        tenant.ModifiedDate = DateTime.UtcNow;
        var reg = await _db.TenantDatabases.FirstOrDefaultAsync(r => r.TenantId == tenantId);
        if (reg != null)
        {
            reg.IsEnabled = request.Enabled;
            reg.ModifiedDate = DateTime.UtcNow;
        }
        await _db.SaveChangesAsync();
        return Ok(await LoadAsync(tenantId));
    }

    [HttpGet("~/api/platform/tenants/database-defaults")]
    public async Task<ActionResult<TenantDatabaseDefaults>> Defaults([FromQuery] string? tenantCode, CancellationToken ct)
        => Ok(await _databases.GetDatabaseDefaultsAsync(tenantCode, ct));

    /// <summary>Automatic / Manual and the database name - only before the database step is done.</summary>
    [HttpPut("database/options")]
    public async Task<ActionResult<DatabaseActionResult>> SetDatabaseOptions(int tenantId, SetDatabaseOptionsRequest request, CancellationToken ct)
        => await RunAsync(tenantId, "DatabaseOptions", () => _databases.SetDatabaseOptionsAsync(
            tenantId, new TenantDatabaseOptions(request.DatabaseMode, request.DatabaseName, request.DbUser, request.DbPassword, request.DbServer), request.RunNow, ct));

    public class TestConnectionRequest
    {
        public string? DbServer { get; set; }
        public string? DatabaseName { get; set; }
        public string? DbUser { get; set; }
        /// <summary>Empty = the saved password of the same user (existing company only).</summary>
        public string? DbPassword { get; set; }
        /// <summary>Existing company (Complete / Retry provisioning); null on a brand-new company.</summary>
        public int? TenantId { get; set; }
    }

    /// <summary>Turns on the branch filter that was left out because the database user was not the owner.</summary>
    [HttpPost("database/branch-filter")]
    public async Task<ActionResult<DatabaseActionResult>> EnableBranchFilter(int tenantId, CancellationToken ct)
        => await RunAsync(tenantId, "BranchFilter", () => _databases.EnableBranchFilterAsync(tenantId, ct));

    /// <summary>Manual setup: server reachable, user signs in, database opens, user is its owner (db_owner).</summary>
    [HttpPost("~/api/platform/tenants/database-test")]
    public async Task<ActionResult<ConnectionTestResult>> TestConnection([FromBody] TestConnectionRequest request, CancellationToken ct)
        => Ok(await _databases.TestConnectionAsync(request.TenantId,
            new TenantDatabaseOptions("Manual", request.DatabaseName, request.DbUser, request.DbPassword, request.DbServer), ct));

    [HttpGet("branding")]
    public async Task<ActionResult<TenantBranding>> GetBranding(int tenantId, CancellationToken ct)
    {
        if (!await _db.Tenants.AnyAsync(t => t.TenantId == tenantId, ct)) return NotFound(new { message = "Tenant not found." });
        return Ok(await _databases.GetBrandingAsync(tenantId, ct));
    }

    [HttpPut("branding")]
    [RequestSizeLimit(1_000_000)]   // a 300 KB logo is about 400 KB as a data URL
    public async Task<ActionResult<BrandingResult>> SetBranding(int tenantId, SetBrandingRequest request, CancellationToken ct)
    {
        if (!await _db.Tenants.AnyAsync(t => t.TenantId == tenantId, ct)) return NotFound(new { message = "Tenant not found." });
        var result = await _databases.SetBrandingAsync(tenantId, request.CompanyName, request.LogoDataUrl, ct,
            request.QuotationTemplate, request.InvoiceTemplate, request.ReceiptTemplate);
        var body = new BrandingResult { Success = result.Success, Message = result.Message, Branding = await _databases.GetBrandingAsync(tenantId, ct) };
        return result.Success ? Ok(body) : BadRequest(body);
    }

    /// <summary>Default password for new Business Panel users: set or not (the password itself is never sent back).</summary>
    [HttpGet("default-password")]
    public async Task<ActionResult<TenantDefaultPassword>> GetDefaultPassword(int tenantId, CancellationToken ct)
    {
        if (!await _db.Tenants.AnyAsync(t => t.TenantId == tenantId, ct)) return NotFound(new { message = "Tenant not found." });
        return Ok(await _databases.GetDefaultPasswordAsync(tenantId, ct));
    }

    /// <summary>Sets the default password (empty = clear it). Only a hash is stored in the company database.</summary>
    [HttpPut("default-password")]
    public async Task<ActionResult<DefaultPasswordResult>> SetDefaultPassword(int tenantId, SetDefaultPasswordRequest request, CancellationToken ct)
    {
        if (!await _db.Tenants.AnyAsync(t => t.TenantId == tenantId, ct)) return NotFound(new { message = "Tenant not found." });
        var result = await _databases.SetDefaultPasswordAsync(tenantId, request.Password, ct);
        var body = new DefaultPasswordResult { Success = result.Success, Message = result.Message, Status = await _databases.GetDefaultPasswordAsync(tenantId, ct) };
        return result.Success ? Ok(body) : BadRequest(body);
    }

    public sealed class SetDefaultPasswordRequest { public string? Password { get; set; } }
    public sealed class DefaultPasswordResult
    {
        public bool Success { get; set; }
        public string Message { get; set; } = string.Empty;
        public TenantDefaultPassword? Status { get; set; }
    }

    /// <summary>Tenants list: company name + whether a logo is set, for every tenant (logos via GET .../{id}/logo).</summary>
    [HttpGet("~/api/platform/tenants/branding-summary")]
    public async Task<ActionResult<List<TenantBrandingSummary>>> BrandingSummary(CancellationToken ct)
        => Ok(await _databases.GetBrandingSummaryAsync(ct));

    /// <summary>Sample PDF of a template with this tenant's name and logo - Control Center template picker preview.</summary>
    [HttpGet("branding/preview")]
    public async Task<IActionResult> PreviewTemplate(int tenantId, [FromQuery] string? template, [FromQuery] string? document, CancellationToken ct)
    {
        var branding = await _databases.GetBrandingAsync(tenantId, ct);
        var name = string.IsNullOrWhiteSpace(branding.CompanyName) ? branding.DefaultName : branding.CompanyName;
        var pdf = TemplatePreview.Build(DocumentTemplates.Normalize(template), document, name ?? "Company", branding.LogoDataUrl);
        Response.Headers.ContentDisposition = "inline; filename=\"template-preview.pdf\"";
        return File(pdf, "application/pdf");
    }

    [HttpGet("database/progress")]
    public async Task<ActionResult<TenantDatabaseProgress>> Progress(int tenantId, CancellationToken ct)
    {
        var progress = await _databases.GetProgressAsync(tenantId, ct);
        return progress == null ? NotFound(new { message = "Tenant not found." }) : Ok(progress);
    }

    [HttpPost("database/verify")]
    public async Task<ActionResult<DatabaseActionResult>> Verify(int tenantId, CancellationToken ct)
    {
        var by = _currentUser.IsAuthenticated ? _currentUser.Email : null;
        return await RunAsync(tenantId, "Verify", () => _databases.VerifyAsync(tenantId, by, ct));
    }

    [HttpPost("database/migrate")]
    public async Task<ActionResult<DatabaseActionResult>> Migrate(int tenantId, CancellationToken ct)
        => await RunAsync(tenantId, "Migrate", () => _databases.EnsureUpToDateAsync(tenantId, ct));

    [HttpPost("database/seed")]
    public async Task<ActionResult<DatabaseActionResult>> Seed(int tenantId, CancellationToken ct)
        => await RunAsync(tenantId, "Seed", () => _databases.ReseedAsync(tenantId, ct));

    /// <summary>Manual override shown next to a script in the Provisioning details ▸ Scripts tab: runs that one
    /// named script now, whatever its current status (Applied / Changed / Pending) says. kind/name are matched
    /// against the files actually on disk under TenantDatabase/{kind}/ - never arbitrary SQL from the request.</summary>
    [HttpPost("database/scripts/{kind}/{name}/run")]
    public async Task<ActionResult<DatabaseActionResult>> RunScript(int tenantId, string kind, string name, CancellationToken ct)
        => await RunAsync(tenantId, "RunScript", () => _databases.RunScriptAsync(tenantId, kind, name, ct), detail: $"{kind}/{name}");

    [HttpPost("database/backup")]
    public async Task<ActionResult<DatabaseActionResult>> Backup(int tenantId, CancellationToken ct)
        => await RunAsync(tenantId, "Backup", () => _databases.BackupAsync(tenantId, ct));

    public class ConfirmRequest
    {
        /// <summary>Must equal the database name (reset) or the company code (delete) - typed by the operator.</summary>
        public string? Confirm { get; set; }
    }

    /// <summary>Failed / unfinished setup only: drops the company's database (and the login the API made for it) and
    /// clears the setup records, so the database can be set up again from step 1. Typed confirmation required.</summary>
    [HttpPost("database/delete")]
    public async Task<ActionResult<DatabaseActionResult>> DeleteDatabase(int tenantId, [FromBody] ConfirmRequest body, CancellationToken ct)
    {
        var reg = await _db.TenantDatabases.AsNoTracking().FirstOrDefaultAsync(r => r.TenantId == tenantId, ct);
        if (reg != null && !string.Equals(body?.Confirm?.Trim(), reg.DatabaseName, StringComparison.OrdinalIgnoreCase))
            return BadRequest(new { message = $"Type the database name ({reg.DatabaseName}) to confirm." });
        return await RunAsync(tenantId, "DeleteDatabase", () => _databases.ResetDatabaseAsync(tenantId, dropDatabase: true, ct), detail: reg?.DatabaseName);
    }

    /// <summary>Failed / unfinished setup only: clears the setup records without touching the database, so Automatic /
    /// Manual and the database details can be chosen again.</summary>
    [HttpPost("database/reconfigure")]
    public async Task<ActionResult<DatabaseActionResult>> Reconfigure(int tenantId, CancellationToken ct)
        => await RunAsync(tenantId, "Reconfigure", () => _databases.ResetDatabaseAsync(tenantId, dropDatabase: false, ct));

    /// <summary>Deletes the company, every record that belongs to it and its database. Typed company code required.</summary>
    [HttpDelete("")]
    public async Task<ActionResult<object>> DeleteTenant(int tenantId, [FromBody] ConfirmRequest body, CancellationToken ct)
    {
        var tenant = await _db.Tenants.AsNoTracking().FirstOrDefaultAsync(t => t.TenantId == tenantId, ct);
        if (tenant == null) return NotFound(new { message = "Tenant not found." });
        if (!string.Equals(body?.Confirm?.Trim(), tenant.TenantCode, StringComparison.OrdinalIgnoreCase))
            return BadRequest(new { message = $"Type the company code ({tenant.TenantCode}) to confirm." });

        var result = await _databases.DeleteTenantAsync(tenantId, ct);
        _db.ChangeTracker.Clear();
        // The log row keeps the company id after the company is gone - it is the record of who deleted it.
        await LogOperationAsync(tenantId, "DeleteTenant", $"{tenant.TenantCode} - {tenant.TenantName}", result.Success, result.Message);
        _logger.LogWarning("Tenant {TenantId} ({Code}) delete by {User}: {Ok} {Message}", tenantId, tenant.TenantCode,
            _currentUser.IsAuthenticated ? _currentUser.Email : "?", result.Success, result.Message);
        return result.Success ? Ok(new { success = true, message = result.Message }) : BadRequest(new { success = false, message = result.Message });
    }

    /// <summary>History of Migrate/Seed/Backup/Verify/RunScript/DatabaseOptions actions on this tenant's
    /// database - newest first - so an operator can see what happened and when, across app restarts.</summary>
    [HttpGet("database/operation-log")]
    public async Task<ActionResult<List<DatabaseOperationLogEntry>>> OperationLog(int tenantId, CancellationToken ct)
    {
        if (!await _db.Tenants.AnyAsync(t => t.TenantId == tenantId, ct)) return NotFound(new { message = "Tenant not found." });
        var rows = await _db.TenantDatabaseOperationLogs.AsNoTracking()
            .Where(l => l.TenantId == tenantId)
            .OrderByDescending(l => l.PerformedDate)
            .Take(200)
            .Select(l => new DatabaseOperationLogEntry
            {
                Action = l.Action, Detail = l.Detail, Success = l.Success,
                Message = l.Message, PerformedBy = l.PerformedBy, PerformedDate = l.PerformedDate,
            })
            .ToListAsync(ct);
        return Ok(rows);
    }

    private async Task<ActionResult<DatabaseActionResult>> RunAsync(int tenantId, string action, Func<Task<TenantDatabaseRunResult>> run, string? detail = null)
    {
        if (!await _db.Tenants.AnyAsync(t => t.TenantId == tenantId)) return NotFound(new { message = "Tenant not found." });
        var result = await run();
        _db.ChangeTracker.Clear();
        await LogOperationAsync(tenantId, action, detail, result.Success, result.Message);
        var body = new DatabaseActionResult { Success = result.Success, Message = result.Message, Control = await LoadAsync(tenantId) };
        return result.Success ? Ok(body) : BadRequest(body);
    }

    /// <summary>Best-effort: a logging failure must never hide the real result of the action that just ran.</summary>
    private async Task LogOperationAsync(int tenantId, string action, string? detail, bool success, string? message)
    {
        try
        {
            _db.TenantDatabaseOperationLogs.Add(new TenantDatabaseOperationLog
            {
                TenantId = tenantId,
                Action = action,
                Detail = detail,
                Success = success,
                Message = message,
                PerformedBy = _currentUser.IsAuthenticated ? _currentUser.Email : null,
                PerformedDate = DateTime.UtcNow,
            });
            await _db.SaveChangesAsync(default);
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Could not write a TenantDatabaseOperationLogs row for tenant {TenantId}, action {Action}", tenantId, action);
        }
    }

    private async Task<TenantControlDto?> LoadAsync(int tenantId)
    {
        var tenant = await _db.Tenants.AsNoTracking().FirstOrDefaultAsync(t => t.TenantId == tenantId);
        if (tenant == null) return null;
        TenantDatabase? reg = null;
        try
        {
            reg = await _db.TenantDatabases.AsNoTracking().FirstOrDefaultAsync(r => r.TenantId == tenantId);
        }
        catch (Microsoft.Data.SqlClient.SqlException)
        {
            // dbo.TenantDatabases not created yet - the background worker creates it on its first run.
        }
        var defaults = await _databases.GetDatabaseDefaultsAsync(tenant.TenantCode);
        var filter = reg == null ? null : await _databases.GetBranchFilterStatusAsync(tenantId);
        return new TenantControlDto
        {
            TenantId = tenantId,
            DatabaseName = reg?.DatabaseName ?? defaults.SuggestedDatabaseName,
            DatabaseMode = reg?.DatabaseMode ?? defaults.DefaultMode,
            CanChangeDatabase = defaults.Enabled && (reg == null || (reg.ProvisioningStep <= TenantDatabaseService.StepDatabase && reg.Status != "Running")),
            SqlLogin = defaults.SqlLogin,
            DbUser = reg?.DatabaseMode == TenantDatabaseModes.Manual ? reg.DbUser : null,
            HasDbPassword = reg?.DatabaseMode == TenantDatabaseModes.Manual && !string.IsNullOrEmpty(reg.DbPassword),
            CanStoreDbPassword = defaults.CanStoreDbPassword,
            ServerName = reg?.ServerName,
            DbServer = reg?.DbServer,
            BranchFilterOn = filter?.On,
            BranchFilterOwner = filter?.Owner,
            BranchCount = filter?.Branches,
            AdminServer = defaults.AdminServer,
            SchemaVersion = reg?.SchemaVersion,
            SeedVersion = reg?.SeedVersion,
            LastBackupDate = reg?.LastBackupDate,
            DatabaseCreatedDate = reg != null && reg.ProvisioningStep > TenantDatabaseService.StepDatabase ? reg.CreatedDate : null,
            IsDatabaseEnabled = reg?.IsEnabled ?? tenant.IsActive,
            ProvisioningStep = reg?.ProvisioningStep ?? 0,
            // LastError also carries the warnings of a run that finished - those are not a failure.
            ProvisioningError = reg?.Status == "Failed" ? (string.IsNullOrEmpty(reg.LastError) ? "Provisioning failed." : reg.LastError) : null,
            ProvisioningWarning = reg != null && reg.Status != "Failed" && !string.IsNullOrEmpty(reg.LastError) ? reg.LastError : null,
            IsProvisioning = reg?.Status is "Pending" or "Running",
            OwnerMissing = reg != null && reg.ProvisioningStep == TenantDatabaseService.StepOwner && reg.Status == "Ready" && reg.OwnerUserId == null && string.IsNullOrEmpty(reg.OwnerPasswordHash),
            AwaitingVerification = reg != null && reg.ProvisioningStep == TenantDatabaseService.StepVerify && reg.Status == "Ready",
            VerifiedDate = reg?.VerifiedDate,
            VerifiedBy = reg?.VerifiedBy,
            TenantCreatedDate = tenant.CreatedDate,
            Steps = await _databases.GetStepsAsync(tenantId),
            OwnerFullName = reg?.OwnerEmail == null ? null : $"{reg.OwnerFirstName} {reg.OwnerLastName}".Trim(),
            OwnerEmail = reg?.OwnerEmail,
        };
    }
}
