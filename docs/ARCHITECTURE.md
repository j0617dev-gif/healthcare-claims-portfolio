# Architecture

How the pieces fit together, where each rule lives, and why. All data is synthetic;
this is an independently developed portfolio demonstration.

## The pieces

```mermaid
flowchart LR
    user([Browser user]) --> web["Angular app<br/>frontend/"]
    web -- "JSON over HTTPS<br/>bearer token" --> api["ASP.NET Core API<br/>backend/"]
    api -- "Dapper:<br/>stored procedures only" --> db[("SQL Server 2022<br/>HealthcareClaims")]
    csv[/"CSV files<br/>claims, payments"/] --> ssis["SSIS packages<br/>etl/"]
    ssis -- "staging tables,<br/>then import procedures" --> db
    ssrs["SSRS reports<br/>reporting/"] -- "report procedures" --> db
    analyst([Report user]) --> ssrs
```

| Piece | Responsible for | Not responsible for |
|---|---|---|
| **Database** ([database/](../database/)) | Every business rule: which status changes are allowed, payment and balance rules, import validation, reporting logic. Transactions and locking. | Presentation, authentication |
| **API** ([backend/](../backend/)) | Authentication and roles, request shape validation, mapping procedure errors to HTTP status codes, the OpenAPI document | Business rules (it has no SQL text) |
| **Web app** ([frontend/](../frontend/)) | Accessible pages and forms, quick client-side checks so people get feedback before a round trip | Being the authority: the API and database check everything again |
| **SSIS** ([etl/](../etl/)) | Reading files, data-flow checks (unknown codes, missing fields), loading staging tables, logging the run | Applying rows to the claim tables (the import procedures do that) |
| **SSRS** ([reporting/](../reporting/)) | Paginated, printable, exportable reports | Calculations (the report procedures do them) |

### Why the business rules live in stored procedures

The same rules serve three callers: the API, the SSIS imports and the SSRS reports.
Putting them in procedures means one implementation, inside the transaction that
needs them, next to the data. The cost is that the rules are in T-SQL rather than
C#, which is harder to unit test; the database smoke tests and the API tests cover
them through the procedures instead. For a team whose business logic already lives
in .NET, an ORM with domain classes would be the more natural choice.

The API uses Dapper rather than Entity Framework because it only maps procedure
results to records: there is no change tracking or query generation to benefit from.

## Data model

```mermaid
erDiagram
    InsurancePayers ||--o{ Patients : "primary payer of"
    InsurancePayers ||--o{ Claims : "billed to"
    Patients ||--o{ Claims : has
    Providers ||--o{ Claims : renders
    ClaimStatuses ||--o{ Claims : "current status"
    Claims ||--|{ ClaimDetails : "service lines"
    Claims ||--o{ Payments : receives
    Claims ||--o{ Adjustments : receives
    Payments |o--o{ Adjustments : "same remittance"
    AdjustmentReasonCodes ||--o{ Adjustments : explains
    AdjustmentReasonCodes |o--o{ Claims : "denial reason"
    Claims ||--o{ ClaimStatusHistory : "audit trail"
    ClaimStatuses ||--o{ ClaimStatusTransitions : "allowed moves"
    ImportLogs ||--o{ ImportErrors : "rejected rows"
    ImportLogs |o--o{ Claims : "loaded by"
    ImportLogs |o--o{ Payments : "loaded by"

    Claims {
        int ClaimId PK
        varchar ClaimNumber UK
        int PatientId FK
        int ProviderId FK
        int PayerId FK
        varchar StatusCode FK
        decimal TotalCharge
        decimal PaidAmount
        decimal AdjustmentAmount
        decimal BalanceAmount "computed, persisted"
        varchar DenialReasonCode FK
        rowversion RowVer
    }
    ClaimDetails {
        int ClaimId FK
        smallint LineNumber
        varchar ProcedureCode "CPT/HCPCS"
        varchar DiagnosisCode "ICD-10-CM"
        decimal ChargeAmount
    }
    Payments {
        int PaymentId PK
        varchar PaymentReference UK
        date PaymentDate
        decimal Amount
        varchar PaymentSource "Payer or Patient"
    }
    ClaimStatusTransitions {
        varchar FromStatusCode PK
        varchar ToStatusCode PK
        bit IsManual
    }
```

Column-level detail is in [database/schema/](../database/schema/). Points worth knowing:

- **Running totals on the claim.** `PaidAmount` and `AdjustmentAmount` are kept on
  `Claims` by the procedures that post payments, and `BalanceAmount` is a persisted
  computed column. Lists and reports read one row per claim instead of summing
  payments every time. The smoke tests check that the totals still equal the sums.
- **Status rules are data.** `ClaimStatusTransitions` lists every allowed move.
  `IsManual = 1` marks the ones a biller may make by hand (for example Denied to
  Appealed); the others happen only as a side effect of posting a payment. The web
  app reads the same table to offer only the allowed choices.
