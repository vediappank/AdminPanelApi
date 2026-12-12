/* dbo.Payments: free-text reference the operator enters when recording a payment - a bank transfer
   reference, cheque number, or card transaction id - so it can be matched against a bank statement
   or receipt later. Optional; the table pre-dates this project's SQL-script convention (no CREATE
   script for it here), so this is an ALTER, not a CREATE TABLE. */
IF COL_LENGTH(N'dbo.Payments', N'ReferenceNo') IS NULL
    ALTER TABLE dbo.Payments ADD ReferenceNo NVARCHAR(200) NULL;
GO
