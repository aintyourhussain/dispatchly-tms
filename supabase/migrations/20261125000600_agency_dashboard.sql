BEGIN;

-- Caller RLS keeps dispatcher totals restricted to assigned carriers.
CREATE FUNCTION public.dispatchly_agency_dashboard(p_agency_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = '' AS $$
BEGIN
    IF NOT dispatchly_private.has_role(p_agency_id, ARRAY['owner','manager','dispatcher','accountant']) THEN
        RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Dashboard permission denied';
    END IF;
    RETURN jsonb_build_object(
        'active_carriers', (SELECT count(*) FROM public.agency_carriers WHERE agency_id=p_agency_id AND status='active'),
        'active_trucks', (SELECT count(*) FROM public.trucks WHERE agency_id=p_agency_id AND status='active'),
        'active_drivers', (SELECT count(*) FROM public.drivers WHERE agency_id=p_agency_id AND status='active'),
        'active_loads', (SELECT count(*) FROM public.loads WHERE agency_id=p_agency_id AND status IN ('booked','dispatched','picked_up','in_transit')),
        'delivered_loads', (SELECT count(*) FROM public.loads WHERE agency_id=p_agency_id AND status='delivered'),
        'pending_pods', (SELECT count(*) FROM public.loads WHERE agency_id=p_agency_id AND status='delivered' AND pod_status<>'verified'),
        'awaiting_review', (SELECT count(*) FROM public.loads WHERE agency_id=p_agency_id AND status='delivered' AND pod_status='uploaded'),
        'pickups', (SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY pickup_date,id),'[]'::jsonb) FROM (
            SELECT id,load_number,origin,pickup_date FROM public.loads
            WHERE agency_id=p_agency_id AND status IN ('booked','dispatched') AND pickup_date>=CURRENT_DATE
            ORDER BY pickup_date,id LIMIT 5) q),
        'deliveries', (SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY delivery_date,id),'[]'::jsonb) FROM (
            SELECT id,load_number,destination,delivery_date FROM public.loads
            WHERE agency_id=p_agency_id AND status IN ('booked','dispatched','picked_up','in_transit') AND delivery_date>=CURRENT_DATE
            ORDER BY delivery_date,id LIMIT 5) q),
        'activity', (SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY created_at DESC,id DESC),'[]'::jsonb) FROM (
            SELECT e.id,l.load_number,e.event_type,e.new_status,e.created_at
            FROM public.load_events e JOIN public.loads l ON l.id=e.load_id AND l.agency_id=e.agency_id
            WHERE e.agency_id=p_agency_id AND e.event_type IN ('status_changed','assignment_changed','pod_uploaded','pod_verified','pod_rejected')
            ORDER BY e.created_at DESC,e.id DESC LIMIT 6) q)
    );
END;
$$;
REVOKE ALL ON FUNCTION public.dispatchly_agency_dashboard(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.dispatchly_agency_dashboard(uuid) TO authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;
