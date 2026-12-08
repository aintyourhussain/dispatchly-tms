-- Dispatchly TMS — B2.2 Cloud Draft Invoice Creation (DEVELOPMENT ONLY)
-- Source baseline: supplied agency_carriers, invoices, invoice_lines, loads
-- columns/constraints; E5-B3B trusted-POD helper.
-- No table changes. Existing SQLite billing is unaffected.
-- One signed-in owner / manager / accountant can create a draft.
-- Seven inclusive calendar dates, matching the existing local workflow.
-- Do not apply to production without an approved production migration review.

BEGIN;

DO $preflight$
BEGIN
    IF to_regclass('public.agency_carriers') IS NULL
       OR to_regclass('public.invoices') IS NULL
       OR to_regclass('public.invoice_lines') IS NULL
       OR to_regclass('public.loads') IS NULL
       OR to_regprocedure('dispatchly_private.has_role(uuid,text[])') IS NULL
       OR to_regprocedure('dispatchly_private.can_access_carrier(uuid,uuid)') IS NULL
       OR to_regprocedure('dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)') IS NULL
    THEN
        RAISE EXCEPTION 'B2 STOP: required tables / security helpers missing';
    END IF;

    IF to_regprocedure('public.dispatchly_create_draft_invoice(uuid,uuid,date,date)') IS NOT NULL THEN
        RAISE EXCEPTION 'B2 STOP: invoice draft function already exists; inspect existing definition';
    END IF;

    -- All billing writes must pass through narrowly authorized RPCs.
    IF has_table_privilege('authenticated','public.invoices','INSERT')
       OR has_table_privilege('authenticated','public.invoices','UPDATE')
       OR has_table_privilege('authenticated','public.invoice_lines','INSERT')
       OR has_table_privilege('authenticated','public.invoice_lines','UPDATE')
    THEN
        RAISE EXCEPTION 'B2 STOP: authenticated role has direct invoice write grants; review grants before adding RPC';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgrelid = 'public.invoice_lines'::regclass
          AND tgname = 'invoice_lines_6c3ee_require_pod'
          AND tgenabled IN ('O', 'A')
    ) THEN
        RAISE EXCEPTION 'B2 STOP: existing trusted-POD invoice-line guard missing';
    END IF;
END;
$preflight$;

