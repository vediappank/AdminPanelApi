/* ============================================================================================
   Company databases on another SQL Server + the company's own login for Automatic databases.
   Run once on SuperAdminPanel (safe to run again). The Admin Panel API adds the column on start-up too.

   - dbo.TenantDatabases.DbServer: SQL Server of a company database that is NOT on this server
     (NULL = same server as the Admin Panel).
   - dbo.vw_TenantLogin: gives the Business Panel API the company's own login in every mode (it was
     Manual only - a database created by the provisioning login needs it too) and DbServer.
   ============================================================================================ */
SET NOCOUNT ON;
IF COL_LENGTH(N'dbo.TenantDatabases', N'DbServer') IS NULL ALTER TABLE dbo.TenantDatabases ADD DbServer NVARCHAR(256) NULL;
GO
CREATE OR ALTER VIEW dbo.vw_TenantLogin
AS
SELECT
    t.TenantId,
    t.TenantCode,
    t.TenantName,
    t.IsActive                                   AS TenantIsActive,
    d.DatabaseName,
    d.Status                                     AS DatabaseStatus,
    CONVERT(BIT, ISNULL(d.IsEnabled, 0))         AS DatabaseEnabled,
    -- usable once provisioning got past the Administrator-role step (6 -> ProvisioningStep 7+);
    -- the 10-minute automatic migration ("Running") does not lock anyone out
    CONVERT(BIT, CASE WHEN d.TenantDatabaseId IS NOT NULL AND d.IsEnabled = 1 AND d.ProvisioningStep >= 7 THEN 1 ELSE 0 END) AS DatabaseReady,
    ISNULL(l.LicenseCount, 0)                    AS LicenseCount,
    lv.ExpiryDate                                AS LicenseValidUntil,
    ISNULL(lv.UserLimit, 0)                      AS UserLimit,
    (SELECT COUNT(*) FROM dbo.TenantUsers u WHERE u.TenantId = t.TenantId) AS UserCount,
    ISNULL(lv.MaxDevices, 0)                     AS MaxDevices,
    -- devices used in the last 30 days (see usp_TenantDevices_Register)
    (SELECT COUNT(*) FROM dbo.TenantDevices dv WHERE dv.TenantId = t.TenantId AND dv.LastSeenDate >= DATEADD(DAY, -30, SYSUTCDATETIME())) AS DeviceCount,
    -- The company's own SQL user (Manual = made in Plesk; Automatic = made by the provisioning login): the Business
    -- Panel opens the database with this user. DbPassword is encrypted (key: MultiTenant:CredentialKey = the Admin
    -- Panel's TenantDatabase:CredentialKey). DbServer = another SQL Server (NULL = the Business Panel's own server).
    NULLIF(LTRIM(RTRIM(d.DbUser)), N'') AS DbUser,
    CASE WHEN NULLIF(LTRIM(RTRIM(d.DbUser)), N'') IS NOT NULL THEN d.DbPassword END AS DbPassword,
    NULLIF(LTRIM(RTRIM(d.DbServer)), N'') AS DbServer
FROM dbo.Tenants t
LEFT JOIN dbo.TenantDatabases d ON d.TenantId = t.TenantId
OUTER APPLY (SELECT COUNT(*) AS LicenseCount FROM dbo.Licenses x WHERE x.TenantId = t.TenantId) l
OUTER APPLY (
    -- the active licence that runs longest and has started
    SELECT TOP (1) x.ExpiryDate, x.UserLimit, x.MaxDevices
    FROM dbo.Licenses x
    WHERE x.TenantId = t.TenantId AND x.IsActive = 1 AND CONVERT(DATE, x.StartDate) <= CONVERT(DATE, GETDATE())
    ORDER BY x.ExpiryDate DESC
) lv;
GO
