/* 042 Customer kinds and dependents (Phase 3b)
   - Individual / Company customers: name parts, date of birth, WhatsApp, fixed line and a structured address on CustomerProfiles.
     Existing customers become Company. Customers.CustomerName / Address stay the values every printout reads; the API
     rebuilds them from the parts.
   - Name parts + WhatsApp on employees (CustomerContacts), WhatsApp on contact persons, and name parts, mobile, email and
     WhatsApp on dependents (CustomerFamilyMembers). Existing names are copied into FirstName unchanged.
   - Removing an employee removes their dependents (whose documents go with them through trigger 041).
   Safe to run more than once. */
SET NOCOUNT ON; SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON;

IF COL_LENGTH('dbo.CustomerProfiles', 'CustomerKind') IS NULL
    ALTER TABLE dbo.CustomerProfiles ADD CustomerKind nvarchar(10) NOT NULL
        CONSTRAINT DF_CustomerProfiles_CustomerKind DEFAULT (N'Company') WITH VALUES;
IF OBJECT_ID('dbo.CK_CustomerProfiles_CustomerKind', 'C') IS NULL
    EXEC(N'ALTER TABLE dbo.CustomerProfiles ADD CONSTRAINT CK_CustomerProfiles_CustomerKind CHECK (CustomerKind IN (N''Company'', N''Individual''))');
IF COL_LENGTH('dbo.CustomerProfiles', 'FirstName') IS NULL      ALTER TABLE dbo.CustomerProfiles ADD FirstName nvarchar(100) NULL;
IF COL_LENGTH('dbo.CustomerProfiles', 'MiddleName') IS NULL     ALTER TABLE dbo.CustomerProfiles ADD MiddleName nvarchar(100) NULL;
IF COL_LENGTH('dbo.CustomerProfiles', 'LastName') IS NULL       ALTER TABLE dbo.CustomerProfiles ADD LastName nvarchar(100) NULL;
IF COL_LENGTH('dbo.CustomerProfiles', 'DateOfBirth') IS NULL    ALTER TABLE dbo.CustomerProfiles ADD DateOfBirth date NULL;
IF COL_LENGTH('dbo.CustomerProfiles', 'FixedLine') IS NULL      ALTER TABLE dbo.CustomerProfiles ADD FixedLine nvarchar(30) NULL;
IF COL_LENGTH('dbo.CustomerProfiles', 'HasWhatsApp') IS NULL
    ALTER TABLE dbo.CustomerProfiles ADD HasWhatsApp bit NOT NULL CONSTRAINT DF_CustomerProfiles_HasWhatsApp DEFAULT (1) WITH VALUES;
IF COL_LENGTH('dbo.CustomerProfiles', 'WhatsAppNumber') IS NULL ALTER TABLE dbo.CustomerProfiles ADD WhatsAppNumber nvarchar(30) NULL;
IF COL_LENGTH('dbo.CustomerProfiles', 'AddressUnit') IS NULL    ALTER TABLE dbo.CustomerProfiles ADD AddressUnit nvarchar(50) NULL;
IF COL_LENGTH('dbo.CustomerProfiles', 'AddressStreet') IS NULL  ALTER TABLE dbo.CustomerProfiles ADD AddressStreet nvarchar(150) NULL;
IF COL_LENGTH('dbo.CustomerProfiles', 'AddressCity') IS NULL    ALTER TABLE dbo.CustomerProfiles ADD AddressCity nvarchar(100) NULL;
IF COL_LENGTH('dbo.CustomerProfiles', 'AddressState') IS NULL   ALTER TABLE dbo.CustomerProfiles ADD AddressState nvarchar(100) NULL;
IF COL_LENGTH('dbo.CustomerProfiles', 'AddressCountry') IS NULL ALTER TABLE dbo.CustomerProfiles ADD AddressCountry nvarchar(100) NULL;

