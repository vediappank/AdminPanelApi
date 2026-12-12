/*
  041 Entity documents (Phase 3a)
  One documents list for every company (customer), customer employee (CustomerContacts) and dependent
  (CustomerFamilyMembers): name, number, issue date, expiry date, issuing authority, "track expiry".

  The old fixed date columns (CustomerProfiles.LicenceExpiryDate, CustomerContacts.PassportExpiry, ...) stay and are
  kept in step both ways, so every screen, report and reminder that reads them keeps working:
    - document saved   -> trg_EntityDocuments_Mirror writes the Active document's dates/number into the old column;
    - old column saved -> trg_*_DocSync renews (or creates / cancels) the matching document.
  SESSION_CONTEXT N'BP_DocSync' = 1 while either side writes, so they never call each other in a loop.
  Re-runnable. No USE. Runs in one transaction (TenantSchemaRunner).
*/
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/* ---------- Issuing authorities ---------- */
IF OBJECT_ID(N'dbo.IssuingAuthorities', N'U') IS NULL
CREATE TABLE dbo.IssuingAuthorities
(
    IssuingAuthorityId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_IssuingAuthorities PRIMARY KEY,
    Name         NVARCHAR(150) NOT NULL,
    Code         NVARCHAR(30)  NULL,
    SortOrder    INT           NOT NULL CONSTRAINT DF_IssuingAuthorities_Sort DEFAULT (0),
    IsActive     BIT           NOT NULL CONSTRAINT DF_IssuingAuthorities_Active DEFAULT (1),
    CreatedBy    INT           NULL,
    CreatedDate  DATETIME2     NOT NULL CONSTRAINT DF_IssuingAuthorities_Created DEFAULT (SYSUTCDATETIME()),
    ModifiedBy   INT           NULL,
    ModifiedDate DATETIME2     NULL,
    CONSTRAINT UQ_IssuingAuthorities_Name UNIQUE (Name)
);
GO
INSERT dbo.IssuingAuthorities (Name, Code, SortOrder)
SELECT v.Name, v.Code, v.SortOrder
FROM (VALUES (N'ICP (Federal Authority for Identity, Citizenship, Customs & Port Security)', N'ICP', 1),
             (N'GDRFA Dubai', N'GDRFA', 2),
             (N'MOHRE (Ministry of Human Resources & Emiratisation)', N'MOHRE', 3),
             (N'DED Dubai (Department of Economy & Tourism)', N'DED', 4),
             (N'FTA (Federal Tax Authority)', N'FTA', 5),
             (N'DHA (Dubai Health Authority)', N'DHA', 6),
             (N'Dubai Municipality', N'DM', 7),
             (N'Free Zone Authority', N'FZ', 8),
             (N'Embassy / Consulate', N'EMB', 9),
             (N'Other', N'OTHER', 99)) v(Name, Code, SortOrder)
WHERE NOT EXISTS (SELECT 1 FROM dbo.IssuingAuthorities a WHERE a.Code = v.Code OR a.Name = v.Name);
GO

