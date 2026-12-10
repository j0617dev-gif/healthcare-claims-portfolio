/* =============================================================================
   010_reference_data.sql
   Static reference data. MERGE makes the script safe to run more than once.

   Payer names are fictional. Claim Adjustment Reason Codes (CARC) are standard
   industry codes; the descriptions are short paraphrases written for this project.
   ============================================================================= */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

BEGIN TRANSACTION;

MERGE dbo.ClaimStatuses AS target
USING (VALUES
    ('Submitted',     N'Submitted',      N'Sent to the payer and waiting for adjudication.',            1, 1),
    ('InReview',      N'In Review',      N'The payer is reviewing the claim or asked for more information.', 1, 2),
    ('Denied',        N'Denied',         N'The payer denied the claim; it needs follow-up.',            1, 3),
    ('Appealed',      N'Appealed',       N'An appeal was submitted after a denial.',                    1, 4),
    ('PartiallyPaid', N'Partially Paid', N'A payment was posted and a balance remains.',                1, 5),
    ('Paid',          N'Paid',           N'Paid in full or fully adjusted; the balance is zero.',       0, 6),
    ('Voided',        N'Voided',         N'Cancelled; excluded from accounts receivable.',              0, 7)
) AS source (StatusCode, DisplayName, Description, IsOpen, SortOrder)
ON target.StatusCode = source.StatusCode
WHEN MATCHED THEN
    UPDATE SET DisplayName = source.DisplayName, Description = source.Description,
               IsOpen = source.IsOpen, SortOrder = source.SortOrder
WHEN NOT MATCHED BY TARGET THEN
    INSERT (StatusCode, DisplayName, Description, IsOpen, SortOrder)
    VALUES (source.StatusCode, source.DisplayName, source.Description, source.IsOpen, source.SortOrder);

-- IsManual = 1: a billing user may make the change. IsManual = 0: payment posting only.
MERGE dbo.ClaimStatusTransitions AS target
USING (VALUES
    ('Submitted',     'InReview',      1),
    ('Submitted',     'Denied',        1),
    ('Submitted',     'Voided',        1),
    ('Submitted',     'PartiallyPaid', 0),
    ('Submitted',     'Paid',          0),
    ('InReview',      'Denied',        1),
    ('InReview',      'Voided',        1),
    ('InReview',      'PartiallyPaid', 0),
    ('InReview',      'Paid',          0),
    ('Denied',        'Appealed',      1),
    ('Denied',        'Voided',        1),
    ('Denied',        'PartiallyPaid', 0),
    ('Denied',        'Paid',          0),
    ('Appealed',      'Denied',        1),
    ('Appealed',      'PartiallyPaid', 0),
    ('Appealed',      'Paid',          0),
    ('PartiallyPaid', 'Paid',          0)
) AS source (FromStatusCode, ToStatusCode, IsManual)
ON target.FromStatusCode = source.FromStatusCode AND target.ToStatusCode = source.ToStatusCode
WHEN MATCHED THEN
    UPDATE SET IsManual = source.IsManual
WHEN NOT MATCHED BY TARGET THEN
    INSERT (FromStatusCode, ToStatusCode, IsManual)
    VALUES (source.FromStatusCode, source.ToStatusCode, source.IsManual)
WHEN NOT MATCHED BY SOURCE THEN
    DELETE;

MERGE dbo.AdjustmentReasonCodes AS target
USING (VALUES
    -- Routine adjustments
    ('CO-45',  'CO', N'Charge exceeds the contracted fee schedule or maximum allowable amount.', 'Contractual',              0),
    ('PR-1',   'PR', N'Deductible amount owed by the patient.',                                 'Patient Responsibility',   0),
    ('PR-2',   'PR', N'Coinsurance amount owed by the patient.',                                'Patient Responsibility',   0),
    ('PR-3',   'PR', N'Co-payment amount owed by the patient.',                                 'Patient Responsibility',   0),
    -- Denial reasons
    ('CO-4',   'CO', N'Procedure code is inconsistent with the modifier used.',                 'Coding',                   1),
    ('CO-11',  'CO', N'Diagnosis is inconsistent with the procedure.',                          'Coding',                   1),
    ('CO-16',  'CO', N'Claim is missing information or has billing errors.',                    'Missing Information',      1),
    ('CO-18',  'CO', N'Exact duplicate of a claim or service already submitted.',               'Duplicate Claim',          1),
    ('CO-22',  'CO', N'Care may be covered by another payer (coordination of benefits).',       'Coordination of Benefits', 1),
    ('CO-27',  'CO', N'Service was provided after coverage ended.',                             'Eligibility',              1),
    ('CO-29',  'CO', N'The time limit for filing has expired.',                                 'Timely Filing',            1),
    ('CO-50',  'CO', N'The payer does not consider the service medically necessary.',           'Medical Necessity',        1),
    ('CO-96',  'CO', N'Non-covered charge.',                                                    'Non-Covered Service',      1),
    ('CO-97',  'CO', N'Benefit is included in the payment for another service.',               'Bundling',                 1),
    ('CO-109', 'CO', N'Not covered by this payer; submit to the correct payer.',                'Eligibility',              1),
    ('CO-197', 'CO', N'Required precertification or authorization was missing.',                'Authorization',            1)
) AS source (ReasonCode, GroupCode, Description, Category, IsDenial)
ON target.ReasonCode = source.ReasonCode
WHEN MATCHED THEN
    UPDATE SET GroupCode = source.GroupCode, Description = source.Description,
               Category = source.Category, IsDenial = source.IsDenial
WHEN NOT MATCHED BY TARGET THEN
    INSERT (ReasonCode, GroupCode, Description, Category, IsDenial)
    VALUES (source.ReasonCode, source.GroupCode, source.Description, source.Category, source.IsDenial);

-- Fictional payers. PayerCode is the business key used by the import files.
MERGE dbo.InsurancePayers AS target
USING (VALUES
    ('MCRFFS',    N'Medicare Fee-for-Service',          'Medicare'),
    ('MCRADV',    N'Silver Harbor Medicare Advantage',  'Medicare'),
    ('MCDSTATE',  N'State Medicaid Program',            'Medicaid'),
    ('MCDMC',     N'Riverbend Medicaid Managed Care',   'Medicaid'),
    ('NWHP',      N'Northwind Health Plan',             'Commercial'),
    ('CONTOSO',   N'Contoso Mutual Insurance',          'Commercial'),
    ('SUMMIT',    N'Summit Ridge Health',               'Commercial'),
    ('LAKESHORE', N'Lakeshore Benefit Administrators',  'Commercial'),
    ('PRAIRIE',   N'Prairie States Health Alliance',    'Commercial'),
    ('CASCADE',   N'Cascade Employers Health Trust',    'Commercial'),
    ('MILHP',     N'Military Health Program',           'Military'),
    ('SELFPAY',   N'Self-Pay',                          'SelfPay')
) AS source (PayerCode, PayerName, PayerType)
ON target.PayerCode = source.PayerCode
WHEN MATCHED THEN
    UPDATE SET PayerName = source.PayerName, PayerType = source.PayerType
WHEN NOT MATCHED BY TARGET THEN
    INSERT (PayerCode, PayerName, PayerType)
    VALUES (source.PayerCode, source.PayerName, source.PayerType);

COMMIT TRANSACTION;
GO
