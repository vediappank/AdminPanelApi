/* 044 Invoice on first payment
   - A payment no longer needs an invoice first (setting Payments.RequireInvoiceSent is no longer read).
   - The first payment registered on an Accepted quotation creates the quotation's invoice in the same transaction:
     same numbering (BP-INV-n) and totals as usp_Invoices_CreateFromQuotation, invoice date = payment date.
     Later payments use that invoice. An invoice created by hand before any payment is kept as it is.
   - The result adds InvoiceId, InvoiceNumber and InvoiceCreated (1 when this payment created the invoice).
   Every payment keeps its own receipt (GET /api/payments/{id}/receipt).
   Safe to run more than once. */
SET NOCOUNT ON; SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE [dbo].[usp_Payments_CreateFromQuotation]
    @QuotationId INT,
    @PaymentDate DATE,
    @PaymentAmount DECIMAL(18,2),
    @PaymentMethodId INT,
    @TransactionReference NVARCHAR(150) = NULL,
    @Notes NVARCHAR(1000) = NULL,
    @CreatedBy INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRANSACTION;

    DECLARE @TrackerId INT, @CustomerId INT, @CustomerCode NVARCHAR(50), @QuotationStatus NVARCHAR(30);
    DECLARE @GrandTotal DECIMAL(18,2), @VatTotal DECIMAL(18,2), @Paid DECIMAL(18,2), @Balance DECIMAL(18,2);

    SELECT @TrackerId=q.TrackerId, @CustomerCode=q.CustomerCode, @QuotationStatus=q.QuotationStatus,
           @CustomerId=t.CustomerId
    FROM dbo.Quotations q
    INNER JOIN dbo.Trackers t ON t.TrackerId=q.TrackerId
    WHERE q.QuotationId=@QuotationId;

    IF @TrackerId IS NULL THROW 50021, 'Quotation was not found.', 1;
    IF UPPER(LTRIM(RTRIM(ISNULL(@QuotationStatus,N'')))) <> N'ACCEPTED'
        THROW 50022, 'Only an Accepted quotation can be converted to payment.', 1;
    IF @PaymentAmount IS NULL OR @PaymentAmount <= 0
        THROW 50023, 'Payment amount must be greater than zero.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.PaymentMethods WHERE PaymentMethodId=@PaymentMethodId AND IsActive=1)
        THROW 50024, 'Selected payment method is not active.', 1;

    SELECT @GrandTotal = ISNULL(SUM((ISNULL(Amount,0)+ISNULL(VAT,0)) * ISNULL(Quantity,1)),0),
           @VatTotal   = ISNULL(SUM(ISNULL(VAT,0) * ISNULL(Quantity,1)),0)
    FROM dbo.QuotationItems WHERE QuotationId=@QuotationId;
    SELECT @Paid = ISNULL(SUM(PaymentAmount),0) FROM dbo.Payments WITH (UPDLOCK,HOLDLOCK) WHERE QuotationId=@QuotationId;
    SET @Balance = @GrandTotal - @Paid;

    IF @GrandTotal <= 0 THROW 50025, 'Quotation has no payable amount.', 1;
    IF @Balance <= 0 THROW 50026, 'This quotation is already fully paid.', 1;
    IF @PaymentAmount > @Balance THROW 50027, 'Payment amount cannot exceed the outstanding balance.', 1;

    -- the first payment creates the invoice
    DECLARE @InvoiceId INT, @InvoiceNumber NVARCHAR(30), @InvoiceCreated BIT = 0;
    SELECT TOP (1) @InvoiceId = InvoiceId, @InvoiceNumber = InvoiceNumber
    FROM dbo.Invoices WITH (UPDLOCK,HOLDLOCK) WHERE QuotationId=@QuotationId ORDER BY InvoiceId;
    IF @InvoiceId IS NULL
    BEGIN
        DECLARE @InvNo INT = NEXT VALUE FOR dbo.InvoiceNumberSequence;
        SET @InvoiceNumber = CONCAT(N'BP-INV-', @InvNo);
        INSERT dbo.Invoices (InvoiceNumber, TrackerId, QuotationId, CustomerCode, InvoiceDate, DueDate, NetAmount, VatAmount, GrandTotal, Notes, CreatedBy)
        VALUES (@InvoiceNumber, @TrackerId, @QuotationId, @CustomerCode, ISNULL(@PaymentDate, CAST(SYSUTCDATETIME() AS DATE)), NULL,
                @GrandTotal - @VatTotal, @VatTotal, @GrandTotal, NULL, @CreatedBy);
        SET @InvoiceId = CONVERT(INT, SCOPE_IDENTITY());
        SET @InvoiceCreated = 1;
    END

    DECLARE @NewId INT = NEXT VALUE FOR dbo.PaymentNumberSequence;
    DECLARE @PaymentNumber NVARCHAR(50) = CONCAT(N'BP-PAY-', @NewId);
    DECLARE @NewStatus NVARCHAR(20) = CASE WHEN @PaymentAmount = @Balance THEN N'Paid' ELSE N'Partial' END;

    INSERT dbo.Payments
    (PaymentNumber,TrackerId,QuotationId,CustomerId,CustomerCode,PaymentDate,AmountDue,PaymentAmount,PaymentMethodId,TransactionReference,PaymentStatus,Notes,CreatedBy,CreatedDate)
    VALUES
    (@PaymentNumber,@TrackerId,@QuotationId,@CustomerId,@CustomerCode,@PaymentDate,@Balance,@PaymentAmount,@PaymentMethodId,NULLIF(LTRIM(RTRIM(@TransactionReference)),N''),@NewStatus,@Notes,@CreatedBy,SYSUTCDATETIME());
    DECLARE @PaymentId INT = CONVERT(INT, SCOPE_IDENTITY());

    SELECT
        p.PaymentId, p.PaymentNumber, p.TrackerId, p.QuotationId, p.CustomerId, p.CustomerCode,
        p.PaymentDate, p.AmountDue, p.PaymentAmount, p.PaymentMethodId,
        pm.MethodName AS PaymentMethodName, p.TransactionReference, p.PaymentStatus, p.Notes,
        p.CreatedBy, p.CreatedDate, p.ModifiedBy, p.ModifiedDate,
        CONCAT(N'BP-QT-', p.QuotationId) AS QuotationNumber,
        t.CustomerName,
        @GrandTotal AS GrandTotal,
        (@Paid + @PaymentAmount) AS TotalPaid,
        CASE WHEN @GrandTotal - (@Paid + @PaymentAmount) < 0 THEN 0 ELSE @GrandTotal - (@Paid + @PaymentAmount) END AS BalanceAmount,
        @InvoiceId AS InvoiceId, @InvoiceNumber AS InvoiceNumber, @InvoiceCreated AS InvoiceCreated
    FROM dbo.Payments p
    INNER JOIN dbo.PaymentMethods pm ON pm.PaymentMethodId = p.PaymentMethodId
    INNER JOIN dbo.Trackers t ON t.TrackerId = p.TrackerId
    WHERE p.PaymentId = @PaymentId;

    COMMIT TRANSACTION;
END;
GO
