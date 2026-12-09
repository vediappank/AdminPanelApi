/* =====================================================================================
   Website chat history - SuperAdminPanel menu
   Adds  Admin Panel > Website Leads > Chat history  (module WEBSITE_CHAT_HISTORY)
   where staff see every website AI chat, grouped by customer, plus guest chats and unanswered questions.
   Reads existing tables only (dbo.WebChatSession, dbo.WebChatMessage, dbo.WebChatQuestion, dbo.WebChatLead,
   dbo.WebsiteSubscribers). No schema changes.
   Safe to re-run. Other roles can be given the "Chat history" menu item in Roles & Access afterwards.
   ===================================================================================== */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

DECLARE @Now DATETIME2(0) = SYSUTCDATETIME();
DECLARE @Parent INT = (SELECT ModuleId FROM dbo.Modules WHERE ModuleCode = 'WEBSITE');
IF @Parent IS NULL
    RAISERROR('Module WEBSITE is missing - run WebsiteLeads_SuperAdminPanel.sql first.', 16, 1);

IF NOT EXISTS (SELECT 1 FROM dbo.Modules WHERE ModuleCode = 'WEBSITE_CHAT_HISTORY')
    INSERT dbo.Modules (ModuleCode, ModuleName, Description, IsActive, IsCore, DisplayOrder, CreatedDate, ParentModuleId, MenuUrl, Icon)
    VALUES ('WEBSITE_CHAT_HISTORY', N'Chat history', N'Every website AI chat, grouped by customer, with unanswered questions', 1, 0, 8, @Now, @Parent, '/website/chat-history', 'forum');
GO
