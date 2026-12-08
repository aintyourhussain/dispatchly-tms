-- Development project only. Run the whole transaction in the SQL Editor.
-- Replace both placeholder IDs with separate, confirmed disposable Auth users.
-- This creates isolated fixtures, tests real database calls, and rolls back.
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT set_config('tms.mobile_read_owner', '00000000-0000-0000-0000-000000000000', true); -- REPLACE
SELECT set_config('tms.mobile_read_carrier_login', '00000000-0000-0000-0000-000000000000', true); -- REPLACE

DO $fixture$
DECLARE
    owner_id uuid := current_setting('tms.mobile_read_owner')::uuid;
    mobile_id uuid := current_setting('tms.mobile_read_carrier_login')::uuid;
    a uuid := gen_random_uuid();
    a2 uuid := gen_random_uuid();
    c uuid := gen_random_uuid();
    c2 uuid := gen_random_uuid();
    b uuid := gen_random_uuid();
    b2 uuid := gen_random_uuid();
    truck uuid := gen_random_uuid();
    driver uuid := gen_random_uuid();
    booked uuid := gen_random_uuid();
    delivered uuid := gen_random_uuid();
    foreign_load uuid := gen_random_uuid();
    issued uuid := gen_random_uuid();
    voided uuid := gen_random_uuid();
    draft uuid := gen_random_uuid();
BEGIN
    IF owner_id = mobile_id OR NOT EXISTS (
        SELECT 1 FROM auth.users WHERE id = owner_id AND email_confirmed_at IS NOT NULL AND email IS NOT NULL
    ) OR NOT EXISTS (
        SELECT 1 FROM auth.users WHERE id = mobile_id AND email_confirmed_at IS NOT NULL AND email IS NOT NULL
    ) OR NOT dispatchly_private.carrier_app_external_user(mobile_id) THEN
        RAISE EXCEPTION 'Configure a distinct confirmed fixture owner and external carrier login';
    END IF;
    INSERT INTO public.agencies (id, name, slug) VALUES
        (a, 'Mobile read QA agency', 'mobile-read-' || a),
        (a2, 'Other QA agency', 'mobile-read-' || a2);
    INSERT INTO dispatchly_private.platform_agencies (agency_id, review_status, subscription_status)
        VALUES (a, 'approved', 'legacy'), (a2, 'approved', 'legacy');
    INSERT INTO public.agency_members (agency_id, user_id, role) VALUES (a, owner_id, 'owner');
    INSERT INTO public.carriers (id, legal_name) VALUES (c, 'Mobile read QA carrier'), (c2, 'Other QA carrier');
    INSERT INTO public.agency_carriers (agency_id, carrier_id, fee_type, fee_bps, weekly_fee_cents) VALUES
        (a, c, 'flat', 0, 9000), (a, c2, 'flat', 0, 9000), (a2, c, 'flat', 0, 9000);
    INSERT INTO public.brokers (id, agency_id, name) VALUES (b, a, 'QA broker'), (b2, a2, 'Other QA broker');
    INSERT INTO public.trucks (id, agency_id, carrier_id, unit_number, equipment, status)
        VALUES (truck, a, c, 'QA-TRUCK', 'Dry Van', 'active');
    INSERT INTO public.drivers (id, agency_id, carrier_id, name, status)
        VALUES (driver, a, c, 'QA driver', 'active');
    INSERT INTO public.loads (id, agency_id, carrier_id, broker_id, load_number, origin, destination,
        pickup_date, delivery_date, gross_cents, status)
    VALUES (booked, a, c, b, 'QA-BOOKED', 'Atlanta, GA', 'Savannah, GA', current_date + 2, current_date + 3, 10000, 'booked'),
        (delivered, a, c, b, 'QA-DELIVERED', 'Atlanta, GA', 'Savannah, GA', current_date - 2, current_date - 1, 345000, 'delivered'),
        (foreign_load, a, c2, b, 'QA-OTHER-CARRIER', 'Atlanta, GA', 'Savannah, GA', current_date - 2, current_date - 1, 777777, 'delivered'),
        (gen_random_uuid(), a2, c, b2, 'QA-OTHER-AGENCY', 'Atlanta, GA', 'Savannah, GA', current_date - 2, current_date - 1, 888888, 'delivered');
    INSERT INTO public.load_events (agency_id, carrier_id, load_id, event_type, note)
    VALUES (a, c, delivered, 'pod_uploaded', 'QA upload event'),
           (a, c, delivered, 'pod_validated', 'QA internal validation event');
    INSERT INTO public.invoices (id, agency_id, carrier_id, period_start, period_end, fee_type, fee_bps, weekly_fee_cents, fee_cents)
    VALUES (issued, a, c, current_date - 14, current_date - 8, 'flat', 0, 9000, 9000),
        (voided, a, c, current_date - 21, current_date - 15, 'flat', 0, 7000, 7000),
        (draft, a, c, current_date - 28, current_date - 22, 'flat', 0, 5000, 5000);
    INSERT INTO public.invoice_lines (agency_id, carrier_id, invoice_id, line_type, description, fee_cents)
    VALUES (a, c, issued, 'weekly_flat', 'Weekly dispatch service', 9000),
           (a, c, voided, 'weekly_flat', 'Finalized weekly dispatch service', 7000);
    PERFORM set_config('tms.mobile_read_agency', a::text, true),
        set_config('tms.mobile_read_other_agency', a2::text, true),
        set_config('tms.mobile_read_carrier', c::text, true),
        set_config('tms.mobile_read_other_carrier', c2::text, true),
        set_config('tms.mobile_read_truck', truck::text, true),
        set_config('tms.mobile_read_driver', driver::text, true),
        set_config('tms.mobile_read_booked', booked::text, true),
        set_config('tms.mobile_read_foreign_load', foreign_load::text, true),
        set_config('tms.mobile_read_issued', issued::text, true),
        set_config('tms.mobile_read_voided', voided::text, true),
        set_config('tms.mobile_read_draft', draft::text, true),
        set_config('tms.mobile_read_email', (SELECT email FROM auth.users WHERE id = mobile_id), true);
