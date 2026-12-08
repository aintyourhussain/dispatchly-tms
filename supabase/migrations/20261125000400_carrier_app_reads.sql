BEGIN;

-- Keep mobile reads behind narrow RPCs. Employee RLS and grants stay unchanged.
CREATE INDEX carrier_app_load_page_idx
    ON public.loads (agency_id, carrier_id, created_at DESC, id DESC);
CREATE INDEX carrier_app_invoice_page_idx
    ON public.invoices (agency_id, carrier_id, issued_date DESC NULLS LAST, id DESC);
CREATE INDEX carrier_app_event_page_idx
    ON public.load_events (agency_id, carrier_id, created_at DESC, id DESC);
CREATE INDEX carrier_app_payment_page_idx
    ON dispatchly_private.b6_payments (invoice_id, recorded_at DESC, id DESC);

-- Existing creation dates provide the creation timeline. Capture future assignments
-- when the dispatcher changes the saved truck/driver pair.
CREATE FUNCTION dispatchly_private.carrier_app_audit_assignment()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    INSERT INTO public.load_events (agency_id, carrier_id, load_id, event_type, note, actor_id)
    VALUES (NEW.agency_id, NEW.carrier_id, NEW.id, 'assignment_changed', 'Load resources changed', auth.uid());
    RETURN NEW;
END;
$$;

CREATE TRIGGER carrier_app_audit_assignment
AFTER UPDATE OF truck_id, driver_id ON public.loads
FOR EACH ROW
WHEN (OLD.truck_id IS DISTINCT FROM NEW.truck_id OR OLD.driver_id IS DISTINCT FROM NEW.driver_id)
EXECUTE FUNCTION dispatchly_private.carrier_app_audit_assignment();

-- Official legacy numbers remain visible. A draft void has no official number.
CREATE FUNCTION dispatchly_private.carrier_app_official_invoice(i public.invoices)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT i.status IN ('issued', 'paid', 'void')
       AND nullif(btrim(i.invoice_number), '') IS NOT NULL
$$;

CREATE FUNCTION dispatchly_private.carrier_app_invoice_json(i public.invoices)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT jsonb_build_object(
        'id', i.id, 'agency_id', i.agency_id, 'carrier_id', i.carrier_id,
        'invoice_number', i.invoice_number, 'status', i.status,
        'payment_status', CASE
            WHEN i.status = 'void' THEN 'void'
            WHEN i.status = 'paid' THEN 'paid'
            WHEN i.recorded_payment_cents IS NULL THEN 'unknown'
            WHEN i.recorded_payment_cents > 0 THEN 'partially_paid'
            ELSE 'unpaid'
        END,
        'period_start', i.period_start, 'period_end', i.period_end,
        'issued_date', i.issued_date, 'issued_at', i.issued_at,
        'paid_date', i.paid_date, 'currency', 'USD',
        'fee_type', i.fee_type, 'fee_bps', i.fee_bps, 'weekly_fee_cents', i.weekly_fee_cents,
        'total_gross_cents', i.total_gross_cents, 'fee_cents', i.fee_cents,
        'recorded_payment_cents', i.recorded_payment_cents,
        'outstanding_cents', CASE WHEN i.status = 'void' THEN 0
            ELSE i.fee_cents - i.recorded_payment_cents END
    )
$$;

