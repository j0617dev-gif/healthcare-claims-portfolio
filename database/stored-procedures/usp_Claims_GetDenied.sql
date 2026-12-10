/* =============================================================================
   dbo.usp_Claims_GetDenied
   Denied-claims work queue: claims currently in Denied status, highest balance
   first, so staff work the most money first.

   This procedure deliberately uses a different technique from
   usp_Claims_Search: a static "optional filter" query with OPTION (RECOMPILE).
   RECOMPILE builds the plan with the actual parameter values, so the
   "@X IS NULL OR" branches are simplified away. That costs one compile per
   call, which is fine for a work queue opened a few times an hour; the search
   page, called constantly, uses dynamic SQL with plan reuse instead.

   The literal predicate StatusCode = 'Denied' matches the filtered index
   IX_Claims_Denied (a parameter would not).
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Claims_GetDenied
    @PayerId           int         = NULL,
    @DenialReasonCode  varchar(10) = NULL,
    @DeniedFrom        date        = NULL,
    @DeniedTo          date        = NULL,
    @PageNumber        int         = 1,
    @PageSize          int         = 25,
    @TotalCount        int         = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    IF @PageNumber IS NULL OR @PageNumber < 1
        THROW 50400, N'PageNumber must be 1 or greater.', 1;
    IF @PageSize IS NULL OR @PageSize NOT BETWEEN 1 AND 100
        THROW 50400, N'PageSize must be between 1 and 100.', 1;

    DECLARE @Today date = CAST(SYSDATETIME() AS date);

    SELECT @TotalCount = COUNT(*)
    FROM dbo.Claims AS c
    WHERE c.StatusCode = 'Denied'
      AND (@PayerId IS NULL OR c.PayerId = @PayerId)
      AND (@DenialReasonCode IS NULL OR c.DenialReasonCode = @DenialReasonCode)
      AND (@DeniedFrom IS NULL OR c.DeniedDate >= @DeniedFrom)
      AND (@DeniedTo IS NULL OR c.DeniedDate <= @DeniedTo)
    OPTION (RECOMPILE);

    SELECT c.ClaimId,
           c.ClaimNumber,
           pt.MRN,
           CONCAT(pt.LastName, N', ', pt.FirstName) AS PatientName,
           py.PayerName,
           c.DenialReasonCode,
           rc.Description AS DenialReasonDescription,
           rc.Category    AS DenialCategory,
           c.DeniedDate,
           DATEDIFF(DAY, c.DeniedDate, @Today) AS DaysSinceDenial,
           c.ServiceFromDate,
           c.TotalCharge,
           c.BalanceAmount
    FROM dbo.Claims AS c
    JOIN dbo.Patients AS pt ON pt.PatientId = c.PatientId
    JOIN dbo.InsurancePayers AS py ON py.PayerId = c.PayerId
    JOIN dbo.AdjustmentReasonCodes AS rc ON rc.ReasonCode = c.DenialReasonCode
    WHERE c.StatusCode = 'Denied'
      AND (@PayerId IS NULL OR c.PayerId = @PayerId)
      AND (@DenialReasonCode IS NULL OR c.DenialReasonCode = @DenialReasonCode)
      AND (@DeniedFrom IS NULL OR c.DeniedDate >= @DeniedFrom)
      AND (@DeniedTo IS NULL OR c.DeniedDate <= @DeniedTo)
    ORDER BY c.BalanceAmount DESC, c.DeniedDate, c.ClaimId
    OFFSET (@PageNumber - 1) * @PageSize ROWS FETCH NEXT @PageSize ROWS ONLY
    OPTION (RECOMPILE);
END;
GO
