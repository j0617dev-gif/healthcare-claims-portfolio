# Reporting (SSRS)

Three SQL Server Reporting Services reports, written as RDL 2016 files (the format
SSRS 2016 to 2022 use). They read the same stored procedures as the API, so a number
on a report and the same number in the web app come from one query.

| Report | File | Stored procedure | Screenshot |
|---|---|---|---|
| Claim Aging | [ClaimAging.rdl](../reporting/ClaimAging.rdl) | `usp_Report_ClaimAging` | [page 1](../screenshots/ssrs-claim-aging.png) |
| Monthly Revenue Summary | [MonthlyRevenue.rdl](../reporting/MonthlyRevenue.rdl) | `usp_Report_MonthlyRevenue` | [page 1](../screenshots/ssrs-monthly-revenue.png) |
| Claim Denial Analysis | [DenialAnalysis.rdl](../reporting/DenialAnalysis.rdl) | `usp_Report_DenialAnalysis` | [page 1](../screenshots/ssrs-denial-analysis.png), [reasons](../screenshots/ssrs-denial-reasons.png) |

All three also use `usp_Report_PayerList` for the payer parameter, and the shared
data source [HealthcareClaims.rds](../reporting/HealthcareClaims.rds).

## What was checked, and what was not

Reporting Services and Visual Studio are not installed on the machine this was
built on. The reports were checked with the ReportViewer **LocalReport** engine
instead. This is the rendering engine SSRS uses, packaged as a library
(`Microsoft.ReportingServices.ReportViewerControl.WinForms` 150.1652.0).

| Checked (2026-12-10) | How |
|---|---|
| All three `.rdl` files load, and their expressions compile and run | [ReportRenderCheck](../tests/reporting/ReportRenderCheck/Program.cs) renders each report with the database's synthetic data |
| Every field a dataset expects is returned by its stored procedure | The same tool compares each `<Field>` with the procedure's result columns |
| PDF, Excel (`.xlsx`) and per-page PNG rendering, with no renderer warnings | Same run. Claim Aging: 2 PDF pages; Monthly Revenue: 1; Denial Analysis: 6 |
| Layout: nothing clipped or overlapping, headers repeat on new pages, no blank pages | Looked at every PNG page. The screenshots are page images from this run |
| Document map becomes PDF bookmarks and an Excel "Document map" sheet; Excel sheets get names | Inspected the output files |

| Not checked | Why / what to do |
|---|---|
| Deployment to a report server | SSRS is not installed. [Deploy-Reports.ps1](../reporting/Deploy-Reports.ps1) has **not been run**; the manual steps below do the same job |
| Opening and previewing in Visual Studio Report Designer | Visual Studio is not installed. The `.rdl` files were written as XML and validated only by LocalReport. Designer may reformat them on first save |
| Interactive features in the web portal: parameter prompts and their defaults, drill-down toggles, document map pane | LocalReport only exported files here. The drill-down rows were rendered by setting `ExpandReasons = True` and could be read on the exported pages, but clicking the toggles was not tried |
| Screen reader and keyboard use of the SSRS web viewer | Needs a deployed server (see Accessibility) |
| Report execution time on a server | Not measured. Query timings are in `database/performance-tests/` |

LocalReport does not run datasets itself, so the check tool does what the report
server would do. It reads each `<DataSet>`, evaluates its parameter expressions and
calls the stored procedure. It supports only the three expression forms the reports
use (a literal, `=Parameters!X.Value`, and `=Join(Parameters!X.Value, ",")`). Any
other form fails the check rather than being guessed. The parameter values used are
fixed in the tool, for example aging as of 2026-11-30.

## The reports

### Claim Aging

Open insurance balances by payer, split into 0-30, 31-60, 61-90, 91-120 and over
120 days, with a drill-down to providers.

| Parameter | Type | Default | Notes |
|---|---|---|---|
| As of date | Date | Today | Balances are rebuilt as of this date from payments and adjustments posted on or before it, so a month-end report run later still shows month-end balances |
| Aging basis | Text | Submitted date | Or date of service |
| Payers | Integer, multi-value | All payers | From `usp_Report_PayerList` |

