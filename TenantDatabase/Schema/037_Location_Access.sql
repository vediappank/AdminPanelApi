/* =====================================================================================================
   Locations (branches): who can work in which location, and filtering of Customers + Trackers by location.
   Run once on every company database. Safe to run again. Needs 031_Branches.sql.

   Access
   - dbo.UserBranches (UserId, BranchId): the locations a user may work in, besides their own (Users.BranchId).
     A user with Users.AllBranches = 1 (Head Office only) sees every location. A user with nothing assigned sees
     the location in Users.BranchId (Head Office by default) = the main branch records.
   - dbo.RoleBranches (RoleId, BranchId): default locations of a role, copied to a new user of that role by the Business Panel API.

   Filtering
   - Customers.BranchId and Trackers.BranchId (existing rows: Head Office). A new customer is stamped with the location the user
     works in (the one chosen in the top bar; with "All" = the user's own location); a new tracker takes its customer's location.
   - A row-level security policy (dbo.LocationPolicy) hides the rows of other locations. Everything that reads or changes these tables -
     lists, reports, dashboards, search - is filtered, including the tables under them (payments, quotations, documents ... by TrackerId /
     CustomerId). The Business Panel API tells the database which locations the request may use through the connection's
     Application Name ("BPLOC:<ids or *>;<own location>"). A connection without it (SSMS, background jobs, this script) sees everything.
   - Lead / sales / project tables are not filtered yet.
   ===================================================================================================== */

/* Re-run guard: 050_Branch_Filtering_And_Roles.sql replaced this script's filter with a wider one (and its defaults use
   fn_LocationDefault). Running 037 again after 050 would put the narrow filter back, so it does nothing then. */
IF OBJECT_ID(N'dbo.fn_LocationAccess_Enquiry', N'IF') IS NOT NULL
BEGIN
    PRINT N'037: skipped - 050 (branch filtering on every list) is already in place.';
    SET NOEXEC ON;
END
GO

IF OBJECT_ID(N'dbo.Branches', N'U') IS NULL
BEGIN
    RAISERROR(N'031_Branches.sql must be run first.', 16, 1);
    RETURN;
END
GO

IF OBJECT_ID(N'dbo.UserBranches', N'U') IS NULL
    CREATE TABLE dbo.UserBranches
    (
        UserId   INT NOT NULL,
        BranchId INT NOT NULL,
        CONSTRAINT PK_UserBranches PRIMARY KEY (UserId, BranchId),
        CONSTRAINT FK_UserBranches_Users    FOREIGN KEY (UserId)   REFERENCES dbo.Users (UserId)       ON DELETE CASCADE,
        CONSTRAINT FK_UserBranches_Branches FOREIGN KEY (BranchId) REFERENCES dbo.Branches (BranchId)
    );
GO
IF OBJECT_ID(N'dbo.RoleBranches', N'U') IS NULL
    CREATE TABLE dbo.RoleBranches
    (
        RoleId   INT NOT NULL,
        BranchId INT NOT NULL,
        CONSTRAINT PK_RoleBranches PRIMARY KEY (RoleId, BranchId),
        CONSTRAINT FK_RoleBranches_Roles    FOREIGN KEY (RoleId)   REFERENCES dbo.Roles (RoleId)       ON DELETE CASCADE,
        CONSTRAINT FK_RoleBranches_Branches FOREIGN KEY (BranchId) REFERENCES dbo.Branches (BranchId)
    );
GO

/* ---------- BranchId on the two root tables ---------- */
IF COL_LENGTH(N'dbo.Customers', N'BranchId') IS NULL ALTER TABLE dbo.Customers ADD BranchId INT NULL;
GO
IF COL_LENGTH(N'dbo.Trackers', N'BranchId') IS NULL ALTER TABLE dbo.Trackers ADD BranchId INT NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_Customers_Branches')
    ALTER TABLE dbo.Customers ADD CONSTRAINT FK_Customers_Branches FOREIGN KEY (BranchId) REFERENCES dbo.Branches (BranchId);
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_Trackers_Branches')
    ALTER TABLE dbo.Trackers ADD CONSTRAINT FK_Trackers_Branches FOREIGN KEY (BranchId) REFERENCES dbo.Branches (BranchId);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_Customers_BranchId' AND object_id = OBJECT_ID(N'dbo.Customers'))
    CREATE INDEX IX_Customers_BranchId ON dbo.Customers (BranchId);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_Trackers_BranchId' AND object_id = OBJECT_ID(N'dbo.Trackers'))
    CREATE INDEX IX_Trackers_BranchId ON dbo.Trackers (BranchId);
