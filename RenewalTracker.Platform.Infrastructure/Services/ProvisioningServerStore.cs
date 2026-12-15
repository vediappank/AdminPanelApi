using System.Security.Cryptography;
using Microsoft.Data.SqlClient;
using Microsoft.Extensions.Configuration;

namespace RenewalTracker.Platform.Infrastructure.Services;

/// <summary>
/// Settings ▸ Database server - the SQL login that creates tenant databases (one row in
/// SuperAdminPanel.dbo.PlatformDatabaseServer, password encrypted with TenantDatabase:CredentialKey).
///
/// Why: on a hosted server (Plesk) the API's own login can neither create databases nor own them, so a new tenant had to
/// be created by hand and its Plesk user lacked the rights for the branch filter. With a provisioning login entered here
/// (created once per server by the SQL Server administrator with dbcreator + securityadmin), "Automatic" tenants get
/// their database, their own SQL login as owner of that database only, and every script - with nothing done by hand.
///
/// The server is the one SuperAdminPanel is on (ConnectionStrings:DefaultConnection): the Business Panel API opens
/// tenant databases there. A new server = point both APIs' connection strings at it and enter its login here.
/// </summary>
public sealed class ProvisioningServerStore
{
    public const string EnsureSql = @"
IF OBJECT_ID(N'dbo.PlatformDatabaseServer', N'U') IS NULL
CREATE TABLE dbo.PlatformDatabaseServer
(
    SettingsId        INT            NOT NULL CONSTRAINT PK_PlatformDatabaseServer PRIMARY KEY,
    ProvisioningLogin NVARCHAR(128)  NULL,
    ProvisioningPassword NVARCHAR(1000) NULL,
    Enabled           BIT            NOT NULL CONSTRAINT DF_PDS_Enabled DEFAULT (0),
    ModifiedDate      DATETIME2(0)   NULL,
    ModifiedBy        NVARCHAR(200)  NULL
);";

    public sealed record Settings(string Server, string? Login, bool HasPassword, bool Enabled, DateTime? ModifiedDate, string? ModifiedBy);
    public sealed record TestResult(bool Ok, string Message);

    private readonly IConfiguration _config;
    public ProvisioningServerStore(IConfiguration config) => _config = config;

    private string BaseConnectionString =>
        _config.GetConnectionString("DefaultConnection") ?? throw new InvalidOperationException("ConnectionStrings:DefaultConnection is missing.");
    private string CredentialKey => (_config["TenantDatabase:CredentialKey"] ?? string.Empty).Trim();

    /// <summary>The SQL Server tenant databases are created on (same as SuperAdminPanel).</summary>
    public string Server => new SqlConnectionStringBuilder(BaseConnectionString).DataSource;

    private async Task<SqlConnection> OpenAdminAsync(CancellationToken ct)
    {
        var conn = new SqlConnection(BaseConnectionString);
        await conn.OpenAsync(ct);
        await using var ensure = new SqlCommand(EnsureSql, conn);
        await ensure.ExecuteNonQueryAsync(ct);
        return conn;
    }

    public async Task<Settings> GetAsync(CancellationToken ct)
    {
        await using var conn = await OpenAdminAsync(ct);
        await using var cmd = new SqlCommand(
            "SELECT ProvisioningLogin, CASE WHEN ISNULL(ProvisioningPassword, N'') = N'' THEN 0 ELSE 1 END, Enabled, ModifiedDate, ModifiedBy " +
            "FROM dbo.PlatformDatabaseServer WHERE SettingsId = 1", conn);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        if (!await r.ReadAsync(ct)) return new Settings(Server, null, false, false, null, null);
        return new Settings(Server, r.IsDBNull(0) ? null : r.GetString(0), r.GetInt32(1) == 1, r.GetBoolean(2),
            r.IsDBNull(3) ? null : r.GetDateTime(3), r.IsDBNull(4) ? null : r.GetString(4));
    }

    /// <summary>Login + plain password to use, or null when automatic creation is off / not set up.</summary>
    public async Task<(string Login, string Password)?> GetCredentialsAsync(CancellationToken ct)
    {
        await using var conn = await OpenAdminAsync(ct);
        await using var cmd = new SqlCommand(
            "SELECT ProvisioningLogin, ProvisioningPassword FROM dbo.PlatformDatabaseServer WHERE SettingsId = 1 AND Enabled = 1", conn);
        await using var r = await cmd.ExecuteReaderAsync(ct);
        if (!await r.ReadAsync(ct) || r.IsDBNull(0) || r.IsDBNull(1)) return null;
        var login = r.GetString(0).Trim();
        if (login.Length == 0) return null;
        try
        {
            return (login, TenantDbSecret.Unprotect(r.GetString(1), CredentialKey));
        }
        catch (Exception ex) when (ex is CryptographicException or FormatException)
        {
            throw new InvalidOperationException(
                "The saved password of the provisioning login cannot be read (TenantDatabase:CredentialKey was changed?) - " +
                "enter it again in Settings > Database server.", ex);
        }
    }

