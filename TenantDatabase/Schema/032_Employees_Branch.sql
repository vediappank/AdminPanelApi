/* =====================================================================================================
   Employees by branch: dbo.Employees.BranchId (the branch an employee works in).
   Run once on every company database (and the default one). Safe to run again.

   - Existing employees are placed in Head Office, so nothing changes for a company without branches.
   - usp_Employees_GetPaged / GetById / Insert / Update return BranchId and BranchName; Insert and Update take an optional
     @BranchId (Insert: Head Office when not given; Update: keeps the branch when not given). The four procedures are
     patched in place (same way as 030), so the changes of earlier scripts are kept.
   Needs 031_Branches.sql.
   ===================================================================================================== */

IF COL_LENGTH(N'dbo.Employees', N'BranchId') IS NULL
    ALTER TABLE dbo.Employees ADD BranchId INT NULL;
GO
IF OBJECT_ID(N'dbo.Branches', N'U') IS NOT NULL
   AND NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_Employees_Branches')
    ALTER TABLE dbo.Employees ADD CONSTRAINT FK_Employees_Branches FOREIGN KEY (BranchId) REFERENCES dbo.Branches (BranchId);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_Employees_BranchId' AND object_id = OBJECT_ID(N'dbo.Employees'))
    CREATE INDEX IX_Employees_BranchId ON dbo.Employees (BranchId);
GO
EXEC (N'
UPDATE e SET BranchId = (SELECT TOP (1) BranchId FROM dbo.Branches WHERE IsHeadOffice = 1)
FROM dbo.Employees e WHERE e.BranchId IS NULL;');
GO

/* ---------- the four stored procedures ---------- */
DECLARE @procs TABLE (ProcName sysname);
INSERT @procs VALUES (N'usp_Employees_GetPaged'), (N'usp_Employees_GetById'), (N'usp_Employees_Insert'), (N'usp_Employees_Update');

DECLARE @p sysname, @def nvarchar(max), @new nvarchar(max), @pid int, @pos int, @procPos int, @gap nvarchar(max);
DECLARE proc_cur CURSOR LOCAL FAST_FORWARD FOR SELECT ProcName FROM @procs;
OPEN proc_cur;
FETCH NEXT FROM proc_cur INTO @p;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @pid = OBJECT_ID(N'dbo.' + @p, N'P');
    IF @pid IS NOT NULL
    BEGIN
        SET @def = OBJECT_DEFINITION(@pid);
        SET @new = @def;

        -- result sets: BranchId and BranchName after UserId
        IF CHARINDEX(N'BranchName', @new COLLATE Latin1_General_CI_AS) = 0
        BEGIN
            IF CHARINDEX(N' UserId,', @new COLLATE Latin1_General_CI_AS) > 0
                SET @new = REPLACE(@new COLLATE Latin1_General_CI_AS, N' UserId,',
                    N' UserId, BranchId, (SELECT b.Name FROM dbo.Branches b WHERE b.BranchId = dbo.Employees.BranchId) AS BranchName,');
            ELSE
                PRINT N'WARNING: dbo.' + @p + N': the column list was not recognised - add BranchId / BranchName by hand.';
        END

        IF @p = N'usp_Employees_Insert' AND CHARINDEX(N'@BranchId', @new COLLATE Latin1_General_CI_AS) = 0
        BEGIN
            IF CHARINDEX(N'@UserId int = NULL', @new COLLATE Latin1_General_CI_AS) > 0
               AND CHARINDEX(N'DECLARE @NewId int = CONVERT(int, SCOPE_IDENTITY());', @new COLLATE Latin1_General_CI_AS) > 0
            BEGIN
                SET @new = REPLACE(@new COLLATE Latin1_General_CI_AS, N'@UserId int = NULL', N'@UserId int = NULL, @BranchId int = NULL');
                SET @new = REPLACE(@new COLLATE Latin1_General_CI_AS, N'DECLARE @NewId int = CONVERT(int, SCOPE_IDENTITY());',
                    N'DECLARE @NewId int = CONVERT(int, SCOPE_IDENTITY());
    UPDATE dbo.Employees SET BranchId = COALESCE(@BranchId, (SELECT TOP (1) BranchId FROM dbo.Branches WHERE IsHeadOffice = 1)) WHERE EmployeeId = @NewId;');
            END
            ELSE PRINT N'WARNING: dbo.usp_Employees_Insert was not recognised - add @BranchId by hand.';
        END

        IF @p = N'usp_Employees_Update' AND CHARINDEX(N'@BranchId', @new COLLATE Latin1_General_CI_AS) = 0
        BEGIN
            IF CHARINDEX(N'@UserId int = NULL', @new COLLATE Latin1_General_CI_AS) > 0
               AND CHARINDEX(N'SET NOCOUNT ON;', @new COLLATE Latin1_General_CI_AS) > 0
            BEGIN
                SET @new = REPLACE(@new COLLATE Latin1_General_CI_AS, N'@UserId int = NULL', N'@UserId int = NULL, @BranchId int = NULL');
                SET @new = REPLACE(@new COLLATE Latin1_General_CI_AS, N'SET NOCOUNT ON;',
                    N'SET NOCOUNT ON;
    IF @BranchId IS NOT NULL UPDATE dbo.Employees SET BranchId = @BranchId WHERE EmployeeId = @Id;');
            END
            ELSE PRINT N'WARNING: dbo.usp_Employees_Update was not recognised - add @BranchId by hand.';
        END

        IF @new <> @def COLLATE Latin1_General_CS_AS
        BEGIN
            SET @new = REPLACE(@new COLLATE Latin1_General_CI_AS, N'CREATE OR ALTER', N'ALTER');
            SET @pos = PATINDEX(N'%CREATE%PROC%', @new COLLATE Latin1_General_CI_AS);
            IF @pos > 0
            BEGIN
                SET @procPos = @pos + PATINDEX(N'%PROC%', SUBSTRING(@new, @pos, 4000) COLLATE Latin1_General_CI_AS) - 1;
                SET @gap = SUBSTRING(@new, @pos + 6, @procPos - (@pos + 6));
                IF LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(@gap, CHAR(13), N''), CHAR(10), N''), CHAR(9), N''))) = N''
                    SET @new = STUFF(@new, @pos, 6, N'ALTER');
            END
            BEGIN TRY
                EXEC sys.sp_executesql @new;
                PRINT N'Added the branch to dbo.' + @p + N'.';
            END TRY
            BEGIN CATCH
                PRINT N'WARNING: dbo.' + @p + N' was not changed: ' + ERROR_MESSAGE();
            END CATCH
        END
    END
    FETCH NEXT FROM proc_cur INTO @p;
END
CLOSE proc_cur; DEALLOCATE proc_cur;
GO