GO

-- existing rows: Head Office (a tracker follows its customer when the customer already has a location)
EXEC (N'
DECLARE @ho INT = (SELECT TOP (1) BranchId FROM dbo.Branches WHERE IsHeadOffice = 1);
UPDATE dbo.Customers SET BranchId = @ho WHERE BranchId IS NULL;
UPDATE t SET BranchId = ISNULL(c.BranchId, @ho) FROM dbo.Trackers t LEFT JOIN dbo.Customers c ON c.CustomerId = t.CustomerId WHERE t.BranchId IS NULL;');
GO

/* ---------- the location the connection works for ---------- */
IF OBJECT_ID(N'dbo.fn_LocationDefault', N'FN') IS NOT NULL DROP FUNCTION dbo.fn_LocationDefault;
GO
/* Location for a new record: the single location chosen in the top bar; with several / All, the user's own location; else Head Office. */
CREATE FUNCTION dbo.fn_LocationDefault() RETURNS INT
AS
BEGIN
    DECLARE @app NVARCHAR(128) = APP_NAME(), @list NVARCHAR(128), @home NVARCHAR(20), @r INT = NULL, @semi INT;
    IF @app LIKE N'BPLOC:%'
    BEGIN
        SET @semi = CHARINDEX(N';', @app + N';');
        SET @list = SUBSTRING(@app, 7, @semi - 7);
        SET @home = SUBSTRING(@app, @semi + 1, 20);
        IF @list NOT LIKE N'%[^0-9]%' AND LEN(@list) > 0 SET @r = CAST(@list AS INT);
        ELSE IF @home NOT LIKE N'%[^0-9]%' AND LEN(@home) > 0 SET @r = CAST(@home AS INT);
    END
    RETURN ISNULL(@r, (SELECT TOP (1) BranchId FROM dbo.Branches WHERE IsHeadOffice = 1));
END
GO

IF EXISTS (SELECT 1 FROM sys.security_policies WHERE name = N'LocationPolicy') DROP SECURITY POLICY dbo.LocationPolicy;
GO
IF OBJECT_ID(N'dbo.fn_LocationAccess', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess;
IF OBJECT_ID(N'dbo.fn_LocationAccess_Customer', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_Customer;
IF OBJECT_ID(N'dbo.fn_LocationAccess_Tracker', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_Tracker;
IF OBJECT_ID(N'dbo.fn_LocationAccess_Both', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_Both;
GO
/* A row of the given location is visible when the connection is not location-scoped, scoped to "*", or the location is in its list. */
CREATE FUNCTION dbo.fn_LocationAccess(@BranchId INT)
RETURNS TABLE WITH SCHEMABINDING
AS RETURN
    SELECT 1 AS ok
    WHERE @BranchId IS NULL
       OR APP_NAME() NOT LIKE N'BPLOC:%'
       OR APP_NAME() LIKE N'BPLOC:*%'
       OR CHARINDEX(N',' + CAST(@BranchId AS NVARCHAR(11)) + N',',
                    N',' + SUBSTRING(APP_NAME(), 7, CHARINDEX(N';', APP_NAME() + N';') - 7) + N',') > 0;
GO
/* Rows under a customer / tracker follow the parent's visibility (the parent table is filtered by its own policy). */
CREATE FUNCTION dbo.fn_LocationAccess_Customer(@CustomerId INT)
RETURNS TABLE WITH SCHEMABINDING
AS RETURN
    SELECT 1 AS ok
    WHERE @CustomerId IS NULL OR APP_NAME() NOT LIKE N'BPLOC:%'
       OR EXISTS (SELECT 1 FROM dbo.Customers c WHERE c.CustomerId = @CustomerId);
GO
CREATE FUNCTION dbo.fn_LocationAccess_Tracker(@TrackerId INT)
RETURNS TABLE WITH SCHEMABINDING
AS RETURN
    SELECT 1 AS ok
    WHERE @TrackerId IS NULL OR APP_NAME() NOT LIKE N'BPLOC:%'
       OR EXISTS (SELECT 1 FROM dbo.Trackers t WHERE t.TrackerId = @TrackerId);
GO
CREATE FUNCTION dbo.fn_LocationAccess_Both(@CustomerId INT, @TrackerId INT)
RETURNS TABLE WITH SCHEMABINDING
AS RETURN
    SELECT 1 AS ok
    WHERE APP_NAME() NOT LIKE N'BPLOC:%'
       OR ((@CustomerId IS NULL OR EXISTS (SELECT 1 FROM dbo.Customers c WHERE c.CustomerId = @CustomerId))
       AND (@TrackerId  IS NULL OR EXISTS (SELECT 1 FROM dbo.Trackers  t WHERE t.TrackerId  = @TrackerId)));
GO

/* ---------- stamp new rows ---------- */
IF OBJECT_ID(N'dbo.trg_Customers_Location', N'TR') IS NOT NULL DROP TRIGGER dbo.trg_Customers_Location;
GO
CREATE TRIGGER dbo.trg_Customers_Location ON dbo.Customers AFTER INSERT AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM inserted WHERE BranchId IS NULL) RETURN;
    DECLARE @b INT = dbo.fn_LocationDefault();
    UPDATE c SET BranchId = @b FROM dbo.Customers c JOIN inserted i ON i.CustomerId = c.CustomerId WHERE c.BranchId IS NULL;
END
GO
IF OBJECT_ID(N'dbo.trg_Trackers_Location', N'TR') IS NOT NULL DROP TRIGGER dbo.trg_Trackers_Location;
GO
CREATE TRIGGER dbo.trg_Trackers_Location ON dbo.Trackers AFTER INSERT AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM inserted WHERE BranchId IS NULL) RETURN;
    DECLARE @b INT = dbo.fn_LocationDefault();
    UPDATE t SET BranchId = COALESCE(c.BranchId, @b)
    FROM dbo.Trackers t
    JOIN inserted i ON i.TrackerId = t.TrackerId
    LEFT JOIN dbo.Customers c ON c.CustomerId = t.CustomerId
    WHERE t.BranchId IS NULL;
END
GO

/* ---------- the row-level security policy: Customers + Trackers first, then every table that has a CustomerId / TrackerId column ---------- */
BEGIN TRY
    EXEC (N'CREATE SECURITY POLICY dbo.LocationPolicy
        ADD FILTER PREDICATE dbo.fn_LocationAccess(BranchId) ON dbo.Customers,
        ADD FILTER PREDICATE dbo.fn_LocationAccess(BranchId) ON dbo.Trackers
        WITH (STATE = ON);');
    PRINT N'Location filtering is on for Customers and Trackers (dbo.LocationPolicy).';
END TRY
BEGIN CATCH
    PRINT N'WARNING: the location filter policy was not created (' + ERROR_MESSAGE() + N'). Locations still work for access and new records, but other locations'' rows are not hidden.';
END CATCH
GO

IF EXISTS (SELECT 1 FROM sys.security_policies WHERE name = N'LocationPolicy')
BEGIN
    DECLARE @tbl SYSNAME, @hasC BIT, @hasT BIT, @sql NVARCHAR(MAX);
    DECLARE kids CURSOR LOCAL FAST_FORWARD FOR
        SELECT t.name,
               MAX(CASE WHEN c.name = N'CustomerId' THEN 1 ELSE 0 END),
               MAX(CASE WHEN c.name = N'TrackerId'  THEN 1 ELSE 0 END)
        FROM sys.tables t
        JOIN sys.columns c ON c.object_id = t.object_id AND c.name IN (N'CustomerId', N'TrackerId')
        JOIN sys.types ty ON ty.user_type_id = c.user_type_id AND ty.name = N'int'
        WHERE SCHEMA_NAME(t.schema_id) = N'dbo'
          AND t.is_ms_shipped = 0
          AND t.name NOT IN (N'Customers', N'Trackers', N'UserBranches', N'RoleBranches',
                             -- sales side (leads, opportunities, quotations to be, projects, purchases): filtered in a later step
                             N'Leads', N'SalesOpportunities', N'SalesQuotations', N'SalesReleases', N'Projects', N'PurchaseBills')
        GROUP BY t.name;
    OPEN kids;
    FETCH NEXT FROM kids INTO @tbl, @hasC, @hasT;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @sql = N'ALTER SECURITY POLICY dbo.LocationPolicy ADD FILTER PREDICATE ' +
            CASE WHEN @hasC = 1 AND @hasT = 1 THEN N'dbo.fn_LocationAccess_Both(CustomerId, TrackerId)'
                 WHEN @hasC = 1 THEN N'dbo.fn_LocationAccess_Customer(CustomerId)'
                 ELSE N'dbo.fn_LocationAccess_Tracker(TrackerId)' END
            + N' ON dbo.' + QUOTENAME(@tbl) + N';';
        BEGIN TRY
            EXEC sys.sp_executesql @sql;
        END TRY
        BEGIN CATCH
            PRINT N'NOTE: ' + @tbl + N' is not location-filtered (' + ERROR_MESSAGE() + N').';
        END CATCH
        FETCH NEXT FROM kids INTO @tbl, @hasC, @hasT;
    END
    CLOSE kids; DEALLOCATE kids;
    PRINT N'Location filtering added to the tables under customers / trackers.';
END
GO

/* ---------- tables that hang off a quotation / quotation item / vendor work line / renewal link (no CustomerId or TrackerId column of their own) ---------- */
IF EXISTS (SELECT 1 FROM sys.security_policies WHERE name = N'LocationPolicy')
BEGIN
    IF OBJECT_ID(N'dbo.fn_LocationAccess_Quotation', N'IF') IS NULL AND OBJECT_ID(N'dbo.Quotations', N'U') IS NOT NULL
        EXEC (N'CREATE FUNCTION dbo.fn_LocationAccess_Quotation(@QuotationId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
            SELECT 1 AS ok WHERE @QuotationId IS NULL OR APP_NAME() NOT LIKE N''BPLOC:%''
               OR EXISTS (SELECT 1 FROM dbo.Quotations q WHERE q.QuotationId = @QuotationId);');
    IF OBJECT_ID(N'dbo.fn_LocationAccess_QuotationItem', N'IF') IS NULL AND OBJECT_ID(N'dbo.QuotationItems', N'U') IS NOT NULL
        EXEC (N'CREATE FUNCTION dbo.fn_LocationAccess_QuotationItem(@QuotationItemId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
            SELECT 1 AS ok WHERE @QuotationItemId IS NULL OR APP_NAME() NOT LIKE N''BPLOC:%''
               OR EXISTS (SELECT 1 FROM dbo.QuotationItems qi WHERE qi.QuotationItemId = @QuotationItemId);');
    IF OBJECT_ID(N'dbo.fn_LocationAccess_VendorWork', N'IF') IS NULL AND OBJECT_ID(N'dbo.TrackerVendorWork', N'U') IS NOT NULL
        EXEC (N'CREATE FUNCTION dbo.fn_LocationAccess_VendorWork(@TrackerVendorWorkId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
            SELECT 1 AS ok WHERE @TrackerVendorWorkId IS NULL OR APP_NAME() NOT LIKE N''BPLOC:%''
               OR EXISTS (SELECT 1 FROM dbo.TrackerVendorWork w WHERE w.TrackerVendorWorkId = @TrackerVendorWorkId);');

    DECLARE @pairs TABLE (Tbl SYSNAME, Fn SYSNAME, Col SYSNAME);
    INSERT @pairs VALUES
        (N'QuotationItems',            N'fn_LocationAccess_Quotation',     N'QuotationId'),
        (N'QuotationEmailHistory',     N'fn_LocationAccess_Quotation',     N'QuotationId'),
        (N'QuotationItemBeneficiaries',N'fn_LocationAccess_QuotationItem', N'QuotationItemId'),
        (N'TrackerVendorPayments',     N'fn_LocationAccess_VendorWork',    N'TrackerVendorWorkId'),
        (N'TrackerRenewalLinks',       N'fn_LocationAccess_Tracker',       N'OldTrackerId');
    DECLARE @t SYSNAME, @f SYSNAME, @c SYSNAME, @q NVARCHAR(MAX);
    DECLARE pc CURSOR LOCAL FAST_FORWARD FOR SELECT Tbl, Fn, Col FROM @pairs;
    OPEN pc; FETCH NEXT FROM pc INTO @t, @f, @c;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        IF OBJECT_ID(N'dbo.' + @t, N'U') IS NOT NULL AND COL_LENGTH(N'dbo.' + @t, @c) IS NOT NULL AND OBJECT_ID(N'dbo.' + @f, N'IF') IS NOT NULL
        BEGIN
            SET @q = N'ALTER SECURITY POLICY dbo.LocationPolicy ADD FILTER PREDICATE dbo.' + @f + N'(' + QUOTENAME(@c) + N') ON dbo.' + QUOTENAME(@t) + N';';
            BEGIN TRY EXEC sys.sp_executesql @q; END TRY
            BEGIN CATCH PRINT N'NOTE: ' + @t + N' is not location-filtered (' + ERROR_MESSAGE() + N').'; END CATCH
        END
        FETCH NEXT FROM pc INTO @t, @f, @c;
    END
    CLOSE pc; DEALLOCATE pc;
END
GO
SET NOEXEC OFF;
GO
