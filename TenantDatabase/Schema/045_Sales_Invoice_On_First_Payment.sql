/* 045 Sales Accounts: invoice on first payment
   - usp_SalesAccounts_RecordPayment records a payment on a sale. When the sale has no open invoice yet, the same
     transaction creates it first (same rules and numbering as usp_SalesAccounts_CreateInvoice: the quotation must be
     Approved, total > 0; invoice date = payment date; advance % as given, 50 when not given).
   - Returns SalesPaymentId, SalesInvoiceId, InvoiceNo, InvoiceCreated and the balance after the payment.
   - usp_SalesAccounts_GetPaymentReceipt: what the receipt PDF of one sale payment shows.
   Safe to run more than once. */
SET NOCOUNT ON; SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.usp_SalesAccounts_RecordPayment
    @SalesOpportunityId INT,
    @PaymentDate DATE = NULL,
    @Amount DECIMAL(18,2),
    @PaymentMethodId INT = NULL,
    @Reference NVARCHAR(100) = NULL,
    @ReceiptName NVARCHAR(200) = NULL,
    @Notes NVARCHAR(500) = NULL,
    @AdvancePercent DECIMAL(5,2) = NULL,
    @CreatedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @PaymentDate = ISNULL(@PaymentDate, CONVERT(date, SYSUTCDATETIME()));
    IF @Amount IS NULL OR @Amount <= 0 THROW 50033, 'Enter a payment amount greater than zero.', 1;

    BEGIN TRANSACTION;
    DECLARE @InvoiceId INT, @InvoiceCreated BIT = 0;
    SELECT @InvoiceId = SalesInvoiceId FROM dbo.SalesInvoices WITH (UPDLOCK, HOLDLOCK)
    WHERE SalesOpportunityId = @SalesOpportunityId AND InvoiceStatus = N'Open';

    IF @InvoiceId IS NULL
    BEGIN
        DECLARE @QId INT, @QStatus NVARCHAR(20), @Adv DECIMAL(5,2) = ISNULL(@AdvancePercent, 50);
        SELECT TOP (1) @QId = SalesQuotationId, @QStatus = QuotationStatus
        FROM dbo.SalesQuotations WHERE SalesOpportunityId = @SalesOpportunityId AND QuotationStatus <> N'Revised'
        ORDER BY SalesQuotationId DESC;
        IF @QId IS NULL THROW 50030, 'The sale has no quotation.', 1;
        IF @QStatus <> N'Approved' THROW 50031, 'A payment can be recorded only after the quotation is Approved.', 1;
        IF @Adv < 0 OR @Adv > 100 THROW 50033, 'Advance % must be between 0 and 100.', 1;

        DECLARE @Sub DECIMAL(18,2), @Vat DECIMAL(18,2);
        SELECT @Sub = ISNULL(SUM(Quantity * Amount), 0), @Vat = ISNULL(SUM(ROUND(Quantity * Amount * VatPercent / 100.0, 2)), 0)
        FROM dbo.SalesQuotationItems WHERE SalesQuotationId = @QId;
        IF @Sub + @Vat <= 0 THROW 50033, 'The quotation total is zero.', 1;

        INSERT dbo.SalesInvoices (SalesOpportunityId, SalesQuotationId, InvoiceDate, DueDate, SubTotal, VatTotal, AdvancePercent, Notes, CreatedBy)
        VALUES (@SalesOpportunityId, @QId, @PaymentDate, NULL, @Sub, @Vat, @Adv, NULL, @CreatedBy);
        SET @InvoiceId = SCOPE_IDENTITY();
        UPDATE dbo.SalesInvoices SET InvoiceNo = N'SIN-' + RIGHT(N'0000' + CAST(@InvoiceId AS NVARCHAR(10)), 4) WHERE SalesInvoiceId = @InvoiceId;
        SET @InvoiceCreated = 1;
    END

    DECLARE @Balance DECIMAL(18,2);
    SELECT @Balance = Balance FROM dbo.vw_SalesInvoiceMoney WHERE SalesInvoiceId = @InvoiceId;
    IF @Amount > @Balance THROW 50033, 'The payment is more than the outstanding balance.', 1;

    INSERT dbo.SalesPayments (SalesInvoiceId, PaymentDate, Amount, PaymentMethodId, Reference, ReceiptName, Notes, CreatedBy)
    VALUES (@InvoiceId, @PaymentDate, @Amount, @PaymentMethodId, NULLIF(LTRIM(RTRIM(@Reference)), N''), @ReceiptName, @Notes, @CreatedBy);
    DECLARE @PaymentId INT = SCOPE_IDENTITY();

    SELECT @PaymentId AS SalesPaymentId, i.SalesInvoiceId, i.InvoiceNo, @InvoiceCreated AS InvoiceCreated,
           m.InvoiceTotal, m.NetPaid, m.Balance
    FROM dbo.SalesInvoices i INNER JOIN dbo.vw_SalesInvoiceMoney m ON m.SalesInvoiceId = i.SalesInvoiceId
    WHERE i.SalesInvoiceId = @InvoiceId;
    COMMIT TRANSACTION;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_SalesAccounts_GetPaymentReceipt
    @SalesPaymentId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT p.SalesPaymentId, p.PaymentDate, p.Amount, p.Reference, p.Notes, pm.MethodName,
           i.InvoiceNo, q.QuoteNo, s.SalesCode, c.CustomerName, c.CustomerCode,
           m.InvoiceTotal,
           (SELECT ISNULL(SUM(x.Amount), 0) FROM dbo.SalesPayments x
            WHERE x.SalesInvoiceId = p.SalesInvoiceId
              AND (x.PaymentDate < p.PaymentDate OR (x.PaymentDate = p.PaymentDate AND x.SalesPaymentId <= p.SalesPaymentId))) AS PaidToDate
    FROM dbo.SalesPayments p
    INNER JOIN dbo.SalesInvoices i ON i.SalesInvoiceId = p.SalesInvoiceId
    INNER JOIN dbo.SalesOpportunities s ON s.SalesOpportunityId = i.SalesOpportunityId
    INNER JOIN dbo.Customers c ON c.CustomerId = s.CustomerId
    LEFT JOIN dbo.SalesQuotations q ON q.SalesQuotationId = i.SalesQuotationId
    LEFT JOIN dbo.PaymentMethods pm ON pm.PaymentMethodId = p.PaymentMethodId
    LEFT JOIN dbo.vw_SalesInvoiceMoney m ON m.SalesInvoiceId = i.SalesInvoiceId
    WHERE p.SalesPaymentId = @SalesPaymentId;
END
GO
