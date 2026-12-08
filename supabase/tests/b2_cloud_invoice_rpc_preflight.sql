-- Dispatchly TMS B2.2 SQL structural / security preflight — read-only.
-- Run after migration 20261124000100, DEVELOPMENT only.
BEGIN TRANSACTION READ ONLY;
DO $audit$
DECLARE
    f text;
BEGIN
    IF to_regprocedure('public.dispatchly_create_draft_invoice(uuid,uuid,date,date)') IS NULL THEN
        RAISE EXCEPTION 'FAIL: Cloud draft invoice RPC missing';
    END IF;
    IF has_function_privilege('anon',
        'public.dispatchly_create_draft_invoice(uuid,uuid,date,date)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL: Anonymous user can execute invoice RPC';
    END IF;
    IF NOT has_function_privilege('authenticated',
        'public.dispatchly_create_draft_invoice(uuid,uuid,date,date)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL: Authenticated users cannot execute invoice RPC';
    END IF;
    SELECT pg_get_functiondef(
        'public.dispatchly_create_draft_invoice(uuid,uuid,date,date)'::regprocedure
    ) INTO f;
    IF NOT EXISTS (
        SELECT 1 FROM pg_proc
        WHERE oid = 'public.dispatchly_create_draft_invoice(uuid,uuid,date,date)'::regprocedure
          AND prosecdef = true
          AND EXISTS (
              SELECT 1 FROM pg_catalog.unnest(proconfig) AS config(value)
              WHERE config.value IN ('search_path=', 'search_path=""')
          )
    ) THEN
        RAISE EXCEPTION 'FAIL: Invoice RPC must be SECURITY DEFINER with empty search_path';
    END IF;
    IF position('has_role' IN f) = 0
       OR position('can_access_carrier' IN f) = 0
       OR position('load_has_verified_pod' IN f) = 0
       OR position('FOR UPDATE' IN upper(f)) = 0
       OR position('weekly_flat' IN f) = 0
       OR position('An active invoice already overlaps' IN f) = 0 THEN
        RAISE EXCEPTION 'FAIL: RPC lacks expected authorization, POD or duplicate-period logic';
    END IF;
    IF has_table_privilege('authenticated','public.invoices','INSERT')
       OR has_table_privilege('authenticated','public.invoice_lines','INSERT') THEN
        RAISE EXCEPTION 'FAIL: Direct invoice inserts granted to authenticated';
    END IF;
    RAISE NOTICE 'PASS: Function exists and excludes anon';
    RAISE NOTICE 'PASS: Authorized RPC uses role + carrier + trusted-POD checks';
    RAISE NOTICE 'PASS: Direct authenticated invoice INSERT unavailable';
    RAISE NOTICE 'ALL B2 CLOUD INVOICE STRUCTURAL CHECKS PASSED';
END;
$audit$;
COMMIT;
