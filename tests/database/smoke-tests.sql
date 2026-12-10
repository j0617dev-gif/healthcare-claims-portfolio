/* =============================================================================
   tests/database/smoke-tests.sql

   Database smoke tests: data invariants plus every stored procedure, including
   error paths. The write tests create one test claim and delete it (with its
   payments, adjustments and history) at the end. They cannot use a wrapping
   transaction: the procedures run with XACT_ABORT ON, and THROW then rolls
   back any open transaction, including the test's own.

   Run:  sqlcmd -S localhost -E -C -I -b -d HealthcareClaims -i tests/database/smoke-tests.sql
   Exit code 1 (and error 50000) if any test fails.
   ============================================================================= */
SET NOCOUNT ON;
SET XACT_ABORT OFF;   -- expected errors are caught by TRY/CATCH below
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

DECLARE @Results TABLE (Id int IDENTITY, TestName nvarchar(200), Passed bit, Detail nvarchar(400));
DECLARE @n int, @m decimal(14,2), @x decimal(14,2), @err int, @msg nvarchar(4000);
DECLARE @Today date = CAST(SYSDATETIME() AS date);

/* ------------------------------------------------------------------ data --- */
SELECT @n = COUNT(*) FROM dbo.Claims AS c
WHERE c.TotalCharge <> (SELECT SUM(d.ChargeAmount) FROM dbo.ClaimDetails AS d WHERE d.ClaimId = c.ClaimId);
INSERT @Results VALUES (N'Claim totals equal the sum of their lines', IIF(@n = 0, 1, 0), CONCAT(@n, N' mismatches'));

SELECT @n = COUNT(*) FROM dbo.Claims AS c
WHERE c.PaidAmount <> ISNULL((SELECT SUM(p.Amount) FROM dbo.Payments AS p WHERE p.ClaimId = c.ClaimId), 0)
   OR c.AdjustmentAmount <> ISNULL((SELECT SUM(a.Amount) FROM dbo.Adjustments AS a WHERE a.ClaimId = c.ClaimId), 0);
INSERT @Results VALUES (N'Claim running totals match payments and adjustments', IIF(@n = 0, 1, 0), CONCAT(@n, N' mismatches'));

SELECT @n = COUNT(*) FROM dbo.Claims
WHERE (StatusCode = 'Paid' AND BalanceAmount <> 0)
   OR (StatusCode = 'PartiallyPaid' AND (BalanceAmount <= 0 OR PaidAmount = 0));
INSERT @Results VALUES (N'Paid claims have zero balance; partially paid have a balance', IIF(@n = 0, 1, 0), CONCAT(@n, N' violations'));

SELECT @n = COUNT(*) FROM dbo.Claims AS c
OUTER APPLY (SELECT TOP (1) h.ToStatusCode FROM dbo.ClaimStatusHistory AS h
             WHERE h.ClaimId = c.ClaimId ORDER BY h.ChangedAt DESC, h.ClaimStatusHistoryId DESC) AS last
WHERE last.ToStatusCode IS NULL OR last.ToStatusCode <> c.StatusCode;
INSERT @Results VALUES (N'Latest history entry matches the current status', IIF(@n = 0, 1, 0), CONCAT(@n, N' mismatches'));

SELECT @n = COUNT(*) FROM dbo.ClaimStatusHistory AS h
WHERE h.FromStatusCode IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM dbo.ClaimStatusTransitions AS t
                  WHERE t.FromStatusCode = h.FromStatusCode AND t.ToStatusCode = h.ToStatusCode);
INSERT @Results VALUES (N'Every recorded status change is an allowed transition', IIF(@n = 0, 1, 0), CONCAT(@n, N' invalid'));

SELECT @n = COUNT(*) FROM dbo.Providers WHERE NPI NOT LIKE '9%';
INSERT @Results VALUES (N'Synthetic NPIs all start with 9', IIF(@n = 0, 1, 0), CONCAT(@n, N' violations'));

