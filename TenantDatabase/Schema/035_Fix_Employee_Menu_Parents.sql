/* =====================================================================================================
   Fix: Employee Documents, Employee Salaries and Service Document Checklist were not nesting under
   Employees in the Business Panel's Roles & Access screen (Vendors and Leads & Sales already nest
   correctly there, because those were given a real parent menu row when they were added; Employees was
   not - 021_Employee_Vendor_Masters.sql placed these three BESIDE Employees, as its siblings, not under it).

   The Admin Panel's "Modules and menus" screen groups by the MenuGroup label, so it already shows these
   bundled under "Employees" there - this only affects the Roles & Access screen, which has to show the
   real screens one by one for the view/add/edit/delete/import/export checkboxes, and builds its tree from
   the actual parent-child links. This makes "Employees" a real parent there too, the same way Vendors is.
   Safe to run again.
   ===================================================================================================== */
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL
BEGIN
    DECLARE @EmployeesId INT = (SELECT TOP (1) MenuItemId FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'employees' ORDER BY MenuItemId);

    IF @EmployeesId IS NOT NULL
    BEGIN
        UPDATE dbo.MenuItems
           SET ParentMenuItemId = @EmployeesId, ModifiedDate = SYSUTCDATETIME()
         WHERE LOWER(MenuKey) IN (N'employee-documents', N'employee-salaries', N'service-checklist')
           AND ISNULL(ParentMenuItemId, -1) <> @EmployeesId;

        IF @@ROWCOUNT > 0
            PRINT N'Fixed: Employee Documents / Employee Salaries / Service Document Checklist now nest under Employees.';
        ELSE
            PRINT N'Employee Documents / Employee Salaries / Service Document Checklist already nest under Employees - nothing to change.';
    END
    ELSE
        PRINT N'No "employees" menu item found - nothing to fix.';
END
GO
