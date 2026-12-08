
-- Dispatchly TMS — Task 6C.3E-D1
-- Secure status transitions and atomic audit
-- DEVELOPMENT PROJECT FIRST

BEGIN;

-- Retain all existing events; new fields are nullable
-- to preserve compatibility with historical rows.
ALTER TABLE public.load_events
    ADD COLUMN IF NOT EXISTS actor_id uuid,
    ADD COLUMN IF NOT EXISTS previous_status text,
    ADD COLUMN IF NOT EXISTS new_status text;

-- Database-level transition guard.
CREATE OR REPLACE FUNCTION
dispatchly_private.enforce_load_status_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_reason text;
BEGIN
    IF NEW.status IS NOT DISTINCT FROM OLD.status THEN
        RETURN NEW;
    END IF;

    v_reason := NULLIF(
        btrim(
            coalesce(
                pg_catalog.current_setting(
                    'dispatchly.workflow_reason', true
                ), ''
            )
        ), ''
    );

    -- Prevent changing tenant/carrier identity together
    -- with a status change.
    IF NEW.agency_id IS DISTINCT FROM OLD.agency_id
       OR NEW.carrier_id IS DISTINCT FROM OLD.carrier_id
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Load ownership cannot change';
    END IF;

    IF auth.uid() IS NULL
       OR NOT COALESCE(
           dispatchly_private.has_role(
               OLD.agency_id,
               ARRAY[
                   'owner', 'manager', 'dispatcher'
               ]::text[]
           ), false
       )
       OR NOT COALESCE(
           dispatchly_private.can_access_carrier(
               OLD.agency_id, OLD.carrier_id
           ), false
       )
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Status change permission denied';
    END IF;

    -- Only explicitly approved transitions are allowed.
    IF NOT (
        (OLD.status = 'booked'
            AND NEW.status = 'dispatched')
        OR
        (OLD.status = 'dispatched'
            AND NEW.status = 'picked_up')
        OR
        (OLD.status = 'picked_up'
            AND NEW.status IN ('in_transit', 'delivered'))
        OR
        (OLD.status = 'in_transit'
            AND NEW.status = 'delivered')
        OR
        (
            OLD.status IN ('booked', 'dispatched')
            AND NEW.status = 'cancelled'
        )
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Invalid load status transition';
    END IF;

    IF NEW.status = 'cancelled' THEN
        IF NOT COALESCE(
            dispatchly_private.has_role(
                OLD.agency_id,
                ARRAY['owner', 'manager']::text[]
            ), false
        ) THEN
            RAISE EXCEPTION USING
                ERRCODE = '42501',
                MESSAGE = 'Only Owner or Manager can cancel';
        END IF;

        IF v_reason IS NULL OR length(v_reason) < 5 THEN
            RAISE EXCEPTION USING
                ERRCODE = '22023',
                MESSAGE = 'Cancellation reason required';
        END IF;
    END IF;

    -- An invoiced load must not change status.
    -- This deliberately matches the conservative
    -- restrictions in the existing load RPCs.
    IF EXISTS (
        SELECT 1
        FROM public.invoice_lines il
        WHERE il.agency_id = OLD.agency_id
          AND il.carrier_id = OLD.carrier_id
          AND il.load_id = OLD.id
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Invoiced load cannot change status';
    END IF;

    -- Dispatch requires an assigned active truck,
    -- active driver, and active carrier relationship.
    IF NEW.status = 'dispatched' THEN
        IF OLD.truck_id IS NULL OR OLD.driver_id IS NULL
           OR NOT EXISTS (
               SELECT 1 FROM public.trucks t
               WHERE t.id = OLD.truck_id
                 AND t.agency_id = OLD.agency_id
                 AND t.carrier_id = OLD.carrier_id
                 AND t.status = 'active'
           )
           OR NOT EXISTS (
               SELECT 1 FROM public.drivers d
               WHERE d.id = OLD.driver_id
                 AND d.agency_id = OLD.agency_id
                 AND d.carrier_id = OLD.carrier_id
                 AND d.status = 'active'
           )
           OR NOT EXISTS (
               SELECT 1 FROM public.agency_carriers ac
               WHERE ac.agency_id = OLD.agency_id
                 AND ac.carrier_id = OLD.carrier_id
                 AND ac.status = 'active'
           )
        THEN
            RAISE EXCEPTION USING
                ERRCODE = 'P0001',
                MESSAGE = 'Active assigned resources required';
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

-- Every successful status change records its own event.
CREATE OR REPLACE FUNCTION
dispatchly_private.audit_load_status_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    INSERT INTO public.load_events (
        agency_id,
        carrier_id,
        load_id,
        event_type,
        note,
        actor_id,
        previous_status,
        new_status
    )
    VALUES (
        NEW.agency_id,
        NEW.carrier_id,
        NEW.id,
        'status_changed',
        coalesce(
            nullif(
                btrim(
                    pg_catalog.current_setting(
                        'dispatchly.workflow_reason', true
                    )
                ), ''
            ), ''
        ),
        auth.uid(),
        OLD.status,
        NEW.status
    );

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS
    loads_6c3ed_enforce_status
ON public.loads;

CREATE TRIGGER loads_6c3ed_enforce_status
BEFORE UPDATE OF status ON public.loads
FOR EACH ROW
EXECUTE FUNCTION
    dispatchly_private.enforce_load_status_change();

DROP TRIGGER IF EXISTS
    loads_6c3ed_audit_status
ON public.loads;

CREATE TRIGGER loads_6c3ed_audit_status
AFTER UPDATE OF status ON public.loads
FOR EACH ROW
WHEN (OLD.status IS DISTINCT FROM NEW.status)
EXECUTE FUNCTION
    dispatchly_private.audit_load_status_change();

-- Public RPC with optimistic concurrency checking.
CREATE OR REPLACE FUNCTION
public.dispatchly_transition_load(
    p_agency_id uuid,
    p_load_id uuid,
    p_expected_status text,
    p_next_status text,
    p_reason text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_current_status text;
    v_carrier_id uuid;
    v_reason text;
BEGIN
    IF auth.uid() IS NULL
       OR NOT COALESCE(
           dispatchly_private.has_role(
               p_agency_id,
               ARRAY[
                   'owner', 'manager', 'dispatcher'
               ]::text[]
           ), false
       )
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Status change permission denied';
    END IF;

    IF p_load_id IS NULL
       OR p_expected_status IS NULL
       OR p_next_status IS NULL
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Missing transition fields';
    END IF;

    v_reason := NULLIF(btrim(p_reason), '');

    IF length(coalesce(v_reason, '')) > 500 THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Reason exceeds 500 characters';
    END IF;

    SELECT l.status, l.carrier_id
    INTO v_current_status, v_carrier_id
    FROM public.loads l
    WHERE l.id = p_load_id
      AND l.agency_id = p_agency_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Load not found in selected agency';
    END IF;

    IF NOT COALESCE(
        dispatchly_private.can_access_carrier(
            p_agency_id, v_carrier_id
        ), false
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Carrier access denied';
    END IF;

    IF v_current_status <> p_expected_status THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Load status changed; refresh first';
    END IF;

    IF p_next_status = v_current_status THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Load already has this status';
    END IF;

    -- Transaction-local reason consumed by audit trigger.
    PERFORM pg_catalog.set_config(
        'dispatchly.workflow_reason',
        coalesce(v_reason, ''),
        true
    );

    UPDATE public.loads
    SET status = p_next_status
    WHERE id = p_load_id
      AND agency_id = p_agency_id;

    RETURN p_load_id;
END;
$$;

-- Only the authenticated role may attempt the RPC.
-- The function and triggers still perform role checks.
REVOKE ALL ON FUNCTION
    public.dispatchly_transition_load(
        uuid, uuid, text, text, text
    )
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_transition_load(
        uuid, uuid, text, text, text
    )
TO authenticated;

REVOKE ALL ON FUNCTION
    dispatchly_private.enforce_load_status_change()
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION
    dispatchly_private.audit_load_status_change()
FROM PUBLIC, anon, authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
