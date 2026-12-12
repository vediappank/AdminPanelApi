/*
  040 - Contact Persons, Licence / Tax / VAT expiry tracking and per-document history (tenant databases)
  =====================================================================================================
  Same content as BusinessPanelApi/database/2026-11-03_contact_persons_and_document_expiry.sql, which was
  run on the shared BusinessPanel (template) database but never added here - so tenant databases (BP_*) had
  no dbo.CustomerContactPersons, dbo.CustomerDocumentTypes, dbo.CustomerDocumentTrackers,
  dbo.CustomerDocumentHistory, dbo.CustomerExpiryAlerts, dbo.vw_CustomerDocumentExpiry or
  CustomerProfiles.VatReturnDueDate, and the Contact Persons / Licence & Tax expiry screens failed for tenants.
  Re-runnable (every object is created only when missing or with CREATE OR ALTER).
*/
SET NOCOUNT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

/* ---------------------------------------------------------------- 1. contact persons */
IF OBJECT_ID(N'dbo.CustomerContactPersons', N'U') IS NULL
CREATE TABLE dbo.CustomerContactPersons
(
    ContactPersonId      INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_CustomerContactPersons PRIMARY KEY,
    CustomerId           INT            NOT NULL,
    FirstName            NVARCHAR(100)  NOT NULL,
    LastName             NVARCHAR(100)  NULL,
    Email                NVARCHAR(254)  NOT NULL,
    PhoneCountry         NVARCHAR(2)    NOT NULL CONSTRAINT DF_CustomerContactPersons_Country DEFAULT (N'AE'),   -- ISO 3166 alpha-2
    Phone                NVARCHAR(30)   NULL,                                                                      -- E.164, e.g. +971501234567
    IsPrimary            BIT            NOT NULL CONSTRAINT DF_CustomerContactPersons_Primary DEFAULT (0),
    ReceivesDocuments    BIT            NOT NULL CONSTRAINT DF_CustomerContactPersons_Docs DEFAULT (1),         -- quotations, invoices, follow-ups, tracker notifications
    ReceivesExpiryAlerts BIT            NOT NULL CONSTRAINT DF_CustomerContactPersons_Alerts DEFAULT (1),       -- 30 / 60 / 90 day expiry emails
    IsActive             BIT            NOT NULL CONSTRAINT DF_CustomerContactPersons_Active DEFAULT (1),
    CreatedBy            INT            NULL,
    CreatedDate          DATETIME2(0)   NOT NULL CONSTRAINT DF_CustomerContactPersons_Created DEFAULT (SYSUTCDATETIME()),
    ModifiedBy           INT            NULL,
    ModifiedDate         DATETIME2(0)   NULL,
    CONSTRAINT FK_CustomerContactPersons_Customers FOREIGN KEY (CustomerId) REFERENCES dbo.Customers (CustomerId) ON DELETE CASCADE
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_CustomerContactPersons_Customer' AND object_id = OBJECT_ID(N'dbo.CustomerContactPersons'))
    CREATE INDEX IX_CustomerContactPersons_Customer ON dbo.CustomerContactPersons (CustomerId, IsActive);
GO

/* Existing customers keep receiving their emails: the customer email / phone becomes the primary contact person. */
INSERT dbo.CustomerContactPersons (CustomerId, FirstName, LastName, Email, PhoneCountry, Phone, IsPrimary, ReceivesDocuments, ReceivesExpiryAlerts, IsActive)
SELECT c.CustomerId,
       LEFT(LTRIM(RTRIM(c.CustomerName)), 100), NULL,
       LTRIM(RTRIM(c.CustomerEmail)), N'AE',
       NULLIF(LTRIM(RTRIM(c.CustomerPhone)), N''),
       1, 1, 1, 1
FROM dbo.Customers c
WHERE NULLIF(LTRIM(RTRIM(c.CustomerEmail)), N'') IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM dbo.CustomerContactPersons p WHERE p.CustomerId = c.CustomerId);
GO

/* ---------------------------------------------------------------- 2. profile columns */
IF COL_LENGTH(N'dbo.CustomerProfiles', N'CorporateTaxIssueDate') IS NULL ALTER TABLE dbo.CustomerProfiles ADD CorporateTaxIssueDate DATE NULL;
IF COL_LENGTH(N'dbo.CustomerProfiles', N'CorporateTaxFilingDate') IS NULL ALTER TABLE dbo.CustomerProfiles ADD CorporateTaxFilingDate DATE NULL;
IF COL_LENGTH(N'dbo.CustomerProfiles', N'VatRegistrationDate')    IS NULL ALTER TABLE dbo.CustomerProfiles ADD VatRegistrationDate DATE NULL;
IF COL_LENGTH(N'dbo.CustomerProfiles', N'VatReturnDueDate')       IS NULL ALTER TABLE dbo.CustomerProfiles ADD VatReturnDueDate DATE NULL;
GO

