/* =====================================================================================================================
   051 Own company employees (Phase 4)
   - Employees: first / middle / last name (FullName built from them), WhatsApp, Reports to (another employee).
   - EmployeeDependents: dependents of your own employees.
   - EntityDocuments: a document now belongs to a customer (as before) OR to one of your own employees / their dependent
     (EmployeeId / EmployeeDependentId). Old Employee Documents rows, Emirates ID and passport numbers are copied in.
   - Branch filter: own-staff documents and dependents follow the employee's branch.
   - Expiring documents: own-staff documents are listed (no quotation); alerts go to the reporting manager
     (usp_ExpiringDocuments_OwnStaffAlerts), not to the sales users.
   Re-runnable.
   ===================================================================================================================== */
SET NOCOUNT ON;
GO

/* ---------- Employees: name parts, WhatsApp, reports to ---------- */
IF COL_LENGTH(N'dbo.Employees', N'FirstName') IS NULL ALTER TABLE dbo.Employees ADD FirstName NVARCHAR(150) NULL;
IF COL_LENGTH(N'dbo.Employees', N'MiddleName') IS NULL ALTER TABLE dbo.Employees ADD MiddleName NVARCHAR(100) NULL;
IF COL_LENGTH(N'dbo.Employees', N'LastName') IS NULL ALTER TABLE dbo.Employees ADD LastName NVARCHAR(100) NULL;
IF COL_LENGTH(N'dbo.Employees', N'HasWhatsApp') IS NULL
    ALTER TABLE dbo.Employees ADD HasWhatsApp BIT NOT NULL CONSTRAINT DF_Employees_HasWhatsApp DEFAULT (1);
IF COL_LENGTH(N'dbo.Employees', N'WhatsAppNumber') IS NULL ALTER TABLE dbo.Employees ADD WhatsAppNumber NVARCHAR(20) NULL;
IF COL_LENGTH(N'dbo.Employees', N'ReportsToEmployeeId') IS NULL
    ALTER TABLE dbo.Employees ADD ReportsToEmployeeId INT NULL CONSTRAINT FK_Employees_ReportsTo REFERENCES dbo.Employees (EmployeeId);
GO
UPDATE dbo.Employees SET FirstName = FullName WHERE FirstName IS NULL;
GO

/* ---------- dependents of your own employees ---------- */
IF OBJECT_ID(N'dbo.EmployeeDependents', N'U') IS NULL
CREATE TABLE dbo.EmployeeDependents
(
    EmployeeDependentId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_EmployeeDependents PRIMARY KEY,
    EmployeeId      INT NOT NULL CONSTRAINT FK_EmployeeDependents_Employees REFERENCES dbo.Employees (EmployeeId) ON DELETE CASCADE,
    FirstName       NVARCHAR(150) NOT NULL,
    MiddleName      NVARCHAR(100) NULL,
    LastName        NVARCHAR(100) NULL,
    Name            NVARCHAR(400) NOT NULL,
    RelationshipId  INT NULL CONSTRAINT FK_EmployeeDependents_Relationships REFERENCES dbo.Relationships (RelationshipId),
    DateOfBirth     DATE NULL,
    Mobile          NVARCHAR(20) NULL,
    Email           NVARCHAR(150) NULL,
    HasWhatsApp     BIT NOT NULL CONSTRAINT DF_EmployeeDependents_HasWhatsApp DEFAULT (1),
    WhatsAppNumber  NVARCHAR(20) NULL,
    IsActive        BIT NOT NULL CONSTRAINT DF_EmployeeDependents_IsActive DEFAULT (1),
    CreatedDate     DATETIME2 NOT NULL CONSTRAINT DF_EmployeeDependents_Created DEFAULT (SYSUTCDATETIME()),
    ModifiedDate    DATETIME2 NULL
);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_EmployeeDependents_Employee' AND object_id = OBJECT_ID(N'dbo.EmployeeDependents'))
    CREATE INDEX IX_EmployeeDependents_Employee ON dbo.EmployeeDependents (EmployeeId);
GO

/* ---------- EntityDocuments: customer OR own employee ----------
   The branch filter on EntityDocuments is schema-bound to CustomerId, so it comes off while the column changes. */
IF EXISTS (SELECT 1 FROM sys.security_predicates WHERE target_object_id = OBJECT_ID(N'dbo.EntityDocuments'))
   AND (COL_LENGTH(N'dbo.EntityDocuments', N'EmployeeId') IS NULL
        OR NOT EXISTS (SELECT 1 FROM sys.security_predicates WHERE target_object_id = OBJECT_ID(N'dbo.EntityDocuments')
                       AND CAST(predicate_definition AS NVARCHAR(400)) LIKE N'%fn_LocationAccess_EntityDocument%'))
    EXEC (N'ALTER SECURITY POLICY dbo.LocationPolicy DROP FILTER PREDICATE ON dbo.EntityDocuments;');
GO
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_EntityDocuments_ActiveType' AND object_id = OBJECT_ID(N'dbo.EntityDocuments'))
   AND COL_LENGTH(N'dbo.EntityDocuments', N'EmployeeId') IS NULL
    DROP INDEX UX_EntityDocuments_ActiveType ON dbo.EntityDocuments;
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_EntityDocuments_Holder' AND object_id = OBJECT_ID(N'dbo.EntityDocuments'))
   AND COL_LENGTH(N'dbo.EntityDocuments', N'EmployeeId') IS NULL
    DROP INDEX IX_EntityDocuments_Holder ON dbo.EntityDocuments;
GO
IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.EntityDocuments') AND name = N'CustomerId' AND is_nullable = 0)
    ALTER TABLE dbo.EntityDocuments ALTER COLUMN CustomerId INT NULL;
IF COL_LENGTH(N'dbo.EntityDocuments', N'EmployeeId') IS NULL
    ALTER TABLE dbo.EntityDocuments ADD EmployeeId INT NULL CONSTRAINT FK_EntityDocuments_Employees REFERENCES dbo.Employees (EmployeeId);
IF COL_LENGTH(N'dbo.EntityDocuments', N'EmployeeDependentId') IS NULL
    ALTER TABLE dbo.EntityDocuments ADD EmployeeDependentId INT NULL
        CONSTRAINT FK_EntityDocuments_EmployeeDependents REFERENCES dbo.EmployeeDependents (EmployeeDependentId);
