using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;
using RenewalTracker.Platform.Application.Interfaces;
using RenewalTracker.Platform.Domain.Entities;
using RenewalTracker.Platform.Infrastructure.Data;

namespace RenewalTracker.Platform.Infrastructure.Services;

/// <summary>
/// Database per tenant, fully automatic - no manual steps.
///
/// Scripts live in the TenantDatabase folder (see TenantDatabase/README.md):
///   TenantDatabase/Schema/*.sql      tables, keys, indexes - run once each, in file-name order
///   TenantDatabase/MasterData/*.sql  extra default records - run when new or changed (must be re-runnable)
///
/// Master data is also copied by itself from the template database (TenantDatabase:TemplateDatabase,
/// default "BusinessPanel" on the same server): every table in TenantDatabase:TemplateTables gets the
/// template's rows the first time the tenant database is built. Only rows whose primary key is missing
/// are inserted, so a tenant's own edits are never overwritten. Re-seed adds missing rows again.
///
/// For each tenant this service creates [Prefix + TenantCode] on the same SQL Server as
/// SuperAdminPanel, keeps a dbo.SchemaVersions table inside it (which scripts ran, with a
/// checksum), and records the database, versions, step and last error in
/// SuperAdminPanel.dbo.TenantDatabases. It runs on Provision tenant, on Complete
/// provisioning, from the Control Center buttons, and from TenantDatabaseMigrationWorker
/// at API start-up and every few minutes - so a newly added script reaches every tenant
/// database by itself.
///
/// Config (appsettings, all optional):
///   TenantDatabase:Enabled              true
///   TenantDatabase:DatabasePrefix       "BP_"
///   TenantDatabase:DefaultMode          "Automatic" (API creates the database) or "Manual" (you create it, e.g. in Plesk,
///                                       then provisioning fills it) - pre-selected on Provision tenant, chosen per tenant
///   TenantDatabase:ScriptsPath          folder holding Schema/ and MasterData/ (default: found automatically)
///   TenantDatabase:BackupFolder         folder on the SQL Server for backups (default: SQL Server's backup folder)
///   TenantDatabase:AutoMigrateMinutes   10 (0 = only at start-up)
///   TenantDatabase:TemplateDatabase     "BusinessPanel" (empty = no copy)
///   TenantDatabase:TemplateTables       list of tables to copy, parents first (default: DefaultTemplateTables)
///   TenantDatabase:BusinessApiLogin     SQL login of the Business Panel API (e.g. "businesspanel"): given read/write/execute
///                                       in every tenant database (empty = skip, e.g. Windows login on your PC)
///   TenantDatabase:CredentialKey        secret text used to encrypt the password of a tenant database's own SQL user
///                                       (Manual mode with a Plesk database user). Must equal MultiTenant:CredentialKey
///                                       of the Business Panel API. Changing it = every saved password must be entered again.
///
/// Manual mode with the database's own user (shared Plesk SQL servers): Plesk creates a new SQL user with every
/// database and our logins cannot be added to it. Enter that user and password on the Manual panel - every step
/// then opens the tenant database with that user (it needs read, write and create-table rights - Plesk's
/// "Read and Write"), and reads the template / menu data from the Admin Panel side over a second connection.
///
/// Business Panel login: the owner's e-mail is also written to SuperAdminPanel.dbo.TenantUsers (the login
/// directory - see DatabaseScripts/TenantLogin_SuperAdminPanel.sql), so the owner can sign in to the Business Panel.
/// </summary>
public class TenantDatabaseService : ITenantDatabaseService
{
    // One run at a time per API process - provisioning, buttons and the worker can overlap.
    private static readonly SemaphoreSlim Gate = new(1, 1);
    private static readonly Regex GoSplitter = new(@"^\s*GO\s*(?:--.*)?$", RegexOptions.Multiline | RegexOptions.IgnoreCase | RegexOptions.Compiled);

    private readonly PlatformDbContext _db;
    private readonly IConfiguration _config;
    private readonly IHostEnvironment _env;
    private readonly ILogger<TenantDatabaseService> _logger;
    private readonly TenantDatabaseQueue _queue;

    public TenantDatabaseService(PlatformDbContext db, IConfiguration config, IHostEnvironment env, ILogger<TenantDatabaseService> logger, TenantDatabaseQueue queue)
    {
        _queue = queue;
        _db = db;
        _config = config;
        _env = env;
        _logger = logger;
    }

    // Provisioning steps (TenantDatabase.ProvisioningStep = the step in progress; every lower one is done).
    public const int StepRegistered = 0, StepDatabase = 1, StepSchema = 2, StepMasterData = 3, StepSettings = 4,
        StepMenus = 5, StepRole = 6, StepOwner = 7, StepVerify = 8, StepComplete = 9;

    public static readonly string[] StepNames =
    {
        "Tenant registered", "Database created", "Schema migrated", "Master data seeded", "Tenant settings applied",
        "Menus & modules applied", "Administrator role & permissions", "Owner user created", "Verified - provisioning complete",
    };

    private bool FeatureEnabled => _config.GetValue("TenantDatabase:Enabled", true);
    private string Prefix => _config["TenantDatabase:DatabasePrefix"] ?? "BP_";
    private string TemplateDatabase => (_config["TenantDatabase:TemplateDatabase"] ?? "BusinessPanel").Trim();
    private string DefaultMode => TenantDatabaseModes.Normalize(_config["TenantDatabase:DefaultMode"]) ?? TenantDatabaseModes.Automatic;

    /// <summary>The SQL login the API connects with (null = Windows / integrated login).</summary>
    private string? SqlLogin
    {
        get
        {
            var b = new SqlConnectionStringBuilder(BaseConnectionString);
            return b.IntegratedSecurity || string.IsNullOrWhiteSpace(b.UserID) ? null : b.UserID;
        }
    }

    private string LoginText => SqlLogin ?? "the API's Windows account";

    private string CredentialKey => (_config["TenantDatabase:CredentialKey"] ?? string.Empty).Trim();

    private static readonly Regex ValidDatabaseName = new(@"^[A-Za-z0-9_\-]{1,100}$", RegexOptions.Compiled);
    private static readonly Regex ValidDbUser = new(@"^[A-Za-z0-9_\-\.@]{1,128}$", RegexOptions.Compiled);
    /// <summary>SQL Server address: host or IP, optional \\instance and/or ,port (e.g. 10.0.0.5\\MSSQLSERVER2022, db.example.com,1433).</summary>
    private static readonly Regex ValidDbServer = new(@"^(tcp:)?[A-Za-z0-9_\-\.]{1,200}(\\[A-Za-z0-9_\-\$]{1,100})?(,\d{1,5})?$", RegexOptions.Compiled);

    /// <summary>True when this tenant database is opened with its own SQL user (Manual mode + user entered).</summary>
    private static bool HasOwnLogin(TenantDatabase reg) => !string.IsNullOrWhiteSpace(reg.DbUser);

    /// <summary>Automatic tenant whose own login was created by the provisioning login (Settings > Database server).</summary>
    private static bool HasCreatedLogin(TenantDatabase reg) =>
        reg.DatabaseMode == TenantDatabaseModes.Automatic && !string.IsNullOrWhiteSpace(reg.DbUser);

    /// <summary>Who opens the tenant database - for messages.</summary>
    private string WhoText(TenantDatabase reg) => HasOwnLogin(reg) ? $"database user {reg.DbUser}" : LoginText;

    /// <summary>Lookup / setup tables copied from the template, parents before children (foreign keys).
    /// Not copied: tenant data (customers, trackers, quotations, invoices, payments, follow-ups, documents),
    /// users and employees (the tenant admin is created separately), application settings and
    /// notification rules / recipients (they hold your own company's details).</summary>
    private static readonly string[] DefaultTemplateTables =
    {
        "Roles", "RolePermissions", "MenuItems",
        "EmailTemplates", "FollowUpFrequencies",
        "CustomerTypes", "PaymentMethods", "Relationships",
        "TrackerStatuses", "QuotationStatuses",
        "ServiceCategories", "ServiceSubCategories", "Services",
    };

    private string[] TemplateTables
    {
        get
        {
            var list = _config.GetSection("TenantDatabase:TemplateTables").GetChildren()
                .Select(c => (c.Value ?? string.Empty).Trim()).Where(v => v.Length > 0).ToArray();
            return list.Length > 0 ? list : DefaultTemplateTables;
        }
    }

    // ------------------------------------------------------------------ public

    public async Task<TenantDatabaseRunResult> EnsureUpToDateAsync(int tenantId, CancellationToken ct = default)
    {
        if (!FeatureEnabled) return new(false, "Tenant databases are switched off (TenantDatabase:Enabled = false).");
        await Gate.WaitAsync(ct);
        try
        {
            return await RunAsync(tenantId, forceSeed: false, ct);
        }
        finally
        {
            Gate.Release();
        }
    }

    public async Task<TenantDatabaseRunResult> ResetDatabaseAsync(int tenantId, bool dropDatabase, CancellationToken ct = default)
    {
        await EnsureRegistryTableAsync(ct);
        await Gate.WaitAsync(ct);
        try
        {
            var reg = await _db.TenantDatabases.AsNoTracking().FirstOrDefaultAsync(r => r.TenantId == tenantId, ct);
            if (reg == null) return new(true, "This company has no database setup yet - it can be set up from the start.");
            if (reg.VerifiedDate != null || reg.ProvisioningStep >= StepComplete)
                return new(false, $"The setup of {reg.DatabaseName} is complete (verified), so it is not reset here - a live company's data " +
                               "would be lost. To remove everything, use Delete company.");

            var note = string.Empty;
            if (dropDatabase)
            {
                var (ok, message) = await DropDatabaseAndLoginAsync(reg, ct);
                if (!ok) return new(false, message);
                note = message;
            }
            await ClearSetupRecordsAsync(tenantId, ct);
            return new(true, (dropDatabase ? note + " " : $"{reg.DatabaseName} was not touched. ") +
                             "The setup records were cleared - choose Automatic or Manual and run the setup again.");
        }
        finally
        {
            Gate.Release();
        }
    }

    public async Task<TenantDatabaseRunResult> DeleteTenantAsync(int tenantId, CancellationToken ct = default)
    {
        await EnsureRegistryTableAsync(ct);
        await Gate.WaitAsync(ct);
        try
        {
            var tenant = await _db.Tenants.AsNoTracking().FirstOrDefaultAsync(t => t.TenantId == tenantId, ct);
            if (tenant == null) return new(false, "Tenant not found.");
            var reg = await _db.TenantDatabases.AsNoTracking().FirstOrDefaultAsync(r => r.TenantId == tenantId, ct);

            var note = "It had no database.";
            if (reg != null)
            {
                var (ok, message) = await DropDatabaseAndLoginAsync(reg, ct);
                if (!ok) return new(false, message + " The company was not deleted.");
                note = message;
            }

            // Every row that belongs to the company, children first, in one transaction. Tables missing on an older
            // server are skipped. Payments stay for the accounts (company / licence link cleared); the operation log
            // (dbo.TenantDatabaseOperationLogs) stays as the record of what was done.
            const string sql = @"
SET XACT_ABORT ON;
BEGIN TRAN;
DECLARE @code NVARCHAR(100) = (SELECT TenantCode FROM dbo.Tenants WHERE TenantId = @t);
IF OBJECT_ID(N'dbo.Payments', N'U') IS NOT NULL
BEGIN
    IF OBJECT_ID(N'dbo.Licenses', N'U') IS NOT NULL
        UPDATE dbo.Payments SET LicenseId = NULL WHERE LicenseId IN (SELECT LicenseId FROM dbo.Licenses WHERE TenantId = @t);
    UPDATE dbo.Payments SET TenantId = NULL WHERE TenantId = @t;
END;
IF OBJECT_ID(N'dbo.TenantSubscriptions', N'U') IS NOT NULL
BEGIN
    UPDATE dbo.TenantSubscriptions SET RenewedFromId = NULL
     WHERE RenewedFromId IN (SELECT TenantSubscriptionId FROM dbo.TenantSubscriptions WHERE TenantId = @t);
    DELETE dbo.TenantSubscriptions WHERE TenantId = @t;
END;
IF OBJECT_ID(N'dbo.TenantLicenses', N'U') IS NOT NULL DELETE dbo.TenantLicenses WHERE TenantId = @t;
IF OBJECT_ID(N'dbo.Licenses', N'U') IS NOT NULL DELETE dbo.Licenses WHERE TenantId = @t;
IF OBJECT_ID(N'dbo.TenantModules', N'U') IS NOT NULL DELETE dbo.TenantModules WHERE TenantId = @t;
IF OBJECT_ID(N'dbo.AppConfigs', N'U') IS NOT NULL DELETE dbo.AppConfigs WHERE TenantId = @t;
IF OBJECT_ID(N'dbo.ApplicationConfiguration', N'U') IS NOT NULL DELETE dbo.ApplicationConfiguration WHERE TenantId = @t;
IF OBJECT_ID(N'dbo.DeviceActivations', N'U') IS NOT NULL DELETE dbo.DeviceActivations WHERE TenantId = @t;
IF OBJECT_ID(N'dbo.TenantUsers', N'U') IS NOT NULL DELETE dbo.TenantUsers WHERE TenantId = @t;
IF OBJECT_ID(N'dbo.TenantEnquirySettings', N'U') IS NOT NULL DELETE dbo.TenantEnquirySettings WHERE TenantId = @t;
IF OBJECT_ID(N'dbo.TenantBrandingCache', N'U') IS NOT NULL DELETE dbo.TenantBrandingCache WHERE TenantId = @t;
IF OBJECT_ID(N'dbo.PlatformEnquiryRouting', N'U') IS NOT NULL AND @code IS NOT NULL
    -- one shared settings row: cleared, never deleted (deleting it stopped routing from being saved again)
    UPDATE dbo.PlatformEnquiryRouting SET TenantCode = NULL, WebsiteFormApiKey = NULL, WebsiteChatApiKey = NULL, ModifiedDate = SYSUTCDATETIME() WHERE TenantCode = @code;
-- dbo.TenantDatabases, TenantDevices, TenantMenuAssignments, TenantMessagingSettings and TenantProvisioningSteps go with
-- the company (ON DELETE CASCADE).
DELETE dbo.Tenants WHERE TenantId = @t;
COMMIT;";
            await using (var conn = new SqlConnection(BaseConnectionString))
            {
                await conn.OpenAsync(ct);
                await using var cmd = new SqlCommand(sql, conn) { CommandTimeout = 120 };
                cmd.Parameters.AddWithValue("@t", tenantId);
                await cmd.ExecuteNonQueryAsync(ct);
            }
            _db.ChangeTracker.Clear();
            return new(true, $"Company {tenant.TenantName} ({tenant.TenantCode}) was deleted with all its records. {note} Its payments are kept, without the company link.");
        }
        catch (SqlException ex)
        {
            _logger.LogError(ex, "Deleting tenant {TenantId} failed", tenantId);
            return new(false, $"The company could not be deleted (nothing was removed from the Admin Panel): {ex.Message}");
        }
        finally
        {
            Gate.Release();
        }
    }

