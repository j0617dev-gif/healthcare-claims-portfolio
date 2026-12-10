/* =============================================================================
   dbo.usp_Report_MonthlyRevenue
   Monthly revenue cycle summary:
     charges   - claims submitted in the month (by submission date)
     payments  - cash posted in the month (payer + patient)
     contractual adjustments and patient-responsibility transfers in the month
     net collection rate = payments / (charges - contractual adjustments)

   @Detail = 'Month' -> one row per month, with window-function trends:
                         prior month (LAG), change %, year-to-date running
                         total, 3-month moving average.
   @Detail = 'Payer' -> one row per month + payer, with each payer's share of the
                         month (SUM() OVER (PARTITION BY month)) and rank (RANK()).

   Window edge effect: LAG, YTD and the moving average need months before
   @FromMonth. The calculation therefore starts at January of @FromMonth's year
   (and at least 2 months earlier), and only the requested months are returned.

   Used by: GET /api/reports/revenue, dashboard, SSRS "Monthly Revenue Summary".
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Report_MonthlyRevenue
    @FromMonth  date,
    @ToMonth    date,
    @PayerIds   varchar(max) = NULL,      -- comma-separated PayerIds; NULL or '' = all payers
    @Detail     varchar(10)  = 'Month'    -- 'Month' | 'Payer'
AS
BEGIN
    SET NOCOUNT ON;

    IF @FromMonth IS NULL OR @ToMonth IS NULL
        THROW 50400, N'FromMonth and ToMonth are required.', 1;
    IF @Detail NOT IN ('Month', 'Payer')
        THROW 50400, N'Detail must be Month or Payer.', 1;

    DECLARE @From date = DATEFROMPARTS(YEAR(@FromMonth), MONTH(@FromMonth), 1);
    DECLARE @To   date = DATEFROMPARTS(YEAR(@ToMonth), MONTH(@ToMonth), 1);

    IF @From > @To
        THROW 50400, N'FromMonth must be on or before ToMonth.', 1;
    IF DATEDIFF(MONTH, @From, @To) > 59
        THROW 50400, N'The range can be at most 60 months.', 1;

    DECLARE @CalcFrom date = LEAST(DATEFROMPARTS(YEAR(@From), 1, 1), DATEADD(MONTH, -2, @From));
    DECLARE @CalcTo   date = EOMONTH(@To);

    CREATE TABLE #Payers (PayerId int NOT NULL PRIMARY KEY);
    IF NULLIF(LTRIM(RTRIM(@PayerIds)), '') IS NULL
        INSERT #Payers (PayerId) SELECT PayerId FROM dbo.InsurancePayers;
    ELSE
        INSERT #Payers (PayerId) SELECT Id FROM dbo.fn_SplitIntList(@PayerIds);

    /* Month x payer grid, so months with no activity still show as zero. */
    SELECT DATEADD(MONTH, m.value, @CalcFrom) AS MonthStart, p.PayerId
    INTO #Grid
    FROM GENERATE_SERIES(0, DATEDIFF(MONTH, @CalcFrom, @To)) AS m
    CROSS JOIN #Payers AS p;

    WITH Charges AS
    (
        SELECT DATEFROMPARTS(YEAR(c.SubmittedDate), MONTH(c.SubmittedDate), 1) AS MonthStart,
               c.PayerId,
               COUNT(*)           AS ClaimsSubmitted,
               SUM(c.TotalCharge) AS GrossCharges
        FROM dbo.Claims AS c
        JOIN #Payers AS fp ON fp.PayerId = c.PayerId
        WHERE c.SubmittedDate BETWEEN @CalcFrom AND @CalcTo
          AND c.StatusCode <> 'Voided'
        GROUP BY DATEFROMPARTS(YEAR(c.SubmittedDate), MONTH(c.SubmittedDate), 1), c.PayerId
    ),
    Cash AS
    (
        SELECT DATEFROMPARTS(YEAR(p.PaymentDate), MONTH(p.PaymentDate), 1) AS MonthStart,
               c.PayerId,
               SUM(p.Amount) AS Payments
        FROM dbo.Payments AS p
        JOIN dbo.Claims AS c ON c.ClaimId = p.ClaimId
        JOIN #Payers AS fp ON fp.PayerId = c.PayerId
        WHERE p.PaymentDate BETWEEN @CalcFrom AND @CalcTo
        GROUP BY DATEFROMPARTS(YEAR(p.PaymentDate), MONTH(p.PaymentDate), 1), c.PayerId
    ),
    Adj AS
    (
        SELECT DATEFROMPARTS(YEAR(a.AdjustmentDate), MONTH(a.AdjustmentDate), 1) AS MonthStart,
               c.PayerId,
               SUM(CASE WHEN rc.GroupCode = 'PR' THEN 0 ELSE a.Amount END) AS ContractualAdjustments,
               SUM(CASE WHEN rc.GroupCode = 'PR' THEN a.Amount ELSE 0 END) AS PatientResponsibility
        FROM dbo.Adjustments AS a
        JOIN dbo.AdjustmentReasonCodes AS rc ON rc.ReasonCode = a.ReasonCode
        JOIN dbo.Claims AS c ON c.ClaimId = a.ClaimId
        JOIN #Payers AS fp ON fp.PayerId = c.PayerId
        WHERE a.AdjustmentDate BETWEEN @CalcFrom AND @CalcTo
        GROUP BY DATEFROMPARTS(YEAR(a.AdjustmentDate), MONTH(a.AdjustmentDate), 1), c.PayerId
    )
    SELECT g.MonthStart,
           g.PayerId,
           ISNULL(ch.ClaimsSubmitted, 0)        AS ClaimsSubmitted,
           ISNULL(ch.GrossCharges, 0)           AS GrossCharges,
           ISNULL(ca.Payments, 0)               AS Payments,
           ISNULL(ad.ContractualAdjustments, 0) AS ContractualAdjustments,
           ISNULL(ad.PatientResponsibility, 0)  AS PatientResponsibility
    INTO #MonthPayer
    FROM #Grid AS g
    LEFT JOIN Charges AS ch ON ch.MonthStart = g.MonthStart AND ch.PayerId = g.PayerId
    LEFT JOIN Cash    AS ca ON ca.MonthStart = g.MonthStart AND ca.PayerId = g.PayerId
    LEFT JOIN Adj     AS ad ON ad.MonthStart = g.MonthStart AND ad.PayerId = g.PayerId;

    IF @Detail = 'Payer'
    BEGIN
        SELECT mp.MonthStart,
               CONVERT(char(7), mp.MonthStart, 126) AS MonthLabel,
               mp.PayerId,
               py.PayerName,
               py.PayerType,
               mp.ClaimsSubmitted,
               mp.GrossCharges,
               mp.Payments,
               mp.ContractualAdjustments,
               mp.PatientResponsibility,
               CAST(100.0 * mp.Payments / NULLIF(mp.GrossCharges - mp.ContractualAdjustments, 0) AS decimal(7,1)) AS NetCollectionRatePct,
               CAST(100.0 * mp.Payments / NULLIF(SUM(mp.Payments) OVER (PARTITION BY mp.MonthStart), 0) AS decimal(5,1)) AS ShareOfMonthPaymentsPct,
               RANK() OVER (PARTITION BY mp.MonthStart ORDER BY mp.Payments DESC) AS PaymentsRankInMonth
        FROM #MonthPayer AS mp
        JOIN dbo.InsurancePayers AS py ON py.PayerId = mp.PayerId
        WHERE mp.MonthStart BETWEEN @From AND @To
        ORDER BY mp.MonthStart, PaymentsRankInMonth, py.PayerName;
        RETURN;
    END;

    WITH Monthly AS
    (
        SELECT MonthStart,
               SUM(ClaimsSubmitted)        AS ClaimsSubmitted,
               SUM(GrossCharges)           AS GrossCharges,
               SUM(Payments)               AS Payments,
               SUM(ContractualAdjustments) AS ContractualAdjustments,
               SUM(PatientResponsibility)  AS PatientResponsibility
        FROM #MonthPayer
        GROUP BY MonthStart
    ),
    Trended AS
    (
        SELECT m.*,
               LAG(m.Payments) OVER (ORDER BY m.MonthStart) AS PaymentsPriorMonth,
               SUM(m.Payments) OVER (PARTITION BY YEAR(m.MonthStart) ORDER BY m.MonthStart
                                     ROWS UNBOUNDED PRECEDING) AS PaymentsYearToDate,
               AVG(m.Payments) OVER (ORDER BY m.MonthStart
                                     ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) AS PaymentsThreeMonthAvg
        FROM Monthly AS m
    )
    SELECT MonthStart,
           CONVERT(char(7), MonthStart, 126) AS MonthLabel,
           ClaimsSubmitted,
           GrossCharges,
           Payments,
           ContractualAdjustments,
           PatientResponsibility,
           CAST(100.0 * Payments / NULLIF(GrossCharges - ContractualAdjustments, 0) AS decimal(7,1)) AS NetCollectionRatePct,
           PaymentsPriorMonth,
           CAST(100.0 * (Payments - PaymentsPriorMonth) / NULLIF(PaymentsPriorMonth, 0) AS decimal(7,1)) AS PaymentsChangePct,
           PaymentsYearToDate,
           CAST(PaymentsThreeMonthAvg AS decimal(14,2)) AS PaymentsThreeMonthAvg
    FROM Trended
    WHERE MonthStart BETWEEN @From AND @To
    ORDER BY MonthStart;
END;
GO
