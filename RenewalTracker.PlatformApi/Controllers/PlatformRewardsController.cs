using System.Text;
using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Mvc;
using RenewalTracker.Platform.Application.Interfaces;
using RenewalTracker.PlatformApi.Filters;

namespace RenewalTracker.PlatformApi.Controllers;

/// <summary>
/// Admin Panel > Website Leads > Rewards. A thin, allow-listed pass-through to the BlissPoint Rewards API
/// (<c>/admin/rewards/...</c>): the Rewards admin key lives only in this API's configuration (Rewards:AdminKey),
/// never in the browser, and each call carries the signed-in staff member's e-mail so the Rewards audit log shows who did it.
/// Access: WEBSITE_REWARDS module (DatabaseScripts/WebsiteRewards_SuperAdminPanel.sql).
/// </summary>
[ApiController]
[Route("api/platform/rewards")]
[RequirePlatformModule("WEBSITE_REWARDS")]
public class PlatformRewardsController : ControllerBase
{
    // Only these Rewards admin calls can be made through the Admin Panel.
    private static readonly (string Method, Regex Path)[] Allowed =
    {
        ("GET",  new Regex(@"^(summary|settings|rules|members|rewards|redemptions|flags|audit)$", RegexOptions.Compiled)),
        ("GET",  new Regex(@"^members/\d+/history$", RegexOptions.Compiled)),
        ("PUT",  new Regex(@"^settings$", RegexOptions.Compiled)),
        ("PUT",  new Regex(@"^rules/[a-z]{2,20}$", RegexOptions.Compiled)),
        ("POST", new Regex(@"^members/\d+/(adjust|status)$", RegexOptions.Compiled)),
        ("POST", new Regex(@"^rewards$", RegexOptions.Compiled)),
        ("PUT",  new Regex(@"^rewards/\d+$", RegexOptions.Compiled)),
        ("POST", new Regex(@"^redemptions/\d+/(approve|reject)$", RegexOptions.Compiled)),
        ("POST", new Regex(@"^flags/\d+/dismiss$", RegexOptions.Compiled)),
    };

    private readonly IHttpClientFactory _http;
    private readonly IConfiguration _config;
    private readonly ICurrentPlatformUserService _currentUser;
    private readonly ILogger<PlatformRewardsController> _logger;

    public PlatformRewardsController(IHttpClientFactory http, IConfiguration config,
        ICurrentPlatformUserService currentUser, ILogger<PlatformRewardsController> logger)
    {
        _http = http;
        _config = config;
        _currentUser = currentUser;
        _logger = logger;
    }

    [HttpGet("{**path}")]
    public Task<IActionResult> Get(string path, CancellationToken ct) => Forward("GET", path, ct);

    [HttpPost("{**path}")]
    public Task<IActionResult> Post(string path, CancellationToken ct) => Forward("POST", path, ct);

    [HttpPut("{**path}")]
    public Task<IActionResult> Put(string path, CancellationToken ct) => Forward("PUT", path, ct);

    private async Task<IActionResult> Forward(string method, string? path, CancellationToken ct)
    {
        path = (path ?? string.Empty).Trim('/').ToLowerInvariant();
        if (!Allowed.Any(a => a.Method == method && a.Path.IsMatch(path)))
            return NotFound(new { message = "Unknown Rewards action." });

        var baseUrl = (_config["Rewards:BaseUrl"] ?? string.Empty).Trim().TrimEnd('/');
        var key = _config["Rewards:AdminKey"];
        if (baseUrl.Length == 0 || string.IsNullOrWhiteSpace(key))
            return StatusCode(503, new { message = "Rewards is not connected yet. Set Rewards:BaseUrl and Rewards:AdminKey in the Admin API settings." });

        var who = string.IsNullOrWhiteSpace(_currentUser.Email) ? $"user#{_currentUser.PlatformUserId}" : _currentUser.Email;
        using var req = new HttpRequestMessage(new HttpMethod(method), $"{baseUrl}/admin/rewards/{path}{Request.QueryString}");
        req.Headers.Add("X-Rewards-Admin-Key", key);
        req.Headers.Add("X-Admin-Actor", who.Length > 100 ? who[..100] : who);

        if (method != "GET")
        {
            using var reader = new StreamReader(Request.Body, Encoding.UTF8);
            var body = await reader.ReadToEndAsync(ct);
            if (body.Length > 16_000) return BadRequest(new { message = "Request is too large." });
            req.Content = new StringContent(string.IsNullOrWhiteSpace(body) ? "{}" : body, Encoding.UTF8, "application/json");
        }

        try
        {
            var res = await _http.CreateClient("RewardsAdmin").SendAsync(req, ct);
            var text = await res.Content.ReadAsStringAsync(ct);
            if (method != "GET") _logger.LogInformation("Rewards {Method} {Path} by {User} -> {Status}", method, path, who, (int)res.StatusCode);
            return new ContentResult { StatusCode = (int)res.StatusCode, Content = text, ContentType = "application/json; charset=utf-8" };
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException)
        {
            _logger.LogWarning(ex, "Rewards API did not answer ({Path})", path);
            return StatusCode(502, new { message = "The Rewards service did not answer. Try again in a moment." });
        }
    }
}
