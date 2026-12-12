/* Website Leads is now "Website configurations": one menu entry whose sections are tabs of one screen. */
UPDATE dbo.Modules SET ModuleName = N'Website configurations', Description = N'Website leads, content and settings (one screen, one tab each)'
WHERE ModuleCode = 'WEBSITE' AND ModuleName <> N'Website configurations';
GO
