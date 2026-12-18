/* =====================================================================================================
   061  Role "Employee" is renamed "Operations staff"
   -----------------------------------------------------------------------------------------------------
   Everyone who signs in is an employee of the company, so a role called "Employee" read as if the
   other roles were not. The role is the back-office / processing staff: they work on renewal trackers
   (update, no add or delete), log follow-ups, look up customers. Only the name and description change:
   its permissions and its users stay as they are.
   Renamed only where it is still the role script 050 created (same description) and no role is
   already called "Operations staff": a role a company made or edited itself is left alone.
   Safe to run more than once.
   ===================================================================================================== */
IF NOT EXISTS (SELECT 1 FROM dbo.Roles WHERE RoleName = N'Operations staff')
    UPDATE dbo.Roles
    SET RoleName = N'Operations staff',
        Description = N'Back-office staff: work on renewal trackers, log follow-ups and reminders; customers to look up.',
        ModifiedDate = SYSUTCDATETIME()
    WHERE RoleName = N'Employee'
      AND Description = N'Customers to look up; trackers to work on; reminders.';
GO
