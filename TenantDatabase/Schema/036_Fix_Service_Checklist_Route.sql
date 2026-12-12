/* =====================================================================================================
   Fix: the "Service Document Checklist" menu (MenuKey service-checklist) was seeded in
   021_Employee_Vendor_Masters.sql with Route '/service-checklist', but the Business Panel page for it
   is actually '/service-checklist-items' (it folds into the Masters screen there). Companies already
   provisioned before this was noticed still have the wrong route stored.

   This is a new script rather than an edit to 021 itself: 021 has already run for existing companies,
   so editing it in place would not reach them - only a tenant provisioned fresh from here on would see
   a corrected route, and 021's own checksum (checked against what already ran) would no longer match.
   Safe to run again.
   ===================================================================================================== */
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL
BEGIN
    UPDATE dbo.MenuItems
       SET Route = N'/service-checklist-items', ModifiedDate = SYSUTCDATETIME()
     WHERE LOWER(MenuKey) = N'service-checklist'
       AND Route = N'/service-checklist';

    IF @@ROWCOUNT > 0
        PRINT N'Fixed: Service Document Checklist route corrected to /service-checklist-items.';
    ELSE
        PRINT N'Service Document Checklist route already correct - nothing to change.';
END
GO
