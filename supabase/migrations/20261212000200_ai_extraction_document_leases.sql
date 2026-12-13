BEGIN;

CREATE TABLE dispatchly_private.ai_extraction_document_leases (
    agency_id uuid NOT NULL REFERENCES public.agencies(id) ON DELETE CASCADE,
    fingerprint text NOT NULL CHECK (fingerprint ~ '^[0-9a-f]{64}$'),
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    lease_id uuid NOT NULL,
    expires_at timestamptz NOT NULL,
    PRIMARY KEY (agency_id, fingerprint)
);
CREATE INDEX ai_extraction_document_leases_expiry_idx
    ON dispatchly_private.ai_extraction_document_leases (expires_at);
ALTER TABLE dispatchly_private.ai_extraction_document_leases ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON dispatchly_private.ai_extraction_document_leases FROM PUBLIC, anon, authenticated;

-- A positive value is the existing upload quota's retry time. -1 is an active duplicate.
CREATE FUNCTION public.dispatchly_begin_ai_extraction(
    p_agency_id uuid, p_fingerprint text, p_lease_id uuid, p_lease_seconds integer
) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
    caller uuid := auth.uid();
    retry_seconds integer;
BEGIN
    IF caller IS NULL OR NOT coalesce(
        dispatchly_private.has_role(p_agency_id, ARRAY['owner','manager']::text[]), false
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'AI extraction permission denied';
    END IF;
    IF p_fingerprint IS NULL OR p_fingerprint !~ '^[0-9a-f]{64}$'
       OR p_lease_id IS NULL OR p_lease_seconds IS NULL OR p_lease_seconds NOT BETWEEN 30 AND 610 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid extraction lease';
    END IF;

    DELETE FROM dispatchly_private.ai_extraction_document_leases
    WHERE (agency_id, fingerprint) IN (
        SELECT agency_id, fingerprint FROM dispatchly_private.ai_extraction_document_leases
        WHERE expires_at <= clock_timestamp()
        ORDER BY expires_at LIMIT 32 FOR UPDATE SKIP LOCKED
    );
    INSERT INTO dispatchly_private.ai_extraction_document_leases AS leases (
        agency_id, fingerprint, user_id, lease_id, expires_at
    ) VALUES (
        p_agency_id, p_fingerprint, caller, p_lease_id, clock_timestamp() + make_interval(secs => p_lease_seconds)
    )
    ON CONFLICT (agency_id, fingerprint) DO UPDATE
    SET user_id = EXCLUDED.user_id, lease_id = EXCLUDED.lease_id, expires_at = EXCLUDED.expires_at
    WHERE leases.expires_at <= clock_timestamp();
    IF NOT FOUND THEN
        RETURN -1;
    END IF;

    retry_seconds := public.dispatchly_reserve_ai_extraction(p_agency_id);
    IF retry_seconds > 0 THEN
        DELETE FROM dispatchly_private.ai_extraction_document_leases
        WHERE agency_id = p_agency_id AND fingerprint = p_fingerprint AND lease_id = p_lease_id;
    END IF;
    RETURN retry_seconds;
END
$$;

CREATE FUNCTION public.dispatchly_end_ai_extraction(p_agency_id uuid, p_fingerprint text, p_lease_id uuid)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    DELETE FROM dispatchly_private.ai_extraction_document_leases
    WHERE agency_id = p_agency_id AND fingerprint = p_fingerprint AND lease_id = p_lease_id
      AND user_id = auth.uid();
    RETURN FOUND;
END
$$;

REVOKE ALL ON FUNCTION public.dispatchly_begin_ai_extraction(uuid,text,uuid,integer),
    public.dispatchly_end_ai_extraction(uuid,text,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.dispatchly_begin_ai_extraction(uuid,text,uuid,integer),
    public.dispatchly_end_ai_extraction(uuid,text,uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
