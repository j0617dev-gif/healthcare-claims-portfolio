# Query performance

This page compares slow and fast versions of the same queries. Every number on it
was measured on one development machine by
[Measure-QueryPerformance.ps1](../database/performance-tests/Measure-QueryPerformance.ps1).
The raw results and the actual execution plans are committed under
[database/performance-tests/results/](../database/performance-tests/results/).

The data set is small: 100,006 synthetic claims. The numbers show *why* one form of
a query does less work than another. They are not a prediction of production
response times. Differences between a scan and a seek grow with table size, but
these measurements do not show by how much.

## Environment

| | |
|---|---|
| SQL Server | 2022 Developer Edition, **16.0.1000.6 (RTM, no cumulative update)**, Windows |
| Database | Compatibility level 160, Query Store on |
| CPU | Intel Core i5-12400, 12 logical processors; MAXDOP 12, cost threshold for parallelism 5 |
| Memory | 24 GB; max server memory not limited (default) |
| Data | 100,006 claims, 190,047 claim lines, 104,444 payments, 152,527 adjustments, 25,000 patients |

The server is the release build without cumulative updates. Applying the latest
SQL Server 2022 CU is recommended, and these numbers should then be measured
again, because the optimizer changes between updates.

## How it is measured

For each test case the script runs a **baseline** (how the query is often first
written) and the **optimized** version used by the application. Both answer the
same question.

1. `sp_recompile` on the procedures under test, so every case compiles its own plan.
2. One warm-up run, then **5 measured runs**. The tables show the **median**.
3. One more run with `SET STATISTICS XML ON` to save the actual plan. That run is
   slower and is not used for any timing.

| Column | Source | Note |
|---|---|---|
| Logical reads | `SET STATISTICS IO` messages | Does **not** count reads made inside a scalar UDF that is not inlined |
| Session reads | `sys.dm_exec_sessions.logical_reads`, before and after | Counts everything, including UDF reads and a few reads by the measuring statements themselves |
| CPU ms | `sys.dm_exec_sessions.cpu_time` | Whole milliseconds, so fast queries show 0. A parallel plan can use more CPU than elapsed time |
| Elapsed ms | Stopwatch in the client | Includes reading every row |

All runs are warm-cache: the data is in memory. The script has a `-ColdCache`
switch, but no cold-cache results are recorded. The baseline objects live in a
separate `perf` schema
([01_create_baseline_objects.sql](../database/performance-tests/01_create_baseline_objects.sql)),
so they can never be mistaken for application code.

## Results

Run [20261210-135401](../database/performance-tests/results/20261210-135401/results.md):

| # | Case | Baseline reads | Optimized reads | Baseline CPU / elapsed ms | Optimized CPU / elapsed ms |
|---|---|---:|---:|---:|---:|
| 1 | Claim search: payer + status, sorted by balance | 1,744 | 301 | 31 / 26.1 | 0 / 1.9 |
| 2 | Claim search: exact claim number | 522 | 20 | 16 / 25.9 | 0 / 1.3 |
| 3 | Claim search: patient last name | 7,168 | 2,751 | 94 / 92.7 | 16 / 17.3 |
| 4 | Claim search: no filters, first page | 309,868 | 465 | 1,359 / 619.5 | 15 / 14.5 |
| 5 | Claim aging: scalar UDF (not inlined) vs set-based | 681,528 | 7,449 | 7,859 / 8,510.2 | 595 / 110.5 |
| 6 | Paging 60,000 rows in: OFFSET vs keyset | 608 | 3 | 0 / 15.2 | 0 / 0.5 |
| 7 | Parameter sniffing: reused plan vs plan per filter set | 319,683 | 20 | 234 / 238.8 | 0 / 0.9 |
| 8 | One month of charges: `YEAR()/MONTH()` vs date range | 702 | 23 | 16 / 23.4 | 0 / 1.3 |
| 9 | Claim aging: scalar UDF inlined by SQL Server vs set-based | 681,170 | 7,445 | 1,627 / 213.9 | 467 / 112.7 |

"Reads" is session logical reads, the column that also counts work inside
functions.

### 1-4. The claim search: one static query vs. only the filters supplied

The search page has eight optional filters. The baseline
(`perf.usp_Claims_Search_Baseline`) is the common "catch-all" form:

- **The WHERE clause:** `WHERE (@PayerId IS NULL OR c.PayerId = @PayerId) AND ...`.
- **The sort:** `ORDER BY CASE` over the sort column.
- **Paging:** `ROW_NUMBER()` and `COUNT(*) OVER ()` across the whole result.

Its single cached plan has to be correct for every combination of filters, so it
cannot seek any one index. In the saved plans it reads all 100,006 rows of an index
to find 154 claims (case 1), scans the whole claim-number index for a single claim
(case 2), and sorts all 100,006 claims to return the first 25 (case 4).

[usp_Claims_Search](../database/stored-procedures/usp_Claims_Search.sql) builds a
WHERE clause that contains only the filters supplied, and runs it with
`sp_executesql`:

