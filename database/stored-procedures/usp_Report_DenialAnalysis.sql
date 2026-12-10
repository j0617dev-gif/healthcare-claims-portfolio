/* =============================================================================
   dbo.usp_Report_DenialAnalysis
   Denial rates and reasons for claims submitted in a date range.

   A claim counts as "denied" if it was denied at any point (DenialReasonCode is
   set), even if it was later appealed and paid.

   Two different "denial came back" measures:
     AppealsOverturned / AppealOverturnRatePct
         appealed (status history has 'Appealed') and now Paid or PartiallyPaid,
         divided by claims appealed: how often appeals succeed.
     ClaimsRecovered / DenialRecoveryRatePct
         denied and now Paid or PartiallyPaid by any route (appeal, or a
         corrected claim resubmitted without an appeal), divided by claims denied.

   @Detail = 'Payer'  -> one row per payer: submitted, denied, denial rate,
                         appeals and their outcome, recovery, and the payer's
                         rank by denial rate.
   @Detail = 'Reason' -> one row per payer + denial reason, with the reason's
                         share of that payer's denials and its rank within the
                         payer (DENSE_RANK) - used by the SSRS drill-down.

   Used by: GET /api/reports/denials, SSRS "Claim Denial Analysis".
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Report_DenialAnalysis
    @FromDate  date,
    @ToDate    date,
    @PayerIds  varchar(max) = NULL,       -- comma-separated PayerIds; NULL or '' = all payers
    @Detail    varchar(10)  = 'Payer'     -- 'Payer' | 'Reason'
AS
BEGIN
    SET NOCOUNT ON;

    IF @FromDate IS NULL OR @ToDate IS NULL
        THROW 50400, N'FromDate and ToDate are required.', 1;
    IF @FromDate > @ToDate
        THROW 50400, N'FromDate must be on or before ToDate.', 1;
    IF @Detail NOT IN ('Payer', 'Reason')
        THROW 50400, N'Detail must be Payer or Reason.', 1;

    CREATE TABLE #Payers (PayerId int NOT NULL PRIMARY KEY);
    IF NULLIF(LTRIM(RTRIM(@PayerIds)), '') IS NULL
        INSERT #Payers (PayerId) SELECT PayerId FROM dbo.InsurancePayers;
    ELSE
        INSERT #Payers (PayerId) SELECT Id FROM dbo.fn_SplitIntList(@PayerIds);

    -- Claims in scope, read once from IX_Claims_SubmittedDate.
    SELECT c.ClaimId, c.PayerId, c.StatusCode, c.TotalCharge, c.BalanceAmount, c.DenialReasonCode,
           CASE WHEN c.DenialReasonCode IS NOT NULL
                     AND EXISTS (SELECT 1 FROM dbo.ClaimStatusHistory AS h
                                 WHERE h.ClaimId = c.ClaimId AND h.ToStatusCode = 'Appealed')
                THEN 1 ELSE 0 END AS WasAppealed
    INTO #Scope
    FROM dbo.Claims AS c
    JOIN #Payers AS fp ON fp.PayerId = c.PayerId
    WHERE c.SubmittedDate BETWEEN @FromDate AND @ToDate
      AND c.StatusCode <> 'Voided';

    IF @Detail = 'Payer'
    BEGIN
        WITH PayerTotals AS
        (
            SELECT s.PayerId,
                   COUNT(*) AS ClaimsSubmitted,
                   SUM(s.TotalCharge) AS ChargesSubmitted,
                   SUM(CASE WHEN s.DenialReasonCode IS NOT NULL THEN 1 ELSE 0 END) AS ClaimsDenied,
                   SUM(CASE WHEN s.DenialReasonCode IS NOT NULL THEN s.TotalCharge ELSE 0 END) AS DeniedCharges,
                   SUM(CASE WHEN s.StatusCode = 'Denied' THEN 1 ELSE 0 END) AS StillDenied,
                   SUM(CASE WHEN s.StatusCode = 'Denied' THEN s.BalanceAmount ELSE 0 END) AS StillDeniedBalance,
                   SUM(s.WasAppealed) AS ClaimsAppealed,
                   SUM(CASE WHEN s.WasAppealed = 1 AND s.StatusCode IN ('Paid', 'PartiallyPaid')
                            THEN 1 ELSE 0 END) AS AppealsOverturned,
                   SUM(CASE WHEN s.DenialReasonCode IS NOT NULL AND s.StatusCode IN ('Paid', 'PartiallyPaid')
                            THEN 1 ELSE 0 END) AS ClaimsRecovered
            FROM #Scope AS s
            GROUP BY s.PayerId
        )
        SELECT py.PayerId,
               py.PayerName,
               py.PayerType,
               t.ClaimsSubmitted,
               t.ChargesSubmitted,
               t.ClaimsDenied,
               t.DeniedCharges,
               CAST(100.0 * t.ClaimsDenied / NULLIF(t.ClaimsSubmitted, 0) AS decimal(5,1)) AS DenialRatePct,
               t.ClaimsAppealed,
               t.AppealsOverturned,
               CAST(100.0 * t.AppealsOverturned / NULLIF(t.ClaimsAppealed, 0) AS decimal(5,1)) AS AppealOverturnRatePct,
               t.ClaimsRecovered,
               CAST(100.0 * t.ClaimsRecovered / NULLIF(t.ClaimsDenied, 0) AS decimal(5,1)) AS DenialRecoveryRatePct,
               t.StillDenied,
               t.StillDeniedBalance,
               RANK() OVER (ORDER BY 1.0 * t.ClaimsDenied / NULLIF(t.ClaimsSubmitted, 0) DESC) AS DenialRateRank
        FROM PayerTotals AS t
        JOIN dbo.InsurancePayers AS py ON py.PayerId = t.PayerId
        ORDER BY DenialRateRank, py.PayerName;
        RETURN;
    END;

    -- @Detail = 'Reason'
    WITH ByReason AS
    (
        SELECT s.PayerId,
               s.DenialReasonCode,
               COUNT(*)             AS ClaimsDenied,
               SUM(s.TotalCharge)   AS DeniedCharges,
               SUM(CASE WHEN s.StatusCode = 'Denied' THEN s.BalanceAmount ELSE 0 END) AS StillDeniedBalance
        FROM #Scope AS s
        WHERE s.DenialReasonCode IS NOT NULL
        GROUP BY s.PayerId, s.DenialReasonCode
    ),
    Submitted AS
    (
        SELECT PayerId, COUNT(*) AS ClaimsSubmitted FROM #Scope GROUP BY PayerId
    )
    SELECT py.PayerId,
           py.PayerName,
           sub.ClaimsSubmitted                                     AS PayerClaimsSubmitted,
           SUM(r.ClaimsDenied) OVER (PARTITION BY r.PayerId)       AS PayerClaimsDenied,
           CAST(100.0 * SUM(r.ClaimsDenied) OVER (PARTITION BY r.PayerId)
                / NULLIF(sub.ClaimsSubmitted, 0) AS decimal(5,1))  AS PayerDenialRatePct,
           r.DenialReasonCode,
           rc.Description                                          AS ReasonDescription,
           rc.Category                                             AS ReasonCategory,
           r.ClaimsDenied,
           r.DeniedCharges,
           r.StillDeniedBalance,
           CAST(100.0 * r.ClaimsDenied / SUM(r.ClaimsDenied) OVER (PARTITION BY r.PayerId) AS decimal(5,1)) AS ShareOfPayerDenialsPct,
           DENSE_RANK() OVER (PARTITION BY r.PayerId ORDER BY r.ClaimsDenied DESC)    AS ReasonRankForPayer
    FROM ByReason AS r
    JOIN Submitted AS sub ON sub.PayerId = r.PayerId
    JOIN dbo.InsurancePayers AS py ON py.PayerId = r.PayerId
    JOIN dbo.AdjustmentReasonCodes AS rc ON rc.ReasonCode = r.DenialReasonCode
    ORDER BY py.PayerName, ReasonRankForPayer, r.DenialReasonCode;
END;
GO
