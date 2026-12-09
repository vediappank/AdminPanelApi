/* =====================================================================================================
   Sensitive columns: room for encrypted passport, Emirates ID and bank account / IBAN numbers.
   Run once on every company database (and the default one). Safe to run again. Changes no data.

   An encrypted value is longer than the number itself ("d1:" or "v1:" + base64 of nonce, tag and text), so the six columns
   below are widened to NVARCHAR(300) (never narrowed), and so are the matching parameters of the stored procedures.

       dbo.Employees.EmiratesIdNo, dbo.Employees.PassportNo
       dbo.TrackerFamilyMembers.PassportNo, dbo.CustomerFamilyMembers.PassportNo
       dbo.CustomerContacts.PassportNumber
       dbo.VendorPaymentDetails.AccountNumber

   The numbers are only encrypted after Security:EncryptSensitiveColumns is switched on in the API; old rows are converted
   with  POST api/security/encrypt-sensitive  (see SECURITY-SETUP.md). Until then everything keeps working as before.
   ===================================================================================================== */

/* ---------- 1. the unique indexes on these columns are dropped while the columns are widened, and put back in step 3 ---------- */
DECLARE @idx TABLE (IndexName sysname, TableName sysname, ColumnName sysname, Ddl nvarchar(max));
INSERT @idx VALUES
    (N'UX_Employees_EmiratesIdNo', N'Employees', N'EmiratesIdNo',
     N'CREATE UNIQUE INDEX UX_Employees_EmiratesIdNo ON dbo.Employees (EmiratesIdNo) WHERE EmiratesIdNo IS NOT NULL'),
    (N'UX_Employees_PassportNo', N'Employees', N'PassportNo',
     N'CREATE UNIQUE INDEX UX_Employees_PassportNo ON dbo.Employees (PassportNo) WHERE PassportNo IS NOT NULL'),
    (N'UX_TrackerFamilyMembers_Tracker_Passport', N'TrackerFamilyMembers', N'PassportNo',
     N'CREATE UNIQUE INDEX UX_TrackerFamilyMembers_Tracker_Passport ON dbo.TrackerFamilyMembers (TrackerId, PassportNo) WHERE PassportNo IS NOT NULL');

DECLARE @in sysname, @it sysname, @ic sysname, @ddl nvarchar(max), @drop nvarchar(max);
DECLARE drop_cur CURSOR LOCAL FAST_FORWARD FOR SELECT IndexName, TableName, ColumnName FROM @idx;
OPEN drop_cur;
FETCH NEXT FROM drop_cur INTO @in, @it, @ic;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF COL_LENGTH(N'dbo.' + @it, @ic) < 600
       AND EXISTS (SELECT 1 FROM sys.indexes WHERE name = @in AND object_id = OBJECT_ID(N'dbo.' + @it))
    BEGIN
        SET @drop = N'DROP INDEX ' + QUOTENAME(@in) + N' ON dbo.' + QUOTENAME(@it);
        EXEC sys.sp_executesql @drop;
        PRINT N'Dropped index ' + @in + N' (it is put back after the column is widened).';
    END
    FETCH NEXT FROM drop_cur INTO @in, @it, @ic;
END
CLOSE drop_cur; DEALLOCATE drop_cur;

/* ---------- 2. widen the columns (nullability is kept as it is) ---------- */
DECLARE @cols TABLE (TableName sysname, ColumnName sysname);
INSERT @cols VALUES
    (N'Employees', N'EmiratesIdNo'), (N'Employees', N'PassportNo'),
    (N'TrackerFamilyMembers', N'PassportNo'), (N'CustomerFamilyMembers', N'PassportNo'),
    (N'CustomerContacts', N'PassportNumber'), (N'VendorPaymentDetails', N'AccountNumber');

