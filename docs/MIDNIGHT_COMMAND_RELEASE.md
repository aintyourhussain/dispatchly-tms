# Dispatchly TMS · Midnight Command

The feature branch redesigns the hosted React workspace. The FastAPI service still hosts the React build, the legacy hosted workspace at `/legacy/`, and the separate SQLite interface in local mode. The Supabase cloud schema, RLS policies, JWT handling, and Android contracts were reviewed against the code and migration files. The rollout adds one read-only reporting RPC and two React routes. [Approved design](https://www.figma.com/design/If397plJva4a8cCorBuMMG?node-id=1-41)

## Design and feature parity

The shared CSS tokens live in [theme.css](../frontend/src/theme.css). The existing React components provide headings, metrics, status badges, dialogs, drawers, tables, form controls, empty states, loading states, feedback and pagination. The typography uses the installed Inter Variable font.

| Area | Implementation and verification |
| --- | --- |
| Workspace | Role-aware, collapsible navigation, agency switching, account menu, shipment search and a document-alert shortcut. Existing URLs remain valid. Browser fixtures cover direct routes, smaller viewports, switching agencies, access restrictions and sign-out. Search covers the authorized shipment list returned by the API. |
| Command center | Agency totals, freight delivered in the current Monday-based UTC week, upcoming stops, operational exceptions, document links and a trip monitor. Active trucks are counted as registered active equipment. Availability for dispatch and on-time percentage require additional data. |
| Dispatch board | Live records in Unassigned, Assigned, Picked up, In transit and Delivered lanes. The existing backend validates and stores assignment and status changes. The schema supports Picked up and has no separate arrival-at-pickup milestone. Canceled records remain searchable in the queue. |
| Shipments | Filters, sort and pagination, manual entry, AI import, editing, assignments, details, broker and equipment records, activities, POD and saved rate confirmation downloads. The current cloud contract stores one origin, one destination and scheduled dates. |
| Fleet and carriers | Shared carrier directory and profile drawer, truck and driver records, pricing terms and mobile access grants. Trailer records, insurance expiration tracking and utilization require supporting data. |
| Live map | Truck and shipment selection, status filters, milestones and retry. The approved illustrations are bundled locally and labeled. Live GPS, timestamp, truck routing, restrictions and ETA require a configured source. |
| Documents | POD queue, file preview, upload, review, rejection and recovery. Saved rate confirmations are available in shipment details. A combined register for rate confirmations, bills of lading and insurance requires additional metadata and supported storage workflows. |
| Settlements | Existing preview, draft, issuance, payment recording, invoice PDF, history and void workflows have Midnight styling. The ledger summarizes the current invoice register. Carrier payouts, deductions and separate settlement statements require approved financial workflows and provider confirmation. |
| Reports | The operations report charts delivered freight and shipment volume by scheduled delivery date, with date and carrier filters and carrier-level POD counts. The billing report and existing agency-wide CSV retain their invoice-period definitions. Actual on-time delivery, equipment utilization and deadhead require additional telemetry or timestamps. |
| Settings and authentication | Existing company name, team, permissions, invitations, subscription, sign-in, signup and recovery controls use the new theme. Session expiry and account verification continue through the existing Supabase flow. Additional workspace preferences and integrations need persisted settings support. |

The app omits illustrative Figma figures and simulated service indicators. Functional controls, accessible status labels, and complete existing forms take precedence where the reference shows placeholders. The dispatch board uses explicit assignment and status commands.

## API compatibility

| Contract | Verified scope |
| --- | --- |
| `/api/carrier/v1/*` | Existing carrier authentication, workspace reads, ownership, POD and invoice routes. Offline Android compatibility suites passed, along with unauthenticated request checks through FastAPI. Live Android device testing is pending. |
| `/api/cloud/loads`, assignments, statuses, events, POD, saved rate confirmation | Existing paths, methods, payloads, private storage contract and validation. The dispatch board uses the same UI dialogs and APIs as Shipments. |
| `/api/cloud/billing/*`, `/api/cloud/invoices/*`, `/api/cloud/reports/billing` | Existing financial paths, calculations, payment history and role enforcement. Billing CSV and document download behavior retain their existing contracts. |
| `GET /api/cloud/reports/operations` | New read-only endpoint for Owner, Manager or Accountant. Requires an authorized agency, caller JWT, `start` and `end` dates, and optionally `carrier_id`. Maximum period is 366 calendar days. Returns date buckets, carrier totals and carrier options with exact cent strings. The SQL runs with caller privileges and relies on existing RLS. |
| `/dispatch`, `/tracking` | New React routes available through direct FastAPI navigation and Vercel’s existing SPA rewrite. They require a verified operations role. |

Both public health endpoints returned `status: ok` with Supabase authentication. The checked-in Vercel frontend rewrites `/api` and `/static` to `dispatchly-tms-3dhb.vercel.app`. Authenticated hosted workflows and deployment promotion remain pending. [Public workspace health](https://dispatchly-tms.vercel.app/api/health) · [Configured API health](https://dispatchly-tms-3dhb.vercel.app/api/health)

## Performance

Vite emits route-specific bundles for Command center, Operations, Finance, Tracking and Platform Administration. The sign-in route shares the shell entry code and loads protected feature code on demand. Fleet and driver directories now request their records and carrier names concurrently. Shipment search defers filtering to keep typing responsive.

| Local Vite output | Baseline | Midnight Command |
| --- | ---: | ---: |
| Entry JavaScript | 415.87 kB | 300.65 kB |
| Entry JavaScript, gzip | 125.39 kB | 96.43 kB |
| Entry CSS, gzip | 6.37 kB | 5.79 kB |

The gzip entry JavaScript is about 23% smaller. These are build artifact sizes. Feature routes request their own code after navigation. The existing 100-record register limits still apply to client-side filtering and pagination. Database-wide reporting uses bounded, authorized SQL aggregation. Hosted API latency and query plans were outside the fixture measurement.

## Build and verification

| Check | Baseline | Midnight Command |
| --- | --- | --- |
| TypeScript, ESLint and Vite production build | Passed | Passed |
| Node finance tests | 5/5 | 5/5 |
| Existing Python and JavaScript offline suites | 31/31 | 31/31 |
| Chromium browser suite through FastAPI | Passed with fixtures | Passed with fixtures |
| Isolated PostgreSQL | | Operations report and existing workflow SQL passed |

The browser suite uses installed Microsoft Edge via Playwright and substitutes synthetic business and authentication responses. It does not send email, access live business data or move money. The SQL test exercises date bucket boundaries, precise cents, carrier filtering, and denied anonymous, cross-agency and Dispatcher access. Hosted email, Android device integration and payment workflows require staging acceptance.

| Screen | Before | After |
| --- | --- | --- |
| Command center | [PNG](midnight-previews/before/react-dashboard.png) | [PNG](midnight-previews/after/react-dashboard.png) |
| Dispatch board | | [PNG](midnight-previews/after/react-dispatch.png) |
| Shipments | [PNG](midnight-previews/before/react-loads.png) | [PNG](midnight-previews/after/react-loads.png) |
| Fleet and carriers | [PNG](midnight-previews/before/react-carriers.png) | [PNG](midnight-previews/after/react-carriers.png) |
| Live map | | [PNG](midnight-previews/after/react-tracking.png) |
| Documents | | [PNG](midnight-previews/after/react-documents.png) |
| Documents on mobile | [PNG](midnight-previews/before/react-mobile-pod.png) | [PNG](midnight-previews/after/react-mobile-pod.png) |
| Settlements | [PNG](midnight-previews/before/react-billing.png) | [PNG](midnight-previews/after/react-billing.png) |
| Reports | [PNG](midnight-previews/before/react-reports.png) | [PNG](midnight-previews/after/react-reports.png) |
| Settings | | [PNG](midnight-previews/after/react-settings.png) |
| Sign-in | [PNG](midnight-previews/before/react-sign-in.png) | [PNG](midnight-previews/after/react-sign-in.png) |

## Staging and deployment

1. Review the working changes on `feature/midnight-command-tms`. The branch was created from a clean `main`. Changes are local and uncommitted.
2. Install the existing lockfile dependencies with `npm ci --prefix frontend` where needed. Build with `npm run build --prefix frontend`. Run `npm run lint --prefix frontend`, `npm test --prefix frontend`, and the existing offline and browser runners.
3. Apply [the operations report migration](../supabase/migrations/20261208000100_operations_report.sql) to the staging Supabase project through the tracked migration process. For an isolated SQL check, point `DISPATCHLY_PGLITE_MODULE` to an installed PGlite package and run `node --disable-wasm-trap-handler tests/test_midnight_operations_sql.cjs`.
4. Stage the Docker build or use a Vercel preview with root `frontend` and preview-specific routing to a staging FastAPI backend. The checked-in Vercel rewrites point to the existing deployed API. Use staging Supabase configuration, existing allowed redirect URLs, and the normal staged approval process.
5. Exercise confirmed-account sign-in, invitation email, carrier mobile access, shipment assignment, POD, invoice and payment workflows with disposable staging records. Verify the new operations report for an authorized user and deny access to an unauthorized user.
6. Promote through the existing release procedure after acceptance. The previous frontend build and `/legacy/` remain available for rollback. No production deployment, database migration, or payment action was performed for this implementation.

See the [existing React deployment guide](REACT_DEPLOYMENT.md) and [Android integration guide](CARRIER_ANDROID_INTEGRATION.md) for environment conventions and mobile endpoint details.
