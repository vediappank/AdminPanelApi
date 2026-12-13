/* =====================================================================================================================
   049 Expiring documents -> quotation (Phase 5)
   * DocumentTypeServices: the services needed for a document type, each for New, Renewal or Both.
   * SalesQuotations.SourceDocumentId / SalesQuotationItems.HolderName: a quotation raised for an expiring document,
     its lines labelled with whose document it is (company, employee, dependent, individual).
   * vw_ExpiringDocuments: every tracked, active document expiring within 90 days or already expired.
   * Staff alert (bell) at 90 / 60 / 30 / 0 days to users who can add Sale Quotations (and Admin), once per step,
     until a quotation is raised. DocumentExpiryAlerts remembers what was sent (staff and customer).
   Re-runnable.
   ===================================================================================================================== */
SET NOCOUNT ON;
GO

IF OBJECT_ID(N'dbo.DocumentTypeServices', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.DocumentTypeServices
    (
        DocumentTypeServiceId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_DocumentTypeServices PRIMARY KEY,
        DocumentTypeId INT NOT NULL CONSTRAINT FK_DocumentTypeServices_Type REFERENCES dbo.DocumentTypes (DocumentTypeId) ON DELETE CASCADE,
        ServiceId INT NOT NULL CONSTRAINT FK_DocumentTypeServices_Service REFERENCES dbo.Services (ServiceId) ON DELETE CASCADE,
        AppliesTo NVARCHAR(10) NOT NULL CONSTRAINT DF_DocumentTypeServices_AppliesTo DEFAULT (N'Both'),
        CreatedDate DATETIME2 NOT NULL CONSTRAINT DF_DocumentTypeServices_Created DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT CK_DocumentTypeServices_AppliesTo CHECK (AppliesTo IN (N'New', N'Renewal', N'Both')),
        CONSTRAINT UQ_DocumentTypeServices UNIQUE (DocumentTypeId, ServiceId)
    );
END;
GO

IF COL_LENGTH(N'dbo.SalesQuotations', N'SourceDocumentId') IS NULL
    ALTER TABLE dbo.SalesQuotations ADD SourceDocumentId INT NULL
        CONSTRAINT FK_SalesQuotations_SourceDocument REFERENCES dbo.EntityDocuments (DocumentId);
GO
IF COL_LENGTH(N'dbo.SalesQuotations', N'SourceMode') IS NULL
    ALTER TABLE dbo.SalesQuotations ADD SourceMode NVARCHAR(10) NULL;   -- New / Renewal
GO
IF COL_LENGTH(N'dbo.SalesQuotationItems', N'HolderName') IS NULL
    ALTER TABLE dbo.SalesQuotationItems ADD HolderName NVARCHAR(200) NULL;
GO

IF OBJECT_ID(N'dbo.DocumentExpiryAlerts', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.DocumentExpiryAlerts
    (
        DocumentExpiryAlertId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_DocumentExpiryAlerts PRIMARY KEY,
        DocumentId INT NOT NULL CONSTRAINT FK_DocumentExpiryAlerts_Document REFERENCES dbo.EntityDocuments (DocumentId) ON DELETE CASCADE,
        ExpiryDate DATE NOT NULL,
        Step INT NOT NULL,                    -- 90 / 60 / 30 / 0 days before
        Audience NVARCHAR(10) NOT NULL,       -- Staff / Customer
        Recipient NVARCHAR(254) NULL,         -- e-mail address (customer)
        Status NVARCHAR(10) NOT NULL CONSTRAINT DF_DocumentExpiryAlerts_Status DEFAULT (N'SENT'),
        ErrorMessage NVARCHAR(500) NULL,
        CreatedDate DATETIME2 NOT NULL CONSTRAINT DF_DocumentExpiryAlerts_Created DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT CK_DocumentExpiryAlerts_Audience CHECK (Audience IN (N'Staff', N'Customer'))
    );
    CREATE INDEX IX_DocumentExpiryAlerts_Document ON dbo.DocumentExpiryAlerts (DocumentId, ExpiryDate, Step, Audience);
END;
GO

/* ---------- menu: Document Services (next to Document Types); permissions copied from Document Types ---------- */
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'document-type-services')
BEGIN
    DECLARE @Parent INT, @App NVARCHAR(30), @Group NVARCHAR(100), @Order INT;
    SELECT TOP (1) @Parent = ParentMenuItemId, @App = ApplicationCode, @Group = MenuGroup, @Order = DisplayOrder
    FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'document-types' ORDER BY MenuItemId;
    INSERT dbo.MenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
    VALUES (N'document-type-services', N'Document Services', N'playlist_add_check', NULL, 1, ISNULL(@Group, N'customer'), N'/document-type-services', ISNULL(@Order, 0), ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
END;
GO
IF OBJECT_ID(N'dbo.RolePermissions', N'U') IS NOT NULL
    INSERT dbo.RolePermissions (RoleId, MenuKey, CanView, CanAdd, CanEdit, CanDelete, CanImport, CanExport)
    SELECT rp.RoleId, N'document-type-services', rp.CanView, rp.CanAdd, rp.CanEdit, rp.CanDelete, 0, 0
    FROM dbo.RolePermissions rp
    WHERE LOWER(rp.MenuKey) = N'document-types'
      AND NOT EXISTS (SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleId = rp.RoleId AND LOWER(x.MenuKey) = N'document-type-services');
GO

/* ---------- every tracked, active document with an expiry date; DaysLeft in UAE time ---------- */
CREATE OR ALTER VIEW dbo.vw_ExpiringDocuments
AS
SELECT d.DocumentId, d.DocumentTypeId, d.DocumentName, d.DocumentNumber, d.ExpiryDate,
       DATEDIFF(DAY, CAST(DATEADD(HOUR, 4, SYSUTCDATETIME()) AS DATE), d.ExpiryDate) AS DaysLeft,
       ISNULL(c.CustomerId, ISNULL(ec.CustomerId, fm.CustomerId)) AS CustomerId,
       cu.CustomerName, cu.CustomerCode, ISNULL(cp.CustomerKind, N'Company') AS CustomerKind,
       CASE WHEN d.ContactId IS NOT NULL THEN N'Employee'
            WHEN d.FamilyMemberId IS NOT NULL THEN N'Dependent'
            WHEN cp.CustomerKind = N'Individual' THEN N'Individual'
            ELSE N'Company' END AS HolderKind,
       CASE WHEN d.ContactId IS NOT NULL THEN ISNULL(NULLIF(LTRIM(RTRIM(CONCAT(ec.FirstName, N' ', ec.LastName))), N''), ec.ContactName)
            WHEN d.FamilyMemberId IS NOT NULL THEN ISNULL(NULLIF(LTRIM(RTRIM(CONCAT(fm.FirstName, N' ', fm.LastName))), N''), fm.Name)
            ELSE cu.CustomerName END AS HolderName,
       d.ContactId, d.FamilyMemberId, dt.LegacyCode,
       ISNULL(ccs.IsContract, 0) AS IsContract, ccs.ContractDiscountPercent,
       q.SalesQuotationId, q.QuoteNo, q.QuotationStatus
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
  AND (d.FamilyMemberId IS NULL OR fm.IsActive = 1);
GO

/* ---------- Expiring Documents tab: expiring within @Days or expired ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_ExpiringDocuments_List
    @Days INT = 90
AS
BEGIN
    SET NOCOUNT ON;
    SELECT v.DocumentId, v.DocumentTypeId, v.DocumentName, v.DocumentNumber, v.ExpiryDate, v.DaysLeft,
           v.CustomerId, v.CustomerName, v.CustomerCode, v.CustomerKind, v.HolderKind, v.HolderName,
           v.IsContract, v.ContractDiscountPercent, v.SalesQuotationId, v.QuoteNo, v.QuotationStatus,
           (SELECT COUNT(*) FROM dbo.DocumentTypeServices s WHERE s.DocumentTypeId = v.DocumentTypeId) AS ServiceCount
    FROM dbo.vw_ExpiringDocuments v
    WHERE v.DaysLeft <= @Days
    ORDER BY v.DaysLeft, v.CustomerName, v.HolderName;
END
GO

/* ---------- the Create quotation window: the document, and its services for New / Renewal with prices ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_ExpiringDocuments_QuotationDraft
    @DocumentId INT, @Mode NVARCHAR(10) = N'Renewal', @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.vw_ExpiringDocuments WHERE DocumentId = @DocumentId)
        THROW 50070, 'This document is not tracked or no longer active.', 1;
    SELECT v.DocumentId, v.DocumentTypeId, v.DocumentName, v.DocumentNumber, v.ExpiryDate, v.DaysLeft,
           v.CustomerId, v.CustomerName, v.HolderKind, v.HolderName, v.IsContract, v.ContractDiscountPercent,
           v.SalesQuotationId, v.QuoteNo,
           COALESCE((SELECT TOP (1) e.EmployeeId FROM dbo.Employees e WHERE e.UserId = @UserId AND e.IsActive = 1),
                    cu.AssignedEmployeeId) AS SalespersonEmployeeId
    FROM dbo.vw_ExpiringDocuments v
    INNER JOIN dbo.Customers cu ON cu.CustomerId = v.CustomerId
    WHERE v.DocumentId = @DocumentId;

    DECLARE @Pct DECIMAL(5,2) = (SELECT CASE WHEN IsContract = 1 THEN ISNULL(ContractDiscountPercent, 0) ELSE 0 END
                                 FROM dbo.vw_ExpiringDocuments WHERE DocumentId = @DocumentId);
    SELECT s.ServiceId, s.ServiceName, c.CategoryName, sc.SubCategoryName, m.AppliesTo,
           s.Amount AS ListAmount,
           ROUND(s.Amount * (100 - ISNULL(@Pct, 0)) / 100.0, 2) AS Amount,
           s.VAT AS VatPercent
    FROM dbo.DocumentTypeServices m
    INNER JOIN dbo.EntityDocuments d ON d.DocumentId = @DocumentId AND d.DocumentTypeId = m.DocumentTypeId
    INNER JOIN dbo.Services s ON s.ServiceId = m.ServiceId AND s.IsActive = 1
    INNER JOIN dbo.ServiceCategories c ON c.CategoryId = s.CategoryId
    INNER JOIN dbo.ServiceSubCategories sc ON sc.SubCategoryId = s.SubCategoryId
    WHERE m.AppliesTo = N'Both' OR m.AppliesTo = @Mode
    ORDER BY c.CategoryName, sc.SubCategoryName, s.ServiceName;
END
GO

/* ---------- Create quotation: a confirmed sale + draft quotation for the document's customer, lines labelled with the holder ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_ExpiringDocuments_CreateQuotation
    @DocumentId INT, @Mode NVARCHAR(10), @SalespersonEmployeeId INT, @ItemsJson NVARCHAR(MAX), @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @CustomerId INT, @Holder NVARCHAR(200), @HolderKind NVARCHAR(20), @DocName NVARCHAR(200), @Expiry DATE, @Open NVARCHAR(20);
    SELECT @CustomerId = CustomerId, @Holder = HolderName, @HolderKind = HolderKind, @DocName = DocumentName, @Expiry = ExpiryDate, @Open = QuoteNo
    FROM dbo.vw_ExpiringDocuments WHERE DocumentId = @DocumentId;
    IF @CustomerId IS NULL THROW 50070, 'This document is not tracked or no longer active.', 1;
    IF @Open IS NOT NULL THROW 50071, 'A quotation is already open for this document. Open it from the list, or reject it first.', 1;
    IF @Mode NOT IN (N'New', N'Renewal') THROW 50072, 'Choose Renewal or New.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.Employees WHERE EmployeeId = @SalespersonEmployeeId)
        THROW 50073, 'Choose the salesperson for this quotation.', 1;
    IF ISJSON(@ItemsJson) <> 1 OR NOT EXISTS (SELECT 1 FROM OPENJSON(@ItemsJson))
        THROW 50022, 'A quotation needs at least one service line.', 1;

    DECLARE @Label NVARCHAR(200) = LEFT(@Holder + CASE WHEN @HolderKind IN (N'Employee', N'Dependent') THEN N' (' + LOWER(@HolderKind) + N')' ELSE N'' END, 200);
    DECLARE @Sale INT, @Quote INT;
    DECLARE @q TABLE (SalesQuotationId INT);
    BEGIN TRANSACTION;
        INSERT dbo.SalesOpportunities (CustomerId, SalespersonEmployeeId, CustomerRequirements, Priority, SalesStatus)
        VALUES (@CustomerId, @SalespersonEmployeeId,
                LEFT(@Mode + N' of ' + @DocName + N' - ' + @Label + N', expires ' + CONVERT(NVARCHAR(10), @Expiry, 103), 1000),
                N'Normal', N'Confirmed');
        SET @Sale = CONVERT(INT, SCOPE_IDENTITY());
        UPDATE dbo.SalesOpportunities SET SalesCode = N'SL-' + RIGHT(N'0000' + CAST(@Sale AS NVARCHAR(10)), 4) WHERE SalesOpportunityId = @Sale;
        INSERT dbo.SalesOpportunityServices (SalesOpportunityId, ServiceId)
            SELECT DISTINCT @Sale, j.serviceId FROM OPENJSON(@ItemsJson) WITH (serviceId INT '$.serviceId') j WHERE j.serviceId IS NOT NULL;
        INSERT @q EXEC dbo.usp_SalesQuotations_Generate @SalesOpportunityId = @Sale, @CreatedBy = @UserId, @ItemsJson = @ItemsJson;
        SELECT @Quote = SalesQuotationId FROM @q;
        UPDATE dbo.SalesQuotations SET SourceDocumentId = @DocumentId, SourceMode = @Mode WHERE SalesQuotationId = @Quote;
        UPDATE dbo.SalesQuotationItems SET HolderName = @Label WHERE SalesQuotationId = @Quote;
    COMMIT TRANSACTION;
    SELECT @Sale AS SalesOpportunityId, @Quote AS SalesQuotationId, (SELECT QuoteNo FROM dbo.SalesQuotations WHERE SalesQuotationId = @Quote) AS QuoteNo;
END
GO

/* ---------- Document Services master ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_DocumentTypeServices_List
    @DocumentTypeId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT m.ServiceId, m.AppliesTo FROM dbo.DocumentTypeServices m WHERE m.DocumentTypeId = @DocumentTypeId;
END
GO

/* @Json = [{"serviceId":1,"appliesTo":"Renewal"}, ...] replaces the document type's list. */
CREATE OR ALTER PROCEDURE dbo.usp_DocumentTypeServices_Save
    @DocumentTypeId INT, @Json NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.DocumentTypes WHERE DocumentTypeId = @DocumentTypeId) THROW 50074, 'The document type was not found.', 1;
    DECLARE @In TABLE (ServiceId INT PRIMARY KEY, AppliesTo NVARCHAR(10) NOT NULL);
    INSERT @In (ServiceId, AppliesTo)
    SELECT j.serviceId, MAX(ISNULL(NULLIF(LTRIM(RTRIM(j.appliesTo)), N''), N'Both'))
    FROM OPENJSON(ISNULL(@Json, N'[]')) WITH (serviceId INT '$.serviceId', appliesTo NVARCHAR(10) '$.appliesTo') j
    WHERE j.serviceId IS NOT NULL
    GROUP BY j.serviceId;
    IF EXISTS (SELECT 1 FROM @In WHERE AppliesTo NOT IN (N'New', N'Renewal', N'Both')) THROW 50075, 'Each service applies to New, Renewal or Both.', 1;
    IF EXISTS (SELECT 1 FROM @In i WHERE NOT EXISTS (SELECT 1 FROM dbo.Services s WHERE s.ServiceId = i.ServiceId)) THROW 50026, 'One of the services no longer exists.', 1;
    BEGIN TRANSACTION;
        DELETE dbo.DocumentTypeServices WHERE DocumentTypeId = @DocumentTypeId AND ServiceId NOT IN (SELECT ServiceId FROM @In);
        UPDATE m SET AppliesTo = i.AppliesTo FROM dbo.DocumentTypeServices m INNER JOIN @In i ON i.ServiceId = m.ServiceId WHERE m.DocumentTypeId = @DocumentTypeId;
        INSERT dbo.DocumentTypeServices (DocumentTypeId, ServiceId, AppliesTo)
        SELECT @DocumentTypeId, i.ServiceId, i.AppliesTo FROM @In i
        WHERE NOT EXISTS (SELECT 1 FROM dbo.DocumentTypeServices m WHERE m.DocumentTypeId = @DocumentTypeId AND m.ServiceId = i.ServiceId);
    COMMIT TRANSACTION;
    EXEC dbo.usp_DocumentTypeServices_List @DocumentTypeId;
END
GO

/* ---------- daily: bell alert to Sales quotation users at 90 / 60 / 30 / 0 days, once per step, until quoted ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_ExpiringDocuments_StaffAlerts
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Due TABLE (DocumentId INT PRIMARY KEY, ExpiryDate DATE, Step INT, Title NVARCHAR(200), Body NVARCHAR(1000));
    INSERT @Due (DocumentId, ExpiryDate, Step, Title, Body)
    SELECT v.DocumentId, v.ExpiryDate, s.Step,
           LEFT(v.DocumentName + N' of ' + v.HolderName + CASE WHEN v.DaysLeft < 0 THEN N' has expired' WHEN v.DaysLeft = 0 THEN N' expires today'
                ELSE N' expires in ' + CONVERT(NVARCHAR(10), v.DaysLeft) + N' day(s)' END, 200),
           LEFT(CASE WHEN v.HolderKind IN (N'Employee', N'Dependent') THEN v.HolderKind + N' of ' + v.CustomerName + N'. ' ELSE N'' END
                + N'Expiry ' + CONVERT(NVARCHAR(10), v.ExpiryDate, 103)
                + CASE WHEN v.IsContract = 1 THEN N' (contract customer)' ELSE N'' END + N'. Create a quotation for the renewal.', 1000)
    FROM dbo.vw_ExpiringDocuments v
    CROSS APPLY (SELECT MIN(x.Step) AS Step FROM (VALUES (90), (60), (30), (0)) x(Step) WHERE v.DaysLeft <= x.Step) s
    WHERE v.DaysLeft <= 90 AND v.DaysLeft >= -30 AND v.SalesQuotationId IS NULL AND s.Step IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM dbo.DocumentExpiryAlerts a
                      WHERE a.DocumentId = v.DocumentId AND a.ExpiryDate = v.ExpiryDate AND a.Audience = N'Staff' AND a.Step <= s.Step);

    BEGIN TRANSACTION;
        INSERT dbo.UserNotifications (UserId, Title, Body, Link)
        SELECT u.UserId, d.Title, d.Body, N'/notifications?tab=documents&document=' + CONVERT(NVARCHAR(20), d.DocumentId)
        FROM @Due d
        CROSS JOIN dbo.Users u
        INNER JOIN dbo.Roles ro ON ro.RoleId = u.RoleId
        WHERE u.Status = N'Active' AND ro.IsActive = 1
          AND (ro.RoleName = N'Admin'
               OR EXISTS (SELECT 1 FROM dbo.RolePermissions rp WHERE rp.RoleId = ro.RoleId AND LOWER(rp.MenuKey) = N'sale-quotations' AND rp.CanAdd = 1));
        INSERT dbo.DocumentExpiryAlerts (DocumentId, ExpiryDate, Step, Audience) SELECT DocumentId, ExpiryDate, Step, N'Staff' FROM @Due;
    COMMIT TRANSACTION;
    SELECT COUNT(*) AS Documents FROM @Due;
END
GO

/* ---------- customer e-mails for documents the company-document alerts do not cover (employees, dependents, individuals, other company documents) ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_ExpiringDocuments_CustomerAlertsDue
AS
BEGIN
    SET NOCOUNT ON;
    SELECT v.DocumentId, v.ExpiryDate, v.DaysLeft, s.Step, v.CustomerId, v.CustomerName, v.CustomerKind, v.HolderKind, v.HolderName, v.DocumentName,
           cu.CustomerEmail
    FROM dbo.vw_ExpiringDocuments v
    INNER JOIN dbo.Customers cu ON cu.CustomerId = v.CustomerId
    CROSS APPLY (SELECT MIN(x.Step) AS Step FROM (VALUES (90), (60), (30)) x(Step) WHERE v.DaysLeft <= x.Step) s
    WHERE v.DaysLeft BETWEEN 0 AND 90 AND s.Step IS NOT NULL
      AND NOT (v.HolderKind = N'Company' AND ISNULL(v.LegacyCode, N'') IN (N'TRADE_LICENCE', N'ESTABLISHMENT_CARD', N'CORPORATE_TAX', N'VAT_RETURN'));
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_ExpiringDocuments_CustomerAlertLog
    @DocumentId INT, @ExpiryDate DATE, @Step INT, @Recipient NVARCHAR(254), @Status NVARCHAR(10) = NULL, @Error NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @Status IS NULL   -- check only: 1 = already sent
    BEGIN
        SELECT CASE WHEN EXISTS (SELECT 1 FROM dbo.DocumentExpiryAlerts WHERE DocumentId = @DocumentId AND ExpiryDate = @ExpiryDate
                                 AND Step = @Step AND Audience = N'Customer' AND Recipient = @Recipient AND Status = N'SENT') THEN 1 ELSE 0 END AS AlreadySent;
        RETURN;
    END
    INSERT dbo.DocumentExpiryAlerts (DocumentId, ExpiryDate, Step, Audience, Recipient, Status, ErrorMessage)
    VALUES (@DocumentId, @ExpiryDate, @Step, N'Customer', @Recipient, @Status, @Error);
END
GO

/* ---------- usp_SalesQuotations_GetBySale : result 1 = quotations (with totals), result 2 = lines ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_SalesQuotations_GetBySale
    @SalesOpportunityId INT
AS
BEGIN
    SET NOCOUNT ON;

    SELECT q.SalesQuotationId, q.QuoteNo, q.SalesOpportunityId, q.QuotationStatus, q.QuoteDate, q.ValidUntil, q.Notes,
           q.TrackerId, q.QuotationId, q.CreatedDate,
           ISNULL(t.Subtotal, 0)   AS Subtotal,
           ISNULL(t.VatAmount, 0)  AS VatAmount,
           ISNULL(t.Subtotal, 0) + ISNULL(t.VatAmount, 0) AS GrandTotal
    FROM dbo.SalesQuotations q
    OUTER APPLY (SELECT SUM(i.Quantity * i.Amount) AS Subtotal,
                        SUM(ROUND(i.Quantity * i.Amount * i.VatPercent / 100.0, 2)) AS VatAmount
                 FROM dbo.SalesQuotationItems i WHERE i.SalesQuotationId = q.SalesQuotationId) t
    WHERE q.SalesOpportunityId = @SalesOpportunityId
    ORDER BY q.SalesQuotationId DESC;

    SELECT i.SalesQuotationItemId, i.SalesQuotationId, i.ServiceId,
           i.CategoryId, i.CategoryName, i.SubCategoryId, i.SubCategoryName, i.ServiceName,
           i.Quantity, i.Amount, i.VatPercent, i.HolderName,   -- script 049: whose document the line is for
           ROUND(i.Quantity * i.Amount * i.VatPercent / 100.0, 2) AS VatAmount,
           i.Quantity * i.Amount + ROUND(i.Quantity * i.Amount * i.VatPercent / 100.0, 2) AS LineTotal
    FROM dbo.SalesQuotationItems i
    INNER JOIN dbo.SalesQuotations q ON q.SalesQuotationId = i.SalesQuotationId
    WHERE q.SalesOpportunityId = @SalesOpportunityId
    ORDER BY i.SalesQuotationId DESC, i.CategoryName, i.SubCategoryName, i.ServiceName, i.SalesQuotationItemId;
END
GO

/* ---------- usp_SalesQuotations_SaveItems : replace the lines of a Draft/Sent quotation ----------
   @ItemsJson = [{"serviceId":1,"quantity":2,"amount":100.00,"vatPercent":5}, ...]
   Category / Sub Category / service name are always taken from the Service master. */
CREATE OR ALTER PROCEDURE dbo.usp_SalesQuotations_SaveItems
    @SalesQuotationId INT,
    @ItemsJson NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @Status NVARCHAR(20), @Tracker INT;
    SELECT @Status = QuotationStatus, @Tracker = TrackerId FROM dbo.SalesQuotations WHERE SalesQuotationId = @SalesQuotationId;
    IF @Status IS NULL THROW 50020, 'The quotation was not found.', 1;
    IF @Tracker IS NOT NULL OR @Status NOT IN (N'Draft', N'Revised')
        THROW 50023, 'Only a Draft or Revised quotation can be edited. Use Revise first.', 1;

    DECLARE @In TABLE (ServiceId INT NOT NULL, Quantity INT NOT NULL, Amount DECIMAL(18,2) NOT NULL, VatPercent DECIMAL(5,2) NOT NULL);
    INSERT @In (ServiceId, Quantity, Amount, VatPercent)
    SELECT j.serviceId, CASE WHEN ISNULL(j.quantity, 1) < 1 THEN 1 ELSE ISNULL(j.quantity, 1) END,
           CASE WHEN ISNULL(j.amount, 0) < 0 THEN 0 ELSE ISNULL(j.amount, 0) END,
           CASE WHEN ISNULL(j.vatPercent, 0) < 0 THEN 0 ELSE ISNULL(j.vatPercent, 0) END
    FROM OPENJSON(@ItemsJson) WITH (serviceId INT '$.serviceId', quantity INT '$.quantity', amount DECIMAL(18,2) '$.amount', vatPercent DECIMAL(5,2) '$.vatPercent') j
    WHERE j.serviceId IS NOT NULL;

    IF NOT EXISTS (SELECT 1 FROM @In) THROW 50022, 'A quotation needs at least one service line.', 1;
    IF EXISTS (SELECT 1 FROM @In i WHERE NOT EXISTS (SELECT 1 FROM dbo.Services s WHERE s.ServiceId = i.ServiceId))
        THROW 50026, 'One of the services no longer exists.', 1;

    -- script 049: keep whose document each line is for (quotation raised from an expiring document)
    DECLARE @Holder TABLE (ServiceId int PRIMARY KEY, HolderName nvarchar(300));
    INSERT @Holder (ServiceId, HolderName)
    SELECT ServiceId, MAX(HolderName) FROM dbo.SalesQuotationItems
    WHERE SalesQuotationId = @SalesQuotationId AND HolderName IS NOT NULL GROUP BY ServiceId;
    DECLARE @AnyHolder nvarchar(300) = (SELECT MAX(HolderName) FROM @Holder);

    BEGIN TRAN;
        DELETE FROM dbo.SalesQuotationItems WHERE SalesQuotationId = @SalesQuotationId;
        INSERT dbo.SalesQuotationItems (SalesQuotationId, ServiceId, CategoryId, CategoryName, SubCategoryId, SubCategoryName, ServiceName, Quantity, Amount, VatPercent, HolderName)
        SELECT @SalesQuotationId, s.ServiceId, c.CategoryId, c.CategoryName, sc.SubCategoryId, sc.SubCategoryName, s.ServiceName, i.Quantity, i.Amount, i.VatPercent,
               COALESCE(h.HolderName, @AnyHolder)
        FROM @In i
        LEFT JOIN @Holder h ON h.ServiceId = i.ServiceId
        INNER JOIN dbo.Services s ON s.ServiceId = i.ServiceId
        INNER JOIN dbo.ServiceCategories c ON c.CategoryId = s.CategoryId
        INNER JOIN dbo.ServiceSubCategories sc ON sc.SubCategoryId = s.SubCategoryId;
        UPDATE dbo.SalesQuotations SET ModifiedDate = SYSUTCDATETIME() WHERE SalesQuotationId = @SalesQuotationId;
    COMMIT;
END
GO

PRINT N'049 Expiring document quotations: done.';
GO
