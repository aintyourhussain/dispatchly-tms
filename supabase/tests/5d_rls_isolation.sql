
-- DISPATCHLY TMS - TASK 5D
-- AUTHENTICATED RLS ISOLATION TESTS
--
-- DEVELOPMENT DATABASE ONLY.
-- Replace the three test user UUIDs.
-- Run the ENTIRE script together.
-- All inserted business records are rolled back.

BEGIN;

DO $setup$
DECLARE
    -- REPLACE WITH ACTUAL SUPABASE AUTH USER UIDs.
    ua UUID := '640292e9-26ba-44e9-957d-f96cac0441bb';
    ub UUID := '98b393f6-229b-471c-93be-3b819ca352bd';
    ud UUID := 'ddd40426-bc73-4e99-835e-a291c8ccdc02';

    aa UUID := gen_random_uuid();
    ab UUID := gen_random_uuid();

    ca1 UUID := gen_random_uuid();
    ca2 UUID := gen_random_uuid();
    cb1 UUID := gen_random_uuid();

    ba UUID := gen_random_uuid();
    bb UUID := gen_random_uuid();

    la1 UUID := gen_random_uuid();
    la2 UUID := gen_random_uuid();
    lb1 UUID := gen_random_uuid();

    ia UUID := gen_random_uuid();
    ib UUID := gen_random_uuid();
BEGIN

    IF ua = ub OR ua = ud OR ub = ud THEN
        RAISE EXCEPTION 'Test users must be distinct';
    END IF;

    IF (
        SELECT COUNT(*)
        FROM auth.users
        WHERE id IN (ua, ub, ud)
    ) != 3 THEN
        RAISE EXCEPTION
            'Replace UUID placeholders with three existing Auth users';
    END IF;

    INSERT INTO public.agencies(id, name, slug)
    VALUES
      (aa, 'T5D Agency A',
       't5d-a-' || replace(aa::text, '-', '')),
      (ab, 'T5D Agency B',
       't5d-b-' || replace(ab::text, '-', ''));

    INSERT INTO public.agency_members(
        agency_id, user_id, role
    ) VALUES
      (aa, ua, 'owner'),
      (ab, ub, 'owner'),
      (aa, ud, 'dispatcher');

    INSERT INTO public.carriers(id, legal_name)
    VALUES
      (ca1, 'T5D Carrier A1'),
      (ca2, 'T5D Carrier A2'),
      (cb1, 'T5D Carrier B1');

    INSERT INTO public.agency_carriers(
        agency_id, carrier_id
    ) VALUES
      (aa, ca1),
      (aa, ca2),
      (ab, cb1);

    -- Dispatcher can access A1, but not A2.
    INSERT INTO public.dispatcher_assignments(
        agency_id, carrier_id, user_id
    ) VALUES (aa, ca1, ud);

    INSERT INTO public.brokers(id, agency_id, name)
    VALUES
      (ba, aa, 'T5D Broker A'),
      (bb, ab, 'T5D Broker B');

    INSERT INTO public.loads(
        id, agency_id, carrier_id, broker_id,
        load_number, origin, destination,
        pickup_date, delivery_date, gross_cents
    ) VALUES
      (la1, aa, ca1, ba,
       'T5D-A1', 'Savannah, GA', 'Dallas, TX',
       DATE '2026-11-02', DATE '2026-11-04', 250000),

      (la2, aa, ca2, ba,
       'T5D-A2', 'Miami, FL', 'Atlanta, GA',
       DATE '2026-11-02', DATE '2026-11-04', 180000),

      (lb1, ab, cb1, bb,
       'T5D-B1', 'Phoenix, AZ', 'Denver, CO',
       DATE '2026-11-02', DATE '2026-11-04', 220000);

    INSERT INTO public.invoices(
        id, agency_id, carrier_id,
        period_start, period_end, fee_type, fee_bps
    ) VALUES
      (ia, aa, ca1,
       DATE '2026-11-02', DATE '2026-11-08',
       'percentage', 700),
      (ib, ab, cb1,
       DATE '2026-11-02', DATE '2026-11-08',
       'percentage', 600);

    INSERT INTO public.documents(
        agency_id, carrier_id, load_id,
        kind, filename, object_path
    ) VALUES
      (aa, ca1, la1, 'pod',
       'test-a1.pdf', 't5d/a1.pdf'),
      (aa, ca2, la2, 'pod',
       'test-a2.pdf', 't5d/a2.pdf'),
      (ab, cb1, lb1, 'pod',
       'test-b1.pdf', 't5d/b1.pdf');

    -- Share fixture identifiers with test statements.
    PERFORM set_config('t5d.user_a', ua::text, true);
    PERFORM set_config('t5d.user_b', ub::text, true);
    PERFORM set_config('t5d.user_d', ud::text, true);

    PERFORM set_config('t5d.load_a1', la1::text, true);
    PERFORM set_config('t5d.load_a2', la2::text, true);
    PERFORM set_config('t5d.load_b1', lb1::text, true);

    RAISE NOTICE 'PASS: Test fixtures created';

END;
$setup$;

