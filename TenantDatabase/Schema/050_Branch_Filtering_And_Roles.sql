/* =====================================================================================================================
   050 Branch filtering for the sales side + default roles (Phase 2)
   - Enquiries / Leads: BranchId (default: the branch the user works in; Head Office for website / chat / e-mail).
     Existing rows: Head Office. A lead with a customer follows the customer's branch.
   - Row-level filter (dbo.LocationPolicy) added to enquiries, leads, sales pipeline (sales, services, quotations,
     quotation items, invoices, payments, releases), projects, tasks, purchase bills, fund requests, documents,
     employees (and their documents / salaries).
   - Enquiry / lead save: @BranchId (move it to a branch the user works in; error 50080 otherwise).
   - Roles: Super Admin (everything), Agent (enquiries → quotations), Employee (customers, trackers) when missing.
   Re-runnable.
   ===================================================================================================================== */
SET NOCOUNT ON;
GO

IF COL_LENGTH(N'dbo.Enquiries', N'BranchId') IS NULL
    ALTER TABLE dbo.Enquiries ADD BranchId INT NULL
        CONSTRAINT DF_Enquiries_BranchId DEFAULT (dbo.fn_LocationDefault())
        CONSTRAINT FK_Enquiries_Branches REFERENCES dbo.Branches (BranchId);
IF COL_LENGTH(N'dbo.Leads', N'BranchId') IS NULL
    ALTER TABLE dbo.Leads ADD BranchId INT NULL
        CONSTRAINT DF_Leads_BranchId DEFAULT (dbo.fn_LocationDefault())
        CONSTRAINT FK_Leads_Branches REFERENCES dbo.Branches (BranchId);
GO
DECLARE @ho INT = (SELECT TOP (1) BranchId FROM dbo.Branches WHERE IsHeadOffice = 1 ORDER BY BranchId);
UPDATE dbo.Enquiries SET BranchId = @ho WHERE BranchId IS NULL;
UPDATE l SET BranchId = COALESCE(c.BranchId, @ho) FROM dbo.Leads l LEFT JOIN dbo.Customers c ON c.CustomerId = l.CustomerId WHERE l.BranchId IS NULL;
GO

/* ---------- rebuild dbo.LocationPolicy ----------
   Inside a filter, SQL Server does not apply the filters of the tables the filter reads. So "a contact follows its
   customer" (script 037) did not hide the contacts of another branch's customer. Every rule below therefore reads the
   parent's own branch. The policy is dropped, the functions are rebuilt, and every filter it had is added back,
   with the new ones of this script. */
IF OBJECT_ID(N'dbo.zz_LocationPolicyRebuild', N'U') IS NULL
    CREATE TABLE dbo.zz_LocationPolicyRebuild (Tbl SYSNAME NOT NULL PRIMARY KEY, Expr NVARCHAR(400) NOT NULL);
GO
IF EXISTS (SELECT 1 FROM sys.security_policies WHERE name = N'LocationPolicy')
BEGIN
    DELETE FROM dbo.zz_LocationPolicyRebuild;
    INSERT dbo.zz_LocationPolicyRebuild (Tbl, Expr)
    SELECT OBJECT_NAME(sp.target_object_id),
           SUBSTRING(CAST(sp.predicate_definition AS NVARCHAR(400)), 2, LEN(CAST(sp.predicate_definition AS NVARCHAR(400))) - 2)   -- without the outer ( )
    FROM sys.security_predicates sp JOIN sys.security_policies pol ON pol.object_id = sp.object_id
    WHERE pol.name = N'LocationPolicy' AND sp.predicate_type_desc = N'FILTER'
      AND OBJECT_NAME(sp.target_object_id) NOT IN (N'Customers', N'Trackers');
    DROP SECURITY POLICY dbo.LocationPolicy;