- **Chart:** stacked bars, one per payer, largest balance at the top. The five age
  buckets use one blue hue from light (newest) to dark (oldest), so the order
  reads without a legend lookup. A legend is still shown.
- **Table:** one row per payer, sorted by balance. Select the payer name to show
  its providers. Payers are also in the document map.
- **Calculations:**
  - *Over 90 days* = (91-120 + over 120) / total balance.
  - *Avg. age* is weighted by balance. Payer and total rows recompute it as
    `Sum(average × balance) / Sum(balance)` from the provider rows. The procedure
    rounds provider averages to 0.1 day, so this can differ from the
    procedure's payer-level figure by up to 0.05 day before display rounding.

### Monthly Revenue Summary

| Parameter | Type | Default | Notes |
|---|---|---|---|
| From month / To month | Date | The last 12 complete months | The procedure moves any date to the 1st of its month and allows at most 60 months |
| Payers | Integer, multi-value | All payers | |

- **Chart:** payments posted per month (columns) and the 3-month moving average
  (line), on one dollar axis. Both are the same measure in the same unit, so
  there is no second axis.
- **Table columns:** claims submitted, gross charges, payments,
  change vs. prior month, 3-month average, payments year to date, contractual
  adjustments, patient responsibility and net collection rate.
- **Total row:** sums counts and amounts. It leaves the change, average and
  year-to-date columns blank, because adding those up would be meaningless.
- **Definitions note** (printed on the report):
  - Charges are counted by submission month, and cash and adjustments by
    posting month.
  - Net collection rate = payments / (charges - contractual adjustments).
  - The moving average and prior-month change include months before the range.

### Claim Denial Analysis

| Parameter | Type | Default | Notes |
|---|---|---|---|
| Submitted from / to | Date | January 1 of this year to today | Claims are selected by submission date; voided claims are excluded |
| Payers | Integer, multi-value | All payers | |
| Expand all denial reasons | Boolean | No | Yes shows every reason row, which is useful for PDF/print. The toggles still work either way |

- **Page 1:**
  - The subtitle shows the overall denial rate.
  - A bar chart of denial rate by payer, highest at the top. One series, so no
    legend.
  - The payer table: denials, denied charges, appeals, overturn and recovery
    rates, and claims still denied with their balance.
- **From page 2:** each payer's denial reasons (CARC codes) with their share of
  that payer's denials. The payer row repeats when a payer continues onto the
  next page.
- **Two measures that are easy to confuse:**
  - **Appeal overturn rate** = appealed claims now paid or partially paid ÷
    claims appealed. This measures how often appeals succeed.
  - **Recovery rate** = denied claims now paid or partially paid *by any route*
    (an appeal, or a corrected claim resubmitted without one) ÷ claims denied.
  - The first version of the procedure merged these and could show more
    "overturned" claims than appeals. A smoke test now checks
    `overturned <= appealed <= denied` and `recovered <= denied`.

## Design decisions

- **Stored procedures only.**
  - Each dataset is `CommandType=StoredProcedure`, with no SQL text in the RDL.
  - Business rules live in one place and are covered by the database smoke
    tests.
  - A report reader needs only `EXECUTE` permission, not table access.
- **One payer list procedure.**
  - The parameter's available values come from the small
    `usp_Report_PayerList`.
  - The API's `usp_Lookups_GetAll` already returns the payers, but as one of
    several result sets, and an SSRS dataset reads only the first.
- **Multi-value parameter → comma list.**
  - `=Join(Parameters!PayerIds.Value, ",")` sends `"1,2,3"`.
  - The procedures split it with `dbo.fn_SplitIntList` into a temp table with
    a primary key, instead of relying on SSRS's multi-value query rewriting
    (which works only for SQL text, not stored procedures).
- **Shared data source, Windows integrated security.**
  - The `.rds` holds only the server and database names: no user name and no
    password.
  - Each viewer's own login is used, so database permissions apply per user.
  - Scheduled subscriptions need stored credentials. Set those in the web
    portal, never in a file in this repository.
- **Percentages.**
  - The procedures return 0-100 values (`decimal(5,1)`). The reports divide by
    100 and format as `0.0%`, so Excel receives real percentages.
  - A ratio with nothing to divide by (for example, a payer with no appeals)
    shows **n/a** rather than a blank cell or 0%.
