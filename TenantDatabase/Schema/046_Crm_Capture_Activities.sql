/* =====================================================================================================
   046 - Phase 1 (CRM capture), part A
   * Enquiries: WhatsApp, Priority (Low / Medium / High), Tags (comma separated), PotentialRevenue (AED).
   * Leads: Priority, Tags, PotentialRevenue (a lead already has WhatsApp). Convert to Lead copies them.
   * dbo.Activities: the activity log (chatter) of an enquiry, a lead or a customer - call in / out,
     WhatsApp in / out, email in / out, walk-in visit, note - with an optional next follow-up date and time.
     A next follow-up moves the enquiry's FollowUpAt / the lead's NextFollowUpAt. A lead activity is also
     written to dbo.LeadFollowUps, so the screens and dashboards that read that table keep working.
   * usp_Activities_MyFollowUps: overdue and due follow-ups of the signed-in user (dashboard card, bell).
   Safe to run more than once.
   ===================================================================================================== */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF COL_LENGTH('dbo.Enquiries', 'WhatsApp') IS NULL ALTER TABLE dbo.Enquiries ADD WhatsApp nvarchar(20) NULL;
IF COL_LENGTH('dbo.Enquiries', 'Priority') IS NULL ALTER TABLE dbo.Enquiries ADD Priority nvarchar(10) NULL;
IF COL_LENGTH('dbo.Enquiries', 'Tags') IS NULL ALTER TABLE dbo.Enquiries ADD Tags nvarchar(400) NULL;
IF COL_LENGTH('dbo.Enquiries', 'PotentialRevenue') IS NULL ALTER TABLE dbo.Enquiries ADD PotentialRevenue decimal(18,2) NULL;
IF COL_LENGTH('dbo.Leads', 'Priority') IS NULL ALTER TABLE dbo.Leads ADD Priority nvarchar(10) NULL;
IF COL_LENGTH('dbo.Leads', 'Tags') IS NULL ALTER TABLE dbo.Leads ADD Tags nvarchar(400) NULL;
IF COL_LENGTH('dbo.Leads', 'PotentialRevenue') IS NULL ALTER TABLE dbo.Leads ADD PotentialRevenue decimal(18,2) NULL;
GO

IF OBJECT_ID('dbo.CK_Enquiries_Priority', 'C') IS NULL
    ALTER TABLE dbo.Enquiries ADD CONSTRAINT CK_Enquiries_Priority CHECK (Priority IS NULL OR Priority IN (N'Low', N'Medium', N'High'));
IF OBJECT_ID('dbo.CK_Leads_Priority', 'C') IS NULL
    ALTER TABLE dbo.Leads ADD CONSTRAINT CK_Leads_Priority CHECK (Priority IS NULL OR Priority IN (N'Low', N'Medium', N'High'));
IF OBJECT_ID('dbo.CK_Enquiries_PotentialRevenue', 'C') IS NULL
    ALTER TABLE dbo.Enquiries ADD CONSTRAINT CK_Enquiries_PotentialRevenue CHECK (PotentialRevenue IS NULL OR PotentialRevenue >= 0);
IF OBJECT_ID('dbo.CK_Leads_PotentialRevenue', 'C') IS NULL
    ALTER TABLE dbo.Leads ADD CONSTRAINT CK_Leads_PotentialRevenue CHECK (PotentialRevenue IS NULL OR PotentialRevenue >= 0);
GO

