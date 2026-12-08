# Dispatchly Carrier Android integration

The Android app uses the same Supabase project and saved operational records as Dispatchly TMS. Supabase Auth handles email verification, sign-in, and token refresh. FastAPI exposes a versioned Carrier App API. PostgreSQL rechecks each request against the signed-in user and the exact agency-carrier relationship. Mobile accounts receive no employee role, and the app uses the Supabase publishable key only for Auth.

## Install the backend in Development

1. Apply all pending existing migrations through `20261125000200_platform_agency_search.sql` in filename order. Use the [deployment repair guide](DEPLOYMENT_REPAIR.md) for the existing POD and Vault prerequisites. A clean installation needs no sample mobile users, mobile loads, or PODs.
2. Apply these new migrations in order.

   | Migration | Changes |
   |---|---|
   | `20261125000300_carrier_app_access.sql` | Private account links and access audit records, verified email and workspace checks, Owner/Manager grant rules, role separation, and deletion protection. |
   | `20261125000400_carrier_app_reads.sql` | Carrier-scoped dashboard, load, fleet, driver, invoice, payment and activity queries. Adds pagination indexes and tracks subsequent load assignment changes. |
   | `20261125000500_carrier_app_pod.sql` | Reuses the established POD reservation, validation, attestation and recovery flow. Adds upload identities and scoped Storage policies that require operation-aware RLS. |

3. Configure the existing backend with `DISPATCHLY_AUTH_MODE=supabase`, `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY` (or the legacy `SUPABASE_ANON_KEY`), and the server-only `DISPATCHLY_POD_ATTESTATION_KEY_B64` matching the Vault value. Use `DISPATCHLY_ENV=development` on a workstation and `DISPATCHLY_ENV=production` on production hosting. Existing optional AI credentials are independent of the Carrier App.
4. Keep email confirmation enabled in Supabase Auth, set the allowed confirmation redirect URL, and configure custom SMTP for external email addresses. Use the correct project's development configuration for testing. Users can open the confirmation email in their browser, then return to the app and sign in. A native deep link is optional if you want to send them back to the app automatically.
5. Run `supabase/tests/deployment_readiness.sql` in the Development SQL Editor. Check that Storage exposes `storage.allow_only_operation(text)`, the existing bucket is private, and the server's signing key matches Vault in a real upload test.

The API and Storage use the caller's access token. Direct reads of TMS operational tables still use existing employee RLS. The new read RPCs independently validate the selected carrier and project only the permitted fields. Storage policies require a current grant for each request and do not authorize mobile signed upload or download URLs. Private access tables are inaccessible to normal Auth clients.

## Register and grant workspace access

1. In Android, request `GET /api/carrier/v1/auth/config` from the TMS origin and use its Supabase project URL and public key. See the Auth requests below.
2. The carrier registers with an email and password, opens the confirmation email, and signs in. The account has no business access at this point.
3. In TMS, an Owner or Manager selects **Carriers → App Access**, enters the exact verified email, and confirms the grant. The carrier account must be a separate Auth login from agency employees and enabled platform administrators. If the same carrier works with another agency, that agency must grant access separately.
4. The app fetches `/workspaces`, lets the user choose a workspace, and sends both selected IDs on every workspace request. The app must clear displayed records when switching workspaces, signing out, or losing access.
5. TMS **App Access** shows `active`, `unavailable`, or `revoked` and the latest 100 grant and revocation events. An unavailable account may have changed email, lost verification, or no longer be eligible. Changing the Auth email requires a fresh grant for the new verified address. Revocation disables that one relationship on subsequent requests, even with a still-valid JWT. Other grants remain independent. Suspended or expired agencies and inactive agency-carrier relationships are inaccessible.

The grant, revoke, and carrier-delete operations coordinate on the same agency-carrier relationship. Duplicate grant or revocation requests do not create duplicate audit events. A carrier relationship with grant or revocation history cannot be deleted through safe deletion, even after the login is revoked or removed. Other agencies keep their own carrier relationships.

## Auth requests

