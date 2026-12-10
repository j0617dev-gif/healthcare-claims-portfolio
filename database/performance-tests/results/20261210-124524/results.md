# Query performance results (20261210-124524)

Measured by `database/performance-tests/Measure-QueryPerformance.ps1`. Median of 5 warm runs after one warm-up run.

| Environment | |
|---|---|
| SQL Server | 16.0.1000.6 RTM (none), Developer Edition (64-bit), Windows |
| CPU | 12th Gen Intel(R) Core(TM) i5-12400, 12 logical processors visible to SQL Server |
| Memory | 24349 MB physical, max server memory 2147483647 MB |
| Data | 100000 claims, 190037 claim lines, 104440 payments, 152525 adjustments, 25000 patients |

| # | Test | Variant | Logical reads (STATISTICS IO) | Session logical reads | CPU ms | Elapsed ms |
|---|---|---|---:|---:|---:|---:|
| 1 | Claim search: payer + status, sorted by balance | Baseline | 2,748 | 2,762 | 16 | 30.3 |
| 1 | Claim search: payer + status, sorted by balance | Optimized | 295 | 301 | 0 | 1.5 |
| 2 | Claim search: exact claim number | Baseline | 520 | 522 | 16 | 20.4 |
| 2 | Claim search: exact claim number | Optimized | 20 | 20 | 0 | 1.2 |
| 3 | Claim search: patient last name (contains vs starts-with) | Baseline | 7,004 | 7,167 | 78 | 80.2 |
| 3 | Claim search: patient last name (contains vs starts-with) | Optimized | 2,747 | 2,747 | 16 | 16.0 |
| 4 | Claim search: no filters, newest first, first page | Baseline | 303,227 | 309,846 | 1,270 | 539.1 |
| 4 | Claim search: no filters, newest first, first page | Optimized | 462 | 464 | 16 | 14.5 |
| 5 | Claim aging as of 2026-06-30 (scalar UDF vs set-based) | Baseline | 1,001 | 681,511 | 7,672 | 8,202.7 |
| 5 | Claim aging as of 2026-06-30 (scalar UDF vs set-based) | Optimized | 3,033 | 10,447 | 659 | 209.9 |
| 6 | Deep paging: 25 rows about 60,000 rows in (OFFSET vs keyset) | Baseline | 601 | 601 | 0 | 11.7 |
| 6 | Deep paging: 25 rows about 60,000 rows in (OFFSET vs keyset) | Optimized | 4 | 4 | 0 | 0.5 |
| 7 | Parameter sniffing: claim-number search reusing a plan compiled for a payer search | Baseline | 2,419 | 2,422 | 31 | 28.2 |
| 7 | Parameter sniffing: claim-number search reusing a plan compiled for a payer search | Optimized | 20 | 20 | 0 | 0.9 |
| 8 | Charges for one month (YEAR()/MONTH() vs date range) | Baseline | 694 | 694 | 31 | 22.3 |
| 8 | Charges for one month (YEAR()/MONTH() vs date range) | Optimized | 24 | 24 | 0 | 1.0 |

Notes:
* SET STATISTICS IO does not count reads made inside scalar user-defined functions; the session logical reads column (from sys.dm_exec_sessions) does. It also includes a few reads for the SET and DMV statements the harness itself runs.
* CPU time comes from sys.dm_exec_sessions, which reports whole milliseconds, so very fast queries can show 0. For parallel plans CPU can exceed elapsed time.
* Elapsed time is measured on the client and includes reading every row.
