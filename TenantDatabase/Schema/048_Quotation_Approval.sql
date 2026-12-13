/* =====================================================================================================
   048 - Phase 6: internal quotation approval, user notifications, quotation activity log
   * Quotations (tracker) and SalesQuotations (sales pipeline): ApprovalStatus NotRequested / Pending /
     Approved / Rejected. While ApplicationSettings 'Quotations.ApprovalRequired' is true, a quotation can
     only be sent to the customer (or accepted / approved by the customer) once a manager approved it
     (trg_*_ApprovalGate). Changing its lines or prices afterwards sets it back to NotRequested.
   * Managers = users whose role has Edit on the new 'quotation-approvals' menu (role Admin always).
   * dbo.UserNotifications: the in-app bell of each user.
   * dbo.Activities also logs quotations (EntityType Quotation / SaleQuotation) and automatic entries
     (ActivityType System: created, sent for approval, approved / rejected, prices changed, status changes).
   Safe to run more than once.
   ===================================================================================================== */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

/* ---------- approval columns ---------- */
IF COL_LENGTH('dbo.Quotations', 'ApprovalStatus') IS NULL
    ALTER TABLE dbo.Quotations ADD ApprovalStatus nvarchar(20) NOT NULL CONSTRAINT DF_Quotations_ApprovalStatus DEFAULT (N'NotRequested'),
        ApprovalRequestedBy int NULL, ApprovalRequestedAt datetime2(7) NULL, ApprovalDecidedBy int NULL, ApprovalDecidedAt datetime2(7) NULL,
        ApprovalRemark nvarchar(500) NULL, ApprovalChecksum int NULL, ApprovalTotal decimal(18,2) NULL, LoggedStatus nvarchar(50) NULL;
IF COL_LENGTH('dbo.SalesQuotations', 'ApprovalStatus') IS NULL
    ALTER TABLE dbo.SalesQuotations ADD ApprovalStatus nvarchar(20) NOT NULL CONSTRAINT DF_SalesQuotations_ApprovalStatus DEFAULT (N'NotRequested'),
        ApprovalRequestedBy int NULL, ApprovalRequestedAt datetime2(7) NULL, ApprovalDecidedBy int NULL, ApprovalDecidedAt datetime2(7) NULL,
        ApprovalRemark nvarchar(500) NULL, ApprovalChecksum int NULL, ApprovalTotal decimal(18,2) NULL, LoggedStatus nvarchar(50) NULL;
GO
IF OBJECT_ID('dbo.CK_Quotations_ApprovalStatus', 'C') IS NULL
BEGIN
    ALTER TABLE dbo.Quotations ADD CONSTRAINT CK_Quotations_ApprovalStatus CHECK (ApprovalStatus IN (N'NotRequested', N'Pending', N'Approved', N'Rejected'));
    -- Quotations already past Draft were sent before approvals existed: they count as approved.
    UPDATE dbo.Quotations SET ApprovalStatus = N'Approved', ApprovalRemark = N'Sent before quotation approval was introduced.'
    WHERE QuotationStatus NOT IN (N'Draft', N'DRAFT') AND QuotationStatus IS NOT NULL;
    UPDATE dbo.Quotations SET LoggedStatus = QuotationStatus;
END;
IF OBJECT_ID('dbo.CK_SalesQuotations_ApprovalStatus', 'C') IS NULL
BEGIN
    ALTER TABLE dbo.SalesQuotations ADD CONSTRAINT CK_SalesQuotations_ApprovalStatus CHECK (ApprovalStatus IN (N'NotRequested', N'Pending', N'Approved', N'Rejected'));
    UPDATE dbo.SalesQuotations SET ApprovalStatus = N'Approved', ApprovalRemark = N'Sent before quotation approval was introduced.'
    WHERE QuotationStatus NOT IN (N'Draft', N'Revised');
    UPDATE dbo.SalesQuotations SET LoggedStatus = QuotationStatus;
END;
GO

/* ---------- setting (on by default) ---------- */
IF NOT EXISTS (SELECT 1 FROM dbo.ApplicationSettings WHERE SettingKey = N'Quotations.ApprovalRequired')
    INSERT dbo.ApplicationSettings (SettingKey, SettingValue, IsActive, ModifiedDate) VALUES (N'Quotations.ApprovalRequired', N'true', 1, SYSUTCDATETIME());
GO

