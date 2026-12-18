using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;
using RenewalTracker.Platform.Application.DTOs.Platform;
using RenewalTracker.Platform.Application.Interfaces;
using RenewalTracker.PlatformApi.Filters;
using RenewalTracker.PlatformApi.Services;

namespace RenewalTracker.PlatformApi.Controllers;

/// <summary>
/// Two-step sign-in for Admin Panel users. Optional per user: turned on from "Password &amp; security"
/// (authenticator app or e-mail code, 8 recovery codes shown once), turned off with the password.
/// At sign-in PlatformAuthController hands out a check (ChallengeToken) instead of a token; /verify swaps it for the token.
/// A check works for 10 minutes and 5 tries; an app code works once.
/// </summary>
[ApiController]
[Route("api/platform-auth/2fa")]
public class PlatformTwoFactorController : ControllerBase
{
    private readonly IPlatformAuthService _authService;
    private readonly IPlatformJwtTokenService _tokens;
    private readonly ICurrentPlatformUserService _currentUser;
    private readonly IConfiguration _config;
    private readonly ILogger<PlatformTwoFactorController> _logger;
    private readonly PlatformTwoFactorStore _store;

    public PlatformTwoFactorController(IPlatformAuthService authService, IPlatformJwtTokenService tokens, ICurrentPlatformUserService currentUser,
        IConfiguration config, ILogger<PlatformTwoFactorController> logger)
    {
        _authService = authService;
        _tokens = tokens;
        _currentUser = currentUser;
        _config = config;
        _logger = logger;
        _store = new PlatformTwoFactorStore(config);
    }

    public sealed class VerifyRequest
    {
        public string ChallengeToken { get; set; } = string.Empty;
        public string Code { get; set; } = string.Empty;
        public bool UseRecoveryCode { get; set; }
    }

    public sealed class ResendRequest { public string ChallengeToken { get; set; } = string.Empty; }

    public sealed class SetupStartRequest { public string Method { get; set; } = "App"; }

    public sealed class SetupStartResult
    {
        public string ChallengeToken { get; set; } = string.Empty;
        public string Method { get; set; } = string.Empty;
        public string? Secret { get; set; }
        public string? OtpAuthUri { get; set; }
        public string? MaskedEmail { get; set; }
    }

    public sealed class SetupConfirmRequest
    {
        public string ChallengeToken { get; set; } = string.Empty;
        public string Code { get; set; } = string.Empty;
    }

    public sealed class DisableRequest { public string Password { get; set; } = string.Empty; }

    public sealed class StatusResult
    {
        public bool Enabled { get; set; }
        public string? Method { get; set; }
        public int RecoveryCodesLeft { get; set; }
    }

    private static readonly object SessionExpired = new { message = "This sign-in check has expired. Please sign in again." };

    /// <summary>Second step of signing in: the app / e-mail code, or a recovery code. Answers with the normal sign-in result.</summary>
    [HttpPost("verify")]
    [AllowAnonymous]
    public async Task<ActionResult<PlatformLoginResponseDto>> Verify(VerifyRequest dto, CancellationToken ct)
    {
        if (!Guid.TryParseExact(dto.ChallengeToken ?? string.Empty, "N", out var id)) return Unauthorized(SessionExpired);
        try
        {
            var ch = await _store.GetChallengeAsync(id, ct);
            if (ch is null || ch.Purpose != "login" || ch.ConsumedUtc is not null || ch.ExpiresUtc <= DateTime.UtcNow) return Unauthorized(SessionExpired);
            if (await _store.AddAttemptAsync(id, ct) > PlatformTwoFactorStore.MaxAttempts)
            {
                await _store.ConsumeChallengeAsync(id, ct);
                return Unauthorized(new { message = "Too many wrong codes. Please sign in again." });
            }

            var ok = false;
            if (dto.UseRecoveryCode)
            {
                ok = await _store.UseRecoveryCodeAsync(ch.UserId, PlatformTwoFactorStore.Hash(PlatformTwoFactorStore.NormalizeRecovery(dto.Code)), ct);
            }
            else if (ch.Method == "Email")
            {
                ok = ch.CodeHash is not null && PlatformTwoFactorStore.SameHash(ch.CodeHash, PlatformTwoFactorStore.Hash(PlatformTwoFactorStore.DigitsOnly(dto.Code)));
            }
            else
            {
                var tf = await _store.GetAsync(ch.UserId, ct);
                var secret = tf is { IsEnabled: true } ? _store.Unprotect(tf.SecretProtected) : null;
                if (secret is not null && PlatformTotp.Verify(secret, dto.Code, tf!.LastUsedStep, out var step))
                {
                    await _store.SetLastStepAsync(ch.UserId, step, ct);
                    ok = true;
                }
            }
            if (!ok) return Unauthorized(new { message = dto.UseRecoveryCode ? "That recovery code is not valid." : "That code is not correct." });

            if (!await _store.ConsumeChallengeAsync(id, ct)) return Unauthorized(SessionExpired);
            if (!await _store.IsActiveUserAsync(ch.UserId, ct)) return Unauthorized(new { message = "This account is not active." });
            var user = await _authService.GetCurrentAsync(ch.UserId);
            if (user is null) return Unauthorized(new { message = "This account is not active." });
            var (token, expires) = _tokens.GenerateToken(user);
            return Ok(new PlatformLoginResponseDto { Token = token, ExpiresAtUtc = expires, User = user });
        }
        catch (SqlException ex)
        {
            _logger.LogError(ex, "Two-step verification failed");
            return StatusCode(StatusCodes.Status503ServiceUnavailable, new { message = "Sign-in is not available right now." });
        }
    }

