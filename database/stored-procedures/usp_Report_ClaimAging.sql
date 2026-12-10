/* =============================================================================
   dbo.usp_Report_ClaimAging
   Insurance accounts-receivable aging as of a given date.

   The balance is rebuilt "as of" @AsOfDate from payments and adjustments dated
   on or before that date. That makes a month-end aging report correct even
   when it is run weeks later, instead of showing today's balances under last
   month's heading.

   Buckets are based on days since submission (default) or since the date of
   service.
       0-30 | 31-60 | 61-90 | 91-120 | over 120

   @Detail = 'Payer'    -> one row per payer (dashboard, API)
   @Detail = 'Provider' -> one row per payer + provider (SSRS drill-down)

   Used by: GET /api/reports/aging, SSRS "Claim Aging" report.
   Simplification: voided claims are excluded from every as-of date.
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Report_ClaimAging
    @AsOfDate    date         = NULL,         -- default: today
    @PayerIds    varchar(max) = NULL,         -- comma-separated PayerIds; NULL or '' = all payers
    @AgingBasis  varchar(10)  = 'Submitted',  -- 'Submitted' | 'Service'
    @Detail      varchar(10)  = 'Payer'       -- 'Payer' | 'Provider'
AS
BEGIN
    SET NOCOUNT ON;

    SET @AsOfDate = ISNULL(@AsOfDate, CAST(SYSDATETIME() AS date));

    IF @AgingBasis NOT IN ('Submitted', 'Service')
        THROW 50400, N'AgingBasis must be Submitted or Service.', 1;
    IF @Detail NOT IN ('Payer', 'Provider')
        THROW 50400, N'Detail must be Payer or Provider.', 1;

    CREATE TABLE #Payers (PayerId int NOT NULL PRIMARY KEY);
    IF NULLIF(LTRIM(RTRIM(@PayerIds)), '') IS NULL
        INSERT #Payers (PayerId) SELECT PayerId FROM dbo.InsurancePayers;
    ELSE
        INSERT #Payers (PayerId) SELECT Id FROM dbo.fn_SplitIntList(@PayerIds);

    /* Open claims and their balance as of the date. Payments and adjustments
       are aggregated once each (one pass over the covering indexes), then
       joined - not looked up claim by claim. Only claims with a balance are
       kept: most claims are paid off, and writing them to #Balances only to
       delete them again took about 40% of this procedure's time
       (docs/PERFORMANCE.md). */
    WITH PaidAsOf AS
    (
        SELECT p.ClaimId, SUM(p.Amount) AS Paid
        FROM dbo.Payments AS p
        WHERE p.PaymentDate <= @AsOfDate
        GROUP BY p.ClaimId
    ),
    AdjustedAsOf AS
    (
        SELECT a.ClaimId, SUM(a.Amount) AS Adjusted
        FROM dbo.Adjustments AS a
        WHERE a.AdjustmentDate <= @AsOfDate
        GROUP BY a.ClaimId
    ),
    ClaimBalances AS
    (
        SELECT c.ClaimId,
               c.PayerId,
               c.ProviderId,
               c.TotalCharge - ISNULL(pa.Paid, 0) - ISNULL(ad.Adjusted, 0) AS Balance,
               DATEDIFF(DAY, CASE WHEN @AgingBasis = 'Service' THEN c.ServiceFromDate ELSE c.SubmittedDate END,
                        @AsOfDate) AS DaysOutstanding
        FROM dbo.Claims AS c
        JOIN #Payers AS fp ON fp.PayerId = c.PayerId
        LEFT JOIN PaidAsOf AS pa ON pa.ClaimId = c.ClaimId
        LEFT JOIN AdjustedAsOf AS ad ON ad.ClaimId = c.ClaimId
        WHERE c.SubmittedDate <= @AsOfDate
          AND c.StatusCode <> 'Voided'
    )
    SELECT ClaimId, PayerId, ProviderId, Balance, DaysOutstanding
    INTO #Balances
    FROM ClaimBalances
    WHERE Balance > 0;

    SELECT py.PayerId,
           py.PayerName,
           py.PayerType,
           CASE WHEN @Detail = 'Provider' THEN pr.ProviderId END   AS ProviderId,
           CASE WHEN @Detail = 'Provider' THEN pr.ProviderName END AS ProviderName,
           COUNT(*)                                                         AS OpenClaims,
           SUM(CASE WHEN b.DaysOutstanding <= 30 THEN b.Balance ELSE 0 END)                   AS Days0To30,
           SUM(CASE WHEN b.DaysOutstanding BETWEEN 31 AND 60 THEN b.Balance ELSE 0 END)       AS Days31To60,
           SUM(CASE WHEN b.DaysOutstanding BETWEEN 61 AND 90 THEN b.Balance ELSE 0 END)       AS Days61To90,
           SUM(CASE WHEN b.DaysOutstanding BETWEEN 91 AND 120 THEN b.Balance ELSE 0 END)      AS Days91To120,
           SUM(CASE WHEN b.DaysOutstanding > 120 THEN b.Balance ELSE 0 END)                   AS Over120,
           SUM(b.Balance)                                                                     AS TotalBalance,
           CAST(SUM(b.Balance * b.DaysOutstanding) / NULLIF(SUM(b.Balance), 0) AS decimal(9,1)) AS WeightedAverageDays,
           CAST(100.0 * SUM(CASE WHEN b.DaysOutstanding > 90 THEN b.Balance ELSE 0 END)
                / NULLIF(SUM(b.Balance), 0) AS decimal(5,1))                                  AS PercentOver90
    FROM #Balances AS b
    JOIN dbo.InsurancePayers AS py ON py.PayerId = b.PayerId
    LEFT JOIN dbo.Providers AS pr ON pr.ProviderId = b.ProviderId AND @Detail = 'Provider'
    GROUP BY py.PayerId, py.PayerName, py.PayerType,
             CASE WHEN @Detail = 'Provider' THEN pr.ProviderId END,
             CASE WHEN @Detail = 'Provider' THEN pr.ProviderName END
    ORDER BY py.PayerName, ProviderName;
END;
GO
