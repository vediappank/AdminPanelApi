using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Mvc;
using RenewalTracker.PlatformApi.Filters;
using RenewalTracker.PlatformApi.Services;

namespace RenewalTracker.PlatformApi.Controllers;

/// <summary>
/// Admin Panel ▸ Website Leads ▸ Chat history - every website AI chat, grouped by customer.
///
///   GET api/platform/web-leads/chat-history/customers?search=&amp;filter=all|unanswered|lead&amp;take=100
///   GET api/platform/web-leads/chat-history/customers/{subscriberId}/chats
///   GET api/platform/web-leads/chat-history/guests?take=100
///   GET api/platform/web-leads/chat-history/guests/{sessionId}/chat
///
/// Tool-result rows (role "tool") are returned too; the screen hides them by default.
/// </summary>
[ApiController]
[Route("api/platform/web-leads/chat-history")]
[RequirePlatformModule("WEBSITE_CHAT_HISTORY", "WEBSITE_CHATBOT", "WEBSITE")]
[WebLeadExceptionFilter]
public class PlatformChatHistoryController : ControllerBase
{
    private static readonly Regex SessionIdPattern = new("^[A-Za-z0-9_-]{8,64}$", RegexOptions.Compiled);
    private readonly ChatHistoryStore _store;

    public PlatformChatHistoryController(ChatHistoryStore store) => _store = store;

    [HttpGet("customers")]
    public async Task<IActionResult> Customers([FromQuery] string? search, [FromQuery] string? filter = "all", [FromQuery] int take = 100, CancellationToken ct = default)
    {
        filter = filter is "unanswered" or "lead" ? filter : "all";
        return Ok(await _store.ListCustomersAsync(search, filter, Math.Clamp(take, 1, 200), ct));
    }

    [HttpGet("customers/{subscriberId:int}/chats")]
    public async Task<IActionResult> CustomerChats(int subscriberId, CancellationToken ct)
    {
        var customer = await _store.GetCustomerAsync(subscriberId, ct);
        if (customer == null) return NotFound(new { message = "Customer not found." });

        var sessions = await _store.CustomerSessionsAsync(subscriberId, ct);
        var messages = await _store.CustomerMessagesAsync(subscriberId, ct);
        var questions = await _store.CustomerQuestionsAsync(subscriberId, ct);

        return Ok(new
        {
            customer,
            chats = sessions.Select(s => new
            {
                s.SessionId, s.FirstSeenAt, s.LastSeenAt, s.MessageCount,
                messages = messages.Where(m => m.SessionId == s.SessionId)
                    .Select(m => new { m.WebChatMessageId, m.Role, m.Content, m.ModelUsed, m.CreatedAt }),
            }),
            questions = questions.Select(q => new { q.Question, q.Matched, q.CreatedAt }),
        });
    }

    [HttpGet("guests")]
    public async Task<IActionResult> Guests([FromQuery] int take = 100, CancellationToken ct = default) =>
        Ok(await _store.ListGuestSessionsAsync(Math.Clamp(take, 1, 200), ct));

    [HttpGet("guests/{sessionId}/chat")]
    public async Task<IActionResult> GuestChat(string sessionId, CancellationToken ct)
    {
        if (!SessionIdPattern.IsMatch(sessionId)) return BadRequest(new { message = "Invalid session id." });
        var session = await _store.GuestSessionAsync(sessionId, ct);
        if (session == null) return NotFound(new { message = "Chat not found." });

        var messages = await _store.GuestMessagesAsync(sessionId, ct);
        return Ok(new
        {
            session.SessionId, session.FirstSeenAt, session.LastSeenAt, session.MessageCount,
            messages = messages.Select(m => new { m.WebChatMessageId, m.Role, m.Content, m.ModelUsed, m.CreatedAt }),
        });
    }
}
