
-- DISPATCHLY TMS — TASK 6C.3E-D3
-- Secure Load Status Workflow Integration Tests
-- SUPABASE DEVELOPMENT ONLY
-- ALL TEST RECORDS ARE ROLLED BACK.

BEGIN;

-- ============================================
-- 1. Find a real development agency and user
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
        ac.agency_id,
        ac.carrier_id,
        b.id,
        am.user_id
    INTO
        v_agency,
        v_carrier,
        v_broker,
        v_user
    FROM public.agency_carriers ac
    JOIN public.agency_members am
      ON am.agency_id = ac.agency_id
    JOIN public.brokers b
      ON b.agency_id = ac.agency_id
    WHERE ac.status = 'active'
      AND am.role IN ('owner', 'manager')
    LIMIT 1;

    IF v_agency IS NULL THEN
        RAISE EXCEPTION
            'No eligible development agency/carrier/broker';
    END IF;

    PERFORM set_config(
        'qa.workflow_agency', v_agency::text, true
    );
    PERFORM set_config(
        'qa.workflow_carrier', v_carrier::text, true
    );
    PERFORM set_config(
        'qa.workflow_broker', v_broker::text, true
    );
    PERFORM set_config(
        'qa.workflow_user', v_user::text, true
    );
    PERFORM set_config(
        'qa.workflow_truck', v_truck::text, true
    );
    PERFORM set_config(
        'qa.workflow_driver', v_driver::text, true
    );

    INSERT INTO public.trucks (
        id, agency_id, carrier_id,
        unit_number, equipment, status, created_at
    )
    VALUES (
        v_truck, v_agency, v_carrier,
        'QA-WF-' || left(v_truck::text, 8),
        'Dry Van', 'active', now()
    );

    INSERT INTO public.drivers (
        id, agency_id, carrier_id,
        name, phone, status, created_at
    )
    VALUES (
        v_driver, v_agency, v_carrier,
        'QA Workflow Driver',
        '555-0100', 'active', now()
    );

    RAISE NOTICE 'PASS: Temporary resources created';
END;
$setup$;

-- Simulate an authenticated Owner/Manager.
SET LOCAL ROLE authenticated;

SELECT set_config(
    'request.jwt.claim.sub',
    current_setting('qa.workflow_user'),
    true
);

-- ============================================
-- 2. Run real PostgreSQL workflow tests
-- ============================================

DO $tests$
DECLARE
    v_agency uuid :=
        current_setting('qa.workflow_agency')::uuid;
    v_carrier uuid :=
        current_setting('qa.workflow_carrier')::uuid;
    v_broker uuid :=
        current_setting('qa.workflow_broker')::uuid;
    v_actor uuid :=
        current_setting('qa.workflow_user')::uuid;
    v_truck uuid :=
        current_setting('qa.workflow_truck')::uuid;
    v_driver uuid :=
        current_setting('qa.workflow_driver')::uuid;

    v_main uuid;
    v_extended uuid;
    v_cancel uuid;

    v_suffix text :=
        left(replace(gen_random_uuid()::text, '-', ''), 12);

    v_count integer;
    v_rejected boolean;
