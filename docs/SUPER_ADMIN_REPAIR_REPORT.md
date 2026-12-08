# Super Admin repair

The configured development REST API returned `PGRST202` for agency search and agency dashboard totals. Platform context, listing, history and plans returned permission denial to the anonymous probe, which establishes that the functions are visible to REST. Live administrator authentication and allowlist membership could not be verified without a signed-in administrator session.

The unfiltered register now falls back to the existing platform list only on the specific missing-search response. Both RPCs enforce the database platform allowlist. The adapter preserves keyset pagination. Filtered requests show a setup message and still require `20261125000200_platform_agency_search.sql`. Agency totals require `20261125000600_agency_dashboard.sql`. In the SQL Editor verify both signatures with `to_regprocedure` before applying missing migrations. If already installed, reload the PostgREST schema cache.

Verify a dedicated, confirmed Auth user in the configured project. In the privileged SQL Editor, put that user's Auth UUID into `supabase/admin/bootstrap_platform_admin.sql`. It now starts with a null target and requires an explicit choice. Run it only for the intended administrator and sign in at the normal TMS URL.

Mocked API and Chromium tests passed for the protected register, the fallback contract, agency-owner redirect, applicant review, approval and payment recording. Hosted approval, rejection, suspension, renewal and trial expiry require an authorized Development exercise.
