
-- ==============================================
-- DISPATCHLY TMS — TASK 6C.3E-E2A
-- POD RESERVATION + STORAGE RLS
-- SUPABASE DEVELOPMENT ONLY
-- ==============================================

BEGIN;

-- 1. Fail safely if E1 has not been applied.

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM storage.buckets
        WHERE id = 'dispatchly-documents'
          AND public = false
    ) THEN
        RAISE EXCEPTION
            'STOP: Private POD bucket is missing';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_class
        WHERE oid = 'storage.objects'::regclass
          AND relrowsecurity = true
    ) THEN
        RAISE EXCEPTION
            'STOP: Storage RLS is disabled';
    END IF;

    -- Your preflight showed zero Storage policies.
    -- Stop if that has changed unexpectedly.
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_policies
        WHERE schemaname = 'storage'
          AND tablename = 'objects'
    ) THEN
        RAISE EXCEPTION
            'STOP: Review existing Storage policies first';
    END IF;
END;
$$;


-- 2. Extend existing documents metadata.
-- These are additive changes only.

ALTER TABLE public.documents
    ADD COLUMN IF NOT EXISTS pod_state text,
    ADD COLUMN IF NOT EXISTS expected_size_bytes bigint,
    ADD COLUMN IF NOT EXISTS reservation_expires_at
        timestamptz,
    ADD COLUMN IF NOT EXISTS upload_confirmed_at
        timestamptz,
    ADD COLUMN IF NOT EXISTS reviewed_by uuid,
    ADD COLUMN IF NOT EXISTS reviewed_at timestamptz,
    ADD COLUMN IF NOT EXISTS rejection_reason text;


-- 3. Enforce POD metadata consistency.

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint
        WHERE conrelid = 'public.documents'::regclass
          AND conname =
              'documents_6c3ee_pod_metadata_check'
    ) THEN
        ALTER TABLE public.documents
        ADD CONSTRAINT
            documents_6c3ee_pod_metadata_check
        CHECK (
            kind <> 'pod'
            OR (
                load_id IS NOT NULL
                AND invoice_id IS NULL

                AND pod_state IS NOT NULL
                AND pod_state IN (
                    'reserved',
                    'uploaded',
                    'verified',
                    'rejected'
                )

                AND expected_size_bytes BETWEEN
                    1 AND 6291456

                AND (
                    pod_state <> 'reserved'
                    OR reservation_expires_at IS NOT NULL
                )

                AND (
                    pod_state <> 'uploaded'
                    OR upload_confirmed_at IS NOT NULL
                )

                AND (
                    (
                        pod_state = 'verified'
                        AND verified_at IS NOT NULL
                        AND reviewed_by IS NOT NULL
                        AND reviewed_at IS NOT NULL
                    )
                    OR (
                        pod_state <> 'verified'
                        AND verified_at IS NULL
                    )
                )

                AND (
                    pod_state <> 'rejected'
                    OR (
                        reviewed_by IS NOT NULL
                        AND reviewed_at IS NOT NULL
                        AND NULLIF(
                            btrim(rejection_reason), ''
                        ) IS NOT NULL
                    )
                )
            )
        );
    END IF;
END;
$$;


-- 4. Index documents by load and state.

CREATE INDEX IF NOT EXISTS
    documents_6c3ee_pod_lookup_idx
ON public.documents (
    agency_id,
    carrier_id,
    load_id,
    pod_state
)
WHERE kind = 'pod';


-- 5. Authorized upload reservation.
-- The CLIENT NEVER CHOOSES THE STORAGE PATH.

