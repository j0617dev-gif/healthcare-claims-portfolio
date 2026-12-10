/* =============================================================================
   01_create_baseline_objects.sql

   "Before" versions of the optimized procedures, written the way these queries
   are often first written. They live in a separate schema (perf) so they can
   never be confused with the production procedures, and they exist only to
   be measured by Measure-QueryPerformance.ps1.

   Optimized versions: dbo.usp_Claims_Search, dbo.usp_Report_ClaimAging.
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF SCHEMA_ID(N'perf') IS NULL
    EXEC (N'CREATE SCHEMA perf AUTHORIZATION dbo;');
GO

/* -----------------------------------------------------------------------------
   Baseline 1: "catch-all" claim search
   * one static statement for every filter combination ((@p IS NULL OR col = @p)),
     so a single cached plan must handle "no filters" and "one claim number" alike
   * leading-wildcard LIKE on the patient name (cannot seek an index)
   * ORDER BY CASE over the sort column (forces a sort of every matching row)
   * paging with ROW_NUMBER() over the full result + COUNT(*) OVER ()
   ----------------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE perf.usp_Claims_Search_Baseline
    @ClaimNumber    varchar(20)   = NULL,
    @PatientSearch  nvarchar(50)  = NULL,
    @PayerId        int           = NULL,
    @ProviderId     int           = NULL,
    @StatusCode     varchar(20)   = NULL,
    @ServiceFrom    date          = NULL,
    @ServiceTo      date          = NULL,
    @MinBalance     decimal(12,2) = NULL,
    @SortColumn     varchar(30)   = 'ServiceFromDate',
    @SortDirection  varchar(4)    = 'DESC',
    @PageNumber     int           = 1,
    @PageSize       int           = 25
AS
BEGIN
    SET NOCOUNT ON;

    WITH Numbered AS
    (
        SELECT c.ClaimId, c.ClaimNumber, pt.MRN, pt.LastName + N', ' + pt.FirstName AS PatientName,
               pr.ProviderName, py.PayerName, c.ServiceFromDate, c.SubmittedDate, c.StatusCode,
               c.TotalCharge, c.PaidAmount, c.BalanceAmount,
               COUNT(*) OVER () AS TotalCount,
               ROW_NUMBER() OVER (ORDER BY
                   CASE WHEN @SortDirection = 'ASC'  AND @SortColumn = 'ServiceFromDate' THEN c.ServiceFromDate END ASC,
                   CASE WHEN @SortDirection = 'DESC' AND @SortColumn = 'ServiceFromDate' THEN c.ServiceFromDate END DESC,
                   CASE WHEN @SortDirection = 'ASC'  AND @SortColumn = 'BalanceAmount'   THEN c.BalanceAmount END ASC,
                   CASE WHEN @SortDirection = 'DESC' AND @SortColumn = 'BalanceAmount'   THEN c.BalanceAmount END DESC,
                   CASE WHEN @SortDirection = 'ASC'  AND @SortColumn = 'PatientName'     THEN pt.LastName END ASC,
                   CASE WHEN @SortDirection = 'DESC' AND @SortColumn = 'PatientName'     THEN pt.LastName END DESC,
                   c.ClaimId) AS RowNum
        FROM dbo.Claims AS c
        JOIN dbo.Patients AS pt ON pt.PatientId = c.PatientId
        JOIN dbo.Providers AS pr ON pr.ProviderId = c.ProviderId
        JOIN dbo.InsurancePayers AS py ON py.PayerId = c.PayerId
        WHERE (@ClaimNumber IS NULL OR c.ClaimNumber = @ClaimNumber)
          AND (@PatientSearch IS NULL OR pt.MRN = @PatientSearch OR pt.LastName LIKE N'%' + @PatientSearch + N'%')
          AND (@PayerId IS NULL OR c.PayerId = @PayerId)
          AND (@ProviderId IS NULL OR c.ProviderId = @ProviderId)
          AND (@StatusCode IS NULL OR c.StatusCode = @StatusCode)
          AND (@ServiceFrom IS NULL OR c.ServiceFromDate >= @ServiceFrom)
          AND (@ServiceTo IS NULL OR c.ServiceFromDate <= @ServiceTo)
          AND (@MinBalance IS NULL OR c.BalanceAmount >= @MinBalance)
    )
    SELECT *
    FROM Numbered
    WHERE RowNum BETWEEN (@PageNumber - 1) * @PageSize + 1 AND @PageNumber * @PageSize
    ORDER BY RowNum;
END;
GO

/* -----------------------------------------------------------------------------
   Baseline 2: aging with a scalar UDF that looks up each claim's balance.
   INLINE = OFF keeps the classic row-by-row behaviour. SQL Server 2019+ can
   inline simple scalar UDFs automatically ("Froid"); docs/PERFORMANCE.md
   discusses that, and why relying on it is still risky.
   ----------------------------------------------------------------------------- */
CREATE OR ALTER FUNCTION perf.fn_ClaimBalanceAsOf (@ClaimId int, @AsOfDate date)
RETURNS decimal(12,2)
WITH INLINE = OFF
AS
BEGIN
    DECLARE @Charge decimal(12,2), @Paid decimal(12,2), @Adjusted decimal(12,2);
    SELECT @Charge = TotalCharge FROM dbo.Claims WHERE ClaimId = @ClaimId;
    SELECT @Paid = ISNULL(SUM(Amount), 0) FROM dbo.Payments WHERE ClaimId = @ClaimId AND PaymentDate <= @AsOfDate;
    SELECT @Adjusted = ISNULL(SUM(Amount), 0) FROM dbo.Adjustments WHERE ClaimId = @ClaimId AND AdjustmentDate <= @AsOfDate;
    RETURN @Charge - @Paid - @Adjusted;