All paths in this section except the TMS config endpoint are on the Supabase URL returned by that endpoint. Send `apikey: <publishable_key>` and `Content-Type: application/json` to Supabase.

| Request | Body and handling |
|---|---|
| TMS `GET /api/carrier/v1/auth/config` | No authentication. Returns `{"url":"https://project.example","publishable_key":"<public key>","email_verification_required":true}`. |
| Supabase `POST /auth/v1/signup` | `{"email":"carrier@example.com","password":"<password>"}`. Ask the user to confirm their email. |
| Supabase `POST /auth/v1/token?grant_type=password` | Same email/password body. Read `access_token`, `refresh_token`, and `expires_in` from the Auth response. |
| Supabase `POST /auth/v1/token?grant_type=refresh_token` | `{"refresh_token":"<refresh token>"}`. Serialize refresh per account, and replace the old tokens with the newly returned pair. |
| Supabase `POST /auth/v1/logout?scope=local` | Send the session bearer token. Clear the device session and carrier data on sign-out. |

Only Supabase needs the publishable key. TMS workspace calls use the Supabase **access token** as `Authorization: Bearer <access_token>`. Keep tokens out of logs, URL parameters, crash reports and unencrypted storage. Store persistent session data with Android Keystore-backed encryption. Never embed a service-role key, the POD signing key, or database credentials in the app.

## Mobile REST contract

All paths below are relative to `/api/carrier/v1`. UUIDs identify records. Timestamps are ISO 8601 and dates are `YYYY-MM-DD`. Workspace requests add `X-Agency-Id` and `X-Carrier-Id`, both UUIDs from discovery. Do not send ownership identifiers in JSON bodies. Financial values are USD integer cents, except dashboard monetary aggregates, which are decimal strings to preserve precision.

| Method and path | Request | Success |
|---|---|---|
| GET `/auth/config` | Public. | 200, see Auth requests. |
| GET `/workspaces` | Bearer token only. | 200, `{"workspaces":[{"agency_id":"…","agency_name":"Dispatch","carrier_id":"…","carrier_name":"Carrier"}]}`. An empty array means no current access. |
| GET `/workspace` | Workspace headers. | 200, `{"agency_id":"…","carrier_id":"…"}`. Confirms the selected workspace. |
| GET `/dashboard` | Workspace headers. | 200, dashboard object below. |
| GET `/loads` | Optional `status`, `truck_id`, `driver_id`, `limit`, `offset`. | 200, paginated load objects. |
| GET `/loads/{load_id}` | Workspace headers. | 200, one load object. |
| GET `/loads/{load_id}/activity` | Optional `limit`, `offset`. | 200, paginated activity objects for that load. |
| GET `/fleet` | Optional `status=active\|inactive`, `limit`, `offset`. | 200, paginated trucks. |
| GET `/drivers` | Same filters as fleet. | 200, paginated drivers. |
| GET `/invoices` | Optional `status=issued\|paid\|void`, `limit`, `offset`. | 200, paginated official invoices. Partial payments retain `status=issued`. |
| GET `/invoices/{invoice_id}` | Workspace headers. | 200, `{invoice,lines,agency_name,carrier_name,currency}` using the saved invoice snapshot. |
| GET `/invoices/{invoice_id}/payments` | Optional `limit`, `offset`. | 200, paginated payments. |
| GET `/invoices/{invoice_id}/pdf` | Workspace headers. | 200, binary `application/pdf`, attachment. |
| GET `/loads/{load_id}/pod` | Workspace headers. | 200, `{"items":[…]}` with up to 50 uploaded, verified or rejected documents. |
| POST `/loads/{load_id}/pod` | Workspace headers, `X-Upload-Id`, `X-Filename`, `Content-Type`, raw bytes. | 201 for a new upload, 200 on replay of the same upload. |
| POST `/loads/{load_id}/pod/{document_id}/recover` | Workspace headers, original `X-Filename`, `Content-Type` and raw bytes. | 200, `{id,load_id,pod_status,recovery}`. |
| GET `/loads/{load_id}/pod/{document_id}/download` | Workspace headers. | 200, original binary document as an attachment. |
| GET `/activity` | Optional `limit`, `offset`. | 200, paginated workspace activity. |