CREATE FUNCTION dispatchly_private.carrier_app_load_json(l public.loads)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = '' AS $$
    SELECT jsonb_build_object(
        'id', l.id, 'agency_id', l.agency_id, 'carrier_id', l.carrier_id,
        'load_number', l.load_number, 'origin', l.origin, 'destination', l.destination,
        'pickup_date', l.pickup_date, 'delivery_date', l.delivery_date, 'gross_cents', l.gross_cents,
        'status', l.status, 'pod_status', l.pod_status, 'created_at', l.created_at,
        'broker', jsonb_build_object('id', b.id, 'name', b.name, 'mc', b.mc, 'email', b.email, 'phone', b.phone),
        'truck', CASE WHEN t.id IS NOT NULL THEN jsonb_build_object(
            'id', t.id, 'unit_number', t.unit_number, 'equipment', t.equipment, 'status', t.status) END,
        'driver', CASE WHEN d.id IS NOT NULL THEN jsonb_build_object(
            'id', d.id, 'name', d.name, 'phone', d.phone, 'status', d.status) END
    )
    FROM public.brokers b
    LEFT JOIN public.trucks t ON (t.id, t.agency_id, t.carrier_id) = (l.truck_id, l.agency_id, l.carrier_id)
    LEFT JOIN public.drivers d ON (d.id, d.agency_id, d.carrier_id) = (l.driver_id, l.agency_id, l.carrier_id)
    WHERE b.id = l.broker_id AND b.agency_id = l.agency_id
$$;

CREATE FUNCTION dispatchly_private.carrier_app_check_page(p_limit integer, p_offset integer)
RETURNS void LANGUAGE plpgsql IMMUTABLE SET search_path = '' AS $$
BEGIN
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
        OR p_offset IS NULL OR p_offset NOT BETWEEN 0 AND 2147483547 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid carrier app pagination';
    END IF;
END;
$$;

CREATE FUNCTION dispatchly_private.carrier_app_page(p_rows jsonb, p_limit integer, p_offset integer)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
    SELECT jsonb_build_object(
        'items', CASE WHEN jsonb_array_length(p_rows) > p_limit THEN p_rows - p_limit ELSE p_rows END,
        'next_offset', CASE WHEN jsonb_array_length(p_rows) > p_limit AND p_offset + p_limit <= 2147483547
            THEN p_offset + p_limit END
    )
$$;

