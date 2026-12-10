/* =============================================================================
   020_generate_synthetic_data.sql

   Generates a repeatable synthetic data set for development and performance
   testing. Nothing in it describes a real person, provider or payer.

   sqlcmd variables (supplied by deploy.ps1):
     ClaimCount    - number of claims to create (default 100000)
     PatientCount  - number of patients (default 25000)
     ProviderCount - number of providers (default 200)
     DataEndDate   - last date with claim activity (default 2026-11-30)

   How it works
   ------------
   * Set-based: every table is filled by INSERT ... SELECT. There are no loops.
   * Repeatable: each "random" number is a slice of a SHA2-256 hash of the row
     number, so the same parameters always give the same data.
   * Realistic lifecycle: each claim gets an outcome (in review, denied,
     appealed, paid, partially paid, voided) with dates that follow the
     submission date. Recent claims are more likely to be unpaid, so the aging
     report has realistic buckets.
   * NPIs start with 9 (never issued), and MRNs and member IDs follow obviously
     synthetic patterns.

   Run it through deploy.ps1, or in SSMS with SQLCMD mode turned on.
   ============================================================================= */
SET NOCOUNT ON;
SET XACT_ABORT ON;

DECLARE @ClaimCount    int  = $(ClaimCount);
DECLARE @PatientCount  int  = $(PatientCount);
DECLARE @ProviderCount int  = $(ProviderCount);
DECLARE @StartDate     date = '2024-01-01';
DECLARE @EndDate       date = '$(DataEndDate)';
DECLARE @StartedAt     datetime2(3) = SYSDATETIME();

IF EXISTS (SELECT 1 FROM dbo.Claims) OR EXISTS (SELECT 1 FROM dbo.Patients) OR EXISTS (SELECT 1 FROM dbo.Providers)
BEGIN
    PRINT N'Synthetic data already exists - generation skipped.';
    RETURN;
END;

PRINT CONCAT(N'Generating ', @ClaimCount, N' claims, ', @PatientCount, N' patients, ', @ProviderCount,
             N' providers (', @StartDate, N' to ', @EndDate, N')...');

/* -----------------------------------------------------------------------------
   1. Word lists and code lists
   ----------------------------------------------------------------------------- */
CREATE TABLE #FirstNames (Id int IDENTITY(0, 1) PRIMARY KEY, Name nvarchar(50) NOT NULL);
INSERT #FirstNames (Name) VALUES
    (N'Avery'),(N'Jordan'),(N'Taylor'),(N'Morgan'),(N'Riley'),(N'Casey'),(N'Jamie'),(N'Quinn'),
    (N'Harper'),(N'Rowan'),(N'Elena'),(N'Marcus'),(N'Priya'),(N'Daniel'),(N'Sofia'),(N'Kenji'),
    (N'Amara'),(N'Lucas'),(N'Fatima'),(N'Noah'),(N'Grace'),(N'Mateo'),(N'Hannah'),(N'Omar'),
    (N'Chloe'),(N'Ethan'),(N'Isabel'),(N'Samuel'),(N'Leah'),(N'Gabriel'),(N'Maya'),(N'Victor'),
    (N'Nora'),(N'Andre'),(N'Lily'),(N'Tomas'),(N'Zara'),(N'Henry'),(N'Aisha'),(N'Owen'),
    (N'Claire'),(N'Diego'),(N'Ruth'),(N'Felix'),(N'Mei'),(N'Isaac'),(N'Vera'),(N'Caleb');

CREATE TABLE #LastNames (Id int IDENTITY(0, 1) PRIMARY KEY, Name nvarchar(50) NOT NULL);
INSERT #LastNames (Name) VALUES
    (N'Anderson'),(N'Brooks'),(N'Carter'),(N'Delgado'),(N'Ellison'),(N'Fischer'),(N'Garcia'),(N'Hughes'),
    (N'Iverson'),(N'Jensen'),(N'Kowalski'),(N'Larsen'),(N'Mendez'),(N'Nakamura'),(N'Okafor'),(N'Patel'),
    (N'Quintero'),(N'Ramirez'),(N'Sullivan'),(N'Thompson'),(N'Underwood'),(N'Vasquez'),(N'Whitaker'),(N'Xu'),
    (N'Young'),(N'Zimmerman'),(N'Abbott'),(N'Bennett'),(N'Chen'),(N'Duarte'),(N'Edwards'),(N'Foster'),
    (N'Gupta'),(N'Hayes'),(N'Ibrahim'),(N'Johansson'),(N'Khan'),(N'Lopez'),(N'Morales'),(N'Nguyen'),
    (N'Olsen'),(N'Price'),(N'Reyes'),(N'Silva'),(N'Turner'),(N'Vogel'),(N'Walsh'),(N'Yilmaz');

CREATE TABLE #Specialties (Id int IDENTITY(0, 1) PRIMARY KEY, Name nvarchar(60) NOT NULL);
INSERT #Specialties (Name) VALUES
    (N'Family Medicine'),(N'Internal Medicine'),(N'Pediatrics'),(N'Cardiology'),(N'Orthopedics'),
    (N'Physical Therapy'),(N'Emergency Medicine'),(N'Dermatology'),(N'Endocrinology'),
    (N'Pulmonology'),(N'Gastroenterology'),(N'Neurology');

