-- Share the existing reservation, original-uploader recovery, and HMAC
-- completion logic. Employee RPCs keep their signatures and role checks.
-- Mobile RPCs additionally bind every operation to a selected carrier grant.
BEGIN;
SET LOCAL lock_timeout = '10s';

-- Authenticated downloads must recheck the grant. Signed URLs would bypass
-- that check after issuance, so this migration needs operation-aware Storage.
DO $$
BEGIN
    IF to_regprocedure('storage.allow_only_operation(text)') IS NULL THEN
        RAISE EXCEPTION 'Carrier App POD requires Supabase Storage operation-aware RLS';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM storage.buckets WHERE id = 'dispatchly-documents' AND NOT public)
       OR NOT EXISTS (
           SELECT 1 FROM pg_catalog.pg_class
           WHERE oid = 'storage.objects'::regclass AND relrowsecurity
       ) THEN
        RAISE EXCEPTION 'Carrier App POD requires the private documents bucket and enabled Storage RLS';
    END IF;
END;
$$;

ALTER TABLE public.documents
    ADD COLUMN carrier_app_upload_id uuid,
    ADD COLUMN carrier_app_request_sha256 text,
    ADD CONSTRAINT documents_carrier_app_upload_identity CHECK (
        (carrier_app_upload_id IS NULL AND carrier_app_request_sha256 IS NULL)
        OR (kind = 'pod' AND uploaded_by IS NOT NULL AND carrier_app_upload_id IS NOT NULL
            AND carrier_app_request_sha256 IS NOT NULL
            AND carrier_app_request_sha256 ~ '^[0-9a-f]{64}$')
    );

CREATE UNIQUE INDEX documents_carrier_app_upload_id_key
ON public.documents(agency_id, carrier_id, load_id, uploaded_by, carrier_app_upload_id)
WHERE carrier_app_upload_id IS NOT NULL;

CREATE FUNCTION dispatchly_private.require_pod_actor(p_agency_id uuid, p_mobile_carrier uuid)
RETURNS void LANGUAGE plpgsql STABLE SET search_path = '' AS $$
BEGIN
    IF p_mobile_carrier IS NOT NULL THEN
        PERFORM dispatchly_private.require_carrier_app_access(p_agency_id, p_mobile_carrier);
    ELSIF auth.uid() IS NULL OR NOT coalesce(dispatchly_private.has_role(
        p_agency_id, ARRAY['owner','manager','dispatcher']::text[]
    ), false) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'POD operation permission denied';
    END IF;
END;
$$;

CREATE FUNCTION dispatchly_private.require_pod_carrier(
    p_agency_id uuid, p_actual_carrier uuid, p_mobile_carrier uuid
) RETURNS void LANGUAGE plpgsql STABLE SET search_path = '' AS $$
BEGIN
    IF p_mobile_carrier IS NOT NULL THEN
        IF p_actual_carrier IS DISTINCT FROM p_mobile_carrier THEN
            RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Load not found';
        END IF;
        PERFORM dispatchly_private.require_carrier_app_access(p_agency_id, p_mobile_carrier);
    ELSIF NOT coalesce(dispatchly_private.can_access_carrier(p_agency_id, p_actual_carrier), false) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Carrier access denied';
    END IF;
END;
$$;

CREATE FUNCTION dispatchly_private.reserve_pod(
    p_agency_id uuid, p_load_id uuid, p_filename text, p_mime_type text,
    p_size_bytes bigint, p_mobile_carrier uuid, p_upload_id uuid, p_request_sha256 text
) RETURNS jsonb
LANGUAGE plpgsql SET search_path = ''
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
    v_existing public.documents%ROWTYPE;