    /// <summary>A new e-mail code for the open sign-in check.</summary>
    [HttpPost("resend")]
    [AllowAnonymous]
    public async Task<IActionResult> Resend(ResendRequest dto, CancellationToken ct)
    {
        if (!Guid.TryParseExact(dto.ChallengeToken ?? string.Empty, "N", out var id)) return Unauthorized(SessionExpired);
        var ch = await _store.GetChallengeAsync(id, ct);
        if (ch is null || ch.Purpose != "login" || ch.Method != "Email" || ch.ConsumedUtc is not null || ch.ExpiresUtc <= DateTime.UtcNow)
            return Unauthorized(SessionExpired);
        var user = await _authService.GetCurrentAsync(ch.UserId);
        if (user is null) return Unauthorized(SessionExpired);
        var code = PlatformTwoFactorStore.NewDigits();
        if (!await PlatformTwoFactorMail.SendCodeAsync(_config, _logger, user.Email, user.FullName, code, ct))
            return StatusCode(StatusCodes.Status503ServiceUnavailable, new { message = "We could not send the code. Please try again." });
        await _store.SetChallengeCodeAsync(id, PlatformTwoFactorStore.Hash(code), ct);
        return NoContent();
    }

    [HttpGet("status")]
    [RequirePlatformAuth]
    public async Task<ActionResult<StatusResult>> Status(CancellationToken ct)
    {
        var tf = await _store.GetAsync(_currentUser.PlatformUserId, ct);
        var on = tf?.IsEnabled == true;
        return Ok(new StatusResult
        {
            Enabled = on, Method = on ? tf!.Method : null,
            RecoveryCodesLeft = on ? await _store.RecoveryCodesLeftAsync(_currentUser.PlatformUserId, ct) : 0,
        });
    }

