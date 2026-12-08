BEGIN;

CREATE TABLE dispatchly_private.load_rate_confirmations (
    agency_id uuid NOT NULL,
    load_id uuid PRIMARY KEY,
    filename text NOT NULL CHECK (length(filename) BETWEEN 1 AND 160 AND filename ~ '^[A-Za-z0-9._() -]+$'),
    mime_type text NOT NULL CHECK (mime_type IN ('application/pdf','image/jpeg','image/png')),
    content bytea NOT NULL CHECK (octet_length(content) BETWEEN 1 AND 6291456),
    created_at timestamptz NOT NULL DEFAULT now(),
    FOREIGN KEY (load_id) REFERENCES public.loads(id) ON DELETE CASCADE
);
ALTER TABLE dispatchly_private.load_rate_confirmations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON dispatchly_private.load_rate_confirmations FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.dispatchly_import_load_with_confirmation(
    p_agency_id uuid, p_carrier_id uuid, p_existing_broker_id uuid, p_new_broker jsonb,
    p_load_number text, p_origin text, p_destination text,
    p_pickup_date date, p_delivery_date date, p_gross_cents bigint,
    p_filename text, p_mime_type text, p_data_base64 text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    saved_load_id uuid;
    broker_id uuid := p_existing_broker_id;
    matches uuid[];
    broker_mc text := nullif(regexp_replace(p_new_broker->>'p_mc','[^0-9]','','g'),'');
    broker_name text := nullif(regexp_replace(lower(p_new_broker->>'p_name'),'[^a-z0-9]','','g'),'');
    document bytea;
BEGIN
    IF auth.uid() IS NULL OR NOT coalesce(dispatchly_private.has_role(p_agency_id, ARRAY['owner','manager']), false) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Import permission denied';
    END IF;
    IF (p_existing_broker_id IS NULL) = (p_new_broker IS NULL)
       OR p_data_base64 IS NULL OR length(p_data_base64) NOT BETWEEN 4 AND 8388608
       OR p_mime_type IS NULL OR p_mime_type NOT IN ('application/pdf','image/jpeg','image/png') THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid import';
    END IF;
    document := decode(p_data_base64, 'base64');
    IF (p_mime_type='application/pdf' AND substring(document FROM 1 FOR 5)<>decode('255044462d','hex'))
       OR (p_mime_type='image/jpeg' AND substring(document FROM 1 FOR 3)<>decode('ffd8ff','hex'))
       OR (p_mime_type='image/png' AND substring(document FROM 1 FOR 8)<>decode('89504e470d0a1a0a','hex')) THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid confirmation file type';
    END IF;

    IF p_new_broker IS NOT NULL THEN
        -- Same lock as the existing import writer. Resolve again against the full directory.
        PERFORM pg_advisory_xact_lock(hashtextextended('rate-confirmation-broker:' || p_agency_id::text, 0));
        IF broker_mc IS NOT NULL THEN
            SELECT array_agg(b.id) INTO matches FROM public.brokers b
             WHERE b.agency_id=p_agency_id AND regexp_replace(b.mc,'[^0-9]','','g')=broker_mc;
        END IF;
        IF matches IS NULL AND broker_name IS NOT NULL THEN
            SELECT array_agg(b.id) INTO matches FROM public.brokers b
             WHERE b.agency_id=p_agency_id AND regexp_replace(lower(b.name),'[^a-z0-9]','','g')=broker_name
               AND (broker_mc IS NULL OR nullif(regexp_replace(b.mc,'[^0-9]','','g'),'') IS NULL);
        END IF;
        IF cardinality(matches)>1 THEN
            RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Multiple brokers match';
        END IF;
        broker_id := matches[1];
    END IF;

    IF broker_id IS NULL THEN
        saved_load_id := public.dispatchly_create_imported_load(p_agency_id,p_carrier_id,p_new_broker,
            p_load_number,p_origin,p_destination,p_pickup_date,p_delivery_date,p_gross_cents);
    ELSE
        saved_load_id := public.dispatchly_create_load(p_agency_id,p_carrier_id,broker_id,
            p_load_number,p_origin,p_destination,p_pickup_date,p_delivery_date,p_gross_cents);
    END IF;
    INSERT INTO dispatchly_private.load_rate_confirmations(agency_id,load_id,filename,mime_type,content)
    VALUES(p_agency_id,saved_load_id,p_filename,p_mime_type,document);
    RETURN saved_load_id;
END;
$$;

CREATE FUNCTION public.dispatchly_get_rate_confirmation(p_agency_id uuid,p_load_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    result jsonb;
BEGIN
    IF NOT coalesce(dispatchly_private.has_role(p_agency_id, ARRAY['owner','manager','dispatcher','accountant']),false) THEN
        RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Confirmation permission denied';
    END IF;
    SELECT jsonb_build_object('filename',d.filename,'mime_type',d.mime_type,'content',encode(d.content,'base64'))
      INTO result FROM dispatchly_private.load_rate_confirmations d
      JOIN public.loads l ON l.id=d.load_id AND l.agency_id=d.agency_id
     WHERE d.agency_id=p_agency_id AND d.load_id=p_load_id
       AND dispatchly_private.can_access_carrier(p_agency_id,l.carrier_id);
    IF result IS NULL THEN
        RAISE EXCEPTION USING ERRCODE='P0002', MESSAGE='Confirmation unavailable';
    END IF;
    RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION public.dispatchly_import_load_with_confirmation(uuid,uuid,uuid,jsonb,text,text,text,date,date,bigint,text,text,text),
    public.dispatchly_get_rate_confirmation(uuid,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.dispatchly_import_load_with_confirmation(uuid,uuid,uuid,jsonb,text,text,text,date,date,bigint,text,text,text),
    public.dispatchly_get_rate_confirmation(uuid,uuid) TO authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;