/* ---------------------------------------------------------------- search --- */
DECLARE @Total int;
DECLARE @Search TABLE (ClaimId int, ClaimNumber varchar(20), PatientId int, MRN varchar(20), PatientName nvarchar(120),
                       ProviderId int, ProviderName nvarchar(150), PayerId int, PayerName nvarchar(100),
                       ServiceFromDate date, SubmittedDate date, StatusCode varchar(20), StatusName nvarchar(50),
                       TotalCharge decimal(12,2), PaidAmount decimal(12,2), BalanceAmount decimal(12,2));

INSERT @Search EXEC dbo.usp_Claims_Search @PageNumber = 1, @PageSize = 25, @TotalCount = @Total OUTPUT;
INSERT @Results VALUES (N'Search without filters returns a full page and the total count',
                        IIF(@Total = (SELECT COUNT(*) FROM dbo.Claims) AND (SELECT COUNT(*) FROM @Search) = 25, 1, 0), CONCAT(N'total ', @Total));

DELETE @Search;
INSERT @Search EXEC dbo.usp_Claims_Search @PayerId = 5, @StatusCode = 'Denied', @SortColumn = 'BalanceAmount',
                    @SortDirection = 'DESC', @PageSize = 100, @TotalCount = @Total OUTPUT;
SELECT @n = COUNT(*) FROM dbo.Claims WHERE PayerId = 5 AND StatusCode = 'Denied';
INSERT @Results VALUES (N'Search by payer + status counts the right claims',
                        IIF(@Total = @n AND NOT EXISTS (SELECT 1 FROM @Search WHERE PayerId <> 5 OR StatusCode <> 'Denied'), 1, 0),
                        CONCAT(@Total, N' vs ', @n));

DELETE @Search;
INSERT @Search EXEC dbo.usp_Claims_Search @PatientSearch = N'Ngu', @ServiceFrom = '2026-01-01', @ServiceTo = '2026-06-30',
                    @SortColumn = 'PatientName', @SortDirection = 'ASC', @TotalCount = @Total OUTPUT;
INSERT @Results VALUES (N'Search by last-name prefix and date range',
                        IIF(@Total > 0 AND NOT EXISTS (SELECT 1 FROM @Search WHERE PatientName NOT LIKE N'Ngu%'
                                                       OR ServiceFromDate NOT BETWEEN '2026-01-01' AND '2026-06-30'), 1, 0),
                        CONCAT(@Total, N' rows'));

DELETE @Search;
INSERT @Search EXEC dbo.usp_Claims_Search @PatientSearch = N'%', @TotalCount = @Total OUTPUT;
INSERT @Results VALUES (N'LIKE wildcards in search text are matched literally', IIF(@Total = 0, 1, 0), CONCAT(@Total, N' rows'));

BEGIN TRY
    EXEC dbo.usp_Claims_Search @SortColumn = 'ClaimId; DROP TABLE dbo.Claims', @TotalCount = @Total OUTPUT;
    INSERT @Results VALUES (N'Unknown sort column is rejected', 0, N'no error raised');
END TRY
BEGIN CATCH
    INSERT @Results VALUES (N'Unknown sort column is rejected', IIF(ERROR_NUMBER() = 50400, 1, 0), ERROR_MESSAGE());
END CATCH;

BEGIN TRY
    EXEC dbo.usp_Claims_Search @PageSize = 500, @TotalCount = @Total OUTPUT;
    INSERT @Results VALUES (N'Page size above 100 is rejected', 0, N'no error raised');
END TRY
BEGIN CATCH
    INSERT @Results VALUES (N'Page size above 100 is rejected', IIF(ERROR_NUMBER() = 50400, 1, 0), ERROR_MESSAGE());
END CATCH;

/* -------------------------------------------------------------- reports --- */
DECLARE @Aging TABLE (PayerId int, PayerName nvarchar(100), PayerType varchar(20), ProviderId int, ProviderName nvarchar(150),
                      OpenClaims int, Days0To30 decimal(14,2), Days31To60 decimal(14,2), Days61To90 decimal(14,2),
                      Days91To120 decimal(14,2), Over120 decimal(14,2), TotalBalance decimal(14,2),
                      WeightedAverageDays decimal(9,1), PercentOver90 decimal(5,1));

