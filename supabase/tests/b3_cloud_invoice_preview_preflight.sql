-- Dispatchly TMS — B3 read-only structural verification (Development)
-- No writes or business-record changes.

DO $checks$
DECLARE
    v_rpc regprocedure := to_regprocedure(
        'public.dispatchly_preview_draft_invoice(uuid,uuid,date,date)'
    );
    v_def text;
    v_pro record;
BEGIN
    IF v_rpc IS NULL THEN
        RAISE EXCEPTION 'FAIL: B3 preview RPC missing';
    END IF;
    SELECT prosecdef, provolatile, proconfig
    INTO v_pro
    FROM pg_proc WHERE oid = v_rpc;

    IF NOT v_pro.prosecdef THEN
        RAISE EXCEPTION 'FAIL: B3 preview must be SECURITY DEFINER';
    END IF;
    IF v_pro.provolatile <> 's' THEN
        RAISE EXCEPTION 'FAIL: B3 preview must be STABLE (read only)';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM unnest(v_pro.proconfig) AS c
        WHERE c = 'search_path='
    ) THEN
        RAISE EXCEPTION 'FAIL: B3 preview must use an empty search_path';
    END IF;
    IF has_function_privilege('anon', v_rpc::text, 'EXECUTE')
       OR EXISTS (
           SELECT 1
           FROM pg_proc p,
                LATERAL aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) acl
           WHERE p.oid = v_rpc
             AND acl.grantee = 0
             AND acl.privilege_type = 'EXECUTE'
       )
    THEN
        RAISE EXCEPTION 'FAIL: Anonymous/Public can execute B3 preview';
    END IF;
    IF NOT has_function_privilege('authenticated', v_rpc::text, 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL: Authenticated cannot execute B3 preview';
    END IF;

    v_def := pg_get_functiondef(v_rpc);
    IF position('dispatchly_private.has_role' IN v_def) = 0
       OR position('dispatchly_private.can_access_carrier' IN v_def) = 0
       OR position('dispatchly_private.load_has_verified_pod' IN v_def) = 0
       OR position('pg_catalog.round' IN v_def) = 0
       OR position('period_overlaps_existing_invoice' IN v_def) = 0
       OR position('load_already_invoiced' IN v_def) = 0
    THEN
        RAISE EXCEPTION 'FAIL: Security, fee calculation, or billing conflict rule missing';
    END IF;
    IF to_regprocedure('public.dispatchly_create_draft_invoice(uuid,uuid,date,date)') IS NULL THEN
        RAISE EXCEPTION 'FAIL: B2 create RPC missing';
    END IF;
    RAISE NOTICE 'PASS: B3 authenticated-only, authorized, read-only, secured preview RPC';
    RAISE NOTICE 'PASS: B2 draft creation and E5 trusted POD eligibility present';
    RAISE NOTICE 'ALL B3 PREVIEW STRUCTURAL CHECKS PASSED';
END;
$checks$;

SELECT
    proname,
    CASE provolatile WHEN 's' THEN 'STABLE' WHEN 'v' THEN 'VOLATILE' ELSE 'IMMUTABLE' END
        AS function_volatility,
    prosecdef AS security_definer,
    proconfig AS function_config
FROM pg_proc
WHERE oid = 'public.dispatchly_preview_draft_invoice(uuid,uuid,date,date)'::regprocedure;
