/* =====================================================================================
   Website Rewards - SuperAdminPanel menu
   Adds  Admin Panel > Website Leads > Rewards  (module WEBSITE_REWARDS) where staff can
     - switch BlissPoint Rewards ON / OFF
     - edit the point rules
     - manage the reward catalogue (add, edit, stock, hide)
     - approve or reject redemption requests (a rejection refunds the points)
     - see members, balances and history, add / remove points, suspend a member
     - review suspicious activity (anti-fraud flags) and the admin audit log

   Data lives in the Rewards database (RewardsApi). The Admin API only forwards allow-listed calls to it
   (api/platform/rewards/...), using Rewards:BaseUrl and Rewards:AdminKey from its appsettings.

   Set @Email to your Admin Panel login, then run (F5) against the database your AdminPanelApi connects to.
   Safe to re-run. Other roles can be given the "Rewards" menu item in Roles & Access afterwards.
   ===================================================================================== */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

DECLARE @Email NVARCHAR(256) = N'administrator@blisspointgroup.com';   -- <- set your Admin Panel login
DECLARE @Now DATETIME2(0) = SYSUTCDATETIME();

DECLARE @Parent INT = (SELECT ModuleId FROM dbo.Modules WHERE ModuleCode = 'WEBSITE');
IF @Parent IS NULL
    RAISERROR('Module WEBSITE is missing - run WebsiteLeads_SuperAdminPanel.sql first.', 16, 1);

IF NOT EXISTS (SELECT 1 FROM dbo.Modules WHERE ModuleCode = 'WEBSITE_REWARDS')
    INSERT dbo.Modules (ModuleCode, ModuleName, Description, IsActive, IsCore, DisplayOrder, CreatedDate, ParentModuleId, MenuUrl, Icon)
    VALUES ('WEBSITE_REWARDS', N'Rewards', N'BlissPoint Rewards: switch, point rules, catalogue, redemptions, members, fraud checks', 1, 0, 7, @Now, @Parent, '/website/rewards', 'card_giftcard');
ELSE
    UPDATE dbo.Modules SET ParentModuleId = @Parent, MenuUrl = '/website/rewards', Icon = 'card_giftcard', DisplayOrder = 7, IsActive = 1, ModifiedDate = @Now
     WHERE ModuleCode = 'WEBSITE_REWARDS';

DECLARE @RewardsId INT = (SELECT ModuleId FROM dbo.Modules WHERE ModuleCode = 'WEBSITE_REWARDS');

-- every role that already has WEBSITE gets the new menu item
INSERT dbo.PlatformRoleModules (PlatformRoleId, ModuleId)
SELECT rm.PlatformRoleId, @RewardsId
FROM dbo.PlatformRoleModules rm
WHERE rm.ModuleId = @Parent
  AND NOT EXISTS (SELECT 1 FROM dbo.PlatformRoleModules x WHERE x.PlatformRoleId = rm.PlatformRoleId AND x.ModuleId = @RewardsId);

-- and the admin login used above (optional)
DECLARE @RoleId INT = (SELECT TOP 1 u.PlatformRoleId FROM dbo.PlatformUsers u WHERE u.Email = @Email);
IF @RoleId IS NOT NULL
BEGIN
    INSERT dbo.PlatformRoleModules (PlatformRoleId, ModuleId)
    SELECT @RoleId, m.ModuleId FROM dbo.Modules m
    WHERE m.ModuleCode IN ('WEBSITE', 'WEBSITE_REWARDS')
      AND NOT EXISTS (SELECT 1 FROM dbo.PlatformRoleModules x WHERE x.PlatformRoleId = @RoleId AND x.ModuleId = m.ModuleId);
    PRINT CONCAT('Granted WEBSITE and WEBSITE_REWARDS to role id ', @RoleId, ' (', @Email, ').');
END
ELSE
    PRINT CONCAT('No platform user with email ', @Email, ' - set @Email and run again.');
GO