INSERT @Aging EXEC dbo.usp_Report_ClaimAging @AsOfDate = @Today;
SELECT @m = SUM(TotalBalance), @x = SUM(Days0To30 + Days31To60 + Days61To90 + Days91To120 + Over120) FROM @Aging;
SELECT @n = NULL;
DECLARE @Expected decimal(14,2) = (SELECT SUM(BalanceAmount) FROM dbo.Claims WHERE StatusCode <> 'Voided' AND BalanceAmount > 0);
INSERT @Results VALUES (N'Aging as of today equals current open balances, and buckets add up',
                        IIF(@m = @Expected AND @x = @m, 1, 0), CONCAT(@m, N' vs ', @Expected));

DELETE @Aging;
INSERT @Aging EXEC dbo.usp_Report_ClaimAging @AsOfDate = '2025-06-30', @PayerIds = '1,5', @Detail = 'Provider', @AgingBasis = 'Service';
INSERT @Results VALUES (N'Point-in-time aging by provider for selected payers',
                        IIF(EXISTS (SELECT 1 FROM @Aging) AND NOT EXISTS (SELECT 1 FROM @Aging WHERE PayerId NOT IN (1, 5) OR ProviderId IS NULL), 1, 0),
                        CONCAT((SELECT COUNT(*) FROM @Aging), N' rows'));

DECLARE @Revenue TABLE (MonthStart date, MonthLabel char(7), ClaimsSubmitted int, GrossCharges decimal(14,2), Payments decimal(14,2),
                        ContractualAdjustments decimal(14,2), PatientResponsibility decimal(14,2), NetCollectionRatePct decimal(7,1),
                        PaymentsPriorMonth decimal(14,2), PaymentsChangePct decimal(7,1), PaymentsYearToDate decimal(14,2),
                        PaymentsThreeMonthAvg decimal(14,2));
INSERT @Revenue EXEC dbo.usp_Report_MonthlyRevenue @FromMonth = '2024-01-01', @ToMonth = '2026-11-01';
SELECT @m = SUM(Payments), @n = COUNT(*) FROM @Revenue;
INSERT @Results VALUES (N'Monthly revenue: 35 months and payments reconcile to the Payments table',
                        IIF(@n = 35 AND @m = (SELECT SUM(Amount) FROM dbo.Payments WHERE PaymentDate <= '2026-11-30'), 1, 0),
                        CONCAT(@n, N' months, ', @m));

SELECT @n = COUNT(*) FROM @Revenue AS r
WHERE r.PaymentsYearToDate <> (SELECT SUM(r2.Payments) FROM @Revenue AS r2
                               WHERE YEAR(r2.MonthStart) = YEAR(r.MonthStart) AND r2.MonthStart <= r.MonthStart);
INSERT @Results VALUES (N'Monthly revenue: year-to-date running total is correct', IIF(@n = 0, 1, 0), CONCAT(@n, N' wrong'));

DELETE @Revenue;
INSERT @Revenue EXEC dbo.usp_Report_MonthlyRevenue @FromMonth = '2025-03-01', @ToMonth = '2025-03-01';
INSERT @Results VALUES (N'Monthly revenue: LAG and moving average use months before the range',
                        IIF((SELECT PaymentsPriorMonth FROM @Revenue) IS NOT NULL
                            AND (SELECT PaymentsYearToDate FROM @Revenue) > (SELECT Payments FROM @Revenue), 1, 0), NULL);

DECLARE @Denials TABLE (PayerId int, PayerName nvarchar(100), PayerType varchar(20), ClaimsSubmitted int, ChargesSubmitted decimal(14,2),
                        ClaimsDenied int, DeniedCharges decimal(14,2), DenialRatePct decimal(5,1), ClaimsAppealed int,
                        AppealsOverturned int, AppealOverturnRatePct decimal(5,1), ClaimsRecovered int, DenialRecoveryRatePct decimal(5,1),
                        StillDenied int, StillDeniedBalance decimal(14,2),
                        DenialRateRank bigint);