/* ---------------------------------------------------------------- 3. document types */
IF OBJECT_ID(N'dbo.CustomerDocumentTypes', N'U') IS NULL
CREATE TABLE dbo.CustomerDocumentTypes
(
    DocumentCode   NVARCHAR(30)  NOT NULL CONSTRAINT PK_CustomerDocumentTypes PRIMARY KEY,
    DocumentName   NVARCHAR(100) NOT NULL,
    ProfileColumn  NVARCHAR(60)  NOT NULL,        -- the date column of dbo.CustomerProfiles
    SubCategoryId  INT           NULL,            -- Sub Category of the renewal tracker (created on first use when empty)
    SortOrder      INT           NOT NULL CONSTRAINT DF_CustomerDocumentTypes_Sort DEFAULT (0),
    IsActive       BIT           NOT NULL CONSTRAINT DF_CustomerDocumentTypes_Active DEFAULT (1)
);
GO
MERGE dbo.CustomerDocumentTypes AS t
USING (VALUES (N'TRADE_LICENCE',      N'Trade Licence',         N'LicenceExpiryDate',        1),
              (N'ESTABLISHMENT_CARD', N'Establishment Card',    N'EstablishmentCardExpiry',  2),
              (N'CORPORATE_TAX',      N'Corporate Tax Filing',  N'CorporateTaxFilingDate',   3),
              (N'VAT_RETURN',         N'VAT Return',            N'VatReturnDueDate',         4)) AS s (DocumentCode, DocumentName, ProfileColumn, SortOrder)
ON t.DocumentCode = s.DocumentCode
WHEN NOT MATCHED THEN INSERT (DocumentCode, DocumentName, ProfileColumn, SortOrder) VALUES (s.DocumentCode, s.DocumentName, s.ProfileColumn, s.SortOrder);
GO

