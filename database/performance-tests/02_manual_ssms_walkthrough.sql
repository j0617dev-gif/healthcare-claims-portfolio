/* =============================================================================
   02_manual_ssms_walkthrough.sql
   Interactive version of the measurements, for demonstrating in SSMS.

   1. Deploy the baseline objects first (01_create_baseline_objects.sql).
   2. In SSMS, press Ctrl+M ("Include Actual Execution Plan").
   3. Run each pair of statements separately and compare:
        - Messages tab:        logical reads (STATISTICS IO) and CPU / elapsed (STATISTICS TIME)
        - Execution plan tab:  scans vs seeks, Sort operators, estimated vs actual rows
   SET STATISTICS IO does not count reads inside scalar UDFs; see pair 3.
   ============================================================================= */
USE HealthcareClaims;
GO
SET STATISTICS IO ON;
SET STATISTICS TIME ON;
GO

/* ---- Pair 1: catch-all search vs dynamic SQL ------------------------------
   Baseline: one plan for every filter combination -> clustered index scan + sort.
   Optimized: only the supplied predicates -> seek on IX_Claims_Payer_Status_ServiceDate. */
EXEC perf.usp_Claims_Search_Baseline @PayerId = 5, @StatusCode = 'Denied', @SortColumn = 'BalanceAmount';
GO
DECLARE @Total int;
EXEC dbo.usp_Claims_Search @PayerId = 5, @StatusCode = 'Denied', @SortColumn = 'BalanceAmount', @TotalCount = @Total OUTPUT;
SELECT @Total AS TotalCount;
GO

/* ---- Pair 2: non-SARGable predicate vs range -------------------------------
   YEAR()/MONTH() on the column hides it from the index (scan); a half-open
   date range lets IX_Claims_SubmittedDate seek. */
SELECT COUNT(*) AS Claims, SUM(TotalCharge) AS Charges
FROM dbo.Claims WHERE YEAR(SubmittedDate) = 2025 AND MONTH(SubmittedDate) = 6;

SELECT COUNT(*) AS Claims, SUM(TotalCharge) AS Charges
FROM dbo.Claims WHERE SubmittedDate >= '2025-06-01' AND SubmittedDate < '2025-07-01';
GO

/* ---- Pair 3: row-by-row scalar UDF vs set-based aggregation ----------------
   Note how small the baseline's "logical reads" look: the reads inside the
   function are not reported. Compare CPU time instead, or the session's
   logical_reads before and after (query at the bottom). */
EXEC perf.usp_Report_ClaimAging_Baseline @AsOfDate = '2026-06-30';
GO
EXEC dbo.usp_Report_ClaimAging @AsOfDate = '2026-06-30';
GO

/* ---- Pair 4: deep OFFSET paging vs keyset paging --------------------------- */
SELECT c.ClaimId, c.ClaimNumber, c.ServiceFromDate
FROM dbo.Claims AS c
ORDER BY c.ServiceFromDate DESC, c.ClaimId DESC
OFFSET 60000 ROWS FETCH NEXT 25 ROWS ONLY;

DECLARE @LastDate date = '2025-02-28', @LastClaimId int = 2147483647;
SELECT TOP (25) c.ClaimId, c.ClaimNumber, c.ServiceFromDate
FROM dbo.Claims AS c
WHERE c.ServiceFromDate < @LastDate OR (c.ServiceFromDate = @LastDate AND c.ClaimId < @LastClaimId)
ORDER BY c.ServiceFromDate DESC, c.ClaimId DESC;
GO

SET STATISTICS IO OFF;
SET STATISTICS TIME OFF;
GO

/* Session totals (includes UDF reads) - run before and after a statement. */
SELECT cpu_time, logical_reads FROM sys.dm_exec_sessions WHERE session_id = @@SPID;

/* What Query Store recorded for the procedures (Query Store is enabled by 001_create_database.sql). */
SELECT TOP (20)
       OBJECT_NAME(q.object_id) AS ProcedureName,
       rs.count_executions,
       CAST(rs.avg_duration / 1000.0 AS decimal(10,2))     AS avg_duration_ms,
       CAST(rs.avg_cpu_time / 1000.0 AS decimal(10,2))     AS avg_cpu_ms,
       CAST(rs.avg_logical_io_reads AS decimal(12,0))      AS avg_logical_reads
FROM sys.query_store_query AS q
JOIN sys.query_store_plan AS p ON p.query_id = q.query_id
JOIN sys.query_store_runtime_stats AS rs ON rs.plan_id = p.plan_id
WHERE q.object_id <> 0
ORDER BY rs.avg_logical_io_reads DESC;
GO
