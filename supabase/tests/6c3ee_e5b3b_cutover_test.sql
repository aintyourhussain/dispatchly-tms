-- Dispatchly TMS — E5-B3B cutover checks.
-- Read-only: run in Supabase Development after migration.
DO $$
DECLARE
    v_legacy_count bigint;
    v_attested_count bigint;
    v_trigger_count integer;
BEGIN
    IF has_function_privilege(
        'authenticated',
        'public.dispatchly_complete_pod_upload(uuid,uuid,uuid)',
        'EXECUTE'
    ) OR has_function_privilege(
        'anon',
        'public.dispatchly_complete_pod_upload(uuid,uuid,uuid)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'FAIL: Legacy completion is directly executable';
    END IF;
    RAISE NOTICE 'PASS: Legacy completion denied to anon/authenticated';

    IF NOT has_function_privilege(
        'authenticated',
        'public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'FAIL: New completion RPC not executable';
    END IF;
    IF has_function_privilege(
        'anon',
        'public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'FAIL: Anonymous can invoke attested completion';
    END IF;
    RAISE NOTICE 'PASS: Attested completion remains authenticated-only';

    SELECT count(*) INTO v_trigger_count
    FROM pg_trigger
    WHERE NOT tgisinternal
      AND tgname IN (
          'documents_6c3ee_trusted_pod_guard',
          'loads_6c3ee_attested_pod_guard',
          'invoice_lines_6c3ee_require_pod',
          'invoices_6c3ee_guard_pod_issuance'
      );
    IF v_trigger_count <> 4 THEN
        RAISE EXCEPTION 'FAIL: Expected 4 POD/billing safety triggers; got %', v_trigger_count;
    END IF;
    RAISE NOTICE 'PASS: POD verification and billing triggers installed';

    SELECT count(*) INTO v_legacy_count
    FROM public.documents
    WHERE kind = 'pod'
      AND pod_state = 'verified'
      AND (validation_sha256 IS NULL OR server_validated_at IS NULL
           OR attestation_version IS DISTINCT FROM 1);
    SELECT count(*) INTO v_attested_count
    FROM public.documents
    WHERE kind = 'pod'
      AND pod_state IN ('uploaded','verified')
      AND validation_sha256 ~ '^[0-9a-f]{64}$'
      AND server_validated_at IS NOT NULL
      AND attestation_version = 1;
    RAISE NOTICE 'INFO: Historical verified/unattested PODs: %', v_legacy_count;
    RAISE NOTICE 'INFO: Attested POD documents: %', v_attested_count;
    RAISE NOTICE 'ALL E5-B3B CUTOVER STRUCTURAL CHECKS PASSED';
END;
$$;

-- This query must show false for any legacy POD regardless of its
-- old verified status. Records are not modified by this test.
SELECT l.id AS load_id,
       l.status AS load_status,
       l.pod_status,
       dispatchly_private.load_has_verified_pod(
           l.agency_id, l.carrier_id, l.id
       ) AS trusted_billing_pod
FROM public.loads l
WHERE l.pod_status = 'verified'
ORDER BY l.created_at DESC
LIMIT 25;