INSERT @Denials EXEC dbo.usp_Report_DenialAnalysis @FromDate = '2025-01-01', @ToDate = '2025-12-31';
SELECT @n = SUM(ClaimsDenied) FROM @Denials;
INSERT @Results VALUES (N'Denial analysis totals match the claims table',
                        IIF(@n = (SELECT COUNT(*) FROM dbo.Claims WHERE SubmittedDate BETWEEN '2025-01-01' AND '2025-12-31'
                                  AND StatusCode <> 'Voided' AND DenialReasonCode IS NOT NULL), 1, 0), CONCAT(@n, N' denied'));
SELECT @n = COUNT(*) FROM @Denials
WHERE AppealsOverturned > ClaimsAppealed OR ClaimsAppealed > ClaimsDenied OR ClaimsRecovered > ClaimsDenied
   OR AppealsOverturned > ClaimsRecovered OR StillDenied > ClaimsDenied;
INSERT @Results VALUES (N'Denial analysis: overturned <= appealed <= denied, recovered <= denied', IIF(@n = 0, 1, 0), CONCAT(@n, N' payer rows inconsistent'));

BEGIN TRY
    EXEC dbo.usp_Report_DenialAnalysis @FromDate = '2025-01-01', @ToDate = '2025-12-31', @Detail = 'Reason';
    EXEC dbo.usp_Dashboard_GetSummary;
    EXEC dbo.usp_Lookups_GetAll;
    EXEC dbo.usp_Lookups_GetStatusTransitions;
    EXEC dbo.usp_Report_PayerList;
    EXEC dbo.usp_Patients_Search @SearchText = N'Patel, A';
    EXEC dbo.usp_Claims_GetDenied @PayerId = 3, @TotalCount = @Total OUTPUT;
    EXEC dbo.usp_Claim_GetById @ClaimId = 1;
    EXEC dbo.usp_ImportLogs_Search @TotalCount = @Total OUTPUT;
    INSERT @Results VALUES (N'Remaining read procedures execute', 1, NULL);
END TRY
BEGIN CATCH
    INSERT @Results VALUES (N'Remaining read procedures execute', 0, ERROR_MESSAGE());
END CATCH;

/* --------------------------------------------------------------- writes --- */
DECLARE @Lines dbo.ClaimLineInput, @NewClaimId int, @NewClaimNumber varchar(20);
INSERT @Lines VALUES (1, '2026-11-02', '99214', NULL, 'E11.9', 1, 225.00), (2, '2026-11-02', '83036', NULL, 'E11.9', 1, 41.00);

BEGIN TRY
    EXEC dbo.usp_Claim_Create @PatientId = 10, @ProviderId = 3, @PayerId = 5, @ServiceFromDate = '2026-11-02',
         @ServiceToDate = '2026-11-02', @Lines = @Lines, @CreatedBy = N'smoke-test',
         @ClaimId = @NewClaimId OUTPUT, @ClaimNumber = @NewClaimNumber OUTPUT;
    INSERT @Results VALUES (N'Create claim with two lines',
                            IIF((SELECT TotalCharge FROM dbo.Claims WHERE ClaimId = @NewClaimId) = 266.00
                                AND @NewClaimNumber LIKE 'CLM5%', 1, 0), @NewClaimNumber);
END TRY
BEGIN CATCH
    INSERT @Results VALUES (N'Create claim with two lines', 0, ERROR_MESSAGE());
END CATCH;

DELETE @Lines;
INSERT @Lines VALUES (1, '2026-10-01', '99214', NULL, 'E11.9', 1, 225.00);
BEGIN TRY
    EXEC dbo.usp_Claim_Create @PatientId = 10, @ProviderId = 3, @PayerId = 5, @ServiceFromDate = '2026-11-02',
         @ServiceToDate = '2026-11-02', @Lines = @Lines, @CreatedBy = N'smoke-test',
         @ClaimId = @n OUTPUT, @ClaimNumber = @msg OUTPUT;
    INSERT @Results VALUES (N'Create claim rejects a line outside the service dates', 0, N'no error raised');
END TRY
BEGIN CATCH
    INSERT @Results VALUES (N'Create claim rejects a line outside the service dates', IIF(ERROR_NUMBER() = 50400, 1, 0), ERROR_MESSAGE());
END CATCH;

DECLARE @RowVer binary(8) = (SELECT RowVer FROM dbo.Claims WHERE ClaimId = @NewClaimId), @NewRowVer binary(8);