END
GO
IF OBJECT_ID(N'dbo.fn_LocationAccess_LeadId', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_LeadId;
IF OBJECT_ID(N'dbo.fn_LocationAccess_Task', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_Task;
IF OBJECT_ID(N'dbo.fn_LocationAccess_SaleQuotation', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_SaleQuotation;
IF OBJECT_ID(N'dbo.fn_LocationAccess_SaleInvoice', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_SaleInvoice;
IF OBJECT_ID(N'dbo.fn_LocationAccess_Sale', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_Sale;
IF OBJECT_ID(N'dbo.fn_LocationAccess_Project', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_Project;
IF OBJECT_ID(N'dbo.fn_LocationAccess_Lead', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_Lead;
IF OBJECT_ID(N'dbo.fn_LocationAccess_Employee', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_Employee;
IF OBJECT_ID(N'dbo.fn_LocationAccess_Enquiry', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_Enquiry;
IF OBJECT_ID(N'dbo.fn_LocationAccess_QuotationItem', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_QuotationItem;
IF OBJECT_ID(N'dbo.fn_LocationAccess_Quotation', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_Quotation;
IF OBJECT_ID(N'dbo.fn_LocationAccess_VendorWork', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_VendorWork;
IF OBJECT_ID(N'dbo.fn_LocationAccess_Both', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_Both;
IF OBJECT_ID(N'dbo.fn_LocationAccess_Customer', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_Customer;
IF OBJECT_ID(N'dbo.fn_LocationAccess_Tracker', N'IF') IS NOT NULL DROP FUNCTION dbo.fn_LocationAccess_Tracker;
GO
/* A row under a customer: visible when the customer's branch is. */
CREATE FUNCTION dbo.fn_LocationAccess_Customer(@CustomerId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
    SELECT 1 AS ok WHERE @CustomerId IS NULL OR APP_NAME() NOT LIKE N'BPLOC:%'
       OR EXISTS (SELECT 1 FROM dbo.Customers c CROSS APPLY dbo.fn_LocationAccess(c.BranchId) a WHERE c.CustomerId = @CustomerId);
GO
/* A row under a tracker: visible when the tracker's branch is. */
CREATE FUNCTION dbo.fn_LocationAccess_Tracker(@TrackerId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
    SELECT 1 AS ok WHERE @TrackerId IS NULL OR APP_NAME() NOT LIKE N'BPLOC:%'
       OR EXISTS (SELECT 1 FROM dbo.Trackers t CROSS APPLY dbo.fn_LocationAccess(t.BranchId) a WHERE t.TrackerId = @TrackerId);
GO
CREATE FUNCTION dbo.fn_LocationAccess_Both(@CustomerId INT, @TrackerId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
    SELECT 1 AS ok WHERE APP_NAME() NOT LIKE N'BPLOC:%'
       OR (EXISTS (SELECT 1 FROM dbo.fn_LocationAccess_Customer(@CustomerId))
       AND EXISTS (SELECT 1 FROM dbo.fn_LocationAccess_Tracker(@TrackerId)));
GO
CREATE FUNCTION dbo.fn_LocationAccess_Enquiry(@EnquiryId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
    SELECT 1 AS ok WHERE @EnquiryId IS NULL OR APP_NAME() NOT LIKE N'BPLOC:%'
       OR EXISTS (SELECT 1 FROM dbo.Enquiries e CROSS APPLY dbo.fn_LocationAccess(e.BranchId) a WHERE e.EnquiryId = @EnquiryId);
GO
/* A lead with a customer follows the customer; without one, its own branch. */
CREATE FUNCTION dbo.fn_LocationAccess_Lead(@CustomerId INT, @BranchId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
    SELECT 1 AS ok WHERE APP_NAME() NOT LIKE N'BPLOC:%'
       OR (@CustomerId IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.fn_LocationAccess_Customer(@CustomerId)))
       OR (@CustomerId IS NULL AND EXISTS (SELECT 1 FROM dbo.fn_LocationAccess(@BranchId)));
GO
CREATE FUNCTION dbo.fn_LocationAccess_LeadId(@LeadId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
    SELECT 1 AS ok WHERE @LeadId IS NULL OR APP_NAME() NOT LIKE N'BPLOC:%'
       OR EXISTS (SELECT 1 FROM dbo.Leads l CROSS APPLY dbo.fn_LocationAccess_Lead(l.CustomerId, l.BranchId) a WHERE l.LeadId = @LeadId);
GO
CREATE FUNCTION dbo.fn_LocationAccess_Sale(@SalesOpportunityId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
    SELECT 1 AS ok WHERE @SalesOpportunityId IS NULL OR APP_NAME() NOT LIKE N'BPLOC:%'
       OR EXISTS (SELECT 1 FROM dbo.SalesOpportunities s CROSS APPLY dbo.fn_LocationAccess_Both(s.CustomerId, s.TrackerId) a
                  WHERE s.SalesOpportunityId = @SalesOpportunityId);
GO
CREATE FUNCTION dbo.fn_LocationAccess_SaleQuotation(@SalesQuotationId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
    SELECT 1 AS ok WHERE @SalesQuotationId IS NULL OR APP_NAME() NOT LIKE N'BPLOC:%'
       OR EXISTS (SELECT 1 FROM dbo.SalesQuotations q CROSS APPLY dbo.fn_LocationAccess_Sale(q.SalesOpportunityId) a
                  WHERE q.SalesQuotationId = @SalesQuotationId);
GO
CREATE FUNCTION dbo.fn_LocationAccess_SaleInvoice(@SalesInvoiceId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
    SELECT 1 AS ok WHERE @SalesInvoiceId IS NULL OR APP_NAME() NOT LIKE N'BPLOC:%'
       OR EXISTS (SELECT 1 FROM dbo.SalesInvoices i CROSS APPLY dbo.fn_LocationAccess_Sale(i.SalesOpportunityId) a
                  WHERE i.SalesInvoiceId = @SalesInvoiceId);
GO
CREATE FUNCTION dbo.fn_LocationAccess_Project(@ProjectId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
    SELECT 1 AS ok WHERE @ProjectId IS NULL OR APP_NAME() NOT LIKE N'BPLOC:%'
       OR EXISTS (SELECT 1 FROM dbo.Projects p CROSS APPLY dbo.fn_LocationAccess_Both(p.CustomerId, p.TrackerId) a WHERE p.ProjectId = @ProjectId);
GO
CREATE FUNCTION dbo.fn_LocationAccess_Task(@ProjectTaskId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
    SELECT 1 AS ok WHERE @ProjectTaskId IS NULL OR APP_NAME() NOT LIKE N'BPLOC:%'
       OR EXISTS (SELECT 1 FROM dbo.ProjectTasks t CROSS APPLY dbo.fn_LocationAccess_Project(t.ProjectId) a WHERE t.ProjectTaskId = @ProjectTaskId);
GO
CREATE FUNCTION dbo.fn_LocationAccess_Employee(@EmployeeId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
    SELECT 1 AS ok WHERE @EmployeeId IS NULL OR APP_NAME() NOT LIKE N'BPLOC:%'
       OR EXISTS (SELECT 1 FROM dbo.Employees e CROSS APPLY dbo.fn_LocationAccess(e.BranchId) a WHERE e.EmployeeId = @EmployeeId);
GO
IF OBJECT_ID(N'dbo.Quotations', N'U') IS NOT NULL
    EXEC (N'CREATE FUNCTION dbo.fn_LocationAccess_Quotation(@QuotationId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
        SELECT 1 AS ok WHERE @QuotationId IS NULL OR APP_NAME() NOT LIKE N''BPLOC:%''
           OR EXISTS (SELECT 1 FROM dbo.Quotations q CROSS APPLY dbo.fn_LocationAccess_Tracker(q.TrackerId) a WHERE q.QuotationId = @QuotationId);');
GO
IF OBJECT_ID(N'dbo.QuotationItems', N'U') IS NOT NULL
    EXEC (N'CREATE FUNCTION dbo.fn_LocationAccess_QuotationItem(@QuotationItemId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
        SELECT 1 AS ok WHERE @QuotationItemId IS NULL OR APP_NAME() NOT LIKE N''BPLOC:%''
           OR EXISTS (SELECT 1 FROM dbo.QuotationItems qi CROSS APPLY dbo.fn_LocationAccess_Quotation(qi.QuotationId) a WHERE qi.QuotationItemId = @QuotationItemId);');
IF OBJECT_ID(N'dbo.TrackerVendorWork', N'U') IS NOT NULL
    EXEC (N'CREATE FUNCTION dbo.fn_LocationAccess_VendorWork(@TrackerVendorWorkId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
        SELECT 1 AS ok WHERE @TrackerVendorWorkId IS NULL OR APP_NAME() NOT LIKE N''BPLOC:%''
           OR EXISTS (SELECT 1 FROM dbo.TrackerVendorWork w CROSS APPLY dbo.fn_LocationAccess_Tracker(w.TrackerId) a WHERE w.TrackerVendorWorkId = @TrackerVendorWorkId);');
GO

/* the policy again: Customers + Trackers, every filter it had, and the new ones */
IF OBJECT_ID(N'dbo.fn_LocationAccess', N'IF') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM sys.security_policies WHERE name = N'LocationPolicy')
BEGIN TRY
    EXEC (N'CREATE SECURITY POLICY dbo.LocationPolicy
        ADD FILTER PREDICATE dbo.fn_LocationAccess(BranchId) ON dbo.Customers,
        ADD FILTER PREDICATE dbo.fn_LocationAccess(BranchId) ON dbo.Trackers
        WITH (STATE = ON);');
END TRY
BEGIN CATCH
    PRINT N'WARNING: the location filter policy was not created (' + ERROR_MESSAGE() + N').';
END CATCH
GO
IF EXISTS (SELECT 1 FROM sys.security_policies WHERE name = N'LocationPolicy')
BEGIN
    DECLARE @p TABLE (Tbl SYSNAME PRIMARY KEY, Expr NVARCHAR(400));
    INSERT @p (Tbl, Expr) SELECT Tbl, Expr FROM (VALUES
        (N'Enquiries',                N'dbo.fn_LocationAccess(BranchId)'),
        (N'EnquiryServices',          N'dbo.fn_LocationAccess_Enquiry(EnquiryId)'),
        (N'Leads',                    N'dbo.fn_LocationAccess_Lead(CustomerId, BranchId)'),
        (N'LeadServices',             N'dbo.fn_LocationAccess_LeadId(LeadId)'),
        (N'LeadFollowUps',            N'dbo.fn_LocationAccess_LeadId(LeadId)'),
        (N'SalesOpportunities',       N'dbo.fn_LocationAccess_Both(CustomerId, TrackerId)'),
        (N'SalesOpportunityServices', N'dbo.fn_LocationAccess_Sale(SalesOpportunityId)'),
        (N'SalesQuotations',          N'dbo.fn_LocationAccess_Sale(SalesOpportunityId)'),
        (N'SalesQuotationItems',      N'dbo.fn_LocationAccess_SaleQuotation(SalesQuotationId)'),
        (N'SalesInvoices',            N'dbo.fn_LocationAccess_Sale(SalesOpportunityId)'),
        (N'SalesPayments',            N'dbo.fn_LocationAccess_SaleInvoice(SalesInvoiceId)'),
        (N'SalesPaymentAdjustments',  N'dbo.fn_LocationAccess_SaleInvoice(SalesInvoiceId)'),
        (N'SalesReleases',            N'dbo.fn_LocationAccess_Sale(SalesOpportunityId)'),
        (N'Projects',                 N'dbo.fn_LocationAccess_Both(CustomerId, TrackerId)'),
        (N'ProjectTasks',             N'dbo.fn_LocationAccess_Project(ProjectId)'),
        (N'TaskFundRequests',         N'dbo.fn_LocationAccess_Task(ProjectTaskId)'),
        (N'PurchaseBills',            N'dbo.fn_LocationAccess_Project(ProjectId)'),
        (N'EntityDocuments',          N'dbo.fn_LocationAccess_Customer(CustomerId)'),
        (N'Employees',                N'dbo.fn_LocationAccess(BranchId)'),
        (N'EmployeeDocuments',        N'dbo.fn_LocationAccess_Employee(EmployeeId)'),
        (N'EmployeeSalaries',         N'dbo.fn_LocationAccess_Employee(EmployeeId)'),
        -- script 037: rows under a quotation / quotation item / vendor work line / renewal link
        (N'QuotationItems',            N'dbo.fn_LocationAccess_Quotation(QuotationId)'),
        (N'QuotationEmailHistory',     N'dbo.fn_LocationAccess_Quotation(QuotationId)'),
        (N'QuotationItemBeneficiaries',N'dbo.fn_LocationAccess_QuotationItem(QuotationItemId)'),
        (N'TrackerVendorPayments',     N'dbo.fn_LocationAccess_VendorWork(TrackerVendorWorkId)'),
        (N'TrackerRenewalLinks',       N'dbo.fn_LocationAccess_Tracker(OldTrackerId)')
    ) AS s (Tbl, Expr);
    -- script 037: every other table with a CustomerId / TrackerId column follows its customer / tracker
    INSERT @p (Tbl, Expr)
    SELECT t.name,
           CASE WHEN MAX(CASE WHEN c.name = N'CustomerId' THEN 1 ELSE 0 END) = 1 AND MAX(CASE WHEN c.name = N'TrackerId' THEN 1 ELSE 0 END) = 1
                     THEN N'dbo.fn_LocationAccess_Both(CustomerId, TrackerId)'
                WHEN MAX(CASE WHEN c.name = N'CustomerId' THEN 1 ELSE 0 END) = 1 THEN N'dbo.fn_LocationAccess_Customer(CustomerId)'
                ELSE N'dbo.fn_LocationAccess_Tracker(TrackerId)' END
    FROM sys.tables t
    JOIN sys.columns c ON c.object_id = t.object_id AND c.name IN (N'CustomerId', N'TrackerId')
    JOIN sys.types ty ON ty.user_type_id = c.user_type_id AND ty.name = N'int'
    WHERE SCHEMA_NAME(t.schema_id) = N'dbo' AND t.is_ms_shipped = 0
      AND t.name NOT IN (N'Customers', N'Trackers', N'UserBranches', N'RoleBranches')
      AND NOT EXISTS (SELECT 1 FROM @p x WHERE x.Tbl = t.name)
    GROUP BY t.name;
    -- anything else the policy had
    INSERT @p (Tbl, Expr) SELECT r.Tbl, r.Expr FROM dbo.zz_LocationPolicyRebuild r WHERE NOT EXISTS (SELECT 1 FROM @p x WHERE x.Tbl = r.Tbl);

    DECLARE @t SYSNAME, @e NVARCHAR(400), @q NVARCHAR(MAX), @added INT = 0, @failed INT = 0;
    DECLARE pc CURSOR LOCAL FAST_FORWARD FOR SELECT Tbl, Expr FROM @p;
    OPEN pc; FETCH NEXT FROM pc INTO @t, @e;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        IF OBJECT_ID(N'dbo.' + @t, N'U') IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM sys.security_predicates sp WHERE sp.target_object_id = OBJECT_ID(N'dbo.' + @t))
        BEGIN
            SET @q = N'ALTER SECURITY POLICY dbo.LocationPolicy ADD FILTER PREDICATE ' + @e + N' ON dbo.' + QUOTENAME(@t) + N';';
            BEGIN TRY EXEC sys.sp_executesql @q; SET @added += 1; END TRY
            BEGIN CATCH SET @failed += 1; PRINT N'NOTE: ' + @t + N' is not location-filtered (' + ERROR_MESSAGE() + N').'; END CATCH
        END
        FETCH NEXT FROM pc INTO @t, @e;
    END
    CLOSE pc; DEALLOCATE pc;
    PRINT N'Location filters: ' + CAST(@added + 2 AS NVARCHAR(10)) + N' tables.';
    IF @failed = 0 DROP TABLE dbo.zz_LocationPolicyRebuild;   -- kept for a look when a filter could not be added
END
GO

/* ---------- default roles (only when missing; never changes an existing role) ---------- */
DECLARE @roles TABLE (RoleName NVARCHAR(100), Description NVARCHAR(250));
INSERT @roles VALUES
    (N'Super Admin', N'Every screen and action. Give the user "All branches" to see every branch.'),
    (N'Agent',       N'Enquiries, leads, sales pipeline, quotations and follow-ups; customers to look up.'),
    (N'Employee',    N'Customers to look up; trackers to work on; reminders.');
DECLARE @new TABLE (RoleId INT, RoleName NVARCHAR(100));
INSERT dbo.Roles (RoleName, Description, IsActive, CreatedDate)
OUTPUT INSERTED.RoleId, INSERTED.RoleName INTO @new
SELECT r.RoleName, r.Description, 1, SYSUTCDATETIME() FROM @roles r
WHERE NOT EXISTS (SELECT 1 FROM dbo.Roles x WHERE x.RoleName = r.RoleName);

DECLARE @perm TABLE (RoleName NVARCHAR(100), MenuKey NVARCHAR(100), V BIT, A BIT, E BIT, D BIT);
INSERT @perm SELECT N'Super Admin', m.MenuKey, 1, 1, 1, 1 FROM dbo.MenuItems m WHERE m.IsActive = 1;
INSERT @perm VALUES
    (N'Agent', N'dashboard', 1, 0, 0, 0), (N'Agent', N'leads-sales', 1, 0, 0, 0),
    (N'Agent', N'enquiries', 1, 1, 1, 0), (N'Agent', N'enquiry-services', 1, 1, 1, 1),
    (N'Agent', N'leads', 1, 1, 1, 0), (N'Agent', N'lead-services', 1, 1, 1, 1), (N'Agent', N'lead-follow-ups', 1, 1, 1, 0),
    (N'Agent', N'sales-pipeline', 1, 1, 1, 0), (N'Agent', N'sales', 1, 1, 1, 0), (N'Agent', N'sales-services', 1, 1, 1, 1),
    (N'Agent', N'sale-quotations', 1, 1, 1, 0), (N'Agent', N'follow-ups', 1, 1, 1, 0),
    (N'Agent', N'customer-management', 1, 0, 0, 0), (N'Agent', N'customers', 1, 0, 0, 0),
    (N'Employee', N'dashboard', 1, 0, 0, 0), (N'Employee', N'customer-management', 1, 0, 0, 0), (N'Employee', N'customers', 1, 0, 0, 0),
    (N'Employee', N'renewal-management', 1, 0, 0, 0), (N'Employee', N'trackers', 1, 0, 1, 0),
    (N'Employee', N'notifications', 1, 0, 0, 0), (N'Employee', N'follow-ups', 1, 1, 1, 0);

INSERT dbo.RolePermissions (RoleId, MenuKey, CanView, CanAdd, CanEdit, CanDelete, CanImport, CanExport)
SELECT r.RoleId, p.MenuKey, p.V, p.A, p.E, p.D, 0, p.V
FROM @perm p
JOIN @new r ON r.RoleName = p.RoleName                      -- only roles this run created: an existing role is never changed
JOIN dbo.MenuItems m ON m.MenuKey = p.MenuKey
WHERE NOT EXISTS (SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleId = r.RoleId AND x.MenuKey = p.MenuKey);
GO

CREATE OR ALTER PROCEDURE dbo.usp_Enquiries_GetById
    @Id int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        EnquiryId,
        EnquiryCode,
        Name,
        Mobile,
        Email,
        EnquirySource,
        EnquirySubSource,
        AssignedEmployeeId,
        EnquiryStatus,
        FollowUpAt,
        Notes,
        WhatsApp,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        ConvertedLeadId,
        EnquiryDate,
        CreatedDate,
        ModifiedDate,
        BranchId,
        (SELECT b.Name FROM dbo.Branches b WHERE b.BranchId = dbo.Enquiries.BranchId) AS BranchName   -- script 050
    FROM dbo.Enquiries
    WHERE EnquiryId = @Id;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Enquiries_GetPaged
    @PageNumber int = 1,
    @PageSize int = 25
AS
BEGIN
    SET NOCOUNT ON;
    IF @PageNumber < 1 SET @PageNumber = 1;
    IF @PageSize < 1 SET @PageSize = 25;
    IF @PageSize > 200 SET @PageSize = 200;

    SELECT COUNT(1) AS TotalCount FROM dbo.Enquiries;

    SELECT
        EnquiryId,
        EnquiryCode,
        Name,
        Mobile,
        Email,
        EnquirySource,
        EnquirySubSource,
        AssignedEmployeeId,
        EnquiryStatus,
        FollowUpAt,
        Notes,
        WhatsApp,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        ConvertedLeadId,
        EnquiryDate,
        CreatedDate,
        ModifiedDate,
        BranchId,
        (SELECT b.Name FROM dbo.Branches b WHERE b.BranchId = dbo.Enquiries.BranchId) AS BranchName   -- script 050
    FROM dbo.Enquiries
    ORDER BY EnquiryId DESC
    OFFSET (@PageNumber - 1) * @PageSize ROWS
    FETCH NEXT @PageSize ROWS ONLY;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Enquiries_Insert
    @Name nvarchar(200),
    @Mobile nvarchar(20),
    @Email nvarchar(150) = NULL,
    @EnquirySource nvarchar(30),
    @EnquirySubSource nvarchar(50) = NULL,
    @AssignedEmployeeId int = NULL,
    @EnquiryStatus nvarchar(30) = N'New',
    @FollowUpAt datetime2(7) = NULL,
    @Notes nvarchar(1000) = NULL,
    @WhatsApp nvarchar(20) = NULL,
    @Priority nvarchar(10) = NULL,
    @Tags nvarchar(400) = NULL,
    @PotentialRevenue decimal(18,2) = NULL,
    @ReferredByCustomerId int = NULL,
    @ReferredByName nvarchar(150) = NULL,
    @ReferredByMobile nvarchar(20) = NULL,
    @BranchId int = NULL      -- script 050: move it to a branch the user works in
AS
BEGIN
    SET NOCOUNT ON;
    IF @BranchId IS NOT NULL AND (NOT EXISTS (SELECT 1 FROM dbo.Branches WHERE BranchId = @BranchId AND IsActive = 1)
                              OR NOT EXISTS (SELECT 1 FROM dbo.fn_LocationAccess(@BranchId)))
        THROW 50080, 'Choose an active branch you work in.', 1;
    INSERT INTO dbo.Enquiries
    (
        Name,
        Mobile,
        Email,
        EnquirySource,
        EnquirySubSource,
        AssignedEmployeeId,
        EnquiryStatus,
        FollowUpAt,
        Notes,
        WhatsApp,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile
    )
    VALUES
    (
        @Name,
        @Mobile,
        @Email,
        @EnquirySource,
        @EnquirySubSource,
        @AssignedEmployeeId,
        @EnquiryStatus,
        @FollowUpAt,
        @Notes,
        @WhatsApp,
        @Priority,
        @Tags,
        @PotentialRevenue,
        @ReferredByCustomerId,
        @ReferredByName,
        @ReferredByMobile
    );

    DECLARE @NewId int = CONVERT(int, SCOPE_IDENTITY());
    IF @BranchId IS NOT NULL UPDATE dbo.Enquiries SET BranchId = @BranchId WHERE EnquiryId = @NewId;
    UPDATE dbo.Enquiries SET EnquiryCode = N'ENQ-' + RIGHT(N'0000' + CAST(EnquiryId AS nvarchar(10)), 4) WHERE EnquiryId = @NewId;

    SELECT
        EnquiryId,
        EnquiryCode,
        Name,
        Mobile,
        Email,
        EnquirySource,
        EnquirySubSource,
        AssignedEmployeeId,
        EnquiryStatus,
        FollowUpAt,
        Notes,
        WhatsApp,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        ConvertedLeadId,
        EnquiryDate,
        CreatedDate,
        ModifiedDate,
        BranchId,
        (SELECT b.Name FROM dbo.Branches b WHERE b.BranchId = dbo.Enquiries.BranchId) AS BranchName   -- script 050
    FROM dbo.Enquiries
    WHERE EnquiryId = @NewId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Enquiries_Update
    @Id int,
    @Name nvarchar(200),
    @Mobile nvarchar(20),
    @Email nvarchar(150) = NULL,
    @EnquirySource nvarchar(30),
    @EnquirySubSource nvarchar(50) = NULL,
    @AssignedEmployeeId int = NULL,
    @EnquiryStatus nvarchar(30) = N'New',
    @FollowUpAt datetime2(7) = NULL,
    @Notes nvarchar(1000) = NULL,
    @WhatsApp nvarchar(20) = NULL,
    @Priority nvarchar(10) = NULL,
    @Tags nvarchar(400) = NULL,
    @PotentialRevenue decimal(18,2) = NULL,
    @ReferredByCustomerId int = NULL,
    @ReferredByName nvarchar(150) = NULL,
    @ReferredByMobile nvarchar(20) = NULL,
    @BranchId int = NULL      -- script 050: move it to a branch the user works in
AS
BEGIN
    SET NOCOUNT ON;
    IF @BranchId IS NOT NULL AND (NOT EXISTS (SELECT 1 FROM dbo.Branches WHERE BranchId = @BranchId AND IsActive = 1)
                              OR NOT EXISTS (SELECT 1 FROM dbo.fn_LocationAccess(@BranchId)))
        THROW 50080, 'Choose an active branch you work in.', 1;
    UPDATE dbo.Enquiries
    SET
        Name = @Name,
        Mobile = @Mobile,
        Email = @Email,
        EnquirySource = @EnquirySource,
        EnquirySubSource = @EnquirySubSource,
        AssignedEmployeeId = @AssignedEmployeeId,
        EnquiryStatus = @EnquiryStatus,
        FollowUpAt = @FollowUpAt,
        Notes = @Notes,
        WhatsApp = @WhatsApp,
        Priority = @Priority,
        Tags = @Tags,
        PotentialRevenue = @PotentialRevenue,
        ReferredByCustomerId = @ReferredByCustomerId,
        ReferredByName = @ReferredByName,
        ReferredByMobile = @ReferredByMobile,
        ModifiedDate = SYSUTCDATETIME()
    WHERE EnquiryId = @Id;
    IF @BranchId IS NOT NULL UPDATE dbo.Enquiries SET BranchId = @BranchId WHERE EnquiryId = @Id;

    SELECT
        EnquiryId,
        EnquiryCode,
        Name,
        Mobile,
        Email,
        EnquirySource,
        EnquirySubSource,
        AssignedEmployeeId,
        EnquiryStatus,
        FollowUpAt,
        Notes,
        WhatsApp,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        ConvertedLeadId,
        EnquiryDate,
        CreatedDate,
        ModifiedDate,
        BranchId,
        (SELECT b.Name FROM dbo.Branches b WHERE b.BranchId = dbo.Enquiries.BranchId) AS BranchName   -- script 050
    FROM dbo.Enquiries
    WHERE EnquiryId = @Id;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Leads_GetById
    @Id int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        LeadId,
        LeadCode,
        CustomerId,
        CompanyName,
        ContactPerson,
        Mobile,
        WhatsApp,
        Email,
        CompanyLocation,
        LeadSource,
        LeadSourceOther,
        AssignedEmployeeId,
        LeadStatus,
        Remarks,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        NextFollowUpAt,
        CustomerResponse,
        LostReason,
        LeadDate,
        CreatedDate,
        ModifiedDate,
        BranchId,
        (SELECT b.Name FROM dbo.Branches b WHERE b.BranchId = dbo.Leads.BranchId) AS BranchName   -- script 050
    FROM dbo.Leads
    WHERE LeadId = @Id;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Leads_GetPaged
    @PageNumber int = 1,
    @PageSize int = 25
AS
BEGIN
    SET NOCOUNT ON;
    IF @PageNumber < 1 SET @PageNumber = 1;
    IF @PageSize < 1 SET @PageSize = 25;
    IF @PageSize > 200 SET @PageSize = 200;

    SELECT COUNT(1) AS TotalCount FROM dbo.Leads;

    SELECT
        LeadId,
        LeadCode,
        CustomerId,
        CompanyName,
        ContactPerson,
        Mobile,
        WhatsApp,
        Email,
        CompanyLocation,
        LeadSource,
        LeadSourceOther,
        AssignedEmployeeId,
        LeadStatus,
        Remarks,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        NextFollowUpAt,
        CustomerResponse,
        LostReason,
        LeadDate,
        CreatedDate,
        ModifiedDate,
        BranchId,
        (SELECT b.Name FROM dbo.Branches b WHERE b.BranchId = dbo.Leads.BranchId) AS BranchName   -- script 050
    FROM dbo.Leads
    ORDER BY LeadId DESC
    OFFSET (@PageNumber - 1) * @PageSize ROWS
    FETCH NEXT @PageSize ROWS ONLY;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Leads_Insert
    @CustomerId int = NULL,
    @CompanyName nvarchar(200),
    @ContactPerson nvarchar(150) = NULL,
    @Mobile nvarchar(20),
    @WhatsApp nvarchar(20) = NULL,
    @Email nvarchar(150) = NULL,
    @CompanyLocation nvarchar(100) = NULL,
    @LeadSource nvarchar(30),
    @LeadSourceOther nvarchar(100) = NULL,
    @AssignedEmployeeId int,
    @LeadStatus nvarchar(40) = N'New',
    @Remarks nvarchar(1000) = NULL,
    @NextFollowUpAt datetime2(7) = NULL,
    @CustomerResponse nvarchar(500) = NULL,
    @LostReason nvarchar(500) = NULL,
    @Priority nvarchar(10) = NULL,
    @Tags nvarchar(400) = NULL,
    @PotentialRevenue decimal(18,2) = NULL,
    @ReferredByCustomerId int = NULL,
    @ReferredByName nvarchar(150) = NULL,
    @ReferredByMobile nvarchar(20) = NULL,
    @BranchId int = NULL      -- script 050: move it to a branch the user works in
AS
BEGIN
    SET NOCOUNT ON;
    IF @BranchId IS NOT NULL AND (NOT EXISTS (SELECT 1 FROM dbo.Branches WHERE BranchId = @BranchId AND IsActive = 1)
                              OR NOT EXISTS (SELECT 1 FROM dbo.fn_LocationAccess(@BranchId)))
        THROW 50080, 'Choose an active branch you work in.', 1;
    INSERT INTO dbo.Leads
    (
        CustomerId,
        CompanyName,
        ContactPerson,
        Mobile,
        WhatsApp,
        Email,
        CompanyLocation,
        LeadSource,
        LeadSourceOther,
        AssignedEmployeeId,
        LeadStatus,
        Remarks,
        NextFollowUpAt,
        CustomerResponse,
        LostReason,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile
    )
    VALUES
    (
        @CustomerId,
        @CompanyName,
        @ContactPerson,
        @Mobile,
        @WhatsApp,
        @Email,
        @CompanyLocation,
        @LeadSource,
        @LeadSourceOther,
        @AssignedEmployeeId,
        @LeadStatus,
        @Remarks,
        @NextFollowUpAt,
        @CustomerResponse,
        @LostReason,
        @Priority,
        @Tags,
        @PotentialRevenue,
        @ReferredByCustomerId,
        @ReferredByName,
        @ReferredByMobile
    );

    DECLARE @NewId int = CONVERT(int, SCOPE_IDENTITY());
    IF @BranchId IS NOT NULL UPDATE dbo.Leads SET BranchId = @BranchId WHERE LeadId = @NewId;
    UPDATE dbo.Leads SET LeadCode = N'LD-' + RIGHT(N'0000' + CAST(LeadId AS nvarchar(10)), 4) WHERE LeadId = @NewId;

    SELECT
        LeadId,
        LeadCode,
        CustomerId,
        CompanyName,
        ContactPerson,
        Mobile,
        WhatsApp,
        Email,
        CompanyLocation,
        LeadSource,
        LeadSourceOther,
        AssignedEmployeeId,
        LeadStatus,
        Remarks,
        NextFollowUpAt,
        CustomerResponse,
        LostReason,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        LeadDate,
        CreatedDate,
        ModifiedDate,
        BranchId,
        (SELECT b.Name FROM dbo.Branches b WHERE b.BranchId = dbo.Leads.BranchId) AS BranchName   -- script 050
    FROM dbo.Leads
    WHERE LeadId = @NewId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Leads_Update
    @Id int,
    @CustomerId int = NULL,
    @CompanyName nvarchar(200),
    @ContactPerson nvarchar(150) = NULL,
    @Mobile nvarchar(20),
    @WhatsApp nvarchar(20) = NULL,
    @Email nvarchar(150) = NULL,
    @CompanyLocation nvarchar(100) = NULL,
    @LeadSource nvarchar(30),
    @LeadSourceOther nvarchar(100) = NULL,
    @AssignedEmployeeId int,
    @LeadStatus nvarchar(40) = N'New',
    @Remarks nvarchar(1000) = NULL,
    @NextFollowUpAt datetime2(7) = NULL,
    @CustomerResponse nvarchar(500) = NULL,
    @LostReason nvarchar(500) = NULL,
    @Priority nvarchar(10) = NULL,
    @Tags nvarchar(400) = NULL,
    @PotentialRevenue decimal(18,2) = NULL,
    @ReferredByCustomerId int = NULL,
    @ReferredByName nvarchar(150) = NULL,
    @ReferredByMobile nvarchar(20) = NULL,
    @BranchId int = NULL      -- script 050: move it to a branch the user works in
AS
BEGIN
    SET NOCOUNT ON;
    IF @BranchId IS NOT NULL AND (NOT EXISTS (SELECT 1 FROM dbo.Branches WHERE BranchId = @BranchId AND IsActive = 1)
                              OR NOT EXISTS (SELECT 1 FROM dbo.fn_LocationAccess(@BranchId)))
        THROW 50080, 'Choose an active branch you work in.', 1;
    UPDATE dbo.Leads
    SET
        CustomerId = @CustomerId,
        CompanyName = @CompanyName,
        ContactPerson = @ContactPerson,
        Mobile = @Mobile,
        WhatsApp = @WhatsApp,
        Email = @Email,
        CompanyLocation = @CompanyLocation,
        LeadSource = @LeadSource,
        LeadSourceOther = @LeadSourceOther,
        AssignedEmployeeId = @AssignedEmployeeId,
        LeadStatus = @LeadStatus,
        Remarks = @Remarks,
        NextFollowUpAt = @NextFollowUpAt,
        CustomerResponse = @CustomerResponse,
        LostReason = @LostReason,
        Priority = @Priority,
        Tags = @Tags,
        PotentialRevenue = @PotentialRevenue,
        ReferredByCustomerId = @ReferredByCustomerId,
        ReferredByName = @ReferredByName,
        ReferredByMobile = @ReferredByMobile,
        ModifiedDate = SYSUTCDATETIME()
    WHERE LeadId = @Id;
    IF @BranchId IS NOT NULL UPDATE dbo.Leads SET BranchId = @BranchId WHERE LeadId = @Id;

    SELECT
        LeadId,
        LeadCode,
        CustomerId,
        CompanyName,
        ContactPerson,
        Mobile,
        WhatsApp,
        Email,
        CompanyLocation,
        LeadSource,
        LeadSourceOther,
        AssignedEmployeeId,
        LeadStatus,
        Remarks,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        NextFollowUpAt,
        CustomerResponse,
        LostReason,
        LeadDate,
        CreatedDate,
        ModifiedDate,
        BranchId,
        (SELECT b.Name FROM dbo.Branches b WHERE b.BranchId = dbo.Leads.BranchId) AS BranchName   -- script 050
    FROM dbo.Leads
    WHERE LeadId = @Id;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Enquiries_ConvertToLead
    @EnquiryId INT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Name NVARCHAR(200), @Mobile NVARCHAR(20), @Email NVARCHAR(150),
            @Source NVARCHAR(30), @SubSource NVARCHAR(50), @Employee INT, @Existing INT,
            @LeadSource NVARCHAR(30), @LeadSourceOther NVARCHAR(100),
            @WhatsApp NVARCHAR(20), @Priority NVARCHAR(10), @Tags NVARCHAR(400), @PotentialRevenue DECIMAL(18,2),
            @RefCustomer INT, @RefName NVARCHAR(150), @RefMobile NVARCHAR(20);

    SELECT @Existing = ConvertedLeadId FROM dbo.Enquiries WHERE EnquiryId = @EnquiryId;
    IF @Existing IS NOT NULL
    BEGIN   -- already converted: hand back the same lead, never create a second one
        SELECT LeadId, LeadCode FROM dbo.Leads WHERE LeadId = @Existing;
        RETURN;
    END;

    SELECT @Name = Name, @Mobile = Mobile, @Email = Email, @Source = EnquirySource,
           @SubSource = EnquirySubSource, @Employee = AssignedEmployeeId,
           @WhatsApp = WhatsApp, @Priority = Priority, @Tags = Tags, @PotentialRevenue = PotentialRevenue,
           @RefCustomer = ReferredByCustomerId, @RefName = ReferredByName, @RefMobile = ReferredByMobile
    FROM dbo.Enquiries WHERE EnquiryId = @EnquiryId;
    IF @Name IS NULL THROW 50020, 'The enquiry was not found.', 1;
    IF @Employee IS NULL THROW 50022, 'Assign an employee to this enquiry before converting it to a lead.', 1;

    SELECT @LeadSource = CASE
            WHEN @Source = N'WebsiteFormEnquiry' THEN N'Website'
            WHEN @Source = N'WebsiteChatEnquiry' THEN N'Website'
            WHEN @Source = N'SocialMedia' THEN N'Social Media'
            WHEN @Source = N'DirectWalkIn' AND @SubSource = N'Referral' THEN N'Referral'
            WHEN @Source = N'DirectWalkIn' AND @SubSource = N'WalkIn' THEN N'Walk-in Customer'
            ELSE N'Other'
        END,
        @LeadSourceOther = CASE
            WHEN @Source = N'DirectWalkIn' AND @SubSource = N'DirectCall' THEN N'Direct Call'
            WHEN @Source NOT IN (N'WebsiteFormEnquiry', N'WebsiteChatEnquiry', N'SocialMedia') AND @SubSource IS NULL THEN @Source
            ELSE NULL
        END;

    BEGIN TRANSACTION;
        INSERT dbo.Leads (CompanyName, Mobile, WhatsApp, Email, LeadSource, LeadSourceOther, AssignedEmployeeId, LeadStatus, Priority, Tags, PotentialRevenue, ReferredByCustomerId, ReferredByName, ReferredByMobile)
        VALUES (@Name, @Mobile, @WhatsApp, @Email, @LeadSource, @LeadSourceOther, @Employee, N'New', @Priority, @Tags, @PotentialRevenue, @RefCustomer, @RefName, @RefMobile);
        DECLARE @NewId INT = CONVERT(INT, SCOPE_IDENTITY());
        UPDATE dbo.Leads SET LeadCode = N'LD-' + RIGHT(N'0000' + CAST(@NewId AS NVARCHAR(10)), 4) WHERE LeadId = @NewId;
        INSERT dbo.LeadServices (LeadId, ServiceId)
            SELECT @NewId, ServiceId FROM dbo.EnquiryServices WHERE EnquiryId = @EnquiryId;
        UPDATE dbo.Leads SET BranchId = (SELECT BranchId FROM dbo.Enquiries WHERE EnquiryId = @EnquiryId) WHERE LeadId = @NewId;   -- script 050: the lead keeps the enquiry's branch
        UPDATE dbo.Enquiries SET EnquiryStatus = N'Converted to Lead', ConvertedLeadId = @NewId, ModifiedDate = SYSUTCDATETIME() WHERE EnquiryId = @EnquiryId;
    COMMIT TRANSACTION;

    SELECT LeadId, LeadCode FROM dbo.Leads WHERE LeadId = @NewId;
END
GO

PRINT N'050 Branch filtering and default roles: done.';
GO
