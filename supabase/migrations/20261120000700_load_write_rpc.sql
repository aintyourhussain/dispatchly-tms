
-- DISPATCHLY TMS — TASK 6C.3E
-- Secure load creation and editing
-- Supabase DEVELOPMENT only

BEGIN;

-- Check required schema before changing anything.
DO $$
DECLARE
    v_column text;
BEGIN
    IF to_regclass('public.loads') IS NULL
       OR to_regclass('public.agency_carriers') IS NULL
       OR to_regclass('public.brokers') IS NULL
       OR to_regprocedure(
           'dispatchly_private.has_role(uuid,text[])'
       ) IS NULL THEN
        RAISE EXCEPTION
          'Load schema or authorization helper missing';
    END IF;

    FOREACH v_column IN ARRAY ARRAY[
        'id', 'agency_id', 'carrier_id', 'broker_id',
        'load_number', 'origin', 'destination',
        'pickup_date', 'delivery_date',
        'gross_cents', 'status', 'pod_status'
    ]
    LOOP
        IF NOT EXISTS (
            SELECT 1
            FROM information_schema.columns
            WHERE table_schema = 'public'
              AND table_name = 'loads'
              AND column_name = v_column
        ) THEN
            RAISE EXCEPTION
              'Missing loads column: %', v_column;
        END IF;
    END LOOP;

    IF EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'loads'
          AND (
            (column_name IN (
                'id', 'agency_id', 'carrier_id', 'broker_id'
             ) AND data_type <> 'uuid')
            OR
            (column_name IN (
                'pickup_date', 'delivery_date'
             ) AND data_type <> 'date')
            OR
            (column_name = 'gross_cents'
             AND data_type <> 'bigint')
          )
    ) THEN
        RAISE EXCEPTION
          'Loads column types differ from Task 6C.3E design';
    END IF;
END;
$$;

-- Enforce same-agency carrier relationships.
-- Existing valid FK constraints are preserved.
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.loads'::regclass
          AND confrelid = 'public.agency_carriers'::regclass
          AND contype = 'f'
          AND pg_get_constraintdef(oid)
             LIKE 'FOREIGN KEY (agency_id, carrier_id) REFERENCES%'
    ) THEN
        ALTER TABLE public.loads
        ADD CONSTRAINT loads_6c3e_agency_carrier_fk
        FOREIGN KEY (agency_id, carrier_id)
        REFERENCES public.agency_carriers(
            agency_id, carrier_id
        );
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.loads'::regclass
          AND confrelid = 'public.brokers'::regclass
          AND contype = 'f'
          AND pg_get_constraintdef(oid)
             LIKE 'FOREIGN KEY (agency_id, broker_id) REFERENCES%'
    ) THEN
        ALTER TABLE public.loads
        ADD CONSTRAINT loads_6c3e_agency_broker_fk
        FOREIGN KEY (agency_id, broker_id)
        REFERENCES public.brokers(agency_id, id);
    END IF;
END;
$$;

-- Add business validation constraints.
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.loads'::regclass
          AND conname = 'loads_6c3e_valid_fields'
    ) THEN
        ALTER TABLE public.loads
        ADD CONSTRAINT loads_6c3e_valid_fields
        CHECK (
            length(btrim(load_number)) BETWEEN 1 AND 60
            AND length(btrim(origin)) BETWEEN 2 AND 200
            AND length(btrim(destination)) BETWEEN 2 AND 200
            AND gross_cents >= 0
            AND delivery_date >= pickup_date
        );
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.loads'::regclass
          AND contype = 'u'
          AND pg_get_constraintdef(oid)
              = 'UNIQUE (agency_id, load_number)'
    ) THEN
        ALTER TABLE public.loads
        ADD CONSTRAINT loads_6c3e_agency_load_number_key
        UNIQUE (agency_id, load_number);
    END IF;
END;
$$;

-- =========================================
-- CREATE LOAD
-- =========================================