/* ---------- Document types ---------- */
IF OBJECT_ID(N'dbo.DocumentTypes', N'U') IS NULL
CREATE TABLE dbo.DocumentTypes
(
    DocumentTypeId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_DocumentTypes PRIMARY KEY,
    Name         NVARCHAR(150) NOT NULL,
    AppliesTo    NVARCHAR(10)  NOT NULL CONSTRAINT DF_DocumentTypes_AppliesTo DEFAULT (N'Both'),   -- Company / Person / Both
    HasExpiry    BIT           NOT NULL CONSTRAINT DF_DocumentTypes_HasExpiry DEFAULT (1),
    DefaultIssuingAuthorityId INT NULL CONSTRAINT FK_DocumentTypes_Authority REFERENCES dbo.IssuingAuthorities (IssuingAuthorityId),
    SubCategoryId INT          NULL,          -- the renewal service (ServiceSubCategories) a tracker is opened for
    LegacyCode   NVARCHAR(30)  NULL,          -- set only for the types that mirror an old fixed column (system types)
    SortOrder    INT           NOT NULL CONSTRAINT DF_DocumentTypes_Sort DEFAULT (0),
    IsActive     BIT           NOT NULL CONSTRAINT DF_DocumentTypes_Active DEFAULT (1),
    CreatedBy    INT           NULL,
    CreatedDate  DATETIME2     NOT NULL CONSTRAINT DF_DocumentTypes_Created DEFAULT (SYSUTCDATETIME()),
    ModifiedBy   INT           NULL,
    ModifiedDate DATETIME2     NULL,
    CONSTRAINT CK_DocumentTypes_AppliesTo CHECK (AppliesTo IN (N'Company', N'Person', N'Both'))
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_DocumentTypes_LegacyCode')
    CREATE UNIQUE INDEX UX_DocumentTypes_LegacyCode ON dbo.DocumentTypes (LegacyCode) WHERE LegacyCode IS NOT NULL;
GO
;WITH a AS (SELECT Code, IssuingAuthorityId FROM dbo.IssuingAuthorities)
INSERT dbo.DocumentTypes (Name, AppliesTo, HasExpiry, DefaultIssuingAuthorityId, SubCategoryId, LegacyCode, SortOrder)
SELECT v.Name, v.AppliesTo, 1, (SELECT IssuingAuthorityId FROM a WHERE a.Code = v.Auth),
       CASE WHEN OBJECT_ID(N'dbo.CustomerDocumentTypes', N'U') IS NOT NULL AND v.OldCode IS NOT NULL
            THEN (SELECT TOP (1) SubCategoryId FROM dbo.CustomerDocumentTypes c WHERE c.DocumentCode = v.OldCode) END,
       v.LegacyCode, v.SortOrder
FROM (VALUES (N'Trade Licence',              N'Company', N'DED',   N'TRADE_LICENCE',      N'TRADE_LICENCE',      1),
             (N'Establishment Card',         N'Company', N'ICP',   N'ESTABLISHMENT_CARD', N'ESTABLISHMENT_CARD', 2),
             (N'Corporate Tax Filing',       N'Company', N'FTA',   N'CORPORATE_TAX',      N'CORPORATE_TAX',      3),
             (N'VAT Return',                 N'Company', N'FTA',   N'VAT_RETURN',         N'VAT_RETURN',         4),
             (N'Unemployment Insurance (Company)', N'Company', N'MOHRE', N'CO_UNEMPLOYMENT', NULL,              5),
             (N'Passport',                   N'Person',  N'EMB',   N'PASSPORT',           NULL,                 10),
             (N'Residence Visa',             N'Person',  N'GDRFA', N'VISA',               NULL,                 11),
             (N'Labour Card',                N'Person',  N'MOHRE', N'LABOUR_CARD',        NULL,                 12),
             (N'Emirates ID / Residency',    N'Person',  N'ICP',   N'RESIDENCY',          NULL,                 13),
             (N'Health Insurance',           N'Person',  N'DHA',   N'HEALTH_INSURANCE',   NULL,                 14),
             (N'Unemployment Insurance',     N'Person',  N'MOHRE', N'UNEMPLOYMENT',       NULL,                 15)
     ) v(Name, AppliesTo, Auth, LegacyCode, OldCode, SortOrder)
WHERE NOT EXISTS (SELECT 1 FROM dbo.DocumentTypes t WHERE t.LegacyCode = v.LegacyCode);
GO

/* ---------- Documents ---------- */
IF OBJECT_ID(N'dbo.EntityDocuments', N'U') IS NULL
CREATE TABLE dbo.EntityDocuments
(
    DocumentId         INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_EntityDocuments PRIMARY KEY,
    CustomerId         INT           NOT NULL CONSTRAINT FK_EntityDocuments_Customer REFERENCES dbo.Customers (CustomerId) ON DELETE CASCADE,
    ContactId          INT           NULL,    -- dbo.CustomerContacts; no FK: removed with the employee by trg_CustomerContacts_DeleteDocuments
    FamilyMemberId     INT           NULL,    -- dbo.CustomerFamilyMembers; no FK: removed with the dependent (one cascade path only)
    DocumentTypeId     INT           NULL     CONSTRAINT FK_EntityDocuments_Type     REFERENCES dbo.DocumentTypes (DocumentTypeId),
    DocumentName       NVARCHAR(150) NOT NULL,
    DocumentNumber     NVARCHAR(300) NULL,
    IssueDate          DATE          NULL,
    ExpiryDate         DATE          NULL,
    IssuingAuthorityId INT           NULL     CONSTRAINT FK_EntityDocuments_Authority REFERENCES dbo.IssuingAuthorities (IssuingAuthorityId),
    TrackExpiry        BIT           NOT NULL CONSTRAINT DF_EntityDocuments_Track  DEFAULT (1),
    [Status]           NVARCHAR(20)  NOT NULL CONSTRAINT DF_EntityDocuments_Status DEFAULT (N'Active'),
    ReplacesDocumentId INT           NULL     CONSTRAINT FK_EntityDocuments_Replaces REFERENCES dbo.EntityDocuments (DocumentId),
    Notes              NVARCHAR(500) NULL,
    CreatedBy          INT           NULL,
    CreatedDate        DATETIME2     NOT NULL CONSTRAINT DF_EntityDocuments_Created DEFAULT (SYSUTCDATETIME()),
    ModifiedBy         INT           NULL,
    ModifiedDate       DATETIME2     NULL,
    CONSTRAINT CK_EntityDocuments_Status CHECK ([Status] IN (N'Active', N'Replaced', N'Cancelled', N'Not Applicable')),
    CONSTRAINT CK_EntityDocuments_Holder CHECK (ContactId IS NULL OR FamilyMemberId IS NULL),
    CONSTRAINT CK_EntityDocuments_Dates  CHECK (IssueDate IS NULL OR ExpiryDate IS NULL OR ExpiryDate >= IssueDate)
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_EntityDocuments_Holder')
    CREATE INDEX IX_EntityDocuments_Holder ON dbo.EntityDocuments (CustomerId, ContactId, FamilyMemberId, [Status]) INCLUDE (DocumentTypeId, ExpiryDate);
GO
-- one Active document of a type per holder
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_EntityDocuments_ActiveType')
    CREATE UNIQUE INDEX UX_EntityDocuments_ActiveType ON dbo.EntityDocuments (CustomerId, ContactId, FamilyMemberId, DocumentTypeId)
    WHERE [Status] = N'Active' AND DocumentTypeId IS NOT NULL;
GO

/* ---------- Holder + legacy code -> the old column, as one list (used by both sync directions) ----------
   Kind: C = company (CustomerProfiles), E = employee (CustomerContacts), D = dependent (CustomerFamilyMembers) */
CREATE OR ALTER VIEW dbo.vw_EntityDocumentLegacyValues
AS
SELECT p.CustomerId, CAST(NULL AS INT) AS ContactId, CAST(NULL AS INT) AS FamilyMemberId, v.LegacyCode, v.ExpiryDate, v.IssueDate, v.Number
FROM dbo.CustomerProfiles p
CROSS APPLY (VALUES (N'TRADE_LICENCE',      p.LicenceExpiryDate,           p.LicenceIssueDate,      p.TradeLicenceNo),
                    (N'ESTABLISHMENT_CARD', p.EstablishmentCardExpiry,     NULL,                    NULL),
                    (N'CORPORATE_TAX',      p.CorporateTaxFilingDate,      p.CorporateTaxIssueDate, NULL),
                    (N'VAT_RETURN',         p.VatReturnDueDate,            p.VatRegistrationDate,   NULL),
                    (N'CO_UNEMPLOYMENT',    p.UnemploymentInsuranceExpiry, NULL,                    p.UnemploymentInsuranceNo)) v(LegacyCode, ExpiryDate, IssueDate, Number)
UNION ALL
SELECT c.CustomerId, c.ContactId, NULL, v.LegacyCode, v.ExpiryDate, NULL, v.Number
FROM dbo.CustomerContacts c
CROSS APPLY (VALUES (N'PASSPORT',         CAST(c.PassportExpiry AS DATE),              c.PassportNumber),
                    (N'VISA',             CAST(c.VisaExpiry AS DATE),                  NULL),
                    (N'LABOUR_CARD',      CAST(c.LabourCardExpiry AS DATE),            c.LabourCardNumber),
                    (N'RESIDENCY',        CAST(c.ResidencyExpiry AS DATE),             NULL),
                    (N'HEALTH_INSURANCE', CAST(c.HealthInsuranceExpiry AS DATE),       NULL),
                    (N'UNEMPLOYMENT',     CAST(c.UnemploymentInsuranceExpiry AS DATE), c.UnemploymentInsuranceNo)) v(LegacyCode, ExpiryDate, Number)
UNION ALL
SELECT f.CustomerId, NULL, f.FamilyMemberId, N'PASSPORT', CAST(f.PassportExpiry AS DATE), NULL, f.PassportNo
FROM dbo.CustomerFamilyMembers f;
GO

/* ---------- Old column -> documents ----------
   Reads #DocSync (CustomerId, ContactId, FamilyMemberId, LegacyCode, ExpiryDate, IssueDate, Number) made by the caller:
   the old column's new value for each holder whose date changed.
     new date, no Active document         -> a new Active document;
     new date, Active document, other date -> the Active one is Replaced by a new one (renewal);
     date cleared                          -> the Active document is Cancelled. */
CREATE OR ALTER PROCEDURE dbo.usp_EntityDocuments_SyncFromLegacy
AS
BEGIN
    SET NOCOUNT ON;
    IF OBJECT_ID(N'tempdb..#DocSync') IS NULL RETURN;
    DECLARE @prev SQL_VARIANT = SESSION_CONTEXT(N'BP_DocSync');
    DECLARE @user INT = TRY_CONVERT(INT, SESSION_CONTEXT(N'BP_UserId'));
    EXEC sys.sp_set_session_context N'BP_DocSync', 1;

    DECLARE @w TABLE (CustomerId INT, ContactId INT NULL, FamilyMemberId INT NULL, DocumentTypeId INT, DocumentName NVARCHAR(150),
                      AuthorityId INT NULL, ExpiryDate DATE NULL, IssueDate DATE NULL, Number NVARCHAR(300) NULL, OldId INT NULL);
    INSERT @w
    SELECT s.CustomerId, s.ContactId, s.FamilyMemberId, t.DocumentTypeId, t.Name, t.DefaultIssuingAuthorityId,
           s.ExpiryDate, s.IssueDate, s.Number, a.DocumentId
    FROM #DocSync s
    INNER JOIN dbo.DocumentTypes t ON t.LegacyCode = s.LegacyCode
    OUTER APPLY (SELECT TOP (1) d.DocumentId FROM dbo.EntityDocuments d
                 WHERE d.CustomerId = s.CustomerId AND d.DocumentTypeId = t.DocumentTypeId AND d.[Status] = N'Active'
                   AND ISNULL(d.ContactId, 0) = ISNULL(s.ContactId, 0) AND ISNULL(d.FamilyMemberId, 0) = ISNULL(s.FamilyMemberId, 0)
                 ORDER BY d.DocumentId DESC) a;

    -- date cleared
    UPDATE d SET [Status] = N'Cancelled', ModifiedBy = @user, ModifiedDate = SYSUTCDATETIME(),
                 Notes = LEFT(ISNULL(d.Notes + N' | ', N'') + N'Cleared on the old form', 500)
    FROM dbo.EntityDocuments d INNER JOIN @w w ON w.OldId = d.DocumentId
    WHERE w.ExpiryDate IS NULL;

    -- same date: only carry a changed number / issue date over
    UPDATE d SET DocumentNumber = ISNULL(w.Number, d.DocumentNumber), IssueDate = ISNULL(w.IssueDate, d.IssueDate),
                 ModifiedBy = @user, ModifiedDate = SYSUTCDATETIME()
    FROM dbo.EntityDocuments d INNER JOIN @w w ON w.OldId = d.DocumentId
    WHERE w.ExpiryDate IS NOT NULL AND d.ExpiryDate = w.ExpiryDate
      AND (ISNULL(d.DocumentNumber, N'') <> ISNULL(w.Number, ISNULL(d.DocumentNumber, N''))
           OR ISNULL(d.IssueDate, '19000101') <> ISNULL(w.IssueDate, ISNULL(d.IssueDate, '19000101')));

    -- other date: renewal
    DECLARE @ren TABLE (OldId INT);
    UPDATE d SET [Status] = N'Replaced', ModifiedBy = @user, ModifiedDate = SYSUTCDATETIME()
    OUTPUT inserted.DocumentId INTO @ren
    FROM dbo.EntityDocuments d INNER JOIN @w w ON w.OldId = d.DocumentId
    WHERE w.ExpiryDate IS NOT NULL AND ISNULL(d.ExpiryDate, '19000101') <> w.ExpiryDate;

    INSERT dbo.EntityDocuments (CustomerId, ContactId, FamilyMemberId, DocumentTypeId, DocumentName, DocumentNumber, IssueDate, ExpiryDate,
                                IssuingAuthorityId, TrackExpiry, [Status], ReplacesDocumentId, Notes, CreatedBy)
    SELECT w.CustomerId, w.ContactId, w.FamilyMemberId, w.DocumentTypeId, o.DocumentName, ISNULL(w.Number, o.DocumentNumber),
           CASE WHEN w.IssueDate IS NOT NULL AND w.IssueDate <> ISNULL(o.IssueDate, '19000101') THEN w.IssueDate END,
           w.ExpiryDate, o.IssuingAuthorityId, o.TrackExpiry, N'Active', o.DocumentId,
           ISNULL(CONVERT(NVARCHAR(100), SESSION_CONTEXT(N'BP_DocNote')), N'Renewed from the old form'), @user
    FROM @w w INNER JOIN @ren r ON r.OldId = w.OldId INNER JOIN dbo.EntityDocuments o ON o.DocumentId = w.OldId;

    -- no Active document yet
    INSERT dbo.EntityDocuments (CustomerId, ContactId, FamilyMemberId, DocumentTypeId, DocumentName, DocumentNumber, IssueDate, ExpiryDate,
                                IssuingAuthorityId, TrackExpiry, [Status], CreatedBy)
    SELECT w.CustomerId, w.ContactId, w.FamilyMemberId, w.DocumentTypeId, w.DocumentName, w.Number, w.IssueDate, w.ExpiryDate,
           w.AuthorityId, 1, N'Active', @user
    FROM @w w WHERE w.OldId IS NULL AND w.ExpiryDate IS NOT NULL;

    EXEC sys.sp_set_session_context N'BP_DocSync', @prev;
END;
GO

/* ---------- Documents -> old column ---------- */
CREATE OR ALTER TRIGGER dbo.trg_EntityDocuments_Mirror
ON dbo.EntityDocuments
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    -- every (holder, legacy type) touched by this statement, with its Active document now (or none)
    SELECT DISTINCT x.CustomerId, x.ContactId, x.FamilyMemberId, t.LegacyCode,
           a.ExpiryDate, a.IssueDate, a.DocumentNumber AS Number, CAST(CASE WHEN a.DocumentId IS NULL THEN 0 ELSE 1 END AS BIT) AS HasActive
    INTO #m
    FROM (SELECT CustomerId, ContactId, FamilyMemberId, DocumentTypeId FROM inserted
          UNION SELECT CustomerId, ContactId, FamilyMemberId, DocumentTypeId FROM deleted) x
    INNER JOIN dbo.DocumentTypes t ON t.DocumentTypeId = x.DocumentTypeId AND t.LegacyCode IS NOT NULL
    OUTER APPLY (SELECT TOP (1) d.DocumentId, d.ExpiryDate, d.IssueDate, d.DocumentNumber FROM dbo.EntityDocuments d
                 WHERE d.CustomerId = x.CustomerId AND d.DocumentTypeId = x.DocumentTypeId AND d.[Status] = N'Active'
                   AND ISNULL(d.ContactId, 0) = ISNULL(x.ContactId, 0) AND ISNULL(d.FamilyMemberId, 0) = ISNULL(x.FamilyMemberId, 0)
                 ORDER BY d.DocumentId DESC) a;
    IF NOT EXISTS (SELECT 1 FROM #m) RETURN;

    DECLARE @prev SQL_VARIANT = SESSION_CONTEXT(N'BP_DocSync');
    EXEC sys.sp_set_session_context N'BP_DocSync', 1;

    -- company documents
    INSERT dbo.CustomerProfiles (CustomerId)
    SELECT DISTINCT m.CustomerId FROM #m m
    WHERE m.ContactId IS NULL AND m.FamilyMemberId IS NULL AND m.HasActive = 1
      AND NOT EXISTS (SELECT 1 FROM dbo.CustomerProfiles p WHERE p.CustomerId = m.CustomerId);

    UPDATE p SET
        LicenceExpiryDate           = CASE WHEN tl.LegacyCode IS NULL THEN p.LicenceExpiryDate ELSE tl.ExpiryDate END,
        LicenceIssueDate            = CASE WHEN tl.HasActive = 1 THEN ISNULL(tl.IssueDate, p.LicenceIssueDate) ELSE p.LicenceIssueDate END,
        TradeLicenceNo              = CASE WHEN tl.HasActive = 1 THEN ISNULL(LEFT(tl.Number, 100), p.TradeLicenceNo) ELSE p.TradeLicenceNo END,
        EstablishmentCardExpiry     = CASE WHEN ec.LegacyCode IS NULL THEN p.EstablishmentCardExpiry ELSE ec.ExpiryDate END,
        CorporateTaxFilingDate      = CASE WHEN ct.LegacyCode IS NULL THEN p.CorporateTaxFilingDate ELSE ct.ExpiryDate END,
        CorporateTaxIssueDate       = CASE WHEN ct.HasActive = 1 THEN ISNULL(ct.IssueDate, p.CorporateTaxIssueDate) ELSE p.CorporateTaxIssueDate END,
        VatReturnDueDate            = CASE WHEN vr.LegacyCode IS NULL THEN p.VatReturnDueDate ELSE vr.ExpiryDate END,
        VatRegistrationDate         = CASE WHEN vr.HasActive = 1 THEN ISNULL(vr.IssueDate, p.VatRegistrationDate) ELSE p.VatRegistrationDate END,
        UnemploymentInsuranceExpiry = CASE WHEN ui.LegacyCode IS NULL THEN p.UnemploymentInsuranceExpiry ELSE ui.ExpiryDate END,
        UnemploymentInsuranceNo     = CASE WHEN ui.HasActive = 1 THEN ISNULL(LEFT(ui.Number, 100), p.UnemploymentInsuranceNo) ELSE p.UnemploymentInsuranceNo END,
        ModifiedDate = SYSUTCDATETIME()
    FROM dbo.CustomerProfiles p
    LEFT JOIN #m tl ON tl.CustomerId = p.CustomerId AND tl.ContactId IS NULL AND tl.FamilyMemberId IS NULL AND tl.LegacyCode = N'TRADE_LICENCE'
    LEFT JOIN #m ec ON ec.CustomerId = p.CustomerId AND ec.ContactId IS NULL AND ec.FamilyMemberId IS NULL AND ec.LegacyCode = N'ESTABLISHMENT_CARD'
    LEFT JOIN #m ct ON ct.CustomerId = p.CustomerId AND ct.ContactId IS NULL AND ct.FamilyMemberId IS NULL AND ct.LegacyCode = N'CORPORATE_TAX'
    LEFT JOIN #m vr ON vr.CustomerId = p.CustomerId AND vr.ContactId IS NULL AND vr.FamilyMemberId IS NULL AND vr.LegacyCode = N'VAT_RETURN'
    LEFT JOIN #m ui ON ui.CustomerId = p.CustomerId AND ui.ContactId IS NULL AND ui.FamilyMemberId IS NULL AND ui.LegacyCode = N'CO_UNEMPLOYMENT'
    WHERE COALESCE(tl.LegacyCode, ec.LegacyCode, ct.LegacyCode, vr.LegacyCode, ui.LegacyCode) IS NOT NULL;

    -- employee documents
    UPDATE c SET
        PassportExpiry              = CASE WHEN pp.LegacyCode IS NULL THEN c.PassportExpiry ELSE pp.ExpiryDate END,
        PassportNumber              = CASE WHEN pp.HasActive = 1 THEN ISNULL(pp.Number, c.PassportNumber) ELSE c.PassportNumber END,
        VisaExpiry                  = CASE WHEN vi.LegacyCode IS NULL THEN c.VisaExpiry ELSE vi.ExpiryDate END,
        LabourCardExpiry            = CASE WHEN lc.LegacyCode IS NULL THEN c.LabourCardExpiry ELSE lc.ExpiryDate END,
        LabourCardNumber            = CASE WHEN lc.HasActive = 1 THEN ISNULL(LEFT(lc.Number, 80), c.LabourCardNumber) ELSE c.LabourCardNumber END,
        ResidencyExpiry             = CASE WHEN rs.LegacyCode IS NULL THEN c.ResidencyExpiry ELSE rs.ExpiryDate END,
        HealthInsuranceExpiry       = CASE WHEN hi.LegacyCode IS NULL THEN c.HealthInsuranceExpiry ELSE hi.ExpiryDate END,
        UnemploymentInsuranceExpiry = CASE WHEN un.LegacyCode IS NULL THEN c.UnemploymentInsuranceExpiry ELSE un.ExpiryDate END,
        UnemploymentInsuranceNo     = CASE WHEN un.HasActive = 1 THEN ISNULL(LEFT(un.Number, 100), c.UnemploymentInsuranceNo) ELSE c.UnemploymentInsuranceNo END
    FROM dbo.CustomerContacts c
    LEFT JOIN #m pp ON pp.ContactId = c.ContactId AND pp.LegacyCode = N'PASSPORT'
    LEFT JOIN #m vi ON vi.ContactId = c.ContactId AND vi.LegacyCode = N'VISA'
    LEFT JOIN #m lc ON lc.ContactId = c.ContactId AND lc.LegacyCode = N'LABOUR_CARD'
    LEFT JOIN #m rs ON rs.ContactId = c.ContactId AND rs.LegacyCode = N'RESIDENCY'
    LEFT JOIN #m hi ON hi.ContactId = c.ContactId AND hi.LegacyCode = N'HEALTH_INSURANCE'
    LEFT JOIN #m un ON un.ContactId = c.ContactId AND un.LegacyCode = N'UNEMPLOYMENT'
    WHERE COALESCE(pp.LegacyCode, vi.LegacyCode, lc.LegacyCode, rs.LegacyCode, hi.LegacyCode, un.LegacyCode) IS NOT NULL;

    -- dependent documents
    UPDATE f SET
        PassportExpiry = m.ExpiryDate,
        PassportNo     = CASE WHEN m.HasActive = 1 THEN ISNULL(m.Number, f.PassportNo) ELSE f.PassportNo END,
        ModifiedDate   = SYSUTCDATETIME()
    FROM dbo.CustomerFamilyMembers f
    INNER JOIN #m m ON m.FamilyMemberId = f.FamilyMemberId AND m.LegacyCode = N'PASSPORT';

    EXEC sys.sp_set_session_context N'BP_DocSync', @prev;
END;
GO

/* ---------- Old column changed -> documents ---------- */
CREATE OR ALTER TRIGGER dbo.trg_CustomerProfiles_DocSync
ON dbo.CustomerProfiles
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF TRY_CONVERT(INT, SESSION_CONTEXT(N'BP_DocSync')) = 1 RETURN;
    SELECT n.CustomerId, CAST(NULL AS INT) AS ContactId, CAST(NULL AS INT) AS FamilyMemberId, n.LegacyCode, n.ExpiryDate, n.IssueDate, n.Number
    INTO #DocSync
    FROM (SELECT i.CustomerId, v.LegacyCode, v.ExpiryDate, v.IssueDate, v.Number FROM inserted i
          CROSS APPLY (VALUES (N'TRADE_LICENCE', i.LicenceExpiryDate, i.LicenceIssueDate, i.TradeLicenceNo), (N'ESTABLISHMENT_CARD', i.EstablishmentCardExpiry, NULL, NULL),
                              (N'CORPORATE_TAX', i.CorporateTaxFilingDate, i.CorporateTaxIssueDate, NULL), (N'VAT_RETURN', i.VatReturnDueDate, i.VatRegistrationDate, NULL),
                              (N'CO_UNEMPLOYMENT', i.UnemploymentInsuranceExpiry, NULL, i.UnemploymentInsuranceNo)) v(LegacyCode, ExpiryDate, IssueDate, Number)) n
    LEFT JOIN (SELECT d.CustomerId, v.LegacyCode, v.ExpiryDate, v.IssueDate, v.Number FROM deleted d
          CROSS APPLY (VALUES (N'TRADE_LICENCE', d.LicenceExpiryDate, d.LicenceIssueDate, d.TradeLicenceNo), (N'ESTABLISHMENT_CARD', d.EstablishmentCardExpiry, NULL, NULL),
                              (N'CORPORATE_TAX', d.CorporateTaxFilingDate, d.CorporateTaxIssueDate, NULL), (N'VAT_RETURN', d.VatReturnDueDate, d.VatRegistrationDate, NULL),
                              (N'CO_UNEMPLOYMENT', d.UnemploymentInsuranceExpiry, NULL, d.UnemploymentInsuranceNo)) v(LegacyCode, ExpiryDate, IssueDate, Number)) o
           ON o.CustomerId = n.CustomerId AND o.LegacyCode = n.LegacyCode
    WHERE ISNULL(n.ExpiryDate, '19000101') <> ISNULL(o.ExpiryDate, '19000101')
       OR ISNULL(n.IssueDate, '19000101') <> ISNULL(o.IssueDate, '19000101')
       OR ISNULL(n.Number, N'') <> ISNULL(o.Number, N'');
    IF @@ROWCOUNT > 0 EXEC dbo.usp_EntityDocuments_SyncFromLegacy;
END;
GO

CREATE OR ALTER TRIGGER dbo.trg_CustomerContacts_DocSync
ON dbo.CustomerContacts
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF TRY_CONVERT(INT, SESSION_CONTEXT(N'BP_DocSync')) = 1 RETURN;
    SELECT n.CustomerId, n.ContactId, CAST(NULL AS INT) AS FamilyMemberId, n.LegacyCode, n.ExpiryDate, CAST(NULL AS DATE) AS IssueDate, n.Number
    INTO #DocSync
    FROM (SELECT i.CustomerId, i.ContactId, v.LegacyCode, v.ExpiryDate, v.Number FROM inserted i
          CROSS APPLY (VALUES (N'PASSPORT', CAST(i.PassportExpiry AS DATE), i.PassportNumber), (N'VISA', CAST(i.VisaExpiry AS DATE), NULL),
                              (N'LABOUR_CARD', CAST(i.LabourCardExpiry AS DATE), i.LabourCardNumber), (N'RESIDENCY', CAST(i.ResidencyExpiry AS DATE), NULL),
                              (N'HEALTH_INSURANCE', CAST(i.HealthInsuranceExpiry AS DATE), NULL),
                              (N'UNEMPLOYMENT', CAST(i.UnemploymentInsuranceExpiry AS DATE), i.UnemploymentInsuranceNo)) v(LegacyCode, ExpiryDate, Number)) n
    LEFT JOIN (SELECT d.ContactId, v.LegacyCode, v.ExpiryDate, v.Number FROM deleted d
          CROSS APPLY (VALUES (N'PASSPORT', CAST(d.PassportExpiry AS DATE), d.PassportNumber), (N'VISA', CAST(d.VisaExpiry AS DATE), NULL),
                              (N'LABOUR_CARD', CAST(d.LabourCardExpiry AS DATE), d.LabourCardNumber), (N'RESIDENCY', CAST(d.ResidencyExpiry AS DATE), NULL),
                              (N'HEALTH_INSURANCE', CAST(d.HealthInsuranceExpiry AS DATE), NULL),
                              (N'UNEMPLOYMENT', CAST(d.UnemploymentInsuranceExpiry AS DATE), d.UnemploymentInsuranceNo)) v(LegacyCode, ExpiryDate, Number)) o
           ON o.ContactId = n.ContactId AND o.LegacyCode = n.LegacyCode
    WHERE ISNULL(n.ExpiryDate, '19000101') <> ISNULL(o.ExpiryDate, '19000101')
       OR ISNULL(n.Number, N'') <> ISNULL(o.Number, N'');
    IF @@ROWCOUNT > 0 EXEC dbo.usp_EntityDocuments_SyncFromLegacy;
END;
GO

CREATE OR ALTER TRIGGER dbo.trg_CustomerFamilyMembers_DocSync
ON dbo.CustomerFamilyMembers
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF TRY_CONVERT(INT, SESSION_CONTEXT(N'BP_DocSync')) = 1 RETURN;
    SELECT i.CustomerId, CAST(NULL AS INT) AS ContactId, i.FamilyMemberId, N'PASSPORT' AS LegacyCode,
           CAST(i.PassportExpiry AS DATE) AS ExpiryDate, CAST(NULL AS DATE) AS IssueDate, i.PassportNo AS Number
    INTO #DocSync
    FROM inserted i LEFT JOIN deleted d ON d.FamilyMemberId = i.FamilyMemberId
    WHERE ISNULL(CAST(i.PassportExpiry AS DATE), '19000101') <> ISNULL(CAST(d.PassportExpiry AS DATE), '19000101')
       OR ISNULL(i.PassportNo, N'') <> ISNULL(d.PassportNo, N'');
    IF @@ROWCOUNT > 0 EXEC dbo.usp_EntityDocuments_SyncFromLegacy;
END;
GO

/* ---------- An employee / dependent removed from the customer: their documents go with them
   (as their old fixed dates did). A deleted customer takes its documents through ON DELETE CASCADE. ---------- */
CREATE OR ALTER TRIGGER dbo.trg_CustomerContacts_DeleteDocuments
ON dbo.CustomerContacts
AFTER DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DELETE d FROM dbo.EntityDocuments d INNER JOIN deleted x ON x.ContactId = d.ContactId;
END;
GO
CREATE OR ALTER TRIGGER dbo.trg_CustomerFamilyMembers_DeleteDocuments
ON dbo.CustomerFamilyMembers
AFTER DELETE
AS
BEGIN
    SET NOCOUNT ON;
    DELETE d FROM dbo.EntityDocuments d INNER JOIN deleted x ON x.FamilyMemberId = d.FamilyMemberId;
END;
GO

/* ---------- Move today's fixed dates into documents (once; skips a holder/type that already has a document) ---------- */
INSERT dbo.EntityDocuments (CustomerId, ContactId, FamilyMemberId, DocumentTypeId, DocumentName, DocumentNumber, IssueDate, ExpiryDate,
                            IssuingAuthorityId, TrackExpiry, [Status], Notes)
SELECT l.CustomerId, l.ContactId, l.FamilyMemberId, t.DocumentTypeId, t.Name, l.Number,
       CASE WHEN l.IssueDate <= l.ExpiryDate THEN l.IssueDate END, l.ExpiryDate,
       t.DefaultIssuingAuthorityId, 1, N'Active', N'Moved from the old fixed field'
FROM dbo.vw_EntityDocumentLegacyValues l
INNER JOIN dbo.DocumentTypes t ON t.LegacyCode = l.LegacyCode
INNER JOIN dbo.Customers cu ON cu.CustomerId = l.CustomerId
WHERE l.ExpiryDate IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM dbo.EntityDocuments d
                  WHERE d.CustomerId = l.CustomerId AND d.DocumentTypeId = t.DocumentTypeId
                    AND ISNULL(d.ContactId, 0) = ISNULL(l.ContactId, 0) AND ISNULL(d.FamilyMemberId, 0) = ISNULL(l.FamilyMemberId, 0));
GO

/* ---------- Expiry list (every tracked Active document) ---------- */
CREATE OR ALTER VIEW dbo.vw_EntityDocumentExpiry
AS
SELECT d.DocumentId, d.CustomerId, c.CustomerCode, c.CustomerName, c.IsActive AS CustomerIsActive,
       d.ContactId, cc.ContactName, d.FamilyMemberId, fm.Name AS FamilyMemberName,
       CASE WHEN d.FamilyMemberId IS NOT NULL THEN N'Dependent' WHEN d.ContactId IS NOT NULL THEN N'Employee' ELSE N'Company' END AS HolderType,
       COALESCE(fm.Name, cc.ContactName, c.CustomerName) AS HolderName,
       d.DocumentTypeId, d.DocumentName, d.DocumentNumber, d.IssueDate, d.ExpiryDate,
       DATEDIFF(DAY, CAST(DATEADD(HOUR, 4, SYSUTCDATETIME()) AS DATE), d.ExpiryDate) AS DaysLeft,
       t.SubCategoryId, t.LegacyCode
FROM dbo.EntityDocuments d
INNER JOIN dbo.Customers c ON c.CustomerId = d.CustomerId
LEFT JOIN dbo.CustomerContacts cc ON cc.ContactId = d.ContactId
LEFT JOIN dbo.CustomerFamilyMembers fm ON fm.FamilyMemberId = d.FamilyMemberId
LEFT JOIN dbo.DocumentTypes t ON t.DocumentTypeId = d.DocumentTypeId
WHERE d.[Status] = N'Active' AND d.TrackExpiry = 1 AND d.ExpiryDate IS NOT NULL;
GO

/* ---------- Document procedures (api/entity-documents) ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_EntityDocuments_List
    @CustomerId INT, @ContactId INT = NULL, @FamilyMemberId INT = NULL, @IncludeHistory BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    SELECT d.DocumentId, d.CustomerId, d.ContactId, d.FamilyMemberId, d.DocumentTypeId, d.DocumentName, d.DocumentNumber,
           d.IssueDate, d.ExpiryDate, d.IssuingAuthorityId, a.Name AS IssuingAuthorityName, d.TrackExpiry, d.[Status],
           CASE WHEN d.ExpiryDate IS NULL THEN NULL ELSE DATEDIFF(DAY, CAST(DATEADD(HOUR, 4, SYSUTCDATETIME()) AS DATE), d.ExpiryDate) END AS DaysLeft,
           d.ReplacesDocumentId, d.Notes, t.LegacyCode, d.CreatedDate, d.ModifiedDate
    FROM dbo.EntityDocuments d
    LEFT JOIN dbo.IssuingAuthorities a ON a.IssuingAuthorityId = d.IssuingAuthorityId
    LEFT JOIN dbo.DocumentTypes t ON t.DocumentTypeId = d.DocumentTypeId
    WHERE d.CustomerId = @CustomerId
      AND ISNULL(d.ContactId, 0) = ISNULL(@ContactId, 0)
      AND ISNULL(d.FamilyMemberId, 0) = ISNULL(@FamilyMemberId, 0)
      AND (@IncludeHistory = 1 OR d.[Status] = N'Active')
    ORDER BY CASE d.[Status] WHEN N'Active' THEN 0 ELSE 1 END, ISNULL(t.SortOrder, 1000), d.DocumentName, d.DocumentId DESC;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_EntityDocuments_Get @DocumentId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT d.DocumentId, d.CustomerId, d.ContactId, d.FamilyMemberId, d.DocumentTypeId, d.DocumentName, d.DocumentNumber,
           d.IssueDate, d.ExpiryDate, d.IssuingAuthorityId, a.Name AS IssuingAuthorityName, d.TrackExpiry, d.[Status],
           CASE WHEN d.ExpiryDate IS NULL THEN NULL ELSE DATEDIFF(DAY, CAST(DATEADD(HOUR, 4, SYSUTCDATETIME()) AS DATE), d.ExpiryDate) END AS DaysLeft,
           d.ReplacesDocumentId, d.Notes, t.LegacyCode, d.CreatedDate, d.ModifiedDate
    FROM dbo.EntityDocuments d
    LEFT JOIN dbo.IssuingAuthorities a ON a.IssuingAuthorityId = d.IssuingAuthorityId
    LEFT JOIN dbo.DocumentTypes t ON t.DocumentTypeId = d.DocumentTypeId
    WHERE d.DocumentId = @DocumentId;
END;
GO

/* Holder checks shared by Insert / Renew: the employee / dependent must belong to the customer. */
CREATE OR ALTER PROCEDURE dbo.usp_EntityDocuments_Insert
    @CustomerId INT, @ContactId INT = NULL, @FamilyMemberId INT = NULL, @DocumentTypeId INT = NULL,
    @DocumentName NVARCHAR(150), @DocumentNumber NVARCHAR(300) = NULL, @IssueDate DATE = NULL, @ExpiryDate DATE = NULL,
    @IssuingAuthorityId INT = NULL, @TrackExpiry BIT = 1, @Notes NVARCHAR(500) = NULL, @UserId INT = NULL,
    @ReplacesDocumentId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.Customers WHERE CustomerId = @CustomerId)
        THROW 50404, N'Customer not found.', 1;
    IF @ContactId IS NOT NULL AND @FamilyMemberId IS NOT NULL
        THROW 50400, N'A document belongs to the company, one employee or one dependent - not two.', 1;
    IF @ContactId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CustomerContacts WHERE ContactId = @ContactId AND CustomerId = @CustomerId)
        THROW 50400, N'That employee does not belong to this customer.', 1;
    IF @FamilyMemberId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.CustomerFamilyMembers WHERE FamilyMemberId = @FamilyMemberId AND CustomerId = @CustomerId)
        THROW 50400, N'That dependent does not belong to this customer.', 1;
    IF @DocumentTypeId IS NOT NULL AND @ReplacesDocumentId IS NULL AND EXISTS (
        SELECT 1 FROM dbo.EntityDocuments WHERE CustomerId = @CustomerId AND DocumentTypeId = @DocumentTypeId AND [Status] = N'Active'
          AND ISNULL(ContactId, 0) = ISNULL(@ContactId, 0) AND ISNULL(FamilyMemberId, 0) = ISNULL(@FamilyMemberId, 0))
        THROW 50409, N'There is already an active document of this type. Use Renew to replace it.', 1;

    EXEC sys.sp_set_session_context N'BP_UserId', @UserId;
    INSERT dbo.EntityDocuments (CustomerId, ContactId, FamilyMemberId, DocumentTypeId, DocumentName, DocumentNumber, IssueDate, ExpiryDate,
                                IssuingAuthorityId, TrackExpiry, [Status], ReplacesDocumentId, Notes, CreatedBy)
    VALUES (@CustomerId, @ContactId, @FamilyMemberId, @DocumentTypeId, LTRIM(RTRIM(@DocumentName)), NULLIF(LTRIM(RTRIM(@DocumentNumber)), N''),
            @IssueDate, @ExpiryDate, @IssuingAuthorityId, ISNULL(@TrackExpiry, 1), N'Active', @ReplacesDocumentId, NULLIF(LTRIM(RTRIM(@Notes)), N''), @UserId);
    DECLARE @Id INT = SCOPE_IDENTITY();
    EXEC dbo.usp_EntityDocuments_Get @DocumentId = @Id;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_EntityDocuments_Update
    @DocumentId INT, @DocumentTypeId INT = NULL, @DocumentName NVARCHAR(150), @DocumentNumber NVARCHAR(300) = NULL,
    @IssueDate DATE = NULL, @ExpiryDate DATE = NULL, @IssuingAuthorityId INT = NULL, @TrackExpiry BIT = 1,
    @Notes NVARCHAR(500) = NULL, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.EntityDocuments WHERE DocumentId = @DocumentId) THROW 50404, N'Document not found.', 1;
    IF EXISTS (SELECT 1 FROM dbo.EntityDocuments WHERE DocumentId = @DocumentId AND [Status] <> N'Active')
        THROW 50400, N'Only an active document can be edited.', 1;
    IF @DocumentTypeId IS NOT NULL AND EXISTS (
        SELECT 1 FROM dbo.EntityDocuments o INNER JOIN dbo.EntityDocuments d ON d.DocumentId = @DocumentId
        WHERE o.DocumentId <> @DocumentId AND o.CustomerId = d.CustomerId AND o.DocumentTypeId = @DocumentTypeId AND o.[Status] = N'Active'
          AND ISNULL(o.ContactId, 0) = ISNULL(d.ContactId, 0) AND ISNULL(o.FamilyMemberId, 0) = ISNULL(d.FamilyMemberId, 0))
        THROW 50409, N'There is already an active document of this type. Use Renew to replace it.', 1;
    EXEC sys.sp_set_session_context N'BP_UserId', @UserId;
    UPDATE dbo.EntityDocuments SET DocumentTypeId = @DocumentTypeId, DocumentName = LTRIM(RTRIM(@DocumentName)),
           DocumentNumber = NULLIF(LTRIM(RTRIM(@DocumentNumber)), N''), IssueDate = @IssueDate, ExpiryDate = @ExpiryDate,
           IssuingAuthorityId = @IssuingAuthorityId, TrackExpiry = ISNULL(@TrackExpiry, 1), Notes = NULLIF(LTRIM(RTRIM(@Notes)), N''),
           ModifiedBy = @UserId, ModifiedDate = SYSUTCDATETIME()
    WHERE DocumentId = @DocumentId;
    EXEC dbo.usp_EntityDocuments_Get @DocumentId = @DocumentId;
