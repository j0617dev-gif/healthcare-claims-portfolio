/* =============================================================================
   Claims import: validate staged rows, then load the valid ones.

   Who checks what
   * SSIS (row by row, while streaming the file): missing required fields and
     unknown payer / provider / patient. Rejected rows never reach staging; they
     go to dbo.ImportErrors with ErrorSource = 'Pipeline'.
   * dbo.usp_Import_ValidateClaims (set-based, here): every rule again, so the
     database never trusts its caller, plus the rules that need the whole file
     or the target tables:
       - duplicate claim lines inside the file
       - header fields that disagree between lines of one claim
       - claims that already exist (incremental load: skipped, not errors)
       - all-or-nothing per claim: if any line of a claim fails, the claim is
         rejected as a whole, so a half-loaded claim can never exist
   * dbo.usp_Import_LoadClaims: inserts valid claims and lines in one
     transaction and records the row counts in dbo.ImportLogs.
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Import_ValidateClaims
    @ImportLogId int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.ImportLogs
                   WHERE ImportLogId = @ImportLogId AND PackageName = 'ImportClaims' AND Status = 'Running')
        THROW 50409, N'The import run does not exist or is not running.', 1;

    DECLARE @Today date = CAST(SYSDATETIME() AS date);

    CREATE TABLE #Errors
    (
        StagingRowId  int           NOT NULL,
        ErrorCode     varchar(40)   NOT NULL,
        ErrorColumn   varchar(128)  NULL,
        ErrorMessage  nvarchar(400) NOT NULL
    );

    SELECT * INTO #Rows FROM stg.ClaimLinesTyped WHERE ImportLogId = @ImportLogId;
    CREATE UNIQUE CLUSTERED INDEX IX ON #Rows (StagingRowId);

    /* 1. Required fields (one error per missing column) */
    INSERT #Errors (StagingRowId, ErrorCode, ErrorColumn, ErrorMessage)
    SELECT r.StagingRowId, 'MISSING_REQUIRED', v.ColumnName, CONCAT(v.ColumnName, N' is required.')
    FROM #Rows AS r
    CROSS APPLY (VALUES ('ClaimNumber', r.ClaimNumber), ('PatientMRN', r.PatientMRN), ('ProviderNPI', r.ProviderNPI),
                        ('PayerCode', r.PayerCode), ('ServiceFromDate', r.ServiceFromDate), ('SubmittedDate', r.SubmittedDate),
                        ('LineNumber', r.LineNumber), ('ProcedureCode', r.ProcedureCode), ('DiagnosisCode', r.DiagnosisCode),
                        ('Units', r.Units), ('ChargeAmount', r.ChargeAmount)) AS v (ColumnName, Value)
    WHERE v.Value IS NULL;

    /* 2. Formats and ranges (only for values that are present) */
    INSERT #Errors (StagingRowId, ErrorCode, ErrorColumn, ErrorMessage)
    SELECT r.StagingRowId, v.ErrorCode, v.ColumnName, v.Message
    FROM #Rows AS r
    CROSS APPLY (VALUES
        ('INVALID_FORMAT', 'ClaimNumber',     CASE WHEN LEN(r.ClaimNumber) > 20 THEN 1 ELSE 0 END,
                                              N'ClaimNumber can be at most 20 characters.'),
        ('INVALID_FORMAT', 'ProviderNPI',     CASE WHEN r.ProviderNPI IS NOT NULL AND (LEN(r.ProviderNPI) <> 10 OR r.ProviderNPI LIKE N'%[^0-9]%') THEN 1 ELSE 0 END,
                                              N'ProviderNPI must be exactly 10 digits.'),
        ('INVALID_DATE',   'ServiceFromDate', CASE WHEN r.ServiceFromDate IS NOT NULL AND r.ServiceFromDateValue IS NULL THEN 1 ELSE 0 END,
                                              N'ServiceFromDate must be a valid date in yyyy-mm-dd format.'),
        ('INVALID_DATE',   'ServiceToDate',   CASE WHEN r.ServiceToDate IS NOT NULL AND r.ServiceToDateValue IS NULL THEN 1 ELSE 0 END,
                                              N'ServiceToDate must be a valid date in yyyy-mm-dd format.'),
        ('INVALID_DATE',   'SubmittedDate',   CASE WHEN r.SubmittedDate IS NOT NULL AND r.SubmittedDateValue IS NULL THEN 1 ELSE 0 END,
                                              N'SubmittedDate must be a valid date in yyyy-mm-dd format.'),
        ('INVALID_NUMBER', 'LineNumber',      CASE WHEN r.LineNumber IS NOT NULL AND (r.LineNumberValue IS NULL OR r.LineNumberValue NOT BETWEEN 1 AND 50) THEN 1 ELSE 0 END,
                                              N'LineNumber must be a whole number from 1 to 50.'),
        ('INVALID_NUMBER', 'Units',           CASE WHEN r.Units IS NOT NULL AND (r.UnitsValue IS NULL OR r.UnitsValue NOT BETWEEN 1 AND 999) THEN 1 ELSE 0 END,
                                              N'Units must be a whole number from 1 to 999.'),
        ('INVALID_AMOUNT', 'ChargeAmount',    CASE WHEN r.ChargeAmount IS NOT NULL AND (r.ChargeAmountValue IS NULL OR r.ChargeAmountValue <= 0) THEN 1 ELSE 0 END,
                                              N'ChargeAmount must be a positive amount such as 125.00.'),
        ('INVALID_CODE',   'ProcedureCode',   CASE WHEN r.ProcedureCode IS NOT NULL AND r.ProcedureCode NOT LIKE N'[0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z]' THEN 1 ELSE 0 END,
                                              N'ProcedureCode must be a 5-character CPT/HCPCS code.'),
        ('INVALID_CODE',   'DiagnosisCode',   CASE WHEN r.DiagnosisCode IS NOT NULL AND (r.DiagnosisCode NOT LIKE N'[A-Z][0-9][0-9A-Z]%' OR LEN(r.DiagnosisCode) > 8) THEN 1 ELSE 0 END,
                                              N'DiagnosisCode must be an ICD-10-CM code such as E11.9.'),
        ('INVALID_CODE',   'Modifier',        CASE WHEN r.Modifier IS NOT NULL AND LEN(r.Modifier) <> 2 THEN 1 ELSE 0 END,
                                              N'Modifier must be 2 characters.')
    ) AS v (ErrorCode, ColumnName, IsError, Message)
    WHERE v.IsError = 1;

    /* 3. Business rules on dates */
    INSERT #Errors (StagingRowId, ErrorCode, ErrorColumn, ErrorMessage)
    SELECT r.StagingRowId, v.ErrorCode, v.ColumnName, v.Message
    FROM #Rows AS r
    CROSS APPLY (VALUES
        ('DATE_ORDER',  'ServiceToDate',   CASE WHEN r.ServiceToDateValue < r.ServiceFromDateValue THEN 1 ELSE 0 END,
                                           N'ServiceToDate is before ServiceFromDate.'),
        ('DATE_ORDER',  'SubmittedDate',   CASE WHEN r.SubmittedDateValue < r.ServiceFromDateValue THEN 1 ELSE 0 END,
                                           N'SubmittedDate is before the date of service.'),
        ('FUTURE_DATE', 'ServiceFromDate', CASE WHEN r.ServiceFromDateValue > @Today THEN 1 ELSE 0 END,
                                           N'The date of service is in the future.'),
        ('FUTURE_DATE', 'SubmittedDate',   CASE WHEN r.SubmittedDateValue > @Today THEN 1 ELSE 0 END,
                                           N'SubmittedDate is in the future.')
    ) AS v (ErrorCode, ColumnName, IsError, Message)
    WHERE v.IsError = 1;

    /* 4. Reference lookups */
    INSERT #Errors (StagingRowId, ErrorCode, ErrorColumn, ErrorMessage)
    SELECT r.StagingRowId, 'UNKNOWN_PATIENT', 'PatientMRN', N'No patient has this MRN.'
    FROM #Rows AS r
    WHERE r.PatientMRN IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM dbo.Patients AS p WHERE p.MRN = r.PatientMRN)
    UNION ALL
    SELECT r.StagingRowId, 'UNKNOWN_PROVIDER', 'ProviderNPI', N'No active provider has this NPI.'
    FROM #Rows AS r
    WHERE r.ProviderNPI IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM dbo.Providers AS p WHERE p.NPI = r.ProviderNPI AND p.IsActive = 1)
    UNION ALL
    SELECT r.StagingRowId, 'UNKNOWN_PAYER', 'PayerCode', N'No active payer has this payer code.'
    FROM #Rows AS r
    WHERE r.PayerCode IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM dbo.InsurancePayers AS p WHERE p.PayerCode = r.PayerCode AND p.IsActive = 1);

    /* 5. Duplicate claim lines inside the file: keep the first, reject the rest */
    INSERT #Errors (StagingRowId, ErrorCode, ErrorColumn, ErrorMessage)
    SELECT d.StagingRowId, 'DUPLICATE_IN_FILE', 'LineNumber', N'This claim line appears more than once in the file.'
    FROM (SELECT StagingRowId,
                 ROW_NUMBER() OVER (PARTITION BY ClaimNumber, LineNumberValue ORDER BY StagingRowId) AS rn
          FROM #Rows
          WHERE ClaimNumber IS NOT NULL AND LineNumberValue IS NOT NULL) AS d
    WHERE d.rn > 1;

    /* 6. Header fields must agree across all lines of one claim */
    INSERT #Errors (StagingRowId, ErrorCode, ErrorColumn, ErrorMessage)
    SELECT r.StagingRowId, 'INCONSISTENT_HEADER', NULL,
           N'Lines of this claim disagree on patient, provider, payer or dates.'
    FROM #Rows AS r
    JOIN (SELECT ClaimNumber
          FROM #Rows
          WHERE ClaimNumber IS NOT NULL
          GROUP BY ClaimNumber
          HAVING COUNT(DISTINCT PatientMRN) > 1 OR COUNT(DISTINCT ProviderNPI) > 1 OR COUNT(DISTINCT PayerCode) > 1
              OR COUNT(DISTINCT ServiceFromDateValue) > 1 OR COUNT(DISTINCT ServiceToDateValue) > 1
              OR COUNT(DISTINCT SubmittedDateValue) > 1) AS bad
      ON bad.ClaimNumber = r.ClaimNumber;

    /* 7. Incremental load: claims that already exist are skipped (a rerun is not an error) */
    SELECT r.StagingRowId
    INTO #Skipped
    FROM #Rows AS r
    WHERE EXISTS (SELECT 1 FROM dbo.Claims AS c WHERE c.ClaimNumber = r.ClaimNumber);

    DELETE e FROM #Errors AS e WHERE EXISTS (SELECT 1 FROM #Skipped AS s WHERE s.StagingRowId = e.StagingRowId);

    /* 8. All-or-nothing per claim. A claim is rejected if any of its staged lines
          failed, or if SSIS rejected one of its lines before staging. */
    INSERT #Errors (StagingRowId, ErrorCode, ErrorColumn, ErrorMessage)
    SELECT r.StagingRowId, 'CLAIM_HAS_INVALID_LINES', NULL,
           N'Another line of this claim failed validation, so the whole claim was rejected.'
    FROM #Rows AS r
    WHERE r.ClaimNumber IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM #Errors AS e WHERE e.StagingRowId = r.StagingRowId)
      AND NOT EXISTS (SELECT 1 FROM #Skipped AS s WHERE s.StagingRowId = r.StagingRowId)
      AND (   EXISTS (SELECT 1 FROM #Errors AS e JOIN #Rows AS r2 ON r2.StagingRowId = e.StagingRowId
                      WHERE r2.ClaimNumber = r.ClaimNumber)
           OR EXISTS (SELECT 1 FROM dbo.ImportErrors AS ie
                      WHERE ie.ImportLogId = @ImportLogId AND ie.ErrorSource = 'Pipeline'
                        AND ie.RecordKey = LEFT(r.ClaimNumber, 50)));

    /* Save results. Re-running validation for the same run replaces earlier results. */
    BEGIN TRANSACTION;

    DELETE dbo.ImportErrors WHERE ImportLogId = @ImportLogId AND ErrorSource = 'Database';

    INSERT dbo.ImportErrors (ImportLogId, StagingRowId, RecordKey, ErrorSource, ErrorCode, ErrorColumn, ErrorMessage, RawData)
    SELECT @ImportLogId, e.StagingRowId, LEFT(r.ClaimNumber, 50), 'Database', e.ErrorCode, e.ErrorColumn, e.ErrorMessage,
           LEFT(r.RawData, 1000)
    FROM #Errors AS e
    JOIN #Rows AS r ON r.StagingRowId = e.StagingRowId
    ORDER BY e.StagingRowId, e.ErrorCode;

    UPDATE s
    SET    ValidationStatus = CASE
                                  WHEN EXISTS (SELECT 1 FROM #Skipped AS k WHERE k.StagingRowId = s.StagingRowId) THEN 'Skipped'
                                  WHEN EXISTS (SELECT 1 FROM #Errors  AS e WHERE e.StagingRowId = s.StagingRowId) THEN 'Rejected'
                                  ELSE 'Valid'
                              END
    FROM stg.ClaimLines AS s
    WHERE s.ImportLogId = @ImportLogId;

    COMMIT TRANSACTION;

    SELECT ValidationStatus, COUNT(*) AS RowCnt
    FROM stg.ClaimLines
    WHERE ImportLogId = @ImportLogId
    GROUP BY ValidationStatus;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Import_LoadClaims
    @ImportLogId int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.ImportLogs
                   WHERE ImportLogId = @ImportLogId AND PackageName = 'ImportClaims' AND Status = 'Running')
        THROW 50409, N'The import run does not exist or is not running.', 1;
    IF EXISTS (SELECT 1 FROM stg.ClaimLines WHERE ImportLogId = @ImportLogId AND ValidationStatus IS NULL)
        THROW 50409, N'Staged rows have not been validated. Run dbo.usp_Import_ValidateClaims first.', 1;

    DECLARE @CreatedBy nvarchar(100) = N'etl:ImportClaims';

    BEGIN TRY
        BEGIN TRANSACTION;

        -- One header per claim. Header fields were checked to agree across lines.
        INSERT dbo.Claims (ClaimNumber, PatientId, ProviderId, PayerId, ServiceFromDate, ServiceToDate,
                           SubmittedDate, StatusCode, TotalCharge, ImportLogId, CreatedBy)
        SELECT h.ClaimNumber, pt.PatientId, pr.ProviderId, py.PayerId, h.ServiceFromDate, h.ServiceToDate,
               h.SubmittedDate, 'Submitted', h.TotalCharge, @ImportLogId, @CreatedBy
        FROM (SELECT ClaimNumber,
                     MAX(PatientMRN)           AS PatientMRN,
                     MAX(ProviderNPI)          AS ProviderNPI,
                     MAX(PayerCode)            AS PayerCode,
                     MAX(ServiceFromDateValue) AS ServiceFromDate,
                     MAX(ServiceToDateValue)   AS ServiceToDate,
                     MAX(SubmittedDateValue)   AS SubmittedDate,
                     SUM(ChargeAmountValue)    AS TotalCharge
              FROM stg.ClaimLinesTyped
              WHERE ImportLogId = @ImportLogId AND ValidationStatus = 'Valid'
              GROUP BY ClaimNumber) AS h
        JOIN dbo.Patients AS pt ON pt.MRN = h.PatientMRN
        JOIN dbo.Providers AS pr ON pr.NPI = h.ProviderNPI
        JOIN dbo.InsurancePayers AS py ON py.PayerCode = h.PayerCode
        WHERE NOT EXISTS (SELECT 1 FROM dbo.Claims AS c WHERE c.ClaimNumber = h.ClaimNumber);

        INSERT dbo.ClaimDetails (ClaimId, LineNumber, ServiceDate, ProcedureCode, Modifier, DiagnosisCode, Units, ChargeAmount)
        SELECT c.ClaimId, v.LineNumberValue, v.ServiceFromDateValue, UPPER(v.ProcedureCode), UPPER(v.Modifier),
               UPPER(v.DiagnosisCode), v.UnitsValue, v.ChargeAmountValue
        FROM stg.ClaimLinesTyped AS v
        JOIN dbo.Claims AS c ON c.ClaimNumber = v.ClaimNumber AND c.ImportLogId = @ImportLogId
        WHERE v.ImportLogId = @ImportLogId AND v.ValidationStatus = 'Valid';

        INSERT dbo.ClaimStatusHistory (ClaimId, FromStatusCode, ToStatusCode, ChangedBy, Note)
        SELECT c.ClaimId, NULL, 'Submitted', @CreatedBy, CONCAT(N'Imported by import run ', @ImportLogId, N'.')
        FROM dbo.Claims AS c
        WHERE c.ImportLogId = @ImportLogId;

        -- Row counts. Rows rejected by SSIS never reached staging; they are counted from ImportErrors.
        DECLARE @Pipeline int = (SELECT COUNT(*) FROM dbo.ImportErrors WHERE ImportLogId = @ImportLogId AND ErrorSource = 'Pipeline');
        DECLARE @Valid int, @Rejected int, @Skipped int, @Staged int;

        SELECT @Staged   = COUNT(*),
               @Valid    = SUM(CASE WHEN ValidationStatus = 'Valid'    THEN 1 ELSE 0 END),
               @Rejected = SUM(CASE WHEN ValidationStatus = 'Rejected' THEN 1 ELSE 0 END),
               @Skipped  = SUM(CASE WHEN ValidationStatus = 'Skipped'  THEN 1 ELSE 0 END)
        FROM stg.ClaimLines
        WHERE ImportLogId = @ImportLogId;

        UPDATE dbo.ImportLogs
        SET    Status       = CASE WHEN ISNULL(@Rejected, 0) + @Pipeline > 0 THEN 'SucceededWithErrors' ELSE 'Succeeded' END,
               EndedAt      = SYSUTCDATETIME(),
               RowsRead     = @Staged + @Pipeline,
               RowsLoaded   = ISNULL(@Valid, 0),
               RowsRejected = ISNULL(@Rejected, 0) + @Pipeline,
               RowsSkipped  = ISNULL(@Skipped, 0)
        WHERE  ImportLogId = @ImportLogId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    SELECT ImportLogId, Status, RowsRead, RowsLoaded, RowsRejected, RowsSkipped
    FROM dbo.ImportLogs
    WHERE ImportLogId = @ImportLogId;
END;
GO
