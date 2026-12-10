/* =============================================================================
   Payments (remittance) import: validate staged rows, then post the valid ones.

   Set-based rules beyond simple field checks:
     - the payer on the remittance must be the claim's payer
     - payments can only be posted to open claims
     - PaymentReference must be unique in the file; references already posted
       are skipped (incremental load / safe rerun)
     - overpayment protection with a running total: for each claim, rows are
       applied in file order (SUM() OVER (... ROWS UNBOUNDED PRECEDING)), and the
       first row that would take the balance below zero is rejected, along
       with every row after it for that claim
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Import_ValidatePayments
    @ImportLogId int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.ImportLogs
                   WHERE ImportLogId = @ImportLogId AND PackageName = 'ImportPayments' AND Status = 'Running')
        THROW 50409, N'The import run does not exist or is not running.', 1;

    DECLARE @Today date = CAST(SYSDATETIME() AS date);

    CREATE TABLE #Errors
    (
        StagingRowId  int           NOT NULL,
        ErrorCode     varchar(40)   NOT NULL,
        ErrorColumn   varchar(128)  NULL,
        ErrorMessage  nvarchar(400) NOT NULL
    );

    SELECT v.*, c.ClaimId, c.PayerId AS ClaimPayerId, c.ServiceFromDate AS ClaimServiceFromDate,
           c.BalanceAmount AS ClaimBalance, cs.IsOpen AS ClaimIsOpen, py.PayerCode AS ClaimPayerCode,
           arc.ReasonCode AS ValidAdjustmentCode
    INTO #Rows
    FROM stg.PaymentLinesTyped AS v
    LEFT JOIN dbo.AdjustmentReasonCodes AS arc ON arc.ReasonCode = v.AdjustmentReasonCode AND arc.IsDenial = 0
    LEFT JOIN dbo.Claims AS c ON c.ClaimNumber = v.ClaimNumber
    LEFT JOIN dbo.ClaimStatuses AS cs ON cs.StatusCode = c.StatusCode
    LEFT JOIN dbo.InsurancePayers AS py ON py.PayerId = c.PayerId
    WHERE v.ImportLogId = @ImportLogId;
    CREATE UNIQUE CLUSTERED INDEX IX ON #Rows (StagingRowId);

    /* 1. Required fields */
    INSERT #Errors (StagingRowId, ErrorCode, ErrorColumn, ErrorMessage)
    SELECT r.StagingRowId, 'MISSING_REQUIRED', v.ColumnName, CONCAT(v.ColumnName, N' is required.')
    FROM #Rows AS r
    CROSS APPLY (VALUES ('PaymentReference', r.PaymentReference), ('ClaimNumber', r.ClaimNumber),
                        ('PayerCode', r.PayerCode), ('PaymentDate', r.PaymentDate),
                        ('PaidAmount', r.PaidAmount), ('PaymentMethod', r.PaymentMethod)) AS v (ColumnName, Value)
    WHERE v.Value IS NULL;

    /* 2. Formats, ranges and codes */
    INSERT #Errors (StagingRowId, ErrorCode, ErrorColumn, ErrorMessage)
    SELECT r.StagingRowId, v.ErrorCode, v.ColumnName, v.Message
    FROM #Rows AS r
    CROSS APPLY (VALUES
        ('INVALID_FORMAT', 'PaymentReference', CASE WHEN LEN(r.PaymentReference) > 30 THEN 1 ELSE 0 END,
                                               N'PaymentReference can be at most 30 characters.'),
        ('INVALID_DATE',   'PaymentDate',      CASE WHEN r.PaymentDate IS NOT NULL AND r.PaymentDateValue IS NULL THEN 1 ELSE 0 END,
                                               N'PaymentDate must be a valid date in yyyy-mm-dd format.'),
        ('FUTURE_DATE',    'PaymentDate',      CASE WHEN r.PaymentDateValue > @Today THEN 1 ELSE 0 END,
                                               N'PaymentDate is in the future.'),
        ('INVALID_AMOUNT', 'PaidAmount',       CASE WHEN r.PaidAmount IS NOT NULL AND (r.PaidAmountValue IS NULL OR r.PaidAmountValue <= 0) THEN 1 ELSE 0 END,
                                               N'PaidAmount must be a positive amount such as 85.40.'),
        ('INVALID_AMOUNT', 'AdjustmentAmount', CASE WHEN r.AdjustmentAmount IS NOT NULL AND (r.AdjustmentAmountValue IS NULL OR r.AdjustmentAmountValue <= 0) THEN 1 ELSE 0 END,
                                               N'AdjustmentAmount must be a positive amount when present.'),
        ('INCOMPLETE_ADJUSTMENT', 'AdjustmentReasonCode',
                                               CASE WHEN (r.AdjustmentAmount IS NULL AND r.AdjustmentReasonCode IS NOT NULL)
                                                      OR (r.AdjustmentAmount IS NOT NULL AND r.AdjustmentReasonCode IS NULL) THEN 1 ELSE 0 END,
                                               N'An adjustment needs both AdjustmentAmount and AdjustmentReasonCode.'),
        ('INVALID_CODE',   'AdjustmentReasonCode',
                                               CASE WHEN r.AdjustmentReasonCode IS NOT NULL AND r.ValidAdjustmentCode IS NULL THEN 1 ELSE 0 END,
                                               N'AdjustmentReasonCode is not a valid payment adjustment code.'),
        ('INVALID_CODE',   'PaymentMethod',    CASE WHEN r.PaymentMethod IS NOT NULL AND r.PaymentMethodValue IS NULL THEN 1 ELSE 0 END,
                                               N'PaymentMethod must be EFT, Check, Card or Cash.')
    ) AS v (ErrorCode, ColumnName, IsError, Message)
    WHERE v.IsError = 1;

    /* 3. Claim checks */
    INSERT #Errors (StagingRowId, ErrorCode, ErrorColumn, ErrorMessage)
    SELECT r.StagingRowId, v.ErrorCode, v.ColumnName, v.Message
    FROM #Rows AS r
    CROSS APPLY (VALUES
        ('UNKNOWN_CLAIM',  'ClaimNumber', CASE WHEN r.ClaimNumber IS NOT NULL AND r.ClaimId IS NULL THEN 1 ELSE 0 END,
                                          N'No claim has this claim number.'),
        ('PAYER_MISMATCH', 'PayerCode',   CASE WHEN r.ClaimId IS NOT NULL AND r.PayerCode IS NOT NULL AND r.PayerCode <> r.ClaimPayerCode THEN 1 ELSE 0 END,
                                          N'The remittance payer is not the payer billed on the claim.'),
        ('PAYMENT_BEFORE_SERVICE', 'PaymentDate',
                                          CASE WHEN r.PaymentDateValue < r.ClaimServiceFromDate THEN 1 ELSE 0 END,
                                          N'PaymentDate is before the claim''s date of service.')
    ) AS v (ErrorCode, ColumnName, IsError, Message)
    WHERE v.IsError = 1;

    /* 4. Duplicate references inside the file: keep the first */
    INSERT #Errors (StagingRowId, ErrorCode, ErrorColumn, ErrorMessage)
    SELECT d.StagingRowId, 'DUPLICATE_IN_FILE', 'PaymentReference', N'This payment reference appears more than once in the file.'
    FROM (SELECT StagingRowId, ROW_NUMBER() OVER (PARTITION BY PaymentReference ORDER BY StagingRowId) AS rn
          FROM #Rows WHERE PaymentReference IS NOT NULL) AS d
    WHERE d.rn > 1;

    /* 5. Already posted (incremental load): skipped, not an error */
    SELECT r.StagingRowId
    INTO #Skipped
    FROM #Rows AS r
    WHERE EXISTS (SELECT 1 FROM dbo.Payments AS p WHERE p.PaymentReference = r.PaymentReference);

    DELETE e FROM #Errors AS e WHERE EXISTS (SELECT 1 FROM #Skipped AS s WHERE s.StagingRowId = e.StagingRowId);

    /* 6. Closed claims (after skips: re-sending an already posted payment is not an error) */
    INSERT #Errors (StagingRowId, ErrorCode, ErrorColumn, ErrorMessage)
    SELECT r.StagingRowId, 'CLAIM_CLOSED', 'ClaimNumber', N'The claim is paid or voided; payments cannot be posted to it.'
    FROM #Rows AS r
    WHERE r.ClaimIsOpen = 0
      AND NOT EXISTS (SELECT 1 FROM #Skipped AS s WHERE s.StagingRowId = r.StagingRowId);

    /* 7. Overpayment: running total per claim over the rows that are still valid */
    INSERT #Errors (StagingRowId, ErrorCode, ErrorColumn, ErrorMessage)
    SELECT x.StagingRowId, 'OVERPAYMENT', 'PaidAmount',
           N'Applying this row would pay or adjust more than the claim balance.'
    FROM (SELECT r.StagingRowId, r.ClaimBalance,
                 SUM(r.PaidAmountValue + ISNULL(r.AdjustmentAmountValue, 0))
                     OVER (PARTITION BY r.ClaimId ORDER BY r.StagingRowId ROWS UNBOUNDED PRECEDING) AS RunningTotal
          FROM #Rows AS r
          WHERE r.ClaimId IS NOT NULL
            AND NOT EXISTS (SELECT 1 FROM #Errors  AS e WHERE e.StagingRowId = r.StagingRowId)
            AND NOT EXISTS (SELECT 1 FROM #Skipped AS s WHERE s.StagingRowId = r.StagingRowId)) AS x
    WHERE x.RunningTotal > x.ClaimBalance;

    BEGIN TRANSACTION;

    DELETE dbo.ImportErrors WHERE ImportLogId = @ImportLogId AND ErrorSource = 'Database';

    INSERT dbo.ImportErrors (ImportLogId, StagingRowId, RecordKey, ErrorSource, ErrorCode, ErrorColumn, ErrorMessage, RawData)
    SELECT @ImportLogId, e.StagingRowId, LEFT(r.PaymentReference, 50), 'Database', e.ErrorCode, e.ErrorColumn, e.ErrorMessage,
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
    FROM stg.PaymentLines AS s
    WHERE s.ImportLogId = @ImportLogId;

    COMMIT TRANSACTION;

    SELECT ValidationStatus, COUNT(*) AS RowCnt
    FROM stg.PaymentLines
    WHERE ImportLogId = @ImportLogId
    GROUP BY ValidationStatus;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Import_LoadPayments
    @ImportLogId int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM dbo.ImportLogs
                   WHERE ImportLogId = @ImportLogId AND PackageName = 'ImportPayments' AND Status = 'Running')
        THROW 50409, N'The import run does not exist or is not running.', 1;
    IF EXISTS (SELECT 1 FROM stg.PaymentLines WHERE ImportLogId = @ImportLogId AND ValidationStatus IS NULL)
        THROW 50409, N'Staged rows have not been validated. Run dbo.usp_Import_ValidatePayments first.', 1;

    DECLARE @CreatedBy nvarchar(100) = N'etl:ImportPayments';
    DECLARE @StatusChanges TABLE (ClaimId int NOT NULL, OldStatus varchar(20) NOT NULL, NewStatus varchar(20) NOT NULL);

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT v.StagingRowId, c.ClaimId, v.PaymentReference, v.PaymentDateValue, v.PaidAmountValue,
               v.PaymentMethodValue, v.AdjustmentReasonCode, v.AdjustmentAmountValue
        INTO #Valid
        FROM stg.PaymentLinesTyped AS v
        JOIN dbo.Claims AS c WITH (UPDLOCK) ON c.ClaimNumber = v.ClaimNumber
        WHERE v.ImportLogId = @ImportLogId AND v.ValidationStatus = 'Valid';

        INSERT dbo.Payments (ClaimId, PaymentReference, PaymentDate, Amount, PaymentMethod, PaymentSource, ImportLogId, CreatedBy)
        SELECT ClaimId, PaymentReference, PaymentDateValue, PaidAmountValue, PaymentMethodValue, 'Payer', @ImportLogId, @CreatedBy
        FROM #Valid
        ORDER BY StagingRowId;

        INSERT dbo.Adjustments (ClaimId, PaymentId, ReasonCode, AdjustmentDate, Amount, ImportLogId, CreatedBy)
        SELECT v.ClaimId, p.PaymentId, UPPER(v.AdjustmentReasonCode), v.PaymentDateValue, v.AdjustmentAmountValue, @ImportLogId, @CreatedBy
        FROM #Valid AS v
        JOIN dbo.Payments AS p ON p.PaymentReference = v.PaymentReference
        WHERE v.AdjustmentAmountValue IS NOT NULL;

        -- Running totals and status. SET expressions see the row's values from before the update.
        UPDATE c
        SET    PaidAmount       = c.PaidAmount + t.Paid,
               AdjustmentAmount = c.AdjustmentAmount + t.Adjusted,
               StatusCode       = CASE WHEN c.BalanceAmount - t.Paid - t.Adjusted = 0 THEN 'Paid' ELSE 'PartiallyPaid' END,
               ModifiedAt       = SYSUTCDATETIME(),
               ModifiedBy       = @CreatedBy
        OUTPUT inserted.ClaimId, deleted.StatusCode, inserted.StatusCode INTO @StatusChanges (ClaimId, OldStatus, NewStatus)
        FROM dbo.Claims AS c
        JOIN (SELECT ClaimId, SUM(PaidAmountValue) AS Paid, SUM(ISNULL(AdjustmentAmountValue, 0)) AS Adjusted
              FROM #Valid GROUP BY ClaimId) AS t
          ON t.ClaimId = c.ClaimId;

        INSERT dbo.ClaimStatusHistory (ClaimId, FromStatusCode, ToStatusCode, ChangedBy, Note)
        SELECT ClaimId, OldStatus, NewStatus, @CreatedBy, CONCAT(N'Remittance posted by import run ', @ImportLogId, N'.')
        FROM @StatusChanges
        WHERE OldStatus <> NewStatus;

        DECLARE @Pipeline int = (SELECT COUNT(*) FROM dbo.ImportErrors WHERE ImportLogId = @ImportLogId AND ErrorSource = 'Pipeline');
        DECLARE @Valid int, @Rejected int, @Skipped int, @Staged int;

        SELECT @Staged   = COUNT(*),
               @Valid    = SUM(CASE WHEN ValidationStatus = 'Valid'    THEN 1 ELSE 0 END),
               @Rejected = SUM(CASE WHEN ValidationStatus = 'Rejected' THEN 1 ELSE 0 END),
               @Skipped  = SUM(CASE WHEN ValidationStatus = 'Skipped'  THEN 1 ELSE 0 END)
        FROM stg.PaymentLines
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