END;
GO

/* Renew: the Active document becomes Replaced and the new one (same holder and type) becomes Active. */
CREATE OR ALTER PROCEDURE dbo.usp_EntityDocuments_Renew
    @DocumentId INT, @DocumentNumber NVARCHAR(300) = NULL, @IssueDate DATE = NULL, @ExpiryDate DATE = NULL,
    @IssuingAuthorityId INT = NULL, @TrackExpiry BIT = 1, @Notes NVARCHAR(500) = NULL, @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @CustomerId INT, @ContactId INT, @FamilyMemberId INT, @TypeId INT, @Name NVARCHAR(150), @Status NVARCHAR(20);
    SELECT @CustomerId = CustomerId, @ContactId = ContactId, @FamilyMemberId = FamilyMemberId, @TypeId = DocumentTypeId,
           @Name = DocumentName, @Status = [Status]
    FROM dbo.EntityDocuments WHERE DocumentId = @DocumentId;
    IF @CustomerId IS NULL THROW 50404, N'Document not found.', 1;
    IF @Status <> N'Active' THROW 50400, N'Only an active document can be renewed.', 1;

    BEGIN TRAN;
        EXEC sys.sp_set_session_context N'BP_UserId', @UserId;
        UPDATE dbo.EntityDocuments SET [Status] = N'Replaced', ModifiedBy = @UserId, ModifiedDate = SYSUTCDATETIME() WHERE DocumentId = @DocumentId;
        EXEC dbo.usp_EntityDocuments_Insert @CustomerId = @CustomerId, @ContactId = @ContactId, @FamilyMemberId = @FamilyMemberId,
             @DocumentTypeId = @TypeId, @DocumentName = @Name, @DocumentNumber = @DocumentNumber, @IssueDate = @IssueDate,
             @ExpiryDate = @ExpiryDate, @IssuingAuthorityId = @IssuingAuthorityId, @TrackExpiry = @TrackExpiry, @Notes = @Notes,
             @UserId = @UserId, @ReplacesDocumentId = @DocumentId;
    COMMIT;
