using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;

namespace RenewalTracker.Platform.Application.Interfaces;

/// <summary>
/// Creates and maintains each tenant's own database automatically - see
/// TenantDatabaseService and TenantDatabase/README.md.
/// </summary>
public interface ITenantDatabaseService
{
    /// <summary>Creates the tenant database if missing, then applies every pending Schema and MasterData script. Never throws - failures are stored on dbo.TenantDatabases.</summary>
    Task<TenantDatabaseRunResult> EnsureUpToDateAsync(int tenantId, CancellationToken ct = default);

    /// <summary>
    /// Provision tenant / Complete provisioning: records the owner login (password stored only as a
    /// BCrypt hash) and queues the tenant for the background worker, which creates the database,
    /// schema, master data and the owner user straight away. Returns at once - progress is shown live
    /// on the Control Center.
    /// </summary>
    Task QueueProvisioningAsync(int tenantId, TenantOwnerLogin? owner, TenantSettings? settings = null, TenantDatabaseOptions? database = null, CancellationToken ct = default);

    /// <summary>
    /// Changes how the tenant's database is created (Automatic / Manual) and its name - only while the
    /// database step has not been done yet. runNow = queue the provisioning run straight away.
    /// </summary>
    Task<TenantDatabaseRunResult> SetDatabaseOptionsAsync(int tenantId, TenantDatabaseOptions options, bool runNow, CancellationToken ct = default);

    /// <summary>Checks a mode / name before anything is created (Provision tenant). forTenantId = the tenant being
    /// completed (its own database name is fine). Returns an error text, or null when fine.</summary>
    Task<string?> ValidateDatabaseOptionsAsync(TenantDatabaseOptions? options, int? forTenantId, CancellationToken ct = default);

    /// <summary>Default mode, suggested database name and the API's SQL login - for the Provision tenant form.</summary>
    Task<TenantDatabaseDefaults> GetDatabaseDefaultsAsync(string? tenantCode, CancellationToken ct = default);

    /// <summary>Re-runs every MasterData script (they must be safe to run twice).</summary>
    Task<TenantDatabaseRunResult> ReseedAsync(int tenantId, CancellationToken ct = default);

    /// <summary>Runs one named Schema or MasterData script on this tenant right now, regardless of whether it is
    /// already marked applied or has since changed - the manual override for exactly the "changed after it ran"
    /// situation the normal automatic run intentionally never re-applies on its own. The script must still be in
    /// TenantDatabase/{kind}/; it is matched by file name only, never run from anywhere else or with other content.</summary>
    Task<TenantDatabaseRunResult> RunScriptAsync(int tenantId, string kind, string scriptName, CancellationToken ct = default);

    /// <summary>Full COPY_ONLY backup of the tenant database.</summary>
    Task<TenantDatabaseRunResult> BackupAsync(int tenantId, CancellationToken ct = default);

    /// <summary>Failed / unfinished setup only (not yet verified): dropDatabase = drop the company's database and the login
    /// the API created for it; always clears the setup records (database record, steps, login directory entries) so the
    /// database can be set up again from the start. The company itself is kept.</summary>
    Task<TenantDatabaseRunResult> ResetDatabaseAsync(int tenantId, bool dropDatabase, CancellationToken ct = default);

    /// <summary>Deletes the company with every record that belongs to it, and its database (plus the login the API created)
    /// when the API is allowed to drop it. Payments are kept for the accounts, with the company link cleared.</summary>
    Task<TenantDatabaseRunResult> DeleteTenantAsync(int tenantId, CancellationToken ct = default);

    /// <summary>Manual setup: can the database be opened on that server with that user, and is the user its owner?
    /// tenantId (optional) = use the saved password when none is entered for the same user.</summary>
    /// <summary>Turns on the branch filter that was left out because the database user was not the owner.</summary>
    Task<TenantDatabaseRunResult> EnableBranchFilterAsync(int tenantId, CancellationToken ct = default);

    /// <summary>Branch filter on/off, whether the user may turn it on, and how many branches - null = unknown / not set up yet.</summary>
    Task<BranchFilterStatus?> GetBranchFilterStatusAsync(int tenantId, CancellationToken ct = default);

    Task<ConnectionTestResult> TestConnectionAsync(int? tenantId, TenantDatabaseOptions candidate, CancellationToken ct = default);

    /// <summary>Runs EnsureUpToDateAsync for every tenant whose database is enabled (used by the background worker).
    /// registryOnly = just create / upgrade SuperAdminPanel.dbo.TenantDatabases.</summary>
    Task MigrateAllAsync(CancellationToken ct = default, bool registryOnly = false);

    /// <summary>Business-side setup finished (only when the Business API call is on) - logged.</summary>
    Task MarkActiveAsync(int tenantId, CancellationToken ct = default);

    /// <summary>Operator confirms that every step is done: provisioning complete (step 8).</summary>
    Task<TenantDatabaseRunResult> VerifyAsync(int tenantId, string? verifiedBy, CancellationToken ct = default);

