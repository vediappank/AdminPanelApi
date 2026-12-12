/* =====================================================================================================
   Missing Business Panel menus - SuperAdminPanel.dbo.TenantMenuItems (safe to run again)
   RUN THIS ON SuperAdminPanel. Picked it up once (TenantMenuItems_Schema_And_Import.sql, 9 Oct) and only
   "Reminders" was added afterwards (Messaging_SuperAdminPanel.sql). Every Business Panel menu added since
   then - Leads & Sales, Sale Quotations, Sales Pipeline, Accounts, Sales Dashboard, Projects, Portal
   Tickets, Customer Feedback, Employee Documents/Salaries, Vendors (+3), Service Document Checklist -
   was missing from this catalogue. Until a menu is in this table, Control Center > Manage menus can never
   turn it on for a tenant, and saving menus there turns it OFF in the tenant's own database (because it is
   never in the "wanted" set). That is why Sales Dashboard (and the others) would not show even though the
   tenant's own database has the menu and its page exists in the Business Panel.
   NOT included: lead-follow-ups, lead-services, sales-services - 024_Sales_Pipeline_Menu.sql retired these
   in favour of Sales Pipeline, so they are deliberately left out of the catalogue.
   After running this: open Control Center > the tenant > Manage menus, tick the new ones (or "Select all"),
   Save. Existing tenants only pick up a newly-ticked menu once its row exists in their own database, which
   the numbered schema scripts (022-026) already add automatically at the next Admin API start.
   ===================================================================================================== */
SET NOCOUNT ON;
GO

/* ---------- Leads & Sales (parent) and its children ---------- */
IF OBJECT_ID(N'dbo.TenantMenuItems', N'U') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'leads-sales')
BEGIN
    DECLARE @App NVARCHAR(30), @Max INT;
    SELECT TOP (1) @App = ApplicationCode FROM dbo.TenantMenuItems WHERE MenuKey = N'customers' ORDER BY MenuItemId;
    SELECT @Max = ISNULL(MAX(DisplayOrder), 0) FROM dbo.TenantMenuItems;
    INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
    VALUES (N'leads-sales', N'Leads & Sales', N'people_alt', NULL, 1, N'Leads & Sales', NULL, @Max + 1, ISNULL(@App, N'TRACKER'), 0, NULL, SYSUTCDATETIME());
    PRINT N'Catalogue: added leads-sales (Leads & Sales group).';
END
GO

IF OBJECT_ID(N'dbo.TenantMenuItems', N'U') IS NOT NULL
BEGIN
    DECLARE @Parent INT, @App NVARCHAR(30);
    SELECT @Parent = MenuItemId FROM dbo.TenantMenuItems WHERE MenuKey = N'leads-sales';
    SELECT TOP (1) @App = ApplicationCode FROM dbo.TenantMenuItems WHERE MenuKey = N'customers' ORDER BY MenuItemId;

    IF @Parent IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'leads')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'leads', N'Leads', N'people_alt', NULL, 1, N'Leads & Sales', N'/leads', 1, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());

    IF @Parent IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'sales')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'sales', N'Sales', N'shopping_cart', NULL, 1, N'Leads & Sales', N'/sales', 2, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());

    IF @Parent IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'sales-pipeline')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'sales-pipeline', N'Sales Pipeline', N'shopping_cart', NULL, 1, N'Leads & Sales', N'/sales-pipeline', 3, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());

    IF @Parent IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'sale-quotations')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'sale-quotations', N'Sale Quotations', N'receipt_long', NULL, 1, N'Leads & Sales', N'/sale-quotations', 4, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());

    IF @Parent IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'sales-accounts')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'sales-accounts', N'Accounts', N'account_balance_wallet', NULL, 1, N'Leads & Sales', N'/sales-accounts', 5, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());

    IF @Parent IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'projects')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'projects', N'Projects', N'assignment', NULL, 1, N'Leads & Sales', N'/projects', 6, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());

    PRINT N'Catalogue: leads / sales / sales-pipeline / sale-quotations / sales-accounts / projects checked.';
END
GO

/* ---------- Sales Dashboard (next to the Management dashboard, not inside Leads & Sales) ---------- */
IF OBJECT_ID(N'dbo.TenantMenuItems', N'U') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'sales-dashboard')
BEGIN
    DECLARE @App NVARCHAR(30), @Parent INT, @Group NVARCHAR(100), @Order INT;
    SELECT TOP (1) @App = ApplicationCode, @Parent = ParentMenuItemId, @Group = MenuGroup, @Order = DisplayOrder
    FROM dbo.TenantMenuItems WHERE MenuKey = N'dashboard' ORDER BY MenuItemId;
    INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
    VALUES (N'sales-dashboard', N'Sales Dashboard', N'trending_up', NULL, 1, @Group, N'/sales-dashboard', ISNULL(@Order, 0) + 1, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
    PRINT N'Catalogue: added sales-dashboard.';
END
GO

/* ---------- Portal Tickets and Customer Feedback (next to Customers) ---------- */
IF OBJECT_ID(N'dbo.TenantMenuItems', N'U') IS NOT NULL
BEGIN
    DECLARE @App NVARCHAR(30), @Parent INT, @Group NVARCHAR(100), @Order INT;
    SELECT TOP (1) @App = ApplicationCode, @Parent = ParentMenuItemId, @Group = MenuGroup, @Order = DisplayOrder
    FROM dbo.TenantMenuItems WHERE MenuKey = N'customers' ORDER BY MenuItemId;

    IF NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'portal-tickets')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'portal-tickets', N'Portal Tickets', N'message', NULL, 1, @Group, N'/portal-tickets', ISNULL(@Order, 0) + 1, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());

    IF NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'customer-feedback')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'customer-feedback', N'Customer Feedback', N'star', NULL, 1, @Group, N'/customer-feedback', ISNULL(@Order, 0) + 2, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());

    PRINT N'Catalogue: portal-tickets / customer-feedback checked.';
