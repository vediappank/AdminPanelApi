/*
  0245 - Accounts: invoices, payments, adjustments, release to Operations (copy of
  BusinessPanelApi/database/2026-11-17_accounts_invoices_payments_release.sql, same content below this note).
  This script was missing from the tenant Schema folder, so 025_Dashboards / 026_Projects_Escrow (which use dbo.SalesInvoices,
  vw_SalesInvoiceMoney, SalesPayments, SalesReleases) failed on a new database with "Invalid object name 'dbo.SalesInvoices'".
  The number 0245 sorts after 023_Sales_Quotation_Convert (it needs SalesOpportunities, SalesQuotations, Employees, Trackers)
  and before 024_ / 025_ / 026_ (scripts run in name order). Idempotent, so databases that already have these objects are not harmed.
*/
/* =====================================================================================
   Accounts Workbench (Requirements v1.1, A4): invoice + payments + refunds/adjustments + release to Operations
   Idempotent. SQL Server 2016+. Run after 2026-11-17_sales_quotation_convert.sql.

   Flow
     Approved sale quotation -> Invoice (one open invoice per sale; advance % set on the invoice)
     -> payments (advance / partial / full, method, reference, receipt name)
     -> Release to Operations = the existing "convert to renewal tracker" (job), allowed only when the
        advance is received, OR with a recorded management exception (reason, approver, date, evidence).
     Refunds / adjustments are requested, then approved or rejected; an approved refund reduces "paid",
     an approved adjustment reduces the invoice total.

   Adds
     dbo.SalesInvoices, dbo.SalesPayments, dbo.SalesPaymentAdjustments, dbo.SalesReleases, dbo.SalesQuotationLineCharges
     usp_SalesAccounts_GetAll / GetDetail / SetCharges / CreateInvoice / AddPayment / DeletePayment /
         RequestAdjustment / DecideAdjustment / Release / LinkTracker

   Error codes (HTTP 400 in SalesAccountsController)
     50030 sale/invoice not found          50031 quotation not Approved - no invoice yet
     50032 invoice already exists          50033 payment more than the balance / invalid amount
     50034 advance not received - exception needed
     50035 exception needs reason + approver + evidence
     50036 adjustment invalid              50037 job already released (cannot change)
     50038 invalid charge type / vendor cost
   ===================================================================================== */
SET NOCOUNT ON;
GO

