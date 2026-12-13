/* =====================================================================================================
   047 - Phase 1 (CRM capture), part B
   * Referral: who referred an enquiry / a lead - an existing customer, or a name and mobile.
     Convert to Lead copies it; the sale and the tracker reach it through their lead.
   * usp_Leads_QuickQuotation: "New quotation" on a lead in one step - links the customer when given,
     converts the lead to a sale (or reuses its sale), confirms the sale and prepares the draft quotation
     (or hands back the open one).
   Safe to run more than once.
   ===================================================================================================== */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.Enquiries', 'ReferredByCustomerId') IS NULL ALTER TABLE dbo.Enquiries ADD ReferredByCustomerId int NULL;
IF COL_LENGTH('dbo.Enquiries', 'ReferredByName') IS NULL ALTER TABLE dbo.Enquiries ADD ReferredByName nvarchar(150) NULL;
IF COL_LENGTH('dbo.Enquiries', 'ReferredByMobile') IS NULL ALTER TABLE dbo.Enquiries ADD ReferredByMobile nvarchar(20) NULL;
IF COL_LENGTH('dbo.Leads', 'ReferredByCustomerId') IS NULL ALTER TABLE dbo.Leads ADD ReferredByCustomerId int NULL;
IF COL_LENGTH('dbo.Leads', 'ReferredByName') IS NULL ALTER TABLE dbo.Leads ADD ReferredByName nvarchar(150) NULL;
IF COL_LENGTH('dbo.Leads', 'ReferredByMobile') IS NULL ALTER TABLE dbo.Leads ADD ReferredByMobile nvarchar(20) NULL;
GO
IF OBJECT_ID('dbo.FK_Enquiries_ReferredByCustomer', 'F') IS NULL
    ALTER TABLE dbo.Enquiries ADD CONSTRAINT FK_Enquiries_ReferredByCustomer FOREIGN KEY (ReferredByCustomerId) REFERENCES dbo.Customers (CustomerId);
IF OBJECT_ID('dbo.FK_Leads_ReferredByCustomer', 'F') IS NULL
    ALTER TABLE dbo.Leads ADD CONSTRAINT FK_Leads_ReferredByCustomer FOREIGN KEY (ReferredByCustomerId) REFERENCES dbo.Customers (CustomerId);
GO

CREATE OR ALTER PROCEDURE dbo.usp_Enquiries_GetPaged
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
        WhatsApp,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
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

CREATE OR ALTER PROCEDURE dbo.usp_Enquiries_GetById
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
        WhatsApp,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        ConvertedLeadId,
        EnquiryDate,
        CreatedDate,
        ModifiedDate
    FROM dbo.Enquiries
    WHERE EnquiryId = @Id;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Enquiries_Insert
    @Name nvarchar(200),
    @Mobile nvarchar(20),
    @Email nvarchar(150) = NULL,
    @EnquirySource nvarchar(30),
    @EnquirySubSource nvarchar(50) = NULL,
    @AssignedEmployeeId int = NULL,
    @EnquiryStatus nvarchar(30) = N'New',
    @FollowUpAt datetime2(7) = NULL,
    @Notes nvarchar(1000) = NULL,
    @WhatsApp nvarchar(20) = NULL,
    @Priority nvarchar(10) = NULL,
    @Tags nvarchar(400) = NULL,
    @PotentialRevenue decimal(18,2) = NULL,
    @ReferredByCustomerId int = NULL,
    @ReferredByName nvarchar(150) = NULL,
    @ReferredByMobile nvarchar(20) = NULL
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
        Notes,
        WhatsApp,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile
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
        @Notes,
        @WhatsApp,
        @Priority,
        @Tags,
        @PotentialRevenue,
        @ReferredByCustomerId,
        @ReferredByName,
        @ReferredByMobile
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
        WhatsApp,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        ConvertedLeadId,
        EnquiryDate,
        CreatedDate,
        ModifiedDate
    FROM dbo.Enquiries
    WHERE EnquiryId = @NewId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Enquiries_Update
    @Id int,
    @Name nvarchar(200),
    @Mobile nvarchar(20),
    @Email nvarchar(150) = NULL,
    @EnquirySource nvarchar(30),
    @EnquirySubSource nvarchar(50) = NULL,
    @AssignedEmployeeId int = NULL,
    @EnquiryStatus nvarchar(30) = N'New',
    @FollowUpAt datetime2(7) = NULL,
    @Notes nvarchar(1000) = NULL,
    @WhatsApp nvarchar(20) = NULL,
    @Priority nvarchar(10) = NULL,
    @Tags nvarchar(400) = NULL,
    @PotentialRevenue decimal(18,2) = NULL,
    @ReferredByCustomerId int = NULL,
    @ReferredByName nvarchar(150) = NULL,
    @ReferredByMobile nvarchar(20) = NULL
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
        WhatsApp = @WhatsApp,
        Priority = @Priority,
        Tags = @Tags,
        PotentialRevenue = @PotentialRevenue,
        ReferredByCustomerId = @ReferredByCustomerId,
        ReferredByName = @ReferredByName,
        ReferredByMobile = @ReferredByMobile,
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
        WhatsApp,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        ConvertedLeadId,
        EnquiryDate,
        CreatedDate,
        ModifiedDate
    FROM dbo.Enquiries
    WHERE EnquiryId = @Id;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Leads_GetPaged
    @PageNumber int = 1,
    @PageSize int = 25
