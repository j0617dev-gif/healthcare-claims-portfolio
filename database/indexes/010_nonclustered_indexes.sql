/* =============================================================================
   010_nonclustered_indexes.sql

   Run after the data is loaded (deploy.ps1 does this), so each index is built
   once with full statistics instead of being maintained row by row during the
   bulk seed. Every index lists the queries it supports; docs/PERFORMANCE.md
   records before/after measurements.

   DROP ... IF EXISTS + CREATE makes the script safe to rerun.
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
SET NOCOUNT ON;
GO

/* ---------------------------------------------------------------- Claims --- */

-- Claim search (usp_Claims_Search) when filtering by payer and/or status, sorted by date of service.
DROP INDEX IF EXISTS IX_Claims_Payer_Status_ServiceDate ON dbo.Claims;
CREATE NONCLUSTERED INDEX IX_Claims_Payer_Status_ServiceDate
    ON dbo.Claims (PayerId, StatusCode, ServiceFromDate DESC)
    INCLUDE (ClaimNumber, PatientId, ProviderId, SubmittedDate, TotalCharge, PaidAmount, BalanceAmount);

-- Claim search with no filter or a date range: lets "newest first" paging read
-- only the rows for the requested page instead of sorting every claim.
DROP INDEX IF EXISTS IX_Claims_ServiceFromDate ON dbo.Claims;
CREATE NONCLUSTERED INDEX IX_Claims_ServiceFromDate
    ON dbo.Claims (ServiceFromDate DESC, ClaimId DESC)
    INCLUDE (ClaimNumber, PatientId, ProviderId, PayerId, StatusCode, SubmittedDate, TotalCharge, PaidAmount, BalanceAmount);

-- Monthly revenue (charges by submission month), denial analysis (claims
-- submitted in a period) and aging (claims submitted on or before the as-of date).
DROP INDEX IF EXISTS IX_Claims_SubmittedDate ON dbo.Claims;
CREATE NONCLUSTERED INDEX IX_Claims_SubmittedDate
    ON dbo.Claims (SubmittedDate)
    INCLUDE (PayerId, ProviderId, StatusCode, ServiceFromDate, TotalCharge, BalanceAmount, DenialReasonCode, DeniedDate);

-- Denied-claims work queue (usp_Claims_GetDenied). A filtered index holds only
-- currently denied claims, so it stays small. The procedure filters on the
-- literal 'Denied' so the optimizer can match the index filter.
DROP INDEX IF EXISTS IX_Claims_Denied ON dbo.Claims;
CREATE NONCLUSTERED INDEX IX_Claims_Denied
    ON dbo.Claims (PayerId, DeniedDate)
    INCLUDE (ClaimNumber, PatientId, ProviderId, DenialReasonCode, ServiceFromDate, SubmittedDate, TotalCharge, PaidAmount, BalanceAmount)
    WHERE StatusCode = 'Denied';

-- Foreign-key support: patient claim history and provider lookups.
DROP INDEX IF EXISTS IX_Claims_PatientId ON dbo.Claims;
CREATE NONCLUSTERED INDEX IX_Claims_PatientId ON dbo.Claims (PatientId) INCLUDE (ServiceFromDate);

DROP INDEX IF EXISTS IX_Claims_ProviderId ON dbo.Claims;
CREATE NONCLUSTERED INDEX IX_Claims_ProviderId ON dbo.Claims (ProviderId);
GO

/* -------------------------------------------------------------- Patients --- */

-- Patient name search (claims search by patient, create-claim patient picker).
DROP INDEX IF EXISTS IX_Patients_Name ON dbo.Patients;
CREATE NONCLUSTERED INDEX IX_Patients_Name
    ON dbo.Patients (LastName, FirstName)
    INCLUDE (MRN, DateOfBirth);
GO

/* --------------------------------------------------- Payments / Adjustments --- */

-- Balance as of a date (aging) and the claim detail page: payments for one claim.
DROP INDEX IF EXISTS IX_Payments_ClaimId ON dbo.Payments;
CREATE NONCLUSTERED INDEX IX_Payments_ClaimId
    ON dbo.Payments (ClaimId, PaymentDate)
    INCLUDE (Amount);

-- Monthly collections (usp_Report_MonthlyRevenue).
DROP INDEX IF EXISTS IX_Payments_PaymentDate ON dbo.Payments;
CREATE NONCLUSTERED INDEX IX_Payments_PaymentDate
    ON dbo.Payments (PaymentDate)
    INCLUDE (ClaimId, Amount);

DROP INDEX IF EXISTS IX_Adjustments_ClaimId ON dbo.Adjustments;
CREATE NONCLUSTERED INDEX IX_Adjustments_ClaimId
    ON dbo.Adjustments (ClaimId, AdjustmentDate)
    INCLUDE (Amount, ReasonCode);

DROP INDEX IF EXISTS IX_Adjustments_AdjustmentDate ON dbo.Adjustments;
CREATE NONCLUSTERED INDEX IX_Adjustments_AdjustmentDate
    ON dbo.Adjustments (AdjustmentDate)
    INCLUDE (ClaimId, Amount, ReasonCode);

-- Foreign-key support (most adjustments come with a payment).
DROP INDEX IF EXISTS IX_Adjustments_PaymentId ON dbo.Adjustments;
CREATE NONCLUSTERED INDEX IX_Adjustments_PaymentId
    ON dbo.Adjustments (PaymentId)
    WHERE PaymentId IS NOT NULL;
GO

/* ------------------------------------------------------------------- ETL --- */

-- "Was this file already loaded?" check in usp_ImportLog_Start.
DROP INDEX IF EXISTS IX_ImportLogs_Package_File ON dbo.ImportLogs;
CREATE NONCLUSTERED INDEX IX_ImportLogs_Package_File
    ON dbo.ImportLogs (PackageName, SourceFileName)
    INCLUDE (Status, StartedAt);

-- Import history page, newest first.
DROP INDEX IF EXISTS IX_ImportLogs_StartedAt ON dbo.ImportLogs;
CREATE NONCLUSTERED INDEX IX_ImportLogs_StartedAt
    ON dbo.ImportLogs (StartedAt DESC)
    INCLUDE (PackageName, SourceFileName, Status);
GO