/* ---------- Tables ---------- */
IF OBJECT_ID(N'dbo.SalesInvoices', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.SalesInvoices
    (
        SalesInvoiceId     INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_SalesInvoices PRIMARY KEY,
        InvoiceNo          NVARCHAR(20)  NULL,
        SalesOpportunityId INT           NOT NULL,
        SalesQuotationId   INT           NOT NULL,
        InvoiceDate        DATE          NOT NULL CONSTRAINT DF_SalesInvoices_Date DEFAULT (CONVERT(date, SYSUTCDATETIME())),
        DueDate            DATE          NULL,
        SubTotal           DECIMAL(18,2) NOT NULL,
        VatTotal           DECIMAL(18,2) NOT NULL,
        AdvancePercent     DECIMAL(5,2)  NOT NULL CONSTRAINT DF_SalesInvoices_Adv DEFAULT (50),
        Notes              NVARCHAR(1000) NULL,
        InvoiceStatus      NVARCHAR(12)  NOT NULL CONSTRAINT DF_SalesInvoices_Status DEFAULT (N'Open'),
        CreatedBy          INT           NULL,
        CreatedDate        DATETIME2(7)  NOT NULL CONSTRAINT DF_SalesInvoices_Created DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT FK_SalesInvoices_Sale  FOREIGN KEY (SalesOpportunityId) REFERENCES dbo.SalesOpportunities (SalesOpportunityId) ON DELETE CASCADE,
        CONSTRAINT FK_SalesInvoices_Quote FOREIGN KEY (SalesQuotationId)   REFERENCES dbo.SalesQuotations (SalesQuotationId),
        CONSTRAINT CK_SalesInvoices_Status CHECK (InvoiceStatus IN (N'Open', N'Cancelled')),
        CONSTRAINT CK_SalesInvoices_Adv CHECK (AdvancePercent >= 0 AND AdvancePercent <= 100)
    );
    CREATE UNIQUE INDEX UX_SalesInvoices_InvoiceNo ON dbo.SalesInvoices (InvoiceNo) WHERE InvoiceNo IS NOT NULL;
    CREATE UNIQUE INDEX UX_SalesInvoices_OpenPerSale ON dbo.SalesInvoices (SalesOpportunityId) WHERE InvoiceStatus = N'Open';
    RAISERROR(N'CREATED dbo.SalesInvoices', 10, 1) WITH NOWAIT;
END
GO

IF OBJECT_ID(N'dbo.SalesPayments', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.SalesPayments
    (
        SalesPaymentId  INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_SalesPayments PRIMARY KEY,
        SalesInvoiceId  INT           NOT NULL,
        PaymentDate     DATE          NOT NULL,
        Amount          DECIMAL(18,2) NOT NULL,
        PaymentMethodId INT           NULL,
        Reference       NVARCHAR(100) NULL,
        ReceiptName     NVARCHAR(200) NULL,
        Notes           NVARCHAR(500) NULL,
        CreatedBy       INT           NULL,
        CreatedDate     DATETIME2(7)  NOT NULL CONSTRAINT DF_SalesPayments_Created DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT FK_SalesPayments_Invoice FOREIGN KEY (SalesInvoiceId)  REFERENCES dbo.SalesInvoices (SalesInvoiceId) ON DELETE CASCADE,
        CONSTRAINT FK_SalesPayments_Method  FOREIGN KEY (PaymentMethodId) REFERENCES dbo.PaymentMethods (PaymentMethodId),
        CONSTRAINT CK_SalesPayments_Amount CHECK (Amount > 0)
    );
    CREATE INDEX IX_SalesPayments_Invoice ON dbo.SalesPayments (SalesInvoiceId);
    RAISERROR(N'CREATED dbo.SalesPayments', 10, 1) WITH NOWAIT;
END
GO

IF OBJECT_ID(N'dbo.SalesPaymentAdjustments', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.SalesPaymentAdjustments
    (
        SalesAdjustmentId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_SalesPaymentAdjustments PRIMARY KEY,
        SalesInvoiceId    INT           NOT NULL,
        Kind              NVARCHAR(12)  NOT NULL,
        Amount            DECIMAL(18,2) NOT NULL,
        Reason            NVARCHAR(500) NOT NULL,
        Status            NVARCHAR(12)  NOT NULL CONSTRAINT DF_SalesAdj_Status DEFAULT (N'Requested'),
        RequestedBy       INT           NULL,
        RequestedDate     DATETIME2(7)  NOT NULL CONSTRAINT DF_SalesAdj_Req DEFAULT (SYSUTCDATETIME()),
        DecidedBy         INT           NULL,
        DecidedDate       DATETIME2(7)  NULL,
        DecisionNotes     NVARCHAR(500) NULL,
        CONSTRAINT FK_SalesAdj_Invoice FOREIGN KEY (SalesInvoiceId) REFERENCES dbo.SalesInvoices (SalesInvoiceId) ON DELETE CASCADE,
        CONSTRAINT CK_SalesAdj_Kind   CHECK (Kind IN (N'Refund', N'Adjustment')),
        CONSTRAINT CK_SalesAdj_Status CHECK (Status IN (N'Requested', N'Approved', N'Rejected')),
        CONSTRAINT CK_SalesAdj_Amount CHECK (Amount > 0)
    );
    CREATE INDEX IX_SalesAdj_Invoice ON dbo.SalesPaymentAdjustments (SalesInvoiceId);
    RAISERROR(N'CREATED dbo.SalesPaymentAdjustments', 10, 1) WITH NOWAIT;
END
GO

IF OBJECT_ID(N'dbo.SalesReleases', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.SalesReleases
    (
        SalesReleaseId     INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_SalesReleases PRIMARY KEY,
        SalesOpportunityId INT           NOT NULL,
        ReleaseType        NVARCHAR(12)  NOT NULL,
        ReleasedDate       DATETIME2(7)  NOT NULL CONSTRAINT DF_SalesReleases_Date DEFAULT (SYSUTCDATETIME()),
        ReleasedBy         INT           NULL,
        ExceptionReason    NVARCHAR(500) NULL,
        ApprovedByEmployeeId INT         NULL,
        Evidence           NVARCHAR(500) NULL,
        TrackerId          INT           NULL,
        CONSTRAINT FK_SalesReleases_Sale     FOREIGN KEY (SalesOpportunityId)   REFERENCES dbo.SalesOpportunities (SalesOpportunityId) ON DELETE CASCADE,
        CONSTRAINT FK_SalesReleases_Approver FOREIGN KEY (ApprovedByEmployeeId) REFERENCES dbo.Employees (EmployeeId),
        CONSTRAINT FK_SalesReleases_Tracker  FOREIGN KEY (TrackerId)            REFERENCES dbo.Trackers (TrackerId),
        CONSTRAINT CK_SalesReleases_Type CHECK (ReleaseType IN (N'Advance', N'Full', N'Exception'))
    );
    CREATE UNIQUE INDEX UX_SalesReleases_Sale ON dbo.SalesReleases (SalesOpportunityId);
    RAISERROR(N'CREATED dbo.SalesReleases', 10, 1) WITH NOWAIT;
END
GO

/* Charge type + vendor cost per quotation line. Kept apart from SalesQuotationItems on purpose:
   the Quotation screen deletes and re-inserts the lines on every save, so this table is keyed by (quotation, service). */
IF OBJECT_ID(N'dbo.SalesQuotationLineCharges', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.SalesQuotationLineCharges
    (
        SalesQuotationId INT NOT NULL,
        ServiceId        INT NOT NULL,
        ChargeType       NVARCHAR(30) NOT NULL CONSTRAINT DF_SalesQLC_Type DEFAULT (N'Service charge'),
        VendorCost       DECIMAL(18,2) NULL,
        CONSTRAINT PK_SalesQuotationLineCharges PRIMARY KEY (SalesQuotationId, ServiceId),
        CONSTRAINT FK_SalesQLC_Quotation FOREIGN KEY (SalesQuotationId) REFERENCES dbo.SalesQuotations (SalesQuotationId) ON DELETE CASCADE,
        CONSTRAINT CK_SalesQLC_Type CHECK (ChargeType IN (N'Service charge', N'Government fee', N'Service-centre charge')),
        CONSTRAINT CK_SalesQLC_Vendor CHECK (VendorCost IS NULL OR VendorCost >= 0)
    );
    RAISERROR(N'CREATED dbo.SalesQuotationLineCharges', 10, 1) WITH NOWAIT;
END
GO

/* ---------- Money view: one row per invoice with totals ---------- */
CREATE OR ALTER VIEW dbo.vw_SalesInvoiceMoney
AS
SELECT i.SalesInvoiceId,
       i.SalesOpportunityId,
       i.SubTotal + i.VatTotal                                              AS GrossTotal,
       ISNULL(a.AdjTotal, 0)                                                AS AdjustedDown,
       i.SubTotal + i.VatTotal - ISNULL(a.AdjTotal, 0)                      AS InvoiceTotal,
       ISNULL(p.PaidTotal, 0)                                               AS PaidTotal,
       ISNULL(a.RefundTotal, 0)                                             AS RefundTotal,
       ISNULL(p.PaidTotal, 0) - ISNULL(a.RefundTotal, 0)                    AS NetPaid,
       i.SubTotal + i.VatTotal - ISNULL(a.AdjTotal, 0) - (ISNULL(p.PaidTotal, 0) - ISNULL(a.RefundTotal, 0)) AS Balance,
       ROUND((i.SubTotal + i.VatTotal - ISNULL(a.AdjTotal, 0)) * i.AdvancePercent / 100.0, 2) AS AdvanceRequired
FROM dbo.SalesInvoices i
OUTER APPLY (SELECT SUM(Amount) AS PaidTotal FROM dbo.SalesPayments WHERE SalesInvoiceId = i.SalesInvoiceId) p
OUTER APPLY (SELECT SUM(CASE WHEN Kind = N'Adjustment' THEN Amount END) AS AdjTotal,
                    SUM(CASE WHEN Kind = N'Refund'     THEN Amount END) AS RefundTotal
             FROM dbo.SalesPaymentAdjustments WHERE SalesInvoiceId = i.SalesInvoiceId AND Status = N'Approved') a
WHERE i.InvoiceStatus = N'Open';
GO

/* ---------- usp_SalesAccounts_GetAll : one row per sale that has a quotation ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_SalesAccounts_GetAll
AS
BEGIN
    SET NOCOUNT ON;
    SELECT s.SalesOpportunityId, s.SalesCode, c.CustomerName,
           q.SalesQuotationId, q.QuoteNo, q.QuotationStatus, q.QuoteDate, q.ValidUntil,
           ISNULL(t.Subtotal, 0) + ISNULL(t.VatAmount, 0) AS QuotationTotal,
           i.SalesInvoiceId, i.InvoiceNo, i.AdvancePercent,
           m.InvoiceTotal, m.NetPaid, m.Balance, m.AdvanceRequired,
           CASE WHEN i.SalesInvoiceId IS NULL THEN N'No invoice'
                WHEN m.Balance <= 0 THEN N'Paid'
                WHEN m.NetPaid > 0 THEN N'Partly paid' ELSE N'Unpaid' END AS PaymentStatus,
           CAST(CASE WHEN i.SalesInvoiceId IS NOT NULL AND m.NetPaid >= m.AdvanceRequired THEN 1 ELSE 0 END AS BIT) AS AdvanceMet,
           r.ReleaseType, r.ReleasedDate, ISNULL(r.TrackerId, q.TrackerId) AS TrackerId,
           CAST(CASE WHEN r.SalesReleaseId IS NOT NULL THEN 1 ELSE 0 END AS BIT) AS Released
    FROM dbo.SalesQuotations q
    INNER JOIN dbo.SalesOpportunities s ON s.SalesOpportunityId = q.SalesOpportunityId
    INNER JOIN dbo.Customers c ON c.CustomerId = s.CustomerId
    OUTER APPLY (SELECT SUM(x.Quantity * x.Amount) AS Subtotal,
                        SUM(ROUND(x.Quantity * x.Amount * x.VatPercent / 100.0, 2)) AS VatAmount
                 FROM dbo.SalesQuotationItems x WHERE x.SalesQuotationId = q.SalesQuotationId) t
    LEFT JOIN dbo.SalesInvoices i ON i.SalesOpportunityId = s.SalesOpportunityId AND i.InvoiceStatus = N'Open'
    LEFT JOIN dbo.vw_SalesInvoiceMoney m ON m.SalesInvoiceId = i.SalesInvoiceId
    LEFT JOIN dbo.SalesReleases r ON r.SalesOpportunityId = s.SalesOpportunityId
    WHERE q.QuotationStatus <> N'Revised'
    ORDER BY q.SalesQuotationId DESC;
END
GO

/* ---------- usp_SalesAccounts_GetDetail : 1 invoice, 2 payments, 3 adjustments, 4 release ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_SalesAccounts_GetDetail
    @SalesOpportunityId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT i.SalesInvoiceId, i.InvoiceNo, i.InvoiceDate, i.DueDate, i.SubTotal, i.VatTotal, i.AdvancePercent, i.Notes,
           m.GrossTotal, m.AdjustedDown, m.InvoiceTotal, m.PaidTotal, m.RefundTotal, m.NetPaid, m.Balance, m.AdvanceRequired
    FROM dbo.SalesInvoices i INNER JOIN dbo.vw_SalesInvoiceMoney m ON m.SalesInvoiceId = i.SalesInvoiceId
    WHERE i.SalesOpportunityId = @SalesOpportunityId AND i.InvoiceStatus = N'Open';

    SELECT p.SalesPaymentId, p.SalesInvoiceId, p.PaymentDate, p.Amount, p.PaymentMethodId, pm.MethodName,
           p.Reference, p.ReceiptName, p.Notes, p.CreatedDate
    FROM dbo.SalesPayments p
    INNER JOIN dbo.SalesInvoices i ON i.SalesInvoiceId = p.SalesInvoiceId AND i.InvoiceStatus = N'Open'
    LEFT JOIN dbo.PaymentMethods pm ON pm.PaymentMethodId = p.PaymentMethodId
    WHERE i.SalesOpportunityId = @SalesOpportunityId
    ORDER BY p.PaymentDate, p.SalesPaymentId;

    SELECT a.SalesAdjustmentId, a.SalesInvoiceId, a.Kind, a.Amount, a.Reason, a.Status, a.RequestedDate, a.DecidedDate, a.DecisionNotes
    FROM dbo.SalesPaymentAdjustments a
    INNER JOIN dbo.SalesInvoices i ON i.SalesInvoiceId = a.SalesInvoiceId AND i.InvoiceStatus = N'Open'
    WHERE i.SalesOpportunityId = @SalesOpportunityId
    ORDER BY a.SalesAdjustmentId;

    SELECT r.SalesReleaseId, r.ReleaseType, r.ReleasedDate, r.ExceptionReason, r.ApprovedByEmployeeId,
           e.FullName AS ApprovedByName, r.Evidence, r.TrackerId
    FROM dbo.SalesReleases r LEFT JOIN dbo.Employees e ON e.EmployeeId = r.ApprovedByEmployeeId
    WHERE r.SalesOpportunityId = @SalesOpportunityId;

    SELECT x.SalesQuotationItemId, x.SalesQuotationId, x.ServiceId, x.CategoryName, x.SubCategoryName, x.ServiceName,
           x.Quantity, x.Amount, x.VatPercent,
           ISNULL(lc.ChargeType, N'Service charge') AS ChargeType, lc.VendorCost
    FROM dbo.SalesQuotationItems x
    LEFT JOIN dbo.SalesQuotationLineCharges lc ON lc.SalesQuotationId = x.SalesQuotationId AND lc.ServiceId = x.ServiceId
    WHERE x.SalesQuotationId = (SELECT TOP (1) SalesQuotationId FROM dbo.SalesQuotations
                                WHERE SalesOpportunityId = @SalesOpportunityId AND QuotationStatus <> N'Revised'
                                ORDER BY SalesQuotationId DESC)
    ORDER BY x.CategoryName, x.SubCategoryName, x.ServiceName;
END
GO

/* ---------- usp_SalesAccounts_SetCharges : charge type + vendor cost per line (JSON: serviceId, chargeType, vendorCost) ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_SalesAccounts_SetCharges
    @SalesQuotationId INT,
    @ItemsJson NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Sale INT, @Tracker INT;
    SELECT @Sale = SalesOpportunityId, @Tracker = TrackerId FROM dbo.SalesQuotations WHERE SalesQuotationId = @SalesQuotationId;
    IF @Sale IS NULL THROW 50030, 'The quotation was not found.', 1;
    IF @Tracker IS NOT NULL OR EXISTS (SELECT 1 FROM dbo.SalesReleases WHERE SalesOpportunityId = @Sale)
        THROW 50037, 'The job is already released; charge types can no longer be changed.', 1;

    DECLARE @In TABLE (ServiceId INT NOT NULL PRIMARY KEY, ChargeType NVARCHAR(30) NOT NULL, VendorCost DECIMAL(18,2) NULL);
    INSERT @In (ServiceId, ChargeType, VendorCost)
    SELECT j.serviceId, j.chargeType, j.vendorCost
    FROM OPENJSON(@ItemsJson) WITH (serviceId INT '$.serviceId', chargeType NVARCHAR(30) '$.chargeType', vendorCost DECIMAL(18,2) '$.vendorCost') j
    WHERE j.serviceId IS NOT NULL;

    IF EXISTS (SELECT 1 FROM @In WHERE ChargeType NOT IN (N'Service charge', N'Government fee', N'Service-centre charge'))
        THROW 50038, 'Charge type must be Service charge, Government fee or Service-centre charge.', 1;
    IF EXISTS (SELECT 1 FROM @In WHERE VendorCost < 0)
        THROW 50038, 'Vendor cost cannot be negative.', 1;
    IF EXISTS (SELECT 1 FROM @In i WHERE NOT EXISTS (SELECT 1 FROM dbo.SalesQuotationItems x WHERE x.SalesQuotationId = @SalesQuotationId AND x.ServiceId = i.ServiceId))
        THROW 50038, 'A line does not belong to this quotation.', 1;

    MERGE dbo.SalesQuotationLineCharges AS t
    USING @In AS i ON t.SalesQuotationId = @SalesQuotationId AND t.ServiceId = i.ServiceId
    WHEN MATCHED THEN UPDATE SET ChargeType = i.ChargeType, VendorCost = i.VendorCost
    WHEN NOT MATCHED THEN INSERT (SalesQuotationId, ServiceId, ChargeType, VendorCost) VALUES (@SalesQuotationId, i.ServiceId, i.ChargeType, i.VendorCost);
END
GO

/* ---------- usp_SalesAccounts_CreateInvoice : only from an Approved quotation ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_SalesAccounts_CreateInvoice
    @SalesOpportunityId INT,
    @AdvancePercent DECIMAL(5,2) = 50,
    @DueDate DATE = NULL,
    @Notes NVARCHAR(1000) = NULL,
    @CreatedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @QId INT, @QStatus NVARCHAR(20);
    SELECT TOP (1) @QId = SalesQuotationId, @QStatus = QuotationStatus
    FROM dbo.SalesQuotations WHERE SalesOpportunityId = @SalesOpportunityId AND QuotationStatus <> N'Revised'
    ORDER BY SalesQuotationId DESC;
    IF @QId IS NULL THROW 50030, 'The sale has no quotation.', 1;
    IF @QStatus <> N'Approved' THROW 50031, 'An invoice can be created only after the quotation is Approved.', 1;
    IF EXISTS (SELECT 1 FROM dbo.SalesInvoices WHERE SalesOpportunityId = @SalesOpportunityId AND InvoiceStatus = N'Open')
        THROW 50032, 'This sale already has an invoice.', 1;
    IF @AdvancePercent < 0 OR @AdvancePercent > 100 THROW 50033, 'Advance % must be between 0 and 100.', 1;

    DECLARE @Sub DECIMAL(18,2), @Vat DECIMAL(18,2);
    SELECT @Sub = ISNULL(SUM(Quantity * Amount), 0), @Vat = ISNULL(SUM(ROUND(Quantity * Amount * VatPercent / 100.0, 2)), 0)
    FROM dbo.SalesQuotationItems WHERE SalesQuotationId = @QId;
    IF @Sub + @Vat <= 0 THROW 50033, 'The quotation total is zero.', 1;

    INSERT dbo.SalesInvoices (SalesOpportunityId, SalesQuotationId, DueDate, SubTotal, VatTotal, AdvancePercent, Notes, CreatedBy)
    VALUES (@SalesOpportunityId, @QId, @DueDate, @Sub, @Vat, @AdvancePercent, @Notes, @CreatedBy);
    DECLARE @Id INT = SCOPE_IDENTITY();
    UPDATE dbo.SalesInvoices SET InvoiceNo = N'SIN-' + RIGHT(N'0000' + CAST(@Id AS NVARCHAR(10)), 4) WHERE SalesInvoiceId = @Id;
    SELECT @Id AS SalesInvoiceId;
END
GO

/* ---------- usp_SalesAccounts_AddPayment ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_SalesAccounts_AddPayment
    @SalesInvoiceId INT,
    @PaymentDate DATE,
    @Amount DECIMAL(18,2),
    @PaymentMethodId INT = NULL,
    @Reference NVARCHAR(100) = NULL,
    @ReceiptName NVARCHAR(200) = NULL,
    @Notes NVARCHAR(500) = NULL,
    @CreatedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Balance DECIMAL(18,2);
    SELECT @Balance = Balance FROM dbo.vw_SalesInvoiceMoney WHERE SalesInvoiceId = @SalesInvoiceId;
    IF @Balance IS NULL THROW 50030, 'The invoice was not found.', 1;
    IF @Amount IS NULL OR @Amount <= 0 THROW 50033, 'Enter a payment amount greater than zero.', 1;
    IF @Amount > @Balance THROW 50033, 'The payment is more than the outstanding balance.', 1;
    INSERT dbo.SalesPayments (SalesInvoiceId, PaymentDate, Amount, PaymentMethodId, Reference, ReceiptName, Notes, CreatedBy)
    VALUES (@SalesInvoiceId, ISNULL(@PaymentDate, CONVERT(date, SYSUTCDATETIME())), @Amount, @PaymentMethodId, @Reference, @ReceiptName, @Notes, @CreatedBy);
    SELECT SCOPE_IDENTITY() AS SalesPaymentId;
END
GO

/* A payment can be removed (entered by mistake) only while the job is not released. */
CREATE OR ALTER PROCEDURE dbo.usp_SalesAccounts_DeletePayment
    @SalesPaymentId INT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Sale INT;
    SELECT @Sale = i.SalesOpportunityId FROM dbo.SalesPayments p INNER JOIN dbo.SalesInvoices i ON i.SalesInvoiceId = p.SalesInvoiceId
    WHERE p.SalesPaymentId = @SalesPaymentId;
    IF @Sale IS NULL THROW 50030, 'The payment was not found.', 1;
    IF EXISTS (SELECT 1 FROM dbo.SalesReleases WHERE SalesOpportunityId = @Sale) THROW 50037, 'The job is already released; payments can no longer be removed. Request an adjustment or refund instead.', 1;
    DELETE dbo.SalesPayments WHERE SalesPaymentId = @SalesPaymentId;
END
GO

/* ---------- Refund / adjustment: request then decide ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_SalesAccounts_RequestAdjustment
    @SalesInvoiceId INT,
    @Kind NVARCHAR(12),
    @Amount DECIMAL(18,2),
    @Reason NVARCHAR(500),
    @RequestedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @NetPaid DECIMAL(18,2), @Total DECIMAL(18,2);
    SELECT @NetPaid = NetPaid, @Total = InvoiceTotal FROM dbo.vw_SalesInvoiceMoney WHERE SalesInvoiceId = @SalesInvoiceId;
    IF @Total IS NULL THROW 50030, 'The invoice was not found.', 1;
    IF @Kind NOT IN (N'Refund', N'Adjustment') THROW 50036, 'Kind must be Refund or Adjustment.', 1;
    IF @Amount IS NULL OR @Amount <= 0 THROW 50036, 'Enter an amount greater than zero.', 1;
    IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL THROW 50036, 'A reason is required.', 1;
    IF @Kind = N'Refund' AND @Amount > @NetPaid THROW 50036, 'A refund cannot be more than the amount paid.', 1;
    IF @Kind = N'Adjustment' AND @Amount >= @Total THROW 50036, 'An adjustment must leave a balance above zero.', 1;
    INSERT dbo.SalesPaymentAdjustments (SalesInvoiceId, Kind, Amount, Reason, RequestedBy)
    VALUES (@SalesInvoiceId, @Kind, @Amount, LTRIM(RTRIM(@Reason)), @RequestedBy);
    SELECT SCOPE_IDENTITY() AS SalesAdjustmentId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_SalesAccounts_DecideAdjustment
    @SalesAdjustmentId INT,
    @Approve BIT,
    @Notes NVARCHAR(500) = NULL,
    @DecidedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Status NVARCHAR(12), @Kind NVARCHAR(12), @Amount DECIMAL(18,2), @Inv INT, @NetPaid DECIMAL(18,2), @Total DECIMAL(18,2);
    SELECT @Status = Status, @Kind = Kind, @Amount = Amount, @Inv = SalesInvoiceId FROM dbo.SalesPaymentAdjustments WHERE SalesAdjustmentId = @SalesAdjustmentId;
    IF @Status IS NULL THROW 50036, 'The request was not found.', 1;
    IF @Status <> N'Requested' THROW 50036, 'This request has already been decided.', 1;
    IF @DecidedBy IS NOT NULL AND EXISTS (SELECT 1 FROM dbo.SalesPaymentAdjustments WHERE SalesAdjustmentId = @SalesAdjustmentId AND RequestedBy = @DecidedBy)
        THROW 50036, 'A different person must approve this request.', 1;
    IF @Approve = 1
    BEGIN
        SELECT @NetPaid = NetPaid, @Total = InvoiceTotal FROM dbo.vw_SalesInvoiceMoney WHERE SalesInvoiceId = @Inv;
        IF @Kind = N'Refund' AND @Amount > @NetPaid THROW 50036, 'A refund cannot be more than the amount paid.', 1;
        IF @Kind = N'Adjustment' AND @Amount >= @Total THROW 50036, 'An adjustment must leave a balance above zero.', 1;
    END
    UPDATE dbo.SalesPaymentAdjustments
    SET Status = CASE WHEN @Approve = 1 THEN N'Approved' ELSE N'Rejected' END,
        DecidedBy = @DecidedBy, DecidedDate = SYSUTCDATETIME(), DecisionNotes = @Notes
    WHERE SalesAdjustmentId = @SalesAdjustmentId;
END
GO

/* ---------- usp_SalesAccounts_Release : checks the gate and records it. The API then converts the quotation
   to the renewal tracker (existing procedure) and calls LinkTracker. Safe to repeat. ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_SalesAccounts_Release
    @SalesOpportunityId INT,
    @ReleasedBy INT = NULL,
    @ExceptionReason NVARCHAR(500) = NULL,
    @ApprovedByEmployeeId INT = NULL,
    @Evidence NVARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM dbo.SalesReleases WHERE SalesOpportunityId = @SalesOpportunityId)
    BEGIN
        SELECT r.SalesReleaseId, q.SalesQuotationId FROM dbo.SalesReleases r
        CROSS APPLY (SELECT TOP (1) SalesQuotationId FROM dbo.SalesQuotations WHERE SalesOpportunityId = @SalesOpportunityId AND QuotationStatus = N'Approved' ORDER BY SalesQuotationId DESC) q
        WHERE r.SalesOpportunityId = @SalesOpportunityId;
        RETURN;
    END

    DECLARE @InvId INT, @Paid DECIMAL(18,2), @Adv DECIMAL(18,2), @Bal DECIMAL(18,2), @QId INT;
    SELECT @InvId = SalesInvoiceId, @Paid = NetPaid, @Adv = AdvanceRequired, @Bal = Balance
    FROM dbo.vw_SalesInvoiceMoney WHERE SalesOpportunityId = @SalesOpportunityId;
    IF @InvId IS NULL THROW 50030, 'Create the invoice first.', 1;
    SELECT TOP (1) @QId = SalesQuotationId FROM dbo.SalesQuotations
    WHERE SalesOpportunityId = @SalesOpportunityId AND QuotationStatus = N'Approved' ORDER BY SalesQuotationId DESC;
    IF @QId IS NULL THROW 50031, 'The quotation must be Approved before release.', 1;

    DECLARE @Type NVARCHAR(12);
    IF @Paid >= @Adv AND @Paid > 0 OR (@Adv = 0)
        SET @Type = CASE WHEN @Bal <= 0 THEN N'Full' ELSE N'Advance' END;
    ELSE
    BEGIN
        IF NULLIF(LTRIM(RTRIM(@ExceptionReason)), N'') IS NULL OR @ApprovedByEmployeeId IS NULL OR NULLIF(LTRIM(RTRIM(@Evidence)), N'') IS NULL
            THROW 50034, 'The advance has not been received. Release needs a management exception: reason, approver and evidence.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.Employees WHERE EmployeeId = @ApprovedByEmployeeId)
            THROW 50035, 'The approver was not found.', 1;
        SET @Type = N'Exception';
    END

    INSERT dbo.SalesReleases (SalesOpportunityId, ReleaseType, ReleasedBy, ExceptionReason, ApprovedByEmployeeId, Evidence)
    VALUES (@SalesOpportunityId, @Type, @ReleasedBy,
            CASE WHEN @Type = N'Exception' THEN LTRIM(RTRIM(@ExceptionReason)) END,
            CASE WHEN @Type = N'Exception' THEN @ApprovedByEmployeeId END,
            CASE WHEN @Type = N'Exception' THEN LTRIM(RTRIM(@Evidence)) END);
    SELECT SCOPE_IDENTITY() AS SalesReleaseId, @QId AS SalesQuotationId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_SalesAccounts_LinkTracker
    @SalesOpportunityId INT,
    @TrackerId INT
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE dbo.SalesReleases SET TrackerId = @TrackerId WHERE SalesOpportunityId = @SalesOpportunityId;
END
GO

/* ---------- Menu: Accounts under Leads & Sales (same columns as the Sales Pipeline menu script) ---------- */
IF OBJECT_ID(N'dbo.MenuItems', N'U') IS NOT NULL
BEGIN
    DECLARE @App NVARCHAR(30), @Parent INT;
    SELECT TOP (1) @App = ApplicationCode FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'sales' ORDER BY MenuItemId;
    SELECT @Parent = MenuItemId FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'leads-sales';
    IF @Parent IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.MenuItems WHERE LOWER(MenuKey) = N'sales-accounts')
        INSERT dbo.MenuItems (MenuKey, DisplayName, Icon, RoleRestriction, IsActive, MenuGroup, Route, DisplayOrder, ApplicationCode, IsSystemMenu, ParentMenuItemId, CreatedDate)
        VALUES (N'sales-accounts', N'Accounts', N'account_balance_wallet', NULL, 1, N'Leads & Sales', N'/sales-accounts', 2, ISNULL(@App, N'TRACKER'), 0, @Parent, SYSUTCDATETIME());
END
GO
IF OBJECT_ID(N'dbo.RolePermissions', N'U') IS NOT NULL
    INSERT dbo.RolePermissions (RoleId, MenuKey, CanView, CanAdd, CanEdit, CanDelete, CanImport, CanExport)
    SELECT rp.RoleId, N'sales-accounts', rp.CanView, rp.CanAdd, rp.CanEdit, rp.CanDelete, 0, rp.CanExport
    FROM dbo.RolePermissions rp
    WHERE LOWER(rp.MenuKey) = N'sale-quotations'
      AND NOT EXISTS (SELECT 1 FROM dbo.RolePermissions x WHERE x.RoleId = rp.RoleId AND LOWER(x.MenuKey) = N'sales-accounts');
GO
RAISERROR(N'Accounts (invoices, payments, release) installed.', 10, 1) WITH NOWAIT;
GO