END;
GO

/* Cancel / Not Applicable (a document is never deleted). */
CREATE OR ALTER PROCEDURE dbo.usp_EntityDocuments_SetStatus @DocumentId INT, @Status NVARCHAR(20), @UserId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @Status NOT IN (N'Cancelled', N'Not Applicable') THROW 50400, N'Status must be Cancelled or Not Applicable.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.EntityDocuments WHERE DocumentId = @DocumentId) THROW 50404, N'Document not found.', 1;
    IF EXISTS (SELECT 1 FROM dbo.EntityDocuments WHERE DocumentId = @DocumentId AND [Status] <> N'Active')
        THROW 50400, N'Only an active document can be cancelled.', 1;
    EXEC sys.sp_set_session_context N'BP_UserId', @UserId;
    UPDATE dbo.EntityDocuments SET [Status] = @Status, ModifiedBy = @UserId, ModifiedDate = SYSUTCDATETIME() WHERE DocumentId = @DocumentId;
    EXEC dbo.usp_EntityDocuments_Get @DocumentId = @DocumentId;
END;
GO

/* ---------- Masters: CRUD procedures in the CrudControllerBase shape ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_IssuingAuthorities_GetPaged @PageNumber INT = 1, @PageSize INT = 25
AS
BEGIN
    SET NOCOUNT ON;
    IF @PageNumber < 1 SET @PageNumber = 1; IF @PageSize < 1 SET @PageSize = 25; IF @PageSize > 500 SET @PageSize = 500;
    SELECT COUNT(1) AS TotalCount FROM dbo.IssuingAuthorities;
    SELECT IssuingAuthorityId, Name, Code, SortOrder, IsActive, CreatedBy, CreatedDate, ModifiedBy, ModifiedDate
    FROM dbo.IssuingAuthorities ORDER BY IsActive DESC, SortOrder, Name
    OFFSET (@PageNumber - 1) * @PageSize ROWS FETCH NEXT @PageSize ROWS ONLY;
END;
GO
CREATE OR ALTER PROCEDURE dbo.usp_IssuingAuthorities_GetById @Id INT
AS
    SELECT IssuingAuthorityId, Name, Code, SortOrder, IsActive, CreatedBy, CreatedDate, ModifiedBy, ModifiedDate
    FROM dbo.IssuingAuthorities WHERE IssuingAuthorityId = @Id;
GO
CREATE OR ALTER PROCEDURE dbo.usp_IssuingAuthorities_Insert
    @Name NVARCHAR(150), @Code NVARCHAR(30) = NULL, @SortOrder INT = 0, @IsActive BIT = 1, @CreatedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM dbo.IssuingAuthorities WHERE Name = LTRIM(RTRIM(@Name))) THROW 50409, N'An issuing authority with this name already exists.', 1;
    INSERT dbo.IssuingAuthorities (Name, Code, SortOrder, IsActive, CreatedBy)
    VALUES (LTRIM(RTRIM(@Name)), NULLIF(LTRIM(RTRIM(@Code)), N''), ISNULL(@SortOrder, 0), ISNULL(@IsActive, 1), @CreatedBy);
    DECLARE @NewId INT = SCOPE_IDENTITY();
    EXEC dbo.usp_IssuingAuthorities_GetById @Id = @NewId;
END;
GO
CREATE OR ALTER PROCEDURE dbo.usp_IssuingAuthorities_Update
    @Id INT, @Name NVARCHAR(150), @Code NVARCHAR(30) = NULL, @SortOrder INT = 0, @IsActive BIT = 1, @ModifiedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM dbo.IssuingAuthorities WHERE Name = LTRIM(RTRIM(@Name)) AND IssuingAuthorityId <> @Id) THROW 50409, N'An issuing authority with this name already exists.', 1;
    UPDATE dbo.IssuingAuthorities SET Name = LTRIM(RTRIM(@Name)), Code = NULLIF(LTRIM(RTRIM(@Code)), N''), SortOrder = ISNULL(@SortOrder, 0),
           IsActive = ISNULL(@IsActive, 1), ModifiedBy = @ModifiedBy, ModifiedDate = SYSUTCDATETIME()
    WHERE IssuingAuthorityId = @Id;
    EXEC dbo.usp_IssuingAuthorities_GetById @Id = @Id;
END;
GO
/* "Delete" deactivates: documents keep pointing at the authority. */
CREATE OR ALTER PROCEDURE dbo.usp_IssuingAuthorities_Delete @Id INT
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.IssuingAuthorities SET IsActive = 0, ModifiedDate = SYSUTCDATETIME() WHERE IssuingAuthorityId = @Id;
    SELECT @@ROWCOUNT AS AffectedRows;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_DocumentTypes_GetPaged @PageNumber INT = 1, @PageSize INT = 25
