
-- Dispatchly TMS — Broker RPC isolation test
-- DEVELOPMENT DATABASE ONLY.
-- Execute the entire query, including ROLLBACK.

BEGIN;

SET LOCAL ROLE authenticated;

SELECT set_config(
  'request.jwt.claim.sub',
  'ddd40426-bc73-4e99-835e-a291c8ccdc02',
  true
);

DO $test$
DECLARE
  v_agency uuid := 'c655badc-b1db-408d-b6eb-cebe06cfbc1a';
  v_other uuid := gen_random_uuid();
  v_broker uuid;
  v_name text := 'T6C3D QA ' || gen_random_uuid()::text;
BEGIN

  IF NOT dispatchly_private.has_role(
    v_agency,
    ARRAY['owner', 'manager']::text[]
  ) THEN
    RAISE EXCEPTION
      'FAIL: Test user must be an active owner/manager';
  END IF;

  -- Valid creation.
  v_broker := public.dispatchly_create_broker(
    v_agency,
    v_name,
    NULL,
    'qa@example.test',
    '555-0100'
  );

  IF NOT EXISTS (
    SELECT 1 FROM public.brokers
    WHERE id = v_broker AND agency_id = v_agency
  ) THEN
    RAISE EXCEPTION 'FAIL: Broker creation';
  END IF;

  RAISE NOTICE 'PASS: Authorized broker creation';

  -- Valid edit.
  PERFORM public.dispatchly_update_broker(
    v_agency,
    v_broker,
    v_name,
    NULL,
    'updated@example.test',
    '555-0200'
  );

  IF NOT EXISTS (
    SELECT 1 FROM public.brokers
    WHERE id = v_broker
      AND agency_id = v_agency
      AND email = 'updated@example.test'
  ) THEN
    RAISE EXCEPTION 'FAIL: Broker update';
  END IF;

  RAISE NOTICE 'PASS: Authorized broker update';

  -- Reject creating for another agency.
  BEGIN
    PERFORM public.dispatchly_create_broker(
      v_other,
      'Unauthorized Broker',
      NULL, NULL, NULL
    );

    RAISE EXCEPTION
      'FAIL: Cross-agency creation accepted';
  EXCEPTION
    WHEN insufficient_privilege THEN
      RAISE NOTICE 'PASS: Cross-agency create denied';
  END;

  -- Reject editing under another agency.
  BEGIN
    PERFORM public.dispatchly_update_broker(
      v_other,
      v_broker,
      'Unauthorized Change',
      NULL, NULL, NULL
    );

    RAISE EXCEPTION
      'FAIL: Cross-agency edit accepted';
  EXCEPTION
    WHEN insufficient_privilege THEN
      RAISE NOTICE 'PASS: Cross-agency edit denied';
  END;

  -- Direct writes remain forbidden.
  IF has_table_privilege(
    'authenticated',
    'public.brokers',
    'INSERT'
  ) OR has_table_privilege(
    'authenticated',
    'public.brokers',
    'UPDATE'
  ) THEN
    RAISE EXCEPTION
      'FAIL: Direct table writes are permitted';
  END IF;

  RAISE NOTICE 'PASS: Direct writes remain disabled';
  RAISE NOTICE 'ALL BROKER RPC TESTS PASSED';

END;
$test$;

RESET ROLE;

-- Discard the temporary broker and its modifications.
ROLLBACK;
