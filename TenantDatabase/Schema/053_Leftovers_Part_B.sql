/*
  053 Leftovers part B
     1. dbo.vw_CustomerLedger: every invoice (debit) and payment (credit) of a customer, tracker and sales side
        -> usp_Customers_Statement (statement PDF) and the "Pending statement" report
     2. usp_Reports_Leftovers: report cards pending-statement, project-status, project-pnl (same JSON shape as the others)
     3. usp_Dashboard_Crm: CRM figures for the management dashboard
     4. menu 'printouts' (Administration > Printouts): View / Edit copied from Application Settings
  Safe to run more than once.
*/
SET NOCOUNT ON;
GO
/* ---------- 1. customer ledger ---------- */
CREATE OR ALTER VIEW dbo.vw_CustomerLedger
AS
    /* tracker invoices (cancelled ones left out) */
    SELECT t.CustomerId, CAST(i.InvoiceDate AS date) AS EntryDate, N'Invoice' AS EntryType, i.InvoiceNumber AS Reference,
           CONCAT(N'Invoice for tracker ', t.TrackerId) AS [Description],
           CAST(i.GrandTotal AS decimal(18,2)) AS Debit, CAST(0 AS decimal(18,2)) AS Credit, i.DueDate,
           N'T' + CAST(i.InvoiceId AS nvarchar(20)) AS EntryKey
    FROM dbo.Invoices i
    INNER JOIN dbo.Trackers t ON t.TrackerId = i.TrackerId
    WHERE ISNULL(i.InvoiceStatus, N'') NOT IN (N'Cancelled', N'Void')
    UNION ALL
    /* tracker payments that were received */
    SELECT COALESCE(p.CustomerId, t.CustomerId), CAST(p.PaymentDate AS date), N'Payment', p.PaymentNumber,
           CONCAT(N'Payment received', ISNULL(N' (' + NULLIF(LTRIM(RTRIM(p.PaymentMode)), N'') + N')', N'')),
           CAST(0 AS decimal(18,2)), CAST(p.PaymentAmount AS decimal(18,2)), NULL,
           N'P' + CAST(p.PaymentId AS nvarchar(20))
    FROM dbo.Payments p
    LEFT JOIN dbo.Trackers t ON t.TrackerId = p.TrackerId
    WHERE ISNULL(p.PaymentStatus, N'') NOT IN (N'Failed', N'Refunded', N'Cancelled', N'Pending')
      AND COALESCE(p.CustomerId, t.CustomerId) IS NOT NULL
    UNION ALL
    /* sales invoices (after adjustments) */
    SELECT so.CustomerId, CAST(si.InvoiceDate AS date), N'Invoice', si.InvoiceNo,
           CONCAT(N'Invoice for sale ', ISNULL(so.SalesCode, CAST(so.SalesOpportunityId AS nvarchar(20)))),
           CAST(m.InvoiceTotal AS decimal(18,2)), CAST(0 AS decimal(18,2)), si.DueDate,
           N'S' + CAST(si.SalesInvoiceId AS nvarchar(20))
    FROM dbo.SalesInvoices si
    INNER JOIN dbo.SalesOpportunities so ON so.SalesOpportunityId = si.SalesOpportunityId
    INNER JOIN dbo.vw_SalesInvoiceMoney m ON m.SalesInvoiceId = si.SalesInvoiceId
    WHERE ISNULL(si.InvoiceStatus, N'') NOT IN (N'Cancelled', N'Void')
    UNION ALL
    /* sales payments (receipt SR-0001 ...) */
    SELECT so.CustomerId, CAST(sp.PaymentDate AS date), N'Payment', N'SR-' + RIGHT(N'0000' + CAST(sp.SalesPaymentId AS nvarchar(20)), CASE WHEN sp.SalesPaymentId > 9999 THEN 10 ELSE 4 END),
           N'Payment received', CAST(0 AS decimal(18,2)), CAST(sp.Amount AS decimal(18,2)), NULL,
           N'R' + CAST(sp.SalesPaymentId AS nvarchar(20))
    FROM dbo.SalesPayments sp
    INNER JOIN dbo.SalesInvoices si ON si.SalesInvoiceId = sp.SalesInvoiceId
    INNER JOIN dbo.SalesOpportunities so ON so.SalesOpportunityId = si.SalesOpportunityId;
