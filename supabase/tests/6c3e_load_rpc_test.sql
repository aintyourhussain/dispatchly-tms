
-- Task 6C.3E — Database-level load verification
-- Development database only.
-- Transaction is rolled back: NO test load is retained.

BEGIN;

-- Choose an existing authorized development test fixture.
SELECT
    set_config('loadtest.user', am.user_id::text, true),
    set_config('loadtest.agency', am.agency_id::text, true),
    set_config('loadtest.carrier', ac.carrier_id::text, true),
    set_config('loadtest.broker', b.id::text, true)
FROM public.agency_members am
JOIN public.agency_carriers ac
  ON ac.agency_id = am.agency_id
 AND ac.status = 'active'
JOIN public.brokers b
  ON b.agency_id = am.agency_id
WHERE am.role IN ('owner', 'manager')
ORDER BY am.agency_id
LIMIT 1;

SELECT set_config(
    'request.jwt.claim.sub',
    current_setting('loadtest.user', true),
    true
);

SET LOCAL ROLE authenticated;

DO $$
DECLARE
    v_agency uuid := NULLIF(
        current_setting('loadtest.agency', true), ''
    )::uuid;
    v_carrier uuid := NULLIF(
        current_setting('loadtest.carrier', true), ''
    )::uuid;
    v_broker uuid := NULLIF(
        current_setting('loadtest.broker', true), ''
    )::uuid;

    v_id uuid;
    v_number text := 'QA6C3E-' || gen_random_uuid()::text;
BEGIN
    IF v_agency IS NULL
       OR v_carrier IS NULL
       OR v_broker IS NULL THEN
        RAISE EXCEPTION
          'No eligible development fixture found';
    END IF;

    -- Authorized create
    v_id := public.dispatchly_create_load(
        v_agency,
        v_carrier,
        v_broker,
        v_number,
        'Dallas, TX',
        'Atlanta, GA',
        DATE '2026-11-23',
        DATE '2026-11-25',
        250000
    );

    IF NOT EXISTS (
        SELECT 1 FROM public.loads
        WHERE id = v_id
          AND agency_id = v_agency
          AND status = 'booked'
          AND gross_cents = 250000
    ) THEN
        RAISE EXCEPTION
          'FAIL: Load creation incorrect';
    END IF;

    RAISE NOTICE 'PASS: Authorized create';

    -- Authorized edit
    PERFORM public.dispatchly_update_load(
        v_agency,
        v_id,
        v_carrier,
        v_broker,
        v_number,
        'Dallas, TX',
        'Charlotte, NC',
        DATE '2026-11-23',
        DATE '2026-11-26',
        275000
    );

    IF NOT EXISTS (
        SELECT 1 FROM public.loads
        WHERE id = v_id
          AND agency_id = v_agency
          AND gross_cents = 275000
          AND destination = 'Charlotte, NC'
    ) THEN
        RAISE EXCEPTION
          'FAIL: Load update incorrect';
    END IF;

    RAISE NOTICE 'PASS: Authorized edit';

    -- Cross-agency creation must fail
    BEGIN
        PERFORM public.dispatchly_create_load(
            gen_random_uuid(),
            v_carrier,
            v_broker,
            'UNAUTHORIZED-LOAD',
            'Dallas, TX',
            'Atlanta, GA',
            DATE '2026-11-23',
            DATE '2026-11-25',
            250000
        );

        RAISE EXCEPTION
          'FAIL: Cross-agency creation allowed';
    EXCEPTION
        WHEN insufficient_privilege THEN
            RAISE NOTICE 'PASS: Cross-agency create denied';
    END;

    -- Cross-agency edit must fail
    BEGIN
        PERFORM public.dispatchly_update_load(
            gen_random_uuid(),
            v_id,
            v_carrier,
            v_broker,
            v_number,
            'Dallas, TX',
            'Atlanta, GA',
            DATE '2026-11-23',
            DATE '2026-11-25',
            250000
        );

        RAISE EXCEPTION
          'FAIL: Cross-agency update allowed';
    EXCEPTION
        WHEN insufficient_privilege THEN
            RAISE NOTICE 'PASS: Cross-agency edit denied';
    END;

    -- Duplicate load number must fail
    BEGIN
        PERFORM public.dispatchly_create_load(
            v_agency,
            v_carrier,
            v_broker,
            v_number,
            'Dallas, TX',
            'Atlanta, GA',
            DATE '2026-11-23',
            DATE '2026-11-25',
            250000
        );

        RAISE EXCEPTION
          'FAIL: Duplicate load number allowed';
    EXCEPTION
        WHEN unique_violation THEN
            RAISE NOTICE 'PASS: Duplicate load rejected';
    END;

    -- Negative gross must fail
    BEGIN
        PERFORM public.dispatchly_create_load(
            v_agency,
            v_carrier,
            v_broker,
            'INVALID-GROSS',
            'Dallas, TX',
            'Atlanta, GA',
            DATE '2026-11-23',
            DATE '2026-11-25',
            -100
        );

        RAISE EXCEPTION
          'FAIL: Negative gross accepted';
    EXCEPTION
        WHEN invalid_parameter_value THEN
            RAISE NOTICE 'PASS: Negative gross rejected';
    END;

    IF has_table_privilege(
        'authenticated', 'public.loads', 'INSERT'
    ) OR has_table_privilege(
        'authenticated', 'public.loads', 'UPDATE'
    ) THEN
        RAISE EXCEPTION
          'FAIL: Direct load writes remain available';
    END IF;

    RAISE NOTICE 'PASS: Direct table writes denied';
    RAISE NOTICE 'ALL LOAD RPC TESTS PASSED';
END;
$$;

RESET ROLE;

ROLLBACK;