END;
$fixture$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', current_setting('tms.mobile_read_owner'), true),
    set_config('request.jwt.claims', jsonb_build_object('sub', current_setting('tms.mobile_read_owner'), 'role', 'authenticated')::text, true);
DO $staff$
DECLARE
    a uuid := current_setting('tms.mobile_read_agency')::uuid;
    c uuid := current_setting('tms.mobile_read_carrier')::uuid;
    i uuid := current_setting('tms.mobile_read_issued')::uuid;
    v uuid := current_setting('tms.mobile_read_voided')::uuid;
BEGIN
    PERFORM public.dispatchly_carrier_app_access_grant(a, c, current_setting('tms.mobile_read_email'));
    PERFORM public.dispatchly_assign_load_resources(a, current_setting('tms.mobile_read_booked')::uuid,
        current_setting('tms.mobile_read_truck')::uuid, current_setting('tms.mobile_read_driver')::uuid);
    PERFORM public.dispatchly_issue_invoice(a, i);
    PERFORM public.dispatchly_record_invoice_payment(a, i, gen_random_uuid(), 2500, 'ach',
        'Private test payment reference', (clock_timestamp() AT TIME ZONE 'UTC')::date);
    PERFORM public.dispatchly_issue_invoice(a, v);
    PERFORM public.dispatchly_void_invoice(a, v, 'Private test void reason');
END;
$staff$;

SELECT set_config('request.jwt.claim.sub', current_setting('tms.mobile_read_carrier_login'), true),
    set_config('request.jwt.claims', jsonb_build_object('sub', current_setting('tms.mobile_read_carrier_login'), 'role', 'authenticated')::text, true);
DO $carrier$
DECLARE
    a uuid := current_setting('tms.mobile_read_agency')::uuid;
    c uuid := current_setting('tms.mobile_read_carrier')::uuid;
    l uuid := current_setting('tms.mobile_read_booked')::uuid;
    i uuid := current_setting('tms.mobile_read_issued')::uuid;
    v uuid := current_setting('tms.mobile_read_voided')::uuid;
    result jsonb;
