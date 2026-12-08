# Dispatchly TMS — Final development release

## Install the cumulative upgrade (recommended)
This release includes the earlier B5.6/B6 upgrade. Stop the app and back up the original worktree, SQLite database, uploads and private configuration. Extract the FINAL Upgrade ZIP into the existing project root, replacing matching source files. Keep your own `.env.development`, database, uploads and virtual environment. The full source ZIP is an alternative for a separate installation; it does not contain private data. Do not delete your original.

In your existing Python environment:

```powershell
python -m pip install -r requirements-dev.txt
```

Open the existing **Development** Supabase SQL Editor. Run `supabase/tests/final_release_preflight.sql` to check installed versions. Apply only missing migrations, whole files, in order:

1. `20261124000300_cloud_invoice_issuance.sql`
2. `20261124000400_cloud_invoice_payments.sql`
3. `20261124000500_agency_admin_reports.sql`
4. `20261124000600_safe_carrier_delete.sql`
5. `20261124000700_platform_administration.sql` — see `docs/PLATFORM_RELEASE.md` for bootstrap and tests.

The existing B2/B3/E5 schema and Vault configuration are prerequisites. Do not reapply installed migrations or run this upgrade against production. Stop if any migration fails; do not disable guards. Rerun preflight: all installed values true, authenticated RPC execute true and anon execute false; direct write permissions in its final grid should all be false. The script checks installation only. Reconcile migration history if manually applying SQL. For earlier B56/B6 rollback tests see `docs/B56_B6_RELEASE.md` (requires disposable development fixtures and an authorized test owner).

Keep your existing `.env.development`. The included `.env.example` lists variables, not credentials. Ensure Supabase URL/public key and matching POD attestation secret are configured. Enable email signup/confirmation in Supabase Auth for onboarding, and configure authorized site/redirect URLs for your deployment. Existing accounts still use sign-in. Do not put secrets in the browser or Git. Because private configuration was in the original archive, review and rotate exposed confidential credentials in coordination with the corresponding Vault values.

Start from the project root:

```powershell
.\START_WINDOWS.bat
```

Open http://127.0.0.1:8000. The Windows launcher builds the React workspace and starts FastAPI with the existing virtual environment. See the [React deployment guide](REACT_DEPLOYMENT.md) for other environments and the legacy backup route.

## AI rate confirmations
In Loads, use manual entry or the rate confirmation option. PDF/JPEG/PNG up to 6 MiB. Review consent before sending the file to OpenAI. Extracted data is suggested, not automatically saved. Check load number, parties, locations, dates and gross rate. Uncertain or unmatched fields need manual review; carrier and broker records must already exist. Confirm review and use the normal Save Load action. This path retains the existing load authorization and validation. No application-side persistence of rate confirmation files; provider processing is subject to its own data handling. Do not submit unnecessary sensitive information.

To activate, add your own `DISPATCHLY_AI_API_KEY` to `.env.development` and optionally select a compatible Responses API model with `DISPATCHLY_AI_MODEL` (default `gpt-4.1-mini`). Restart the server. Manual entry continues to work when the key is absent. No live AI request was performed during development. The per-process extraction rate limit is not a distributed production quota.

## Accounts and roles
Sign up with email/password, confirm email and sign in. A new confirmed account with no membership may apply for an agency as owner (pending platform approval) or join an accessible existing agency with a valid invitation. Existing members can join another agency from Settings. An owner creates an invitation bound to the employee's confirmed email and shares the code privately. Codes are single-use, expire in seven days and may be revoked; no automated invitation email service was added. Owners manage non-owner roles/status and dispatcher-carrier assignments. The owner membership is protected. Five built-in roles follow existing authorization: Owner, Manager, Dispatcher, Accountant, Viewer. Viewer has basic workspace access only. Arbitrary custom roles and owner transfer are not implemented.

## Release coverage
- Existing carrier, broker, fleet, load, POD and billing modules retained.
- B5.6/B6 issuance, official PDFs, manual payment ledger, balances, history and controlled voids included. No bank/card charge or refund integration.
- Reports aggregate saved financial amounts for invoices whose billing period ends within the chosen dates; operational delivery counts use delivery date. Historical unknown balances are explicitly marked; these reports are not a cash-flow ledger. Existing workspace summaries still cover the loaded records only.
- Sign-in/sign-up, Settings, team role management, invitation onboarding, Reports and AI-assisted load entry integrated into a responsive cloud workspace. Legacy local SQLite layout and workflow retained.
- No new SQLite schema migration. Source archives exclude business data, local credentials, Git and venvs. No live deployment or Git push performed.

## Offline evidence
`docs/FINAL_TEST_RESULTS.txt` records the 25/25 scripts from the original release; see `docs/CARRIER_DELETE_RELEASE.md` for the later regression evidence. This includes mocked cloud API requests, local SQLite, billing and offline Chromium UI tests using mock responses, not a live connected browser. Re-run `python tests/run_final_offline.py` (26 scripts; Node required). Optional browser test requires Playwright and installed Chromium; run `python -m pip install playwright`, set `CHROMIUM_PATH` to an installed Chrome/Chromium executable if necessary, then `python tests/run_final_offline.py --browser`.

## Required live release gate (Development only)
After migration checks, use disposable fixtures: verify email confirmation/onboarding, invite acceptance by matching email only, expiry/replay/revocation, role changes and carrier assignments, inactive users and cross-agency denial; then verify report totals, AI extraction on a redacted test file, manual load creation, POD upload and verification, percentage/flat invoices, concurrent issuance and payment, official PDF, partial/full payment, overpayment rejection, void and history. Refresh and verify data persistence. Do not run test payments against real invoices. Database RPC behavior, live provider calls, concurrency, production deployment configuration and live email delivery have not been independently verified. Do not treat offline passes as production approval. Carrier mobile app remains a separate next project.