Paged results have `{"items":[…],"next_offset":50}`. `limit` defaults to 50 and accepts 1–100. `offset` defaults to 0. Pass `next_offset` on the next request with the same filters, and stop when it is `null`. Restart at 0 when refreshing or changing filters. Historical lists use a stable tie-breaker, but page offsets can shift when records arrive between requests.

### Dashboard example

```json
{
  "total_loads": 12, "active_loads": 3, "delivered_loads": 8, "pending_pods": 2,
  "awaiting_pod_review": 1, "verified_pods": 6, "total_trucks": 3, "total_drivers": 3,
  "delivered_gross_cents": "2400000", "dispatch_fee_cents": "144000",
  "recorded_payment_cents": "50000", "outstanding_cents": "94000",
  "unknown_invoice_balances": 0, "currency": "USD"
}
```

Pending PODs are delivered loads without verified PODs, including uploads awaiting review. Canceled loads are included only in total loads. Invoice totals exclude drafts and voids. Unknown historical balances are counted separately and omitted from the known outstanding total.

### Record shapes

- **Loads** return `id`, `agency_id`, `carrier_id`, `load_number`, `origin`, `destination`, `pickup_date`, `delivery_date`, `gross_cents`, `status`, `pod_status`, `created_at`, `broker:{id,name,mc,email,phone}`, nullable `truck:{id,unit_number,equipment,status}`, and nullable `driver:{id,name,phone,status}`. Allowed load statuses are `booked`, `dispatched`, `picked_up`, `in_transit`, `delivered`, and `cancelled`. Read requests reflect the currently saved load, whether it was entered manually or with AI assistance.
- **Trucks and drivers** return scoped IDs, `status`, `availability` (`available`, `assigned`, or `inactive`), and nullable `current_assignment`. Truck records include `unit_number` and `equipment`. Driver records include `name` and `phone`. A current assignment includes `load_id`, `load_number`, `status`, `pickup_date`, `delivery_date`, and the nullable associated driver or truck summary. In-progress assignments take priority over booked loads.
- **Invoices** return scoped IDs, `invoice_number`, `status`, `payment_status`, `period_start`, `period_end`, `issued_date`, `issued_at`, `paid_date`, `currency`, `fee_type`, `fee_bps`, `weekly_fee_cents`, `total_gross_cents`, `fee_cents`, `recorded_payment_cents`, and `outstanding_cents`. `payment_status` is `unpaid`, `partially_paid`, `paid`, `unknown`, or `void`. Legacy untracked amounts may be `null`. Voids have zero outstanding. A detail line includes `id`, the scope and invoice IDs, nullable `load_id`, `line_type`, `description`, `gross_cents`, `fee_bps`, `fee_cents`, and nullable `voided_at`. PDF and detail use the TMS invoice snapshot integrity checks. Drafts and unnumbered voids are outside the carrier API.
- **Payments** return `id`, `invoice_id`, scope IDs, `amount_cents`, `method`, `received_date`, and `recorded_at`. Staff identifiers and internal payment references are excluded.
- **Activity** returns scoped `id`, `event_type`, `occurred_at`, nullable `load_id`, `load_number`, `invoice_id`, `invoice_number`, `previous_status`, `new_status`, and `amount_cents`. It covers load creation, assignment changes, load status, POD uploads/verification/rejection, invoice issuance/void, and recorded payments. Assignment history begins at migration installation. Staff identities, internal notes and platform audit information are excluded.
- **POD items** contain `id`, `filename`, `mime_type`, `pod_state`, `uploaded_at`, `upload_confirmed_at`, `verified_at`, `reviewed_at`, and nullable `rejection_reason`. After upload succeeds, agency staff can verify or reject it through existing TMS screens.

### Upload, retry and recovery

