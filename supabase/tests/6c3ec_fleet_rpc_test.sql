
-- DISPATCHLY TMS — Fleet RPC security test
-- DEVELOPMENT ONLY
-- All modifications rolled back.

BEGIN;

-- Select a real development membership and active carrier.
SELECT
    set_config('qa.fleet_user', am.user_id::text, true),
    set_config('qa.fleet_agency', am.agency_id::text, true),
    set_config('qa.fleet_carrier', ac.carrier_id::text, true)
FROM public.agency_members am
JOIN public.agency_carriers ac
  ON ac.agency_id = am.agency_id
WHERE am.role IN ('owner', 'manager')
  AND ac.status = 'active'
LIMIT 1;

DO $$
BEGIN
    IF current_setting('qa.fleet_user', true) IS NULL THEN
        RAISE EXCEPTION
          'No eligible development Owner/Manager and carrier';
    END IF;
END;
$$;

SET LOCAL ROLE authenticated;

SELECT set_config(
    'request.jwt.claim.sub',
    current_setting('qa.fleet_user', true),
    true
);

DO $test$
DECLARE
    v_agency uuid :=
      current_setting('qa.fleet_agency')::uuid;
    v_carrier uuid :=
      current_setting('qa.fleet_carrier')::uuid;

    v_truck uuid;
    v_driver uuid;
    v_unit text := 'QA-' || left(
        gen_random_uuid()::text, 8
    );
BEGIN
    IF NOT dispatchly_private.has_role(
        v_agency,
        ARRAY['owner','manager']::text[]
    ) THEN
        RAISE EXCEPTION
          'FAIL: Test identity lacks fleet permission';
    END IF;

    -- Authorized truck creation.
    v_truck := public.dispatchly_create_truck(
        v_agency, v_carrier, v_unit, 'Dry Van'
    );

    IF NOT EXISTS (
        SELECT 1 FROM public.trucks
        WHERE id = v_truck
          AND agency_id = v_agency
          AND carrier_id = v_carrier
          AND status = 'active'
    ) THEN
        RAISE EXCEPTION 'FAIL: Truck creation';
    END IF;

    RAISE NOTICE 'PASS: Truck created';

    -- Authorized driver creation.
    v_driver := public.dispatchly_create_driver(
        v_agency, v_carrier,
        'QA Fleet Driver', '555-0100'
    );

    IF NOT EXISTS (
        SELECT 1 FROM public.drivers
        WHERE id = v_driver
          AND agency_id = v_agency
          AND carrier_id = v_carrier
          AND status = 'active'
    ) THEN
        RAISE EXCEPTION 'FAIL: Driver creation';
    END IF;

    RAISE NOTICE 'PASS: Driver created';

    -- Update truck.
    PERFORM public.dispatchly_update_truck(
        v_agency, v_truck, v_unit, 'Flatbed', 'active'
    );

    IF NOT EXISTS (
        SELECT 1 FROM public.trucks
        WHERE id = v_truck AND equipment = 'Flatbed'
    ) THEN
        RAISE EXCEPTION 'FAIL: Truck update';
    END IF;

    RAISE NOTICE 'PASS: Truck updated';

    -- Update driver.
    PERFORM public.dispatchly_update_driver(
        v_agency, v_driver,
        'Updated QA Driver', '555-0200', 'inactive'
    );

    IF NOT EXISTS (
        SELECT 1 FROM public.drivers
        WHERE id = v_driver
          AND name = 'Updated QA Driver'
          AND status = 'inactive'
    ) THEN
        RAISE EXCEPTION 'FAIL: Driver update';
    END IF;

    RAISE NOTICE 'PASS: Driver updated';

    -- Cross-agency creation must fail.
    BEGIN
        PERFORM public.dispatchly_create_truck(
            gen_random_uuid(),
            v_carrier,
            'INVALID-UNIT',
            'Dry Van'
        );
        RAISE EXCEPTION
          'FAIL: Cross-agency creation accepted';
    EXCEPTION
        WHEN insufficient_privilege THEN
            RAISE NOTICE 'PASS: Cross-agency write denied';
    END;

    -- Duplicate unit number must fail.
    BEGIN
        PERFORM public.dispatchly_create_truck(
            v_agency,
            v_carrier,
            v_unit,
            'Flatbed'
        );
        RAISE EXCEPTION
          'FAIL: Duplicate unit accepted';
    EXCEPTION
        WHEN unique_violation THEN
            RAISE NOTICE 'PASS: Duplicate unit rejected';
    END;

    -- Invalid carrier relationship must fail.
    BEGIN
        PERFORM public.dispatchly_create_driver(
            v_agency,
            gen_random_uuid(),
            'Unauthorized Driver',
            NULL
        );
        RAISE EXCEPTION
          'FAIL: Invalid carrier accepted';
    EXCEPTION
        WHEN invalid_parameter_value THEN
            RAISE NOTICE 'PASS: Invalid carrier rejected';
    END;

    IF has_table_privilege(
        'authenticated','public.trucks','INSERT'
    ) OR has_table_privilege(
        'authenticated','public.drivers','UPDATE'
    ) THEN
        RAISE EXCEPTION
          'FAIL: Direct fleet writes permitted';
    END IF;

    RAISE NOTICE 'PASS: Direct table writes denied';
    RAISE NOTICE 'ALL FLEET RPC TESTS PASSED';
END;
$test$;

RESET ROLE;

ROLLBACK;
