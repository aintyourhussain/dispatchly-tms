-- Dispatchly TMS / 6C.3E-E5-D1
-- DEVELOPMENT ONLY. READ-ONLY structural and data-integrity preflight.
-- Nothing here writes business data, Storage, or Vault.
-- Do not use this script as a substitute for actual concurrent JWT tests.

BEGIN TRANSACTION READ ONLY;

DO $audit$
DECLARE
    v_sig text;
    v_table text;
    v_count bigint;
    v_security_definer boolean;
    v_legacy bigint;
    v_def text;
    v_trig text;
    v_path text[];
BEGIN
    -- 1. Required database objects and authentication boundaries.
    FOREACH v_sig IN ARRAY ARRAY[
        'public.dispatchly_reserve_pod_upload(uuid,uuid,text,text,bigint)',
        'public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)',
        'public.dispatchly_recover_pod_reservation(uuid,uuid,uuid)',
        'public.dispatchly_verify_pod(uuid,uuid,uuid)',
        'public.dispatchly_reject_pod(uuid,uuid,uuid,text)'
    ] LOOP
        IF to_regprocedure(v_sig) IS NULL THEN
            RAISE EXCEPTION 'FAIL: Missing required RPC: %', v_sig;
        END IF;
        IF NOT has_function_privilege('authenticated', v_sig, 'EXECUTE') THEN
            RAISE EXCEPTION 'FAIL: Authenticated grant missing: %', v_sig;
        END IF;
        IF has_function_privilege('anon', v_sig, 'EXECUTE') THEN
            RAISE EXCEPTION 'FAIL: Anonymous EXECUTE exposed: %', v_sig;
        END IF;
        SELECT p.prosecdef, p.proconfig
          INTO STRICT v_security_definer, v_path
          FROM pg_proc p
         WHERE p.oid = to_regprocedure(v_sig);
        IF NOT v_security_definer OR NOT ('search_path=' = ANY(COALESCE(v_path, ARRAY[]::text[]))) THEN
            RAISE EXCEPTION 'FAIL: RPC requires SECURITY DEFINER and empty search_path: %', v_sig;
        END IF;
    END LOOP;
    RAISE NOTICE 'PASS: Required authenticated-only, SECURITY DEFINER POD RPCs exist';

    IF to_regprocedure('public.dispatchly_complete_pod_upload(uuid,uuid,uuid)') IS NULL THEN
        RAISE EXCEPTION 'FAIL: Internal legacy completion helper missing';
    END IF;
    IF has_function_privilege('anon',
        'public.dispatchly_complete_pod_upload(uuid,uuid,uuid)', 'EXECUTE')
       OR has_function_privilege('authenticated',
        'public.dispatchly_complete_pod_upload(uuid,uuid,uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL: Legacy metadata-only completion RPC callable';
    END IF;
    RAISE NOTICE 'PASS: Legacy completion RPC is not available to API user roles';

    -- 2. RLS is enabled on agency-scoped records.
    FOREACH v_table IN ARRAY ARRAY[
        'public.loads', 'public.documents', 'public.load_events',
        'public.invoices', 'public.invoice_lines'
    ] LOOP
        IF to_regclass(v_table) IS NULL THEN
            RAISE EXCEPTION 'FAIL: Missing agency-scoped table %', v_table;
        END IF;
        IF NOT EXISTS (
            SELECT 1 FROM pg_class
            WHERE oid = to_regclass(v_table) AND relrowsecurity
        ) THEN
            RAISE EXCEPTION 'FAIL: RLS disabled for %', v_table;
        END IF;
    END LOOP;
    RAISE NOTICE 'PASS: RLS enabled on loads, documents, events and invoice tables';

    -- Users should not directly edit trusted POD document rows.
    IF has_table_privilege('authenticated', 'public.documents', 'UPDATE')
       OR has_table_privilege('authenticated', 'public.documents', 'DELETE') THEN
        RAISE EXCEPTION 'FAIL: Authenticated direct POD document UPDATE/DELETE grant exists';
    END IF;
    RAISE NOTICE 'PASS: Authenticated users cannot directly update/delete POD documents';

    -- 3. Trusted verification and billing triggers must exist and be enabled.
    FOREACH v_trig IN ARRAY ARRAY[
        'documents_6c3ee_trusted_pod_guard',
        'loads_6c3ee_attested_pod_guard',
        'invoice_lines_6c3ee_require_pod',
        'invoices_6c3ee_guard_pod_issuance'
    ] LOOP
        IF NOT EXISTS (
            SELECT 1 FROM pg_trigger
            WHERE tgname = v_trig AND NOT tgisinternal
              AND tgenabled IN ('O','A')
        ) THEN
            RAISE EXCEPTION 'FAIL: Missing/disabled trusted POD or billing trigger: %', v_trig;
        END IF;
    END LOOP;
    RAISE NOTICE 'PASS: POD state and billing triggers installed/enabled';

    IF to_regprocedure('dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)') IS NULL THEN
        RAISE EXCEPTION 'FAIL: Verified POD billing eligibility helper missing';
    END IF;
    v_def := pg_get_functiondef(
        'dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)'::regprocedure
    );
    IF position('attestation_version' IN v_def) = 0
       OR position('validation_sha256' IN v_def) = 0
       OR position('server_validated_at' IN v_def) = 0
       OR position('storage.objects' IN v_def) = 0 THEN
        RAISE EXCEPTION 'FAIL: Billing eligibility function lacks required attestation/storage conditions';
    END IF;
    FOREACH v_sig IN ARRAY ARRAY[
        'dispatchly_private.guard_pod_invoice_line()',
        'dispatchly_private.guard_invoice_pod_issuance()'
    ] LOOP
        IF to_regprocedure(v_sig) IS NULL THEN
            RAISE EXCEPTION 'FAIL: Billing guard function missing: %', v_sig;
        END IF;
        IF position('load_has_verified_pod' IN
            pg_get_functiondef(to_regprocedure(v_sig))) = 0 THEN
            RAISE EXCEPTION 'FAIL: Billing guard does not call attested POD eligibility: %', v_sig;
        END IF;
    END LOOP;
    RAISE NOTICE 'PASS: Both billing guards rely on trusted POD eligibility';

    -- 4. Storage and Vault exposure.
    IF NOT EXISTS (
        SELECT 1 FROM storage.buckets
        WHERE id = 'dispatchly-documents' AND public IS FALSE
    ) THEN
        RAISE EXCEPTION 'FAIL: POD bucket must exist and remain private';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'storage' AND tablename = 'objects'
          AND policyname = 'dispatchly_pod_reserved_validation_read'
          AND cmd = 'SELECT'
    ) THEN
        RAISE EXCEPTION 'FAIL: Restricted reserved-file read-back policy missing';
    END IF;
    IF to_regclass('vault.decrypted_secrets') IS NOT NULL AND (
        has_table_privilege('anon', 'vault.decrypted_secrets', 'SELECT')
        OR has_table_privilege('authenticated', 'vault.decrypted_secrets', 'SELECT')
    ) THEN
        RAISE EXCEPTION 'FAIL: Vault secrets readable by application users';
    END IF;
    RAISE NOTICE 'PASS: Private POD Storage and Vault secrecy checks';

    -- 5. Recovery count check.
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.documents'::regclass
          AND conname = 'documents_6c3ee_recovery_count_check'
          AND convalidated
    ) THEN
        RAISE EXCEPTION 'FAIL: Bounded recovery count constraint missing/unvalidated';
    END IF;
    RAISE NOTICE 'PASS: Recovery-count constraint exists';

    -- 6. Inspect historical PODs without blocking deployment solely for legacy data.
    SELECT count(*) INTO v_legacy
    FROM public.documents d
    WHERE d.kind = 'pod' AND d.pod_state = 'verified'
      AND (
          d.validation_sha256 IS NULL
          OR d.server_validated_at IS NULL
          OR d.attestation_version IS DISTINCT FROM 1
      );
    RAISE NOTICE 'INFO: Historical verified PODs without attestation: %', v_legacy;

    SELECT count(*) INTO v_count
    FROM public.documents d
    WHERE d.kind = 'pod' AND d.pod_state IN ('uploaded','verified')
      AND NOT EXISTS (
          SELECT 1 FROM storage.objects o
          WHERE o.bucket_id = d.bucket_id AND o.name = d.object_path
      );
    IF v_count > 0 THEN
        RAISE WARNING 'AUDIT: % finalized PODs have no matching Storage object; investigate', v_count;
    ELSE
        RAISE NOTICE 'PASS: All finalized PODs have Storage objects';
    END IF;

    -- 7. A currently issued/paid load-linked invoice must never rely on an untrusted POD.
    SELECT count(*) INTO v_count
    FROM public.invoices i
    JOIN public.invoice_lines il
      ON il.invoice_id = i.id AND il.agency_id = i.agency_id
     AND il.carrier_id = i.carrier_id
    JOIN public.loads l
      ON l.id = il.load_id AND l.agency_id = il.agency_id
     AND l.carrier_id = il.carrier_id
    WHERE i.status IN ('issued','paid')
      AND il.load_id IS NOT NULL
      AND il.voided_at IS NULL
      AND NOT dispatchly_private.load_has_verified_pod(
          l.agency_id, l.carrier_id, l.id
      );
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'FAIL: % issued/paid load-linked invoice lines lack trusted verified POD', v_count;
    END IF;
    RAISE NOTICE 'PASS: No issued/paid load-linked invoice line depends on an untrusted POD';
    RAISE NOTICE 'ALL E5-D1 SECURITY PREFLIGHT CHECKS PASSED';
END;
$audit$;

-- Review ALL policies that affect Storage objects (including generic policies).
-- This output is informational, not a proof of non-overwrite by itself.
SELECT policyname, cmd, roles, permissive, qual, with_check
FROM pg_policies
WHERE schemaname = 'storage' AND tablename = 'objects'
ORDER BY policyname;

-- Review all public POD-related RPCs, including unexpected endpoints.
SELECT n.nspname AS function_schema,
       p.proname AS function_name,
       p.prosecdef AS security_definer,
       has_function_privilege('anon', p.oid, 'EXECUTE') AS anon_execute,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') AS authenticated_execute
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND (p.proname ILIKE '%pod%' OR p.proname ILIKE '%invoice%')
ORDER BY p.proname;

-- Find loads with more than one simultaneously active POD document/reservation.
SELECT agency_id, load_id, count(*) AS active_pod_count
FROM public.documents
WHERE kind = 'pod'
  AND (
      pod_state IN ('uploaded','verified')
      OR (pod_state = 'reserved' AND reservation_expires_at > now())
  )
GROUP BY agency_id, load_id
HAVING count(*) > 1
ORDER BY active_pod_count DESC
LIMIT 25;

COMMIT;
