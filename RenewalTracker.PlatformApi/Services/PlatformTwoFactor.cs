using System.Data;
using System.Net;
using System.Net.Mail;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Data.SqlClient;

namespace RenewalTracker.PlatformApi.Services;

/// <summary>
/// Two-step sign-in for Admin Panel users (PlatformUsers): a 6-digit code from an authenticator app or by e-mail,
/// plus 8 one-time recovery codes. Same design as the Business Panel (BusinessPanelApi/Auth: Totp, AuthStore).
/// Tables live in SuperAdminPanel and are created on first use (also: DatabaseScripts/PlatformTwoFactor_SuperAdminPanel.sql).
/// Only hashes of codes are stored; the authenticator key is stored encrypted (AES-GCM, key derived from Jwt:Key).
/// </summary>
public static class PlatformTotp
{
    private const string Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

    public static string NewSecret() => Base32Encode(RandomNumberGenerator.GetBytes(20));

    public static long StepOf(DateTime utc) => new DateTimeOffset(DateTime.SpecifyKind(utc, DateTimeKind.Utc)).ToUnixTimeSeconds() / 30;

    public static string Uri(string issuer, string account, string secret)
    {
        static string E(string s) => System.Uri.EscapeDataString(s ?? string.Empty);
        return $"otpauth://totp/{E(issuer)}:{E(account)}?secret={secret}&issuer={E(issuer)}&algorithm=SHA1&digits=6&period=30";
    }

    /// <summary>True for the code of the current 30-second step or one either side, newer than <paramref name="lastUsedStep"/>.</summary>
    public static bool Verify(string secret, string? code, long? lastUsedStep, out long matchedStep)
    {
        matchedStep = 0;
        var clean = new string((code ?? string.Empty).Where(char.IsDigit).ToArray());
        if (clean.Length != 6) return false;
        byte[] key;
        try { key = Base32Decode(secret); } catch (FormatException) { return false; }
        var now = StepOf(DateTime.UtcNow);
        for (var step = now - 1; step <= now + 1; step++)
        {
            if (lastUsedStep.HasValue && step <= lastUsedStep.Value) continue;
            if (CryptographicOperations.FixedTimeEquals(Encoding.ASCII.GetBytes(Compute(key, step)), Encoding.ASCII.GetBytes(clean)))
            {
                matchedStep = step;
                return true;
            }
        }
        return false;
    }

    public static string Compute(byte[] key, long step)
    {
        var msg = BitConverter.GetBytes(step);
        if (BitConverter.IsLittleEndian) Array.Reverse(msg);
        byte[] hash;
        using (var hmac = new HMACSHA1(key)) hash = hmac.ComputeHash(msg);
        var offset = hash[^1] & 0x0F;
        var binary = ((hash[offset] & 0x7F) << 24) | (hash[offset + 1] << 16) | (hash[offset + 2] << 8) | hash[offset + 3];
        return (binary % 1_000_000).ToString("D6");
    }

    public static string Base32Encode(byte[] data)
    {
        var sb = new StringBuilder((data.Length * 8 + 4) / 5);
        int buffer = 0, bits = 0;
        foreach (var b in data)
        {
            buffer = (buffer << 8) | b;
            bits += 8;
            while (bits >= 5) { sb.Append(Alphabet[(buffer >> (bits - 5)) & 31]); bits -= 5; }
            buffer &= (1 << bits) - 1;
        }
        if (bits > 0) sb.Append(Alphabet[(buffer << (5 - bits)) & 31]);
        return sb.ToString();
    }

    public static byte[] Base32Decode(string text)
    {
        var clean = (text ?? string.Empty).Trim().Replace(" ", string.Empty).Replace("-", string.Empty).TrimEnd('=').ToUpperInvariant();
        var bytes = new List<byte>(clean.Length * 5 / 8);
        int buffer = 0, bits = 0;
        foreach (var c in clean)
        {
            var v = Alphabet.IndexOf(c);
            if (v < 0) throw new FormatException("Not a base32 value.");
            buffer = (buffer << 5) | v;
            bits += 5;
            if (bits >= 8) { bytes.Add((byte)((buffer >> (bits - 8)) & 0xFF)); bits -= 8; }
            buffer &= (1 << bits) - 1;
        }
        return bytes.ToArray();
    }
}