AS
BEGIN
    SET NOCOUNT ON;
    IF @PageNumber < 1 SET @PageNumber = 1; IF @PageSize < 1 SET @PageSize = 25; IF @PageSize > 500 SET @PageSize = 500;
    SELECT COUNT(1) AS TotalCount FROM dbo.DocumentTypes;
    SELECT DocumentTypeId, Name, AppliesTo, HasExpiry, DefaultIssuingAuthorityId, SubCategoryId, LegacyCode, SortOrder, IsActive,
           CreatedBy, CreatedDate, ModifiedBy, ModifiedDate
    FROM dbo.DocumentTypes ORDER BY IsActive DESC, SortOrder, Name
    OFFSET (@PageNumber - 1) * @PageSize ROWS FETCH NEXT @PageSize ROWS ONLY;
END;
GO
CREATE OR ALTER PROCEDURE dbo.usp_DocumentTypes_GetById @Id INT
AS
    SELECT DocumentTypeId, Name, AppliesTo, HasExpiry, DefaultIssuingAuthorityId, SubCategoryId, LegacyCode, SortOrder, IsActive,
           CreatedBy, CreatedDate, ModifiedBy, ModifiedDate
    FROM dbo.DocumentTypes WHERE DocumentTypeId = @Id;
GO
CREATE OR ALTER PROCEDURE dbo.usp_DocumentTypes_Insert
    @Name NVARCHAR(150), @AppliesTo NVARCHAR(10) = N'Both', @HasExpiry BIT = 1, @DefaultIssuingAuthorityId INT = NULL,
    @SubCategoryId INT = NULL, @SortOrder INT = 0, @IsActive BIT = 1, @CreatedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM dbo.DocumentTypes WHERE Name = LTRIM(RTRIM(@Name)) AND IsActive = 1) THROW 50409, N'A document type with this name already exists.', 1;
    INSERT dbo.DocumentTypes (Name, AppliesTo, HasExpiry, DefaultIssuingAuthorityId, SubCategoryId, SortOrder, IsActive, CreatedBy)
    VALUES (LTRIM(RTRIM(@Name)), ISNULL(@AppliesTo, N'Both'), ISNULL(@HasExpiry, 1), @DefaultIssuingAuthorityId, @SubCategoryId,
            ISNULL(@SortOrder, 0), ISNULL(@IsActive, 1), @CreatedBy);
    DECLARE @NewId INT = SCOPE_IDENTITY();
    EXEC dbo.usp_DocumentTypes_GetById @Id = @NewId;
