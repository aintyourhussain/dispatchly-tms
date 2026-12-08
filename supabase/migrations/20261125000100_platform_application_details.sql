BEGIN;

CREATE OR REPLACE FUNCTION public.dispatchly_platform_history(p_agency_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 PERFORM dispatchly_private.require_platform_admin();
 RETURN jsonb_build_object(
  'applicants', (SELECT coalesce(jsonb_agg(jsonb_build_object(
      'name', left(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), 100),
      'company', left(nullif(btrim(u.raw_user_meta_data->>'company_name'), ''), 120),
      'job_title', left(nullif(btrim(u.raw_user_meta_data->>'job_title'), ''), 80)
    ) ORDER BY m.user_id), '[]'::jsonb)
    FROM public.agency_members m JOIN auth.users u ON u.id = m.user_id
    WHERE m.agency_id = p_agency_id AND m.role = 'owner' AND m.status = 'active'
      AND u.email_confirmed_at IS NOT NULL),
  'receipts', (SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.received_date DESC, r.id), '[]'::jsonb)
    FROM (SELECT id, reference, amount_cents, received_date, recorded_by
          FROM dispatchly_private.platform_receipts
          WHERE agency_id = p_agency_id ORDER BY received_date DESC, id LIMIT 100) r),
  'events', (SELECT coalesce(jsonb_agg(to_jsonb(q) - 'id' ORDER BY q.created_at DESC, q.id DESC), '[]'::jsonb)
    FROM (SELECT action, reason, actor_id, created_at, before_state, after_state, id
          FROM dispatchly_private.platform_events
          WHERE agency_id = p_agency_id ORDER BY created_at DESC, id DESC LIMIT 100) q)
 );
END;
$$;

NOTIFY pgrst, 'reload schema';
COMMIT;