Upload only after the load is delivered. A load can have one live reservation or POD awaiting review, and a verified POD cannot be replaced through the mobile API. Use a new random UUID as `X-Upload-Id` for each intentional submission. Save it with the user's local pending upload until confirmed. For a retry use the **same** ID, filename, MIME type and exact bytes. Send a raw request body, with no multipart wrapper or Base64 encoding. Allowed types and extensions are `application/pdf` (`.pdf`), `image/jpeg` (`.jpg` or `.jpeg`), and `image/png` (`.png`). The limit is 6 MiB (6,291,456 bytes). Use a filename beginning with an ASCII letter or digit and containing only ASCII letters, digits, spaces, dots, underscores, hyphens, or parentheses, up to 180 characters.

```http
POST /api/carrier/v1/loads/<load-uuid>/pod
Authorization: Bearer <access-token>
X-Agency-Id: <agency-uuid>
X-Carrier-Id: <carrier-uuid>
X-Upload-Id: <submission-uuid>
X-Filename: POD-123.pdf
Content-Type: application/pdf

<raw PDF bytes>
```

```json
{"id":"<document-uuid>","load_id":"<load-uuid>","pod_status":"uploaded","filename":"POD-123.pdf"}
```

A successful replay returns `recovery` equal to `completed` or `already_completed`. A recoverable failure may provide `{"detail":{"message":"…","document_id":"…"}}`. Retry with the original upload ID, or call the recovery endpoint with the returned document ID and the original file. A new upload ID is reserved for a genuinely new submission, such as replacing a rejected document. If the client receives a conflict, reload the load and its POD list before retrying. The service uses a private, non-overwriting Storage path, validates file bytes again after upload, checks SHA-256, and signs the attestation on the server. The existing billing rule still requires a trusted, verified POD. Deleting/reviewing a POD and recording status changes are staff operations.

### HTTP errors

Most errors are `{"detail":"message"}`. FastAPI validation errors may return a `detail` array. POD recovery errors may return the object described above. Treat the HTTP status as the stable signal.

| Status | Android behavior |
|---|---|
| 400 | The selected workspace headers are absent or malformed. Rediscover workspaces. |
| 401 | Invalid or expired session. Refresh once, then send the user to sign-in if refresh fails. |
| 403 | Unverified email or authorization denied. Clear affected records, rediscover workspaces, and show that access is unavailable. |
| 404 | Resource is absent or outside the selected scope. |
| 409 | Business state or duplicate upload conflict. Reload the relevant record before retrying. |
| 413 / 415 / 422 | File size, MIME type, request parameter, extension or payload validation failure. |
| 503 | Configuration, provider, integrity, or temporary availability issue. Avoid creating a new upload identity when retrying. |

### TMS staff API

The Carrier Management UI uses the existing `Authorization: Bearer <staff-access-token>` and `X-Agency-Id` headers. Owners and Managers use GET or POST `/api/cloud/carriers/{carrier_id}/app-access`, or DELETE `/api/cloud/carriers/{carrier_id}/app-access/{user_id}`. POST accepts `{"email":"carrier@example.com"}`. Successful requests return 200 with `accounts:[{user_id,email,status,granted_at,revoked_at}]` and `history:[{user_id,email,action,at,actor_id}]`. Access statuses are `active`, `unavailable`, or `revoked`; audit actions are `granted` or `revoked`.

## Connect Android Studio

Add `android.permission.INTERNET` to your Android app manifest. Use Java's networking API or the project's existing HTTP client on a background executor. Store the TMS origin in a build-type setting so debug and release use different URLs. An example request with Android's Java APIs follows.

```java
URL url = new URL(tmsOrigin + "/api/carrier/v1/dashboard");
HttpURLConnection request = (HttpURLConnection) url.openConnection();
request.setRequestMethod("GET");
request.setConnectTimeout(10000);
request.setReadTimeout(15000);
request.setRequestProperty("Accept", "application/json");
request.setRequestProperty("Authorization", "Bearer " + accessToken);
request.setRequestProperty("X-Agency-Id", selectedAgencyId);
request.setRequestProperty("X-Carrier-Id", selectedCarrierId);
// Check getResponseCode(), read the input or error stream, and disconnect in finally.
```

