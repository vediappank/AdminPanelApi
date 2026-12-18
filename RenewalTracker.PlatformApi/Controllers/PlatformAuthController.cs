using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;
using RenewalTracker.Platform.Application.DTOs.Platform;
using RenewalTracker.Platform.Application.Interfaces;
using RenewalTracker.PlatformApi.Filters;
using RenewalTracker.PlatformApi.Services;

namespace RenewalTracker.PlatformApi.Controllers;

/// <summary>
/// Login for the Platform Panel (platform-admin-ui) - entirely separate
/// from RenewalTracker.Api's tenant-user AuthController: different
/// process, different database table (PlatformUsers, in
/// RenewalTrackerPlatform), different signing key, no tenant/role/
/// permission concept at all. See IPlatformAuthService.
/// When the user has two-step sign-in on (PlatformTwoFactorController), a right password gives no token yet:
/// the answer carries RequiresTwoFactor and a ChallengeToken for /platform-auth/2fa/verify.
/// </summary>
[ApiController]
[Route("api/platform-auth")]
public class PlatformAuthController : ControllerBase
{
    private readonly IPlatformAuthService _authService;
    private readonly ICurrentPlatformUserService _currentUser;
    private readonly IConfiguration _config;
    private readonly ILogger<PlatformAuthController> _logger;

    public PlatformAuthController(IPlatformAuthService authService, ICurrentPlatformUserService currentUser,
        IConfiguration config, ILogger<PlatformAuthController> logger)
    {
        _authService = authService;
        _currentUser = currentUser;
        _config = config;
        _logger = logger;
    }

    [HttpPost("login")]
    [AllowAnonymous]
    public async Task<ActionResult<PlatformLoginResponseDto>> Login(PlatformLoginRequestDto request, CancellationToken ct)
    {
        var result = await _authService.LoginAsync(request);
        if (result == null) return Unauthorized(new { message = "Invalid email or password." });

        var store = new PlatformTwoFactorStore(_config);
        PlatformTwoFactorRow? tf;
        try { tf = await store.GetAsync(result.User.PlatformUserId, ct); }
        catch (SqlException ex)
        {
            _logger.LogError(ex, "Two-step sign-in setting could not be read");
            return StatusCode(StatusCodes.Status503ServiceUnavailable, new { message = "Sign-in is not available right now. Please try again." });
        }
        if (tf is not { IsEnabled: true }) return Ok(result);

        // Password right, second step needed: no token until the code is checked.
        var challengeId = PlatformTwoFactorStore.NewId();
        string? codeHash = null;
        if (tf.Method == "Email")
        {
            var code = PlatformTwoFactorStore.NewDigits();
            codeHash = PlatformTwoFactorStore.Hash(code);
            if (!await PlatformTwoFactorMail.SendCodeAsync(_config, _logger, result.User.Email, result.User.FullName, code, ct))
                return StatusCode(StatusCodes.Status503ServiceUnavailable, new { message = "We could not send your sign-in code. Please try again, or use a recovery code." });
        }
        await store.CreateChallengeAsync(challengeId, result.User.PlatformUserId, "login", tf.Method, codeHash, null, ct);
        return Ok(new PlatformLoginResponseDto
        {
            RequiresTwoFactor = true,
            ChallengeToken = challengeId.ToString("N"),
            TwoFactorMethod = tf.Method,
            MaskedEmail = PlatformTwoFactorStore.MaskEmail(result.User.Email),
            User = new CurrentPlatformUserDto { Email = result.User.Email, FullName = result.User.FullName },
        });
    }

    [HttpGet("me")]
    [RequirePlatformAuth]
    public async Task<ActionResult<CurrentPlatformUserDto>> Me()
    {
        var user = await _authService.GetCurrentAsync(_currentUser.PlatformUserId);
        if (user == null) return NotFound();
        return Ok(user);
    }

    [HttpPost("change-password")]
    [RequirePlatformAuth]
    public async Task<IActionResult> ChangePassword(PlatformChangePasswordDto request)
    {
        var ok = await _authService.ChangePasswordAsync(_currentUser.PlatformUserId, request.CurrentPassword, request.NewPassword);
        if (!ok) return BadRequest(new { message = "Current password is incorrect." });
        return NoContent();
    }
}
