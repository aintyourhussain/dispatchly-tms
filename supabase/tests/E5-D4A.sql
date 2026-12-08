-- Dispatchly TMS / Task 6C.3E-E5-D4A
-- FINAL POD SECURITY ACCEPTANCE — READ-ONLY, DEVELOPMENT ONLY.
-- Based on E5-B3B / E5-C1 / E5-D1 / E5-D3 migrations and checks.
-- No creates, updates, deletes, grants, storage writes or Vault reads.
-- Structural checks are NOT a substitute for E5-D4B real JWT tests.

BEGIN TRANSACTION READ ONLY;

DO $audit$
DECLARE
    v_sig text;
    v_table text;
    v_trigger text;
    v_count bigint;
    v_legacy bigint;
BEGIN
    -- 1: Trusted/legacy function EXECUTE boundary.
    IF to_regprocedure('public.dispatchly_complete_pod_upload(uuid,uuid,uuid)') IS NULL THEN
        RAISE EXCEPTION 'FAIL: Existing internal completion helper missing; inspect migration history';
    END IF;
    IF has_function_privilege('anon',
           'public.dispatchly_complete_pod_upload(uuid,uuid,uuid)', 'EXECUTE')
       OR has_function_privilege('authenticated',
           'public.dispatchly_complete_pod_upload(uuid,uuid,uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'FAIL: Legacy metadata-only POD completion is exposed';
    END IF;

    FOREACH v_sig IN ARRAY ARRAY[
        'public.dispatchly_reserve_pod_upload(uuid,uuid,text,text,bigint)',
        'public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)',
        'public.dispatchly_recover_pod_reservation(uuid,uuid,uuid)',
        'public.dispatchly_verify_pod(uuid,uuid,uuid)',
        'public.dispatchly_reject_pod(uuid,uuid,uuid,text)'
    ] LOOP
        IF to_regprocedure(v_sig) IS NULL THEN
            RAISE EXCEPTION 'FAIL: Required POD RPC is missing: %', v_sig;
        END IF;
        IF NOT has_function_privilege('authenticated', v_sig, 'EXECUTE')
           OR has_function_privilege('anon', v_sig, 'EXECUTE') THEN
            RAISE EXCEPTION 'FAIL: POD RPC grant mismatch: %', v_sig;
        END IF;
        IF NOT EXISTS (
            SELECT 1 FROM pg_proc p
            WHERE p.oid = to_regprocedure(v_sig)
              AND p.prosecdef
              AND 'search_path=' = ANY(COALESCE(p.proconfig, ARRAY[]::text[]))
        ) THEN
            RAISE EXCEPTION 'FAIL: POD RPC SECURITY DEFINER/search_path mismatch: %', v_sig;
        END IF;
    END LOOP;
    RAISE NOTICE 'PASS D4-01: Legacy RPC closed; authorized RPCs use restricted grants';

    -- 2: Direct data writes must not bypass the approved RPC/trigger routes.
    FOREACH v_table IN ARRAY ARRAY[
        'public.loads', 'public.documents', 'public.load_events',
        'public.invoices', 'public.invoice_lines'
    ] LOOP
        IF to_regclass(v_table) IS NULL OR NOT EXISTS (
            SELECT 1 FROM pg_class c
            WHERE c.oid = to_regclass(v_table) AND c.relrowsecurity
        ) THEN
            RAISE EXCEPTION 'FAIL: Missing table or missing RLS: %', v_table;
        END IF;
    END LOOP;
    IF has_table_privilege('authenticated','public.documents','UPDATE')
       OR has_table_privilege('authenticated','public.documents','DELETE')
       OR has_table_privilege('authenticated','public.invoice_lines','INSERT')
       OR has_table_privilege('authenticated','public.invoice_lines','UPDATE')
       OR has_table_privilege('authenticated','public.invoices','INSERT')
       OR has_table_privilege('authenticated','public.invoices','UPDATE') THEN
        RAISE EXCEPTION 'FAIL: Direct POD/billing writes granted to authenticated; review permissions';
    END IF;
    RAISE NOTICE 'PASS D4-02: RLS enabled and no direct authenticated POD/billing write grants';

    -- 3: Trusted document state, load state and billing triggers.
    FOREACH v_trigger IN ARRAY ARRAY[
        'documents_6c3ee_trusted_pod_guard',
        'loads_6c3ee_attested_pod_guard',
        'invoice_lines_6c3ee_require_pod',
        'invoices_6c3ee_guard_pod_issuance'
    ] LOOP
        IF NOT EXISTS (
            SELECT 1 FROM pg_trigger t
            WHERE t.tgname = v_trigger AND NOT t.tgisinternal
              AND t.tgenabled IN ('O','A')
        ) THEN
            RAISE EXCEPTION 'FAIL: Missing or inactive critical trigger: %', v_trigger;
        END IF;
    END LOOP;
    IF to_regprocedure('dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)') IS NULL
       OR NOT EXISTS (
           SELECT 1
           FROM pg_proc p
           WHERE p.oid = 'dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)'::regprocedure
             AND position('validation_sha256' IN pg_get_functiondef(p.oid)) > 0
             AND position('attestation_version' IN pg_get_functiondef(p.oid)) > 0
             AND position('storage.objects' IN pg_get_functiondef(p.oid)) > 0
       ) THEN
        RAISE EXCEPTION 'FAIL: Trusted POD eligibility helper missing or weakened';
    END IF;
    RAISE NOTICE 'PASS D4-03: POD and billing guards enabled';

    -- 4: Storage/Vault/recovery bounds.
    IF NOT EXISTS (
        SELECT 1 FROM storage.buckets
        WHERE id = 'dispatchly-documents' AND public IS FALSE
    ) THEN
        RAISE EXCEPTION 'FAIL: POD bucket is not private';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'storage' AND tablename = 'objects'
          AND policyname = 'dispatchly_pod_reserved_validation_read'
          AND cmd = 'SELECT'
    ) THEN
        RAISE EXCEPTION 'FAIL: Reserved-file validation read policy missing';
    END IF;
    IF to_regclass('vault.decrypted_secrets') IS NULL THEN
        RAISE EXCEPTION 'FAIL: Vault decrypted_secrets view missing';
    END IF;
    IF has_table_privilege('anon','vault.decrypted_secrets','SELECT')
       OR has_table_privilege('authenticated','vault.decrypted_secrets','SELECT') THEN
        RAISE EXCEPTION 'FAIL: Vault signing secrets are exposed';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.documents'::regclass
          AND conname = 'documents_6c3ee_recovery_count_check'
          AND convalidated
    ) THEN
        RAISE EXCEPTION 'FAIL: POD recovery bound missing';
    END IF;
    SELECT count(*) INTO v_count FROM public.documents
    WHERE kind='pod' AND (pod_recovery_count NOT BETWEEN 0 AND 2);
    IF v_count > 0 THEN
        RAISE EXCEPTION 'FAIL: % POD reservations exceed recovery bounds', v_count;
    END IF;
    RAISE NOTICE 'PASS D4-04: Private Storage, Vault restrictions and recovery bound';

    -- 5: Real stored verified attestations must match their load and canonical path.
    SELECT count(*) INTO v_count
    FROM public.documents d
    LEFT JOIN public.loads l
      ON l.id=d.load_id AND l.agency_id=d.agency_id
     AND l.carrier_id=d.carrier_id
    LEFT JOIN storage.objects o
      ON o.bucket_id=d.bucket_id AND o.name=d.object_path
    WHERE d.kind='pod' AND d.pod_state='verified'
      AND d.attestation_version=1
      AND (
          l.id IS NULL OR l.status <> 'delivered'
          OR l.pod_status <> 'verified'
          OR o.id IS NULL
          OR d.validation_sha256 IS NULL
          OR d.validation_sha256 !~ '^[0-9a-f]{64}$'
          OR d.server_validated_at IS NULL
          OR d.verified_at IS NULL
          OR d.reviewed_at IS NULL
          OR d.reviewed_by IS NULL
      );
    IF v_count > 0 THEN
        RAISE EXCEPTION 'FAIL: % attested verified PODs inconsistent with loads/Storage', v_count;
    END IF;
    SELECT count(*) INTO v_count
    FROM public.documents d
    WHERE d.kind='pod' AND d.attestation_version=1
      AND d.pod_state IN ('uploaded','verified')
      AND d.object_path IS DISTINCT FROM (
          d.agency_id::text || '/' || d.carrier_id::text || '/' ||
          d.load_id::text || '/' || d.id::text ||
          CASE d.mime_type WHEN 'application/pdf' THEN '.pdf'
               WHEN 'image/jpeg' THEN '.jpg'
               WHEN 'image/png' THEN '.png'
               ELSE '__unknown__' END
      );
    IF v_count > 0 THEN
        RAISE EXCEPTION 'FAIL: % attested PODs have noncanonical Storage paths', v_count;
    END IF;
    RAISE NOTICE 'PASS D4-05: Attested verified PODs and object paths are consistent';

    -- 6: No issued/paid invoice depends on an untrusted POD; no double charge.
    SELECT count(*) INTO v_count
    FROM public.invoice_lines il
    JOIN public.invoices i ON i.id=il.invoice_id
       AND i.agency_id=il.agency_id AND i.carrier_id=il.carrier_id
    WHERE i.status IN ('issued','paid')
      AND il.load_id IS NOT NULL AND il.voided_at IS NULL
      AND NOT dispatchly_private.load_has_verified_pod(
          il.agency_id, il.carrier_id, il.load_id
      );
    IF v_count > 0 THEN
        RAISE EXCEPTION 'FAIL: % active load charges lack verified attested POD', v_count;
    END IF;
    SELECT count(*) INTO v_count
    FROM (
        SELECT il.agency_id, il.carrier_id, il.load_id
        FROM public.invoice_lines il
        JOIN public.invoices i ON i.id=il.invoice_id
          AND i.agency_id=il.agency_id AND i.carrier_id=il.carrier_id
        WHERE i.status IN ('issued','paid') AND il.load_id IS NOT NULL
          AND il.voided_at IS NULL
          AND (il.line_type='load_fee' OR il.fee_cents > 0)
        GROUP BY il.agency_id,il.carrier_id,il.load_id
        HAVING count(DISTINCT i.id) > 1
    ) duplicate_loads;
    IF v_count > 0 THEN
        RAISE EXCEPTION 'FAIL: % loads charged on two issued/paid invoices', v_count;
    END IF;
    RAISE NOTICE 'PASS D4-06: Existing issued/paid billing records are consistent';

    SELECT count(*) INTO v_legacy
    FROM public.documents
    WHERE kind='pod' AND pod_state='verified'
      AND (attestation_version IS DISTINCT FROM 1
           OR server_validated_at IS NULL OR validation_sha256 IS NULL);
    RAISE NOTICE 'INFO: Legacy verified PODs requiring separate revalidation: %', v_legacy;
    RAISE NOTICE 'ALL E5-D4A STRUCTURAL SECURITY CHECKS PASSED';
END;
$audit$;

-- Manual review: an unrelated permissive Storage policy could still grant
-- unintended access even when this named POD policy exists. Inspect these.
SELECT policyname, cmd, roles, permissive, qual, with_check
FROM pg_policies
WHERE schemaname='storage' AND tablename='objects'
ORDER BY policyname;

-- Manual review: all public POD RPC privileges. Unexpected functions are visible.
SELECT p.proname, p.prosecdef AS security_definer,
       has_function_privilege('anon',p.oid,'EXECUTE') AS anon_exec,
       has_function_privilege('authenticated',p.oid,'EXECUTE') AS user_exec
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE n.nspname='public' AND p.proname ILIKE '%pod%'
ORDER BY p.proname;

-- Suitable attested document IDs for read-only E5-D4B live probes.
SELECT d.agency_id, d.load_id, d.id AS document_id, d.pod_state,
       d.attestation_version
FROM public.documents d
WHERE d.kind='pod' AND d.pod_state IN ('uploaded','verified')
  AND d.attestation_version=1
ORDER BY d.uploaded_at DESC
LIMIT 12;

COMMIT;