BEGIN
    result := public.dispatchly_carrier_app_dashboard(a, c);
    IF (result->>'total_loads')::integer IS DISTINCT FROM 2
        OR (result->>'active_loads')::integer IS DISTINCT FROM 1
        OR (result->>'delivered_loads')::integer IS DISTINCT FROM 1
        OR (result->>'pending_pods')::integer IS DISTINCT FROM 1
        OR (result->>'verified_pods')::integer IS DISTINCT FROM 0
        OR (result->>'total_trucks')::integer IS DISTINCT FROM 1
        OR (result->>'total_drivers')::integer IS DISTINCT FROM 1
        OR result->>'delivered_gross_cents' IS DISTINCT FROM '345000'
        OR result->>'dispatch_fee_cents' IS DISTINCT FROM '9000'
        OR result->>'recorded_payment_cents' IS DISTINCT FROM '2500'
        OR result->>'outstanding_cents' IS DISTINCT FROM '6500' THEN
        RAISE EXCEPTION 'Mobile dashboard totals do not match scoped fixtures';
    END IF;
    result := public.dispatchly_carrier_app_list(a, c, 'loads', 1, 0, NULL, NULL, NULL);
    IF (result->>'next_offset')::integer IS DISTINCT FROM 1
        OR jsonb_array_length(result->'items') IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'Mobile load pagination failed';
    END IF;
    result := public.dispatchly_carrier_app_load(a, c, l);
    IF result#>>'{broker,name}' IS DISTINCT FROM 'QA broker'
        OR result#>>'{truck,unit_number}' IS DISTINCT FROM 'QA-TRUCK'
        OR result#>>'{driver,name}' IS DISTINCT FROM 'QA driver' THEN
        RAISE EXCEPTION 'Mobile load associations are missing';
    END IF;
    result := public.dispatchly_carrier_app_list(a, c, 'fleet', 10, 0, NULL, NULL, NULL);
    IF (result#>>'{items,0,current_assignment,load_id}')::uuid IS DISTINCT FROM l THEN
        RAISE EXCEPTION 'Fleet current assignment is missing';
    END IF;
    result := public.dispatchly_carrier_app_list(a, c, 'drivers', 10, 0, NULL, NULL, NULL);
    IF result#>>'{items,0,availability}' IS DISTINCT FROM 'assigned' THEN
        RAISE EXCEPTION 'Mobile driver availability is incorrect';
    END IF;
    result := public.dispatchly_carrier_app_list(a, c, 'invoices', 10, 0, NULL, NULL, NULL);
    IF jsonb_array_length(result->'items') IS DISTINCT FROM 2 THEN
        RAISE EXCEPTION 'Mobile invoice list exposed a draft or omitted an official invoice';
    END IF;
    result := public.dispatchly_carrier_app_invoice(a, c, i);
    IF result#>>'{invoice,payment_status}' IS DISTINCT FROM 'partially_paid'
        OR (result#>>'{invoice,outstanding_cents}')::int IS DISTINCT FROM 6500
        OR (result#>>'{lines,0,fee_cents}')::int IS DISTINCT FROM 9000 THEN
        RAISE EXCEPTION 'Mobile invoice snapshot is incorrect';
    END IF;
    result := public.dispatchly_carrier_app_invoice(a, c, v);
    IF result#>>'{invoice,status}' IS DISTINCT FROM 'void' OR result#>>'{invoice,invoice_number}' IS NULL
        OR (result#>>'{invoice,outstanding_cents}')::int IS DISTINCT FROM 0 THEN
        RAISE EXCEPTION 'Official void invoice missing or payable';
    END IF;
    result := public.dispatchly_carrier_app_payments(a, c, i, 10, 0);
    IF (result#>>'{items,0,amount_cents}')::int IS DISTINCT FROM 2500
        OR result#>'{items,0,reference}' IS NOT NULL THEN
        RAISE EXCEPTION 'Mobile payment history missing or leaked private data';
    END IF;
    result := public.dispatchly_carrier_app_activity(a, c, NULL, 50, 0);
    IF NOT result->'items' @> '[{"event_type":"load_created"},{"event_type":"load_assigned"},{"event_type":"invoice_issued"},{"event_type":"invoice_voided"},{"event_type":"payment_recorded"}]'::jsonb THEN
        RAISE EXCEPTION 'Mobile activity returned incomplete event kinds';
    END IF;
    IF (SELECT count(*) FROM jsonb_array_elements(result->'items') e WHERE e->>'event_type' = 'pod_uploaded') <> 1
       OR result->'items' @> '[{"event_type":"pod_validated"}]'::jsonb THEN
        RAISE EXCEPTION 'Mobile activity duplicated a POD or included an internal attestation event';
    END IF;
    BEGIN
        PERFORM public.dispatchly_carrier_app_load(a, c, current_setting('tms.mobile_read_foreign_load')::uuid);
        RAISE EXCEPTION 'Cross-carrier load was exposed';
    EXCEPTION WHEN no_data_found THEN NULL;
    END;
    BEGIN
        PERFORM public.dispatchly_carrier_app_invoice(a, c, current_setting('tms.mobile_read_draft')::uuid);
        RAISE EXCEPTION 'Draft invoice was exposed';
    EXCEPTION WHEN no_data_found THEN NULL;
    END;
    BEGIN
        PERFORM public.dispatchly_carrier_app_dashboard(current_setting('tms.mobile_read_other_agency')::uuid, c);
        RAISE EXCEPTION 'Cross-agency totals were exposed';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM public.dispatchly_issue_invoice(a, current_setting('tms.mobile_read_draft')::uuid);
        RAISE EXCEPTION 'Carrier could issue an employee invoice';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$carrier$;
RESET ROLE;
SELECT 'PASS carrier read database totals, data isolation, history, and official invoice boundaries' AS verification;
ROLLBACK;