/* ---------------------------------------------------------------- 4. tracker links */
IF OBJECT_ID(N'dbo.CustomerDocumentTrackers', N'U') IS NULL
CREATE TABLE dbo.CustomerDocumentTrackers
(
    LinkId          INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_CustomerDocumentTrackers PRIMARY KEY,
    CustomerId      INT          NOT NULL,
    DocumentCode    NVARCHAR(30) NOT NULL,
    ExpiryDate      DATE         NULL,            -- the date that was expiring when the tracker was created
    TrackerId       INT          NOT NULL,
    CreatedBy       INT          NULL,
    CreatedDate     DATETIME2(0) NOT NULL CONSTRAINT DF_CustomerDocumentTrackers_Created DEFAULT (SYSUTCDATETIME()),
    AppliedDate     DATETIME2(0) NULL,            -- when the new date was written back to the customer
    AppliedNewDate  DATE         NULL,
    CONSTRAINT FK_CustomerDocumentTrackers_Customers FOREIGN KEY (CustomerId) REFERENCES dbo.Customers (CustomerId) ON DELETE CASCADE
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_CustomerDocumentTrackers_Customer' AND object_id = OBJECT_ID(N'dbo.CustomerDocumentTrackers'))
    CREATE INDEX IX_CustomerDocumentTrackers_Customer ON dbo.CustomerDocumentTrackers (CustomerId, DocumentCode, LinkId DESC);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_CustomerDocumentTrackers_Tracker' AND object_id = OBJECT_ID(N'dbo.CustomerDocumentTrackers'))
    CREATE INDEX IX_CustomerDocumentTrackers_Tracker ON dbo.CustomerDocumentTrackers (TrackerId);
GO

/* ---------------------------------------------------------------- 5. history */
IF OBJECT_ID(N'dbo.CustomerDocumentHistory', N'U') IS NULL
CREATE TABLE dbo.CustomerDocumentHistory
(
    HistoryId      INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_CustomerDocumentHistory PRIMARY KEY,
    CustomerId     INT           NOT NULL,
    DocumentCode   NVARCHAR(30)  NOT NULL,
    OldDate        DATE          NULL,
    NewDate        DATE          NULL,
    Source         NVARCHAR(20)  NOT NULL,        -- INITIAL | MANUAL | TRACKER
    TrackerId      INT           NULL,
    Note           NVARCHAR(500) NULL,
    ChangedBy      INT           NULL,
    ChangedByName  NVARCHAR(210) NULL,
    ChangedAt      DATETIME2(0)  NOT NULL CONSTRAINT DF_CustomerDocumentHistory_ChangedAt DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT FK_CustomerDocumentHistory_Customers FOREIGN KEY (CustomerId) REFERENCES dbo.Customers (CustomerId) ON DELETE CASCADE
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_CustomerDocumentHistory_Doc' AND object_id = OBJECT_ID(N'dbo.CustomerDocumentHistory'))
    CREATE INDEX IX_CustomerDocumentHistory_Doc ON dbo.CustomerDocumentHistory (CustomerId, DocumentCode, ChangedAt DESC, HistoryId DESC);
GO

/* ---------------------------------------------------------------- 6. alert log */
IF OBJECT_ID(N'dbo.CustomerExpiryAlerts', N'U') IS NULL
CREATE TABLE dbo.CustomerExpiryAlerts
(
    AlertId          INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_CustomerExpiryAlerts PRIMARY KEY,
    CustomerId       INT           NOT NULL,
    DocumentCode     NVARCHAR(30)  NOT NULL,
    ExpiryDate       DATE          NOT NULL,
    DaysBefore       INT           NOT NULL,       -- 30 | 60 | 90
    ContactPersonId  INT           NULL,
    Email            NVARCHAR(254) NOT NULL,
    Status           NVARCHAR(10)  NOT NULL,       -- SENT | FAILED
    ErrorMessage     NVARCHAR(500) NULL,
    CreatedDate      DATETIME2(0)  NOT NULL CONSTRAINT DF_CustomerExpiryAlerts_Created DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT FK_CustomerExpiryAlerts_Customers FOREIGN KEY (CustomerId) REFERENCES dbo.Customers (CustomerId) ON DELETE CASCADE
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_CustomerExpiryAlerts_Sent' AND object_id = OBJECT_ID(N'dbo.CustomerExpiryAlerts'))
    CREATE UNIQUE INDEX UX_CustomerExpiryAlerts_Sent ON dbo.CustomerExpiryAlerts (CustomerId, DocumentCode, ExpiryDate, DaysBefore, Email) WHERE Status = N'SENT';
GO

/* ---------------------------------------------------------------- 7. history trigger on the Licence & Tax tab */
CREATE OR ALTER TRIGGER dbo.trg_CustomerProfiles_DocumentHistory
ON dbo.CustomerProfiles
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @User INT           = TRY_CAST(SESSION_CONTEXT(N'BP_UserId') AS INT);
    DECLARE @Src  NVARCHAR(20)  = ISNULL(TRY_CAST(SESSION_CONTEXT(N'BP_DocSource') AS NVARCHAR(20)), N'MANUAL');
    DECLARE @Trk  INT           = TRY_CAST(SESSION_CONTEXT(N'BP_DocTracker') AS INT);
    DECLARE @Note NVARCHAR(500) = TRY_CAST(SESSION_CONTEXT(N'BP_DocNote') AS NVARCHAR(500));
    DECLARE @Name NVARCHAR(210) = (SELECT LTRIM(RTRIM(CONCAT(u.FirstName, N' ', u.LastName))) FROM dbo.Users u WHERE u.UserId = @User);

    INSERT dbo.CustomerDocumentHistory (CustomerId, DocumentCode, OldDate, NewDate, Source, TrackerId, Note, ChangedBy, ChangedByName)
    SELECT i.CustomerId, v.Code, v.OldD, v.NewD, @Src, @Trk, @Note, @User, @Name
    FROM inserted i
    LEFT JOIN deleted d ON d.CustomerId = i.CustomerId
    CROSS APPLY (VALUES
        (N'TRADE_LICENCE',      d.LicenceExpiryDate,        i.LicenceExpiryDate),
        (N'ESTABLISHMENT_CARD', d.EstablishmentCardExpiry,  i.EstablishmentCardExpiry),
        (N'CORPORATE_TAX',      d.CorporateTaxFilingDate,   i.CorporateTaxFilingDate),
        (N'VAT_RETURN',         d.VatReturnDueDate,         i.VatReturnDueDate)) v (Code, OldD, NewD)
    WHERE ISNULL(v.OldD, '19000101') <> ISNULL(v.NewD, '19000101');
END;
GO

/* The dates that exist today are the first line of each document's history. */
INSERT dbo.CustomerDocumentHistory (CustomerId, DocumentCode, OldDate, NewDate, Source, Note)
SELECT p.CustomerId, v.Code, NULL, v.D, N'INITIAL', N'Date on file when history tracking started'
FROM dbo.CustomerProfiles p
CROSS APPLY (VALUES (N'TRADE_LICENCE', p.LicenceExpiryDate), (N'ESTABLISHMENT_CARD', p.EstablishmentCardExpiry),
                    (N'CORPORATE_TAX', p.CorporateTaxFilingDate), (N'VAT_RETURN', p.VatReturnDueDate)) v (Code, D)
WHERE v.D IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM dbo.CustomerDocumentHistory h WHERE h.CustomerId = p.CustomerId AND h.DocumentCode = v.Code);
GO

/* ---------------------------------------------------------------- 8. renewal tracker Completed -> new date on the customer */
CREATE OR ALTER PROCEDURE dbo.usp_CustomerDocument_ApplyFromTracker @TrackerId INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.CustomerDocumentTrackers WHERE TrackerId = @TrackerId) RETURN;
    IF NOT EXISTS (SELECT 1 FROM dbo.Trackers WHERE TrackerId = @TrackerId AND UPPER(LTRIM(RTRIM([Status]))) = N'COMPLETED') RETURN;

    DECLARE @LinkId INT, @CustomerId INT, @Code NVARCHAR(30), @Col SYSNAME, @NewDate DATE, @OldDate DATE, @sql NVARCHAR(MAX);
    DECLARE links CURSOR LOCAL FAST_FORWARD FOR
        SELECT l.LinkId, l.CustomerId, l.DocumentCode, dt.ProfileColumn,
               (SELECT MAX(s.DueDate) FROM dbo.TrackerCategorySubCategorySpecs s WHERE s.TrackerId = l.TrackerId AND s.DueDate IS NOT NULL)
        FROM dbo.CustomerDocumentTrackers l
        INNER JOIN dbo.CustomerDocumentTypes dt ON dt.DocumentCode = l.DocumentCode
        WHERE l.TrackerId = @TrackerId;
    OPEN links;
    FETCH NEXT FROM links INTO @LinkId, @CustomerId, @Code, @Col, @NewDate;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        IF @NewDate IS NOT NULL
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM dbo.CustomerProfiles WHERE CustomerId = @CustomerId)
                INSERT dbo.CustomerProfiles (CustomerId) VALUES (@CustomerId);

            SET @OldDate = NULL;
            SET @sql = N'SELECT @o = ' + QUOTENAME(@Col) + N' FROM dbo.CustomerProfiles WHERE CustomerId = @c';
            EXEC sys.sp_executesql @sql, N'@o DATE OUTPUT, @c INT', @o = @OldDate OUTPUT, @c = @CustomerId;

            IF ISNULL(@OldDate, '19000101') <> @NewDate
            BEGIN
                -- the history trigger on dbo.CustomerProfiles writes the line; tell it where the change comes from
                EXEC sys.sp_set_session_context N'BP_DocSource',  N'TRACKER';
                EXEC sys.sp_set_session_context N'BP_DocTracker', @TrackerId;
                EXEC sys.sp_set_session_context N'BP_DocNote',    N'Renewal tracker completed';
                SET @sql = N'UPDATE dbo.CustomerProfiles SET ' + QUOTENAME(@Col) + N' = @d, ModifiedDate = SYSUTCDATETIME() WHERE CustomerId = @c';
                EXEC sys.sp_executesql @sql, N'@d DATE, @c INT', @d = @NewDate, @c = @CustomerId;
                EXEC sys.sp_set_session_context N'BP_DocSource',  NULL;
                EXEC sys.sp_set_session_context N'BP_DocTracker', NULL;
                EXEC sys.sp_set_session_context N'BP_DocNote',    NULL;
            END;

            UPDATE dbo.CustomerDocumentTrackers SET AppliedDate = SYSUTCDATETIME(), AppliedNewDate = @NewDate WHERE LinkId = @LinkId;
        END;
        FETCH NEXT FROM links INTO @LinkId, @CustomerId, @Code, @Col, @NewDate;
    END;
    CLOSE links; DEALLOCATE links;
