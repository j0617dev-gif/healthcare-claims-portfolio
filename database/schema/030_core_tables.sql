/* =============================================================================
   030_core_tables.sql
   Core claims tables. Money is decimal(12,2); dates of service are date;
   audit timestamps are UTC datetime2.

   Write rule: Claims.PaidAmount and Claims.AdjustmentAmount are running totals
   kept in step with Payments / Adjustments by the stored procedures, which are
   the only write path. Searches and aging can then read one row per claim
   instead of aggregating payments every time. tests/database/smoke-tests.sql
   checks that the totals still match.
   ============================================================================= */
SET NOCOUNT ON;
GO

CREATE TABLE dbo.InsurancePayers
(
    PayerId    int           IDENTITY(1, 1) NOT NULL,
    PayerCode  varchar(10)   NOT NULL,
    PayerName  nvarchar(100) NOT NULL,
    PayerType  varchar(20)   NOT NULL,
    IsActive   bit           NOT NULL CONSTRAINT DF_InsurancePayers_IsActive  DEFAULT (1),
    CreatedAt  datetime2(0)  NOT NULL CONSTRAINT DF_InsurancePayers_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT PK_InsurancePayers PRIMARY KEY CLUSTERED (PayerId),
    CONSTRAINT UQ_InsurancePayers_PayerCode UNIQUE (PayerCode),
    CONSTRAINT CK_InsurancePayers_PayerType CHECK (PayerType IN ('Medicare', 'Medicaid', 'Commercial', 'Military', 'SelfPay'))
);
GO

CREATE TABLE dbo.Providers
(
    ProviderId    int           IDENTITY(1, 1) NOT NULL,
    NPI           char(10)      NOT NULL,   -- synthetic NPIs start with 9, which is never issued
    ProviderName  nvarchar(150) NOT NULL,
    Specialty     nvarchar(60)  NOT NULL,
    IsActive      bit           NOT NULL CONSTRAINT DF_Providers_IsActive  DEFAULT (1),
    CreatedAt     datetime2(0)  NOT NULL CONSTRAINT DF_Providers_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT PK_Providers PRIMARY KEY CLUSTERED (ProviderId),
    CONSTRAINT UQ_Providers_NPI UNIQUE (NPI),
    CONSTRAINT CK_Providers_NPI CHECK (NPI NOT LIKE '%[^0-9]%')
);
GO

CREATE TABLE dbo.Patients
(
    PatientId       int          IDENTITY(1, 1) NOT NULL,
    MRN             varchar(20)  NOT NULL,   -- medical record number (synthetic)
    FirstName       nvarchar(50) NOT NULL,
    LastName        nvarchar(50) NOT NULL,
    DateOfBirth     date         NOT NULL,
    PrimaryPayerId  int          NULL,
    MemberId        varchar(30)  NULL,       -- subscriber id on the insurance card (synthetic)
    CreatedAt       datetime2(0) NOT NULL CONSTRAINT DF_Patients_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT PK_Patients PRIMARY KEY CLUSTERED (PatientId),
    CONSTRAINT UQ_Patients_MRN UNIQUE (MRN),
    CONSTRAINT FK_Patients_InsurancePayers FOREIGN KEY (PrimaryPayerId) REFERENCES dbo.InsurancePayers (PayerId),
    CONSTRAINT CK_Patients_DateOfBirth CHECK (DateOfBirth >= '1900-01-01')
);
GO

