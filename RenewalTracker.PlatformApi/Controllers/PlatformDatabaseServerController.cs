using Microsoft.AspNetCore.Mvc;
using RenewalTracker.Platform.Application.Interfaces;
using RenewalTracker.Platform.Infrastructure.Services;
using RenewalTracker.PlatformApi.Filters;

namespace RenewalTracker.PlatformApi.Controllers;

/// <summary>
/// Settings ▸ Database server - the SQL login that creates each new tenant's database and its own login automatically.
///   GET  api/platform/database-server        server, login, whether a password is saved (never the password)
///   PUT  api/platform/database-server        { login, password?, enabled }   empty password = keep the saved one
///   POST api/platform/database-server/test   { login, password? }            signs in and checks it may create databases and logins
/// Stored by ProvisioningServerStore; used by TenantDatabaseService for tenants in Automatic mode.
/// </summary>
[ApiController]
[Route("api/platform/database-server")]
[RequirePlatformModule("DATABASE_SERVER", "MESSAGING_SETTINGS")]
public class PlatformDatabaseServerController : ControllerBase
{
    private readonly ProvisioningServerStore _store;
    private readonly ICurrentPlatformUserService _user;
    private readonly ILogger<PlatformDatabaseServerController> _logger;

    public PlatformDatabaseServerController(IConfiguration config, ICurrentPlatformUserService user, ILogger<PlatformDatabaseServerController> logger)
    {
        _store = new ProvisioningServerStore(config);
        _user = user;
        _logger = logger;
    }

    public sealed class DatabaseServerRequest
    {
        public string? Login { get; set; }
        /// <summary>New password; empty = keep the saved one.</summary>
        public string? Password { get; set; }
        public bool Enabled { get; set; }
    }

    private string By => string.IsNullOrWhiteSpace(_user.Email) ? $"user#{_user.PlatformUserId}" : _user.Email;

    [HttpGet]
    public async Task<IActionResult> Get(CancellationToken ct) => Ok(await _store.GetAsync(ct));

    [HttpPut]
    public async Task<IActionResult> Save(DatabaseServerRequest request, CancellationToken ct)
    {
        var error = await _store.SaveAsync(request.Login, request.Password, request.Enabled, By, ct);
        if (error != null) return BadRequest(new { message = error });
        _logger.LogInformation("Database server settings saved by {By} (login {Login}, automatic creation {Enabled})", By, request.Login, request.Enabled);
        return Ok(new
        {
            message = request.Enabled
                ? "Saved. New tenants in Automatic mode now get their database and their own login created automatically."
                : "Saved. Automatic creation with this login is off.",
        });
    }

    [HttpPost("test")]
    public async Task<IActionResult> Test(DatabaseServerRequest request, CancellationToken ct) =>
        Ok(await _store.TestAsync(request.Login, request.Password, ct));
}
