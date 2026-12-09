/* Removes the website subscriber stored procedures created by WebsiteSubscribers_StoredProcedures.sql. */
SET NOCOUNT ON;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_GetById;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_FindByEmail;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_FindByVerifiedWhatsApp;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_FindVerifiedByPhone;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_FindByUnsubscribeToken;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_Ensure;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Challenge_CountLastHour;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Challenge_Create;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Challenge_GetByTicket;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Challenge_RecordWrongTry;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Challenge_Complete;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_GetStatus;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Signup_Activate;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_MarkWhatsAppVerified;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Login_FindByEmail;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Login_FindByUsername;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Login_FindByPhone;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Login_RecordResult;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_EnsureAccount;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_UsernameTakenCount;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Challenge_SetPending;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_SaveSignupContact;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Account_Apply;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_GetCredentials;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_GetPasswordHash;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_UpdateCredentials;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Session_Create;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Session_GetSubscriber;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Session_End;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_UpdatePreferences;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_Unsubscribe;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_StopWhatsApp;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_Delete;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_RecordEmailResult;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Newsletter_Recipients;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Blog_DuePosts;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Blog_LatestPosts;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Newsletter_LastAutoSend;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Newsletter_StartSend;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Newsletter_MarkPostSent;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Newsletter_FinishSend;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Admin_ListSubscribers;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Subscriber_All;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Newsletter_ListSends;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Newsletter_GetPostSetting;
GO
DROP PROCEDURE IF EXISTS dbo.usp_Newsletter_SetPostSetting;
GO
