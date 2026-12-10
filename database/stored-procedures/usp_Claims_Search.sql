/* =============================================================================
   dbo.usp_Claims_Search
   Server-side filtering, sorting and paging for the claims search page.

   Every filter is optional (a "catch-all" search). A static query like
       WHERE (@PayerId IS NULL OR c.PayerId = @PayerId) AND ...
   gets one cached plan that must work for every combination of filters, so it
   usually scans. Instead the procedure builds a WHERE clause containing only
   the filters that were supplied, and runs it with sp_executesql:
     * values are still passed as parameters, so there is no SQL injection and
       plans are reused for the same filter combination;
     * each filter combination gets its own plan, which can seek the right index.
   The sort column comes from an allow-list, never from caller text.

   Permissions: dynamic SQL does not take part in ownership chaining, so it would
   run with the caller's own permissions and the API's role (claims_api, EXECUTE
   only) would need SELECT on five tables. WITH EXECUTE AS OWNER runs the
   procedure, including the dynamic batch, as its owner instead. That is safe here
   because the batch text is built only from fixed fragments and the allow-listed
   sort column; every caller value is passed as a parameter. Verified by
   tests/api/Run-ApiTests.ps1 -LeastPrivilegeLogin.
   database/performance-tests/Measure-QueryPerformance.ps1 compares this with
   the static version (perf.usp_Claims_Search_Baseline); see docs/PERFORMANCE.md.

   Error numbers: 50400 = invalid input (the API returns HTTP 400).
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Claims_Search
    @ClaimNumber    varchar(20)   = NULL,   -- exact match
    @PatientSearch  nvarchar(50)  = NULL,   -- MRN (exact) or start of the patient's last name
    @PayerId        int           = NULL,
    @ProviderId     int           = NULL,
    @StatusCode     varchar(20)   = NULL,
    @ServiceFrom    date          = NULL,
    @ServiceTo      date          = NULL,
    @MinBalance     decimal(12,2) = NULL,
    @SortColumn     varchar(30)   = 'ServiceFromDate',
    @SortDirection  varchar(4)    = 'DESC',
    @PageNumber     int           = 1,
    @PageSize       int           = 25,
    @TotalCount     int           = NULL OUTPUT
WITH EXECUTE AS OWNER
AS
BEGIN
    SET NOCOUNT ON;

    /* ---- Validate input ---- */
    IF @PageNumber IS NULL OR @PageNumber < 1
        THROW 50400, N'PageNumber must be 1 or greater.', 1;
    IF @PageSize IS NULL OR @PageSize NOT BETWEEN 1 AND 100
        THROW 50400, N'PageSize must be between 1 and 100.', 1;
    IF @ServiceFrom > @ServiceTo
        THROW 50400, N'The service "from" date must be on or before the "to" date.', 1;
    IF @SortDirection NOT IN ('ASC', 'DESC')
        THROW 50400, N'SortDirection must be ASC or DESC.', 1;

    DECLARE @Dir nvarchar(4) = CASE WHEN @SortDirection = 'ASC' THEN N'ASC' ELSE N'DESC' END;

    -- Allow-list of sortable columns. ClaimId is the tie-breaker so paging is stable.
    DECLARE @OrderBy nvarchar(300) =
        CASE @SortColumn
            WHEN 'ClaimNumber'     THEN CONCAT(N'c.ClaimNumber ', @Dir)
            WHEN 'PatientName'     THEN CONCAT(N'pt.LastName ', @Dir, N', pt.FirstName ', @Dir)
            WHEN 'PayerName'       THEN CONCAT(N'py.PayerName ', @Dir)
            WHEN 'ServiceFromDate' THEN CONCAT(N'c.ServiceFromDate ', @Dir)
            WHEN 'SubmittedDate'   THEN CONCAT(N'c.SubmittedDate ', @Dir)
            WHEN 'StatusCode'      THEN CONCAT(N'c.StatusCode ', @Dir)
            WHEN 'TotalCharge'     THEN CONCAT(N'c.TotalCharge ', @Dir)
            WHEN 'BalanceAmount'   THEN CONCAT(N'c.BalanceAmount ', @Dir)
        END;
    IF @OrderBy IS NULL
        THROW 50400, N'Unsupported sort column.', 1;
    SET @OrderBy = CONCAT(@OrderBy, N', c.ClaimId ', @Dir);

    -- Escape LIKE wildcards in user text so "%" or "_" are matched literally.
    DECLARE @PatientPrefix nvarchar(120) =
        CASE WHEN @PatientSearch IS NOT NULL
             THEN REPLACE(REPLACE(REPLACE(LTRIM(RTRIM(@PatientSearch)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_') + N'%'
        END;

    /* ---- Build the WHERE clause from the supplied filters only ---- */
    DECLARE @Where nvarchar(max) = N'';
    IF @ClaimNumber   IS NOT NULL SET @Where += N' AND c.ClaimNumber = @ClaimNumber';
    IF @PatientSearch IS NOT NULL SET @Where += N' AND (pt.MRN = @PatientSearch OR pt.LastName LIKE @PatientPrefix ESCAPE ''\'')';
    IF @PayerId       IS NOT NULL SET @Where += N' AND c.PayerId = @PayerId';
    IF @ProviderId    IS NOT NULL SET @Where += N' AND c.ProviderId = @ProviderId';
    IF @StatusCode    IS NOT NULL SET @Where += N' AND c.StatusCode = @StatusCode';
    IF @ServiceFrom   IS NOT NULL SET @Where += N' AND c.ServiceFromDate >= @ServiceFrom';
    IF @ServiceTo     IS NOT NULL SET @Where += N' AND c.ServiceFromDate <= @ServiceTo';
    IF @MinBalance    IS NOT NULL SET @Where += N' AND c.BalanceAmount >= @MinBalance';

    /* Count, then fetch one page. The page query finds the ClaimIds first
       ("deferred join") and only then joins the display columns, so OFFSET
       skips over narrow index rows instead of fully joined rows. Joins that the
       WHERE/ORDER BY do not use are removed by the optimizer because the
       foreign keys are trusted. */
    DECLARE @Sql nvarchar(max) = N'
SELECT @TotalCount = COUNT(*)
FROM dbo.Claims AS c
JOIN dbo.Patients AS pt ON pt.PatientId = c.PatientId
WHERE 1 = 1' + @Where + N';

WITH PageKeys AS
(
    SELECT c.ClaimId
    FROM dbo.Claims AS c
    JOIN dbo.Patients AS pt ON pt.PatientId = c.PatientId
    JOIN dbo.InsurancePayers AS py ON py.PayerId = c.PayerId
    WHERE 1 = 1' + @Where + N'
    ORDER BY ' + @OrderBy + N'
    OFFSET @Offset ROWS FETCH NEXT @PageSize ROWS ONLY
)
SELECT c.ClaimId,
       c.ClaimNumber,
       c.PatientId,
       pt.MRN,
       CONCAT(pt.LastName, N'', '', pt.FirstName) AS PatientName,
       c.ProviderId,
       pr.ProviderName,
       c.PayerId,
       py.PayerName,
       c.ServiceFromDate,
       c.SubmittedDate,
       c.StatusCode,
       cs.DisplayName AS StatusName,
       c.TotalCharge,
       c.PaidAmount,
       c.BalanceAmount
FROM PageKeys AS k
JOIN dbo.Claims AS c ON c.ClaimId = k.ClaimId
JOIN dbo.Patients AS pt ON pt.PatientId = c.PatientId
JOIN dbo.Providers AS pr ON pr.ProviderId = c.ProviderId
JOIN dbo.InsurancePayers AS py ON py.PayerId = c.PayerId
JOIN dbo.ClaimStatuses AS cs ON cs.StatusCode = c.StatusCode
ORDER BY ' + @OrderBy + N';';

    DECLARE @Offset int = (@PageNumber - 1) * @PageSize;

    EXEC sys.sp_executesql
        @Sql,
        N'@ClaimNumber varchar(20), @PatientSearch nvarchar(50), @PatientPrefix nvarchar(120),
          @PayerId int, @ProviderId int, @StatusCode varchar(20), @ServiceFrom date, @ServiceTo date,
          @MinBalance decimal(12,2), @Offset int, @PageSize int, @TotalCount int OUTPUT',
        @ClaimNumber   = @ClaimNumber,
        @PatientSearch = @PatientSearch,
        @PatientPrefix = @PatientPrefix,
        @PayerId       = @PayerId,
        @ProviderId    = @ProviderId,
        @StatusCode    = @StatusCode,
        @ServiceFrom   = @ServiceFrom,
        @ServiceTo     = @ServiceTo,
        @MinBalance    = @MinBalance,
        @Offset        = @Offset,
        @PageSize      = @PageSize,
        @TotalCount    = @TotalCount OUTPUT;
END;
GO
