/* 043 Sub-companies, departments and contract companies (Phase 3c)
   - CustomerProfiles.ParentCustomerId: a sub-company is a normal customer linked to its parent company (one level).
     Deleting a customer clears the link on its sub-companies.
   - CustomerProfiles.ContractType (None / Annual) and ContractDiscountPercent: contract companies. A sub-company without
     its own contract uses its parent's.
   - CustomerContacts.Department: department of a customer employee.
   - Services.IsContractService: "Annual contract service". A customer is under contract until the latest invoice for a
     quotation with such a service + the service's validity (sub category ValidityMonths, 12 when empty).
   - Contract discount tracking: QuotationItems.ListAmount keeps the price before the discount; Quotations keeps the %,
     who applied it and when. Amount / VAT / TaxableValue stay the charged values that every total, invoice and payment reads.
   - vw_CustomerContractStatus and usp_Reports_ContractDiscounts (report "contract-discounts").
   Safe to run more than once. */
SET NOCOUNT ON; SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON;

IF COL_LENGTH('dbo.CustomerProfiles', 'ParentCustomerId') IS NULL ALTER TABLE dbo.CustomerProfiles ADD ParentCustomerId int NULL;
IF COL_LENGTH('dbo.CustomerProfiles', 'ContractType') IS NULL
    ALTER TABLE dbo.CustomerProfiles ADD ContractType nvarchar(10) NOT NULL
        CONSTRAINT DF_CustomerProfiles_ContractType DEFAULT (N'None') WITH VALUES;
IF COL_LENGTH('dbo.CustomerProfiles', 'ContractDiscountPercent') IS NULL ALTER TABLE dbo.CustomerProfiles ADD ContractDiscountPercent decimal(5,2) NULL;
IF COL_LENGTH('dbo.CustomerContacts', 'Department') IS NULL ALTER TABLE dbo.CustomerContacts ADD Department nvarchar(100) NULL;
IF COL_LENGTH('dbo.Services', 'IsContractService') IS NULL
    ALTER TABLE dbo.Services ADD IsContractService bit NOT NULL
        CONSTRAINT DF_Services_IsContractService DEFAULT (0) WITH VALUES;
IF COL_LENGTH('dbo.QuotationItems', 'ListAmount') IS NULL ALTER TABLE dbo.QuotationItems ADD ListAmount decimal(18,2) NULL;
IF COL_LENGTH('dbo.QuotationItems', 'ListVAT') IS NULL ALTER TABLE dbo.QuotationItems ADD ListVAT decimal(18,2) NULL;
IF COL_LENGTH('dbo.Quotations', 'ContractDiscountPercent') IS NULL ALTER TABLE dbo.Quotations ADD ContractDiscountPercent decimal(5,2) NULL;
IF COL_LENGTH('dbo.Quotations', 'ContractDiscountBy') IS NULL ALTER TABLE dbo.Quotations ADD ContractDiscountBy int NULL;
IF COL_LENGTH('dbo.Quotations', 'ContractDiscountAt') IS NULL ALTER TABLE dbo.Quotations ADD ContractDiscountAt datetime2(0) NULL;
GO

IF OBJECT_ID('dbo.CK_CustomerProfiles_ContractType', 'C') IS NULL
    EXEC(N'ALTER TABLE dbo.CustomerProfiles ADD CONSTRAINT CK_CustomerProfiles_ContractType CHECK (ContractType IN (N''None'', N''Annual''))');
IF OBJECT_ID('dbo.CK_CustomerProfiles_ContractDiscount', 'C') IS NULL
    EXEC(N'ALTER TABLE dbo.CustomerProfiles ADD CONSTRAINT CK_CustomerProfiles_ContractDiscount CHECK (ContractDiscountPercent IS NULL OR (ContractDiscountPercent >= 0 AND ContractDiscountPercent <= 100))');
IF OBJECT_ID('dbo.CK_CustomerProfiles_NotOwnParent', 'C') IS NULL
    EXEC(N'ALTER TABLE dbo.CustomerProfiles ADD CONSTRAINT CK_CustomerProfiles_NotOwnParent CHECK (ParentCustomerId IS NULL OR ParentCustomerId <> CustomerId)');
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_CustomerProfiles_ParentCustomerId' AND object_id = OBJECT_ID('dbo.CustomerProfiles'))
    CREATE INDEX IX_CustomerProfiles_ParentCustomerId ON dbo.CustomerProfiles (ParentCustomerId) WHERE ParentCustomerId IS NOT NULL;
GO

