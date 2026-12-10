# Healthcare Claims API

An ASP.NET Core 10 Web API over the HealthcareClaims SQL Server database. It is
part of an independently developed portfolio demonstration and serves synthetic
data only.

```
HTTP request
  -> controller        routing, [Authorize] policies, request validation (data annotations)
  -> repository        one method per stored procedure (Dapper)
  -> stored procedure  business rules, transactions, THROW 50400 / 50404 / 50409
```

There is no SQL text in the C# code. The procedures are the single place where
business rules live, and the same procedures serve the SSRS reports.

## Endpoints

Every endpoint needs a bearer token unless it says *anonymous*. **Viewer** means
the `ClaimsViewer` or `ClaimsBiller` role; **Biller** means `ClaimsBiller` only.

| Method and path | Role | Stored procedure |
|---|---|---|
| `GET /api/claims` (filters, sort, page) | Viewer | `usp_Claims_Search` |
| `GET /api/claims/{claimId}` | Viewer | `usp_Claim_GetById` (5 result sets) |
| `POST /api/claims` | Biller | `usp_Claim_Create` (lines as a table-valued parameter) |
| `PUT /api/claims/{claimId}/status` | Biller | `usp_Claim_UpdateStatus` |
| `POST /api/claims/{claimId}/payments` | Biller | `usp_Payment_Process` |
| `GET /api/claims/denied` | Viewer | `usp_Claims_GetDenied` |
| `GET /api/dashboard` | Viewer | `usp_Dashboard_GetSummary` |
| `GET /api/reports/aging` | Viewer | `usp_Report_ClaimAging` |
| `GET /api/reports/revenue`, `/revenue/by-payer` | Viewer | `usp_Report_MonthlyRevenue` |
| `GET /api/reports/denials`, `/denials/by-reason` | Viewer | `usp_Report_DenialAnalysis` |
| `GET /api/lookups` | Viewer | `usp_Lookups_GetAll` (4 result sets), `usp_Lookups_GetStatusTransitions` |
| `GET /api/patients?search=` | Viewer | `usp_Patients_Search` |
| `GET /api/imports`, `/api/imports/{id}` | Viewer | `usp_ImportLogs_Search`, `usp_ImportLog_GetDetails` |
| `GET /health` | anonymous | `SELECT 1` |
| `POST /api/demo-auth/token` | anonymous, Development only | none |

In Development the OpenAPI document is at `/openapi/v1.json` and Swagger UI at
`/swagger`. Operation summaries come from the controllers' XML doc comments.

## Design decisions

- **Validation in two layers.** Data annotations reject malformed requests
  (missing fields, wrong lengths, page size over 100) with a 400 before any
  database call. Rules that need data, such as a valid status transition, a
  payer that exists, or a payment that fits the balance, are checked by the
  procedures.
- **One error contract.** The procedures raise `THROW 50400`, `50404` or
  `50409` with messages written for users. `Infrastructure/SqlErrorHandler.cs`
  turns them into RFC 9457 problem details (400, 404, 409) with the message as
  `detail`. Any other database error becomes a 500 with no detail and is logged,
  so SQL internals never reach the client.
- **Optimistic concurrency.** A claim's `rowVersion` is returned with the claim
  and must be sent back with a status change. If someone changed the claim in
  between, the procedure answers 409 and nothing is written.
- **Duplicate payments are refused.** A payment reference (remittance number)
  can be posted once; a repeat is a 409. A client that is unsure whether a post
  went through can safely send it again.
- **Secure by default.** A fallback authorization policy requires a signed-in
  user everywhere, so a new endpoint cannot be left open by mistake. Even unknown
  URLs answer 401 to anonymous callers.
- **Timestamps go out as UTC.** The database stores them in UTC, but SqlClient
  reads `datetime2` without a time zone, and serialized as is a browser would
  read "2026-12-10T19:15:52" as local time. `Infrastructure/UtcDateTimeConverter.cs`
  writes every `DateTime` with a "Z". Business dates are `DateOnly` and unaffected.
- **Least-privilege database access.** The API needs only the `claims_api`
  role: `EXECUTE` on its 15 procedures and on the claim-line table type, with no
  table access (`database/security/010_roles_and_permissions.sql`).
  `usp_Claims_Search` builds dynamic SQL, which would otherwise need `SELECT` on
  the tables, so it runs `WITH EXECUTE AS OWNER`; its header explains why that is
  safe. The API test suite passes when connected as a login that has only this
  role (see Tests).

## Running locally

Requirements: the .NET 10 SDK and a deployed database (`database/deploy.ps1`).

```powershell
cd backend/HealthcareClaims.Api
dotnet run --launch-profile http
```

Then open <http://localhost:5023/swagger>:

1. `POST /api/demo-auth/token` with `{ "userName": "pat", "role": "ClaimsBiller" }`.
2. Copy `accessToken`, select **Authorize**, and paste it.
3. Try `GET /api/claims`.

`HealthcareClaims.Api.http` has the same requests for the VS Code REST Client or
Visual Studio.

## Configuration

No secret is stored in this repository. Settings come from `appsettings.json`,
then `appsettings.Development.json`, then user secrets (Development only), then
environment variables (`Section__Key`).

