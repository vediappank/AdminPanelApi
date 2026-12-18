/* =====================================================================================================
   060  Default password for new users: the "must change password" mark
   -----------------------------------------------------------------------------------------------------
   Users.MustChangePassword = 1 for a user who was given the company's default password
   (Admin Panel > company > Default password for new users; stored as a BCrypt hash in
   dbo.ApplicationSettings "Users.DefaultPasswordHash"). At sign-in such a user must choose a new
   password before anything else (Business API: api/auth/change-password); that clears the mark.
   The Users list shows "Default (not changed yet)" while it is set.
   usp_Users_Login returns u.*, so it picks the column up without a change.
   Safe to run more than once.
   ===================================================================================================== */
IF COL_LENGTH(N'dbo.Users', N'MustChangePassword') IS NULL
    ALTER TABLE dbo.Users ADD MustChangePassword BIT NOT NULL
        CONSTRAINT DF_Users_MustChangePassword DEFAULT (0);
GO

/* The Users list (031 version) names its columns: add the mark so the list can show "Default (not changed yet)". */
CREATE OR ALTER PROCEDURE [dbo].[usp_Users_GetPaged]
    @PageNumber INT = 1,
    @PageSize INT = 25
AS
BEGIN
    SET NOCOUNT ON;
    SET @PageNumber = CASE WHEN @PageNumber < 1 THEN 1 ELSE @PageNumber END;
    SET @PageSize = CASE WHEN @PageSize < 1 OR @PageSize > 200 THEN 25 ELSE @PageSize END;
    DECLARE @TotalCount INT;

    SELECT @TotalCount = COUNT(1) FROM [dbo].[Users];
    SELECT @TotalCount AS TotalCount;

    SELECT [UserId], [FirstName], [LastName], [Email], [Mobile], [PasswordHash], [Status], [RoleId], [BranchId], [AllBranches], [CreatedDate], [ModifiedDate], [MustChangePassword]
    FROM [dbo].[Users]
    ORDER BY [UserId]
    OFFSET (@PageNumber - 1) * @PageSize ROWS
    FETCH NEXT @PageSize ROWS ONLY;
END
GO
