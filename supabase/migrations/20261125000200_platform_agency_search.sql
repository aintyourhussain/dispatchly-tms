BEGIN;

CREATE FUNCTION public.dispatchly_platform_search_agencies(
    p_search text, p_review text, p_after uuid
) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
    search_term text := lower(nullif(btrim(p_search), ''));
BEGIN
    PERFORM dispatchly_private.require_platform_admin();
    IF length(search_term) > 254
       OR p_review NOT IN ('pending', 'approved', 'rejected') THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Invalid agency filters';
    END IF;

    RETURN (
        WITH candidates AS MATERIALIZED (
            SELECT a.id, a.name, a.status, a.created_at, p.review_status,
                   p.subscription_status, p.plan_name, p.monthly_cents,
                   p.access_until, p.revision
            FROM public.agencies a
            JOIN dispatchly_private.platform_agencies p ON p.agency_id = a.id
            WHERE (p_after IS NULL OR a.id > p_after)
              AND (p_review IS NULL OR p.review_status = p_review)
              AND (search_term IS NULL
                   OR strpos(lower(a.name), search_term) > 0
                   OR strpos(a.id::text, search_term) > 0
                   OR EXISTS (
                       SELECT 1 FROM public.agency_members m
                       JOIN auth.users u ON u.id = m.user_id
                       WHERE m.agency_id = a.id AND m.role = 'owner' AND m.status = 'active'
                         AND strpos(lower(u.email), search_term) > 0
                   ))
            ORDER BY a.id LIMIT 51
        ), page AS (
            SELECT c.*,
                dispatchly_private.platform_entitled(c.id) AS entitled,
                (SELECT count(*) FROM public.agency_members m
                 WHERE m.agency_id = c.id AND m.status = 'active') AS member_count,
                (SELECT coalesce(jsonb_agg(u.email ORDER BY u.email),'[]'::jsonb)
                 FROM public.agency_members m JOIN auth.users u ON u.id = m.user_id
                 WHERE m.agency_id = c.id AND m.role = 'owner' AND m.status = 'active') AS owner_emails
            FROM (SELECT * FROM candidates ORDER BY id LIMIT 50) c
        ), platform_access AS (
            SELECT p.review_status, p.subscription_status, p.monthly_cents,
                   a.status = 'active' AND dispatchly_private.platform_entitled(a.id) AS accessible
            FROM public.agencies a
            JOIN dispatchly_private.platform_agencies p ON p.agency_id = a.id
        )
        SELECT jsonb_build_object(
            'rows', (SELECT coalesce(jsonb_agg(to_jsonb(page) ORDER BY page.id), '[]'::jsonb) FROM page),
            'next_cursor', (SELECT id FROM page WHERE (SELECT count(*) FROM candidates) > 50
                            ORDER BY id DESC LIMIT 1),
            'summary', (SELECT jsonb_build_object(
                'agencies', count(*),
                'pending', count(*) FILTER (WHERE review_status = 'pending'),
                'active', count(*) FILTER (WHERE accessible),
                'blocked', count(*) FILTER (WHERE NOT accessible),
                'estimated_mrr_cents', coalesce(sum(monthly_cents)
                    FILTER (WHERE accessible AND subscription_status = 'active'), 0)::text,
                'recorded_receipts_month_cents', (
                    SELECT coalesce(sum(r.amount_cents), 0)::text
                    FROM dispatchly_private.platform_receipts r
                    WHERE r.received_date >= date_trunc('month', now() AT TIME ZONE 'UTC')::date
                      AND r.received_date < (date_trunc('month', now() AT TIME ZONE 'UTC') + interval '1 month')::date
                )
            ) FROM platform_access)
        )
    );
END;
$$;

REVOKE ALL ON FUNCTION public.dispatchly_platform_search_agencies(text, text, uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.dispatchly_platform_search_agencies(text, text, uuid) TO authenticated;

-- Preserve the previous endpoint's response shape and database-level admin check.
CREATE OR REPLACE FUNCTION public.dispatchly_platform_list(p_after uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
    RETURN public.dispatchly_platform_search_agencies(NULL, NULL, p_after) - 'next_cursor';
END;
$$;

NOTIFY pgrst, 'reload schema';
COMMIT;
