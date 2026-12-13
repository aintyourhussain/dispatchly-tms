BEGIN;

CREATE FUNCTION public.dispatchly_operations_report(
    p_agency_id uuid, p_start date, p_end date, p_carrier_id uuid
) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = ''
AS $$
DECLARE
    result jsonb;
    bucket_size integer;
BEGIN
    IF NOT coalesce(dispatchly_private.has_role(p_agency_id, ARRAY['owner','manager','accountant']), false) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Finance role required';
    END IF;
    IF p_start IS NULL OR p_end IS NULL OR p_end < p_start OR p_end - p_start > 365 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Choose a report period of up to 366 days';
    END IF;
    bucket_size := CASE WHEN p_end - p_start < 14 THEN 1 ELSE 7 END;

    WITH cohort AS (
        SELECT carrier_id, delivery_date, status, pod_status, gross_cents
        FROM public.loads
        WHERE agency_id = p_agency_id AND delivery_date BETWEEN p_start AND p_end
          AND (p_carrier_id IS NULL OR carrier_id = p_carrier_id)
    ), buckets AS (
        SELECT (delivery_date - p_start) / bucket_size AS bucket,
               count(*) FILTER (WHERE status = 'delivered') AS delivered,
               sum(gross_cents) FILTER (WHERE status = 'delivered') AS freight_cents
        FROM cohort GROUP BY 1
    ), series AS (
        SELECT p_start + (n * bucket_size) AS start,
               least(p_end, p_start + ((n + 1) * bucket_size) - 1) AS "end",
               coalesce(b.delivered, 0) AS delivered,
               coalesce(b.freight_cents, 0)::text AS freight_cents
        FROM generate_series(0, (p_end - p_start) / bucket_size) AS s(n)
        LEFT JOIN buckets b ON b.bucket = s.n
    ), by_carrier AS (
        SELECT l.carrier_id, c.legal_name AS carrier_name, count(*) AS total,
               count(*) FILTER (WHERE l.status = 'delivered') AS delivered,
               count(*) FILTER (WHERE l.status = 'delivered' AND l.pod_status = 'verified') AS pod_verified,
               coalesce(sum(l.gross_cents) FILTER (WHERE l.status = 'delivered'), 0)::text AS freight_cents
        FROM cohort l JOIN public.carriers c ON c.id = l.carrier_id
        GROUP BY l.carrier_id, c.legal_name
    ), carriers AS (
        SELECT c.id, c.legal_name AS name
        FROM public.agency_carriers a JOIN public.carriers c ON c.id = a.carrier_id
        WHERE a.agency_id = p_agency_id
    )
    SELECT jsonb_build_object(
        'start', p_start, 'end', p_end, 'carrier_id', p_carrier_id,
        'buckets', (SELECT coalesce(jsonb_agg(to_jsonb(s) ORDER BY s.start), '[]'::jsonb) FROM series s),
        'rows', (SELECT coalesce(jsonb_agg(to_jsonb(b) ORDER BY b.carrier_name, b.carrier_id), '[]'::jsonb) FROM by_carrier b),
        'carriers', (SELECT coalesce(jsonb_agg(to_jsonb(c) ORDER BY c.name, c.id), '[]'::jsonb) FROM carriers c)
    ) INTO result;
    RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION public.dispatchly_operations_report(uuid,date,date,uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.dispatchly_operations_report(uuid,date,date,uuid) TO authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;
