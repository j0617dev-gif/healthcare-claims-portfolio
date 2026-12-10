/* =============================================================================
   End-to-end test fixture: one synthetic payments import, so the import history
   pages have something to show. It runs the same steps as the ImportPayments
   SSIS package (start the log, stage the rows, validate, load), with the rows
   inserted here instead of read from a CSV file.

   Run by tests/e2e/Run-E2eTests.ps1 against the throwaway e2e database only.
   ============================================================================= */
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @ImportLogId int, @IsAlreadyLoaded bit;
EXEC dbo.usp_ImportLog_Start
     @PackageName     = 'ImportPayments',
     @SourceFilePath  = N'e2e_payments.csv',
     @ImportLogId     = @ImportLogId OUTPUT,
     @IsAlreadyLoaded = @IsAlreadyLoaded OUTPUT;

-- An open claim to pay, and its payer.
DECLARE @ClaimNumber nvarchar(50), @PayerCode nvarchar(50), @PaidOn nvarchar(50);
SELECT TOP (1) @ClaimNumber = c.ClaimNumber, @PayerCode = p.PayerCode
FROM   dbo.Claims AS c
JOIN   dbo.InsurancePayers AS p ON p.PayerId = c.PayerId
WHERE  c.StatusCode = 'Submitted' AND c.BalanceAmount > 20
ORDER  BY c.ClaimId;

SET @PaidOn = CONVERT(nvarchar(10), CAST(SYSDATETIME() AS date), 23);   -- yyyy-mm-dd, as in the CSV files

INSERT stg.PaymentLines (ImportLogId, PaymentReference, ClaimNumber, PayerCode, PaymentDate, PaidAmount, PaymentMethod)
VALUES (@ImportLogId, N'E2E-0001', @ClaimNumber,     @PayerCode, @PaidOn,       N'10.00', N'EFT'),     -- loads
       (@ImportLogId, N'E2E-0002', @ClaimNumber,     @PayerCode, @PaidOn,       N'ten',   N'EFT'),     -- INVALID_AMOUNT
       (@ImportLogId, N'E2E-0003', N'CLM999999999',  @PayerCode, @PaidOn,       N'5.00',  N'Check'),   -- UNKNOWN_CLAIM
       (@ImportLogId, N'E2E-0004', @ClaimNumber,     @PayerCode, N'2026-02-30', N'5.00',  N'EFT'),     -- INVALID_DATE
       (@ImportLogId, N'E2E-0005', @ClaimNumber,     @PayerCode, @PaidOn,       N'5.00',  N'Barter'),  -- INVALID_CODE
       (@ImportLogId, NULL,        @ClaimNumber,     @PayerCode, @PaidOn,       N'5.00',  N'EFT');     -- MISSING_REQUIRED

EXEC dbo.usp_Import_ValidatePayments @ImportLogId = @ImportLogId;
EXEC dbo.usp_Import_LoadPayments     @ImportLogId = @ImportLogId;

-- ExecutedBy defaults to the login that ran this script; replace it so test
-- screenshots and reports never show a real machine or account name.
UPDATE dbo.ImportLogs SET ExecutedBy = N'e2e-fixture' WHERE ImportLogId = @ImportLogId;

SELECT ImportLogId, Status, RowsRead, RowsLoaded, RowsRejected
FROM   dbo.ImportLogs
WHERE  ImportLogId = @ImportLogId;
