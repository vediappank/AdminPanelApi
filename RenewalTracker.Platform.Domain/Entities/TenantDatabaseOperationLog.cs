using System;
using System.ComponentModel.DataAnnotations;

namespace RenewalTracker.Platform.Domain.Entities;

/// <summary>
/// One row per database action an operator (or the automatic background migrator) ran on a tenant's
/// database - Migrate, Seed, Backup, Verify, RunScript, or a database-options change - with its result.
/// Written by PlatformTenantControlController.RunAsync, the single place all of those actions go through.
/// Shown on the Tenant Control Center ▸ Database tab so an operator can see exactly what happened and
/// when, across app restarts (unlike the page's own in-memory "Activity log", which resets on reload).
/// </summary>
public class TenantDatabaseOperationLog
{
    [Key]
    public int LogId { get; set; }

    public int TenantId { get; set; }

    /// <summary>"Migrate", "Seed", "Backup", "Verify", "RunScript", or "DatabaseOptions".</summary>
    [MaxLength(40)]
    public string Action { get; set; } = string.Empty;

    /// <summary>Extra context for the action - e.g. "Schema/010_Foo.sql" for RunScript. Null when not needed.</summary>
    [MaxLength(300)]
    public string? Detail { get; set; }

    public bool Success { get; set; }

    [MaxLength(1000)]
    public string? Message { get; set; }

    /// <summary>The signed-in operator's e-mail, or null for the automatic background migrator.</summary>
    [MaxLength(200)]
    public string? PerformedBy { get; set; }

    public DateTime PerformedDate { get; set; }
}
