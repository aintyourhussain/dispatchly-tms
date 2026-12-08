
-- Dispatchly TMS - Phase 1 Task 5C
-- CONSTRAINT TESTS
--
-- RUN ONLY IN A DISPOSABLE DEVELOPMENT DATABASE.
-- Never execute against production.
-- No existing records are intentionally modified.
-- Test records are rolled back at the end.

BEGIN;

DO $test$
DECLARE
    agency_a UUID := gen_random_uuid();
    agency_b UUID := gen_random_uuid();

    carrier_a UUID := gen_random_uuid();
    carrier_b UUID := gen_random_uuid();

    broker_a UUID := gen_random_uuid();
    broker_b UUID := gen_random_uuid();

    truck_a UUID := gen_random_uuid();
    truck_b UUID := gen_random_uuid();

    driver_a UUID := gen_random_uuid();
    driver_b UUID := gen_random_uuid();

    load_a UUID := gen_random_uuid();

    invoice_a1 UUID := gen_random_uuid();
    invoice_a2 UUID := gen_random_uuid();
    invoice_b UUID := gen_random_uuid();
    flat_invoice UUID := gen_random_uuid();

    first_line UUID := gen_random_uuid();
    constraint_found TEXT;

BEGIN

    -- ========================================
    -- TEST 1: CREATE TWO INDEPENDENT AGENCIES
    -- ========================================

    INSERT INTO public.agencies (id, name, slug)
    VALUES
    (
        agency_a,
        'Task5C Test Agency A',
        't5c-a-' || replace(agency_a::text, '-', '')
    ),
    (
        agency_b,
        'Task5C Test Agency B',
        't5c-b-' || replace(agency_b::text, '-', '')
    );

    INSERT INTO public.carriers (id, legal_name)
    VALUES
        (carrier_a, 'Task5C Carrier A'),
        (carrier_b, 'Task5C Carrier B');

    INSERT INTO public.agency_carriers (
        agency_id, carrier_id
    )
    VALUES
        (agency_a, carrier_a),
        (agency_b, carrier_b);

    INSERT INTO public.brokers (
        id, agency_id, name
    )
    VALUES
        (broker_a, agency_a, 'Broker A'),
        (broker_b, agency_b, 'Broker B');

    INSERT INTO public.trucks (
        id, agency_id, carrier_id, unit_number
    )
    VALUES
        (truck_a, agency_a, carrier_a, 'T5C-A'),
        (truck_b, agency_b, carrier_b, 'T5C-B');

    INSERT INTO public.drivers (
        id, agency_id, carrier_id, name
    )
    VALUES
        (driver_a, agency_a, carrier_a, 'Driver A'),
        (driver_b, agency_b, carrier_b, 'Driver B');

    RAISE NOTICE 'PASS: Two agencies created';

    -- ========================================
    -- TEST 2: VALID LOAD ASSIGNMENT
    -- ========================================

    INSERT INTO public.loads (
        id, agency_id, carrier_id, broker_id,
        driver_id, truck_id, load_number,
        origin, destination,
        pickup_date, delivery_date, gross_cents
    )
    VALUES (
        load_a, agency_a, carrier_a, broker_a,
        driver_a, truck_a,
        'T5C-' || replace(load_a::text, '-', ''),
        'Savannah, GA', 'Dallas, TX',
        DATE '2026-11-02', DATE '2026-11-04',
        250000
    );

    RAISE NOTICE 'PASS: Valid load accepted';

    -- ========================================
    -- TEST 3: CROSS-AGENCY BROKER
    -- ========================================

    BEGIN
        UPDATE public.loads
        SET broker_id = broker_b
        WHERE id = load_a;

        RAISE EXCEPTION
            'FAIL: Cross-agency broker accepted';

    EXCEPTION
        WHEN foreign_key_violation THEN
            RAISE NOTICE
                'PASS: Cross-agency broker rejected';
    END;

    -- ========================================
    -- TEST 4: CROSS-AGENCY TRUCK
    -- ========================================

    BEGIN
        UPDATE public.loads
        SET truck_id = truck_b
        WHERE id = load_a;

        RAISE EXCEPTION
            'FAIL: Cross-agency truck accepted';

    EXCEPTION
        WHEN foreign_key_violation THEN
            RAISE NOTICE
                'PASS: Cross-agency truck rejected';
    END;

    -- ========================================
    -- TEST 5: CROSS-AGENCY DRIVER
    -- ========================================

    BEGIN
        UPDATE public.loads
        SET driver_id = driver_b
        WHERE id = load_a;

        RAISE EXCEPTION
            'FAIL: Cross-agency driver accepted';

    EXCEPTION
        WHEN foreign_key_violation THEN
            RAISE NOTICE
                'PASS: Cross-agency driver rejected';
    END;

    -- ========================================
    -- TEST 6: CREATE WEEKLY INVOICES
    -- ========================================

    INSERT INTO public.invoices (
        id, agency_id, carrier_id,
        period_start, period_end,
        fee_type, fee_bps
    )
    VALUES
    (
        invoice_a1, agency_a, carrier_a,
        DATE '2026-11-02', DATE '2026-11-08',
        'percentage', 700
    ),
    (
    invoice_a2, agency_a, carrier_a,
    DATE '2026-11-02', DATE '2026-11-08',
    'percentage', 700
    ),
    (
        invoice_b, agency_b, carrier_b,
        DATE '2026-11-02', DATE '2026-11-08',
        'percentage', 600
    ),
    (
        flat_invoice, agency_a, carrier_a,
        DATE '2026-11-16', DATE '2026-11-22',
        'flat', 0
    );

    RAISE NOTICE 'PASS: Weekly invoices created';

    -- ========================================
    -- TEST 7: CROSS-AGENCY INVOICE LINE
    -- ========================================

    BEGIN
        INSERT INTO public.invoice_lines (
            agency_id, carrier_id,
            invoice_id, load_id,
            gross_cents, fee_bps, fee_cents
        )
        VALUES (
            agency_b, carrier_b,
            invoice_b, load_a,
            250000, 600, 15000
        );

        RAISE EXCEPTION
            'FAIL: Cross-agency invoice line accepted';

    EXCEPTION
        WHEN foreign_key_violation THEN
            RAISE NOTICE
                'PASS: Cross-agency invoice line rejected';
    END;

    -- ========================================
    -- TEST 8: VALID INVOICE LINE
    -- ========================================

    INSERT INTO public.invoice_lines (
        id, agency_id, carrier_id,
        invoice_id, load_id,
        gross_cents, fee_bps, fee_cents
    )
    VALUES (
        first_line, agency_a, carrier_a,
        invoice_a1, load_a,
        250000, 700, 17500
    );

    RAISE NOTICE 'PASS: Valid invoice line accepted';

    -- ========================================
    -- TEST 9: DUPLICATE LOAD BILLING
    -- ========================================

    BEGIN
        INSERT INTO public.invoice_lines (
            agency_id, carrier_id,
            invoice_id, load_id,
            gross_cents, fee_bps, fee_cents
        )
        VALUES (
            agency_a, carrier_a,
            invoice_a2, load_a,
            250000, 700, 17500
        );

        RAISE EXCEPTION
            'FAIL: Duplicate load billing accepted';

    EXCEPTION
        WHEN unique_violation THEN
            GET STACKED DIAGNOSTICS
                constraint_found = CONSTRAINT_NAME;

            IF constraint_found !=
                'ux_invoice_lines_active_load' THEN
                RAISE EXCEPTION
                    'Unexpected uniqueness failure: %',
                    constraint_found;
            END IF;

            RAISE NOTICE
                'PASS: Duplicate load billing blocked';
    END;

    -- ========================================
    -- TEST 10: CONTROLLED REISSUE
    -- ========================================

    UPDATE public.invoice_lines
    SET voided_at = now()
    WHERE id = first_line;
    UPDATE public.invoices
    SET status = 'void'
    WHERE id = invoice_a1;

    INSERT INTO public.invoice_lines (
        agency_id, carrier_id,
        invoice_id, load_id,
        gross_cents, fee_bps, fee_cents
    )
    VALUES (
        agency_a, carrier_a,
        invoice_a2, load_a,
        250000, 700, 17500
    );

    RAISE NOTICE
        'PASS: Previously voided load can be reissued';

    -- ========================================
    -- TEST 11: DUPLICATE FLAT WEEKLY FEE
    -- ========================================

    INSERT INTO public.invoice_lines (
        agency_id, carrier_id, invoice_id,
        line_type, description, fee_cents
    )
    VALUES (
        agency_a, carrier_a, flat_invoice,
        'weekly_flat', 'Weekly dispatch fee', 30000
    );

    BEGIN
        INSERT INTO public.invoice_lines (
            agency_id, carrier_id, invoice_id,
            line_type, description, fee_cents
        )
        VALUES (
            agency_a, carrier_a, flat_invoice,
            'weekly_flat', 'Duplicate weekly fee', 30000
        );

        RAISE EXCEPTION
            'FAIL: Duplicate flat weekly fee accepted';

    EXCEPTION
        WHEN unique_violation THEN
            GET STACKED DIAGNOSTICS
                constraint_found = CONSTRAINT_NAME;

            IF constraint_found !=
                'idx_one_flat_fee_per_invoice' THEN
                RAISE EXCEPTION
                    'Unexpected uniqueness failure: %',
                    constraint_found;
            END IF;

            RAISE NOTICE
                'PASS: Duplicate flat weekly fee blocked';
    END;

    RAISE NOTICE 'ALL TASK 5C CONSTRAINT TESTS PASSED';

END;
$test$;

-- ALWAYS discard all test records.
ROLLBACK;
