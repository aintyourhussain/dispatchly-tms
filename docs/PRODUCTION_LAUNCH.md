# Dispatchly production launch

Use a separate production Supabase project and a host that terminates HTTPS. The included Dockerfile starts FastAPI in cloud mode as a non-root user. The build context excludes local configuration, uploads, database files, and repository metadata.

## Prepare staging

1. Apply the Supabase migration chain before deploying the application. Before the POD enforcement migration, configure the Vault attestation secret as described in [deployment repair](DEPLOYMENT_REPAIR.md). Include `20261125000100_platform_application_details.sql` and `20261125000200_platform_agency_search.sql` for the Platform Admin application queue.
2. Set the host's runtime variables to `DISPATCHLY_ENV=production`, `DISPATCHLY_AUTH_MODE=supabase`, `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY`, and `DISPATCHLY_POD_ATTESTATION_KEY_B64`. The signing key must match Vault. Add the optional AI key only if extraction will be enabled. Set `UVICORN_PORT` if the host assigns a different port.
3. Configure Supabase Auth with the HTTPS application URL, allowed redirects, email confirmation, and custom SMTP on your verified sending domain. Confirm delivery with a test address outside the Supabase project team. For self-service password recovery, install `supabase/templates/password_recovery.html` as the Reset Password email template, then set `DISPATCHLY_PASSWORD_RECOVERY=1` on the app host. This template sends a code for entry in the app.
4. Bootstrap a confirmed platform admin in the privileged SQL Editor using `supabase/admin/bootstrap_platform_admin.sql`.
5. Use `/api/health` for liveness and `/api/ready` for readiness. Readiness checks the configured key format and Supabase Auth reachability. SQL checks and real workflow testing cover PostgREST, Storage, and Vault key matching.

## Verify before opening registration

For the Carrier Android app, also follow the migration order, Auth requirements, and device acceptance checks in the [Carrier integration guide](CARRIER_ANDROID_INTEGRATION.md).

Run the smoke check from CI or a workstation against the deployed HTTPS origin.

```sh
python -B scripts/smoke_cloud.py https://staging.example.com
```

Run `supabase/tests/deployment_readiness.sql` in the staging SQL Editor. With disposable accounts and records, verify registration, email confirmation, password recovery, the admin review filter and approval, access expiry and suspension, team invitations, and tenant isolation. Then exercise load assignment, delivery, attested POD upload and review, draft billing, issuance, PDF generation, payment recording, and void. Repeat the deployment checks with production configuration and verify backups and rollback before enabling public registration. Subscription receipts are manual and automatic customer charging is a separate integration.
