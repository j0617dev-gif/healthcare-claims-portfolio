/* =============================================================================
   dbo.usp_Claim_Create
   Creates a claim and all of its lines in one transaction.
   The lines arrive in a table-valued parameter (dbo.ClaimLineInput), so the
   API needs one call per claim rather than one call per line.

   Errors: 50400 = invalid input.
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Claim_Create
    @PatientId        int,
    @ProviderId       int,
    @PayerId          int,
    @ServiceFromDate  date,
    @ServiceToDate    date,
    @SubmittedDate    date = NULL,          -- defaults to today
    @Lines            dbo.ClaimLineInput READONLY,
    @CreatedBy        nvarchar(100),
    @ClaimId          int         OUTPUT,
    @ClaimNumber      varchar(20) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- any run-time error rolls back the whole transaction

    DECLARE @Today date = CAST(SYSDATETIME() AS date);
    SET @SubmittedDate = ISNULL(@SubmittedDate, @Today);

    /* ---- Validation (before any locks are taken) ---- */
    IF @ServiceFromDate IS NULL OR @ServiceToDate IS NULL
        THROW 50400, N'Service from and to dates are required.', 1;
    IF @ServiceToDate < @ServiceFromDate
        THROW 50400, N'The service "to" date must be on or after the "from" date.', 1;
    IF @ServiceFromDate > @Today
        THROW 50400, N'The date of service cannot be in the future.', 1;
    IF @SubmittedDate < @ServiceFromDate OR @SubmittedDate > @Today
        THROW 50400, N'The submitted date must be between the date of service and today.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.Patients WHERE PatientId = @PatientId)
        THROW 50400, N'The patient does not exist.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.Providers WHERE ProviderId = @ProviderId AND IsActive = 1)
        THROW 50400, N'The provider does not exist or is inactive.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.InsurancePayers WHERE PayerId = @PayerId AND IsActive = 1)
        THROW 50400, N'The payer does not exist or is inactive.', 1;

    DECLARE @LineCount int, @TotalCharge decimal(12,2);
    SELECT @LineCount = COUNT(*), @TotalCharge = SUM(ChargeAmount) FROM @Lines;

    IF @LineCount = 0
        THROW 50400, N'A claim needs at least one line.', 1;
    IF @LineCount > 50
        THROW 50400, N'A claim can have at most 50 lines.', 1;
    IF EXISTS (SELECT 1 FROM @Lines WHERE LineNumber NOT BETWEEN 1 AND 50)
        THROW 50400, N'Line numbers must be between 1 and 50.', 1;
    IF EXISTS (SELECT 1 FROM @Lines WHERE ServiceDate NOT BETWEEN @ServiceFromDate AND @ServiceToDate)
        THROW 50400, N'Each line''s date of service must fall within the claim''s service dates.', 1;
    IF EXISTS (SELECT 1 FROM @Lines WHERE Units NOT BETWEEN 1 AND 999)
        THROW 50400, N'Units must be between 1 and 999.', 1;
    IF EXISTS (SELECT 1 FROM @Lines WHERE ChargeAmount <= 0)
        THROW 50400, N'Each line charge must be greater than zero.', 1;
    IF EXISTS (SELECT 1 FROM @Lines WHERE ProcedureCode NOT LIKE '[0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z]')
        THROW 50400, N'Procedure codes must be 5 letters or digits (CPT/HCPCS format).', 1;
    IF EXISTS (SELECT 1 FROM @Lines WHERE DiagnosisCode NOT LIKE '[A-Z][0-9][0-9A-Z]%' OR LEN(DiagnosisCode) > 8)
        THROW 50400, N'Diagnosis codes must be in ICD-10-CM format, for example E11.9.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Sequence int = NEXT VALUE FOR dbo.ClaimNumberSequence;
        SET @ClaimNumber = CONCAT('CLM', @Sequence);

        INSERT dbo.Claims
            (ClaimNumber, PatientId, ProviderId, PayerId, ServiceFromDate, ServiceToDate,
             SubmittedDate, StatusCode, TotalCharge, CreatedBy)
        VALUES
            (@ClaimNumber, @PatientId, @ProviderId, @PayerId, @ServiceFromDate, @ServiceToDate,
             @SubmittedDate, 'Submitted', @TotalCharge, @CreatedBy);

        SET @ClaimId = CAST(SCOPE_IDENTITY() AS int);

        INSERT dbo.ClaimDetails (ClaimId, LineNumber, ServiceDate, ProcedureCode, Modifier, DiagnosisCode, Units, ChargeAmount)
        SELECT @ClaimId, LineNumber, ServiceDate, UPPER(ProcedureCode), UPPER(NULLIF(Modifier, '')),
               UPPER(DiagnosisCode), Units, ChargeAmount
        FROM @Lines;

        INSERT dbo.ClaimStatusHistory (ClaimId, FromStatusCode, ToStatusCode, ChangedBy, Note)
        VALUES (@ClaimId, NULL, 'Submitted', @CreatedBy, N'Claim created.');

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