    /// <summary>Start / finish time of each provisioning step (dbo.TenantProvisioningSteps).</summary>
    Task<List<TenantProvisioningStepInfo>> GetStepsAsync(int tenantId, CancellationToken ct = default);

    /// <summary>The company name and logo the Business Panel shows after this tenant's users log in
    /// (tenant database dbo.ApplicationSettings "Tenant.Name" / "Tenant.Logo").</summary>
    Task<TenantBranding> GetBrandingAsync(int tenantId, CancellationToken ct = default);

    /// <summary>Whether the company has a default password for new Business Panel users (never the password itself).</summary>
    Task<TenantDefaultPassword> GetDefaultPasswordAsync(int tenantId, CancellationToken ct = default);

    /// <summary>Sets (password) or clears (null / empty) the default password for new users: only its BCrypt hash is stored,
    /// in the tenant database dbo.ApplicationSettings "Users.DefaultPasswordHash" (tenant script 060).</summary>
    Task<TenantDatabaseRunResult> SetDefaultPasswordAsync(int tenantId, string? password, CancellationToken ct = default);

    /// <summary>Saves the name (empty = the tenant's name) and logo (data URL; empty = no logo, the Bliss Point logo is shown),
    /// and the PDF template of each document (classic / modern / elegant / minimal; null = keep).</summary>
    Task<TenantDatabaseRunResult> SetBrandingAsync(int tenantId, string? companyName, string? logoDataUrl, CancellationToken ct = default,
        string? quotationTemplate = null, string? invoiceTemplate = null, string? receiptTemplate = null);

    /// <summary>Company name / logo of every tenant for the Tenants list - from the SuperAdminPanel copy
    /// (dbo.TenantBrandingCache, refreshed whenever branding is read or saved; tenants never seen are read once).</summary>
    Task<List<TenantBrandingSummary>> GetBrandingSummaryAsync(CancellationToken ct = default);

    /// <summary>One tenant's logo bytes from the SuperAdminPanel copy, or null.</summary>
    Task<(byte[] Bytes, string ContentType, DateTime UpdatedAt)?> GetCachedLogoAsync(int tenantId, CancellationToken ct = default);

    /// <summary>Read-only: what the tenant database should have (from the scripts and the template list)
    /// against what it actually has - for the Control Center "Provisioning details" screen.</summary>
    Task<TenantDatabaseProgress?> GetProgressAsync(int tenantId, CancellationToken ct = default);

    /// <summary>The company's branches (head office + sub-branches) read from its own database (dbo.Branches). Available = false with a Message while the database is not ready or the branches script has not reached it.</summary>
    Task<TenantBranches> GetBranchesAsync(int tenantId, CancellationToken ct = default);

    /// <summary>Adds (branchId null) or edits a branch in the company's database. FirstUser (new branches, or a branch without users) is created as a Business Panel user of that branch and registered in the login directory.</summary>
    Task<TenantDatabaseRunResult> SaveBranchAsync(int tenantId, int? branchId, TenantBranchSave save, TenantOwnerLogin? firstUser, CancellationToken ct = default);
}

/// <summary>One branch of a company. Users = Business Panel users placed in it; FirstUser* = its earliest user.</summary>
public record TenantBranchInfo(int BranchId, string Code, string Name, bool IsHeadOffice, string? Phone, string? Email, string? Address, string? TrackerPrefix, bool IsActive, int Users, string? FirstUserName, string? FirstUserEmail, List<TenantBranchUser>? UserList = null, List<TenantBranchEmployee>? EmployeeList = null);

/// <summary>A Business Panel user placed in a branch (read from the company's dbo.Users); AllBranches = head-office user who sees every branch.</summary>
public record TenantBranchUser(int UserId, string Name, string Email, string? RoleName, string Status, bool AllBranches, DateTime? CreatedDate);
/// <summary>An employee of a branch (the Employees list of that company, not a login).</summary>
public record TenantBranchEmployee(int EmployeeId, string? Code, string Name, string? JobTitle, string? Department, string? RoleName, string? Mobile, string? Email, bool IsActive, DateTime? JoinDate, int? UserId = null);

/// <summary>Branches of a company, or why they cannot be shown.</summary>
public record TenantBranches(bool Available, string? Message, List<TenantBranchInfo> Branches);

/// <summary>Fields of a branch entered in the Admin Panel. IsActive null = keep.</summary>
public record TenantBranchSave(string? Code, string? Name, string? Phone, string? Email, string? Address, string? TrackerPrefix, bool? IsActive);


public record TenantDatabaseRunResult(bool Success, string Message);

/// <summary>Default password for new users of one company: set or not, and when. The password itself is never returned.</summary>
public record TenantDefaultPassword(bool Available, string? Message, bool IsSet, DateTime? SetUtc);

