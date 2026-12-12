/* History of Migrate / Seed / Backup / Verify / RunScript / DatabaseOptions actions per tenant, so an
   operator can see what happened on a tenant's database and when, across app restarts - unlike the
   Control Center page's own in-memory "Activity log", which resets on every page reload. */
IF OBJECT_ID(N'dbo.TenantDatabaseOperationLogs', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.TenantDatabaseOperationLogs
    (
        LogId         INT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        TenantId      INT NOT NULL,
        Action        NVARCHAR(40)   NOT NULL,
        Detail        NVARCHAR(300)  NULL,
        Success       BIT NOT NULL,
        Message       NVARCHAR(1000) NULL,
        PerformedBy   NVARCHAR(200)  NULL,
        PerformedDate DATETIME2      NOT NULL CONSTRAINT DF_TenantDatabaseOperationLogs_PerformedDate DEFAULT SYSUTCDATETIME()
    );
    CREATE INDEX IX_TenantDatabaseOperationLogs_TenantId_PerformedDate ON dbo.TenantDatabaseOperationLogs (TenantId, PerformedDate DESC);
END
GO
