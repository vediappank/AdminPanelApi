/*
  Tracker vendor work: assign a vendor to a service line of a tracker, with the vendor cost, an advance and any number of payments.
  Run AFTER: 2026-11-17_employee_vendor_masters.sql (Vendors, VendorServices).
  Then re-run 2026-12-02_dashboards.sql so the management dashboard picks up the vendor lines (safe to run twice).
  Safe to run more than once.
*/
SET NOCOUNT ON;
GO

IF OBJECT_ID(N'dbo.TrackerVendorWork', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.TrackerVendorWork
    (
        TrackerVendorWorkId  INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_TrackerVendorWork PRIMARY KEY,
        TrackerId            INT            NOT NULL,
        TrackerServiceSpecId INT            NOT NULL,           /* the service line of the tracker this vendor works on */
        ServiceId            INT            NULL,
        VendorId             INT            NOT NULL,
        Cost                 DECIMAL(12,2)  NOT NULL CONSTRAINT DF_TVW_Cost DEFAULT (0),          /* what the vendor charges us */
        AdvanceAmount        DECIMAL(12,2)  NOT NULL CONSTRAINT DF_TVW_Adv DEFAULT (0),           /* advance agreed with the vendor */
        AdvancePaid          BIT            NOT NULL CONSTRAINT DF_TVW_AdvPaid DEFAULT (0),
        AdvancePaidDate      DATE           NULL,
        PaidAmount           DECIMAL(12,2)  NOT NULL CONSTRAINT DF_TVW_Paid DEFAULT (0),          /* old single-payment field: moved to TrackerVendorPayments */
        VendorStatus         NVARCHAR(30)   NOT NULL CONSTRAINT DF_TVW_Status DEFAULT (N'Assigned'),
        Notes                NVARCHAR(500)  NULL,
        CreatedBy            INT            NULL,
        CreatedDate          DATETIME2(7)   NOT NULL CONSTRAINT DF_TVW_Created DEFAULT (SYSUTCDATETIME()),
        ModifiedBy           INT            NULL,
        ModifiedDate         DATETIME2(7)   NULL,
        CONSTRAINT FK_TVW_Tracker FOREIGN KEY (TrackerId) REFERENCES dbo.Trackers (TrackerId),
        CONSTRAINT FK_TVW_Spec    FOREIGN KEY (TrackerServiceSpecId) REFERENCES dbo.TrackerServiceSpecs (TrackerServiceSpecId),
        CONSTRAINT FK_TVW_Vendor  FOREIGN KEY (VendorId) REFERENCES dbo.Vendors (VendorId),
        CONSTRAINT CK_TVW_Status  CHECK (VendorStatus IN (N'Assigned', N'In progress', N'Completed', N'Cancelled')),
        CONSTRAINT CK_TVW_Amounts CHECK (Cost >= 0 AND AdvanceAmount >= 0 AND PaidAmount >= 0)
    );
    CREATE INDEX IX_TVW_Tracker ON dbo.TrackerVendorWork (TrackerId);
    CREATE INDEX IX_TVW_Vendor  ON dbo.TrackerVendorWork (VendorId);
    CREATE INDEX IX_TVW_Spec    ON dbo.TrackerVendorWork (TrackerServiceSpecId);
    RAISERROR(N'CREATED dbo.TrackerVendorWork', 10, 1) WITH NOWAIT;
END
GO

/* ---------- payments made to the vendor for one vendor line (as many as needed) ---------- */
IF OBJECT_ID(N'dbo.TrackerVendorPayments', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.TrackerVendorPayments
    (
        TrackerVendorPaymentId INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_TrackerVendorPayments PRIMARY KEY,
        TrackerVendorWorkId    INT            NOT NULL,
        PaidDate               DATE           NOT NULL,
        Amount                 DECIMAL(12,2)  NOT NULL,
        PaymentMode            NVARCHAR(30)   NOT NULL CONSTRAINT DF_TVP_Mode DEFAULT (N'Bank transfer'),
        Reference              NVARCHAR(100)  NULL,
        Notes                  NVARCHAR(300)  NULL,
        CreatedBy              INT            NULL,
        CreatedDate            DATETIME2(7)   NOT NULL CONSTRAINT DF_TVP_Created DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT FK_TVP_Work FOREIGN KEY (TrackerVendorWorkId) REFERENCES dbo.TrackerVendorWork (TrackerVendorWorkId) ON DELETE CASCADE,
        CONSTRAINT CK_TVP_Amount CHECK (Amount > 0)
    );
    CREATE INDEX IX_TVP_Work ON dbo.TrackerVendorPayments (TrackerVendorWorkId);
    /* an earlier single "other payments made" amount becomes the first payment */
    INSERT dbo.TrackerVendorPayments (TrackerVendorWorkId, PaidDate, Amount, PaymentMode, Notes)
    SELECT TrackerVendorWorkId, CONVERT(DATE, ISNULL(ModifiedDate, CreatedDate)), PaidAmount, N'Bank transfer', N'Earlier payment'
    FROM dbo.TrackerVendorWork WHERE PaidAmount > 0;
    UPDATE dbo.TrackerVendorWork SET PaidAmount = 0 WHERE PaidAmount > 0;
    RAISERROR(N'CREATED dbo.TrackerVendorPayments', 10, 1) WITH NOWAIT;
END
GO

/* ---------- vendors that offer one service, with the agreed charge ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_TrackerVendorWork_VendorsForService
    @ServiceId   INT = NULL,
    @ServiceName NVARCHAR(150) = NULL      /* fallback: a service line typed by hand, or linked to another master row with the same name */
AS
BEGIN
    SET NOCOUNT ON;
    SET @ServiceName = NULLIF(LTRIM(RTRIM(@ServiceName)), N'');
    SELECT v.VendorId AS vendorId, v.VendorName AS vendorName, MIN(vs.AgreedCharge) AS agreedCharge
    FROM dbo.VendorServices vs
    INNER JOIN dbo.Vendors v ON v.VendorId = vs.VendorId
    INNER JOIN dbo.Services sv ON sv.ServiceId = vs.ServiceId
    WHERE v.IsActive = 1
      AND ((@ServiceId IS NOT NULL AND @ServiceId > 0 AND vs.ServiceId = @ServiceId)
           OR (@ServiceName IS NOT NULL AND sv.ServiceName = @ServiceName))
    GROUP BY v.VendorId, v.VendorName
    ORDER BY v.VendorName;
END
GO

/* ---------- the vendor lines of one tracker, each with its payments (JSON) and unpaid balance ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_TrackerVendorWork_GetByTracker
    @TrackerId INT
AS
BEGIN
    SET NOCOUNT ON;
    SELECT w.TrackerVendorWorkId AS trackerVendorWorkId, w.TrackerId AS trackerId, w.TrackerServiceSpecId AS trackerServiceSpecId,
           s.ServiceName AS serviceName, w.ServiceId AS serviceId, w.VendorId AS vendorId, v.VendorName AS vendorName,
           w.Cost AS cost, w.AdvanceAmount AS advanceAmount, w.AdvancePaid AS advancePaid,
           CONVERT(VARCHAR(10), w.AdvancePaidDate, 23) AS advancePaidDate,
           p.Paid AS paidAmount,
           w.VendorStatus AS vendorStatus, w.Notes AS notes,
           CASE WHEN w.VendorStatus = N'Cancelled' THEN CONVERT(DECIMAL(12,2), 0)
                ELSE w.Cost - (CASE WHEN w.AdvancePaid = 1 THEN w.AdvanceAmount ELSE 0 END) - p.Paid END AS balance,
           (SELECT x.TrackerVendorPaymentId AS paymentId, CONVERT(VARCHAR(10), x.PaidDate, 23) AS paidDate, x.Amount AS amount,
                   x.PaymentMode AS paymentMode, x.Reference AS reference, x.Notes AS notes
            FROM dbo.TrackerVendorPayments x WHERE x.TrackerVendorWorkId = w.TrackerVendorWorkId
            ORDER BY x.PaidDate, x.TrackerVendorPaymentId FOR JSON PATH) AS payments
    FROM dbo.TrackerVendorWork w
    INNER JOIN dbo.TrackerServiceSpecs s ON s.TrackerServiceSpecId = w.TrackerServiceSpecId
    INNER JOIN dbo.Vendors v ON v.VendorId = w.VendorId
    CROSS APPLY (SELECT CONVERT(DECIMAL(12,2), ISNULL(SUM(x.Amount), 0)) AS Paid FROM dbo.TrackerVendorPayments x WHERE x.TrackerVendorWorkId = w.TrackerVendorWorkId) p
    WHERE w.TrackerId = @TrackerId
    ORDER BY w.TrackerVendorWorkId;
END
GO

/* ---------- add or change one vendor line (payments are added separately) ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_TrackerVendorWork_Save
    @TrackerVendorWorkId INT = NULL,
    @TrackerId           INT,
    @TrackerServiceSpecId INT,
    @VendorId            INT,
    @Cost                DECIMAL(12,2),
    @AdvanceAmount       DECIMAL(12,2) = 0,
    @AdvancePaid         BIT = 0,
    @AdvancePaidDate     DATE = NULL,
    @PaidAmount          DECIMAL(12,2) = 0,     /* kept for older callers; ignored - use usp_TrackerVendorWork_AddPayment */
    @VendorStatus        NVARCHAR(30) = N'Assigned',
    @Notes               NVARCHAR(500) = NULL,
    @UserId              INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ServiceId INT, @Paid DECIMAL(12,2) = 0;
    SELECT @ServiceId = ServiceId FROM dbo.TrackerServiceSpecs WHERE TrackerServiceSpecId = @TrackerServiceSpecId AND TrackerId = @TrackerId;
    IF @@ROWCOUNT = 0 THROW 50101, 'This service line does not belong to the tracker.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.Vendors WHERE VendorId = @VendorId AND IsActive = 1) THROW 50102, 'Choose an active vendor.', 1;
    IF @VendorStatus NOT IN (N'Assigned', N'In progress', N'Completed', N'Cancelled') THROW 50103, 'Unknown vendor status.', 1;
    IF @Cost IS NULL OR @Cost < 0 OR ISNULL(@AdvanceAmount, 0) < 0 THROW 50104, 'Amounts cannot be negative.', 1;
    SET @AdvanceAmount = ISNULL(@AdvanceAmount, 0);
    IF @AdvanceAmount > @Cost THROW 50105, 'The advance cannot be more than the vendor cost.', 1;
    IF @TrackerVendorWorkId IS NOT NULL SELECT @Paid = ISNULL(SUM(Amount), 0) FROM dbo.TrackerVendorPayments WHERE TrackerVendorWorkId = @TrackerVendorWorkId;
    IF (CASE WHEN @AdvancePaid = 1 THEN @AdvanceAmount ELSE 0 END) + @Paid > @Cost THROW 50106, 'Payments to the vendor cannot be more than the vendor cost.', 1;
    IF @AdvancePaid = 1 AND @AdvancePaidDate IS NULL SET @AdvancePaidDate = CONVERT(DATE, GETDATE());
    IF @AdvancePaid = 0 SET @AdvancePaidDate = NULL;
    IF @TrackerVendorWorkId IS NULL AND EXISTS (SELECT 1 FROM dbo.TrackerVendorWork WHERE TrackerId = @TrackerId AND TrackerServiceSpecId = @TrackerServiceSpecId AND VendorId = @VendorId AND VendorStatus <> N'Cancelled')
        THROW 50108, 'This vendor is already assigned to this service. Edit the existing line instead of adding it again.', 1;

    IF @TrackerVendorWorkId IS NULL
    BEGIN
        INSERT dbo.TrackerVendorWork (TrackerId, TrackerServiceSpecId, ServiceId, VendorId, Cost, AdvanceAmount, AdvancePaid, AdvancePaidDate, PaidAmount, VendorStatus, Notes, CreatedBy)
        VALUES (@TrackerId, @TrackerServiceSpecId, @ServiceId, @VendorId, @Cost, @AdvanceAmount, @AdvancePaid, @AdvancePaidDate, 0, @VendorStatus, NULLIF(LTRIM(RTRIM(@Notes)), N''), @UserId);
        SET @TrackerVendorWorkId = SCOPE_IDENTITY();
    END
    ELSE
    BEGIN
        UPDATE dbo.TrackerVendorWork
        SET TrackerServiceSpecId = @TrackerServiceSpecId, ServiceId = @ServiceId, VendorId = @VendorId, Cost = @Cost, AdvanceAmount = @AdvanceAmount,
            AdvancePaid = @AdvancePaid, AdvancePaidDate = @AdvancePaidDate, VendorStatus = @VendorStatus,
            Notes = NULLIF(LTRIM(RTRIM(@Notes)), N''), ModifiedBy = @UserId, ModifiedDate = SYSUTCDATETIME()
        WHERE TrackerVendorWorkId = @TrackerVendorWorkId AND TrackerId = @TrackerId;
        IF @@ROWCOUNT = 0 THROW 50107, 'This vendor line no longer exists.', 1;
    END
    SELECT @TrackerVendorWorkId AS trackerVendorWorkId;
END
GO

/* ---------- payments to the vendor: as many as needed, the total can never pass the vendor cost ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_TrackerVendorWork_AddPayment
    @TrackerVendorWorkId INT,
    @PaidDate            DATE = NULL,
    @Amount              DECIMAL(12,2),
    @PaymentMode         NVARCHAR(30) = N'Bank transfer',
    @Reference           NVARCHAR(100) = NULL,
    @Notes               NVARCHAR(300) = NULL,
    @UserId              INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Cost DECIMAL(12,2), @Adv DECIMAL(12,2), @Paid DECIMAL(12,2), @Status NVARCHAR(30);
    SELECT @Cost = Cost, @Adv = CASE WHEN AdvancePaid = 1 THEN AdvanceAmount ELSE 0 END, @Status = VendorStatus
    FROM dbo.TrackerVendorWork WHERE TrackerVendorWorkId = @TrackerVendorWorkId;
    IF @Cost IS NULL THROW 50107, 'This vendor line no longer exists.', 1;
    IF @Status = N'Cancelled' THROW 50109, 'This vendor line is cancelled. Change its status before recording a payment.', 1;
    IF @Amount IS NULL OR @Amount <= 0 THROW 50110, 'Enter the amount paid.', 1;
    SELECT @Paid = ISNULL(SUM(Amount), 0) FROM dbo.TrackerVendorPayments WHERE TrackerVendorWorkId = @TrackerVendorWorkId;
    IF @Adv + @Paid + @Amount > @Cost THROW 50106, 'Payments to the vendor cannot be more than the vendor cost.', 1;
    INSERT dbo.TrackerVendorPayments (TrackerVendorWorkId, PaidDate, Amount, PaymentMode, Reference, Notes, CreatedBy)
    VALUES (@TrackerVendorWorkId, ISNULL(@PaidDate, CONVERT(DATE, GETDATE())), @Amount, ISNULL(NULLIF(LTRIM(RTRIM(@PaymentMode)), N''), N'Bank transfer'),
            NULLIF(LTRIM(RTRIM(@Reference)), N''), NULLIF(LTRIM(RTRIM(@Notes)), N''), @UserId);
    SELECT SCOPE_IDENTITY() AS trackerVendorPaymentId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_TrackerVendorWork_DeletePayment
    @TrackerVendorPaymentId INT
AS
BEGIN
    SET NOCOUNT ON;
    DELETE FROM dbo.TrackerVendorPayments WHERE TrackerVendorPaymentId = @TrackerVendorPaymentId;
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_TrackerVendorWork_Delete
    @TrackerVendorWorkId INT
AS
BEGIN
    SET NOCOUNT ON;
    DELETE FROM dbo.TrackerVendorWork WHERE TrackerVendorWorkId = @TrackerVendorWorkId;   /* its payments go with it */
END
GO

/* ---------- dashboard feed: one JSON array, same shape the management dashboard reads ---------- */
CREATE OR ALTER PROCEDURE dbo.usp_TrackerVendorWork_DashboardJson
    @Json NVARCHAR(MAX) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET @Json = (
        SELECT CONCAT(N'#', w.TrackerId) AS tracker, t.CustomerName AS customer, s.ServiceName AS service, v.VendorName AS vendor,
               w.Cost AS cost, w.AdvanceAmount AS adv, w.AdvanceAmount AS advance, w.AdvancePaid AS advPaid, w.VendorStatus AS [status],
               x.Balance AS balance,
               CASE WHEN w.VendorStatus = N'Cancelled' THEN NULL
                    WHEN w.VendorStatus = N'Completed' AND x.Balance > 0 THEN N'Balance unpaid'
                    WHEN w.AdvanceAmount > 0 AND w.AdvancePaid = 0 THEN N'Advance due'
                    WHEN w.Cost > s.Amount * s.[Count] THEN N'Cost above customer price' END AS flag
        FROM dbo.TrackerVendorWork w
        INNER JOIN dbo.TrackerServiceSpecs s ON s.TrackerServiceSpecId = w.TrackerServiceSpecId
        INNER JOIN dbo.Vendors v ON v.VendorId = w.VendorId
        INNER JOIN dbo.vw_BP_Tracker t ON t.TrackerId = w.TrackerId
        CROSS APPLY (SELECT CONVERT(DECIMAL(12,2), ISNULL(SUM(p.Amount), 0)) AS Paid FROM dbo.TrackerVendorPayments p WHERE p.TrackerVendorWorkId = w.TrackerVendorWorkId) pd
        CROSS APPLY (SELECT CASE WHEN w.VendorStatus = N'Cancelled' THEN CONVERT(DECIMAL(12,2), 0)
                                 ELSE w.Cost - (CASE WHEN w.AdvancePaid = 1 THEN w.AdvanceAmount ELSE 0 END) - pd.Paid END AS Balance) x
        ORDER BY w.TrackerVendorWorkId DESC
        FOR JSON PATH);
END
GO
PRINT 'Tracker vendor work installed.';
GO
