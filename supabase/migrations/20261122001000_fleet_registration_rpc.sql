
-- DISPATCHLY TMS — TASK 6C.3E-C3
-- Secure Truck and Driver Registration
-- SUPABASE DEVELOPMENT ONLY

BEGIN;

-- Verify expected tables and authorization helper.
DO $$
BEGIN
    IF to_regclass('public.trucks') IS NULL
       OR to_regclass('public.drivers') IS NULL
       OR to_regclass('public.agency_carriers') IS NULL
       OR to_regclass('public.loads') IS NULL
       OR to_regprocedure(
           'dispatchly_private.has_role(uuid,text[])'
       ) IS NULL
    THEN
        RAISE EXCEPTION
            'Fleet schema or authorization helper missing';
    END IF;
END;
$$;

-- =============================================
-- 1. CREATE TRUCK
-- =============================================

CREATE OR REPLACE FUNCTION public.dispatchly_create_truck(
    p_agency_id uuid,
    p_carrier_id uuid,
    p_unit_number text,
    p_equipment text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_id uuid;
    v_unit text := NULLIF(btrim(p_unit_number), '');
    v_equipment text := NULLIF(btrim(p_equipment), '');
BEGIN
    IF auth.uid() IS NULL
       OR NOT COALESCE(
           dispatchly_private.has_role(
               p_agency_id,
               ARRAY['owner','manager']::text[]
           ), false
       )
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Fleet write permission denied';
    END IF;

    IF p_carrier_id IS NULL
       OR v_unit IS NULL
       OR length(v_unit) > 40
       OR v_equipment IS NULL
       OR length(v_equipment) NOT BETWEEN 2 AND 100
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Invalid truck information';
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

    INSERT INTO public.trucks (
        id, agency_id, carrier_id,
        unit_number, equipment, status, created_at
    )
    VALUES (
        gen_random_uuid(), p_agency_id, p_carrier_id,
        v_unit, v_equipment, 'active', now()
    )
    RETURNING id INTO v_id;

    RETURN v_id;
END;
$$;

-- =============================================
-- 2. UPDATE TRUCK
-- =============================================

CREATE OR REPLACE FUNCTION public.dispatchly_update_truck(
    p_agency_id uuid,
    p_truck_id uuid,
    p_unit_number text,
    p_equipment text,
    p_status text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_id uuid;
    v_unit text := NULLIF(btrim(p_unit_number), '');
    v_equipment text := NULLIF(btrim(p_equipment), '');
    v_status text := lower(btrim(p_status));
BEGIN
    IF auth.uid() IS NULL
       OR NOT COALESCE(
           dispatchly_private.has_role(
               p_agency_id,
               ARRAY['owner','manager']::text[]
           ), false
       )
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Fleet write permission denied';
    END IF;

    IF p_truck_id IS NULL
       OR v_unit IS NULL
       OR length(v_unit) > 40
       OR v_equipment IS NULL
       OR length(v_equipment) NOT BETWEEN 2 AND 100
       OR v_status IS NULL
       OR v_status NOT IN ('active', 'inactive')
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Invalid truck information';
    END IF;

    PERFORM 1 FROM public.trucks
    WHERE id = p_truck_id
      AND agency_id = p_agency_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Truck not found in selected agency';
    END IF;

    IF v_status = 'inactive' AND EXISTS (
        SELECT 1 FROM public.loads l
        WHERE l.agency_id = p_agency_id
          AND l.truck_id = p_truck_id
          AND l.status NOT IN (
              'delivered', 'cancelled', 'canceled'
          )
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Truck is assigned to an open load';
    END IF;

    UPDATE public.trucks
    SET unit_number = v_unit,
        equipment = v_equipment,
        status = v_status
    WHERE id = p_truck_id
      AND agency_id = p_agency_id
    RETURNING id INTO v_id;

    RETURN v_id;
END;
$$;

-- =============================================
-- 3. CREATE DRIVER
-- =============================================

CREATE OR REPLACE FUNCTION public.dispatchly_create_driver(
    p_agency_id uuid,
    p_carrier_id uuid,
    p_name text,
    p_phone text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_id uuid;
    v_name text := NULLIF(btrim(p_name), '');
    v_phone text := NULLIF(btrim(p_phone), '');
BEGIN
    IF auth.uid() IS NULL
       OR NOT COALESCE(
           dispatchly_private.has_role(
               p_agency_id,
               ARRAY['owner','manager']::text[]
           ), false
       )
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Fleet write permission denied';
    END IF;

    IF p_carrier_id IS NULL
       OR v_name IS NULL
       OR length(v_name) NOT BETWEEN 2 AND 160
       OR length(v_phone) > 40
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Invalid driver information';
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

    INSERT INTO public.drivers (
        id, agency_id, carrier_id,
        name, phone, status, created_at
    )
    VALUES (
        gen_random_uuid(), p_agency_id, p_carrier_id,
        v_name, v_phone, 'active', now()
    )
    RETURNING id INTO v_id;

    RETURN v_id;
END;
$$;

-- =============================================
-- 4. UPDATE DRIVER
-- =============================================

CREATE OR REPLACE FUNCTION public.dispatchly_update_driver(
    p_agency_id uuid,
    p_driver_id uuid,
    p_name text,
    p_phone text,
    p_status text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_id uuid;
    v_name text := NULLIF(btrim(p_name), '');
    v_phone text := NULLIF(btrim(p_phone), '');
    v_status text := lower(btrim(p_status));
BEGIN
    IF auth.uid() IS NULL
       OR NOT COALESCE(
           dispatchly_private.has_role(
               p_agency_id,
               ARRAY['owner','manager']::text[]
           ), false
       )
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Fleet write permission denied';
    END IF;

    IF p_driver_id IS NULL
       OR v_name IS NULL
       OR length(v_name) NOT BETWEEN 2 AND 160
       OR length(v_phone) > 40
       OR v_status IS NULL
       OR v_status NOT IN ('active', 'inactive')
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Invalid driver information';
    END IF;

    PERFORM 1 FROM public.drivers
    WHERE id = p_driver_id
      AND agency_id = p_agency_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Driver not found in selected agency';
    END IF;

    IF v_status = 'inactive' AND EXISTS (
        SELECT 1 FROM public.loads l
        WHERE l.agency_id = p_agency_id
          AND l.driver_id = p_driver_id
          AND l.status NOT IN (
              'delivered', 'cancelled', 'canceled'
          )
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Driver is assigned to an open load';
    END IF;

    UPDATE public.drivers
    SET name = v_name,
        phone = v_phone,
        status = v_status
    WHERE id = p_driver_id
      AND agency_id = p_agency_id
    RETURNING id INTO v_id;

    RETURN v_id;
END;
$$;

-- =============================================
-- 5. FUNCTION PERMISSIONS
-- =============================================

REVOKE ALL ON FUNCTION
    public.dispatchly_create_truck(uuid,uuid,text,text)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION
    public.dispatchly_update_truck(uuid,uuid,text,text,text)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION
    public.dispatchly_create_driver(uuid,uuid,text,text)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION
    public.dispatchly_update_driver(uuid,uuid,text,text,text)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_create_truck(uuid,uuid,text,text)
TO authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_update_truck(uuid,uuid,text,text,text)
TO authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_create_driver(uuid,uuid,text,text)
TO authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_update_driver(uuid,uuid,text,text,text)
TO authenticated;

-- Preserve existing SELECT policies.
-- Clients cannot directly modify these tables.
REVOKE INSERT, UPDATE, DELETE
ON public.trucks, public.drivers
FROM PUBLIC, anon, authenticated;

ALTER TABLE public.trucks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.drivers ENABLE ROW LEVEL SECURITY;

NOTIFY pgrst, 'reload schema';

COMMIT;
