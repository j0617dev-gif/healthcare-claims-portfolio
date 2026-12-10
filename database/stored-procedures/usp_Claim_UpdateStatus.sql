/* =============================================================================
   dbo.usp_Claim_UpdateStatus
   Manual status change by a billing user (for example Denied -> Appealed).

   * Optimistic concurrency: the caller sends the RowVersion it last read. If
     someone else changed the claim since, the update is refused (50409) and the
     user reloads, instead of silently overwriting the other change.
   * Only transitions marked IsManual = 1 in dbo.ClaimStatusTransitions are
     allowed. Paid / PartiallyPaid are set by payment posting only.
   * Every change is written to dbo.ClaimStatusHistory.

   Errors: 50400 invalid input, 50404 claim not found, 50409 conflict.
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Claim_UpdateStatus
    @ClaimId           int,
    @NewStatusCode     varchar(20),
    @DenialReasonCode  varchar(10)   = NULL,   -- required when @NewStatusCode = 'Denied'
    @Note              nvarchar(500) = NULL,
    @RowVersion        binary(8),
    @ChangedBy         nvarchar(100),
    @NewRowVersion     binary(8) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @NewStatusCode = 'Denied'
       AND NOT EXISTS (SELECT 1 FROM dbo.AdjustmentReasonCodes WHERE ReasonCode = @DenialReasonCode AND IsDenial = 1)
        THROW 50400, N'A valid denial reason code is required when denying a claim.', 1;
    IF @NewStatusCode <> 'Denied' AND @DenialReasonCode IS NOT NULL
        THROW 50400, N'A denial reason code can only be given when denying a claim.', 1;

    DECLARE @CurrentStatus varchar(20), @CurrentRowVersion binary(8), @Message nvarchar(400);

    BEGIN TRY
        BEGIN TRANSACTION;

        -- UPDLOCK + HOLDLOCK: nobody else can change this claim between the checks and the update.
        SELECT @CurrentStatus = StatusCode, @CurrentRowVersion = RowVer
        FROM dbo.Claims WITH (UPDLOCK, HOLDLOCK)
        WHERE ClaimId = @ClaimId;

        IF @CurrentStatus IS NULL
            THROW 50404, N'Claim not found.', 1;

        IF @CurrentRowVersion <> @RowVersion
            THROW 50409, N'This claim was changed by someone else. Reload it and try again.', 1;

        IF NOT EXISTS (SELECT 1 FROM dbo.ClaimStatusTransitions
                       WHERE FromStatusCode = @CurrentStatus AND ToStatusCode = @NewStatusCode AND IsManual = 1)
        BEGIN
            SET @Message = CONCAT(N'A claim cannot be changed from ', @CurrentStatus, N' to ', @NewStatusCode, N'.');
            THROW 50409, @Message, 1;
        END;

        UPDATE dbo.Claims
        SET    StatusCode       = @NewStatusCode,
               DenialReasonCode = CASE WHEN @NewStatusCode = 'Denied' THEN @DenialReasonCode ELSE DenialReasonCode END,
               DeniedDate       = CASE WHEN @NewStatusCode = 'Denied' THEN CAST(SYSDATETIME() AS date) ELSE DeniedDate END,
               ModifiedAt       = SYSUTCDATETIME(),
               ModifiedBy       = @ChangedBy
        WHERE  ClaimId = @ClaimId;

        INSERT dbo.ClaimStatusHistory (ClaimId, FromStatusCode, ToStatusCode, ChangedBy, Note)
        VALUES (@ClaimId, @CurrentStatus, @NewStatusCode, @ChangedBy,
                COALESCE(@Note, CASE WHEN @NewStatusCode = 'Denied' THEN CONCAT(N'Denied with reason ', @DenialReasonCode, N'.') END));

        SELECT @NewRowVersion = RowVer FROM dbo.Claims WHERE ClaimId = @ClaimId;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
