/* =============================================================================
   Database roles for least-privilege access.

   Applications get EXECUTE on the procedures they call and nothing else: no
   SELECT, INSERT, UPDATE or DELETE on tables. Ownership chaining lets a
   procedure read and write the tables it uses (all objects are owned by dbo).

     claims_api        the ASP.NET Core API (backend/HealthcareClaims.Api)
     claims_reporting  the SSRS shared data source (reporting/)

   To use one, map the application's login to a database user and add it to the
   role, for example (run by an administrator, not part of the deployment):

     CREATE USER [DOMAIN\svc-claims-api] FOR LOGIN [DOMAIN\svc-claims-api];
     ALTER ROLE claims_api ADD MEMBER [DOMAIN\svc-claims-api];

   tests/api/Run-ApiTests.ps1 -LeastPrivilegeLogin runs the API tests as a login
   that is only a member of claims_api.

   Not covered here: the SSIS import packages. They run as the account that
   starts DTExec and also bulk-load the staging tables, so they would need a
   role with INSERT on the staging schema as well; that role is not defined yet.

   Safe to rerun: roles are created once and GRANT is idempotent.
   ============================================================================= */
SET NOCOUNT ON;

IF DATABASE_PRINCIPAL_ID(N'claims_api') IS NULL
    CREATE ROLE claims_api AUTHORIZATION dbo;
IF DATABASE_PRINCIPAL_ID(N'claims_reporting') IS NULL
    CREATE ROLE claims_reporting AUTHORIZATION dbo;
GO

-- ---- claims_api: every procedure the API calls --------------------------------
GRANT EXECUTE ON dbo.usp_Claims_Search          TO claims_api;
GRANT EXECUTE ON dbo.usp_Claim_GetById          TO claims_api;
GRANT EXECUTE ON dbo.usp_Claim_Create           TO claims_api;
GRANT EXECUTE ON dbo.usp_Claim_UpdateStatus     TO claims_api;
GRANT EXECUTE ON dbo.usp_Payment_Process        TO claims_api;
GRANT EXECUTE ON dbo.usp_Claims_GetDenied       TO claims_api;
GRANT EXECUTE ON dbo.usp_Lookups_GetAll         TO claims_api;
GRANT EXECUTE ON dbo.usp_Lookups_GetStatusTransitions TO claims_api;
GRANT EXECUTE ON dbo.usp_Patients_Search        TO claims_api;
GRANT EXECUTE ON dbo.usp_Dashboard_GetSummary   TO claims_api;
GRANT EXECUTE ON dbo.usp_Report_ClaimAging      TO claims_api;
GRANT EXECUTE ON dbo.usp_Report_MonthlyRevenue  TO claims_api;
GRANT EXECUTE ON dbo.usp_Report_DenialAnalysis  TO claims_api;
GRANT EXECUTE ON dbo.usp_ImportLogs_Search      TO claims_api;
GRANT EXECUTE ON dbo.usp_ImportLog_GetDetails   TO claims_api;

-- A table-valued parameter needs EXECUTE on its type (claim lines for usp_Claim_Create).
GRANT EXECUTE ON TYPE::dbo.ClaimLineInput       TO claims_api;
GO

-- ---- claims_reporting: the SSRS datasets -------------------------------------
GRANT EXECUTE ON dbo.usp_Report_PayerList       TO claims_reporting;
GRANT EXECUTE ON dbo.usp_Report_ClaimAging      TO claims_reporting;
GRANT EXECUTE ON dbo.usp_Report_MonthlyRevenue  TO claims_reporting;
GRANT EXECUTE ON dbo.usp_Report_DenialAnalysis  TO claims_reporting;
GO
