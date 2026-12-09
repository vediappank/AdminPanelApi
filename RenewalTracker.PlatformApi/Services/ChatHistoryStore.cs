using Dapper;
using Microsoft.Data.SqlClient;

namespace RenewalTracker.PlatformApi.Services;

/// <summary>
/// Read-only data access for Admin Panel ▸ Website Leads ▸ Chat history.
/// Tables: dbo.WebChatSession and dbo.WebChatMessage (DatabaseScripts\Migrations\008_WebChatMemory.sql),
/// dbo.WebChatQuestion and dbo.WebChatLead (007_WebChatLead.sql), dbo.WebsiteSubscribers (005_WebsiteSubscribers.sql).
/// A session belongs to a customer only after sign-in (SubscriberId set); guest sessions have SubscriberId NULL.
/// </summary>
public sealed class ChatHistoryStore
{
    private readonly string _connection;
    public ChatHistoryStore(IConfiguration config) => _connection = config.GetConnectionString("DefaultConnection") ?? string.Empty;

    private SqlConnection Open() => new(_connection);
    private static CommandDefinition Cmd(string sql, object? args = null, CancellationToken ct = default) => new(sql, args, commandTimeout: 30, cancellationToken: ct);

    public sealed class CustomerRow
    {
        public int SubscriberId { get; set; }
        public string Name { get; set; } = string.Empty;
        public string Email { get; set; } = string.Empty;
        public string? WhatsApp { get; set; }
        public string Status { get; set; } = string.Empty;
        public int ChatCount { get; set; }
        public int MessageCount { get; set; }
        public int UnansweredCount { get; set; }
        public int LeadCount { get; set; }
        public DateTime LastSeenAt { get; set; }
    }

    public sealed class SessionRow
    {
        public string SessionId { get; set; } = string.Empty;
        public DateTime FirstSeenAt { get; set; }
        public DateTime LastSeenAt { get; set; }
        public int MessageCount { get; set; }
    }

    public sealed class MessageRow
    {
        public long WebChatMessageId { get; set; }
        public string SessionId { get; set; } = string.Empty;
        public string Role { get; set; } = string.Empty;
        public string Content { get; set; } = string.Empty;
        public string? ModelUsed { get; set; }
        public DateTime CreatedAt { get; set; }
    }

    public sealed class QuestionRow
    {
        public string Question { get; set; } = string.Empty;
        public bool Matched { get; set; }
        public DateTime CreatedAt { get; set; }
    }

    private const string CustomerSelect = @"SELECT s.SubscriberId, s.Name, s.Email, s.WhatsApp, s.Status,
       (SELECT COUNT(*) FROM dbo.WebChatSession ws WHERE ws.SubscriberId = s.SubscriberId) AS ChatCount,
       (SELECT COALESCE(SUM(ws.MessageCount), 0) FROM dbo.WebChatSession ws WHERE ws.SubscriberId = s.SubscriberId) AS MessageCount,
       (SELECT COUNT(*) FROM dbo.WebChatQuestion q WHERE q.SubscriberId = s.SubscriberId AND q.Matched = 0) AS UnansweredCount,
       (SELECT COUNT(*) FROM dbo.WebChatLead l WHERE l.SubscriberId = s.SubscriberId) AS LeadCount,
       (SELECT MAX(ws.LastSeenAt) FROM dbo.WebChatSession ws WHERE ws.SubscriberId = s.SubscriberId) AS LastSeenAt
  FROM dbo.WebsiteSubscribers s";

