/* =============================================================================
   Import (ETL) run logging and history.

   dbo.usp_ImportLog_Start      - called first by each SSIS package
   dbo.usp_ImportLog_Fail       - called by the package's OnError handler
   dbo.usp_ImportLogs_Search    - import history page (paged, newest first)
   dbo.usp_ImportLog_GetDetails - one run: header, error summary, errors (paged)
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

/* -----------------------------------------------------------------------------
   Starts a run and decides whether it should go ahead.

   Safe reruns:
   * A file that was already loaded successfully is not processed again: a
     'Skipped' log row is written and @IsAlreadyLoaded = 1 is returned, which
     the package uses to stop. @ForceReload = 1 overrides this; rows that
     already exist are still skipped one by one, so even a forced rerun cannot
     duplicate data.
   * Only one run per package at a time. A 'Running' row older than 2 hours is
     treated as abandoned (the process died) and marked Failed.
   * sp_getapplock makes the check-then-insert atomic when two runs start at once.
   ----------------------------------------------------------------------------- */
CREATE OR ALTER PROCEDURE dbo.usp_ImportLog_Start
    @PackageName      varchar(50),
    @SourceFilePath   nvarchar(500),
    @ExecutionId      uniqueidentifier = NULL,
    @ForceReload      bit = 0,
    @ImportLogId      int OUTPUT,
    @IsAlreadyLoaded  bit OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @PackageName NOT IN ('ImportClaims', 'ImportPayments')
        THROW 50400, N'Unknown package name.', 1;
    IF NULLIF(LTRIM(RTRIM(@SourceFilePath)), N'') IS NULL
        THROW 50400, N'Source file path is required.', 1;

    -- Keep only the file name (never store local folder paths).
    DECLARE @Normalized nvarchar(500) = REPLACE(@SourceFilePath, N'/', N'\');
    DECLARE @FileName nvarchar(260) = RIGHT(@Normalized, CHARINDEX(N'\', REVERSE(N'\' + @Normalized)) - 1);
    DECLARE @Lock int, @PreviousRunId int, @Message nvarchar(400);

    SET @IsAlreadyLoaded = 0;

    BEGIN TRY
        BEGIN TRANSACTION;

        EXEC @Lock = sys.sp_getapplock @Resource = @PackageName, @LockMode = 'Exclusive',
                                       @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF @Lock < 0
            THROW 50409, N'Could not acquire the import lock; another run is starting.', 1;

        UPDATE dbo.ImportLogs
        SET    Status = 'Failed', EndedAt = SYSUTCDATETIME(),
               ErrorMessage = N'Abandoned: no completion was recorded within 2 hours.'
        WHERE  PackageName = @PackageName AND Status = 'Running'
          AND  StartedAt < DATEADD(HOUR, -2, SYSUTCDATETIME());

        IF EXISTS (SELECT 1 FROM dbo.ImportLogs WHERE PackageName = @PackageName AND Status = 'Running')
        BEGIN
            SET @Message = CONCAT(N'Another ', @PackageName, N' run is still in progress.');
            THROW 50409, @Message, 1;
        END;

        SELECT TOP (1) @PreviousRunId = ImportLogId
        FROM dbo.ImportLogs
        WHERE PackageName = @PackageName
          AND SourceFileName = @FileName
          AND Status IN ('Succeeded', 'SucceededWithErrors')
        ORDER BY ImportLogId DESC;

        IF @PreviousRunId IS NOT NULL AND @ForceReload = 0
        BEGIN
            INSERT dbo.ImportLogs (PackageName, SourceFileName, ExecutionId, Status, EndedAt,
                                   RowsRead, RowsLoaded, RowsRejected, RowsSkipped, ErrorMessage)
            VALUES (@PackageName, @FileName, @ExecutionId, 'Skipped', SYSUTCDATETIME(), 0, 0, 0, 0,
                    CONCAT(N'File already loaded by import run ', @PreviousRunId, N'. Use ForceReload to process it again.'));
            SET @ImportLogId = CAST(SCOPE_IDENTITY() AS int);
            SET @IsAlreadyLoaded = 1;
        END
        ELSE
        BEGIN
            INSERT dbo.ImportLogs (PackageName, SourceFileName, ExecutionId, Status)
            VALUES (@PackageName, @FileName, @ExecutionId, 'Running');
            SET @ImportLogId = CAST(SCOPE_IDENTITY() AS int);

            -- Staging holds one run at a time per package.
            IF @PackageName = 'ImportClaims'
                TRUNCATE TABLE stg.ClaimLines;
            ELSE
                TRUNCATE TABLE stg.PaymentLines;
        END;

        COMMIT TRANSACTION;   -- also releases the app lock
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_ImportLog_Fail
    @ImportLogId   int,
    @ErrorMessage  nvarchar(2000)
AS
BEGIN
    SET NOCOUNT ON;

    UPDATE dbo.ImportLogs
    SET    Status       = 'Failed',
           EndedAt      = SYSUTCDATETIME(),
           ErrorMessage = LEFT(ISNULL(@ErrorMessage, N'Unknown error.'), 2000)
    WHERE  ImportLogId = @ImportLogId
      AND  Status = 'Running';
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_ImportLogs_Search
    @PackageName  varchar(50) = NULL,
    @Status       varchar(20) = NULL,
    @PageNumber   int = 1,
    @PageSize     int = 25,
    @TotalCount   int = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    IF @PageNumber IS NULL OR @PageNumber < 1
        THROW 50400, N'PageNumber must be 1 or greater.', 1;
    IF @PageSize IS NULL OR @PageSize NOT BETWEEN 1 AND 100
        THROW 50400, N'PageSize must be between 1 and 100.', 1;

    SELECT @TotalCount = COUNT(*)
    FROM dbo.ImportLogs
    WHERE (@PackageName IS NULL OR PackageName = @PackageName)
      AND (@Status IS NULL OR Status = @Status);

    SELECT ImportLogId, PackageName, SourceFileName, Status, StartedAt, EndedAt,
           DATEDIFF(MILLISECOND, StartedAt, EndedAt) AS DurationMs,
           RowsRead, RowsLoaded, RowsRejected, RowsSkipped, ErrorMessage, ExecutedBy
    FROM dbo.ImportLogs
    WHERE (@PackageName IS NULL OR PackageName = @PackageName)
      AND (@Status IS NULL OR Status = @Status)
    ORDER BY StartedAt DESC, ImportLogId DESC
    OFFSET (@PageNumber - 1) * @PageSize ROWS FETCH NEXT @PageSize ROWS ONLY;
END;
GO

CREATE OR ALTER PROCEDURE dbo.usp_ImportLog_GetDetails
    @ImportLogId  int,
    @PageNumber   int = 1,
    @PageSize     int = 50,
    @TotalErrors  int = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    IF @PageNumber IS NULL OR @PageNumber < 1
        THROW 50400, N'PageNumber must be 1 or greater.', 1;
    IF @PageSize IS NULL OR @PageSize NOT BETWEEN 1 AND 200
        THROW 50400, N'PageSize must be between 1 and 200.', 1;

    -- 1. Run header (empty if the id does not exist)
    SELECT ImportLogId, PackageName, SourceFileName, ExecutionId, Status, StartedAt, EndedAt,
           DATEDIFF(MILLISECOND, StartedAt, EndedAt) AS DurationMs,
           RowsRead, RowsLoaded, RowsRejected, RowsSkipped, ErrorMessage, ExecutedBy
    FROM dbo.ImportLogs
    WHERE ImportLogId = @ImportLogId;

    -- 2. Error counts by code
    SELECT ErrorCode, ErrorSource, COUNT(*) AS ErrorCount
    FROM dbo.ImportErrors
    WHERE ImportLogId = @ImportLogId
    GROUP BY ErrorCode, ErrorSource
    ORDER BY ErrorCount DESC, ErrorCode;

    -- 3. Errors, one page
    SELECT @TotalErrors = COUNT(*) FROM dbo.ImportErrors WHERE ImportLogId = @ImportLogId;

    SELECT ImportErrorId, StagingRowId, RecordKey, ErrorSource, ErrorCode, ErrorColumn, ErrorMessage, RawData, CreatedAt
    FROM dbo.ImportErrors
    WHERE ImportLogId = @ImportLogId
    ORDER BY ImportErrorId
    OFFSET (@PageNumber - 1) * @PageSize ROWS FETCH NEXT @PageSize ROWS ONLY;
END;
GO
