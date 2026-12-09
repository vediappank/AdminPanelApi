/*
  026 - Projects, escrow project fund, task fund requests, purchase bills, project profit and loss
  (Business Panel, quotation items 6 and 7; SRS 5.5 "Accounting, Escrow Project Fund, Operations and Purchase Module")
  ====================================================================================================================
  Same script in two places:
    BusinessPanelApi/database/2026-12-02_projects_escrow.sql                  run by hand on the shared BusinessPanel database
    AdminPanelApi/TenantDatabase/Schema/026_Projects_Escrow.sql              run automatically on every tenant database (BP_*)

  Run AFTER: 2026-11-17_employee_vendor_masters.sql, 2026-11-17_leads_and_sales.sql, 2026-11-17_sales_quotation_convert.sql,
             2026-11-17_accounts_invoices_payments_release.sql.

  How it fits the existing flow:
    Sale quotation Approved -> invoice -> advance received -> Release to Operations (existing)  ==>  Start Project (new, automatic on release).
  * dbo.Projects             one per released sale. Its fund account: budget = invoice total, collected = net payments received,
                             disbursed = purchase bills, balance = collected - disbursed (shown e.g. 1,000 / 5,000 AED).
  * dbo.ProjectTasks         one task per quotation line (sub-service): New, In Progress, On Hold, Completed.
  * dbo.TaskFundRequests     Operations asks for a disbursement. Accountant: Approve (fund must cover it; a purchase bill is created and the
                             fund is reduced), Reject (ask the client for a top-up) or Escalate. Manager: Override approve / reject an
                             unfunded start, with reason, approver and evidence.
  * dbo.PurchaseBills        vendor / government bills, linked to client, project and task; government receipt / e-Dirham reference.
  * Project completion gate  a project cannot be Completed until every task is Completed and the linked tracker has its document dates.
  * vw_ProjectFund, usp_Projects_*, usp_TaskFund_*, usp_PurchaseBills_*, usp_ProjectPnL_GetAll, usp_ProjectFundStatement.
  Nothing existing is changed. Safe to run more than once. SQL Server 2016 compatible.
  Error numbers 50040-50059 are returned to the screen as plain messages.
*/
SET NOCOUNT ON;
GO

