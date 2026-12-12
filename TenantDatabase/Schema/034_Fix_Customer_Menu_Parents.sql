/* =====================================================================================================
   Fix: Portal Tickets and Customer Feedback were not nesting under Customer Management (and could be
   switched off) in companies provisioned before the "Modules and menus" catalogue knew about them.

   Cause: these two menus copy the SAME parent "Customers" has in dbo.MenuItems at the
   moment their own schema script (014/019) first ran for that company. If Customers was later given a
   real "Customer Management" parent row, companies provisioned earlier never got Portal Tickets / Customer
   Feedback re-pointed to it, so they show at the top of the sidebar on their own instead of nested; and the
   admin "Modules and menus" catalogue not knowing these two menus (fixed separately, see
   AdminPanelApi/DatabaseScripts/NewerBusinessPanelMenus_SuperAdminPanel.sql) could switch them off entirely
   the first time someone saved menus there.
   Safe to run again.
   ===================================================================================================== */
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL
BEGIN
    DECLARE @CustomersParent INT = (SELECT TOP (1) ParentMenuItemId FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'customers' ORDER BY MenuItemId);

    UPDATE dbo.MenuItems
       SET ParentMenuItemId = @CustomersParent, IsActive = 1, ModifiedDate = SYSUTCDATETIME()
     WHERE LOWER(MenuKey) IN (N'portal-tickets', N'customer-feedback')
       AND (ISNULL(ParentMenuItemId, -1) <> ISNULL(@CustomersParent, -1) OR IsActive = 0);

    IF @@ROWCOUNT > 0
        PRINT N'Fixed: Portal Tickets / Customer Feedback re-nested under Customer Management and turned on.';
    ELSE
        PRINT N'Portal Tickets / Customer Feedback already correctly placed - nothing to change.';
END
GO
