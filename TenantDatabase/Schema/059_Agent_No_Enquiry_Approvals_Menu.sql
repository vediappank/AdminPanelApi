/* =====================================================================================================
   059 - Agents no longer see the Enquiry Approvals screen.
   Script 055 gave the screen to every role that could see Enquiries. Agents cannot approve, and the
   Approval tab on each enquiry already shows them whether it is waiting, approved or rejected.
   Only the role named Agent changes, and only while it has no Edit right on the screen (a company that
   made Agent an approver keeps it). Safe to run more than once.
   ===================================================================================================== */
SET NOCOUNT ON;
GO
IF OBJECT_ID(N'dbo.RolePermissions', N'U') IS NOT NULL AND OBJECT_ID(N'dbo.Roles', N'U') IS NOT NULL
BEGIN
    UPDATE rp SET CanView = 0
    FROM dbo.RolePermissions rp
    JOIN dbo.Roles r ON r.RoleId = rp.RoleId
    WHERE r.RoleName = N'Agent'
      AND LOWER(rp.MenuKey) = N'enquiry-approvals'
      AND rp.CanEdit = 0
      AND rp.CanView = 1;
END;
GO