/* ---------- user notifications (the bell) ---------- */
IF OBJECT_ID('dbo.UserNotifications', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.UserNotifications
    (
        UserNotificationId int IDENTITY(1,1) NOT NULL CONSTRAINT PK_UserNotifications PRIMARY KEY,
        UserId             int            NOT NULL CONSTRAINT FK_UserNotifications_User REFERENCES dbo.Users (UserId) ON DELETE CASCADE,
        Title              nvarchar(200)  NOT NULL,
        Body               nvarchar(1000) NULL,
        Link               nvarchar(300)  NULL,
        CreatedDate        datetime2(7)   NOT NULL CONSTRAINT DF_UserNotifications_Created DEFAULT (SYSUTCDATETIME()),
        ReadDate           datetime2(7)   NULL
    );
    CREATE INDEX IX_UserNotifications_User ON dbo.UserNotifications (UserId, ReadDate, CreatedDate DESC);
END;
GO

/* ---------- activities: quotations + automatic entries ---------- */
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_Activities_EntityType' AND definition NOT LIKE N'%SaleQuotation%')
BEGIN
    ALTER TABLE dbo.Activities DROP CONSTRAINT CK_Activities_EntityType;
    ALTER TABLE dbo.Activities ADD CONSTRAINT CK_Activities_EntityType CHECK (EntityType IN (N'Enquiry', N'Lead', N'Customer', N'Quotation', N'SaleQuotation'));
END;
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_Activities_Type' AND definition NOT LIKE N'%System%')
BEGIN
    ALTER TABLE dbo.Activities DROP CONSTRAINT CK_Activities_Type;
    ALTER TABLE dbo.Activities ADD CONSTRAINT CK_Activities_Type CHECK (ActivityType IN (N'CallIn', N'CallOut', N'WhatsAppIn', N'WhatsAppOut', N'EmailIn', N'EmailOut', N'WalkIn', N'Note', N'System'));
END;
GO

/* ---------- menu: Quotation Approvals (next to Sale Quotations); View copied, Edit (= approve) left to the admin ---------- */
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'quotation-approvals')
BEGIN
    DECLARE @Parent INT, @App NVARCHAR(30), @Group NVARCHAR(100), @Order INT;
    SELECT TOP (1) @Parent = ParentMenuItemId, @App = ApplicationCode, @Group = MenuGroup, @Order = DisplayOrder
    FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'sale-quotations' ORDER BY MenuItemId;
    INSERT dbo.MenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
    VALUES (N'quotation-approvals', N'Quotation Approvals', N'task_alt', NULL, 1, ISNULL(@Group, N'sales'), N'/quotation-approvals', ISNULL(@Order, 0) + 1, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
END;
GO
IF OBJECT_ID(N'dbo.RolePermissions', N'U') IS NOT NULL
    INSERT dbo.RolePermissions (RoleId, MenuKey, CanView, CanAdd, CanEdit, CanDelete, CanImport, CanExport)
    SELECT rp.RoleId, N'quotation-approvals', rp.CanView, 0, 0, 0, 0, 0
    FROM dbo.RolePermissions rp
    WHERE LOWER(rp.MenuKey) = N'sale-quotations'
      AND NOT EXISTS (SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleId = rp.RoleId AND LOWER(x.MenuKey) = N'quotation-approvals');
GO

/* ---------- one row per quotation of either kind ---------- */
CREATE OR ALTER FUNCTION dbo.fn_QuotationApprovalInfo (@Kind nvarchar(20), @Id int)
RETURNS TABLE
AS RETURN
    SELECT q.QuotationId AS Id, N'Quotation' AS Kind, N'BP-QT-' + CAST(q.QuotationId AS nvarchar(20)) AS Label,
           ISNULL(c.CustomerName, t.CustomerName) AS CustomerName, q.QuotationStatus, q.ApprovalStatus, q.ApprovalRequestedBy, q.ApprovalRequestedAt, q.ApprovalDecidedBy,
           q.ApprovalDecidedAt, q.ApprovalRemark, q.ApprovalChecksum, q.ApprovalTotal, q.LoggedStatus, q.CreatedBy AS OwnerUserId,
           (SELECT CHECKSUM_AGG(CHECKSUM(i.ServiceName, i.Quantity, i.Amount, i.VAT, i.TrackerServiceSpecId)) FROM dbo.QuotationItems i WHERE i.QuotationId = q.QuotationId) AS LinesChecksum,
           (SELECT CONVERT(decimal(18,2), SUM(ISNULL(i.Amount, 0) * ISNULL(NULLIF(i.Quantity, 0), 1))) FROM dbo.QuotationItems i WHERE i.QuotationId = q.QuotationId) AS LinesTotal,
           (SELECT COUNT(*) FROM dbo.QuotationItems i WHERE i.QuotationId = q.QuotationId) AS LineCount,
           CASE WHEN q.QuotationStatus IN (N'Accepted', N'ACCEPTED', N'Cancelled', N'CANCELLED') THEN 1 ELSE 0 END AS IsFinal,
           CASE WHEN q.QuotationStatus IN (N'Accepted', N'ACCEPTED') THEN 1 ELSE 0 END AS IsCustomerApproved,
           N'/trackers?tracker=' + CAST(q.TrackerId AS nvarchar(20)) AS Link
    FROM dbo.Quotations q
    LEFT JOIN dbo.Trackers t ON t.TrackerId = q.TrackerId
    LEFT JOIN dbo.Customers c ON c.CustomerCode = q.CustomerCode
    WHERE @Kind = N'Quotation' AND q.QuotationId = @Id
    UNION ALL
    SELECT s.SalesQuotationId, N'SaleQuotation', s.QuoteNo, c.CustomerName, s.QuotationStatus, s.ApprovalStatus, s.ApprovalRequestedBy,
           s.ApprovalRequestedAt, s.ApprovalDecidedBy, s.ApprovalDecidedAt, s.ApprovalRemark, s.ApprovalChecksum, s.ApprovalTotal, s.LoggedStatus, s.CreatedBy,
           (SELECT CHECKSUM_AGG(CHECKSUM(i.ServiceId, i.Quantity, i.Amount, i.VatPercent)) FROM dbo.SalesQuotationItems i WHERE i.SalesQuotationId = s.SalesQuotationId),
           (SELECT CONVERT(decimal(18,2), SUM(ISNULL(i.Amount, 0) * ISNULL(NULLIF(i.Quantity, 0), 1))) FROM dbo.SalesQuotationItems i WHERE i.SalesQuotationId = s.SalesQuotationId),
           (SELECT COUNT(*) FROM dbo.SalesQuotationItems i WHERE i.SalesQuotationId = s.SalesQuotationId),
           CASE WHEN s.QuotationStatus = N'Approved' THEN 1 ELSE 0 END,
           CASE WHEN s.QuotationStatus = N'Approved' THEN 1 ELSE 0 END,
           N'/sale-quotations?quote=' + CAST(s.SalesQuotationId AS nvarchar(20))
    FROM dbo.SalesQuotations s
    LEFT JOIN dbo.SalesOpportunities o ON o.SalesOpportunityId = s.SalesOpportunityId
    LEFT JOIN dbo.Customers c ON c.CustomerId = o.CustomerId
    WHERE @Kind = N'SaleQuotation' AND s.SalesQuotationId = @Id;
GO

CREATE OR ALTER FUNCTION dbo.fn_QuotationApprovalRequired ()
RETURNS bit
AS
BEGIN
    RETURN CASE WHEN EXISTS (SELECT 1 FROM dbo.ApplicationSettings WHERE SettingKey = N'Quotations.ApprovalRequired' AND IsActive = 1
                                 AND LOWER(LTRIM(RTRIM(SettingValue))) IN (N'true', N'1', N'yes')) THEN 1 ELSE 0 END;
END
GO

CREATE OR ALTER FUNCTION dbo.fn_UserDisplayName (@UserId int)
RETURNS nvarchar(200)
AS
BEGIN
    RETURN (SELECT NULLIF(LTRIM(RTRIM(ISNULL(FirstName, N'') + N' ' + ISNULL(LastName, N''))), N'') FROM dbo.Users WHERE UserId = @UserId);
END
GO

/* ---------- gates: no sending / customer approval before the manager approved ---------- */
CREATE OR ALTER TRIGGER dbo.trg_Quotations_ApprovalGate ON dbo.Quotations
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF dbo.fn_QuotationApprovalRequired() = 0 RETURN;
    -- Created already past Draft (converted from an approved sales quotation): approved with it.
    UPDATE q SET ApprovalStatus = N'Approved', LoggedStatus = ISNULL(q.LoggedStatus, q.QuotationStatus)
    FROM dbo.Quotations q JOIN inserted i ON i.QuotationId = q.QuotationId
    WHERE NOT EXISTS (SELECT 1 FROM deleted) AND q.ApprovalStatus = N'NotRequested'
      AND q.QuotationStatus NOT IN (N'Draft', N'DRAFT', N'Rejected', N'REJECTED', N'Cancelled', N'CANCELLED');
    IF EXISTS (SELECT 1 FROM inserted i JOIN deleted d ON d.QuotationId = i.QuotationId
               WHERE ISNULL(i.QuotationStatus, N'') <> ISNULL(d.QuotationStatus, N'')
                 AND i.QuotationStatus NOT IN (N'Draft', N'DRAFT', N'Rejected', N'REJECTED', N'Cancelled', N'CANCELLED')
                 AND i.ApprovalStatus <> N'Approved')
        THROW 50060, 'This quotation needs a manager''s approval first. Use Send for approval; once it is approved it can be sent to the customer.', 1;
END
GO
CREATE OR ALTER TRIGGER dbo.trg_SalesQuotations_ApprovalGate ON dbo.SalesQuotations
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF dbo.fn_QuotationApprovalRequired() = 0 RETURN;
    IF EXISTS (SELECT 1 FROM inserted i JOIN deleted d ON d.SalesQuotationId = i.SalesQuotationId
               WHERE i.QuotationStatus <> d.QuotationStatus AND i.QuotationStatus IN (N'Sent to Customer', N'Approved')
                 AND i.ApprovalStatus <> N'Approved')
        THROW 50060, 'This quotation needs a manager''s approval first. Use Send for approval; once it is approved it can be sent to the customer.', 1;
END
GO

/* ---------- helpers: log + notify ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_QuotationApproval_Log
    @Kind nvarchar(20), @Id int, @UserId int = NULL, @Text nvarchar(2000)
AS
BEGIN
    SET NOCOUNT ON;
    INSERT dbo.Activities (EntityType, EntityId, ActivityType, Notes, ActivityAt, CreatedBy)
    VALUES (@Kind, @Id, N'System', @Text, SYSUTCDATETIME(), @UserId);
END
GO

/* Users who may approve quotations: active, role active, Admin role or Edit on quotation-approvals. */
CREATE OR ALTER FUNCTION dbo.fn_QuotationApprovers ()
RETURNS TABLE
AS RETURN
    SELECT u.UserId FROM dbo.Users u JOIN dbo.Roles r ON r.RoleId = u.RoleId
    WHERE u.Status = N'Active' AND r.IsActive = 1
      AND (r.RoleName = N'Admin' OR EXISTS (SELECT 1 FROM dbo.RolePermissions rp WHERE rp.RoleId = r.RoleId
                                            AND LOWER(rp.MenuKey) = N'quotation-approvals' AND rp.CanEdit = 1));
GO

CREATE OR ALTER PROCEDURE dbo.usp_QuotationApproval_Get
    @Kind nvarchar(20), @Id int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT i.Kind, i.Id, i.Label, i.CustomerName, i.QuotationStatus, i.ApprovalStatus,
           i.ApprovalRequestedBy, dbo.fn_UserDisplayName(i.ApprovalRequestedBy) AS ApprovalRequestedByName, i.ApprovalRequestedAt,
           i.ApprovalDecidedBy, dbo.fn_UserDisplayName(i.ApprovalDecidedBy) AS ApprovalDecidedByName, i.ApprovalDecidedAt,
           i.ApprovalRemark, i.ApprovalTotal, i.LinesTotal, i.Link,
           dbo.fn_QuotationApprovalRequired() AS ApprovalRequired
    FROM dbo.fn_QuotationApprovalInfo(@Kind, @Id) i;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_QuotationApproval_Request
    @Kind nvarchar(20), @Id int, @UserId int
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Label nvarchar(50), @Approval nvarchar(20), @Checksum int, @Total decimal(18,2), @Lines int, @Final bit, @Customer nvarchar(200), @Link nvarchar(300);
    SELECT @Label = Label, @Approval = ApprovalStatus, @Checksum = LinesChecksum, @Total = LinesTotal, @Lines = LineCount, @Final = IsFinal,
           @Customer = CustomerName, @Link = Link
    FROM dbo.fn_QuotationApprovalInfo(@Kind, @Id);
    IF @Label IS NULL THROW 50061, 'The quotation was not found.', 1;
    IF @Approval = N'Pending' THROW 50062, 'This quotation is already waiting for approval.', 1;
    IF @Approval = N'Approved' THROW 50063, 'This quotation is already approved.', 1;
    IF @Final = 1 THROW 50064, 'This quotation is closed; it cannot be sent for approval.', 1;
    IF ISNULL(@Lines, 0) = 0 THROW 50065, 'Add at least one service line before sending the quotation for approval.', 1;

    BEGIN TRANSACTION;
        IF @Kind = N'Quotation'
            UPDATE dbo.Quotations SET ApprovalStatus = N'Pending', ApprovalRequestedBy = @UserId, ApprovalRequestedAt = SYSUTCDATETIME(),
                   ApprovalDecidedBy = NULL, ApprovalDecidedAt = NULL, ApprovalRemark = NULL, ApprovalChecksum = @Checksum, ApprovalTotal = @Total
            WHERE QuotationId = @Id;
        ELSE
            UPDATE dbo.SalesQuotations SET ApprovalStatus = N'Pending', ApprovalRequestedBy = @UserId, ApprovalRequestedAt = SYSUTCDATETIME(),
                   ApprovalDecidedBy = NULL, ApprovalDecidedAt = NULL, ApprovalRemark = NULL, ApprovalChecksum = @Checksum, ApprovalTotal = @Total
            WHERE SalesQuotationId = @Id;
        DECLARE @Text nvarchar(2000) = N'Sent for approval (total AED ' + FORMAT(ISNULL(@Total, 0), N'N2') + N' before VAT).';
        EXEC dbo.usp_QuotationApproval_Log @Kind, @Id, @UserId, @Text;
        INSERT dbo.UserNotifications (UserId, Title, Body, Link)
        SELECT a.UserId, N'Quotation ' + @Label + N' is waiting for your approval',
               ISNULL(dbo.fn_UserDisplayName(@UserId), N'A user') + N' sent it for approval' + ISNULL(N' - ' + @Customer, N'') +
               N', AED ' + FORMAT(ISNULL(@Total, 0), N'N2') + N' before VAT.', N'/quotation-approvals'
        FROM dbo.fn_QuotationApprovers() a WHERE a.UserId <> ISNULL(@UserId, 0);
    COMMIT TRANSACTION;
    EXEC dbo.usp_QuotationApproval_Get @Kind, @Id;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_QuotationApproval_Decide
    @Kind nvarchar(20), @Id int, @UserId int, @Approve bit, @Remark nvarchar(500) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Label nvarchar(50), @Approval nvarchar(20), @Requester int, @Link nvarchar(300);
    SELECT @Label = Label, @Approval = ApprovalStatus, @Requester = ApprovalRequestedBy, @Link = Link FROM dbo.fn_QuotationApprovalInfo(@Kind, @Id);
    IF @Label IS NULL THROW 50061, 'The quotation was not found.', 1;
    IF @Approval <> N'Pending' THROW 50066, 'This quotation is not waiting for approval.', 1;
    SET @Remark = NULLIF(LTRIM(RTRIM(@Remark)), N'');
    IF @Approve = 0 AND @Remark IS NULL THROW 50067, 'Write a remark saying what to change before rejecting.', 1;
    DECLARE @New nvarchar(20) = CASE WHEN @Approve = 1 THEN N'Approved' ELSE N'Rejected' END;

    BEGIN TRANSACTION;
        IF @Kind = N'Quotation'
            UPDATE dbo.Quotations SET ApprovalStatus = @New, ApprovalDecidedBy = @UserId, ApprovalDecidedAt = SYSUTCDATETIME(), ApprovalRemark = @Remark WHERE QuotationId = @Id;
        ELSE
            UPDATE dbo.SalesQuotations SET ApprovalStatus = @New, ApprovalDecidedBy = @UserId, ApprovalDecidedAt = SYSUTCDATETIME(), ApprovalRemark = @Remark WHERE SalesQuotationId = @Id;
        DECLARE @Text nvarchar(2000) = @New + ISNULL(N': ' + @Remark, N'.');
        EXEC dbo.usp_QuotationApproval_Log @Kind, @Id, @UserId, @Text;
        IF @Requester IS NOT NULL AND @Requester <> @UserId
            INSERT dbo.UserNotifications (UserId, Title, Body, Link)
            VALUES (@Requester, N'Quotation ' + @Label + N' ' + LOWER(@New),
                    ISNULL(dbo.fn_UserDisplayName(@UserId), N'The manager') + N' ' + LOWER(@New) + N' it' + ISNULL(N': ' + @Remark, N'.') +
                    CASE WHEN @Approve = 1 THEN N' You can now send it to the customer.' ELSE N' Make the changes and send it for approval again.' END,
                    @Link);
    COMMIT TRANSACTION;
    EXEC dbo.usp_QuotationApproval_Get @Kind, @Id;
END
GO

/* Call after the lines / prices of a quotation were saved: an approval (or a waiting request) no longer covers them. */
CREATE OR ALTER PROCEDURE dbo.usp_QuotationApproval_ItemsChanged
    @Kind nvarchar(20), @Id int, @UserId int = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Approval nvarchar(20), @Old int, @New int, @OldTotal decimal(18,2), @NewTotal decimal(18,2);
    SELECT @Approval = ApprovalStatus, @Old = ApprovalChecksum, @New = LinesChecksum, @OldTotal = ApprovalTotal, @NewTotal = LinesTotal
    FROM dbo.fn_QuotationApprovalInfo(@Kind, @Id);
    IF @Approval NOT IN (N'Pending', N'Approved') RETURN;
    IF ISNULL(@Old, 0) = ISNULL(@New, 0) AND ISNULL(@OldTotal, 0) = ISNULL(@NewTotal, 0) RETURN;
    BEGIN TRANSACTION;
        IF @Kind = N'Quotation'
            UPDATE dbo.Quotations SET ApprovalStatus = N'NotRequested', ApprovalRemark = NULL WHERE QuotationId = @Id;
        ELSE
            UPDATE dbo.SalesQuotations SET ApprovalStatus = N'NotRequested', ApprovalRemark = NULL WHERE SalesQuotationId = @Id;
        DECLARE @Text nvarchar(2000) = N'Lines or prices changed (total AED ' + FORMAT(ISNULL(@OldTotal, 0), N'N2') + N' -> AED ' +
                FORMAT(ISNULL(@NewTotal, 0), N'N2') + N' before VAT). It needs approval again.';
        EXEC dbo.usp_QuotationApproval_Log @Kind, @Id, @UserId, @Text;
    COMMIT TRANSACTION;
END
GO

/* Call after a quotation was created or its status changed: logs it once; a customer approval tells the salesperson and Accounts. */
CREATE OR ALTER PROCEDURE dbo.usp_QuotationApproval_StatusChanged
    @Kind nvarchar(20), @Id int, @UserId int = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Label nvarchar(50), @Status nvarchar(50), @Logged nvarchar(50), @CustomerOk bit, @Owner int, @Requester int, @Customer nvarchar(200), @Link nvarchar(300);
    SELECT @Label = Label, @Status = QuotationStatus, @Logged = LoggedStatus, @CustomerOk = IsCustomerApproved, @Owner = OwnerUserId,
           @Requester = ApprovalRequestedBy, @Customer = CustomerName, @Link = Link
    FROM dbo.fn_QuotationApprovalInfo(@Kind, @Id);
    IF @Label IS NULL OR ISNULL(@Status, N'') = ISNULL(@Logged, N'') RETURN;
    BEGIN TRANSACTION;
        IF @Kind = N'Quotation' UPDATE dbo.Quotations SET LoggedStatus = @Status WHERE QuotationId = @Id;
        ELSE UPDATE dbo.SalesQuotations SET LoggedStatus = @Status WHERE SalesQuotationId = @Id;
        DECLARE @Text nvarchar(2000) = CASE WHEN @Logged IS NULL THEN N'Created (' + ISNULL(@Status, N'Draft') + N').'
                                            ELSE N'Status: ' + @Logged + N' -> ' + ISNULL(@Status, N'') + N'.' END;
        EXEC dbo.usp_QuotationApproval_Log @Kind, @Id, @UserId, @Text;
        IF @CustomerOk = 1
            INSERT dbo.UserNotifications (UserId, Title, Body, Link)
            SELECT DISTINCT r.UserId, N'Customer approved quotation ' + @Label,
                   ISNULL(@Customer + N' approved it', N'The customer approved it') + N' (marked by ' + ISNULL(dbo.fn_UserDisplayName(@UserId), N'a user') +
                   N'). Accounts: collect the advance payment.', @Link
            FROM (
                SELECT ISNULL(@Requester, @Owner) AS UserId
                UNION
                SELECT u.UserId FROM dbo.Users u JOIN dbo.Roles ro ON ro.RoleId = u.RoleId
                WHERE u.Status = N'Active' AND ro.IsActive = 1
                  AND EXISTS (SELECT 1 FROM dbo.RolePermissions rp WHERE rp.RoleId = ro.RoleId AND LOWER(rp.MenuKey) = N'sales-accounts' AND rp.CanEdit = 1)
            ) r
            WHERE r.UserId IS NOT NULL AND r.UserId <> ISNULL(@UserId, 0) AND EXISTS (SELECT 1 FROM dbo.Users x WHERE x.UserId = r.UserId);
    COMMIT TRANSACTION;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_QuotationApproval_Pending
AS
BEGIN
    SET NOCOUNT ON;
    SELECT i.Kind, i.Id, i.Label, i.CustomerName, i.QuotationStatus, i.ApprovalStatus, i.ApprovalRequestedBy,
           dbo.fn_UserDisplayName(i.ApprovalRequestedBy) AS ApprovalRequestedByName, i.ApprovalRequestedAt, i.ApprovalTotal, i.Link
    FROM (
        SELECT N'Quotation' AS Kind, QuotationId AS Id FROM dbo.Quotations WHERE ApprovalStatus = N'Pending'
        UNION ALL
        SELECT N'SaleQuotation', SalesQuotationId FROM dbo.SalesQuotations WHERE ApprovalStatus = N'Pending'
    ) p
    CROSS APPLY dbo.fn_QuotationApprovalInfo(p.Kind, p.Id) i
    ORDER BY i.ApprovalRequestedAt;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_UserNotifications_List
    @UserId int, @Take int = 30
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (@Take) UserNotificationId, Title, Body, Link, CreatedDate, ReadDate
    FROM dbo.UserNotifications WHERE UserId = @UserId ORDER BY CreatedDate DESC, UserNotificationId DESC;
    SELECT COUNT(*) AS Unread FROM dbo.UserNotifications WHERE UserId = @UserId AND ReadDate IS NULL;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_UserNotifications_MarkRead
    @UserId int, @UserNotificationId int = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.UserNotifications SET ReadDate = SYSUTCDATETIME()
    WHERE UserId = @UserId AND ReadDate IS NULL AND (@UserNotificationId IS NULL OR UserNotificationId = @UserNotificationId);
    SELECT @@ROWCOUNT AS Updated;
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
    IF @EntityType NOT IN (N'Enquiry', N'Lead', N'Customer', N'Quotation', N'SaleQuotation') THROW 50040, 'Unknown record type.', 1;
    IF LTRIM(RTRIM(ISNULL(@Notes, N''))) = N'' THROW 50041, 'Write what happened (notes) before saving the activity.', 1;
    IF (@EntityType = N'Enquiry'  AND NOT EXISTS (SELECT 1 FROM dbo.Enquiries WHERE EnquiryId = @EntityId))
    OR (@EntityType = N'Lead'     AND NOT EXISTS (SELECT 1 FROM dbo.Leads     WHERE LeadId = @EntityId))
    OR (@EntityType = N'Customer' AND NOT EXISTS (SELECT 1 FROM dbo.Customers WHERE CustomerId = @EntityId))
    OR (@EntityType IN (N'Quotation', N'SaleQuotation') AND NOT EXISTS (SELECT 1 FROM dbo.fn_QuotationApprovalInfo(@EntityType, @EntityId)))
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
            UNION ALL
            SELECT qi.Label + ISNULL(N' - ' + qi.CustomerName, N''), NULL, NULL FROM dbo.fn_QuotationApprovalInfo(a.EntityType, a.EntityId) qi WHERE a.EntityType IN (N'Quotation', N'SaleQuotation')
        ) s) x
    LEFT JOIN dbo.Employees e ON e.EmployeeId = x.EmployeeId
    WHERE a.ActivityId = @Id;