BEGIN
    -- Verify the test session has the expected role.
    IF NOT COALESCE(
        dispatchly_private.has_role(
            v_agency,
            ARRAY['owner', 'manager']::text[]
        ), false
    ) THEN
        RAISE EXCEPTION
            'Test identity lacks Owner/Manager permission';
    END IF;

    -- Create three temporary booked loads.
    v_main := public.dispatchly_create_load(
        v_agency, v_carrier, v_broker,
        'QA-WF-A-' || v_suffix,
        'Dallas, TX', 'Atlanta, GA',
        DATE '2034-01-10',
        DATE '2034-01-11',
        250000
    );

    v_extended := public.dispatchly_create_load(
        v_agency, v_carrier, v_broker,
        'QA-WF-B-' || v_suffix,
        'Dallas, TX', 'Miami, FL',
        DATE '2034-02-10',
        DATE '2034-02-11',
        275000
    );

    v_cancel := public.dispatchly_create_load(
        v_agency, v_carrier, v_broker,
        'QA-WF-C-' || v_suffix,
        'Houston, TX', 'Orlando, FL',
        DATE '2034-03-10',
        DATE '2034-03-11',
        180000
    );

    RAISE NOTICE 'PASS: Three booked loads created';

    -- ========================================
    -- Test 1: Dispatch without assignment
    -- ========================================

    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_transition_load(
            v_agency, v_cancel,
            'booked', 'dispatched', NULL
        );
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Unassigned load dispatched';
    END IF;

    RAISE NOTICE 'PASS: Unassigned dispatch rejected';

    -- Assign truck and driver to two loads
    -- with non-overlapping dates.
    PERFORM public.dispatchly_assign_load_resources(
        v_agency, v_main, v_truck, v_driver
    );

    PERFORM public.dispatchly_assign_load_resources(
        v_agency, v_extended, v_truck, v_driver
    );

    RAISE NOTICE 'PASS: Resources assigned';

    -- ========================================
    -- Test 2: Booked -> Dispatched
    -- ========================================

    PERFORM public.dispatchly_transition_load(
        v_agency, v_main,
        'booked', 'dispatched', 'Truck departed'
    );

    IF NOT EXISTS (
        SELECT 1 FROM public.loads
        WHERE id = v_main
          AND status = 'dispatched'
          AND pod_status = 'pending'
    ) THEN
        RAISE EXCEPTION
            'FAIL: Dispatch or POD state incorrect';
    END IF;

    RAISE NOTICE 'PASS: Booked to Dispatched';

    -- ========================================
    -- Test 3: Audit event created
    -- ========================================

    SELECT COUNT(*) INTO v_count
    FROM public.load_events
    WHERE load_id = v_main
      AND event_type = 'status_changed'
      AND previous_status = 'booked'
      AND new_status = 'dispatched'
      AND actor_id = v_actor;

    IF v_count <> 1 THEN
        RAISE EXCEPTION
            'FAIL: Expected one dispatch audit event';
    END IF;

    RAISE NOTICE 'PASS: Audit event recorded';

    -- ========================================
    -- Test 4: Stale expected status
    -- ========================================

    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_transition_load(
            v_agency, v_main,
            'booked', 'dispatched', NULL
        );
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Stale request accepted';
    END IF;

    RAISE NOTICE 'PASS: Stale transition rejected';

    -- ========================================
    -- Test 5: Skipping mandatory statuses
    -- ========================================

    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_transition_load(
            v_agency, v_main,
            'dispatched', 'delivered', NULL
        );
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Invalid status skip accepted';
    END IF;

    RAISE NOTICE 'PASS: Status skipping rejected';

    -- ========================================
    -- Test 6: Standard delivery sequence
    -- ========================================

    PERFORM public.dispatchly_transition_load(
        v_agency, v_main,
        'dispatched', 'picked_up', NULL
    );

    PERFORM public.dispatchly_transition_load(
        v_agency, v_main,
        'picked_up', 'delivered', NULL
    );

    IF NOT EXISTS (
        SELECT 1 FROM public.loads
        WHERE id = v_main
          AND status = 'delivered'
          AND pod_status = 'pending'
    ) THEN
        RAISE EXCEPTION
            'FAIL: Standard delivery sequence';
    END IF;

    RAISE NOTICE 'PASS: Standard delivery sequence';

    -- ========================================
    -- Test 7: Optional In Transit sequence
    -- ========================================

    PERFORM public.dispatchly_transition_load(
        v_agency, v_extended,
        'booked', 'dispatched', NULL
    );

    PERFORM public.dispatchly_transition_load(
        v_agency, v_extended,
        'dispatched', 'picked_up', NULL
    );

    PERFORM public.dispatchly_transition_load(
        v_agency, v_extended,
        'picked_up', 'in_transit', NULL
    );

    PERFORM public.dispatchly_transition_load(
        v_agency, v_extended,
        'in_transit', 'delivered', NULL
    );

    IF NOT EXISTS (
        SELECT 1 FROM public.loads
        WHERE id = v_extended
          AND status = 'delivered'
    ) THEN
        RAISE EXCEPTION
            'FAIL: Extended delivery sequence';
    END IF;

    RAISE NOTICE 'PASS: Extended delivery sequence';

    -- ========================================
    -- Test 8: Delivered load cannot reopen
    -- ========================================

    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_transition_load(
            v_agency, v_main,
            'delivered', 'dispatched', NULL
        );
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Delivered load reopened';
    END IF;

    RAISE NOTICE 'PASS: Backwards transition rejected';

    -- ========================================
    -- Test 9: Cancellation needs a reason
    -- ========================================

    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_transition_load(
            v_agency, v_cancel,
            'booked', 'cancelled', NULL
        );
    EXCEPTION WHEN invalid_parameter_value THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Cancellation without reason';
    END IF;

    RAISE NOTICE 'PASS: Missing cancellation reason rejected';

    -- ========================================
    -- Test 10: Valid cancellation
    -- ========================================

    PERFORM public.dispatchly_transition_load(
        v_agency, v_cancel,
        'booked', 'cancelled',
        'Broker cancelled this booking'
    );

    IF NOT EXISTS (
        SELECT 1 FROM public.load_events
        WHERE load_id = v_cancel
          AND previous_status = 'booked'
          AND new_status = 'cancelled'
          AND note = 'Broker cancelled this booking'
          AND actor_id = v_actor
    ) THEN
        RAISE EXCEPTION
            'FAIL: Cancellation audit missing';
    END IF;

    RAISE NOTICE 'PASS: Cancellation and reason audited';

    -- ========================================
    -- Test 11: Cross-agency access rejected
    -- ========================================

    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_transition_load(
            gen_random_uuid(), v_main,
            'delivered', 'dispatched', NULL
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Cross-agency request accepted';
    END IF;

    RAISE NOTICE 'PASS: Cross-agency request rejected';

    -- ========================================
    -- Test 12: Unauthenticated member rejected
    -- ========================================

    PERFORM set_config(
        'request.jwt.claim.sub',
        gen_random_uuid()::text,
        true
    );

    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_transition_load(
            v_agency, v_main,
            'delivered', 'dispatched', NULL
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;

    PERFORM set_config(
        'request.jwt.claim.sub',
        v_actor::text,
        true
    );

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Unauthorized identity accepted';
    END IF;

    RAISE NOTICE 'PASS: Unauthorized identity rejected';

    -- ========================================
    -- Test 13: Exact audit count
    -- ========================================

    SELECT COUNT(*) INTO v_count
    FROM public.load_events
    WHERE load_id = v_main
      AND event_type = 'status_changed';

    IF v_count <> 3 THEN
        RAISE EXCEPTION
            'FAIL: Unexpected audit count: %', v_count;
    END IF;

    SELECT COUNT(*) INTO v_count
    FROM public.load_events
    WHERE load_id = v_extended
      AND event_type = 'status_changed';

    IF v_count <> 4 THEN
        RAISE EXCEPTION
            'FAIL: Extended audit count incorrect';
    END IF;

    RAISE NOTICE 'PASS: No duplicate audit events';

    -- ========================================
    -- Test 14: No automatic invoicing
    -- ========================================

    IF EXISTS (
        SELECT 1 FROM public.invoice_lines
        WHERE load_id IN (v_main, v_extended)
    ) THEN
        RAISE EXCEPTION
            'FAIL: Delivery unexpectedly created invoice lines';
    END IF;

    RAISE NOTICE 'PASS: Delivery created no invoice lines';

    RAISE NOTICE 'ALL WORKFLOW RPC TESTS PASSED';
END;
$tests$;

RESET ROLE;

-- Remove every temporary record and status change.
ROLLBACK;
