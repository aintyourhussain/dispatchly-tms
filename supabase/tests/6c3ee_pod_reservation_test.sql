
-- Dispatchly TMS — E2A verification
-- READ ONLY
-- SUPABASE DEVELOPMENT

DO $$
DECLARE
    v_policy_count integer;
BEGIN
    -- 1. Bucket exists and is private.
    IF NOT EXISTS (
        SELECT 1
        FROM storage.buckets
        WHERE id = 'dispatchly-documents'
          AND public = false
          AND file_size_limit = 6291456
    ) THEN
        RAISE EXCEPTION
            'FAIL: Private POD bucket invalid';
    END IF;

    RAISE NOTICE 'PASS: Private bucket configuration';

    -- 2. Storage RLS enabled.
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_class
        WHERE oid = 'storage.objects'::regclass
          AND relrowsecurity
    ) THEN
        RAISE EXCEPTION
            'FAIL: Storage RLS disabled';
    END IF;

    RAISE NOTICE 'PASS: Storage RLS enabled';

    -- 3. Authorized reservation RPC exists.
    IF to_regprocedure(
        'public.dispatchly_reserve_pod_upload(uuid,uuid,text,text,bigint)'
    ) IS NULL THEN
        RAISE EXCEPTION
            'FAIL: Reservation RPC missing';
    END IF;

    RAISE NOTICE 'PASS: Reservation RPC exists';

    -- 4. Authenticated users can execute RPC.
    IF NOT has_function_privilege(
        'authenticated',
        'public.dispatchly_reserve_pod_upload(uuid,uuid,text,text,bigint)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION
            'FAIL: Authenticated RPC execution missing';
    END IF;

    RAISE NOTICE 'PASS: Authenticated RPC grant';

    -- 5. Anonymous users cannot execute RPC.
    IF has_function_privilege(
        'anon',
        'public.dispatchly_reserve_pod_upload(uuid,uuid,text,text,bigint)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION
            'FAIL: Anonymous RPC access';
    END IF;

    RAISE NOTICE 'PASS: Anonymous RPC denied';

    -- 6. Required Storage policies exist.
    SELECT COUNT(*)
    INTO v_policy_count
    FROM pg_policies
    WHERE schemaname = 'storage'
      AND tablename = 'objects'
      AND policyname IN (
          'dispatchly_pod_reserved_upload',
          'dispatchly_pod_authorized_read'
      );

    IF v_policy_count <> 2 THEN
        RAISE EXCEPTION
            'FAIL: Expected two Storage policies';
    END IF;

    RAISE NOTICE 'PASS: Storage policies installed';

    -- 7. No unexpected Storage object policies.
    IF EXISTS (
        SELECT 1
        FROM pg_policies
        WHERE schemaname = 'storage'
          AND tablename = 'objects'
          AND policyname NOT IN (
              'dispatchly_pod_reserved_upload',
              'dispatchly_pod_authorized_read'
          )
    ) THEN
        RAISE EXCEPTION
            'FAIL: Unexpected Storage policy detected';
    END IF;

    RAISE NOTICE 'PASS: No unexpected Storage policy';

    -- 8. No direct authenticated document writes.
    IF has_table_privilege(
        'authenticated',
        'public.documents',
        'INSERT'
    )
    OR has_table_privilege(
        'authenticated',
        'public.documents',
        'UPDATE'
    ) THEN
        RAISE EXCEPTION
            'FAIL: Direct document writes are allowed';
    END IF;

    RAISE NOTICE 'PASS: Direct document writes denied';

    -- 9. POD metadata fields installed.
    IF (
        SELECT COUNT(*)
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'documents'
          AND column_name IN (
              'pod_state',
              'expected_size_bytes',
              'reservation_expires_at',
              'upload_confirmed_at',
              'reviewed_by',
              'reviewed_at',
              'rejection_reason'
          )
    ) <> 7 THEN
        RAISE EXCEPTION
            'FAIL: POD metadata columns missing';
    END IF;

    RAISE NOTICE 'PASS: POD metadata columns installed';

    RAISE NOTICE
        'ALL E2A SCHEMA VERIFICATION CHECKS PASSED';
END;
$$;