END
GO

/* ---------- usp_SalesQuotations_GetAll : the quotations list screen ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_SalesQuotations_GetAll
AS
BEGIN
    SET NOCOUNT ON;
    SELECT q.SalesQuotationId, q.QuoteNo, q.SalesOpportunityId, s.SalesCode, c.CustomerName,
           q.QuotationStatus, q.QuoteDate, q.TrackerId, q.CreatedDate,
           CASE WHEN dbo.fn_QuotationApprovalRequired() = 1 THEN q.ApprovalStatus END AS ApprovalStatus,   -- script 048 (NULL = approval switched off)
           ISNULL(t.Subtotal, 0) AS Subtotal, ISNULL(t.VatAmount, 0) AS VatAmount,
           ISNULL(t.Subtotal, 0) + ISNULL(t.VatAmount, 0) AS GrandTotal,
           ISNULL(STUFF((SELECT DISTINCT N'|' + i.CategoryName FROM dbo.SalesQuotationItems i
                         WHERE i.SalesQuotationId = q.SalesQuotationId
                         FOR XML PATH(N''), TYPE).value('.', 'NVARCHAR(MAX)'), 1, 1, N''), N'') AS Categories
    FROM dbo.SalesQuotations q
    INNER JOIN dbo.SalesOpportunities s ON s.SalesOpportunityId = q.SalesOpportunityId
    INNER JOIN dbo.Customers c ON c.CustomerId = s.CustomerId
    OUTER APPLY (SELECT SUM(i.Quantity * i.Amount) AS Subtotal,
                        SUM(ROUND(i.Quantity * i.Amount * i.VatPercent / 100.0, 2)) AS VatAmount
                 FROM dbo.SalesQuotationItems i WHERE i.SalesQuotationId = q.SalesQuotationId) t
    ORDER BY q.SalesQuotationId DESC;
END
GO

CREATE OR ALTER PROCEDURE [dbo].[usp_Trackers_GetQuotationPaymentHierarchy]
    @TrackerId INT
AS
BEGIN
    SET NOCOUNT ON;

    IF @TrackerId IS NULL OR @TrackerId <= 0
        THROW 50080, 'Tracker is required.', 1;

    /* Result set 1: quotations belonging to this tracker. */
    SELECT
        q.QuotationId,
        q.TrackerId,
        q.QuotationMode,
        q.TrackerCategorySubCategorySpecId,
        q.CustomerCode,
        q.QuotationStatus,
        CASE WHEN dbo.fn_QuotationApprovalRequired() = 1 THEN q.ApprovalStatus END AS ApprovalStatus,   -- script 048
        q.CreatedDate,
        q.CreatedBy,
        LTRIM(RTRIM(CONCAT(ISNULL(u.FirstName, N''), N' ', ISNULL(u.LastName, N'')))) AS CreatedByName,
        inv.InvoiceId,
        inv.InvoiceNumber,
        inv.InvoiceStatus,
        ISNULL(totals.GrandTotal, 0) AS GrandTotal,
        ISNULL(totals.PaidAmount, 0) AS PaidAmount,
        CASE
            WHEN ISNULL(totals.GrandTotal, 0) - ISNULL(totals.PaidAmount, 0) > 0
                THEN ISNULL(totals.GrandTotal, 0) - ISNULL(totals.PaidAmount, 0)
            ELSE 0
        END AS PendingAmount,
        CASE
            WHEN ISNULL(totals.GrandTotal, 0) > 0
                 AND ISNULL(totals.PaidAmount, 0) >= ISNULL(totals.GrandTotal, 0)
                THEN N'Completed'
            WHEN ISNULL(totals.PaidAmount, 0) > 0
                THEN N'Partial'
            ELSE N'Pending'
        END AS PaymentStatus
    FROM dbo.Quotations q
    LEFT JOIN dbo.Users u
        ON u.UserId = q.CreatedBy
    LEFT JOIN dbo.Invoices inv
        ON inv.QuotationId = q.QuotationId
    OUTER APPLY
    (
        SELECT
            ISNULL(SUM((ISNULL(qi.Amount, 0) + ISNULL(qi.VAT, 0)) * ISNULL(qi.Quantity, 1)), 0) AS GrandTotal,
            ISNULL(
                (
                    SELECT SUM(p.PaymentAmount)
                    FROM dbo.Payments p
                    WHERE p.QuotationId = q.QuotationId
                ),
                0
            ) AS PaidAmount
        FROM dbo.QuotationItems qi
        WHERE qi.QuotationId = q.QuotationId
    ) totals
    WHERE q.TrackerId = @TrackerId
    ORDER BY q.QuotationId DESC;

    /* Result set 2: payments belonging to quotations under this tracker. */
    SELECT
        p.PaymentId,
        p.PaymentNumber,
        p.TrackerId,
        p.QuotationId,
        p.PaymentDate,
        p.AmountDue,
        p.PaymentAmount,
        pm.MethodName AS PaymentMethodName,
        p.TransactionReference,
        p.PaymentStatus,
        p.Notes,
        p.CreatedBy,
        LTRIM(RTRIM(CONCAT(ISNULL(u.FirstName, N''), N' ', ISNULL(u.LastName, N'')))) AS CreatedByName
    FROM dbo.Payments p
    LEFT JOIN dbo.PaymentMethods pm
        ON pm.PaymentMethodId = p.PaymentMethodId
    LEFT JOIN dbo.Users u
        ON u.UserId = p.CreatedBy
    WHERE p.TrackerId = @TrackerId
    ORDER BY p.QuotationId DESC, p.PaymentDate DESC, p.PaymentId DESC;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Activities_Delete
    @ActivityId int,
    @EntityType nvarchar(20),
    @EntityId int
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM dbo.Activities WHERE ActivityId = @ActivityId AND ActivityType = N'System')
        THROW 50044, 'Automatic entries cannot be deleted.', 1;
    DECLARE @LeadFollowUpId int = (SELECT SourceLeadFollowUpId FROM dbo.Activities
                                   WHERE ActivityId = @ActivityId AND EntityType = @EntityType AND EntityId = @EntityId);
    DELETE dbo.Activities WHERE ActivityId = @ActivityId AND EntityType = @EntityType AND EntityId = @EntityId;
    SELECT @@ROWCOUNT AS Deleted;
    IF @LeadFollowUpId IS NOT NULL DELETE dbo.LeadFollowUps WHERE LeadFollowUpId = @LeadFollowUpId;
END
GO

PRINT N'048 Quotation approval: done.';
GO