END
GO

/* ---------- Employee Documents, Employee Salaries, Service Document Checklist (next to Employees) ---------- */
IF OBJECT_ID(N'dbo.TenantMenuItems', N'U') IS NOT NULL
BEGIN
    DECLARE @App NVARCHAR(30), @Parent INT, @Group NVARCHAR(100), @Order INT;
    SELECT TOP (1) @App = ApplicationCode, @Parent = ParentMenuItemId, @Group = MenuGroup, @Order = DisplayOrder
    FROM dbo.TenantMenuItems WHERE MenuKey = N'employees' ORDER BY MenuItemId;

    IF NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'employee-documents')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'employee-documents', N'Employee Documents', N'folder', NULL, 1, @Group, N'/employee-documents', ISNULL(@Order, 0) + 1, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());

    IF NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'employee-salaries')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'employee-salaries', N'Employee Salaries', N'coin', NULL, 1, @Group, N'/employee-salaries', ISNULL(@Order, 0) + 2, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());

    -- Route matches the fix in AdminPanelApi/TenantDatabase/Schema/021_Employee_Vendor_Masters.sql (the page is
    -- /service-checklist-items; /service-checklist did not match any Business Panel page or the Masters screen).
    IF NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'service-checklist')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'service-checklist', N'Service Document Checklist', N'checklist', NULL, 1, @Group, N'/service-checklist-items', ISNULL(@Order, 0) + 3, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
    ELSE
        UPDATE dbo.TenantMenuItems SET Route = N'/service-checklist-items' WHERE MenuKey = N'service-checklist' AND Route = N'/service-checklist';

    PRINT N'Catalogue: employee-documents / employee-salaries / service-checklist checked.';
END
GO

/* ---------- Vendors (its own top-level section) and its three children ---------- */
IF OBJECT_ID(N'dbo.TenantMenuItems', N'U') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'vendor-management')
BEGIN
    DECLARE @App NVARCHAR(30), @Max INT;
    SELECT TOP (1) @App = ApplicationCode FROM dbo.TenantMenuItems WHERE MenuKey = N'employees' ORDER BY MenuItemId;
    SELECT @Max = ISNULL(MAX(DisplayOrder), 0) FROM dbo.TenantMenuItems;
    INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
    VALUES (N'vendor-management', N'Vendors', N'briefcase', NULL, 1, N'Vendors', NULL, @Max + 1, ISNULL(@App, N'TRACKER'), 0, NULL, SYSUTCDATETIME());
    PRINT N'Catalogue: added vendor-management (Vendors group).';
END
GO

IF OBJECT_ID(N'dbo.TenantMenuItems', N'U') IS NOT NULL
BEGIN
    DECLARE @VendorParent INT, @App NVARCHAR(30);
    SELECT @VendorParent = MenuItemId FROM dbo.TenantMenuItems WHERE MenuKey = N'vendor-management';
    SELECT TOP (1) @App = ApplicationCode FROM dbo.TenantMenuItems WHERE MenuKey = N'employees' ORDER BY MenuItemId;

    IF @VendorParent IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'vendors')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'vendors', N'Vendor List', N'briefcase', NULL, 1, N'Vendors', N'/vendors', 1, ISNULL(@App, N'TRACKER'), 0, @VendorParent, SYSUTCDATETIME());

    IF @VendorParent IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'vendor-documents')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'vendor-documents', N'Vendor Documents', N'description', NULL, 1, N'Vendors', N'/vendor-documents', 2, ISNULL(@App, N'TRACKER'), 0, @VendorParent, SYSUTCDATETIME());

    IF @VendorParent IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'vendor-payment-details')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'vendor-payment-details', N'Vendor Payment Details', N'credit_card', NULL, 1, N'Vendors', N'/vendor-payment-details', 3, ISNULL(@App, N'TRACKER'), 0, @VendorParent, SYSUTCDATETIME());

    IF @VendorParent IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE MenuKey = N'vendor-services')
        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'vendor-services', N'Vendor Services & Charges', N'list_alt', NULL, 1, N'Vendors', N'/vendor-services', 4, ISNULL(@App, N'TRACKER'), 0, @VendorParent, SYSUTCDATETIME());

    PRINT N'Catalogue: vendors / vendor-documents / vendor-payment-details / vendor-services checked.';
END
GO

/* ---------- what the catalogue now has, for a quick look ---------- */
SELECT MenuKey, DisplayName, Route, MenuGroup, ParentMenuItemId, IsActive
FROM dbo.TenantMenuItems
WHERE MenuKey IN (N'leads-sales', N'leads', N'sales', N'sales-pipeline', N'sale-quotations', N'sales-accounts',
                   N'projects', N'sales-dashboard', N'portal-tickets', N'customer-feedback', N'employee-documents',
                   N'employee-salaries', N'service-checklist', N'vendor-management', N'vendors', N'vendor-documents',
                   N'vendor-payment-details', N'vendor-services')
ORDER BY MenuGroup, DisplayOrder;
GO
