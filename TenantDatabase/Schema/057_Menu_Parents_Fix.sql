/* =====================================================================================================
   057 - Menus back under their own group.
   The template copy matched menus by ID, so in some company databases "Services" sits under "Profit" and
   "Notifications" / "Follow-Up Frequencies" under "Document Services" (Profit and Document Services then
   have no menu link). Only those wrong places are changed; menus a company moved itself are left alone.
   Safe to run more than once.
   ===================================================================================================== */
SET NOCOUNT ON;
GO
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL
BEGIN
    UPDATE child
       SET ParentMenuItemId = right_group.MenuItemId, ModifiedDate = SYSUTCDATETIME()
      FROM (VALUES (N'services',              N'profit',                 N'service-management'),
                   (N'notifications',         N'document-type-services', N'renewal-management'),
                   (N'follow-up-frequencies', N'document-type-services', N'renewal-management')) AS fix (ChildKey, WrongKey, RightKey)
      JOIN dbo.MenuItems child       ON child.MenuKey = fix.ChildKey
      JOIN dbo.MenuItems wrong_group ON wrong_group.MenuItemId = child.ParentMenuItemId AND wrong_group.MenuKey = fix.WrongKey
      CROSS APPLY (SELECT TOP (1) MenuItemId FROM dbo.MenuItems WHERE MenuKey = fix.RightKey ORDER BY MenuItemId) AS right_group;
END
GO