GO
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_EntityDocuments_Owner')
    ALTER TABLE dbo.EntityDocuments ADD CONSTRAINT CK_EntityDocuments_Owner CHECK (
        (CustomerId IS NOT NULL AND EmployeeId IS NULL AND EmployeeDependentId IS NULL)
     OR (CustomerId IS NULL AND ContactId IS NULL AND FamilyMemberId IS NULL AND EmployeeId IS NOT NULL));
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_EntityDocuments_ActiveType' AND object_id = OBJECT_ID(N'dbo.EntityDocuments'))
    CREATE UNIQUE INDEX UX_EntityDocuments_ActiveType
        ON dbo.EntityDocuments (CustomerId, ContactId, FamilyMemberId, EmployeeId, EmployeeDependentId, DocumentTypeId)
        WHERE [Status] = N'Active' AND DocumentTypeId IS NOT NULL;
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_EntityDocuments_Holder' AND object_id = OBJECT_ID(N'dbo.EntityDocuments'))
    CREATE INDEX IX_EntityDocuments_Holder
        ON dbo.EntityDocuments (CustomerId, ContactId, FamilyMemberId, [Status], DocumentTypeId, ExpiryDate);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_EntityDocuments_Employee' AND object_id = OBJECT_ID(N'dbo.EntityDocuments'))
    CREATE INDEX IX_EntityDocuments_Employee ON dbo.EntityDocuments (EmployeeId, EmployeeDependentId, [Status], DocumentTypeId);
GO

/* ---------- branch filter: a document follows its customer's or its employee's branch ---------- */
IF OBJECT_ID(N'dbo.fn_LocationAccess_EntityDocument') IS NULL
    EXEC (N'CREATE FUNCTION dbo.fn_LocationAccess_EntityDocument(@CustomerId INT, @EmployeeId INT) RETURNS TABLE WITH SCHEMABINDING AS RETURN
    SELECT 1 AS ok WHERE APP_NAME() NOT LIKE N''BPLOC:%'' OR (@CustomerId IS NULL AND @EmployeeId IS NULL)
       OR EXISTS (SELECT 1 FROM dbo.Customers c CROSS APPLY dbo.fn_LocationAccess(c.BranchId) a WHERE c.CustomerId = @CustomerId)
       OR EXISTS (SELECT 1 FROM dbo.Employees e CROSS APPLY dbo.fn_LocationAccess(e.BranchId) a WHERE e.EmployeeId = @EmployeeId);');
GO
IF OBJECT_ID(N'dbo.LocationPolicy', N'SP') IS NOT NULL
BEGIN
    IF NOT EXISTS (SELECT 1 FROM sys.security_predicates WHERE target_object_id = OBJECT_ID(N'dbo.EntityDocuments'))
        EXEC (N'ALTER SECURITY POLICY dbo.LocationPolicy ADD FILTER PREDICATE dbo.fn_LocationAccess_EntityDocument(CustomerId, EmployeeId) ON dbo.EntityDocuments;');
    IF NOT EXISTS (SELECT 1 FROM sys.security_predicates WHERE target_object_id = OBJECT_ID(N'dbo.EmployeeDependents'))
        EXEC (N'ALTER SECURITY POLICY dbo.LocationPolicy ADD FILTER PREDICATE dbo.fn_LocationAccess_Employee(EmployeeId) ON dbo.EmployeeDependents;');
END
GO

/* ---------- the old-column mirror only handles customer documents ---------- */
DECLARE @t NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'dbo.trg_EntityDocuments_Mirror'));
IF @t IS NOT NULL AND CHARINDEX(N'FROM inserted WHERE CustomerId IS NOT NULL', @t) = 0
BEGIN
    SET @t = REPLACE(@t, N'DocumentTypeId FROM inserted', N'DocumentTypeId FROM inserted WHERE CustomerId IS NOT NULL');
    SET @t = REPLACE(@t, N'DocumentTypeId FROM deleted)', N'DocumentTypeId FROM deleted WHERE CustomerId IS NOT NULL)');
    DECLARE @i1 INT = CHARINDEX(N'TRIGGER dbo.', @t);   -- the real CREATE (a leading comment may also say "create")
    DECLARE @c1 INT = @i1 - CHARINDEX(N'ETAERC', REVERSE(LEFT(@t, @i1 - 1))) - 5;
    SET @t = STUFF(@t, @c1, @i1 - @c1, N'ALTER ');
    EXEC (@t);
END
GO

