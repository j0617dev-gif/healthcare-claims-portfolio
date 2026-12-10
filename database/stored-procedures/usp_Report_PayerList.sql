/* =============================================================================
   dbo.usp_Report_PayerList
   Available and default values for the multi-value "Payer" parameter of the
   SSRS reports. The reports pass the selected ids to the report procedures as
   a comma-separated list: =Join(Parameters!PayerIds.Value, ",").

   A separate procedure (instead of dbo.usp_Lookups_GetAll) because an SSRS
   dataset reads only the first result set.
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Report_PayerList
AS
BEGIN
    SET NOCOUNT ON;

    SELECT PayerId, PayerName, PayerType
    FROM dbo.InsurancePayers
    ORDER BY PayerName;
END;
GO
