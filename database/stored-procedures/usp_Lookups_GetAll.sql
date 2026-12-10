/* =============================================================================
   dbo.usp_Lookups_GetAll
   Reference data for drop-downs and filters, in one call (the API caches it):
     1. payers  2. providers  3. claim statuses  4. adjustment / denial reasons
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Lookups_GetAll
AS
BEGIN
    SET NOCOUNT ON;

    SELECT PayerId, PayerCode, PayerName, PayerType, IsActive
    FROM dbo.InsurancePayers
    ORDER BY PayerName;

    SELECT ProviderId, NPI, ProviderName, Specialty, IsActive
    FROM dbo.Providers
    ORDER BY ProviderName;

    SELECT StatusCode, DisplayName, Description, IsOpen, SortOrder
    FROM dbo.ClaimStatuses
    ORDER BY SortOrder;

    SELECT ReasonCode, GroupCode, Description, Category, IsDenial
    FROM dbo.AdjustmentReasonCodes
    ORDER BY IsDenial, ReasonCode;
END;
GO

/* Allowed manual status changes, used by the claim detail page to offer only
   the actions that are valid from the claim's current status. */
CREATE OR ALTER PROCEDURE dbo.usp_Lookups_GetStatusTransitions
AS
BEGIN
    SET NOCOUNT ON;

    SELECT t.FromStatusCode, t.ToStatusCode, s.DisplayName AS ToStatusName
    FROM dbo.ClaimStatusTransitions AS t
    JOIN dbo.ClaimStatuses AS s ON s.StatusCode = t.ToStatusCode
    WHERE t.IsManual = 1
    ORDER BY t.FromStatusCode, s.SortOrder;
END;
GO