    /// <summary>
    /// Drops the company's database (with the provisioning login when one is set up, else the API's login) and the
    /// company's own login when the API created it. A database that is already gone is fine. A Plesk database the API
    /// is not allowed to drop: (false, what to do). True = gone now, message says what was done.
    /// </summary>
    private async Task<(bool Ok, string Message)> DropDatabaseAndLoginAsync(TenantDatabase reg, CancellationToken ct)
    {
        var database = reg.DatabaseName;
        if (string.IsNullOrWhiteSpace(database) || !ValidDatabaseName.IsMatch(database))
            return (true, "It had no valid database name.");
        var reserved = new[] { "master", "model", "msdb", "tempdb", AdminDatabase, TemplateDatabase };
        if (reserved.Any(r => string.Equals(r, database, StringComparison.OrdinalIgnoreCase)))
            return (false, $"{database} is a system / platform database and is never dropped.");

        if (!string.IsNullOrWhiteSpace(reg.DbServer))
            return (false, $"Database {database} is on another server ({reg.DbServer}), so the Admin Panel does not delete it. " +
                           $"Remove it in Plesk on that server (Databases > {database} > Remove), then click Reconfigure database.");

        var provisioning = await new ProvisioningServerStore(_config).GetCredentialsAsync(ct);
        var master = provisioning is { } p ? new ProvisioningServerStore(_config).MasterConnection(p.Login, p.Password) : ConnectionFor("master");
        string result;
        try
        {
            await using var conn = new SqlConnection(master);
            await conn.OpenAsync(ct);
            await using var cmd = new SqlCommand($@"
IF DB_ID(@n) IS NULL SELECT 0;
ELSE BEGIN
    ALTER DATABASE {Q(database)} SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE {Q(database)};
    SELECT 1;
END", conn) { CommandTimeout = 600 };
            cmd.Parameters.AddWithValue("@n", database);
            result = Convert.ToInt32(await cmd.ExecuteScalarAsync(ct)) == 1 ? $"Database {database} was deleted." : $"Database {database} was already gone.";
        }
        catch (SqlException ex) when (ex.Number is 262 or 3701 or 5011 or 916 or 15247 or 229 or 300)
        {
            return (false, $"The Admin Panel is not allowed to delete database {database} ({ex.Message}). " +
                           $"Delete it in Plesk (Databases > {database} > Remove) - or set up Settings > Database server - then try again.");
        }

        if (HasCreatedLogin(reg) && provisioning is { } pl)
        {
            try
            {
                await using var conn = new SqlConnection(new ProvisioningServerStore(_config).MasterConnection(pl.Login, pl.Password));
                await conn.OpenAsync(ct);
                await using var cmd = new SqlCommand($"IF SUSER_ID(@l) IS NOT NULL DROP LOGIN {Q(reg.DbUser!.Trim())};", conn);
                cmd.Parameters.AddWithValue("@l", reg.DbUser!.Trim());
                await cmd.ExecuteNonQueryAsync(ct);
                result += $" Its login {reg.DbUser} was deleted.";
            }
            catch (SqlException ex)
            {
                result += $" Its login {reg.DbUser} could not be deleted ({ex.Message}) - delete it on the SQL Server when it is not in use.";
            }
        }
        else if (HasOwnLogin(reg) && !HasCreatedLogin(reg))
        {
            result += $" Its Plesk user {reg.DbUser} was not touched (remove it in Plesk if it is no longer needed).";
        }
        return (true, result);
    }

    /// <summary>Removes a company's setup records so its database can be set up again from step 1.</summary>
    private async Task ClearSetupRecordsAsync(int tenantId, CancellationToken ct)
    {
        await using var conn = new SqlConnection(BaseConnectionString);
        await conn.OpenAsync(ct);
        await using var cmd = new SqlCommand(@"
SET XACT_ABORT ON;
BEGIN TRAN;
IF OBJECT_ID(N'dbo.TenantProvisioningSteps', N'U') IS NOT NULL DELETE dbo.TenantProvisioningSteps WHERE TenantId = @t;
IF OBJECT_ID(N'dbo.TenantUsers', N'U') IS NOT NULL DELETE dbo.TenantUsers WHERE TenantId = @t;
IF OBJECT_ID(N'dbo.TenantBrandingCache', N'U') IS NOT NULL DELETE dbo.TenantBrandingCache WHERE TenantId = @t;
DELETE dbo.TenantDatabases WHERE TenantId = @t;
COMMIT;", conn);
        cmd.Parameters.AddWithValue("@t", tenantId);
        await cmd.ExecuteNonQueryAsync(ct);
        _db.ChangeTracker.Clear();
    }

    public async Task<TenantDatabaseRunResult> ReseedAsync(int tenantId, CancellationToken ct = default)
    {
        if (!FeatureEnabled) return new(false, "Tenant databases are switched off (TenantDatabase:Enabled = false).");
        await Gate.WaitAsync(ct);
        try
        {
            return await RunAsync(tenantId, forceSeed: true, ct);
        }
        finally
        {
            Gate.Release();
        }
    }

    public async Task<TenantDatabaseRunResult> BackupAsync(int tenantId, CancellationToken ct = default)
    {
        var reg = await _db.TenantDatabases.FirstOrDefaultAsync(r => r.TenantId == tenantId, ct);
        if (reg == null || reg.ProvisioningStep <= StepDatabase) return new(false, "This tenant has no database yet.");
        if (HasOwnLogin(reg) && !HasCreatedLogin(reg))
            return new(false, $"{reg.DatabaseName} was created in Plesk with its own user - back it up in Plesk (Databases > {reg.DatabaseName} > Back Up).");
        try
        {
            var folder = (_config["TenantDatabase:BackupFolder"] ?? string.Empty).Trim();
            var file = $"{reg.DatabaseName}_{DateTime.Now:yyyyMMdd_HHmmss}.bak";
            var path = folder.Length > 0 ? Path.Combine(folder, file) : file;
            await using var conn = new SqlConnection(HasCreatedLogin(reg) ? TenantConnection(reg) : ConnectionFor("master"));
            await conn.OpenAsync(ct);
            await using var cmd = new SqlCommand($"BACKUP DATABASE {Q(reg.DatabaseName)} TO DISK = @path WITH COPY_ONLY, INIT", conn) { CommandTimeout = 0 };
            cmd.Parameters.AddWithValue("@path", path);
            await cmd.ExecuteNonQueryAsync(ct);
            reg.LastBackupDate = DateTime.UtcNow;
            reg.ModifiedDate = DateTime.UtcNow;
            await _db.SaveChangesAsync(ct);
            return new(true, $"Backup saved as {path}.");
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Backup failed for tenant {TenantId}", tenantId);
            return new(false, $"Backup failed: {ex.Message}");
        }
    }

    public async Task QueueProvisioningAsync(int tenantId, TenantOwnerLogin? owner, TenantSettings? settings = null, TenantDatabaseOptions? database = null, CancellationToken ct = default)
    {
        if (!FeatureEnabled) return;
        await EnsureRegistryTableAsync(ct);
        var tenant = await _db.Tenants.AsNoTracking().FirstOrDefaultAsync(t => t.TenantId == tenantId, ct)
            ?? throw new InvalidOperationException($"Tenant {tenantId} was not found.");

        var reg = await _db.TenantDatabases.FirstOrDefaultAsync(r => r.TenantId == tenantId, ct);
        if (reg == null)
        {
            reg = new TenantDatabase
            {
                TenantId = tenantId,
                DatabaseName = await UniqueDatabaseNameAsync(tenant.TenantCode, ct),
                DatabaseMode = DefaultMode,
                ServerName = new SqlConnectionStringBuilder(BaseConnectionString).DataSource,
                IsEnabled = true,
                CreatedDate = DateTime.UtcNow,
                ProvisioningStep = 1,
            };
            _db.TenantDatabases.Add(reg);
        }
        // Mode / name chosen on Provision tenant - only while the database step is still to do.
        if (database != null && reg.ProvisioningStep <= StepDatabase)
        {
            var error = await ApplyDatabaseOptionsAsync(reg, database, ct);
            if (error != null) throw new InvalidOperationException(error);
        }
        if (owner != null && !string.IsNullOrWhiteSpace(owner.Email) && !string.IsNullOrEmpty(owner.Password))
        {
            reg.OwnerFirstName = owner.FirstName?.Trim();
            reg.OwnerLastName = string.IsNullOrWhiteSpace(owner.LastName) ? null : owner.LastName.Trim();
            reg.OwnerEmail = owner.Email.Trim();
            reg.OwnerPasswordHash = BCrypt.Net.BCrypt.HashPassword(owner.Password);   // same hashing as the Business Panel login
            reg.OwnerUserId = null;
            if (reg.ProvisioningStep > StepOwner) reg.ProvisioningStep = StepOwner;
        }
        if (settings != null)
        {
            // Written into the tenant's dbo.ApplicationSettings by the "Tenant settings" step.
            var values = new Dictionary<string, string>
            {
                ["Tenant.Code"] = tenant.TenantCode,
                ["Tenant.Name"] = tenant.TenantName,
                ["Tenant.DateFormat"] = Clean(settings.DateFormat) ?? "dd-MM-yyyy",
                ["Tenant.TimeZone"] = Clean(settings.TimeZone) ?? "UTC",
                ["Tenant.Currency"] = (Clean(settings.Currency) ?? "USD").ToUpperInvariant(),
            };
            var contactName = Clean(tenant.ContactName) ?? Clean($"{owner?.FirstName} {owner?.LastName}");
            var contactEmail = Clean(tenant.ContactEmail) ?? Clean(owner?.Email);
            if (contactName != null) values["Tenant.ContactName"] = contactName;
            if (contactEmail != null) values["Tenant.ContactEmail"] = contactEmail;
            if (Clean(tenant.ContactMobile) is string mobile) values["Tenant.ContactMobile"] = mobile;
            reg.SettingsJson = System.Text.Json.JsonSerializer.Serialize(values);
        }
        reg.Status = "Pending";
        reg.LastError = null;
        reg.ModifiedDate = DateTime.UtcNow;
        await _db.SaveChangesAsync(ct);
        await RecordStepAsync(tenantId, StepRegistered, tenant.CreatedDate, tenant.CreatedDate, null, overwrite: false, ct);
        _queue.Enqueue(tenantId);
    }

    public async Task MigrateAllAsync(CancellationToken ct = default, bool registryOnly = false)
    {
        if (!FeatureEnabled) return;
        await EnsureRegistryTableAsync(ct);
        if (registryOnly) return;
        var tenantIds = await _db.Tenants.AsNoTracking().Select(t => t.TenantId).ToListAsync(ct);
        var disabled = (await _db.TenantDatabases.AsNoTracking().Where(r => !r.IsEnabled).Select(r => r.TenantId).ToListAsync(ct)).ToHashSet();
        // Manual databases that are not there yet wait for the operator (create it, then Run again) -
        // retrying them every few minutes would only repeat the same "create it first" error.
        var waitingForManualDatabase = await _db.TenantDatabases.AsNoTracking()
            .Where(r => r.DatabaseMode == TenantDatabaseModes.Manual && r.Status == "Failed" && r.ProvisioningStep <= StepDatabase)
            .Select(r => r.TenantId).ToListAsync(ct);
        disabled.UnionWith(waitingForManualDatabase);
        foreach (var id in tenantIds.Where(id => !disabled.Contains(id)))
        {
            if (ct.IsCancellationRequested) break;
            await EnsureUpToDateAsync(id, ct);
        }
    }

    public async Task<TenantDatabaseRunResult> SetDatabaseOptionsAsync(int tenantId, TenantDatabaseOptions options, bool runNow, CancellationToken ct = default)
    {
        if (!FeatureEnabled) return new(false, "Tenant databases are switched off (TenantDatabase:Enabled = false).");
        await EnsureRegistryTableAsync(ct);
        var tenant = await _db.Tenants.AsNoTracking().FirstOrDefaultAsync(t => t.TenantId == tenantId, ct);
        if (tenant == null) return new(false, "Tenant not found.");

        var reg = await _db.TenantDatabases.FirstOrDefaultAsync(r => r.TenantId == tenantId, ct);
        if (reg == null)
        {
            reg = new TenantDatabase
            {
                TenantId = tenantId,
                DatabaseName = await UniqueDatabaseNameAsync(tenant.TenantCode, ct),
                DatabaseMode = DefaultMode,
                ServerName = new SqlConnectionStringBuilder(BaseConnectionString).DataSource,
                IsEnabled = true,
                CreatedDate = DateTime.UtcNow,
                ProvisioningStep = StepDatabase,
            };
            _db.TenantDatabases.Add(reg);
        }
        else if (reg.ProvisioningStep > StepDatabase)
        {
            return new(false, $"Database {reg.DatabaseName} is already created - its mode and name can no longer be changed.");
        }
        else if (reg.Status == "Running")
        {
            return new(false, "Provisioning is running right now - wait for it to stop, then change the database.");
        }

        var error = await ApplyDatabaseOptionsAsync(reg, options, ct);
        if (error != null) return new(false, error);

        if (runNow)
        {
            reg.Status = "Pending";
            reg.LastError = null;
        }
        else if (reg.Status == "Pending" && reg.TenantDatabaseId == 0)
        {
            reg.Status = "Ready";   // new row, nothing queued - must not look like it is running
        }
        reg.ModifiedDate = DateTime.UtcNow;
        await _db.SaveChangesAsync(ct);

        var what = reg.DatabaseMode == TenantDatabaseModes.Manual
            ? $"Manual - provisioning will use the existing database {reg.DatabaseName}"
            : $"Automatic - provisioning will create {reg.DatabaseName}";
        if (!runNow) return new(true, what + ".");

        await RecordStepAsync(tenantId, StepRegistered, tenant.CreatedDate, tenant.CreatedDate, null, overwrite: false, ct);
        _queue.Enqueue(tenantId);
        return new(true, what + " - running now.");
    }

    public async Task<TenantDatabaseDefaults> GetDatabaseDefaultsAsync(string? tenantCode, CancellationToken ct = default)
    {
        string suggested;
        try
        {
            suggested = string.IsNullOrWhiteSpace(tenantCode) ? Prefix : await UniqueDatabaseNameAsync(tenantCode, ct);
        }
        catch (SqlException)
        {
            // registry table not created yet
            var clean = Regex.Replace(tenantCode ?? string.Empty, "[^A-Za-z0-9_]", string.Empty).ToUpperInvariant();
            suggested = Prefix + clean;
        }
        return new TenantDatabaseDefaults(DefaultMode, suggested, Prefix, SqlLogin, FeatureEnabled, CredentialKey.Length > 0, AdminServer);
    }

    public async Task<string?> ValidateDatabaseOptionsAsync(TenantDatabaseOptions? options, int? forTenantId, CancellationToken ct = default)
    {
        if (options == null || !FeatureEnabled) return null;
        if (!string.IsNullOrWhiteSpace(options.Mode) && TenantDatabaseModes.Normalize(options.Mode) == null)
            return "Database mode must be Automatic or Manual.";
        if (TenantDatabaseModes.Normalize(options.Mode) == TenantDatabaseModes.Manual && DbUserError(options.DbUser, options.DbPassword, savedUser: null, hasSavedPassword: false) is string userError)
            return userError;
        var name = options.DatabaseName?.Trim();
        if (string.IsNullOrEmpty(name)) return null;
        if (!ValidDatabaseName.IsMatch(name)) return "Database name: letters, digits, _ and - only, up to 100 characters.";
        var reserved = new[] { "master", "model", "msdb", "tempdb", AdminDatabase, TemplateDatabase };
        if (reserved.Any(r => string.Equals(r, name, StringComparison.OrdinalIgnoreCase)))
            return $"{name} is a system / platform database and cannot be used for a tenant.";
        try
        {
            await EnsureRegistryTableAsync(ct);
            if (await _db.TenantDatabases.AnyAsync(r => r.DatabaseName == name && (forTenantId == null || r.TenantId != forTenantId), ct))
                return $"Database name {name} is already used by another tenant.";
        }
        catch (SqlException)
        {
            // registry not readable - QueueProvisioningAsync checks again
        }
        return null;
    }

    /// <summary>Applies the chosen mode / name to a registry row not past the database step. Returns an error text, or null.</summary>
    private async Task<string?> ApplyDatabaseOptionsAsync(TenantDatabase reg, TenantDatabaseOptions options, CancellationToken ct)
    {
        string mode;
        if (string.IsNullOrWhiteSpace(options.Mode)) mode = string.IsNullOrWhiteSpace(reg.DatabaseMode) ? DefaultMode : reg.DatabaseMode;
        else mode = TenantDatabaseModes.Normalize(options.Mode) ?? string.Empty;
        if (mode.Length == 0) return "Database mode must be Automatic or Manual.";

        var name = options.DatabaseName?.Trim();
        if (!string.IsNullOrEmpty(name) && !string.Equals(name, reg.DatabaseName, StringComparison.Ordinal))
        {
            if (!ValidDatabaseName.IsMatch(name))
                return "Database name: letters, digits, _ and - only, up to 100 characters.";
            var reserved = new[] { "master", "model", "msdb", "tempdb", AdminDatabase, TemplateDatabase };
            if (reserved.Any(r => string.Equals(r, name, StringComparison.OrdinalIgnoreCase)))
                return $"{name} is a system / platform database and cannot be used for a tenant.";
            if (await _db.TenantDatabases.AnyAsync(r => r.DatabaseName == name && r.TenantId != reg.TenantId, ct))
                return $"Database name {name} is already used by another tenant.";
            reg.DatabaseName = name;
        }
        var previousMode = reg.DatabaseMode;
        reg.DatabaseMode = mode;

        // The database's own SQL user: Manual = entered here (Plesk user); Automatic = created by the provisioning
        // login (Settings > Database server) and kept, or else the API's own login.
        if (mode == TenantDatabaseModes.Automatic)
        {
            reg.DbServer = null;   // Automatic databases are always made on the Admin Panel's own server
            if (previousMode == TenantDatabaseModes.Automatic) return null;
            reg.DbUser = null;
            reg.DbPassword = null;
            return null;
        }
        if (options.DbServer != null)   // not sent = keep
        {
            if (DbServerError(options.DbServer) is string serverError) return serverError;
            reg.DbServer = OtherServerOrNull(options.DbServer);
        }
        if (options.DbUser == null) return null;   // not sent = keep
        var user = options.DbUser.Trim();
        if (user.Length == 0)
        {
            reg.DbUser = null;
            reg.DbPassword = null;
            return null;
        }
        var sameUser = string.Equals(user, reg.DbUser, StringComparison.OrdinalIgnoreCase);
        if (DbUserError(user, options.DbPassword, reg.DbUser, sameUser && !string.IsNullOrEmpty(reg.DbPassword)) is string error)
            return error;
        if (!string.IsNullOrEmpty(options.DbPassword))
            reg.DbPassword = TenantDbSecret.Protect(options.DbPassword, CredentialKey);
        reg.DbUser = user;
        return null;
    }

    /// <summary>Checks a database user / password pair before it is saved. Null = fine.</summary>
    private string? DbUserError(string? user, string? password, string? savedUser, bool hasSavedPassword)
    {
        user = user?.Trim();
        if (string.IsNullOrEmpty(user)) return null;
        if (!ValidDbUser.IsMatch(user)) return "Database user: letters, digits and _ - . @ only, up to 128 characters.";
        var sameUser = string.Equals(user, savedUser, StringComparison.OrdinalIgnoreCase);
        if (string.IsNullOrEmpty(password))
            return sameUser && hasSavedPassword ? null : $"Enter the password of database user {user}.";
        if (password.Length > 128) return "Database password: up to 128 characters.";
        if (CredentialKey.Length == 0)
            return "TenantDatabase:CredentialKey is not set in the Admin Panel API's appsettings - it is needed to save the " +
                   "database password (encrypted). Add it (same value as MultiTenant:CredentialKey of the Business Panel API), restart the API and try again.";
        return null;
    }

    /// <summary>Connection string for the tenant database: its own user (Manual + user entered) or the API's login.</summary>
    public async Task<ConnectionTestResult> TestConnectionAsync(int? tenantId, TenantDatabaseOptions candidate, CancellationToken ct = default)
    {
        var checks = new List<ConnectionCheck>();
        var server = OtherServerOrNull(candidate.DbServer);
        var shown = server ?? AdminServer;
        ConnectionTestResult Done() => new(checks.Count > 0 && checks.All(c => c.Ok || c.Warning), shown, server == null, checks);

        if (DbServerError(candidate.DbServer) is string serverError) { checks.Add(new("Server", false, serverError)); return Done(); }
        var database = candidate.DatabaseName?.Trim() ?? string.Empty;
        if (!ValidDatabaseName.IsMatch(database)) { checks.Add(new("Database", false, "Enter the database name (letters, digits, _ and - only).")); return Done(); }

        var user = candidate.DbUser?.Trim();
        var password = candidate.DbPassword;
        if (string.IsNullOrEmpty(user))
        {
            if (server != null) { checks.Add(new("Sign in", false, "A database on another server needs its database user and password.")); return Done(); }
        }
        else
        {
            if (!ValidDbUser.IsMatch(user)) { checks.Add(new("Sign in", false, "Database user: letters, digits and _ - . @ only.")); return Done(); }
            if (string.IsNullOrEmpty(password) && tenantId is int id)
            {
                // No password typed: the saved one of the same user (stored encrypted).
                var saved = await _db.TenantDatabases.AsNoTracking().FirstOrDefaultAsync(r => r.TenantId == id, ct);
                if (saved != null && string.Equals(saved.DbUser?.Trim(), user, StringComparison.OrdinalIgnoreCase)
                    && !string.IsNullOrEmpty(saved.DbPassword) && CredentialKey.Length > 0)
                {
                    try { password = TenantDbSecret.Unprotect(saved.DbPassword, CredentialKey); }
                    catch (Exception ex) when (ex is CryptographicException or FormatException) { password = null; }
                }
            }
            if (string.IsNullOrEmpty(password)) { checks.Add(new("Sign in", false, $"Enter the password of database user {user}.")); return Done(); }
        }

        var b = new SqlConnectionStringBuilder(BaseConnectionString) { InitialCatalog = database, ConnectTimeout = 15, Pooling = false };
        if (server != null) b.DataSource = server;
        if (!string.IsNullOrEmpty(user)) { b.IntegratedSecurity = false; b.UserID = user; b.Password = password; }
        var who = string.IsNullOrEmpty(user) ? LoginText : $"user {user}";

        try
        {
            await using var conn = new SqlConnection(b.ConnectionString);
            await conn.OpenAsync(ct);
            checks.Add(new("Server", true, $"{shown} answered."));
            checks.Add(new("Sign in", true, $"Signed in as {who}."));
            checks.Add(new("Database", true, $"{database} opened."));
            await using var cmd = new SqlCommand(@"SELECT CASE WHEN IS_ROLEMEMBER('db_owner') = 1
     OR HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'ALTER ANY SECURITY POLICY') = 1 THEN 1 ELSE 0 END", conn);
            var owner = Convert.ToInt32(await cmd.ExecuteScalarAsync(ct)) == 1;
            checks.Add(owner
                ? new("Owner rights", true, $"{who} is the owner (db_owner) - all scripts, including the branch filter, can run.")
                : new("Owner rights", false, $"{who} is not the owner of {database}, so it is set up WITHOUT the branch filter - users of one branch " +
                      $"will see the other branches' customers (no difference with one branch). You can continue. Later: have the SQL Server " +
                      $"administrator run USE [{database}]; ALTER ROLE db_owner ADD MEMBER [{user ?? "the user"}]; - the filter then turns on by itself.", Warning: true));
        }
        catch (SqlException ex) when (ex.Number == 18456)
        {
            checks.Add(new("Server", true, $"{shown} answered."));
            checks.Add(new("Sign in", false, $"{who} could not sign in - the user name or password is wrong, or the user belongs to another server."));
        }
        catch (SqlException ex) when (ex.Number is 4060 or 916)
        {
            checks.Add(new("Server", true, $"{shown} answered."));
            checks.Add(new("Sign in", true, $"Signed in as {who}."));
            checks.Add(new("Database", false, $"{database} does not exist on {shown}, or {who} is not a user of it. In Plesk check Databases > {database} (exact name) > User Management."));
        }
        catch (SqlException ex)
        {
            checks.Add(new("Server", false, $"{shown} could not be reached ({ex.Message}). Check the address (IP\\instance or host,port), that SQL Server " +
                                             "allows remote connections and that the firewall lets the Admin Panel server in (usually port 1433)."));
        }
        catch (InvalidOperationException ex)
        {
            checks.Add(new("Server", false, ex.Message));
        }
        return Done();
    }

    /// <summary>The Admin Panel's own SQL Server (DefaultConnection), as written in its connection string.</summary>
    private string AdminServer => new SqlConnectionStringBuilder(BaseConnectionString).DataSource;

    /// <summary>"" / the Admin Panel's own server = null; otherwise the other server, trimmed.</summary>
    private string? OtherServerOrNull(string? server)
    {
        var s = server?.Trim();
        if (string.IsNullOrEmpty(s) || SameServerText(s, AdminServer)) return null;
        return s;
    }

    private static bool SameServerText(string a, string b)
    {
        static string N(string x) => x.Trim().ToLowerInvariant().Replace("tcp:", "").Replace("(local)", ".").Replace("localhost", ".").Replace("127.0.0.1", ".");
        return N(a) == N(b);
    }

    private static string? DbServerError(string? server)
    {
        var s = server?.Trim();
        if (string.IsNullOrEmpty(s)) return null;
        return ValidDbServer.IsMatch(s) ? null
            : "Database server: a host name or IP address, optionally with \\instance and/or ,port - e.g. 10.0.0.5\\MSSQLSERVER2022 or db.example.com,1433.";
    }

    private string TenantConnection(TenantDatabase reg)
    {
        var b = new SqlConnectionStringBuilder(BaseConnectionString) { InitialCatalog = reg.DatabaseName };
        if (!string.IsNullOrWhiteSpace(reg.DbServer))
        {
            if (!HasOwnLogin(reg))
                throw new InvalidOperationException($"Database {reg.DatabaseName} is on another server ({reg.DbServer}) - enter its database user and password on the Manual panel.");
            b.DataSource = reg.DbServer.Trim();
        }
        if (!HasOwnLogin(reg)) return b.ConnectionString;

        if (string.IsNullOrEmpty(reg.DbPassword))
            throw new InvalidOperationException($"No password is saved for database user {reg.DbUser} - enter it on the provisioning screen and run again.");
        if (CredentialKey.Length == 0)
            throw new InvalidOperationException("TenantDatabase:CredentialKey is not set in the Admin Panel API's appsettings - the saved database password cannot be read.");
        string password;
        try
        {
            password = TenantDbSecret.Unprotect(reg.DbPassword, CredentialKey);
        }
        catch (Exception ex) when (ex is CryptographicException or FormatException)
        {
            throw new InvalidOperationException(
                $"The saved password of database user {reg.DbUser} cannot be read (TenantDatabase:CredentialKey was changed?) - enter the password again and run again.", ex);
        }
        b.IntegratedSecurity = false;
        b.UserID = reg.DbUser!.Trim();
        b.Password = password;
        return b.ConnectionString;
    }

    /// <summary>Business API side finished (only when Provisioning:SkipBusinessApiCall is off) - logged only;
    /// completion is the operator's Verify on the Control Center.</summary>
    public Task MarkActiveAsync(int tenantId, CancellationToken ct = default)
    {
        _logger.LogInformation("Business-side provisioning finished for tenant {TenantId}.", tenantId);
        return Task.CompletedTask;
    }

    public async Task<TenantDatabaseRunResult> VerifyAsync(int tenantId, string? verifiedBy, CancellationToken ct = default)
    {
        var reg = await _db.TenantDatabases.FirstOrDefaultAsync(r => r.TenantId == tenantId, ct);
        if (reg == null) return new(false, "This tenant has no database yet.");
        if (reg.Status is "Pending" or "Running") return new(false, "Provisioning is still running - wait until every step is done.");
        if (reg.ProvisioningStep >= StepComplete) return new(true, "Provisioning was already verified.");
        if (reg.ProvisioningStep < StepVerify) return new(false, $"Not every step is done yet - next: {StepNames[reg.ProvisioningStep]}.");

        var now = DateTime.UtcNow;
        reg.ProvisioningStep = StepComplete;
        reg.VerifiedDate = now;
        reg.VerifiedBy = string.IsNullOrWhiteSpace(verifiedBy) ? null : verifiedBy.Trim();
        reg.ModifiedDate = now;
        await _db.SaveChangesAsync(ct);
        await RecordStepAsync(tenantId, StepVerify, now, now, reg.VerifiedBy == null ? null : "by " + reg.VerifiedBy, overwrite: true, ct);
        return new(true, "Provisioning verified and complete.");
    }

    // ------------------------------------------------------------------ Business Panel branding

    private const string BrandingNameKey = "Tenant.Name", BrandingLogoKey = "Tenant.Logo";
    private const string TemplateQuotationKey = "Tenant.Template.Quotation", TemplateInvoiceKey = "Tenant.Template.Invoice", TemplateReceiptKey = "Tenant.Template.Receipt";
    private static readonly string[] DocumentTemplateCodes = { "classic", "modern", "elegant", "minimal" };

    private static string TemplateOrDefault(string? value)
    {
        var v = (value ?? string.Empty).Trim().ToLowerInvariant();
        return DocumentTemplateCodes.Contains(v) ? v : "classic";
    }

    public async Task<TenantBranding> GetBrandingAsync(int tenantId, CancellationToken ct = default)
    {
        var tenant = await _db.Tenants.AsNoTracking().FirstOrDefaultAsync(t => t.TenantId == tenantId, ct);
        if (tenant == null) return new TenantBranding(false, "Tenant not found.", null, null, string.Empty);
        var (reg, unavailable) = await BrandingDatabaseAsync(tenantId, ct);
        if (reg == null) return new TenantBranding(false, unavailable, null, null, tenant.TenantName);
        try
        {
            var values = await ReadBrandingSettingsAsync(reg, ct);
            var name = values.GetValueOrDefault(BrandingNameKey);
            var logo = values.GetValueOrDefault(BrandingLogoKey);
            await CacheBrandingAsync(tenantId, name, logo, ct);
            return new TenantBranding(true, null, name, logo, tenant.TenantName,
                TemplateOrDefault(values.GetValueOrDefault(TemplateQuotationKey)),
                TemplateOrDefault(values.GetValueOrDefault(TemplateInvoiceKey)),
                TemplateOrDefault(values.GetValueOrDefault(TemplateReceiptKey)));
        }
        catch (Exception ex) when (ex is SqlException or InvalidOperationException)
        {
            _logger.LogWarning(ex, "Branding of tenant {TenantId} could not be read", tenantId);
            return new TenantBranding(false, $"{reg.DatabaseName} cannot be opened: {ex.Message}", null, null, tenant.TenantName);
        }
    }

    private async Task<Dictionary<string, string?>> ReadBrandingSettingsAsync(TenantDatabase reg, CancellationToken ct)
    {
        await using var conn = new SqlConnection(TenantConnection(reg));
        await conn.OpenAsync(ct);
        await using var cmd = new SqlCommand(
            "SELECT SettingKey, SettingValue FROM dbo.ApplicationSettings WHERE SettingKey IN (@name, @logo, @tq, @ti, @tr) AND IsActive = 1;", conn);
        cmd.Parameters.AddWithValue("@name", BrandingNameKey);
        cmd.Parameters.AddWithValue("@logo", BrandingLogoKey);
        cmd.Parameters.AddWithValue("@tq", TemplateQuotationKey);
        cmd.Parameters.AddWithValue("@ti", TemplateInvoiceKey);
        cmd.Parameters.AddWithValue("@tr", TemplateReceiptKey);
        var values = new Dictionary<string, string?>(StringComparer.OrdinalIgnoreCase);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        while (await r.ReadAsync(ct))
            values[r.GetString(0)] = r.IsDBNull(1) ? null : r.GetString(1);
        return values;
    }

    public async Task<TenantDatabaseRunResult> SetBrandingAsync(int tenantId, string? companyName, string? logoDataUrl, CancellationToken ct = default,
        string? quotationTemplate = null, string? invoiceTemplate = null, string? receiptTemplate = null)
    {
        var tenant = await _db.Tenants.AsNoTracking().FirstOrDefaultAsync(t => t.TenantId == tenantId, ct);
        if (tenant == null) return new(false, "Tenant not found.");
        if (BrandingLogo.NameError(companyName) is string nameError) return new(false, nameError);
        if (BrandingLogo.Error(logoDataUrl) is string logoError) return new(false, logoError);
        foreach (var tpl in new[] { quotationTemplate, invoiceTemplate, receiptTemplate })
            if (!string.IsNullOrWhiteSpace(tpl) && !DocumentTemplateCodes.Contains(tpl.Trim().ToLowerInvariant()))
                return new(false, "Template must be Classic, Modern, Elegant or Minimal.");
        var (reg, unavailable) = await BrandingDatabaseAsync(tenantId, ct);
        if (reg == null) return new(false, unavailable ?? "This tenant has no database yet.");

        var name = BrandingLogo.CleanName(companyName) ?? tenant.TenantName;   // Business Panel always shows a company name
        var logo = BrandingLogo.CleanLogo(logoDataUrl);
        try
        {
            await using var conn = new SqlConnection(TenantConnection(reg));
            await conn.OpenAsync(ct);
            await UpsertSettingAsync(conn, BrandingNameKey, name, ct);
            await UpsertSettingAsync(conn, BrandingLogoKey, logo, ct);
            if (!string.IsNullOrWhiteSpace(quotationTemplate)) await UpsertSettingAsync(conn, TemplateQuotationKey, TemplateOrDefault(quotationTemplate), ct);
            if (!string.IsNullOrWhiteSpace(invoiceTemplate)) await UpsertSettingAsync(conn, TemplateInvoiceKey, TemplateOrDefault(invoiceTemplate), ct);
            if (!string.IsNullOrWhiteSpace(receiptTemplate)) await UpsertSettingAsync(conn, TemplateReceiptKey, TemplateOrDefault(receiptTemplate), ct);
            await CacheBrandingAsync(tenantId, name, logo, ct);
            return new(true, logo == null
                ? $"Saved - the Business Panel shows \"{name}\" with the Bliss Point logo."
                : $"Saved - the Business Panel shows \"{name}\" with this logo. Users see it after their next sign-in or page refresh.");
        }
        catch (Exception ex) when (ex is SqlException or InvalidOperationException)
        {
            _logger.LogWarning(ex, "Branding of tenant {TenantId} could not be saved", tenantId);
            return new(false, $"Could not save in {reg.DatabaseName}: {ex.Message}");
        }
    }

    // ---- default password for new Business Panel users (tenant script 060) ----

    private const string DefaultPasswordHashKey = "Users.DefaultPasswordHash";

    public async Task<TenantDefaultPassword> GetDefaultPasswordAsync(int tenantId, CancellationToken ct = default)
    {
        var (reg, unavailable) = await BrandingDatabaseAsync(tenantId, ct);
        if (reg == null) return new(false, unavailable ?? "This tenant has no database yet.", false, null);
        try
        {
            await using var conn = new SqlConnection(TenantConnection(reg));
            await conn.OpenAsync(ct);
            await using var cmd = new SqlCommand(
                "SELECT TOP (1) ModifiedDate FROM dbo.ApplicationSettings WHERE SettingKey = @key AND IsActive = 1 AND NULLIF(SettingValue, N'') IS NOT NULL;", conn);
            cmd.Parameters.Add("@key", System.Data.SqlDbType.NVarChar, 100).Value = DefaultPasswordHashKey;
            var o = await cmd.ExecuteScalarAsync(ct);
            return o is null ? new(true, null, false, null) : new(true, null, true, o is DBNull ? null : Convert.ToDateTime(o));
        }
        catch (Exception ex) when (ex is SqlException or InvalidOperationException)
        {
            _logger.LogWarning(ex, "Default password of tenant {TenantId} could not be read", tenantId);
            return new(false, $"{reg.DatabaseName} cannot be opened: {ex.Message}", false, null);
        }
    }

    public async Task<TenantDatabaseRunResult> SetDefaultPasswordAsync(int tenantId, string? password, CancellationToken ct = default)
    {
        var clear = string.IsNullOrEmpty(password);
        if (!clear)
        {
            if (password!.Length < 8) return new(false, "The default password needs at least 8 characters.");
            if (password.Length > 100) return new(false, "The default password is too long (100 characters at most).");
            if (!password.Any(char.IsLetter) || !password.Any(char.IsDigit)) return new(false, "Use letters and at least one digit in the default password.");
        }
        var (reg, unavailable) = await BrandingDatabaseAsync(tenantId, ct);
        if (reg == null) return new(false, unavailable ?? "This tenant has no database yet.");
        try
        {
            await using var conn = new SqlConnection(TenantConnection(reg));
            await conn.OpenAsync(ct);
            await UpsertSettingAsync(conn, DefaultPasswordHashKey, clear ? null : BCrypt.Net.BCrypt.HashPassword(password), ct);
            _logger.LogInformation("Default password for new users of tenant {TenantId} {Action}", tenantId, clear ? "cleared" : "set");
            return new(true, clear
                ? "Default password cleared - a password must be typed for each new user."
                : "Saved - new users added without a password get this one and must change it at their first sign-in.");
        }
        catch (Exception ex) when (ex is SqlException or InvalidOperationException)
        {
            _logger.LogWarning(ex, "Default password of tenant {TenantId} could not be saved", tenantId);
            return new(false, $"Could not save in {reg.DatabaseName}: {ex.Message}");
        }
    }

    /// <summary>Insert / update one tenant setting; a null value removes it.</summary>
    private static async Task UpsertSettingAsync(SqlConnection conn, string key, string? value, CancellationToken ct)
    {
        await using var cmd = new SqlCommand(@"
IF @value IS NULL
    DELETE dbo.ApplicationSettings WHERE SettingKey = @key;
ELSE
    MERGE dbo.ApplicationSettings AS t
    USING (SELECT @key AS SettingKey, @value AS SettingValue) AS s ON t.SettingKey = s.SettingKey
    WHEN MATCHED THEN UPDATE SET SettingValue = s.SettingValue, IsActive = 1, ModifiedDate = SYSUTCDATETIME()
    WHEN NOT MATCHED THEN INSERT (SettingKey, SettingValue, IsActive, ModifiedDate) VALUES (s.SettingKey, s.SettingValue, 1, SYSUTCDATETIME());", conn);
        cmd.Parameters.Add("@key", System.Data.SqlDbType.NVarChar, 100).Value = key;
        cmd.Parameters.Add("@value", System.Data.SqlDbType.NVarChar, -1).Value = (object?)value ?? DBNull.Value;
        await cmd.ExecuteNonQueryAsync(ct);
    }

    // ---- SuperAdminPanel copy of each tenant's name + logo, for the Tenants list (no need to open every tenant database)

    private const string BrandingCacheEnsureSql = @"
IF OBJECT_ID(N'dbo.TenantBrandingCache', N'U') IS NULL
CREATE TABLE dbo.TenantBrandingCache
(
    TenantId     INT            NOT NULL CONSTRAINT PK_TenantBrandingCache PRIMARY KEY,
    CompanyName  NVARCHAR(150)  NULL,
    LogoDataUrl  NVARCHAR(MAX)  NULL,
    UpdatedAt    DATETIME2(0)   NOT NULL CONSTRAINT DF_TenantBrandingCache_UpdatedAt DEFAULT (SYSUTCDATETIME())
);";

    private async Task CacheBrandingAsync(int tenantId, string? name, string? logo, CancellationToken ct)
    {
        try
        {
            await using var conn = new SqlConnection(BaseConnectionString);
            await conn.OpenAsync(ct);
            await using var cmd = new SqlCommand(BrandingCacheEnsureSql + @"
MERGE dbo.TenantBrandingCache AS t
USING (SELECT @t AS TenantId) AS s ON t.TenantId = s.TenantId
WHEN MATCHED AND (ISNULL(t.CompanyName, N'') <> ISNULL(@name, N'') OR ISNULL(t.LogoDataUrl, N'') <> ISNULL(@logo, N''))
    THEN UPDATE SET CompanyName = @name, LogoDataUrl = @logo, UpdatedAt = SYSUTCDATETIME()
WHEN NOT MATCHED THEN INSERT (TenantId, CompanyName, LogoDataUrl, UpdatedAt) VALUES (@t, @name, @logo, SYSUTCDATETIME());", conn);
            cmd.Parameters.AddWithValue("@t", tenantId);
            cmd.Parameters.Add("@name", System.Data.SqlDbType.NVarChar, 150).Value = (object?)name ?? DBNull.Value;
            cmd.Parameters.Add("@logo", System.Data.SqlDbType.NVarChar, -1).Value = (object?)logo ?? DBNull.Value;
            await cmd.ExecuteNonQueryAsync(ct);
        }
        catch (SqlException ex)
        {
            _logger.LogWarning(ex, "Branding copy of tenant {TenantId} could not be saved in SuperAdminPanel", tenantId);
        }
    }

    public async Task<List<TenantBrandingSummary>> GetBrandingSummaryAsync(CancellationToken ct = default)
    {
        var list = new Dictionary<int, TenantBrandingSummary>();
        await using (var conn = new SqlConnection(BaseConnectionString))
        {
            await conn.OpenAsync(ct);
            await using var cmd = new SqlCommand(BrandingCacheEnsureSql +
                " SELECT TenantId, CompanyName, CAST(CASE WHEN LogoDataUrl IS NULL THEN 0 ELSE 1 END AS BIT), UpdatedAt FROM dbo.TenantBrandingCache;", conn);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            while (await r.ReadAsync(ct))
                list[r.GetInt32(0)] = new TenantBrandingSummary(r.GetInt32(0), r.IsDBNull(1) ? null : r.GetString(1), r.GetBoolean(2), r.GetDateTime(3));
        }

        // tenants never seen yet (branding set before the copy existed): read their databases once
        List<TenantDatabase> missing;
        try
        {
            missing = await _db.TenantDatabases.AsNoTracking()
                .Where(d => d.ProvisioningStep > StepSchema && d.IsEnabled)
                .ToListAsync(ct);
        }
        catch (SqlException) { missing = new(); }
        foreach (var reg in missing.Where(m => !list.ContainsKey(m.TenantId)).Take(25))
        {
            try
            {
                var values = await ReadBrandingSettingsAsync(reg, ct);
                var name = values.GetValueOrDefault(BrandingNameKey);
                var logo = values.GetValueOrDefault(BrandingLogoKey);
                await CacheBrandingAsync(reg.TenantId, name, logo, ct);
                list[reg.TenantId] = new TenantBrandingSummary(reg.TenantId, name, logo != null, DateTime.UtcNow);
            }
            catch (Exception ex) when (ex is SqlException or InvalidOperationException)
            {
                _logger.LogDebug(ex, "Branding of tenant {TenantId} skipped for the list", reg.TenantId);
            }
        }
        return list.Values.OrderBy(v => v.TenantId).ToList();
    }

    public async Task<(byte[] Bytes, string ContentType, DateTime UpdatedAt)?> GetCachedLogoAsync(int tenantId, CancellationToken ct = default)
    {
        await using var conn = new SqlConnection(BaseConnectionString);
        await conn.OpenAsync(ct);
        await using var cmd = new SqlCommand(BrandingCacheEnsureSql + " SELECT LogoDataUrl, UpdatedAt FROM dbo.TenantBrandingCache WHERE TenantId = @t;", conn);
        cmd.Parameters.AddWithValue("@t", tenantId);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        if (!await r.ReadAsync(ct) || r.IsDBNull(0)) return null;
        var match = System.Text.RegularExpressions.Regex.Match(r.GetString(0), @"^data:(?<type>image/[a-z0-9.+-]+);base64,(?<data>.+)$", System.Text.RegularExpressions.RegexOptions.IgnoreCase | System.Text.RegularExpressions.RegexOptions.Singleline);
        if (!match.Success) return null;
        try { return (Convert.FromBase64String(match.Groups["data"].Value.Trim()), match.Groups["type"].Value.ToLowerInvariant(), r.GetDateTime(1)); }
        catch (FormatException) { return null; }
    }

    /// <summary>The tenant's registry row once its database has the settings table (schema step done), else why not.</summary>
    private async Task<(TenantDatabase? Reg, string? Unavailable)> BrandingDatabaseAsync(int tenantId, CancellationToken ct)
    {
        TenantDatabase? reg;
        try { reg = await _db.TenantDatabases.AsNoTracking().FirstOrDefaultAsync(r => r.TenantId == tenantId, ct); }
        catch (SqlException) { reg = null; }
        if (reg == null) return (null, "This tenant has no database yet - provision it first.");
        if (reg.ProvisioningStep <= StepSchema)
            return (null, $"Available once provisioning has built {reg.DatabaseName} (schema step).");
        return (reg, null);
    }

    public async Task<List<TenantProvisioningStepInfo>> GetStepsAsync(int tenantId, CancellationToken ct = default)
    {
        var list = new List<TenantProvisioningStepInfo>();
        try
        {
            await using var conn = new SqlConnection(BaseConnectionString);
            await conn.OpenAsync(ct);
            await using var cmd = new SqlCommand(
                "SELECT StepNo, StepName, StartedDate, CompletedDate, Detail FROM dbo.TenantProvisioningSteps WHERE TenantId = @t ORDER BY StepNo", conn);
            cmd.Parameters.AddWithValue("@t", tenantId);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            while (await r.ReadAsync(ct))
                list.Add(new TenantProvisioningStepInfo(r.GetInt32(0), r.GetString(1),
                    r.IsDBNull(2) ? null : r.GetDateTime(2), r.IsDBNull(3) ? null : r.GetDateTime(3), r.IsDBNull(4) ? null : r.GetString(4)));
        }
        catch (SqlException) { /* table not created yet */ }
        return list;
    }

    /// <summary>Upserts one row of dbo.TenantProvisioningSteps. overwrite = false keeps an existing row as it is
    /// (so the first completion time stays); true replaces it (the step really ran again and changed something).</summary>
    private async Task RecordStepAsync(int tenantId, int stepNo, DateTime started, DateTime completed, string? detail, bool overwrite, CancellationToken ct)
    {
        try
        {
            await using var conn = new SqlConnection(BaseConnectionString);
            await conn.OpenAsync(ct);
            await using var cmd = new SqlCommand(@"
MERGE dbo.TenantProvisioningSteps AS t
USING (SELECT @t AS TenantId, @n AS StepNo) AS s ON t.TenantId = s.TenantId AND t.StepNo = s.StepNo
WHEN MATCHED AND @o = 1 THEN UPDATE SET StepName = @name, StartedDate = @s, CompletedDate = @c, Detail = @d
WHEN NOT MATCHED THEN INSERT (TenantId, StepNo, StepName, StartedDate, CompletedDate, Detail) VALUES (@t, @n, @name, @s, @c, @d);", conn);
            cmd.Parameters.AddWithValue("@t", tenantId);
            cmd.Parameters.AddWithValue("@n", stepNo);
            cmd.Parameters.AddWithValue("@name", StepNames[stepNo]);
            cmd.Parameters.AddWithValue("@s", started);
            cmd.Parameters.AddWithValue("@c", completed);
            cmd.Parameters.AddWithValue("@d", (object?)(detail is { Length: > 500 } ? detail[..500] : detail) ?? DBNull.Value);
            cmd.Parameters.AddWithValue("@o", overwrite);
            await cmd.ExecuteNonQueryAsync(ct);
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Could not record provisioning step {Step} for tenant {TenantId}", stepNo, tenantId);
        }
    }

    // ------------------------------------------------------------------ progress (read-only)

    private static readonly Regex CreateObject = new(
        @"\bCREATE\s+(?:OR\s+ALTER\s+)?(TABLE|VIEW|PROCEDURE|PROC|FUNCTION|TRIGGER)\s+(?:\[?dbo\]?\s*\.\s*)?\[?([A-Za-z0-9_]+)\]?",
        RegexOptions.IgnoreCase | RegexOptions.Compiled);

    /// <summary>A later script can retire an object an earlier one created (e.g. 008_Remove_Customer_Activity.sql
    /// dropping what 005_Customer_Management.sql made) - matched so GetProgressAsync stops expecting it forever.</summary>
    private static readonly Regex DropObject = new(
        @"\bDROP\s+(TABLE|VIEW|PROCEDURE|PROC|FUNCTION|TRIGGER)\s+(?:IF\s+EXISTS\s+)?(?:\[?dbo\]?\s*\.\s*)?\[?([A-Za-z0-9_]+)\]?",
        RegexOptions.IgnoreCase | RegexOptions.Compiled);

    public async Task<TenantDatabaseProgress?> GetProgressAsync(int tenantId, CancellationToken ct = default)
    {
        if (!await _db.Tenants.AnyAsync(t => t.TenantId == tenantId, ct)) return null;
        TenantDatabase? reg = null;
        try { reg = await _db.TenantDatabases.AsNoTracking().FirstOrDefaultAsync(r => r.TenantId == tenantId, ct); }
        catch (SqlException) { /* registry table not created yet */ }

        // 1. What the scripts say the database should have.
        var expected = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var file in ScriptFiles("Schema"))
        {
            var text = StripComments(await File.ReadAllTextAsync(file, ct));
            // A DROP can retire what an earlier CREATE (same file or an earlier-numbered one) expected - e.g.
            // 008_Remove_Customer_Activity.sql dropping what 005_Customer_Management.sql made. Processed in the
            // order they appear (not creates-then-drops), since many scripts DROP-then-CREATE the same object in
            // place (the usual way to "ALTER" a function/view/trigger here) and that net effect must still expect it.
            var ops = CreateObject.Matches(text).Cast<Match>().Select(m => (m.Index, Create: true, m))
                .Concat(DropObject.Matches(text).Cast<Match>().Select(m => (m.Index, Create: false, m)))
                .OrderBy(o => o.Index);
            foreach (var (_, isCreate, m) in ops)
            {
                var type = m.Groups[1].Value.ToUpperInvariant() switch
                {
                    "TABLE" => "Table", "VIEW" => "View", "FUNCTION" => "Function", "TRIGGER" => "Trigger", _ => "Procedure",
                };
                var name = m.Groups[2].Value;
                if (isCreate) expected[name] = type;
                else if (expected.TryGetValue(name, out var existingType) && existingType == type) expected.Remove(name);
            }
        }

        var dbName = reg?.DatabaseName;
        var template = TemplateDatabase;
        var existing = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var rows = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        var templateRows = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        var versions = new Dictionary<string, (string Kind, string Checksum, DateTime Applied)>(StringComparer.OrdinalIgnoreCase);
        bool dbExists = false, templateExists = false;

        await using (var master = new SqlConnection(ConnectionFor("master")))
        {
            await master.OpenAsync(ct);
            async Task<bool> Exists(string? n)
            {
                if (string.IsNullOrEmpty(n)) return false;
                await using var c = new SqlCommand("SELECT DB_ID(@n)", master);
                c.Parameters.AddWithValue("@n", n);
                return await c.ExecuteScalarAsync(ct) is not (null or DBNull);
            }
            // A database on another server cannot be looked up here - opening it below tells whether it is there.
            dbExists = !string.IsNullOrWhiteSpace(reg?.DbServer) || await Exists(dbName);
            templateExists = template.Length > 0 && await Exists(template);
        }

        const string RowCounts = @"SELECT t.name, SUM(p.rows) FROM {0}sys.tables t
JOIN {0}sys.partitions p ON p.object_id = t.object_id AND p.index_id IN (0, 1)
WHERE t.schema_id = 1 GROUP BY t.name;";

        string? openError = null;
        if (dbExists)
        try
        {
            await using var conn = new SqlConnection(TenantConnection(reg!));
            await conn.OpenAsync(ct);
            await using (var cmd = new SqlCommand(
                "SELECT name, type FROM sys.objects WHERE schema_id = SCHEMA_ID(N'dbo') AND type IN ('U','V','P','FN','IF','TF','TR')", conn))
            await using (var r = await cmd.ExecuteReaderAsync(ct))
                while (await r.ReadAsync(ct)) existing[r.GetString(0)] = r.GetString(1).Trim();

            await using (var cmd = new SqlCommand(string.Format(RowCounts, ""), conn))
            await using (var r = await cmd.ExecuteReaderAsync(ct))
                while (await r.ReadAsync(ct)) rows[r.GetString(0)] = Convert.ToInt64(r.GetValue(1));

            if (existing.ContainsKey("SchemaVersions"))
            {
                await using var cmd = new SqlCommand("SELECT ScriptName, Kind, Checksum, AppliedDate FROM dbo.SchemaVersions", conn);
                await using var r = await cmd.ExecuteReaderAsync(ct);
                while (await r.ReadAsync(ct))
                    versions[r.GetString(1) + "|" + r.GetString(0)] = (r.GetString(1), r.GetString(2), r.GetDateTime(3));
            }
        }
        catch (Exception ex) when (ex is SqlException or InvalidOperationException)
        {
            // e.g. the database user cannot sign in - show what is known instead of failing the screen
            openError = $"{dbName} cannot be opened with {WhoText(reg!)}: {ex.Message}";
        }

        if (templateExists)
        {
            await using var conn = new SqlConnection(ConnectionFor("master"));
            await conn.OpenAsync(ct);
            await using var cmd = new SqlCommand(string.Format(RowCounts, Q(template) + "."), conn);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            while (await r.ReadAsync(ct)) templateRows[r.GetString(0)] = Convert.ToInt64(r.GetValue(1));
        }

        var objects = expected
            .Select(e => new TenantDatabaseObjectProgress(e.Key, e.Value, existing.ContainsKey(e.Key),
                e.Value == "Table" && rows.TryGetValue(e.Key, out var n) ? n : null))
            .OrderBy(o => TypeOrder(o.Type)).ThenBy(o => o.Name, StringComparer.OrdinalIgnoreCase)
            .ToList();

        var masterData = TemplateTables
            .Select(t =>
            {
                var done = versions.TryGetValue("Template|copy:" + t, out var v);
                return new TenantMasterDataProgress(t, done, done ? v.Applied : null,
                    rows.TryGetValue(t, out var tr) ? tr : null,
                    templateRows.TryGetValue(t, out var mr) ? mr : null);
            })
            .ToList();

        var scripts = new List<TenantScriptProgress>();
        foreach (var kind in new[] { "Schema", "MasterData" })
        {
            foreach (var file in ScriptFiles(kind))
            {
                var name = Path.GetFileName(file);
                var sum = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(await File.ReadAllTextAsync(file, ct))));
                if (!versions.TryGetValue(kind + "|" + name, out var v)) scripts.Add(new(kind, name, "Pending", null));
                else if (!string.Equals(v.Checksum, sum, StringComparison.OrdinalIgnoreCase)) scripts.Add(new(kind, name, "Changed", v.Applied));
                else scripts.Add(new(kind, name, "Applied", v.Applied));
            }
        }

        return new TenantDatabaseProgress(tenantId, dbName, dbExists, template.Length > 0 ? template : null, templateExists,
            reg?.ProvisioningStep ?? 0, reg?.Status, openError ?? reg?.LastError, reg?.LastMigratedDate, DateTime.UtcNow,
            objects, masterData, scripts);
    }

    private static int TypeOrder(string type) => type switch { "Table" => 0, "View" => 1, "Function" => 2, "Procedure" => 3, _ => 4 };

    /// <summary>Removes -- and /* */ comments so commented-out CREATE statements are not counted.</summary>
    private static string StripComments(string sql)
    {
        var noBlock = Regex.Replace(sql, @"/\*.*?\*/", " ", RegexOptions.Singleline);
        return Regex.Replace(noBlock, @"--[^\r\n]*", " ");
    }

    // ------------------------------------------------------------------ the run

    private async Task<TenantDatabaseRunResult> RunAsync(int tenantId, bool forceSeed, CancellationToken ct)
    {
        await EnsureRegistryTableAsync(ct);
        var tenant = await _db.Tenants.AsNoTracking().FirstOrDefaultAsync(t => t.TenantId == tenantId, ct);
        if (tenant == null) return new(false, "Tenant not found.");

        var reg = await _db.TenantDatabases.FirstOrDefaultAsync(r => r.TenantId == tenantId, ct);
        if (reg == null)
        {
            reg = new TenantDatabase
            {
                TenantId = tenantId,
                DatabaseName = await UniqueDatabaseNameAsync(tenant.TenantCode, ct),
                DatabaseMode = DefaultMode,
                ServerName = new SqlConnectionStringBuilder(BaseConnectionString).DataSource,
                Status = "Pending",
                IsEnabled = true,
                CreatedDate = DateTime.UtcNow,
            };
            _db.TenantDatabases.Add(reg);
            await _db.SaveChangesAsync(ct);
        }

        var applied = new List<string>();
        // "Tenant registered" is done once a registry row exists - a failure from here on shows on "Database created".
        if (reg.ProvisioningStep < StepDatabase) reg.ProvisioningStep = StepDatabase;
        reg.Status = "Running";
        reg.ModifiedDate = DateTime.UtcNow;
        await _db.SaveChangesAsync(ct);
        await RecordStepAsync(tenantId, StepRegistered, tenant.CreatedDate, tenant.CreatedDate, null, overwrite: false, ct);
        try
        {
            // Each step is saved as soon as it is done, with its start / finish time
            // (dbo.TenantProvisioningSteps), so the Control Center shows live progress.

            // 1. Database
            var t0 = DateTime.UtcNow;
            bool created;
            if (reg.DatabaseMode == TenantDatabaseModes.Manual)
            {
                // Manual: created by the operator (e.g. Plesk) - only check it is there and usable.
                var firstTime = reg.ProvisioningStep <= StepDatabase;
                await EnsureManualDatabaseUsableAsync(reg, ct);
                created = firstTime;
            }
            else
            {
                created = await new ProvisioningServerStore(_config).GetCredentialsAsync(ct) is { } provisioning
                    ? await CreateWithProvisioningLoginAsync(reg, provisioning.Login, provisioning.Password, ct)
                    : HasCreatedLogin(reg) ? false   // created earlier with a provisioning login that is switched off now
                    : await CreateDatabaseAutomaticAsync(reg.DatabaseName, ct);
            }
            await EnsureVersionsTableAsync(reg, ct);
            await StepDoneAsync(reg, StepDatabase, t0,
                created ? (reg.DatabaseMode != TenantDatabaseModes.Manual ? reg.DatabaseName
                    : HasOwnLogin(reg) ? $"{reg.DatabaseName} (created manually, user {reg.DbUser})" : $"{reg.DatabaseName} (created manually)") : null,
                created, ct);

            // 2. Schema - each new script once, in order; a changed one is reported, never re-run.
            t0 = DateTime.UtcNow;
            var schema = await ApplyScriptsAsync(reg, "Schema", rerunChanged: false, forceAll: false, ct);
            if (await CompatibilityWarningAsync(reg, ct) is string compatibility) schema.Warnings.Add(compatibility);
            applied.AddRange(schema.Applied);
            if (schema.Last != null) reg.SchemaVersion = schema.Last;
            await StepDoneAsync(reg, StepSchema, t0, schema.Applied.Count > 0 ? string.Join(", ", schema.Applied) : null, schema.Applied.Count > 0, ct);

            // 3. Master data - copied from the template database, then MasterData scripts
            //    (new or changed ones; all of them on Re-seed).
            t0 = DateTime.UtcNow;
            var copy = await CopyTemplateDataAsync(reg, forceSeed, ct);
            applied.AddRange(copy.Applied);
            var seed = await ApplyScriptsAsync(reg, "MasterData", rerunChanged: true, forceAll: forceSeed, ct);
            applied.AddRange(seed.Applied);
            if (seed.Last != null) reg.SeedVersion = seed.Last;
            else if (copy.Last != null && reg.SeedVersion == null) reg.SeedVersion = copy.Last;
            var seeded = copy.Applied.Count + seed.Applied.Count;
            await StepDoneAsync(reg, StepMasterData, t0, seeded > 0 ? $"{copy.Applied.Count} table(s) copied, {seed.Applied.Count} script(s)" : null, seeded > 0, ct);

            // 4. Tenant settings - company name / code, date format, time zone, currency, contact
            //    into the tenant's dbo.ApplicationSettings (keys "Tenant.*").
            t0 = DateTime.UtcNow;
            var settings = await ApplyTenantSettingsAsync(reg, tenant, ct);
            if (settings.Changed) applied.Add("Settings: " + settings.Detail);
            await StepDoneAsync(reg, StepSettings, t0, settings.Detail, settings.Changed, ct);

            // 5. Menus & modules - the menus assigned on Provision tenant / Control Center (every run,
            //    so a change made there reaches the tenant database by itself).
            t0 = DateTime.UtcNow;
            var menus = await ApplyMenusAsync(reg, tenantId, ct);
            if (menus.Changed) applied.Add("Menus: " + menus.Detail);
            await StepDoneAsync(reg, StepMenus, t0, menus.Detail, menus.Changed, ct);

            // 6. Administrator role - full rights on exactly those menus; other roles lose switched-off menus.
            t0 = DateTime.UtcNow;
            var role = await ApplyRolePermissionsAsync(reg, ct);
            if (role.Changed) applied.Add("Role: " + role.Detail);
            await StepDoneAsync(reg, StepRole, t0, role.Detail, role.Changed, ct);

            // 7. Owner user - the login entered on Provision tenant, with the Administrator role.
            if (reg.OwnerUserId == null && !string.IsNullOrEmpty(reg.OwnerEmail) && !string.IsNullOrEmpty(reg.OwnerPasswordHash))
            {
                t0 = DateTime.UtcNow;
                reg.OwnerUserId = await EnsureOwnerAsync(reg, ct);
                reg.OwnerPasswordHash = null;   // the hash now lives only in the tenant's dbo.Users
                applied.Add($"Owner {reg.OwnerEmail}");
                await StepDoneAsync(reg, StepOwner, t0, reg.OwnerEmail, true, ct);
            }
            // 8. Verify - done by the operator on the Control Center (VerifyAsync).

            // Business Panel access - every run, so tenants made before this catch up by themselves:
            // owner e-mail in the login directory, Business Panel API login allowed into the database.
            var access = await EnsureBusinessPanelAccessAsync(reg, ct);

            var warnings = schema.Warnings.Concat(copy.Warnings).Concat(menus.Warnings).Concat(access).ToList();
            reg.Status = "Ready";
            reg.LastError = warnings.Count > 0 ? string.Join(" ", warnings) : null;
            reg.LastMigratedDate = DateTime.UtcNow;
            reg.ModifiedDate = DateTime.UtcNow;
            await _db.SaveChangesAsync(ct);

            if (applied.Count > 0)
                _logger.LogInformation("Tenant {TenantId} database {Db}: applied {Scripts}", tenantId, reg.DatabaseName, string.Join(", ", applied));
            return new(true, applied.Count > 0 ? $"{reg.DatabaseName}: {applied.Count} change(s) applied." : $"{reg.DatabaseName} is up to date.");
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Tenant {TenantId} database {Db} failed", tenantId, reg.DatabaseName);
            reg.Status = "Failed";
            reg.LastError = ex.Message;
            reg.ModifiedDate = DateTime.UtcNow;
            await _db.SaveChangesAsync(ct);
            return new(false, $"{reg.DatabaseName}: {ex.Message}");
        }
    }

    /// <summary>Marks a step done: moves ProvisioningStep past it, saves, and records its times
    /// (replacing earlier times only when the step really changed something this run).</summary>
    private async Task StepDoneAsync(TenantDatabase reg, int step, DateTime started, string? detail, bool changed, CancellationToken ct)
    {
        if (reg.ProvisioningStep < step + 1) reg.ProvisioningStep = step + 1;
        reg.ModifiedDate = DateTime.UtcNow;
        await _db.SaveChangesAsync(ct);
        await RecordStepAsync(reg.TenantId, step, started, DateTime.UtcNow, detail, overwrite: changed, ct);
    }

    private sealed record ScriptRun(List<string> Applied, string? Last, List<string> Warnings);

    private static readonly Regex SequentialKeyOption = new(@",\s*OPTIMIZE_FOR_SEQUENTIAL_KEY\s*=\s*(?:ON|OFF)", RegexOptions.IgnoreCase | RegexOptions.Compiled);

    /// <summary>Major version of the connected SQL Server (13 = 2016, 14 = 2017, 15 = 2019, 16 = 2022).</summary>
    private static int ServerMajorVersion(SqlConnection conn) =>
        int.TryParse(conn.ServerVersion?.Split('.')[0], out var major) ? major : 99;

    /// <summary>
    /// Scripts scripted from a newer SQL Server (SSMS "Generate Scripts") carry index options older servers reject:
    /// OPTIMIZE_FOR_SEQUENTIAL_KEY needs SQL Server 2019 (15) - removed before running on older servers.
    /// Features with no safe automatic rewrite (e.g. STRING_AGG, 2017+) must be avoided in the scripts themselves.
    /// </summary>
    private static string ForServerVersion(string sql, int serverMajor) =>
        serverMajor < 15 ? SequentialKeyOption.Replace(sql, string.Empty) : sql;

    /// <summary>The steps of scripts 037, 050 and 051 that create / change / drop the branch filter (row-level security).</summary>
    private static readonly Regex NoExecStep = new(@"\bSET\s+NOEXEC\b", RegexOptions.IgnoreCase | RegexOptions.Compiled);

    private static readonly Regex BranchFilterStep = new(@"\b(CREATE|ALTER|DROP)\s+SECURITY\s+POLICY\b", RegexOptions.IgnoreCase | RegexOptions.Compiled);

    /// <summary>
    /// The branch filter needs db_owner (or ALTER ANY SECURITY POLICY). A Plesk "Read and Write" user does not have it:
    /// then the filter steps are left out (everything else runs) and the company works without branch privacy until the
    /// owner rights are given and the filter is turned on (EnableBranchFilterAsync - also automatic on the next run).
    /// </summary>
    private static async Task<bool> CanCreateBranchFilterAsync(SqlConnection conn, SqlTransaction? tx, CancellationToken ct)
    {
        await using var cmd = new SqlCommand(
            "SELECT CASE WHEN ISNULL(IS_ROLEMEMBER(N'db_owner'), 0) = 1 " +
            "OR ISNULL(HAS_PERMS_BY_NAME(DB_NAME(), N'DATABASE', N'ALTER ANY SECURITY POLICY'), 0) = 1 THEN 1 ELSE 0 END", conn, tx);
        return Convert.ToInt32(await cmd.ExecuteScalarAsync(ct)) == 1;
    }

    private string BranchFilterOffText(TenantDatabase reg)
    {
        var user = HasOwnLogin(reg) ? reg.DbUser : SqlLogin ?? "the API login";
        return $"Branch filter is OFF: {WhoText(reg)} is not the owner of {reg.DatabaseName}, so users of one branch can see the other " +
               $"branches' customers (no difference for a company with one branch). Everything else is set up. To turn it on: have the " +
               $"SQL Server administrator run USE [{reg.DatabaseName}]; ALTER ROLE db_owner ADD MEMBER [{user}]; - it then turns on by itself within about 10 minutes.";
    }

    /// <summary>Runs the batches of one script; without owner rights the branch-filter batches are left out (returns how many).</summary>
    private static async Task<int> RunBatchesAsync(SqlConnection conn, SqlTransaction tx, string sql, int serverMajor, bool canFilter, CancellationToken ct)
    {
        var skipped = 0;
        foreach (var batch in GoSplitter.Split(ForServerVersion(sql, serverMajor)).Select(b => b.Trim()).Where(b => b.Length > 0))
        {
            if (!canFilter && BranchFilterStep.IsMatch(batch)) { skipped++; continue; }
            await using var cmd = new SqlCommand(batch, conn, tx) { CommandTimeout = 600 };
            await cmd.ExecuteNonQueryAsync(ct);
        }
        return skipped;
    }

    private async Task<ScriptRun> ApplyScriptsAsync(TenantDatabase reg, string kind, bool rerunChanged, bool forceAll, CancellationToken ct)
    {
        var files = ScriptFiles(kind);
        var applied = new List<string>();
        var warnings = new List<string>();
        string? last = null;

        await using var conn = new SqlConnection(TenantConnection(reg));
        await conn.OpenAsync(ct);
        var serverMajor = ServerMajorVersion(conn);
        var canFilter = await CanCreateBranchFilterAsync(conn, null, ct);
        var filterSkipped = 0;
        var done = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        await using (var read = new SqlCommand("SELECT ScriptName, Checksum FROM dbo.SchemaVersions WHERE Kind = @kind", conn))
        {
            read.Parameters.AddWithValue("@kind", kind);
            await using var r = await read.ExecuteReaderAsync(ct);
            while (await r.ReadAsync(ct)) done[r.GetString(0)] = r.GetString(1);
        }

        foreach (var file in files)
        {
            var name = Path.GetFileName(file);
            var sql = await File.ReadAllTextAsync(file, ct);
            var checksum = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(sql)));
            var known = done.TryGetValue(name, out var oldSum);
            var changed = known && !string.Equals(oldSum, checksum, StringComparison.OrdinalIgnoreCase);

            if (known && !changed && !forceAll) { last = name; continue; }
            if (known && changed && !rerunChanged && !forceAll)
            {
                warnings.Add($"{kind}/{name} was changed after it ran - add a new numbered script instead.");
                last = name;
                continue;
            }

            await using var tx = (SqlTransaction)await conn.BeginTransactionAsync(ct);
            try
            {
                // The checksum is of the file as written; what runs is adapted to the server's version.
                filterSkipped += await RunBatchesAsync(conn, tx, sql, serverMajor, canFilter, ct);
                await using var mark = new SqlCommand(
                    "MERGE dbo.SchemaVersions AS t USING (SELECT @n AS ScriptName) AS s ON t.ScriptName = s.ScriptName " +
                    "WHEN MATCHED THEN UPDATE SET Checksum = @c, Kind = @k, AppliedDate = SYSUTCDATETIME() " +
                    "WHEN NOT MATCHED THEN INSERT (ScriptName, Kind, Checksum, AppliedDate) VALUES (@n, @k, @c, SYSUTCDATETIME());", conn, tx);
                mark.Parameters.AddWithValue("@n", name);
                mark.Parameters.AddWithValue("@k", kind);
                mark.Parameters.AddWithValue("@c", checksum);
                await mark.ExecuteNonQueryAsync(ct);
                await tx.CommitAsync(ct);
            }
            catch (Exception ex)
            {
                await tx.RollbackAsync(ct);
                throw new InvalidOperationException($"{kind}/{name} failed: {ex.Message}", ex);
            }
            applied.Add($"{kind}/{name}");
            last = name;
        }

        if (kind == "Schema")
        {
            if (canFilter && await BranchFilterMissingAsync(conn, ct))
            {
                // Owner rights were given after the filter was left out - turn it on now.
                var tables = await ReplayBranchFilterAsync(conn, serverMajor, ct);
                warnings.Add($"Branch filter turned on ({tables} tables).");
            }
            else if (!canFilter && (filterSkipped > 0 || await BranchFilterMissingAsync(conn, ct)))
            {
                warnings.Add(BranchFilterOffText(reg));
            }
        }
        return new ScriptRun(applied, last, warnings);
    }