END;
GO
/* LegacyCode is never changed from the screen: system types keep their link to the old column. */
CREATE OR ALTER PROCEDURE dbo.usp_DocumentTypes_Update
    @Id INT, @Name NVARCHAR(150), @AppliesTo NVARCHAR(10) = N'Both', @HasExpiry BIT = 1, @DefaultIssuingAuthorityId INT = NULL,
    @SubCategoryId INT = NULL, @SortOrder INT = 0, @IsActive BIT = 1, @ModifiedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM dbo.DocumentTypes WHERE Name = LTRIM(RTRIM(@Name)) AND IsActive = 1 AND DocumentTypeId <> @Id) THROW 50409, N'A document type with this name already exists.', 1;
    UPDATE dbo.DocumentTypes SET Name = LTRIM(RTRIM(@Name)), AppliesTo = ISNULL(@AppliesTo, N'Both'), HasExpiry = ISNULL(@HasExpiry, 1),
           DefaultIssuingAuthorityId = @DefaultIssuingAuthorityId, SubCategoryId = @SubCategoryId, SortOrder = ISNULL(@SortOrder, 0),
           IsActive = ISNULL(@IsActive, 1), ModifiedBy = @ModifiedBy, ModifiedDate = SYSUTCDATETIME()
    WHERE DocumentTypeId = @Id;
    EXEC dbo.usp_DocumentTypes_GetById @Id = @Id;
