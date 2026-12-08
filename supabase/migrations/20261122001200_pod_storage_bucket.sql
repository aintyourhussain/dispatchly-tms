
-- ============================================
-- DISPATCHLY TMS — TASK 6C.3E-E1
-- SECURE POD STORAGE FOUNDATION
-- Apply to Supabase Development only.
-- ============================================

BEGIN;

-- Step 1: Confirm Storage RLS is enabled.

DO $$
DECLARE
    v_rls_enabled boolean;
BEGIN
    SELECT c.relrowsecurity
    INTO v_rls_enabled
    FROM pg_catalog.pg_class c
    WHERE c.oid = 'storage.objects'::regclass;

    IF NOT COALESCE(v_rls_enabled, false) THEN
        RAISE EXCEPTION
            'STOP: storage.objects RLS is not enabled';
    END IF;

    RAISE NOTICE
        'PASS: Storage object RLS is enabled';
END;
$$;


-- Step 2: Create a PRIVATE bucket.
-- 6 MiB maximum per file.
-- PDF, JPEG, and PNG only.

INSERT INTO storage.buckets (
    id,
    name,
    public,
    file_size_limit,
    allowed_mime_types
)
VALUES (
    'dispatchly-documents',
    'dispatchly-documents',
    false,
    6291456,
    ARRAY[
        'application/pdf',
        'image/jpeg',
        'image/png'
    ]::text[]
)
ON CONFLICT (id) DO NOTHING;


-- Step 3: Validate the resulting configuration.
-- Fail rather than silently changing an existing
-- bucket with incompatible security settings.

DO $$
DECLARE
    v_bucket storage.buckets%ROWTYPE;
BEGIN
    SELECT *
    INTO v_bucket
    FROM storage.buckets
    WHERE id = 'dispatchly-documents';

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'POD Storage bucket was not created';
    END IF;

    IF v_bucket.public IS DISTINCT FROM false THEN
        RAISE EXCEPTION
            'STOP: POD bucket must be private';
    END IF;

    IF v_bucket.file_size_limit IS DISTINCT FROM
       6291456 THEN
        RAISE EXCEPTION
            'STOP: Unexpected POD file-size limit';
    END IF;

    IF v_bucket.allowed_mime_types IS NULL
       OR NOT (
           v_bucket.allowed_mime_types @>
           ARRAY[
               'application/pdf',
               'image/jpeg',
               'image/png'
           ]::text[]
       )
       OR cardinality(
           v_bucket.allowed_mime_types
       ) <> 3
    THEN
        RAISE EXCEPTION
            'STOP: Unexpected allowed MIME types';
    END IF;

    RAISE NOTICE
        'PASS: Private POD bucket created and verified';
END;
$$;

-- No storage.objects policies are added yet.
-- Authenticated uploads remain blocked by RLS
-- until the authorized POD registration workflow
-- and its matching policies are implemented.

COMMIT;
