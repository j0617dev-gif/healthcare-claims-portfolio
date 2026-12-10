# ETL: SSIS import packages

Two SQL Server Integration Services packages load comma-separated files into the
claims database:

| Package | File | Loads into |
|---|---|---|
| `etl/packages/ImportClaims.dtsx` | claim lines (one row per service line) | `Claims`, `ClaimDetails`, `ClaimStatusHistory` |
| `etl/packages/ImportPayments.dtsx` | payer remittance lines (payment plus optional adjustment) | `Payments`, `Adjustments`, claim balances and status |

All data is synthetic. The sample files reference the synthetic claims, patients,
providers and payers created by `database/seed-data/020_generate_synthetic_data.sql`.

## What was verified, and what was not

**Verified on SQL Server 2022 Developer Edition (16.0.1000.6, RTM), Integration Services 64-bit:**

- Both packages are produced by `etl/build/Build-SsisPackages.ps1`. The script uses Microsoft's
  SSIS object model and validates each package against the live database and its sample file
  before saving it. It refuses to save a package with validation errors.
- Both packages were executed with `DTExec`. `tests/etl/Test-EtlImports.ps1` deploys a
  throwaway database, runs both packages and checks 26 outcomes:
  - status, row counts and error codes per layer;
  - loaded rows and resulting claim balances;
  - skipped reruns and forced reloads;
  - the failure path (a locked input file).

  All 26 checks passed.