AS
BEGIN
    SET NOCOUNT ON;
    IF @PageNumber < 1 SET @PageNumber = 1;
    IF @PageSize < 1 SET @PageSize = 25;
    IF @PageSize > 200 SET @PageSize = 200;

    SELECT COUNT(1) AS TotalCount FROM dbo.Leads;

    SELECT
        LeadId,
        LeadCode,
        CustomerId,
        CompanyName,
        ContactPerson,
        Mobile,
        WhatsApp,
        Email,
        CompanyLocation,
        LeadSource,
        LeadSourceOther,
        AssignedEmployeeId,
        LeadStatus,
        Remarks,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        NextFollowUpAt,
        CustomerResponse,
        LostReason,
        LeadDate,
        CreatedDate,
        ModifiedDate
    FROM dbo.Leads
    ORDER BY LeadId DESC
    OFFSET (@PageNumber - 1) * @PageSize ROWS
    FETCH NEXT @PageSize ROWS ONLY;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Leads_GetById
    @Id int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT
        LeadId,
        LeadCode,
        CustomerId,
        CompanyName,
        ContactPerson,
        Mobile,
        WhatsApp,
        Email,
        CompanyLocation,
        LeadSource,
        LeadSourceOther,
        AssignedEmployeeId,
        LeadStatus,
        Remarks,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        NextFollowUpAt,
        CustomerResponse,
        LostReason,
        LeadDate,
        CreatedDate,
        ModifiedDate
    FROM dbo.Leads
    WHERE LeadId = @Id;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Leads_Insert
    @CustomerId int = NULL,
    @CompanyName nvarchar(200),
    @ContactPerson nvarchar(150) = NULL,
    @Mobile nvarchar(20),
    @WhatsApp nvarchar(20) = NULL,
    @Email nvarchar(150) = NULL,
    @CompanyLocation nvarchar(100) = NULL,
    @LeadSource nvarchar(30),
    @LeadSourceOther nvarchar(100) = NULL,
    @AssignedEmployeeId int,
    @LeadStatus nvarchar(40) = N'New',
    @Remarks nvarchar(1000) = NULL,
    @NextFollowUpAt datetime2(7) = NULL,
    @CustomerResponse nvarchar(500) = NULL,
    @LostReason nvarchar(500) = NULL,
    @Priority nvarchar(10) = NULL,
    @Tags nvarchar(400) = NULL,
    @PotentialRevenue decimal(18,2) = NULL,
    @ReferredByCustomerId int = NULL,
    @ReferredByName nvarchar(150) = NULL,
    @ReferredByMobile nvarchar(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    INSERT INTO dbo.Leads
    (
        CustomerId,
        CompanyName,
        ContactPerson,
        Mobile,
        WhatsApp,
        Email,
        CompanyLocation,
        LeadSource,
        LeadSourceOther,
        AssignedEmployeeId,
        LeadStatus,
        Remarks,
        NextFollowUpAt,
        CustomerResponse,
        LostReason,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile
    )
    VALUES
    (
        @CustomerId,
        @CompanyName,
        @ContactPerson,
        @Mobile,
        @WhatsApp,
        @Email,
        @CompanyLocation,
        @LeadSource,
        @LeadSourceOther,
        @AssignedEmployeeId,
        @LeadStatus,
        @Remarks,
        @NextFollowUpAt,
        @CustomerResponse,
        @LostReason,
        @Priority,
        @Tags,
        @PotentialRevenue,
        @ReferredByCustomerId,
        @ReferredByName,
        @ReferredByMobile
    );

    DECLARE @NewId int = CONVERT(int, SCOPE_IDENTITY());
    UPDATE dbo.Leads SET LeadCode = N'LD-' + RIGHT(N'0000' + CAST(LeadId AS nvarchar(10)), 4) WHERE LeadId = @NewId;

    SELECT
        LeadId,
        LeadCode,
        CustomerId,
        CompanyName,
        ContactPerson,
        Mobile,
        WhatsApp,
        Email,
        CompanyLocation,
        LeadSource,
        LeadSourceOther,
        AssignedEmployeeId,
        LeadStatus,
        Remarks,
        NextFollowUpAt,
        CustomerResponse,
        LostReason,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        LeadDate,
        CreatedDate,
        ModifiedDate
    FROM dbo.Leads
    WHERE LeadId = @NewId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Leads_Update
    @Id int,
    @CustomerId int = NULL,
    @CompanyName nvarchar(200),
    @ContactPerson nvarchar(150) = NULL,
    @Mobile nvarchar(20),
    @WhatsApp nvarchar(20) = NULL,
    @Email nvarchar(150) = NULL,
    @CompanyLocation nvarchar(100) = NULL,
    @LeadSource nvarchar(30),
    @LeadSourceOther nvarchar(100) = NULL,
    @AssignedEmployeeId int,
    @LeadStatus nvarchar(40) = N'New',
    @Remarks nvarchar(1000) = NULL,
    @NextFollowUpAt datetime2(7) = NULL,
    @CustomerResponse nvarchar(500) = NULL,
    @LostReason nvarchar(500) = NULL,
    @Priority nvarchar(10) = NULL,
    @Tags nvarchar(400) = NULL,
    @PotentialRevenue decimal(18,2) = NULL,
    @ReferredByCustomerId int = NULL,
    @ReferredByName nvarchar(150) = NULL,
    @ReferredByMobile nvarchar(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.Leads
    SET
        CustomerId = @CustomerId,
        CompanyName = @CompanyName,
        ContactPerson = @ContactPerson,
        Mobile = @Mobile,
        WhatsApp = @WhatsApp,
        Email = @Email,
        CompanyLocation = @CompanyLocation,
        LeadSource = @LeadSource,
        LeadSourceOther = @LeadSourceOther,
        AssignedEmployeeId = @AssignedEmployeeId,
        LeadStatus = @LeadStatus,
        Remarks = @Remarks,
        NextFollowUpAt = @NextFollowUpAt,
        CustomerResponse = @CustomerResponse,
        LostReason = @LostReason,
        Priority = @Priority,
        Tags = @Tags,
        PotentialRevenue = @PotentialRevenue,
        ReferredByCustomerId = @ReferredByCustomerId,
        ReferredByName = @ReferredByName,
        ReferredByMobile = @ReferredByMobile,
        ModifiedDate = SYSUTCDATETIME()
    WHERE LeadId = @Id;

    SELECT
        LeadId,
        LeadCode,
        CustomerId,
        CompanyName,
        ContactPerson,
        Mobile,
        WhatsApp,
        Email,
        CompanyLocation,
        LeadSource,
        LeadSourceOther,
        AssignedEmployeeId,
        LeadStatus,
        Remarks,
        Priority,
        Tags,
        PotentialRevenue,
        ReferredByCustomerId,
        ReferredByName,
        ReferredByMobile,
        NextFollowUpAt,
        CustomerResponse,
        LostReason,
        LeadDate,
        CreatedDate,
        ModifiedDate
    FROM dbo.Leads
    WHERE LeadId = @Id;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Enquiries_ConvertToLead
    @EnquiryId INT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Name NVARCHAR(200), @Mobile NVARCHAR(20), @Email NVARCHAR(150),
            @Source NVARCHAR(30), @SubSource NVARCHAR(50), @Employee INT, @Existing INT,
            @LeadSource NVARCHAR(30), @LeadSourceOther NVARCHAR(100),
            @WhatsApp NVARCHAR(20), @Priority NVARCHAR(10), @Tags NVARCHAR(400), @PotentialRevenue DECIMAL(18,2),
            @RefCustomer INT, @RefName NVARCHAR(150), @RefMobile NVARCHAR(20);

    SELECT @Existing = ConvertedLeadId FROM dbo.Enquiries WHERE EnquiryId = @EnquiryId;
    IF @Existing IS NOT NULL
    BEGIN   -- already converted: hand back the same lead, never create a second one
        SELECT LeadId, LeadCode FROM dbo.Leads WHERE LeadId = @Existing;
        RETURN;
    END;

    SELECT @Name = Name, @Mobile = Mobile, @Email = Email, @Source = EnquirySource,
           @SubSource = EnquirySubSource, @Employee = AssignedEmployeeId,
           @WhatsApp = WhatsApp, @Priority = Priority, @Tags = Tags, @PotentialRevenue = PotentialRevenue,
           @RefCustomer = ReferredByCustomerId, @RefName = ReferredByName, @RefMobile = ReferredByMobile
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
        INSERT dbo.Leads (CompanyName, Mobile, WhatsApp, Email, LeadSource, LeadSourceOther, AssignedEmployeeId, LeadStatus, Priority, Tags, PotentialRevenue, ReferredByCustomerId, ReferredByName, ReferredByMobile)
        VALUES (@Name, @Mobile, @WhatsApp, @Email, @LeadSource, @LeadSourceOther, @Employee, N'New', @Priority, @Tags, @PotentialRevenue, @RefCustomer, @RefName, @RefMobile);
        DECLARE @NewId INT = CONVERT(INT, SCOPE_IDENTITY());
        UPDATE dbo.Leads SET LeadCode = N'LD-' + RIGHT(N'0000' + CAST(@NewId AS NVARCHAR(10)), 4) WHERE LeadId = @NewId;
        INSERT dbo.LeadServices (LeadId, ServiceId)
            SELECT @NewId, ServiceId FROM dbo.EnquiryServices WHERE EnquiryId = @EnquiryId;
        UPDATE dbo.Enquiries SET EnquiryStatus = N'Converted to Lead', ConvertedLeadId = @NewId, ModifiedDate = SYSUTCDATETIME() WHERE EnquiryId = @EnquiryId;
    COMMIT TRANSACTION;

    SELECT LeadId, LeadCode FROM dbo.Leads WHERE LeadId = @NewId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Leads_QuickQuotation
    @LeadId int,
    @CustomerId int = NULL,
    @UserId int = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @LeadCustomer int, @Revenue decimal(18,2), @Found bit = 0;
    SELECT @Found = 1, @LeadCustomer = CustomerId, @Revenue = PotentialRevenue FROM dbo.Leads WHERE LeadId = @LeadId;
    IF @Found = 0 THROW 50010, 'The lead was not found.', 1;
    IF @LeadCustomer IS NULL AND @CustomerId IS NULL
        THROW 50012, 'Link the lead to a customer (company) before preparing a quotation.', 1;
    IF @LeadCustomer IS NULL AND NOT EXISTS (SELECT 1 FROM dbo.Customers WHERE CustomerId = @CustomerId)
        THROW 50013, 'The customer was not found.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.LeadServices WHERE LeadId = @LeadId)
       AND NOT EXISTS (SELECT 1 FROM dbo.SalesOpportunityServices s JOIN dbo.SalesOpportunities o ON o.SalesOpportunityId = s.SalesOpportunityId WHERE o.LeadId = @LeadId)
        THROW 50025, 'Add at least one service to the lead before preparing a quotation.', 1;

    DECLARE @Sale int, @Quote int;
    DECLARE @r TABLE (Id int, Code nvarchar(20));
    DECLARE @q TABLE (Id int);
    BEGIN TRANSACTION;
        IF @LeadCustomer IS NULL
            UPDATE dbo.Leads SET CustomerId = @CustomerId, ModifiedDate = SYSUTCDATETIME() WHERE LeadId = @LeadId;

        INSERT @r EXEC dbo.usp_Leads_ConvertToSales @LeadId = @LeadId;   -- reuses the sale of an already converted lead
        SET @Sale = (SELECT TOP (1) Id FROM @r);

        UPDATE dbo.SalesOpportunities
        SET SalesStatus = CASE WHEN SalesStatus IN (N'Confirmed', N'Awaiting Quotation / Accounts') THEN SalesStatus ELSE N'Confirmed' END,
            EstimatedValue = ISNULL(EstimatedValue, @Revenue),
            ModifiedDate = SYSUTCDATETIME()
        WHERE SalesOpportunityId = @Sale;

        INSERT @q EXEC dbo.usp_SalesQuotations_Generate @SalesOpportunityId = @Sale, @CreatedBy = @UserId;   -- or the open one
        SET @Quote = (SELECT TOP (1) Id FROM @q);
    COMMIT TRANSACTION;

    SELECT @Sale AS SalesOpportunityId, @Quote AS SalesQuotationId;
END
GO
