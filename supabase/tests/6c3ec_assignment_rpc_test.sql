
-- DISPATCHLY TMS — Task 6C.3E-C
-- Real PostgreSQL assignment security tests
-- DEVELOPMENT ONLY
-- Entire transaction is rolled back.

BEGIN;

-- ============================================
-- Create temporary truck and driver fixtures.
-- ============================================
DO $setup$
DECLARE
    v_agency uuid;
    v_carrier uuid;
    v_broker uuid;
    v_user uuid;
    v_truck uuid := gen_random_uuid();
    v_driver uuid := gen_random_uuid();
BEGIN
    SELECT
        l.agency_id,
        l.carrier_id,
        l.broker_id,
        am.user_id
    INTO
        v_agency,
        v_carrier,
        v_broker,
        v_user
    FROM public.loads l
    JOIN public.agency_members am
        ON am.agency_id = l.agency_id
    JOIN public.agency_carriers ac
        ON ac.agency_id = l.agency_id
       AND ac.carrier_id = l.carrier_id
    WHERE l.status = 'booked'
      AND l.truck_id IS NULL
      AND l.driver_id IS NULL
      AND am.role IN ('owner', 'manager')
      AND ac.status = 'active'
    LIMIT 1;

    IF v_agency IS NULL OR v_user IS NULL THEN
        RAISE EXCEPTION
          'No eligible booked load and Owner/Manager found';
    END IF;

    PERFORM set_config('qa.agency', v_agency::text, true);
    PERFORM set_config('qa.carrier', v_carrier::text, true);
    PERFORM set_config('qa.broker', v_broker::text, true);
    PERFORM set_config('qa.user', v_user::text, true);
    PERFORM set_config('qa.truck', v_truck::text, true);
    PERFORM set_config('qa.driver', v_driver::text, true);

    INSERT INTO public.trucks (
        id, agency_id, carrier_id,
        unit_number, equipment, status, created_at
    ) VALUES (
        v_truck, v_agency, v_carrier,
        'QA-' || left(v_truck::text, 8),
        'dry van', 'active', now()
    );

    INSERT INTO public.drivers (
        id, agency_id, carrier_id,
        name, phone, status, created_at
    ) VALUES (
        v_driver, v_agency, v_carrier,
        'Assignment QA Driver',
        '555-0100', 'active', now()
    );

    RAISE NOTICE 'PASS: Temporary resources created';
END;
$setup$;

-- Simulate the chosen development Owner/Manager.
SET LOCAL ROLE authenticated;

SELECT set_config(
    'request.jwt.claim.sub',
    current_setting('qa.user'),
    true
);

-- ============================================
-- Execute security and integrity tests.
-- ============================================
DO $tests$
DECLARE
    v_agency uuid := current_setting('qa.agency')::uuid;
    v_carrier uuid := current_setting('qa.carrier')::uuid;
    v_broker uuid := current_setting('qa.broker')::uuid;
    v_truck uuid := current_setting('qa.truck')::uuid;
    v_driver uuid := current_setting('qa.driver')::uuid;

    v_load_one uuid;
    v_load_two uuid;

    v_number_one text :=
        'QA-A-' || left(gen_random_uuid()::text, 12);
    v_number_two text :=
        'QA-B-' || left(gen_random_uuid()::text, 12);

    v_rejected boolean;
BEGIN
    IF NOT dispatchly_private.has_role(
        v_agency,
        ARRAY['owner', 'manager']::text[]
    ) THEN
        RAISE EXCEPTION
            'Test user is not authorized';
    END IF;

    -- Create two booked test loads.
    v_load_one := public.dispatchly_create_load(
        v_agency, v_carrier, v_broker,
        v_number_one,
        'Dallas, TX', 'Atlanta, GA',
        DATE '2026-11-23',
        DATE '2026-11-25',
        250000
    );

    v_load_two := public.dispatchly_create_load(
        v_agency, v_carrier, v_broker,
        v_number_two,
        'Dallas, TX', 'Miami, FL',
        DATE '2026-11-24',
        DATE '2026-11-26',
        275000
    );

    -- 1. Valid assignment.
    PERFORM public.dispatchly_assign_load_resources(
        v_agency, v_load_one, v_truck, v_driver
    );

    IF NOT EXISTS (
        SELECT 1 FROM public.loads
        WHERE id = v_load_one
          AND agency_id = v_agency
          AND truck_id = v_truck
          AND driver_id = v_driver
    ) THEN
        RAISE EXCEPTION 'FAIL: Assignment not saved';
    END IF;

    RAISE NOTICE 'PASS: Authorized assignment';

    -- 2. Reject overlapping resources.
    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_assign_load_resources(
            v_agency, v_load_two, v_truck, v_driver
        );
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Overlapping assignment accepted';
    END IF;

    RAISE NOTICE 'PASS: Overlap rejected';

    -- 3. Reject cross-agency authorization.
    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_assign_load_resources(
            gen_random_uuid(),
            v_load_one, v_truck, v_driver
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Cross-agency assignment accepted';
    END IF;

    RAISE NOTICE 'PASS: Cross-agency assignment rejected';

    -- 4. Reject a non-existent truck.
    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_assign_load_resources(
            v_agency,
            v_load_two,
            gen_random_uuid(),
            v_driver
        );
    EXCEPTION WHEN invalid_parameter_value THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Invalid truck accepted';
    END IF;

    RAISE NOTICE 'PASS: Invalid truck rejected';

    -- 5. Reject rescheduling an assigned load.
    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_update_load(
            v_agency,
            v_load_one,
            v_carrier,
            v_broker,
            v_number_one,
            'Dallas, TX',
            'Atlanta, GA',
            DATE '2026-11-23',
            DATE '2026-11-27',
            250000
        );
    EXCEPTION WHEN check_violation THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Assigned load schedule changed';
    END IF;

    RAISE NOTICE 'PASS: Assigned schedule protected';

    -- 6. Direct client writes remain unavailable.
    IF has_table_privilege(
        'authenticated',
        'public.loads',
        'UPDATE'
    ) THEN
        RAISE EXCEPTION
            'FAIL: Direct load UPDATE is granted';
    END IF;

    RAISE NOTICE 'PASS: Direct updates denied';
    RAISE NOTICE 'ALL ASSIGNMENT RPC TESTS PASSED';
END;
$tests$;

RESET ROLE;

-- Discard both loads, truck, driver, and updates.
ROLLBACK;
