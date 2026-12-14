/*
  054 Incoming WhatsApp messages (Meta WhatsApp Cloud API webhook, BusinessPanelApi WhatsAppWebhookController)
     1. dbo.WhatsAppInboundMessages: every message received, once (Meta resends on errors - the message id is unique)
     2. dbo.fn_PhoneKey: last 9 digits of a phone number, to match "+971 50 123 4567", "0501234567" and "971501234567"
     3. usp_WhatsAppInbound_Claim:  records the message; IsNew = 0 when it was already received
        usp_WhatsAppInbound_Match:  the open enquiry, open lead or customer with that number (in that order)
        usp_WhatsAppInbound_Link:   links the message to the record and rings the bell of the people who should see it
     4. Activities: an incoming WhatsApp or e-mail no longer moves an enquiry from New to Contacted
        (only something your staff did - a call, a WhatsApp or e-mail sent, a visit - does)
  Safe to run more than once.
*/
SET NOCOUNT ON;
GO

/* ---------- 1. received messages ---------- */
IF OBJECT_ID(N'dbo.WhatsAppInboundMessages', N'U') IS NULL
CREATE TABLE dbo.WhatsAppInboundMessages
(
    InboundMessageId INT            IDENTITY(1,1) NOT NULL CONSTRAINT PK_WhatsAppInboundMessages PRIMARY KEY,
    MessageId        NVARCHAR(200)  NOT NULL,
    FromNumber       NVARCHAR(30)   NOT NULL,
    ProfileName      NVARCHAR(200)  NULL,
    MessageType      NVARCHAR(30)   NOT NULL,
    Body             NVARCHAR(2000) NULL,
    ReceivedAt       DATETIME2(0)   NOT NULL,
    EntityType       NVARCHAR(20)   NULL,
    EntityId         INT            NULL,
    IsNewEnquiry     BIT            NOT NULL CONSTRAINT DF_WhatsAppInbound_IsNew DEFAULT (0),
    CreatedDate      DATETIME2(0)   NOT NULL CONSTRAINT DF_WhatsAppInbound_Created DEFAULT (SYSUTCDATETIME())
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_WhatsAppInboundMessages_MessageId')
    CREATE UNIQUE INDEX UX_WhatsAppInboundMessages_MessageId ON dbo.WhatsAppInboundMessages (MessageId);
GO

/* ---------- 2. phone key ---------- */
CREATE OR ALTER FUNCTION dbo.fn_PhoneKey(@Phone NVARCHAR(50))
RETURNS NVARCHAR(9)
WITH SCHEMABINDING
AS
BEGIN
    DECLARE @d NVARCHAR(50) = REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(LTRIM(RTRIM(ISNULL(@Phone, N''))),
                              N' ', N''), N'-', N''), N'+', N''), N'(', N''), N')', N''), N'.', N'');
    IF LEN(@d) < 7 OR @d LIKE N'%[^0-9]%' RETURN NULL;
    RETURN RIGHT(@d, 9);
END
GO