BEGIN

    PERFORM dispatchly_private.require_pod_actor(p_agency_id, p_mobile_carrier);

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

    IF p_mime_type IS NULL OR p_mime_type NOT IN (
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
      AND (p_mobile_carrier IS NULL OR l.carrier_id = p_mobile_carrier)
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Load not found in selected agency';
    END IF;

    PERFORM dispatchly_private.require_pod_carrier(p_agency_id, v_carrier_id, p_mobile_carrier);

    -- Reusing an upload ID never creates a second document. A replacement
    -- after rejection uses a new ID, while interrupted requests keep this ID.
    IF p_mobile_carrier IS NOT NULL THEN
        IF p_upload_id IS NULL OR p_request_sha256 IS NULL OR p_request_sha256 !~ '^[0-9a-f]{64}$' THEN
            RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid POD upload identity';
        END IF;
        SELECT * INTO v_existing
        FROM public.documents
        WHERE agency_id = p_agency_id AND carrier_id = p_mobile_carrier
          AND load_id = p_load_id AND uploaded_by = auth.uid()
          AND carrier_app_upload_id = p_upload_id;
        IF FOUND THEN
            IF v_existing.carrier_app_request_sha256 IS DISTINCT FROM p_request_sha256
               OR v_existing.mime_type IS DISTINCT FROM p_mime_type
               OR v_existing.expected_size_bytes IS DISTINCT FROM p_size_bytes
               OR v_existing.filename IS DISTINCT FROM v_filename
               OR v_existing.pod_state NOT IN ('reserved','uploaded','verified') THEN
                RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'POD upload ID is already in use';
            END IF;
            RETURN pg_catalog.jsonb_build_object(
                'document_id', v_existing.id, 'created', false
            );
        END IF;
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
        reservation_expires_at,
        carrier_app_upload_id,
        carrier_app_request_sha256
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
        v_expires_at,
        p_upload_id,
        p_request_sha256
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
    ) || CASE WHEN p_mobile_carrier IS NOT NULL
              THEN pg_catalog.jsonb_build_object('created', true)
              ELSE '{}'::jsonb END;

END;
$$;

CREATE FUNCTION dispatchly_private.complete_reserved_pod(
    p_agency_id uuid, p_load_id uuid, p_document_id uuid, p_mobile_carrier uuid
) RETURNS uuid
LANGUAGE plpgsql SET search_path = ''
AS $$
DECLARE
    v_carrier_id uuid;
    v_load_status text;
    v_pod_status text;
    v_doc public.documents%ROWTYPE;
    v_metadata jsonb;
    v_size_text text;
    v_mime_type text;
BEGIN
    PERFORM dispatchly_private.require_pod_actor(p_agency_id, p_mobile_carrier);

    -- Always lock load before document.
    SELECT carrier_id, status, pod_status
    INTO v_carrier_id, v_load_status, v_pod_status
    FROM public.loads
    WHERE id = p_load_id
      AND agency_id = p_agency_id
      AND (p_mobile_carrier IS NULL OR carrier_id = p_mobile_carrier)
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Load not found';
    END IF;

    PERFORM dispatchly_private.require_pod_carrier(p_agency_id, v_carrier_id, p_mobile_carrier);

    IF v_load_status <> 'delivered'
       OR v_pod_status = 'verified' THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Load not eligible for POD completion';
    END IF;

    SELECT *
    INTO v_doc
    FROM public.documents
    WHERE id = p_document_id
      AND agency_id = p_agency_id
      AND carrier_id = v_carrier_id
      AND load_id = p_load_id
      AND kind = 'pod'
      AND ((p_mobile_carrier IS NULL) = (carrier_app_upload_id IS NULL))
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'POD reservation not found';
    END IF;

    IF v_doc.pod_state <> 'reserved'
       OR v_doc.uploaded_by IS DISTINCT FROM auth.uid()
       OR v_doc.reservation_expires_at <= pg_catalog.now()
    THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'POD reservation invalid or expired';
    END IF;

    -- Read Storage metadata only.
    -- Never insert or update storage.objects using SQL.
    SELECT metadata
    INTO v_metadata
    FROM storage.objects
    WHERE bucket_id = v_doc.bucket_id
      AND name = v_doc.object_path;

    IF NOT FOUND OR v_metadata IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'POD file has not been uploaded';
    END IF;

    v_size_text := v_metadata->>'size';
    v_mime_type := v_metadata->>'mimetype';

    IF v_size_text IS NULL
       OR v_size_text !~ '^[0-9]{1,12}$' THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Invalid stored file size';
    END IF;

    IF v_size_text::numeric <> v_doc.expected_size_bytes
       OR v_mime_type IS DISTINCT FROM v_doc.mime_type
    THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Stored POD metadata does not match';
    END IF;

    -- Atomically mark document and load as uploaded.
    UPDATE public.documents
    SET pod_state = 'uploaded',
        upload_confirmed_at = pg_catalog.now()
    WHERE id = p_document_id;

    UPDATE public.loads
    SET pod_status = 'uploaded'
    WHERE id = p_load_id
      AND agency_id = p_agency_id;

    INSERT INTO public.load_events (
        agency_id, carrier_id, load_id,
        event_type, note, actor_id
    )
    VALUES (
        p_agency_id, v_carrier_id, p_load_id,
        'pod_uploaded',
        'POD upload completed',
        auth.uid()
    );

    RETURN p_document_id;