BEGIN TRY
    EXEC dbo.usp_Claim_UpdateStatus @ClaimId = @NewClaimId, @NewStatusCode = 'Paid', @RowVersion = @RowVer,
         @ChangedBy = N'smoke-test', @NewRowVersion = @NewRowVer OUTPUT;
    INSERT @Results VALUES (N'Manual change to Paid is refused (payment posting only)', 0, N'no error raised');
END TRY
BEGIN CATCH
    INSERT @Results VALUES (N'Manual change to Paid is refused (payment posting only)', IIF(ERROR_NUMBER() = 50409, 1, 0), ERROR_MESSAGE());
END CATCH;

BEGIN TRY
    EXEC dbo.usp_Claim_UpdateStatus @ClaimId = @NewClaimId, @NewStatusCode = 'Denied', @DenialReasonCode = 'CO-197',
         @RowVersion = @RowVer, @ChangedBy = N'smoke-test', @NewRowVersion = @NewRowVer OUTPUT;
    INSERT @Results VALUES (N'Deny a claim with a reason code',
                            IIF((SELECT StatusCode FROM dbo.Claims WHERE ClaimId = @NewClaimId) = 'Denied' AND @NewRowVer <> @RowVer, 1, 0), NULL);
END TRY
BEGIN CATCH
    INSERT @Results VALUES (N'Deny a claim with a reason code', 0, ERROR_MESSAGE());
END CATCH;

BEGIN TRY   -- stale row version from before the denial
    EXEC dbo.usp_Claim_UpdateStatus @ClaimId = @NewClaimId, @NewStatusCode = 'Appealed', @RowVersion = @RowVer,
         @ChangedBy = N'smoke-test', @NewRowVersion = @NewRowVer OUTPUT;
    INSERT @Results VALUES (N'Stale row version is rejected (optimistic concurrency)', 0, N'no error raised');
END TRY
BEGIN CATCH
    INSERT @Results VALUES (N'Stale row version is rejected (optimistic concurrency)', IIF(ERROR_NUMBER() = 50409, 1, 0), ERROR_MESSAGE());
END CATCH;

DECLARE @PaymentId int, @NewStatus varchar(20), @NewBalance decimal(12,2);
BEGIN TRY
    EXEC dbo.usp_Payment_Process @ClaimId = @NewClaimId, @PaymentReference = 'SMOKE-0001', @PaymentDate = @Today,
         @Amount = 150.00, @PaymentMethod = 'EFT', @AdjustmentAmount = 66.00, @AdjustmentReasonCode = 'CO-45',
         @CreatedBy = N'smoke-test', @PaymentId = @PaymentId OUTPUT, @NewStatusCode = @NewStatus OUTPUT, @NewBalance = @NewBalance OUTPUT;
    INSERT @Results VALUES (N'Partial payment with contractual adjustment',
                            IIF(@NewStatus = 'PartiallyPaid' AND @NewBalance = 50.00
                                AND (SELECT BalanceAmount FROM dbo.Claims WHERE ClaimId = @NewClaimId) = 50.00, 1, 0),
                            CONCAT(@NewStatus, N' ', @NewBalance));
END TRY
BEGIN CATCH
    INSERT @Results VALUES (N'Partial payment with contractual adjustment', 0, ERROR_MESSAGE());
END CATCH;

BEGIN TRY
    EXEC dbo.usp_Payment_Process @ClaimId = @NewClaimId, @PaymentReference = 'SMOKE-0001', @PaymentDate = @Today,
         @Amount = 10.00, @PaymentMethod = 'EFT', @CreatedBy = N'smoke-test',
         @PaymentId = @PaymentId OUTPUT, @NewStatusCode = @NewStatus OUTPUT, @NewBalance = @NewBalance OUTPUT;
    INSERT @Results VALUES (N'Duplicate payment reference is rejected', 0, N'no error raised');
END TRY
BEGIN CATCH
    INSERT @Results VALUES (N'Duplicate payment reference is rejected', IIF(ERROR_NUMBER() = 50409, 1, 0), ERROR_MESSAGE());
END CATCH;