END;
GO

/* A tracker becomes Completed */
CREATE OR ALTER TRIGGER dbo.trg_Trackers_CustomerDocumentRenewal
ON dbo.Trackers
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE([Status]) RETURN;
    DECLARE @Id INT;
    DECLARE done CURSOR LOCAL FAST_FORWARD FOR
        SELECT i.TrackerId FROM inserted i INNER JOIN deleted d ON d.TrackerId = i.TrackerId
        WHERE UPPER(LTRIM(RTRIM(i.[Status]))) = N'COMPLETED' AND UPPER(LTRIM(RTRIM(d.[Status]))) <> N'COMPLETED'
          AND EXISTS (SELECT 1 FROM dbo.CustomerDocumentTrackers l WHERE l.TrackerId = i.TrackerId);
    OPEN done; FETCH NEXT FROM done INTO @Id;
    WHILE @@FETCH_STATUS = 0 BEGIN EXEC dbo.usp_CustomerDocument_ApplyFromTracker @TrackerId = @Id; FETCH NEXT FROM done INTO @Id; END;
    CLOSE done; DEALLOCATE done;
END;
GO

/* A Due Date corrected on an already Completed tracker ("Update dates") is carried over as well */
CREATE OR ALTER TRIGGER dbo.trg_TrackerSpecs_CustomerDocumentRenewal
ON dbo.TrackerCategorySubCategorySpecs
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(DueDate) RETURN;
    DECLARE @Id INT;
    DECLARE dates CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT i.TrackerId FROM inserted i
        WHERE EXISTS (SELECT 1 FROM dbo.CustomerDocumentTrackers l WHERE l.TrackerId = i.TrackerId)
          AND EXISTS (SELECT 1 FROM dbo.Trackers t WHERE t.TrackerId = i.TrackerId AND UPPER(LTRIM(RTRIM(t.[Status]))) = N'COMPLETED');
    OPEN dates; FETCH NEXT FROM dates INTO @Id;
    WHILE @@FETCH_STATUS = 0 BEGIN EXEC dbo.usp_CustomerDocument_ApplyFromTracker @TrackerId = @Id; FETCH NEXT FROM dates INTO @Id; END;
    CLOSE dates; DEALLOCATE dates;