    /// <summary>Customers who have at least one chat, newest chat first. filter: all | unanswered | lead.</summary>
    public async Task<List<CustomerRow>> ListCustomersAsync(string? search, string filter, int take, CancellationToken ct)
    {
        var where = new List<string> { "EXISTS (SELECT 1 FROM dbo.WebChatSession ws WHERE ws.SubscriberId = s.SubscriberId)" };
        if (filter == "unanswered") where.Add("EXISTS (SELECT 1 FROM dbo.WebChatQuestion q WHERE q.SubscriberId = s.SubscriberId AND q.Matched = 0)");
        if (filter == "lead") where.Add("EXISTS (SELECT 1 FROM dbo.WebChatLead l WHERE l.SubscriberId = s.SubscriberId)");
        var pattern = string.IsNullOrWhiteSpace(search) ? null : "%" + search.Trim() + "%";
        if (pattern != null) where.Add("(s.Name LIKE @pattern OR s.Email LIKE @pattern OR s.WhatsApp LIKE @pattern)");

        var sql = $"SELECT TOP (@take) x.* FROM ({CustomerSelect} WHERE {string.Join(" AND ", where)}) x ORDER BY x.LastSeenAt DESC";
        await using var cn = Open();
        return (await cn.QueryAsync<CustomerRow>(Cmd(sql, new { take, pattern }, ct))).ToList();
    }

    public async Task<CustomerRow?> GetCustomerAsync(int subscriberId, CancellationToken ct)
    {
        await using var cn = Open();
        return await cn.QuerySingleOrDefaultAsync<CustomerRow>(Cmd($"{CustomerSelect} WHERE s.SubscriberId = @subscriberId", new { subscriberId }, ct));
    }

    public async Task<List<SessionRow>> CustomerSessionsAsync(int subscriberId, CancellationToken ct)
    {
        await using var cn = Open();
        return (await cn.QueryAsync<SessionRow>(Cmd(@"SELECT SessionId, FirstSeenAt, LastSeenAt, MessageCount
FROM dbo.WebChatSession WHERE SubscriberId = @subscriberId ORDER BY LastSeenAt DESC", new { subscriberId }, ct))).ToList();
    }

    public async Task<List<MessageRow>> CustomerMessagesAsync(int subscriberId, CancellationToken ct)
    {
        await using var cn = Open();
        return (await cn.QueryAsync<MessageRow>(Cmd(@"SELECT m.WebChatMessageId, m.SessionId, m.Role, m.Content, m.ModelUsed, m.CreatedAt
FROM dbo.WebChatMessage m JOIN dbo.WebChatSession ws ON ws.SessionId = m.SessionId
WHERE ws.SubscriberId = @subscriberId ORDER BY m.WebChatMessageId", new { subscriberId }, ct))).ToList();
    }

    public async Task<List<QuestionRow>> CustomerQuestionsAsync(int subscriberId, CancellationToken ct)
    {
        await using var cn = Open();
        return (await cn.QueryAsync<QuestionRow>(Cmd(@"SELECT Question, Matched, CreatedAt
FROM dbo.WebChatQuestion WHERE SubscriberId = @subscriberId ORDER BY CreatedAt", new { subscriberId }, ct))).ToList();
    }

    /// <summary>Guest chats (not signed in), newest first. They have no name, so they are listed by session.</summary>
    public async Task<List<SessionRow>> ListGuestSessionsAsync(int take, CancellationToken ct)
    {
        await using var cn = Open();
        return (await cn.QueryAsync<SessionRow>(Cmd(@"SELECT TOP (@take) SessionId, FirstSeenAt, LastSeenAt, MessageCount
FROM dbo.WebChatSession WHERE SubscriberId IS NULL ORDER BY LastSeenAt DESC", new { take }, ct))).ToList();
    }

    public async Task<SessionRow?> GuestSessionAsync(string sessionId, CancellationToken ct)
    {
        await using var cn = Open();
        return await cn.QuerySingleOrDefaultAsync<SessionRow>(Cmd(@"SELECT SessionId, FirstSeenAt, LastSeenAt, MessageCount
FROM dbo.WebChatSession WHERE SessionId = @sessionId AND SubscriberId IS NULL", new { sessionId }, ct));
    }

    public async Task<List<MessageRow>> GuestMessagesAsync(string sessionId, CancellationToken ct)
    {
        await using var cn = Open();
        return (await cn.QueryAsync<MessageRow>(Cmd(@"SELECT WebChatMessageId, SessionId, Role, Content, ModelUsed, CreatedAt
FROM dbo.WebChatMessage WHERE SessionId = @sessionId ORDER BY WebChatMessageId", new { sessionId }, ct))).ToList();
    }
}
