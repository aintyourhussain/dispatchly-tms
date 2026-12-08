-- Dispatchly TMS — B3.1 Cloud Invoice Preview (DEVELOPMENT ONLY)
-- Same 7-day, saved-pricing, load-eligibility and rounding rules as B2.
-- This function is STABLE and performs no writes, reservations, or locks.
-- A preview does NOT guarantee that B2 draft creation will still succeed.
-- Requires 20261124000100_cloud_draft_invoice_rpc.sql and E5 POD hardening.

BEGIN;

DO $preflight$
BEGIN
    IF to_regprocedure('public.dispatchly_create_draft_invoice(uuid,uuid,date,date)') IS NULL
       OR to_regprocedure('dispatchly_private.has_role(uuid,text[])') IS NULL
       OR to_regprocedure('dispatchly_private.can_access_carrier(uuid,uuid)') IS NULL
       OR to_regprocedure('dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)') IS NULL
       OR to_regclass('public.agency_carriers') IS NULL
       OR to_regclass('public.loads') IS NULL
       OR to_regclass('public.invoices') IS NULL
       OR to_regclass('public.invoice_lines') IS NULL
    THEN
        RAISE EXCEPTION 'B3 STOP: B2 RPC / POD helper / required tables missing';
    END IF;

    IF to_regprocedure('public.dispatchly_preview_draft_invoice(uuid,uuid,date,date)') IS NOT NULL THEN
        RAISE EXCEPTION 'B3 STOP: preview RPC already exists; review its definition before replacement';
    END IF;
END;
$preflight$;

