BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL search_path = pg_catalog, public;

-- The original migration must supply the canonical table and write routines.
-- Abort on structural drift rather than guessing how to change existing routes.
DO $verify$
DECLARE
    expected_columns text[] := ARRAY[
        'id:uuid', 'agency_id:uuid', 'carrier_id:uuid', 'load_id:uuid',
        'sequence_no:smallint', 'stop_type:text', 'facility:text', 'location:text',
        'address:text', 'scheduled_date:date', 'scheduled_time:text',
        'instructions:text', 'status:text', 'pod_status:text', 'created_at:timestamp with time zone'
    ];
    existing_columns text[];
BEGIN
    IF to_regclass('public.load_stops') IS NULL
       OR to_regprocedure('dispatchly_private.replace_load_stops(uuid,uuid,jsonb)') IS NULL
       OR to_regprocedure('public.dispatchly_update_load_with_stops(uuid,uuid,uuid,uuid,text,text,text,date,date,bigint,jsonb)') IS NULL
       OR to_regprocedure('dispatchly_private.carrier_app_load_json(public.loads)') IS NULL THEN
        RAISE EXCEPTION 'The canonical multi-stop migration is incomplete. Review schema diagnostics first.';
    END IF;

    SELECT array_agg(attname || ':' || format_type(atttypid, atttypmod))
    INTO existing_columns
    FROM pg_attribute
    WHERE attrelid = 'public.load_stops'::regclass AND attnum > 0 AND NOT attisdropped;
    IF NOT coalesce(existing_columns @> expected_columns, false) THEN
        RAISE EXCEPTION 'The load_stops column definitions require manual reconciliation.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.load_stops'::regclass AND convalidated AND contype = 'u'
          AND pg_get_constraintdef(oid) = 'UNIQUE (agency_id, load_id, sequence_no)'
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.load_stops'::regclass AND convalidated AND contype = 'f'
          AND confrelid = 'public.loads'::regclass
          AND pg_get_constraintdef(oid) = 'FOREIGN KEY (agency_id, carrier_id, load_id) REFERENCES loads(agency_id, carrier_id, id) ON DELETE CASCADE'
    ) OR NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.load_events'::regclass AND convalidated AND contype = 'f'
          AND confrelid = 'public.load_stops'::regclass
          AND pg_get_constraintdef(oid) = 'FOREIGN KEY (agency_id, carrier_id, load_id, load_stop_id) REFERENCES load_stops(agency_id, carrier_id, load_id, id)'
    ) THEN
        RAISE EXCEPTION 'Stop uniqueness or tenant foreign keys require manual reconciliation.';
    END IF;
END
$verify$;

-- Prevent concurrent legacy inserts or route edits from racing the backfill.
LOCK TABLE public.loads, public.load_stops IN SHARE ROW EXCLUSIVE MODE;

ALTER TABLE public.load_stops ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.load_stops FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.load_stops TO authenticated;

DO $objects$
DECLARE
    current_policy record;
    index_spec record;
    existing_index regclass;
BEGIN
    IF EXISTS (SELECT 1 FROM pg_policy
               WHERE polrelid = 'public.load_stops'::regclass AND polname <> 'load_stops_read') THEN
        RAISE EXCEPTION 'Unexpected stop access policy requires manual reconciliation.';
    END IF;
    SELECT polcmd, polpermissive, polroles, pg_get_expr(polqual, polrelid) AS predicate, polwithcheck
    INTO current_policy
    FROM pg_policy
    WHERE polrelid = 'public.load_stops'::regclass AND polname = 'load_stops_read';
    IF NOT FOUND THEN
        CREATE POLICY load_stops_read ON public.load_stops FOR SELECT TO authenticated
        USING (dispatchly_private.can_access_carrier(agency_id, carrier_id));
    ELSIF current_policy.polcmd <> 'r' OR NOT current_policy.polpermissive
       OR current_policy.polroles IS DISTINCT FROM ARRAY['authenticated'::regrole::oid]
       OR current_policy.predicate IS DISTINCT FROM 'dispatchly_private.can_access_carrier(agency_id, carrier_id)'
       OR current_policy.polwithcheck IS NOT NULL THEN
        RAISE EXCEPTION 'The existing load_stops_read policy requires manual reconciliation.';
    END IF;

    FOR index_spec IN
        SELECT * FROM (VALUES
            ('load_stops_route_idx', 'agency_id, load_id, sequence_no'),
            ('load_stops_carrier_status_idx', 'agency_id, carrier_id, status, scheduled_date')
        ) AS expected(name, columns)
    LOOP
        existing_index := to_regclass('public.' || index_spec.name);
        IF existing_index IS NULL THEN
            EXECUTE format('CREATE INDEX %I ON public.load_stops (%s)', index_spec.name, index_spec.columns);
        ELSIF NOT EXISTS (
            SELECT 1 FROM pg_index WHERE indexrelid = existing_index
              AND indrelid = 'public.load_stops'::regclass AND indisvalid AND indisready
              AND pg_get_indexdef(indexrelid) = format(
                  'CREATE INDEX %I ON public.load_stops USING btree (%s)', index_spec.name, index_spec.columns)
        ) THEN
            RAISE EXCEPTION 'Index % requires manual reconciliation.', index_spec.name;
        END IF;
    END LOOP;
END
$objects$;

-- Backfill only loads with no recorded stops. One-sided and inconsistent routes
-- need the original confirmation to establish their intended stop sequence.
INSERT INTO public.load_stops (
    agency_id, carrier_id, load_id, sequence_no, stop_type,
    location, scheduled_date, status, pod_status
)
SELECT l.agency_id, l.carrier_id, l.id, s.sequence_no, s.stop_type, s.location,
       s.scheduled_date, s.status, s.pod_status
FROM public.loads l
CROSS JOIN LATERAL (VALUES
    (1, 'pickup', l.origin, l.pickup_date,
     CASE WHEN l.status IN ('picked_up', 'in_transit', 'delivered') THEN 'completed' ELSE 'pending' END,
     'not_required'),
    (2, 'delivery', l.destination, l.delivery_date,
     CASE WHEN l.status = 'delivered' THEN 'completed' ELSE 'pending' END,
     l.pod_status)
) AS s(sequence_no, stop_type, location, scheduled_date, status, pod_status)
WHERE NOT EXISTS (
    SELECT 1 FROM public.load_stops existing WHERE (existing.agency_id, existing.load_id) = (l.agency_id, l.id)
);

NOTIFY pgrst, 'reload schema';
COMMIT;
