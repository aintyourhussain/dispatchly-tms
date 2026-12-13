# Dispatchly TMS stability audit

December 12, 2026

## Findings and status

| Area | Status | Finding and action |
| --- | --- | --- |
| Workspace entry | FIX IMPLEMENTED BUT REQUIRES LIVE VERIFICATION | React showed the generic failure when it could not validate the platform context or the subsequent profile request, including invalid JSON, API errors, and identity mismatches. Every initial workspace entry then made a third authorization request. An otherwise valid Supabase sign-in could end at the login screen after a transient application-side failure. The platform-context response now supplies server-verified identity and entitled memberships. React uses it directly, retains a recoverable provider session in memory, and offers a retry. The original hosted response and exception remain unknown. |
| Groq extraction | VERIFIED FIXED for the request-budget defect. FIX IMPLEMENTED BUT REQUIRES LIVE VERIFICATION for the original 429 | The previous chunker allowed an estimated 8,000 document tokens before reserving the prompt and completion. A three-image batch used 6,144 image tokens before those allowances. The old endpoint could also return 429 from a shared or local upload quota, worker saturation or Groq. The original access log has no response body, provider request ID or quota headers, so the source of that occurrence remains unknown. The revised pipeline budgets the whole request, distinguishes the sources and caps retries. |
| Partial migration | REQUIRES DATABASE REPAIR when the live diagnostics confirm drift | The original migration uses CREATE TABLE IF NOT EXISTS and backfills only when a load has no stops. A partially created table can block the original migration, and a one-sided route cannot be reconstructed reliably from the header. The forward repair restores compatible missing policies and indexes and backfills only zero-stop loads. It aborts on incompatible definitions and preserves one-sided routes. The live schema and migration history require privileged read-only results. |
| Two-stop fallback | VERIFIED FIXED | The legacy fallback could discard facility, address, time and instructions if a two-stop route reached a missing stop RPC. The fallback now requires both stop endpoints and dates to match the header and carry no extra fields. Multipart import distinguishes missing stop support from missing private confirmation storage. |
| Broker confirmation | VERIFIED FIXED | A matching broker name with conflicting authority information could be treated as a proposed new broker. The editor now surfaces conflicts and requires an explicit selection in ambiguous cases. The existing transactional confirmed-import workflow saves the load, broker when required and private original document. |
| Dashboard | VERIFIED FIXED in browser fixtures | Optional dashboard failures and malformed totals are confined to their panels. The authorized workspace remains navigable. Dashboard and financial requests are bounded and cancellable. |
| Carrier API | VERIFIED FIXED at the HTTP contract level. BLOCKED BY ENVIRONMENT for device sign-off | Carrier read calls performed the same grant check in a standalone RPC and in the data RPC. The redundant RPC was removed. Supabase Auth verification and the grant check inside each read transaction remain in force. The versioned routes, explicit workspace check, registration, access management and POD workflows retain their contracts. Dispatchly Android source was unavailable in the accessible checkout and inspected Android Studio project. |
| Hosted business workflow | BLOCKED BY ENVIRONMENT | Offline fixtures exercised authorization, invoicing, payments, PDF rendering and POD. Staging identities and database access are needed for end-to-end hosted acceptance. |
| Promotion | REQUIRES USER AUTHORIZATION | Production database changes, push and deployment are pending. |

## Environment and measurements

