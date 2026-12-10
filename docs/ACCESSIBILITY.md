# Accessibility

The web app is built to meet **WCAG 2.1 level AA**. The Revised Section 508
Standards adopt WCAG 2.0 level AA for web content, and WCAG 2.1 AA includes every
WCAG 2.0 AA criterion.

**What has and has not been verified (December 10, 2026):**

| Check | Done? | Result |
|---|---|---|
| axe-core (WCAG 2.0/2.1 A and AA rules) on 15 page states, at 1280 px and at 320 px wide | Yes, automated, on every pipeline run | No violations |
| No horizontal page scrolling at 320 CSS px (WCAG 1.4.10) on the same 15 page states | Yes, automated | Passes |
| Keyboard and focus behaviour (6 Playwright tests, listed below) | Yes, automated | Passes |
| Developer review of every page in screenshots at 1280 px and 390 px | Yes, by hand | Issues found were fixed (see "Problems found") |
| Screen readers: JAWS, NVDA, VoiceOver, Narrator | **No** | Not tested |
| Browser zoom at 200% and 400%, text spacing (1.4.12) | **No** | Not tested |
| Windows contrast themes (forced colours) | **No** | CSS written for it, not tested |
| Browsers other than Chromium; mobile devices | **No** | Not tested |
| Testing with people who use assistive technology | **No** | Not done |

So: **this app does not claim full WCAG 2.1 AA conformance.** Automated tools catch only
some kinds of problem; the manual checks below are needed before such a claim could
be made, and one criterion is known to be only partly met (3.3.4 in the matrix).