-- All following reads run as authenticated,
-- not as the SQL Editor's administrative role.
SET LOCAL ROLE authenticated;

-- -----------------------------------------
-- TEST USER A: AGENCY A OWNER
-- -----------------------------------------

SELECT set_config(
    'request.jwt.claim.sub',
    current_setting('t5d.user_a'), true
);

DO $test$
BEGIN
    IF auth.uid() IS DISTINCT FROM
       current_setting('t5d.user_a')::uuid THEN
        RAISE EXCEPTION 'Incorrect Owner A identity';
    END IF;

    IF (
        SELECT COUNT(*) FROM public.loads
        WHERE id IN (
          current_setting('t5d.load_a1')::uuid,
          current_setting('t5d.load_a2')::uuid,
          current_setting('t5d.load_b1')::uuid
        )
    ) != 2 THEN
        RAISE EXCEPTION
          'Owner A must see exactly two test loads';
    END IF;

    IF (
        SELECT COUNT(*) FROM public.invoices
        WHERE invoice_number IS NULL
          AND period_start = DATE '2026-11-02'
          AND agency_id IN (
              SELECT id FROM public.agencies
              WHERE name LIKE 'T5D Agency %'
          )
    ) != 1 THEN
        RAISE EXCEPTION
          'Owner A invoice isolation failed';
    END IF;

    RAISE NOTICE
      'PASS: Agency A owner sees own loads and billing';
END;
$test$;

-- -----------------------------------------
-- TEST USER B: AGENCY B OWNER
-- -----------------------------------------

SELECT set_config(
    'request.jwt.claim.sub',
    current_setting('t5d.user_b'), true
);

DO $test$
BEGIN
    IF auth.uid() IS DISTINCT FROM
       current_setting('t5d.user_b')::uuid THEN
        RAISE EXCEPTION 'Incorrect Owner B identity';
    END IF;

    IF (
        SELECT COUNT(*) FROM public.loads
        WHERE id IN (
          current_setting('t5d.load_a1')::uuid,
          current_setting('t5d.load_a2')::uuid,
          current_setting('t5d.load_b1')::uuid
        )
    ) != 1 THEN
        RAISE EXCEPTION
          'Owner B load isolation failed';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.loads
        WHERE id = current_setting('t5d.load_a1')::uuid
    ) THEN
        RAISE EXCEPTION
          'Owner B can see Agency A load';
    END IF;

    RAISE NOTICE
      'PASS: Agency B owner cannot see Agency A loads';
END;
$test$;

-- -----------------------------------------
-- TEST USER C: AGENCY A DISPATCHER
-- -----------------------------------------

SELECT set_config(
    'request.jwt.claim.sub',
    current_setting('t5d.user_d'), true
);

DO $test$
BEGIN
    IF auth.uid() IS DISTINCT FROM
       current_setting('t5d.user_d')::uuid THEN
        RAISE EXCEPTION 'Incorrect dispatcher identity';
    END IF;

    IF (
        SELECT COUNT(*) FROM public.loads
        WHERE id IN (
          current_setting('t5d.load_a1')::uuid,
          current_setting('t5d.load_a2')::uuid,
          current_setting('t5d.load_b1')::uuid
        )
    ) != 1 THEN
        RAISE EXCEPTION
          'Dispatcher must see only assigned carrier load';
    END IF;

    IF (
        SELECT COUNT(*) FROM public.documents
        WHERE filename LIKE 'test-%.pdf'
    ) != 1 THEN
        RAISE EXCEPTION
          'Dispatcher document isolation failed';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.invoices
        WHERE period_start = DATE '2026-11-02'
    ) THEN
        RAISE EXCEPTION
          'Dispatcher can access financial invoices';
    END IF;

    IF has_table_privilege(
        'authenticated',
        'public.agency_members',
        'INSERT'
    ) THEN
        RAISE EXCEPTION
          'Authenticated clients can create memberships';
    END IF;

    IF has_table_privilege(
        'authenticated',
        'public.loads',
        'UPDATE'
    ) THEN
        RAISE EXCEPTION
          'Direct client load updates are unexpectedly enabled';
    END IF;

    RAISE NOTICE
      'PASS: Dispatcher restricted to assigned carrier';
    RAISE NOTICE
      'PASS: Dispatcher denied financial information';
    RAISE NOTICE
  'PASS: Direct client writes remain disabled';

-- Mark the entire test suite as completed.
PERFORM set_config(
    't5d.all_tests_passed',
    'yes',
    true
);

END;
$test$;


-- Return to administrative role.
RESET ROLE;

-- Display test results in the SQL Editor.
SELECT
    test_name,
    CASE
        WHEN current_setting(
            't5d.all_tests_passed', true
        ) = 'yes'
        THEN 'PASS'
        ELSE 'NOT COMPLETED'
    END AS result
FROM (
    VALUES
      ('Test fixtures created'),
      ('Agency A owner sees own loads and billing'),
      ('Agency B owner cannot see Agency A loads'),
      ('Dispatcher restricted to assigned carrier'),
      ('Dispatcher denied financial information'),
      ('Direct client writes remain disabled')
) AS tests(test_name);

-- Remove ALL temporary test records.
ROLLBACK;