/* ---------- document procedures ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_EntityDocuments_Get @DocumentId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT d.DocumentId, d.CustomerId, d.ContactId, d.FamilyMemberId, d.DocumentTypeId, d.DocumentName, d.DocumentNumber,
           d.IssueDate, d.ExpiryDate, d.IssuingAuthorityId, a.Name AS IssuingAuthorityName, d.TrackExpiry, d.[Status],
           CASE WHEN d.ExpiryDate IS NULL THEN NULL ELSE DATEDIFF(DAY, CAST(DATEADD(HOUR, 4, SYSUTCDATETIME()) AS DATE), d.ExpiryDate) END AS DaysLeft,
           d.ReplacesDocumentId, d.Notes, t.LegacyCode, d.CreatedDate, d.ModifiedDate,
           d.EmployeeId, d.EmployeeDependentId   -- script 051: last, so callers reading by position are unaffected
    FROM dbo.EntityDocuments d
    LEFT JOIN dbo.IssuingAuthorities a ON a.IssuingAuthorityId = d.IssuingAuthorityId
    LEFT JOIN dbo.DocumentTypes t ON t.DocumentTypeId = d.DocumentTypeId
    WHERE d.DocumentId = @DocumentId;
END;
GO
CREATE OR ALTER PROCEDURE dbo.usp_EntityDocuments_List
    @CustomerId INT = NULL, @ContactId INT = NULL, @FamilyMemberId INT = NULL, @IncludeHistory BIT = 0,
    @EmployeeId INT = NULL, @EmployeeDependentId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT d.DocumentId, d.CustomerId, d.ContactId, d.FamilyMemberId, d.DocumentTypeId, d.DocumentName, d.DocumentNumber,
           d.IssueDate, d.ExpiryDate, d.IssuingAuthorityId, a.Name AS IssuingAuthorityName, d.TrackExpiry, d.[Status],
           CASE WHEN d.ExpiryDate IS NULL THEN NULL ELSE DATEDIFF(DAY, CAST(DATEADD(HOUR, 4, SYSUTCDATETIME()) AS DATE), d.ExpiryDate) END AS DaysLeft,
           d.ReplacesDocumentId, d.Notes, t.LegacyCode, d.CreatedDate, d.ModifiedDate,
           d.EmployeeId, d.EmployeeDependentId   -- script 051: last, so callers reading by position are unaffected
    FROM dbo.EntityDocuments d
    LEFT JOIN dbo.IssuingAuthorities a ON a.IssuingAuthorityId = d.IssuingAuthorityId
    LEFT JOIN dbo.DocumentTypes t ON t.DocumentTypeId = d.DocumentTypeId
    WHERE ((@CustomerId IS NOT NULL AND d.CustomerId = @CustomerId
            AND ISNULL(d.ContactId, 0) = ISNULL(@ContactId, 0) AND ISNULL(d.FamilyMemberId, 0) = ISNULL(@FamilyMemberId, 0))
        OR (@CustomerId IS NULL AND @EmployeeId IS NOT NULL AND d.EmployeeId = @EmployeeId
            AND ISNULL(d.EmployeeDependentId, 0) = ISNULL(@EmployeeDependentId, 0)))
      AND (@IncludeHistory = 1 OR d.[Status] = N'Active')
    ORDER BY CASE d.[Status] WHEN N'Active' THEN 0 ELSE 1 END, ISNULL(t.SortOrder, 1000), d.DocumentName, d.DocumentId DESC;
END;
GO
CREATE OR ALTER PROCEDURE dbo.usp_EntityDocuments_Insert
    @CustomerId INT = NULL, @ContactId INT = NULL, @FamilyMemberId INT = NULL, @DocumentTypeId INT = NULL,
    @DocumentName NVARCHAR(150), @DocumentNumber NVARCHAR(300) = NULL, @IssueDate DATE = NULL, @ExpiryDate DATE = NULL,
    @IssuingAuthorityId INT = NULL, @TrackExpiry BIT = 1, @Notes NVARCHAR(500) = NULL, @UserId INT = NULL,
    @ReplacesDocumentId INT = NULL, @EmployeeId INT = NULL, @EmployeeDependentId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF (@CustomerId IS NULL AND @EmployeeId IS NULL) OR (@CustomerId IS NOT NULL AND @EmployeeId IS NOT NULL)
        THROW 50400, N'A document belongs to one customer or to one of your employees.', 1;
    IF @CustomerId IS NOT NULL
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.Customers WHERE CustomerId = @CustomerId)
            THROW 50404, N'Customer not found.', 1;
        IF @ContactId IS NOT NULL AND @FamilyMemberId IS NOT NULL
            THROW 50400, N'A document belongs to the company, one employee or one dependent - not two.', 1;
        IF @ContactId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CustomerContacts WHERE ContactId = @ContactId AND CustomerId = @CustomerId)
            THROW 50400, N'That employee does not belong to this customer.', 1;
        IF @FamilyMemberId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CustomerFamilyMembers WHERE FamilyMemberId = @FamilyMemberId AND CustomerId = @CustomerId)
            THROW 50400, N'That dependent does not belong to this customer.', 1;
        SET @EmployeeDependentId = NULL;
    END
    ELSE
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM dbo.Employees WHERE EmployeeId = @EmployeeId)
            THROW 50404, N'Employee not found.', 1;
        IF @EmployeeDependentId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.EmployeeDependents WHERE EmployeeDependentId = @EmployeeDependentId AND EmployeeId = @EmployeeId)
            THROW 50400, N'That dependent does not belong to this employee.', 1;
        SELECT @ContactId = NULL, @FamilyMemberId = NULL;
    END
    IF @DocumentTypeId IS NOT NULL AND @ReplacesDocumentId IS NULL AND EXISTS (
        SELECT 1 FROM dbo.EntityDocuments WHERE DocumentTypeId = @DocumentTypeId AND [Status] = N'Active'
          AND ISNULL(CustomerId, 0) = ISNULL(@CustomerId, 0) AND ISNULL(EmployeeId, 0) = ISNULL(@EmployeeId, 0)
          AND ISNULL(ContactId, 0) = ISNULL(@ContactId, 0) AND ISNULL(FamilyMemberId, 0) = ISNULL(@FamilyMemberId, 0)
          AND ISNULL(EmployeeDependentId, 0) = ISNULL(@EmployeeDependentId, 0))
        THROW 50409, N'There is already an active document of this type. Use Renew to replace it.', 1;
    EXEC sys.sp_set_session_context N'BP_UserId', @UserId;
    INSERT dbo.EntityDocuments (CustomerId, ContactId, FamilyMemberId, EmployeeId, EmployeeDependentId, DocumentTypeId, DocumentName, DocumentNumber,
                                IssueDate, ExpiryDate, IssuingAuthorityId, TrackExpiry, [Status], ReplacesDocumentId, Notes, CreatedBy)
    VALUES (@CustomerId, @ContactId, @FamilyMemberId, @EmployeeId, @EmployeeDependentId, @DocumentTypeId, LTRIM(RTRIM(@DocumentName)),
            NULLIF(LTRIM(RTRIM(@DocumentNumber)), N''), @IssueDate, @ExpiryDate, @IssuingAuthorityId, ISNULL(@TrackExpiry, 1), N'Active',
            @ReplacesDocumentId, NULLIF(LTRIM(RTRIM(@Notes)), N''), @UserId);
    DECLARE @Id INT = SCOPE_IDENTITY();
    EXEC dbo.usp_EntityDocuments_Get @DocumentId = @Id;
END;
GO
CREATE OR ALTER PROCEDURE dbo.usp_EntityDocuments_Renew
    @DocumentId INT, @DocumentNumber NVARCHAR(300) = NULL, @IssueDate DATE = NULL, @ExpiryDate DATE = NULL,
    @IssuingAuthorityId INT = NULL, @TrackExpiry BIT = 1, @Notes NVARCHAR(500) = NULL, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Found BIT = 0, @CustomerId INT, @ContactId INT, @FamilyMemberId INT, @EmployeeId INT, @EmployeeDependentId INT,
            @TypeId INT, @Name NVARCHAR(150), @Status NVARCHAR(20);
    SELECT @Found = 1, @CustomerId = CustomerId, @ContactId = ContactId, @FamilyMemberId = FamilyMemberId, @EmployeeId = EmployeeId,
           @EmployeeDependentId = EmployeeDependentId, @TypeId = DocumentTypeId, @Name = DocumentName, @Status = [Status]
    FROM dbo.EntityDocuments WHERE DocumentId = @DocumentId;
    IF @Found = 0 THROW 50404, N'Document not found.', 1;
    IF @Status <> N'Active' THROW 50400, N'Only an active document can be renewed.', 1;
    BEGIN TRAN;
        EXEC sys.sp_set_session_context N'BP_UserId', @UserId;
        UPDATE dbo.EntityDocuments SET [Status] = N'Replaced', ModifiedBy = @UserId, ModifiedDate = SYSUTCDATETIME() WHERE DocumentId = @DocumentId;
        EXEC dbo.usp_EntityDocuments_Insert @CustomerId = @CustomerId, @ContactId = @ContactId, @FamilyMemberId = @FamilyMemberId,
             @EmployeeId = @EmployeeId, @EmployeeDependentId = @EmployeeDependentId,
             @DocumentTypeId = @TypeId, @DocumentName = @Name, @DocumentNumber = @DocumentNumber, @IssueDate = @IssueDate,
             @ExpiryDate = @ExpiryDate, @IssuingAuthorityId = @IssuingAuthorityId, @TrackExpiry = @TrackExpiry, @Notes = @Notes,
             @UserId = @UserId, @ReplacesDocumentId = @DocumentId;
    COMMIT;
END;
GO

/* ---------- copy the old employee documents in (once each) ---------- */
INSERT dbo.EntityDocuments (EmployeeId, DocumentTypeId, DocumentName, DocumentNumber, IssueDate, ExpiryDate, TrackExpiry, [Status], Notes)
SELECT ed.EmployeeId, t.DocumentTypeId, LEFT(LTRIM(RTRIM(ed.DocumentType)), 150), NULLIF(LTRIM(RTRIM(ed.DocumentNumber)), N''),
       ed.IssueDate, ed.ExpiryDate, 1,
       CASE WHEN ed.Status IN (N'Cancelled', N'Not Applicable') THEN ed.Status
            WHEN t.DocumentTypeId IS NOT NULL AND ROW_NUMBER() OVER (PARTITION BY ed.EmployeeId, t.DocumentTypeId ORDER BY ed.ExpiryDate DESC, ed.EmployeeDocumentId DESC) > 1
                 THEN N'Replaced'
            ELSE N'Active' END,
       LEFT(CONCAT(NULLIF(LTRIM(RTRIM(ed.Notes)), N''), CASE WHEN ed.DocumentLocation IS NOT NULL THEN CONCAT(N' (kept at: ', ed.DocumentLocation, N')') END), 500)