The SSRS reports have their own page: [REPORTING.md, Accessibility](REPORTING.md#accessibility).

## How the automated checks work

The tests are in [tests/e2e/tests/](../tests/e2e/tests/) and run against a throwaway
database ([Run-E2eTests.ps1](../tests/e2e/Run-E2eTests.ps1)). The pipeline runs them on
every push and pull request and fails if any of them fails.

- **[accessibility.spec.ts](../tests/e2e/tests/accessibility.spec.ts)** opens each page
  state, waits for its data, then runs axe-core with the tags `wcag2a`, `wcag2aa`,
  `wcag21a` and `wcag21aa`. The 15 states: sign in, dashboard, claim search, claim
  detail with the biller forms, new claim, new claim with its error summary, denied
  claims, the three reports, import history, one import run, the session-ending
  warning, "not allowed" and "page not found". Each is checked at 1280 px and again at 320 px, where the test also
  fails if the page is wider than the window.
- **[keyboard.spec.ts](../tests/e2e/tests/keyboard.spec.ts)**:
  1. sign in with the keyboard alone (Tab, Space, arrow keys, Enter);
  2. the skip link is the first Tab stop, becomes visible, and moves focus to the main content;
  3. links, buttons and form fields show a focus outline of at least 2 px;
  4. after moving to another page, focus is on the new page's heading, the title has
     changed and the menu marks the current page with `aria-current`;
  5. on a failed submit the error summary takes focus, and its links move focus to the field;
  6. sortable column headers are buttons and report the order with `aria-sort`.
- **[workflows.spec.ts](../tests/e2e/tests/workflows.spec.ts)** checks, among other
  things, that the outcome of each biller action receives focus, and two things about
  the session time limit: the warning appears, stays in view when the page is
  scrolled, and its button is reached and pressed with the keyboard, which extends
  the session; and when the time runs out the user is taken to sign in with an
  explanation.

## Design decisions

**Structure.** Each page has one `h1` and headings in order, a `header`, a `nav`
labelled "Main", a `main` and a `footer`. Groups of fields are `fieldset`s with a
`legend` (a service line is "Line 1", "Line 2", ...). Key/value facts are `dl` lists.

**Single-page navigation.** Moving to a new page in an Angular app does not reload
anything, so a screen reader would announce nothing. After each navigation to a
different page the app moves focus to the new `h1` (made focusable with
`tabindex="-1"`) and sets the document title to "Page | Healthcare Claims (demo)".
On the very first page it does not, so the skip link stays the first Tab stop. A
query-string change on the same page (next page of results, a new sort order) keeps
focus where it is and announces the result count through a polite live region
instead.

**Forms.** Every field has a visible `label`. Hints sit between the label and the
field and are linked with `aria-describedby`. Errors are shown only after the first
submit, so nobody is interrupted while typing. On submit:

- each invalid field gets `aria-invalid="true"`, a message linked with
  `aria-describedby`, and a red 2 px border (the style is driven by `aria-invalid`
  itself, so what is seen and what is announced cannot disagree);
- an error summary at the top lists every problem as a link and receives focus.

Validation errors from the API (HTTP 400) are mapped into the same summary. Business
rule errors from the stored procedures (for example "A payment with this reference
has already been posted.") are shown in an alert as written, because they are written for
users.

**Outcomes and status messages.** After a status change or a payment the success
message receives focus, so it is read out and the user knows where they are.
Loading text uses `role="status"`; result counts and page changes go to one polite
live region.

**Tables.** Every data table has a `caption` and `th` with `scope`. Sortable columns
use a real `button` inside the `th`, which carries `aria-sort`. Wide tables scroll
inside a region that is labelled by the caption and can take focus, so keyboard users
can scroll it (WCAG allows two-dimensional scrolling for data tables under 1.4.10).

**Session time limit.** The demo sign-in lasts 60 minutes. Five minutes before it ends,
a warning appears at the top of the main content: "Your session ends at 3:36 PM.
Changes you have not saved will be lost." with a **Stay signed in** button, which
gets a new sign-in that lasts 60 minutes from then, as often as needed. The warning uses
`role="alert"`, so a screen reader reads it once when it appears without moving focus
away from the user's work; it is the first Tab stop in the main content and stays in
view while the page scrolls. After the button is pressed focus goes to the main
content and "You are signed in until …" is announced. If the time runs out anyway,
the user is signed out and the sign-in page says why and returns them to the same
page afterwards. Unsaved form input is lost in that case.

**Colour.** Status is never shown by colour alone: each badge contains the status
name. Links in running text are underlined. Errors are text, with the border colour as
an extra cue.

**Focus.** A 3 px solid outline on every focused link, button and field: blue on the
page, yellow in the dark header. Bootstrap's own focus style for buttons and fields is
a faint glow, so the app's outline overrides it.

**Other.** `lang="en"` on the page. Apart from the session limit, no time-based content, motion or flashing; when the
operating system asks for reduced motion, Bootstrap's transitions are turned off.
Decorative characters (the sort arrows, the "←" in back links) are `aria-hidden`.
Times are labelled "UTC" wherever they appear.

### Contrast

Computed with the WCAG relative luminance formula from the colours in
[styles.scss](../frontend/src/styles.scss). axe-core's `color-contrast` rule also
checks the rendered text on every tested page.

| Pair | Ratio | Needs |
|---|---:|---:|
| Body text #212529 on the page background #f4f6f9 | 14.25 | 4.5 |
| Links and buttons #1f5cae on white | 6.56 | 4.5 |
| Links #1f5cae on the page background | 6.06 | 4.5 |
| Hints #5c636a on white / on the page background | 6.09 / 5.63 | 4.5 |
| Field errors #b02a37 on white / on the page background | 6.50 / 6.00 | 4.5 |
| Error summary links #1f5cae on the alert background #efd4d7 | 4.71 | 4.5 |
| White text on the header #0c2f63 | 13.11 | 4.5 |
| Demo tag #c9d8f0 on the header | 9.09 | 4.5 |
| Footer text #212529 on #e9edf3 | 13.13 | 4.5 |
| Status badges (text on badge background): Submitted 7.09, In Review 7.83, Denied 6.34, Appealed 6.10, Partially Paid 5.64, Paid 5.76, Voided 7.64 | ≥ 5.64 | 4.5 |
| Field and checkbox borders #8a939b on white | 3.12 | 3 (1.4.11) |
| Focus outline #1f5cae on the page / on white | 6.06 / 6.56 | 3 (1.4.11) |
| Focus outline #ffd43b on the header | 9.19 | 3 (1.4.11) |
| Invalid-field border #b02a37 on white | 6.50 | 3 (1.4.11) |
| Session warning text #664d03 on #fff3cd | 7.21 | 4.5 |
| "Stay signed in": white on #212529; the button on the warning background | 15.43; 13.92 | 4.5; 3 (1.4.11) |

Bootstrap's default field border (#dee2e6, 1.3:1 on white) is replaced for this reason.

## Problems found and fixed

Found while reviewing the pages and writing the tests:

| Problem | WCAG | Fix |
|---|---|---|
| Radio buttons had no `name`, so each was its own Tab stop and arrow keys did not move between them | 2.1.1, 4.1.2 | `name` on every radio group; the keyboard test now chooses a role with the arrow keys |
| On the first page load focus jumped to the `h1`, skipping the skip link | 2.4.1, 2.4.3 | Focus moves only after a navigation, never on the first page |
| Buttons and fields lost the focus outline to Bootstrap's more specific `outline: 0` | 2.4.7 | The outline rule names `.btn`, `.form-control`, `.form-select`, `.form-check-input` |
| Visually hidden text in table cells widened the whole page on a phone | 1.4.10 | `position: relative` on the table's scroll region |
| A `br` directly inside a `dl` (axe `definition-list`) | 1.3.1 | Each term and definition wrapped in a `div` |
| The error summary was named with `aria-labelledby` but had no role, so the name could be ignored | 4.1.2 | `role="group"` |
| Fields in error had no visual change apart from the message | 1.4.1 (extra cue) | Border driven by `aria-invalid` |
| Times labelled UTC were shown shifted by the browser's offset (the API sent them without a time zone) | 1.3.1 (correct information) | The API now sends every timestamp with "Z" |
| The sign-in session ended without warning and could not be extended | 2.2.1 | A warning five minutes before the end, with a button that extends the session |

## WCAG 2.1 A and AA matrix

**Status** says how far each criterion is met. **Verified by** says how that is known:

- *Automated*: an axe-core rule or a Playwright test checks it on every pipeline run;
- *Review*: the developer checked it by reading the code or looking at the pages;
- *Not tested*: built with the criterion in mind, but nobody has checked it.

| # | Criterion | Level | How the app addresses it | Verified by | Status |
|---|---|---|---|---|---|
| 1.1.1 | Non-text Content | A | No informative images; decorative arrows are `aria-hidden` | Automated (axe), Review | Met |
| 1.2.1–1.2.3 | Audio and video (prerecorded) | A | No audio or video | — | Not applicable |
| 1.3.1 | Info and Relationships | A | Headings, landmarks, lists, `fieldset`/`legend`, table captions and header scopes, labels | Automated (axe, partly), Review | Met |
| 1.3.2 | Meaningful Sequence | A | Source order matches visual order; no CSS reordering | Review | Met |
| 1.3.3 | Sensory Characteristics | A | Instructions name fields, not shapes or positions | Review | Met |
| 1.4.1 | Use of Color | A | Status badges carry text; links in text underlined; errors in text | Automated (axe `link-in-text-block`), Review | Met |
| 1.4.2 | Audio Control | A | No audio | — | Not applicable |
| 2.1.1 | Keyboard | A | Native links, buttons and fields only; no custom widgets | Automated (keyboard tests cover sign-in, skip link, error summary, sorting); Review | Met for the paths tested; not every workflow has been done by keyboard alone |
| 2.1.2 | No Keyboard Trap | A | No dialogs, embedded content or custom focus handling that holds focus | Review | Met (not tested end to end) |
| 2.1.4 | Character Key Shortcuts | A | No keyboard shortcuts | — | Not applicable |
| 2.2.1 | Timing Adjustable | A | The demo sign-in lasts 60 minutes. Five minutes before the end a warning (`role="alert"`) gives the end time and a "Stay signed in" button that renews the sign-in for 60 minutes from then, any number of times. When the time runs out the user is sent to sign in, with a message and a return link; unsaved form input is lost then | Automated (two Playwright tests: extend with the keyboard; time running out) | Met (the warning has not been checked with a screen reader) |
| 2.2.2 | Pause, Stop, Hide | A | No moving, blinking or auto-updating content | Review | Met |
| 2.3.1 | Three Flashes | A | No flashing content | Review | Met |
| 2.4.1 | Bypass Blocks | A | Skip link; landmarks | Automated (keyboard test), axe `region`/`landmark-*` | Met |
| 2.4.2 | Page Titled | A | "Page \| Healthcare Claims (demo)"; claim pages include the claim number | Automated (axe `document-title`, keyboard test 4) | Met |
| 2.4.3 | Focus Order | A | DOM order; focus moved to the new heading, the error summary or the outcome message | Automated (keyboard tests 2, 4, 5; workflow test) | Met |
| 2.4.4 | Link Purpose (In Context) | A | Link text names the destination; the dashboard's status links add hidden text ("Denied: list these claims") | Automated (axe `link-name`, partly), Review | Met |
| 2.5.1 | Pointer Gestures | A | No path or multipoint gestures | — | Not applicable |
| 2.5.2 | Pointer Cancellation | A | Native controls act on release | Review | Met |
| 2.5.3 | Label in Name | A | Accessible names start with the visible label | Automated (axe `label-content-name-mismatch` is experimental and not run), Review | Met |
| 2.5.4 | Motion Actuation | A | No motion input | — | Not applicable |
| 3.1.1 | Language of Page | A | `<html lang="en">` | Automated (axe `html-has-lang`) | Met |
| 3.2.1 | On Focus | A | Nothing changes on focus | Review | Met |
| 3.2.2 | On Input | A | Filters apply on "Search" or "Run report". Two inputs update the page without a submit: choosing a patient fills in their payer, and the payer list on the denial report switches the reasons table to that payer (announced). Neither changes context | Review | Met |
| 3.3.1 | Error Identification | A | Message per field, `aria-invalid`, error summary | Automated (keyboard test 5, workflow test) | Met |
| 3.3.2 | Labels or Instructions | A | Visible labels, hints with formats ("like 99213", "like E11.9"), "All fields are required unless marked optional" | Automated (axe `label`), Review | Met |
| 4.1.1 | Parsing | A | Angular renders the DOM; ids are unique (the error summary makes its own) | Review (obsolete in WCAG 2.2) | Met |
| 4.1.2 | Name, Role, Value | A | Native elements; `aria-sort`, `aria-current`, `aria-invalid`; named radio groups | Automated (axe), keyboard test 1 | Met |
| 1.2.4–1.2.5 | Captions (live), audio description | AA | No audio or video | — | Not applicable |
| 1.3.4 | Orientation | AA | No orientation lock; layout reflows | Review (portrait screenshots only) | Met (landscape on a phone not tested) |
| 1.3.5 | Identify Input Purpose | AA | `autocomplete="name"` on the sign-in name; the other fields describe claims, not the user | Review | Met |
| 1.4.3 | Contrast (Minimum) | AA | Table above | Automated (axe `color-contrast`), computed ratios | Met |
| 1.4.4 | Resize Text | AA | Sizes in rem; layout wraps | **Not tested** (zoom to 200% not tried) | Expected to be met |
| 1.4.5 | Images of Text | AA | None | Review | Met |
| 1.4.10 | Reflow | AA | Responsive layout; wide tables scroll in their own region | Automated (320 px test on 15 page states) | Met |
| 1.4.11 | Non-text Contrast | AA | Field borders 3.1:1, focus outlines ≥ 6:1 | Computed ratios, Review | Met |
| 1.4.12 | Text Spacing | AA | No fixed heights on text | **Not tested** | Expected to be met |
| 1.4.13 | Content on Hover or Focus | AA | No tooltips or pop-ups | — | Not applicable |
| 2.4.5 | Multiple Ways | AA | Main menu, dashboard links, claim search | Review | Met |
| 2.4.6 | Headings and Labels | AA | Headings and labels describe their content | Review | Met |
| 2.4.7 | Focus Visible | AA | 3 px outline everywhere | Automated (keyboard test 3) | Met |
| 3.1.2 | Language of Parts | AA | All content is English | — | Not applicable |
| 3.2.3 | Consistent Navigation | AA | Same header and menu on every page | Review | Met |
| 3.2.4 | Consistent Identification | AA | Shared components: pager, error summary, status badge, report menu | Review | Met |
| 3.3.3 | Error Suggestion | AA | Messages say how to fix the value ("must be 5 letters or digits, like 99213") | Review | Met |
| 3.3.4 | Error Prevention (Legal, Financial, Data) | AA | Payments are checked before they are saved (format, not more than the balance, reference not used before) and the result is shown, but **there is no review step before saving and no way to reverse a payment in the app** | Review | **Partly met.** A confirmation step before posting would close the gap |
| 4.1.3 | Status Messages | AA | Polite live region for result counts and page changes; `role="status"` for loading; `role="alert"` for errors from the server | Review | Met (not checked with a screen reader) |

## Manual testing still to do

These checks need a person. None of them has been performed. Record the date,
browser and result for each when they are.

**Keyboard only** (unplug the mouse):

1. From the address bar, press Tab: the first stop is "Skip to main content". Press
   Enter: the next Tab goes into the page content.
2. Sign in, then visit every menu item. On each page: the focus outline is always
   visible; Tab order follows the reading order; nothing is reachable only by mouse.
3. Create a claim with two service lines, remove one, add it back, submit with a
   mistake, fix it from the error summary, and submit. Then deny the claim, appeal it
   and post a payment.
4. Run each report with different options; use Previous and Next on the claim list.

**Screen readers.** For each pairing: JAWS with Chrome or Edge, NVDA with Firefox or
Chrome, VoiceOver with Safari (macOS), Narrator with Edge.

1. Read the dashboard with the heading list (H) and the landmark list (D or R).
2. Move to another page from the menu: the new page's heading is read.
3. Search for claims: the result count is announced; sort a column: the new order is
   announced with the header; go to the next page: the page change is announced.
4. Submit the new-claim form empty: "There is a problem" and the list are read; each
   link moves to its field, and the field reads its label, hint, error and invalid state.
5. Post a payment: the outcome is read.
6. In the reports, navigate the tables by cell (Ctrl+Alt+arrows in JAWS and NVDA):
   column and row headers are read with each value.
7. Let the session warning appear (wait 55 minutes after signing in, or in the
   browser's developer tools set `expiresAtUtc` in the session storage entry
   `healthcare-claims.session` to a few minutes from now and reload): the warning is
   read once; "Stay signed in" is announced as a button; after pressing it, "You are
   signed in until …" is read.

**Zoom and spacing.** Browser zoom at 200% and 400% on a 1280 px window: nothing is
cut off and only data tables scroll sideways. Apply the WCAG text-spacing values
(line height 1.5, paragraph spacing 2, letter spacing 0.12, word spacing 0.16) with a
bookmarklet or user style: no text overlaps or disappears.

**Windows contrast themes.** Turn on a contrast theme (Settings > Accessibility >
Contrast themes): status badges, focus outlines, field borders and the header remain
visible.

| Check | Date | Browser / AT | Result |
|---|---|---|---|
| Keyboard only | — | — | Not yet performed |
| JAWS | — | — | Not yet performed |
| NVDA | — | — | Not yet performed |
| VoiceOver | — | — | Not yet performed |
| Zoom 200% / 400% | — | — | Not yet performed |
| Text spacing | — | — | Not yet performed |
| Contrast themes | — | — | Not yet performed |