END;
GO

CREATE OR ALTER PROCEDURE perf.usp_Report_ClaimAging_Baseline
    @AsOfDate date
AS
BEGIN
    SET NOCOUNT ON;

    SELECT py.PayerId, py.PayerName,
           COUNT(*) AS OpenClaims,
           SUM(CASE WHEN DATEDIFF(DAY, x.SubmittedDate, @AsOfDate) <= 30 THEN x.Balance ELSE 0 END) AS Days0To30,
           SUM(CASE WHEN DATEDIFF(DAY, x.SubmittedDate, @AsOfDate) BETWEEN 31 AND 60 THEN x.Balance ELSE 0 END) AS Days31To60,
           SUM(CASE WHEN DATEDIFF(DAY, x.SubmittedDate, @AsOfDate) BETWEEN 61 AND 90 THEN x.Balance ELSE 0 END) AS Days61To90,
           SUM(CASE WHEN DATEDIFF(DAY, x.SubmittedDate, @AsOfDate) BETWEEN 91 AND 120 THEN x.Balance ELSE 0 END) AS Days91To120,
           SUM(CASE WHEN DATEDIFF(DAY, x.SubmittedDate, @AsOfDate) > 120 THEN x.Balance ELSE 0 END) AS Over120,
           SUM(x.Balance) AS TotalBalance
    FROM (SELECT c.PayerId, c.SubmittedDate, perf.fn_ClaimBalanceAsOf(c.ClaimId, @AsOfDate) AS Balance
          FROM dbo.Claims AS c
          WHERE c.SubmittedDate <= @AsOfDate AND c.StatusCode <> 'Voided') AS x
    JOIN dbo.InsurancePayers AS py ON py.PayerId = x.PayerId
    WHERE x.Balance > 0
    GROUP BY py.PayerId, py.PayerName
    ORDER BY py.PayerName;
END;
GO

/* -----------------------------------------------------------------------------
   Baseline 2b: the same function and query with inlining allowed.
   perf.fn_ClaimBalanceAsOf is eligible for scalar UDF inlining
   (sys.sql_modules.is_inlineable = 1); only its INLINE = OFF option stops it.
   This copy leaves inlining on, so the measurements show what SQL Server 2019+
   recovers on its own compared with the set-based procedure.
   ----------------------------------------------------------------------------- */
CREATE OR ALTER FUNCTION perf.fn_ClaimBalanceAsOf_Inlineable (@ClaimId int, @AsOfDate date)
RETURNS decimal(12,2)
WITH INLINE = ON
AS
BEGIN
    DECLARE @Charge decimal(12,2), @Paid decimal(12,2), @Adjusted decimal(12,2);
    SELECT @Charge = TotalCharge FROM dbo.Claims WHERE ClaimId = @ClaimId;
    SELECT @Paid = ISNULL(SUM(Amount), 0) FROM dbo.Payments WHERE ClaimId = @ClaimId AND PaymentDate <= @AsOfDate;
    SELECT @Adjusted = ISNULL(SUM(Amount), 0) FROM dbo.Adjustments WHERE ClaimId = @ClaimId AND AdjustmentDate <= @AsOfDate;
    RETURN @Charge - @Paid - @Adjusted;
END;
GO

CREATE OR ALTER PROCEDURE perf.usp_Report_ClaimAging_InlinedUdf
    @AsOfDate date
AS
BEGIN
    SET NOCOUNT ON;

    SELECT py.PayerId, py.PayerName,
           COUNT(*) AS OpenClaims,
           SUM(CASE WHEN DATEDIFF(DAY, x.SubmittedDate, @AsOfDate) <= 30 THEN x.Balance ELSE 0 END) AS Days0To30,
           SUM(CASE WHEN DATEDIFF(DAY, x.SubmittedDate, @AsOfDate) BETWEEN 31 AND 60 THEN x.Balance ELSE 0 END) AS Days31To60,
           SUM(CASE WHEN DATEDIFF(DAY, x.SubmittedDate, @AsOfDate) BETWEEN 61 AND 90 THEN x.Balance ELSE 0 END) AS Days61To90,
           SUM(CASE WHEN DATEDIFF(DAY, x.SubmittedDate, @AsOfDate) BETWEEN 91 AND 120 THEN x.Balance ELSE 0 END) AS Days91To120,
           SUM(CASE WHEN DATEDIFF(DAY, x.SubmittedDate, @AsOfDate) > 120 THEN x.Balance ELSE 0 END) AS Over120,
           SUM(x.Balance) AS TotalBalance
    FROM (SELECT c.PayerId, c.SubmittedDate, perf.fn_ClaimBalanceAsOf_Inlineable(c.ClaimId, @AsOfDate) AS Balance
          FROM dbo.Claims AS c
          WHERE c.SubmittedDate <= @AsOfDate AND c.StatusCode <> 'Voided') AS x
    JOIN dbo.InsurancePayers AS py ON py.PayerId = x.PayerId
    WHERE x.Balance > 0
    GROUP BY py.PayerId, py.PayerName
    ORDER BY py.PayerName;
END;
GO