FROM dbo.EmployeeDocuments ed
LEFT JOIN dbo.DocumentTypes t ON t.Name = LTRIM(RTRIM(ed.DocumentType)) AND t.IsActive = 1
WHERE NULLIF(LTRIM(RTRIM(ed.DocumentType)), N'') IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM dbo.EntityDocuments x
                  WHERE x.EmployeeId = ed.EmployeeId AND x.DocumentName = LEFT(LTRIM(RTRIM(ed.DocumentType)), 150)
                    AND ISNULL(x.ExpiryDate, '19000101') = ISNULL(ed.ExpiryDate, '19000101'));
GO
/* Emirates ID and passport numbers from the employee form (kept protected, as stored) */
INSERT dbo.EntityDocuments (EmployeeId, DocumentTypeId, DocumentName, DocumentNumber, TrackExpiry, [Status], Notes)
SELECT e.EmployeeId, t.DocumentTypeId, t.Name, v.Number, 1, N'Active', N'Copied from the employee form; add the expiry date.'
FROM dbo.Employees e
CROSS APPLY (VALUES (N'RESIDENCY', e.EmiratesIdNo), (N'PASSPORT', e.PassportNo)) v(Code, Number)
INNER JOIN dbo.DocumentTypes t ON t.LegacyCode = v.Code
WHERE NULLIF(LTRIM(RTRIM(v.Number)), N'') IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM dbo.EntityDocuments x WHERE x.EmployeeId = e.EmployeeId AND x.EmployeeDependentId IS NULL
                    AND x.DocumentTypeId = t.DocumentTypeId AND x.[Status] = N'Active');
GO
UPDATE dbo.MenuItems SET IsActive = 0 WHERE LOWER(MenuKey) = N'employee-documents' AND IsActive = 1;
GO

