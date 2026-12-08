
-- ==============================================
-- DISPATCHLY TMS — TASK 6C.3E-E5-B2
-- TRUSTED POD ATTESTATION VERIFIER
-- Development only
--
-- Backward-compatible preparation.
-- Existing completion RPC remains operational.
-- ==============================================

BEGIN;

-- 1. Prerequisite checks

DO $$
BEGIN
    IF to_regprocedure(
        'public.dispatchly_complete_pod_upload(uuid,uuid,uuid)'
    ) IS NULL THEN
        RAISE EXCEPTION
            'E2B completion RPC missing';
    END IF;

    IF to_regclass(
        'vault.decrypted_secrets'
    ) IS NULL THEN
        RAISE EXCEPTION
            'Supabase Vault is unavailable';
    END IF;

    IF to_regprocedure(
        'extensions.hmac(bytea,bytea,text)'
    ) IS NULL THEN
        RAISE EXCEPTION
            'pgcrypto HMAC is not installed in extensions schema';
    END IF;

    IF (
        SELECT COUNT(*)
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'documents'
          AND column_name IN (
              'validation_sha256',
              'server_validated_at',
              'attestation_version'
          )
    ) <> 3 THEN
        RAISE EXCEPTION
            'E5-B1 validation columns missing';
    END IF;

    -- Authenticated users must not be able
    -- to read the decrypted signing secret.
    IF has_table_privilege(
        'authenticated',
        'vault.decrypted_secrets',
        'SELECT'
    )
    OR has_table_privilege(
        'anon',
        'vault.decrypted_secrets',
        'SELECT'
    ) THEN
        RAISE EXCEPTION
            'Vault secret view permissions are unsafe';
    END IF;
END;
$$;


-- 2. Attested POD completion RPC
--
-- Signature matches pod_attestation.py:
--
-- dispatchly-pod-v1
-- agency_uuid
-- load_uuid
-- document_uuid
-- sha256_hex
-- size_bytes
-- mime_type
--
-- Lines are joined with LF (\n).
-- Key is Base64-decoded before HMAC.

CREATE OR REPLACE FUNCTION
public.dispatchly_complete_pod_upload_attested(
    p_agency_id uuid,
    p_load_id uuid,
    p_document_id uuid,
    p_sha256 text,
    p_signature text,
    p_size_bytes bigint,
    p_mime_type text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_carrier_id uuid;
    v_doc public.documents%ROWTYPE;

    v_secret text;
    v_key bytea;
    v_message text;
    v_expected_signature text;
BEGIN
    -- Authentication and agency role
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
            MESSAGE = 'POD completion denied';
    END IF;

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
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Load not found';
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

    SELECT *
    INTO v_doc
    FROM public.documents
    WHERE id = p_document_id
      AND agency_id = p_agency_id
      AND carrier_id = v_carrier_id
      AND load_id = p_load_id
      AND kind = 'pod'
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
    PERFORM public.dispatchly_complete_pod_upload(
        p_agency_id,
        p_load_id,
        p_document_id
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


-- 3. Restrict execution

REVOKE ALL ON FUNCTION
public.dispatchly_complete_pod_upload_attested(
    uuid,uuid,uuid,text,text,bigint,text
)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
public.dispatchly_complete_pod_upload_attested(
    uuid,uuid,uuid,text,text,bigint,text
)
TO authenticated;

-- The old completion RPC remains in place
-- until the coordinated E5-B3 cutover.

NOTIFY pgrst, 'reload schema';

COMMIT;