- Windows, Node 26.13.1 and Python 3.12. Branch feature/midnight-command-tms started at commit 673ae78 with substantial user edits and untracked files, including the original multi-stop and shared-quota migrations. No commits or staging operations were performed.
- The development Supabase origin matches the locally linked project and its Auth health returned HTTP 200. Both Vercel origins returned HTTP 200 from public liveness and readiness. Unauthenticated platform-context requests returned HTTP 401 on both. Individual liveness observations were 3.08 s and 1.08 s. The Groq models API listed qwen/qwen3.8-27b for the configured key.
- A live synthetic five-page text PDF used one Groq request, with 747 prompt and 668 completion tokens. It returned the expected load number, gross rate, one intermediate delivery, and the delivery appointment on page five. The historical production request count and token usage are unavailable.
- Groq lists qwen/qwen3.8-27b as a preview model with a 131,072-token context, a 16,384-token output cap, JSON mode and text/image inputs. Provider documentation allows up to three images per request at 2,048 input tokens each. Dispatchly supports up to six images per OpenAI request; Groq remains limited to three. Published free limits are 30 requests/minute, 1,000 requests/day, 8,000 tokens/minute and 200,000 tokens/day. [Groq model card](https://console.groq.com/docs/model/qwen/qwen3.8-27b) · [Rate limits](https://console.groq.com/docs/rate-limits) · [Vision limits](https://console.groq.com/docs/vision)

| Measurement | Baseline | Revised |
| --- | ---: | ---: |
| Workspace authorization median / p95 | 238.5 / 245.8 ms | 78.5 / 79.6 ms |
| Browser requests / Supabase calls on initial authorization | 3 / 8 | 1 / 2 |
| Carrier load listing median / p95 | 113.1 / 127.1 ms | 79.2 / 92.3 ms |
| Supabase calls per carrier load listing | 3 | 2 |
| Initial JavaScript, raw / gzip | 302.91 / 97.08 kB | 304.61 / 97.58 kB |
| Successful same-process repeat within five minutes | One or more provider requests | Zero |
| Fourteen scan-only pages before retries | Five groups, with three-image groups above the current token budget | Seven groups, with up to two images per group |

Warm measurements use 20 ASGI samples and a deterministic 35 ms stub delay. These exclude the browser, real network and database. Dashboard and load-list medians in the same revised fixture were 116.9 ms and 121.1 ms. Fresh import medians varied from 1.14 to 2.81 s under different concurrent workloads. Those samples cannot establish a cold-start improvement. Actual database query durations, device rendering, production financial report/PDF latency, hosting region and function-plan settings remain unmeasured.

## API behavior and limits

- GET /api/cloud/platform/context still uses the bearer session. Its response now includes user_id and email alongside platform_admin and memberships. The identity comes from Supabase Auth and entitlements come from the platform RPC. React rechecks the selected agency on switches, focus and a timer. The original profile and agency-check endpoints remain available.
- POST /api/cloud/rate-confirmation/extract still requires the bearer session, agency header, X-AI-Consent: yes and a supported file type. Owners and managers retain access. Responses are private review drafts. Additional stops can carry source page, sequence, city, state, ZIP, timezone, contact and reference for review. The load API persists the existing stop fields. X-AI-Reextract: yes requests fresh processing.
- Supabase reserves one live lease per agency/document fingerprint and enforces four uncached uploads per agency/user per minute. A completed draft cache lasts five minutes in the processing instance. Provider limits still apply to the full account. Short Retry-After waits receive at most two retries. Daily exhaustion returns immediately. Long scan-heavy documents can hit the synchronous deadline or provider quota. Partial chunk recovery across serverless instances and durable processing are outside this release. The editor shows a combined reading and extraction state and preserves the selected file while the editor stays open.
- Access and refresh tokens stay in memory. A full browser reload or restart preserves the requested route and requires sign-in. During an open session, a rejected token can trigger serialized renewal.
- The app accepts up to 6 MiB per extraction. The standard Vercel Functions request cap is 4.5 MB, including multipart overhead during confirmed import. Larger files depend on the actual deployment configuration or another supported upload path. [Vercel Functions limits](https://vercel.com/docs/functions/limitations)

## Verification

- Baseline offline runner passed 31 of 31 scripts. Final offline runner with legacy browser coverage passed 32 of 32. Direct unittest discovery was unsuitable for this checkout because some scripts run at import and expect a specified database mode or Chromium path. The QA-only driver and connection for the external PostgreSQL race suite were unavailable. Frontend lint, type checking, five Node unit tests and the production build passed.
- React Chromium fixtures covered retry after a workspace setup failure without another password sign-in, token renewal, agency switch and revocation, page refresh and a dashboard failure. They also exercised shipment, broker import, POD, team, onboarding, platform administration and finance UI workflows.
- Four isolated PostgreSQL suites covered multi-stop installation, compatible partial schema repair, incorrect-column rejection, idempotent backfill, preserved IDs and invoice/POD fixtures, cross-tenant read denial, shared extraction leases, transactional confirmed imports, employee activation and exact-cent operations reports.
- Mocked API suites covered financial and document security cases including percentage/flat fees, invoice preview/draft/issuance, partial and full payments, voids, PDF views, POD reservation and recovery, role denial and tenant scoping. Groq regression fixtures covered text PDFs from 1 to 25 pages, scanned and mixed files, order and reconciliation, invalid keys/models, timeouts, quotas, duplicate processing and retry behavior.

## Database and release order

1. Run [the read-only diagnostic SQL](../supabase/admin/stability_schema_diagnostics.sql) in the intended Supabase SQL Editor. Save the catalog outputs and the Migration versions and Route counts messages. If the editor displays only one result, run the catalog statements individually and run the final DO block in its read-only transaction.
2. Compare the live objects with 20261124000700_platform_administration.sql, 20261125000600_agency_dashboard.sql, 20261209000100_multistop_loads.sql and 20261209000200_shared_ai_extraction_quota.sql. Apply pending migrations in repository order on a clean staging project. If production contains incompatible partial objects, reconcile their exact definitions before attempting the original migration or recording a migration version. Leave the original SQL files intact.
3. Once the canonical multi-stop and quota migrations are verified, stage 20261212000100_reconcile_legacy_load_stops.sql followed by 20261212000200_ai_extraction_document_leases.sql. Re-run diagnostics and verify the effects. If one-sided routes exist, recover their intended order from source confirmations before separately repairing them.
4. Use DISPATCHLY_ENV=production, DISPATCHLY_AUTH_MODE=supabase, SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY and DISPATCHLY_POD_ATTESTATION_KEY_B64 on the backend. Match the POD key with Vault. Use DISPATCHLY_AI_PROVIDER=groq, GROQ_MODEL=qwen/qwen3.8-27b and a server-only GROQ_API_KEY. Existing recovery, employee activation and PDF-bound settings are documented in the environment example.
5. Review git branch --show-current, git status --short, git diff --check and git diff. The branch has preexisting edits in some of the same files. Stage reviewed hunks with git add -p and use git add with explicit paths for reviewed new files. Check git diff --cached --check and git diff --cached --stat.
6. Run the project build, type check, lint, frontend unit tests, offline backend runner, React browser suite and isolated SQL tests before promotion. Preview the backend first. Point a separate frontend preview's rewrites to the staging backend. Verify health, readiness, authenticated workspace, a full staging business workflow and carrier device access with authorized staging identities.
7. After explicit approval, commit the reviewed changes and push with git push -u origin feature/midnight-command-tms. Promote database prerequisites, the backend, then the frontend. A frontend expecting the identity fields requires the revised backend. Roll back frontend first and backend second. Leave forward schema changes and business records in place during application rollback.

## Files changed in this pass

- Backend: cloud_admin.py, cloud_platform.py, cloud_rate_confirmation.py, cloud_load_write.py, cloud_carrier_app_auth.py, cloud_carrier_app_read.py and supabase_http.py.
- Frontend: frontend/src/Auth.tsx, Workspace.tsx, Dashboard.tsx, api.ts and ops-load-editor.tsx.
- Database: supabase/admin/stability_schema_diagnostics.sql, 20261212000100_reconcile_legacy_load_stops.sql and 20261212000200_ai_extraction_document_leases.sql.
- Verification: scripts/benchmark_dispatchly.py, tests/test_platform_admin.py, test_final_cloud_admin_ai.py, test_carrier_app_reads.py, test_react_browser.py, test_task6c3e_loads.py, test_load_stop_reconciliation.cjs and test_ai_extraction_leases.cjs.
- Documentation: docs/AI_RATE_CONFIRMATION.md and this report.