CREATE OR REPLACE FUNCTION
public.dispatchly_reserve_pod_upload(
    p_agency_id uuid,
    p_load_id uuid,
    p_filename text,
    p_mime_type text,
    p_size_bytes bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_carrier_id uuid;
    v_load_status text;
    v_pod_status text;
    v_filename text := NULLIF(btrim(p_filename), '');
    v_document_id uuid;
    v_extension text;
    v_object_path text;
    v_expires_at timestamptz;
BEGIN

    -- Authenticated agency role check.
    IF auth.uid() IS NULL
       OR NOT COALESCE(
           dispatchly_private.has_role(
               p_agency_id,
               ARRAY[
                   'owner',
                   'manager',
                   'dispatcher'
               ]::text[]
           ),
           false
       )
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'POD upload permission denied';
    END IF;

    -- Filename is metadata only.
    -- Storage path is always generated separately.
    -- Initial version accepts simple filenames.
    IF v_filename IS NULL
       OR length(v_filename) > 180
       OR v_filename !~
          '^[A-Za-z0-9][A-Za-z0-9._() -]{0,179}$'
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Invalid POD filename';
    END IF;

    IF p_mime_type NOT IN (
        'application/pdf',
        'image/jpeg',
        'image/png'
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Unsupported POD file format';
    END IF;

    IF p_size_bytes IS NULL
       OR p_size_bytes < 1
       OR p_size_bytes > 6291456
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'POD file size must be 1-6 MiB';
    END IF;

    -- Lock the load to serialize competing
    -- reservations for the same load.
    SELECT
        l.carrier_id,
        l.status,
        l.pod_status
    INTO
        v_carrier_id,
        v_load_status,
        v_pod_status
    FROM public.loads l
    WHERE l.id = p_load_id
      AND l.agency_id = p_agency_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Load not found in selected agency';
    END IF;

    IF NOT COALESCE(
        dispatchly_private.can_access_carrier(
            p_agency_id,
            v_carrier_id
        ),
        false
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Carrier access denied';
    END IF;

    -- Initial policy: POD upload after delivery.
    IF v_load_status <> 'delivered' THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Load must be delivered first';
    END IF;

    IF v_pod_status = 'verified' THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'POD is already verified';
    END IF;

    -- Block duplicate active reservations,
    -- uploaded documents awaiting review,
    -- and previously verified documents.
    -- Rejected uploads do not block resubmission.
    -- An expired, unused reservation can be
    -- superseded by a new reservation.
    IF EXISTS (
        SELECT 1
        FROM public.documents d
        WHERE d.agency_id = p_agency_id
          AND d.carrier_id = v_carrier_id
          AND d.load_id = p_load_id
          AND d.kind = 'pod'
          AND (
              d.pod_state IN (
                  'uploaded',
                  'verified'
              )
              OR (
                  d.pod_state = 'reserved'
                  AND d.reservation_expires_at >
                      pg_catalog.now()
              )
          )
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'An active POD already exists';
    END IF;

    v_document_id := pg_catalog.gen_random_uuid();

    v_extension := CASE p_mime_type
        WHEN 'application/pdf' THEN '.pdf'
        WHEN 'image/jpeg' THEN '.jpg'
        WHEN 'image/png' THEN '.png'
    END;

    -- Unique, server-generated agency-scoped path.
    v_object_path :=
          p_agency_id::text
        || '/'
        || v_carrier_id::text
        || '/'
        || p_load_id::text
        || '/'
        || v_document_id::text
        || v_extension;

    v_expires_at :=
        pg_catalog.now() + INTERVAL '30 minutes';

    INSERT INTO public.documents (
        id,
        agency_id,
        carrier_id,
        load_id,
        invoice_id,
        kind,
        filename,
        bucket_id,
        object_path,
        mime_type,
        uploaded_by,
        pod_state,
        expected_size_bytes,
        reservation_expires_at
    )
    VALUES (
        v_document_id,
        p_agency_id,
        v_carrier_id,
        p_load_id,
        NULL,
        'pod',
        v_filename,
        'dispatchly-documents',
        v_object_path,
        p_mime_type,
        auth.uid(),
        'reserved',
        p_size_bytes,
        v_expires_at
    );

    -- Reservation is an auditable event,
    -- not proof that bytes were uploaded.
    INSERT INTO public.load_events (
        agency_id,
        carrier_id,
        load_id,
        event_type,
        note,
        actor_id
    )
    VALUES (
        p_agency_id,
        v_carrier_id,
        p_load_id,
        'pod_upload_reserved',
        'POD upload reserved',
        auth.uid()
    );

    RETURN pg_catalog.jsonb_build_object(
        'document_id', v_document_id,
        'bucket_id', 'dispatchly-documents',
        'object_path', v_object_path,
        'mime_type', p_mime_type,
        'expected_size_bytes', p_size_bytes,
        'expires_at', v_expires_at
    );

END;
$$;


-- 6. Limit RPC execution.

REVOKE ALL ON FUNCTION
    public.dispatchly_reserve_pod_upload(
        uuid, uuid, text, text, bigint
    )
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_reserve_pod_upload(
        uuid, uuid, text, text, bigint
    )
TO authenticated;


-- 7. Storage upload policy.
-- Only the exact reserved path may be uploaded.
-- No general agency-folder write access.

CREATE POLICY dispatchly_pod_reserved_upload
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
    bucket_id = 'dispatchly-documents'
    AND EXISTS (
        SELECT 1
        FROM public.documents d
        WHERE d.bucket_id =
                  storage.objects.bucket_id
          AND d.object_path =
                  storage.objects.name
          AND d.kind = 'pod'
          AND d.pod_state = 'reserved'
          AND d.uploaded_by = auth.uid()
          AND d.reservation_expires_at >
                  pg_catalog.now()
          AND d.expected_size_bytes BETWEEN
                  1 AND 6291456
          AND COALESCE(
              dispatchly_private.has_role(
                  d.agency_id,
                  ARRAY[
                      'owner',
                      'manager',
                      'dispatcher'
                  ]::text[]
              ),
              false
          )
          AND COALESCE(
              dispatchly_private.can_access_carrier(
                  d.agency_id,
                  d.carrier_id
              ),
              false
          )
    )
);


-- 8. Storage read policy.
-- Reserved files cannot be viewed.
-- Rejected files remain available to
-- authorized agency users for review/history.

CREATE POLICY dispatchly_pod_authorized_read
ON storage.objects
FOR SELECT
TO authenticated
USING (
    bucket_id = 'dispatchly-documents'
    AND EXISTS (
        SELECT 1
        FROM public.documents d
        WHERE d.bucket_id =
                  storage.objects.bucket_id
          AND d.object_path =
                  storage.objects.name
          AND d.kind = 'pod'
          AND d.pod_state IN (
              'uploaded',
              'verified',
              'rejected'
          )
          AND COALESCE(
              dispatchly_private.has_role(
                  d.agency_id,
                  ARRAY[
                      'owner',
                      'manager',
                      'dispatcher',
                      'accountant'
                  ]::text[]
              ),
              false
          )
          AND COALESCE(
              dispatchly_private.can_access_carrier(
                  d.agency_id,
                  d.carrier_id
              ),
              false
          )
    )
);

-- No UPDATE or DELETE policies.
-- Files cannot be overwritten or removed
-- by ordinary authenticated users.

NOTIFY pgrst, 'reload schema';

COMMIT;