- **Totals recompute ratios** from summed numerators and denominators. They do
  not average the row percentages.
- **Print layout.**
  - US Letter landscape with a 10-inch body.
  - Column headers repeat on every page. The Denial Analysis reason section
    starts on a new page.
  - Every page has a footer: "Portfolio demonstration with synthetic data. Not
    for clinical or financial use."
  - Excel worksheets are named ("Claim Aging", "Denial reasons", ...).
- **[DenialAnalysis.rdl](../reporting/DenialAnalysis.rdl) was produced by a
  short script.** Its repeated table cells were generated so every cell is
  styled the same, then the result was formatted like the other files. The
  `.rdl` is the file to edit, the same as the two hand-written reports.

## Accessibility

**What is in place:**

- **Text descriptions of the charts:**
  - Each chart has a `ToolTip` that describes it in words and points to the
    table.
  - Each bar, segment and point also has its own tooltip with the exact value.
  - Whether the SSRS 2022 web viewer exposes these tooltips to screen readers
    as alternative text was not checked (no report server here).
- **Every chart has a companion table** with the same numbers as real text. The
  chart is never the only way to read a value.
- **Color is never the only carrier of meaning:**
  - Each chart with more than one series has a legend, in the same order as
    the segments.
  - Month-over-month change is written with a `+` or `-` sign, not shown in
    red or green.
- **Headers:**
  - Table headers repeat on each page.
  - Drill-down rows sit under a payer row that names the payer.