BEGIN TRY
    EXEC dbo.usp_Payment_Process @ClaimId = @NewClaimId, @PaymentReference = 'SMOKE-0002', @PaymentDate = @Today,
         @Amount = 75.00, @PaymentMethod = 'Check', @CreatedBy = N'smoke-test',
         @PaymentId = @PaymentId OUTPUT, @NewStatusCode = @NewStatus OUTPUT, @NewBalance = @NewBalance OUTPUT;
    INSERT @Results VALUES (N'Overpayment is rejected', 0, N'no error raised');
END TRY
BEGIN CATCH
    INSERT @Results VALUES (N'Overpayment is rejected', IIF(ERROR_NUMBER() = 50400, 1, 0), ERROR_MESSAGE());
END CATCH;

BEGIN TRY
    EXEC dbo.usp_Payment_Process @ClaimId = @NewClaimId, @PaymentReference = 'SMOKE-0003', @PaymentDate = @Today,
         @Amount = 50.00, @PaymentMethod = 'Card', @PaymentSource = 'Patient', @CreatedBy = N'smoke-test',
         @PaymentId = @PaymentId OUTPUT, @NewStatusCode = @NewStatus OUTPUT, @NewBalance = @NewBalance OUTPUT;
    INSERT @Results VALUES (N'Final patient payment closes the claim',
                            IIF(@NewStatus = 'Paid' AND @NewBalance = 0
                                AND (SELECT COUNT(*) FROM dbo.ClaimStatusHistory WHERE ClaimId = @NewClaimId) = 4, 1, 0),
                            CONCAT(@NewStatus, N', history rows: ', (SELECT COUNT(*) FROM dbo.ClaimStatusHistory WHERE ClaimId = @NewClaimId)));
END TRY
BEGIN CATCH
    INSERT @Results VALUES (N'Final patient payment closes the claim', 0, ERROR_MESSAGE());
END CATCH;

BEGIN TRY
    EXEC dbo.usp_Payment_Process @ClaimId = 999999999, @PaymentReference = 'SMOKE-0004', @PaymentDate = @Today,
         @Amount = 5.00, @PaymentMethod = 'Cash', @CreatedBy = N'smoke-test',
         @PaymentId = @PaymentId OUTPUT, @NewStatusCode = @NewStatus OUTPUT, @NewBalance = @NewBalance OUTPUT;
    INSERT @Results VALUES (N'Payment to an unknown claim returns not found', 0, N'no error raised');
END TRY
BEGIN CATCH
    INSERT @Results VALUES (N'Payment to an unknown claim returns not found', IIF(ERROR_NUMBER() = 50404, 1, 0), ERROR_MESSAGE());
END CATCH;

/* Clean up the test claim. */
DELETE dbo.Adjustments        WHERE ClaimId = @NewClaimId;
DELETE dbo.Payments           WHERE ClaimId = @NewClaimId;
DELETE dbo.ClaimStatusHistory WHERE ClaimId = @NewClaimId;
DELETE dbo.ClaimDetails       WHERE ClaimId = @NewClaimId;
DELETE dbo.Claims             WHERE ClaimId = @NewClaimId;

INSERT @Results VALUES (N'Test data was cleaned up',
                        IIF(NOT EXISTS (SELECT 1 FROM dbo.Payments WHERE PaymentReference LIKE 'SMOKE-%'), 1, 0), NULL);

/* ----------------------------------------------------------- permissions --- */
/* The application roles (database/security) grant EXECUTE on procedures and
   nothing else. Checked as a database user without a login, created and dropped
   here. Under EXECUTE AS, sys.procedures and sys.tables list only the objects the
   user has a permission on, so the counts are exactly what each role can reach. */
DECLARE @Procs int, @Tables int, @Granted int, @TypeOk int, @ImportOk int;

IF DATABASE_PRINCIPAL_ID(N'claims_api') IS NULL OR DATABASE_PRINCIPAL_ID(N'claims_reporting') IS NULL
    INSERT @Results VALUES (N'Application roles exist', 0, N'run database/security/010_roles_and_permissions.sql');
