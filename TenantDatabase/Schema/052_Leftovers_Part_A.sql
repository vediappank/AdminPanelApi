/* =====================================================================================================
   052 Leftovers part A
     1. a file (PDF / picture) can be attached to any document (EntityDocuments)
     2. activity log on projects: notes + automatic entries (started, task changes, fund requests,
        purchase bills, completed); who did it comes from SESSION_CONTEXT('BP_UserId')
     3. standard cost per service -> purchase price per project task (expected cost)
     4. Profit screen: one line per project task (revenue, expected cost, actual cost) + menu 'profit'
   Safe to run more than once.
   ===================================================================================================== */
SET NOCOUNT ON;
GO

/* ---------- 1. document attachments ---------- */
IF COL_LENGTH(N'dbo.EntityDocuments', N'AttachmentPath') IS NULL
    ALTER TABLE dbo.EntityDocuments ADD AttachmentPath NVARCHAR(400) NULL, AttachmentName NVARCHAR(260) NULL, AttachmentSize INT NULL;
GO
/* Sets (or clears, @Path NULL) the attachment; returns the old stored path so the API can delete that file. */
CREATE OR ALTER PROCEDURE dbo.usp_EntityDocuments_SetAttachment
    @DocumentId INT, @Path NVARCHAR(400) = NULL, @Name NVARCHAR(260) = NULL, @Size INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Old NVARCHAR(400);
    SELECT @Old = AttachmentPath FROM dbo.EntityDocuments WHERE DocumentId = @DocumentId;
    IF @@ROWCOUNT = 0 THROW 50404, 'The document was not found.', 1;
    UPDATE dbo.EntityDocuments
    SET AttachmentPath = @Path, AttachmentName = CASE WHEN @Path IS NULL THEN NULL ELSE @Name END,
        AttachmentSize = CASE WHEN @Path IS NULL THEN NULL ELSE @Size END, ModifiedDate = SYSUTCDATETIME()
    WHERE DocumentId = @DocumentId;
    SELECT @Old AS OldPath;
END
GO
CREATE OR ALTER PROCEDURE dbo.usp_EntityDocuments_GetAttachment @DocumentId INT
AS
    SELECT DocumentId, CustomerId, EmployeeId, AttachmentPath, AttachmentName FROM dbo.EntityDocuments WHERE DocumentId = @DocumentId;
GO
/* Get / List also return the attachment name and size (last, so callers reading by position are unaffected) */
DECLARE @p NVARCHAR(MAX), @i INT, @c INT, @o SYSNAME;
DECLARE objs CURSOR LOCAL FAST_FORWARD FOR SELECT N'dbo.usp_EntityDocuments_Get' UNION ALL SELECT N'dbo.usp_EntityDocuments_List';
OPEN objs; FETCH NEXT FROM objs INTO @o;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @p = OBJECT_DEFINITION(OBJECT_ID(@o));
    IF @p IS NOT NULL AND CHARINDEX(N'd.AttachmentName', @p) = 0
    BEGIN
        SET @p = REPLACE(@p, N'd.EmployeeId, d.EmployeeDependentId   -- script 051',
                             N'd.EmployeeId, d.EmployeeDependentId, d.AttachmentName, d.AttachmentSize   -- scripts 051 / 052');
        SET @i = CHARINDEX(N'PROCEDURE dbo.', @p);
        SET @c = @i - CHARINDEX(N'ETAERC', REVERSE(LEFT(@p, @i - 1))) - 5;
        SET @p = STUFF(@p, @c, @i - @c, N'ALTER ');
        EXEC (@p);
    END
    FETCH NEXT FROM objs INTO @o;
END
CLOSE objs; DEALLOCATE objs;
GO

/* ---------- 3. standard cost per service, purchase price per task ---------- */
IF COL_LENGTH(N'dbo.Services', N'StandardCost') IS NULL
    ALTER TABLE dbo.Services ADD StandardCost DECIMAL(18, 2) NULL;
GO
IF COL_LENGTH(N'dbo.ProjectTasks', N'PurchasePrice') IS NULL
    ALTER TABLE dbo.ProjectTasks ADD PurchasePrice DECIMAL(18, 2) NULL;