DECLARE @t sysname, @c sysname, @sql nvarchar(max);
DECLARE col_cur CURSOR LOCAL FAST_FORWARD FOR SELECT TableName, ColumnName FROM @cols;
OPEN col_cur;
FETCH NEXT FROM col_cur INTO @t, @c;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF EXISTS (SELECT 1 FROM sys.index_columns ic
               JOIN sys.indexes i ON i.object_id = ic.object_id AND i.index_id = ic.index_id
               JOIN sys.columns col ON col.object_id = ic.object_id AND col.column_id = ic.column_id
               WHERE ic.object_id = OBJECT_ID(N'dbo.' + @t) AND col.name = @c AND col.max_length < 600
                 AND i.name NOT IN (SELECT IndexName FROM @idx))
        PRINT N'WARNING: dbo.' + @t + N'.' + @c + N' is used by an index this script does not know - not widened. Drop that index, run the script again, then recreate it.';
    ELSE IF EXISTS (SELECT 1 FROM sys.columns col
               WHERE col.object_id = OBJECT_ID(N'dbo.' + @t) AND col.name = @c
                 AND col.max_length >= 0 AND col.max_length < 600)          -- max_length is in bytes: 600 = NVARCHAR(300)
    BEGIN
        SELECT @sql = N'ALTER TABLE dbo.' + QUOTENAME(@t) + N' ALTER COLUMN ' + QUOTENAME(@c) + N' NVARCHAR(300) '
                    + CASE WHEN col.is_nullable = 1 THEN N'NULL' ELSE N'NOT NULL' END
        FROM sys.columns col WHERE col.object_id = OBJECT_ID(N'dbo.' + @t) AND col.name = @c;
        EXEC sys.sp_executesql @sql;
        PRINT N'Widened dbo.' + @t + N'.' + @c + N' to NVARCHAR(300).';
    END
    FETCH NEXT FROM col_cur INTO @t, @c;
END
CLOSE col_cur; DEALLOCATE col_cur;

/* ---------- 3. put the unique indexes back ---------- */
DECLARE create_cur CURSOR LOCAL FAST_FORWARD FOR SELECT IndexName, TableName, ColumnName, Ddl FROM @idx;
OPEN create_cur;
FETCH NEXT FROM create_cur INTO @in, @it, @ic, @ddl;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF COL_LENGTH(N'dbo.' + @it, @ic) IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = @in AND object_id = OBJECT_ID(N'dbo.' + @it))
    BEGIN
        BEGIN TRY
            EXEC sys.sp_executesql @ddl;
            PRINT N'Index ' + @in + N' is in place.';
        END TRY
        BEGIN CATCH
            PRINT N'WARNING: index ' + @in + N' could not be created: ' + ERROR_MESSAGE();
        END CATCH
    END
    FETCH NEXT FROM create_cur INTO @in, @it, @ic, @ddl;
END
CLOSE create_cur; DEALLOCATE create_cur;
GO

/* ---------- 4. widen the parameters of the stored procedures that save these columns ---------- */
DECLARE @procs TABLE (ProcName sysname);
INSERT @procs VALUES
    (N'usp_Employees_Insert'), (N'usp_Employees_Update'),
    (N'usp_TrackerFamilyMembers_Insert'), (N'usp_TrackerFamilyMembers_Update'),
    (N'usp_VendorPaymentDetails_Insert'), (N'usp_VendorPaymentDetails_Update');

DECLARE @p sysname, @def nvarchar(max), @new nvarchar(max), @pid int, @pname sysname, @chars int, @from nvarchar(200), @pos int, @procPos int, @gap nvarchar(max);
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

        DECLARE par_cur CURSOR LOCAL FAST_FORWARD FOR
            SELECT pr.name, pr.max_length / 2
            FROM sys.parameters pr
            WHERE pr.object_id = @pid AND pr.system_type_id = 231                      -- nvarchar
              AND pr.name IN (N'@EmiratesIdNo', N'@PassportNo', N'@PassportNumber', N'@AccountNumber')
              AND pr.max_length >= 0 AND pr.max_length < 600;
        OPEN par_cur;
        FETCH NEXT FROM par_cur INTO @pname, @chars;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @from = @pname + N' nvarchar(' + CAST(@chars AS nvarchar(10)) + N')';
            IF CHARINDEX(@from, @new COLLATE Latin1_General_CI_AS) > 0
                SET @new = REPLACE(@new COLLATE Latin1_General_CI_AS, @from, @pname + N' nvarchar(300)');
            ELSE
                PRINT N'WARNING: could not find "' + @from + N'" in dbo.' + @p + N' - widen this parameter by hand.';
            FETCH NEXT FROM par_cur INTO @pname, @chars;
        END
        CLOSE par_cur; DEALLOCATE par_cur;

        IF @new <> @def COLLATE Latin1_General_CS_AS
        BEGIN
            -- turn the "CREATE PROCEDURE" at the top into "ALTER PROCEDURE"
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
                PRINT N'Widened the parameters of dbo.' + @p + N'.';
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