CREATE FUNCTION public.dispatchly_preview_draft_invoice(
    p_agency_id uuid,
    p_carrier_id uuid,
    p_period_start date,
    p_period_end date
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $func$
DECLARE
    v_carrier public.agency_carriers%ROWTYPE;
    v_load record;
    v_fee_type text;
    v_fee_bps integer;
    v_weekly_fee bigint;
    v_fee bigint;
    v_total_gross numeric := 0;
    v_total_fee numeric := 0;
    v_lines jsonb := '[]'::jsonb;
    v_excluded jsonb := '[]'::jsonb;
    v_blocked jsonb := '[]'::jsonb;
    v_line_count integer := 0;
    v_overlap_id uuid;
    v_has_billed_load boolean := false;
    v_block_reason text;
    v_limit constant numeric := 9223372036854775807;
BEGIN
    -- A SECURITY DEFINER function MUST perform its own agency/role checks.
    IF auth.uid() IS NULL OR NOT COALESCE(
        dispatchly_private.has_role(
            p_agency_id, ARRAY['owner','manager','accountant']::text[]
        ), false
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '42501',
            MESSAGE = 'Invoice preview permission denied';
    END IF;

    IF p_agency_id IS NULL OR p_carrier_id IS NULL
       OR p_period_start IS NULL OR p_period_end IS NULL
       OR p_period_end <> (p_period_start + 6)
    THEN
        RAISE EXCEPTION USING ERRCODE = '22023',
            MESSAGE = 'Invoices require seven consecutive inclusive dates';
    END IF;

    SELECT ac.* INTO v_carrier
    FROM public.agency_carriers ac
    WHERE ac.agency_id = p_agency_id
      AND ac.carrier_id = p_carrier_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002',
            MESSAGE = 'Carrier not registered with this agency';
    END IF;

    IF NOT COALESCE(
        dispatchly_private.can_access_carrier(p_agency_id, p_carrier_id),
        false
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '42501',
            MESSAGE = 'Carrier access denied';
    END IF;

    IF v_carrier.status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION USING ERRCODE = 'P0001',
            MESSAGE = 'Carrier is inactive';
    END IF;

    v_fee_type := v_carrier.fee_type;
    IF v_fee_type NOT IN ('percentage','flat') THEN
        RAISE EXCEPTION USING ERRCODE = '22023',
            MESSAGE = 'Unsupported carrier billing type';
    END IF;

    v_fee_bps := CASE WHEN v_fee_type = 'percentage'
        THEN v_carrier.fee_bps ELSE 0 END;
    v_weekly_fee := CASE WHEN v_fee_type = 'flat'
        THEN v_carrier.weekly_fee_cents ELSE 0 END;

    -- Match the B2 overlap condition, but return a blocked preview
    -- instead of creating any records or reserving the billing period.
    SELECT i.id INTO v_overlap_id
    FROM public.invoices i
    WHERE i.agency_id = p_agency_id
      AND i.carrier_id = p_carrier_id
      AND i.status <> 'void'
      AND i.period_start <= p_period_end
      AND i.period_end >= p_period_start
    ORDER BY i.created_at DESC, i.id DESC
    LIMIT 1;

    IF v_fee_type = 'flat' THEN
        v_total_fee := v_weekly_fee;
        v_line_count := 1;
        v_lines := pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object(
                'line_type', 'weekly_flat',
                'description', 'Weekly dispatch service fee',
                'load_id', NULL,
                'gross_cents', 0,
                'fee_bps', 0,
                'fee_cents', v_weekly_fee
            )
        );
    ELSE
        FOR v_load IN
            SELECT l.id, l.load_number, l.delivery_date, l.status,
                   l.pod_status, l.origin, l.destination, l.gross_cents
            FROM public.loads l
            WHERE l.agency_id = p_agency_id
              AND l.carrier_id = p_carrier_id
              AND l.delivery_date BETWEEN p_period_start AND p_period_end
            ORDER BY l.delivery_date, l.id
        LOOP
            IF NOT COALESCE(
                dispatchly_private.load_has_verified_pod(
                    p_agency_id, p_carrier_id, v_load.id
                ), false
            ) THEN
                v_excluded := v_excluded || pg_catalog.jsonb_build_array(
                    pg_catalog.jsonb_build_object(
                        'load_id', v_load.id,
                        'load_number', v_load.load_number,
                        'reason', 'requires_delivered_verified_attested_pod'
                    )
                );
                CONTINUE;
            END IF;

            -- B2 rejects ANY eligible load already present on an active
            -- invoice; preview must not silently remove such a load.
            IF EXISTS (
                SELECT 1
                FROM public.invoice_lines il
                JOIN public.invoices i
                  ON i.id = il.invoice_id
                 AND i.agency_id = il.agency_id
                 AND i.carrier_id = il.carrier_id
                WHERE il.agency_id = p_agency_id
                  AND il.carrier_id = p_carrier_id
                  AND il.load_id = v_load.id
                  AND il.voided_at IS NULL
                  AND i.status <> 'void'
            ) THEN
                v_has_billed_load := true;
                v_blocked := v_blocked || pg_catalog.jsonb_build_array(
                    pg_catalog.jsonb_build_object(
                        'load_id', v_load.id,
                        'load_number', v_load.load_number,
                        'reason', 'load_already_invoiced'
                    )
                );
            END IF;

            -- Identical rounding expression to B2, on integer cents.
            v_fee := pg_catalog.round(
                v_load.gross_cents::numeric * v_fee_bps / 10000
            )::bigint;

            v_total_gross := v_total_gross + v_load.gross_cents;
            v_total_fee := v_total_fee + v_fee;
            v_line_count := v_line_count + 1;

            IF v_total_gross > v_limit OR v_total_fee > v_limit
               OR v_total_gross < 0 OR v_total_fee < 0
            THEN
                RAISE EXCEPTION USING ERRCODE = '22003',
                    MESSAGE = 'Invoice totals exceed supported range';
            END IF;

            v_lines := v_lines || pg_catalog.jsonb_build_array(
                pg_catalog.jsonb_build_object(
                    'line_type', 'load_fee',
                    'load_id', v_load.id,
                    'load_number', v_load.load_number,
                    'delivery_date', v_load.delivery_date,
                    'origin', v_load.origin,
                    'destination', v_load.destination,
                    'description', 'Dispatch fee for load ' || v_load.load_number,
                    'gross_cents', v_load.gross_cents,
                    'fee_bps', v_fee_bps,
                    'fee_cents', v_fee
                )
            );
        END LOOP;
    END IF;

    v_block_reason := CASE
        WHEN v_overlap_id IS NOT NULL THEN 'period_overlaps_existing_invoice'
        WHEN v_has_billed_load THEN 'load_already_invoiced'
        WHEN v_fee_type = 'percentage' AND v_line_count = 0 THEN 'no_eligible_loads'
        ELSE NULL
    END;

    RETURN pg_catalog.jsonb_build_object(
        'preview_only', true,
        'can_create', v_block_reason IS NULL,
        'block_reason', v_block_reason,
        'overlapping_invoice_id', v_overlap_id,
        'agency_id', p_agency_id,
        'carrier_id', p_carrier_id,
        'period_start', p_period_start,
        'period_end', p_period_end,
        'currency', 'USD',
        'fee_type', v_fee_type,
        'fee_bps', v_fee_bps,
        'weekly_fee_cents', v_weekly_fee,
        'total_gross_cents', v_total_gross::bigint,
        'fee_cents', v_total_fee::bigint,
        'line_count', v_line_count,
        'lines', v_lines,
        'excluded_loads', v_excluded,
        'blocked_loads', v_blocked
    );
END;
$func$;

REVOKE ALL ON FUNCTION
    public.dispatchly_preview_draft_invoice(uuid,uuid,date,date)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
    public.dispatchly_preview_draft_invoice(uuid,uuid,date,date)
TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