ELSE
BEGIN
    IF DATABASE_PRINCIPAL_ID(N'smoke_role_check') IS NOT NULL DROP USER smoke_role_check;
    CREATE USER smoke_role_check WITHOUT LOGIN;

    ALTER ROLE claims_api ADD MEMBER smoke_role_check;
    EXECUTE AS USER = N'smoke_role_check';
    SELECT @Procs = COUNT(*) FROM sys.procedures;
    SELECT @Tables = COUNT(*) FROM sys.tables;
    SELECT @Granted = COUNT(*) FROM (VALUES
        (N'dbo.usp_Claims_Search'), (N'dbo.usp_Claim_GetById'), (N'dbo.usp_Claim_Create'), (N'dbo.usp_Claim_UpdateStatus'),
        (N'dbo.usp_Payment_Process'), (N'dbo.usp_Claims_GetDenied'), (N'dbo.usp_Lookups_GetAll'),
        (N'dbo.usp_Lookups_GetStatusTransitions'), (N'dbo.usp_Patients_Search'),
        (N'dbo.usp_Dashboard_GetSummary'), (N'dbo.usp_Report_ClaimAging'), (N'dbo.usp_Report_MonthlyRevenue'),
        (N'dbo.usp_Report_DenialAnalysis'), (N'dbo.usp_ImportLogs_Search'), (N'dbo.usp_ImportLog_GetDetails')) AS p(Name)
    WHERE HAS_PERMS_BY_NAME(p.Name, N'OBJECT', N'EXECUTE') = 1;
    SET @TypeOk = HAS_PERMS_BY_NAME(N'dbo.ClaimLineInput', N'TYPE', N'EXECUTE');
    SET @ImportOk = HAS_PERMS_BY_NAME(N'dbo.usp_Import_LoadClaims', N'OBJECT', N'EXECUTE');
    REVERT;
    ALTER ROLE claims_api DROP MEMBER smoke_role_check;

    INSERT @Results VALUES (N'claims_api can execute exactly the 15 API procedures and the claim line type',
        IIF(@Procs = 15 AND @Granted = 15 AND @TypeOk = 1 AND @ImportOk = 0, 1, 0),
        CONCAT(@Procs, N' procedures visible, ', @Granted, N' of 15 expected, type ', @TypeOk, N', import ', @ImportOk));
    INSERT @Results VALUES (N'claims_api has no direct table access', IIF(@Tables = 0, 1, 0), CONCAT(@Tables, N' tables visible'));

    ALTER ROLE claims_reporting ADD MEMBER smoke_role_check;
    EXECUTE AS USER = N'smoke_role_check';
    SELECT @Procs = COUNT(*) FROM sys.procedures;
    SELECT @Tables = COUNT(*) FROM sys.tables;
    SELECT @Granted = COUNT(*) FROM (VALUES
        (N'dbo.usp_Report_PayerList'), (N'dbo.usp_Report_ClaimAging'),
        (N'dbo.usp_Report_MonthlyRevenue'), (N'dbo.usp_Report_DenialAnalysis')) AS p(Name)
    WHERE HAS_PERMS_BY_NAME(p.Name, N'OBJECT', N'EXECUTE') = 1;
    REVERT;
    ALTER ROLE claims_reporting DROP MEMBER smoke_role_check;
    DROP USER smoke_role_check;

    INSERT @Results VALUES (N'claims_reporting can execute exactly the 4 report procedures and no tables',
        IIF(@Procs = 4 AND @Granted = 4 AND @Tables = 0, 1, 0),
        CONCAT(@Procs, N' procedures visible, ', @Granted, N' of 4 expected, ', @Tables, N' tables visible'));
END;

/* -------------------------------------------------------------- results --- */
SELECT Id, CASE WHEN Passed = 1 THEN 'PASS' ELSE 'FAIL' END AS Result, TestName, Detail FROM @Results ORDER BY Id;

DECLARE @Failed int = (SELECT COUNT(*) FROM @Results WHERE Passed = 0);
DECLARE @Count int = (SELECT COUNT(*) FROM @Results);
IF @Failed > 0
BEGIN
    SET @msg = CONCAT(@Failed, N' of ', @Count, N' smoke tests failed.');
    THROW 50000, @msg, 1;
END;
PRINT CONCAT(N'All ', @Count, N' smoke tests passed.');
