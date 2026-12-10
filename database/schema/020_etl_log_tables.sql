/* =============================================================================
   020_etl_log_tables.sql
   ImportLogs   - one row per ETL package execution (also referenced by the
                  rows it loads, for lineage)
   ImportErrors - one row per rejected source record / validation failure
   ============================================================================= */
SET NOCOUNT ON;
GO

CREATE TABLE dbo.ImportLogs
(
    ImportLogId     int              IDENTITY(1, 1) NOT NULL,
    PackageName     varchar(50)      NOT NULL,
    SourceFileName  nvarchar(260)    NOT NULL,   -- file name only, never the full path
    ExecutionId     uniqueidentifier NULL,       -- SSIS System::ExecutionInstanceGUID
    Status          varchar(20)      NOT NULL CONSTRAINT DF_ImportLogs_Status    DEFAULT ('Running'),
    StartedAt       datetime2(3)     NOT NULL CONSTRAINT DF_ImportLogs_StartedAt DEFAULT (SYSUTCDATETIME()),
    EndedAt         datetime2(3)     NULL,
    RowsRead        int              NULL,
    RowsLoaded      int              NULL,
    RowsRejected    int              NULL,
    RowsSkipped     int              NULL,       -- already loaded by an earlier run (incremental load)
    ErrorMessage    nvarchar(2000)   NULL,
    ExecutedBy      nvarchar(128)    NOT NULL CONSTRAINT DF_ImportLogs_ExecutedBy DEFAULT (ORIGINAL_LOGIN()),
    CONSTRAINT PK_ImportLogs PRIMARY KEY CLUSTERED (ImportLogId),
    CONSTRAINT CK_ImportLogs_PackageName CHECK (PackageName IN ('ImportClaims', 'ImportPayments')),
    CONSTRAINT CK_ImportLogs_Status CHECK (Status IN ('Running', 'Succeeded', 'SucceededWithErrors', 'Failed', 'Skipped')),
    CONSTRAINT CK_ImportLogs_Rows CHECK (RowsRead >= 0 AND RowsLoaded >= 0 AND RowsRejected >= 0 AND RowsSkipped >= 0),
    CONSTRAINT CK_ImportLogs_EndedAt CHECK (EndedAt IS NULL OR EndedAt >= StartedAt)
);
GO

CREATE TABLE dbo.ImportErrors
(
    ImportErrorId  bigint         IDENTITY(1, 1) NOT NULL,
    ImportLogId    int            NOT NULL,
    StagingRowId   int            NULL,          -- NULL when SSIS rejected the row before staging
    RecordKey      varchar(50)    NULL,          -- ClaimNumber or PaymentReference, when present
    ErrorSource    varchar(10)    NOT NULL,      -- Pipeline = SSIS data flow, Database = T-SQL validation
    ErrorCode      varchar(40)    NOT NULL,
    ErrorColumn    varchar(128)   NULL,
    ErrorMessage   nvarchar(400)  NOT NULL,
    RawData        nvarchar(1000) NULL,
    CreatedAt      datetime2(3)   NOT NULL CONSTRAINT DF_ImportErrors_CreatedAt DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT PK_ImportErrors PRIMARY KEY NONCLUSTERED (ImportErrorId),
    CONSTRAINT FK_ImportErrors_ImportLogs FOREIGN KEY (ImportLogId) REFERENCES dbo.ImportLogs (ImportLogId),
    CONSTRAINT CK_ImportErrors_ErrorSource CHECK (ErrorSource IN ('Pipeline', 'Database'))
);
GO

-- Errors are always read per import run, so cluster on the run id.
CREATE CLUSTERED INDEX CIX_ImportErrors_ImportLogId ON dbo.ImportErrors (ImportLogId, ImportErrorId);
GO
