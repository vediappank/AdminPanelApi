/* =====================================================================================================
   055 - Manager approval before an enquiry becomes a lead
   * Enquiries.ApprovalStatus: NotRequested / Pending / Approved / Rejected.
   * While ApplicationSettings 'Enquiries.ApprovalRequired' is true (the default), an enquiry can only be
     converted to a lead once a manager approved it (trg_Enquiries_ApprovalGate, error 50095).
     Enquiries already converted count as approved.
   * Managers = users whose role has Edit on the new 'enquiry-approvals' menu (roles Admin and Super Admin always).
   * Send for approval: the managers get a bell notification; approve / reject (reject needs a remark): the
     person who sent it gets one. Every step is written to the enquiry's activity log.
   Error numbers 50090-50099. Safe to run more than once.
   ===================================================================================================== */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

/* ---------- approval columns ---------- */
IF COL_LENGTH('dbo.Enquiries', 'ApprovalStatus') IS NULL
    ALTER TABLE dbo.Enquiries ADD ApprovalStatus nvarchar(20) NOT NULL CONSTRAINT DF_Enquiries_ApprovalStatus DEFAULT (N'NotRequested'),
        ApprovalRequestedBy int NULL, ApprovalRequestedAt datetime2(7) NULL, ApprovalDecidedBy int NULL, ApprovalDecidedAt datetime2(7) NULL,
        ApprovalRemark nvarchar(500) NULL;
GO
IF OBJECT_ID('dbo.CK_Enquiries_ApprovalStatus', 'C') IS NULL
BEGIN
    ALTER TABLE dbo.Enquiries ADD CONSTRAINT CK_Enquiries_ApprovalStatus CHECK (ApprovalStatus IN (N'NotRequested', N'Pending', N'Approved', N'Rejected'));
    -- converted before approvals existed: they count as approved
    UPDATE dbo.Enquiries SET ApprovalStatus = N'Approved', ApprovalRemark = N'Converted before enquiry approval was introduced.'
    WHERE ConvertedLeadId IS NOT NULL OR EnquiryStatus = N'Converted to Lead';
END;
GO

/* ---------- setting (on by default) ---------- */
IF NOT EXISTS (SELECT 1 FROM dbo.ApplicationSettings WHERE SettingKey = N'Enquiries.ApprovalRequired')
    INSERT dbo.ApplicationSettings (SettingKey, SettingValue, IsActive, ModifiedDate) VALUES (N'Enquiries.ApprovalRequired', N'true', 1, SYSUTCDATETIME());
GO