CREATE TABLE dbo.Claims
(
    ClaimId           int           IDENTITY(1, 1) NOT NULL,
    ClaimNumber       varchar(20)   NOT NULL,
    PatientId         int           NOT NULL,
    ProviderId        int           NOT NULL,
    PayerId           int           NOT NULL,
    ServiceFromDate   date          NOT NULL,
    ServiceToDate     date          NOT NULL,
    SubmittedDate     date          NOT NULL,
    StatusCode        varchar(20)   NOT NULL,
    TotalCharge       decimal(12,2) NOT NULL,
    PaidAmount        decimal(12,2) NOT NULL CONSTRAINT DF_Claims_PaidAmount       DEFAULT (0),
    AdjustmentAmount  decimal(12,2) NOT NULL CONSTRAINT DF_Claims_AdjustmentAmount DEFAULT (0),
    BalanceAmount     AS CAST(TotalCharge - PaidAmount - AdjustmentAmount AS decimal(12,2)) PERSISTED,
    DenialReasonCode  varchar(10)   NULL,
    DeniedDate        date          NULL,
    ImportLogId       int           NULL,    -- set when the claim arrived through the ETL
    CreatedAt         datetime2(3)  NOT NULL CONSTRAINT DF_Claims_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CreatedBy         nvarchar(100) NOT NULL CONSTRAINT DF_Claims_CreatedBy DEFAULT (N'system'),
    ModifiedAt        datetime2(3)  NULL,
    ModifiedBy        nvarchar(100) NULL,
    RowVer            rowversion    NOT NULL, -- optimistic concurrency for status updates
    CONSTRAINT PK_Claims PRIMARY KEY CLUSTERED (ClaimId),
    CONSTRAINT UQ_Claims_ClaimNumber UNIQUE (ClaimNumber),
    CONSTRAINT FK_Claims_Patients      FOREIGN KEY (PatientId)        REFERENCES dbo.Patients (PatientId),
    CONSTRAINT FK_Claims_Providers     FOREIGN KEY (ProviderId)       REFERENCES dbo.Providers (ProviderId),
    CONSTRAINT FK_Claims_Payers        FOREIGN KEY (PayerId)          REFERENCES dbo.InsurancePayers (PayerId),
    CONSTRAINT FK_Claims_ClaimStatuses FOREIGN KEY (StatusCode)       REFERENCES dbo.ClaimStatuses (StatusCode),
    CONSTRAINT FK_Claims_DenialReason  FOREIGN KEY (DenialReasonCode) REFERENCES dbo.AdjustmentReasonCodes (ReasonCode),
    CONSTRAINT FK_Claims_ImportLogs    FOREIGN KEY (ImportLogId)      REFERENCES dbo.ImportLogs (ImportLogId),
    CONSTRAINT CK_Claims_ServiceDates  CHECK (ServiceToDate >= ServiceFromDate),
    CONSTRAINT CK_Claims_SubmittedDate CHECK (SubmittedDate >= ServiceFromDate),
    CONSTRAINT CK_Claims_Amounts       CHECK (TotalCharge >= 0 AND PaidAmount >= 0 AND AdjustmentAmount >= 0),
    CONSTRAINT CK_Claims_NoOverpayment CHECK (PaidAmount + AdjustmentAmount <= TotalCharge),
    CONSTRAINT CK_Claims_Denial        CHECK ((DenialReasonCode IS NULL AND DeniedDate IS NULL)
                                           OR (DenialReasonCode IS NOT NULL AND DeniedDate IS NOT NULL))
);
GO

/* Claim lines. Clustered on (ClaimId, LineNumber) because lines are always
   read together for one claim; the surrogate key stays as a nonclustered PK. */
CREATE TABLE dbo.ClaimDetails
(
    ClaimDetailId  int           IDENTITY(1, 1) NOT NULL,
    ClaimId        int           NOT NULL,
    LineNumber     smallint      NOT NULL,
    ServiceDate    date          NOT NULL,
    ProcedureCode  varchar(5)    NOT NULL,   -- CPT / HCPCS code
    Modifier       varchar(2)    NULL,
    DiagnosisCode  varchar(8)    NOT NULL,   -- ICD-10-CM code, e.g. E11.9
    Units          smallint      NOT NULL,
    ChargeAmount   decimal(12,2) NOT NULL,   -- line total (units x unit price)
    CONSTRAINT PK_ClaimDetails PRIMARY KEY NONCLUSTERED (ClaimDetailId),
    CONSTRAINT UQ_ClaimDetails_ClaimLine UNIQUE CLUSTERED (ClaimId, LineNumber),
    CONSTRAINT FK_ClaimDetails_Claims FOREIGN KEY (ClaimId) REFERENCES dbo.Claims (ClaimId),
    CONSTRAINT CK_ClaimDetails_LineNumber    CHECK (LineNumber BETWEEN 1 AND 50),
    CONSTRAINT CK_ClaimDetails_Units         CHECK (Units BETWEEN 1 AND 999),
    CONSTRAINT CK_ClaimDetails_ChargeAmount  CHECK (ChargeAmount > 0),
    CONSTRAINT CK_ClaimDetails_ProcedureCode CHECK (ProcedureCode LIKE '[0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z]'),
    CONSTRAINT CK_ClaimDetails_DiagnosisCode CHECK (DiagnosisCode LIKE '[A-Z][0-9][0-9A-Z]%')
);
GO

