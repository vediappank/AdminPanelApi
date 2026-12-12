/*
  038 - Enquiries (Bliss CRM, Enquiry sources)
  =============================================
  Same script in two places:
    BusinessPanelApi/database/2026-12-11_enquiries.sql       run by hand on the shared BusinessPanel database
    AdminPanelApi/TenantDatabase/Schema/038_Enquiries.sql     run automatically on every tenant database (BP_*)

  Run AFTER 2026-11-17_leads_and_sales.sql (enquiries convert into Leads, same as a Lead converts into a Sale).

  * dbo.Enquiries         ENQ-0001 (automatic), enquiry date (automatic), basic details only (name, mobile,
                          email), source + sub-source, status, optional follow-up date and assigned employee.
                          Full personal/company detail is captured only once converted to a Lead.
  * dbo.EnquiryServices   the services an enquiry is interested in (one or several, from the Service master) -
                          same shape as dbo.LeadServices.
  * usp_Enquiries_ConvertToLead  turns an enquiry into a Lead (name -> CompanyName, services copied); safe to
                          call twice - never creates a second Lead.

  EnquirySource values (4 sources): WebsiteFormEnquiry, WebsiteChatEnquiry, SocialMedia, DirectWalkIn.
  EnquirySubSource (optional, free use per source): SocialMedia -> LinkedIn / Facebook / Instagram / WhatsApp /
  YouTube; DirectWalkIn -> DirectCall / WalkIn / Referral.

  Nothing existing is changed. Safe to run more than once. SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
GO

/* Enquiries */
IF OBJECT_ID(N'dbo.Enquiries', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Enquiries
    (
        EnquiryId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Enquiries PRIMARY KEY,
        EnquiryCode NVARCHAR(20) NULL,
        Name nvarchar(200) NOT NULL,
        Mobile nvarchar(20) NOT NULL,
        Email nvarchar(150) NULL,
        EnquirySource nvarchar(30) NOT NULL,
        EnquirySubSource nvarchar(50) NULL,
        AssignedEmployeeId int NULL,
        EnquiryStatus nvarchar(30) NOT NULL CONSTRAINT DF_Enquiries_EnquiryStatus DEFAULT (N'New'),
        FollowUpAt datetime2(7) NULL,
        Notes nvarchar(1000) NULL,
        ConvertedLeadId int NULL,
        EnquiryDate datetime2(7) NOT NULL CONSTRAINT DF_Enquiries_EnquiryDate DEFAULT (SYSUTCDATETIME()),
        CreatedDate DATETIME2(7) NOT NULL CONSTRAINT DF_Enquiries_CreatedDate DEFAULT (SYSUTCDATETIME()),
        ModifiedDate DATETIME2(7) NULL,
        CONSTRAINT FK_Enquiries_AssignedEmployeeId FOREIGN KEY (AssignedEmployeeId) REFERENCES dbo.Employees (EmployeeId),
        CONSTRAINT FK_Enquiries_ConvertedLeadId FOREIGN KEY (ConvertedLeadId) REFERENCES dbo.Leads (LeadId)
    );
    CREATE UNIQUE INDEX UX_Enquiries_EnquiryCode ON dbo.Enquiries (EnquiryCode) WHERE EnquiryCode IS NOT NULL;
    CREATE INDEX IX_Enquiries_Status ON dbo.Enquiries (EnquiryStatus);
    CREATE INDEX IX_Enquiries_AssignedEmployeeId ON dbo.Enquiries (AssignedEmployeeId);
    RAISERROR(N'CREATED dbo.Enquiries', 10, 1) WITH NOWAIT;
END
GO
IF OBJECT_ID(N'dbo.usp_Enquiries_GetPaged', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_Enquiries_GetPaged;
GO
CREATE PROCEDURE dbo.usp_Enquiries_GetPaged
    @PageNumber int = 1,
    @PageSize int = 25
AS
BEGIN
    SET NOCOUNT ON;
    IF @PageNumber < 1 SET @PageNumber = 1;
    IF @PageSize < 1 SET @PageSize = 25;
    IF @PageSize > 200 SET @PageSize = 200;

    SELECT COUNT(1) AS TotalCount FROM dbo.Enquiries;

    SELECT
        EnquiryId,
        EnquiryCode,
        Name,
        Mobile,
        Email,
        EnquirySource,
        EnquirySubSource,
        AssignedEmployeeId,
        EnquiryStatus,
        FollowUpAt,
        Notes,
        ConvertedLeadId,
        EnquiryDate,
        CreatedDate,
        ModifiedDate
    FROM dbo.Enquiries
    ORDER BY EnquiryId DESC
    OFFSET (@PageNumber - 1) * @PageSize ROWS
    FETCH NEXT @PageSize ROWS ONLY;
END
GO
IF OBJECT_ID(N'dbo.usp_Enquiries_GetById', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_Enquiries_GetById;
GO
CREATE PROCEDURE dbo.usp_Enquiries_GetById
    @Id int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        EnquiryId,
        EnquiryCode,
        Name,
        Mobile,
        Email,
        EnquirySource,
        EnquirySubSource,
        AssignedEmployeeId,
        EnquiryStatus,
        FollowUpAt,
        Notes,
        ConvertedLeadId,
        EnquiryDate,
        CreatedDate,
        ModifiedDate
    FROM dbo.Enquiries
    WHERE EnquiryId = @Id;
END
GO
IF OBJECT_ID(N'dbo.usp_Enquiries_Insert', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_Enquiries_Insert;
GO
CREATE PROCEDURE dbo.usp_Enquiries_Insert
    @Name nvarchar(200),
    @Mobile nvarchar(20),
    @Email nvarchar(150) = NULL,
    @EnquirySource nvarchar(30),
    @EnquirySubSource nvarchar(50) = NULL,
    @AssignedEmployeeId int = NULL,
    @EnquiryStatus nvarchar(30) = N'New',
    @FollowUpAt datetime2(7) = NULL,
    @Notes nvarchar(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO dbo.Enquiries
    (
        Name,
        Mobile,
        Email,
        EnquirySource,
        EnquirySubSource,
        AssignedEmployeeId,
        EnquiryStatus,
        FollowUpAt,
        Notes
    )
    VALUES
    (
        @Name,
        @Mobile,
        @Email,
        @EnquirySource,
        @EnquirySubSource,
        @AssignedEmployeeId,
        @EnquiryStatus,
        @FollowUpAt,
        @Notes
    );

    DECLARE @NewId int = CONVERT(int, SCOPE_IDENTITY());
    UPDATE dbo.Enquiries SET EnquiryCode = N'ENQ-' + RIGHT(N'0000' + CAST(EnquiryId AS nvarchar(10)), 4) WHERE EnquiryId = @NewId;

    SELECT
        EnquiryId,
        EnquiryCode,
        Name,
        Mobile,
        Email,
        EnquirySource,
        EnquirySubSource,
        AssignedEmployeeId,
        EnquiryStatus,
        FollowUpAt,
        Notes,
        ConvertedLeadId,
        EnquiryDate,
        CreatedDate,
        ModifiedDate
    FROM dbo.Enquiries
    WHERE EnquiryId = @NewId;
END
GO
IF OBJECT_ID(N'dbo.usp_Enquiries_Update', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_Enquiries_Update;
GO
CREATE PROCEDURE dbo.usp_Enquiries_Update
    @Id int,
    @Name nvarchar(200),
    @Mobile nvarchar(20),
    @Email nvarchar(150) = NULL,
    @EnquirySource nvarchar(30),
    @EnquirySubSource nvarchar(50) = NULL,
    @AssignedEmployeeId int = NULL,
    @EnquiryStatus nvarchar(30) = N'New',
    @FollowUpAt datetime2(7) = NULL,
    @Notes nvarchar(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.Enquiries
    SET
        Name = @Name,
        Mobile = @Mobile,
        Email = @Email,
        EnquirySource = @EnquirySource,
        EnquirySubSource = @EnquirySubSource,
        AssignedEmployeeId = @AssignedEmployeeId,
        EnquiryStatus = @EnquiryStatus,
        FollowUpAt = @FollowUpAt,
        Notes = @Notes,
        ModifiedDate = SYSUTCDATETIME()
    WHERE EnquiryId = @Id;

    SELECT
        EnquiryId,
        EnquiryCode,
        Name,
        Mobile,
        Email,
        EnquirySource,
        EnquirySubSource,
        AssignedEmployeeId,
        EnquiryStatus,
        FollowUpAt,
        Notes,
        ConvertedLeadId,
        EnquiryDate,
        CreatedDate,
        ModifiedDate
    FROM dbo.Enquiries
    WHERE EnquiryId = @Id;
END
GO
IF OBJECT_ID(N'dbo.usp_Enquiries_Delete', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_Enquiries_Delete;
GO
CREATE PROCEDURE dbo.usp_Enquiries_Delete
    @Id int
AS
BEGIN
    SET NOCOUNT ON;
    DELETE FROM dbo.Enquiries WHERE EnquiryId = @Id;
    SELECT @@ROWCOUNT AS AffectedRows;
END
GO
/* EnquiryServices */
IF OBJECT_ID(N'dbo.EnquiryServices', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.EnquiryServices
    (
        EnquiryServiceId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_EnquiryServices PRIMARY KEY,
        EnquiryId int NOT NULL,
        ServiceId int NOT NULL,
        CreatedDate DATETIME2(7) NOT NULL CONSTRAINT DF_EnquiryServices_CreatedDate DEFAULT (SYSUTCDATETIME()),
        ModifiedDate DATETIME2(7) NULL,
        CONSTRAINT FK_EnquiryServices_Enquiries FOREIGN KEY (EnquiryId) REFERENCES dbo.Enquiries (EnquiryId) ON DELETE CASCADE,
        CONSTRAINT FK_EnquiryServices_Services FOREIGN KEY (ServiceId) REFERENCES dbo.Services (ServiceId)
    );
    CREATE INDEX IX_EnquiryServices_EnquiryId ON dbo.EnquiryServices (EnquiryId);
    CREATE UNIQUE INDEX UX_EnquiryServices_EnquiryService ON dbo.EnquiryServices (EnquiryId, ServiceId);
    RAISERROR(N'CREATED dbo.EnquiryServices', 10, 1) WITH NOWAIT;
END
GO
IF OBJECT_ID(N'dbo.usp_EnquiryServices_GetPaged', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_EnquiryServices_GetPaged;
GO
CREATE PROCEDURE dbo.usp_EnquiryServices_GetPaged
    @PageNumber int = 1,
    @PageSize int = 25
AS
BEGIN
    SET NOCOUNT ON;
    IF @PageNumber < 1 SET @PageNumber = 1;
    IF @PageSize < 1 SET @PageSize = 25;
    IF @PageSize > 200 SET @PageSize = 200;

    SELECT COUNT(1) AS TotalCount FROM dbo.EnquiryServices;

    SELECT
        EnquiryServiceId,
        EnquiryId,
        ServiceId,
        CreatedDate,
        ModifiedDate
    FROM dbo.EnquiryServices
    ORDER BY EnquiryServiceId DESC
    OFFSET (@PageNumber - 1) * @PageSize ROWS
    FETCH NEXT @PageSize ROWS ONLY;
END
GO
IF OBJECT_ID(N'dbo.usp_EnquiryServices_GetById', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_EnquiryServices_GetById;
GO
CREATE PROCEDURE dbo.usp_EnquiryServices_GetById
    @Id int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        EnquiryServiceId,
        EnquiryId,
        ServiceId,
        CreatedDate,
        ModifiedDate
    FROM dbo.EnquiryServices
    WHERE EnquiryServiceId = @Id;
END
GO
IF OBJECT_ID(N'dbo.usp_EnquiryServices_Insert', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_EnquiryServices_Insert;
GO
CREATE PROCEDURE dbo.usp_EnquiryServices_Insert
    @EnquiryId int,
    @ServiceId int
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO dbo.EnquiryServices
    (
        EnquiryId,
        ServiceId
    )
    VALUES
    (
        @EnquiryId,
        @ServiceId
    );

    DECLARE @NewId int = CONVERT(int, SCOPE_IDENTITY());
    SELECT
        EnquiryServiceId,
        EnquiryId,
        ServiceId,
        CreatedDate,
        ModifiedDate
    FROM dbo.EnquiryServices
    WHERE EnquiryServiceId = @NewId;
END
GO
IF OBJECT_ID(N'dbo.usp_EnquiryServices_Update', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_EnquiryServices_Update;
GO
CREATE PROCEDURE dbo.usp_EnquiryServices_Update
    @Id int,
    @EnquiryId int,
    @ServiceId int
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.EnquiryServices
    SET
        EnquiryId = @EnquiryId,
        ServiceId = @ServiceId,
        ModifiedDate = SYSUTCDATETIME()
    WHERE EnquiryServiceId = @Id;

    SELECT
        EnquiryServiceId,
        EnquiryId,
        ServiceId,
        CreatedDate,
        ModifiedDate
    FROM dbo.EnquiryServices
    WHERE EnquiryServiceId = @Id;
END
GO
IF OBJECT_ID(N'dbo.usp_EnquiryServices_Delete', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_EnquiryServices_Delete;
GO
CREATE PROCEDURE dbo.usp_EnquiryServices_Delete
    @Id int
AS
BEGIN
    SET NOCOUNT ON;
    DELETE FROM dbo.EnquiryServices WHERE EnquiryServiceId = @Id;
    SELECT @@ROWCOUNT AS AffectedRows;
END
GO

/* ---- Enquiry -> Lead conversion ----
   Name is copied into Lead.CompanyName (Enquiries don't distinguish a person from a company - that
   distinction, and the rest of the full detail, is only collected once it becomes a Lead). Source mapping
   re-uses the Lead source list already in the Business Panel UI; EnquirySubSource is kept on the Enquiry
   itself for traceability and, where there is no equivalent LeadSource value, is copied into
   LeadSourceOther instead. */
IF OBJECT_ID(N'dbo.usp_Enquiries_ConvertToLead', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_Enquiries_ConvertToLead;
GO
CREATE PROCEDURE dbo.usp_Enquiries_ConvertToLead
    @EnquiryId INT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Name NVARCHAR(200), @Mobile NVARCHAR(20), @Email NVARCHAR(150),
            @Source NVARCHAR(30), @SubSource NVARCHAR(50), @Employee INT, @Existing INT,
            @LeadSource NVARCHAR(30), @LeadSourceOther NVARCHAR(100);

    SELECT @Existing = ConvertedLeadId FROM dbo.Enquiries WHERE EnquiryId = @EnquiryId;
    IF @Existing IS NOT NULL
    BEGIN   -- already converted: hand back the same lead, never create a second one
        SELECT LeadId, LeadCode FROM dbo.Leads WHERE LeadId = @Existing;
        RETURN;
    END;

    SELECT @Name = Name, @Mobile = Mobile, @Email = Email, @Source = EnquirySource,
           @SubSource = EnquirySubSource, @Employee = AssignedEmployeeId
    FROM dbo.Enquiries WHERE EnquiryId = @EnquiryId;
    IF @Name IS NULL THROW 50020, 'The enquiry was not found.', 1;
    IF @Employee IS NULL THROW 50022, 'Assign an employee to this enquiry before converting it to a lead.', 1;

    SELECT @LeadSource = CASE
            WHEN @Source = N'WebsiteFormEnquiry' THEN N'Website'
            WHEN @Source = N'WebsiteChatEnquiry' THEN N'Website'
            WHEN @Source = N'SocialMedia' THEN N'Social Media'
            WHEN @Source = N'DirectWalkIn' AND @SubSource = N'Referral' THEN N'Referral'
            WHEN @Source = N'DirectWalkIn' AND @SubSource = N'WalkIn' THEN N'Walk-in Customer'
            ELSE N'Other'
        END,
        @LeadSourceOther = CASE
            WHEN @Source = N'DirectWalkIn' AND @SubSource = N'DirectCall' THEN N'Direct Call'
            WHEN @Source NOT IN (N'WebsiteFormEnquiry', N'WebsiteChatEnquiry', N'SocialMedia') AND @SubSource IS NULL THEN @Source
            ELSE NULL
        END;

    BEGIN TRANSACTION;
        INSERT dbo.Leads (CompanyName, Mobile, Email, LeadSource, LeadSourceOther, AssignedEmployeeId, LeadStatus)
        VALUES (@Name, @Mobile, @Email, @LeadSource, @LeadSourceOther, @Employee, N'New');
        DECLARE @NewId INT = CONVERT(INT, SCOPE_IDENTITY());
        UPDATE dbo.Leads SET LeadCode = N'LD-' + RIGHT(N'0000' + CAST(@NewId AS NVARCHAR(10)), 4) WHERE LeadId = @NewId;
        INSERT dbo.LeadServices (LeadId, ServiceId)
            SELECT @NewId, ServiceId FROM dbo.EnquiryServices WHERE EnquiryId = @EnquiryId;
        UPDATE dbo.Enquiries SET EnquiryStatus = N'Converted to Lead', ConvertedLeadId = @NewId, ModifiedDate = SYSUTCDATETIME() WHERE EnquiryId = @EnquiryId;
    COMMIT TRANSACTION;

    SELECT LeadId, LeadCode FROM dbo.Leads WHERE LeadId = @NewId;
END
GO

/* ---- Menu: appended to the existing 'Leads & Sales' section, after Sales Services ---- */
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL
BEGIN
    DECLARE @App NVARCHAR(30), @Parent INT, @Max INT;
    SELECT TOP (1) @App = ApplicationCode FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'customers' ORDER BY MenuItemId;
    SELECT @Parent = MenuItemId FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'leads-sales';
    SELECT @Max = ISNULL(MAX(DisplayOrder), 0) FROM dbo.MenuItems WHERE ParentMenuItemId = @Parent;
    IF NOT EXISTS (SELECT 1 FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'enquiries')
        INSERT dbo.MenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'enquiries', N'Enquiries', N'inbox', NULL, 1, N'Leads & Sales', N'/enquiries', @Max + 1, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
    IF NOT EXISTS (SELECT 1 FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'enquiry-services')
        INSERT dbo.MenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'enquiry-services', N'Enquiry Services', N'list_alt', NULL, 1, N'Leads & Sales', N'/enquiry-services', @Max + 2, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
END
GO
IF OBJECT_ID(N'dbo.RolePermissions', N'U') IS NOT NULL
BEGIN
    INSERT dbo.RolePermissions (RoleId, MenuKey, CanView, CanAdd, CanEdit, CanDelete, CanImport, CanExport)
    SELECT rp.RoleId, N'enquiries', rp.CanView, rp.CanAdd, rp.CanEdit, rp.CanDelete, 0, rp.CanExport
    FROM dbo.RolePermissions rp
    WHERE LOWER(rp.MenuKey) = N'customers'
      AND NOT EXISTS (SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleId = rp.RoleId AND LOWER(x.MenuKey) = N'enquiries');
    INSERT dbo.RolePermissions (RoleId, MenuKey, CanView, CanAdd, CanEdit, CanDelete, CanImport, CanExport)
    SELECT rp.RoleId, N'enquiry-services', rp.CanView, rp.CanAdd, rp.CanEdit, rp.CanDelete, 0, rp.CanExport
    FROM dbo.RolePermissions rp
    WHERE LOWER(rp.MenuKey) = N'customers'
      AND NOT EXISTS (SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleId = rp.RoleId AND LOWER(x.MenuKey) = N'enquiry-services');
END
GO
