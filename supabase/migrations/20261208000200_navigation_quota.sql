BEGIN;

CREATE TABLE dispatchly_private.navigation_usage (
    agency_id uuid PRIMARY KEY REFERENCES public.agencies(id) ON DELETE CASCADE,
    utc_day date NOT NULL DEFAULT CURRENT_DATE,
    request_count integer NOT NULL DEFAULT 0 CHECK (request_count >= 0),
    daily_limit integer NOT NULL DEFAULT 100 CHECK (daily_limit BETWEEN 0 AND 100000)
);
ALTER TABLE dispatchly_private.navigation_usage ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON dispatchly_private.navigation_usage FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION public.dispatchly_navigation_quota(p_agency_id uuid, p_units integer)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    current_utc_day date := (pg_catalog.clock_timestamp() AT TIME ZONE 'UTC')::date;
BEGIN
    IF NOT dispatchly_private.has_role(p_agency_id, ARRAY['owner','manager','dispatcher']) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Navigation access denied';
    END IF;
    IF p_units IS NULL OR p_units NOT BETWEEN 1 AND 8 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid navigation request count';
    END IF;

    INSERT INTO dispatchly_private.navigation_usage AS usage (agency_id, utc_day, request_count)
    VALUES (p_agency_id, current_utc_day, p_units)
    ON CONFLICT (agency_id) DO UPDATE
    SET utc_day = current_utc_day,
        request_count = CASE WHEN usage.utc_day = current_utc_day THEN usage.request_count ELSE 0 END + p_units
    WHERE usage.utc_day <= current_utc_day
      AND CASE WHEN usage.utc_day = current_utc_day THEN usage.request_count ELSE 0 END + p_units <= usage.daily_limit;
    RETURN FOUND;
END;
$$;
REVOKE ALL ON FUNCTION public.dispatchly_navigation_quota(uuid, integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.dispatchly_navigation_quota(uuid, integer) TO authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;