END;
GO
CREATE OR ALTER PROCEDURE dbo.usp_DocumentTypes_Delete @Id INT
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.DocumentTypes SET IsActive = 0, ModifiedDate = SYSUTCDATETIME() WHERE DocumentTypeId = @Id;
    SELECT @@ROWCOUNT AS AffectedRows;
END;
GO

/* ---------- Menu (Masters, next to Customer Types) + permissions copied from Customer Types ---------- */
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL
BEGIN
    DECLARE @Parent INT, @App NVARCHAR(30), @Group NVARCHAR(100), @Order INT;
    SELECT TOP (1) @Parent = ParentMenuItemId, @App = ApplicationCode, @Group = MenuGroup, @Order = DisplayOrder
    FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'customer-types' ORDER BY MenuItemId;
    IF NOT EXISTS (SELECT 1 FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'document-types')
        INSERT dbo.MenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'document-types', N'Document Types', N'description', NULL, 1, ISNULL(@Group, N'customer'), N'/document-types', ISNULL(@Order, 0) + 1, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
    IF NOT EXISTS (SELECT 1 FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'issuing-authorities')
        INSERT dbo.MenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'issuing-authorities', N'Issuing Authorities', N'account_balance', NULL, 1, ISNULL(@Group, N'customer'), N'/issuing-authorities', ISNULL(@Order, 0) + 2, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
END;
GO
IF OBJECT_ID(N'dbo.RolePermissions', N'U') IS NOT NULL
BEGIN
    INSERT dbo.RolePermissions (RoleId, MenuKey, CanView, CanAdd, CanEdit, CanDelete, CanImport, CanExport)
    SELECT rp.RoleId, k.MenuKey, rp.CanView, rp.CanAdd, rp.CanEdit, rp.CanDelete, 0, rp.CanExport
    FROM dbo.RolePermissions rp
    CROSS JOIN (VALUES (N'document-types'), (N'issuing-authorities')) k(MenuKey)
    WHERE LOWER(rp.MenuKey) = N'customer-types'
      AND NOT EXISTS (SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleId = rp.RoleId AND LOWER(x.MenuKey) = k.MenuKey);
END;
GO

PRINT N'041 Entity documents: done.';
GO
