
-- DISPATCHLY TMS - TASK 6C.3D
-- Secure Broker Creation and Editing
-- Run only in Supabase DEVELOPMENT.

BEGIN;

-- Require earlier security setup.
DO $$
BEGIN
    IF to_regprocedure(
        'dispatchly_private.has_role(uuid,text[])'
    ) IS NULL THEN
        RAISE EXCEPTION 'Task 5D authorization missing';
    END IF;

    IF to_regclass('public.brokers') IS NULL THEN
        RAISE EXCEPTION 'Brokers table missing';
    END IF;
END;
$$;

-- =====================================
-- CREATE BROKER
-- =====================================

CREATE FUNCTION public.dispatchly_create_broker(
    p_agency_id UUID,
    p_name TEXT,
    p_mc TEXT,
    p_email TEXT,
    p_phone TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_id UUID;
    v_name TEXT := NULLIF(btrim(p_name), '');
    v_mc TEXT := NULLIF(btrim(p_mc), '');
    v_email TEXT := NULLIF(btrim(p_email), '');
    v_phone TEXT := NULLIF(btrim(p_phone), '');
BEGIN

    IF auth.uid() IS NULL OR NOT COALESCE(
        dispatchly_private.has_role(
            p_agency_id,
            ARRAY['owner', 'manager']::TEXT[]
        ),
        FALSE
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Broker write permission denied';
    END IF;

    IF v_name IS NULL
       OR length(v_name) NOT BETWEEN 2 AND 160
       OR length(v_mc) > 25
       OR length(v_email) > 254
       OR length(v_phone) > 40
       OR (
           v_email IS NOT NULL AND
           v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
       )
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Invalid broker information';
    END IF;

    INSERT INTO public.brokers (
        id,
        agency_id,
        name,
        mc,
        email,
        phone
    )
    VALUES (
        gen_random_uuid(),
        p_agency_id,
        v_name,
        v_mc,
        v_email,
        v_phone
    )
    RETURNING id INTO v_id;

    RETURN v_id;

END;
$$;

-- =====================================
-- UPDATE BROKER
-- =====================================

CREATE FUNCTION public.dispatchly_update_broker(
    p_agency_id UUID,
    p_broker_id UUID,
    p_name TEXT,
    p_mc TEXT,
    p_email TEXT,
    p_phone TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_id UUID;
    v_name TEXT := NULLIF(btrim(p_name), '');
    v_mc TEXT := NULLIF(btrim(p_mc), '');
    v_email TEXT := NULLIF(btrim(p_email), '');
    v_phone TEXT := NULLIF(btrim(p_phone), '');
BEGIN

    IF auth.uid() IS NULL OR NOT COALESCE(
        dispatchly_private.has_role(
            p_agency_id,
            ARRAY['owner', 'manager']::TEXT[]
        ),
        FALSE
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Broker write permission denied';
    END IF;

    IF v_name IS NULL
       OR length(v_name) NOT BETWEEN 2 AND 160
       OR length(v_mc) > 25
       OR length(v_email) > 254
       OR length(v_phone) > 40
       OR (
           v_email IS NOT NULL AND
           v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
       )
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Invalid broker information';
    END IF;

    UPDATE public.brokers
    SET
        name = v_name,
        mc = v_mc,
        email = v_email,
        phone = v_phone
    WHERE id = p_broker_id
      AND agency_id = p_agency_id
    RETURNING id INTO v_id;

    IF v_id IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Broker not found in selected agency';
    END IF;

    RETURN v_id;

END;
$$;

-- =====================================
-- SECURE FUNCTION PERMISSIONS
-- =====================================

REVOKE ALL ON FUNCTION
    public.dispatchly_create_broker(
        UUID, TEXT, TEXT, TEXT, TEXT
    )
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION
    public.dispatchly_update_broker(
        UUID, UUID, TEXT, TEXT, TEXT, TEXT
    )
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_create_broker(
        UUID, TEXT, TEXT, TEXT, TEXT
    )
TO authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_update_broker(
        UUID, UUID, TEXT, TEXT, TEXT, TEXT
    )
TO authenticated;

-- Clients must use authorized RPCs for writes.
REVOKE INSERT, UPDATE, DELETE ON public.brokers
FROM PUBLIC, anon, authenticated;

ALTER TABLE public.brokers
ENABLE ROW LEVEL SECURITY;

-- Refresh Supabase REST API schema cache.
NOTIFY pgrst, 'reload schema';

COMMIT;
