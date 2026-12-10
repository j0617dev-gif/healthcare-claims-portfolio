/* =============================================================================
   060_staging_views.sql
   Typed views over the raw staging text: values are trimmed, blanks become
   NULL, and TRY_CONVERT turns text into dates / numbers (NULL when the text is
   not valid). Validation and load procedures both read these views, so the
   conversion rules live in one place.

   File format rules (also in docs/ETL.md):
     dates   yyyy-mm-dd (style 23)
     amounts plain decimals such as 1250.00, no currency symbol or thousands separator
   ============================================================================= */
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER VIEW stg.ClaimLinesTyped
AS
SELECT s.StagingRowId,
       s.ImportLogId,
       s.ValidationStatus,
       t.ClaimNumber, t.PatientMRN, t.ProviderNPI, t.PayerCode,
       t.ServiceFromDate, t.ServiceToDate, t.SubmittedDate,
       t.LineNumber, t.ProcedureCode, t.Modifier, t.DiagnosisCode, t.Units, t.ChargeAmount,
       TRY_CONVERT(date, t.ServiceFromDate, 23)                    AS ServiceFromDateValue,
       TRY_CONVERT(date, ISNULL(t.ServiceToDate, t.ServiceFromDate), 23) AS ServiceToDateValue,
       TRY_CONVERT(date, t.SubmittedDate, 23)                      AS SubmittedDateValue,
       TRY_CONVERT(smallint, t.LineNumber)                         AS LineNumberValue,
       TRY_CONVERT(smallint, t.Units)                              AS UnitsValue,
       TRY_CONVERT(decimal(12,2), t.ChargeAmount)                  AS ChargeAmountValue,
       -- RawData keeps one position per column ("a||c"), so an empty field stays visible.
       -- CONCAT_WS skips NULL arguments, hence the ISNULL around each value.
       CONCAT_WS(N'|', ISNULL(t.ClaimNumber, N''), ISNULL(t.PatientMRN, N''), ISNULL(t.ProviderNPI, N''),
                 ISNULL(t.PayerCode, N''), ISNULL(t.ServiceFromDate, N''), ISNULL(t.ServiceToDate, N''),
                 ISNULL(t.SubmittedDate, N''), ISNULL(t.LineNumber, N''), ISNULL(t.ProcedureCode, N''),
                 ISNULL(t.Modifier, N''), ISNULL(t.DiagnosisCode, N''), ISNULL(t.Units, N''),
                 ISNULL(t.ChargeAmount, N''))                      AS RawData
FROM stg.ClaimLines AS s
CROSS APPLY (SELECT
    NULLIF(LTRIM(RTRIM(s.ClaimNumber)), N'')     AS ClaimNumber,
    NULLIF(LTRIM(RTRIM(s.PatientMRN)), N'')      AS PatientMRN,
    NULLIF(LTRIM(RTRIM(s.ProviderNPI)), N'')     AS ProviderNPI,
    NULLIF(LTRIM(RTRIM(s.PayerCode)), N'')       AS PayerCode,
    NULLIF(LTRIM(RTRIM(s.ServiceFromDate)), N'') AS ServiceFromDate,
    NULLIF(LTRIM(RTRIM(s.ServiceToDate)), N'')   AS ServiceToDate,
    NULLIF(LTRIM(RTRIM(s.SubmittedDate)), N'')   AS SubmittedDate,
    NULLIF(LTRIM(RTRIM(s.LineNumber)), N'')      AS LineNumber,
    NULLIF(LTRIM(RTRIM(s.ProcedureCode)), N'')   AS ProcedureCode,
    NULLIF(LTRIM(RTRIM(s.Modifier)), N'')        AS Modifier,
    NULLIF(LTRIM(RTRIM(s.DiagnosisCode)), N'')   AS DiagnosisCode,
    NULLIF(LTRIM(RTRIM(s.Units)), N'')           AS Units,
    NULLIF(LTRIM(RTRIM(s.ChargeAmount)), N'')    AS ChargeAmount) AS t;
GO

CREATE OR ALTER VIEW stg.PaymentLinesTyped
AS
SELECT s.StagingRowId,
       s.ImportLogId,
       s.ValidationStatus,
       t.PaymentReference, t.ClaimNumber, t.PayerCode, t.PaymentDate, t.PaidAmount,
       t.AdjustmentReasonCode, t.AdjustmentAmount, t.PaymentMethod,
       TRY_CONVERT(date, t.PaymentDate, 23)            AS PaymentDateValue,
       TRY_CONVERT(decimal(12,2), t.PaidAmount)        AS PaidAmountValue,
       TRY_CONVERT(decimal(12,2), t.AdjustmentAmount)  AS AdjustmentAmountValue,
       CASE UPPER(t.PaymentMethod) WHEN 'EFT' THEN 'EFT' WHEN 'CHECK' THEN 'Check'
                                   WHEN 'CARD' THEN 'Card' WHEN 'CASH' THEN 'Cash' END AS PaymentMethodValue,
       CONCAT_WS(N'|', ISNULL(t.PaymentReference, N''), ISNULL(t.ClaimNumber, N''), ISNULL(t.PayerCode, N''),
                 ISNULL(t.PaymentDate, N''), ISNULL(t.PaidAmount, N''), ISNULL(t.AdjustmentReasonCode, N''),
                 ISNULL(t.AdjustmentAmount, N''), ISNULL(t.PaymentMethod, N'')) AS RawData
FROM stg.PaymentLines AS s
CROSS APPLY (SELECT
    NULLIF(LTRIM(RTRIM(s.PaymentReference)), N'')     AS PaymentReference,
    NULLIF(LTRIM(RTRIM(s.ClaimNumber)), N'')          AS ClaimNumber,
    NULLIF(LTRIM(RTRIM(s.PayerCode)), N'')            AS PayerCode,
    NULLIF(LTRIM(RTRIM(s.PaymentDate)), N'')          AS PaymentDate,
    NULLIF(LTRIM(RTRIM(s.PaidAmount)), N'')           AS PaidAmount,
    NULLIF(LTRIM(RTRIM(s.AdjustmentReasonCode)), N'') AS AdjustmentReasonCode,
    NULLIF(LTRIM(RTRIM(s.AdjustmentAmount)), N'')     AS AdjustmentAmount,
    NULLIF(LTRIM(RTRIM(s.PaymentMethod)), N'')        AS PaymentMethod) AS t;
GO
