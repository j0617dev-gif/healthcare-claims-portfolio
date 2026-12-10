/* =============================================================================
   dbo.usp_Dashboard_GetSummary
   Headline figures for the revenue dashboard, based on current balances.
     1. one row of KPIs
     2. open claims and balance by status
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Dashboard_GetSummary
    @AsOfDate date = NULL     -- default: today
AS
BEGIN
    SET NOCOUNT ON;

    SET @AsOfDate = ISNULL(@AsOfDate, CAST(SYSDATETIME() AS date));

    DECLARE @MonthStart      date = DATEFROMPARTS(YEAR(@AsOfDate), MONTH(@AsOfDate), 1);
    DECLARE @PriorMonthStart date = DATEADD(MONTH, -1, @MonthStart);
    DECLARE @PriorMonthEnd   date = EOMONTH(@PriorMonthStart);
    DECLARE @Last90Start     date = DATEADD(DAY, -90, @AsOfDate);

    -- 1. KPIs
    SELECT
        (SELECT COUNT(*)
         FROM dbo.Claims AS c JOIN dbo.ClaimStatuses AS cs ON cs.StatusCode = c.StatusCode
         WHERE cs.IsOpen = 1 AND c.BalanceAmount > 0)                                     AS OpenClaims,
        (SELECT ISNULL(SUM(c.BalanceAmount), 0)
         FROM dbo.Claims AS c JOIN dbo.ClaimStatuses AS cs ON cs.StatusCode = c.StatusCode
         WHERE cs.IsOpen = 1)                                                             AS OpenBalance,
        (SELECT ISNULL(SUM(c.BalanceAmount), 0)
         FROM dbo.Claims AS c JOIN dbo.ClaimStatuses AS cs ON cs.StatusCode = c.StatusCode
         WHERE cs.IsOpen = 1 AND c.SubmittedDate < DATEADD(DAY, -90, @AsOfDate))          AS BalanceOver90Days,
        (SELECT COUNT(*) FROM dbo.Claims WHERE StatusCode = 'Denied')                     AS DeniedClaims,
        (SELECT ISNULL(SUM(BalanceAmount), 0) FROM dbo.Claims WHERE StatusCode = 'Denied') AS DeniedBalance,
        (SELECT ISNULL(SUM(Amount), 0) FROM dbo.Payments
         WHERE PaymentDate BETWEEN @MonthStart AND @AsOfDate)                             AS PaymentsMonthToDate,
        (SELECT ISNULL(SUM(Amount), 0) FROM dbo.Payments
         WHERE PaymentDate BETWEEN @PriorMonthStart AND @PriorMonthEnd)                   AS PaymentsPriorMonth,
        (SELECT CAST(100.0 * SUM(CASE WHEN DenialReasonCode IS NOT NULL THEN 1 ELSE 0 END)
                     / NULLIF(COUNT(*), 0) AS decimal(5,1))
         FROM dbo.Claims
         WHERE SubmittedDate BETWEEN DATEADD(DAY, -180, @AsOfDate) AND @Last90Start
           AND StatusCode <> 'Voided')                                                    AS DenialRatePct,
        @AsOfDate                                                                         AS AsOfDate;

    -- 2. By status
    SELECT cs.StatusCode,
           cs.DisplayName AS StatusName,
           cs.IsOpen,
           COUNT(c.ClaimId) AS ClaimCount,
           ISNULL(SUM(c.BalanceAmount), 0) AS Balance
    FROM dbo.ClaimStatuses AS cs
    LEFT JOIN dbo.Claims AS c ON c.StatusCode = cs.StatusCode
    GROUP BY cs.StatusCode, cs.DisplayName, cs.IsOpen, cs.SortOrder
    ORDER BY cs.SortOrder;
END;
GO