IF OBJECT_ID(N'dbo.Projects', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.Projects
    (
        ProjectId          INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Projects PRIMARY KEY,
        ProjectCode        NVARCHAR(20)  NULL,
        SalesOpportunityId INT           NOT NULL,
        SalesQuotationId   INT           NOT NULL,
        CustomerId         INT           NOT NULL,
        TrackerId          INT           NULL,
        Status             NVARCHAR(12)  NOT NULL CONSTRAINT DF_Projects_Status DEFAULT (N'Active'),
        StartedDate        DATETIME2(7)  NOT NULL CONSTRAINT DF_Projects_Started DEFAULT (SYSUTCDATETIME()),
        StartedBy          INT           NULL,
        CompletedDate      DATETIME2(7)  NULL,
        CompletedBy        INT           NULL,
        CONSTRAINT FK_Projects_Sale     FOREIGN KEY (SalesOpportunityId) REFERENCES dbo.SalesOpportunities (SalesOpportunityId) ON DELETE CASCADE,
        CONSTRAINT FK_Projects_Quote    FOREIGN KEY (SalesQuotationId)   REFERENCES dbo.SalesQuotations (SalesQuotationId),
        CONSTRAINT FK_Projects_Customer FOREIGN KEY (CustomerId)         REFERENCES dbo.Customers (CustomerId),
        CONSTRAINT CK_Projects_Status CHECK (Status IN (N'Active', N'On Hold', N'Completed'))
    );
    CREATE UNIQUE INDEX UX_Projects_Code ON dbo.Projects (ProjectCode) WHERE ProjectCode IS NOT NULL;
    CREATE UNIQUE INDEX UX_Projects_Sale ON dbo.Projects (SalesOpportunityId);
    RAISERROR(N'CREATED dbo.Projects', 10, 1) WITH NOWAIT;
END
GO
IF OBJECT_ID(N'dbo.ProjectTasks', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.ProjectTasks
    (
        ProjectTaskId        INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_ProjectTasks PRIMARY KEY,
        ProjectId            INT           NOT NULL,
        SalesQuotationItemId INT           NULL,
        Title                NVARCHAR(250) NOT NULL,
        SellingAmount        DECIMAL(18,2) NOT NULL CONSTRAINT DF_ProjectTasks_Sell DEFAULT (0),
        AssignedEmployeeId   INT           NULL,
        Status               NVARCHAR(12)  NOT NULL CONSTRAINT DF_ProjectTasks_Status DEFAULT (N'New'),
        Notes                NVARCHAR(500) NULL,
        StartedDate          DATETIME2(7)  NULL,
        CompletedDate        DATETIME2(7)  NULL,
        CONSTRAINT FK_ProjectTasks_Project  FOREIGN KEY (ProjectId) REFERENCES dbo.Projects (ProjectId) ON DELETE CASCADE,
        CONSTRAINT FK_ProjectTasks_Employee FOREIGN KEY (AssignedEmployeeId) REFERENCES dbo.Employees (EmployeeId),
        CONSTRAINT CK_ProjectTasks_Status CHECK (Status IN (N'New', N'In Progress', N'On Hold', N'Completed'))
    );
    CREATE INDEX IX_ProjectTasks_Project ON dbo.ProjectTasks (ProjectId);
    RAISERROR(N'CREATED dbo.ProjectTasks', 10, 1) WITH NOWAIT;
END
GO
IF OBJECT_ID(N'dbo.TaskFundRequests', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.TaskFundRequests
    (
        TaskFundRequestId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_TaskFundRequests PRIMARY KEY,
        ProjectTaskId     INT           NOT NULL,
        Amount            DECIMAL(18,2) NOT NULL,
        Purpose           NVARCHAR(500) NULL,
        Status            NVARCHAR(20)  NOT NULL CONSTRAINT DF_TaskFundRequests_Status DEFAULT (N'Pending'),
        RequestedBy       INT           NULL,
        RequestedDate     DATETIME2(7)  NOT NULL CONSTRAINT DF_TaskFundRequests_Req DEFAULT (SYSUTCDATETIME()),
        DecidedBy         INT           NULL,
        DecidedDate       DATETIME2(7)  NULL,
        DecisionNote      NVARCHAR(500) NULL,
        OverrideApproverEmployeeId INT  NULL,
        OverrideReason    NVARCHAR(500) NULL,
        OverrideEvidence  NVARCHAR(500) NULL,
        OverrideBy        INT           NULL,
        OverrideDate      DATETIME2(7)  NULL,
        CONSTRAINT FK_TaskFundRequests_Task FOREIGN KEY (ProjectTaskId) REFERENCES dbo.ProjectTasks (ProjectTaskId) ON DELETE CASCADE,
        CONSTRAINT FK_TaskFundRequests_Approver FOREIGN KEY (OverrideApproverEmployeeId) REFERENCES dbo.Employees (EmployeeId),
        CONSTRAINT CK_TaskFundRequests_Amount CHECK (Amount > 0),
        CONSTRAINT CK_TaskFundRequests_Status CHECK (Status IN (N'Pending', N'Approved', N'Rejected', N'Escalated', N'Override approved', N'Override rejected'))
    );
    CREATE INDEX IX_TaskFundRequests_Task ON dbo.TaskFundRequests (ProjectTaskId);
    RAISERROR(N'CREATED dbo.TaskFundRequests', 10, 1) WITH NOWAIT;
END
GO
IF OBJECT_ID(N'dbo.PurchaseBills', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.PurchaseBills
    (
        PurchaseBillId    INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_PurchaseBills PRIMARY KEY,
        BillNo            NVARCHAR(20)  NULL,
        ProjectId         INT           NOT NULL,
        ProjectTaskId     INT           NOT NULL,
        TaskFundRequestId INT           NOT NULL,
        CustomerId        INT           NOT NULL,
        VendorId          INT           NULL,
        BillType          NVARCHAR(20)  NOT NULL CONSTRAINT DF_PurchaseBills_Type DEFAULT (N'Government fee'),
        Amount            DECIMAL(18,2) NOT NULL,
        BillDate          DATE          NOT NULL CONSTRAINT DF_PurchaseBills_Date DEFAULT (CONVERT(date, SYSUTCDATETIME())),
        GovReference      NVARCHAR(100) NULL,
        Unfunded          BIT           NOT NULL CONSTRAINT DF_PurchaseBills_Unfunded DEFAULT (0),
        Notes             NVARCHAR(500) NULL,
        CreatedBy         INT           NULL,
        CreatedDate       DATETIME2(7)  NOT NULL CONSTRAINT DF_PurchaseBills_Created DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT FK_PurchaseBills_Project  FOREIGN KEY (ProjectId) REFERENCES dbo.Projects (ProjectId) ON DELETE CASCADE,
        CONSTRAINT FK_PurchaseBills_Request  FOREIGN KEY (TaskFundRequestId) REFERENCES dbo.TaskFundRequests (TaskFundRequestId),
        CONSTRAINT FK_PurchaseBills_Customer FOREIGN KEY (CustomerId) REFERENCES dbo.Customers (CustomerId),
        CONSTRAINT FK_PurchaseBills_Vendor   FOREIGN KEY (VendorId) REFERENCES dbo.Vendors (VendorId),
        CONSTRAINT CK_PurchaseBills_Type CHECK (BillType IN (N'Government fee', N'Vendor service', N'Service-centre charge')),
        CONSTRAINT CK_PurchaseBills_Amount CHECK (Amount > 0)
    );
    CREATE UNIQUE INDEX UX_PurchaseBills_BillNo ON dbo.PurchaseBills (BillNo) WHERE BillNo IS NOT NULL;
    CREATE UNIQUE INDEX UX_PurchaseBills_Request ON dbo.PurchaseBills (TaskFundRequestId);
    RAISERROR(N'CREATED dbo.PurchaseBills', 10, 1) WITH NOWAIT;
END
GO

/* ---------- fund account per project ---------- */
CREATE OR ALTER VIEW dbo.vw_ProjectFund
AS
SELECT p.ProjectId, p.ProjectCode, p.SalesOpportunityId, p.SalesQuotationId, p.CustomerId, p.TrackerId, p.Status, p.StartedDate, p.CompletedDate,
       c.CustomerName, s.SalesCode, q.QuoteNo,
       ISNULL(m.InvoiceTotal, 0)                                  AS Budget,
       ISNULL(m.NetPaid, 0)                                       AS Collected,
       ISNULL(b.Disbursed, 0)                                     AS Disbursed,
       ISNULL(m.NetPaid, 0) - ISNULL(b.Disbursed, 0)              AS FundBalance,
       ISNULL(rq.PendingAmount, 0)                                AS PendingRequests,
       ISNULL(m.Balance, 0)                                       AS ClientBalance,
       ISNULL(t.Subtotal, 0)                                      AS Revenue
FROM dbo.Projects p
INNER JOIN dbo.Customers c ON c.CustomerId = p.CustomerId
INNER JOIN dbo.SalesOpportunities s ON s.SalesOpportunityId = p.SalesOpportunityId
INNER JOIN dbo.SalesQuotations q ON q.SalesQuotationId = p.SalesQuotationId
LEFT JOIN dbo.SalesInvoices i ON i.SalesOpportunityId = p.SalesOpportunityId AND i.InvoiceStatus = N'Open'
LEFT JOIN dbo.vw_SalesInvoiceMoney m ON m.SalesInvoiceId = i.SalesInvoiceId
OUTER APPLY (SELECT SUM(x.Quantity * x.Amount) AS Subtotal FROM dbo.SalesQuotationItems x WHERE x.SalesQuotationId = p.SalesQuotationId) t
OUTER APPLY (SELECT SUM(Amount) AS Disbursed FROM dbo.PurchaseBills WHERE ProjectId = p.ProjectId) b
OUTER APPLY (SELECT SUM(r.Amount) AS PendingAmount FROM dbo.TaskFundRequests r INNER JOIN dbo.ProjectTasks k ON k.ProjectTaskId = r.ProjectTaskId
             WHERE k.ProjectId = p.ProjectId AND r.Status IN (N'Pending', N'Escalated')) rq;
GO

/* ---------- Start Project: tasks from the approved quotation's lines. Safe to call twice. ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_Projects_Start
    @SalesOpportunityId INT,
    @StartedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Id INT = (SELECT ProjectId FROM dbo.Projects WHERE SalesOpportunityId = @SalesOpportunityId);
    IF @Id IS NOT NULL BEGIN SELECT @Id AS ProjectId; RETURN; END

    IF NOT EXISTS (SELECT 1 FROM dbo.SalesReleases WHERE SalesOpportunityId = @SalesOpportunityId)
        THROW 50040, 'The sale has not been released to Operations yet. Receive the advance (or record a management exception) and release it first.', 1;
    DECLARE @QId INT, @CustId INT, @TrackerId INT;
    SELECT TOP (1) @QId = SalesQuotationId FROM dbo.SalesQuotations
    WHERE SalesOpportunityId = @SalesOpportunityId AND QuotationStatus = N'Approved' ORDER BY SalesQuotationId DESC;
    IF @QId IS NULL THROW 50041, 'The sale has no Approved quotation.', 1;
    SELECT @CustId = CustomerId FROM dbo.SalesOpportunities WHERE SalesOpportunityId = @SalesOpportunityId;
    SELECT @TrackerId = TrackerId FROM dbo.SalesReleases WHERE SalesOpportunityId = @SalesOpportunityId;

    BEGIN TRAN;
    INSERT dbo.Projects (SalesOpportunityId, SalesQuotationId, CustomerId, TrackerId, StartedBy)
    VALUES (@SalesOpportunityId, @QId, @CustId, @TrackerId, @StartedBy);
    SET @Id = SCOPE_IDENTITY();
    UPDATE dbo.Projects SET ProjectCode = CONCAT(N'PRJ-', RIGHT(CONCAT(N'0000', @Id), 4)) WHERE ProjectId = @Id;

    INSERT dbo.ProjectTasks (ProjectId, SalesQuotationItemId, Title, SellingAmount, AssignedEmployeeId)
    SELECT @Id, i.SalesQuotationItemId,
           LEFT(CONCAT(i.SubCategoryName, N' - ', i.ServiceName, CASE WHEN i.Quantity > 1 THEN CONCAT(N' x ', i.Quantity) END), 250),
           i.Quantity * i.Amount,
           NULL
    FROM dbo.SalesQuotationItems i WHERE i.SalesQuotationId = @QId
    ORDER BY i.SalesQuotationItemId;
    COMMIT;
    SELECT @Id AS ProjectId;
END
GO

/* ---------- list ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_Projects_GetAll
AS
BEGIN
    SET NOCOUNT ON;
    SELECT f.ProjectId, f.ProjectCode, f.SalesOpportunityId, f.SalesCode, f.QuoteNo, f.CustomerId, f.CustomerName, f.TrackerId, f.Status, f.StartedDate, f.CompletedDate,
           f.Budget, f.Collected, f.Disbursed, f.FundBalance, f.PendingRequests, f.ClientBalance, f.Revenue,
           (SELECT COUNT(*) FROM dbo.ProjectTasks k WHERE k.ProjectId = f.ProjectId) AS TaskCount,
           (SELECT COUNT(*) FROM dbo.ProjectTasks k WHERE k.ProjectId = f.ProjectId AND k.Status = N'Completed') AS TasksDone,
           (SELECT COUNT(*) FROM dbo.TaskFundRequests r INNER JOIN dbo.ProjectTasks k ON k.ProjectTaskId = r.ProjectTaskId
             WHERE k.ProjectId = f.ProjectId AND r.Status = N'Pending') AS PendingCount,
           (SELECT COUNT(*) FROM dbo.TaskFundRequests r INNER JOIN dbo.ProjectTasks k ON k.ProjectTaskId = r.ProjectTaskId
             WHERE k.ProjectId = f.ProjectId AND r.Status = N'Escalated') AS EscalatedCount
    FROM dbo.vw_ProjectFund f
    ORDER BY CASE f.Status WHEN N'Completed' THEN 1 ELSE 0 END, f.ProjectId DESC;
END
GO

/* ---------- detail: 1 project + fund, 2 tasks, 3 fund requests, 4 purchase bills, 5 fund ledger ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_Projects_GetDetail
    @ProjectId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT * FROM dbo.vw_ProjectFund WHERE ProjectId = @ProjectId;

    SELECT k.ProjectTaskId, k.ProjectId, k.SalesQuotationItemId, k.Title, k.SellingAmount, k.AssignedEmployeeId, e.FullName AS AssignedName,
           k.Status, k.Notes, k.StartedDate, k.CompletedDate,
           ISNULL(b.Cost, 0) AS Cost, k.SellingAmount - ISNULL(b.Cost, 0) AS Margin,
           ISNULL(rq.Pending, 0) AS PendingAmount
    FROM dbo.ProjectTasks k
    LEFT JOIN dbo.Employees e ON e.EmployeeId = k.AssignedEmployeeId
    OUTER APPLY (SELECT SUM(Amount) AS Cost FROM dbo.PurchaseBills WHERE ProjectTaskId = k.ProjectTaskId) b
    OUTER APPLY (SELECT SUM(Amount) AS Pending FROM dbo.TaskFundRequests WHERE ProjectTaskId = k.ProjectTaskId AND Status IN (N'Pending', N'Escalated')) rq
    WHERE k.ProjectId = @ProjectId
    ORDER BY k.ProjectTaskId;

    SELECT r.TaskFundRequestId, r.ProjectTaskId, k.Title AS TaskTitle, r.Amount, r.Purpose, r.Status, r.RequestedBy, r.RequestedDate,
           r.DecidedBy, r.DecidedDate, r.DecisionNote, r.OverrideApproverEmployeeId, a.FullName AS OverrideApproverName,
           r.OverrideReason, r.OverrideEvidence, r.OverrideDate
    FROM dbo.TaskFundRequests r
    INNER JOIN dbo.ProjectTasks k ON k.ProjectTaskId = r.ProjectTaskId
    LEFT JOIN dbo.Employees a ON a.EmployeeId = r.OverrideApproverEmployeeId
    WHERE k.ProjectId = @ProjectId
    ORDER BY r.TaskFundRequestId DESC;

    SELECT b.PurchaseBillId, b.BillNo, b.ProjectTaskId, k.Title AS TaskTitle, b.TaskFundRequestId, b.VendorId, v.VendorName, b.BillType, b.Amount,
           b.BillDate, b.GovReference, b.Unfunded, b.Notes
    FROM dbo.PurchaseBills b
    INNER JOIN dbo.ProjectTasks k ON k.ProjectTaskId = b.ProjectTaskId
    LEFT JOIN dbo.Vendors v ON v.VendorId = b.VendorId
    WHERE b.ProjectId = @ProjectId
    ORDER BY b.PurchaseBillId DESC;

    EXEC dbo.usp_ProjectFundStatement @ProjectId = @ProjectId;
END
GO

/* ---------- customer fund and escrow statement: advances (+), disbursements (-), running balance ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_ProjectFundStatement
    @ProjectId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Sale INT = (SELECT SalesOpportunityId FROM dbo.Projects WHERE ProjectId = @ProjectId);
    ;WITH l AS (
        SELECT sp.PaymentDate AS EntryDate, N'Payment received' AS Kind, ISNULL(NULLIF(sp.Reference, N''), CONCAT(N'SP-', sp.SalesPaymentId)) AS Ref,
               sp.Amount AS Amount, sp.CreatedDate AS Seq
        FROM dbo.SalesPayments sp INNER JOIN dbo.SalesInvoices i ON i.SalesInvoiceId = sp.SalesInvoiceId
        WHERE i.SalesOpportunityId = @Sale AND i.InvoiceStatus = N'Open'
        UNION ALL
        SELECT CONVERT(date, a.DecidedDate), N'Refund', CONCAT(N'ADJ-', a.SalesAdjustmentId), -a.Amount, a.DecidedDate
        FROM dbo.SalesPaymentAdjustments a INNER JOIN dbo.SalesInvoices i ON i.SalesInvoiceId = a.SalesInvoiceId
        WHERE i.SalesOpportunityId = @Sale AND i.InvoiceStatus = N'Open' AND a.Status = N'Approved' AND a.Kind = N'Refund'
        UNION ALL
        SELECT b.BillDate, CASE WHEN b.Unfunded = 1 THEN N'Disbursed (unfunded override)' ELSE N'Disbursed' END, ISNULL(b.BillNo, N''), -b.Amount, b.CreatedDate
        FROM dbo.PurchaseBills b WHERE b.ProjectId = @ProjectId
    )
    SELECT EntryDate, Kind, Ref, Amount, SUM(Amount) OVER (ORDER BY EntryDate, Seq ROWS UNBOUNDED PRECEDING) AS Balance
    FROM l ORDER BY EntryDate, Seq;
END
GO

/* ---------- tasks ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_ProjectTasks_Update
    @ProjectTaskId INT,
    @Status NVARCHAR(12) = NULL,
    @AssignedEmployeeId INT = NULL,
    @SetAssignee BIT = 0,
    @Notes NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Cur NVARCHAR(12), @Proj INT;
    SELECT @Cur = Status, @Proj = ProjectId FROM dbo.ProjectTasks WHERE ProjectTaskId = @ProjectTaskId;
    IF @Cur IS NULL THROW 50042, 'The task was not found.', 1;
    IF (SELECT Status FROM dbo.Projects WHERE ProjectId = @Proj) = N'Completed' THROW 50043, 'The project is completed. Tasks can no longer be changed.', 1;
    IF @Status IS NOT NULL AND @Status NOT IN (N'New', N'In Progress', N'On Hold', N'Completed') THROW 50044, 'Unknown task status.', 1;
    IF @Status = N'Completed' AND EXISTS (SELECT 1 FROM dbo.TaskFundRequests WHERE ProjectTaskId = @ProjectTaskId AND Status IN (N'Pending', N'Escalated'))
        THROW 50045, 'The task still has a fund request waiting for a decision.', 1;
    UPDATE dbo.ProjectTasks
    SET Status = ISNULL(@Status, Status),
        StartedDate = CASE WHEN @Status = N'In Progress' AND StartedDate IS NULL THEN SYSUTCDATETIME() ELSE StartedDate END,
        CompletedDate = CASE WHEN @Status = N'Completed' THEN SYSUTCDATETIME() WHEN @Status IS NOT NULL THEN NULL ELSE CompletedDate END,
        AssignedEmployeeId = CASE WHEN @SetAssignee = 1 THEN @AssignedEmployeeId ELSE AssignedEmployeeId END,
        Notes = ISNULL(@Notes, Notes)
    WHERE ProjectTaskId = @ProjectTaskId;
END
GO

/* ---------- Start Task / Request Fund ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_TaskFund_Request
    @ProjectTaskId INT,
    @Amount DECIMAL(18,2),
    @Purpose NVARCHAR(500) = NULL,
    @RequestedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Proj INT, @St NVARCHAR(12);
    SELECT @Proj = ProjectId, @St = Status FROM dbo.ProjectTasks WHERE ProjectTaskId = @ProjectTaskId;
    IF @Proj IS NULL THROW 50042, 'The task was not found.', 1;
    IF (SELECT Status FROM dbo.Projects WHERE ProjectId = @Proj) = N'Completed' THROW 50043, 'The project is completed.', 1;
    IF @St = N'Completed' THROW 50046, 'The task is already completed.', 1;
    IF @Amount IS NULL OR @Amount <= 0 THROW 50047, 'Enter the amount needed for the government or vendor cost.', 1;
    INSERT dbo.TaskFundRequests (ProjectTaskId, Amount, Purpose, RequestedBy) VALUES (@ProjectTaskId, @Amount, NULLIF(LTRIM(RTRIM(@Purpose)), N''), @RequestedBy);
    DECLARE @Id INT = SCOPE_IDENTITY();
    UPDATE dbo.ProjectTasks SET Status = N'In Progress', StartedDate = ISNULL(StartedDate, SYSUTCDATETIME()) WHERE ProjectTaskId = @ProjectTaskId AND Status = N'New';
    SELECT @Id AS TaskFundRequestId;
END
GO

/* ---------- internal: book the approved amount as a purchase bill ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_TaskFund_CreateBill
    @TaskFundRequestId INT,
    @Unfunded BIT,
    @CreatedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM dbo.PurchaseBills WHERE TaskFundRequestId = @TaskFundRequestId) RETURN;
    INSERT dbo.PurchaseBills (ProjectId, ProjectTaskId, TaskFundRequestId, CustomerId, Amount, Unfunded, CreatedBy, Notes)
    SELECT k.ProjectId, r.ProjectTaskId, r.TaskFundRequestId, p.CustomerId, r.Amount, @Unfunded, @CreatedBy, r.Purpose
    FROM dbo.TaskFundRequests r
    INNER JOIN dbo.ProjectTasks k ON k.ProjectTaskId = r.ProjectTaskId
    INNER JOIN dbo.Projects p ON p.ProjectId = k.ProjectId
    WHERE r.TaskFundRequestId = @TaskFundRequestId;
    UPDATE dbo.PurchaseBills SET BillNo = CONCAT(N'PB-', RIGHT(CONCAT(N'0000', PurchaseBillId), 4)) WHERE TaskFundRequestId = @TaskFundRequestId AND BillNo IS NULL;
END
GO

/* ---------- Accountant decision: Approve, Reject (ask the client for a top-up) or Escalate to the Manager ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_TaskFund_Decide
    @TaskFundRequestId INT,
    @Action NVARCHAR(10),
    @Note NVARCHAR(500) = NULL,
    @DecidedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @St NVARCHAR(20), @Amt DECIMAL(18,2), @By INT, @Proj INT, @Bal DECIMAL(18,2);
    SELECT @St = r.Status, @Amt = r.Amount, @By = r.RequestedBy, @Proj = k.ProjectId
    FROM dbo.TaskFundRequests r INNER JOIN dbo.ProjectTasks k ON k.ProjectTaskId = r.ProjectTaskId WHERE r.TaskFundRequestId = @TaskFundRequestId;
    IF @St IS NULL THROW 50048, 'The request was not found.', 1;
    IF @St <> N'Pending' THROW 50049, 'This request has already been decided.', 1;
    IF @DecidedBy IS NOT NULL AND @DecidedBy = @By THROW 50050, 'A different person must decide this request (the requester cannot approve their own request).', 1;
    IF @Action NOT IN (N'Approve', N'Reject', N'Escalate') THROW 50051, 'Choose Approve, Reject or Escalate.', 1;
    IF @Action IN (N'Reject', N'Escalate') AND NULLIF(LTRIM(RTRIM(@Note)), N'') IS NULL THROW 50052, 'Enter a note for a rejection or an escalation.', 1;

    IF @Action = N'Approve'
    BEGIN
        SELECT @Bal = FundBalance FROM dbo.vw_ProjectFund WHERE ProjectId = @Proj;
        IF @Bal < @Amt
            THROW 50053, 'The project fund does not cover this amount. Reject it to ask the client for a top-up, or escalate it to the Manager for an unfunded start.', 1;
    END

    BEGIN TRAN;
    UPDATE dbo.TaskFundRequests
    SET Status = CASE @Action WHEN N'Approve' THEN N'Approved' WHEN N'Reject' THEN N'Rejected' ELSE N'Escalated' END,
        DecidedBy = @DecidedBy, DecidedDate = SYSUTCDATETIME(), DecisionNote = NULLIF(LTRIM(RTRIM(@Note)), N'')
    WHERE TaskFundRequestId = @TaskFundRequestId;
    IF @Action = N'Approve' EXEC dbo.usp_TaskFund_CreateBill @TaskFundRequestId = @TaskFundRequestId, @Unfunded = 0, @CreatedBy = @DecidedBy;
    COMMIT;
END
GO

/* ---------- Manager override of an escalated request (start without client fund) ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_TaskFund_Override
    @TaskFundRequestId INT,
    @Approve BIT,
    @ApproverEmployeeId INT,
    @Reason NVARCHAR(500),
    @Evidence NVARCHAR(500) = NULL,
    @DecidedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @St NVARCHAR(20);
    SELECT @St = Status FROM dbo.TaskFundRequests WHERE TaskFundRequestId = @TaskFundRequestId;
    IF @St IS NULL THROW 50048, 'The request was not found.', 1;
    IF @St <> N'Escalated' THROW 50054, 'Only an escalated request can be overridden.', 1;
    IF @ApproverEmployeeId IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.Employees WHERE EmployeeId = @ApproverEmployeeId) THROW 50055, 'Choose the manager who approves.', 1;
    IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL THROW 50056, 'Enter the reason for the override.', 1;
    IF @Approve = 1 AND NULLIF(LTRIM(RTRIM(@Evidence)), N'') IS NULL THROW 50057, 'An unfunded start needs evidence (for example the client''s confirmation to pay later).', 1;

    BEGIN TRAN;
    UPDATE dbo.TaskFundRequests
    SET Status = CASE WHEN @Approve = 1 THEN N'Override approved' ELSE N'Override rejected' END,
        OverrideApproverEmployeeId = @ApproverEmployeeId, OverrideReason = LTRIM(RTRIM(@Reason)), OverrideEvidence = NULLIF(LTRIM(RTRIM(@Evidence)), N''),
        OverrideBy = @DecidedBy, OverrideDate = SYSUTCDATETIME()
    WHERE TaskFundRequestId = @TaskFundRequestId;
    IF @Approve = 1 EXEC dbo.usp_TaskFund_CreateBill @TaskFundRequestId = @TaskFundRequestId, @Unfunded = 1, @CreatedBy = @DecidedBy;
    COMMIT;
END
GO

/* ---------- purchase bill: vendor, type and the government receipt / e-Dirham reference ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_PurchaseBills_Update
    @PurchaseBillId INT,
    @VendorId INT = NULL,
    @BillType NVARCHAR(20),
    @GovReference NVARCHAR(100) = NULL,
    @BillDate DATE = NULL,
    @Notes NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.PurchaseBills WHERE PurchaseBillId = @PurchaseBillId) THROW 50058, 'The purchase bill was not found.', 1;
    IF @BillType NOT IN (N'Government fee', N'Vendor service', N'Service-centre charge') THROW 50059, 'Unknown bill type.', 1;
    UPDATE dbo.PurchaseBills
    SET VendorId = @VendorId, BillType = @BillType, GovReference = NULLIF(LTRIM(RTRIM(@GovReference)), N''),
        BillDate = ISNULL(@BillDate, BillDate), Notes = NULLIF(LTRIM(RTRIM(@Notes)), N'')
    WHERE PurchaseBillId = @PurchaseBillId;
END
GO

/* ---------- complete the project: every task done and the tracker has its document dates ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_Projects_Complete
    @ProjectId INT,
    @CompletedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @St NVARCHAR(12), @Tracker INT;
    SELECT @St = Status, @Tracker = TrackerId FROM dbo.Projects WHERE ProjectId = @ProjectId;
    IF @St IS NULL THROW 50040, 'The project was not found.', 1;
    IF @St = N'Completed' RETURN;
    IF EXISTS (SELECT 1 FROM dbo.ProjectTasks WHERE ProjectId = @ProjectId AND Status <> N'Completed')
        THROW 50041, 'Every task must be Completed first.', 1;
    IF EXISTS (SELECT 1 FROM dbo.TaskFundRequests r INNER JOIN dbo.ProjectTasks k ON k.ProjectTaskId = r.ProjectTaskId
               WHERE k.ProjectId = @ProjectId AND r.Status IN (N'Pending', N'Escalated'))
        THROW 50045, 'A fund request is still waiting for a decision.', 1;
    IF @Tracker IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.TrackerCategorySubCategorySpecs s WHERE s.TrackerId = @Tracker AND (s.IssueDate IS NULL OR s.DueDate IS NULL))
        THROW 50043, 'Enter the new document''s issue date and expiry date in the Document Renewal Tracker before completing the project.', 1;
    UPDATE dbo.Projects SET Status = N'Completed', CompletedDate = SYSUTCDATETIME(), CompletedBy = @CompletedBy WHERE ProjectId = @ProjectId;
END
GO

/* ---------- project profit and loss: quoted selling revenue (excluding VAT) against purchase bills ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_ProjectPnL_GetAll
AS
BEGIN
    SET NOCOUNT ON;
    SELECT f.ProjectId, f.ProjectCode, f.CustomerName, f.SalesCode, f.Status, f.StartedDate,
           f.Revenue, f.Disbursed AS Cost, f.Revenue - f.Disbursed AS NetProfit,
           CASE WHEN f.Revenue > 0 THEN ROUND((f.Revenue - f.Disbursed) * 100.0 / f.Revenue, 1) ELSE 0 END AS MarginPercent,
           ISNULL(u.Unfunded, 0) AS UnfundedAmount
    FROM dbo.vw_ProjectFund f
    OUTER APPLY (SELECT SUM(Amount) AS Unfunded FROM dbo.PurchaseBills WHERE ProjectId = f.ProjectId AND Unfunded = 1) u
    ORDER BY f.ProjectId DESC;
END
GO

/* ---------- Start Project for sales that were released before this script existed ---------- */
DECLARE @Sale INT;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT r.SalesOpportunityId FROM dbo.SalesReleases r
    WHERE NOT EXISTS (SELECT 1 FROM dbo.Projects p WHERE p.SalesOpportunityId = r.SalesOpportunityId)
      AND EXISTS (SELECT 1 FROM dbo.SalesQuotations q WHERE q.SalesOpportunityId = r.SalesOpportunityId AND q.QuotationStatus = N'Approved');
OPEN c; FETCH NEXT FROM c INTO @Sale;
WHILE @@FETCH_STATUS = 0
BEGIN
    BEGIN TRY EXEC dbo.usp_Projects_Start @SalesOpportunityId = @Sale; END TRY BEGIN CATCH END CATCH;
    FETCH NEXT FROM c INTO @Sale;
END
CLOSE c; DEALLOCATE c;
GO

/* ---------- Menu: Projects under Leads & Sales, same permissions as Accounts ---------- */
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL
BEGIN
    DECLARE @App NVARCHAR(30), @Parent INT;
    SELECT TOP (1) @App = ApplicationCode FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'sales' ORDER BY MenuItemId;
    SELECT @Parent = MenuItemId FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'leads-sales';
    IF @Parent IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'projects')
        INSERT dbo.MenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'projects', N'Projects', N'assignment', NULL, 1, N'Leads & Sales', N'/projects', 3, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
END
GO
IF OBJECT_ID(N'dbo.RolePermissions', N'U') IS NOT NULL
    INSERT dbo.RolePermissions (RoleId, MenuKey, CanView, CanAdd, CanEdit, CanDelete, CanImport, CanExport)
    SELECT rp.RoleId, N'projects', rp.CanView, rp.CanAdd, rp.CanEdit, rp.CanDelete, 0, rp.CanExport
    FROM dbo.RolePermissions rp
    WHERE LOWER(rp.MenuKey) = N'sales-accounts'
      AND NOT EXISTS (SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleId = rp.RoleId AND LOWER(x.MenuKey) = N'projects');
GO
RAISERROR(N'Projects and escrow installed.', 10, 1) WITH NOWAIT;
GO