    /// <summary>Manual override: runs one named Schema or MasterData script right now, whatever dbo.SchemaVersions
    /// currently says about it (already applied, changed since, or never seen) - and then marks it applied with
    /// today's checksum. This is the escape hatch for the "changed after it ran - add a new numbered script
    /// instead" situation: once the new script exists, this lets an operator apply it to one tenant on demand
    /// rather than waiting for that tenant's next unrelated migrate/provisioning run. The name is matched against
    /// the files TenantDatabase/{kind}/ actually has on disk - nothing is ever run from a name alone.</summary>
    public async Task<TenantDatabaseRunResult> RunScriptAsync(int tenantId, string kind, string scriptName, CancellationToken ct = default)
    {
        if (kind != "Schema" && kind != "MasterData") return new(false, $"Unknown script folder '{kind}'.");

        var reg = await _db.TenantDatabases.AsNoTracking().FirstOrDefaultAsync(r => r.TenantId == tenantId, ct);
        if (reg == null) return new(false, "This tenant's database is not set up yet.");

        var file = ScriptFiles(kind).FirstOrDefault(f => string.Equals(Path.GetFileName(f), scriptName, StringComparison.OrdinalIgnoreCase));
        if (file == null) return new(false, $"{kind}/{scriptName} was not found under TenantDatabase/{kind}/.");

        var name = Path.GetFileName(file);
        var sql = await File.ReadAllTextAsync(file, ct);
        var checksum = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(sql)));

        await using var conn = new SqlConnection(TenantConnection(reg));
        await conn.OpenAsync(ct);
        var serverMajor = ServerMajorVersion(conn);

        var canFilter = await CanCreateBranchFilterAsync(conn, null, ct);
        var skippedSteps = 0;
        await using var tx = (SqlTransaction)await conn.BeginTransactionAsync(ct);
        try
        {
            skippedSteps = await RunBatchesAsync(conn, tx, sql, serverMajor, canFilter, ct);
            await using var mark = new SqlCommand(
                "MERGE dbo.SchemaVersions AS t USING (SELECT @n AS ScriptName) AS s ON t.ScriptName = s.ScriptName " +
                "WHEN MATCHED THEN UPDATE SET Checksum = @c, Kind = @k, AppliedDate = SYSUTCDATETIME() " +
                "WHEN NOT MATCHED THEN INSERT (ScriptName, Kind, Checksum, AppliedDate) VALUES (@n, @k, @c, SYSUTCDATETIME());", conn, tx);
            mark.Parameters.AddWithValue("@n", name);
            mark.Parameters.AddWithValue("@k", kind);
            mark.Parameters.AddWithValue("@c", checksum);
            await mark.ExecuteNonQueryAsync(ct);
            await tx.CommitAsync(ct);
        }
        catch (Exception ex)
        {
            await tx.RollbackAsync(ct);
            return new(false, $"{kind}/{name} failed: {ex.Message}");
        }
        return new(true, $"{kind}/{name} ran and is marked applied." + (skippedSteps > 0 ? " " + BranchFilterOffText(reg) : ""));
    }

    // ------------------------------------------------------------------ branch filter

    /// <summary>True when the setup has the branch-filter functions (script 037+) but the filter itself is not there.</summary>
    private static async Task<bool> BranchFilterMissingAsync(SqlConnection conn, CancellationToken ct)
    {
        await using var cmd = new SqlCommand(
            "SELECT CASE WHEN OBJECT_ID(N'dbo.fn_LocationAccess', N'IF') IS NOT NULL " +
            "AND NOT EXISTS (SELECT 1 FROM sys.security_policies WHERE name = N'LocationPolicy') THEN 1 ELSE 0 END", conn);
        return Convert.ToInt32(await cmd.ExecuteScalarAsync(ct)) == 1;
    }

    /// <summary>
    /// Runs again only the branch-filter steps of the scripts already applied, in their order (037 creates it, 050 rebuilds
    /// it over every list, 051 adds the staff documents) - the same end state as a normal run by an owner. One transaction:
    /// all or nothing. Returns the number of filtered tables.
    /// </summary>
    private async Task<int> ReplayBranchFilterAsync(SqlConnection conn, int serverMajor, CancellationToken ct)
    {
        var applied = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        await using (var read = new SqlCommand("SELECT ScriptName FROM dbo.SchemaVersions WHERE Kind = N'Schema'", conn))
        await using (var r = await read.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct)) applied.Add(r.GetString(0));

        await using var tx = (SqlTransaction)await conn.BeginTransactionAsync(ct);
        try
        {
            foreach (var file in ScriptFiles("Schema"))
            {
                if (!applied.Contains(Path.GetFileName(file))) continue;
                var sql = await File.ReadAllTextAsync(file, ct);
                if (!BranchFilterStep.IsMatch(sql)) continue;
                // the script's own re-run guard (SET NOEXEC ON - e.g. 037 once 050 is in) is kept, so it skips itself as it would
                foreach (var batch in GoSplitter.Split(ForServerVersion(sql, serverMajor)).Select(b => b.Trim()).Where(b => b.Length > 0))
                {
                    if (!BranchFilterStep.IsMatch(batch) && !NoExecStep.IsMatch(batch)) continue;
                    await using var cmd = new SqlCommand(batch, conn, tx) { CommandTimeout = 600 };
                    await cmd.ExecuteNonQueryAsync(ct);
                }
                await using (var off = new SqlCommand("SET NOEXEC OFF;", conn, tx)) await off.ExecuteNonQueryAsync(ct);
            }
            await using var count = new SqlCommand(
                "SELECT COUNT(DISTINCT sp.target_object_id) FROM sys.security_predicates sp JOIN sys.security_policies p ON p.object_id = sp.object_id " +
                "WHERE p.name = N'LocationPolicy'", conn, tx);
            var tables = Convert.ToInt32(await count.ExecuteScalarAsync(ct));
            if (tables == 0) throw new InvalidOperationException("the branch filter was not created.");
            await tx.CommitAsync(ct);
            return tables;
        }
        catch
        {
            await tx.RollbackAsync(ct);
            throw;
        }
    }

    public async Task<TenantDatabaseRunResult> EnableBranchFilterAsync(int tenantId, CancellationToken ct = default)
    {
        var reg = await _db.TenantDatabases.AsNoTracking().FirstOrDefaultAsync(r => r.TenantId == tenantId, ct);
        if (reg == null) return new(false, "This company's database is not set up yet.");
        await Gate.WaitAsync(ct);
        try
        {
            await using var conn = new SqlConnection(TenantConnection(reg));
            await conn.OpenAsync(ct);
            if (!await CanCreateBranchFilterAsync(conn, null, ct))
                return new(false, "Still not allowed. " + BranchFilterOffText(reg));
            if (!await BranchFilterMissingAsync(conn, ct))
            {
                await using var on = new SqlCommand("SELECT COUNT(*) FROM sys.security_policies WHERE name = N'LocationPolicy'", conn);
                return Convert.ToInt32(await on.ExecuteScalarAsync(ct)) == 1
                    ? new(true, "The branch filter is already on.")
                    : new(false, "The database setup is not finished yet - run the setup first.");
            }
            var tables = await ReplayBranchFilterAsync(conn, ServerMajorVersion(conn), ct);
            await using (var clear = new SqlConnection(BaseConnectionString))
            {
                // the "Branch filter is OFF" note is part of the last run's warnings - take it away now
                await clear.OpenAsync(ct);
                await using var cmd = new SqlCommand("UPDATE dbo.TenantDatabases SET LastError = NULL WHERE TenantId = @t AND LastError LIKE N'Branch filter is OFF%'", clear);
                cmd.Parameters.AddWithValue("@t", tenantId);
                await cmd.ExecuteNonQueryAsync(ct);
            }
            _logger.LogInformation("Tenant {TenantId} database {Db}: branch filter turned on ({Tables} tables)", tenantId, reg.DatabaseName, tables);
            return new(true, $"Branch filter turned on for {reg.DatabaseName} ({tables} tables). Each branch now sees only its own data.");
        }
        catch (Exception ex) when (ex is SqlException or InvalidOperationException)
        {
            _logger.LogError(ex, "Tenant {TenantId}: turning on the branch filter failed", tenantId);
            return new(false, $"The branch filter could not be turned on: {ex.Message}");
        }
        finally
        {
            Gate.Release();
        }
    }

    public async Task<BranchFilterStatus?> GetBranchFilterStatusAsync(int tenantId, CancellationToken ct = default)
    {
        var reg = await _db.TenantDatabases.AsNoTracking().FirstOrDefaultAsync(r => r.TenantId == tenantId, ct);
        if (reg == null || reg.ProvisioningStep < 2) return null;
        try
        {
            await using var conn = new SqlConnection(TenantConnection(reg));
            await conn.OpenAsync(ct);
            await using var cmd = new SqlCommand(@"
SELECT CASE WHEN EXISTS (SELECT 1 FROM sys.security_policies WHERE name = N'LocationPolicy') THEN 1 ELSE 0 END,
       CASE WHEN OBJECT_ID(N'dbo.fn_LocationAccess', N'IF') IS NOT NULL THEN 1 ELSE 0 END,
       CASE WHEN OBJECT_ID(N'dbo.Branches', N'U') IS NOT NULL THEN (SELECT COUNT(*) FROM dbo.Branches) ELSE 0 END", conn);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            if (!await r.ReadAsync(ct)) return null;
            var on = r.GetInt32(0) == 1;
            var built = r.GetInt32(1) == 1;
            var branches = r.GetInt32(2);
            await r.CloseAsync();
            if (!built) return null;   // setup has not reached the branch scripts yet
            var owner = await CanCreateBranchFilterAsync(conn, null, ct);
            return new BranchFilterStatus(on, owner, branches);
        }
        catch (Exception ex) when (ex is SqlException or InvalidOperationException)
        {
            return null;
        }
    }

    // ------------------------------------------------------------------ menus & role

    private sealed record StepResult(bool Changed, string Detail, List<string> Warnings);

    /// <summary>Picks the tenant's Administrator role into @roleId, creating it when the database has none.</summary>
    private const string PickAdminRoleSql = @"
DECLARE @roleId INT = (
    SELECT TOP (1) RoleId FROM dbo.Roles
     WHERE IsActive = 1
     ORDER BY CASE WHEN RoleName IN (N'Administrator', N'Admin', N'Super Admin', N'SuperAdmin') THEN 0
                   WHEN RoleName LIKE N'%admin%' THEN 1 ELSE 2 END, RoleId);
IF @roleId IS NULL
BEGIN
    INSERT dbo.Roles (RoleName, Description, IsActive, CreatedDate)
    VALUES (N'Administrator', N'System administrator - full access', 1, SYSUTCDATETIME());
    SET @roleId = SCOPE_IDENTITY();
END;";

    private static string? Clean(string? v) => string.IsNullOrWhiteSpace(v) ? null : v.Trim();

    /// <summary>
    /// The tenant's own settings in dbo.ApplicationSettings (keys "Tenant.*"). Values entered on
    /// Provision tenant / Complete provisioning (TenantDatabase.SettingsJson) are written over what is
    /// there, then cleared; otherwise only missing keys are added (code, name and defaults), so a
    /// tenant's own later changes are kept.
    /// </summary>
    private async Task<StepResult> ApplyTenantSettingsAsync(TenantDatabase reg, Tenant tenant, CancellationToken ct)
    {
        var pending = string.IsNullOrEmpty(reg.SettingsJson)
            ? null
            : System.Text.Json.JsonSerializer.Deserialize<Dictionary<string, string>>(reg.SettingsJson);
        var values = pending ?? new Dictionary<string, string>
        {
            ["Tenant.Code"] = tenant.TenantCode,
            ["Tenant.Name"] = tenant.TenantName,
            ["Tenant.DateFormat"] = "dd-MM-yyyy",
            ["Tenant.TimeZone"] = "UTC",
            ["Tenant.Currency"] = "USD",
        };
        var overwrite = pending != null;

        await using var conn = new SqlConnection(TenantConnection(reg));
        await conn.OpenAsync(ct);
        var changed = 0;
        foreach (var (key, value) in values)
        {
            await using var cmd = new SqlCommand(@"
MERGE dbo.ApplicationSettings AS t
USING (SELECT @k AS SettingKey, @v AS SettingValue) AS s ON t.SettingKey = s.SettingKey
WHEN MATCHED AND @o = 1 AND (ISNULL(t.SettingValue, N'') <> ISNULL(s.SettingValue, N'') OR t.IsActive = 0)
    THEN UPDATE SET SettingValue = s.SettingValue, IsActive = 1, ModifiedDate = SYSUTCDATETIME()
WHEN NOT MATCHED THEN INSERT (SettingKey, SettingValue, IsActive, ModifiedDate) VALUES (s.SettingKey, s.SettingValue, 1, SYSUTCDATETIME());
SELECT @@ROWCOUNT;", conn);
            cmd.Parameters.AddWithValue("@k", key);
            cmd.Parameters.AddWithValue("@v", value);
            cmd.Parameters.AddWithValue("@o", overwrite);
            changed += Convert.ToInt32(await cmd.ExecuteScalarAsync(ct));
        }
        if (pending != null) reg.SettingsJson = null;

        string V(string k) => values.TryGetValue(k, out var v) ? v : "-";
        var detail = $"{V("Tenant.Currency")} · {V("Tenant.DateFormat")} · {V("Tenant.TimeZone")}";
        return new StepResult(changed > 0, detail, new List<string>());
    }

    private string AdminDatabase => new SqlConnectionStringBuilder(BaseConnectionString).InitialCatalog;

    /// <summary>
    /// The tenant database's dbo.MenuItems follow the menus assigned to the tenant
    /// (SuperAdminPanel.dbo.TenantMenuAssignments + every system menu), matched by MenuKey:
    /// assigned = on, the rest = off, and an assigned menu the database doesn't have yet is added
    /// from dbo.TenantMenuItems. With nothing assigned the menus are left as copied.
    /// The Admin Panel side is read over its own connection and the tenant database is written over the
    /// tenant's - no cross-database queries, so this also works when the tenant database has its own user.
    /// </summary>
    private async Task<StepResult> ApplyMenusAsync(TenantDatabase reg, int tenantId, CancellationToken ct)
    {
        // 1. Admin Panel: the menu catalogue and this tenant's assigned menu keys.
        var catalogue = new Dictionary<string, AdminMenu>(StringComparer.OrdinalIgnoreCase);
        var keyById = new Dictionary<int, string>();
        var keys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        await using (var adm = new SqlConnection(BaseConnectionString))
        {
            await adm.OpenAsync(ct);
            await using (var cmd = new SqlCommand(@"
SELECT MenuItemId, MenuKey, DisplayName, Icon, RoleRestriction, MenuGroup, Route, DisplayOrder,
       ApplicationCode, IsSystemMenu, IsActive, ParentMenuItemId, ModuleId
  FROM dbo.TenantMenuItems
 WHERE MenuKey IS NOT NULL
 ORDER BY MenuItemId;", adm))
            await using (var r = await cmd.ExecuteReaderAsync(ct))
            {
                while (await r.ReadAsync(ct))
                {
                    var key = Convert.ToString(r["MenuKey"])!.Trim();
                    var id = Convert.ToInt32(r["MenuItemId"]);
                    keyById[id] = key;
                    catalogue.TryAdd(key, new AdminMenu(
                        key,
                        r["ParentMenuItemId"] is DBNull ? (int?)null : Convert.ToInt32(r["ParentMenuItemId"]),
                        r["IsSystemMenu"] is not DBNull && Convert.ToBoolean(r["IsSystemMenu"]),
                        r["IsActive"] is not DBNull && Convert.ToBoolean(r["IsActive"]),
                        new Dictionary<string, object>
                        {
                            ["DisplayName"] = r["DisplayName"], ["Icon"] = r["Icon"], ["RoleRestriction"] = r["RoleRestriction"],
                            ["MenuGroup"] = r["MenuGroup"], ["Route"] = r["Route"], ["DisplayOrder"] = r["DisplayOrder"],
                            ["ApplicationCode"] = r["ApplicationCode"], ["IsSystemMenu"] = r["IsSystemMenu"], ["ModuleId"] = r["ModuleId"],
                        }));
                }
            }
            await using (var cmd = new SqlCommand(@"
SELECT DISTINCT m.MenuKey
  FROM dbo.TenantMenuAssignments a
  JOIN dbo.TenantMenuItems m ON m.MenuItemId = a.MenuItemId
 WHERE a.TenantId = @tenantId AND m.MenuKey IS NOT NULL;", adm))
            {
                cmd.Parameters.AddWithValue("@tenantId", tenantId);
                await using var r = await cmd.ExecuteReaderAsync(ct);
                while (await r.ReadAsync(ct)) keys.Add(r.GetString(0).Trim());
            }
        }
        var assigned = keys.Count;

        // 2. Tenant database.
        await using var conn = new SqlConnection(TenantConnection(reg));
        await conn.OpenAsync(ct);

        async Task<(int On, int Total)> CountAsync(SqlTransaction? tx)
        {
            await using var cmd = new SqlCommand("SELECT (SELECT COUNT(*) FROM dbo.MenuItems WHERE IsActive = 1), (SELECT COUNT(*) FROM dbo.MenuItems);", conn, tx);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            await r.ReadAsync(ct);
            return (r.GetInt32(0), r.GetInt32(1));
        }

        var warnings = new List<string>();
        if (assigned == 0)
        {
            var (on0, total0) = await CountAsync(null);
            warnings.Add("No menus are assigned to this tenant yet - all copied menus are left on. Pick them under Modules and menus.");
            return new StepResult(false, $"{on0} of {total0} menus on (none assigned yet)", warnings);
        }

        // Every active system menu is always on.
        foreach (var m in catalogue.Values.Where(x => x.IsSystem && x.IsActive)) keys.Add(m.Key);

        // Tenant menus as they are now: key -> on/off (rows without a key count as off).
        var existing = new Dictionary<string, bool?>(StringComparer.OrdinalIgnoreCase);
        await using (var cmd = new SqlCommand("SELECT MenuKey, IsActive FROM dbo.MenuItems WHERE MenuKey IS NOT NULL;", conn))
        await using (var r = await cmd.ExecuteReaderAsync(ct))
        {
            while (await r.ReadAsync(ct))
            {
                var key = r.GetString(0).Trim();
                var active = !r.IsDBNull(1) && Convert.ToBoolean(r.GetValue(1));
                // the same key twice with different states = null, so the update below sets every copy
                existing[key] = existing.TryGetValue(key, out var seen) && seen != active ? (bool?)null : active;
            }
        }

        int added = 0, changed = 0;
        await using var tran = (SqlTransaction)await conn.BeginTransactionAsync(ct);
        try
        {
            // Assigned menus the database does not have yet - added from the catalogue (parent linked below).
            foreach (var key in keys.Where(k => !existing.ContainsKey(k)))
            {
                if (!catalogue.TryGetValue(key, out var m)) continue;
                await using var ins = new SqlCommand(@"
INSERT dbo.MenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder,
                      ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate, ModuleId)
VALUES (@MenuKey, @DisplayName, @Icon, @RoleRestriction, 1, @MenuGroup, @Route, @DisplayOrder,
        @ApplicationCode, @IsSystemMenu, NULL, SYSUTCDATETIME(), @ModuleId);", conn, tran);
                ins.Parameters.AddWithValue("@MenuKey", m.Key);
                foreach (var (column, value) in m.Values) ins.Parameters.AddWithValue("@" + column, value);
                await ins.ExecuteNonQueryAsync(ct);
                added++;
            }

            if (added > 0)
            {
                // Same parent as in the catalogue, matched by MenuKey.
                foreach (var m in catalogue.Values)
                {
                    if (m.ParentId is not int parentId || !keyById.TryGetValue(parentId, out var parentKey)) continue;
                    await using var link = new SqlCommand(@"
UPDATE t SET t.ParentMenuItemId = (SELECT TOP (1) p.MenuItemId FROM dbo.MenuItems p WHERE p.MenuKey = @parent ORDER BY p.MenuItemId)
  FROM dbo.MenuItems t
 WHERE t.MenuKey = @key AND t.ParentMenuItemId IS NULL
   AND EXISTS (SELECT 1 FROM dbo.MenuItems p WHERE p.MenuKey = @parent);", conn, tran);
                    link.Parameters.AddWithValue("@key", m.Key);
                    link.Parameters.AddWithValue("@parent", parentKey);
                    await link.ExecuteNonQueryAsync(ct);
                }
            }

            // Assigned = on, the rest = off.
            foreach (var (key, isOn) in existing)
            {
                var wanted = keys.Contains(key);
                if (isOn == wanted) continue;
                await using var set = new SqlCommand(
                    "UPDATE dbo.MenuItems SET IsActive = @on, ModifiedDate = SYSUTCDATETIME() WHERE MenuKey = @key AND IsActive <> @on;", conn, tran);
                set.Parameters.AddWithValue("@on", wanted);
                set.Parameters.AddWithValue("@key", key);
                changed += await set.ExecuteNonQueryAsync(ct);
            }
            await using (var noKey = new SqlCommand(
                "UPDATE dbo.MenuItems SET IsActive = 0, ModifiedDate = SYSUTCDATETIME() WHERE MenuKey IS NULL AND IsActive = 1;", conn, tran))
                changed += await noKey.ExecuteNonQueryAsync(ct);

            await tran.CommitAsync(ct);
        }
        catch
        {
            await tran.RollbackAsync(ct);
            throw;
        }

        var (on, total) = await CountAsync(null);
        return new StepResult(added + changed > 0, $"{on} of {total} menus on" + (added > 0 ? $", {added} added" : ""), warnings);
    }

    /// <summary>One row of SuperAdminPanel.dbo.TenantMenuItems; Values = the columns copied into the tenant's dbo.MenuItems.</summary>
    private sealed record AdminMenu(string Key, int? ParentId, bool IsSystem, bool IsActive, Dictionary<string, object> Values);

    /// <summary>
    /// The Administrator role gets every right (view, add, edit, delete, import, export) on every
    /// switched-on menu; permissions on switched-off menus are removed from every role.
    /// </summary>
    private async Task<StepResult> ApplyRolePermissionsAsync(TenantDatabase reg, CancellationToken ct)
    {
        var sql = "SET NOCOUNT ON;" + PickAdminRoleSql + @"
DELETE p FROM dbo.RolePermissions p
 WHERE NOT EXISTS (SELECT 1 FROM dbo.MenuItems m WHERE m.MenuKey = p.MenuKey AND m.IsActive = 1);
DECLARE @removed INT = @@ROWCOUNT;

UPDATE p SET CanView = 1, CanAdd = 1, CanEdit = 1, CanDelete = 1, CanImport = 1, CanExport = 1
  FROM dbo.RolePermissions p
 WHERE p.RoleId = @roleId
   AND (p.CanView = 0 OR p.CanAdd = 0 OR p.CanEdit = 0 OR p.CanDelete = 0 OR p.CanImport = 0 OR p.CanExport = 0);
DECLARE @updated INT = @@ROWCOUNT;

INSERT dbo.RolePermissions (RoleId, MenuKey, CanView, CanAdd, CanEdit, CanDelete, CanImport, CanExport)
SELECT @roleId, m.MenuKey, 1, 1, 1, 1, 1, 1
  FROM dbo.MenuItems m
 WHERE m.IsActive = 1 AND LEN(m.MenuKey) <= 50
   AND NOT EXISTS (SELECT 1 FROM dbo.RolePermissions p WHERE p.RoleId = @roleId AND p.MenuKey = m.MenuKey);
DECLARE @added INT = @@ROWCOUNT;

SELECT (SELECT RoleName FROM dbo.Roles WHERE RoleId = @roleId), @removed + @updated + @added,
       (SELECT COUNT(*) FROM dbo.RolePermissions WHERE RoleId = @roleId);";
        await using var conn = new SqlConnection(TenantConnection(reg));
        await conn.OpenAsync(ct);
        await using var cmd = new SqlCommand(sql, conn) { CommandTimeout = 300 };
        await using var r = await cmd.ExecuteReaderAsync(ct);
        await r.ReadAsync(ct);
        var name = r.IsDBNull(0) ? "Administrator" : r.GetString(0);
        int changes = r.GetInt32(1), count = r.GetInt32(2);
        return new StepResult(changes > 0, $"{name}: full rights on {count} menus", new List<string>());
    }

    // ------------------------------------------------------------------ branches

    private static readonly Regex ValidBranchCode = new(@"^[A-Za-z0-9_\-]{1,20}$", RegexOptions.Compiled);
    private static readonly Regex SimpleEmail = new(@"^[^@\s]+@[^@\s]+\.[^@\s]+$", RegexOptions.Compiled);
    private const string BranchesPending = "The branches script has not reached this database yet. Run \"Update database\" on the Database tab, or wait for the next automatic run (about 10 minutes).";

    public async Task<TenantBranches> GetBranchesAsync(int tenantId, CancellationToken ct = default)
    {
        var (reg, unavailable) = await BrandingDatabaseAsync(tenantId, ct);
        if (reg == null) return new TenantBranches(false, unavailable, new());
        try
        {
            await using var conn = new SqlConnection(TenantConnection(reg));
            await conn.OpenAsync(ct);
            await using var cmd = new SqlCommand(@"
SELECT b.BranchId, b.Code, b.Name, b.IsHeadOffice, b.Phone, b.Email, b.Address, b.TrackerPrefix, b.IsActive,
       (SELECT COUNT(1) FROM dbo.Users u WHERE u.BranchId = b.BranchId),
       (SELECT TOP (1) LTRIM(RTRIM(u.FirstName + N' ' + ISNULL(u.LastName, N''))) FROM dbo.Users u WHERE u.BranchId = b.BranchId ORDER BY u.UserId),
       (SELECT TOP (1) u.Email FROM dbo.Users u WHERE u.BranchId = b.BranchId ORDER BY u.UserId)
FROM dbo.Branches b
ORDER BY b.IsHeadOffice DESC, b.Name;", conn);
            var list = new List<TenantBranchInfo>();
            await using (var r = await cmd.ExecuteReaderAsync(ct))
            {
                while (await r.ReadAsync(ct))
                    list.Add(new TenantBranchInfo(r.GetInt32(0), r.GetString(1), r.GetString(2), r.GetBoolean(3),
                        r.IsDBNull(4) ? null : r.GetString(4), r.IsDBNull(5) ? null : r.GetString(5), r.IsDBNull(6) ? null : r.GetString(6),
                        r.IsDBNull(7) ? null : r.GetString(7), r.GetBoolean(8), r.GetInt32(9),
                        r.IsDBNull(10) ? null : r.GetString(10), r.IsDBNull(11) ? null : r.GetString(11)));
            }

            // The users of every branch (for the nested Users table in the Control Center).
            var usersByBranch = new Dictionary<int, List<TenantBranchUser>>();
            await using (var uc = new SqlCommand(@"
SELECT u.BranchId, u.UserId, LTRIM(RTRIM(u.FirstName + N' ' + ISNULL(u.LastName, N''))), u.Email, r.RoleName, u.Status, u.AllBranches, u.CreatedDate
FROM dbo.Users u
LEFT JOIN dbo.Roles r ON r.RoleId = u.RoleId
WHERE u.BranchId IS NOT NULL
ORDER BY u.UserId;", conn))
            await using (var ur = await uc.ExecuteReaderAsync(ct))
            {
                while (await ur.ReadAsync(ct))
                {
                    var bid = ur.GetInt32(0);
                    if (!usersByBranch.TryGetValue(bid, out var bucket)) usersByBranch[bid] = bucket = new List<TenantBranchUser>();
                    bucket.Add(new TenantBranchUser(ur.GetInt32(1), ur.GetString(2), ur.GetString(3),
                        ur.IsDBNull(4) ? null : ur.GetString(4), ur.GetString(5), ur.GetBoolean(6),
                        ur.IsDBNull(7) ? null : ur.GetDateTime(7)));
                }
            }
            // The employees of every branch (needs script 032; without it the lists stay empty).
            var employeesByBranch = new Dictionary<int, List<TenantBranchEmployee>>();
            try
            {
                await using var ec = new SqlCommand(@"
SELECT e.BranchId, e.EmployeeId, e.EmployeeCode, e.FullName, e.JobTitle, e.Department, r.RoleName, e.Mobile, e.Email, e.IsActive, e.JoinDate, e.UserId
FROM dbo.Employees e
LEFT JOIN dbo.Roles r ON r.RoleId = e.RoleId
WHERE e.BranchId IS NOT NULL
ORDER BY e.EmployeeId;", conn);
                await using var er = await ec.ExecuteReaderAsync(ct);
                while (await er.ReadAsync(ct))
                {
                    var bid = er.GetInt32(0);
                    if (!employeesByBranch.TryGetValue(bid, out var bucket)) employeesByBranch[bid] = bucket = new List<TenantBranchEmployee>();
                    bucket.Add(new TenantBranchEmployee(er.GetInt32(1), er.IsDBNull(2) ? null : er.GetString(2), er.GetString(3),
                        er.IsDBNull(4) ? null : er.GetString(4), er.IsDBNull(5) ? null : er.GetString(5), er.IsDBNull(6) ? null : er.GetString(6),
                        er.IsDBNull(7) ? null : er.GetString(7), er.IsDBNull(8) ? null : er.GetString(8), er.GetBoolean(9),
                        er.IsDBNull(10) ? null : er.GetDateTime(10), er.IsDBNull(11) ? null : er.GetInt32(11)));
                }
            }
            catch (SqlException ex) when (ex.Number is 207 or 208) { /* employees-branch script not run yet */ }
            list = list.Select(b => b with
            {
                UserList = usersByBranch.TryGetValue(b.BranchId, out var us) ? us : new List<TenantBranchUser>(),
                EmployeeList = employeesByBranch.TryGetValue(b.BranchId, out var es) ? es : new List<TenantBranchEmployee>()
            }).ToList();
            return new TenantBranches(true, null, list);
        }
        catch (SqlException ex) when (ex.Number is 208 or 207) { return new TenantBranches(false, BranchesPending, new()); }
        catch (Exception ex) when (ex is SqlException or InvalidOperationException)
        {
            _logger.LogWarning(ex, "Branches of tenant {TenantId} could not be read", tenantId);
            return new TenantBranches(false, $"{reg.DatabaseName} cannot be opened: {ex.Message}", new());
        }
    }

    public async Task<TenantDatabaseRunResult> SaveBranchAsync(int tenantId, int? branchId, TenantBranchSave save, TenantOwnerLogin? firstUser, CancellationToken ct = default)
    {
        var tenant = await _db.Tenants.AsNoTracking().FirstOrDefaultAsync(t => t.TenantId == tenantId, ct);
        if (tenant == null) return new(false, "Tenant not found.");
        var code = (save.Code ?? string.Empty).Trim().ToUpperInvariant();
        var name = (save.Name ?? string.Empty).Trim();
        if (!ValidBranchCode.IsMatch(code)) return new(false, "Branch code: 1 to 20 letters, digits, - or _.");
        if (name.Length is < 1 or > 150) return new(false, "Enter the branch name (up to 150 characters).");
        if (!string.IsNullOrWhiteSpace(save.Email) && !SimpleEmail.IsMatch(save.Email.Trim())) return new(false, "The branch e-mail is not a valid address.");
        string? userEmail = null;
        if (firstUser != null)
        {
            userEmail = (firstUser.Email ?? string.Empty).Trim().ToLowerInvariant();
            if (string.IsNullOrWhiteSpace(firstUser.FirstName)) return new(false, "Enter the first name of the branch's first user.");
            if (!SimpleEmail.IsMatch(userEmail)) return new(false, "The first user's e-mail is not a valid address.");
            if ((firstUser.Password ?? string.Empty).Length < 8) return new(false, "The first user's password needs at least 8 characters.");
        }
        var (reg, unavailable) = await BrandingDatabaseAsync(tenantId, ct);
        if (reg == null) return new(false, unavailable ?? "This tenant has no database yet.");

        // The e-mail must not belong to another company in the login directory.
        if (userEmail != null)
        {
            try
            {
                await using var baseConn = new SqlConnection(BaseConnectionString);
                await baseConn.OpenAsync(ct);
                await using var chk = new SqlCommand("IF OBJECT_ID(N'dbo.TenantUsers', N'U') IS NULL SELECT CAST(NULL AS INT) ELSE SELECT TenantId FROM dbo.TenantUsers WHERE Email = @e", baseConn);
                chk.Parameters.AddWithValue("@e", userEmail);
                var owner = await chk.ExecuteScalarAsync(ct);
                if (owner is int ownerTenant && ownerTenant != tenantId)
                    return new(false, $"{userEmail} is already used by another company's login. Use a different e-mail.");
            }
            catch (SqlException ex)
            {
                _logger.LogWarning(ex, "Tenant {TenantId}: login directory check failed", tenantId);
                return new(false, $"The login directory could not be checked: {ex.Message}");
            }
        }

        var registered = false;
        try
        {
            await using var conn = new SqlConnection(TenantConnection(reg));
            await conn.OpenAsync(ct);
            await using var tx = (SqlTransaction)await conn.BeginTransactionAsync(ct);

            int id;
            bool isHead;
            if (branchId is null)
            {
                await using var ins = new SqlCommand(@"
IF EXISTS (SELECT 1 FROM dbo.Branches WHERE Code = @code) BEGIN SELECT -1; RETURN; END;
INSERT dbo.Branches (Code, Name, IsHeadOffice, Phone, Email, Address, TrackerPrefix, IsActive)
VALUES (@code, @name, 0, @phone, @email, @address, @prefix, COALESCE(@active, 1));
SELECT CAST(SCOPE_IDENTITY() AS INT);", conn, tx);
                BindBranch(ins, code, name, save);
                id = Convert.ToInt32(await ins.ExecuteScalarAsync(ct));
                if (id < 0) { await tx.RollbackAsync(ct); return new(false, $"A branch with code {code} already exists."); }
                isHead = false;
            }
            else
            {
                id = branchId.Value;
                await using var upd = new SqlCommand(@"
IF NOT EXISTS (SELECT 1 FROM dbo.Branches WHERE BranchId = @id) BEGIN SELECT -1, CAST(0 AS BIT); RETURN; END;
IF EXISTS (SELECT 1 FROM dbo.Branches WHERE Code = @code AND BranchId <> @id) BEGIN SELECT -2, CAST(0 AS BIT); RETURN; END;
IF @active = 0 AND EXISTS (SELECT 1 FROM dbo.Branches WHERE BranchId = @id AND IsHeadOffice = 1) BEGIN SELECT -3, CAST(1 AS BIT); RETURN; END;
UPDATE dbo.Branches
SET Code = CASE WHEN IsHeadOffice = 1 THEN Code ELSE @code END, Name = @name, Phone = @phone, Email = @email, Address = @address,
    TrackerPrefix = @prefix, IsActive = COALESCE(@active, IsActive), ModifiedDate = SYSUTCDATETIME()
WHERE BranchId = @id;
SELECT @id, IsHeadOffice FROM dbo.Branches WHERE BranchId = @id;", conn, tx);
                BindBranch(upd, code, name, save);
                upd.Parameters.AddWithValue("@id", id);
                int status;
                await using (var r = await upd.ExecuteReaderAsync(ct))
                {
                    await r.ReadAsync(ct);
                    status = r.GetInt32(0);
                    isHead = r.GetBoolean(1);
                }
                if (status < 0)
                {
                    await tx.RollbackAsync(ct);
                    return new(false, status == -1 ? "Branch not found." : status == -2 ? $"A branch with code {code} already exists." : "Head Office cannot be deactivated.");
                }
            }

            if (firstUser != null)
            {
                await using var usr = new SqlCommand("SET NOCOUNT ON;" + PickAdminRoleSql + @"
IF EXISTS (SELECT 1 FROM dbo.Users WHERE Email = @email) BEGIN SELECT -1; RETURN; END;
INSERT dbo.Users (FirstName, LastName, Email, PasswordHash, Status, RoleId, BranchId, AllBranches, CreatedDate)
VALUES (@first, @last, @email, @hash, N'Active', @roleId, @branch, @all, SYSUTCDATETIME());
SELECT CAST(SCOPE_IDENTITY() AS INT);", conn, tx);
                usr.Parameters.AddWithValue("@first", firstUser.FirstName.Trim());
                usr.Parameters.AddWithValue("@last", (object?)Clean(firstUser.LastName) ?? DBNull.Value);
                usr.Parameters.AddWithValue("@email", userEmail!);
                usr.Parameters.AddWithValue("@hash", BCrypt.Net.BCrypt.HashPassword(firstUser.Password));   // same hashing as the Business Panel login
                usr.Parameters.AddWithValue("@branch", id);
                usr.Parameters.AddWithValue("@all", isHead);   // only the head office's user sees all branches
                if (Convert.ToInt32(await usr.ExecuteScalarAsync(ct)) < 0)
                {
                    await tx.RollbackAsync(ct);
                    return new(false, $"{userEmail} is already a user of this company.");
                }
            }
            await tx.CommitAsync(ct);

            if (userEmail != null)
            {
                try
                {
                    await using var baseConn = new SqlConnection(BaseConnectionString);
                    await baseConn.OpenAsync(ct);
                    await using var dir = new SqlCommand(@"
IF OBJECT_ID(N'dbo.TenantUsers', N'U') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TenantUsers WHERE Email = @e)
    INSERT dbo.TenantUsers (Email, TenantId) VALUES (@e, @t);", baseConn);
                    dir.Parameters.AddWithValue("@e", userEmail);
                    dir.Parameters.AddWithValue("@t", tenantId);
                    await dir.ExecuteNonQueryAsync(ct);
                    registered = true;
                }
                catch (SqlException ex)
                {
                    // the user exists but cannot find its company at login - take it back so the form can be saved again
                    _logger.LogWarning(ex, "Tenant {TenantId}: first user {Email} not written to the login directory", tenantId, userEmail);
                    await using var undo = new SqlConnection(TenantConnection(reg));
                    await undo.OpenAsync(ct);
                    await using var del = new SqlCommand("DELETE dbo.Users WHERE Email = @e AND BranchId = @b", undo);
                    del.Parameters.AddWithValue("@e", userEmail);
                    del.Parameters.AddWithValue("@b", id);
                    await del.ExecuteNonQueryAsync(ct);
                    return new(false, $"The login directory could not be updated, so the user was not created: {ex.Message}");
                }
            }
            return new(true, firstUser != null
                ? $"Saved {name}. {userEmail} can now sign in to the Business Panel and sees only this branch{(isHead ? " - and all other branches" : string.Empty)}."
                : $"Saved {name}.");
        }
        catch (Exception ex) when (ex is SqlException or InvalidOperationException)
        {
            _logger.LogWarning(ex, "Branch of tenant {TenantId} could not be saved (directory entry written: {Registered})", tenantId, registered);
            if (ex is SqlException { Number: 208 or 207 }) return new(false, BranchesPending);
            return new(false, $"Could not save in {reg.DatabaseName}: {ex.Message}");
        }
    }

    private static void BindBranch(SqlCommand cmd, string code, string name, TenantBranchSave save)
    {
        cmd.Parameters.AddWithValue("@code", code);
        cmd.Parameters.AddWithValue("@name", name);
        cmd.Parameters.AddWithValue("@phone", (object?)Clean(save.Phone) ?? DBNull.Value);
        cmd.Parameters.AddWithValue("@email", (object?)Clean(save.Email) ?? DBNull.Value);
        cmd.Parameters.AddWithValue("@address", (object?)Clean(save.Address) ?? DBNull.Value);
        cmd.Parameters.AddWithValue("@prefix", (object?)Clean(save.TrackerPrefix) ?? DBNull.Value);
        cmd.Parameters.Add("@active", System.Data.SqlDbType.Bit).Value = (object?)save.IsActive ?? DBNull.Value;
    }

    // ------------------------------------------------------------------ owner

    /// <summary>
    /// The tenant's Administrator role (from the copied Roles; created if there is none) and the owner
    /// user in dbo.Users with the BCrypt hash - the same columns and hashing the Business Panel login
    /// (usp_Users_Login + BCrypt.Verify) reads. An existing user with that email keeps its row and gets
    /// the Administrator role. Returns the UserId.
    /// </summary>
    private async Task<int> EnsureOwnerAsync(TenantDatabase reg, CancellationToken ct)
    {
        const string sql = "SET NOCOUNT ON;" + PickAdminRoleSql + @"

DECLARE @userId INT = (SELECT TOP (1) UserId FROM dbo.Users WHERE Email = @email);
IF @userId IS NULL
BEGIN
    INSERT dbo.Users (FirstName, LastName, Email, PasswordHash, Status, RoleId, CreatedDate)
    VALUES (@first, @last, @email, @hash, N'Active', @roleId, SYSUTCDATETIME());
    SET @userId = SCOPE_IDENTITY();
END
ELSE
    UPDATE dbo.Users SET RoleId = @roleId, Status = N'Active', ModifiedDate = SYSUTCDATETIME() WHERE UserId = @userId;

-- The company owner belongs to Head Office and may see every location (only when the branches script has run).
IF COL_LENGTH(N'dbo.Users', N'BranchId') IS NOT NULL AND OBJECT_ID(N'dbo.Branches', N'U') IS NOT NULL
BEGIN
    DECLARE @branchSql NVARCHAR(500) = N'UPDATE dbo.Users SET BranchId = (SELECT TOP (1) BranchId FROM dbo.Branches WHERE IsHeadOffice = 1), AllBranches = 1 WHERE UserId = ' + CAST(@userId AS NVARCHAR(20)) + N' AND BranchId IS NULL';
    EXEC(@branchSql);
END

SELECT @userId;";
        await using var conn = new SqlConnection(TenantConnection(reg));
        await conn.OpenAsync(ct);
        await using var cmd = new SqlCommand(sql, conn);
        cmd.Parameters.AddWithValue("@first", (object?)reg.OwnerFirstName ?? reg.OwnerEmail!);
        cmd.Parameters.AddWithValue("@last", (object?)reg.OwnerLastName ?? DBNull.Value);
        cmd.Parameters.AddWithValue("@email", reg.OwnerEmail!);
        cmd.Parameters.AddWithValue("@hash", reg.OwnerPasswordHash!);
        return Convert.ToInt32(await cmd.ExecuteScalarAsync(ct));
    }

    // ------------------------------------------------------------------ Business Panel access

    /// <summary>
    /// 1. Owner e-mail -> dbo.TenantUsers (when that table exists): the Business Panel finds the owner's company at login.
    ///    An e-mail already registered to another company is reported as a warning, never moved.
    /// 2. TenantDatabase:BusinessApiLogin -> user in the tenant database with db_datareader, db_datawriter and EXECUTE.
    /// Returns warnings for the Control Center; never throws.
    /// </summary>
    private async Task<List<string>> EnsureBusinessPanelAccessAsync(TenantDatabase reg, CancellationToken ct)
    {
        var warnings = new List<string>();

        if (reg.OwnerUserId != null && !string.IsNullOrWhiteSpace(reg.OwnerEmail))
        {
            try
            {
                await using var conn = new SqlConnection(BaseConnectionString);
                await conn.OpenAsync(ct);
                await using var cmd = new SqlCommand(@"
SET NOCOUNT ON;
IF OBJECT_ID(N'dbo.TenantUsers', N'U') IS NULL BEGIN SELECT CAST(NULL AS INT); RETURN; END;
DECLARE @e NVARCHAR(200) = LOWER(LTRIM(RTRIM(@email)));
DECLARE @owner INT = (SELECT TenantId FROM dbo.TenantUsers WHERE Email = @e);
IF @owner IS NULL INSERT dbo.TenantUsers (Email, TenantId) VALUES (@e, @tenantId);
SELECT ISNULL(@owner, @tenantId);", conn);
                cmd.Parameters.AddWithValue("@email", reg.OwnerEmail);
                cmd.Parameters.AddWithValue("@tenantId", reg.TenantId);
                var owner = await cmd.ExecuteScalarAsync(ct);
                if (owner is int ownerTenant && ownerTenant != reg.TenantId)
                    warnings.Add($"Owner e-mail {reg.OwnerEmail} is already registered to tenant {ownerTenant} - the owner cannot sign in to the Business Panel with it.");
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Tenant {TenantId}: owner e-mail not written to dbo.TenantUsers", reg.TenantId);
                warnings.Add($"Login directory not updated: {ex.Message}");
            }
        }

        // With its own database user the Business Panel opens the database with that user (it reads it from the
        // tenant directory), and that user cannot add other logins anyway - nothing to grant.
        var apiLogin = (_config["TenantDatabase:BusinessApiLogin"] ?? string.Empty).Trim();
        if (apiLogin.Length > 0 && !HasOwnLogin(reg))
        {
            try
            {
                await using var conn = new SqlConnection(TenantConnection(reg));
                await conn.OpenAsync(ct);
                await using var cmd = new SqlCommand(@"
SET NOCOUNT ON;
IF SUSER_ID(@l) IS NULL BEGIN SELECT 0; RETURN; END;
DECLARE @q NVARCHAR(300) = QUOTENAME(@l), @s NVARCHAR(600);
IF DATABASE_PRINCIPAL_ID(@l) IS NULL BEGIN SET @s = N'CREATE USER ' + @q + N' FOR LOGIN ' + @q; EXEC (@s); END;
IF ISNULL(IS_ROLEMEMBER(N'db_datareader', @l), 0) = 0 BEGIN SET @s = N'ALTER ROLE db_datareader ADD MEMBER ' + @q; EXEC (@s); END;
IF ISNULL(IS_ROLEMEMBER(N'db_datawriter', @l), 0) = 0 BEGIN SET @s = N'ALTER ROLE db_datawriter ADD MEMBER ' + @q; EXEC (@s); END;
SET @s = N'GRANT EXECUTE TO ' + @q; EXEC (@s);
SELECT 1;", conn);
                cmd.Parameters.AddWithValue("@l", apiLogin);
                if (Convert.ToInt32(await cmd.ExecuteScalarAsync(ct)) == 0)
                    warnings.Add($"SQL login {apiLogin} (TenantDatabase:BusinessApiLogin) does not exist on this server.");
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Tenant {TenantId}: Business Panel API login {Login} not given access to {Db}", reg.TenantId, apiLogin, reg.DatabaseName);
                warnings.Add($"Business Panel API login {apiLogin} could not be given access: {ex.Message}");
            }
        }
        return warnings;
    }

    // ------------------------------------------------------------------ template copy

    /// <summary>
    /// Copies the master-data tables from the template database into the tenant database.
    /// Each table is copied once automatically (remembered in dbo.SchemaVersions as Kind 'Template');
    /// Re-seed copies again. Only rows whose primary key is not there yet are inserted.
    /// A table that fails is reported as a warning and the rest carry on.
    /// The template is read over the API's own connection and the rows are written over the tenant's
    /// connection - no cross-database query, so this also works when the tenant database has its own user.
    /// </summary>
    /// <summary>
    /// Adds the template's roles the tenant does not have (by name), each with its permissions, in one transaction.
    /// Roles the tenant already has keep their own permissions - except on a NEW company (topUpExisting): there the
    /// roles the schema scripts created before the menus existed (Super Admin, Agent, Operations staff) had almost no
    /// permissions, so they also get every template permission they lack (insert only, never changed or removed).
    /// permissionColumns = MenuKey and the Can* columns both databases have (empty = the template has no permissions
    /// table; only the roles are added).
    /// </summary>
    private static async Task<(int Roles, int Permissions)> CopyRolesByNameAsync(SqlConnection src, SqlConnection conn, string template,
        List<string> permissionColumns, bool topUpExisting, CancellationToken ct)
    {
        var roles = new List<(int Id, string Name, object Description, object Active)>();
        await using (var cmd = new SqlCommand("SELECT RoleId, RoleName, Description, IsActive FROM dbo.Roles ORDER BY RoleId;", src))
        await using (var r = await cmd.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct)) roles.Add((r.GetInt32(0), r.GetString(1), r.GetValue(2), r.GetValue(3)));

        var columns = string.Join(", ", permissionColumns.Select(Q));
        var permissions = new List<(int RoleId, object[] Values)>();
        if (permissionColumns.Count > 0)
        {
            await using var cmd = new SqlCommand($"SELECT RoleId, {columns} FROM dbo.RolePermissions;", src);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            while (await r.ReadAsync(ct))
            {
                var values = new object[permissionColumns.Count];
                for (var i = 0; i < values.Length; i++) values[i] = r.GetValue(i + 1);
                permissions.Add((r.GetInt32(0), values));
            }
        }

        var have = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        await using (var cmd = new SqlCommand("SELECT RoleName, RoleId FROM dbo.Roles;", conn))
        await using (var r = await cmd.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct)) have.TryAdd(r.GetString(0).Trim(), r.GetInt32(1));
        var menuKeyIndex = permissionColumns.FindIndex(c => c.Equals("MenuKey", StringComparison.OrdinalIgnoreCase));

        await using var tx = (SqlTransaction)await conn.BeginTransactionAsync(ct);
        try
        {
            int addedRoles = 0, addedPermissions = 0;
            foreach (var role in roles.Where(x => !have.ContainsKey(x.Name.Trim())))
            {
                int newId;
                await using (var insert = new SqlCommand(
                    "INSERT dbo.Roles (RoleName, Description, IsActive) VALUES (@n, @d, @a); SELECT CAST(SCOPE_IDENTITY() AS INT);", conn, tx))
                {
                    insert.Parameters.AddWithValue("@n", role.Name);
                    insert.Parameters.AddWithValue("@d", role.Description);
                    insert.Parameters.AddWithValue("@a", role.Active);
                    newId = Convert.ToInt32(await insert.ExecuteScalarAsync(ct));
                }
                addedRoles++;

                foreach (var permission in permissions.Where(p => p.RoleId == role.Id))
                {
                    var names = string.Join(", ", permission.Values.Select((_, i) => "@p" + i));
                    await using var insert = new SqlCommand($"INSERT dbo.RolePermissions (RoleId, {columns}) VALUES (@role, {names});", conn, tx);
                    insert.Parameters.AddWithValue("@role", newId);
                    for (var i = 0; i < permission.Values.Length; i++) insert.Parameters.AddWithValue("@p" + i, permission.Values[i]);
                    addedPermissions += await insert.ExecuteNonQueryAsync(ct);
                }
            }

            // New company: the roles it already had (made by the schema scripts) get the template permissions they lack.
            if (topUpExisting && menuKeyIndex >= 0)
            {
                var names = string.Join(", ", permissionColumns.Select((_, i) => "@p" + i));
                foreach (var role in roles)
                {
                    if (!have.TryGetValue(role.Name.Trim(), out var tenantRoleId)) continue;
                    foreach (var permission in permissions.Where(p => p.RoleId == role.Id))
                    {
                        await using var insert = new SqlCommand(
                            $"IF NOT EXISTS (SELECT 1 FROM dbo.RolePermissions WHERE RoleId = @role AND MenuKey = @key) " +
                            $"INSERT dbo.RolePermissions (RoleId, {columns}) VALUES (@role, {names});", conn, tx);
                        insert.Parameters.AddWithValue("@role", tenantRoleId);
                        insert.Parameters.AddWithValue("@key", permission.Values[menuKeyIndex]);
                        for (var i = 0; i < permission.Values.Length; i++) insert.Parameters.AddWithValue("@p" + i, permission.Values[i]);
                        addedPermissions += Math.Max(0, await insert.ExecuteNonQueryAsync(ct));
                    }
                }
            }

            var checksum = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(template + "|roles-by-name")));
            var markers = permissionColumns.Count > 0 ? new[] { "copy:Roles", "copy:RolePermissions" } : new[] { "copy:Roles" };
            foreach (var marker in markers)
            {
                await using var mark = new SqlCommand(
                    "MERGE dbo.SchemaVersions AS t USING (SELECT @n AS ScriptName) AS s ON t.ScriptName = s.ScriptName " +
                    "WHEN MATCHED THEN UPDATE SET Checksum = @c, Kind = N'Template', AppliedDate = SYSUTCDATETIME() " +
                    "WHEN NOT MATCHED THEN INSERT (ScriptName, Kind, Checksum, AppliedDate) VALUES (@n, N'Template', @c, SYSUTCDATETIME());", conn, tx);
                mark.Parameters.AddWithValue("@n", marker);
                mark.Parameters.AddWithValue("@c", checksum);
                await mark.ExecuteNonQueryAsync(ct);
            }
            await tx.CommitAsync(ct);
            return (addedRoles, addedPermissions);
        }
        catch
        {
            await tx.RollbackAsync(ct);
            throw;
        }
    }

    /// <summary>
    /// Adds the template's menus the tenant does not have (by MenuKey), each under the same parent menu as in the
    /// template (also matched by MenuKey), in one transaction. Menus the tenant already has are left as they are.
    /// </summary>
    private static async Task<int> CopyMenusByKeyAsync(SqlConnection src, SqlConnection conn, string template,
        List<string> columns, CancellationToken ct)
    {
        var copied = columns.Where(c => !c.Equals("MenuItemId", StringComparison.OrdinalIgnoreCase)
            && !c.Equals("ParentMenuItemId", StringComparison.OrdinalIgnoreCase)).ToList();
        var list = string.Join(", ", copied.Select(Q));

        var rows = new List<(int Id, string Key, int? Parent, object[] Values)>();
        await using (var cmd = new SqlCommand($"SELECT MenuItemId, MenuKey, ParentMenuItemId, {list} FROM dbo.MenuItems WHERE MenuKey IS NOT NULL ORDER BY MenuItemId;", src))
        await using (var r = await cmd.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct))
            {
                var values = new object[copied.Count];
                for (var i = 0; i < values.Length; i++) values[i] = r.GetValue(i + 3);
                rows.Add((r.GetInt32(0), r.GetString(1).Trim(), r.IsDBNull(2) ? null : r.GetInt32(2), values));
            }

        var have = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        await using (var cmd = new SqlCommand("SELECT MenuKey FROM dbo.MenuItems WHERE MenuKey IS NOT NULL;", conn))
        await using (var r = await cmd.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct)) have.Add(r.GetString(0).Trim());

        var missing = rows.Where(x => !have.Contains(x.Key)).ToList();
        var keyById = rows.ToDictionary(x => x.Id, x => x.Key);

        await using var tx = (SqlTransaction)await conn.BeginTransactionAsync(ct);
        try
        {
            foreach (var row in missing)
            {
                var names = string.Join(", ", row.Values.Select((_, i) => "@p" + i));
                await using var insert = new SqlCommand($"INSERT dbo.MenuItems ({list}) VALUES ({names});", conn, tx);
                for (var i = 0; i < row.Values.Length; i++) insert.Parameters.AddWithValue("@p" + i, row.Values[i]);
                await insert.ExecuteNonQueryAsync(ct);
            }
            // Added menus go under their template parent. So do menus the setup scripts made without a parent, when
            // their group is one that was just added.
            var added = new HashSet<string>(missing.Select(x => x.Key), StringComparer.OrdinalIgnoreCase);
            foreach (var row in rows)
            {
                if (row.Parent is not int parentId || !keyById.TryGetValue(parentId, out var parentKey)) continue;
                var isNew = added.Contains(row.Key);
                if (!isNew && !added.Contains(parentKey)) continue;
                await using var link = new SqlCommand(
                    "UPDATE dbo.MenuItems SET ParentMenuItemId = (SELECT TOP (1) MenuItemId FROM dbo.MenuItems WHERE MenuKey = @parent ORDER BY MenuItemId) " +
                    "WHERE MenuKey = @key" + (isNew ? ";" : " AND ParentMenuItemId IS NULL;"), conn, tx);
                link.Parameters.AddWithValue("@key", row.Key);
                link.Parameters.AddWithValue("@parent", parentKey);
                await link.ExecuteNonQueryAsync(ct);
            }

            var checksum = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(template + "|menus-by-key")));
            await using (var mark = new SqlCommand(
                "MERGE dbo.SchemaVersions AS t USING (SELECT @n AS ScriptName) AS s ON t.ScriptName = s.ScriptName " +
                "WHEN MATCHED THEN UPDATE SET Checksum = @c, Kind = N'Template', AppliedDate = SYSUTCDATETIME() " +
                "WHEN NOT MATCHED THEN INSERT (ScriptName, Kind, Checksum, AppliedDate) VALUES (@n, N'Template', @c, SYSUTCDATETIME());", conn, tx))
            {
                mark.Parameters.AddWithValue("@n", "copy:MenuItems");
                mark.Parameters.AddWithValue("@c", checksum);
                await mark.ExecuteNonQueryAsync(ct);
            }
            await tx.CommitAsync(ct);
            return missing.Count;
        }
        catch
        {
            await tx.RollbackAsync(ct);
            throw;
        }
    }

    /// <summary>
    /// Default reminder rules (for example 30, 7 and 0 days before a renewal) for a new company. Categories and sub
    /// categories are matched by name, since the two databases number them differently. Rules the company already has
    /// are left alone. Only run for a new company: an existing one may have removed its rules on purpose, and rules send
    /// e-mails to customers.
    /// </summary>
    private static async Task<int> CopyReminderRulesByNameAsync(SqlConnection src, SqlConnection conn, string template, CancellationToken ct)
    {
        await using (var exists = new SqlCommand("SELECT CASE WHEN OBJECT_ID(N'dbo.NotificationRules', N'U') IS NULL THEN 0 ELSE 1 END;", src))
            if (Convert.ToInt32(await exists.ExecuteScalarAsync(ct)) == 0) return 0;

        async Task<Dictionary<int, string>> NamesAsync(SqlConnection c, string sql)
        {
            var d = new Dictionary<int, string>();
            await using var cmd = new SqlCommand(sql, c);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            while (await r.ReadAsync(ct)) d[r.GetInt32(0)] = r.GetString(1).Trim().ToLowerInvariant();
            return d;
        }
        const string CategorySql = "SELECT CategoryId, CategoryName FROM dbo.ServiceCategories;";
        const string SubSql = "SELECT s.SubCategoryId, CONCAT(c.CategoryName, N'|', s.SubCategoryName) FROM dbo.ServiceSubCategories s JOIN dbo.ServiceCategories c ON c.CategoryId = s.CategoryId;";
        var templateCategories = await NamesAsync(src, CategorySql);
        var templateSubs = await NamesAsync(src, SubSql);
        var myCategories = (await NamesAsync(conn, CategorySql)).GroupBy(x => x.Value).ToDictionary(g => g.Key, g => g.First().Key);
        var mySubs = (await NamesAsync(conn, SubSql)).GroupBy(x => x.Value).ToDictionary(g => g.Key, g => g.First().Key);

        var rules = new List<object?[]>();
        await using (var cmd = new SqlCommand(
            "SELECT CategoryId, SubCategoryId, DaysBefore, NotifyEmail, NotifyWhatsApp, NotifyInApp, ToCustomer, ToEmployee, Subject, Body, IsActive, ReminderDays FROM dbo.NotificationRules;", src))
        await using (var r = await cmd.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct))
            {
                var values = new object?[12];
                for (var i = 0; i < 12; i++) values[i] = r.IsDBNull(i) ? null : r.GetValue(i);
                rules.Add(values);
            }

        var have = new HashSet<string>();
        await using (var cmd = new SqlCommand("SELECT CategoryId, ISNULL(SubCategoryId, 0), DaysBefore FROM dbo.NotificationRules;", conn))
        await using (var r = await cmd.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct)) have.Add($"{r.GetInt32(0)}|{r.GetInt32(1)}|{r.GetInt32(2)}");

        var added = 0;
        await using var tx = (SqlTransaction)await conn.BeginTransactionAsync(ct);
        try
        {
            foreach (var v in rules)
            {
                if (!templateCategories.TryGetValue(Convert.ToInt32(v[0]), out var categoryName) || !myCategories.TryGetValue(categoryName, out var categoryId)) continue;
                int? subId = null;
                if (v[1] is not null)
                {
                    if (!templateSubs.TryGetValue(Convert.ToInt32(v[1]), out var subName) || !mySubs.TryGetValue(subName, out var found)) continue;
                    subId = found;
                }
                if (!have.Add($"{categoryId}|{subId ?? 0}|{Convert.ToInt32(v[2])}")) continue;
                await using var insert = new SqlCommand(@"
INSERT dbo.NotificationRules (CategoryId, SubCategoryId, DaysBefore, NotifyEmail, NotifyWhatsApp, NotifyInApp, ToCustomer, ToEmployee, Subject, Body, IsActive, ReminderDays)
VALUES (@c, @s, @d, @e, @w, @i, @tc, @te, @sub, @body, @a, @rd);", conn, tx);
                insert.Parameters.AddWithValue("@c", categoryId);
                insert.Parameters.AddWithValue("@s", (object?)subId ?? DBNull.Value);
                insert.Parameters.AddWithValue("@d", v[2]!);
                insert.Parameters.AddWithValue("@e", v[3]!); insert.Parameters.AddWithValue("@w", v[4]!); insert.Parameters.AddWithValue("@i", v[5]!);
                insert.Parameters.AddWithValue("@tc", v[6]!); insert.Parameters.AddWithValue("@te", v[7]!);
                insert.Parameters.AddWithValue("@sub", v[8] ?? DBNull.Value); insert.Parameters.AddWithValue("@body", v[9] ?? DBNull.Value);
                insert.Parameters.AddWithValue("@a", v[10]!); insert.Parameters.AddWithValue("@rd", v[11] ?? DBNull.Value);
                await insert.ExecuteNonQueryAsync(ct);
                added++;
            }
            var checksum = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(template + "|rules-by-name")));
            await using (var mark = new SqlCommand(
                "MERGE dbo.SchemaVersions AS t USING (SELECT @n AS ScriptName) AS s ON t.ScriptName = s.ScriptName " +
                "WHEN MATCHED THEN UPDATE SET Checksum = @c, Kind = N'Template', AppliedDate = SYSUTCDATETIME() " +
                "WHEN NOT MATCHED THEN INSERT (ScriptName, Kind, Checksum, AppliedDate) VALUES (@n, N'Template', @c, SYSUTCDATETIME());", conn, tx))
            {
                mark.Parameters.AddWithValue("@n", "copy:NotificationRules");
                mark.Parameters.AddWithValue("@c", checksum);
                await mark.ExecuteNonQueryAsync(ct);
            }
            await tx.CommitAsync(ct);
            return added;
        }
        catch
        {
            await tx.RollbackAsync(ct);
            throw;
        }
    }

    private async Task<ScriptRun> CopyTemplateDataAsync(TenantDatabase reg, bool forceAll, CancellationToken ct)
    {
        var applied = new List<string>();
        var warnings = new List<string>();
        var template = TemplateDatabase;
        var database = reg.DatabaseName;
        if (template.Length == 0 || string.Equals(template, database, StringComparison.OrdinalIgnoreCase))
            return new ScriptRun(applied, null, warnings);

        await using var src = new SqlConnection(ConnectionFor(template));
        try
        {
            await src.OpenAsync(ct);
        }
        catch (SqlException ex)
        {
            warnings.Add($"Template database {template} not found or {LoginText} cannot open it ({ex.Message}) - master data not copied.");
            return new ScriptRun(applied, null, warnings);
        }

        await using var conn = new SqlConnection(TenantConnection(reg));
        await conn.OpenAsync(ct);

        var done = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        await using (var read = new SqlCommand("SELECT ScriptName FROM dbo.SchemaVersions WHERE Kind = N'Template'", conn))
        await using (var r = await read.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct)) done.Add(r.GetString(0));

        const string ColumnsSql = @"
SELECT c.name
  FROM sys.columns c
 WHERE c.object_id = OBJECT_ID(@t, N'U')
   AND c.is_computed = 0
   AND TYPE_NAME(c.user_type_id) NOT IN (N'timestamp', N'rowversion')
 ORDER BY c.column_id;";

        async Task<List<string>> ColumnsAsync(SqlConnection c, string table)
        {
            var list = new List<string>();
            await using var cmd = new SqlCommand(ColumnsSql, c);
            cmd.Parameters.AddWithValue("@t", "dbo." + Q(table));
            await using var r = await cmd.ExecuteReaderAsync(ct);
            while (await r.ReadAsync(ct)) list.Add(r.GetString(0));
            return list;
        }

        string? last = null;
        // A company the master data was never copied to is a new one: it also gets the default reminder rules.
        var newCompany = !done.Contains("copy:ServiceCategories") && !done.Contains("copy:Services");
        var notInTemplate = new List<string>();
        var rolesHandled = false;
        foreach (var table in TemplateTables)
        {
            var marker = "copy:" + table;
            if (!forceAll && done.Contains(marker)) { last = marker; continue; }

            // Columns present in both databases (computed / rowversion columns cannot be inserted).
            var templateColumns = new HashSet<string>(await ColumnsAsync(src, table), StringComparer.OrdinalIgnoreCase);
            var columns = (await ColumnsAsync(conn, table)).Where(templateColumns.Contains).ToList();
            if (templateColumns.Count == 0) { notInTemplate.Add(table); continue; }
            if (columns.Count == 0)
            {
                warnings.Add($"Master data {table}: table missing in {database} - skipped.");
                continue;
            }

            // Roles and their permissions are matched by role NAME (the two databases number their roles differently).
            if (table.Equals("Roles", StringComparison.OrdinalIgnoreCase) || table.Equals("RolePermissions", StringComparison.OrdinalIgnoreCase))
            {
                if (rolesHandled) continue;
                rolesHandled = true;
                if (!forceAll && done.Contains("copy:Roles") && done.Contains("copy:RolePermissions")) { last = "copy:" + table; continue; }

                var permissionColumns = new HashSet<string>(await ColumnsAsync(src, "RolePermissions"), StringComparer.OrdinalIgnoreCase);
                var flags = (await ColumnsAsync(conn, "RolePermissions")).Where(c => permissionColumns.Contains(c)
                    && !c.Equals("RolePermissionId", StringComparison.OrdinalIgnoreCase) && !c.Equals("RoleId", StringComparison.OrdinalIgnoreCase)).ToList();
                try
                {
                    var (roles, permissions) = await CopyRolesByNameAsync(src, conn, template, flags, newCompany && !done.Contains("copy:Roles"), ct);
                    if (roles > 0) applied.Add($"MasterData/Roles ({roles} roles, {permissions} permissions from {template})");
                    last = "copy:" + table;
                }
                catch (Exception ex) when (ex is SqlException or InvalidOperationException)
                {
                    _logger.LogWarning(ex, "Copying roles from {Template} into {Db} failed", template, database);
                    warnings.Add($"Master data roles and permissions: {ex.Message}");
                }
                continue;
            }

            // Menus are matched by MenuKey: the two databases number their menus differently, so copying by ID skipped
            // groups whose number was taken and left their pages under another menu.
            if (table.Equals("MenuItems", StringComparison.OrdinalIgnoreCase))
            {
                if (!forceAll && done.Contains(marker)) { last = marker; continue; }
                try
                {
                    var menus = await CopyMenusByKeyAsync(src, conn, template, columns, ct);
                    if (menus > 0) applied.Add($"MasterData/MenuItems ({menus} rows from {template})");
                    last = marker;
                }
                catch (Exception ex) when (ex is SqlException or InvalidOperationException)
                {
                    _logger.LogWarning(ex, "Copying menus from {Template} into {Db} failed", template, database);
                    warnings.Add($"Master data MenuItems: {ex.Message}");
                }
                continue;
            }

            var keys = new List<string>();
            await using (var pk = new SqlCommand(@"
SELECT c.name
  FROM sys.indexes i
  JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id
  JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
 WHERE i.object_id = OBJECT_ID(@t, N'U') AND i.is_primary_key = 1
 ORDER BY ic.key_ordinal;", conn))
            {
                pk.Parameters.AddWithValue("@t", "dbo." + Q(table));
                await using var r = await pk.ExecuteReaderAsync(ct);
                while (await r.ReadAsync(ct)) keys.Add(r.GetString(0));
            }
            // A key column the template does not have cannot be matched - treat the table as keyless.
            var keyIndexes = keys.Select(k => columns.FindIndex(c => string.Equals(c, k, StringComparison.OrdinalIgnoreCase))).ToList();
            if (keyIndexes.Any(i => i < 0)) keyIndexes.Clear();

            bool hasIdentity;
            await using (var id = new SqlCommand("SELECT CAST(OBJECTPROPERTY(OBJECT_ID(@t, N'U'), 'TableHasIdentity') AS INT)", conn))
            {
                id.Parameters.AddWithValue("@t", "dbo." + Q(table));
                hasIdentity = Convert.ToInt32(await id.ExecuteScalarAsync(ct) ?? 0) == 1;
            }

            var list = string.Join(", ", columns.Select(Q));
            var dst = "dbo." + Q(table);
            try
            {
                // Template rows.
                var rows = new List<object[]>();
                await using (var cmd = new SqlCommand($"SELECT {list} FROM {dst};", src) { CommandTimeout = 600 })
                await using (var r = await cmd.ExecuteReaderAsync(ct))
                {
                    while (await r.ReadAsync(ct))
                    {
                        var values = new object[columns.Count];
                        r.GetValues(values);
                        rows.Add(values);
                    }
                }

                // Missing rows only (by primary key, then by the table's other unique keys); a table without a key is copied only while empty.
                List<object[]> missing;
                if (keyIndexes.Count > 0)
                {
                    var have = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                    await using (var cmd = new SqlCommand($"SELECT {string.Join(", ", keyIndexes.Select(i => Q(columns[i])))} FROM {dst};", conn) { CommandTimeout = 600 })
                    await using (var r = await cmd.ExecuteReaderAsync(ct))
                    {
                        while (await r.ReadAsync(ct))
                        {
                            var values = new object[keyIndexes.Count];
                            r.GetValues(values);
                            have.Add(RowKey(values));
                        }
                    }
                    missing = rows.Where(row => !have.Contains(RowKey(keyIndexes.Select(i => row[i]).ToArray()))).ToList();
                }
                else
                {
                    await using var cmd = new SqlCommand($"SELECT CASE WHEN EXISTS (SELECT 1 FROM {dst}) THEN 1 ELSE 0 END;", conn);
                    missing = Convert.ToInt32(await cmd.ExecuteScalarAsync(ct)) == 1 ? new List<object[]>() : rows;
                }

                // A row is also not "missing" when another unique key of it (e.g. MenuKey, Name, StatusCode) is already there under a
                // different id - the schema scripts of a new database seed some rows themselves. Copying those would break the
                // unique constraint and roll back the whole table.
                if (missing.Count > 0)
                {
                    var uniqueSets = new Dictionary<int, List<string>>();
                    await using (var uqCmd = new SqlCommand(@"
SELECT i.index_id, c.name
  FROM sys.indexes i
  JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.is_included_column = 0
  JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
 WHERE i.object_id = OBJECT_ID(@t, N'U') AND i.is_unique = 1 AND i.is_primary_key = 0 AND i.has_filter = 0
 ORDER BY i.index_id, ic.key_ordinal;", conn))
                    {
                        uqCmd.Parameters.AddWithValue("@t", dst);
                        await using var uqRd = await uqCmd.ExecuteReaderAsync(ct);
                        while (await uqRd.ReadAsync(ct))
                        {
                            var indexId = uqRd.GetInt32(0);
                            if (!uniqueSets.TryGetValue(indexId, out var uniqueColumns)) uniqueSets[indexId] = uniqueColumns = new List<string>();
                            uniqueColumns.Add(uqRd.GetString(1));
                        }
                    }
                    foreach (var uniqueColumns in uniqueSets.Values)
                    {
                        var positions = uniqueColumns.Select(n => columns.FindIndex(c => string.Equals(c, n, StringComparison.OrdinalIgnoreCase))).ToList();
                        if (positions.Any(i => i < 0)) continue;
                        var existing = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                        await using (var exCmd = new SqlCommand($"SELECT {string.Join(", ", uniqueColumns.Select(Q))} FROM {dst};", conn) { CommandTimeout = 600 })
                        await using (var exRd = await exCmd.ExecuteReaderAsync(ct))
                        {
                            while (await exRd.ReadAsync(ct))
                            {
                                var exValues = new object[uniqueColumns.Count];
                                exRd.GetValues(exValues);
                                existing.Add(RowKey(exValues));
                            }
                        }
                        missing = missing.Where(row => !existing.Contains(RowKey(positions.Select(i => row[i]).ToArray()))).ToList();
                    }
                }

                await using var tx = (SqlTransaction)await conn.BeginTransactionAsync(ct);
                try
                {
                    var inserted = 0;
                    // Several rows per INSERT, under SQL Server's 2100-parameter / 1000-row limits.
                    var perBatch = Math.Max(1, Math.Min(1000, 2000 / columns.Count));
                    for (var start = 0; start < missing.Count; start += perBatch)
                    {
                        var batch = missing.Skip(start).Take(perBatch).ToList();
                        var sql = new StringBuilder();
                        if (hasIdentity) sql.Append($"SET IDENTITY_INSERT {dst} ON;\n");
                        sql.Append($"INSERT INTO {dst} ({list}) VALUES ");
                        await using var cmd = new SqlCommand { Connection = conn, Transaction = tx, CommandTimeout = 600 };
                        for (var row = 0; row < batch.Count; row++)
                        {
                            if (row > 0) sql.Append(", ");
                            sql.Append('(');
                            for (var col = 0; col < columns.Count; col++)
                            {
                                var name = $"@p{row}_{col}";
                                if (col > 0) sql.Append(", ");
                                sql.Append(name);
                                cmd.Parameters.Add(ParameterFor(name, batch[row][col]));
                            }
                            sql.Append(')');
                        }
                        sql.Append(";\n");
                        if (hasIdentity) sql.Append($"SET IDENTITY_INSERT {dst} OFF;");
                        cmd.CommandText = sql.ToString();
                        await cmd.ExecuteNonQueryAsync(ct);
                        inserted += batch.Count;
                    }

                    var checksum = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(template + "|" + list)));
                    await using (var mark = new SqlCommand(
                        "MERGE dbo.SchemaVersions AS t USING (SELECT @n AS ScriptName) AS s ON t.ScriptName = s.ScriptName " +
                        "WHEN MATCHED THEN UPDATE SET Checksum = @c, Kind = N'Template', AppliedDate = SYSUTCDATETIME() " +
                        "WHEN NOT MATCHED THEN INSERT (ScriptName, Kind, Checksum, AppliedDate) VALUES (@n, N'Template', @c, SYSUTCDATETIME());", conn, tx))
                    {
                        mark.Parameters.AddWithValue("@n", marker);
                        mark.Parameters.AddWithValue("@c", checksum);
                        await mark.ExecuteNonQueryAsync(ct);
                    }
                    await tx.CommitAsync(ct);
                    if (inserted > 0) applied.Add($"MasterData/{table} ({inserted} rows from {template})");
                    last = marker;
                }
                catch
                {
                    await tx.RollbackAsync(ct);
                    throw;
                }
            }
            catch (Exception ex) when (ex is SqlException or InvalidOperationException)
            {
                _logger.LogWarning(ex, "Copying {Table} from {Template} into {Db} failed", table, template, database);
                warnings.Add($"Master data {table}: {ex.Message}");
            }
        }
        if (newCompany && !done.Contains("copy:NotificationRules"))
        {
            try
            {
                var rules = await CopyReminderRulesByNameAsync(src, conn, template, ct);
                if (rules > 0) applied.Add($"MasterData/NotificationRules ({rules} rules from {template})");
            }
            catch (Exception ex) when (ex is SqlException or InvalidOperationException)
            {
                _logger.LogWarning(ex, "Copying reminder rules from {Template} into {Db} failed", template, database);
                warnings.Add($"Master data NotificationRules: {ex.Message}");
            }
        }
        if (notInTemplate.Count > 0)
            warnings.Add((notInTemplate.Count == TemplateTables.Length
                    ? $"Master data: the template database {template} has none of the master-data tables, or {LoginText} cannot read them"
                    : $"Master data: {string.Join(", ", notInTemplate)} not found in the template database {template}, or {LoginText} cannot read them")
                + $" - {database} keeps the default data from the setup scripts. To copy the template's own data, give {LoginText} read access to {template} and click Re-seed.");
        return new ScriptRun(applied, last, warnings);
    }

    /// <summary>Primary-key values as one comparable text (case-insensitive, like SQL Server's default collation).</summary>
    private static string RowKey(object[] values) =>
        string.Join("\u001F", values.Select(v => v is DBNull or null ? "\u0000" : Convert.ToString(v, System.Globalization.CultureInfo.InvariantCulture)));

    /// <summary>A parameter for a copied value; dates as datetime2 so no value is rounded or out of range.</summary>
    private static SqlParameter ParameterFor(string name, object value) => value switch
    {
        DateTime d => new SqlParameter(name, System.Data.SqlDbType.DateTime2) { Value = d },
        byte[] b => new SqlParameter(name, System.Data.SqlDbType.VarBinary, -1) { Value = b },
        _ => new SqlParameter(name, value ?? DBNull.Value),
    };

    // ------------------------------------------------------------------ helpers

    private string BaseConnectionString =>
        _config.GetConnectionString("DefaultConnection") ?? throw new InvalidOperationException("ConnectionStrings:DefaultConnection is missing.");

    private string ConnectionFor(string database)
    {
        var b = new SqlConnectionStringBuilder(BaseConnectionString) { InitialCatalog = database };
        return b.ConnectionString;
    }

    private static string Q(string name) => "[" + name.Replace("]", "]]") + "]";

    private async Task<string> UniqueDatabaseNameAsync(string tenantCode, CancellationToken ct)
    {
        var clean = Regex.Replace(tenantCode ?? string.Empty, "[^A-Za-z0-9_]", string.Empty);
        if (clean.Length == 0) clean = "TENANT";
        var baseName = (Prefix + clean.ToUpperInvariant());
        if (baseName.Length > 100) baseName = baseName[..100];
        var name = baseName;
        for (var i = 2; await _db.TenantDatabases.AnyAsync(r => r.DatabaseName == name, ct); i++) name = $"{baseName}_{i}";
        return name;
    }

    /// <summary>True when the database was created now, false when it was already there.</summary>
    private async Task<bool> CreateDatabaseIfMissingAsync(string database, CancellationToken ct)
    {
        await using var conn = new SqlConnection(ConnectionFor("master"));
        await conn.OpenAsync(ct);
        await using var cmd = new SqlCommand($"IF DB_ID(@n) IS NULL BEGIN CREATE DATABASE {Q(database)}; SELECT 1; END ELSE SELECT 0;", conn) { CommandTimeout = 600 };
        cmd.Parameters.AddWithValue("@n", database);
        return Convert.ToInt32(await cmd.ExecuteScalarAsync(ct)) == 1;
    }

    /// <summary>
    /// Automatic mode with a provisioning login (Settings > Database server): creates the database, then the tenant's own
    /// SQL login (generated password, saved encrypted) as owner of this database only - so every later step, the branch
    /// filter included, and the Business Panel API open it with that login. Safe to run again: an existing login keeps its
    /// saved password, or gets a new one when none is saved. True when the database was created now.
    /// </summary>
    private async Task<bool> CreateWithProvisioningLoginAsync(TenantDatabase reg, string provLogin, string provPassword, CancellationToken ct)
    {
        if (CredentialKey.Length == 0)
            throw new InvalidOperationException("TenantDatabase:CredentialKey is not set in the Admin Panel API's settings - it is needed to save " +
                "the new database login's password (encrypted). Add it (same value as MultiTenant:CredentialKey of the Business Panel API) and run again.");
        var store = new ProvisioningServerStore(_config);
        var database = reg.DatabaseName;
        var login = string.IsNullOrWhiteSpace(reg.DbUser) ? database.ToLowerInvariant().Replace('-', '_') + "_app" : reg.DbUser.Trim();
        string? password = null;
        if (!string.IsNullOrEmpty(reg.DbPassword))
        {
            try { password = TenantDbSecret.Unprotect(reg.DbPassword, CredentialKey); }
            catch (Exception ex) when (ex is CryptographicException or FormatException) { password = null; }
        }
        var newPassword = password == null;
        password ??= GeneratePassword();
        static string Lit(string s) => "N'" + s.Replace("'", "''") + "'";

        bool created;
        try
        {
            await using (var master = new SqlConnection(store.MasterConnection(provLogin, provPassword)))
            {
                await master.OpenAsync(ct);
                await using var cmd = new SqlCommand($@"
DECLARE @created BIT = 0;
IF DB_ID(@db) IS NULL BEGIN CREATE DATABASE {Q(database)}; SET @created = 1; END;
IF SUSER_ID(@login) IS NULL
    CREATE LOGIN {Q(login)} WITH PASSWORD = {Lit(password)}, DEFAULT_DATABASE = {Q(database)}, CHECK_EXPIRATION = OFF;
ELSE IF @reset = 1
    ALTER LOGIN {Q(login)} WITH PASSWORD = {Lit(password)};
SELECT @created;", master) { CommandTimeout = 600 };
                cmd.Parameters.AddWithValue("@db", database);
                cmd.Parameters.AddWithValue("@login", login);
                cmd.Parameters.AddWithValue("@reset", newPassword);
                created = Convert.ToBoolean(await cmd.ExecuteScalarAsync(ct));
            }
            await using (var db = new SqlConnection(store.MasterConnection(provLogin, provPassword, database)))
            {
                await db.OpenAsync(ct);
                await using var cmd = new SqlCommand($@"
IF DATABASE_PRINCIPAL_ID(@login) IS NULL CREATE USER {Q(login)} FOR LOGIN {Q(login)};
IF ISNULL(IS_ROLEMEMBER(N'db_owner', @login), 0) = 0 ALTER ROLE db_owner ADD MEMBER {Q(login)};", db);
                cmd.Parameters.AddWithValue("@login", login);
                await cmd.ExecuteNonQueryAsync(ct);
            }
        }
        catch (SqlException ex)
        {
            throw new InvalidOperationException(ex.Number == 18456
                ? $"The provisioning login {provLogin} could not sign in - check it in Settings > Database server (Test connection)."
                : $"Creating {database} and its login {login} with the provisioning login {provLogin} failed: {ex.Message} " +
                  "Check Settings > Database server (Test connection). If the database already existed, the provisioning login must be its owner.", ex);
        }

        reg.DbUser = login;
        if (newPassword) reg.DbPassword = TenantDbSecret.Protect(password, CredentialKey);
        reg.ModifiedDate = DateTime.UtcNow;
        await _db.SaveChangesAsync(ct);
        return created;
    }

    /// <summary>32 characters with upper, lower, digit and symbol (meets SQL Server's password policy); no quotes.</summary>
    private static string GeneratePassword()
    {
        const string upper = "ABCDEFGHJKLMNPQRSTUVWXYZ", lower = "abcdefghijkmnpqrstuvwxyz", digits = "23456789", symbols = "!#%*-_=+";
        const string all = upper + lower + digits + symbols;
        var chars = new char[32];
        chars[0] = upper[RandomNumberGenerator.GetInt32(upper.Length)];
        chars[1] = lower[RandomNumberGenerator.GetInt32(lower.Length)];
        chars[2] = digits[RandomNumberGenerator.GetInt32(digits.Length)];
        chars[3] = symbols[RandomNumberGenerator.GetInt32(symbols.Length)];
        for (var i = 4; i < chars.Length; i++) chars[i] = all[RandomNumberGenerator.GetInt32(all.Length)];
        RandomNumberGenerator.Shuffle(chars.AsSpan());
        return new string(chars);
    }

    /// <summary>Automatic mode: CREATE DATABASE, with a clear message when the API's login is not allowed to.</summary>
    private async Task<bool> CreateDatabaseAutomaticAsync(string database, CancellationToken ct)
    {
        try
        {
            return await CreateDatabaseIfMissingAsync(database, ct);
        }
        catch (SqlException ex) when (ex.Number is 262 or 1802 or 5011)
        {
            throw new InvalidOperationException(
                $"SQL login {LoginText} is not allowed to create databases on this server ({ex.Message}) " +
                $"Either switch this tenant to Manual: create database {database} yourself (Plesk > Databases > Add Database, " +
                $"exact name {database}, {LoginText} as owner) and click Run again - or have the SQL Server administrator run " +
                $"USE [master]; CREATE USER [{SqlLogin ?? "login"}] FOR LOGIN [{SqlLogin ?? "login"}]; GRANT CREATE DATABASE TO [{SqlLogin ?? "login"}];", ex);
        }
    }

    /// <summary>
    /// Manual mode: the database must already exist and whoever opens it (its own user, or else the API's login)
    /// must be able to open it, read, write and create tables in it. Throws a message that tells the operator
    /// exactly what to do.
    /// </summary>
    private async Task EnsureManualDatabaseUsableAsync(TenantDatabase reg, CancellationToken ct)
    {
        var database = reg.DatabaseName;
        var own = HasOwnLogin(reg);
        var who = WhoText(reg);
        try
        {
            await using var conn = new SqlConnection(TenantConnection(reg));
            await conn.OpenAsync(ct);
            await using var cmd = new SqlCommand(@"
SELECT ISNULL(HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'CREATE TABLE'), 0)
     & ISNULL(HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'SELECT'), 0)
     & ISNULL(HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'INSERT'), 0)
     & ISNULL(HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'UPDATE'), 0)", conn);
            if (Convert.ToInt32(await cmd.ExecuteScalarAsync(ct)) != 1)
                throw new InvalidOperationException(own
                    ? $"Database {database} opens with {who}, but that user cannot read, write and create tables in it. " +
                      $"In Plesk open Databases > {database} > User Management and give {reg.DbUser} full access (db_owner) - not only \"Read and Write\" - then run again."
                    : $"Database {database} exists, but {LoginText} cannot create tables in it. " +
                      $"In Plesk open the database > User Management and give {LoginText} full (db_owner) access - or enter the " +
                      $"database's own Plesk user and password on the Manual panel - then click Run again.");
        }
        catch (SqlException ex) when (ex.Number is 4060 or 916 or 18456)
        {
            if (own && ex.Number == 18456)
                throw new InvalidOperationException(
                    $"Database user {reg.DbUser} could not sign in to SQL Server - the user name or password is wrong, or the user " +
                    $"belongs to another server. Check it in Plesk (Databases > {database} > User Management), enter it again and run again.", ex);

            bool exists;
            try
            {
                if (!string.IsNullOrWhiteSpace(reg.DbServer)) throw new InvalidOperationException("other server");
                await using var master = new SqlConnection(ConnectionFor("master"));
                await master.OpenAsync(ct);
                await using var check = new SqlCommand("SELECT CASE WHEN DB_ID(@n) IS NULL THEN 0 ELSE 1 END", master);
                check.Parameters.AddWithValue("@n", database);
                exists = Convert.ToInt32(await check.ExecuteScalarAsync(ct)) == 1;
            }
            catch (Exception ex2) when (ex2 is SqlException or InvalidOperationException)
            {
                exists = false;
            }
            if (own)
                throw new InvalidOperationException(exists
                    ? $"Database {database} exists, but database user {reg.DbUser} cannot open it. In Plesk open Databases > {database} > " +
                      $"User Management and make sure {reg.DbUser} is a user of this database, then run again."
                    : $"Manual database: {database} has not been created yet. In Plesk go to Databases > Add Database, use the exact name " +
                      $"{database} on this SQL server with user {reg.DbUser}, then run again.", ex);
            throw new InvalidOperationException(exists
                ? $"Database {database} exists, but {LoginText} cannot open it. Enter the database's own Plesk user and password on " +
                  $"the Manual panel - or in Plesk add {LoginText} to it with full (db_owner) access - then click Run again."
                : $"Manual database: {database} has not been created yet. In Plesk go to Databases > Add Database, use the exact name " +
                  $"{database} on this SQL server, enter its user and password on the Manual panel, then click Run again.", ex);
        }
    }

    /// <summary>The procedures use STRING_SPLIT and the JSON functions, which need database compatibility level 130
    /// (SQL Server 2016) or higher - a database made with a lower level gets a warning on the Control Center.</summary>
    private async Task<string?> CompatibilityWarningAsync(TenantDatabase reg, CancellationToken ct)
    {
        try
        {
            await using var conn = new SqlConnection(TenantConnection(reg));
            await conn.OpenAsync(ct);
            await using var cmd = new SqlCommand("SELECT compatibility_level FROM sys.databases WHERE name = DB_NAME();", conn);
            var level = Convert.ToInt32(await cmd.ExecuteScalarAsync(ct) ?? 0);
            return level is > 0 and < 130
                ? $"Database {reg.DatabaseName} has compatibility level {level} - it needs 130 or higher (STRING_SPLIT / JSON in the procedures). " +
                  $"Ask the server administrator to run: ALTER DATABASE [{reg.DatabaseName}] SET COMPATIBILITY_LEVEL = 130;"
                : null;
        }
        catch (SqlException ex)
        {
            _logger.LogWarning(ex, "Could not read the compatibility level of {Db}", reg.DatabaseName);
            return null;
        }
    }

    private async Task EnsureVersionsTableAsync(TenantDatabase reg, CancellationToken ct)
    {
        await using var conn = new SqlConnection(TenantConnection(reg));
        await conn.OpenAsync(ct);
        const string sql = @"IF OBJECT_ID(N'dbo.SchemaVersions', N'U') IS NULL
CREATE TABLE dbo.SchemaVersions
(
    ScriptName  NVARCHAR(260) NOT NULL CONSTRAINT PK_SchemaVersions PRIMARY KEY,
    Kind        NVARCHAR(20)  NOT NULL,
    Checksum    CHAR(64)      NOT NULL,
    AppliedDate DATETIME2(7)  NOT NULL
);";
        await using var cmd = new SqlCommand(sql, conn);
        await cmd.ExecuteNonQueryAsync(ct);
    }

    /// <summary>Creates SuperAdminPanel.dbo.TenantDatabases on first use, so no manual script is needed.</summary>
    private async Task EnsureRegistryTableAsync(CancellationToken ct)
    {
        const string sql = @"IF OBJECT_ID(N'dbo.TenantDatabases', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.TenantDatabases
    (
        TenantDatabaseId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_TenantDatabases PRIMARY KEY,
        TenantId         INT            NOT NULL,
        DatabaseName     NVARCHAR(128)  NOT NULL,
        ServerName       NVARCHAR(128)  NULL,
        SchemaVersion    NVARCHAR(260)  NULL,
        SeedVersion      NVARCHAR(260)  NULL,
        ProvisioningStep INT            NOT NULL CONSTRAINT DF_TenantDatabases_Step DEFAULT (0),
        Status           NVARCHAR(20)   NOT NULL CONSTRAINT DF_TenantDatabases_Status DEFAULT (N'Pending'),
        LastError        NVARCHAR(MAX)  NULL,
        IsEnabled        BIT            NOT NULL CONSTRAINT DF_TenantDatabases_IsEnabled DEFAULT (1),
        CreatedDate      DATETIME2(7)   NOT NULL CONSTRAINT DF_TenantDatabases_CreatedDate DEFAULT (SYSUTCDATETIME()),
        LastMigratedDate DATETIME2(7)   NULL,
        LastBackupDate   DATETIME2(7)   NULL,
        ModifiedDate     DATETIME2(7)   NULL,
        CONSTRAINT FK_TenantDatabases_Tenants FOREIGN KEY (TenantId) REFERENCES dbo.Tenants (TenantId) ON DELETE CASCADE
    );
    CREATE UNIQUE INDEX IX_TenantDatabases_TenantId ON dbo.TenantDatabases (TenantId);
    CREATE UNIQUE INDEX IX_TenantDatabases_DatabaseName ON dbo.TenantDatabases (DatabaseName);
END;
-- Columns added later (owner login) - added to an existing table automatically.
IF COL_LENGTH(N'dbo.TenantDatabases', N'OwnerFirstName') IS NULL ALTER TABLE dbo.TenantDatabases ADD OwnerFirstName NVARCHAR(100) NULL;
IF COL_LENGTH(N'dbo.TenantDatabases', N'OwnerLastName') IS NULL ALTER TABLE dbo.TenantDatabases ADD OwnerLastName NVARCHAR(100) NULL;
IF COL_LENGTH(N'dbo.TenantDatabases', N'OwnerEmail') IS NULL ALTER TABLE dbo.TenantDatabases ADD OwnerEmail NVARCHAR(200) NULL;
IF COL_LENGTH(N'dbo.TenantDatabases', N'OwnerPasswordHash') IS NULL ALTER TABLE dbo.TenantDatabases ADD OwnerPasswordHash NVARCHAR(200) NULL;
IF COL_LENGTH(N'dbo.TenantDatabases', N'OwnerUserId') IS NULL ALTER TABLE dbo.TenantDatabases ADD OwnerUserId INT NULL;
IF COL_LENGTH(N'dbo.TenantDatabases', N'VerifiedDate') IS NULL ALTER TABLE dbo.TenantDatabases ADD VerifiedDate DATETIME2(7) NULL;
IF COL_LENGTH(N'dbo.TenantDatabases', N'VerifiedBy') IS NULL ALTER TABLE dbo.TenantDatabases ADD VerifiedBy NVARCHAR(200) NULL;
IF COL_LENGTH(N'dbo.TenantDatabases', N'SettingsJson') IS NULL ALTER TABLE dbo.TenantDatabases ADD SettingsJson NVARCHAR(MAX) NULL;
IF COL_LENGTH(N'dbo.TenantDatabases', N'DatabaseMode') IS NULL ALTER TABLE dbo.TenantDatabases ADD DatabaseMode NVARCHAR(10) NOT NULL CONSTRAINT DF_TenantDatabases_DatabaseMode DEFAULT (N'Automatic');
IF COL_LENGTH(N'dbo.TenantDatabases', N'DbUser') IS NULL ALTER TABLE dbo.TenantDatabases ADD DbUser NVARCHAR(128) NULL;
IF COL_LENGTH(N'dbo.TenantDatabases', N'DbPassword') IS NULL ALTER TABLE dbo.TenantDatabases ADD DbPassword NVARCHAR(500) NULL;
IF COL_LENGTH(N'dbo.TenantDatabases', N'DbServer') IS NULL ALTER TABLE dbo.TenantDatabases ADD DbServer NVARCHAR(256) NULL;
-- Start / finish time of every provisioning step, per tenant.
IF OBJECT_ID(N'dbo.TenantProvisioningSteps', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.TenantProvisioningSteps
    (
        TenantProvisioningStepId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_TenantProvisioningSteps PRIMARY KEY,
        TenantId      INT            NOT NULL,
        StepNo        INT            NOT NULL,
        StepName      NVARCHAR(100)  NOT NULL,
        StartedDate   DATETIME2(7)   NULL,
        CompletedDate DATETIME2(7)   NULL,
        Detail        NVARCHAR(500)  NULL,
        CONSTRAINT FK_TenantProvisioningSteps_Tenants FOREIGN KEY (TenantId) REFERENCES dbo.Tenants (TenantId) ON DELETE CASCADE
    );
    CREATE UNIQUE INDEX IX_TenantProvisioningSteps_Tenant_Step ON dbo.TenantProvisioningSteps (TenantId, StepNo);
END;";
        await _db.Database.ExecuteSqlRawAsync(sql, ct);
    }

    /// <summary>The *.sql files of one kind, in file-name order. A missing folder simply means no scripts yet.</summary>
    private List<string> ScriptFiles(string kind)
    {
        var root = ScriptsRoot();
        if (root == null) return new List<string>();
        var dir = Path.Combine(root, kind);
        if (!Directory.Exists(dir)) return new List<string>();
        return Directory.GetFiles(dir, "*.sql", SearchOption.TopDirectoryOnly)
            .OrderBy(f => Path.GetFileName(f), StringComparer.OrdinalIgnoreCase)
            .ToList();
    }

    /// <summary>TenantDatabase:ScriptsPath, else the first TenantDatabase folder next to / above the API (source tree first, then the build output).</summary>
    private string? ScriptsRoot()
    {
        var configured = (_config["TenantDatabase:ScriptsPath"] ?? string.Empty).Trim();
        if (configured.Length > 0) return Directory.Exists(configured) ? configured : null;
        foreach (var start in new[] { _env.ContentRootPath, AppContext.BaseDirectory })
        {
            var dir = new DirectoryInfo(start);
            for (var i = 0; dir != null && i < 6; i++, dir = dir.Parent)
            {
                var candidate = Path.Combine(dir.FullName, "TenantDatabase");
                if (Directory.Exists(candidate)) return candidate;
            }
        }
        return null;
    }
}
