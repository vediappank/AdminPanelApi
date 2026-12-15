/* =====================================================================================================
   Business Panel menus added in December 2026 - SuperAdminPanel.dbo.TenantMenuItems (safe to run again)
   RUN THIS ON SuperAdminPanel.

   The company databases get these menus from tenant scripts 041, 048, 049, 052 and 053. Until a menu is
   also in this catalogue, Control Center > Manage menus cannot turn it on for a company, and saving menus
   there turns it OFF in the company's own database. Each menu is placed next to the same neighbour as in
   the company scripts (same parent, group and application).

     document-types          Document Types          next to Customer Types      (041)
     issuing-authorities     Issuing Authorities     next to Customer Types      (041)
     quotation-approvals     Quotation Approvals     next to Sale Quotations     (048)
     document-type-services  Document Services       next to Document Types      (049)
     profit                  Profit                  next to Projects            (052)
     printouts               Printouts               next to Settings            (053)
     enquiries               Enquiries               next to Leads               (039)
     enquiry-services        Enquiry Services        next to Leads               (039)
     enquiry-sources         Enquiry Sources         next to Leads               (039)
     enquiry-approvals       Enquiry Approvals       next to Enquiries           (055)

   After running this: Control Center > each company > Manage menus > tick the new ones > Save.
   ===================================================================================================== */
SET NOCOUNT ON;
GO

IF OBJECT_ID(N'dbo.TenantMenuItems', N'U') IS NULL
    THROW 50001, 'dbo.TenantMenuItems is missing - run this on the SuperAdminPanel database.', 1;
GO

DECLARE @menus TABLE (Seq INT, MenuKey NVARCHAR(100), DisplayName NVARCHAR(100), Icon NVARCHAR(50), Route NVARCHAR(200),
                      NextTo NVARCHAR(100), OrderOffset INT, DefaultGroup NVARCHAR(100));
INSERT @menus VALUES
 (1, N'document-types',         N'Document Types',      N'description',        N'/document-types',         N'customer-types',  1, N'customer'),
 (2, N'issuing-authorities',    N'Issuing Authorities', N'account_balance',    N'/issuing-authorities',    N'customer-types',  2, N'customer'),
 (3, N'quotation-approvals',    N'Quotation Approvals', N'task_alt',           N'/quotation-approvals',    N'sale-quotations', 1, N'sales'),
 (4, N'document-type-services', N'Document Services',   N'playlist_add_check', N'/document-type-services', N'document-types',  0, N'customer'),
 (5, N'profit',                 N'Profit',              N'trending_up',        N'/profit',                 N'projects',        1, N'Leads & Sales'),
 (6, N'printouts',              N'Printouts',           N'print',              N'/printouts',              N'settings',        0, N'admin'),
 (7, N'enquiries',              N'Enquiries',           N'inbox',              N'/enquiries',              N'leads',           1, N'Leads & Sales'),
 (8, N'enquiry-services',       N'Enquiry Services',    N'list_alt',           N'/enquiry-services',       N'leads',           2, N'Leads & Sales'),
 (9, N'enquiry-sources',        N'Enquiry Sources',     N'settings_input_component', N'/enquiry-sources',  N'leads',           3, N'Leads & Sales'),
 (10, N'enquiry-approvals',      N'Enquiry Approvals',   N'task_alt',           N'/enquiry-approvals',      N'enquiries',       1, N'Leads & Sales');

DECLARE @seq INT = 1, @key NVARCHAR(100), @name NVARCHAR(100), @icon NVARCHAR(50), @route NVARCHAR(200),
        @nextTo NVARCHAR(100), @offset INT, @defGroup NVARCHAR(100),
        @Parent INT, @App NVARCHAR(30), @Group NVARCHAR(100), @Order INT;
WHILE @seq <= 10
BEGIN
    SELECT @key = MenuKey, @name = DisplayName, @icon = Icon, @route = Route, @nextTo = NextTo, @offset = OrderOffset, @defGroup = DefaultGroup
    FROM @menus WHERE Seq = @seq;

    IF NOT EXISTS (SELECT 1 FROM dbo.TenantMenuItems WHERE LOWER(MenuKey) = @key)
    BEGIN
        SELECT @Parent = NULL, @App = NULL, @Group = NULL, @Order = NULL;
        SELECT TOP (1) @Parent = ParentMenuItemId, @App = ApplicationCode, @Group = MenuGroup, @Order = DisplayOrder
        FROM dbo.TenantMenuItems WHERE LOWER(MenuKey) = @nextTo ORDER BY MenuItemId;
        IF @App IS NULL SELECT TOP (1) @App = ApplicationCode FROM dbo.TenantMenuItems WHERE MenuKey = N'customers' ORDER BY MenuItemId;

        INSERT dbo.TenantMenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (@key, @name, @icon, NULL, 1, ISNULL(@Group, @defGroup), @route, ISNULL(@Order, 0) + @offset, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
        PRINT N'Catalogue: added ' + @key + N'.';
    END
    ELSE
        PRINT N'Catalogue: ' + @key + N' already there.';
    SET @seq += 1;
END
GO
