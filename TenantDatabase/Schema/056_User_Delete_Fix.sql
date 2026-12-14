/* =====================================================================================================
   056 - Deleting a user works again
   Since the branch filters of script 050 are on Employees and the quotation history tables, every
   DELETE of a user failed with "The query processor could not produce a query plan" (the three
   foreign keys below, checked together against filtered tables). They now clear the link instead:
     Employees.UserId                     the employee stays, only its login link goes
     QuotationEmailHistory.SentByUserId   the e-mail history stays, "sent by" becomes empty
     QuotationCommunications.CreatedBy    the communication stays, "created by" becomes empty
   Safe to run more than once.
   ===================================================================================================== */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_Employees_Users' AND parent_object_id = OBJECT_ID(N'dbo.Employees') AND delete_referential_action <> 2)
BEGIN
    ALTER TABLE dbo.Employees DROP CONSTRAINT FK_Employees_Users;
    ALTER TABLE dbo.Employees WITH CHECK ADD CONSTRAINT FK_Employees_Users FOREIGN KEY (UserId) REFERENCES dbo.Users (UserId) ON DELETE SET NULL;
END;
GO
IF EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_QuotationEmailHistory_User' AND parent_object_id = OBJECT_ID(N'dbo.QuotationEmailHistory') AND delete_referential_action <> 2)
BEGIN
    ALTER TABLE dbo.QuotationEmailHistory DROP CONSTRAINT FK_QuotationEmailHistory_User;
    ALTER TABLE dbo.QuotationEmailHistory WITH CHECK ADD CONSTRAINT FK_QuotationEmailHistory_User FOREIGN KEY (SentByUserId) REFERENCES dbo.Users (UserId) ON DELETE SET NULL;
END;
GO
IF EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_QuotationCommunications_User' AND parent_object_id = OBJECT_ID(N'dbo.QuotationCommunications') AND delete_referential_action <> 2)
BEGIN
    ALTER TABLE dbo.QuotationCommunications DROP CONSTRAINT FK_QuotationCommunications_User;
    ALTER TABLE dbo.QuotationCommunications WITH CHECK ADD CONSTRAINT FK_QuotationCommunications_User FOREIGN KEY (CreatedBy) REFERENCES dbo.Users (UserId) ON DELETE SET NULL;
END;
GO

/* usp_Users_Delete was created with QUOTED_IDENTIFIER OFF; clearing Employees.UserId needs it ON
   (Employees has filtered indexes), so the procedure is re-created with the right settings. */
CREATE OR ALTER PROCEDURE dbo.usp_Users_Delete
    @Id INT
AS
BEGIN
    SET NOCOUNT ON;
    DELETE FROM dbo.Users WHERE UserId = @Id;
    SELECT @@ROWCOUNT AS AffectedCount;
END;
GO
