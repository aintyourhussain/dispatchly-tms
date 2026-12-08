# React feature parity

The existing FastAPI, Supabase, SQLite and Android surfaces are the reference contracts. React is the default hosted interface at `/`, with the previous interface at `/legacy/` while hosted acceptance continues. Roles in this matrix describe current application behavior. Authorization is enforced again by the backend.

| Module | Existing implementation and workflow | Existing API | Roles | React ownership | Migration and verification |
|---|---|---|---|---|---|
| Account | `cloud-auth.js` signup, confirmation, sign-in, resend, one-time-code recovery, sign-out | `/api/auth/config`, `/api/auth/me`, Supabase Auth | Public entry; confirmed accounts | Auth | Implemented · Browser sign-in and sign-out verified with fixtures. Signup, resend and recovery need dedicated React acceptance. |
| Onboarding | Company profile, agency application, invitation acceptance, pending/rejected/suspended/expired access | `/api/cloud/platform/context`, `/api/cloud/onboarding/{agency,accept}` | Confirmed identity; approval separate | Auth | Implemented · Browser application and pending approval verified with fixtures. Join and entitlement outcomes still need React acceptance. |
| Workspace | Agency switcher, verified role, scoped dashboard and recent loads | `/api/auth/agency-check`, `/api/cloud/dashboard`, `/api/cloud/loads`, `/api/cloud/reports/billing` | All staff; finance operations restricted | Workspace/Dashboard | Implemented · Direct link, agency switching, Viewer restriction, and scoped counts verified. Aggregates verified in isolated PostgreSQL. |
| Loads | `cloud-workspace.js` manual and AI entry, editing booked loads, assignment, status, history | `/api/cloud/loads`, `/loads/{id}/{assignment,status,events}`, `/rate-confirmation/extract` | Owner/Manager mutation; Dispatcher status within scope; Accountant reads | Operations | Implemented · Manual creation and returned row verified in Chromium. AI, assignments and transitions need dedicated React browser scenarios. |
| Carriers | Legal identity and MC/USDOT, terms, protected delete, app account management | `/api/cloud/carriers`, `/{id}/terms`, `/{id}/app-access` | Owner/Manager write; scoped reads | Operations | Implemented · Mobile grant/revoke covered in Chromium. Carrier creation, pricing and deletion still need dedicated React browser scenarios. |
| Brokers, fleet and drivers | Create and edit, carrier ownership and resource status | `/api/cloud/{brokers,trucks,drivers}` | Owner/Manager write; operations reads | Operations | Implemented · Chromium navigation and list render checked. Writes need dedicated React browser scenarios. |
| POD | Delivered loads, raw file upload, attestation, download, review, rejection, recovery RPC | `/api/cloud/loads/{id}/pod` and document subroutes | Owner/Manager/Dispatcher upload; Owner/Manager review | Operations | Implemented · Responsive POD page verified. Hosted upload, attestation, interrupted recovery, and review remain acceptance work. |
| Billing | Preview, draft, issued snapshots, PDF, partial/full payments, payment history, void | `/api/cloud/billing/preview`, `/api/cloud/invoices` and subroutes | Owner/Manager/Accountant; void Owner/Manager | Finance | Implemented · Chromium issuance, partial payment and PDF covered. Model tests cover weekly range, preview matching and money. Draft, full payment, void and history still need dedicated React scenarios. |
| Reports | Period-end invoice cohort and delivery-date load cohort, CSV, known balances | `/api/cloud/reports/billing` | Owner/Manager/Accountant | Finance | Implemented · Browser navigation and model CSV checks covered. Hosted totals and browser export still need acceptance. |
| Agency/team | Settings, rename, invite, revoke, member roles/status, dispatcher assignments, history | `/api/cloud/settings/*` | Owner writes; staff profile reads | Finance | Implemented · Browser navigation checked. Invitation, revocation, member edits and assignments still need dedicated React browser scenarios. |
| Platform | Search/paginate, applications, trials, plans, receipts, suspension, activity | `/api/cloud/platform/*` | Separate platform allowlist | Platform | Implemented · Browser access and list render covered. Plan and subscription mutations still need dedicated React scenarios. |
| Android | Dedicated carrier grants, workspace APIs, Storage/POD and official PDFs | `/api/carrier/v1/*` | External carrier grants | Backend compatibility | Unchanged routes; existing carrier regression tests and FastAPI route isolation check |
| Local | Separate unauthenticated SQLite development workflow in `static/index.html` and `static/app.js` | Existing local `/api/*` | Local mode only | Rollback interface | Preserved; React targets hosted agency mode |