IF COL_LENGTH('dbo.CustomerContacts', 'FirstName') IS NULL      ALTER TABLE dbo.CustomerContacts ADD FirstName nvarchar(100) NULL;
IF COL_LENGTH('dbo.CustomerContacts', 'MiddleName') IS NULL     ALTER TABLE dbo.CustomerContacts ADD MiddleName nvarchar(100) NULL;
IF COL_LENGTH('dbo.CustomerContacts', 'LastName') IS NULL       ALTER TABLE dbo.CustomerContacts ADD LastName nvarchar(100) NULL;
IF COL_LENGTH('dbo.CustomerContacts', 'HasWhatsApp') IS NULL
    ALTER TABLE dbo.CustomerContacts ADD HasWhatsApp bit NOT NULL CONSTRAINT DF_CustomerContacts_HasWhatsApp DEFAULT (1) WITH VALUES;
IF COL_LENGTH('dbo.CustomerContacts', 'WhatsAppNumber') IS NULL ALTER TABLE dbo.CustomerContacts ADD WhatsAppNumber nvarchar(30) NULL;

IF COL_LENGTH('dbo.CustomerContactPersons', 'HasWhatsApp') IS NULL
    ALTER TABLE dbo.CustomerContactPersons ADD HasWhatsApp bit NOT NULL CONSTRAINT DF_CustomerContactPersons_HasWhatsApp DEFAULT (1) WITH VALUES;
IF COL_LENGTH('dbo.CustomerContactPersons', 'WhatsAppNumber') IS NULL ALTER TABLE dbo.CustomerContactPersons ADD WhatsAppNumber nvarchar(30) NULL;

IF COL_LENGTH('dbo.CustomerFamilyMembers', 'FirstName') IS NULL      ALTER TABLE dbo.CustomerFamilyMembers ADD FirstName nvarchar(100) NULL;
IF COL_LENGTH('dbo.CustomerFamilyMembers', 'MiddleName') IS NULL     ALTER TABLE dbo.CustomerFamilyMembers ADD MiddleName nvarchar(100) NULL;
IF COL_LENGTH('dbo.CustomerFamilyMembers', 'LastName') IS NULL       ALTER TABLE dbo.CustomerFamilyMembers ADD LastName nvarchar(100) NULL;
IF COL_LENGTH('dbo.CustomerFamilyMembers', 'Mobile') IS NULL         ALTER TABLE dbo.CustomerFamilyMembers ADD Mobile nvarchar(30) NULL;
IF COL_LENGTH('dbo.CustomerFamilyMembers', 'Email') IS NULL          ALTER TABLE dbo.CustomerFamilyMembers ADD Email nvarchar(254) NULL;
IF COL_LENGTH('dbo.CustomerFamilyMembers', 'HasWhatsApp') IS NULL
    ALTER TABLE dbo.CustomerFamilyMembers ADD HasWhatsApp bit NOT NULL CONSTRAINT DF_CustomerFamilyMembers_HasWhatsApp DEFAULT (1) WITH VALUES;
IF COL_LENGTH('dbo.CustomerFamilyMembers', 'WhatsAppNumber') IS NULL ALTER TABLE dbo.CustomerFamilyMembers ADD WhatsAppNumber nvarchar(30) NULL;
GO

/* existing names -> first name, unchanged (split when next edited) */
UPDATE dbo.CustomerContacts SET FirstName = LEFT(LTRIM(RTRIM(ContactName)), 100)
WHERE FirstName IS NULL AND NULLIF(LTRIM(RTRIM(ContactName)), N'') IS NOT NULL;
UPDATE dbo.CustomerFamilyMembers SET FirstName = LEFT(LTRIM(RTRIM(Name)), 100)
WHERE FirstName IS NULL AND NULLIF(LTRIM(RTRIM(Name)), N'') IS NOT NULL;
GO

CREATE OR ALTER TRIGGER dbo.trg_CustomerContacts_DeleteDependents ON dbo.CustomerContacts AFTER DELETE AS
BEGIN
    SET NOCOUNT ON;
    DELETE f FROM dbo.CustomerFamilyMembers f
    WHERE f.SponsorContactId IN (SELECT d.ContactId FROM deleted d);
END
GO

PRINT N'042 Customer kinds and dependents: done.';
