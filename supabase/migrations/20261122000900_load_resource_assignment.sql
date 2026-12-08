
-- DISPATCHLY TMS — TASK 6C.3E-C2
-- Secure Truck & Driver Assignment
-- Supabase DEVELOPMENT only

BEGIN;

-- 1. Check the expected schema.
DO $$
DECLARE
    v_constraint text;
BEGIN
    IF to_regprocedure(
        'dispatchly_private.has_role(uuid,text[])'
    ) IS NULL THEN
        RAISE EXCEPTION 'Authorization helper missing';
    END IF;

    IF to_regclass('public.loads') IS NULL
       OR to_regclass('public.trucks') IS NULL
       OR to_regclass('public.drivers') IS NULL
       OR to_regclass('public.invoice_lines') IS NULL
    THEN
        RAISE EXCEPTION 'Assignment tables missing';
    END IF;

    FOREACH v_constraint IN ARRAY ARRAY[
        'loads_agency_id_carrier_id_driver_id_fkey',
        'loads_agency_id_carrier_id_truck_id_fkey'
    ]
    LOOP
        IF NOT EXISTS (
            SELECT 1
            FROM pg_constraint
            WHERE conrelid = 'public.loads'::regclass
              AND conname = v_constraint
              AND contype = 'f'
        ) THEN
            RAISE EXCEPTION
                'Required foreign key missing: %',
                v_constraint;
        END IF;
    END LOOP;

    IF EXISTS (
        SELECT 1 FROM public.loads
        WHERE (driver_id IS NULL) <> (truck_id IS NULL)
    ) THEN
        RAISE EXCEPTION
          'Existing partial assignments need review';
    END IF;
END;
$$;

-- 2. Prevent half-completed assignments.
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.loads'::regclass
          AND conname = 'loads_6c3ec_assignment_pair_check'
    ) THEN
        ALTER TABLE public.loads
        ADD CONSTRAINT loads_6c3ec_assignment_pair_check
        CHECK (
            (driver_id IS NULL) = (truck_id IS NULL)
        );
    END IF;
END;
$$;