END;
$$;

CREATE FUNCTION dispatchly_private.complete_attested_pod(
    p_agency_id uuid, p_load_id uuid, p_document_id uuid, p_sha256 text,
    p_signature text, p_size_bytes bigint, p_mime_type text, p_mobile_carrier uuid
) RETURNS uuid
LANGUAGE plpgsql SET search_path = ''
AS $$
DECLARE
    v_carrier_id uuid;
    v_doc public.documents%ROWTYPE;

    v_secret text;
    v_key bytea;
    v_message text;
    v_expected_signature text;
BEGIN
    PERFORM dispatchly_private.require_pod_actor(p_agency_id, p_mobile_carrier);

    -- Validate attestation arguments
    IF p_sha256 IS NULL
       OR p_sha256 !~ '^[0-9a-f]{64}$'
       OR p_signature IS NULL
       OR p_signature !~ '^[0-9a-f]{64}$'
       OR p_size_bytes IS NULL
       OR p_size_bytes NOT BETWEEN 1 AND 6291456
       OR p_mime_type IS NULL
       OR p_mime_type NOT IN (
           'application/pdf',
           'image/jpeg',
           'image/png'
       )
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Invalid POD attestation fields';
    END IF;

    -- Lock order: load first, then document.
    SELECT l.carrier_id
    INTO v_carrier_id
    FROM public.loads l
    WHERE l.id = p_load_id
      AND l.agency_id = p_agency_id
      AND (p_mobile_carrier IS NULL OR l.carrier_id = p_mobile_carrier)
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Load not found';
    END IF;

    PERFORM dispatchly_private.require_pod_carrier(p_agency_id, v_carrier_id, p_mobile_carrier);

    SELECT *
    INTO v_doc
    FROM public.documents
    WHERE id = p_document_id
      AND agency_id = p_agency_id
      AND carrier_id = v_carrier_id
      AND load_id = p_load_id
      AND kind = 'pod'
      AND ((p_mobile_carrier IS NULL) = (carrier_app_upload_id IS NULL))
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'POD reservation not found';
    END IF;

    -- Reject consumed, expired or foreign
    -- upload reservations.
    IF v_doc.pod_state IS DISTINCT FROM 'reserved'
       OR v_doc.uploaded_by IS DISTINCT FROM auth.uid()
       OR v_doc.reservation_expires_at IS NULL
       OR v_doc.reservation_expires_at <= pg_catalog.now()
       OR v_doc.expected_size_bytes IS DISTINCT FROM
          p_size_bytes
       OR v_doc.mime_type IS DISTINCT FROM p_mime_type
       OR v_doc.bucket_id IS DISTINCT FROM
          'dispatchly-documents'
       OR (p_mobile_carrier IS NOT NULL
           AND v_doc.carrier_app_request_sha256 IS DISTINCT FROM p_sha256)
    THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'POD reservation is not eligible';
    END IF;

    -- Read the signing secret only within
    -- the privileged function.
    SELECT v.decrypted_secret
    INTO v_secret
    FROM vault.decrypted_secrets v
    WHERE v.name = 'dispatchly_pod_attestation_v1';

    IF v_secret IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = '55000',
            MESSAGE = 'POD attestation not configured';
    END IF;

    BEGIN
        v_key := pg_catalog.decode(
            v_secret,
            'base64'
        );
    EXCEPTION WHEN OTHERS THEN
        RAISE EXCEPTION USING
            ERRCODE = '55000',
            MESSAGE = 'Invalid POD signing configuration';
    END;

    IF pg_catalog.octet_length(v_key) < 32 THEN
        RAISE EXCEPTION USING
            ERRCODE = '55000',
            MESSAGE = 'POD signing key is too short';
    END IF;

    -- Build the same canonical message
    -- as Python's sign_pod_upload().
    v_message :=
          'dispatchly-pod-v1' || E'\n'
        || p_agency_id::text || E'\n'
        || p_load_id::text || E'\n'
        || p_document_id::text || E'\n'
        || p_sha256 || E'\n'
        || p_size_bytes::text || E'\n'
        || p_mime_type;

    -- HMAC-SHA256 using raw decoded key bytes
    v_expected_signature := pg_catalog.encode(
        extensions.hmac(
            pg_catalog.convert_to(
                v_message,
                'UTF8'
            ),
            v_key,
            'sha256'
        ),
        'hex'
    );

    IF v_expected_signature IS DISTINCT FROM
       p_signature THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Invalid POD server attestation';
    END IF;

    -- Reuse the existing E2B completion checks:
    -- Storage existence, MIME, file size,
    -- agency access and load status.
    --
    -- This runs inside the SAME transaction.
    PERFORM dispatchly_private.complete_reserved_pod(
        p_agency_id, p_load_id, p_document_id, p_mobile_carrier
    );

    -- Store trusted validation metadata.
    UPDATE public.documents
    SET validation_sha256 = p_sha256,
        server_validated_at = pg_catalog.now(),
        attestation_version = 1
    WHERE id = p_document_id
      AND agency_id = p_agency_id
      AND carrier_id = v_carrier_id
      AND load_id = p_load_id
      AND pod_state = 'uploaded'
      AND validation_sha256 IS NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'POD validation state conflict';
    END IF;

    -- Record trusted validation separately
    -- from ordinary upload completion.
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
        'pod_validated',
        'POD server attestation v1 accepted',
        auth.uid()
    );

    RETURN p_document_id;
