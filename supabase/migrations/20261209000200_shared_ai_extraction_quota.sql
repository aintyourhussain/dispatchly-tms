BEGIN;

CREATE TABLE dispatchly_private.ai_extraction_uploads (
    agency_id uuid NOT NULL REFERENCES public.agencies(id) ON DELETE CASCADE,
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX ai_extraction_uploads_window_idx
    ON dispatchly_private.ai_extraction_uploads (agency_id, user_id, created_at);

ALTER TABLE dispatchly_private.ai_extraction_uploads ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON dispatchly_private.ai_extraction_uploads FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.dispatchly_reserve_ai_extraction(p_agency_id uuid)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
    current_user_id uuid := auth.uid();
    window_start timestamptz;
    request_count integer;
BEGIN
    IF current_user_id IS NULL
       OR NOT coalesce(dispatchly_private.has_role(
           p_agency_id, ARRAY['owner','manager']::text[]
       ), false) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'AI extraction permission denied';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(hashtextextended(
        'ai-extraction:' || p_agency_id::text || ':' || current_user_id::text, 0
    ));

    DELETE FROM dispatchly_private.ai_extraction_uploads
    WHERE agency_id = p_agency_id AND user_id = current_user_id
      AND created_at <= clock_timestamp() - interval '60 seconds';

    SELECT count(*)::integer, min(created_at)
    INTO request_count, window_start
    FROM dispatchly_private.ai_extraction_uploads
    WHERE agency_id = p_agency_id AND user_id = current_user_id;

    IF request_count >= 4 THEN
        RETURN greatest(1, ceil(60 - extract(epoch FROM (clock_timestamp() - window_start)))::integer);
    END IF;

    INSERT INTO dispatchly_private.ai_extraction_uploads (agency_id, user_id)
    VALUES (p_agency_id, current_user_id);
    RETURN 0;
END;
$$;

REVOKE ALL ON FUNCTION public.dispatchly_reserve_ai_extraction(uuid)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.dispatchly_reserve_ai_extraction(uuid)
    TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