CREATE FUNCTION public.dispatchly_create_draft_invoice(
    p_agency_id uuid,
    p_carrier_id uuid,
    p_period_start date,
    p_period_end date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $func$
DECLARE
    v_carrier public.agency_carriers%ROWTYPE;
    v_load record;
    v_invoice_id uuid;
    v_fee_type text;
    v_fee_bps integer;
    v_weekly_fee bigint;
    v_load_fee bigint;
    v_total_gross numeric := 0;
    v_total_fee numeric := 0;
    v_load_count integer := 0;
    v_load_ids uuid[] := ARRAY[]::uuid[];
    v_limit constant numeric := 9223372036854775807;
BEGIN
    IF auth.uid() IS NULL OR NOT COALESCE(
        dispatchly_private.has_role(
            p_agency_id,
            ARRAY['owner','manager','accountant']::text[]
        ), false
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '42501',
            MESSAGE = 'Invoice draft permission denied';
    END IF;

    IF p_agency_id IS NULL OR p_carrier_id IS NULL
       OR p_period_start IS NULL OR p_period_end IS NULL
       OR p_period_end <> (p_period_start + 6)
    THEN
        RAISE EXCEPTION USING ERRCODE = '22023',
            MESSAGE = 'Invoices require seven consecutive inclusive dates';
    END IF;

    -- This row is a per-agency/carrier transaction mutex for all B2
    -- draft creations, and a pricing snapshot under lock.
    SELECT ac.* INTO v_carrier
    FROM public.agency_carriers ac
    WHERE ac.agency_id = p_agency_id
      AND ac.carrier_id = p_carrier_id
    FOR UPDATE;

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
    v_fee_bps := CASE WHEN v_fee_type = 'percentage'
                      THEN v_carrier.fee_bps ELSE 0 END;
    v_weekly_fee := CASE WHEN v_fee_type = 'flat'
                         THEN v_carrier.weekly_fee_cents ELSE 0 END;

    IF v_fee_type NOT IN ('percentage','flat') THEN
        RAISE EXCEPTION USING ERRCODE = '22023',
            MESSAGE = 'Unsupported carrier billing type';
    END IF;

    -- No overlapping draft/issued/paid invoice windows for this carrier.
    -- The locked agency_carriers row serializes competing B2 creators.
    IF EXISTS (
        SELECT 1 FROM public.invoices i
        WHERE i.agency_id = p_agency_id
          AND i.carrier_id = p_carrier_id
          AND i.status <> 'void'
          AND i.period_start <= p_period_end
          AND i.period_end >= p_period_start
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P0001',
            MESSAGE = 'An active invoice already overlaps this billing period';
    END IF;

    IF v_fee_type = 'percentage' THEN
        -- Compute from the database, never from browser-submitted charges.
        -- Load must have a delivered, verified, server-attested POD.
        FOR v_load IN
            SELECT l.id, l.load_number, l.gross_cents
            FROM public.loads l
            WHERE l.agency_id = p_agency_id
              AND l.carrier_id = p_carrier_id
              AND l.delivery_date BETWEEN p_period_start AND p_period_end
              AND dispatchly_private.load_has_verified_pod(
                  l.agency_id, l.carrier_id, l.id
              )
            ORDER BY l.delivery_date, l.id
            FOR SHARE OF l
        LOOP
            -- Fail rather than silently skipping an already billed load.
            IF EXISTS (
                SELECT 1 FROM public.invoice_lines il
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
                RAISE EXCEPTION USING ERRCODE = 'P0001',
                    MESSAGE = 'An eligible load is already present on an active invoice';
            END IF;

            v_load_fee := pg_catalog.round(
                v_load.gross_cents::numeric * v_fee_bps / 10000
            )::bigint;
            v_total_gross := v_total_gross + v_load.gross_cents;
            v_total_fee := v_total_fee + v_load_fee;
            v_load_count := v_load_count + 1;
            v_load_ids := pg_catalog.array_append(v_load_ids, v_load.id);

            IF v_total_gross > v_limit OR v_total_fee > v_limit THEN
                RAISE EXCEPTION USING ERRCODE = '22003',
                    MESSAGE = 'Invoice totals exceed supported range';
            END IF;
        END LOOP;

        IF v_load_count = 0 THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001',
                MESSAGE = 'No delivered loads with trusted verified PODs in this billing period';
        END IF;
    ELSE
        -- Flat weekly billing does not require a load/POD.
        v_total_fee := v_weekly_fee;
    END IF;

    INSERT INTO public.invoices (
        agency_id, carrier_id, period_start, period_end,
        fee_type, fee_bps, weekly_fee_cents,
        total_gross_cents, fee_cents, status
    ) VALUES (
        p_agency_id, p_carrier_id, p_period_start, p_period_end,
        v_fee_type, v_fee_bps, v_weekly_fee,
        v_total_gross::bigint, v_total_fee::bigint, 'draft'
    ) RETURNING id INTO v_invoice_id;

    IF v_fee_type = 'flat' THEN
        INSERT INTO public.invoice_lines (
            agency_id, carrier_id, invoice_id,
            load_id, line_type, description,
            gross_cents, fee_bps, fee_cents
        ) VALUES (
            p_agency_id, p_carrier_id, v_invoice_id,
            NULL, 'weekly_flat', 'Weekly dispatch service fee',
            0, 0, v_weekly_fee
        );
    ELSE
        FOR v_load IN
            SELECT l.id, l.load_number, l.gross_cents
            FROM public.loads l
            WHERE l.agency_id = p_agency_id
              AND l.carrier_id = p_carrier_id
              AND l.id = ANY (v_load_ids)
            ORDER BY l.delivery_date, l.id
            FOR SHARE OF l
        LOOP
            v_load_fee := pg_catalog.round(
                v_load.gross_cents::numeric * v_fee_bps / 10000
            )::bigint;
            INSERT INTO public.invoice_lines (
                agency_id, carrier_id, invoice_id, load_id,
                line_type, description, gross_cents, fee_bps, fee_cents
            ) VALUES (
                p_agency_id, p_carrier_id, v_invoice_id, v_load.id,
                'load_fee', 'Dispatch fee for load ' || v_load.load_number,
                v_load.gross_cents, v_fee_bps, v_load_fee
            );
        END LOOP;
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'id', v_invoice_id,
        'agency_id', p_agency_id,
        'carrier_id', p_carrier_id,
        'period_start', p_period_start,
        'period_end', p_period_end,
        'fee_type', v_fee_type,
        'total_gross_cents', v_total_gross::bigint,
        'fee_cents', v_total_fee::bigint,
        'line_count', CASE WHEN v_fee_type = 'flat' THEN 1 ELSE v_load_count END,
        'status', 'draft'
    );
END;
$func$;

REVOKE ALL ON FUNCTION
    public.dispatchly_create_draft_invoice(uuid,uuid,date,date)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
    public.dispatchly_create_draft_invoice(uuid,uuid,date,date)
TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