END;
$$;

CREATE FUNCTION dispatchly_private.recover_pod(
    p_agency_id uuid, p_load_id uuid, p_document_id uuid, p_mobile_carrier uuid,
    p_request_sha256 text
) RETURNS jsonb
LANGUAGE plpgsql SET search_path = ''
AS $$
DECLARE
    v_carrier_id uuid;
    v_load_status text;
    v_load_pod_status text;
    v_doc public.documents%ROWTYPE;
    v_expires_at timestamptz;
    v_next_count integer;
BEGIN
    PERFORM dispatchly_private.require_pod_actor(p_agency_id, p_mobile_carrier);

    -- Lock order matches reservation and attested completion: load, document.
    SELECT l.carrier_id, l.status, l.pod_status
    INTO v_carrier_id, v_load_status, v_load_pod_status
    FROM public.loads l
    WHERE l.id = p_load_id AND l.agency_id = p_agency_id
      AND (p_mobile_carrier IS NULL OR l.carrier_id = p_mobile_carrier)
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002',
            MESSAGE = 'Load not found';
    END IF;

    PERFORM dispatchly_private.require_pod_carrier(p_agency_id, v_carrier_id, p_mobile_carrier);

    SELECT * INTO v_doc
    FROM public.documents d
    WHERE d.id = p_document_id
      AND d.agency_id = p_agency_id
      AND d.carrier_id = v_carrier_id
      AND d.load_id = p_load_id
      AND d.kind = 'pod'
      AND ((p_mobile_carrier IS NULL) = (carrier_app_upload_id IS NULL))
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002',
            MESSAGE = 'POD reservation not found';
    END IF;

    IF v_doc.uploaded_by IS DISTINCT FROM auth.uid() THEN
        RAISE EXCEPTION USING ERRCODE = '42501',
            MESSAGE = 'Only the original uploader may recover this POD';
    END IF;

    IF p_mobile_carrier IS NOT NULL
       AND v_doc.carrier_app_request_sha256 IS DISTINCT FROM p_request_sha256 THEN
        RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Provided file differs from reserved POD';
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


-- Preserve existing staff entry points and grants. Legacy completion is still
-- ungranted, and invoked only through the trusted attestation flow.
CREATE OR REPLACE FUNCTION public.dispatchly_reserve_pod_upload(
    p_agency_id uuid, p_load_id uuid, p_filename text, p_mime_type text, p_size_bytes bigint
) RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
    SELECT dispatchly_private.reserve_pod(
        p_agency_id, p_load_id, p_filename, p_mime_type, p_size_bytes, NULL, NULL, NULL
    );
$$;

CREATE OR REPLACE FUNCTION public.dispatchly_complete_pod_upload(
    p_agency_id uuid, p_load_id uuid, p_document_id uuid
) RETURNS uuid LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
    SELECT dispatchly_private.complete_reserved_pod(p_agency_id, p_load_id, p_document_id, NULL);