END;
GO

/* ---------------------------------------------------------------- 9. view: one row per customer document with a date */
CREATE OR ALTER VIEW dbo.vw_CustomerDocumentExpiry
AS
SELECT p.CustomerId, c.CustomerCode, c.CustomerName, c.IsActive AS CustomerIsActive,
       dt.DocumentCode, dt.DocumentName, dt.SortOrder,
       d.ExpiryDate,
       DATEDIFF(DAY, CAST(DATEADD(HOUR, 4, SYSUTCDATETIME()) AS DATE), d.ExpiryDate) AS DaysLeft,   -- UAE date (UTC+4)
       k.TrackerId   AS TrackerId,
       k.TrackerStatus,
       k.AppliedDate AS LastAppliedDate,
       CASE WHEN k.TrackerId IS NOT NULL AND UPPER(LTRIM(RTRIM(ISNULL(k.TrackerStatus, N'')))) NOT IN (N'COMPLETED', N'REJECTED', N'NOT_COMPLETED', N'CANCELLED', N'DELETED')
            THEN k.TrackerId END AS OpenTrackerId,
       r.DueDate     AS TrackerDueDate        -- the renewal tracker's own Due Date (checked together with the customer tab from the 2nd renewal on)
FROM dbo.CustomerProfiles p
INNER JOIN dbo.Customers c ON c.CustomerId = p.CustomerId
CROSS JOIN dbo.CustomerDocumentTypes dt
CROSS APPLY (SELECT CASE dt.DocumentCode
                        WHEN N'TRADE_LICENCE'      THEN p.LicenceExpiryDate
                        WHEN N'ESTABLISHMENT_CARD' THEN p.EstablishmentCardExpiry
                        WHEN N'CORPORATE_TAX'      THEN p.CorporateTaxFilingDate
                        WHEN N'VAT_RETURN'         THEN p.VatReturnDueDate END AS ExpiryDate) d
OUTER APPLY (SELECT TOP (1) l.TrackerId, tr.[Status] AS TrackerStatus, l.AppliedDate
             FROM dbo.CustomerDocumentTrackers l
             INNER JOIN dbo.Trackers tr ON tr.TrackerId = l.TrackerId
             WHERE l.CustomerId = p.CustomerId AND l.DocumentCode = dt.DocumentCode
             ORDER BY l.LinkId DESC) k
OUTER APPLY (SELECT MAX(s.DueDate) AS DueDate FROM dbo.TrackerCategorySubCategorySpecs s WHERE s.TrackerId = k.TrackerId) r
WHERE dt.IsActive = 1 AND d.ExpiryDate IS NOT NULL;
GO

PRINT N'040 Contact persons and document expiry: done.';
GO