CREATE TABLE #Credentials (Id int IDENTITY(0, 1) PRIMARY KEY, Name nvarchar(10) NOT NULL);
INSERT #Credentials (Name) VALUES (N'MD'),(N'MD'),(N'MD'),(N'DO'),(N'NP'),(N'PA');

-- Procedure codes with a synthetic charge-master unit price.
CREATE TABLE #Procedures (Id int IDENTITY(0, 1) PRIMARY KEY, Code varchar(5) NOT NULL, UnitPrice decimal(12,2) NOT NULL, MaxUnits smallint NOT NULL);
INSERT #Procedures (Code, UnitPrice, MaxUnits) VALUES
    ('99202', 120.00, 1),('99203', 185.00, 1),('99204', 280.00, 1),('99212',  95.00, 1),
    ('99213', 150.00, 1),('99214', 225.00, 1),('99215', 310.00, 1),('99396', 260.00, 1),
    ('G0439', 175.00, 1),('99283', 420.00, 1),('99284', 690.00, 1),('36415',  18.00, 1),
    ('80053',  48.00, 1),('85025',  32.00, 1),('83036',  41.00, 1),('93000',  75.00, 1),
    ('71046', 140.00, 1),('97110',  62.00, 4),('97140',  58.00, 3),('90471',  28.00, 2),
    ('90686',  45.00, 1),('20610', 210.00, 1),('11102', 165.00, 1),('73562', 120.00, 1);

-- ICD-10-CM diagnosis codes.
CREATE TABLE #Diagnoses (Id int IDENTITY(0, 1) PRIMARY KEY, Code varchar(8) NOT NULL);
INSERT #Diagnoses (Code) VALUES
    ('E11.9'),('I10'),('J06.9'),('M54.50'),('Z00.00'),('E78.5'),('J45.909'),('F41.1'),
    ('K21.9'),('N39.0'),('R10.9'),('M17.11'),('Z23'),('R07.9'),('E66.9'),('G43.909'),
    ('M25.561'),('L70.0'),('J02.9'),('R51.9');

-- Which payer a patient's primary insurance comes from, by age group (percent ranges).
CREATE TABLE #PayerMix (AgeGroup varchar(10) NOT NULL, PayerCode varchar(10) NOT NULL, FromPct int NOT NULL, ToPct int NOT NULL);
INSERT #PayerMix (AgeGroup, PayerCode, FromPct, ToPct) VALUES
    ('65plus',  'MCRFFS',     0,  60), ('65plus',  'MCRADV',    60, 100),
    ('Under65', 'MCDSTATE',   0,  12), ('Under65', 'MCDMC',     12,  22),
    ('Under65', 'NWHP',      22,  36), ('Under65', 'CONTOSO',   36,  48),
    ('Under65', 'SUMMIT',    48,  59), ('Under65', 'LAKESHORE', 59,  68),
    ('Under65', 'PRAIRIE',   68,  78), ('Under65', 'CASCADE',   78,  88),
    ('Under65', 'MILHP',     88,  93), ('Under65', 'SELFPAY',   93, 100);

-- Denial reasons, weighted roughly the way front-end and authorization issues dominate in practice.
CREATE TABLE #DenialMix (ReasonCode varchar(10) NOT NULL, FromPct int NOT NULL, ToPct int NOT NULL);
INSERT #DenialMix (ReasonCode, FromPct, ToPct) VALUES
    ('CO-16',  0, 20), ('CO-197', 20, 35), ('CO-50', 35, 47), ('CO-27', 47, 57),
    ('CO-97', 57, 67), ('CO-18',  67, 74), ('CO-29', 74, 80), ('CO-22', 80, 86),
    ('CO-109', 86, 91), ('CO-11', 91, 96), ('CO-4',  96, 98), ('CO-96', 98, 100);

-- Patient responsibility reason codes for the patient share of the allowed amount.
CREATE TABLE #PatientRespMix (ReasonCode varchar(10) NOT NULL, FromPct int NOT NULL, ToPct int NOT NULL);
INSERT #PatientRespMix (ReasonCode, FromPct, ToPct) VALUES ('PR-2', 0, 60), ('PR-1', 60, 85), ('PR-3', 85, 100);

/* Payer behaviour: denial rate (per 1,000 claims), allowed amount as a share of
   charges, and the patient's share of the allowed amount. The small per-payer
   offset makes denial rates differ between payers of the same type. */
CREATE TABLE #PayerProfile
(
    PayerId         int          NOT NULL PRIMARY KEY,
    PayerType       varchar(20)  NOT NULL,
    DenialPerMille  int          NOT NULL,
    AllowedPct      decimal(5,4) NOT NULL,
    PatientRespPct  decimal(5,4) NOT NULL
);
INSERT #PayerProfile (PayerId, PayerType, DenialPerMille, AllowedPct, PatientRespPct)
SELECT p.PayerId, p.PayerType,
       CASE p.PayerType WHEN 'Medicare' THEN 70 WHEN 'Medicaid' THEN 130 WHEN 'Commercial' THEN 95
                        WHEN 'Military' THEN 60 ELSE 0 END
         + IIF(p.PayerType = 'SelfPay', 0, (p.PayerId * 37) % 41 - 20),
       CASE p.PayerType WHEN 'Medicare' THEN 0.4200 WHEN 'Medicaid' THEN 0.3500 WHEN 'Commercial' THEN 0.6200
                        WHEN 'Military' THEN 0.4800 ELSE 1.0000 END,
       CASE p.PayerType WHEN 'Medicare' THEN 0.2000 WHEN 'Medicaid' THEN 0.0000 WHEN 'Commercial' THEN 0.1800
                        WHEN 'Military' THEN 0.1000 ELSE 0.0000 END
