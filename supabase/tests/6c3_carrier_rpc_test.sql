
-- Dispatchly TMS — Task 6C.3
-- Carrier RPC authorization test.
-- Run only in isolated development.
-- Execute the ENTIRE script, including ROLLBACK.

BEGIN;

-- Create a temporary second agency.
DO $setup$
DECLARE
  v_other_agency uuid := gen_random_uuid();
BEGIN
  INSERT INTO public.agencies(id, name, slug)
  VALUES (
    v_other_agency,
    'T6C3 Temporary Other Agency',
    't6c3-' || replace(v_other_agency::text, '-', '')
  );

  PERFORM set_config(
    't6c3.other_agency',
    v_other_agency::text,
    true
  );
END;
$setup$;

-- Run as a customer rather than SQL Editor admin.
SET LOCAL ROLE authenticated;

SELECT set_config(
  'request.jwt.claim.sub',
  'REPLACE_WITH_OWNER_USER_UUID',
  true
);

DO $test$
DECLARE
  v_agency uuid :=
    'REPLACE_WITH_AGENCY_UUID'::uuid;

  v_carrier uuid;
  v_other uuid :=
    current_setting('t6c3.other_agency')::uuid;
BEGIN

  IF NOT dispatchly_private.has_role(
    v_agency,
    ARRAY['owner', 'manager']::text[]
  ) THEN
    RAISE EXCEPTION
      'FAIL: Test account is not an active owner/manager';
  END IF;

  -- 1. Valid creation.
  v_carrier := public.dispatchly_create_carrier(
    v_agency,
    'T6C3 Temporary Test Carrier LLC',
    NULL,
    NULL,
    'percentage',
    700,
    0
  );

  IF NOT EXISTS (
    SELECT 1
    FROM public.agency_carriers
    WHERE agency_id = v_agency
      AND carrier_id = v_carrier
  ) THEN
    RAISE EXCEPTION
      'FAIL: Agency carrier relationship not created';
  END IF;

  RAISE NOTICE 'PASS: Authorized carrier creation';

  -- 2. Change to flat weekly fee.
  PERFORM public.dispatchly_update_carrier_terms(
    v_agency,
    v_carrier,
    'flat',
    0,
    30000
  );

  IF NOT EXISTS (
    SELECT 1
    FROM public.agency_carriers
    WHERE agency_id = v_agency
      AND carrier_id = v_carrier
      AND fee_type = 'flat'
      AND fee_bps = 0
      AND weekly_fee_cents = 30000
  ) THEN
    RAISE EXCEPTION
      'FAIL: Agency-specific pricing not updated';
  END IF;

  RAISE NOTICE 'PASS: Agency pricing update';

  -- 3. Must reject creation for another agency.
  BEGIN
    PERFORM public.dispatchly_create_carrier(
      v_other,
      'T6C3 Unauthorized Carrier',
      NULL,
      NULL,
      'percentage',
      700,
      0
    );

    RAISE EXCEPTION
      'FAIL: Cross-agency carrier creation accepted';

  EXCEPTION
    WHEN insufficient_privilege THEN
      RAISE NOTICE
        'PASS: Cross-agency creation rejected';
  END;

  -- 4. Must reject changing another agency's terms.
  BEGIN
    PERFORM public.dispatchly_update_carrier_terms(
      v_other,
      v_carrier,
      'percentage',
      500,
      0
    );

    RAISE EXCEPTION
      'FAIL: Cross-agency pricing update accepted';

  EXCEPTION
    WHEN insufficient_privilege THEN
      RAISE NOTICE
        'PASS: Cross-agency pricing update rejected';
  END;

  -- 5. Direct table writes must remain restricted.
  IF has_table_privilege(
    'authenticated',
    'public.carriers',
    'INSERT'
  ) OR has_table_privilege(
    'authenticated',
    'public.agency_carriers',
    'UPDATE'
  ) THEN
    RAISE EXCEPTION
      'FAIL: Unrestricted carrier table writes enabled';
  END IF;

  RAISE NOTICE
    'PASS: Direct table writes remain disabled';

END;
$test$;

SELECT 'PASS: Carrier RPC security tests completed'
  AS result;

-- All test records are discarded.
ROLLBACK;

