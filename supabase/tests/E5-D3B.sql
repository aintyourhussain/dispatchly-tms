-- DISPATCHLY TMS — Task 6C.3E-E5-D3B
-- Transaction-only BILLING behavior tests — DEVELOPMENT ONLY.
-- Run in Supabase Development SQL Editor with a role allowed to insert
-- into public.invoices and public.invoice_lines (typically SQL Editor).
-- No service-role API calls or JWT impersonation. This is NOT an API/RLS test.
-- All inserted invoice and invoice-line fixtures are ROLLED BACK.
-- Do not remove the final ROLLBACK.
-- Expected PASS: untrusted POD denied; weekly flat accepted;
--              trusted verified POD accepted; double issuance blocked.
-- SKIP indicates missing fixture and must NOT be counted as PASS.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $test$
DECLARE
    v_bad public.loads%ROWTYPE;
    v_good public.loads%ROWTYPE;
    v_any public.loads%ROWTYPE;
    v_inv_bad uuid;
    v_inv_flat uuid;
    v_inv_first uuid;
    v_inv_second uuid;
    v_rejected boolean;
    v_message text;
    v_sqlstate text;
    v_context text;
    v_fee bigint;
    v_skip integer := 0;
    v_pass integer := 0;
BEGIN
    -- No live data are modified by this script after ROLLBACK.
    -- Prefer an already delivered load whose POD is pending/uploaded.
    SELECT l.* INTO v_bad
    FROM public.loads l
    WHERE NOT dispatchly_private.load_has_verified_pod(
        l.agency_id, l.carrier_id, l.id
    )
    ORDER BY (l.status = 'delivered') DESC,
             (l.pod_status IN ('pending','uploaded')) DESC,
             l.created_at DESC
    LIMIT 1;

    IF v_bad.id IS NULL THEN
        v_skip := v_skip + 1;
        RAISE NOTICE 'SKIP: No ineligible development load available for negative test';
    ELSE
        INSERT INTO public.invoices (
            agency_id, carrier_id, period_start, period_end,
            fee_type, fee_bps, total_gross_cents, fee_cents
        ) VALUES (
            v_bad.agency_id, v_bad.carrier_id,
            v_bad.pickup_date, v_bad.delivery_date,
            'percentage', 500, v_bad.gross_cents,
            round(v_bad.gross_cents::numeric * 500 / 10000)::bigint
        ) RETURNING id INTO v_inv_bad;

        v_rejected := false;
        BEGIN
            INSERT INTO public.invoice_lines (
                agency_id, carrier_id, invoice_id, load_id,
                line_type, description, gross_cents, fee_bps, fee_cents
            ) VALUES (
                v_bad.agency_id, v_bad.carrier_id, v_inv_bad, v_bad.id,
                'load_fee', 'E5-D3 QA expected rejection',
                v_bad.gross_cents, 500,
                round(v_bad.gross_cents::numeric * 500 / 10000)::bigint
            );
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS
                v_sqlstate = RETURNED_SQLSTATE,
                v_message = MESSAGE_TEXT,
                v_context = PG_EXCEPTION_CONTEXT;
            IF v_message ILIKE '%pod%'
               OR v_message ILIKE '%verified%'
               OR v_message ILIKE '%delivered%'
               OR v_context ILIKE '%guard_pod_invoice_line%' THEN
                v_rejected := true;
            ELSE
                RAISE EXCEPTION 'FAIL: Unexpected error on ineligible load [%]: %',
                   v_sqlstate, v_message;
            END IF;
        END;
        IF NOT v_rejected THEN
            RAISE EXCEPTION 'FAIL: Ineligible load % was accepted as a billable line',
                v_bad.id;
        END IF;
        v_pass := v_pass + 1;
        RAISE NOTICE 'PASS: Untrusted / undelivered load blocked from load-linked invoice lines';
    END IF;

    -- Weekly-flat line must not require a per-load POD.
    SELECT l.* INTO v_any
    FROM public.loads l
    ORDER BY l.created_at DESC LIMIT 1;
    IF v_any.id IS NULL THEN
        v_skip := v_skip + 1;
        RAISE NOTICE 'SKIP: No carrier/load fixture exists for flat-weekly test';
    ELSE
        INSERT INTO public.invoices (
            agency_id, carrier_id, period_start, period_end,
            fee_type, weekly_fee_cents, fee_cents
        ) VALUES (
            v_any.agency_id, v_any.carrier_id,
            current_date - 6, current_date,
            'flat', 30000, 30000
        ) RETURNING id INTO v_inv_flat;

        INSERT INTO public.invoice_lines (
            agency_id, carrier_id, invoice_id, load_id,
            line_type, description, gross_cents, fee_bps, fee_cents
        ) VALUES (
            v_any.agency_id, v_any.carrier_id, v_inv_flat, NULL,
            'weekly_flat', 'E5-D3 QA flat weekly fee', 0, 0, 30000
        );
        v_pass := v_pass + 1;
        RAISE NOTICE 'PASS: Standalone flat-weekly fee accepted without per-load POD';
    END IF;

    -- Prefer a delivered, verified, attested load that is not already on
    -- an issued or paid invoice. Such a fixture is necessary to prove
    -- positive billing and duplicate-charge enforcement.
    SELECT l.* INTO v_good
    FROM public.loads l
    WHERE dispatchly_private.load_has_verified_pod(
        l.agency_id, l.carrier_id, l.id
    )
      AND NOT EXISTS (
        SELECT 1
        FROM public.invoice_lines il
        JOIN public.invoices i ON i.id = il.invoice_id
          AND i.agency_id = il.agency_id AND i.carrier_id = il.carrier_id
        WHERE il.agency_id = l.agency_id
          AND il.carrier_id = l.carrier_id
          AND il.load_id = l.id
          AND il.voided_at IS NULL
          AND i.status <> 'void'
      )
    ORDER BY l.created_at DESC
    LIMIT 1;

    IF v_good.id IS NULL THEN
        v_skip := v_skip + 2;
        RAISE NOTICE 'SKIP: No unbilled verified, attested development load. Prepare one via E4 UI to test verified billing and duplicate issuance';
    ELSE
        v_fee := round(v_good.gross_cents::numeric * 500 / 10000)::bigint;

        INSERT INTO public.invoices (
            agency_id, carrier_id, invoice_number, period_start, period_end,
            fee_type, fee_bps, total_gross_cents, fee_cents
        ) VALUES (
            v_good.agency_id, v_good.carrier_id,
            'E5D3-QA-' || substring(gen_random_uuid()::text,1,24),
            v_good.pickup_date, v_good.delivery_date,
            'percentage', 500, v_good.gross_cents, v_fee
        ) RETURNING id INTO v_inv_first;

        INSERT INTO public.invoice_lines (
            agency_id, carrier_id, invoice_id, load_id,
            line_type, description, gross_cents, fee_bps, fee_cents
        ) VALUES (
            v_good.agency_id, v_good.carrier_id, v_inv_first, v_good.id,
            'load_fee', 'E5-D3 QA trusted POD positive',
            v_good.gross_cents, 500, v_fee
        );
        v_pass := v_pass + 1;
        RAISE NOTICE 'PASS: Trusted verified POD accepted for load-linked draft billing';

        UPDATE public.invoices
        SET status = 'issued', issued_at = now(), issued_date = current_date
        WHERE id = v_inv_first;
        IF NOT EXISTS (
            SELECT 1 FROM public.invoices
            WHERE id = v_inv_first AND status = 'issued'
        ) THEN
            RAISE EXCEPTION 'FAIL: First valid invoice did not issue';
        END IF;
        RAISE NOTICE 'PASS: First eligible invoice issued in rollback-only test';

        INSERT INTO public.invoices (
            agency_id, carrier_id, invoice_number, period_start, period_end,
            fee_type, fee_bps, total_gross_cents, fee_cents
        ) VALUES (
            v_good.agency_id, v_good.carrier_id,
            'E5D3-QA-' || substring(gen_random_uuid()::text,1,24),
            v_good.pickup_date, v_good.delivery_date,
            'percentage', 500, v_good.gross_cents, v_fee
        ) RETURNING id INTO v_inv_second;

        v_rejected := false;
        BEGIN
            INSERT INTO public.invoice_lines (
                agency_id, carrier_id, invoice_id, load_id,
                line_type, description, gross_cents, fee_bps, fee_cents
            ) VALUES (
                v_good.agency_id, v_good.carrier_id, v_inv_second, v_good.id,
                'load_fee', 'E5-D3 QA duplicate expected rejection',
                v_good.gross_cents, 500, v_fee
            );
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS
                v_sqlstate = RETURNED_SQLSTATE,
                v_message = MESSAGE_TEXT;
            IF v_sqlstate = '23505'
               OR v_message ILIKE '%already%'
               OR v_message ILIKE '%duplicate%'
               OR v_message ILIKE '%previous%invoice%' THEN
                v_rejected := true;
            ELSE
                RAISE EXCEPTION 'FAIL: Unexpected error on second invoice line [%]: %',
                    v_sqlstate,v_message;
            END IF;
        END;

        IF NOT v_rejected THEN
            BEGIN
                UPDATE public.invoices
                SET status = 'issued', issued_at = now(), issued_date = current_date
                WHERE id = v_inv_second;
            EXCEPTION WHEN OTHERS THEN
                GET STACKED DIAGNOSTICS
                    v_sqlstate = RETURNED_SQLSTATE,
                    v_message = MESSAGE_TEXT;
                IF v_sqlstate = '23505'
                   OR v_message ILIKE '%already%'
                   OR v_message ILIKE '%duplicate%'
                   OR v_message ILIKE '%previous%invoice%' THEN
                    v_rejected := true;
                ELSE
                    RAISE EXCEPTION 'FAIL: Unexpected error on second invoice issuance [%]: %',
                        v_sqlstate,v_message;
                END IF;
            END;
        END IF;
        IF NOT v_rejected THEN
            RAISE EXCEPTION 'FAIL: Same load % can be issued on two invoices',v_good.id;
        END IF;
        v_pass := v_pass + 1;
        RAISE NOTICE 'PASS: Second charge for the same load blocked';
    END IF;

    RAISE NOTICE 'E5-D3B RESULTS: % passed, % skipped; ALL test writes will be rolled back', v_pass,v_skip;
    IF v_skip > 0 THEN
        RAISE WARNING 'E5-D3B NOT FULLY ACCEPTED: create missing disposable fixtures and rerun';
    ELSE
        RAISE NOTICE 'E5-D3B TRANSACTIONAL BEHAVIOR CHECKS PASSED';
    END IF;
END;
$test$;

-- Mandatory: discard all test invoice headers and lines.
ROLLBACK;