$$;

CREATE OR REPLACE FUNCTION public.dispatchly_complete_pod_upload_attested(
    p_agency_id uuid, p_load_id uuid, p_document_id uuid, p_sha256 text,
    p_signature text, p_size_bytes bigint, p_mime_type text
) RETURNS uuid LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
    SELECT dispatchly_private.complete_attested_pod(
        p_agency_id, p_load_id, p_document_id, p_sha256, p_signature, p_size_bytes, p_mime_type, NULL
    );
$$;

CREATE OR REPLACE FUNCTION public.dispatchly_recover_pod_reservation(
    p_agency_id uuid, p_load_id uuid, p_document_id uuid
) RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
    SELECT dispatchly_private.recover_pod(p_agency_id, p_load_id, p_document_id, NULL, NULL);
$$;

CREATE FUNCTION public.dispatchly_carrier_app_reserve_pod(
    p_agency_id uuid, p_carrier_id uuid, p_load_id uuid, p_filename text, p_mime_type text,
    p_size_bytes bigint, p_upload_id uuid, p_request_sha256 text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    PERFORM dispatchly_private.require_carrier_app_access(p_agency_id, p_carrier_id);
    RETURN dispatchly_private.reserve_pod(
        p_agency_id, p_load_id, p_filename, p_mime_type, p_size_bytes,
        p_carrier_id, p_upload_id, p_request_sha256
    );
END;
$$;

CREATE FUNCTION public.dispatchly_carrier_app_complete_pod(
    p_agency_id uuid, p_carrier_id uuid, p_load_id uuid, p_document_id uuid, p_sha256 text,
    p_signature text, p_size_bytes bigint, p_mime_type text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    PERFORM dispatchly_private.require_carrier_app_access(p_agency_id, p_carrier_id);
    RETURN dispatchly_private.complete_attested_pod(
        p_agency_id, p_load_id, p_document_id, p_sha256, p_signature, p_size_bytes, p_mime_type, p_carrier_id
    );
END;
$$;

CREATE FUNCTION public.dispatchly_carrier_app_recover_pod(
    p_agency_id uuid, p_carrier_id uuid, p_load_id uuid, p_document_id uuid, p_request_sha256 text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    PERFORM dispatchly_private.require_carrier_app_access(p_agency_id, p_carrier_id);
    RETURN dispatchly_private.recover_pod(
        p_agency_id, p_load_id, p_document_id, p_carrier_id, p_request_sha256
    );
END;
$$;

CREATE FUNCTION public.dispatchly_carrier_app_list_pods(
    p_agency_id uuid, p_carrier_id uuid, p_load_id uuid
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    PERFORM dispatchly_private.require_carrier_app_access(p_agency_id, p_carrier_id);
    IF NOT EXISTS (
        SELECT 1 FROM public.loads
        WHERE id = p_load_id AND agency_id = p_agency_id AND carrier_id = p_carrier_id
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Load not found';
    END IF;

    RETURN coalesce((
        SELECT jsonb_agg(to_jsonb(pod) ORDER BY pod.uploaded_at DESC, pod.id DESC)
        FROM (
            SELECT id, filename, mime_type, pod_state, uploaded_at, upload_confirmed_at,
                   verified_at, reviewed_at, rejection_reason
            FROM public.documents
            WHERE agency_id = p_agency_id AND carrier_id = p_carrier_id
              AND load_id = p_load_id AND kind = 'pod'
              AND pod_state IN ('uploaded', 'verified', 'rejected')
            ORDER BY uploaded_at DESC, id DESC
            LIMIT 50
        ) pod
    ), '[]'::jsonb);
END;
$$;

CREATE FUNCTION public.dispatchly_carrier_app_pod_download_ref(
    p_agency_id uuid, p_carrier_id uuid, p_load_id uuid, p_document_id uuid
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    result jsonb;
BEGIN
    PERFORM dispatchly_private.require_carrier_app_access(p_agency_id, p_carrier_id);
    SELECT jsonb_build_object(
        'id', d.id, 'agency_id', d.agency_id, 'carrier_id', d.carrier_id, 'load_id', d.load_id,
        'filename', d.filename, 'mime_type', d.mime_type, 'bucket_id', d.bucket_id,
        'object_path', d.object_path, 'pod_state', d.pod_state,
        'attestation_version', d.attestation_version, 'validation_sha256', d.validation_sha256
    ) INTO result
    FROM public.documents d
    WHERE d.id = p_document_id AND d.agency_id = p_agency_id AND d.carrier_id = p_carrier_id
      AND d.load_id = p_load_id AND d.kind = 'pod' AND d.pod_state IN ('uploaded', 'verified', 'rejected');

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'POD not found';
    END IF;
    RETURN result;
END;
$$;

-- The Storage service acts as the caller. It may only use the reserved
-- mobile path (original uploader, unexpired lease) or read a reviewed/ready
-- POD belonging to one of the caller's currently active carrier grants.
-- This definer function is a boolean policy predicate, so no mobile SELECT
-- grant on the operational documents table is needed.
CREATE FUNCTION dispatchly_private.carrier_app_pod_object_access(
    p_bucket text, p_name text, p_allow_finalized boolean
) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT p_bucket = 'dispatchly-documents'
        AND EXISTS (
            SELECT 1 FROM public.documents d
            WHERE d.bucket_id = p_bucket AND d.object_path = p_name AND d.kind = 'pod'
              AND dispatchly_private.carrier_app_has_access(d.agency_id, d.carrier_id)
              AND (
                   (p_allow_finalized AND d.pod_state IN ('uploaded','verified','rejected'))
                   OR (d.carrier_app_upload_id IS NOT NULL AND d.pod_state = 'reserved'
                       AND d.uploaded_by = auth.uid() AND d.reservation_expires_at > now()
                       AND d.expected_size_bytes BETWEEN 1 AND 6291456)
              )
        );
$$;

REVOKE ALL ON FUNCTION
    dispatchly_private.require_pod_actor(uuid,uuid),
    dispatchly_private.require_pod_carrier(uuid,uuid,uuid),
    dispatchly_private.reserve_pod(uuid,uuid,text,text,bigint,uuid,uuid,text),
    dispatchly_private.complete_reserved_pod(uuid,uuid,uuid,uuid),
    dispatchly_private.complete_attested_pod(uuid,uuid,uuid,text,text,bigint,text,uuid),
    dispatchly_private.recover_pod(uuid,uuid,uuid,uuid,text),
    dispatchly_private.carrier_app_pod_object_access(text,text,boolean),
    public.dispatchly_complete_pod_upload(uuid,uuid,uuid),
    public.dispatchly_carrier_app_reserve_pod(uuid,uuid,uuid,text,text,bigint,uuid,text),
    public.dispatchly_carrier_app_complete_pod(uuid,uuid,uuid,uuid,text,text,bigint,text),
    public.dispatchly_carrier_app_recover_pod(uuid,uuid,uuid,uuid,text),
    public.dispatchly_carrier_app_list_pods(uuid,uuid,uuid),
    public.dispatchly_carrier_app_pod_download_ref(uuid,uuid,uuid,uuid)
FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION
    dispatchly_private.carrier_app_pod_object_access(text,text,boolean),
    public.dispatchly_carrier_app_reserve_pod(uuid,uuid,uuid,text,text,bigint,uuid,text),
    public.dispatchly_carrier_app_complete_pod(uuid,uuid,uuid,uuid,text,text,bigint,text),
    public.dispatchly_carrier_app_recover_pod(uuid,uuid,uuid,uuid,text),
    public.dispatchly_carrier_app_list_pods(uuid,uuid,uuid),
    public.dispatchly_carrier_app_pod_download_ref(uuid,uuid,uuid,uuid)
TO authenticated;

CREATE POLICY dispatchly_carrier_app_pod_reserved_upload
ON storage.objects FOR INSERT TO authenticated
WITH CHECK (
    storage.allow_only_operation('storage.object.upload')
    AND dispatchly_private.carrier_app_pod_object_access(bucket_id, name, false)
);

CREATE POLICY dispatchly_carrier_app_pod_read
ON storage.objects FOR SELECT TO authenticated
USING (
    (storage.allow_only_operation('storage.object.get_authenticated')
     AND dispatchly_private.carrier_app_pod_object_access(bucket_id, name, true))
    OR (storage.allow_only_operation('storage.object.upload')
        AND dispatchly_private.carrier_app_pod_object_access(bucket_id, name, false))
);

NOTIFY pgrst, 'reload schema';
COMMIT;

