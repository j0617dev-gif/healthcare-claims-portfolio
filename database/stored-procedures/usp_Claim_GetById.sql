/* =============================================================================
   dbo.usp_Claim_GetById
   Everything the claim detail page needs, in one round trip:
     1. claim header      2. claim lines        3. payments
     4. adjustments       5. status history
   If the claim does not exist, every result set is empty (the API returns 404).
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE dbo.usp_Claim_GetById
    @ClaimId int
AS
BEGIN
    SET NOCOUNT ON;

    -- 1. Header
    SELECT c.ClaimId,
           c.ClaimNumber,
           c.PatientId,
           pt.MRN,
           pt.FirstName  AS PatientFirstName,
           pt.LastName   AS PatientLastName,
           pt.DateOfBirth AS PatientDateOfBirth,
           pt.MemberId,
           c.ProviderId,
           pr.ProviderName,
           pr.NPI        AS ProviderNpi,
           c.PayerId,
           py.PayerName,
           py.PayerType,
           c.ServiceFromDate,
           c.ServiceToDate,
           c.SubmittedDate,
           c.StatusCode,
           cs.DisplayName AS StatusName,
           cs.IsOpen,
           c.TotalCharge,
           c.PaidAmount,
           c.AdjustmentAmount,
           c.BalanceAmount,
           c.DenialReasonCode,
           rc.Description AS DenialReasonDescription,
           c.DeniedDate,
           c.ImportLogId,
           c.CreatedAt,
           c.CreatedBy,
           c.ModifiedAt,
           c.ModifiedBy,
           c.RowVer AS RowVersion
    FROM dbo.Claims AS c
    JOIN dbo.Patients AS pt ON pt.PatientId = c.PatientId
    JOIN dbo.Providers AS pr ON pr.ProviderId = c.ProviderId
    JOIN dbo.InsurancePayers AS py ON py.PayerId = c.PayerId
    JOIN dbo.ClaimStatuses AS cs ON cs.StatusCode = c.StatusCode
    LEFT JOIN dbo.AdjustmentReasonCodes AS rc ON rc.ReasonCode = c.DenialReasonCode
    WHERE c.ClaimId = @ClaimId;

    -- 2. Lines
    SELECT cd.ClaimDetailId, cd.LineNumber, cd.ServiceDate, cd.ProcedureCode, cd.Modifier,
           cd.DiagnosisCode, cd.Units, cd.ChargeAmount
    FROM dbo.ClaimDetails AS cd
    WHERE cd.ClaimId = @ClaimId
    ORDER BY cd.LineNumber;

    -- 3. Payments
    SELECT p.PaymentId, p.PaymentReference, p.PaymentDate, p.Amount, p.PaymentMethod, p.PaymentSource,
           p.CreatedAt, p.CreatedBy
    FROM dbo.Payments AS p
    WHERE p.ClaimId = @ClaimId
    ORDER BY p.PaymentDate, p.PaymentId;

    -- 4. Adjustments
    SELECT a.AdjustmentId, a.PaymentId, a.ReasonCode, rc.GroupCode, rc.Description AS ReasonDescription,
           a.AdjustmentDate, a.Amount, a.CreatedAt, a.CreatedBy
    FROM dbo.Adjustments AS a
    JOIN dbo.AdjustmentReasonCodes AS rc ON rc.ReasonCode = a.ReasonCode
    WHERE a.ClaimId = @ClaimId
    ORDER BY a.AdjustmentDate, a.AdjustmentId;

    -- 5. Status history, newest first
    SELECT h.ClaimStatusHistoryId, h.FromStatusCode, h.ToStatusCode, ts.DisplayName AS ToStatusName,
           h.ChangedAt, h.ChangedBy, h.Note
    FROM dbo.ClaimStatusHistory AS h
    JOIN dbo.ClaimStatuses AS ts ON ts.StatusCode = h.ToStatusCode
    WHERE h.ClaimId = @ClaimId
    ORDER BY h.ChangedAt DESC, h.ClaimStatusHistoryId DESC;
END;
GO