-- 3. Prevent changing the schedule/carrier of a
-- previously assigned load through the old Edit Load API.
CREATE OR REPLACE FUNCTION
dispatchly_private.guard_assigned_load_schedule()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
    IF (
        OLD.truck_id IS NOT NULL
        OR OLD.driver_id IS NOT NULL
    ) AND (
        NEW.agency_id IS DISTINCT FROM OLD.agency_id
        OR NEW.carrier_id IS DISTINCT FROM OLD.carrier_id
        OR NEW.pickup_date IS DISTINCT FROM OLD.pickup_date
        OR NEW.delivery_date IS DISTINCT FROM OLD.delivery_date
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE =
              'Unassign resources before changing carrier or dates';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS
    loads_6c3ec_guard_assignment_dates
ON public.loads;

CREATE TRIGGER loads_6c3ec_guard_assignment_dates
BEFORE UPDATE OF
    agency_id, carrier_id, pickup_date, delivery_date
ON public.loads
FOR EACH ROW
EXECUTE FUNCTION
    dispatchly_private.guard_assigned_load_schedule();

REVOKE ALL ON FUNCTION
    dispatchly_private.guard_assigned_load_schedule()
FROM PUBLIC, anon, authenticated;

-- 4. Authorized assignment and replacement.
CREATE OR REPLACE FUNCTION
public.dispatchly_assign_load_resources(
    p_agency_id uuid,
    p_load_id uuid,
    p_truck_id uuid,
    p_driver_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_carrier_id uuid;
    v_pickup date;
    v_delivery date;
    v_status text;
    v_lock_key text;
BEGIN
    -- Validate identity and role independently
    -- of the FastAPI authorization check.
    IF auth.uid() IS NULL
       OR NOT COALESCE(
           dispatchly_private.has_role(
               p_agency_id,
               ARRAY['owner', 'manager']::text[]
           ), false
       )
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Assignment permission denied';
    END IF;

    IF p_load_id IS NULL
       OR p_truck_id IS NULL
       OR p_driver_id IS NULL
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Load, truck and driver are required';
    END IF;

    -- Lock the selected load to prevent two assignments
    -- changing the same row simultaneously.
    SELECT
        l.carrier_id,
        l.pickup_date,
        l.delivery_date,
        l.status
    INTO
        v_carrier_id,
        v_pickup,
        v_delivery,
        v_status
    FROM public.loads l
    WHERE l.id = p_load_id
      AND l.agency_id = p_agency_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Load not found in selected agency';
    END IF;

    IF v_status <> 'booked' THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Only booked loads can be assigned';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.invoice_lines il
        WHERE il.agency_id = p_agency_id
          AND il.load_id = p_load_id
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Invoiced load cannot be reassigned';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.agency_carriers ac
        WHERE ac.agency_id = p_agency_id
          AND ac.carrier_id = v_carrier_id
          AND ac.status = 'active'
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Carrier is not active in this agency';
    END IF;

    -- Transaction-scoped locks serialize concurrent
    -- assignment attempts for the same resources.
    -- Sorted order reduces deadlock risk.
    FOR v_lock_key IN
        SELECT resource_key
        FROM (
            VALUES
              ('driver:' || p_driver_id::text),
              ('truck:' || p_truck_id::text)
        ) AS resources(resource_key)
        ORDER BY resource_key
    LOOP
        PERFORM pg_catalog.pg_advisory_xact_lock(
            pg_catalog.hashtextextended(v_lock_key, 0)
        );
    END LOOP;

    -- Lock the resource records and verify their
    -- agency, carrier and active status.
    PERFORM 1
    FROM public.trucks t
    WHERE t.id = p_truck_id
      AND t.agency_id = p_agency_id
      AND t.carrier_id = v_carrier_id
      AND lower(btrim(coalesce(t.status, ''))) = 'active'
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE =
              'Truck is not active for this agency and carrier';
    END IF;

    PERFORM 1
    FROM public.drivers d
    WHERE d.id = p_driver_id
      AND d.agency_id = p_agency_id
      AND d.carrier_id = v_carrier_id
      AND lower(btrim(coalesce(d.status, ''))) = 'active'
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE =
              'Driver is not active for this agency and carrier';
    END IF;

    -- Calendar-day overlap rule.
    -- Existing assignments from this load are excluded.
    IF EXISTS (
        SELECT 1
        FROM public.loads other_load
        WHERE other_load.id <> p_load_id
          AND other_load.agency_id = p_agency_id
          AND (
              other_load.truck_id = p_truck_id
              OR other_load.driver_id = p_driver_id
          )
          AND other_load.pickup_date <= v_delivery
          AND other_load.delivery_date >= v_pickup
          AND lower(coalesce(other_load.status, ''))
              NOT IN ('cancelled', 'canceled')
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE =
              'Truck or driver already assigned during these dates';
    END IF;

    -- Update both resources atomically.
    UPDATE public.loads
    SET truck_id = p_truck_id,
        driver_id = p_driver_id
    WHERE id = p_load_id
      AND agency_id = p_agency_id;

    RETURN p_load_id;
END;
$$;

-- 5. Only authenticated sessions may invoke this RPC.
REVOKE ALL ON FUNCTION
    public.dispatchly_assign_load_resources(
        uuid, uuid, uuid, uuid
    )
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_assign_load_resources(
        uuid, uuid, uuid, uuid
    )
TO authenticated;

-- No direct client load updates.
REVOKE INSERT, UPDATE, DELETE
ON public.loads
FROM PUBLIC, anon, authenticated;

ALTER TABLE public.loads ENABLE ROW LEVEL SECURITY;

NOTIFY pgrst, 'reload schema';

COMMIT;