- Repeated runs: the final packages succeeded in 20 consecutive forced reruns (10 per package).
  An earlier build failed intermittently; see [Lessons learned](#lessons-learned).

**Not verified, needs a manual check:**

- **The Visual Studio SSIS designer.** Visual Studio was not installed on the build machine, so
  the packages have not been opened, edited or run in the designer. See [Opening the packages
  in Visual Studio](#opening-the-packages-in-visual-studio).
- Deployment to the SSIS catalog (SSISDB), SQL Server Agent scheduling, the 32-bit runtime, and
  SQL authentication connections.
- Throughput with large files. Only the small sample files were run, so no load-performance
  figures are claimed.

## Why the packages are generated

The packages are built in code rather than drawn in the designer. This is the same idea as
BIML: Microsoft's object model (`Microsoft.SqlServer.ManagedDTS`, `DTSPipelineWrap`) creates the
tasks and components, and the SSIS runtime writes the `.dtsx` XML itself.

- **Benefits:**
  - The package design is readable and reviewable in one C# file (`etl/build/SsisPackageBuilder.cs`).
  - Both packages share one pattern.
  - A rebuild is repeatable.
- **Cost:**
  - The XML is verbose.
  - There is no saved diagram layout.
  - Every rebuild generates new internal IDs, so a regenerated `.dtsx` produces a large diff.

The `.dtsx` files are build outputs. Change the builder and rebuild, rather than editing the
XML by hand.

## Package flow

Both packages have the same structure.

```mermaid
flowchart LR
    A["Start import log<br/>(usp_ImportLog_Start)"] -->|"IsAlreadyLoaded == FALSE"| B["Stage rows<br/>(data flow)"]
    B --> C["Validate staged rows<br/>(usp_Import_Validate*)"]
    C --> D["Load valid rows<br/>(usp_Import_Load*)"]
    E["OnError handler"] -.-> F["Mark import run failed<br/>(usp_ImportLog_Fail)"]
```

Data flow "Stage rows" (claims package; the payments package uses Payer and Claim lookups):

```mermaid
flowchart TD
    S[Read file] --> C[Clean values]
    S -. error output .-> U[Tag unreadable rows]
    C --> R{Check required fields}
    R -- missing --> M[Tag missing field]
    R -- complete --> L1[Payer exists] --> L2[Provider exists] --> L3[Patient exists] --> W[(stg.ClaimLines)]
    L1 -- no match --> N1[Tag UNKNOWN_PAYER]
    L2 -- no match --> N2[Tag UNKNOWN_PROVIDER]
    L3 -- no match --> N3[Tag UNKNOWN_PATIENT]
    U & M & N1 & N2 & N3 --> X[Collect rejected rows<br/>Union All] --> Y[Add run details] --> E[(dbo.ImportErrors)]
```

| Step | What it does |
|---|---|
| Start import log | Writes a `Running` row to `dbo.ImportLogs`, clears the staging table, returns `ImportLogId`. If the file name was already loaded successfully it writes a `Skipped` row instead, and the package stops. |
| Read file | Flat File Source. Every column is read as text (`DT_STR`, 50 characters, code page 1252). Rows it cannot read go to the error output instead of failing the package. |
| Clean values | Trims every value and turns blanks into NULL. Upper-cases lookup keys, because SSIS lookups compare case-sensitively while the database collation does not. Adds `ImportLogId`, `RecordKey` and `RawData` (`a\|b\|\|d`, the same format the database uses). |
| Check required fields | Conditional Split. A row with an empty required field is rejected, and the first empty field is named in the error. |
| Lookups | Full-cache existence checks against the reference tables. A row with no match goes to its own error branch. |
| Write staging rows | Bulk insert (fast load) into `stg.ClaimLines` / `stg.PaymentLines`. Staging keeps the raw text. |
| Collect rejected rows | Union All of every error branch, then bulk insert into `dbo.ImportErrors` with `ErrorSource = 'Pipeline'`. |
| Validate staged rows | Set-based T-SQL validation. Marks every staged row `Valid`, `Rejected` or `Skipped` and writes `ErrorSource = 'Database'` errors. |
| Load valid rows | One transaction: inserts valid rows, updates balances and status, writes history, and records the row counts and final status. |
| OnError | Marks the run `Failed` with the first error message. It only updates a run that is still `Running`. |

## Who checks what

The data flow catches problems it can see one row at a time while streaming the file. The
database checks everything again, because it does not trust its caller, and also applies the
rules that need the whole file or the existing data. Both layers use the same error codes.

| Check | SSIS data flow | T-SQL validation |
|---|---|---|
| Row cannot be parsed (value over 50 characters, extra columns) | `UNREADABLE_ROW` | n/a |
| Required field empty | `MISSING_REQUIRED` | `MISSING_REQUIRED` |
| Unknown payer / provider / patient / claim | `UNKNOWN_*` | `UNKNOWN_*` |
| Date, number, amount and code formats | | `INVALID_DATE`, `INVALID_NUMBER`, `INVALID_AMOUNT`, `INVALID_CODE`, `INVALID_FORMAT` |
| Date rules | | `DATE_ORDER`, `FUTURE_DATE`, `PAYMENT_BEFORE_SERVICE` |
| Duplicates inside the file | | `DUPLICATE_IN_FILE` |
| Claim header fields disagree between lines | | `INCONSISTENT_HEADER` |
| One line of a claim failed, in either layer | | `CLAIM_HAS_INVALID_LINES` (whole claim rejected) |
| Remittance payer is not the claim's payer | | `PAYER_MISMATCH` |
| Adjustment amount without reason code, or the reverse | | `INCOMPLETE_ADJUSTMENT` |
| Payment to a paid or voided claim | | `CLAIM_CLOSED` |
| Payments would exceed the balance (running total per claim, in file order) | | `OVERPAYMENT` |
| Claim or payment reference already loaded | | row is `Skipped`, not an error |

**A claim never loads partially.** If any line of a claim is rejected, the other lines of
that claim are rejected with `CLAIM_HAS_INVALID_LINES`. That includes lines the data flow
rejected before staging. Pipeline errors carry the claim number in `RecordKey`; for an
unreadable row it is taken from the first field of the raw line.

## Safe reruns

- **The same file again:** `usp_ImportLog_Start` finds the earlier successful run for that file
  name and logs a `Skipped` run. Set `ForceReload = True` to process it anyway.
- **Rows that already exist:** claim numbers and payment references are business keys.
  Existing ones are counted as `RowsSkipped`, even under `ForceReload`, so a rerun cannot
  duplicate data.
- **Overlapping runs:** an app lock plus a `Running` check stop two runs of the same package
  from overlapping. A `Running` row older than 2 hours is treated as abandoned and marked `Failed`.
- **File names only:** the log stores the file name, never the folder path.

## File format

Both files are comma-separated with a header row, Windows line endings (CRLF) and an optional
`"` text qualifier. `.gitattributes` keeps the sample files at CRLF on every platform, because
SSIS uses `{CR}{LF}` as the row delimiter.

| Kind of value | Format |
|---|---|
| Dates | `yyyy-mm-dd` |
| Amounts | plain decimals such as `125.00` (no currency symbol or thousands separator) |
| Values | at most 50 characters each |

**Claims file:**

```
ClaimNumber,PatientMRN,ProviderNPI,PayerCode,ServiceFromDate,ServiceToDate,SubmittedDate,LineNumber,ProcedureCode,Modifier,DiagnosisCode,Units,ChargeAmount
```

- Required: everything except `ServiceToDate` (defaults to `ServiceFromDate`) and `Modifier`.
- Each claim's header fields must be the same on all of its lines.

**Payments file:**

```
PaymentReference,ClaimNumber,PayerCode,PaymentDate,PaidAmount,AdjustmentReasonCode,AdjustmentAmount,PaymentMethod
```

- Required: everything except the adjustment pair.
- `PaymentMethod` is `EFT`, `Check`, `Card` or `Cash`.
- An adjustment needs a non-denial reason code from `dbo.AdjustmentReasonCodes`, such as `CO-45`.

## Sample files

The sample files mix valid rows with one example of each rule.

**`etl/sample-data/claims_2026-12-01.csv`** (31 lines):

| Claim | Lines | Expected result |
|---|---|---|
| CLM600000001 to CLM600000006 | 10 | Loaded as 6 claims. CLM600000006 leaves `ServiceToDate` blank. |
| CLM600000007 | 1 | Pipeline: `MISSING_REQUIRED` (PatientMRN) |
| CLM600000008 | 1 | Pipeline: `UNKNOWN_PAYER` |
| CLM600000009 | 1 | Pipeline: `UNKNOWN_PROVIDER` |
| CLM600000010 | 1 | Pipeline: `UNKNOWN_PATIENT` |
| CLM600000011 | 1 | `INVALID_DATE` (month 13), twice |
| CLM600000012 | 2 | Line 2 `INVALID_AMOUNT` ("abc"); line 1 `CLAIM_HAS_INVALID_LINES` |
| CLM600000013 | 2 | Same line twice: `DUPLICATE_IN_FILE`; the first copy `CLAIM_HAS_INVALID_LINES` |
| CLM600000014 | 1 | `FUTURE_DATE` (year 2099), twice |
| CLM600000015 | 1 | `DATE_ORDER` (to-date before from-date) |
| CLM600000016 | 2 | `INCONSISTENT_HEADER` (the lines name different patients) |
| CLM600000017 / 18 / 19 | 3 | `INVALID_CODE` procedure, `INVALID_CODE` diagnosis, `INVALID_NUMBER` units |
| CLM600000020 | 2 | Line 2 pipeline `MISSING_REQUIRED` (ProcedureCode); line 1 `CLAIM_HAS_INVALID_LINES` |
| CLM600000021 | 2 | Line 2 has an extra column, pipeline `UNREADABLE_ROW`; line 1 `CLAIM_HAS_INVALID_LINES` |
| CLM000000123 | 1 | Claim already exists: `Skipped` |

Result: `SucceededWithErrors`, 31 read, 10 loaded, 20 rejected, 1 skipped.

**`etl/sample-data/payments_2026-12-08.csv`** (19 lines):

| Reference | Expected result |
|---|---|
| ERA2026120801, CHK2026120803 | Posted with a `CO-45` contractual adjustment; both claims become `Paid` |
| ERA2026120802, ERA2026120804 | Posted; claims become `PartiallyPaid` |
| ERA2026120805 | `OVERPAYMENT`: with ERA2026120804 the claim would be paid 500.00 of 447.00 |
| ERA2026120806 / 07 / 08 / 09 / 10 | `PAYER_MISMATCH`, `INVALID_CODE` (denial code CO-97), `INCOMPLETE_ADJUSTMENT`, `PAYMENT_BEFORE_SERVICE`, `CLAIM_CLOSED` |
| ERA2026120811, ERA2026120818, blank reference | Pipeline: `UNKNOWN_CLAIM`, `UNKNOWN_PAYER`, `MISSING_REQUIRED` |
| ERA2026120802 (second time) | `DUPLICATE_IN_FILE` |
| ERA2026120813 / 14 / 15 / 16 | `INVALID_CODE` (method "Wire"), `INVALID_AMOUNT` (-5.00), `FUTURE_DATE`, `INVALID_DATE` (12/05/2026) |
| ERA0000096910-1 | Already posted by the synthetic data: `Skipped` |

Result: `SucceededWithErrors`, 19 read, 4 loaded, 14 rejected, 1 skipped.

The payments file depends on specific synthetic claims being open with known balances. That
holds for a database deployed with the default generator settings (100,000 claims, data end
date 2026-11-30). The ETL test checks this precondition first.

## How to build, run and test

Use Windows PowerShell 5.1 (`powershell.exe`). The SSIS assemblies need .NET Framework, so
PowerShell 7 cannot load them.

```powershell
# 1. Database (once)
.\database\deploy.ps1 -Recreate

# 2. Regenerate the packages (only after changing etl\build\*)
powershell -ExecutionPolicy Bypass -File .\etl\build\Build-SsisPackages.ps1

# 3. Run an import
.\etl\Invoke-SsisImport.ps1 -Package ImportClaims   -SourceFile .\etl\sample-data\claims_2026-12-01.csv
.\etl\Invoke-SsisImport.ps1 -Package ImportPayments -SourceFile .\etl\sample-data\payments_2026-12-08.csv
.\etl\Invoke-SsisImport.ps1 -Package ImportPayments -SourceFile .\etl\sample-data\payments_2026-12-08.csv -ForceReload

# 4. End-to-end test (uses its own throwaway database)
powershell -ExecutionPolicy Bypass -File .\tests\etl\Test-EtlImports.ps1
```

`Invoke-SsisImport.ps1` calls `DTExec` with `/Set` for the package variables:

| Variable | Default | Purpose |
|---|---|---|
| `User::SourceFilePath` | `C:\HealthcareClaims\Inbound\claims.csv` | File to import |
| `User::ServerName` | `localhost` | SQL Server instance |
| `User::DatabaseName` | `HealthcareClaims` | Database |
| `User::ForceReload` | `False` | Process a file that was already loaded |

Configuration notes:

- **Authentication:** the database connection uses Windows authentication. The packages are
  saved with `DontSaveSensitive`, so they never contain a password.
- **SQL authentication** (for example, the Docker container) would need the connection string
  passed at run time with `DTExec /Conn`. This was not tested.
- **The CI pipeline does not run these tests.** It uses a Linux SQL Server container, and SSIS
  needs Windows.

## Opening the packages in Visual Studio

This has not been tested; these steps describe the expected procedure.

1. Install Visual Studio 2022 with the *SQL Server Integration Services Projects 2022* extension.
2. Create an Integration Services project, and set *TargetServerVersion* to SQL Server 2022 in
   the project properties.
3. Add the packages with *Add > Existing Package* (`etl/packages/*.dtsx`).
4. The generated packages carry no diagram layout, so components may open stacked on top of
   each other. Use *Format > Auto Layout > Diagram* on the control flow and on the data flow.
5. Set `User::SourceFilePath` to a sample file and run the package from the designer. Compare
   the result with the expected results above.

If the designer saves a package, it adds layout information. The builder remains the source of
truth: copy any design change back into `SsisPackageBuilder.cs`.

## Lessons learned

- **Union All inputs.** Each time a path is attached, the Union All adds a new, unattached input
  for the next path. An early version of the builder removed that spare input. It passed
  validation, but at run time it failed in 7 of 8 runs with `DTS_E_BUFFERISEOR` on the last
  input: rows arrived after the output had already been marked finished. With the spare input
  kept, as the component creates it, 24 of 24 runs succeeded. The lesson: a package that passes
  validation can still fail at run time, so the build is followed by repeated real executions.
- **Duplicate column names.** SSIS error outputs already contain integer columns named
  `ErrorCode` and `ErrorColumn`. The pipeline's own error columns are named `ImportErrorCode`,
  `ImportErrorColumn` and `ImportErrorMessage` so the two are never confused. The builder also
  refuses ambiguous column names.
- **Case-sensitive lookups.** A full-cache Lookup compares strings exactly, while SQL Server's
  `_CI_` collation does not. Lookup keys are trimmed and upper-cased first, so `mcradv` and
  `MCRADV` give the same answer in both layers.
- **Validation in two places is deliberate.** The data flow gives early, row-level feedback. The
  stored procedures stay correct when rows arrive another way, and they apply the rules that
  need the whole file.
