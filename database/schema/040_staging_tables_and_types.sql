/* =============================================================================
   040_staging_tables_and_types.sql

   Staging tables hold the CSV values as raw text. Bad values (for example
   "13/45/2026" in a date column) are logged as validation errors by
   usp_Import_Validate* instead of failing the whole load.
   Staging is cleared at the start of each run of the matching package.
   ============================================================================= */
SET NOCOUNT ON;
GO

/* One row per claim line, as delivered in the claims CSV file. */
CREATE TABLE stg.ClaimLines
(
    StagingRowId     int           IDENTITY(1, 1) NOT NULL,
    ImportLogId      int           NOT NULL,
    ClaimNumber      nvarchar(50)  NULL,
    PatientMRN       nvarchar(50)  NULL,
    ProviderNPI      nvarchar(50)  NULL,
    PayerCode        nvarchar(50)  NULL,
    ServiceFromDate  nvarchar(50)  NULL,
    ServiceToDate    nvarchar(50)  NULL,
    SubmittedDate    nvarchar(50)  NULL,
    LineNumber       nvarchar(50)  NULL,
    ProcedureCode    nvarchar(50)  NULL,
    Modifier         nvarchar(50)  NULL,
    DiagnosisCode    nvarchar(50)  NULL,
    Units            nvarchar(50)  NULL,
    ChargeAmount     nvarchar(50)  NULL,
    ValidationStatus varchar(10)   NULL,   -- Valid | Rejected | Skipped; set by dbo.usp_Import_ValidateClaims
    StagedAt         datetime2(3)  NOT NULL CONSTRAINT DF_stgClaimLines_StagedAt DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT PK_stgClaimLines PRIMARY KEY CLUSTERED (StagingRowId),
    CONSTRAINT CK_stgClaimLines_ValidationStatus CHECK (ValidationStatus IN ('Valid', 'Rejected', 'Skipped'))
);
GO

/* One row per remittance line (payment plus optional adjustment), as delivered
   in the payments CSV file. */
CREATE TABLE stg.PaymentLines
(
    StagingRowId          int           IDENTITY(1, 1) NOT NULL,
    ImportLogId           int           NOT NULL,
    PaymentReference      nvarchar(50)  NULL,
    ClaimNumber           nvarchar(50)  NULL,
    PayerCode             nvarchar(50)  NULL,
    PaymentDate           nvarchar(50)  NULL,
    PaidAmount            nvarchar(50)  NULL,
    AdjustmentReasonCode  nvarchar(50)  NULL,
    AdjustmentAmount      nvarchar(50)  NULL,
    PaymentMethod         nvarchar(50)  NULL,
    ValidationStatus      varchar(10)   NULL,   -- Valid | Rejected | Skipped; set by dbo.usp_Import_ValidatePayments
    StagedAt              datetime2(3)  NOT NULL CONSTRAINT DF_stgPaymentLines_StagedAt DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT PK_stgPaymentLines PRIMARY KEY CLUSTERED (StagingRowId),
    CONSTRAINT CK_stgPaymentLines_ValidationStatus CHECK (ValidationStatus IN ('Valid', 'Rejected', 'Skipped'))
);
GO

/* Table-valued parameter for dbo.usp_Claim_Create: the API sends every line of a
   new claim in one call, so the claim and its lines are inserted in one transaction. */
CREATE TYPE dbo.ClaimLineInput AS TABLE
(
    LineNumber     smallint      NOT NULL PRIMARY KEY,
    ServiceDate    date          NOT NULL,
    ProcedureCode  varchar(5)    NOT NULL,
    Modifier       varchar(2)    NULL,
    DiagnosisCode  varchar(8)    NOT NULL,
    Units          smallint      NOT NULL,
    ChargeAmount   decimal(12,2) NOT NULL
);
GO
