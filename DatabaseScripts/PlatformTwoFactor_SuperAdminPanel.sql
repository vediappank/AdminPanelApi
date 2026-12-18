/*
  Two-step sign-in for Admin Panel users (SuperAdminPanel) - December 2026
  =========================================================================
  Three tables used by PlatformTwoFactorController / PlatformTwoFactorStore (AdminPanelApi):
    dbo.PlatformUserTwoFactor            method (App / Email), encrypted authenticator key, on/off
    dbo.PlatformUserRecoveryCodes        hashes of the 8 one-time recovery codes
    dbo.PlatformUserTwoFactorChallenges  open sign-in / setup checks (10 minutes, 5 tries)
  The Admin API also creates them itself the first time someone turns two-step sign-in on,
  so running this script is optional. Safe to run again.
*/
SET NOCOUNT ON;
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
END;
PRINT N'Two-step sign-in tables ready.';