- **Every status change is recorded** in `ClaimStatusHistory`, with who and when.
- **Constraints back up the procedures.** For example `CK_Claims_NoOverpayment`
  (paid plus adjusted never exceeds the charge) and the unique `PaymentReference`.
- **Staging is separate.** Imports land in the `stg` schema as text, exactly as read,
  so a bad value can be reported with its row instead of failing the load. Typed
  views (`stg.ClaimLinesTyped`, `stg.PaymentLinesTyped`) convert with `TRY_CONVERT`.

## Two flows in detail

### Posting a payment

```mermaid
sequenceDiagram
    participant B as Biller (browser)
    participant A as API
    participant P as usp_Payment_Process
    B->>A: POST /api/claims/42/payments
    A->>A: token valid? role Biller? request shape valid?
    A->>P: EXEC with parameters (Dapper)
    P->>P: begin transaction, read the claim WITH (UPDLOCK, HOLDLOCK)
    alt claim closed, reference used, or amount over balance
        P-->>A: THROW 50409 / 50400 with a message for the user
        A-->>B: 409 / 400 problem details with that message
    else valid
        P->>P: insert payment (and adjustment), update totals, set status, write history
        P-->>A: commit, return the new totals and status
        A-->>B: 200 with the new totals
    end
```

`UPDLOCK, HOLDLOCK` on the claim row makes two simultaneous postings to one claim
wait for each other, so both cannot pass the balance check. Posting the same
`PaymentReference` twice returns 409 instead of a duplicate payment, so a retried
request is harmless.

**Simplification: overpayments are refused.** Real remittances sometimes pay more than
the balance, and a real system records a credit balance and a refund workflow. Here a
payment or adjustment that would take the balance below zero is rejected with a
message, which keeps the model small.

### Changing a claim's status

The claim page sends the `RowVersion` it loaded. `usp_Claim_UpdateStatus` updates
only if the row still has that version; otherwise someone else changed the claim in
the meantime, the procedure returns 409, and the page offers "Reload the claim".
This is optimistic concurrency: no locks are held while someone reads the page.

## Errors

One contract from the procedures to the browser:

| Procedure | API | Web app |
|---|---|---|
| `THROW 50400, 'message'` | 400 problem details, `detail` = message | Shows the message |
| `THROW 50404` | 404 | Shows the message |
| `THROW 50409` | 409 | Shows the message; on a status change, offers a reload |
| Any other SQL error | 500, logged, no details sent | "Something went wrong on the server" |
| Request fails data-annotation validation | 400 with `errors` per field | Field errors in the error summary |

Messages from the procedures are written for end users, which is why they are passed
through. Nothing else from an exception reaches the client.

## Security

- **Authentication:** JWT bearer tokens. In this demo, `POST /api/demo-auth/token`
  issues one for any name and role, and only in the Development environment; the API
  refuses to start in Production with it switched on. A real deployment would use an
  identity provider (for example Microsoft Entra ID) and this endpoint would go away.
- **Authorization:** two roles. `ClaimsViewer` reads; `ClaimsBiller` also creates claims,
  changes status and posts payments. Every endpoint names the role it needs; anything
  that does not, including unknown URLs, still requires a signed-in user (fallback
  policy).
- **Least privilege in the database:** the API's login belongs to the `claims_api`
  role, which can EXECUTE the API's procedures and nothing else: no table access.
  The API tests run in CI under such a login. `usp_Claims_Search` builds dynamic SQL
  (for its optional filters), which breaks ownership chaining, so it runs
  `WITH EXECUTE AS OWNER`; its SQL is parameterized and its sort column is checked
  against a list. Reports use a separate `claims_reporting` role.
- **Secrets:** no connection strings with passwords or signing keys in the repository.
  Locally they live in .NET user secrets; CI generates a throwaway SQL password per run.
- **The browser** keeps the token in `sessionStorage` (cleared when the tab closes, not
  sent automatically like a cookie). The app never renders HTML from data, which is
  what would let injected script read it.

## Time

Timestamps are stored in UTC (`SYSUTCDATETIME()`), sent by the API with a "Z", and
shown labelled "UTC". Business dates (service, payment, submitted) are dates without a
time (`date` in SQL Server, `DateOnly` in C#, `yyyy-MM-dd` strings in the browser), so
no time zone can shift them by a day.

## Deliberately left out

To keep the project small enough to explain in an interview:

- No refresh tokens or sign-out on the server. Five minutes before the 60-minute
  token ends, the app offers "Stay signed in", which repeats the demo sign-in for a new
  token (with a real identity provider this would be a token refresh); see
  [ACCESSIBILITY.md](ACCESSIBILITY.md), criterion 2.2.1.
- No credit balances or refunds (above), no claim editing after creation, no
  attachments, no EDI 837/835 formats: imports are simple CSV files.
- Voided claims keep the balance they had. Open-balance figures, the denial rate and
  the reports leave them out.
- One database for transactions and reporting. At larger scale the reports would
  read from a replica or a separate reporting database.
- No caching layer, message queue or microservices: nothing here needs them.
