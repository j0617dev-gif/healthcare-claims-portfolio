/* =============================================================================
   050_functions.sql

   dbo.fn_SplitIntList - turns '1,4,7' into rows (1), (4), (7).
   Used by report procedures whose SSRS parameters allow several payers
   (SSRS passes them with =Join(Parameters!PayerIds.Value, ",")).

   It is an INLINE table-valued function: the optimizer expands it into the
   calling query like a view, so it gets proper cardinality estimates, unlike a
   multi-statement function or a scalar UDF.
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER FUNCTION dbo.fn_SplitIntList (@List varchar(max))
RETURNS TABLE
AS
RETURN
    SELECT DISTINCT TRY_CAST(LTRIM(RTRIM(s.value)) AS int) AS Id
    FROM STRING_SPLIT(@List, ',') AS s
    WHERE TRY_CAST(LTRIM(RTRIM(s.value)) AS int) IS NOT NULL;
GO