- **Emulator.** Start the existing backend with `START_CLOUD_DEV.ps1` and use `http://10.0.2.2:8000` from the emulator. If Android blocks HTTP, allow it for the local debug configuration only. [Android emulator networking](https://developer.android.com/studio/run/emulator-networking-address)
- **Physical device.** For USB debugging, run `adb reverse tcp:8000 tcp:8000` and use `http://127.0.0.1:8000` from the device. Alternatively, use a Development HTTPS origin reachable by the device. Prefer HTTPS on shared networks. [Android network security configuration](https://developer.android.com/privacy-and-security/security-config)
- **Release.** Use the deployed TMS HTTPS origin, leave cleartext access disabled, and use the production Supabase Auth configuration returned by that origin. Do not treat Android Emulator or USB-only addresses as production URLs.

## Testing and deployment checklist

Run the offline suites from the root with the existing environment:

```powershell
.\.venv\Scripts\python.exe -B tests/run_final_offline.py
```

The carrier suites exercise mounted FastAPI HTTP routes with simulated Supabase responses, POD byte validation, hashing and retry behavior, staff UI state, PDF rendering, and workspace authorization response handling. The SQL scripts below run on PostgreSQL and roll back test data. Use only disposable Development accounts and records, configure the UUID placeholders at the top of each file, then execute the complete file.

1. `supabase/tests/carrier_app_access_rollback.sql` checks real grant and revocation, direct role separation, agency and carrier isolation, entitlement, and safe deletion.
2. `supabase/tests/carrier_app_reads_rollback.sql` exercises the existing assignment and invoice lifecycle RPCs and checks exact dashboard totals and mobile read visibility.
3. `supabase/tests/carrier_app_pod_rollback.sql` requires a disposable delivered load with pending POD status and a previously granted confirmed login. It checks reservation, duplicate protection, recovery, and staff-only review without uploading a Storage object.

For hosted acceptance, use a disposable Android login and complete the following on Development:

- Confirm delivery to an external email address, verify sign-in and refresh, and check that signup alone exposes no data.
- Grant access from two agencies. Compare dashboard, load, fleet, driver and invoice values against TMS, including results across multiple pages. Try unrelated agency/carrier combinations and unrelated record UUIDs. Verify draft/unnumbered invoice denial and official PDF downloads.
- Upload a valid PDF, JPEG and PNG across separate test loads. Interrupt a submission, retry with its original UUID, and verify that only one document appears. Review one upload as staff and reject another. Verify eligibility on an invoice preview and confirm that the carrier token cannot verify or reject anything.
- Confirm the carrier cannot create signed Storage upload or download URLs. Check that authorized authenticated downloads work before revocation, and are denied on subsequent calls after revocation, agency suspension, or subscription expiration.
- Confirm a new mobile role cannot read employee endpoints and that an unused carrier with no linked records is still deletable. Use approved staging records only.

### Troubleshooting

| Symptom | Check |
|---|---|
| Signup reports an email rate limit | Confirm that Supabase uses custom SMTP for external addresses and inspect its Auth rate-limit settings. [Supabase custom SMTP](https://supabase.com/docs/guides/auth/auth-smtp) |
| Login works but no workspace appears | Confirm that staff granted the verified email in the same Supabase project and that the agency, subscription and carrier link are active. |
| Grant returns 404 | Check the verified email, separate carrier Auth identity, and active agency-carrier relationship. |
| Mobile calls return 404 everywhere | Check the running server is in Supabase mode and the app uses the versioned base path. |
| Mobile database operations return 503 | Check migration installation, PostgREST schema reload, and readiness SQL. Review server/provider logs without printing auth headers. |
| Upload cannot complete | Check file type, original retry bytes, Storage operation-aware RLS, the private bucket, and matching server/Vault signing keys. [Supabase Storage policy helpers](https://supabase.com/docs/guides/storage/schema/helper-functions) |
| PDF detail unavailable for a historical invoice | Check whether the saved invoice satisfies the same integrity and issuance snapshot requirements as the TMS PDF. Do not regenerate billing from current carrier pricing. |
