/* =====================================================================================
   Enquiry Settings - SuperAdminPanel
   Admin-side control over each tenant's Enquiries feature (Business Panel), and over
   where Bliss Point Group's OWN public website (blisspointworld.com) and chat assistant
   (Blissy Assist) forward their enquiries. See claude/enquiries-design.md.

     Admin Panel > Tenants > a tenant's Control Center > Enquiries tab   edit both of these
     GET/PUT api/platform/tenants/{tenantId}/enquiry-settings             per-tenant entitlements
     GET/PUT api/platform/settings/enquiry-routing                       the one routing setting
     usp_PlatformEnquiryRouting_Resolve                                   read by AdminPanelApi's and
                                                                           ChatBotApi's BusinessEnquiryForwarder
     usp_TenantEnquirySettings_Get                                        read by BusinessPanelApi
                                                                           (EnquirySourceKeysController,
                                                                           PublicEnquiriesController)

   1. Tables   dbo.TenantEnquirySettings (one row per tenant, created on first Save - a
               tenant with no row is treated as fully enabled, so existing tenants are
               never silently cut off), dbo.PlatformEnquiryRouting (a single row, Id = 1)
   2. Procs    usp_TenantEnquirySettings_Get/_Save, usp_PlatformEnquiryRouting_Get/_Save/_Resolve
   3. Seed     the one PlatformEnquiryRouting row

   Safe to re-run.
   ===================================================================================== */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

/* 1. TABLES ----------------------------------------------------------------------------- */
IF OBJECT_ID('dbo.TenantEnquirySettings', 'U') IS NULL
CREATE TABLE dbo.TenantEnquirySettings
(
    TenantId            INT          NOT NULL CONSTRAINT PK_TenantEnquirySettings PRIMARY KEY,
    EnquiriesEnabled    BIT          NOT NULL CONSTRAINT DF_TES_Enquiries DEFAULT (1),  -- master switch
    WebsiteFormEnabled  BIT          NOT NULL CONSTRAINT DF_TES_WebForm DEFAULT (1),
    WebsiteChatEnabled  BIT          NOT NULL CONSTRAINT DF_TES_WebChat DEFAULT (1),
    FacebookEnabled     BIT          NOT NULL CONSTRAINT DF_TES_Facebook DEFAULT (1),
    WhatsAppEnabled     BIT          NOT NULL CONSTRAINT DF_TES_WhatsApp DEFAULT (1),
    LinkedInEnabled     BIT          NOT NULL CONSTRAINT DF_TES_LinkedIn DEFAULT (1),
    ModifiedDate        DATETIME2(0) NULL,
    ModifiedBy          NVARCHAR(100) NULL
);
GO

IF OBJECT_ID('dbo.PlatformEnquiryRouting', 'U') IS NULL
CREATE TABLE dbo.PlatformEnquiryRouting
(
    Id                INT           NOT NULL CONSTRAINT PK_PlatformEnquiryRouting PRIMARY KEY CHECK (Id = 1),
    TenantCode        NVARCHAR(50)  NULL,     -- which tenant's Business Panel receives the shared website/chat leads
    WebsiteFormApiKey NVARCHAR(200) NULL,     -- that tenant's own "Website Form" key, generated from Business Panel > Enquiry Sources
    WebsiteChatApiKey NVARCHAR(200) NULL,     -- that tenant's own "Website Chat" key
    ModifiedDate      DATETIME2(0)  NULL,
    ModifiedBy        NVARCHAR(100) NULL
);
GO
IF NOT EXISTS (SELECT 1 FROM dbo.PlatformEnquiryRouting WHERE Id = 1)
    INSERT dbo.PlatformEnquiryRouting (Id) VALUES (1);
GO

/* 2. PROCEDURES ------------------------------------------------------------------------- */

-- Every tenant defaults to fully enabled until a row exists saying otherwise.
CREATE OR ALTER PROCEDURE dbo.usp_TenantEnquirySettings_Get
    @TenantId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        @TenantId AS TenantId,
        ISNULL(s.EnquiriesEnabled, 1)   AS EnquiriesEnabled,
        ISNULL(s.WebsiteFormEnabled, 1) AS WebsiteFormEnabled,
        ISNULL(s.WebsiteChatEnabled, 1) AS WebsiteChatEnabled,
        ISNULL(s.FacebookEnabled, 1)    AS FacebookEnabled,
        ISNULL(s.WhatsAppEnabled, 1)    AS WhatsAppEnabled,
        ISNULL(s.LinkedInEnabled, 1)    AS LinkedInEnabled,
        s.ModifiedDate,
        s.ModifiedBy
    FROM (SELECT 1 AS x) d
    LEFT JOIN dbo.TenantEnquirySettings s ON s.TenantId = @TenantId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_TenantEnquirySettings_Save
    @TenantId INT,
    @EnquiriesEnabled BIT,
    @WebsiteFormEnabled BIT,
    @WebsiteChatEnabled BIT,
    @FacebookEnabled BIT,
    @WhatsAppEnabled BIT,
    @LinkedInEnabled BIT,
    @ChangedBy NVARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.Tenants WHERE TenantId = @TenantId)
        THROW 50404, 'Tenant not found.', 1;

    IF EXISTS (SELECT 1 FROM dbo.TenantEnquirySettings WHERE TenantId = @TenantId)
        UPDATE dbo.TenantEnquirySettings
           SET EnquiriesEnabled = @EnquiriesEnabled, WebsiteFormEnabled = @WebsiteFormEnabled,
               WebsiteChatEnabled = @WebsiteChatEnabled, FacebookEnabled = @FacebookEnabled,
               WhatsAppEnabled = @WhatsAppEnabled, LinkedInEnabled = @LinkedInEnabled,
               ModifiedDate = SYSUTCDATETIME(), ModifiedBy = @ChangedBy
         WHERE TenantId = @TenantId;
    ELSE
        INSERT dbo.TenantEnquirySettings
            (TenantId, EnquiriesEnabled, WebsiteFormEnabled, WebsiteChatEnabled, FacebookEnabled, WhatsAppEnabled, LinkedInEnabled, ModifiedDate, ModifiedBy)
        VALUES (@TenantId, @EnquiriesEnabled, @WebsiteFormEnabled, @WebsiteChatEnabled, @FacebookEnabled, @WhatsAppEnabled, @LinkedInEnabled, SYSUTCDATETIME(), @ChangedBy);

    EXEC dbo.usp_TenantEnquirySettings_Get @TenantId;
