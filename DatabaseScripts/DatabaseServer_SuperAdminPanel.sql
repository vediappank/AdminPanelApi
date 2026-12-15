/* =====================================================================================================
   Settings > Database server - RUN THIS ON SuperAdminPanel (safe to run again).

   1. Table  dbo.PlatformDatabaseServer (one row: the provisioning login that creates tenant databases; password
             encrypted). The Admin Panel API also creates it on first use.
   2. Menu   DATABASE_SERVER (/settings/database-server) next to Email & WhatsApp, granted to every role that has
             Email & WhatsApp (or Branding).

   ONE-TIME, PER SQL SERVER (done by the SQL Server administrator, e.g. in SSMS as sa) - the login entered on that screen:
       CREATE LOGIN [bp_provisioning] WITH PASSWORD = N'<a strong password>', CHECK_EXPIRATION = OFF;
       ALTER SERVER ROLE dbcreator     ADD MEMBER [bp_provisioning];   -- may create databases
       ALTER SERVER ROLE securityadmin ADD MEMBER [bp_provisioning];   -- may create each tenant's own login
   Then Admin Panel > Settings > Database server: enter it, Test connection, switch on, Save.
   ===================================================================================================== */
SET NOCOUNT ON;
GO

IF OBJECT_ID(N'dbo.PlatformDatabaseServer', N'U') IS NULL
CREATE TABLE dbo.PlatformDatabaseServer
(
    SettingsId        INT            NOT NULL CONSTRAINT PK_PlatformDatabaseServer PRIMARY KEY,
    ProvisioningLogin NVARCHAR(128)  NULL,
    ProvisioningPassword NVARCHAR(1000) NULL,
    Enabled           BIT            NOT NULL CONSTRAINT DF_PDS_Enabled DEFAULT (0),
    ModifiedDate      DATETIME2(0)   NULL,
    ModifiedBy        NVARCHAR(200)  NULL
);
GO

DECLARE @Now DATETIME2(0) = SYSUTCDATETIME();
DECLARE @Next INT = COALESCE((SELECT TOP (1) ModuleId FROM dbo.Modules WHERE ModuleCode = 'MESSAGING_SETTINGS' ORDER BY ModuleId),
                             (SELECT TOP (1) ModuleId FROM dbo.Modules WHERE ModuleCode = 'PLATFORM_BRANDING' ORDER BY ModuleId),
                             (SELECT TOP (1) ModuleId FROM dbo.Modules WHERE ModuleCode = 'ROLES' ORDER BY ModuleId));
DECLARE @Parent INT = (SELECT ParentModuleId FROM dbo.Modules WHERE ModuleId = @Next);   -- NULL = top level
DECLARE @Order INT = ISNULL((SELECT DisplayOrder FROM dbo.Modules WHERE ModuleId = @Next), 90) + 1;

IF NOT EXISTS (SELECT 1 FROM dbo.Modules WHERE ModuleCode = 'DATABASE_SERVER')
    INSERT dbo.Modules (ModuleCode, ModuleName, Description, IsActive, IsCore, DisplayOrder, CreatedDate, ParentModuleId, MenuUrl, Icon)
    VALUES ('DATABASE_SERVER', N'Database server', N'Login that creates each new tenant''s database automatically', 1, 0, @Order, @Now, @Parent, '/settings/database-server', 'storage');
ELSE
    UPDATE dbo.Modules SET ParentModuleId = @Parent, MenuUrl = '/settings/database-server', Icon = 'storage', IsActive = 1, ModifiedDate = @Now
     WHERE ModuleCode = 'DATABASE_SERVER';

INSERT dbo.PlatformRoleModules (PlatformRoleId, ModuleId)
SELECT DISTINCT r.PlatformRoleId, m.ModuleId
FROM dbo.PlatformRoles r
JOIN dbo.Modules m ON m.ModuleCode = 'DATABASE_SERVER'
WHERE (@Next IS NULL OR EXISTS (SELECT 1 FROM dbo.PlatformRoleModules x WHERE x.PlatformRoleId = r.PlatformRoleId AND x.ModuleId = @Next))
  AND NOT EXISTS (SELECT 1 FROM dbo.PlatformRoleModules x WHERE x.PlatformRoleId = r.PlatformRoleId AND x.ModuleId = m.ModuleId);
PRINT CONCAT('Database server granted to ', @@ROWCOUNT, ' role(s).');
GO
