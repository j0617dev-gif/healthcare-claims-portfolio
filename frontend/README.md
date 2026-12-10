# Healthcare Claims web app

The Angular front end of the portfolio demonstration: claim search and detail, new
claims, the denied-claims queue, three reports and the import history. It talks only to
the [API](../backend/README.md) and shows synthetic data only.

## Running it

Needs Node.js 24 and the API running on http://localhost:5023.

```powershell
npm ci
npx ng serve                 # http://localhost:4200; /api is forwarded to the API (proxy.conf.mjs)
npx ng build                 # production build in dist/
npx ng test --watch=false    # unit tests (Vitest)
```

The browser and accessibility tests are in [tests/e2e](../tests/e2e/); they start their
own copy of the app and the API.

## Structure

```
src/
  styles.scss            Bootstrap 5.3 (only the parts used) with an accessible colour theme
  app/
    app.ts, app.html     page frame: skip link, header, main menu, live region, focus on navigation
    app.routes.ts        routes; pages are loaded on demand
    core/                one copy for the whole app
      api.ts             every API call, typed (models.ts)
      auth.ts            demo sign-in, token in sessionStorage, interceptor, route guards
      session-warning.ts warning before the sign-in ends, with "Stay signed in"
      problem.ts         HTTP errors to user messages
      page.ts            page titles, the screen reader announcer
    shared/
      ui.ts              status badge, pager, sortable column header, error summary, alert
      forms.ts           FormErrors (how every form shows errors), money and date helpers
    features/            one folder per area: dashboard, claims, denials, reports, imports, sign-in
```

## Conventions

- **Standalone components and signals**, no NgModules and no zone.js. State lives in
  signals; templates use `@if` and `@for`.
- **The URL holds search state.** Filters, sort order and page are query parameters on the
  claim search and denials pages, so a search can be bookmarked or shared and the Back
  button works.
- **Every form uses `FormErrors`** ([shared/forms.ts](src/app/shared/forms.ts)): nothing is
  flagged while someone types; on submit, invalid fields get `aria-invalid` and a linked
  message, and an error summary takes focus. The API checks everything again; client checks
  only give faster feedback.
- **Errors from the API** go through `toProblem` ([core/problem.ts](src/app/core/problem.ts)):
  messages written by the stored procedures are shown as they are; server errors get a
  generic message.
- **Focus is managed on purpose:** to the new page's heading after navigation, to the error
  summary after a failed submit, to the outcome message after an action. Result counts and
  page changes are announced through one polite live region (`Announcer`).
- **Roles:** Viewer pages are open to both roles. Creating claims, changing status and
  posting payments need the Biller role. The UI hides those actions from viewers, and the
  API refuses them anyway.

[docs/ACCESSIBILITY.md](../docs/ACCESSIBILITY.md) explains the accessibility decisions and
what has been tested.

## Known limits

- Tested in Chromium only (Playwright). Other browsers have not been tried.
- The monthly revenue report uses `<input type="month">`. Browsers without a month picker
  show a text box instead; its hint gives the format (2026-01).
- The demo token lasts 60 minutes. The app warns five minutes before the end and can
  extend it, but if the time runs out, input not yet saved is lost.