/// <summary>One provisioning step: 0 registered ... 7 verified. Detail = what it did (e.g. "27 of 40 menus on").</summary>
public record TenantProvisioningStepInfo(int StepNo, string StepName, DateTime? StartedDate, DateTime? CompletedDate, string? Detail);

/// <summary>Tenant configuration entered on Provision tenant (empty = default: dd-MM-yyyy, UTC, USD).</summary>
public record TenantSettings(string? DateFormat, string? TimeZone, string? Currency);

/// <summary>Database creation modes - see TenantDatabase.DatabaseMode.</summary>
public static class TenantDatabaseModes
{
    public const string Automatic = "Automatic";
    public const string Manual = "Manual";

    /// <summary>"manual" / "Manual" -> Manual, anything else (or empty) -> null.</summary>
    public static string? Normalize(string? mode) =>
        string.Equals(mode?.Trim(), Manual, StringComparison.OrdinalIgnoreCase) ? Manual
        : string.Equals(mode?.Trim(), Automatic, StringComparison.OrdinalIgnoreCase) ? Automatic
        : null;
}

/// <summary>Chosen on Provision tenant / the provisioning screen. Null values = keep / use the default
/// (mode: TenantDatabase:DefaultMode, name: prefix + tenant code).
/// Manual mode: DbUser / DbPassword = the database's own SQL user (the one Plesk creates with the database).
/// DbUser null = keep, "" = none (use the API's own login). DbPassword empty = keep the saved one (same user only).</summary>
/// <summary>DbServer: Manual only - another SQL Server (null = keep, "" = the Admin Panel's own server).</summary>
public record TenantDatabaseOptions(string? Mode, string? DatabaseName, string? DbUser = null, string? DbPassword = null, string? DbServer = null);

/// <summary>Branch filter (row-level security): On, Owner = the database user may turn it on, Branches = how many.</summary>
public record BranchFilterStatus(bool On, bool Owner, int Branches);

/// <summary>One line of Test connection: what was checked, passed or not, and what to do.</summary>
/// <summary>Warning = not OK but not blocking (e.g. not the owner: set up without the branch filter).</summary>
public record ConnectionCheck(string Name, bool Ok, string Detail, bool Warning = false);

/// <summary>Test connection result: Ok = every check passed (the setup can be run).</summary>
public record ConnectionTestResult(bool Ok, string Server, bool SameServer, List<ConnectionCheck> Checks);

/// <summary>What the Provision tenant form pre-selects. SqlLogin = the login the API connects with -
/// in Manual mode either that login owns the database you create, or you enter the database's own user.
/// CanStoreDbPassword = TenantDatabase:CredentialKey is set (needed to save a database user's password).</summary>
public record TenantDatabaseDefaults(string DefaultMode, string SuggestedDatabaseName, string Prefix, string? SqlLogin, bool Enabled, bool CanStoreDbPassword, string? AdminServer = null);

/// <summary>Business Panel branding of one tenant. Available = false while its database has no settings table yet
/// (Message says why); DefaultName = the tenant's name, used when no company name is set.</summary>
public record TenantBranding(bool Available, string? Message, string? CompanyName, string? LogoDataUrl, string DefaultName,
    string QuotationTemplate = "classic", string InvoiceTemplate = "classic", string ReceiptTemplate = "classic");

/// <summary>Tenants list: the company name the Business Panel shows and whether a logo is set (GET .../{id}/logo serves it).</summary>
public record TenantBrandingSummary(int TenantId, string? CompanyName, bool HasLogo, DateTime? UpdatedAt);

/// <summary>The tenant's first admin (owner) login entered on Provision tenant.</summary>
public record TenantOwnerLogin(string FirstName, string? LastName, string Email, string Password);

/// <summary>Provisioning details of one tenant database. Null DatabaseName = no database registered yet.</summary>
public record TenantDatabaseProgress(
    int TenantId,
    string? DatabaseName,
    bool DatabaseExists,
    string? TemplateDatabase,
    bool TemplateExists,
    int ProvisioningStep,
    string? Status,
    string? LastError,
    DateTime? LastMigratedDate,
    DateTime CheckedDate,
    List<TenantDatabaseObjectProgress> Objects,
    List<TenantMasterDataProgress> MasterData,
    List<TenantScriptProgress> Scripts);

/// <summary>One table / view / procedure / function the Schema scripts create. Rows only for tables.</summary>
public record TenantDatabaseObjectProgress(string Name, string Type, bool Exists, long? Rows);

/// <summary>One master-data table copied from the template database.</summary>
public record TenantMasterDataProgress(string Table, bool Copied, DateTime? CopiedDate, long? TenantRows, long? TemplateRows);

/// <summary>One script file. Status: Applied, Pending, Changed (MasterData: re-runs on the next run; Schema: never re-run).</summary>
public record TenantScriptProgress(string Kind, string Name, string Status, DateTime? AppliedDate);
