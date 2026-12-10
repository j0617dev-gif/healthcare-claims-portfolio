/* =============================================================================
   dbo.usp_Payment_Process
   Posts one payment (and an optional adjustment from the same remittance) to
   a claim, updates the claim's running totals and moves its status to Paid or
   PartiallyPaid - all in a single transaction.

   Concurrency: the claim row is read WITH (UPDLOCK, HOLDLOCK), so two people
   posting to the same claim at the same time are serialized and the balance
   check cannot be bypassed. The CK_Claims_NoOverpayment constraint is a
   second safety net.

   Idempotency: PaymentReference is unique. Posting the same reference twice
   returns 50409 instead of creating a duplicate payment.

   Simplification: overpayments (credit balances) are rejected rather than
   recorded; see docs/ARCHITECTURE.md.

   Errors: 50400 invalid input, 50404 claim not found, 50409 conflict.
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Payment_Process
    @ClaimId               int,
    @PaymentReference      varchar(30),
    @PaymentDate           date,
    @Amount                decimal(12,2),
    @PaymentMethod         varchar(10),
    @PaymentSource         varchar(10)   = 'Payer',
    @AdjustmentAmount      decimal(12,2) = NULL,
    @AdjustmentReasonCode  varchar(10)   = NULL,
    @CreatedBy             nvarchar(100),
    @PaymentId             int           OUTPUT,
    @NewStatusCode         varchar(20)   OUTPUT,
    @NewBalance            decimal(12,2) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @PaymentReference = NULLIF(LTRIM(RTRIM(@PaymentReference)), '');
    IF @AdjustmentAmount = 0 SET @AdjustmentAmount = NULL;

    /* ---- Validation that needs no locks ---- */
    IF @PaymentReference IS NULL
        THROW 50400, N'A payment reference is required.', 1;
    IF @Amount IS NULL OR @Amount <= 0
        THROW 50400, N'The payment amount must be greater than zero.', 1;
    IF @PaymentDate IS NULL OR @PaymentDate > CAST(SYSDATETIME() AS date)
        THROW 50400, N'The payment date is required and cannot be in the future.', 1;
    IF @PaymentMethod IS NULL OR @PaymentMethod NOT IN ('EFT', 'Check', 'Card', 'Cash')
        THROW 50400, N'Payment method must be EFT, Check, Card or Cash.', 1;
    IF @PaymentSource IS NULL OR @PaymentSource NOT IN ('Payer', 'Patient')
        THROW 50400, N'Payment source must be Payer or Patient.', 1;
    IF @AdjustmentAmount < 0
        THROW 50400, N'The adjustment amount cannot be negative.', 1;
    IF (@AdjustmentAmount IS NOT NULL AND @AdjustmentReasonCode IS NULL)
       OR (@AdjustmentAmount IS NULL AND @AdjustmentReasonCode IS NOT NULL)
        THROW 50400, N'An adjustment needs both an amount and a reason code.', 1;
    IF @AdjustmentReasonCode IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM dbo.AdjustmentReasonCodes WHERE ReasonCode = @AdjustmentReasonCode AND IsDenial = 0)
        THROW 50400, N'The adjustment reason code is not valid for payment posting.', 1;

    DECLARE @CurrentStatus varchar(20),
            @IsOpen        bit,
            @Balance       decimal(12,2),
            @ServiceFrom   date,
            @Message       nvarchar(400);

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @CurrentStatus = c.StatusCode,
               @IsOpen        = cs.IsOpen,
               @Balance       = c.BalanceAmount,
               @ServiceFrom   = c.ServiceFromDate
        FROM dbo.Claims AS c WITH (UPDLOCK, HOLDLOCK)
        JOIN dbo.ClaimStatuses AS cs ON cs.StatusCode = c.StatusCode
        WHERE c.ClaimId = @ClaimId;

        IF @CurrentStatus IS NULL
            THROW 50404, N'Claim not found.', 1;

        IF @IsOpen = 0
        BEGIN
            SET @Message = CONCAT(N'Payments cannot be posted to a claim with status ', @CurrentStatus, N'.');
            THROW 50409, @Message, 1;
        END;

        IF @PaymentDate < @ServiceFrom
            THROW 50400, N'The payment date cannot be before the date of service.', 1;

        IF EXISTS (SELECT 1 FROM dbo.Payments WHERE PaymentReference = @PaymentReference)
            THROW 50409, N'A payment with this reference has already been posted.', 1;

        IF @Amount + ISNULL(@AdjustmentAmount, 0) > @Balance
        BEGIN
            SET @Message = CONCAT(N'The payment and adjustment total more than the claim balance of ',
                                  FORMAT(@Balance, 'N2', 'en-US'), N'.');
            THROW 50400, @Message, 1;
        END;

        SET @NewBalance    = @Balance - @Amount - ISNULL(@AdjustmentAmount, 0);
        SET @NewStatusCode = CASE WHEN @NewBalance = 0 THEN 'Paid' ELSE 'PartiallyPaid' END;

        INSERT dbo.Payments (ClaimId, PaymentReference, PaymentDate, Amount, PaymentMethod, PaymentSource, CreatedBy)
        VALUES (@ClaimId, @PaymentReference, @PaymentDate, @Amount, @PaymentMethod, @PaymentSource, @CreatedBy);

        SET @PaymentId = CAST(SCOPE_IDENTITY() AS int);

        IF @AdjustmentAmount IS NOT NULL
            INSERT dbo.Adjustments (ClaimId, PaymentId, ReasonCode, AdjustmentDate, Amount, CreatedBy)
            VALUES (@ClaimId, @PaymentId, @AdjustmentReasonCode, @PaymentDate, @AdjustmentAmount, @CreatedBy);

        UPDATE dbo.Claims
        SET    PaidAmount       = PaidAmount + @Amount,
               AdjustmentAmount = AdjustmentAmount + ISNULL(@AdjustmentAmount, 0),
               StatusCode       = @NewStatusCode,
               ModifiedAt       = SYSUTCDATETIME(),
               ModifiedBy       = @CreatedBy
        WHERE  ClaimId = @ClaimId;

        IF @NewStatusCode <> @CurrentStatus
            INSERT dbo.ClaimStatusHistory (ClaimId, FromStatusCode, ToStatusCode, ChangedBy, Note)
            VALUES (@ClaimId, @CurrentStatus, @NewStatusCode, @CreatedBy,
                    CONCAT(N'Payment ', @PaymentReference, N' posted.'));

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
