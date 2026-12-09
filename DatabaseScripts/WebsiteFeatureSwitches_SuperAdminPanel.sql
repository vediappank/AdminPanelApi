/* =====================================================================================
   Website feature switches - Admin Panel > Website Leads > Website Settings
   Adds two on/off switches (stored in dbo.WebSetting as '1' = on, '0' = off):
     feature.rewards  - BlissPoint Rewards on blisspointgroup.com
     feature.chat     - AI chat assistant on blisspointgroup.com
   Off = hidden from every website visitor. Admin Panel pages stay visible to staff.
   Safe to re-run. Run once against the database the AdminPanelApi connects to.
   ===================================================================================== */
SET NOCOUNT ON;
GO

IF NOT EXISTS (SELECT 1 FROM dbo.WebSetting WHERE SettingKey = 'feature.rewards')
    INSERT dbo.WebSetting (SettingKey, GroupName, Label, SettingValue, ValueType, Placeholder, HelpText, DisplayOrder, IsPublic)
    VALUES ('feature.rewards', 'Website features', N'BlissPoint Rewards', N'1', 'switch', NULL,
            N'Off = Rewards is hidden on the website (menu item, widget and rewards page).', 10, 1);

IF NOT EXISTS (SELECT 1 FROM dbo.WebSetting WHERE SettingKey = 'feature.chat')
    INSERT dbo.WebSetting (SettingKey, GroupName, Label, SettingValue, ValueType, Placeholder, HelpText, DisplayOrder, IsPublic)
    VALUES ('feature.chat', 'Website features', N'AI chat assistant', N'1', 'switch', NULL,
            N'Off = the chat button is hidden on the website.', 11, 1);
GO

/* Rows created by an earlier version of this script (as text fields) become switches. */
UPDATE dbo.WebSetting SET ValueType = 'switch', GroupName = 'Website features',
       SettingValue = CASE WHEN SettingValue IN ('0', '1') THEN SettingValue ELSE N'1' END
 WHERE SettingKey IN ('feature.rewards', 'feature.chat') AND ValueType <> 'switch';
GO

/* One Chat screen (Website Leads > Chat): the Chatbot Q&A menu item opens it, and the separate
   Chat history item is hidden from the menu. Its access (module WEBSITE_CHAT_HISTORY) keeps working. */
UPDATE dbo.Modules SET ModuleName = N'Chat', MenuUrl = '/website/chat', Icon = 'forum', ModifiedDate = SYSUTCDATETIME()
 WHERE ModuleCode = 'WEBSITE_CHATBOT';
UPDATE dbo.Modules SET IsActive = 0, ModifiedDate = SYSUTCDATETIME()
 WHERE ModuleCode = 'WEBSITE_CHAT_HISTORY';
GO