/* ---------- employee procedures (name parts, WhatsApp, reports to) ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_Employees_CheckReportsTo @EmployeeId INT, @ReportsToEmployeeId INT
AS
BEGIN
    SET NOCOUNT ON;
    IF @ReportsToEmployeeId IS NULL RETURN;
    IF @ReportsToEmployeeId = @EmployeeId THROW 50410, N'An employee cannot report to themselves.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.Employees WHERE EmployeeId = @ReportsToEmployeeId) THROW 50410, N'Choose an existing employee for Reports to.', 1;
    -- no loops: walk up from the new manager
    DECLARE @m INT = @ReportsToEmployeeId, @n INT = 0;
    WHILE @m IS NOT NULL AND @n < 50
    BEGIN
        IF @m = @EmployeeId THROW 50410, N'That would make a reporting loop (the manager already reports to this employee).', 1;
        SELECT @m = ReportsToEmployeeId FROM dbo.Employees WHERE EmployeeId = @m;
        SET @n += 1;
    END
END;
GO
CREATE OR ALTER FUNCTION dbo.fn_PersonName(@First NVARCHAR(150), @Middle NVARCHAR(100), @Last NVARCHAR(100)) RETURNS NVARCHAR(400)
AS
BEGIN
    RETURN NULLIF(LTRIM(RTRIM(CONCAT(NULLIF(LTRIM(RTRIM(@First)), N''), N' ' + NULLIF(LTRIM(RTRIM(@Middle)), N''), N' ' + NULLIF(LTRIM(RTRIM(@Last)), N'')))), N'');
END;
GO
CREATE OR ALTER PROCEDURE dbo.usp_Employees_Read @Id INT = NULL, @PageNumber INT = NULL, @PageSize INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT e.EmployeeId, e.EmployeeCode, e.FullName, e.FirstName, e.MiddleName, e.LastName, e.Mobile, e.HasWhatsApp, e.WhatsAppNumber,
           e.Email, e.RoleId, e.JoinDate, e.IsActive, e.JobTitle, e.Department, e.EmploymentStatus, e.DateOfBirth, e.Nationality,
           e.Address, e.EmergencyContactName, e.EmergencyContactPhone, e.EmiratesIdNo, e.PassportNo, e.BiometricDeviceId,
           e.UserId, e.BranchId, (SELECT b.Name FROM dbo.Branches b WHERE b.BranchId = e.BranchId) AS BranchName,
           e.ReportsToEmployeeId, (SELECT m.FullName FROM dbo.Employees m WHERE m.EmployeeId = e.ReportsToEmployeeId) AS ReportsToName,
           e.CreatedDate, e.ModifiedDate,
           (SELECT COUNT(1) FROM dbo.Customers c WHERE c.AssignedEmployeeId = e.EmployeeId) AS CustomerCount
    FROM dbo.Employees e
    WHERE @Id IS NULL OR e.EmployeeId = @Id
    ORDER BY e.EmployeeId DESC
    OFFSET CASE WHEN @Id IS NULL THEN (ISNULL(@PageNumber, 1) - 1) * ISNULL(@PageSize, 25) ELSE 0 END ROWS
    FETCH NEXT CASE WHEN @Id IS NULL THEN ISNULL(@PageSize, 25) ELSE 1 END ROWS ONLY;
END;
GO
CREATE OR ALTER PROCEDURE dbo.usp_Employees_GetById @Id INT
AS
BEGIN
    SET NOCOUNT ON;
    EXEC dbo.usp_Employees_Read @Id = @Id;
END;
GO
CREATE OR ALTER PROCEDURE dbo.usp_Employees_GetPaged @PageNumber INT = 1, @PageSize INT = 25
AS
BEGIN
    SET NOCOUNT ON;
    IF @PageNumber < 1 SET @PageNumber = 1;
    IF @PageSize < 1 SET @PageSize = 25;
    IF @PageSize > 200 SET @PageSize = 200;
    SELECT COUNT(1) AS TotalCount FROM dbo.Employees;
    EXEC dbo.usp_Employees_Read @PageNumber = @PageNumber, @PageSize = @PageSize;
END;
GO
CREATE OR ALTER PROCEDURE dbo.usp_Employees_Insert
    @FullName nvarchar(150) = NULL, @Mobile nvarchar(20) = NULL, @Email nvarchar(150) = NULL, @RoleId int = NULL,
    @JoinDate date = NULL, @IsActive bit = 1, @JobTitle nvarchar(100) = NULL, @Department nvarchar(100) = NULL,
    @EmploymentStatus nvarchar(30) = N'Active', @DateOfBirth date = NULL, @Nationality nvarchar(80) = NULL,
    @Address nvarchar(500) = NULL, @EmergencyContactName nvarchar(150) = NULL, @EmergencyContactPhone nvarchar(20) = NULL,
    @EmiratesIdNo nvarchar(300) = NULL, @PassportNo nvarchar(300) = NULL, @BiometricDeviceId nvarchar(40) = NULL,
    @UserId int = NULL, @BranchId int = NULL,
    @FirstName nvarchar(150) = NULL, @MiddleName nvarchar(100) = NULL, @LastName nvarchar(100) = NULL,
    @HasWhatsApp bit = NULL, @WhatsAppNumber nvarchar(20) = NULL, @ReportsToEmployeeId int = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Built NVARCHAR(400) = dbo.fn_PersonName(@FirstName, @MiddleName, @LastName);
    SET @FullName = LEFT(COALESCE(@Built, NULLIF(LTRIM(RTRIM(@FullName)), N'')), 150);
    IF @FullName IS NULL THROW 50400, N'Enter the employee''s first name.', 1;
    IF @ReportsToEmployeeId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.Employees WHERE EmployeeId = @ReportsToEmployeeId)
        THROW 50410, N'Choose an existing employee for Reports to.', 1;
    INSERT INTO dbo.Employees (FullName, FirstName, MiddleName, LastName, Mobile, HasWhatsApp, WhatsAppNumber, Email, RoleId, JoinDate, IsActive,
        JobTitle, Department, EmploymentStatus, DateOfBirth, Nationality, Address, EmergencyContactName, EmergencyContactPhone,
        EmiratesIdNo, PassportNo, BiometricDeviceId, UserId, ReportsToEmployeeId)
    VALUES (@FullName, COALESCE(NULLIF(LTRIM(RTRIM(@FirstName)), N''), @FullName), NULLIF(LTRIM(RTRIM(@MiddleName)), N''), NULLIF(LTRIM(RTRIM(@LastName)), N''),
        @Mobile, ISNULL(@HasWhatsApp, 1), CASE WHEN ISNULL(@HasWhatsApp, 1) = 1 THEN NULL ELSE NULLIF(LTRIM(RTRIM(@WhatsAppNumber)), N'') END,
        @Email, @RoleId, @JoinDate, @IsActive, @JobTitle, @Department, @EmploymentStatus, @DateOfBirth, @Nationality, @Address,
        @EmergencyContactName, @EmergencyContactPhone, @EmiratesIdNo, @PassportNo, @BiometricDeviceId, @UserId, @ReportsToEmployeeId);
    DECLARE @NewId int = CONVERT(int, SCOPE_IDENTITY());
    UPDATE dbo.Employees SET BranchId = COALESCE(@BranchId, (SELECT TOP (1) BranchId FROM dbo.Branches WHERE IsHeadOffice = 1)) WHERE EmployeeId = @NewId;
    UPDATE dbo.Employees SET EmployeeCode = N'EMP-' + RIGHT(N'0000' + CAST(EmployeeId AS nvarchar(10)), 4) WHERE EmployeeId = @NewId;
    EXEC dbo.usp_Employees_Read @Id = @NewId;
END;
GO
CREATE OR ALTER PROCEDURE dbo.usp_Employees_Update
    @Id int, @FullName nvarchar(150) = NULL, @Mobile nvarchar(20) = NULL, @Email nvarchar(150) = NULL, @RoleId int = NULL,
    @JoinDate date = NULL, @IsActive bit = 1, @JobTitle nvarchar(100) = NULL, @Department nvarchar(100) = NULL,
    @EmploymentStatus nvarchar(30) = N'Active', @DateOfBirth date = NULL, @Nationality nvarchar(80) = NULL,
    @Address nvarchar(500) = NULL, @EmergencyContactName nvarchar(150) = NULL, @EmergencyContactPhone nvarchar(20) = NULL,
    @EmiratesIdNo nvarchar(300) = NULL, @PassportNo nvarchar(300) = NULL, @BiometricDeviceId nvarchar(40) = NULL,
    @UserId int = NULL, @BranchId int = NULL,
    @FirstName nvarchar(150) = NULL, @MiddleName nvarchar(100) = NULL, @LastName nvarchar(100) = NULL,
    @HasWhatsApp bit = NULL, @WhatsAppNumber nvarchar(20) = NULL, @ReportsToEmployeeId int = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    -- name parts sent: the full name is built from them; only a full name sent (older screens): it is kept as the first name
    DECLARE @Built NVARCHAR(400) = dbo.fn_PersonName(@FirstName, @MiddleName, @LastName);
    IF @Built IS NULL AND NULLIF(LTRIM(RTRIM(@FullName)), N'') IS NULL THROW 50400, N'Enter the employee''s first name.', 1;
    EXEC dbo.usp_Employees_CheckReportsTo @EmployeeId = @Id, @ReportsToEmployeeId = @ReportsToEmployeeId;
    IF @BranchId IS NOT NULL UPDATE dbo.Employees SET BranchId = @BranchId WHERE EmployeeId = @Id;
    UPDATE dbo.Employees
    SET FullName = LEFT(COALESCE(@Built, LTRIM(RTRIM(@FullName))), 150),
        FirstName = CASE WHEN @Built IS NOT NULL THEN NULLIF(LTRIM(RTRIM(@FirstName)), N'')
                         WHEN LTRIM(RTRIM(@FullName)) <> FullName THEN LTRIM(RTRIM(@FullName)) ELSE FirstName END,
        MiddleName = CASE WHEN @Built IS NOT NULL THEN NULLIF(LTRIM(RTRIM(@MiddleName)), N'')
                          WHEN LTRIM(RTRIM(@FullName)) <> FullName THEN NULL ELSE MiddleName END,
        LastName = CASE WHEN @Built IS NOT NULL THEN NULLIF(LTRIM(RTRIM(@LastName)), N'')
                        WHEN LTRIM(RTRIM(@FullName)) <> FullName THEN NULL ELSE LastName END,
        HasWhatsApp = CASE WHEN @HasWhatsApp IS NULL THEN HasWhatsApp ELSE @HasWhatsApp END,
        WhatsAppNumber = CASE WHEN @HasWhatsApp IS NULL THEN WhatsAppNumber WHEN @HasWhatsApp = 1 THEN NULL ELSE NULLIF(LTRIM(RTRIM(@WhatsAppNumber)), N'') END,
        ReportsToEmployeeId = @ReportsToEmployeeId,
        Mobile = @Mobile, Email = @Email, RoleId = @RoleId, JoinDate = @JoinDate, IsActive = @IsActive, JobTitle = @JobTitle,
        Department = @Department, EmploymentStatus = @EmploymentStatus, DateOfBirth = @DateOfBirth, Nationality = @Nationality,
        Address = @Address, EmergencyContactName = @EmergencyContactName, EmergencyContactPhone = @EmergencyContactPhone,
        EmiratesIdNo = @EmiratesIdNo, PassportNo = @PassportNo, BiometricDeviceId = @BiometricDeviceId, UserId = @UserId,
        ModifiedDate = SYSUTCDATETIME()
    WHERE EmployeeId = @Id;
    EXEC dbo.usp_Employees_Read @Id = @Id;
END;
GO
CREATE OR ALTER PROCEDURE dbo.usp_Employees_Delete @Id int
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    BEGIN TRAN;
        UPDATE dbo.Employees SET ReportsToEmployeeId = NULL WHERE ReportsToEmployeeId = @Id;
        DELETE FROM dbo.EntityDocuments WHERE EmployeeId = @Id;      -- their documents and their dependents' documents
        DELETE FROM dbo.EmployeeDependents WHERE EmployeeId = @Id;
        DELETE FROM dbo.Employees WHERE EmployeeId = @Id;
        DECLARE @n INT = @@ROWCOUNT;
    COMMIT;
    SELECT @n AS AffectedRows;
END;
GO

/* ---------- expiring documents: own staff listed, manager alerts ---------- */
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE parent_object_id = OBJECT_ID(N'dbo.DocumentExpiryAlerts')
           AND definition NOT LIKE N'%Manager%' AND definition LIKE N'%Audience%')
