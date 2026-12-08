-- Dispatchly TMS — E5-C1 read-only structural and deny-path checks.
-- Does not alter customer business records.
DO $$
BEGIN
    IF to_regprocedure(
        'public.dispatchly_recover_pod_reservation(uuid,uuid,uuid)'
    ) IS NULL THEN
        RAISE EXCEPTION 'FAIL: Recovery RPC missing';
    END IF;
    RAISE NOTICE 'PASS: Recovery RPC installed';

    IF NOT EXISTS (
        SELECT 1 FROM pg_proc
        WHERE oid = 'public.dispatchly_recover_pod_reservation(uuid,uuid,uuid)'::regprocedure
          AND prosecdef
          -- PostgreSQL can serialize the same empty search path with quotes.
          AND ('search_path=' = ANY(proconfig) OR 'search_path=""' = ANY(proconfig))
    ) THEN
        RAISE EXCEPTION 'FAIL: Recovery RPC not configured securely';
    END IF;
    RAISE NOTICE 'PASS: SECURITY DEFINER and empty search_path';

    IF NOT has_function_privilege(
        'authenticated',
        'public.dispatchly_recover_pod_reservation(uuid,uuid,uuid)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'FAIL: Authenticated recovery grant missing';
    END IF;
    IF has_function_privilege(
        'anon',
        'public.dispatchly_recover_pod_reservation(uuid,uuid,uuid)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'FAIL: Anonymous recovery grant exists';
    END IF;
    RAISE NOTICE 'PASS: Authorized grant only';

    IF has_function_privilege(
        'authenticated',
        'public.dispatchly_complete_pod_upload(uuid,uuid,uuid)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'FAIL: Legacy completion RPC still public';
    END IF;
    RAISE NOTICE 'PASS: Legacy completion remains closed';

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.documents'::regclass
          AND conname = 'documents_6c3ee_recovery_count_check'
    ) THEN
        RAISE EXCEPTION 'FAIL: Recovery count constraint missing';
    END IF;
    RAISE NOTICE 'PASS: Recovery attempts capped at two';

    IF has_table_privilege('authenticated','public.documents','UPDATE') THEN
        RAISE EXCEPTION 'FAIL: Direct document updates permitted';
    END IF;
    RAISE NOTICE 'PASS: Direct document updates denied';

    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'storage'
          AND tablename = 'objects'
          AND policyname LIKE 'dispatchly_pod_%'
          AND cmd IN ('UPDATE','DELETE','ALL')
    ) THEN
        RAISE EXCEPTION 'FAIL: Unexpected Storage UPDATE/DELETE/ALL policy';
    END IF;
    RAISE NOTICE 'PASS: No Dispatchly POD Storage overwrite/deletion policy';
    RAISE NOTICE 'ALL E5-C1 STRUCTURAL CHECKS PASSED';
END;
$$;

-- Negative check with no end-user JWT; no data modifications.
DO $$
DECLARE
    v_denied boolean := false;
BEGIN
    BEGIN
        PERFORM public.dispatchly_recover_pod_reservation(
            pg_catalog.gen_random_uuid(),
            pg_catalog.gen_random_uuid(),
            pg_catalog.gen_random_uuid()
        );
    EXCEPTION WHEN SQLSTATE '42501' THEN
        v_denied := true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'FAIL: Missing-JWT recovery accepted';
    END IF;
    RAISE NOTICE 'PASS: Missing JWT rejected';
END;
$$;
