/*
  025 - Management and Sales dashboards (Business Panel, quotation item 10 "Dashboards and printouts")
  ====================================================================================================
  Same script in two places:
    BusinessPanelApi/database/2026-12-02_dashboards.sql                       run by hand on the shared BusinessPanel database
    AdminPanelApi/TenantDatabase/Schema/025_Dashboards.sql                    run automatically on every tenant database (BP_*)

  Run AFTER: 2026-11-02_renewal_lifecycle.sql, 2026-11-02_renewal_reports_dashboard.sql, 2026-11-17_leads_and_sales.sql,
             2026-11-17_sales_quotation_convert.sql, 2026-11-17_accounts_invoices_payments_release.sql.

  * dbo.DashboardTargets            monthly targets the Sales dashboard compares against (edit the numbers in this table).
  * dbo.usp_SalesDashboard_GetData  one row of JSON: today, targets, records (one per sale: enquiry -> quoted -> accepted -> collected)
                                    and renewals (one per renewal item).
  * dbo.usp_MgmtDashboard_GetData   one row of JSON: today, months, trackers, quotations, invoices, payments, renewals,
                                    followups, reminders, funnel, vendors, activity. The page works out totals, rates and charts
                                    from these lists, so a filter change never needs another database call.
  * Menu: "Management Dashboard" (/dashboard) keeps its place, "Sales Dashboard" (/sales-dashboard) is added next to it.
  Nothing existing is changed. Safe to run more than once. SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
GO

/* ---------- Targets ---------- */
IF OBJECT_ID(N'dbo.DashboardTargets', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.DashboardTargets
    (
        TargetKey    NVARCHAR(20)  NOT NULL CONSTRAINT PK_DashboardTargets PRIMARY KEY,
        Label        NVARCHAR(100) NOT NULL,
        MonthlyValue DECIMAL(18,2) NOT NULL,
        ModifiedDate DATETIME2(7)  NULL
    );
    RAISERROR(N'CREATED dbo.DashboardTargets', 10, 1) WITH NOWAIT;
END
GO
INSERT dbo.DashboardTargets (TargetKey, Label, MonthlyValue)
SELECT v.k, v.l, v.n
FROM (VALUES (N'ENQUIRIES', N'Enquiries per month', 200),
             (N'QUOTED',    N'Quotes sent per month', 67),
             (N'ACCEPTED',  N'Quotes accepted per month', 27),
             (N'COLLECTED', N'Sales collected per month', 22),
             (N'RENEWALS',  N'Renewals started per month', 9),
             (N'AVGVALUE',  N'Average accepted value (AED)', 7500)) v(k, l, n)
WHERE NOT EXISTS (SELECT 1 FROM dbo.DashboardTargets t WHERE t.TargetKey = v.k);
GO

/* ---------- Sales dashboard ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_SalesDashboard_GetData
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Today DATE = CONVERT(DATE, GETDATE());
    DECLARE @From DATE = DATEADD(MONTH, -12, @Today);

    DECLARE @Targets NVARCHAR(MAX), @Records NVARCHAR(MAX), @Renewals NVARCHAR(MAX), @Err NVARCHAR(MAX);

    SET @Targets = (SELECT
        ISNULL((SELECT MonthlyValue FROM dbo.DashboardTargets WHERE TargetKey = N'ENQUIRIES'), 200) AS enquiries,
        ISNULL((SELECT MonthlyValue FROM dbo.DashboardTargets WHERE TargetKey = N'QUOTED'), 67)     AS quoted,
        ISNULL((SELECT MonthlyValue FROM dbo.DashboardTargets WHERE TargetKey = N'ACCEPTED'), 27)   AS accepted,
        ISNULL((SELECT MonthlyValue FROM dbo.DashboardTargets WHERE TargetKey = N'COLLECTED'), 22)  AS collected,
        ISNULL((SELECT MonthlyValue FROM dbo.DashboardTargets WHERE TargetKey = N'RENEWALS'), 9)    AS renewals,
        ISNULL((SELECT MonthlyValue FROM dbo.DashboardTargets WHERE TargetKey = N'AVGVALUE'), 7500) AS avgValue
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);

    /* One record per sale. Stage: 1 enquiry, 2 quoted (sent / awaiting approval / rejected), 3 accepted (approved quotation),
       4 collected (any payment received on the open invoice). days = days spent in the current stage. */
    BEGIN TRY
        SET @Records = (
            SELECT x.ref, x.[date], x.customer, x.owner, x.stage,
                   CASE x.stage WHEN 1 THEN N'Enquiry' WHEN 2 THEN N'Quoted' WHEN 3 THEN N'Accepted' ELSE N'Collected' END AS stageLbl,
                   x.days, x.amount, x.balance
            FROM (
                SELECT s.SalesCode AS ref,
                       CONVERT(VARCHAR(10), s.EnquiryDate, 23) AS [date],
                       c.CustomerName AS customer,
                       ISNULL(e.FullName, N'Unassigned') AS owner,
                       CASE WHEN ISNULL(m.NetPaid, 0) > 0 THEN 4
                            WHEN q.QuotationStatus = N'Approved' THEN 3
                            WHEN q.SalesQuotationId IS NOT NULL THEN 2 ELSE 1 END AS stage,
                       CASE WHEN ISNULL(m.NetPaid, 0) > 0 THEN DATEDIFF(DAY, ISNULL(i.InvoiceDate, @Today), @Today)
                            WHEN q.QuotationStatus = N'Approved' THEN DATEDIFF(DAY, CONVERT(DATE, ISNULL(q.ModifiedDate, q.CreatedDate)), @Today)
                            WHEN q.SalesQuotationId IS NOT NULL THEN DATEDIFF(DAY, q.QuoteDate, @Today)
                            ELSE DATEDIFF(DAY, CONVERT(DATE, s.EnquiryDate), @Today) END AS days,
                       CONVERT(DECIMAL(18,2), CASE WHEN q.SalesQuotationId IS NOT NULL THEN ISNULL(t.Subtotal, 0) + ISNULL(t.VatAmount, 0)
                                                   ELSE ISNULL(s.EstimatedValue, 0) END) AS amount,
                       CONVERT(DECIMAL(18,2), CASE WHEN m.SalesInvoiceId IS NOT NULL THEN m.Balance ELSE 0 END) AS balance
                FROM dbo.SalesOpportunities s
                INNER JOIN dbo.Customers c ON c.CustomerId = s.CustomerId
                LEFT JOIN dbo.Employees e ON e.EmployeeId = s.SalespersonEmployeeId
                OUTER APPLY (SELECT TOP (1) sq.SalesQuotationId, sq.QuotationStatus, sq.QuoteDate, sq.CreatedDate, sq.ModifiedDate
                             FROM dbo.SalesQuotations sq
                             WHERE sq.SalesOpportunityId = s.SalesOpportunityId AND sq.QuotationStatus NOT IN (N'Draft', N'Revised')
                             ORDER BY CASE sq.QuotationStatus WHEN N'Approved' THEN 0 ELSE 1 END, sq.SalesQuotationId DESC) q
                OUTER APPLY (SELECT SUM(x.Quantity * x.Amount) AS Subtotal,
                                    SUM(ROUND(x.Quantity * x.Amount * x.VatPercent / 100.0, 2)) AS VatAmount
                             FROM dbo.SalesQuotationItems x WHERE x.SalesQuotationId = q.SalesQuotationId) t
                LEFT JOIN dbo.SalesInvoices i ON i.SalesOpportunityId = s.SalesOpportunityId AND i.InvoiceStatus = N'Open'
                LEFT JOIN dbo.vw_SalesInvoiceMoney m ON m.SalesInvoiceId = i.SalesInvoiceId
                WHERE s.EnquiryDate >= @From
            ) x
            ORDER BY x.[date] DESC
            FOR JSON PATH);
    END TRY
    BEGIN CATCH
        SET @Err = N'Sales records could not be read: ' + ERROR_MESSAGE() + N' (run the 2026-11-17 leads, sales and accounts scripts first).';
    END CATCH;

    /* Renewals: one record per renewal item that is not closed. The record date is the due date, capped at today so that
       renewals due in the next 30 days are counted in the current period. days = days left (0 when already expired). */
    BEGIN TRY
        SET @Renewals = (
            SELECT CONCAT(N'REN-', i.ItemType, i.ItemId) AS ref,
                   CONVERT(VARCHAR(10), CASE WHEN i.DueDate > @Today THEN @Today ELSE i.DueDate END, 23) AS [date],
                   i.CustomerName AS customer,
                   ISNULL(NULLIF(LTRIM(RTRIM(t.AssignedToEmployeeName)), N''), N'Unassigned') AS owner,
                   CASE WHEN i.DaysLeft < 0 THEN 0 ELSE i.DaysLeft END AS days,
                   CONVERT(DECIMAL(18,2), ISNULL(dbo.fn_RenewalItem_Price(i.ItemType, i.EntryId, i.HolderContactId), 0)) AS amount,
                   i.RenewalStatus AS renStatus
            FROM dbo.vw_RenewalItems i
            INNER JOIN dbo.Trackers t ON t.TrackerId = i.TrackerId
            WHERE UPPER(LTRIM(RTRIM(i.TrackerStatus))) NOT IN (N'REJECTED', N'NOT_COMPLETED', N'CANCELLED')
              AND i.DueDate IS NOT NULL AND i.RenewalStatus IN (N'ACTIVE', N'DUE_SOON', N'EXPIRED', N'RENEWAL_IN_PROGRESS')
              AND i.DueDate >= @From AND i.DueDate <= DATEADD(DAY, 90, @Today)
            FOR JSON PATH);
    END TRY
    BEGIN CATCH
        SET @Err = ISNULL(@Err + N' ', N'') + N'Renewals could not be read: ' + ERROR_MESSAGE() + N' (run 2026-11-02_renewal_lifecycle.sql first).';
    END CATCH;

    SELECT CONVERT(VARCHAR(10), @Today, 23) AS today,
           ISNULL(@Targets, N'{}')  AS targets,
           ISNULL(@Records, N'[]')  AS records,
           ISNULL(@Renewals, N'[]') AS renewals,
           @Err                     AS dataError;
END
GO

/* ---------- Management dashboard ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_MgmtDashboard_GetData
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Today DATE = CONVERT(DATE, GETDATE());
    DECLARE @MonthStart DATE = DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1);
    DECLARE @From DATE = DATEADD(MONTH, -23, @MonthStart);          /* 24 months of money so 12 months can be compared with the 12 before */
    DECLARE @Err NVARCHAR(MAX) = NULL;
    DECLARE @Trackers NVARCHAR(MAX), @Quotations NVARCHAR(MAX), @Invoices NVARCHAR(MAX), @Payments NVARCHAR(MAX),
            @Renewals NVARCHAR(MAX), @FollowUps NVARCHAR(MAX), @Reminders NVARCHAR(MAX), @Funnel NVARCHAR(MAX), @Activity NVARCHAR(MAX), @Vendors NVARCHAR(MAX);

    /* ---- trackers: every open tracker, plus anything opened in the window ---- */
    BEGIN TRY
        SET @Trackers = (
            SELECT CONCAT(N'#', t.TrackerId) AS id, t.CustomerName AS customer,
                   ISNULL(sv.service, N'-') AS service, t.EmployeeName AS owner, t.StatusName AS stage,
                   CASE WHEN t.StatusCode = N'DATES_PENDING' THEN N'datesPending'
                        WHEN t.StatusCode IN (N'NEW', N'QUOTATION', N'QUOTATION_SENT', N'NEGOTIATE', N'INVOICE_SENT') THEN N'quoting'
                        WHEN t.IsOpen = 1 THEN N'inProgress' ELSE N'closed' END AS grp,
                   t.IsOpen AS isOpen,
                   CONVERT(VARCHAR(10), t.CreatedDate, 23) AS opened,
                   CONVERT(VARCHAR(10), sv.due, 23) AS due,
                   CONVERT(DECIMAL(18,2), ISNULL(qv.Grand, 0)) AS value
            FROM dbo.vw_BP_Tracker t
            OUTER APPLY (SELECT TOP (1) CONCAT(s.CategoryName, N' / ', s.SubCategoryName) AS service, s.DueDate AS due
                         FROM dbo.TrackerCategorySubCategorySpecs s WHERE s.TrackerId = t.TrackerId
                         ORDER BY CASE WHEN s.DueDate IS NULL THEN 1 ELSE 0 END, s.DueDate) sv
            LEFT JOIN (SELECT TrackerId, SUM(Grand) AS Grand FROM dbo.vw_BP_Quotation GROUP BY TrackerId) qv ON qv.TrackerId = t.TrackerId
            WHERE t.IsOpen = 1 OR t.CreatedDate >= @From
            ORDER BY t.TrackerId DESC
            FOR JSON PATH);
    END TRY
    BEGIN CATCH SET @Err = ISNULL(@Err + N' ', N'') + N'Trackers: ' + ERROR_MESSAGE(); END CATCH;

    /* ---- quotations: tracker quotations and sale quotations together ---- */
    BEGIN TRY
        SET @Quotations = (
            SELECT x.quote, x.customer, x.service, x.amount, x.status, x.owner, x.[date], x.src
            FROM (
                SELECT CONCAT(N'Q-', q.QuotationId) AS quote, q.CustomerName AS customer, ISNULL(q.CategoryMin, N'-') AS service,
                       CONVERT(DECIMAL(18,2), q.Grand) AS amount,
                       CASE q.StatusKey WHEN 'DRAFT' THEN N'Draft' WHEN 'SENT' THEN N'Waiting for customer' WHEN 'NEGOTIATE' THEN N'Negotiating'
                                        WHEN 'ACCEPTED' THEN N'Approved' ELSE N'Rejected - revise' END AS status,
                       q.EmployeeName AS owner, CONVERT(VARCHAR(10), q.CreatedDate, 23) AS [date], N'Tracker' AS src
                FROM dbo.vw_BP_Quotation q
                WHERE q.CreatedDate >= @From
                UNION ALL
                SELECT ISNULL(sq.QuoteNo, CONCAT(N'SQ-', sq.SalesQuotationId)), c.CustomerName, N'-',
                       CONVERT(DECIMAL(18,2), ISNULL(t.Subtotal, 0) + ISNULL(t.VatAmount, 0)),
                       CASE sq.QuotationStatus WHEN N'Draft' THEN N'Draft' WHEN N'Sent to Customer' THEN N'Waiting for customer'
                                               WHEN N'Awaiting Approval' THEN N'Awaiting approval' WHEN N'Approved' THEN N'Approved'
                                               ELSE N'Rejected - revise' END,
                       ISNULL(e.FullName, N'Unassigned'), CONVERT(VARCHAR(10), sq.QuoteDate, 23), N'Sale'
                FROM dbo.SalesQuotations sq
                INNER JOIN dbo.SalesOpportunities s ON s.SalesOpportunityId = sq.SalesOpportunityId
                INNER JOIN dbo.Customers c ON c.CustomerId = s.CustomerId
                LEFT JOIN dbo.Employees e ON e.EmployeeId = s.SalespersonEmployeeId
                OUTER APPLY (SELECT SUM(x.Quantity * x.Amount) AS Subtotal, SUM(ROUND(x.Quantity * x.Amount * x.VatPercent / 100.0, 2)) AS VatAmount
                             FROM dbo.SalesQuotationItems x WHERE x.SalesQuotationId = sq.SalesQuotationId) t
                WHERE sq.QuotationStatus <> N'Revised' AND sq.QuoteDate >= @From
            ) x
            ORDER BY x.[date] DESC
            FOR JSON PATH);
    END TRY
    BEGIN CATCH SET @Err = ISNULL(@Err + N' ', N'') + N'Quotations: ' + ERROR_MESSAGE(); END CATCH;

    /* ---- invoices ---- */
    BEGIN TRY
        SET @Invoices = (
            SELECT x.no, x.customer, x.issued, x.amount, x.paid, x.balance, x.due,
                   CASE WHEN x.balance > 0.004 AND x.due < CONVERT(VARCHAR(10), @Today, 23) THEN DATEDIFF(DAY, CONVERT(DATE, x.due), @Today) ELSE 0 END AS overdueDays,
                   CASE WHEN x.balance <= 0.004 THEN N'Paid'
                        WHEN x.paid > 0 THEN N'Part paid'
                        WHEN x.due < CONVERT(VARCHAR(10), @Today, 23) THEN N'Overdue' ELSE N'Open' END AS status,
                   x.src
            FROM (
                SELECT i.InvoiceNumber AS no, i.CustomerName AS customer, CONVERT(VARCHAR(10), i.InvoiceDate, 23) AS issued,
                       CONVERT(DECIMAL(18,2), i.GrandTotal) AS amount, CONVERT(DECIMAL(18,2), i.Paid) AS paid, CONVERT(DECIMAL(18,2), i.Balance) AS balance,
                       CONVERT(VARCHAR(10), ISNULL(i.DueDate, i.InvoiceDate), 23) AS due, N'Tracker' AS src
                FROM dbo.vw_BP_Invoice i
                WHERE i.InvoiceDate >= @From
                UNION ALL
                SELECT ISNULL(si.InvoiceNo, CONCAT(N'SI-', si.SalesInvoiceId)), c.CustomerName, CONVERT(VARCHAR(10), si.InvoiceDate, 23),
                       CONVERT(DECIMAL(18,2), m.InvoiceTotal), CONVERT(DECIMAL(18,2), m.NetPaid), CONVERT(DECIMAL(18,2), m.Balance),
                       CONVERT(VARCHAR(10), ISNULL(si.DueDate, si.InvoiceDate), 23), N'Sale'
                FROM dbo.SalesInvoices si
                INNER JOIN dbo.vw_SalesInvoiceMoney m ON m.SalesInvoiceId = si.SalesInvoiceId
                INNER JOIN dbo.SalesOpportunities s ON s.SalesOpportunityId = si.SalesOpportunityId
                INNER JOIN dbo.Customers c ON c.CustomerId = s.CustomerId
                WHERE si.InvoiceStatus = N'Open' AND si.InvoiceDate >= @From
            ) x
            ORDER BY x.issued DESC
            FOR JSON PATH);
    END TRY
    BEGIN CATCH SET @Err = ISNULL(@Err + N' ', N'') + N'Invoices: ' + ERROR_MESSAGE(); END CATCH;

    /* ---- payments (inv = the invoice the money belongs to, so outstanding can be worked out at any month end) ---- */
    BEGIN TRY
        SET @Payments = (
            SELECT x.rec, x.[date], x.customer, x.amount, x.method, x.entered, x.inv, x.src
            FROM (
                SELECT p.PaymentNumber AS rec, CONVERT(VARCHAR(10), p.PaymentDate, 23) AS [date], p.CustomerName AS customer,
                       CONVERT(DECIMAL(18,2), p.PaymentAmount) AS amount, p.MethodName AS method, p.EmployeeName AS entered,
                       (SELECT TOP (1) i.InvoiceNumber FROM dbo.Invoices i WHERE i.QuotationId = p.QuotationId ORDER BY i.InvoiceId) AS inv, N'Tracker' AS src
                FROM dbo.vw_BP_Payment p
                WHERE p.PaymentDate >= @From
                UNION ALL
                SELECT CONCAT(N'SP-', sp.SalesPaymentId), CONVERT(VARCHAR(10), sp.PaymentDate, 23), c.CustomerName,
                       CONVERT(DECIMAL(18,2), sp.Amount), ISNULL(pm.MethodName, N'-'), ISNULL(e.FullName, N'-'),
                       ISNULL(si.InvoiceNo, CONCAT(N'SI-', si.SalesInvoiceId)), N'Sale'
                FROM dbo.SalesPayments sp
                INNER JOIN dbo.SalesInvoices si ON si.SalesInvoiceId = sp.SalesInvoiceId
                INNER JOIN dbo.SalesOpportunities s ON s.SalesOpportunityId = si.SalesOpportunityId
                INNER JOIN dbo.Customers c ON c.CustomerId = s.CustomerId
                LEFT JOIN dbo.Employees e ON e.EmployeeId = s.SalespersonEmployeeId
                LEFT JOIN dbo.PaymentMethods pm ON pm.PaymentMethodId = sp.PaymentMethodId
                WHERE sp.PaymentDate >= @From
            ) x
            ORDER BY x.[date] DESC
            FOR JSON PATH);
    END TRY
    BEGIN CATCH SET @Err = ISNULL(@Err + N' ', N'') + N'Payments: ' + ERROR_MESSAGE(); END CATCH;

    /* ---- renewals ---- */
    BEGIN TRY
        SET @Renewals = (
            SELECT i.CustomerName AS customer, CONCAT(i.CategoryName, N' / ', i.SubCategoryName) AS service, ISNULL(i.PersonName, N'Company') AS person,
                   CONVERT(VARCHAR(10), i.DueDate, 23) AS due, i.DaysLeft AS days,
                   ISNULL(NULLIF(LTRIM(RTRIM(t.AssignedToEmployeeName)), N''), N'Unassigned') AS owner,
                   dbo.fn_RenewalStatusName(i.RenewalStatus) AS status, i.RenewalStatus AS statusCode,
                   CONVERT(DECIMAL(18,2), ISNULL(dbo.fn_RenewalItem_Price(i.ItemType, i.EntryId, i.HolderContactId), 0)) AS value
            FROM dbo.vw_RenewalItems i
            INNER JOIN dbo.Trackers t ON t.TrackerId = i.TrackerId
            WHERE UPPER(LTRIM(RTRIM(i.TrackerStatus))) NOT IN (N'REJECTED', N'NOT_COMPLETED', N'CANCELLED') AND i.DueDate IS NOT NULL
              AND i.DueDate >= DATEADD(MONTH, -6, @Today) AND i.DueDate < DATEADD(MONTH, 7, @MonthStart)
            ORDER BY i.DueDate
            FOR JSON PATH);
    END TRY
    BEGIN CATCH SET @Err = ISNULL(@Err + N' ', N'') + N'Renewals: ' + ERROR_MESSAGE(); END CATCH;

    /* ---- follow-ups overdue: open trackers whose next follow-up date has passed ---- */
    BEGIN TRY
        SET @FollowUps = (
            SELECT CONCAT(N'#', t.TrackerId) AS tracker, t.CustomerName AS customer, t.EmployeeName AS owner,
                   CONVERT(VARCHAR(10), t.NextFollowUpDate, 23) AS due, DATEDIFF(DAY, t.NextFollowUpDate, @Today) AS daysOverdue,
                   ISNULL(NULLIF(f.Notes, N''), N'-') AS lastStep, ISNULL(f.CommunicationType, N'-') AS channel
            FROM dbo.vw_BP_Tracker t
            OUTER APPLY (SELECT TOP (1) x.Notes, x.CommunicationType FROM dbo.FollowUps x WHERE x.TrackerId = t.TrackerId ORDER BY x.CreatedDate DESC) f
            WHERE t.IsOpen = 1 AND t.NextFollowUpDate IS NOT NULL AND t.NextFollowUpDate < @Today
            ORDER BY t.NextFollowUpDate
            FOR JSON PATH);
    END TRY
    BEGIN CATCH SET @Err = ISNULL(@Err + N' ', N'') + N'Follow-ups: ' + ERROR_MESSAGE(); END CATCH;

    /* ---- reminders sent in the last 30 days ---- */
    BEGIN TRY
        SET @Reminders = (
            SELECT CONVERT(VARCHAR(10), n.CreatedDate, 23) AS [date], ISNULL(n.CustomerName, N'-') AS customer,
                   CONCAT(n.CategoryName, N' / ', n.SubCategoryName) AS service,
                   CASE n.Channel WHEN N'EMAIL' THEN N'Email' WHEN N'WHATSAPP' THEN N'WhatsApp' ELSE N'In app' END AS channel,
                   CASE n.[Status] WHEN N'SENT' THEN N'Sent' WHEN N'FAILED' THEN N'Failed' WHEN N'PENDING' THEN N'To send' ELSE N'Skipped' END AS status
            FROM dbo.Notifications n
            WHERE n.CreatedDate >= DATEADD(DAY, -30, @Today)
            ORDER BY n.CreatedDate DESC
            FOR JSON PATH);
    END TRY
    BEGIN CATCH SET @Err = ISNULL(@Err + N' ', N'') + N'Reminders: ' + ERROR_MESSAGE(); END CATCH;

    /* ---- funnel rows: one per lead (or per sale that has no lead), with a 0/1 flag for each stage reached ---- */
    BEGIN TRY
        SET @Funnel = (
            SELECT CONVERT(VARCHAR(10), x.d, 23) AS [date], x.lead, x.fu, x.sale, x.qs, x.qa, x.inv, x.adv, x.rel
            FROM (
                SELECT l.LeadDate AS d, 1 AS lead,
                       CASE WHEN EXISTS (SELECT 1 FROM dbo.LeadFollowUps f WHERE f.LeadId = l.LeadId) THEN 1 ELSE 0 END AS fu,
                       CASE WHEN s.SalesOpportunityId IS NULL THEN 0 ELSE 1 END AS sale,
                       CASE WHEN EXISTS (SELECT 1 FROM dbo.SalesQuotations q WHERE q.SalesOpportunityId = s.SalesOpportunityId AND q.QuotationStatus NOT IN (N'Draft')) THEN 1 ELSE 0 END AS qs,
                       CASE WHEN EXISTS (SELECT 1 FROM dbo.SalesQuotations q WHERE q.SalesOpportunityId = s.SalesOpportunityId AND q.QuotationStatus = N'Approved') THEN 1 ELSE 0 END AS qa,
                       CASE WHEN EXISTS (SELECT 1 FROM dbo.SalesInvoices i WHERE i.SalesOpportunityId = s.SalesOpportunityId AND i.InvoiceStatus = N'Open') THEN 1 ELSE 0 END AS inv,
                       CASE WHEN EXISTS (SELECT 1 FROM dbo.SalesInvoices i INNER JOIN dbo.vw_SalesInvoiceMoney m ON m.SalesInvoiceId = i.SalesInvoiceId
                                         WHERE i.SalesOpportunityId = s.SalesOpportunityId AND i.InvoiceStatus = N'Open' AND m.NetPaid >= m.AdvanceRequired AND m.NetPaid > 0) THEN 1 ELSE 0 END AS adv,
                       CASE WHEN EXISTS (SELECT 1 FROM dbo.SalesReleases r WHERE r.SalesOpportunityId = s.SalesOpportunityId) THEN 1 ELSE 0 END AS rel
                FROM dbo.Leads l
                LEFT JOIN dbo.SalesOpportunities s ON s.LeadId = l.LeadId
                WHERE l.LeadDate >= @From
                UNION ALL
                SELECT s.EnquiryDate, 0, 0, 1,
                       CASE WHEN EXISTS (SELECT 1 FROM dbo.SalesQuotations q WHERE q.SalesOpportunityId = s.SalesOpportunityId AND q.QuotationStatus NOT IN (N'Draft')) THEN 1 ELSE 0 END,
                       CASE WHEN EXISTS (SELECT 1 FROM dbo.SalesQuotations q WHERE q.SalesOpportunityId = s.SalesOpportunityId AND q.QuotationStatus = N'Approved') THEN 1 ELSE 0 END,
                       CASE WHEN EXISTS (SELECT 1 FROM dbo.SalesInvoices i WHERE i.SalesOpportunityId = s.SalesOpportunityId AND i.InvoiceStatus = N'Open') THEN 1 ELSE 0 END,
                       CASE WHEN EXISTS (SELECT 1 FROM dbo.SalesInvoices i INNER JOIN dbo.vw_SalesInvoiceMoney m ON m.SalesInvoiceId = i.SalesInvoiceId
                                         WHERE i.SalesOpportunityId = s.SalesOpportunityId AND i.InvoiceStatus = N'Open' AND m.NetPaid >= m.AdvanceRequired AND m.NetPaid > 0) THEN 1 ELSE 0 END,
                       CASE WHEN EXISTS (SELECT 1 FROM dbo.SalesReleases r WHERE r.SalesOpportunityId = s.SalesOpportunityId) THEN 1 ELSE 0 END
                FROM dbo.SalesOpportunities s
                WHERE s.LeadId IS NULL AND s.EnquiryDate >= @From
            ) x
            FOR JSON PATH);
    END TRY
    BEGIN CATCH SET @Err = ISNULL(@Err + N' ', N'') + N'Funnel: ' + ERROR_MESSAGE(); END CATCH;

    /* ---- vendor work lines and advances (needs 2026-12-08_tracker_vendor_work.sql; empty until it is run) ---- */
    BEGIN TRY
        IF OBJECT_ID(N'dbo.usp_TrackerVendorWork_DashboardJson', N'P') IS NOT NULL
            EXEC dbo.usp_TrackerVendorWork_DashboardJson @Json = @Vendors OUTPUT;
    END TRY
    BEGIN CATCH SET @Err = ISNULL(@Err + N' ', N'') + N'Vendors: ' + ERROR_MESSAGE(); END CATCH;

    /* ---- recent activity ---- */
    BEGIN TRY
        CREATE TABLE #ev (EventAt DATETIME2(0) NOT NULL, Title NVARCHAR(300) NOT NULL, Detail NVARCHAR(300) NULL);
        INSERT #ev SELECT TOP (8) p.CreatedDate, CONCAT(N'Payment ', dbo.fn_BP_Money(p.PaymentAmount), N' received'), CONCAT(p.CustomerName, N' - ', p.PaymentNumber)
                   FROM dbo.vw_BP_Payment p ORDER BY p.CreatedDate DESC;
        INSERT #ev SELECT TOP (8) v.CreatedDate, CONCAT(N'Invoice ', v.InvoiceNumber, N' created'), CONCAT(c.CustomerName, N' - ', dbo.fn_BP_Money(v.GrandTotal))
                   FROM dbo.Invoices v INNER JOIN dbo.vw_BP_Tracker c ON c.TrackerId = v.TrackerId ORDER BY v.CreatedDate DESC;
        INSERT #ev SELECT TOP (8) CONVERT(DATETIME2(0), COALESCE(q0.ModifiedDate, q0.CreatedDate)),
                          CONCAT(N'Quotation BP-QT-', x.QuotationId, CASE WHEN x.StatusKey = 'ACCEPTED' THEN N' accepted' ELSE N' rejected' END),
                          CONCAT(x.CustomerName, N' - ', dbo.fn_BP_Money(x.Grand))
                   FROM dbo.vw_BP_Quotation x INNER JOIN dbo.Quotations q0 ON q0.QuotationId = x.QuotationId
                   WHERE x.StatusKey IN ('ACCEPTED', 'REJECTED') ORDER BY COALESCE(q0.ModifiedDate, q0.CreatedDate) DESC;
        SET @Activity = (SELECT TOP (10) e.Title AS item, e.Detail AS detail, CONVERT(VARCHAR(16), e.EventAt, 120) AS [when]
                         FROM #ev e ORDER BY e.EventAt DESC FOR JSON PATH);
    END TRY
    BEGIN CATCH SET @Err = ISNULL(@Err + N' ', N'') + N'Activity: ' + ERROR_MESSAGE(); END CATCH;

    SELECT CONVERT(VARCHAR(10), @Today, 23) AS today,
           ISNULL(@Trackers, N'[]')   AS trackers,
           ISNULL(@Quotations, N'[]') AS quotations,
           ISNULL(@Invoices, N'[]')   AS invoices,
           ISNULL(@Payments, N'[]')   AS payments,
           ISNULL(@Renewals, N'[]')   AS renewals,
           ISNULL(@FollowUps, N'[]')  AS followups,
           ISNULL(@Reminders, N'[]')  AS reminders,
           ISNULL(@Funnel, N'[]')     AS funnel,
           ISNULL(@Vendors, N'[]')    AS vendors,
           ISNULL(@Activity, N'[]')   AS activity,
           @Err                       AS dataError;
END
GO

/* ---------- Menu: Sales Dashboard next to the dashboard ---------- */
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL
BEGIN
    DECLARE @App NVARCHAR(30), @Parent INT, @Group NVARCHAR(100), @Order INT;
    SELECT TOP (1) @App = ApplicationCode, @Parent = ParentMenuItemId, @Group = MenuGroup, @Order = DisplayOrder
    FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'dashboard' ORDER BY MenuItemId;
    IF @Order IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'sales-dashboard')
        INSERT dbo.MenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'sales-dashboard', N'Sales Dashboard', N'trending_up', NULL, 1, @Group, N'/sales-dashboard', @Order + 1, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
END
GO
IF OBJECT_ID(N'dbo.RolePermissions', N'U') IS NOT NULL
    INSERT dbo.RolePermissions (RoleId, MenuKey, CanView, CanAdd, CanEdit, CanDelete, CanImport, CanExport)
    SELECT rp.RoleId, N'sales-dashboard', rp.CanView, 0, 0, 0, 0, rp.CanExport
    FROM dbo.RolePermissions rp
    WHERE LOWER(rp.MenuKey) = N'dashboard'
      AND NOT EXISTS (SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleId = rp.RoleId AND LOWER(x.MenuKey) = N'sales-dashboard');
GO
RAISERROR(N'Dashboards installed.', 10, 1) WITH NOWAIT;
GO
