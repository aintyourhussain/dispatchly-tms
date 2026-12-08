# Dispatchly Arctic redesign report

The redesigned React build is served by the existing FastAPI application at `http://127.0.0.1:8000/` in Supabase development mode. The design uses the existing Dispatchly truck mark, Inter, cool gray and white surfaces, and electric blue. The workspace contained the text brief and the existing project assets.

## Design changes

The original agency shell used an indigo accent, and operations, finance, authentication and platform areas styled controls independently. Platform tools shared a single page. The new tokens and primitives standardize spacing, status labels, tables, focus and overlays. The agency shell brings the workspace selector into the left navigation and includes a top-bar switcher at narrow widths. Platform Administration has dedicated navigation for the overview, agency directory, application queue and subscriptions.

- **Agency overview.** Operational totals, permission-aware New Load, a reporting-period selector, separate dispatch and freight figures, known balances, upcoming schedules and filtered attention links.
- **Loads, carriers, brokers, fleet, drivers and POD.** Filterable registers, grouped load forms, a carrier details drawer with links to related records, semantic statuses, and shared overlays for assignments, AI import, activity, review, recovery and downloads.
- **Weekly billing, invoices, payments and reports.** Separate freight and agency fees, current-register invoice counts, carrier and status filters, payment balances, PDFs, and a clearer report and CSV workflow.
- **Team, settings and help.** Shared navigation and styling for team membership, invitations, assignments, agency and account profile, subscriptions and support.
- **Platform Administration.** Agency and subscription aggregates, a pending application view, applicant details, plan editing, payment recording, and an agency history drawer with audit events and receipts.
- **Authentication and onboarding.** Responsive sign-in, shared status and error treatments, registration, invitations, recovery and agency application views.

Dashboard and platform summaries use existing API responses. Counts based on returned rows identify their scope. The official invoice PDF comes from its server endpoint. FastAPI and Supabase enforce role and tenant authorization. SQLite, legacy cloud and the carrier API retain their existing entry points.

## Files

| Area | Files |
| --- | --- |
| Design system | `frontend/src/ArcticUI.tsx`, `frontend/src/theme.css`, `frontend/src/auth-platform.css`, `frontend/src/ops.css`, `frontend/src/finance.css`, `frontend/index.html` |
| Shells and overview | `frontend/src/Workspace.tsx`, `frontend/src/Dashboard.tsx`, `frontend/src/Platform.tsx`, `frontend/src/Auth.tsx` |
| Operations | `frontend/src/Operations.tsx`, `frontend/src/ops-core.tsx`, `frontend/src/ops-directories.tsx`, `frontend/src/ops-load-editor.tsx`, `frontend/src/ops-load-details.tsx` |
| Finance and settings | `frontend/src/FinanceUI.tsx`, `frontend/src/FinanceBilling.tsx`, `frontend/src/FinanceReports.tsx`, `frontend/src/FinanceSettings.tsx` |
| Verification and documentation | `tests/test_react_browser.py`, `docs/DESIGN_SYSTEM.md`, `docs/REACT_FEATURE_PARITY.md`, `docs/UI_REDESIGN_REPORT.md`, screenshots under `docs/arctic-previews/` |

The reusable primitives include page headers, metrics, status badges, empty states, native modal and drawer presentation, and success toasts. Shared CSS and existing controls cover inputs, selects, tables, filters, pagination, account disclosure, alerts and skeletons. See [DESIGN_SYSTEM.md](DESIGN_SYSTEM.md) for component standards and token values.

## Verification executed

| Check | Result |
| --- | --- |
| `npm.cmd --prefix frontend run build` | Passed TypeScript and the production build. Vite reported React Router module directive warnings. |
| `npm.cmd --prefix frontend run lint` | Passed. |
| `npm.cmd --prefix frontend test` | 5 of 5 Node tests passed. |
| `python -B tests/run_final_offline.py --browser` | 32 of 32 scripts passed, including backend authorization, finance, POD, carrier API and legacy Chromium coverage. |
| `python -B tests/test_react_browser.py` | Passed against the compiled UI with synthetic fixtures. Verified sign-in and onboarding, direct routing, role-based agency and platform access, load creation, mobile grants, POD verification, weekly preview, draft creation, invoice issuance, partial payment, PDF, CSV, application approval and platform receipt recording. |
| `python -B scripts/smoke_cloud.py http://127.0.0.1:8000` | Passed against the running local server. Verified the new JavaScript and CSS, readiness and protected endpoint responses. |
| Direct Chromium check on the running server | Verified the current bundle and Arctic color token. Checked sign-in layout at 1440, 1024, 768, 390 and 320px. The fixture suite checks agency layout at 1920, 1440, 1280, 1024, 768 and 390px, and platform layout at 390px. |

## Screenshots

Protected screenshots render the actual compiled React app with synthetic agency and provider data. The local sign-in screenshot came from the running FastAPI server.

| Screen | Screenshot |
| --- | --- |
| Agency overview | [Desktop](arctic-previews/react-dashboard.png) · [Tablet](arctic-previews/react-tablet.png) |
| Loads and carriers | [Loads](arctic-previews/react-loads.png) · [Carriers](arctic-previews/react-carriers.png) |
| Billing and reports | [Billing](arctic-previews/react-billing.png) · [Weekly preview](arctic-previews/react-billing-preview.png) · [Reports](arctic-previews/react-reports.png) |
| POD | [Mobile](arctic-previews/react-mobile-pod.png) |
| Platform | [Overview](arctic-previews/react-platform.png) · [Applications](arctic-previews/react-platform-applications.png) · [Application review](arctic-previews/react-platform-review.png) · [Mobile subscriptions](arctic-previews/react-mobile-platform.png) |
| Authentication | [Running local sign-in](arctic-previews/react-live-sign-in.png) · [Fixture sign-in](arctic-previews/react-sign-in.png) · [Pending approval](arctic-previews/react-onboarding.png) |

## Findings and remaining verification

The original platform amount parser matched literal characters where decimal digits were required. The frontend correction accepts the existing monetary format and bounds. The browser regression records a simulated `199.25` receipt and checks that the request contains exactly `19925` cents.

This checkout has no Git metadata. The modified-file inventory comes from the files edited during the redesign. The browser suite uses the installed Playwright package and local Chrome. The existing Python dependencies emit a TestClient deprecation notice.

Hosted acceptance still includes real Supabase sign-in and token refresh, email confirmation and recovery delivery, real invitations, AI extraction, a full POD upload and attestation cycle, invoice and subscription writes, and real account enrollment and expiry. Browser writes used fixtures. The local server used the existing development configuration. Hosted records, migrations and production deployment were outside the verification runs.

## Run locally

~~~powershell
.\START_WINDOWS.bat
~~~

Open `http://127.0.0.1:8000/`. The launcher builds React and starts FastAPI using `.env.development`. When FastAPI is already running, build the bundle and refresh the browser.

~~~powershell
npm.cmd --prefix frontend run build
~~~

To reproduce the fixture screenshots with a local Chrome install, run the build and then use the browser suite.

~~~powershell
$env:CHROMIUM_PATH = 'C:\Program Files\Google\Chrome\Application\chrome.exe'
$env:TMS_REACT_PREVIEW_DIR = 'docs/arctic-previews'
.\.venv\Scripts\python.exe -B tests/test_react_browser.py
~~~