BEGIN
    DECLARE @ck SYSNAME = (SELECT TOP (1) name FROM sys.check_constraints WHERE parent_object_id = OBJECT_ID(N'dbo.DocumentExpiryAlerts') AND definition LIKE N'%Audience%');
    EXEC (N'ALTER TABLE dbo.DocumentExpiryAlerts DROP CONSTRAINT ' + @ck);
    ALTER TABLE dbo.DocumentExpiryAlerts ADD CONSTRAINT CK_DocumentExpiryAlerts_Audience CHECK (Audience IN (N'Customer', N'Staff', N'Manager'));
END
GO
CREATE OR ALTER VIEW dbo.vw_ExpiringDocuments
AS
SELECT d.DocumentId, d.DocumentTypeId, d.DocumentName, d.DocumentNumber, d.ExpiryDate,
       DATEDIFF(DAY, CAST(DATEADD(HOUR, 4, SYSUTCDATETIME()) AS DATE), d.ExpiryDate) AS DaysLeft,
       cu.CustomerId, cu.CustomerName, cu.CustomerCode, ISNULL(cp.CustomerKind, N'Company') AS CustomerKind,
       CASE WHEN d.ContactId IS NOT NULL THEN N'Employee'
            WHEN d.FamilyMemberId IS NOT NULL THEN N'Dependent'
            WHEN cp.CustomerKind = N'Individual' THEN N'Individual'
            ELSE N'Company' END AS HolderKind,
       CASE WHEN d.ContactId IS NOT NULL THEN ISNULL(NULLIF(LTRIM(RTRIM(CONCAT(ec.FirstName, N' ', ec.LastName))), N''), ec.ContactName)
            WHEN d.FamilyMemberId IS NOT NULL THEN ISNULL(NULLIF(LTRIM(RTRIM(CONCAT(fm.FirstName, N' ', fm.LastName))), N''), fm.Name)
            ELSE cu.CustomerName END AS HolderName,
       d.ContactId, d.FamilyMemberId, dt.LegacyCode,
       ISNULL(ccs.IsContract, 0) AS IsContract, ccs.ContractDiscountPercent,
       q.SalesQuotationId, q.QuoteNo, q.QuotationStatus,
       CAST(NULL AS INT) AS EmployeeId, CAST(NULL AS INT) AS EmployeeDependentId
