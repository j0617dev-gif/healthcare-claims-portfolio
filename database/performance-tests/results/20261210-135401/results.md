# Query performance results (20261210-135401)

Measured by `database/performance-tests/Measure-QueryPerformance.ps1`. Median of 5 warm runs after one warm-up run.

| Environment | |
|---|---|
| SQL Server | 16.0.1000.6 RTM (none), Developer Edition (64-bit), Windows |
| CPU | 12th Gen Intel(R) Core(TM) i5-12400, 12 logical processors visible to SQL Server |
| Memory | 24349 MB physical, max server memory 2147483647 MB |
| Data | 100006 claims, 190047 claim lines, 104444 payments, 152527 adjustments, 25000 patients |

| # | Test | Variant | Logical reads (STATISTICS IO) | Session logical reads | CPU ms | Elapsed ms |
|---|---|---|---:|---:|---:|---:|
| 1 | Claim search: payer + status, sorted by balance | Baseline | 1,694 | 1,744 | 31 | 26.1 |
| 1 | Claim search: payer + status, sorted by balance | Optimized | 295 | 301 | 0 | 1.9 |
| 2 | Claim search: exact claim number | Baseline | 520 | 522 | 16 | 25.9 |
| 2 | Claim search: exact claim number | Optimized | 20 | 20 | 0 | 1.3 |
| 3 | Claim search: patient last name (contains vs starts-with) | Baseline | 7,005 | 7,168 | 94 | 92.7 |
| 3 | Claim search: patient last name (contains vs starts-with) | Optimized | 2,751 | 2,751 | 16 | 17.3 |
| 4 | Claim search: no filters, newest first, first page | Baseline | 303,249 | 309,868 | 1,359 | 619.5 |
| 4 | Claim search: no filters, newest first, first page | Optimized | 463 | 465 | 15 | 14.5 |
| 5 | Claim aging as of 2026-06-30 (scalar UDF vs set-based) | Baseline | 1,006 | 681,528 | 7,859 | 8,510.2 |
| 5 | Claim aging as of 2026-06-30 (scalar UDF vs set-based) | Optimized | 2,182 | 7,449 | 595 | 110.5 |
| 6 | Deep paging: 25 rows about 60,000 rows in (OFFSET vs keyset) | Baseline | 608 | 608 | 0 | 15.2 |
| 6 | Deep paging: 25 rows about 60,000 rows in (OFFSET vs keyset) | Optimized | 3 | 3 | 0 | 0.5 |
| 7 | Parameter sniffing: claim-number search reusing a plan compiled for a payer search | Baseline | 307,162 | 319,683 | 234 | 238.8 |
| 7 | Parameter sniffing: claim-number search reusing a plan compiled for a payer search | Optimized | 20 | 20 | 0 | 0.9 |
| 8 | Charges for one month (YEAR()/MONTH() vs date range) | Baseline | 702 | 702 | 16 | 23.4 |
| 8 | Charges for one month (YEAR()/MONTH() vs date range) | Optimized | 23 | 23 | 0 | 1.3 |
| 9 | Claim aging as of 2026-06-30 (scalar UDF inlined by SQL Server vs set-based) | Baseline | 681,170 | 681,170 | 1,627 | 213.9 |
| 9 | Claim aging as of 2026-06-30 (scalar UDF inlined by SQL Server vs set-based) | Optimized | 2,182 | 7,445 | 467 | 112.7 |

Notes:
* SET STATISTICS IO does not count reads made inside scalar user-defined functions; the session logical reads column (from sys.dm_exec_sessions) does. It also includes a few reads for the SET and DMV statements the harness itself runs.
* CPU time comes from sys.dm_exec_sessions, which reports whole milliseconds, so very fast queries can show 0. For parallel plans CPU can exceed elapsed time.
* Elapsed time is measured on the client and includes reading every row.
