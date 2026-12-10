/* =============================================================================
   001_create_database.sql
   Creates the HealthcareClaims database. Run against the master database.

   sqlcmd variable:  DatabaseName  (default supplied by deploy.ps1)

   Portfolio note: all data in this database is synthetic.
   ============================================================================= */
SET NOCOUNT ON;

IF DB_ID(N'$(DatabaseName)') IS NULL
BEGIN
    PRINT N'Creating database $(DatabaseName)...';
    CREATE DATABASE [$(DatabaseName)];
END
ELSE
    PRINT N'Database $(DatabaseName) already exists.';
GO

-- SQL Server 2022 features used in this project (GENERATE_SERIES, etc.) need level 160.
ALTER DATABASE [$(DatabaseName)] SET COMPATIBILITY_LEVEL = 160;

-- Development database: simple recovery keeps the log small during bulk seeding.
ALTER DATABASE [$(DatabaseName)] SET RECOVERY SIMPLE;

-- Readers (reports, dashboards) do not block writers (payment posting) and vice versa.
ALTER DATABASE [$(DatabaseName)] SET READ_COMMITTED_SNAPSHOT ON WITH ROLLBACK IMMEDIATE;

-- Query Store keeps plan and runtime history; used in docs/PERFORMANCE.md.
ALTER DATABASE [$(DatabaseName)] SET QUERY_STORE = ON;
ALTER DATABASE [$(DatabaseName)] SET QUERY_STORE (OPERATION_MODE = READ_WRITE, QUERY_CAPTURE_MODE = AUTO);
GO
