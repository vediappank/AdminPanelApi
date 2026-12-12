/*
  039 - Enquiry Source Keys (Bliss CRM, per-tenant Enquiry Sources configuration)
  ================================================================================
  Same script in two places:
    BusinessPanelApi/database/2026-12-11_enquiry_source_keys.sql    run by hand on the shared BusinessPanel database
    AdminPanelApi/TenantDatabase/Schema/039_EnquirySourceKeys.sql    run automatically on every tenant database (BP_*)

  Run AFTER 2026-12-11_enquiries.sql.

  Replaces the single hardcoded Internal:ServiceKey used for forwarding website/chat leads into this
  tenant's own Enquiries (built earlier today) with a per-tenant, self-service design: every tenant -
  Bliss Point Group included - generates and manages its OWN keys here (Business Panel > Enquiry Sources),
  for its own Website Form and Website Chat integrations. The key is never stored in clear text, only its
  SHA-256 hash (ApiKeyHash) - the same "hashed in DB" approach already used for refresh tokens (see
  security-hardening.md). Facebook/WhatsApp/LinkedIn rows exist from the start (ConnectionSettingsEncrypted
  is ready for them) but are not yet wired to any capture logic - still staged manually for now, same as
  the "Social Media" source in claude/enquiries-design.md.

  Nothing existing is changed. Safe to run more than once. SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
GO

IF OBJECT_ID(N'dbo.EnquirySourceKeys', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.EnquirySourceKeys
    (
        EnquirySourceKeyId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_EnquirySourceKeys PRIMARY KEY,
        ChannelType NVARCHAR(30) NOT NULL,
        IsEnabled BIT NOT NULL CONSTRAINT DF_EnquirySourceKeys_IsEnabled DEFAULT (0),
        ApiKeyHash NVARCHAR(64) NULL,
        ApiKeyLast4 NVARCHAR(8) NULL,
        ConnectionSettingsEncrypted NVARCHAR(2000) NULL,
        CreatedByUserId INT NULL,
        CreatedDate DATETIME2(7) NOT NULL CONSTRAINT DF_EnquirySourceKeys_CreatedDate DEFAULT (SYSUTCDATETIME()),
        ModifiedDate DATETIME2(7) NULL
    );
    CREATE UNIQUE INDEX UX_EnquirySourceKeys_ChannelType ON dbo.EnquirySourceKeys (ChannelType);
    CREATE INDEX IX_EnquirySourceKeys_ApiKeyHash ON dbo.EnquirySourceKeys (ApiKeyHash) WHERE ApiKeyHash IS NOT NULL;
    RAISERROR(N'CREATED dbo.EnquirySourceKeys', 10, 1) WITH NOWAIT;
END
GO

-- One row per channel, seeded once. A channel that is never configured just stays IsEnabled = 0.
INSERT INTO dbo.EnquirySourceKeys (ChannelType)
SELECT v.ChannelType
FROM (VALUES (N'WebsiteForm'), (N'WebsiteChat'), (N'Facebook'), (N'WhatsApp'), (N'LinkedIn')) AS v(ChannelType)
WHERE NOT EXISTS (SELECT 1 FROM dbo.EnquirySourceKeys k WHERE k.ChannelType = v.ChannelType);
GO

IF OBJECT_ID(N'dbo.usp_EnquirySourceKeys_GetAll', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_EnquirySourceKeys_GetAll;
GO
CREATE PROCEDURE dbo.usp_EnquirySourceKeys_GetAll
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        ChannelType,
        IsEnabled,
        ApiKeyLast4,
        CASE WHEN ConnectionSettingsEncrypted IS NOT NULL THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS HasConnection,
        CreatedDate,
        ModifiedDate
    FROM dbo.EnquirySourceKeys
    ORDER BY ChannelType;
END
GO

IF OBJECT_ID(N'dbo.usp_EnquirySourceKeys_GenerateKey', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_EnquirySourceKeys_GenerateKey;
GO
CREATE PROCEDURE dbo.usp_EnquirySourceKeys_GenerateKey
    @ChannelType NVARCHAR(30),
    @ApiKeyHash NVARCHAR(64),
    @ApiKeyLast4 NVARCHAR(8),
    @CreatedByUserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.EnquirySourceKeys
    SET ApiKeyHash = @ApiKeyHash, ApiKeyLast4 = @ApiKeyLast4, IsEnabled = 1,
        CreatedByUserId = @CreatedByUserId, ModifiedDate = SYSUTCDATETIME()
    WHERE ChannelType = @ChannelType;

    IF @@ROWCOUNT = 0
        THROW 50030, 'Unknown enquiry source channel.', 1;

    SELECT ChannelType, IsEnabled, ApiKeyLast4, CreatedDate, ModifiedDate
    FROM dbo.EnquirySourceKeys WHERE ChannelType = @ChannelType;
END
GO

IF OBJECT_ID(N'dbo.usp_EnquirySourceKeys_Revoke', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_EnquirySourceKeys_Revoke;
GO
CREATE PROCEDURE dbo.usp_EnquirySourceKeys_Revoke
    @ChannelType NVARCHAR(30)
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.EnquirySourceKeys
    SET ApiKeyHash = NULL, ApiKeyLast4 = NULL, IsEnabled = 0, ModifiedDate = SYSUTCDATETIME()
    WHERE ChannelType = @ChannelType;
    SELECT @@ROWCOUNT AS AffectedRows;
END
GO

-- Used only by the public, anonymous api/public/enquiries/{tenantCode} endpoint, after it has already
-- resolved the tenant from {tenantCode} and switched to that tenant's own connection - so this only ever
-- checks the calling tenant's own keys, never another tenant's.
IF OBJECT_ID(N'dbo.usp_EnquirySourceKeys_FindByHash', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_EnquirySourceKeys_FindByHash;
GO
CREATE PROCEDURE dbo.usp_EnquirySourceKeys_FindByHash
    @ApiKeyHash NVARCHAR(64)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (1) ChannelType FROM dbo.EnquirySourceKeys
    WHERE ApiKeyHash = @ApiKeyHash AND IsEnabled = 1;
END
GO

-- Menu: a new "Enquiry Sources" item alongside Enquiries/Enquiry Services, under the same "Leads & Sales" parent.
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL
BEGIN
    DECLARE @App NVARCHAR(30), @Parent INT, @Max INT;
    SELECT TOP (1) @App = ApplicationCode FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'customers' ORDER BY MenuItemId;
    SELECT @Parent = MenuItemId FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'leads-sales';
    SELECT @Max = ISNULL(MAX(DisplayOrder), 0) FROM dbo.MenuItems WHERE ParentMenuItemId = @Parent;
    IF NOT EXISTS (SELECT 1 FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'enquiry-sources')
        INSERT dbo.MenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'enquiry-sources', N'Enquiry Sources', N'settings_input_component', NULL, 1, N'Leads & Sales', N'/enquiry-sources', @Max + 1, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
END
GO
IF OBJECT_ID(N'dbo.RolePermissions', N'U') IS NOT NULL
BEGIN
    INSERT dbo.RolePermissions (RoleId, MenuKey, CanView, CanAdd, CanEdit, CanDelete, CanImport, CanExport)
    SELECT rp.RoleId, N'enquiry-sources', rp.CanView, rp.CanAdd, rp.CanEdit, rp.CanDelete, 0, 0
    FROM dbo.RolePermissions rp
    WHERE LOWER(rp.MenuKey) = N'customers'
      AND NOT EXISTS (SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleId = rp.RoleId AND LOWER(x.MenuKey) = N'enquiry-sources');
END
GO
