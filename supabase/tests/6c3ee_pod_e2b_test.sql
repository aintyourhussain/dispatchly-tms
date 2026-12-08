
-- Dispatchly TMS — E2B Database Integration Tests
-- DEVELOPMENT ONLY
-- All test records and changes rolled back.

BEGIN;

-- ---------------------------------------------
-- 1. Find an eligible development load and user
-- ---------------------------------------------

DO $$
DECLARE
    v_agency uuid;
    v_carrier uuid;
    v_load uuid;
    v_user uuid;
BEGIN
    SELECT
        l.agency_id,
        l.carrier_id,
        l.id,
        am.user_id
    INTO
        v_agency,
        v_carrier,
        v_load,
        v_user
    FROM public.loads l
    JOIN public.agency_members am
      ON am.agency_id = l.agency_id
    WHERE l.status = 'delivered'
      AND l.pod_status = 'pending'
      AND am.role IN ('owner', 'manager')
    LIMIT 1;

    IF v_user IS NULL THEN
        RAISE EXCEPTION
            'No eligible delivered development load and owner/manager';
    END IF;

    PERFORM set_config(
        'qa.pod_agency', v_agency::text, true
    );
    PERFORM set_config(
        'qa.pod_carrier', v_carrier::text, true
    );
    PERFORM set_config(
        'qa.pod_load', v_load::text, true
    );
    PERFORM set_config(
        'qa.pod_user', v_user::text, true
    );

    RAISE NOTICE 'PASS: Development test context found';
END;
$$;


-- ---------------------------------------------
-- 2. Test with the authenticated role
-- ---------------------------------------------

SET LOCAL ROLE authenticated;

SELECT set_config(
    'request.jwt.claim.sub',
    current_setting('qa.pod_user'),
    true
);

DO $$
DECLARE
    v_agency uuid :=
        current_setting('qa.pod_agency')::uuid;
    v_load uuid :=
        current_setting('qa.pod_load')::uuid;
    v_document uuid;
    v_reservation jsonb;
    v_rejected boolean;
BEGIN
    -- Reserve an upload.
    v_reservation :=
        public.dispatchly_reserve_pod_upload(
            v_agency,
            v_load,
            'qa-test-pod.pdf',
            'application/pdf',
            1024
        );

    v_document :=
        (v_reservation->>'document_id')::uuid;

    IF v_document IS NULL THEN
        RAISE EXCEPTION
            'FAIL: Reservation returned no document ID';
    END IF;

    RAISE NOTICE 'PASS: POD reservation works';

    -- Completion must fail because no file
    -- has been uploaded through Storage.
    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_complete_pod_upload(
            v_agency, v_load, v_document
        );
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Missing Storage object accepted';
    END IF;

    RAISE NOTICE
        'PASS: Missing Storage object rejected';

    -- Cannot verify an uncompleted upload.
    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_verify_pod(
            v_agency, v_load, v_document
        );
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Uncompleted POD was verified';
    END IF;

    RAISE NOTICE
        'PASS: Uncompleted POD verification rejected';

    -- Rejecting without a reason must fail.
    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_reject_pod(
            v_agency, v_load, v_document, NULL
        );
    EXCEPTION WHEN SQLSTATE '22023' THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Missing rejection reason accepted';
    END IF;

    RAISE NOTICE
        'PASS: Rejection requires a reason';

    -- Cross-agency attempts must fail.
    v_rejected := false;

    BEGIN
        PERFORM public.dispatchly_verify_pod(
            gen_random_uuid(),
            v_load,
            v_document
        );
    EXCEPTION WHEN SQLSTATE '42501' THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Cross-agency review accepted';
    END IF;

    RAISE NOTICE
        'PASS: Cross-agency review denied';

    -- Load must remain pending.
    IF NOT EXISTS (
        SELECT 1
        FROM public.loads
        WHERE id = v_load
          AND agency_id = v_agency
          AND pod_status = 'pending'
    ) THEN
        RAISE EXCEPTION
            'FAIL: POD status changed prematurely';
    END IF;

    RAISE NOTICE
        'PASS: Failed operations preserve POD status';

    -- No false completion/review audit events.
    IF EXISTS (
        SELECT 1
        FROM public.load_events
        WHERE load_id = v_load
          AND agency_id = v_agency
          AND event_type IN (
              'pod_uploaded',
              'pod_verified',
              'pod_rejected'
          )
    ) THEN
        RAISE EXCEPTION
            'FAIL: Unexpected POD review event';
    END IF;

    RAISE NOTICE
        'PASS: Failed operations create no review events';
END;
$$;

RESET ROLE;


-- ---------------------------------------------
-- 3. Test billing guard with temporary invoice
-- ---------------------------------------------

DO $$
DECLARE
    v_agency uuid :=
        current_setting('qa.pod_agency')::uuid;
    v_carrier uuid :=
        current_setting('qa.pod_carrier')::uuid;
    v_load uuid :=
        current_setting('qa.pod_load')::uuid;
    v_invoice uuid;
    v_rejected boolean := false;
BEGIN
    INSERT INTO public.invoices (
        agency_id,
        carrier_id,
        invoice_number,
        period_start,
        period_end,
        fee_type
    )
    VALUES (
        v_agency,
        v_carrier,
        'QA-POD-' || left(gen_random_uuid()::text, 8),
        current_date,
        current_date,
        'percentage'
    )
    RETURNING id INTO v_invoice;

    -- Cannot bill a delivered load whose
    -- POD is still pending.
    BEGIN
        INSERT INTO public.invoice_lines (
            agency_id,
            carrier_id,
            invoice_id,
            load_id,
            line_type
        )
        VALUES (
            v_agency,
            v_carrier,
            v_invoice,
            v_load,
            'load_fee'
        );
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION
            'FAIL: Unverified load was billed';
    END IF;

    RAISE NOTICE
        'PASS: Unverified load billing rejected';

    -- Standalone weekly-flat line must remain
    -- available and not require unrelated POD.
    INSERT INTO public.invoice_lines (
        agency_id,
        carrier_id,
        invoice_id,
        load_id,
        line_type
    )
    VALUES (
        v_agency,
        v_carrier,
        v_invoice,
        NULL,
        'weekly_flat'
    );

    RAISE NOTICE
        'PASS: Standalone weekly-flat line unaffected';
END;
$$;


ROLLBACK;