- **Values stay parameters.** There is no string concatenation of user input,
  and the sort column comes from an allow-list.
- **Each filter combination gets its own cached plan.** The plans seek
  `IX_Claims_Payer_Status_ServiceDate` (case 1) and `UQ_Claims_ClaimNumber`
  (case 2), and read the first 25 rows of `IX_Claims_ServiceFromDate` (case 4).
- **The page is found with narrow keys first.** It then joins the display columns
  for just those 25 claims (a "deferred join").
- **Patient search** (case 3) is a prefix match (`LIKE 'Nguyen%'`), not
  `LIKE '%Nguyen%'`, so names come from `IX_Patients_Name`. The plan still scans
  that index (25,000 rows, 169 reads) instead of seeking it, because the filter is
  `MRN = @x OR LastName LIKE @x%`. At this size that is cheap. With millions of
  patients, splitting it into two seeks combined with `UNION` would be the next
  step. That has not been done or measured.
- **Counting is not free.** The total count still reads a whole index when there
  are no filters (case 4: 183 reads of the narrowest index, `IX_Claims_ProviderId`).

An alternative to dynamic SQL is the static query with `OPTION (RECOMPILE)`,
which also gets a plan for the actual values, but compiles on every call. That
option was not measured here.

### 5 and 9. Claim aging: a function per claim vs. one set-based pass

- **The baseline** calls `perf.fn_ClaimBalanceAsOf(ClaimId, @AsOfDate)` for each
  of 84,874 claims. The function runs three queries per call.
  - The plan is serial: a scalar UDF that is not inlined prevents parallelism.
  - `STATISTICS IO` reports only **1,006** reads, while the session counter
    shows **681,528**. Reads inside a non-inlined function are invisible to
    `STATISTICS IO`, which is why both counters are recorded.
- **The optimized procedure**
  ([usp_Report_ClaimAging](../database/stored-procedures/usp_Report_ClaimAging.sql))
  aggregates payments and adjustments once each (one range seek on each date
  index), then joins them to the claims: **7,449 reads, 110.5 ms**.

**Scalar UDF inlining** (SQL Server 2019 and later, compatibility level 150+)
rewrites eligible functions into the calling query.

- **Eligibility:** `sys.sql_modules.is_inlineable` is 1 for this function. The
  baseline turns inlining off (`WITH INLINE = OFF`) to show the classic
  behavior. Case 9 runs the same function and query with inlining allowed.
- **Effect:** the plan becomes parallel and drops from 8,510 ms to **214 ms**.
  The reads become visible to `STATISTICS IO`, but the work stays the same:
  681,170 reads, because each claim is still looked up separately, now as
  nested-loop seeks.
- **Compared with set-based:** the set-based version used less than a third
  of the CPU (467 vs. 1,627 ms), about 1/90th of the reads, and about half the
  elapsed time.
- **Not relied on:** inlining depends on a list of eligibility rules, a later
  edit to the function can quietly disable it, and on a busy server the extra
  CPU and reads are shared costs. So the application does not depend on it.

**An improvement found while measuring.**

- **What the plan showed:** the first version of the set-based procedure wrote
  every claim's balance into `#Balances` (79,878 rows) and then deleted the paid
  ones. The `DELETE` took about 100 ms of roughly 250 ms.
- **The change:** the procedure now keeps only claims with a balance while
  writing the temp table (4,996 rows).
- **Same results:** the output is identical across 16 combinations of date,
  aging basis and detail level (same rows, checksum and totals, compared before
  and after the change).

| Aging, set-based | Session reads | CPU ms | Elapsed ms | Run |
|---|---:|---:|---:|---|
| Before (write all, then delete) | 10,442 | 719 | 246.6 | [20261210-135058](../database/performance-tests/results/20261210-135058/results.md), case 5 |
| After (write open claims only) | 7,449 | 595 | 110.5 | [20261210-135401](../database/performance-tests/results/20261210-135401/results.md), case 5 |

### 6. Deep paging: OFFSET vs. keyset

- **OFFSET:** `OFFSET 60000 ROWS FETCH NEXT 25` reads and discards 60,025 index
  rows (608 reads).
- **Keyset:** "the 25 rows after the last one I showed",
  `WHERE (ServiceFromDate, ClaimId) < (@last values)`, seeks straight to the
  page: **3 reads**.
- **Trade-off:** keyset paging cannot jump to page 2,400 directly. It suits
  "next page" and infinite scroll; numbered pages need OFFSET.
- **In the app:** the claims search uses OFFSET with a maximum page size of 100.
  Its deferred join keeps the skipped rows narrow.

### 7. Parameter sniffing

- **The setup:** the first call compiles and caches a plan for a payer + status
  search. The next call reuses that plan to look up one claim number.
- **Baseline:** the plan chosen for "payer 5, Denied" was reused for a search
  where the payer and status were empty. It read all 100,006 rows of
  `IX_Claims_SubmittedDate` and did 100,006 single-row lookups in the
  clustered index: **319,683 reads** for one claim.