public sealed record PlatformTwoFactorRow(int UserId, string Method, string? SecretProtected, bool IsEnabled, long? LastUsedStep);
public sealed record PlatformChallengeRow(Guid ChallengeId, int UserId, string Purpose, string Method, string? CodeHash, string? PendingSecret, int Attempts, DateTime ExpiresUtc, DateTime? ConsumedUtc);

public sealed class PlatformTwoFactorStore
{
    public const int ChallengeMinutes = 10;
    public const int MaxAttempts = 5;
    private static readonly SemaphoreSlim SchemaLock = new(1, 1);
    private static bool _schemaReady;

    private readonly string _cs;
    private readonly byte[] _key;

    public PlatformTwoFactorStore(IConfiguration config)
    {
        _cs = config.GetConnectionString("DefaultConnection") ?? string.Empty;
        // The authenticator key is encrypted with a key derived from Jwt:Key (always set on a running Admin API).
        // Changing Jwt:Key means app users must set up two-step sign-in again (e-mail users are not affected).
        _key = SHA256.HashData(Encoding.UTF8.GetBytes("platform-2fa:" + (config["Jwt:Key"] ?? string.Empty)));
    }

    public static string Hash(string value) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(value))).ToLowerInvariant();

    public static bool SameHash(string a, string b) =>
        CryptographicOperations.FixedTimeEquals(Encoding.ASCII.GetBytes(a.Trim()), Encoding.ASCII.GetBytes(b.Trim()));

    public static string NewDigits() => RandomNumberGenerator.GetInt32(0, 1_000_000).ToString("D6");

    public static Guid NewId() => new(RandomNumberGenerator.GetBytes(16));

    public static string DigitsOnly(string? code) => new((code ?? string.Empty).Where(char.IsDigit).ToArray());

    public static string NormalizeRecovery(string? code) => new string((code ?? string.Empty).Where(char.IsLetterOrDigit).ToArray()).ToUpperInvariant();

    /// <summary>"K7QX2-M9P4D": 10 characters without look-alikes.</summary>
    public static List<string> NewRecoveryCodes(int count)
    {
        const string alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
        var list = new List<string>(count);
        for (var i = 0; i < count; i++)
        {
            var chars = new char[10];
            for (var j = 0; j < chars.Length; j++) chars[j] = alphabet[RandomNumberGenerator.GetInt32(alphabet.Length)];
            list.Add(new string(chars, 0, 5) + "-" + new string(chars, 5, 5));
        }
        return list;
    }

    public static string MaskEmail(string email)
    {
        var at = email.IndexOf('@');
        if (at <= 1) return email;
        return email[0] + new string('*', Math.Min(6, at - 1)) + email[at..];
    }

    public string Protect(string secret)
    {
        var nonce = RandomNumberGenerator.GetBytes(12);
        var plain = Encoding.UTF8.GetBytes(secret);
        var cipher = new byte[plain.Length];
        var tag = new byte[16];
        using (var aes = new AesGcm(_key, 16)) aes.Encrypt(nonce, plain, cipher, tag);
        return "v1:" + Convert.ToBase64String(nonce.Concat(tag).Concat(cipher).ToArray());
    }

    public string? Unprotect(string? stored)
    {
        if (string.IsNullOrEmpty(stored) || !stored.StartsWith("v1:")) return null;
        try
        {
            var all = Convert.FromBase64String(stored[3..]);
            var nonce = all[..12];
            var tag = all[12..28];
            var cipher = all[28..];
            var plain = new byte[cipher.Length];
            using (var aes = new AesGcm(_key, 16)) aes.Decrypt(nonce, cipher, tag, plain);
            return Encoding.UTF8.GetString(plain);
        }
        catch (Exception ex) when (ex is FormatException or CryptographicException or ArgumentException) { return null; }
    }

    private async Task<SqlConnection> OpenAsync(CancellationToken ct)
    {
        var cn = new SqlConnection(_cs);
        await cn.OpenAsync(ct);
        return cn;
    }

    private const string Ddl = @"