- **Navigation:** the document map provides navigation by payer (PDF bookmarks
  and the viewer's map pane).

**Contrast, measured with the WCAG 2.1 formula:**

| Element | Colors | Ratio | Target |
|---|---|---|---|
| Body text | `#191919` on white | 17.58:1 | 4.5:1 |
| Secondary text (subtitles, notes, footer) | `#595959` on white | 7.00:1 | 4.5:1 |
| Table header text | white on `#1F3A5F` | 11.48:1 | 4.5:1 |
| Payer group row / total row text | `#191919` on `#EEF3F8` / `#DCE6F0` | 15.75:1 / 13.91:1 | 4.5:1 |
| Payment columns, denial bars | `#257DE0` vs white | 4.13:1 | 3:1 |
| Moving-average line | `#D9621F` vs white | 3.67:1 | 3:1 |
| Aging buckets, newest to oldest | `#4590E6` `#2B74CC` `#1F5CAE` `#15458A` `#0C2F63` vs white | 3.29, 4.70, 6.00, 8.61, 12.75:1 | 3:1 |

- **Aging chart:**
  - The first draft used a lighter blue for 0-30 days (2.06:1 against white).
    It was replaced by the ramp above, so every bucket is at least 3:1.
  - Neighboring buckets differ from each other by only about 1.4-1.7:1. They
    are told apart by the 1-point white gap between segments, their fixed
    order and the legend. The table remains the accessible equivalent.
- **Revenue chart:** the first draft's orange line was 2.88:1 and was darkened
  the same way.
- **How the palettes were checked:** with a palette validator for lightness
  order and color-vision-deficiency separation, as well as the contrast
  ratios above.

**Known gaps (not claimed):**

- **PDFs are not tagged.**
  - The PDFs produced by LocalReport are PDF 1.3 with no structure tree and no
    document language. This was checked in the files, including their
    compressed streams.
  - The `AccessiblePDF` device setting was tried and made no difference with
    ReportViewer 150.
  - Whether a report server's PDF export produces tagged output was not tested.
    Until it is, give screen reader users the web viewer or the Excel export,
    not the PDF.
- **The SSRS web viewer has not been tried** with a keyboard, JAWS, NVDA or
  Narrator: parameter panel, toggles, document map and export menu. The
  manual keyboard and screen reader procedure for the web app
  ([ACCESSIBILITY.md](ACCESSIBILITY.md#manual-testing-still-to-do)) applies to it too.
- **Chart text is 8 pt.** It is a supplementary label size; table text is 9 pt.
  Users who need larger text can zoom the web viewer, or use the Excel export.

## Running the render check

Needs Windows, the .NET SDK (to build) and .NET Framework 4.8 (to run), and the
`HealthcareClaims` database deployed with its synthetic data (see
[database/deploy.ps1](../database/deploy.ps1)).

```powershell
dotnet build tests\reporting\ReportRenderCheck -c Release
.\tests\reporting\ReportRenderCheck\bin\Release\net48\ReportRenderCheck.exe `
    --reports .\reporting --output .\tests\reporting\output `
    [--server localhost] [--database HealthcareClaims]
```

- **Output:** for each report it prints `PASS` or `FAIL`, with row counts and
  page counts.
- **Exit code:** non-zero if any report fails.
- **Files:** written to `tests/reporting/output/`, which git ignores:
  - `Name.pdf`
  - `Name.xlsx`
  - `Name.png`, `Name-p2.png`, ...
- **Page counts can differ by one:** the PNG renderer measures text with GDI
  and may break pages slightly differently from the PDF renderer. Denial
  Analysis is 6 PDF pages but 7 PNG pages.

## Deploying to a report server

Requirements:
- SQL Server 2022 Reporting Services (a separate download from the database
  engine).
- A report server database.
- A web portal URL, all set up with Report Server Configuration Manager.

### Option A: script (not yet run)

```powershell
.\reporting\Deploy-Reports.ps1 -ReportPortalUrl http://localhost/reports `
    -TargetFolder "/Healthcare Claims" -SqlServer localhost -Database HealthcareClaims
```

It uses the SSRS REST API (`/api/v2.0`) as the current Windows user, or as
`-Credential`. It:

1. Creates the folder.
2. Creates or replaces the shared data source.
3. Uploads the three reports.
4. Points each report at the shared data source.

### Option B: web portal (manual)

1. Open `http://<server>/reports`. Create a folder, for example **Healthcare
   Claims**.
2. **New → Data source**:
   - Name `HealthcareClaims`, type *Microsoft SQL Server*.
   - Connection string `Data Source=<sql server>;Initial Catalog=HealthcareClaims`.
   - *Log in using: Windows integrated security*.
   - Select **Test connection**, then **Create**.
3. **Upload** `ClaimAging.rdl`, `MonthlyRevenue.rdl` and `DenialAnalysis.rdl`
   into the folder.
4. For each report, go to **⋯ → Manage → Data sources**. Choose **A shared data
   source**, browse to `/Healthcare Claims/HealthcareClaims`, then **Apply**.
5. Grant viewers access:
   - The SSRS *Browser* role on the folder.
   - In the database, add the viewers (or a Windows group) to the
     `claims_reporting` role. `database/deploy.ps1` creates it from
     `database/security/010_roles_and_permissions.sql`, with `EXECUTE` on the
     four procedures the reports call (`dbo.usp_Report_ClaimAging`,
     `usp_Report_MonthlyRevenue`, `usp_Report_DenialAnalysis` and
     `usp_Report_PayerList`) and no table access.
   - The repository creates the role but not logins or database users. A smoke
     test checks that a member of the role can execute exactly those four
     procedures and see no tables. Running the reports through SSRS as such a
     member has not been tried (no report server here).
6. Run each report with its defaults. Then try a single payer, and a date range
   with no data, which should show the "No ... for the selected ..." message.

### Opening the reports in Visual Studio

1. Install Visual Studio 2022 with the *Microsoft Reporting Services Projects*
   extension.
2. Create a **Report Server Project**. Use **Add → Existing Item** to add the
   `.rds` and the three `.rdl` files.
3. In the project properties, set `TargetServerURL`, `TargetReportFolder` and
   `TargetDataSourceFolder`.

This has not been tried here (Visual Studio is not installed), so no project file
is included.

## Files

| Path | What it is |
|---|---|
| `reporting/*.rdl` | The three reports (RDL 2016 schema) |
| `reporting/HealthcareClaims.rds` | Shared data source: server and database only, integrated security |
| `reporting/Deploy-Reports.ps1` | REST deployment script, **not yet run** |
| `tests/reporting/ReportRenderCheck/` | .NET Framework 4.8 console app that renders every report against the database |
| `screenshots/ssrs-*.png` | Page images from the render check (LocalReport, not a report server) |
| `database/stored-procedures/usp_Report_*.sql` | The procedures behind the reports |
