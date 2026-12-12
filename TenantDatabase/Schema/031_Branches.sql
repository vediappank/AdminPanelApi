/*
  Branches (head office + sub-branches) inside ONE company database.

  - dbo.Branches: every company gets one "Head Office" row (IsHeadOffice = 1, cannot be deactivated). More branches
    are added in the Admin Panel (Tenant Control Center > Branches) or by head-office users.
  - dbo.Users.BranchId: the branch a user belongs to. dbo.Users.AllBranches: head-office users who may see every branch.
    Existing users are placed in Head Office with AllBranches = 1, so nothing changes for a company that has no branches.
  - usp_Users_Insert / Update / GetPaged take and return BranchId and AllBranches (both optional: old callers keep working).

  Same script in two places:
    BusinessPanelApi/database/2026-12-12_branches.sql              run by hand on the shared BusinessPanel database
    AdminPanelApi/TenantDatabase/Schema/031_Branches.sql           run automatically on every tenant database (BP_*)
  Safe to run more than once.
*/
SET NOCOUNT ON;
GO

IF OBJECT_ID(N'dbo.Branches', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Branches
    (
        BranchId      INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Branches PRIMARY KEY,
        Code          NVARCHAR(20)  NOT NULL,
        Name          NVARCHAR(150) NOT NULL,
        IsHeadOffice  BIT           NOT NULL CONSTRAINT DF_Branches_IsHeadOffice DEFAULT (0),
        Phone         NVARCHAR(40)  NULL,
        Email         NVARCHAR(200) NULL,
        Address       NVARCHAR(400) NULL,
        TrackerPrefix NVARCHAR(10)  NULL,
        IsActive      BIT           NOT NULL CONSTRAINT DF_Branches_IsActive DEFAULT (1),
        CreatedDate   DATETIME2(7)  NOT NULL CONSTRAINT DF_Branches_CreatedDate DEFAULT (SYSUTCDATETIME()),
        ModifiedDate  DATETIME2(7)  NULL
    );
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_Branches_Code' AND object_id = OBJECT_ID(N'dbo.Branches'))
    CREATE UNIQUE INDEX UX_Branches_Code ON dbo.Branches (Code);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_Branches_HeadOffice' AND object_id = OBJECT_ID(N'dbo.Branches'))
    CREATE UNIQUE INDEX UX_Branches_HeadOffice ON dbo.Branches (IsHeadOffice) WHERE IsHeadOffice = 1;
GO

IF NOT EXISTS (SELECT 1 FROM dbo.Branches WHERE IsHeadOffice = 1)
    INSERT dbo.Branches (Code, Name, IsHeadOffice, IsActive) VALUES (N'HO', N'Head Office', 1, 1);
GO

IF COL_LENGTH(N'dbo.Users', N'BranchId') IS NULL
    ALTER TABLE dbo.Users ADD BranchId INT NULL;
GO
IF COL_LENGTH(N'dbo.Users', N'AllBranches') IS NULL
    ALTER TABLE dbo.Users ADD AllBranches BIT NOT NULL CONSTRAINT DF_Users_AllBranches DEFAULT (0);
GO
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_Users_Branches')
    ALTER TABLE dbo.Users ADD CONSTRAINT FK_Users_Branches FOREIGN KEY (BranchId) REFERENCES dbo.Branches (BranchId);
GO

-- Existing users: Head Office, all branches (behaviour of a company without branches stays exactly as before).
EXEC (N'
UPDATE u SET BranchId = (SELECT TOP (1) BranchId FROM dbo.Branches WHERE IsHeadOffice = 1), AllBranches = 1
FROM dbo.Users u WHERE u.BranchId IS NULL;');
GO

CREATE OR ALTER PROCEDURE [dbo].[usp_Users_Insert]
    @FirstName NVARCHAR(100),
    @LastName NVARCHAR(100),
    @Email NVARCHAR(200),
    @PasswordHash NVARCHAR(500),
    @Status NVARCHAR(20),
    @RoleId INT,
    @Mobile NVARCHAR(30) = NULL,
    @BranchId INT = NULL,
    @AllBranches BIT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Branch INT = COALESCE(@BranchId, (SELECT TOP (1) BranchId FROM [dbo].[Branches] WHERE IsHeadOffice = 1));
    -- Only a head-office user can see all branches.
    DECLARE @All BIT = CASE WHEN COALESCE(@AllBranches, 0) = 1
                             AND EXISTS (SELECT 1 FROM [dbo].[Branches] WHERE BranchId = @Branch AND IsHeadOffice = 1) THEN 1 ELSE 0 END;
    INSERT INTO [dbo].[Users] ([FirstName], [LastName], [Email], [Mobile], [PasswordHash], [Status], [RoleId], [BranchId], [AllBranches], [CreatedDate])
    VALUES (@FirstName, @LastName, @Email, NULLIF(LTRIM(RTRIM(@Mobile)), N''), @PasswordHash, @Status, @RoleId, @Branch, @All, SYSUTCDATETIME());

    DECLARE @NewId INT = CONVERT(INT, SCOPE_IDENTITY());
    SELECT u.*, r.RoleName
    FROM [dbo].[Users] u LEFT JOIN [dbo].[Roles] r ON r.RoleId=u.RoleId
    WHERE u.UserId=@NewId;
END
GO

CREATE OR ALTER PROCEDURE [dbo].[usp_Users_Update]
    @Id INT,
    @FirstName NVARCHAR(100),
    @LastName NVARCHAR(100),
    @Email NVARCHAR(200),
    @PasswordHash NVARCHAR(500),
    @Status NVARCHAR(20),
    @RoleId INT,
    @Mobile NVARCHAR(30) = NULL,
    @BranchId INT = NULL,
    @AllBranches BIT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Branch INT = COALESCE(@BranchId, (SELECT BranchId FROM [dbo].[Users] WHERE UserId = @Id));
    DECLARE @All BIT = CASE WHEN COALESCE(@AllBranches, (SELECT AllBranches FROM [dbo].[Users] WHERE UserId = @Id), 0) = 1
                             AND EXISTS (SELECT 1 FROM [dbo].[Branches] WHERE BranchId = @Branch AND IsHeadOffice = 1) THEN 1 ELSE 0 END;
    UPDATE [dbo].[Users]
    SET [FirstName] = @FirstName, [LastName] = @LastName, [Email] = @Email, [Mobile] = NULLIF(LTRIM(RTRIM(@Mobile)), N''),
        [PasswordHash] = COALESCE(@PasswordHash, [PasswordHash]), [Status] = @Status, [RoleId] = @RoleId,
        [BranchId] = @Branch, [AllBranches] = @All, [ModifiedDate] = SYSUTCDATETIME()
    WHERE [UserId] = @Id;

    IF @@ROWCOUNT = 0 RETURN;
    SELECT u.*, r.RoleName
    FROM [dbo].[Users] u LEFT JOIN [dbo].[Roles] r ON r.RoleId=u.RoleId
    WHERE u.UserId=@Id;
END
GO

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

    SELECT [UserId], [FirstName], [LastName], [Email], [Mobile], [PasswordHash], [Status], [RoleId], [BranchId], [AllBranches], [CreatedDate], [ModifiedDate]
    FROM [dbo].[Users]
    ORDER BY [UserId]
    OFFSET (@PageNumber - 1) * @PageSize ROWS
    FETCH NEXT @PageSize ROWS ONLY;
END
GO