IF OBJECT_ID(N'dbo.PlatformUserTwoFactor', N'U') IS NULL
    CREATE TABLE dbo.PlatformUserTwoFactor (
      PlatformUserId INT NOT NULL CONSTRAINT PK_PlatformUserTwoFactor PRIMARY KEY,
      Method NVARCHAR(10) NOT NULL, SecretProtected NVARCHAR(600) NULL,
      IsEnabled BIT NOT NULL CONSTRAINT DF_PlatformUserTwoFactor_Enabled DEFAULT 0,
      EnabledUtc DATETIME2(0) NULL, LastUsedStep BIGINT NULL,
      CreatedUtc DATETIME2(0) NOT NULL CONSTRAINT DF_PlatformUserTwoFactor_Created DEFAULT SYSUTCDATETIME(),
      CONSTRAINT CK_PlatformUserTwoFactor_Method CHECK (Method IN (N'App', N'Email')));
IF OBJECT_ID(N'dbo.PlatformUserRecoveryCodes', N'U') IS NULL BEGIN
    CREATE TABLE dbo.PlatformUserRecoveryCodes (
      RecoveryCodeId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_PlatformUserRecoveryCodes PRIMARY KEY,
      PlatformUserId INT NOT NULL, CodeHash CHAR(64) NOT NULL, UsedUtc DATETIME2(0) NULL,
      CreatedUtc DATETIME2(0) NOT NULL CONSTRAINT DF_PlatformUserRecoveryCodes_Created DEFAULT SYSUTCDATETIME());
    CREATE INDEX IX_PlatformUserRecoveryCodes_User ON dbo.PlatformUserRecoveryCodes (PlatformUserId, CodeHash);
END;
IF OBJECT_ID(N'dbo.PlatformUserTwoFactorChallenges', N'U') IS NULL BEGIN
    CREATE TABLE dbo.PlatformUserTwoFactorChallenges (
      ChallengeId UNIQUEIDENTIFIER NOT NULL CONSTRAINT PK_PlatformUserTwoFactorChallenges PRIMARY KEY,
      PlatformUserId INT NOT NULL, Purpose NVARCHAR(10) NOT NULL, Method NVARCHAR(10) NOT NULL,
      CodeHash CHAR(64) NULL, PendingSecret NVARCHAR(600) NULL,
      Attempts INT NOT NULL CONSTRAINT DF_PlatformUserTwoFactorChallenges_Attempts DEFAULT 0,
      CreatedUtc DATETIME2(0) NOT NULL CONSTRAINT DF_PlatformUserTwoFactorChallenges_Created DEFAULT SYSUTCDATETIME(),
      ExpiresUtc DATETIME2(0) NOT NULL, ConsumedUtc DATETIME2(0) NULL);
    CREATE INDEX IX_PlatformUserTwoFactorChallenges_User ON dbo.PlatformUserTwoFactorChallenges (PlatformUserId, ConsumedUtc);