    /// <summary>Starts turning it on (or changing the method): App returns the key for the QR code, Email sends a code.</summary>
    [HttpPost("setup/start")]
    [RequirePlatformAuth]
    public async Task<ActionResult<SetupStartResult>> SetupStart(SetupStartRequest dto, CancellationToken ct)
    {
        var method = string.Equals(dto?.Method, "Email", StringComparison.OrdinalIgnoreCase) ? "Email" : "App";
        var user = await _authService.GetCurrentAsync(_currentUser.PlatformUserId);
        if (user is null) return Unauthorized();
        try
        {
            await _store.EnsureSchemaAsync(ct);
            var id = PlatformTwoFactorStore.NewId();
            if (method == "Email")
            {
                var code = PlatformTwoFactorStore.NewDigits();
                if (!await PlatformTwoFactorMail.SendCodeAsync(_config, _logger, user.Email, user.FullName, code, ct))
                    return StatusCode(StatusCodes.Status503ServiceUnavailable, new { message = "We could not send the code. Check Settings > Email & WhatsApp, or use the authenticator app." });
                await _store.CreateChallengeAsync(id, user.PlatformUserId, "setup", "Email", PlatformTwoFactorStore.Hash(code), null, ct);
                return Ok(new SetupStartResult { ChallengeToken = id.ToString("N"), Method = "Email", MaskedEmail = PlatformTwoFactorStore.MaskEmail(user.Email) });
            }
            var secret = PlatformTotp.NewSecret();
            await _store.CreateChallengeAsync(id, user.PlatformUserId, "setup", "App", null, _store.Protect(secret), ct);
            var issuer = (_config["Jwt:TwoFactorIssuer"] ?? string.Empty).Trim();
            return Ok(new SetupStartResult
            {
                ChallengeToken = id.ToString("N"), Method = "App", Secret = secret,
                OtpAuthUri = PlatformTotp.Uri(issuer.Length > 0 ? issuer : "Bliss Point Admin", user.Email, secret),
            });
        }
        catch (SqlException ex)
        {
            _logger.LogError(ex, "Two-step setup could not start");
            return StatusCode(StatusCodes.Status503ServiceUnavailable, new { message = "Two-step sign-in is not available right now." });
        }
    }

    /// <summary>Finishes turning it on with the first code; answers with the 8 recovery codes (shown once).</summary>
    [HttpPost("setup/confirm")]
    [RequirePlatformAuth]
    public async Task<ActionResult<List<string>>> SetupConfirm(SetupConfirmRequest dto, CancellationToken ct)
    {
        var userId = _currentUser.PlatformUserId;
        if (!Guid.TryParseExact(dto.ChallengeToken ?? string.Empty, "N", out var id))
            return BadRequest(new { message = "This setup has expired. Start again." });
        var ch = await _store.GetChallengeAsync(id, ct);
        if (ch is null || ch.UserId != userId || ch.Purpose != "setup" || ch.ConsumedUtc is not null || ch.ExpiresUtc <= DateTime.UtcNow)
            return BadRequest(new { message = "This setup has expired. Start again." });
        if (await _store.AddAttemptAsync(id, ct) > PlatformTwoFactorStore.MaxAttempts)
        {
            await _store.ConsumeChallengeAsync(id, ct);
            return BadRequest(new { message = "Too many wrong codes. Start again." });
        }

        string? secretProtected = null;
        long? step = null;
        if (ch.Method == "Email")
        {
            if (ch.CodeHash is null || !PlatformTwoFactorStore.SameHash(ch.CodeHash, PlatformTwoFactorStore.Hash(PlatformTwoFactorStore.DigitsOnly(dto.Code))))
                return BadRequest(new { message = "That code is not correct." });
        }
        else
        {
            var secret = _store.Unprotect(ch.PendingSecret);
            if (secret is null || !PlatformTotp.Verify(secret, dto.Code, null, out var matched))
                return BadRequest(new { message = "That code is not correct. Check the time on your phone and try the next code." });
            secretProtected = ch.PendingSecret;
            step = matched;
        }
        if (!await _store.ConsumeChallengeAsync(id, ct)) return BadRequest(new { message = "This setup has expired. Start again." });

        var codes = PlatformTwoFactorStore.NewRecoveryCodes(8);
        await _store.EnableAsync(userId, ch.Method, secretProtected, step,
            codes.Select(c => PlatformTwoFactorStore.Hash(PlatformTwoFactorStore.NormalizeRecovery(c))).ToList(), ct);
        return Ok(codes);
    }

    /// <summary>Turns it off. Needs the account password.</summary>
    [HttpPost("disable")]
    [RequirePlatformAuth]
    public async Task<IActionResult> Disable(DisableRequest dto, CancellationToken ct)
    {
        var user = await _authService.GetCurrentAsync(_currentUser.PlatformUserId);
        if (user is null) return Unauthorized();
        var check = await _authService.LoginAsync(new PlatformLoginRequestDto { Email = user.Email, Password = dto.Password ?? string.Empty });
        if (check is null) return BadRequest(new { message = "The password is not correct." });
        await _store.EnsureSchemaAsync(ct);
        await _store.DisableAsync(user.PlatformUserId, ct);
        return NoContent();
    }
}
