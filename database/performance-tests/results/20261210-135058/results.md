# Query performance results (20261210-135058)

Measured by `database/performance-tests/Measure-QueryPerformance.ps1`. Median of 5 warm runs after one warm-up run.

| Environment | |
|---|---|
| SQL Server | 16.0.1000.6 RTM (none), Developer Edition (64-bit), Windows |
| CPU | 12th Gen Intel(R) Core(TM) i5-12400, 12 logical processors visible to SQL Server |
| Memory | 24349 MB physical, max server memory 2147483647 MB |
| Data | 100006 claims, 190047 claim lines, 104444 payments, 152527 adjustments, 25000 patients |

| # | Test | Variant | Logical reads (STATISTICS IO) | Session logical reads | CPU ms | Elapsed ms |
|---|---|---|---:|---:|---:|---:|
| 1 | Claim search: payer + status, sorted by balance | Baseline | 1,694 | 1,744 | 16 | 25.9 |
| 1 | Claim search: payer + status, sorted by balance | Optimized | 295 | 301 | 0 | 2.1 |
| 2 | Claim search: exact claim number | Baseline | 520 | 522 | 31 | 24.4 |
| 2 | Claim search: exact claim number | Optimized | 20 | 20 | 0 | 1.8 |
| 3 | Claim search: patient last name (contains vs starts-with) | Baseline | 7,005 | 7,168 | 94 | 99.6 |
| 3 | Claim search: patient last name (contains vs starts-with) | Optimized | 2,751 | 2,751 | 16 | 19.8 |
| 4 | Claim search: no filters, newest first, first page | Baseline | 303,249 | 309,868 | 1,309 | 610.7 |
| 4 | Claim search: no filters, newest first, first page | Optimized | 463 | 465 | 16 | 13.8 |
| 5 | Claim aging as of 2026-06-30 (scalar UDF vs set-based) | Baseline | 1,006 | 681,528 | 7,844 | 8,530.5 |
| 5 | Claim aging as of 2026-06-30 (scalar UDF vs set-based) | Optimized | 3,043 | 10,442 | 719 | 246.6 |
| 6 | Deep paging: 25 rows about 60,000 rows in (OFFSET vs keyset) | Baseline | 608 | 608 | 16 | 14.8 |
| 6 | Deep paging: 25 rows about 60,000 rows in (OFFSET vs keyset) | Optimized | 3 | 3 | 0 | 0.4 |
| 7 | Parameter sniffing: claim-number search reusing a plan compiled for a payer search | Baseline | 307,162 | 319,683 | 219 | 236.2 |
| 7 | Parameter sniffing: claim-number search reusing a plan compiled for a payer search | Optimized | 20 | 20 | 0 | 1.1 |
| 8 | Charges for one month (YEAR()/MONTH() vs date range) | Baseline | 702 | 702 | 16 | 22.3 |
| 8 | Charges for one month (YEAR()/MONTH() vs date range) | Optimized | 23 | 23 | 0 | 1.1 |
| 9 | Claim aging as of 2026-06-30 (scalar UDF inlined by SQL Server vs set-based) | Baseline | 681,170 | 681,170 | 1,672 | 207.6 |
| 9 | Claim aging as of 2026-06-30 (scalar UDF inlined by SQL Server vs set-based) | Optimized | 3,045 | 10,453 | 686 | 260.5 |

Notes:
* SET STATISTICS IO does not count reads made inside scalar user-defined functions; the session logical reads column (from sys.dm_exec_sessions) does. It also includes a few reads for the SET and DMV statements the harness itself runs.
* CPU time comes from sys.dm_exec_sessions, which reports whole milliseconds, so very fast queries can show 0. For parallel plans CPU can exceed elapsed time.
* Elapsed time is measured on the client and includes reading every row.