END;";

    /// <summary>Creates the three tables once per process (the Admin API login owns SuperAdminPanel).</summary>
    public async Task EnsureSchemaAsync(CancellationToken ct)
    {
        if (_schemaReady) return;
        await SchemaLock.WaitAsync(ct);
        try
        {
            if (_schemaReady) return;
            await using var cn = await OpenAsync(ct);
            await using var cmd = new SqlCommand(Ddl, cn);
            await cmd.ExecuteNonQueryAsync(ct);
            _schemaReady = true;
        }
        finally { SchemaLock.Release(); }
    }

    /// <summary>The user's setting, or null (none, or the tables do not exist yet - nobody has turned it on).</summary>
    public async Task<PlatformTwoFactorRow?> GetAsync(int userId, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = new SqlCommand(@"IF OBJECT_ID(N'dbo.PlatformUserTwoFactor', N'U') IS NOT NULL
            SELECT PlatformUserId, Method, SecretProtected, IsEnabled, LastUsedStep FROM dbo.PlatformUserTwoFactor WHERE PlatformUserId = @U;", cn);
        cmd.Parameters.Add("@U", SqlDbType.Int).Value = userId;
        await using var r = await cmd.ExecuteReaderAsync(ct);
        if (!await r.ReadAsync(ct)) return null;
        return new PlatformTwoFactorRow(r.GetInt32(0), r.GetString(1), r.IsDBNull(2) ? null : r.GetString(2), r.GetBoolean(3), r.IsDBNull(4) ? null : r.GetInt64(4));
    }

    /// <summary>Turns it on (or changes the method) and replaces the recovery codes - one transaction.</summary>
    public async Task EnableAsync(int userId, string method, string? secretProtected, long? lastUsedStep, IReadOnlyList<string> recoveryHashes, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var tx = (SqlTransaction)await cn.BeginTransactionAsync(ct);
        await using (var cmd = new SqlCommand(@"MERGE dbo.PlatformUserTwoFactor AS t USING (SELECT @U AS PlatformUserId) AS s ON t.PlatformUserId = s.PlatformUserId
            WHEN MATCHED THEN UPDATE SET Method = @M, SecretProtected = @S, IsEnabled = 1, EnabledUtc = SYSUTCDATETIME(), LastUsedStep = @L
            WHEN NOT MATCHED THEN INSERT (PlatformUserId, Method, SecretProtected, IsEnabled, EnabledUtc, LastUsedStep) VALUES (@U, @M, @S, 1, SYSUTCDATETIME(), @L);
            DELETE dbo.PlatformUserRecoveryCodes WHERE PlatformUserId = @U;", cn, tx))
        {
            cmd.Parameters.Add("@U", SqlDbType.Int).Value = userId;
            cmd.Parameters.Add("@M", SqlDbType.NVarChar, 10).Value = method;
            cmd.Parameters.Add("@S", SqlDbType.NVarChar, 600).Value = (object?)secretProtected ?? DBNull.Value;
            cmd.Parameters.Add("@L", SqlDbType.BigInt).Value = (object?)lastUsedStep ?? DBNull.Value;
            await cmd.ExecuteNonQueryAsync(ct);
        }
        foreach (var h in recoveryHashes)
        {
            await using var ins = new SqlCommand("INSERT dbo.PlatformUserRecoveryCodes (PlatformUserId, CodeHash) VALUES (@U, @H)", cn, tx);
            ins.Parameters.Add("@U", SqlDbType.Int).Value = userId;
            ins.Parameters.Add("@H", SqlDbType.Char, 64).Value = h;
            await ins.ExecuteNonQueryAsync(ct);
        }
        await tx.CommitAsync(ct);
    }

    /// <summary>Turns it off: removes the setting, recovery codes and open checks.</summary>
    public async Task DisableAsync(int userId, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = new SqlCommand(@"DELETE dbo.PlatformUserTwoFactor WHERE PlatformUserId = @U;
            DELETE dbo.PlatformUserRecoveryCodes WHERE PlatformUserId = @U;
            DELETE dbo.PlatformUserTwoFactorChallenges WHERE PlatformUserId = @U;", cn);
        cmd.Parameters.Add("@U", SqlDbType.Int).Value = userId;
        await cmd.ExecuteNonQueryAsync(ct);
    }

    public async Task SetLastStepAsync(int userId, long step, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = new SqlCommand("UPDATE dbo.PlatformUserTwoFactor SET LastUsedStep = @L WHERE PlatformUserId = @U AND (LastUsedStep IS NULL OR LastUsedStep < @L)", cn);
        cmd.Parameters.Add("@U", SqlDbType.Int).Value = userId;
        cmd.Parameters.Add("@L", SqlDbType.BigInt).Value = step;
        await cmd.ExecuteNonQueryAsync(ct);
    }

    public async Task<bool> IsActiveUserAsync(int userId, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = new SqlCommand("SELECT COUNT(*) FROM dbo.PlatformUsers WHERE PlatformUserId = @U AND Status = N'Active'", cn);
        cmd.Parameters.Add("@U", SqlDbType.Int).Value = userId;
        return Convert.ToInt32(await cmd.ExecuteScalarAsync(ct)) > 0;
    }

    public async Task<bool> UseRecoveryCodeAsync(int userId, string codeHash, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = new SqlCommand("UPDATE dbo.PlatformUserRecoveryCodes SET UsedUtc = SYSUTCDATETIME() WHERE PlatformUserId = @U AND CodeHash = @H AND UsedUtc IS NULL", cn);
        cmd.Parameters.Add("@U", SqlDbType.Int).Value = userId;
        cmd.Parameters.Add("@H", SqlDbType.Char, 64).Value = codeHash;
        return await cmd.ExecuteNonQueryAsync(ct) > 0;
    }

    public async Task<int> RecoveryCodesLeftAsync(int userId, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = new SqlCommand("SELECT COUNT(*) FROM dbo.PlatformUserRecoveryCodes WHERE PlatformUserId = @U AND UsedUtc IS NULL", cn);
        cmd.Parameters.Add("@U", SqlDbType.Int).Value = userId;
        return Convert.ToInt32(await cmd.ExecuteScalarAsync(ct));
    }

    public async Task CreateChallengeAsync(Guid id, int userId, string purpose, string method, string? codeHash, string? pendingSecret, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = new SqlCommand(@"INSERT dbo.PlatformUserTwoFactorChallenges (ChallengeId, PlatformUserId, Purpose, Method, CodeHash, PendingSecret, ExpiresUtc)
            VALUES (@Id, @U, @P, @M, @C, @S, DATEADD(MINUTE, @Min, SYSUTCDATETIME()));
            DELETE dbo.PlatformUserTwoFactorChallenges WHERE ExpiresUtc < DATEADD(DAY, -1, SYSUTCDATETIME());", cn);
        cmd.Parameters.Add("@Id", SqlDbType.UniqueIdentifier).Value = id;
        cmd.Parameters.Add("@U", SqlDbType.Int).Value = userId;
        cmd.Parameters.Add("@P", SqlDbType.NVarChar, 10).Value = purpose;
        cmd.Parameters.Add("@M", SqlDbType.NVarChar, 10).Value = method;
        cmd.Parameters.Add("@C", SqlDbType.Char, 64).Value = (object?)codeHash ?? DBNull.Value;
        cmd.Parameters.Add("@S", SqlDbType.NVarChar, 600).Value = (object?)pendingSecret ?? DBNull.Value;
        cmd.Parameters.Add("@Min", SqlDbType.Int).Value = ChallengeMinutes;
        await cmd.ExecuteNonQueryAsync(ct);
    }

    public async Task<PlatformChallengeRow?> GetChallengeAsync(Guid id, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = new SqlCommand(@"IF OBJECT_ID(N'dbo.PlatformUserTwoFactorChallenges', N'U') IS NOT NULL
            SELECT ChallengeId, PlatformUserId, Purpose, Method, CodeHash, PendingSecret, Attempts, ExpiresUtc, ConsumedUtc
            FROM dbo.PlatformUserTwoFactorChallenges WHERE ChallengeId = @Id;", cn);
        cmd.Parameters.Add("@Id", SqlDbType.UniqueIdentifier).Value = id;
        await using var r = await cmd.ExecuteReaderAsync(ct);
        if (!await r.ReadAsync(ct)) return null;
        static DateTime Utc(DateTime d) => DateTime.SpecifyKind(d, DateTimeKind.Utc);
        return new PlatformChallengeRow(r.GetGuid(0), r.GetInt32(1), r.GetString(2), r.GetString(3), r.IsDBNull(4) ? null : r.GetString(4),
            r.IsDBNull(5) ? null : r.GetString(5), r.GetInt32(6), Utc(r.GetDateTime(7)), r.IsDBNull(8) ? null : Utc(r.GetDateTime(8)));
    }

    /// <summary>Counts one more try; returns the tries so far.</summary>
    public async Task<int> AddAttemptAsync(Guid id, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = new SqlCommand("UPDATE dbo.PlatformUserTwoFactorChallenges SET Attempts = Attempts + 1 OUTPUT inserted.Attempts WHERE ChallengeId = @Id", cn);
        cmd.Parameters.Add("@Id", SqlDbType.UniqueIdentifier).Value = id;
        var v = await cmd.ExecuteScalarAsync(ct);
        return v is null or DBNull ? int.MaxValue : Convert.ToInt32(v);
    }

    /// <summary>Closes the check. False when it was already closed (a second request with the same check).</summary>
    public async Task<bool> ConsumeChallengeAsync(Guid id, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = new SqlCommand("UPDATE dbo.PlatformUserTwoFactorChallenges SET ConsumedUtc = SYSUTCDATETIME() WHERE ChallengeId = @Id AND ConsumedUtc IS NULL", cn);
        cmd.Parameters.Add("@Id", SqlDbType.UniqueIdentifier).Value = id;
        return await cmd.ExecuteNonQueryAsync(ct) > 0;
    }

    public async Task SetChallengeCodeAsync(Guid id, string codeHash, CancellationToken ct)
    {
        await using var cn = await OpenAsync(ct);
        await using var cmd = new SqlCommand(@"UPDATE dbo.PlatformUserTwoFactorChallenges SET CodeHash = @C, ExpiresUtc = DATEADD(MINUTE, @Min, SYSUTCDATETIME())
            WHERE ChallengeId = @Id AND ConsumedUtc IS NULL", cn);
        cmd.Parameters.Add("@Id", SqlDbType.UniqueIdentifier).Value = id;
        cmd.Parameters.Add("@C", SqlDbType.Char, 64).Value = codeHash;
        cmd.Parameters.Add("@Min", SqlDbType.Int).Value = ChallengeMinutes;
        await cmd.ExecuteNonQueryAsync(ct);
    }
}

/// <summary>Sends the 6-digit code by e-mail from the Admin API's mailbox (Settings ▸ Email &amp; WhatsApp, else the Smtp section).</summary>
public static class PlatformTwoFactorMail
{
    public static async Task<bool> SendCodeAsync(IConfiguration config, ILogger logger, string to, string name, string code, CancellationToken ct)
    {
        var smtp = SmtpMail.Read(config);
        if (!smtp.IsConfigured)
        {
            logger.LogWarning("Two-step sign-in code not sent: no mailbox is configured.");
            return false;
        }
        try
        {
            var body = $"<p>Dear {WebUtility.HtmlEncode(string.IsNullOrWhiteSpace(name) ? "user" : name)},</p>"
                     + $"<p>Your Admin Panel sign-in code is <b style=\"font-size:20px;letter-spacing:3px\">{WebUtility.HtmlEncode(code)}</b></p>"
                     + $"<p>It works for {PlatformTwoFactorStore.ChallengeMinutes} minutes. If you did not try to sign in, change your password now.</p>";
            await SmtpMail.SendHtmlAsync(smtp, new[] { to }, "Your Admin Panel sign-in code", body, replyTo: null, ct);
            return true;
        }
        catch (Exception ex) when (ex is SmtpException or InvalidOperationException or IOException or FormatException)
        {
            logger.LogError(ex, "Two-step sign-in code could not be sent");
            return false;
        }
    }
}