CREATE OR ALTER TRIGGER dbo.trg_Customers_DeleteSubCompanyLinks ON dbo.Customers AFTER DELETE AS
BEGIN
    SET NOCOUNT ON;
    UPDATE p SET ParentCustomerId = NULL
    FROM dbo.CustomerProfiles p
    WHERE p.ParentCustomerId IN (SELECT d.CustomerId FROM deleted d);
END
GO

/* Contract status per customer. The contract holder is the customer itself when it has an annual contract, else its
   parent company when that has one. ContractUntil comes from the holder's latest contract-service invoice. */
CREATE OR ALTER VIEW dbo.vw_CustomerContractStatus AS
SELECT cu.CustomerId,
       p.ParentCustomerId,
       par.CustomerName AS ParentCustomerName,
       ISNULL(p.ContractType, N'None') AS OwnContractType,
       p.ContractDiscountPercent AS OwnContractDiscountPercent,
       h.HolderId AS ContractHolderId,
       CAST(CASE WHEN h.HolderId IS NULL THEN 0 ELSE 1 END AS bit) AS IsContract,
       h.DiscountPercent AS ContractDiscountPercent,
       cu2.ContractUntil
FROM dbo.Customers cu
LEFT JOIN dbo.CustomerProfiles p ON p.CustomerId = cu.CustomerId
LEFT JOIN dbo.Customers par ON par.CustomerId = p.ParentCustomerId
LEFT JOIN dbo.CustomerProfiles pp ON pp.CustomerId = p.ParentCustomerId
OUTER APPLY (SELECT CASE WHEN p.ContractType = N'Annual' THEN cu.CustomerId
                         WHEN pp.ContractType = N'Annual' THEN pp.CustomerId END AS HolderId,
                    CASE WHEN p.ContractType = N'Annual' THEN p.ContractDiscountPercent
                         WHEN pp.ContractType = N'Annual' THEN pp.ContractDiscountPercent END AS DiscountPercent) h
OUTER APPLY (SELECT MAX(DATEADD(MONTH, ISNULL(NULLIF(sc.ValidityMonths, 0), 12), CAST(i.InvoiceDate AS date))) AS ContractUntil
             FROM dbo.Invoices i
             INNER JOIN dbo.Quotations q ON q.QuotationId = i.QuotationId
             INNER JOIN dbo.Trackers t ON t.TrackerId = q.TrackerId
             INNER JOIN dbo.QuotationItems qi ON qi.QuotationId = q.QuotationId
             INNER JOIN dbo.TrackerServiceSpecs s ON s.TrackerServiceSpecId = qi.TrackerServiceSpecId
             INNER JOIN dbo.Services sv ON sv.ServiceId = s.ServiceId
             LEFT JOIN dbo.ServiceSubCategories sc ON sc.SubCategoryId = sv.SubCategoryId
             WHERE h.HolderId IS NOT NULL AND t.CustomerId = h.HolderId AND sv.IsContractService = 1
               AND ISNULL(i.InvoiceStatus, N'') NOT IN (N'Cancelled', N'Void', N'Refund')) cu2;
GO