| Setting | Default | Notes |
|---|---|---|
| `ConnectionStrings:HealthcareClaims` | `localhost`, database `HealthcareClaims`, Windows authentication | For SQL authentication, put the connection string in user secrets or an environment variable (below). |
| `Jwt:SigningKey` | none | Base64, at least 32 bytes. In Development, if it is not set, a random key is made at startup, so tokens stop working when the API restarts. In any other environment the API refuses to start without one. |
| `Jwt:Issuer`, `Jwt:Audience`, `Jwt:TokenLifetimeMinutes` | `HealthcareClaims.Api`, `HealthcareClaims.Client`, 60 | |
| `DemoAuth:Enabled` | `false`; `true` in `appsettings.Development.json` | The API refuses to start if this is true outside Development. |
| `Cors:AllowedOrigins` | none; `http://localhost:4200` in Development | The Angular dev server. |

Connecting to the SQL Server container with SQL authentication, without writing
the password to a file in the repository:

```powershell
cd backend/HealthcareClaims.Api
dotnet user-secrets set "ConnectionStrings:HealthcareClaims" "Server=localhost,14333;Database=HealthcareClaims;User ID=<login>;Password=<password>;Encrypt=true;TrustServerCertificate=true"
```

User secrets are stored in your user profile, outside the repository. Outside
Development, use an environment variable (`ConnectionStrings__HealthcareClaims`)
or a secret store.

Making a signing key (Windows PowerShell 5.1 or PowerShell 7):

```powershell
$bytes = New-Object byte[] 32
[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
[Convert]::ToBase64String($bytes)
```

## Tests

The tests are in `tests/api/HealthcareClaims.Api.Tests` (xUnit, `WebApplicationFactory`).
The API runs in memory with its real configuration, middleware and procedures.

| Group | What it covers | Database |
|---|---|---|
| Unit | error mapping, payer-list helper, `DateOnly` handler, UTC timestamp converter, request validation rules, token contents, startup refusals (demo sign-in outside Development, missing or short signing key) | no |
| HTTP | 401 without a token or with a forged one, 403 for the wrong role, 400 problem details for malformed requests, CORS, demo sign-in, OpenAPI document, Swagger UI | no. The connection string points at a closed port, so an accidental query would fail. |
| Database (`Category=Database`) | search paging and sorting, claim detail, create, payments (partial, full, duplicate, overpayment, closed claim), status changes (row version conflict, disallowed transition, missing denial reason), procedure messages passed through as 400/404/409, every report endpoint, lookups, patient search, import history, `/health` | a disposable database |

```powershell
# Tests that need no database
dotnet test tests/api/HealthcareClaims.Api.Tests --filter "Category!=Database"

# Everything: deploys HealthcareClaims_ApiTest (5,000 claims), runs all tests, drops it
powershell -ExecutionPolicy Bypass -File tests/api/Run-ApiTests.ps1

# Against the container, connecting as a login that has only the claims_api role
$env:SQLCMDPASSWORD = '<sa password>'
.\tests\api\Run-ApiTests.ps1 -ServerInstance 'localhost,14333' -SqlUser sa -LeastPrivilegeLogin
```

Database tests fail, rather than skip, when `HEALTHCARECLAIMS_TEST_CONNECTION`
is not set. They also refuse a database whose name does not contain `Test`,
because they change data.

Results on 2026-12-10, 95 tests (69 without a database, 26 with one):

| Run | Result |
|---|---|
| `Run-ApiTests.ps1` on Windows 11, SQL Server 2022 RTM (16.0.1000.6), Windows authentication | 95 passed |
| `Run-ApiTests.ps1 -SqlUser sa -LeastPrivilegeLogin` on Linux (the `mcr.microsoft.com/dotnet/sdk:10.0` container: Ubuntu 24.04, PowerShell 7.6, go-sqlcmd 1.11) against SQL Server 2022 CU28 in a container | 95 passed |

Earlier the same day, before the UTC converter and its 4 tests were added, 91
tests passed on Windows against both servers, with Windows authentication, as
`sa`, and with `-LeastPrivilegeLogin`.

The first least-privilege run failed 12 tests. Every failure was a permission
error from the dynamic SQL in `usp_Claims_Search`, which led to the
`EXECUTE AS OWNER` change described above.

The API was also started with `dotnet run` against the development database and
called with curl: health, 401 without a token, demo token, search, claim detail,
dashboard, denial report, OpenAPI document and Swagger UI all responded as
expected. Response times were not measured.

## Not done, and known limits

- **The demo sign-in is not authentication.** Anyone who can reach a
  Development instance can pick a role. A real deployment would get tokens from
  an identity provider (for example Microsoft Entra ID), validate them against
  its published keys instead of a shared signing key, and delete
  `DemoAuthController`.
- Tokens cannot be revoked or refreshed; they expire after 60 minutes.
- No rate limiting, API versioning or response caching.
- Only the `http` launch profile was tried. The `https` profile, HTTPS
  redirection and HSTS are configured but were not tested here.
- Changes are attributed to the token's user name (`CreatedBy`, `ModifiedBy`,
  status history). Reads are not audited. A system holding real patient data
  would also need access logging.
- A voided claim keeps its computed `BalanceAmount` (nothing was paid or written
  off), so it can appear when searching by balance. The dashboard's open-balance
  figures and denial rate, and the aging, revenue and denial reports, exclude
  voided claims. The dashboard's count by status shows them as their own row.