IF OBJECT_ID('dbo.Activities', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.Activities
    (
        ActivityId            int IDENTITY(1,1) NOT NULL CONSTRAINT PK_Activities PRIMARY KEY,
        EntityType            nvarchar(20)   NOT NULL CONSTRAINT CK_Activities_EntityType CHECK (EntityType IN (N'Enquiry', N'Lead', N'Customer')),
        EntityId              int            NOT NULL,
        ActivityType          nvarchar(20)   NOT NULL CONSTRAINT CK_Activities_Type CHECK (ActivityType IN (N'CallIn', N'CallOut', N'WhatsAppIn', N'WhatsAppOut', N'EmailIn', N'EmailOut', N'WalkIn', N'Note')),
        Notes                 nvarchar(2000) NOT NULL,
        ActivityAt            datetime2(7)   NOT NULL CONSTRAINT DF_Activities_ActivityAt DEFAULT (SYSUTCDATETIME()),
        NextFollowUpAt        datetime2(7)   NULL,
        CreatedBy             int            NULL,
        SourceLeadFollowUpId  int            NULL,
        CreatedDate           datetime2(7)   NOT NULL CONSTRAINT DF_Activities_CreatedDate DEFAULT (SYSUTCDATETIME())
    );
    CREATE INDEX IX_Activities_Entity ON dbo.Activities (EntityType, EntityId, ActivityAt DESC);
    CREATE INDEX IX_Activities_FollowUp ON dbo.Activities (NextFollowUpAt) WHERE NextFollowUpAt IS NOT NULL;
END;
GO

/* the lead follow-ups recorded so far become activities (once) */
INSERT dbo.Activities (EntityType, EntityId, ActivityType, Notes, ActivityAt, NextFollowUpAt, SourceLeadFollowUpId, CreatedDate)
SELECT N'Lead', f.LeadId,
       CASE WHEN f.ContactType LIKE N'%Call%' THEN N'CallOut'
            WHEN f.ContactType LIKE N'%WhatsApp%' THEN N'WhatsAppOut'
            WHEN f.ContactType LIKE N'%Mail%' THEN N'EmailOut'
            WHEN f.ContactType LIKE N'%Meet%' OR f.ContactType LIKE N'%Visit%' OR f.ContactType LIKE N'%Walk%' THEN N'WalkIn'
            ELSE N'Note' END,
       ISNULL(NULLIF(LTRIM(RTRIM(f.Notes)), N''), N'(no notes)'), f.ContactedAt, f.NextFollowUpAt, f.LeadFollowUpId, f.CreatedDate
FROM dbo.LeadFollowUps f
WHERE NOT EXISTS (SELECT 1 FROM dbo.Activities a WHERE a.SourceLeadFollowUpId = f.LeadFollowUpId);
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
    @PotentialRevenue decimal(18,2) = NULL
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
        PotentialRevenue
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
        @PotentialRevenue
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
    @PotentialRevenue decimal(18,2) = NULL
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
    @PotentialRevenue decimal(18,2) = NULL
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
        PotentialRevenue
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
        @PotentialRevenue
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
    @PotentialRevenue decimal(18,2) = NULL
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
            @WhatsApp NVARCHAR(20), @Priority NVARCHAR(10), @Tags NVARCHAR(400), @PotentialRevenue DECIMAL(18,2);

    SELECT @Existing = ConvertedLeadId FROM dbo.Enquiries WHERE EnquiryId = @EnquiryId;
    IF @Existing IS NOT NULL
    BEGIN   -- already converted: hand back the same lead, never create a second one
        SELECT LeadId, LeadCode FROM dbo.Leads WHERE LeadId = @Existing;
        RETURN;
    END;

    SELECT @Name = Name, @Mobile = Mobile, @Email = Email, @Source = EnquirySource,
           @SubSource = EnquirySubSource, @Employee = AssignedEmployeeId,
           @WhatsApp = WhatsApp, @Priority = Priority, @Tags = Tags, @PotentialRevenue = PotentialRevenue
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
        INSERT dbo.Leads (CompanyName, Mobile, WhatsApp, Email, LeadSource, LeadSourceOther, AssignedEmployeeId, LeadStatus, Priority, Tags, PotentialRevenue)
        VALUES (@Name, @Mobile, @WhatsApp, @Email, @LeadSource, @LeadSourceOther, @Employee, N'New', @Priority, @Tags, @PotentialRevenue);
        DECLARE @NewId INT = CONVERT(INT, SCOPE_IDENTITY());
        UPDATE dbo.Leads SET LeadCode = N'LD-' + RIGHT(N'0000' + CAST(@NewId AS NVARCHAR(10)), 4) WHERE LeadId = @NewId;
        INSERT dbo.LeadServices (LeadId, ServiceId)
            SELECT @NewId, ServiceId FROM dbo.EnquiryServices WHERE EnquiryId = @EnquiryId;
        UPDATE dbo.Enquiries SET EnquiryStatus = N'Converted to Lead', ConvertedLeadId = @NewId, ModifiedDate = SYSUTCDATETIME() WHERE EnquiryId = @EnquiryId;
    COMMIT TRANSACTION;

    SELECT LeadId, LeadCode FROM dbo.Leads WHERE LeadId = @NewId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Activities_List
    @EntityType nvarchar(20),
    @EntityId int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT a.ActivityId, a.EntityType, a.EntityId, a.ActivityType, a.Notes, a.ActivityAt, a.NextFollowUpAt,
           a.CreatedBy, NULLIF(LTRIM(RTRIM(ISNULL(u.FirstName, N'') + N' ' + ISNULL(u.LastName, N''))), N'') AS CreatedByName,
           a.CreatedDate
    FROM dbo.Activities a
    LEFT JOIN dbo.Users u ON u.UserId = a.CreatedBy
    WHERE a.EntityType = @EntityType AND a.EntityId = @EntityId
    ORDER BY a.ActivityAt DESC, a.ActivityId DESC;
END
GO

/* Adds one activity. A next follow-up moves the record's own follow-up date. Returns the new row plus what
   the calendar invite needs: the assigned employee (name, email) and the record (label, email). */
CREATE OR ALTER PROCEDURE dbo.usp_Activities_Insert
    @EntityType nvarchar(20),
    @EntityId int,
    @ActivityType nvarchar(20),
    @Notes nvarchar(2000),
    @ActivityAt datetime2(7) = NULL,
    @NextFollowUpAt datetime2(7) = NULL,
    @UserId int = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @EntityType NOT IN (N'Enquiry', N'Lead', N'Customer') THROW 50040, 'Unknown record type.', 1;
    IF LTRIM(RTRIM(ISNULL(@Notes, N''))) = N'' THROW 50041, 'Write what happened (notes) before saving the activity.', 1;
    IF (@EntityType = N'Enquiry'  AND NOT EXISTS (SELECT 1 FROM dbo.Enquiries WHERE EnquiryId = @EntityId))
    OR (@EntityType = N'Lead'     AND NOT EXISTS (SELECT 1 FROM dbo.Leads     WHERE LeadId = @EntityId))
    OR (@EntityType = N'Customer' AND NOT EXISTS (SELECT 1 FROM dbo.Customers WHERE CustomerId = @EntityId))
        THROW 50042, 'The record was not found.', 1;
    SET @ActivityAt = ISNULL(@ActivityAt, SYSUTCDATETIME());   -- the screens store date-times in UTC
    IF @NextFollowUpAt IS NOT NULL AND @NextFollowUpAt <= @ActivityAt
        THROW 50043, 'The next follow-up must be later than the activity.', 1;

    DECLARE @Id int;
    BEGIN TRANSACTION;
        INSERT dbo.Activities (EntityType, EntityId, ActivityType, Notes, ActivityAt, NextFollowUpAt, CreatedBy)
        VALUES (@EntityType, @EntityId, @ActivityType, LTRIM(RTRIM(@Notes)), @ActivityAt, @NextFollowUpAt, @UserId);
        SET @Id = CONVERT(int, SCOPE_IDENTITY());

        IF @EntityType = N'Enquiry' AND @NextFollowUpAt IS NOT NULL
            UPDATE dbo.Enquiries SET FollowUpAt = @NextFollowUpAt, ModifiedDate = SYSUTCDATETIME() WHERE EnquiryId = @EntityId;
        IF @EntityType = N'Enquiry' AND @ActivityType <> N'Note'
            UPDATE dbo.Enquiries SET EnquiryStatus = N'Contacted', ModifiedDate = SYSUTCDATETIME() WHERE EnquiryId = @EntityId AND EnquiryStatus = N'New';
        IF @EntityType = N'Lead'
        BEGIN
            IF @NextFollowUpAt IS NOT NULL
                UPDATE dbo.Leads SET NextFollowUpAt = @NextFollowUpAt, ModifiedDate = SYSUTCDATETIME() WHERE LeadId = @EntityId;
            INSERT dbo.LeadFollowUps (LeadId, ContactType, Notes, ContactedAt, NextFollowUpAt)
            VALUES (@EntityId,
                    CASE WHEN @ActivityType LIKE N'Call%' THEN N'Call' WHEN @ActivityType LIKE N'WhatsApp%' THEN N'WhatsApp'
                         WHEN @ActivityType LIKE N'Email%' THEN N'Email' WHEN @ActivityType = N'WalkIn' THEN N'Meeting' ELSE N'Note' END,
                    LEFT(LTRIM(RTRIM(@Notes)), 1000), @ActivityAt, @NextFollowUpAt);
            UPDATE dbo.Activities SET SourceLeadFollowUpId = CONVERT(int, SCOPE_IDENTITY()) WHERE ActivityId = @Id;
        END;
    COMMIT TRANSACTION;

    SELECT a.ActivityId, a.EntityType, a.EntityId, a.ActivityType, a.Notes, a.ActivityAt, a.NextFollowUpAt, a.CreatedBy,
           NULLIF(LTRIM(RTRIM(ISNULL(u.FirstName, N'') + N' ' + ISNULL(u.LastName, N''))), N'') AS CreatedByName, a.CreatedDate,
           x.Label AS EntityLabel, x.Email AS EntityEmail,
           ISNULL(e.FullName, NULLIF(LTRIM(RTRIM(ISNULL(u.FirstName, N'') + N' ' + ISNULL(u.LastName, N''))), N'')) AS AgentName,
           ISNULL(NULLIF(e.Email, N''), u.Email) AS AgentEmail
    FROM dbo.Activities a
    LEFT JOIN dbo.Users u ON u.UserId = a.CreatedBy
    OUTER APPLY (
        SELECT TOP (1) Label, Email, EmployeeId FROM (
            SELECT ISNULL(q.EnquiryCode + N' - ', N'') + q.Name AS Label, q.Email, q.AssignedEmployeeId AS EmployeeId FROM dbo.Enquiries q WHERE a.EntityType = N'Enquiry' AND q.EnquiryId = a.EntityId
            UNION ALL
            SELECT ISNULL(l.LeadCode + N' - ', N'') + l.CompanyName, l.Email, l.AssignedEmployeeId FROM dbo.Leads l WHERE a.EntityType = N'Lead' AND l.LeadId = a.EntityId
            UNION ALL
            SELECT c.CustomerName, c.CustomerEmail, NULL FROM dbo.Customers c WHERE a.EntityType = N'Customer' AND c.CustomerId = a.EntityId
        ) s) x
    LEFT JOIN dbo.Employees e ON e.EmployeeId = x.EmployeeId
    WHERE a.ActivityId = @Id;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_Activities_Delete
    @ActivityId int,
    @EntityType nvarchar(20),
    @EntityId int
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @LeadFollowUpId int = (SELECT SourceLeadFollowUpId FROM dbo.Activities
                                   WHERE ActivityId = @ActivityId AND EntityType = @EntityType AND EntityId = @EntityId);
    DELETE dbo.Activities WHERE ActivityId = @ActivityId AND EntityType = @EntityType AND EntityId = @EntityId;
    SELECT @@ROWCOUNT AS Deleted;
    IF @LeadFollowUpId IS NOT NULL DELETE dbo.LeadFollowUps WHERE LeadFollowUpId = @LeadFollowUpId;
END
GO

/* Follow-ups of the signed-in user due up to @Until (overdue ones included): enquiries and leads assigned to
   the user's employee, and customers whose latest activity by this user asks for a follow-up. */
CREATE OR ALTER PROCEDURE dbo.usp_Activities_MyFollowUps
    @UserId int,
    @Until datetime2(7),
    @Now datetime2(7)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Emp int = (SELECT TOP (1) EmployeeId FROM dbo.Employees WHERE UserId = @UserId ORDER BY EmployeeId);
    SELECT EntityType, EntityId, Code, Name, Mobile, DueAt, CASE WHEN DueAt < @Now THEN 1 ELSE 0 END AS Overdue
    FROM (
        SELECT N'Enquiry' AS EntityType, q.EnquiryId AS EntityId, q.EnquiryCode AS Code, q.Name, q.Mobile, q.FollowUpAt AS DueAt
        FROM dbo.Enquiries q
        WHERE @Emp IS NOT NULL AND q.AssignedEmployeeId = @Emp AND q.FollowUpAt IS NOT NULL AND q.FollowUpAt <= @Until
          AND q.EnquiryStatus NOT IN (N'Converted to Lead', N'Rejected')
        UNION ALL
        SELECT N'Lead', l.LeadId, l.LeadCode, l.CompanyName, l.Mobile, l.NextFollowUpAt
        FROM dbo.Leads l
        WHERE @Emp IS NOT NULL AND l.AssignedEmployeeId = @Emp AND l.NextFollowUpAt IS NOT NULL AND l.NextFollowUpAt <= @Until
          AND l.LeadStatus NOT IN (N'Converted to Sales', N'Not Interested', N'Lost')
        UNION ALL
        SELECT N'Customer', c.CustomerId, c.CustomerCode, c.CustomerName, c.CustomerPhone, last.NextFollowUpAt
        FROM dbo.Customers c
        CROSS APPLY (SELECT TOP (1) a.NextFollowUpAt, a.CreatedBy FROM dbo.Activities a
                     WHERE a.EntityType = N'Customer' AND a.EntityId = c.CustomerId
                     ORDER BY a.ActivityAt DESC, a.ActivityId DESC) last
        WHERE last.CreatedBy = @UserId AND last.NextFollowUpAt IS NOT NULL AND last.NextFollowUpAt <= @Until
    ) f
    ORDER BY DueAt;
END
GO