    /// <summary>Saves the login; an empty password keeps the saved one. Returns an error message or null.</summary>
    public async Task<string?> SaveAsync(string? login, string? password, bool enabled, string? by, CancellationToken ct)
    {
        login = login?.Trim();
        if (!string.IsNullOrEmpty(login) && (login.Length > 128 || login.IndexOfAny(new[] { '[', ']', ';', '\'' }) >= 0))
            return "Login: up to 128 characters, without [ ] ; or '.";
        if (!string.IsNullOrEmpty(password) && password.Length > 128) return "Password: up to 128 characters.";
        if (!string.IsNullOrEmpty(password) && CredentialKey.Length == 0)
            return "TenantDatabase:CredentialKey is not set in the Admin Panel API's settings - it is needed to save the password (encrypted).";

        var current = await GetAsync(ct);
        var sameLogin = string.Equals(login, current.Login, StringComparison.OrdinalIgnoreCase);
        if (enabled && string.IsNullOrEmpty(login)) return "Enter the provisioning login, or switch automatic creation off.";
        if (enabled && string.IsNullOrEmpty(password) && !(sameLogin && current.HasPassword))
            return $"Enter the password of {login}.";

        await using var conn = await OpenAdminAsync(ct);
        await using var cmd = new SqlCommand(@"
MERGE dbo.PlatformDatabaseServer AS t USING (SELECT 1 AS SettingsId) AS s ON t.SettingsId = s.SettingsId
WHEN MATCHED THEN UPDATE SET ProvisioningLogin = @l,
     ProvisioningPassword = CASE WHEN @p IS NOT NULL THEN @p WHEN @keep = 1 THEN t.ProvisioningPassword ELSE NULL END,
     Enabled = @e, ModifiedDate = SYSUTCDATETIME(), ModifiedBy = @by
WHEN NOT MATCHED THEN INSERT (SettingsId, ProvisioningLogin, ProvisioningPassword, Enabled, ModifiedDate, ModifiedBy)
     VALUES (1, @l, @p, @e, SYSUTCDATETIME(), @by);", conn);
        cmd.Parameters.AddWithValue("@l", string.IsNullOrEmpty(login) ? DBNull.Value : login);
        cmd.Parameters.AddWithValue("@p", string.IsNullOrEmpty(password) ? DBNull.Value : TenantDbSecret.Protect(password, CredentialKey));
        cmd.Parameters.AddWithValue("@keep", sameLogin ? 1 : 0);
        cmd.Parameters.AddWithValue("@e", enabled);
        cmd.Parameters.AddWithValue("@by", (object?)by ?? DBNull.Value);
        await cmd.ExecuteNonQueryAsync(ct);
        return null;
    }

    /// <summary>Connection string to the server's master database with the given login.</summary>
    public string MasterConnection(string login, string password, string database = "master")
    {
        var b = new SqlConnectionStringBuilder(BaseConnectionString)
        {
            InitialCatalog = database, IntegratedSecurity = false, UserID = login, Password = password,
        };
        return b.ConnectionString;
    }

    /// <summary>Signs in with the login (entered now, or the saved one) and checks it may create databases and logins.</summary>
    public async Task<TestResult> TestAsync(string? login, string? password, CancellationToken ct)
    {
        login = login?.Trim();
        if (string.IsNullOrEmpty(login)) return new(false, "Enter the provisioning login.");
        if (string.IsNullOrEmpty(password))
        {
            var current = await GetAsync(ct);
            if (!string.Equals(login, current.Login, StringComparison.OrdinalIgnoreCase) || !current.HasPassword)
                return new(false, $"Enter the password of {login}.");
            await using var conn0 = await OpenAdminAsync(ct);
            await using var read = new SqlCommand("SELECT ProvisioningPassword FROM dbo.PlatformDatabaseServer WHERE SettingsId = 1", conn0);
            password = TenantDbSecret.Unprotect((string)(await read.ExecuteScalarAsync(ct))!, CredentialKey);
        }
        try
        {
            await using var conn = new SqlConnection(MasterConnection(login, password));
            await conn.OpenAsync(ct);
            await using var cmd = new SqlCommand(
                "SELECT ISNULL(HAS_PERMS_BY_NAME(NULL, NULL, N'CREATE ANY DATABASE'), 0), ISNULL(HAS_PERMS_BY_NAME(NULL, NULL, N'ALTER ANY LOGIN'), 0)", conn);
            await using var r = await cmd.ExecuteReaderAsync(ct);
            await r.ReadAsync(ct);
            var canDb = r.GetInt32(0) == 1;
            var canLogin = r.GetInt32(1) == 1;
            if (canDb && canLogin) return new(true, $"Connected to {Server} as {login}: it can create databases and logins.");
            var missing = string.Join(" and ", new[] { canDb ? null : "create databases (dbcreator)", canLogin ? null : "create logins (securityadmin)" }.Where(x => x != null));
            return new(false, $"Connected as {login}, but it cannot {missing}. As the SQL Server administrator run: " +
                $"ALTER SERVER ROLE dbcreator ADD MEMBER [{login}]; ALTER SERVER ROLE securityadmin ADD MEMBER [{login}];");
        }
        catch (SqlException ex)
        {
            return new(false, ex.Number == 18456
                ? $"{login} could not sign in to {Server} - the login name or password is wrong, or SQL Server sign-in is switched off."
                : $"Could not connect to {Server} as {login}: {ex.Message}");
        }
    }
}
