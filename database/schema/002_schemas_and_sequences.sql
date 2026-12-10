/* =============================================================================
   002_schemas_and_sequences.sql
   dbo  - core OLTP and reporting tables
   stg  - ETL staging tables (raw text, one load at a time per package)
   ============================================================================= */
SET NOCOUNT ON;
GO

IF SCHEMA_ID(N'stg') IS NULL
    EXEC (N'CREATE SCHEMA stg AUTHORIZATION dbo;');
GO

-- Claim numbers for claims entered through the API.
-- Seeded claims use CLM000000001-CLM0001xxxxx and imported files use their own
-- numbers, so API numbers start at 500,000,001 to avoid collisions.
IF OBJECT_ID(N'dbo.ClaimNumberSequence', N'SO') IS NULL
    CREATE SEQUENCE dbo.ClaimNumberSequence AS int START WITH 500000001 INCREMENT BY 1 NO CYCLE;
GO
