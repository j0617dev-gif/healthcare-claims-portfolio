# Interview walkthrough

A route through the project for a 15 to 20 minute conversation: what to show, which
files to open, and the questions it tends to raise. Every number here comes from the
other documents, which say how it was measured.

## The 30-second version

A claims system for a billing office, built end to end on the Microsoft stack: SQL Server
holds the data and every business rule in stored procedures; SSIS imports claim and
remittance files; SSRS and the web app report on aging, revenue and denials; an ASP.NET
Core API exposes the procedures to an Angular app built for WCAG 2.1 AA. It is an
independent portfolio project with synthetic data, and the documentation says what was
verified and what was not.

## Demo (about 8 minutes)

Run the database, API and web app ([README](../README.md#running-it-locally)), sign in as a
**Biller**.

1. **Dashboard.** Open balance, balance over 90 days, denial rate, claims by status. Click a
   status: it opens the claim search already filtered. *Point:* the figures come from one
   procedure, `usp_Dashboard_GetSummary`.
2. **Claim search.** Filter by payer and status, sort by balance, go to page 2, then press
   Back. *Point:* the URL holds the search, and the server sorts and pages 100,000 claims.
   [PERFORMANCE.md](PERFORMANCE.md) cases 1 to 4 and 7 show why the search builds its SQL
   from only the filters supplied.
3. **A claim.** Lines, payments, adjustments, status history. Deny it (try without a reason
   first: the error summary takes focus), appeal it, post a partial payment. The status
   becomes Partially Paid and the history shows all four steps.
4. **Concurrency.** Open the same claim in two tabs, change the status in one, then in the
   other: the second gets "changed by someone else" and a Reload button (row version).
5. **Duplicate payment.** Post the same payment reference twice: the second is refused.
6. **Keyboard and screen reader behaviour.** Tab from the address bar: the first stop is the
   skip link. Move between pages: focus lands on the new heading. Submit the new-claim form
   empty: the error summary lists each problem and links to the field.
7. **Reports.** Claim aging in the web app, then the same report as an SSRS PDF page
   ([screenshots/ssrs-claim-aging.png](../screenshots/ssrs-claim-aging.png)).
8. **Imports.** An import run with its rejected rows, each with the layer that caught it
   (SSIS data flow or database).

## Code tour (about 7 minutes)

| Topic | Open | What to say |
|---|---|---|
| Business rules in one place | [usp_Payment_Process.sql](../database/stored-procedures/usp_Payment_Process.sql) | One transaction: lock the claim row (`UPDLOCK, HOLDLOCK`), check status and balance, insert the payment and adjustment, update the running totals, set the status, write history. `PaymentReference` is unique, so a retried request cannot pay twice |
| Status rules as data | [010_reference_tables.sql](../database/schema/010_reference_tables.sql), `ClaimStatusTransitions` | Allowed moves are rows, not code; `IsManual` separates what a biller may do from what only a payment does. The web app reads the same table |
| Dynamic search done safely | [usp_Claims_Search.sql](../database/stored-procedures/usp_Claims_Search.sql) | Only the supplied filters go into the SQL, all as parameters through `sp_executesql`; the sort column is checked against a list. `EXECUTE AS OWNER` keeps the API's login at EXECUTE-only |
| Set-based instead of row-by-row | [usp_Report_ClaimAging.sql](../database/stored-procedures/usp_Report_ClaimAging.sql) and PERFORMANCE.md cases 5 and 9 | A scalar function per claim against one set-based pass: 681,528 vs 7,449 logical reads on 100,006 claims |
| Imports that can be rerun | [ETL.md](ETL.md) | Staging as text, two validation layers, every rejected row logged with a reason, a file already loaded is skipped, a forced reload cannot duplicate rows |
| Accessible reports | [REPORTING.md](REPORTING.md#accessibility) | Real table headers, document map, no information in colour alone |
| A thin API | [ClaimsController.cs](../backend/HealthcareClaims.Api/Controllers/ClaimsController.cs), [SqlErrorHandler.cs](../backend/HealthcareClaims.Api/Infrastructure/SqlErrorHandler.cs) | No SQL text in C#. `THROW 50400/50404/50409` becomes 400/404/409 problem details carrying the procedure's message; anything else is a 500 with no details |
| Least privilege | [010_roles_and_permissions.sql](../database/security/010_roles_and_permissions.sql) | The API's role has EXECUTE on 15 procedures and no table access; the API tests pass under such a login |
| Forms that work for everyone | [shared/forms.ts](../frontend/src/app/shared/forms.ts), [new-claim.html](../frontend/src/app/features/claims/new-claim.html) | Labels, hints and errors linked with `aria-describedby`; `aria-invalid`; error summary with focus |
| Tests and CI | [tests/](../tests/), [azure-pipelines.yml](../azure-pipelines.yml) | Smoke tests in T-SQL, xUnit through `WebApplicationFactory`, Playwright with axe-core; each suite gets a throwaway database |

## Questions you are likely to get

**Why put the logic in stored procedures instead of C#?**
Three callers share it: the API, the imports and the reports. In procedures it runs inside the
transaction, next to the data, once. The trade-off is testability and tooling: T-SQL is harder
to unit test, which is why the smoke tests and API tests exercise the procedures directly. In a
team whose domain logic lives in .NET I would put it there and keep the procedures for
set-based reporting.

**Why Dapper and not Entity Framework?**
The API only calls procedures and maps their results. There is no change tracking or query
generation for EF to add, and Dapper keeps the mapping visible.

**How do you stop a payment being posted twice?**
The payment reference is unique in the database, and the procedure returns 409 for a repeat.
A client that timed out can resend safely.

**What happens if two people work the same claim?**
Two kinds of protection. Posting payments locks the claim row for the transaction, so balance
checks cannot interleave. Status changes use the row version the page loaded: if it no longer
matches, nothing is written and the user is told to reload.

**How would this scale?**
The measurements are on 100,006 claims on one machine, so I would not extrapolate them. What
I would do: keep the search's index strategy and measure with production-like data; move
reporting to a readable secondary or a reporting database; put the API behind a load balancer
(it is stateless); add caching only where measurements show a need.

**How do you know it is accessible?**
I can say exactly how far it is checked: axe-core finds no WCAG 2.1 A/AA violations on 15 page
states at two widths, keyboard and focus behaviour is tested automatically, and I reviewed
each page. Screen reader, zoom and contrast-theme testing have not been done yet, and one
criterion is only partly met: there is no confirmation step before posting a payment (3.3.4). [ACCESSIBILITY.md](ACCESSIBILITY.md) has
the matrix and the manual test plan.

**What would you do next?**
A confirmation step for payments, the manual screen reader pass,
running the pipeline on Azure DevOps, deploying the reports to a report server, and a real
identity provider instead of the demo sign-in.

## Things that went wrong, and what they taught

Real problems found while building this, each fixed and covered by a test or a check:

- **Dynamic SQL and permissions.** The first run of the API tests under a least-privilege login
  failed 12 tests: dynamic SQL in the search procedure breaks ownership chaining, so it needed
  table SELECT. Fixed with `EXECUTE AS OWNER` rather than granting table access.
- **A package that validates but fails at run time.** An SSIS package passed validation yet
  failed in 7 of 8 runs because of how a Union All input was wired. Since then every build is
  followed by repeated real runs ([ETL.md](ETL.md#lessons-learned)).
- **Times shifted by six hours.** The database stores UTC, but SqlClient reads `datetime2`
  without a time zone, so the JSON had no "Z" and the browser treated it as local time. Found
  by looking at an import run that seemed to start in the future.
- **Radio buttons without a group.** Angular's `formControlName` does not set the `name`
  attribute, so each radio was its own Tab stop and arrow keys did nothing. axe did not catch
  it; a keyboard test did.
- **Focus skipping the skip link.** On the first page load the app moved focus to the heading,
  past the skip link. Also found by a keyboard test.
- **A time limit with no warning.** Filling in the WCAG matrix one criterion at a time showed
  that 2.2.1 was not met: the sign-in simply ran out and unsaved work was lost. The app now
  warns five minutes before, with one button to extend, and two browser tests cover it.
- **A CI step that would have failed.** Microsoft's Ubuntu 24.04 package feed has no `sqlcmd`
  package. Running the pipeline's steps in a Linux container before relying on them found it.

## What is not claimed

No production use, no real data, no load testing, no screen reader testing, no SSRS report
server or Visual Studio designer, and the pipeline has not run on Azure DevOps. Each document
has a section saying what was and was not verified.
