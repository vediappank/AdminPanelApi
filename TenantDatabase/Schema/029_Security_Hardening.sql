/* =====================================================================================================
   Security hardening (Business Panel API): refresh tokens, 2-step login.
   Run once on every company database (and the default one). Safe to run again.

   dbo.UserRefreshTokens          one row per refresh token (only the SHA-256 hash is stored); rotated on every use
   dbo.UserTwoFactor              the 2-step method of each user (authenticator app or e-mail code); the secret is stored encrypted
   dbo.UserRecoveryCodes          one-time recovery codes (hashed)
   dbo.UserTwoFactorChallenges    a pending login check or setup (short lived, counts wrong attempts)
   ===================================================================================================== */

IF OBJECT_ID(N'dbo.UserRefreshTokens', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.UserRefreshTokens
    (
        RefreshTokenId  BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_UserRefreshTokens PRIMARY KEY,
        UserId          INT           NOT NULL,
        TokenHash       CHAR(64)      NOT NULL,
        FamilyId        UNIQUEIDENTIFIER NOT NULL,                 -- all tokens of one sign-in; a reused old token revokes the whole family
        SessionStartUtc DATETIME2(0)  NOT NULL,                    -- when the user really signed in (absolute session limit)
        CreatedUtc      DATETIME2(0)  NOT NULL CONSTRAINT DF_UserRefreshTokens_Created DEFAULT SYSUTCDATETIME(),
        LastUsedUtc     DATETIME2(0)  NOT NULL CONSTRAINT DF_UserRefreshTokens_Used    DEFAULT SYSUTCDATETIME(),
        ExpiresUtc      DATETIME2(0)  NOT NULL,
        RevokedUtc      DATETIME2(0)  NULL,
        ReplacedByHash  CHAR(64)      NULL,
        DeviceId        NVARCHAR(64)  NULL,
        IpAddress       NVARCHAR(64)  NULL
    );
    CREATE UNIQUE INDEX UX_UserRefreshTokens_Hash ON dbo.UserRefreshTokens (TokenHash);
    CREATE INDEX IX_UserRefreshTokens_User ON dbo.UserRefreshTokens (UserId, RevokedUtc);
END
GO

IF OBJECT_ID(N'dbo.UserTwoFactor', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.UserTwoFactor
    (
        UserId          INT           NOT NULL CONSTRAINT PK_UserTwoFactor PRIMARY KEY,
        Method          NVARCHAR(10)  NOT NULL,                    -- 'App' | 'Email'
        SecretProtected NVARCHAR(600) NULL,                        -- authenticator secret, AES-GCM encrypted by the API
        IsEnabled       BIT           NOT NULL CONSTRAINT DF_UserTwoFactor_Enabled DEFAULT 0,
        EnabledUtc      DATETIME2(0)  NULL,
        LastUsedStep    BIGINT        NULL,                        -- last accepted 30-second step: a code cannot be used twice
        CreatedUtc      DATETIME2(0)  NOT NULL CONSTRAINT DF_UserTwoFactor_Created DEFAULT SYSUTCDATETIME(),
        CONSTRAINT CK_UserTwoFactor_Method CHECK (Method IN (N'App', N'Email'))
    );
END
GO

IF OBJECT_ID(N'dbo.UserRecoveryCodes', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.UserRecoveryCodes
    (
        RecoveryCodeId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_UserRecoveryCodes PRIMARY KEY,
        UserId         INT       NOT NULL,
        CodeHash       CHAR(64)  NOT NULL,
        UsedUtc        DATETIME2(0) NULL,
        CreatedUtc     DATETIME2(0) NOT NULL CONSTRAINT DF_UserRecoveryCodes_Created DEFAULT SYSUTCDATETIME()
    );
    CREATE INDEX IX_UserRecoveryCodes_User ON dbo.UserRecoveryCodes (UserId, CodeHash);
END
GO

IF OBJECT_ID(N'dbo.UserTwoFactorChallenges', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.UserTwoFactorChallenges
    (
        ChallengeId     UNIQUEIDENTIFIER NOT NULL CONSTRAINT PK_UserTwoFactorChallenges PRIMARY KEY,
        UserId          INT           NOT NULL,
        Purpose         NVARCHAR(10)  NOT NULL,                    -- 'login' | 'setup'
        Method          NVARCHAR(10)  NOT NULL,                    -- 'App' | 'Email'
        CodeHash        CHAR(64)      NULL,                        -- e-mail code (hashed)
        PendingSecret   NVARCHAR(600) NULL,                        -- authenticator secret being set up (encrypted)
        Attempts        INT           NOT NULL CONSTRAINT DF_UserTwoFactorChallenges_Attempts DEFAULT 0,
        CreatedUtc      DATETIME2(0)  NOT NULL CONSTRAINT DF_UserTwoFactorChallenges_Created DEFAULT SYSUTCDATETIME(),
        ExpiresUtc      DATETIME2(0)  NOT NULL,
        ConsumedUtc     DATETIME2(0)  NULL
    );
    CREATE INDEX IX_UserTwoFactorChallenges_User ON dbo.UserTwoFactorChallenges (UserId, ConsumedUtc);
END
GO

/* housekeeping: expired rows are deleted by the API; this view is only for support */
CREATE OR ALTER VIEW dbo.vw_UserSecuritySummary AS
SELECT u.UserId, u.Email,
       CASE WHEN t.IsEnabled = 1 THEN t.Method ELSE N'(not set up)' END AS TwoFactor,
       (SELECT COUNT(*) FROM dbo.UserRefreshTokens r WHERE r.UserId = u.UserId AND r.RevokedUtc IS NULL AND r.ExpiresUtc > SYSUTCDATETIME()) AS ActiveSessions
FROM dbo.Users u
LEFT JOIN dbo.UserTwoFactor t ON t.UserId = u.UserId;
GO
