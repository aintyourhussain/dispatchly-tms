# Dispatchly TMS — B5.6 / B6 development release

## Upgrade the existing Windows project (recommended)
1. Stop Uvicorn. Back up the project, including the local SQLite DB, uploads, private `.env.development` and Git worktree. Do not discard uncommitted work.
2. Extract the **upgrade overlay ZIP** into the project root (replace matching source files). It contains no environment file, local DB, uploads, Git or venv. Alternatively extract the full source ZIP to a new directory and copy your own private local configuration/data there if required. Do not delete the original directory.
3. In the existing venv: `python -m pip install -r requirements-dev.txt`.
4. In Supabase **Development only**, inspect the migration status with the read-only query below. Apply missing migrations in order, whole-file, in the SQL Editor. Do not rerun an already installed migration. If a migration errors, stop and preserve the message; do not disable checks, grants or triggers. Never target production.

```sql
SELECT to_regprocedure('public.dispatchly_issue_invoice(uuid,uuid)') IS NOT NULL AS b56_installed,
       to_regprocedure('public.dispatchly_record_invoice_payment(uuid,uuid,uuid,bigint,text,text,date)') IS NOT NULL AS b6_installed;
```

- `supabase/migrations/20261124000300_cloud_invoice_issuance.sql` (if B56 not installed; already supplied in original archive)
- `supabase/migrations/20261124000400_cloud_invoice_payments.sql` (if B6 not installed)

Both migrations are required before running this version's cloud Billing page. Existing B2/B3/E5 migrations are prerequisites; do not reapply the whole migration directory on the existing Development project. If the SQL Editor is used instead of a migration runner, record the applied versions separately and reconcile migration history before future CLI deployments.

5. Before issuing the existing Veser draft, run `supabase/tests/b56_invoice_issuance_rollback_test.sql` and `supabase/tests/b6_invoice_lifecycle_rollback.sql`. Replace `REPLACE_WITH_DEV_OWNER_UUID` with your actual Development Owner user ID. Both tests must run in full, including final ROLLBACK. These use SQL-editor claim simulation; they are not real JWT or concurrency evidence. Both assume the $120 draft has not already been issued. Use disposable fixtures for any new live tests.
6. Start the existing venv:

```powershell
python -m uvicorn app:app --host 127.0.0.1 --port 8000 --env-file .env.development --reload
```

Or run `powershell -ExecutionPolicy RemoteSigned -File .\START_CLOUD_DEV.ps1` if your local policy permits. Hard-refresh browser. Use Development accounts only.

## Private environment file (keep local)
Required values: `DISPATCHLY_AUTH_MODE=supabase`, `DISPATCHLY_ENV=development`, `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY` (or existing anon key), `DISPATCHLY_POD_ATTESTATION_KEY_B64`. The attestation key must match Development Vault. Do not generate a replacement without coordinating a controlled rotation; do not put it in the frontend. The submitted RAR contained `.env.development`; this release omits it and does not read its contents. Consider coordinating rotation of confidential credentials present in the archive, particularly the POD signing key. Keep the private original secure.

## What changed
- Registered B56 issuance API: transactionally allocated annual agency number and private audit event using the existing migration. It accepts no client-set invoice number, date or fee.
- Extended invoice read/export to draft, issued, paid and numbered voided invoices with saved amounts and line validation. Unnumbered voided drafts have no PDF. PDFs show current agency/carrier names; legal identity/address snapshots, bank instructions and custom agency logos are not implemented.
- B6 creates an append-only private payment ledger with request UUID idempotency, row locking, positive integer cents, overpayment protection and full-payment status transition. Partial payments retain issued status. Payments are manually recorded (no bank/card processing or refund functionality). Zero-fee issued invoices have no payable balance; a separate zero-fee close policy is not implemented.
- Owner/Manager can void unnumbered drafts and managed unpaid issued invoices with a reason. Paid/partially paid invoices cannot be voided. The original number, audit and saved financial lines are retained; only line `voided_at` is set, freeing the existing active-load unique index. Legacy issued invoices without a B56 event are not adopted into the payment ledger.
- Billing page now includes official PDF, issue, record payment, history and void controls, and summary totals for the latest 100 loaded invoices. Payment history includes issuance/payment/void events; summary is not a full agency report. History and confirmations use native browser dialogs for this development increment.
- Preserves B4 carrier mapping and draft preview; removes debug log. Existing local SQLite code and schemas unchanged.

## Local tests
`docs/B56_B6_TEST_RESULTS.txt` records the actual offline results. No live PostgreSQL/Supabase or full browser tests have been executed by the assistant. SQL migration/rollback scripts must be validated against Development; if errors, stop before using live issue/pay/void. No Git commit or cloud deployment was performed.

## Live acceptance after SQL tests
Using disposable Development invoices, verify: issuance number once; official PDF correct; flat and percentage issuance; expired/missing auth and cross-agency access denied; Dispatcher cannot issue/pay; Accountant cannot void; partial amount remains issued; full amount becomes paid; overpayment rejected; same request ID replay does not duplicate; concurrent issuance and payment requests preserve consistency; void unpaid releases active load while preserving history; paid/partial void denied; new draft can bill eligible released load; refresh/history after uncertain writes; no POD or SQLite regression. Do not assume live tests passed until you observe results.