Current carrier edits apply to pricing terms. The cloud web frontend does not have general carrier identity or status editing. Subscription receipts are manual accounting entries. Automatic payment collection and arbitrary custom roles are outside current behavior. Hosted list results are capped, so they cannot be used to present agency-wide counts. Reports group invoices by period end and show payments recorded against that invoice cohort, including payments recorded later.


## Release gates

This matrix tracks implementation separately from verification. Browser evidence uses the built React bundle served by FastAPI with mocked hosted responses. PostgreSQL evidence uses isolated fixture schemas. Some rarely used mutation and error paths have existing backend regression coverage but still need dedicated React interaction coverage. Real email delivery, provider token rotation, approval and expiry, document attestation and recovery, and complete invoice workflows remain hosted Development acceptance.

Staff account, role and agency access are rechecked before mounting protected views. Protected data lives in component state and is discarded when user, agency or verified role changes. Dashboard activity excludes private notes. Existing REST list caps remain in place, and React pagination, search and sort operate within those responses. The dashboard counts the full RLS-visible database scope separately.

## Dispatchly Arctic redesign

The older evidence above describes the React migration. The table below tracks Arctic verification against the compiled application. Chromium tests exercise FastAPI-served pages with synthetic provider and business fixtures. Offline API tests exercise request validation, permissions and domain workflows with isolated fixtures.

| Area | Arctic implementation | Verification |
| --- | --- | --- |
| Account and onboarding | Shared form, sign-in and sign-up views, recovery, agency applications, invitation acceptance and membership status | Chromium covers setup failure and retry, sign-in, sign-out and pending application. Recovery and confirmation also have existing offline coverage. Live account flows remain pending. |
| Workspace | Agency selector, role-aware sidebar, dashboard, financial totals and attention links | Chromium covers direct routes, refresh, owner and viewer access, agency switching, operational totals, New Load and filtered POD navigation. |
| Loads | Carrier, status, pickup date and assignment filters, grouped creation and editing, import and details dialogs | Chromium covers direct loads route, manual creation and dashboard shortcut. Offline suites cover validation, AI, editing, assignments and status transitions. |
| Carriers | Searchable register, carrier overview drawer, related records, terms, app access and safe deletion | Chromium covers details and mobile access grant and revoke. Offline suites cover carrier mutations, deletion restrictions and Android grants. |
| Brokers, fleet and drivers | Shared record tables, search, carrier filters where applicable and forms | Chromium covers route access. Offline suites cover related write and assignment rules. |
| POD | Filtered document queue, semantic status, preview, upload, verification, rejection and recovery | Chromium covers filtered queue, document details and verification submission with fixtures. Offline suites cover download authorization, attestation, recovery and carrier POD. |
| Billing and invoices | Weekly billing, invoice register, carrier and status filters, details, issuance, PDF, payments and void | Chromium covers preview, draft creation, issuance, partial payment and PDF download. Offline suites cover eligibility, official PDFs, payment invariants and void. |
| Reports | Period selector, dispatch totals, freight and delivery totals, carrier balances and CSV | Chromium covers report rendering and CSV download. Node tests check exact-cent CSV formatting and spreadsheet escaping. |
| Team, settings and support | Shared table and account panels for roles, invitations, assignments, subscription and help | Chromium covers Team and Settings navigation. Offline suites exercise team API behavior. |
| Platform | Dedicated overview, agencies, applications and subscriptions navigation, application details, plan catalog, payments and audit history | Chromium covers authenticated platform entry, the agency-owner redirect, application approval, subscription receipt and activity. Offline suites cover platform authorization and mutation checks. |
| Legacy web, SQLite and Android APIs | Existing entry points and contracts | FastAPI smoke and Chromium route checks cover shared entry points. Local and carrier suites pass offline. |

See [UI_REDESIGN_REPORT.md](UI_REDESIGN_REPORT.md) for build commands, screenshots and hosted verification boundaries.

The workflow repair adds a transactional new-broker path for confirmed AI imports, employee activation for authorized Owners and Managers, a Load Details drawer, and an independently authorized platform listing fallback. See [WORKFLOW_VERIFICATION.md](WORKFLOW_VERIFICATION.md) for current role checks and verification status.