CREATE FUNCTION public.dispatchly_carrier_app_dashboard(p_agency_id uuid, p_carrier_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    PERFORM dispatchly_private.require_carrier_app_access(p_agency_id, p_carrier_id);
    RETURN (
        WITH load_totals AS (
            SELECT count(*) AS total_loads,
                count(*) FILTER (WHERE status IN ('booked', 'dispatched', 'picked_up', 'in_transit')) AS active_loads,
                count(*) FILTER (WHERE status = 'delivered') AS delivered_loads,
                count(*) FILTER (WHERE status = 'delivered' AND pod_status <> 'verified') AS pending_pods,
                count(*) FILTER (WHERE status = 'delivered' AND pod_status = 'uploaded') AS awaiting_pod_review,
                count(*) FILTER (WHERE status = 'delivered' AND pod_status = 'verified') AS verified_pods,
                coalesce(sum(gross_cents) FILTER (WHERE status = 'delivered'), 0)::text AS delivered_gross_cents
            FROM public.loads WHERE agency_id = p_agency_id AND carrier_id = p_carrier_id
        ), invoice_totals AS (
            SELECT coalesce(sum(fee_cents), 0)::text AS dispatch_fee_cents,
                coalesce(sum(recorded_payment_cents), 0)::text AS recorded_payment_cents,
                coalesce(sum(fee_cents - recorded_payment_cents), 0)::text AS outstanding_cents,
                count(*) FILTER (WHERE recorded_payment_cents IS NULL) AS unknown_invoice_balances
            FROM public.invoices i
            WHERE i.agency_id = p_agency_id AND i.carrier_id = p_carrier_id
                AND i.status IN ('issued', 'paid') AND dispatchly_private.carrier_app_official_invoice(i)
        )
        SELECT to_jsonb(l) || to_jsonb(i) || jsonb_build_object(
            'currency', 'USD',
            'total_trucks', (SELECT count(*) FROM public.trucks t WHERE t.agency_id = p_agency_id AND t.carrier_id = p_carrier_id),
            'total_drivers', (SELECT count(*) FROM public.drivers d WHERE d.agency_id = p_agency_id AND d.carrier_id = p_carrier_id)
        ) FROM load_totals l CROSS JOIN invoice_totals i
    );
END;
$$;

CREATE FUNCTION public.dispatchly_carrier_app_list(
    p_agency_id uuid, p_carrier_id uuid, p_collection text, p_limit integer, p_offset integer,
    p_status text, p_truck_id uuid, p_driver_id uuid
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE rows_json jsonb;
BEGIN
    PERFORM dispatchly_private.require_carrier_app_access(p_agency_id, p_carrier_id);
    PERFORM dispatchly_private.carrier_app_check_page(p_limit, p_offset);
    IF p_collection IS DISTINCT FROM 'loads' AND (p_truck_id IS NOT NULL OR p_driver_id IS NOT NULL) THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Assignments are filters for load lists';
    END IF;
    CASE p_collection
        WHEN 'loads' THEN
            IF p_status IS NOT NULL AND p_status NOT IN ('booked', 'dispatched', 'picked_up', 'in_transit', 'delivered', 'cancelled') THEN
                RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid load status';
            END IF;
            SELECT jsonb_agg(dispatchly_private.carrier_app_load_json(q.saved_load) ORDER BY q.created_at DESC, q.id DESC)
            INTO rows_json FROM (
                SELECT l AS saved_load, l.created_at, l.id FROM public.loads l
                WHERE l.agency_id = p_agency_id AND l.carrier_id = p_carrier_id
                  AND (p_status IS NULL OR l.status = p_status)
                  AND (p_truck_id IS NULL OR l.truck_id = p_truck_id)
                  AND (p_driver_id IS NULL OR l.driver_id = p_driver_id)
                ORDER BY l.created_at DESC, l.id DESC LIMIT (p_limit + 1) OFFSET p_offset
            ) q;
        WHEN 'fleet' THEN
            IF p_status IS NOT NULL AND p_status NOT IN ('active', 'inactive') THEN
                RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid truck status';
            END IF;
            SELECT jsonb_agg(jsonb_build_object(
                'id', t.id, 'agency_id', t.agency_id, 'carrier_id', t.carrier_id,
                'unit_number', t.unit_number, 'equipment', t.equipment, 'status', t.status,
                'availability', CASE WHEN t.status = 'inactive' THEN 'inactive'
                    WHEN a.id IS NOT NULL THEN 'assigned' ELSE 'available' END,
                'current_assignment', CASE WHEN a.id IS NOT NULL THEN jsonb_build_object(
                    'load_id', a.id, 'load_number', a.load_number, 'status', a.status,
                    'pickup_date', a.pickup_date, 'delivery_date', a.delivery_date,
                    'driver', CASE WHEN d.id IS NOT NULL THEN jsonb_build_object('id', d.id, 'name', d.name) END
                ) END
            ) ORDER BY t.unit_number, t.id)
            INTO rows_json FROM (
                SELECT * FROM public.trucks r WHERE r.agency_id = p_agency_id AND r.carrier_id = p_carrier_id
                AND (p_status IS NULL OR r.status = p_status)
                ORDER BY r.unit_number, r.id LIMIT (p_limit + 1) OFFSET p_offset
            ) t
            LEFT JOIN LATERAL (
                SELECT l.id, l.load_number, l.status, l.pickup_date, l.delivery_date, l.driver_id
                FROM public.loads l
                WHERE l.agency_id = t.agency_id AND l.carrier_id = t.carrier_id AND l.truck_id = t.id
                  AND l.status IN ('booked', 'dispatched', 'picked_up', 'in_transit')
                ORDER BY (l.status = 'booked'), l.pickup_date, l.id LIMIT 1
            ) a ON true
            LEFT JOIN public.drivers d ON (d.id, d.agency_id, d.carrier_id) = (a.driver_id, t.agency_id, t.carrier_id);
        WHEN 'drivers' THEN
            IF p_status IS NOT NULL AND p_status NOT IN ('active', 'inactive') THEN
                RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid driver status';
            END IF;
            SELECT jsonb_agg(jsonb_build_object(
                'id', d.id, 'agency_id', d.agency_id, 'carrier_id', d.carrier_id,
                'name', d.name, 'phone', d.phone, 'status', d.status,
                'availability', CASE WHEN d.status = 'inactive' THEN 'inactive'
                    WHEN a.id IS NOT NULL THEN 'assigned' ELSE 'available' END,
                'current_assignment', CASE WHEN a.id IS NOT NULL THEN jsonb_build_object(
                    'load_id', a.id, 'load_number', a.load_number, 'status', a.status,
                    'pickup_date', a.pickup_date, 'delivery_date', a.delivery_date,
                    'truck', CASE WHEN t.id IS NOT NULL THEN jsonb_build_object('id', t.id, 'unit_number', t.unit_number) END
                ) END
            ) ORDER BY d.name, d.id)
            INTO rows_json FROM (
                SELECT * FROM public.drivers r WHERE r.agency_id = p_agency_id AND r.carrier_id = p_carrier_id
                AND (p_status IS NULL OR r.status = p_status)
                ORDER BY r.name, r.id LIMIT (p_limit + 1) OFFSET p_offset
            ) d
            LEFT JOIN LATERAL (
                SELECT l.id, l.load_number, l.status, l.pickup_date, l.delivery_date, l.truck_id
                FROM public.loads l
                WHERE l.agency_id = d.agency_id AND l.carrier_id = d.carrier_id AND l.driver_id = d.id
                  AND l.status IN ('booked', 'dispatched', 'picked_up', 'in_transit')
                ORDER BY (l.status = 'booked'), l.pickup_date, l.id LIMIT 1
            ) a ON true
            LEFT JOIN public.trucks t ON (t.id, t.agency_id, t.carrier_id) = (a.truck_id, d.agency_id, d.carrier_id);
        WHEN 'invoices' THEN
            IF p_status IS NOT NULL AND p_status NOT IN ('issued', 'paid', 'void') THEN
                RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid invoice status';
            END IF;
            SELECT jsonb_agg(dispatchly_private.carrier_app_invoice_json(q.saved_invoice) ORDER BY q.issued_date DESC NULLS LAST, q.id DESC)
            INTO rows_json FROM (
                SELECT i AS saved_invoice, i.issued_date, i.id FROM public.invoices i
                WHERE i.agency_id = p_agency_id AND i.carrier_id = p_carrier_id
                  AND dispatchly_private.carrier_app_official_invoice(i)
                  AND (p_status IS NULL OR i.status = p_status)
                ORDER BY i.issued_date DESC NULLS LAST, i.id DESC LIMIT (p_limit + 1) OFFSET p_offset
            ) q;
        ELSE
            RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid carrier app collection';
    END CASE;
    RETURN dispatchly_private.carrier_app_page(coalesce(rows_json, '[]'::jsonb), p_limit, p_offset);
END;
$$;

CREATE FUNCTION public.dispatchly_carrier_app_load(p_agency_id uuid, p_carrier_id uuid, p_load_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE result jsonb;
BEGIN
    PERFORM dispatchly_private.require_carrier_app_access(p_agency_id, p_carrier_id);
    SELECT dispatchly_private.carrier_app_load_json(l) INTO result
    FROM public.loads l WHERE l.agency_id = p_agency_id AND l.carrier_id = p_carrier_id AND l.id = p_load_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Load not found';
    END IF;
    RETURN result;
END;
$$;

-- Use the saved invoice snapshot and saved lines, never today's carrier price.
CREATE FUNCTION public.dispatchly_carrier_app_invoice(p_agency_id uuid, p_carrier_id uuid, p_invoice_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE result jsonb;
BEGIN
    PERFORM dispatchly_private.require_carrier_app_access(p_agency_id, p_carrier_id);
    SELECT jsonb_build_object(
        'invoice', dispatchly_private.carrier_app_invoice_json(i),
        'agency_name', a.name, 'carrier_name', c.legal_name, 'currency', 'USD',
        'lines', (SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY q.id), '[]'::jsonb) FROM (
            SELECT il.id, il.agency_id, il.carrier_id, il.invoice_id, il.load_id, il.line_type,
                il.description, il.gross_cents, il.fee_bps, il.fee_cents, il.voided_at
            FROM public.invoice_lines il
            WHERE (il.invoice_id, il.agency_id, il.carrier_id) = (i.id, i.agency_id, i.carrier_id)
            ORDER BY il.id LIMIT 1001
        ) q)
    ) INTO result
    FROM public.invoices i JOIN public.agencies a ON a.id = i.agency_id
    JOIN public.carriers c ON c.id = i.carrier_id
    WHERE i.agency_id = p_agency_id AND i.carrier_id = p_carrier_id AND i.id = p_invoice_id
        AND dispatchly_private.carrier_app_official_invoice(i);
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Invoice not found';
    END IF;
    RETURN result;
END;
$$;

CREATE FUNCTION public.dispatchly_carrier_app_payments(
    p_agency_id uuid, p_carrier_id uuid, p_invoice_id uuid, p_limit integer, p_offset integer
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE rows_json jsonb;
BEGIN
    PERFORM dispatchly_private.require_carrier_app_access(p_agency_id, p_carrier_id);
    PERFORM dispatchly_private.carrier_app_check_page(p_limit, p_offset);
    IF NOT EXISTS (
        SELECT 1 FROM public.invoices i WHERE i.agency_id = p_agency_id AND i.carrier_id = p_carrier_id
            AND i.id = p_invoice_id AND dispatchly_private.carrier_app_official_invoice(i)
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Invoice not found';
    END IF;
    SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY q.recorded_at DESC, q.id DESC), '[]'::jsonb)
    INTO rows_json FROM (
        SELECT p.id, p.invoice_id, p.agency_id, p.carrier_id, p.amount_cents, p.method, p.received_date, p.recorded_at
        FROM dispatchly_private.b6_payments p
        WHERE p.agency_id = p_agency_id AND p.carrier_id = p_carrier_id AND p.invoice_id = p_invoice_id
        ORDER BY p.recorded_at DESC, p.id DESC LIMIT (p_limit + 1) OFFSET p_offset
    ) q;
    RETURN dispatchly_private.carrier_app_page(rows_json, p_limit, p_offset);
END;
$$;

CREATE FUNCTION public.dispatchly_carrier_app_activity(
    p_agency_id uuid, p_carrier_id uuid, p_load_id uuid, p_limit integer, p_offset integer
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE rows_json jsonb;
BEGIN
    PERFORM dispatchly_private.require_carrier_app_access(p_agency_id, p_carrier_id);
    PERFORM dispatchly_private.carrier_app_check_page(p_limit, p_offset);
    IF p_load_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.loads l WHERE (l.agency_id, l.carrier_id, l.id) = (p_agency_id, p_carrier_id, p_load_id)
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Load not found';
    END IF;
    -- Only customer-facing event kinds and fields are selected. Staff identity,
    -- internal notes, payment references, and security events remain private.
    WITH selected_loads AS (
        SELECT l.id, l.load_number, l.created_at FROM public.loads l
        WHERE l.agency_id = p_agency_id AND l.carrier_id = p_carrier_id
            AND (p_load_id IS NULL OR l.id = p_load_id)
    ), selected_invoices AS (
        SELECT i.id, i.invoice_number, coalesce(i.issued_at, i.issued_date::timestamp AT TIME ZONE 'UTC') AS issued_at
        FROM public.invoices i
        WHERE p_load_id IS NULL AND i.agency_id = p_agency_id AND i.carrier_id = p_carrier_id
            AND dispatchly_private.carrier_app_official_invoice(i)
    ), events(id, event_type, occurred_at, load_id, load_number, invoice_id, invoice_number, previous_status, new_status, amount_cents) AS (
        SELECT l.id, 'load_created'::text, l.created_at, l.id, l.load_number,
            NULL::uuid, NULL::text, NULL::text, NULL::text, NULL::bigint
        FROM selected_loads l
        UNION ALL
        SELECT e.id, CASE WHEN e.event_type = 'assignment_changed' THEN 'load_assigned' ELSE e.event_type END,
            e.created_at, l.id, l.load_number, NULL, NULL, e.previous_status, e.new_status, NULL
        FROM selected_loads l JOIN public.load_events e ON e.load_id = l.id
        WHERE e.agency_id = p_agency_id AND e.carrier_id = p_carrier_id
          -- Attestation records both pod_uploaded and a separate internal validation event.
          AND e.event_type IN ('assignment_changed', 'status_changed', 'pod_uploaded', 'pod_verified', 'pod_rejected')
        UNION ALL
        SELECT i.id, 'invoice_issued', i.issued_at, NULL, NULL, i.id, i.invoice_number, NULL, NULL, NULL
        FROM selected_invoices i WHERE i.issued_at IS NOT NULL
        UNION ALL
        SELECT p.id, 'payment_recorded', p.recorded_at, NULL, NULL, i.id, i.invoice_number, NULL, NULL, p.amount_cents
        FROM selected_invoices i JOIN dispatchly_private.b6_payments p ON p.invoice_id = i.id
        WHERE p.agency_id = p_agency_id AND p.carrier_id = p_carrier_id
        UNION ALL
        SELECT e.invoice_id, 'invoice_voided', e.voided_at, NULL, NULL, i.id, i.invoice_number, NULL, NULL, NULL
        FROM selected_invoices i JOIN dispatchly_private.b6_void_events e ON e.invoice_id = i.id
        WHERE e.agency_id = p_agency_id AND e.carrier_id = p_carrier_id AND e.previous_status = 'issued'
    )
    SELECT coalesce(jsonb_agg(to_jsonb(q) || jsonb_build_object('agency_id', p_agency_id, 'carrier_id', p_carrier_id)
        ORDER BY q.occurred_at DESC, q.event_type, q.id DESC), '[]'::jsonb)
    INTO rows_json FROM (
        SELECT * FROM events ORDER BY occurred_at DESC, event_type, id DESC LIMIT (p_limit + 1) OFFSET p_offset
    ) q;
    RETURN dispatchly_private.carrier_app_page(rows_json, p_limit, p_offset);
END;
$$;

REVOKE ALL ON FUNCTION
    dispatchly_private.carrier_app_audit_assignment(),
    dispatchly_private.carrier_app_official_invoice(public.invoices),
    dispatchly_private.carrier_app_invoice_json(public.invoices),
    dispatchly_private.carrier_app_load_json(public.loads),
    dispatchly_private.carrier_app_check_page(integer, integer),
    dispatchly_private.carrier_app_page(jsonb, integer, integer)
FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION
    public.dispatchly_carrier_app_dashboard(uuid, uuid),
    public.dispatchly_carrier_app_list(uuid, uuid, text, integer, integer, text, uuid, uuid),
    public.dispatchly_carrier_app_load(uuid, uuid, uuid),
    public.dispatchly_carrier_app_invoice(uuid, uuid, uuid),
    public.dispatchly_carrier_app_payments(uuid, uuid, uuid, integer, integer),
    public.dispatchly_carrier_app_activity(uuid, uuid, uuid, integer, integer)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION
    public.dispatchly_carrier_app_dashboard(uuid, uuid),
    public.dispatchly_carrier_app_list(uuid, uuid, text, integer, integer, text, uuid, uuid),
    public.dispatchly_carrier_app_load(uuid, uuid, uuid),
    public.dispatchly_carrier_app_invoice(uuid, uuid, uuid),
    public.dispatchly_carrier_app_payments(uuid, uuid, uuid, integer, integer),
    public.dispatchly_carrier_app_activity(uuid, uuid, uuid, integer, integer)
TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