GO
/* a new task takes quantity x the service's standard cost as its purchase price (expected cost) */
CREATE OR ALTER TRIGGER dbo.trg_ProjectTasks_DefaultCost ON dbo.ProjectTasks AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE k SET PurchasePrice = i.Quantity * s.StandardCost
    FROM dbo.ProjectTasks k
    INNER JOIN inserted n ON n.ProjectTaskId = k.ProjectTaskId
    INNER JOIN dbo.SalesQuotationItems i ON i.SalesQuotationItemId = k.SalesQuotationItemId
    INNER JOIN dbo.Services s ON s.ServiceId = i.ServiceId
    WHERE k.PurchasePrice IS NULL AND s.StandardCost IS NOT NULL;
END
GO
/* task update: optional purchase price */
DECLARE @p NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_ProjectTasks_Update'));
IF @p IS NOT NULL AND CHARINDEX(N'@SetPurchasePrice', @p) = 0
BEGIN
    SET @p = REPLACE(@p, N'    @Notes NVARCHAR(500) = NULL
AS', N'    @Notes NVARCHAR(500) = NULL,
    @PurchasePrice DECIMAL(18, 2) = NULL,
    @SetPurchasePrice BIT = 0      -- script 052: 1 = save @PurchasePrice (NULL clears it)
AS');
    SET @p = REPLACE(@p, N'        Notes = ISNULL(@Notes, Notes)
    WHERE ProjectTaskId = @ProjectTaskId;', N'        Notes = ISNULL(@Notes, Notes),
        PurchasePrice = CASE WHEN @SetPurchasePrice = 1 THEN @PurchasePrice ELSE PurchasePrice END
    WHERE ProjectTaskId = @ProjectTaskId;');
    IF CHARINDEX(N'@SetPurchasePrice BIT', @p) = 0 OR CHARINDEX(N'PurchasePrice = CASE', @p) = 0
        THROW 50999, '052: usp_ProjectTasks_Update did not have the expected text.', 1;
    DECLARE @i INT = CHARINDEX(N'PROCEDURE dbo.', @p);
    DECLARE @c INT = @i - CHARINDEX(N'ETAERC', REVERSE(LEFT(@p, @i - 1))) - 5;
    SET @p = STUFF(@p, @c, @i - @c, N'ALTER ');
    EXEC (@p);
END
GO
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_ProjectTasks_PurchasePrice')
    ALTER TABLE dbo.ProjectTasks ADD CONSTRAINT CK_ProjectTasks_PurchasePrice CHECK (PurchasePrice IS NULL OR PurchasePrice >= 0);
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_Services_StandardCost')
    ALTER TABLE dbo.Services ADD CONSTRAINT CK_Services_StandardCost CHECK (StandardCost IS NULL OR StandardCost >= 0);
GO
/* project detail: tasks also return their purchase price */
DECLARE @p NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_Projects_GetDetail'));
IF @p IS NOT NULL AND CHARINDEX(N'k.PurchasePrice', @p) = 0
BEGIN
    SET @p = REPLACE(@p, N'SELECT k.ProjectTaskId, k.ProjectId, k.SalesQuotationItemId, k.Title, k.SellingAmount,',
                         N'SELECT k.ProjectTaskId, k.ProjectId, k.SalesQuotationItemId, k.Title, k.SellingAmount, k.PurchasePrice,');
    IF CHARINDEX(N'k.PurchasePrice', @p) = 0 THROW 50999, '052: usp_Projects_GetDetail did not have the expected text.', 1;
    DECLARE @i INT = CHARINDEX(N'PROCEDURE dbo.', @p);
    DECLARE @c INT = @i - CHARINDEX(N'ETAERC', REVERSE(LEFT(@p, @i - 1))) - 5;
    SET @p = STUFF(@p, @c, @i - @c, N'ALTER ');
    EXEC (@p);
END
GO

/* ---------- 2. activity log on projects ---------- */
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_Activities_EntityType'
           AND OBJECT_DEFINITION(object_id) NOT LIKE N'%Project%')
    ALTER TABLE dbo.Activities DROP CONSTRAINT CK_Activities_EntityType;
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_Activities_EntityType')
    ALTER TABLE dbo.Activities ADD CONSTRAINT CK_Activities_EntityType
        CHECK (EntityType IN (N'Enquiry', N'Lead', N'Customer', N'Quotation', N'SaleQuotation', N'Project'));
GO
DECLARE @p NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_Activities_Insert'));
IF @p IS NOT NULL AND CHARINDEX(N'N''Project''', @p) = 0
BEGIN
    SET @p = REPLACE(@p, N'IF @EntityType NOT IN (N''Enquiry'', N''Lead'', N''Customer'', N''Quotation'', N''SaleQuotation'')',
                         N'IF @EntityType NOT IN (N''Enquiry'', N''Lead'', N''Customer'', N''Quotation'', N''SaleQuotation'', N''Project'')');
    SET @p = REPLACE(@p, N'    OR (@EntityType IN (N''Quotation'', N''SaleQuotation'') AND NOT EXISTS (SELECT 1 FROM dbo.fn_QuotationApprovalInfo(@EntityType, @EntityId)))',
                         N'    OR (@EntityType IN (N''Quotation'', N''SaleQuotation'') AND NOT EXISTS (SELECT 1 FROM dbo.fn_QuotationApprovalInfo(@EntityType, @EntityId)))
    OR (@EntityType = N''Project'' AND NOT EXISTS (SELECT 1 FROM dbo.Projects WHERE ProjectId = @EntityId))');
    SET @p = REPLACE(@p, N'            SELECT qi.Label + ISNULL(N'' - '' + qi.CustomerName, N''''), NULL, NULL FROM dbo.fn_QuotationApprovalInfo',
                         N'            SELECT pr.ProjectCode + ISNULL(N'' - '' + pc.CustomerName, N''''), NULL, NULL FROM dbo.Projects pr LEFT JOIN dbo.Customers pc ON pc.CustomerId = pr.CustomerId WHERE a.EntityType = N''Project'' AND pr.ProjectId = a.EntityId
            UNION ALL
            SELECT qi.Label + ISNULL(N'' - '' + qi.CustomerName, N''''), NULL, NULL FROM dbo.fn_QuotationApprovalInfo');
    IF (LEN(@p) - LEN(REPLACE(@p, N'N''Project''', N''))) / LEN(N'N''Project''') < 3
        THROW 50999, '052: usp_Activities_Insert did not have the expected text.', 1;
    DECLARE @i INT = CHARINDEX(N'PROCEDURE dbo.', @p);
    DECLARE @c INT = @i - CHARINDEX(N'ETAERC', REVERSE(LEFT(@p, @i - 1))) - 5;
    SET @p = STUFF(@p, @c, @i - @c, N'ALTER ');
    EXEC (@p);
END
GO
/* one automatic entry; @UserId NULL = the user the API put in SESSION_CONTEXT('BP_UserId') */
CREATE OR ALTER PROCEDURE dbo.usp_Projects_Log @ProjectId INT, @Text NVARCHAR(2000), @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @ProjectId IS NULL OR @Text IS NULL RETURN;
    INSERT dbo.Activities (EntityType, EntityId, ActivityType, Notes, ActivityAt, CreatedBy)
    VALUES (N'Project', @ProjectId, N'System', LEFT(@Text, 2000), SYSUTCDATETIME(),
            ISNULL(@UserId, TRY_CONVERT(INT, SESSION_CONTEXT(N'BP_UserId'))));
END
GO
CREATE OR ALTER TRIGGER dbo.trg_Projects_Log ON dbo.Projects AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    INSERT dbo.Activities (EntityType, EntityId, ActivityType, Notes, ActivityAt, CreatedBy)
    SELECT N'Project', i.ProjectId, N'System',
           CASE WHEN d.ProjectId IS NULL
                THEN N'Project started from the approved quotation (one task per quotation line).'
                ELSE N'Project completed.' END,
           SYSUTCDATETIME(),
           COALESCE(CASE WHEN d.ProjectId IS NULL THEN i.StartedBy ELSE i.CompletedBy END, TRY_CONVERT(INT, SESSION_CONTEXT(N'BP_UserId')))
    FROM inserted i LEFT JOIN deleted d ON d.ProjectId = i.ProjectId
    WHERE d.ProjectId IS NULL
       OR (i.Status = N'Completed' AND ISNULL(d.Status, N'') <> N'Completed');
END
GO
CREATE OR ALTER TRIGGER dbo.trg_ProjectTasks_Log ON dbo.ProjectTasks AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    -- the default cost set on a brand-new task is not a change anyone made: not logged
    IF TRIGGER_NESTLEVEL(OBJECT_ID(N'dbo.trg_ProjectTasks_DefaultCost'), 'AFTER', 'DML') > 0 RETURN;
    DECLARE @U INT = TRY_CONVERT(INT, SESSION_CONTEXT(N'BP_UserId'));
    INSERT dbo.Activities (EntityType, EntityId, ActivityType, Notes, ActivityAt, CreatedBy)
    SELECT N'Project', i.ProjectId, N'System', x.Txt, SYSUTCDATETIME(), @U
    FROM inserted i
    INNER JOIN deleted d ON d.ProjectTaskId = i.ProjectTaskId
    LEFT JOIN dbo.Employees e ON e.EmployeeId = i.AssignedEmployeeId
    CROSS APPLY (
        SELECT CONCAT(N'Task "', i.Title, N'": ', d.Status, NCHAR(32) + NCHAR(8594) + NCHAR(32), i.Status, N'.') AS Txt WHERE i.Status <> d.Status
        UNION ALL
        SELECT CONCAT(N'Task "', i.Title, N'" assigned to ', ISNULL(e.FullName, N'nobody'), N'.')
        WHERE ISNULL(i.AssignedEmployeeId, 0) <> ISNULL(d.AssignedEmployeeId, 0)
        UNION ALL
        SELECT CONCAT(N'Task "', i.Title, N'" purchase price ', ISNULL(FORMAT(d.PurchasePrice, N'N2'), NCHAR(8212)), NCHAR(32) + NCHAR(8594) + NCHAR(32), ISNULL(FORMAT(i.PurchasePrice, N'N2'), NCHAR(8212)), N' AED.')
        WHERE ISNULL(i.PurchasePrice, -1) <> ISNULL(d.PurchasePrice, -1)
    ) x;
END
GO
CREATE OR ALTER TRIGGER dbo.trg_TaskFundRequests_Log ON dbo.TaskFundRequests AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    INSERT dbo.Activities (EntityType, EntityId, ActivityType, Notes, ActivityAt, CreatedBy)
    SELECT N'Project', k.ProjectId, N'System',
           CASE WHEN d.TaskFundRequestId IS NULL
                THEN CONCAT(N'Fund request of ', FORMAT(i.Amount, N'N2'), N' AED raised for "', k.Title, N'"', ISNULL(N': ' + i.Purpose, N''), N'.')
                WHEN i.Status LIKE N'Override%'
                THEN CONCAT(N'Fund request of ', FORMAT(i.Amount, N'N2'), N' AED for "', k.Title, N'": ', i.Status, ISNULL(N' (' + i.OverrideReason + N')', N''), N'.')
                ELSE CONCAT(N'Fund request of ', FORMAT(i.Amount, N'N2'), N' AED for "', k.Title, N'": ', i.Status, ISNULL(N' (' + i.DecisionNote + N')', N''), N'.') END,
           SYSUTCDATETIME(),
           COALESCE(CASE WHEN d.TaskFundRequestId IS NULL THEN i.RequestedBy
                         WHEN i.Status LIKE N'Override%' THEN i.OverrideBy ELSE i.DecidedBy END,
                    TRY_CONVERT(INT, SESSION_CONTEXT(N'BP_UserId')))
    FROM inserted i
    LEFT JOIN deleted d ON d.TaskFundRequestId = i.TaskFundRequestId
    INNER JOIN dbo.ProjectTasks k ON k.ProjectTaskId = i.ProjectTaskId
    WHERE d.TaskFundRequestId IS NULL OR i.Status <> d.Status;
END
GO
CREATE OR ALTER TRIGGER dbo.trg_PurchaseBills_Log ON dbo.PurchaseBills AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    INSERT dbo.Activities (EntityType, EntityId, ActivityType, Notes, ActivityAt, CreatedBy)
    SELECT N'Project', i.ProjectId, N'System',
           CONCAT(N'Purchase bill of ', FORMAT(i.Amount, N'N2'), N' AED booked for "', k.Title, N'"',
                  CASE WHEN i.Unfunded = 1 THEN N' (paid before the customer''s money arrived)' ELSE N'' END, N'.'),
           SYSUTCDATETIME(), COALESCE(i.CreatedBy, TRY_CONVERT(INT, SESSION_CONTEXT(N'BP_UserId')))
    FROM inserted i LEFT JOIN dbo.ProjectTasks k ON k.ProjectTaskId = i.ProjectTaskId
    WHERE i.ProjectId IS NOT NULL;
END
GO

/* ---------- 4. Profit: one line per task, filters on the project start date ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_Profit_Lines
    @From DATE = NULL, @To DATE = NULL, @CustomerId INT = NULL, @ServiceId INT = NULL, @ProjectId INT = NULL, @Status NVARCHAR(12) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT p.ProjectId, p.ProjectCode, p.Status AS ProjectStatus, p.StartedDate, p.CompletedDate,
           p.CustomerId, c.CustomerName, k.ProjectTaskId, k.Title AS TaskTitle, k.Status AS TaskStatus,
           i.ServiceId, ISNULL(s.ServiceName, i.ServiceName) AS ServiceName, i.CategoryName,
           CAST(ISNULL(k.SellingAmount, 0) AS DECIMAL(18, 2)) AS Revenue,
           k.PurchasePrice AS ExpectedCost,
           CAST(ISNULL(b.Cost, 0) AS DECIMAL(18, 2)) AS ActualCost,
           CAST(ISNULL(k.SellingAmount, 0) - ISNULL(b.Cost, 0) AS DECIMAL(18, 2)) AS Profit
    FROM dbo.ProjectTasks k
    INNER JOIN dbo.Projects p ON p.ProjectId = k.ProjectId
    INNER JOIN dbo.Customers c ON c.CustomerId = p.CustomerId
    LEFT JOIN dbo.SalesQuotationItems i ON i.SalesQuotationItemId = k.SalesQuotationItemId
    LEFT JOIN dbo.Services s ON s.ServiceId = i.ServiceId
    OUTER APPLY (SELECT SUM(Amount) AS Cost FROM dbo.PurchaseBills WHERE ProjectTaskId = k.ProjectTaskId) b
    WHERE (@From IS NULL OR CAST(p.StartedDate AS DATE) >= @From)
      AND (@To IS NULL OR CAST(p.StartedDate AS DATE) <= @To)
      AND (@CustomerId IS NULL OR p.CustomerId = @CustomerId)
      AND (@ServiceId IS NULL OR i.ServiceId = @ServiceId)
      AND (@ProjectId IS NULL OR p.ProjectId = @ProjectId)
      AND (@Status IS NULL OR p.Status = @Status)
    ORDER BY p.ProjectId DESC, k.ProjectTaskId;
END
GO
/* menu 'profit' next to Projects; View / Export copied from Projects */
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'profit')
BEGIN
    DECLARE @Parent INT, @App NVARCHAR(30), @Group NVARCHAR(100), @Order INT;
    SELECT TOP (1) @Parent = ParentMenuItemId, @App = ApplicationCode, @Group = MenuGroup, @Order = DisplayOrder
    FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'projects' ORDER BY MenuItemId;
    INSERT dbo.MenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
    VALUES (N'profit', N'Profit', N'trending_up', NULL, 1, ISNULL(@Group, N'Leads & Sales'), N'/profit', ISNULL(@Order, 0) + 1, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
END;
GO
IF OBJECT_ID(N'dbo.RolePermissions', N'U') IS NOT NULL
    INSERT dbo.RolePermissions (RoleId, MenuKey, CanView, CanAdd, CanEdit, CanDelete, CanImport, CanExport)
    SELECT rp.RoleId, N'profit', rp.CanView, 0, 0, 0, 0, rp.CanExport
    FROM dbo.RolePermissions rp
    WHERE LOWER(rp.MenuKey) = N'projects'
      AND NOT EXISTS (SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleId = rp.RoleId AND LOWER(x.MenuKey) = N'profit');
GO
PRINT '052 Leftovers part A: done.';
GO