CREATE TABLE dbo.Payments
(
    PaymentId         int           IDENTITY(1, 1) NOT NULL,
    ClaimId           int           NOT NULL,
    PaymentReference  varchar(30)   NOT NULL,   -- EFT trace / check number; idempotency key
    PaymentDate       date          NOT NULL,
    Amount            decimal(12,2) NOT NULL,
    PaymentMethod     varchar(10)   NOT NULL,
    PaymentSource     varchar(10)   NOT NULL,
    ImportLogId       int           NULL,
    CreatedAt         datetime2(3)  NOT NULL CONSTRAINT DF_Payments_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CreatedBy         nvarchar(100) NOT NULL CONSTRAINT DF_Payments_CreatedBy DEFAULT (N'system'),
    CONSTRAINT PK_Payments PRIMARY KEY CLUSTERED (PaymentId),
    CONSTRAINT UQ_Payments_PaymentReference UNIQUE (PaymentReference),
    CONSTRAINT FK_Payments_Claims     FOREIGN KEY (ClaimId)     REFERENCES dbo.Claims (ClaimId),
    CONSTRAINT FK_Payments_ImportLogs FOREIGN KEY (ImportLogId) REFERENCES dbo.ImportLogs (ImportLogId),
    CONSTRAINT CK_Payments_Amount        CHECK (Amount > 0),
    CONSTRAINT CK_Payments_PaymentMethod CHECK (PaymentMethod IN ('EFT', 'Check', 'Card', 'Cash')),
    CONSTRAINT CK_Payments_PaymentSource CHECK (PaymentSource IN ('Payer', 'Patient'))
);
GO

CREATE TABLE dbo.Adjustments
(
    AdjustmentId    int           IDENTITY(1, 1) NOT NULL,
    ClaimId         int           NOT NULL,
    PaymentId       int           NULL,      -- set when the adjustment came with a payment (remittance)
    ReasonCode      varchar(10)   NOT NULL,
    AdjustmentDate  date          NOT NULL,
    Amount          decimal(12,2) NOT NULL,
    ImportLogId     int           NULL,
    CreatedAt       datetime2(3)  NOT NULL CONSTRAINT DF_Adjustments_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CreatedBy       nvarchar(100) NOT NULL CONSTRAINT DF_Adjustments_CreatedBy DEFAULT (N'system'),
    CONSTRAINT PK_Adjustments PRIMARY KEY CLUSTERED (AdjustmentId),
    CONSTRAINT FK_Adjustments_Claims      FOREIGN KEY (ClaimId)     REFERENCES dbo.Claims (ClaimId),
    CONSTRAINT FK_Adjustments_Payments    FOREIGN KEY (PaymentId)   REFERENCES dbo.Payments (PaymentId),
    CONSTRAINT FK_Adjustments_ReasonCodes FOREIGN KEY (ReasonCode)  REFERENCES dbo.AdjustmentReasonCodes (ReasonCode),
    CONSTRAINT FK_Adjustments_ImportLogs  FOREIGN KEY (ImportLogId) REFERENCES dbo.ImportLogs (ImportLogId),
    CONSTRAINT CK_Adjustments_Amount CHECK (Amount > 0)
);
GO

/* Audit trail of status changes (who changed what, and when). */
CREATE TABLE dbo.ClaimStatusHistory
(
    ClaimStatusHistoryId  bigint        IDENTITY(1, 1) NOT NULL,
    ClaimId               int           NOT NULL,
    FromStatusCode        varchar(20)   NULL,     -- NULL for the initial status
    ToStatusCode          varchar(20)   NOT NULL,
    ChangedAt             datetime2(3)  NOT NULL CONSTRAINT DF_ClaimStatusHistory_ChangedAt DEFAULT (SYSUTCDATETIME()),
    ChangedBy             nvarchar(100) NOT NULL,
    Note                  nvarchar(500) NULL,
    CONSTRAINT PK_ClaimStatusHistory PRIMARY KEY NONCLUSTERED (ClaimStatusHistoryId),
    CONSTRAINT FK_ClaimStatusHistory_Claims FOREIGN KEY (ClaimId)        REFERENCES dbo.Claims (ClaimId),
    CONSTRAINT FK_ClaimStatusHistory_From   FOREIGN KEY (FromStatusCode) REFERENCES dbo.ClaimStatuses (StatusCode),
    CONSTRAINT FK_ClaimStatusHistory_To     FOREIGN KEY (ToStatusCode)   REFERENCES dbo.ClaimStatuses (StatusCode)
);
GO

CREATE CLUSTERED INDEX CIX_ClaimStatusHistory_ClaimId ON dbo.ClaimStatusHistory (ClaimId, ClaimStatusHistoryId);
GO