FROM dbo.InsurancePayers AS p;

CREATE TABLE #AltPayers (Id int IDENTITY(0, 1) PRIMARY KEY, PayerId int NOT NULL);
INSERT #AltPayers (PayerId) SELECT PayerId FROM dbo.InsurancePayers WHERE PayerType = 'Commercial' ORDER BY PayerId;

DECLARE @FirstNameCount int = (SELECT COUNT(*) FROM #FirstNames);
DECLARE @LastNameCount  int = (SELECT COUNT(*) FROM #LastNames);
DECLARE @SpecialtyCount int = (SELECT COUNT(*) FROM #Specialties);
DECLARE @CredentialCount int = (SELECT COUNT(*) FROM #Credentials);
DECLARE @ProcedureCount int = (SELECT COUNT(*) FROM #Procedures);
DECLARE @DiagnosisCount int = (SELECT COUNT(*) FROM #Diagnoses);
DECLARE @AltPayerCount  int = (SELECT COUNT(*) FROM #AltPayers);

BEGIN TRANSACTION;

/* -----------------------------------------------------------------------------
   2. Providers and patients
   ----------------------------------------------------------------------------- */
INSERT dbo.Providers WITH (TABLOCK) (NPI, ProviderName, Specialty, CreatedAt)
SELECT CONCAT('9', RIGHT(CONCAT('000000000', g.value), 9)),
       CONCAT(fn.Name, N' ', ln.Name, N', ', cr.Name),
       sp.Name,
       '2023-12-01'
FROM GENERATE_SERIES(1, @ProviderCount) AS g
CROSS APPLY (SELECT HASHBYTES('SHA2_256', CONCAT('provider:', g.value)) AS h) AS hh
CROSS APPLY (SELECT CAST(SUBSTRING(hh.h, 1, 4) AS bigint) AS r1, CAST(SUBSTRING(hh.h, 5, 4) AS bigint) AS r2,
                    CAST(SUBSTRING(hh.h, 9, 4) AS bigint) AS r3, CAST(SUBSTRING(hh.h, 13, 4) AS bigint) AS r4) AS r
JOIN #FirstNames  AS fn ON fn.Id = r.r1 % @FirstNameCount
JOIN #LastNames   AS ln ON ln.Id = r.r2 % @LastNameCount
JOIN #Specialties AS sp ON sp.Id = r.r3 % @SpecialtyCount
JOIN #Credentials AS cr ON cr.Id = r.r4 % @CredentialCount
ORDER BY g.value;

INSERT dbo.Patients WITH (TABLOCK) (MRN, FirstName, LastName, DateOfBirth, PrimaryPayerId, MemberId, CreatedAt)
SELECT CONCAT('MRN', RIGHT(CONCAT('0000000', g.value), 7)),
       fn.Name,
       ln.Name,
       dob.DateOfBirth,
       payer.PayerId,
       IIF(payer.PayerType = 'SelfPay', NULL, CONCAT('SYN', RIGHT(CONCAT('000000000', r.r5 % 1000000000), 9))),
       '2023-12-01'
FROM GENERATE_SERIES(1, @PatientCount) AS g
CROSS APPLY (SELECT HASHBYTES('SHA2_256', CONCAT('patient:', g.value)) AS h) AS hh
CROSS APPLY (SELECT CAST(SUBSTRING(hh.h, 1, 4) AS bigint) AS r1, CAST(SUBSTRING(hh.h, 5, 4) AS bigint) AS r2,
                    CAST(SUBSTRING(hh.h, 9, 4) AS bigint) AS r3, CAST(SUBSTRING(hh.h, 13, 4) AS bigint) AS r4,
                    CAST(SUBSTRING(hh.h, 17, 4) AS bigint) AS r5) AS r
CROSS APPLY (SELECT DATEADD(DAY, CAST(r.r3 % 32500 AS int), CAST('1935-01-01' AS date)) AS DateOfBirth) AS dob
CROSS APPLY (SELECT IIF(DATEDIFF(YEAR, dob.DateOfBirth, @EndDate) >= 65, '65plus', 'Under65') AS AgeGroup) AS ag
JOIN #FirstNames AS fn ON fn.Id = r.r1 % @FirstNameCount
JOIN #LastNames  AS ln ON ln.Id = r.r2 % @LastNameCount
JOIN #PayerMix   AS pm ON pm.AgeGroup = ag.AgeGroup AND r.r4 % 100 >= pm.FromPct AND r.r4 % 100 < pm.ToPct
JOIN dbo.InsurancePayers AS payer ON payer.PayerCode = pm.PayerCode
ORDER BY g.value;

-- Row-number maps so the generator does not depend on identity values starting at 1.
SELECT ROW_NUMBER() OVER (ORDER BY PatientId) AS RowNum, PatientId, PrimaryPayerId
INTO #PatientMap FROM dbo.Patients;
CREATE UNIQUE CLUSTERED INDEX IX ON #PatientMap (RowNum);

SELECT ROW_NUMBER() OVER (ORDER BY ProviderId) AS RowNum, ProviderId
INTO #ProviderMap FROM dbo.Providers;
CREATE UNIQUE CLUSTERED INDEX IX ON #ProviderMap (RowNum);

/* -----------------------------------------------------------------------------
   3. Claim headers (in memory first; outcomes are decided before inserting)
   ----------------------------------------------------------------------------- */
CREATE TABLE #ClaimBase
(
    n                int          NOT NULL PRIMARY KEY,
    ClaimNumber      varchar(20)  NOT NULL,
    PatientId        int          NOT NULL,
    ProviderId       int          NOT NULL,
    PayerId          int          NOT NULL,
    ServiceFromDate  date         NOT NULL,
    ServiceToDate    date         NOT NULL,
    SubmittedDate    date         NOT NULL,
    LineCount        int          NOT NULL,
    -- random values used to decide the claim's outcome
    r8 bigint, r9 bigint, r10 bigint, r11 bigint, r12 bigint, r13 bigint, r14 bigint, r15 bigint,
    r16 bigint, r17 bigint, r18 bigint, r19 bigint, r20 bigint, r21 bigint, r22 bigint
);

DECLARE @ServiceDaySpan int = DATEDIFF(DAY, @StartDate, @EndDate) - 3;

INSERT #ClaimBase
SELECT g.value,
       CONCAT('CLM', RIGHT(CONCAT('000000000', g.value), 9)),
       pm.PatientId,
       prv.ProviderId,
       IIF(r.r3 % 100 < 92, pm.PrimaryPayerId, alt.PayerId),
       sd.ServiceFromDate,
       sd.ServiceToDate,
       LEAST(DATEADD(DAY, 1 + CAST(r.r6 % 14 AS int), sd.ServiceToDate), @EndDate),
       CASE WHEN r.r7 % 100 < 45 THEN 1 WHEN r.r7 % 100 < 75 THEN 2 WHEN r.r7 % 100 < 90 THEN 3 ELSE 4 END,
       r.r8, r.r9, r.r10, r.r11, r.r12, r.r13, r.r14, r.r15, r.r16, r.r17, r.r18, r.r19, r.r20, r.r21, r.r22
FROM GENERATE_SERIES(1, @ClaimCount) AS g
CROSS APPLY (SELECT HASHBYTES('SHA2_256', CONCAT('claimA:', g.value)) AS a,
                    HASHBYTES('SHA2_256', CONCAT('claimB:', g.value)) AS b,
                    HASHBYTES('SHA2_256', CONCAT('claimC:', g.value)) AS c) AS hh
CROSS APPLY (SELECT
        CAST(SUBSTRING(hh.a,  1, 4) AS bigint) AS r1,  CAST(SUBSTRING(hh.a,  5, 4) AS bigint) AS r2,
        CAST(SUBSTRING(hh.a,  9, 4) AS bigint) AS r3,  CAST(SUBSTRING(hh.a, 13, 4) AS bigint) AS r4,
        CAST(SUBSTRING(hh.a, 17, 4) AS bigint) AS r5,  CAST(SUBSTRING(hh.a, 21, 4) AS bigint) AS r6,
        CAST(SUBSTRING(hh.a, 25, 4) AS bigint) AS r7,  CAST(SUBSTRING(hh.a, 29, 4) AS bigint) AS r8,
        CAST(SUBSTRING(hh.b,  1, 4) AS bigint) AS r9,  CAST(SUBSTRING(hh.b,  5, 4) AS bigint) AS r10,
        CAST(SUBSTRING(hh.b,  9, 4) AS bigint) AS r11, CAST(SUBSTRING(hh.b, 13, 4) AS bigint) AS r12,
        CAST(SUBSTRING(hh.b, 17, 4) AS bigint) AS r13, CAST(SUBSTRING(hh.b, 21, 4) AS bigint) AS r14,
        CAST(SUBSTRING(hh.b, 25, 4) AS bigint) AS r15, CAST(SUBSTRING(hh.b, 29, 4) AS bigint) AS r16,
        CAST(SUBSTRING(hh.c,  1, 4) AS bigint) AS r17, CAST(SUBSTRING(hh.c,  5, 4) AS bigint) AS r18,
        CAST(SUBSTRING(hh.c,  9, 4) AS bigint) AS r19, CAST(SUBSTRING(hh.c, 13, 4) AS bigint) AS r20,
        CAST(SUBSTRING(hh.c, 17, 4) AS bigint) AS r21, CAST(SUBSTRING(hh.c, 21, 4) AS bigint) AS r22) AS r
CROSS APPLY (SELECT DATEADD(DAY, CAST(r.r4 % @ServiceDaySpan AS int), @StartDate) AS ServiceFromDate) AS f
CROSS APPLY (SELECT f.ServiceFromDate,
                    DATEADD(DAY, IIF(r.r5 % 100 < 85, 0, CAST(r.r5 % 3 AS int)), f.ServiceFromDate) AS ServiceToDate) AS sd
JOIN #PatientMap  AS pm  ON pm.RowNum  = 1 + r.r1 % @PatientCount
JOIN #ProviderMap AS prv ON prv.RowNum = 1 + r.r2 % @ProviderCount
JOIN #AltPayers   AS alt ON alt.Id     = r.r3 % @AltPayerCount;

/* -----------------------------------------------------------------------------
   4. Claim lines (1-4 per claim)
   ----------------------------------------------------------------------------- */
CREATE TABLE #Lines
(
    n              int           NOT NULL,
    LineNumber     smallint      NOT NULL,
    ServiceDate    date          NOT NULL,
    ProcedureCode  varchar(5)    NOT NULL,
    Modifier       varchar(2)    NULL,
    DiagnosisCode  varchar(8)    NOT NULL,
    Units          smallint      NOT NULL,
    ChargeAmount   decimal(12,2) NOT NULL,
    PRIMARY KEY (n, LineNumber)
);

INSERT #Lines
SELECT cb.n,
       ln.value,
       DATEADD(DAY, (ln.value - 1) % (DATEDIFF(DAY, cb.ServiceFromDate, cb.ServiceToDate) + 1), cb.ServiceFromDate),
       pc.Code,
       IIF(pc.Code LIKE '97%', 'GP', NULL),
       dx.Code,
       u.Units,
       pc.UnitPrice * u.Units
FROM #ClaimBase AS cb
JOIN GENERATE_SERIES(1, 4) AS ln ON ln.value <= cb.LineCount
CROSS APPLY (SELECT HASHBYTES('SHA2_256', CONCAT('line:', cb.n, ':', ln.value)) AS h) AS hh
CROSS APPLY (SELECT CAST(SUBSTRING(hh.h, 1, 4) AS bigint) AS r1, CAST(SUBSTRING(hh.h, 5, 4) AS bigint) AS r2,
                    CAST(SUBSTRING(hh.h, 9, 4) AS bigint) AS r3) AS r
JOIN #Procedures AS pc ON pc.Id = r.r1 % @ProcedureCount
JOIN #Diagnoses  AS dx ON dx.Id = r.r3 % @DiagnosisCount
CROSS APPLY (SELECT CAST(1 + r.r2 % pc.MaxUnits AS smallint) AS Units) AS u;

/* -----------------------------------------------------------------------------
   5. Outcomes: denials, appeals, voids, payments, adjustments
   ----------------------------------------------------------------------------- */
CREATE TABLE #Outcome
(
    n                    int           NOT NULL PRIMARY KEY,
    PayerId              int           NOT NULL,
    IsSelfPay            bit           NOT NULL,
    TotalCharge          decimal(12,2) NOT NULL,
    InReviewDate         date          NULL,
    VoidedDate           date          NULL,
    DeniedDate           date          NULL,
    DenialReasonCode     varchar(10)   NULL,
    AppealDate           date          NULL,
    ReDeniedDate         date          NULL,
    PaymentBaseDate      date          NULL,   -- date the payer starts the (re)adjudication that leads to payment
    PayerPaymentDate     date          NULL,
    PayerPaidAmount      decimal(12,2) NULL,
    ContractualAmount    decimal(12,2) NULL,
    PatientRespAmount    decimal(12,2) NULL,
    PatientRespCode      varchar(10)   NULL,
    PatientRespAdjusted  bit           NOT NULL DEFAULT (0),
    PatientPaymentDate   date          NULL
);

INSERT #Outcome (n, PayerId, IsSelfPay, TotalCharge)
SELECT cb.n, cb.PayerId, IIF(pp.PayerType = 'SelfPay', 1, 0), SUM(l.ChargeAmount)
FROM #ClaimBase AS cb
JOIN #PayerProfile AS pp ON pp.PayerId = cb.PayerId
JOIN #Lines AS l ON l.n = cb.n
GROUP BY cb.n, cb.PayerId, pp.PayerType;

-- 5a. Denials: decided 14-40 days after submission, at the payer's denial rate.
UPDATE o
SET    DeniedDate = d.DeniedDate,
       DenialReasonCode = dm.ReasonCode
FROM #Outcome AS o
JOIN #ClaimBase AS cb ON cb.n = o.n
JOIN #PayerProfile AS pp ON pp.PayerId = o.PayerId
CROSS APPLY (SELECT DATEADD(DAY, 14 + CAST(cb.r8 % 27 AS int), cb.SubmittedDate) AS DeniedDate) AS d
JOIN #DenialMix AS dm ON cb.r9 % 100 >= dm.FromPct AND cb.r9 % 100 < dm.ToPct
WHERE cb.r10 % 1000 < pp.DenialPerMille
  AND d.DeniedDate <= @EndDate;

-- 5b. About 45% of denials are appealed 5-25 days after the denial.
UPDATE o
SET    AppealDate = a.AppealDate
FROM #Outcome AS o
JOIN #ClaimBase AS cb ON cb.n = o.n
CROSS APPLY (SELECT DATEADD(DAY, 5 + CAST(cb.r11 % 21 AS int), o.DeniedDate) AS AppealDate) AS a
WHERE o.DeniedDate IS NOT NULL
  AND cb.r12 % 100 < 45
  AND a.AppealDate <= @EndDate;

-- 5c. About 15% of appeals are upheld (denied again).
UPDATE o
SET    ReDeniedDate = rd.ReDeniedDate
FROM #Outcome AS o
JOIN #ClaimBase AS cb ON cb.n = o.n
CROSS APPLY (SELECT DATEADD(DAY, 25 + CAST(cb.r22 % 20 AS int), o.AppealDate) AS ReDeniedDate) AS rd
WHERE o.AppealDate IS NOT NULL
  AND cb.r13 % 100 BETWEEN 60 AND 74
  AND rd.ReDeniedDate <= @EndDate;

-- 5d. Voids and claims still in payer review (only for claims that were not denied).
UPDATE o
SET    VoidedDate   = IIF(cb.r15 % 1000 < 6, LEAST(DATEADD(DAY, 3 + CAST(cb.r21 % 18 AS int), cb.SubmittedDate), @EndDate), NULL),
       InReviewDate = IIF(cb.r15 % 1000 BETWEEN 6 AND 65
                          AND DATEDIFF(DAY, cb.SubmittedDate, @EndDate) BETWEEN 10 AND 90,
                          DATEADD(DAY, 7, cb.SubmittedDate), NULL)
FROM #Outcome AS o
JOIN #ClaimBase AS cb ON cb.n = o.n
WHERE o.DeniedDate IS NULL;

/* 5e. When does payment processing start?
       - never denied:               at submission
       - appealed and overturned:    at the appeal (60% of appeals)
       - denied, not appealed:       corrected and resubmitted, unless the denial
                                     is still being worked (recent) or abandoned
       Voided, in-review and self-pay non-payers never get a payer payment. */
UPDATE o
SET    PaymentBaseDate =
       CASE
           WHEN o.VoidedDate IS NOT NULL OR o.InReviewDate IS NOT NULL THEN NULL
           WHEN o.DeniedDate IS NULL AND o.IsSelfPay = 1 AND cb.r18 % 100 >= 65                -- recent self-pay balance not yet paid
                AND DATEDIFF(DAY, cb.SubmittedDate, @EndDate) <= 180 THEN NULL
           WHEN o.DeniedDate IS NULL THEN cb.SubmittedDate
           WHEN o.AppealDate IS NOT NULL AND cb.r13 % 100 < 60 THEN o.AppealDate
           WHEN o.AppealDate IS NULL
                AND NOT ((DATEDIFF(DAY, o.DeniedDate, @EndDate) <= 270 AND cb.r13 % 100 < 35) OR cb.r13 % 100 < 8)
                THEN o.DeniedDate
           ELSE NULL
       END
FROM #Outcome AS o
JOIN #ClaimBase AS cb ON cb.n = o.n;

-- 5f. Payer payment 12-45 days after processing starts (only if that date has passed).
UPDATE o
SET    PayerPaymentDate = pd.PaymentDate
FROM #Outcome AS o
JOIN #ClaimBase AS cb ON cb.n = o.n
CROSS APPLY (SELECT DATEADD(DAY, 12 + CAST(cb.r14 % 34 AS int), o.PaymentBaseDate) AS PaymentDate) AS pd
WHERE o.PaymentBaseDate IS NOT NULL
  AND pd.PaymentDate <= @EndDate;

-- 5g. Amounts: allowed = charge x payer allowed % (+/- 5 points); patient share of allowed.
UPDATE o
SET    ContractualAmount = o.TotalCharge - amt.Allowed,
       PatientRespAmount = amt.PatientResp,
       PayerPaidAmount   = amt.Allowed - amt.PatientResp,
       PatientRespCode   = IIF(amt.PatientResp > 0, prm.ReasonCode, NULL)
FROM #Outcome AS o
JOIN #ClaimBase AS cb ON cb.n = o.n
JOIN #PayerProfile AS pp ON pp.PayerId = o.PayerId
JOIN #PatientRespMix AS prm ON cb.r17 % 100 >= prm.FromPct AND cb.r17 % 100 < prm.ToPct
CROSS APPLY (SELECT CAST(LEAST(o.TotalCharge,
                    ROUND(o.TotalCharge * IIF(o.IsSelfPay = 1, 1.0, pp.AllowedPct + (cb.r16 % 11 - 5) / 100.0), 2)) AS decimal(12,2)) AS Allowed) AS al
CROSS APPLY (SELECT al.Allowed, CAST(ROUND(al.Allowed * pp.PatientRespPct, 2) AS decimal(12,2)) AS PatientResp) AS amt
WHERE o.PayerPaymentDate IS NOT NULL;

/* 5h. Patient share: 70% moved to patient responsibility by a PR adjustment
       (claim balance closes), 15% paid by the patient 20-60 days later, 15% still open.
       Balances still open after 150 days are moved to patient responsibility too. */
UPDATE o
SET    PatientRespAdjusted = IIF(cb.r18 % 100 < 70
                                 OR (cb.r18 % 100 >= 85 AND DATEDIFF(DAY, o.PayerPaymentDate, @EndDate) > 150), 1, 0),
       PatientPaymentDate  = IIF(cb.r18 % 100 BETWEEN 70 AND 84
                                 AND DATEADD(DAY, 20 + CAST(cb.r19 % 40 AS int), o.PayerPaymentDate) <= @EndDate,
                                 DATEADD(DAY, 20 + CAST(cb.r19 % 40 AS int), o.PayerPaymentDate), NULL)
FROM #Outcome AS o
JOIN #ClaimBase AS cb ON cb.n = o.n
WHERE o.PayerPaymentDate IS NOT NULL
  AND o.PatientRespAmount > 0;

/* -----------------------------------------------------------------------------
   6. Status events -> final status (LAG builds the from/to history)
   ----------------------------------------------------------------------------- */
CREATE TABLE #Events (n int NOT NULL, EventDate date NOT NULL, Seq tinyint NOT NULL, StatusCode varchar(20) NOT NULL, Note nvarchar(200) NULL);

INSERT #Events (n, EventDate, Seq, StatusCode, Note)
SELECT cb.n, cb.SubmittedDate, 1, 'Submitted', N'Claim submitted to payer.' FROM #ClaimBase AS cb
UNION ALL SELECT n, InReviewDate, 2, 'InReview', N'Payer requested additional review.' FROM #Outcome WHERE InReviewDate IS NOT NULL
UNION ALL SELECT n, VoidedDate,   3, 'Voided',   N'Claim voided by billing office.'    FROM #Outcome WHERE VoidedDate IS NOT NULL
UNION ALL SELECT n, DeniedDate,   4, 'Denied',   CONCAT(N'Denied with reason ', DenialReasonCode, N'.') FROM #Outcome WHERE DeniedDate IS NOT NULL
UNION ALL SELECT n, AppealDate,   5, 'Appealed', N'Appeal submitted.'                  FROM #Outcome WHERE AppealDate IS NOT NULL
UNION ALL SELECT n, ReDeniedDate, 6, 'Denied',   N'Appeal upheld by payer.'            FROM #Outcome WHERE ReDeniedDate IS NOT NULL
UNION ALL SELECT n, PayerPaymentDate, 7,
                 IIF(PatientRespAmount = 0 OR PatientRespAdjusted = 1, 'Paid', 'PartiallyPaid'),
                 IIF(IsSelfPay = 1, N'Patient payment posted.', N'Payer remittance posted.')
          FROM #Outcome WHERE PayerPaymentDate IS NOT NULL
UNION ALL SELECT n, PatientPaymentDate, 8, 'Paid', N'Patient payment posted.' FROM #Outcome WHERE PatientPaymentDate IS NOT NULL;

SELECT n, StatusCode, EventDate
INTO #FinalStatus
FROM (SELECT n, StatusCode, EventDate,
             ROW_NUMBER() OVER (PARTITION BY n ORDER BY EventDate DESC, Seq DESC) AS rn
      FROM #Events) AS x
WHERE rn = 1;
CREATE UNIQUE CLUSTERED INDEX IX ON #FinalStatus (n);

/* -----------------------------------------------------------------------------
   7. Insert claims, lines, payments, adjustments, history
   ----------------------------------------------------------------------------- */
INSERT dbo.Claims WITH (TABLOCK)
    (ClaimNumber, PatientId, ProviderId, PayerId, ServiceFromDate, ServiceToDate, SubmittedDate, StatusCode,
     TotalCharge, PaidAmount, AdjustmentAmount, DenialReasonCode, DeniedDate, CreatedAt, CreatedBy, ModifiedAt, ModifiedBy)
SELECT cb.ClaimNumber, cb.PatientId, cb.ProviderId, cb.PayerId, cb.ServiceFromDate, cb.ServiceToDate, cb.SubmittedDate,
       fs.StatusCode,
       o.TotalCharge,
       ISNULL(o.PayerPaidAmount, 0) + IIF(o.PatientPaymentDate IS NOT NULL, o.PatientRespAmount, 0),
       ISNULL(o.ContractualAmount, 0) + IIF(o.PatientRespAdjusted = 1, o.PatientRespAmount, 0),
       o.DenialReasonCode,
       COALESCE(o.ReDeniedDate, o.DeniedDate),
       DATEADD(HOUR, 9, CAST(cb.SubmittedDate AS datetime2(3))),
       N'seed-data',
       IIF(fs.EventDate > cb.SubmittedDate, DATEADD(HOUR, 9, CAST(fs.EventDate AS datetime2(3))), NULL),
       IIF(fs.EventDate > cb.SubmittedDate, N'seed-data', NULL)
FROM #ClaimBase AS cb
JOIN #Outcome AS o ON o.n = cb.n
JOIN #FinalStatus AS fs ON fs.n = cb.n
ORDER BY cb.n;

SELECT cb.n, c.ClaimId
INTO #ClaimMap
FROM #ClaimBase AS cb
JOIN dbo.Claims AS c ON c.ClaimNumber = cb.ClaimNumber;
CREATE UNIQUE CLUSTERED INDEX IX ON #ClaimMap (n);

INSERT dbo.ClaimDetails WITH (TABLOCK)
    (ClaimId, LineNumber, ServiceDate, ProcedureCode, Modifier, DiagnosisCode, Units, ChargeAmount)
SELECT m.ClaimId, l.LineNumber, l.ServiceDate, l.ProcedureCode, l.Modifier, l.DiagnosisCode, l.Units, l.ChargeAmount
FROM #Lines AS l
JOIN #ClaimMap AS m ON m.n = l.n
ORDER BY m.ClaimId, l.LineNumber;

INSERT dbo.Payments WITH (TABLOCK)
    (ClaimId, PaymentReference, PaymentDate, Amount, PaymentMethod, PaymentSource, CreatedAt, CreatedBy)
SELECT ClaimId, PaymentReference, PaymentDate, Amount, PaymentMethod, PaymentSource,
       DATEADD(HOUR, 10, CAST(PaymentDate AS datetime2(3))), N'seed-data'
FROM (
    SELECT m.ClaimId,
           CONCAT(IIF(o.IsSelfPay = 1, 'PAT', 'ERA'), RIGHT(CONCAT('0000000000', m.ClaimId), 10), '-1') AS PaymentReference,
           o.PayerPaymentDate AS PaymentDate,
           o.PayerPaidAmount  AS Amount,
           CASE WHEN o.IsSelfPay = 1 THEN 'Card' WHEN cb.r20 % 100 < 85 THEN 'EFT' ELSE 'Check' END AS PaymentMethod,
           IIF(o.IsSelfPay = 1, 'Patient', 'Payer') AS PaymentSource
    FROM #Outcome AS o
    JOIN #ClaimBase AS cb ON cb.n = o.n
    JOIN #ClaimMap AS m ON m.n = o.n
    WHERE o.PayerPaymentDate IS NOT NULL
    UNION ALL
    SELECT m.ClaimId,
           CONCAT('PAT', RIGHT(CONCAT('0000000000', m.ClaimId), 10), '-2'),
           o.PatientPaymentDate,
           o.PatientRespAmount,
           'Card',
           'Patient'
    FROM #Outcome AS o
    JOIN #ClaimMap AS m ON m.n = o.n
    WHERE o.PatientPaymentDate IS NOT NULL
) AS p
ORDER BY PaymentDate, ClaimId;

-- Adjustments posted with the payer remittance: contractual write-down and patient-responsibility transfer.
INSERT dbo.Adjustments WITH (TABLOCK)
    (ClaimId, PaymentId, ReasonCode, AdjustmentDate, Amount, CreatedAt, CreatedBy)
SELECT m.ClaimId, pay.PaymentId, a.ReasonCode, o.PayerPaymentDate, a.Amount,
       DATEADD(HOUR, 10, CAST(o.PayerPaymentDate AS datetime2(3))), N'seed-data'
FROM #Outcome AS o
JOIN #ClaimMap AS m ON m.n = o.n
JOIN dbo.Payments AS pay
  ON pay.PaymentReference = CONCAT(IIF(o.IsSelfPay = 1, 'PAT', 'ERA'), RIGHT(CONCAT('0000000000', m.ClaimId), 10), '-1')
CROSS APPLY (VALUES ('CO-45', o.ContractualAmount),
                    (o.PatientRespCode, IIF(o.PatientRespAdjusted = 1, o.PatientRespAmount, 0))) AS a (ReasonCode, Amount)
WHERE o.PayerPaymentDate IS NOT NULL
  AND a.ReasonCode IS NOT NULL
  AND a.Amount > 0
ORDER BY o.PayerPaymentDate, m.ClaimId;

INSERT dbo.ClaimStatusHistory WITH (TABLOCK)
    (ClaimId, FromStatusCode, ToStatusCode, ChangedAt, ChangedBy, Note)
SELECT m.ClaimId,
       LAG(e.StatusCode) OVER (PARTITION BY e.n ORDER BY e.EventDate, e.Seq),
       e.StatusCode,
       DATEADD(HOUR, 9, CAST(e.EventDate AS datetime2(3))),
       N'seed-data',
       e.Note
FROM #Events AS e
JOIN #ClaimMap AS m ON m.n = e.n;

COMMIT TRANSACTION;

/* -----------------------------------------------------------------------------
   8. Summary
   ----------------------------------------------------------------------------- */
SELECT 'Providers' AS TableName, COUNT_BIG(*) AS RowCnt FROM dbo.Providers
UNION ALL SELECT 'Patients',           COUNT_BIG(*) FROM dbo.Patients
UNION ALL SELECT 'Claims',             COUNT_BIG(*) FROM dbo.Claims
UNION ALL SELECT 'ClaimDetails',       COUNT_BIG(*) FROM dbo.ClaimDetails
UNION ALL SELECT 'Payments',           COUNT_BIG(*) FROM dbo.Payments
UNION ALL SELECT 'Adjustments',        COUNT_BIG(*) FROM dbo.Adjustments
UNION ALL SELECT 'ClaimStatusHistory', COUNT_BIG(*) FROM dbo.ClaimStatusHistory;

SELECT StatusCode, COUNT(*) AS Claims, SUM(BalanceAmount) AS OpenBalance
FROM dbo.Claims
GROUP BY StatusCode
ORDER BY StatusCode;

PRINT CONCAT(N'Synthetic data generated in ', DATEDIFF(MILLISECOND, @StartedAt, SYSDATETIME()) / 1000.0, N' seconds.');
GO
