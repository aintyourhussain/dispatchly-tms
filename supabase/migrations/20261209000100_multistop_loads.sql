BEGIN;

CREATE TABLE IF NOT EXISTS public.load_stops (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    agency_id uuid NOT NULL,
    carrier_id uuid NOT NULL,
    load_id uuid NOT NULL,
    sequence_no smallint NOT NULL CHECK (sequence_no BETWEEN 1 AND 50),
    stop_type text NOT NULL CHECK (stop_type IN ('pickup', 'delivery')),
    facility text,
    location text NOT NULL CHECK (length(btrim(location)) BETWEEN 2 AND 200),
    address text,
    scheduled_date date,
    scheduled_time text,
    instructions text,
    status text NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'in_progress', 'completed')),
    pod_status text NOT NULL DEFAULT 'not_required'
        CHECK (pod_status IN ('not_required', 'pending', 'uploaded', 'verified')),
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT load_stops_agency_load_sequence_key
        UNIQUE (agency_id, load_id, sequence_no),
    CONSTRAINT load_stops_agency_carrier_load_id_key
        UNIQUE (agency_id, carrier_id, load_id, id),
    CONSTRAINT load_stops_load_fk
        FOREIGN KEY (agency_id, carrier_id, load_id)
        REFERENCES public.loads (agency_id, carrier_id, id)
        ON DELETE CASCADE,
    CONSTRAINT load_stops_pod_type_check
        CHECK (
            (stop_type = 'delivery' AND pod_status <> 'not_required')
            OR (stop_type = 'pickup' AND pod_status = 'not_required')
        )
);

CREATE INDEX IF NOT EXISTS load_stops_route_idx
    ON public.load_stops (agency_id, load_id, sequence_no);
CREATE INDEX IF NOT EXISTS load_stops_carrier_status_idx
    ON public.load_stops (agency_id, carrier_id, status, scheduled_date);

ALTER TABLE public.load_events ADD COLUMN IF NOT EXISTS load_stop_id uuid;
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_constraint
        WHERE conrelid = 'public.load_events'::regclass
          AND conname = 'load_events_load_stop_fk'
    ) THEN
        ALTER TABLE public.load_events
            ADD CONSTRAINT load_events_load_stop_fk
            FOREIGN KEY (agency_id, carrier_id, load_id, load_stop_id)
            REFERENCES public.load_stops (agency_id, carrier_id, load_id, id);
    END IF;
END;
$$;

ALTER TABLE public.load_stops ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.load_stops FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.load_stops TO authenticated;
CREATE POLICY load_stops_read
    ON public.load_stops FOR SELECT TO authenticated
    USING (dispatchly_private.can_access_carrier(agency_id, carrier_id));

INSERT INTO public.load_stops (
    agency_id, carrier_id, load_id, sequence_no, stop_type,
    location, scheduled_date, status, pod_status
)
SELECT agency_id, carrier_id, id, 1, 'pickup', origin, pickup_date,
       CASE WHEN status = 'delivered' OR status IN ('picked_up','in_transit') THEN 'completed' ELSE 'pending' END,
       'not_required'
FROM public.loads l
WHERE NOT EXISTS (
    SELECT 1 FROM public.load_stops s WHERE s.agency_id = l.agency_id AND s.load_id = l.id
)
UNION ALL
SELECT agency_id, carrier_id, id, 2, 'delivery', destination, delivery_date,
       CASE WHEN status = 'delivered' THEN 'completed' ELSE 'pending' END,
       CASE WHEN pod_status = 'pending' THEN 'pending' ELSE pod_status END
FROM public.loads l
WHERE NOT EXISTS (
    SELECT 1 FROM public.load_stops s WHERE s.agency_id = l.agency_id AND s.load_id = l.id
);

