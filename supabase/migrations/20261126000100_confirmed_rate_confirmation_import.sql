BEGIN;

CREATE FUNCTION public.dispatchly_create_imported_load(
    p_agency_id uuid, p_carrier_id uuid, p_new_broker jsonb,
    p_load_number text, p_origin text, p_destination text,
    p_pickup_date date, p_delivery_date date, p_gross_cents bigint
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    broker_id uuid;
    broker_mc text := nullif(regexp_replace(p_new_broker->>'p_mc', '[^0-9]', '', 'g'), '');
    broker_name text := nullif(regexp_replace(lower(p_new_broker->>'p_name'), '[^a-z0-9]', '', 'g'), '');
    broker_email text := nullif(lower(btrim(p_new_broker->>'p_email')), '');
    broker_phone text := nullif(regexp_replace(regexp_replace(p_new_broker->>'p_phone', '[^0-9]', '', 'g'), '^1([0-9]{10})$', '\1'), '');
BEGIN
    IF auth.uid() IS NULL OR NOT coalesce(dispatchly_private.has_role(p_agency_id, ARRAY['owner','manager']), false) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Import permission denied';
    END IF;
    IF jsonb_typeof(p_new_broker) IS DISTINCT FROM 'object' OR broker_name IS NULL THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid new broker';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('rate-confirmation-broker:' || p_agency_id::text, 0));
    IF EXISTS (
        SELECT 1 FROM public.brokers b WHERE b.agency_id = p_agency_id AND (
            (broker_mc IS NOT NULL AND regexp_replace(b.mc, '[^0-9]', '', 'g') = broker_mc)
            OR (regexp_replace(lower(b.name), '[^a-z0-9]', '', 'g') = broker_name AND (
                lower(btrim(b.email)) = broker_email
                OR (length(broker_phone) = 10 AND regexp_replace(
                    regexp_replace(b.phone, '[^0-9]', '', 'g'), '^1([0-9]{10})$', '\1'
                ) = broker_phone)
                OR (broker_mc IS NULL AND broker_email IS NULL AND broker_phone IS NULL)
            ))
        )
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '23505', MESSAGE = 'Review existing agency brokers';
    END IF;
    broker_id := public.dispatchly_create_broker(p_agency_id, p_new_broker->>'p_name',
        p_new_broker->>'p_mc', p_new_broker->>'p_email', p_new_broker->>'p_phone');

    -- The existing writer enforces tenant references and load uniqueness. Failure rolls back both writes.
    RETURN public.dispatchly_create_load(p_agency_id, p_carrier_id, broker_id,
        p_load_number, p_origin, p_destination, p_pickup_date, p_delivery_date, p_gross_cents);
END;
$$;

REVOKE ALL ON FUNCTION public.dispatchly_create_imported_load(uuid,uuid,jsonb,text,text,text,date,date,bigint)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.dispatchly_create_imported_load(uuid,uuid,jsonb,text,text,text,date,date,bigint)
    TO authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;