/* Report "contract-discounts": one row per quotation that has a contract discount. Same JSON shape as usp_Reports_GetDetailed. */
CREATE OR ALTER PROCEDURE dbo.usp_Reports_ContractDiscounts
    @ReportKey nvarchar(50) = N'contract-discounts',
    @CustomerId int = NULL, @EmployeeId int = NULL, @CategoryId int = NULL, @Status nvarchar(50) = NULL,
    @FromDate date = NULL, @ToDate date = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @r TABLE (QuotationId int, Customer nvarchar(300), Employee nvarchar(300), AppliedBy nvarchar(300), AppliedOn date,
                      Pct decimal(5,2), ListTotal decimal(18,2), Charged decimal(18,2), Discount decimal(18,2), QStatus nvarchar(50));
    INSERT INTO @r
    SELECT q.QuotationId, t.CustomerName, t.AssignedToEmployeeName,
           LTRIM(RTRIM(CONCAT(u.FirstName, N' ', u.LastName))), CAST(q.ContractDiscountAt AS date), q.ContractDiscountPercent,
           SUM(qi.Quantity * (ISNULL(qi.ListAmount, qi.Amount))), SUM(qi.Quantity * qi.Amount),
           SUM(qi.Quantity * (ISNULL(qi.ListAmount, qi.Amount) - qi.Amount)), q.QuotationStatus
    FROM dbo.Quotations q
    INNER JOIN dbo.Trackers t ON t.TrackerId = q.TrackerId
    INNER JOIN dbo.QuotationItems qi ON qi.QuotationId = q.QuotationId
    LEFT JOIN dbo.Users u ON u.UserId = q.ContractDiscountBy
    WHERE q.ContractDiscountPercent IS NOT NULL
      AND (@CustomerId IS NULL OR t.CustomerId = @CustomerId)
      AND (@EmployeeId IS NULL OR t.AssignedToEmployeeId = @EmployeeId)
      AND (@Status IS NULL OR q.QuotationStatus = @Status)
      AND (@FromDate IS NULL OR CAST(q.ContractDiscountAt AS date) >= @FromDate)
      AND (@ToDate IS NULL OR CAST(q.ContractDiscountAt AS date) <= @ToDate)
      AND (@CategoryId IS NULL OR EXISTS (SELECT 1 FROM dbo.TrackerServiceSpecs s WHERE s.QuotationId = q.QuotationId AND s.CategoryId = @CategoryId)
                               OR EXISTS (SELECT 1 FROM dbo.QuotationItems x INNER JOIN dbo.TrackerServiceSpecs s ON s.TrackerServiceSpecId = x.TrackerServiceSpecId
                                          WHERE x.QuotationId = q.QuotationId AND s.CategoryId = @CategoryId))
    GROUP BY q.QuotationId, t.CustomerName, t.AssignedToEmployeeName, u.FirstName, u.LastName, q.ContractDiscountAt, q.ContractDiscountPercent, q.QuotationStatus;

    DECLARE @n int = (SELECT COUNT(*) FROM @r), @list decimal(18,2) = ISNULL((SELECT SUM(ListTotal) FROM @r), 0),
            @disc decimal(18,2) = ISNULL((SELECT SUM(Discount) FROM @r), 0), @cust int = (SELECT COUNT(DISTINCT Customer) FROM @r);
    DECLARE @top nvarchar(300) = (SELECT TOP 1 Customer FROM @r GROUP BY Customer ORDER BY SUM(Discount) DESC);

    SELECT
        @ReportKey AS [key],
        N'Contract discounts' AS title,
        N'Discounts given to contract customers: list price, charged price and discount per quotation.' AS [description],
        JSON_QUERY((SELECT * FROM (VALUES
            (N'Quotations', CAST(@n AS nvarchar(20)), N'with a contract discount', N''),
            (N'Discount given', CONCAT(N'AED ', FORMAT(@disc, N'#,0.##')), CONCAT(N'on AED ', FORMAT(@list, N'#,0.##'), N' list price'), N'orange'),
            (N'Average discount', CONCAT(CASE WHEN @list = 0 THEN 0 ELSE CAST(ROUND(@disc * 100 / @list, 1) AS decimal(9,1)) END, N'%'), N'of list price', N''),
            (N'Customers', CAST(@cust AS nvarchar(20)), N'contract customers', N'')
        ) s(label, value, hint, tone) FOR JSON PATH)) AS summary,
        JSON_QUERY((SELECT N'Discount by customer' AS title, N'bars' AS kind, 1 AS money, 0 AS pct,
                           JSON_QUERY(ISNULL((SELECT TOP 10 Customer AS label, SUM(Discount) AS value FROM @r GROUP BY Customer ORDER BY SUM(Discount) DESC FOR JSON PATH), N'[]')) AS data
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS chart,
        JSON_QUERY((SELECT * FROM (VALUES
            (CASE WHEN @n = 0 THEN N'No contract discount was given in this period.'
                  ELSE CONCAT(N'Most discount went to ', @top, N'.') END, N'info')
        ) s(text, tone) FOR JSON PATH)) AS insights,
        JSON_QUERY(N'[{"key":"quotation","label":"Quotation","type":"text"},{"key":"customer","label":"Customer","type":"text"},{"key":"employee","label":"Employee","type":"text"},{"key":"appliedBy","label":"Applied by","type":"text"},{"key":"appliedOn","label":"Applied on","type":"date"},{"key":"pct","label":"Discount %","type":"pct"},{"key":"listTotal","label":"List price","type":"money","total":true},{"key":"charged","label":"Charged","type":"money","total":true},{"key":"discount","label":"Discount given","type":"money","total":true},{"key":"status","label":"Status","type":"status"}]') AS columns,
        JSON_QUERY(ISNULL((SELECT CONCAT(N'BP-QT-', QuotationId) AS quotation, Customer AS customer, Employee AS employee, AppliedBy AS appliedBy,
                                  CONVERT(nvarchar(10), AppliedOn, 23) AS appliedOn, Pct AS pct, ListTotal AS listTotal, Charged AS charged,
                                  Discount AS discount, QStatus AS [status]
                           FROM @r ORDER BY AppliedOn DESC, QuotationId DESC FOR JSON PATH, INCLUDE_NULL_VALUES), N'[]')) AS [rows]
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
END
GO

PRINT N'043 Sub-companies, departments and contract companies: done.';