END
GO

-- Admin Panel's own screen: who receives the shared website/chat leads, and whether each key is set
-- (never the plaintext key itself, back to the admin screen).
CREATE OR ALTER PROCEDURE dbo.usp_PlatformEnquiryRouting_Get
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        r.TenantCode,
        t.TenantName,
        CASE WHEN r.WebsiteFormApiKey IS NOT NULL AND LEN(r.WebsiteFormApiKey) > 0 THEN 1 ELSE 0 END AS HasWebsiteFormKey,
        CASE WHEN r.WebsiteChatApiKey IS NOT NULL AND LEN(r.WebsiteChatApiKey) > 0 THEN 1 ELSE 0 END AS HasWebsiteChatKey,
        r.ModifiedDate,
        r.ModifiedBy
    FROM dbo.PlatformEnquiryRouting r
    LEFT JOIN dbo.Tenants t ON t.TenantCode = r.TenantCode
    WHERE r.Id = 1;
END
GO

-- @WebsiteFormApiKey / @WebsiteChatApiKey: NULL = leave unchanged, '' (empty string) = clear.
CREATE OR ALTER PROCEDURE dbo.usp_PlatformEnquiryRouting_Save
    @TenantCode NVARCHAR(50) = NULL,
    @WebsiteFormApiKey NVARCHAR(200) = NULL,
    @WebsiteChatApiKey NVARCHAR(200) = NULL,
    @ChangedBy NVARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;
    IF @TenantCode IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.Tenants WHERE TenantCode = @TenantCode)
        THROW 50404, 'Tenant not found.', 1;

    IF NOT EXISTS (SELECT 1 FROM dbo.PlatformEnquiryRouting WHERE Id = 1)
        INSERT dbo.PlatformEnquiryRouting (Id) VALUES (1);

    UPDATE dbo.PlatformEnquiryRouting
       SET TenantCode = ISNULL(@TenantCode, TenantCode),
           WebsiteFormApiKey = CASE WHEN @WebsiteFormApiKey IS NULL THEN WebsiteFormApiKey
                                     WHEN @WebsiteFormApiKey = N'' THEN NULL ELSE @WebsiteFormApiKey END,
           WebsiteChatApiKey = CASE WHEN @WebsiteChatApiKey IS NULL THEN WebsiteChatApiKey
                                     WHEN @WebsiteChatApiKey = N'' THEN NULL ELSE @WebsiteChatApiKey END,
           ModifiedDate = SYSUTCDATETIME(), ModifiedBy = @ChangedBy
     WHERE Id = 1;

    EXEC dbo.usp_PlatformEnquiryRouting_Get;
END
GO

-- Read by AdminPanelApi's and ChatBotApi's own BusinessEnquiryForwarder: @Channel is 'WebsiteForm' or
-- 'WebsiteChat'. Returns one row (TenantCode may be NULL/empty if nothing is configured yet) with
-- IsAllowed folding in both the master switch and the specific channel's own entitlement - a forwarder
-- that gets IsAllowed = 0, or no TenantCode/ApiKey, should quietly skip forwarding.
CREATE OR ALTER PROCEDURE dbo.usp_PlatformEnquiryRouting_Resolve
    @Channel NVARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        r.TenantCode,
        CASE @Channel WHEN 'WebsiteForm' THEN r.WebsiteFormApiKey WHEN 'WebsiteChat' THEN r.WebsiteChatApiKey END AS ApiKey,
        CASE WHEN t.TenantId IS NULL THEN 1  -- no tenant resolved yet: let the forwarder's own "not configured" check handle it
             ELSE CAST(ISNULL(s.EnquiriesEnabled, 1) AS BIT)
                  & CAST((CASE @Channel
                            WHEN 'WebsiteForm' THEN ISNULL(s.WebsiteFormEnabled, 1)
                            WHEN 'WebsiteChat' THEN ISNULL(s.WebsiteChatEnabled, 1)
                            ELSE 1 END) AS BIT)
        END AS IsAllowed
    FROM dbo.PlatformEnquiryRouting r
    LEFT JOIN dbo.Tenants t ON t.TenantCode = r.TenantCode
    LEFT JOIN dbo.TenantEnquirySettings s ON s.TenantId = t.TenantId
    WHERE r.Id = 1;
END
GO

SELECT 'EnquirySettings_SuperAdminPanel installed.' AS Result;
GO