- **Optimized:** the dynamic SQL gives the claim-number search its own plan
  (**20 reads**), because a different set of filters is a different statement.

The baseline result **changed between runs**, which is the point of the case:

| Run | Estimated rows for payer 5 + Denied (actual 154) | Plan chosen when compiled | Reads when reused for one claim number |
|---|---:|---|---:|
| [20261210-124524](../database/performance-tests/results/20261210-124524/results.md) | 1,377 | Scan the clustered index | 2,422 |
| [20261210-135058](../database/performance-tests/results/20261210-135058/results.md) and [20261210-135401](../database/performance-tests/results/20261210-135401/results.md) | 377 | Scan `IX_Claims_SubmittedDate`, then look up each row in the clustered index | 319,683 |

- **What changed between the runs:** the database was rebuilt from the deploy
  scripts, so its statistics were new. The same procedure, data generator and
  parameters then produced a different estimate.
- **The consequence:** a plan that is good for the values it was compiled with
  was harmless in one run and about 130 times worse in the next. This
  unpredictability is the reason to give each filter combination its own plan.

### 8. SARGable date filters

- **The baseline:** `YEAR(SubmittedDate) = 2025 AND MONTH(SubmittedDate) = 6`
  wraps the column in functions, so the index can only be scanned. It reads all
  100,006 rows to find 2,827 (702 reads).
- **The fix:** the half-open range
  `SubmittedDate >= '2025-06-01' AND SubmittedDate < '2025-07-01'` seeks
  `IX_Claims_SubmittedDate`: **23 reads**.
- **Where it's used:** the report procedures use ranges like this throughout.

## Indexes

All nonclustered indexes are in
[010_nonclustered_indexes.sql](../database/indexes/010_nonclustered_indexes.sql),
with a comment on each saying which queries it serves. The plans above show
these in use:

| Index | Seen in |
|---|---|
| `IX_Claims_Payer_Status_ServiceDate` | Case 1 (seek) |
| `IX_Claims_ServiceFromDate` (DESC, with `ClaimId`) | Cases 4 and 6 (first page read in index order; keyset seek) |
| `UQ_Claims_ClaimNumber` | Cases 2 and 7 (seek) |
| `IX_Claims_SubmittedDate` | Cases 5, 8, 9 (range seek) |
| `IX_Payments_PaymentDate`, `IX_Adjustments_AdjustmentDate` | Case 5 optimized (one range seek each) |
| `IX_Payments_ClaimId`, `IX_Adjustments_ClaimId` | Case 9 (per-claim seeks from the inlined function) |
| `IX_Claims_PatientId`, `IX_Patients_Name` | Case 3 |

The indexes are created after the bulk data load (`deploy.ps1` runs them last),
so each is built once, with full statistics.

## Watching it over time: Query Store

Query Store is enabled when the database is created
([001_create_database.sql](../database/schema/001_create_database.sql)). The query
at the end of
[02_manual_ssms_walkthrough.sql](../database/performance-tests/02_manual_ssms_walkthrough.sql)
lists procedures by average logical reads. On the development database it also
ranks two procedures not covered above near the top:

- `usp_Dashboard_GetSummary`, at about 188,000 reads per call.
- The ETL load procedure `usp_Import_LoadClaims`.

They have not been investigated yet. They are the next candidates.

## Limitations

- **One machine.** Every run was on one development machine, with an otherwise
  idle server and warm cache. There was no concurrency or load testing.
- **RTM build.** SQL Server is the RTM build with no cumulative update.
- **Small data set.** 100,006 claims. The ratios explain the mechanisms; they
  do not extrapolate to other sizes.
- **Measured before a security change.** After these runs, `usp_Claims_Search`
  gained `WITH EXECUTE AS OWNER` so the API's role needs only `EXECUTE` (see the
  procedure header). The search cases have not been measured again since.
- **Not measured yet:** API response times (that comes with the API), report
  execution time on a report server (no SSRS here), and `OPTION (RECOMPILE)` as
  an alternative to dynamic SQL.

## Reproducing

```powershell
# Windows authentication, local default instance; deploys the perf schema objects first.
.\database\performance-tests\Measure-QueryPerformance.ps1 -DeployBaselineObjects

# Other options: -ServerInstance, -Database, -Iterations 10,
# -SqlUser sa (password from $env:SQLCMDPASSWORD),
# -ColdCache (development servers only: clears the buffer pool before every run).
```

Each run writes a new `results/<timestamp>/` folder containing:

- `results.md` and `results.json`, with the environment recorded next to the
  numbers.
- The actual plans as `.sqlplan` files (open them in SSMS).

For a live demonstration, run
[02_manual_ssms_walkthrough.sql](../database/performance-tests/02_manual_ssms_walkthrough.sql)
in SSMS with *Include Actual Execution Plan* (Ctrl+M) on.