/* ---------- menu: Enquiry Approvals (next to Enquiries); View copied from Enquiries, Edit (= approve) left to the admin ---------- */
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'enquiry-approvals')
BEGIN
    DECLARE @Parent INT, @App NVARCHAR(30), @Group NVARCHAR(100), @Order INT;
    SELECT TOP (1) @Parent = ParentMenuItemId, @App = ApplicationCode, @Group = MenuGroup, @Order = DisplayOrder
    FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'enquiries' ORDER BY MenuItemId;
    INSERT dbo.MenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
    VALUES (N'enquiry-approvals', N'Enquiry Approvals', N'task_alt', NULL, 1, ISNULL(@Group, N'Leads & Sales'), N'/enquiry-approvals', ISNULL(@Order, 0) + 1, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
END;
GO
IF OBJECT_ID(N'dbo.RolePermissions', N'U') IS NOT NULL
BEGIN
    INSERT dbo.RolePermissions (RoleId, MenuKey, CanView, CanAdd, CanEdit, CanDelete, CanImport, CanExport)
    SELECT rp.RoleId, N'enquiry-approvals', rp.CanView, 0, 0, 0, 0, 0
    FROM dbo.RolePermissions rp
    WHERE LOWER(rp.MenuKey) = N'enquiries'
      AND NOT EXISTS (SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleId = rp.RoleId AND LOWER(x.MenuKey) = N'enquiry-approvals');
    -- Super Admin (script 050) gets everything, approving included
    UPDATE rp SET CanView = 1, CanEdit = 1
    FROM dbo.RolePermissions rp JOIN dbo.Roles r ON r.RoleId = rp.RoleId
    WHERE r.RoleName = N'Super Admin' AND LOWER(rp.MenuKey) = N'enquiry-approvals';
END;
GO

/* ---------- who may approve ---------- */
CREATE OR ALTER FUNCTION dbo.fn_EnquiryApprovers ()
RETURNS TABLE
AS RETURN
    SELECT u.UserId FROM dbo.Users u JOIN dbo.Roles r ON r.RoleId = u.RoleId
    WHERE u.Status = N'Active' AND r.IsActive = 1
      AND (r.RoleName IN (N'Admin', N'Super Admin') OR EXISTS (SELECT 1 FROM dbo.RolePermissions rp WHERE rp.RoleId = r.RoleId
                                            AND LOWER(rp.MenuKey) = N'enquiry-approvals' AND rp.CanEdit = 1));
GO

CREATE OR ALTER FUNCTION dbo.fn_EnquiryApprovalRequired ()
RETURNS bit
AS
BEGIN
    RETURN CASE WHEN EXISTS (SELECT 1 FROM dbo.ApplicationSettings WHERE SettingKey = N'Enquiries.ApprovalRequired'
                             AND IsActive = 1 AND LOWER(LTRIM(RTRIM(SettingValue))) IN (N'false', N'0', N'no', N'off'))
                THEN 0 ELSE 1 END;
END;
GO

/* ---------- gate: no lead from an enquiry that is not approved ---------- */
CREATE OR ALTER TRIGGER dbo.trg_Enquiries_ApprovalGate ON dbo.Enquiries
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(EnquiryStatus) AND NOT UPDATE(ConvertedLeadId) RETURN;
    IF dbo.fn_EnquiryApprovalRequired() = 0 RETURN;
    IF EXISTS (SELECT 1 FROM inserted i JOIN deleted d ON d.EnquiryId = i.EnquiryId
               WHERE i.ApprovalStatus <> N'Approved'
                 AND ((i.EnquiryStatus = N'Converted to Lead' AND ISNULL(d.EnquiryStatus, N'') <> N'Converted to Lead')
                   OR (i.ConvertedLeadId IS NOT NULL AND d.ConvertedLeadId IS NULL)))
        THROW 50095, 'A manager has to approve this enquiry before it can be converted to a lead. Use "Send for approval".', 1;
END;
GO

/* ---------- state ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_EnquiryApproval_Get
    @Id int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT e.EnquiryId, e.EnquiryCode, e.Name, e.Mobile, e.EnquirySource, e.EnquiryStatus, e.ConvertedLeadId,
           e.ApprovalStatus, e.ApprovalRequestedAt, e.ApprovalDecidedAt, e.ApprovalRemark,
           dbo.fn_UserDisplayName(e.ApprovalRequestedBy) AS RequestedByName,
           dbo.fn_UserDisplayName(e.ApprovalDecidedBy) AS DecidedByName,
           CAST(dbo.fn_EnquiryApprovalRequired() AS bit) AS ApprovalRequired
    FROM dbo.Enquiries e WHERE e.EnquiryId = @Id;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_EnquiryApproval_Pending
AS
BEGIN
    SET NOCOUNT ON;
    SELECT e.EnquiryId, e.EnquiryCode, e.Name, e.Mobile, e.Email, e.EnquirySource, e.EnquirySubSource, e.Priority, e.PotentialRevenue,
           e.Notes, e.BranchId, e.ApprovalRequestedAt, dbo.fn_UserDisplayName(e.ApprovalRequestedBy) AS RequestedByName,
           emp.FullName AS AssignedEmployeeName
    FROM dbo.Enquiries e
    LEFT JOIN dbo.Employees emp ON emp.EmployeeId = e.AssignedEmployeeId
    WHERE e.ApprovalStatus = N'Pending'
    ORDER BY e.ApprovalRequestedAt;
END;
GO

/* ---------- send for approval ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_EnquiryApproval_Request
    @Id int, @UserId int = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Code nvarchar(50), @Name nvarchar(200), @Status nvarchar(30), @Approval nvarchar(20), @Lead int, @Source nvarchar(30);
    SELECT @Code = EnquiryCode, @Name = Name, @Status = EnquiryStatus, @Approval = ApprovalStatus, @Lead = ConvertedLeadId, @Source = EnquirySource
    FROM dbo.Enquiries WHERE EnquiryId = @Id;
    IF @Name IS NULL THROW 50091, 'The enquiry was not found.', 1;
    IF @Lead IS NOT NULL OR @Status = N'Converted to Lead' THROW 50092, 'This enquiry is already converted to a lead.', 1;
    IF @Status = N'Rejected' THROW 50093, 'This enquiry is marked Rejected. Change its status first.', 1;
    IF @Approval = N'Pending' THROW 50094, 'This enquiry is already waiting for approval.', 1;
    IF @Approval = N'Approved' THROW 50094, 'This enquiry is already approved. You can convert it to a lead.', 1;

    DECLARE @Label nvarchar(260) = ISNULL(@Code + N' - ', N'') + @Name;
    BEGIN TRANSACTION;
        UPDATE dbo.Enquiries SET ApprovalStatus = N'Pending', ApprovalRequestedBy = @UserId, ApprovalRequestedAt = SYSUTCDATETIME(),
               ApprovalDecidedBy = NULL, ApprovalDecidedAt = NULL, ApprovalRemark = NULL, ModifiedDate = SYSUTCDATETIME()
        WHERE EnquiryId = @Id;
        INSERT dbo.Activities (EntityType, EntityId, ActivityType, Notes, ActivityAt, CreatedBy)
        VALUES (N'Enquiry', @Id, N'System', N'Sent for manager approval.', SYSUTCDATETIME(), @UserId);
        INSERT dbo.UserNotifications (UserId, Title, Body, Link)
        SELECT a.UserId, N'Enquiry ' + ISNULL(@Code, @Name) + N' is waiting for your approval',
               ISNULL(dbo.fn_UserDisplayName(@UserId), N'A user') + N' sent ' + @Label + ISNULL(N' (' + @Source + N')', N'') + N' for approval to convert it to a lead.',
               N'/enquiry-approvals'
        FROM dbo.fn_EnquiryApprovers() a WHERE a.UserId <> ISNULL(@UserId, 0);
    COMMIT TRANSACTION;
    EXEC dbo.usp_EnquiryApproval_Get @Id;
END;
GO

/* ---------- approve / reject ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_EnquiryApproval_Decide
    @Id int, @UserId int = NULL, @Approve bit, @Remark nvarchar(500) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Code nvarchar(50), @Name nvarchar(200), @Approval nvarchar(20), @Requester int;
    SELECT @Code = EnquiryCode, @Name = Name, @Approval = ApprovalStatus, @Requester = ApprovalRequestedBy FROM dbo.Enquiries WHERE EnquiryId = @Id;
    IF @Name IS NULL THROW 50091, 'The enquiry was not found.', 1;
    IF @Approval <> N'Pending' THROW 50096, 'This enquiry is not waiting for approval.', 1;
    SET @Remark = NULLIF(LTRIM(RTRIM(@Remark)), N'');
    IF @Approve = 0 AND @Remark IS NULL THROW 50097, 'Write a remark saying why before rejecting.', 1;
    DECLARE @New nvarchar(20) = CASE WHEN @Approve = 1 THEN N'Approved' ELSE N'Rejected' END;

    BEGIN TRANSACTION;
        UPDATE dbo.Enquiries SET ApprovalStatus = @New, ApprovalDecidedBy = @UserId, ApprovalDecidedAt = SYSUTCDATETIME(),
               ApprovalRemark = @Remark, ModifiedDate = SYSUTCDATETIME()
        WHERE EnquiryId = @Id;
        INSERT dbo.Activities (EntityType, EntityId, ActivityType, Notes, ActivityAt, CreatedBy)
        VALUES (N'Enquiry', @Id, N'System', N'Manager ' + LOWER(@New) + ISNULL(N': ' + @Remark, N'.'), SYSUTCDATETIME(), @UserId);
        IF @Requester IS NOT NULL AND @Requester <> ISNULL(@UserId, 0)
            INSERT dbo.UserNotifications (UserId, Title, Body, Link)
            VALUES (@Requester, N'Enquiry ' + ISNULL(@Code, @Name) + N' ' + LOWER(@New),
                    ISNULL(dbo.fn_UserDisplayName(@UserId), N'The manager') + N' ' + LOWER(@New) + N' it' + ISNULL(N': ' + @Remark, N'.') +
                    CASE WHEN @Approve = 1 THEN N' You can now convert it to a lead.' ELSE N' Update it and send it for approval again.' END,
                    N'/enquiries');
    COMMIT TRANSACTION;
    EXEC dbo.usp_EnquiryApproval_Get @Id;
END;
GO

/* ---------- a manager converting an enquiry approves it in the same step ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_EnquiryApproval_ApproveOnConvert
    @Id int, @UserId int = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF dbo.fn_EnquiryApprovalRequired() = 1
       AND EXISTS (SELECT 1 FROM dbo.Enquiries WHERE EnquiryId = @Id AND ApprovalStatus <> N'Approved' AND ConvertedLeadId IS NULL)
    BEGIN
        UPDATE dbo.Enquiries SET ApprovalStatus = N'Approved', ApprovalDecidedBy = @UserId, ApprovalDecidedAt = SYSUTCDATETIME(),
               ApprovalRemark = N'Approved by the manager when converting.', ModifiedDate = SYSUTCDATETIME()
        WHERE EnquiryId = @Id;
        INSERT dbo.Activities (EntityType, EntityId, ActivityType, Notes, ActivityAt, CreatedBy)
        VALUES (N'Enquiry', @Id, N'System', N'Manager approved while converting to a lead.', SYSUTCDATETIME(), @UserId);
    END;
END;
GO