CREATE OR REPLACE FUNCTION public.dispatchly_create_load(
    p_agency_id uuid,
    p_carrier_id uuid,
    p_broker_id uuid,
    p_load_number text,
    p_origin text,
    p_destination text,
    p_pickup_date date,
    p_delivery_date date,
    p_gross_cents bigint
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_id uuid;
    v_number text := NULLIF(btrim(p_load_number), '');
    v_origin text := NULLIF(btrim(p_origin), '');
    v_destination text := NULLIF(btrim(p_destination), '');
BEGIN
    IF auth.uid() IS NULL
       OR NOT COALESCE(
          dispatchly_private.has_role(
              p_agency_id,
              ARRAY['owner', 'manager']::text[]
          ), false
       ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Load write permission denied';
    END IF;

    IF p_carrier_id IS NULL
       OR p_broker_id IS NULL
       OR v_number IS NULL
       OR length(v_number) > 60
       OR v_origin IS NULL
       OR length(v_origin) > 200
       OR length(v_origin) < 2
       OR v_destination IS NULL
       OR length(v_destination) > 200
       OR length(v_destination) < 2
       OR p_pickup_date IS NULL
       OR p_delivery_date IS NULL
       OR p_delivery_date < p_pickup_date
       OR p_gross_cents IS NULL
       OR p_gross_cents < 0
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Invalid load information';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.agency_carriers ac
        WHERE ac.agency_id = p_agency_id
          AND ac.carrier_id = p_carrier_id
          AND ac.status = 'active'
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Carrier is not active in selected agency';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.brokers b
        WHERE b.id = p_broker_id
          AND b.agency_id = p_agency_id
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Broker is not in selected agency';
    END IF;

    INSERT INTO public.loads (
        id, agency_id, carrier_id, broker_id,
        load_number, origin, destination,
        pickup_date, delivery_date, gross_cents,
        status, pod_status
    )
    VALUES (
        gen_random_uuid(),
        p_agency_id,
        p_carrier_id,
        p_broker_id,
        v_number,
        v_origin,
        v_destination,
        p_pickup_date,
        p_delivery_date,
        p_gross_cents,
        'booked',
        'pending'
    )
    RETURNING id INTO v_id;

    RETURN v_id;
END;
$$;

-- =========================================
-- EDIT LOAD
-- =========================================

CREATE OR REPLACE FUNCTION public.dispatchly_update_load(
    p_agency_id uuid,
    p_load_id uuid,
    p_carrier_id uuid,
    p_broker_id uuid,
    p_load_number text,
    p_origin text,
    p_destination text,
    p_pickup_date date,
    p_delivery_date date,
    p_gross_cents bigint
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_id uuid;
    v_status text;
    v_number text := NULLIF(btrim(p_load_number), '');
    v_origin text := NULLIF(btrim(p_origin), '');
    v_destination text := NULLIF(btrim(p_destination), '');
BEGIN
    IF auth.uid() IS NULL
       OR NOT COALESCE(
          dispatchly_private.has_role(
              p_agency_id,
              ARRAY['owner', 'manager']::text[]
          ), false
       ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Load write permission denied';
    END IF;

    IF p_load_id IS NULL
       OR p_carrier_id IS NULL
       OR p_broker_id IS NULL
       OR v_number IS NULL
       OR length(v_number) > 60
       OR v_origin IS NULL
       OR length(v_origin) NOT BETWEEN 2 AND 200
       OR v_destination IS NULL
       OR length(v_destination) NOT BETWEEN 2 AND 200
       OR p_pickup_date IS NULL
       OR p_delivery_date IS NULL
       OR p_delivery_date < p_pickup_date
       OR p_gross_cents IS NULL
       OR p_gross_cents < 0
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Invalid load information';
    END IF;

    SELECT status INTO v_status
    FROM public.loads
    WHERE id = p_load_id
      AND agency_id = p_agency_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Load not found in selected agency';
    END IF;

    -- Stage 1 permits editing booked loads only.
    -- Dispatched, delivered and invoiced load changes
    -- require a separate controlled workflow.
    IF v_status <> 'booked' THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Only booked loads can be edited';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.invoice_lines il
        WHERE il.load_id = p_load_id
          AND il.agency_id = p_agency_id
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Invoiced load cannot be edited';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.agency_carriers ac
        WHERE ac.agency_id = p_agency_id
          AND ac.carrier_id = p_carrier_id
          AND ac.status = 'active'
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Carrier is not active in selected agency';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.brokers b
        WHERE b.id = p_broker_id
          AND b.agency_id = p_agency_id
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Broker is not in selected agency';
    END IF;

    UPDATE public.loads
    SET carrier_id = p_carrier_id,
        broker_id = p_broker_id,
        load_number = v_number,
        origin = v_origin,
        destination = v_destination,
        pickup_date = p_pickup_date,
        delivery_date = p_delivery_date,
        gross_cents = p_gross_cents
    WHERE id = p_load_id
      AND agency_id = p_agency_id
    RETURNING id INTO v_id;

    RETURN v_id;
END;
$$;

-- Function execution is denied by default.
REVOKE ALL ON FUNCTION
    public.dispatchly_create_load(
        uuid, uuid, uuid, text, text,
        text, date, date, bigint
    )
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION
    public.dispatchly_update_load(
        uuid, uuid, uuid, uuid, text, text,
        text, date, date, bigint
    )
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_create_load(
        uuid, uuid, uuid, text, text,
        text, date, date, bigint
    )
TO authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_update_load(
        uuid, uuid, uuid, uuid, text, text,
        text, date, date, bigint
    )
TO authenticated;

-- No direct client table writes.
REVOKE INSERT, UPDATE, DELETE
ON public.loads
FROM PUBLIC, anon, authenticated;

ALTER TABLE public.loads ENABLE ROW LEVEL SECURITY;

NOTIFY pgrst, 'reload schema';

COMMIT;