/* ---------- 3. procedures ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_WhatsAppInbound_Claim
    @MessageId   NVARCHAR(200),
    @FromNumber  NVARCHAR(30),
    @ProfileName NVARCHAR(200) = NULL,
    @MessageType NVARCHAR(30),
    @Body        NVARCHAR(2000) = NULL,
    @ReceivedAt  DATETIME2(0)
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        INSERT dbo.WhatsAppInboundMessages (MessageId, FromNumber, ProfileName, MessageType, Body, ReceivedAt)
        SELECT @MessageId, @FromNumber, NULLIF(LTRIM(RTRIM(@ProfileName)), N''), @MessageType, @Body, @ReceivedAt
        WHERE NOT EXISTS (SELECT 1 FROM dbo.WhatsAppInboundMessages WHERE MessageId = @MessageId);
        SELECT CAST(@@ROWCOUNT AS BIT) AS IsNew;
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() IN (2601, 2627) SELECT CAST(0 AS BIT) AS IsNew;   -- the same message arrived twice at once
        ELSE THROW;
    END CATCH
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_WhatsAppInbound_Match
    @FromNumber NVARCHAR(30)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @k NVARCHAR(9) = dbo.fn_PhoneKey(@FromNumber);
    IF @k IS NULL RETURN;

    SELECT TOP (1) EntityType, EntityId, Label
    FROM (
        SELECT 1 AS Rank, N'Enquiry' AS EntityType, q.EnquiryId AS EntityId,
               ISNULL(q.EnquiryCode + N' - ', N'') + q.Name AS Label, ISNULL(q.ModifiedDate, q.CreatedDate) AS Recent
        FROM dbo.Enquiries q
        WHERE q.EnquiryStatus IN (N'New', N'Contacted')
          AND (dbo.fn_PhoneKey(q.Mobile) = @k OR dbo.fn_PhoneKey(q.WhatsApp) = @k)
        UNION ALL
        SELECT 2, N'Lead', l.LeadId, ISNULL(l.LeadCode + N' - ', N'') + ISNULL(NULLIF(l.CompanyName, N''), l.ContactPerson),
               ISNULL(l.ModifiedDate, l.CreatedDate)
        FROM dbo.Leads l
        WHERE ISNULL(l.LeadStatus, N'') NOT IN (N'Converted to Sales', N'Lost', N'Closed')
          AND (dbo.fn_PhoneKey(l.Mobile) = @k OR dbo.fn_PhoneKey(l.WhatsApp) = @k)
        UNION ALL
        SELECT 3, N'Customer', c.CustomerId, c.CustomerName, c.CreatedDate
        FROM dbo.Customers c
        WHERE dbo.fn_PhoneKey(c.CustomerPhone) = @k
           OR EXISTS (SELECT 1 FROM dbo.CustomerProfiles p WHERE p.CustomerId = c.CustomerId AND dbo.fn_PhoneKey(p.WhatsAppNumber) = @k)
           OR EXISTS (SELECT 1 FROM dbo.CustomerContacts k WHERE k.CustomerId = c.CustomerId AND ISNULL(k.IsActive, 1) = 1
                        AND (dbo.fn_PhoneKey(k.Mobile) = @k OR dbo.fn_PhoneKey(k.WhatsAppNumber) = @k))
    ) m
    ORDER BY m.Rank, m.Recent DESC, m.EntityId DESC;
END
GO

/* Links the message to the record and notifies: the employee the enquiry / lead is assigned to (when they can sign in),
   otherwise Admin and everyone whose role may edit Enquiries. */
CREATE OR ALTER PROCEDURE dbo.usp_WhatsAppInbound_Link
    @MessageId    NVARCHAR(200),
    @EntityType   NVARCHAR(20),
    @EntityId     INT,
    @IsNewEnquiry BIT,
    @Title        NVARCHAR(200),
    @Body         NVARCHAR(1000),
    @Link         NVARCHAR(400)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    UPDATE dbo.WhatsAppInboundMessages SET EntityType = @EntityType, EntityId = @EntityId, IsNewEnquiry = @IsNewEnquiry
    WHERE MessageId = @MessageId;

    DECLARE @Assigned TABLE (UserId INT PRIMARY KEY);
    INSERT @Assigned (UserId)
    SELECT DISTINCT u.UserId
    FROM dbo.Employees e
    INNER JOIN dbo.Users u ON u.UserId = e.UserId AND u.Status = N'Active'
    WHERE e.EmployeeId = CASE @EntityType
                            WHEN N'Enquiry' THEN (SELECT AssignedEmployeeId FROM dbo.Enquiries WHERE EnquiryId = @EntityId)
                            WHEN N'Lead'    THEN (SELECT AssignedEmployeeId FROM dbo.Leads WHERE LeadId = @EntityId)
                         END;

    IF NOT EXISTS (SELECT 1 FROM @Assigned)
        INSERT @Assigned (UserId)
        SELECT u.UserId
        FROM dbo.Users u
        INNER JOIN dbo.Roles ro ON ro.RoleId = u.RoleId
        WHERE u.Status = N'Active' AND ro.IsActive = 1
          AND (ro.RoleName IN (N'Admin', N'Super Admin')
               OR EXISTS (SELECT 1 FROM dbo.RolePermissions rp WHERE rp.RoleId = ro.RoleId AND LOWER(rp.MenuKey) = N'enquiries' AND rp.CanEdit = 1));

    INSERT dbo.UserNotifications (UserId, Title, Body, Link)
    SELECT UserId, LEFT(@Title, 200), LEFT(@Body, 1000), @Link FROM @Assigned;
END
GO

/* ---------- 4. incoming messages do not mark an enquiry as contacted ---------- */
DECLARE @def NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_Activities_Insert'));
IF @def IS NOT NULL AND CHARINDEX(N'@ActivityType <> N''Note''', @def) > 0
BEGIN
    SET @def = REPLACE(@def, N'@ActivityType <> N''Note''', N'@ActivityType NOT IN (N''Note'', N''WhatsAppIn'', N''EmailIn'')');
    SET @def = STUFF(@def, CHARINDEX(N'CREATE PROCEDURE', @def), LEN(N'CREATE PROCEDURE'), N'CREATE OR ALTER PROCEDURE');
    EXEC sys.sp_executesql @def;
END
GO