GO
/* the statement of one customer: every entry, oldest first (the API works out the running balance) */
CREATE OR ALTER PROCEDURE dbo.usp_Customers_Statement
    @CustomerId INT
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.Customers WHERE CustomerId = @CustomerId) THROW 50404, 'Customer not found.', 1;
    SELECT c.CustomerId, c.CustomerCode, c.CustomerName, c.Address, c.CustomerEmail, c.CustomerPhone
    FROM dbo.Customers c WHERE c.CustomerId = @CustomerId;
    SELECT EntryDate, EntryType, Reference, [Description], Debit, Credit, DueDate
    FROM dbo.vw_CustomerLedger
    WHERE CustomerId = @CustomerId
    ORDER BY EntryDate, CASE EntryType WHEN N'Invoice' THEN 0 ELSE 1 END, EntryKey;
END
GO
/* ---------- 2. report cards ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_Reports_Leftovers
    @ReportKey nvarchar(50),
    @CustomerId int = NULL, @EmployeeId int = NULL, @CategoryId int = NULL, @Status nvarchar(50) = NULL,
    @FromDate date = NULL, @ToDate date = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF @ReportKey = N'pending-statement'
    BEGIN
        /* customers who still owe money; From / To limit the entries counted (default: everything) */
        DECLARE @p TABLE (CustomerId int, Customer nvarchar(300), Code nvarchar(100), Invoiced decimal(18,2), Paid decimal(18,2), Balance decimal(18,2),
                          OldestDue date, Invoices int);
        INSERT @p
        SELECT l.CustomerId, c.CustomerName, c.CustomerCode, SUM(l.Debit), SUM(l.Credit), SUM(l.Debit) - SUM(l.Credit),
               MIN(CASE WHEN l.EntryType = N'Invoice' THEN ISNULL(l.DueDate, l.EntryDate) END), SUM(CASE WHEN l.EntryType = N'Invoice' THEN 1 ELSE 0 END)
        FROM dbo.vw_CustomerLedger l
        INNER JOIN dbo.Customers c ON c.CustomerId = l.CustomerId
        WHERE (@CustomerId IS NULL OR l.CustomerId = @CustomerId)
          AND (@FromDate IS NULL OR l.EntryDate >= @FromDate) AND (@ToDate IS NULL OR l.EntryDate <= @ToDate)
        GROUP BY l.CustomerId, c.CustomerName, c.CustomerCode
        HAVING SUM(l.Debit) - SUM(l.Credit) > 0.004;
        DECLARE @pn int = (SELECT COUNT(*) FROM @p), @pb decimal(18,2) = ISNULL((SELECT SUM(Balance) FROM @p), 0),
                @pi decimal(18,2) = ISNULL((SELECT SUM(Invoiced) FROM @p), 0), @po int = (SELECT COUNT(*) FROM @p WHERE OldestDue < CAST(GETDATE() AS date));
        DECLARE @ptop nvarchar(300) = (SELECT TOP 1 Customer FROM @p ORDER BY Balance DESC);
        /* one value: ExecuteScalar would cut a long FOR JSON result at 2033 characters */
    SELECT (SELECT @ReportKey AS [key], N'Pending statement' AS title,
               N'Customers who still owe money: invoiced, paid and pending amount, with the oldest due date.' AS [description],
            JSON_QUERY((SELECT * FROM (VALUES
                (N'Customers owing', CAST(@pn AS nvarchar(20)), N'with a pending amount', N''),
                (N'Pending total', CONCAT(N'AED ', FORMAT(@pb, N'#,0.00')), CONCAT(N'of AED ', FORMAT(@pi, N'#,0.00'), N' invoiced'), N'orange'),
                (N'Past due', CAST(@po AS nvarchar(20)), N'customers with an overdue invoice', CASE WHEN @po > 0 THEN N'red' ELSE N'' END)
            ) s(label, value, hint, tone) FOR JSON PATH)) AS summary,
            JSON_QUERY((SELECT N'Pending by customer' AS title, N'bars' AS kind, 1 AS money, 0 AS pct,
                               JSON_QUERY(ISNULL((SELECT TOP 10 Customer AS label, Balance AS value FROM @p ORDER BY Balance DESC FOR JSON PATH), N'[]')) AS data
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS chart,
            JSON_QUERY((SELECT * FROM (VALUES
                (CASE WHEN @pn = 0 THEN N'Nobody owes money for this filter.' ELSE CONCAT(N'The largest pending amount is with ', @ptop, N'.') END, N'info')
            ) s(text, tone) FOR JSON PATH)) AS insights,
            JSON_QUERY(N'[{"key":"customer","label":"Customer","type":"text"},{"key":"code","label":"Client ID","type":"text"},{"key":"invoices","label":"Invoices","type":"num"},{"key":"invoiced","label":"Invoiced","type":"money","total":true},{"key":"paid","label":"Paid","type":"money","total":true},{"key":"balance","label":"Pending","type":"money","total":true},{"key":"oldestDue","label":"Oldest due","type":"date"},{"key":"daysOverdue","label":"Days overdue","type":"num"}]') AS columns,
            JSON_QUERY(ISNULL((SELECT Customer AS customer, Code AS code, Invoices AS invoices, Invoiced AS invoiced, Paid AS paid, Balance AS balance,
                                      CONVERT(nvarchar(10), OldestDue, 23) AS oldestDue,
                                      CASE WHEN OldestDue < CAST(GETDATE() AS date) THEN DATEDIFF(day, OldestDue, CAST(GETDATE() AS date)) ELSE 0 END AS daysOverdue
                               FROM @p ORDER BY Balance DESC FOR JSON PATH, INCLUDE_NULL_VALUES), N'[]')) AS [rows]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) AS json;
        RETURN;
    END;

    /* project cards: one row per project; From / To = project start date */
    DECLARE @j TABLE (ProjectId int, Code nvarchar(50), Customer nvarchar(300), PStatus nvarchar(30), Started date, Completed date,
                      Tasks int, TasksDone int, Revenue decimal(18,2), Expected decimal(18,2), Actual decimal(18,2), Collected decimal(18,2));
    INSERT @j
    SELECT p.ProjectId, p.ProjectCode, c.CustomerName, p.Status, CAST(p.StartedDate AS date), CAST(p.CompletedDate AS date),
           (SELECT COUNT(*) FROM dbo.ProjectTasks k WHERE k.ProjectId = p.ProjectId),
           (SELECT COUNT(*) FROM dbo.ProjectTasks k WHERE k.ProjectId = p.ProjectId AND k.Status = N'Completed'),
           ISNULL((SELECT SUM(k.SellingAmount) FROM dbo.ProjectTasks k WHERE k.ProjectId = p.ProjectId), 0),
           ISNULL((SELECT SUM(k.PurchasePrice) FROM dbo.ProjectTasks k WHERE k.ProjectId = p.ProjectId), 0),
           ISNULL((SELECT SUM(b.Amount) FROM dbo.PurchaseBills b WHERE b.ProjectId = p.ProjectId), 0),
           ISNULL((SELECT m.NetPaid FROM dbo.vw_SalesInvoiceMoney m WHERE m.SalesOpportunityId = p.SalesOpportunityId), 0)
    FROM dbo.Projects p
    INNER JOIN dbo.Customers c ON c.CustomerId = p.CustomerId
    WHERE (@CustomerId IS NULL OR p.CustomerId = @CustomerId)
      AND (@Status IS NULL OR p.Status = @Status)
      AND (@FromDate IS NULL OR CAST(p.StartedDate AS date) >= @FromDate)
      AND (@ToDate IS NULL OR CAST(p.StartedDate AS date) <= @ToDate);
    DECLARE @n int = (SELECT COUNT(*) FROM @j), @act int = (SELECT COUNT(*) FROM @j WHERE PStatus <> N'Completed'),
            @rev decimal(18,2) = ISNULL((SELECT SUM(Revenue) FROM @j), 0), @cost decimal(18,2) = ISNULL((SELECT SUM(Actual) FROM @j), 0),
            @exp decimal(18,2) = ISNULL((SELECT SUM(Expected) FROM @j), 0);

    IF @ReportKey = N'project-status'
    BEGIN
        /* one value: ExecuteScalar would cut a long FOR JSON result at 2033 characters */
    SELECT (SELECT @ReportKey AS [key], N'Project status' AS title,
               N'Every project with its progress (tasks done), money collected and money spent.' AS [description],
            JSON_QUERY((SELECT * FROM (VALUES
                (N'Projects', CAST(@n AS nvarchar(20)), N'in this filter', N''),
                (N'In progress', CAST(@act AS nvarchar(20)), N'not completed yet', N'orange'),
                (N'Completed', CAST(@n - @act AS nvarchar(20)), N'closed', N'green'),
                (N'Tasks done', CONCAT(ISNULL((SELECT SUM(TasksDone) FROM @j), 0), N' / ', ISNULL((SELECT SUM(Tasks) FROM @j), 0)), N'across all projects', N'')
            ) s(label, value, hint, tone) FOR JSON PATH)) AS summary,
            JSON_QUERY((SELECT N'Projects by status' AS title, N'bars' AS kind, 0 AS money, 0 AS pct,
                               JSON_QUERY(ISNULL((SELECT PStatus AS label, COUNT(*) AS value FROM @j GROUP BY PStatus FOR JSON PATH), N'[]')) AS data
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS chart,
            JSON_QUERY((SELECT * FROM (VALUES
                (CASE WHEN @n = 0 THEN N'No project for this filter.' ELSE CONCAT(@act, N' of ', @n, N' project(s) are still in progress.') END, N'info')
            ) s(text, tone) FOR JSON PATH)) AS insights,
            JSON_QUERY(N'[{"key":"project","label":"Project","type":"text"},{"key":"customer","label":"Customer","type":"text"},{"key":"status","label":"Status","type":"status"},{"key":"started","label":"Started","type":"date"},{"key":"completed","label":"Completed","type":"date"},{"key":"progress","label":"Tasks done","type":"text"},{"key":"collected","label":"Collected","type":"money","total":true},{"key":"spent","label":"Spent","type":"money","total":true}]') AS columns,
            JSON_QUERY(ISNULL((SELECT Code AS project, Customer AS customer, PStatus AS [status], CONVERT(nvarchar(10), Started, 23) AS started,
                                      CONVERT(nvarchar(10), Completed, 23) AS completed, CONCAT(TasksDone, N' / ', Tasks) AS progress,
                                      Collected AS collected, Actual AS spent
                               FROM @j ORDER BY ProjectId DESC FOR JSON PATH, INCLUDE_NULL_VALUES), N'[]')) AS [rows]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) AS json;
        RETURN;
    END;

    /* project-pnl */
    /* one value: ExecuteScalar would cut a long FOR JSON result at 2033 characters */
    SELECT (SELECT @ReportKey AS [key], N'Project P&L' AS title,
           N'Revenue, expected cost, actual cost and profit for every project (excluding VAT).' AS [description],
        JSON_QUERY((SELECT * FROM (VALUES
            (N'Revenue', CONCAT(N'AED ', FORMAT(@rev, N'#,0.00')), CONCAT(@n, N' project(s)'), N''),
            (N'Expected cost', CONCAT(N'AED ', FORMAT(@exp, N'#,0.00')), N'from standard costs', N''),
            (N'Actual cost', CONCAT(N'AED ', FORMAT(@cost, N'#,0.00')), N'purchase bills', N'orange'),
            (N'Profit', CONCAT(N'AED ', FORMAT(@rev - @cost, N'#,0.00')),
                CONCAT(N'margin ', CASE WHEN @rev = 0 THEN 0 ELSE CAST(ROUND((@rev - @cost) * 100 / @rev, 1) AS decimal(9,1)) END, N'%'),
                CASE WHEN @rev - @cost < 0 THEN N'red' ELSE N'green' END)
        ) s(label, value, hint, tone) FOR JSON PATH)) AS summary,
        JSON_QUERY((SELECT N'Profit by project' AS title, N'bars' AS kind, 1 AS money, 0 AS pct,
                           JSON_QUERY(ISNULL((SELECT TOP 10 Code AS label, Revenue - Actual AS value FROM @j ORDER BY Revenue - Actual DESC FOR JSON PATH), N'[]')) AS data
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS chart,
        JSON_QUERY((SELECT * FROM (VALUES
            (CASE WHEN @n = 0 THEN N'No project for this filter.'
                  WHEN EXISTS (SELECT 1 FROM @j WHERE Actual > Expected AND Expected > 0)
                       THEN CONCAT((SELECT COUNT(*) FROM @j WHERE Actual > Expected AND Expected > 0), N' project(s) cost more than expected.')
                  ELSE N'No project costs more than expected.' END, N'info')
        ) s(text, tone) FOR JSON PATH)) AS insights,
        JSON_QUERY(N'[{"key":"project","label":"Project","type":"text"},{"key":"customer","label":"Customer","type":"text"},{"key":"status","label":"Status","type":"status"},{"key":"revenue","label":"Revenue","type":"money","total":true},{"key":"expected","label":"Expected cost","type":"money","total":true},{"key":"actual","label":"Actual cost","type":"money","total":true},{"key":"profit","label":"Profit","type":"money","total":true},{"key":"margin","label":"Margin","type":"pct"}]') AS columns,
        JSON_QUERY(ISNULL((SELECT Code AS project, Customer AS customer, PStatus AS [status], Revenue AS revenue, Expected AS expected, Actual AS actual,
                                  Revenue - Actual AS profit, CASE WHEN Revenue = 0 THEN 0 ELSE CAST(ROUND((Revenue - Actual) * 100 / Revenue, 1) AS decimal(9,1)) END AS margin
                           FROM @j ORDER BY ProjectId DESC FOR JSON PATH, INCLUDE_NULL_VALUES), N'[]')) AS [rows]
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) AS json;
END
GO
/* ---------- 3. CRM figures for the management dashboard (this calendar month) ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_Dashboard_Crm
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @start date = DATEFROMPARTS(YEAR(GETDATE()), MONTH(GETDATE()), 1), @now datetime2 = SYSUTCDATETIME();
    DECLARE @enq int = (SELECT COUNT(*) FROM dbo.Enquiries WHERE CAST(ISNULL(EnquiryDate, CreatedDate) AS date) >= @start);
    DECLARE @enqLead int = (SELECT COUNT(*) FROM dbo.Enquiries WHERE CAST(ISNULL(EnquiryDate, CreatedDate) AS date) >= @start AND ConvertedLeadId IS NOT NULL);
    DECLARE @leads int = (SELECT COUNT(*) FROM dbo.Leads WHERE CAST(ISNULL(LeadDate, CreatedDate) AS date) >= @start);
    DECLARE @leadSale int = (SELECT COUNT(*) FROM dbo.Leads l WHERE CAST(ISNULL(l.LeadDate, l.CreatedDate) AS date) >= @start
                             AND EXISTS (SELECT 1 FROM dbo.SalesOpportunities so WHERE so.LeadId = l.LeadId));
    DECLARE @overdue int =
          (SELECT COUNT(*) FROM dbo.Enquiries WHERE FollowUpAt < @now AND ISNULL(EnquiryStatus, N'') NOT IN (N'Converted to Lead', N'Closed', N'Lost', N'Not Interested'))
        + (SELECT COUNT(*) FROM dbo.Leads WHERE NextFollowUpAt < @now AND ISNULL(LeadStatus, N'') NOT IN (N'Converted to Sales', N'Lost', N'Not Interested'));
    DECLARE @done int = (SELECT COUNT(*) FROM dbo.Activities WHERE ActivityType <> N'System' AND EntityType IN (N'Enquiry', N'Lead', N'Customer')
                         AND CAST(ActivityAt AS date) >= @start);
    DECLARE @wait int = (SELECT COUNT(*) FROM dbo.Quotations WHERE ApprovalStatus = N'Pending')
        + ISNULL((SELECT COUNT(*) FROM dbo.SalesQuotations WHERE ApprovalStatus = N'Pending'), 0);
    SELECT
        CONVERT(nvarchar(10), @start, 23) AS monthStart,
        JSON_QUERY(ISNULL((SELECT ISNULL(NULLIF(EnquirySource, N''), N'Other') AS source, COUNT(*) AS [count]
                           FROM dbo.Enquiries WHERE CAST(ISNULL(EnquiryDate, CreatedDate) AS date) >= @start
                           GROUP BY ISNULL(NULLIF(EnquirySource, N''), N'Other') ORDER BY COUNT(*) DESC FOR JSON PATH), N'[]')) AS bySource,
        @enq AS enquiries, @enqLead AS enquiriesToLead, @leads AS leads, @leadSale AS leadsToSale,
        @overdue AS followUpsOverdue, @done AS followUpsDone, @wait AS approvalsWaiting
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
END
GO
/* ---------- 4. menu 'printouts' (Administration) ---------- */
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'printouts')
BEGIN
    DECLARE @Parent INT, @App NVARCHAR(30), @Group NVARCHAR(100), @Order INT;
    SELECT TOP (1) @Parent = ParentMenuItemId, @App = ApplicationCode, @Group = MenuGroup, @Order = DisplayOrder
    FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'settings' ORDER BY MenuItemId;
    INSERT dbo.MenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
    VALUES (N'printouts', N'Printouts', N'print', NULL, 1, ISNULL(@Group, N'admin'), N'/printouts', ISNULL(@Order, 68), ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
END;
GO
IF OBJECT_ID(N'dbo.RolePermissions', N'U') IS NOT NULL
    INSERT dbo.RolePermissions (RoleId, MenuKey, CanView, CanAdd, CanEdit, CanDelete, CanImport, CanExport)
    SELECT rp.RoleId, N'printouts', rp.CanView, 0, rp.CanEdit, 0, 0, 0
    FROM dbo.RolePermissions rp
    WHERE LOWER(rp.MenuKey) = N'settings'
      AND NOT EXISTS (SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleId = rp.RoleId AND LOWER(x.MenuKey) = N'printouts');
GO
PRINT '053 Leftovers part B: done.';
GO