FROM dbo.EntityDocuments d
LEFT JOIN dbo.Customers c ON c.CustomerId = d.CustomerId
LEFT JOIN dbo.CustomerContacts ec ON ec.ContactId = d.ContactId
LEFT JOIN dbo.CustomerFamilyMembers fm ON fm.FamilyMemberId = d.FamilyMemberId
INNER JOIN dbo.Customers cu ON cu.CustomerId = ISNULL(c.CustomerId, ISNULL(ec.CustomerId, fm.CustomerId))
LEFT JOIN dbo.CustomerProfiles cp ON cp.CustomerId = cu.CustomerId
LEFT JOIN dbo.DocumentTypes dt ON dt.DocumentTypeId = d.DocumentTypeId
LEFT JOIN dbo.vw_CustomerContractStatus ccs ON ccs.CustomerId = cu.CustomerId
OUTER APPLY (SELECT TOP (1) sq.SalesQuotationId, sq.QuoteNo, sq.QuotationStatus
             FROM dbo.SalesQuotations sq
             WHERE sq.SourceDocumentId = d.DocumentId AND sq.QuotationStatus <> N'Rejected'
             ORDER BY sq.SalesQuotationId DESC) q
WHERE d.Status = N'Active' AND d.TrackExpiry = 1 AND d.ExpiryDate IS NOT NULL AND cu.IsActive = 1
  AND (d.ContactId IS NULL OR ec.IsActive = 1)
  AND (d.FamilyMemberId IS NULL OR fm.IsActive = 1)
UNION ALL
/* your own employees and their dependents: no customer, no quotation */
SELECT d.DocumentId, d.DocumentTypeId, d.DocumentName, d.DocumentNumber, d.ExpiryDate,
       DATEDIFF(DAY, CAST(DATEADD(HOUR, 4, SYSUTCDATETIME()) AS DATE), d.ExpiryDate),
       NULL, NULL, NULL, NULL,
       CASE WHEN d.EmployeeDependentId IS NOT NULL THEN N'Own staff dependent' ELSE N'Own staff' END,
       CASE WHEN d.EmployeeDependentId IS NOT NULL THEN dp.Name + N' (dependent of ' + e.FullName + N')' ELSE e.FullName END,
       NULL, NULL, dt.LegacyCode, 0, NULL, NULL, NULL, NULL,
       d.EmployeeId, d.EmployeeDependentId
FROM dbo.EntityDocuments d
INNER JOIN dbo.Employees e ON e.EmployeeId = d.EmployeeId
LEFT JOIN dbo.EmployeeDependents dp ON dp.EmployeeDependentId = d.EmployeeDependentId
LEFT JOIN dbo.DocumentTypes dt ON dt.DocumentTypeId = d.DocumentTypeId
WHERE d.CustomerId IS NULL AND d.Status = N'Active' AND d.TrackExpiry = 1 AND d.ExpiryDate IS NOT NULL AND e.IsActive = 1
  AND (d.EmployeeDependentId IS NULL OR dp.IsActive = 1);
GO
CREATE OR ALTER PROCEDURE dbo.usp_ExpiringDocuments_List
    @Days INT = 90
AS
BEGIN
    SET NOCOUNT ON;
    SELECT v.DocumentId, v.DocumentTypeId, v.DocumentName, v.DocumentNumber, v.ExpiryDate, v.DaysLeft,
           v.CustomerId, v.CustomerName, v.CustomerCode, v.CustomerKind, v.HolderKind, v.HolderName,
           v.IsContract, v.ContractDiscountPercent, v.SalesQuotationId, v.QuoteNo, v.QuotationStatus,
           (SELECT COUNT(*) FROM dbo.DocumentTypeServices s WHERE s.DocumentTypeId = v.DocumentTypeId) AS ServiceCount,
           v.EmployeeId
    FROM dbo.vw_ExpiringDocuments v
    WHERE v.DaysLeft <= @Days
    ORDER BY v.DaysLeft, v.CustomerName, v.HolderName;
END
GO
/* the sales users' alert and the quotation draft are for customer documents only */
DECLARE @p NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_ExpiringDocuments_StaffAlerts'));
IF @p IS NOT NULL AND CHARINDEX(N'v.CustomerId IS NOT NULL', @p) = 0
BEGIN
    SET @p = REPLACE(@p, N'WHERE v.DaysLeft <= 90 AND v.DaysLeft >= -30', N'WHERE v.CustomerId IS NOT NULL AND v.DaysLeft <= 90 AND v.DaysLeft >= -30');
    DECLARE @i2 INT = CHARINDEX(N'PROCEDURE dbo.', @p);   -- the real CREATE (a leading comment may also say "create")
    DECLARE @c2 INT = @i2 - CHARINDEX(N'ETAERC', REVERSE(LEFT(@p, @i2 - 1))) - 5;
    SET @p = STUFF(@p, @c2, @i2 - @c2, N'ALTER ');
    EXEC (@p);
END
GO
DECLARE @p NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_ExpiringDocuments_QuotationDraft'));
IF @p IS NOT NULL AND CHARINDEX(N'DocumentId = @DocumentId AND CustomerId IS NOT NULL', @p) = 0
BEGIN
    SET @p = REPLACE(@p, N'IF NOT EXISTS (SELECT 1 FROM dbo.vw_ExpiringDocuments WHERE DocumentId = @DocumentId)',
                         N'IF NOT EXISTS (SELECT 1 FROM dbo.vw_ExpiringDocuments WHERE DocumentId = @DocumentId AND CustomerId IS NOT NULL)');
    DECLARE @i3 INT = CHARINDEX(N'PROCEDURE dbo.', @p);   -- the real CREATE (a leading comment may also say "create")
    DECLARE @c3 INT = @i3 - CHARINDEX(N'ETAERC', REVERSE(LEFT(@p, @i3 - 1))) - 5;
    SET @p = STUFF(@p, @c3, @i3 - @c3, N'ALTER ');
    EXEC (@p);