CREATE FUNCTION dispatchly_private.replace_load_stops(
    p_agency_id uuid, p_load_id uuid, p_stops jsonb
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
    stop_count integer;
    invalid_stop boolean;
    load_route record;
BEGIN
    IF NOT coalesce(dispatchly_private.has_role(
        p_agency_id, ARRAY['owner','manager']::text[]
    ), false) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Load stop write permission denied';
    END IF;
    IF jsonb_typeof(p_stops) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid load stops';
    END IF;

    stop_count := jsonb_array_length(p_stops);
    IF stop_count NOT BETWEEN 2 AND 50 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'A load requires 2-50 ordered stops';
    END IF;

    IF p_stops->0->>'stop_type' IS DISTINCT FROM 'pickup'
       OR p_stops->(stop_count - 1)->>'stop_type' IS DISTINCT FROM 'delivery' THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'The first stop must be pickup and the last stop must be delivery';
    END IF;

    SELECT EXISTS (
        SELECT 1
        FROM jsonb_array_elements(p_stops) WITH ORDINALITY AS item(stop, position)
        WHERE jsonb_typeof(stop) IS DISTINCT FROM 'object'
           OR coalesce(stop->>'stop_type','') NOT IN ('pickup','delivery')
           OR length(btrim(coalesce(stop->>'location',''))) NOT BETWEEN 2 AND 200
           OR (stop ? 'facility' AND jsonb_typeof(stop->'facility') IS DISTINCT FROM 'string'
               AND jsonb_typeof(stop->'facility') IS DISTINCT FROM 'null')
           OR (stop ? 'address' AND jsonb_typeof(stop->'address') IS DISTINCT FROM 'string'
               AND jsonb_typeof(stop->'address') IS DISTINCT FROM 'null')
           OR (stop ? 'scheduled_date' AND jsonb_typeof(stop->'scheduled_date') IS DISTINCT FROM 'string'
               AND jsonb_typeof(stop->'scheduled_date') IS DISTINCT FROM 'null')
           OR (stop ? 'scheduled_time' AND jsonb_typeof(stop->'scheduled_time') IS DISTINCT FROM 'string'
               AND jsonb_typeof(stop->'scheduled_time') IS DISTINCT FROM 'null')
           OR (stop ? 'instructions' AND jsonb_typeof(stop->'instructions') IS DISTINCT FROM 'string'
               AND jsonb_typeof(stop->'instructions') IS DISTINCT FROM 'null')
           OR length(coalesce(stop->>'facility','')) > 160
           OR length(coalesce(stop->>'address','')) > 300
           OR length(coalesce(stop->>'scheduled_time','')) > 80
           OR length(coalesce(stop->>'instructions','')) > 500
           OR (stop ? 'scheduled_date' AND nullif(stop->>'scheduled_date','') IS NOT NULL
               AND (stop->>'scheduled_date')::date IS NULL)
           OR (position = 1 AND stop->>'stop_type' <> 'pickup')
           OR (position = stop_count AND stop->>'stop_type' <> 'delivery')
    ) INTO invalid_stop;

    IF invalid_stop THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid load stop information';
    END IF;

    SELECT l.origin, l.destination, l.pickup_date, l.delivery_date, l.carrier_id
    INTO load_route
    FROM public.loads l
    WHERE l.id = p_load_id AND l.agency_id = p_agency_id
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Load not found in selected agency';
    END IF;

    IF btrim(p_stops->0->>'location') IS DISTINCT FROM btrim(load_route.origin)
       OR btrim(p_stops->(stop_count - 1)->>'location') IS DISTINCT FROM btrim(load_route.destination)
       OR nullif(p_stops->0->>'scheduled_date','')::date IS DISTINCT FROM load_route.pickup_date
       OR nullif(p_stops->(stop_count - 1)->>'scheduled_date','')::date IS DISTINCT FROM load_route.delivery_date
       OR EXISTS (
           SELECT 1
           FROM (
               SELECT nullif(stop->>'scheduled_date','')::date AS stop_date,
                      max(nullif(stop->>'scheduled_date','')::date)
                          OVER (ORDER BY position ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING)
                          AS previous_date
               FROM jsonb_array_elements(p_stops) WITH ORDINALITY AS item(stop, position)
           ) ordered
           WHERE ordered.stop_date IS NOT NULL
             AND ordered.previous_date IS NOT NULL
             AND ordered.stop_date < ordered.previous_date
       ) THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Stop locations or dates do not match the load route';
    END IF;

    DELETE FROM public.load_stops
    WHERE agency_id = p_agency_id AND load_id = p_load_id;

    INSERT INTO public.load_stops (
        agency_id, carrier_id, load_id, sequence_no, stop_type, facility,
        location, address, scheduled_date, scheduled_time, instructions,
        pod_status
    )
    SELECT p_agency_id, load_route.carrier_id, p_load_id, item.position::smallint,
           item.stop->>'stop_type', nullif(btrim(item.stop->>'facility'),''),
           btrim(item.stop->>'location'), nullif(btrim(item.stop->>'address'),''),
           nullif(item.stop->>'scheduled_date','')::date,
           nullif(btrim(item.stop->>'scheduled_time'),''),
           nullif(btrim(item.stop->>'instructions'),''),
           CASE WHEN item.stop->>'stop_type' = 'delivery' THEN 'pending' ELSE 'not_required' END
    FROM jsonb_array_elements(p_stops) WITH ORDINALITY AS item(stop, position);

END;
$$;

CREATE FUNCTION public.dispatchly_create_load_with_stops(
    p_agency_id uuid, p_carrier_id uuid, p_broker_id uuid, p_load_number text,
    p_origin text, p_destination text, p_pickup_date date, p_delivery_date date,
    p_gross_cents bigint, p_stops jsonb
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE result uuid;
BEGIN
    result := public.dispatchly_create_load(
        p_agency_id, p_carrier_id, p_broker_id, p_load_number, p_origin,
        p_destination, p_pickup_date, p_delivery_date, p_gross_cents
    );
    PERFORM dispatchly_private.replace_load_stops(p_agency_id, result, p_stops);
    RETURN result;
END;
$$;

CREATE FUNCTION public.dispatchly_update_load_with_stops(
    p_agency_id uuid, p_load_id uuid, p_carrier_id uuid, p_broker_id uuid,
    p_load_number text, p_origin text, p_destination text, p_pickup_date date,
    p_delivery_date date, p_gross_cents bigint, p_stops jsonb
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE result uuid;
BEGIN
    result := public.dispatchly_update_load(
        p_agency_id, p_load_id, p_carrier_id, p_broker_id, p_load_number,
        p_origin, p_destination, p_pickup_date, p_delivery_date, p_gross_cents
    );
    PERFORM dispatchly_private.replace_load_stops(p_agency_id, result, p_stops);
    RETURN result;
END;
$$;

CREATE FUNCTION public.dispatchly_create_imported_load_with_stops(
    p_agency_id uuid, p_carrier_id uuid, p_new_broker jsonb, p_load_number text,
    p_origin text, p_destination text, p_pickup_date date, p_delivery_date date,
    p_gross_cents bigint, p_stops jsonb
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE result uuid;
BEGIN
    result := public.dispatchly_create_imported_load(
        p_agency_id, p_carrier_id, p_new_broker, p_load_number, p_origin,
        p_destination, p_pickup_date, p_delivery_date, p_gross_cents
    );
    PERFORM dispatchly_private.replace_load_stops(p_agency_id, result, p_stops);
    RETURN result;
END;
$$;

CREATE FUNCTION public.dispatchly_import_load_with_confirmation_stops(
    p_agency_id uuid, p_carrier_id uuid, p_existing_broker_id uuid,
    p_new_broker jsonb, p_load_number text, p_origin text, p_destination text,
    p_pickup_date date, p_delivery_date date, p_gross_cents bigint,
    p_filename text, p_mime_type text, p_data_base64 text, p_stops jsonb
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE result uuid;
BEGIN
    result := public.dispatchly_import_load_with_confirmation(
        p_agency_id, p_carrier_id, p_existing_broker_id, p_new_broker,
        p_load_number, p_origin, p_destination, p_pickup_date,
        p_delivery_date, p_gross_cents, p_filename, p_mime_type, p_data_base64
    );
    PERFORM dispatchly_private.replace_load_stops(p_agency_id, result, p_stops);
    RETURN result;
END;
$$;

CREATE FUNCTION public.dispatchly_transition_load_stop(
    p_agency_id uuid, p_load_id uuid, p_stop_id uuid,
    p_expected_status text, p_next_status text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    load_row public.loads%ROWTYPE;
    stop_row public.load_stops%ROWTYPE;
BEGIN
    IF auth.uid() IS NULL OR NOT coalesce(dispatchly_private.has_role(
        p_agency_id, ARRAY['owner','manager','dispatcher']::text[]
    ), false) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Stop status permission denied';
    END IF;
    SELECT * INTO load_row FROM public.loads
    WHERE id = p_load_id AND agency_id = p_agency_id
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Load not found';
    END IF;
    IF NOT coalesce(dispatchly_private.can_access_carrier(p_agency_id, load_row.carrier_id), false) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Carrier access denied';
    END IF;
    IF load_row.status IN ('delivered','cancelled') THEN
        RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Closed loads cannot change stop status';
    END IF;
    SELECT * INTO stop_row FROM public.load_stops
    WHERE id = p_stop_id AND agency_id = p_agency_id AND load_id = p_load_id
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Load stop not found';
    END IF;
    IF stop_row.status IS DISTINCT FROM p_expected_status THEN
        RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Stop status changed; refresh first';
    END IF;
    IF p_next_status = 'in_progress'
       AND stop_row.sequence_no = 1
       AND load_row.status <> 'dispatched' THEN
        RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Dispatch the load before starting its first stop';
    END IF;
    IF NOT ((stop_row.status = 'pending' AND p_next_status = 'in_progress')
         OR (stop_row.status = 'in_progress' AND p_next_status = 'completed')) THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid stop status transition';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.load_stops previous
        WHERE previous.agency_id = p_agency_id AND previous.load_id = p_load_id
          AND previous.sequence_no < stop_row.sequence_no
          AND previous.status <> 'completed'
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Complete earlier stops first';
    END IF;
    IF p_next_status = 'in_progress' AND EXISTS (
        SELECT 1 FROM public.load_stops active
        WHERE active.agency_id = p_agency_id AND active.load_id = p_load_id
          AND active.status = 'in_progress' AND active.id <> p_stop_id
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Another stop is already in progress';
    END IF;

    UPDATE public.load_stops SET status = p_next_status
    WHERE id = p_stop_id AND agency_id = p_agency_id AND load_id = p_load_id;

    INSERT INTO public.load_events (
        agency_id, carrier_id, load_id, load_stop_id, event_type, note, actor_id
    ) VALUES (
        p_agency_id, load_row.carrier_id, p_load_id, p_stop_id,
        'stop_status_changed',
        'Stop ' || stop_row.sequence_no::text || ' (' || stop_row.stop_type || '): '
            || stop_row.status || ' -> ' || p_next_status,
        auth.uid()
    );

    IF p_next_status = 'in_progress'
       AND stop_row.stop_type = 'delivery'
       AND load_row.status = 'picked_up' THEN
        UPDATE public.loads SET status = 'in_transit'
        WHERE id = p_load_id AND agency_id = p_agency_id;
    END IF;

    IF p_next_status = 'completed'
       AND stop_row.stop_type = 'pickup'
       AND load_row.status = 'dispatched'
       AND NOT EXISTS (
           SELECT 1 FROM public.load_stops pickup
           WHERE pickup.agency_id = p_agency_id AND pickup.load_id = p_load_id
             AND pickup.stop_type = 'pickup' AND pickup.status <> 'completed'
       ) THEN
        UPDATE public.loads SET status = 'picked_up'
        WHERE id = p_load_id AND agency_id = p_agency_id;
    END IF;

    IF p_next_status = 'completed'
       AND NOT EXISTS (
           SELECT 1 FROM public.load_stops remaining
           WHERE remaining.agency_id = p_agency_id AND remaining.load_id = p_load_id
             AND remaining.status <> 'completed'
       ) THEN
        UPDATE public.loads SET status = 'delivered'
        WHERE id = p_load_id AND agency_id = p_agency_id;
    END IF;
    RETURN p_load_id;
END;
$$;

CREATE OR REPLACE FUNCTION dispatchly_private.carrier_app_load_json(l public.loads)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = '' AS $$
    SELECT jsonb_build_object(
        'id', l.id, 'agency_id', l.agency_id, 'carrier_id', l.carrier_id,
        'load_number', l.load_number, 'origin', l.origin, 'destination', l.destination,
        'pickup_date', l.pickup_date, 'delivery_date', l.delivery_date, 'gross_cents', l.gross_cents,
        'status', l.status, 'pod_status', l.pod_status, 'created_at', l.created_at,
        'stops', (
            SELECT coalesce(jsonb_agg(jsonb_build_object(
                'id', s.id, 'sequence_no', s.sequence_no, 'stop_type', s.stop_type,
                'facility', s.facility, 'location', s.location, 'address', s.address,
                'scheduled_date', s.scheduled_date, 'scheduled_time', s.scheduled_time,
                'instructions', s.instructions, 'status', s.status, 'pod_status', s.pod_status
            ) ORDER BY s.sequence_no), '[]'::jsonb)
            FROM public.load_stops s
            WHERE s.agency_id = l.agency_id AND s.carrier_id = l.carrier_id AND s.load_id = l.id
        ),
        'broker', jsonb_build_object('id', b.id, 'name', b.name, 'mc', b.mc, 'email', b.email, 'phone', b.phone),
        'truck', CASE WHEN t.id IS NOT NULL THEN jsonb_build_object(
            'id', t.id, 'unit_number', t.unit_number, 'equipment', t.equipment, 'status', t.status) END,
        'driver', CASE WHEN d.id IS NOT NULL THEN jsonb_build_object(
            'id', d.id, 'name', d.name, 'phone', d.phone, 'status', d.status) END
    )
    FROM public.brokers b
    LEFT JOIN public.trucks t ON (t.id, t.agency_id, t.carrier_id) = (l.truck_id, l.agency_id, l.carrier_id)
    LEFT JOIN public.drivers d ON (d.id, d.agency_id, d.carrier_id) = (l.driver_id, l.agency_id, l.carrier_id)
    WHERE b.id = l.broker_id AND b.agency_id = l.agency_id
$$;

REVOKE ALL ON FUNCTION dispatchly_private.replace_load_stops(uuid,uuid,jsonb)
    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.dispatchly_transition_load_stop(uuid,uuid,uuid,text,text)
    FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.dispatchly_create_load_with_stops(uuid,uuid,uuid,text,text,text,date,date,bigint,jsonb),
    public.dispatchly_update_load_with_stops(uuid,uuid,uuid,uuid,text,text,text,date,date,bigint,jsonb),
    public.dispatchly_create_imported_load_with_stops(uuid,uuid,jsonb,text,text,text,date,date,bigint,jsonb),
    public.dispatchly_import_load_with_confirmation_stops(uuid,uuid,uuid,jsonb,text,text,text,date,date,bigint,text,text,text,jsonb)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.dispatchly_create_load_with_stops(uuid,uuid,uuid,text,text,text,date,date,bigint,jsonb),
    public.dispatchly_update_load_with_stops(uuid,uuid,uuid,uuid,text,text,text,date,date,bigint,jsonb),
    public.dispatchly_create_imported_load_with_stops(uuid,uuid,jsonb,text,text,text,date,date,bigint,jsonb),
    public.dispatchly_import_load_with_confirmation_stops(uuid,uuid,uuid,jsonb,text,text,text,date,date,bigint,text,text,text,jsonb)
    TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
