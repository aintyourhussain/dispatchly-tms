-- Dispatchly TMS — Task 6C.3E-E5-C1
-- Bounded, original-uploader-only POD reservation recovery.
-- Apply to DEVELOPMENT after E5-B3B cutover. No Storage object writes.
BEGIN;

DO $$
BEGIN
    IF to_regprocedure(
        'public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)'
    ) IS NULL THEN
        RAISE EXCEPTION 'STOP: Trusted POD completion RPC is missing';
    END IF;

    IF to_regprocedure(
        'public.dispatchly_complete_pod_upload(uuid,uuid,uuid)'
    ) IS NULL THEN
        RAISE EXCEPTION 'STOP: Existing internal completion helper is missing';
    END IF;

    IF has_function_privilege(
        'authenticated',
        'public.dispatchly_complete_pod_upload(uuid,uuid,uuid)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'STOP: E5-B3B cutover not enforced; legacy RPC remains callable';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM storage.buckets
        WHERE id = 'dispatchly-documents' AND public = false
    ) THEN
        RAISE EXCEPTION 'STOP: Private POD bucket is missing';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'storage' AND tablename = 'objects'
          AND policyname = 'dispatchly_pod_reserved_validation_read'
    ) THEN
        RAISE EXCEPTION 'STOP: Reserved-object read-back policy missing';
    END IF;
END;
$$;

ALTER TABLE public.documents
    ADD COLUMN IF NOT EXISTS pod_recovery_count integer NOT NULL DEFAULT 0;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.documents'::regclass
          AND conname = 'documents_6c3ee_recovery_count_check'
    ) THEN
        ALTER TABLE public.documents
            ADD CONSTRAINT documents_6c3ee_recovery_count_check
            CHECK (pod_recovery_count BETWEEN 0 AND 2);
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.dispatchly_recover_pod_reservation(
    p_agency_id uuid,
    p_load_id uuid,
    p_document_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_carrier_id uuid;
    v_load_status text;
    v_load_pod_status text;
    v_doc public.documents%ROWTYPE;
    v_expires_at timestamptz;
    v_next_count integer;
BEGIN
    -- The role check is repeated at the DB boundary; callers cannot
    -- authorize themselves by choosing a path or changing an HTTP header.
    IF auth.uid() IS NULL OR NOT COALESCE(
        dispatchly_private.has_role(
            p_agency_id,
            ARRAY['owner','manager','dispatcher']::text[]
        ), false
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '42501',
            MESSAGE = 'POD recovery permission denied';
    END IF;

    -- Lock order matches reservation and attested completion: load, document.
    SELECT l.carrier_id, l.status, l.pod_status
    INTO v_carrier_id, v_load_status, v_load_pod_status
    FROM public.loads l
    WHERE l.id = p_load_id AND l.agency_id = p_agency_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002',
            MESSAGE = 'Load not found';
    END IF;

    IF NOT COALESCE(
        dispatchly_private.can_access_carrier(p_agency_id, v_carrier_id),
        false
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '42501',
            MESSAGE = 'Carrier access denied';
    END IF;

    SELECT * INTO v_doc
    FROM public.documents d
    WHERE d.id = p_document_id
      AND d.agency_id = p_agency_id
      AND d.carrier_id = v_carrier_id
      AND d.load_id = p_load_id
      AND d.kind = 'pod'
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002',
            MESSAGE = 'POD reservation not found';
    END IF;

    IF v_doc.uploaded_by IS DISTINCT FROM auth.uid() THEN
        RAISE EXCEPTION USING ERRCODE = '42501',
            MESSAGE = 'Only the original uploader may recover this POD';
    END IF;

    -- An uncertain finalization response can occur after the transaction
    -- committed. Return success state rather than creating another POD.
    IF v_doc.pod_state IN ('uploaded', 'verified') THEN
        IF v_doc.upload_confirmed_at IS NULL
           OR v_doc.validation_sha256 IS NULL
           OR v_doc.server_validated_at IS NULL
           OR v_doc.attestation_version IS DISTINCT FROM 1 THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001',
                MESSAGE = 'Historical untrusted POD requires manual review';
        END IF;

        RETURN pg_catalog.jsonb_build_object(
            'document_id', v_doc.id,
            'state', 'already_completed',
            'pod_status', v_load_pod_status
        );
    END IF;

    IF v_doc.pod_state IS DISTINCT FROM 'reserved'
       OR v_load_status IS DISTINCT FROM 'delivered'
       OR v_load_pod_status IS DISTINCT FROM 'pending'
       OR v_doc.bucket_id IS DISTINCT FROM 'dispatchly-documents'
       OR v_doc.reservation_expires_at IS NULL
       OR v_doc.expected_size_bytes NOT BETWEEN 1 AND 6291456
       OR v_doc.mime_type NOT IN (
           'application/pdf','image/jpeg','image/png'
       ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P0001',
            MESSAGE = 'POD reservation is not recoverable';
    END IF;

    -- A newer live reservation or already-finalized document takes priority.
    -- The load row lock serializes this test with the existing reservation RPC.
    IF EXISTS (
        SELECT 1 FROM public.documents d
        WHERE d.agency_id = p_agency_id
          AND d.carrier_id = v_carrier_id
          AND d.load_id = p_load_id
          AND d.kind = 'pod'
          AND d.id <> p_document_id
          AND (
              d.pod_state IN ('uploaded', 'verified')
              OR (
                  d.pod_state = 'reserved'
                  AND d.reservation_expires_at > pg_catalog.now()
              )
          )
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P0001',
            MESSAGE = 'A newer active POD prevents recovery';
    END IF;

    v_expires_at := v_doc.reservation_expires_at;
    v_next_count := v_doc.pod_recovery_count;

    IF v_expires_at <= pg_catalog.now() THEN
        -- At most two renewals, and none after the original 2-hour window.
        IF v_doc.pod_recovery_count >= 2
           OR v_doc.uploaded_at + INTERVAL '2 hours' <= pg_catalog.now() THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001',
                MESSAGE = 'POD recovery limit exceeded';
        END IF;

        v_expires_at := LEAST(
            pg_catalog.now() + INTERVAL '30 minutes',
            v_doc.uploaded_at + INTERVAL '2 hours'
        );
        v_next_count := v_doc.pod_recovery_count + 1;

        UPDATE public.documents
        SET reservation_expires_at = v_expires_at,
            pod_recovery_count = v_next_count
        WHERE id = p_document_id
          AND pod_state = 'reserved';

        IF NOT FOUND THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001',
                MESSAGE = 'POD reservation changed during recovery';
        END IF;

        INSERT INTO public.load_events (
            agency_id, carrier_id, load_id, event_type, note, actor_id
        ) VALUES (
            p_agency_id, v_carrier_id, p_load_id,
            'pod_reservation_recovered',
            'Expired POD reservation renewed; attempt ' || v_next_count::text,
            auth.uid()
        );
    END IF;

    -- Return the ORIGINAL path and reservation details. No new path created.
    RETURN pg_catalog.jsonb_build_object(
        'document_id', v_doc.id,
        'state', 'reserved',
        'bucket_id', v_doc.bucket_id,
        'object_path', v_doc.object_path,
        'filename', v_doc.filename,
        'mime_type', v_doc.mime_type,
        'expected_size_bytes', v_doc.expected_size_bytes,
        'expires_at', v_expires_at,
        'recovery_count', v_next_count
    );
END;
$$;

REVOKE ALL ON FUNCTION
    public.dispatchly_recover_pod_reservation(uuid,uuid,uuid)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
    public.dispatchly_recover_pod_reservation(uuid,uuid,uuid)
TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