END
GO
/* daily: own-staff documents at 90 / 60 / 30 / 0 days (and up to 30 days after expiry), once per step.
   Bell to the reporting manager and to the employee (when they have a CRM login); no manager login: users who can
   edit Employees, and Admin. Returns the e-mails to send (manager, else those users). */
CREATE OR ALTER PROCEDURE dbo.usp_ExpiringDocuments_OwnStaffAlerts
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Due TABLE (DocumentId INT PRIMARY KEY, ExpiryDate DATE, Step INT, EmployeeId INT, ManagerUserId INT NULL,
                        ManagerEmail NVARCHAR(150) NULL, ManagerName NVARCHAR(150) NULL, OwnUserId INT NULL,
                        Title NVARCHAR(200), Body NVARCHAR(1000));
    INSERT @Due (DocumentId, ExpiryDate, Step, EmployeeId, ManagerUserId, ManagerEmail, ManagerName, OwnUserId, Title, Body)
    SELECT v.DocumentId, v.ExpiryDate, s.Step, v.EmployeeId,
           mu.UserId, COALESCE(NULLIF(LTRIM(RTRIM(m.Email)), N''), mu.Email), m.FullName,
           ou.UserId,
           LEFT(v.DocumentName + N' of ' + v.HolderName + CASE WHEN v.DaysLeft < 0 THEN N' has expired' WHEN v.DaysLeft = 0 THEN N' expires today'
                ELSE N' expires in ' + CONVERT(NVARCHAR(10), v.DaysLeft) + N' day(s)' END, 200),
           LEFT(N'Own staff document. Expiry ' + CONVERT(NVARCHAR(10), v.ExpiryDate, 103) + N'. Please arrange the renewal.', 1000)
    FROM dbo.vw_ExpiringDocuments v
    INNER JOIN dbo.Employees e ON e.EmployeeId = v.EmployeeId
    LEFT JOIN dbo.Employees m ON m.EmployeeId = e.ReportsToEmployeeId AND m.IsActive = 1
    LEFT JOIN dbo.Users mu ON mu.UserId = m.UserId AND mu.Status = N'Active'
    LEFT JOIN dbo.Users ou ON ou.UserId = e.UserId AND ou.Status = N'Active'
    CROSS APPLY (SELECT MIN(x.Step) AS Step FROM (VALUES (90), (60), (30), (0)) x(Step) WHERE v.DaysLeft <= x.Step) s
    WHERE v.EmployeeId IS NOT NULL AND v.DaysLeft <= 90 AND v.DaysLeft >= -30 AND s.Step IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM dbo.DocumentExpiryAlerts a
                      WHERE a.DocumentId = v.DocumentId AND a.ExpiryDate = v.ExpiryDate AND a.Audience = N'Manager' AND a.Step <= s.Step);

    DECLARE @Fallback TABLE (UserId INT PRIMARY KEY, Email NVARCHAR(150) NULL, Name NVARCHAR(150) NULL);
    INSERT @Fallback (UserId, Email, Name)
    SELECT u.UserId, u.Email, u.Email
    FROM dbo.Users u
    INNER JOIN dbo.Roles ro ON ro.RoleId = u.RoleId
    WHERE u.Status = N'Active' AND ro.IsActive = 1
      AND (ro.RoleName = N'Admin'
           OR EXISTS (SELECT 1 FROM dbo.RolePermissions rp WHERE rp.RoleId = ro.RoleId AND LOWER(rp.MenuKey) = N'employees' AND rp.CanEdit = 1));

    DECLARE @Recipients TABLE (DocumentId INT, UserId INT, PRIMARY KEY (DocumentId, UserId));
    INSERT @Recipients (DocumentId, UserId) SELECT DocumentId, ManagerUserId FROM @Due WHERE ManagerUserId IS NOT NULL;
    INSERT @Recipients (DocumentId, UserId)
    SELECT d.DocumentId, f.UserId FROM @Due d CROSS JOIN @Fallback f
    WHERE d.ManagerUserId IS NULL AND NOT EXISTS (SELECT 1 FROM @Recipients r WHERE r.DocumentId = d.DocumentId AND r.UserId = f.UserId);
    INSERT @Recipients (DocumentId, UserId)
    SELECT d.DocumentId, d.OwnUserId FROM @Due d
    WHERE d.OwnUserId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM @Recipients r WHERE r.DocumentId = d.DocumentId AND r.UserId = d.OwnUserId);

    BEGIN TRANSACTION;
        INSERT dbo.UserNotifications (UserId, Title, Body, Link)
        SELECT r.UserId, d.Title, d.Body, N'/notifications?tab=documents&document=' + CONVERT(NVARCHAR(20), d.DocumentId)
        FROM @Recipients r INNER JOIN @Due d ON d.DocumentId = r.DocumentId;
        INSERT dbo.DocumentExpiryAlerts (DocumentId, ExpiryDate, Step, Audience, Recipient)
        SELECT DocumentId, ExpiryDate, Step, N'Manager', LEFT(ManagerEmail, 150) FROM @Due;
    COMMIT TRANSACTION;

    -- e-mails: the manager's, or (no manager login) the users who look after employees
    SELECT d.DocumentId, d.Title, d.Body, d.ManagerEmail AS Email, ISNULL(d.ManagerName, N'') AS Name
    FROM @Due d WHERE d.ManagerUserId IS NOT NULL AND NULLIF(LTRIM(RTRIM(d.ManagerEmail)), N'') IS NOT NULL
    UNION ALL
    SELECT d.DocumentId, d.Title, d.Body, f.Email, N''
    FROM @Due d CROSS JOIN @Fallback f
    WHERE d.ManagerUserId IS NULL AND NULLIF(LTRIM(RTRIM(f.Email)), N'') IS NOT NULL;
END;
GO

PRINT N'051 Own company employees: done.';
