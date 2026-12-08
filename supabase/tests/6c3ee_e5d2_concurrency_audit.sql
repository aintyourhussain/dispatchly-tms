-- Dispatchly TMS — E5-D2 concurrency acceptance: READ ONLY.
-- Supabase DEVELOPMENT SQL Editor ONLY. Replace ALL six UUID placeholders
-- below with your development agency UUID and three disposable load IDs.
-- This script performs no modifications. Do NOT run in production.

BEGIN TRANSACTION READ ONLY;

WITH targets(mode, agency_id, load_id) AS (
    VALUES
    ('reserve'::text, '00000000-0000-4000-8000-000000000000'::uuid,
                      '11111111-1111-4111-8111-111111111111'::uuid),
    ('recover'::text, '00000000-0000-4000-8000-000000000000'::uuid,
                      '22222222-2222-4222-8222-222222222222'::uuid),
    ('review'::text,  '00000000-0000-4000-8000-000000000000'::uuid,
                      '33333333-3333-4333-8333-333333333333'::uuid)
),
inspect AS (
    SELECT
        t.mode,
        t.load_id,
        l.status AS load_status,
        l.pod_status AS load_pod_status,
        p.document_count,
        p.active_count,
        p.uploaded_count,
        p.verified_count,
        p.rejected_count,
        p.attested_count,
        p.stored_object_count,
        e.reserved_events,
        e.uploaded_events,
        e.validated_events,
        e.verified_events,
        e.rejected_events
    FROM targets t
    LEFT JOIN public.loads l
      ON l.id = t.load_id AND l.agency_id = t.agency_id
    CROSS JOIN LATERAL (
        SELECT
          COUNT(*) AS document_count,
          COUNT(*) FILTER (
            WHERE d.pod_state IN ('uploaded','verified')
               OR (d.pod_state = 'reserved' AND d.reservation_expires_at > now())
          ) AS active_count,
          COUNT(*) FILTER (WHERE d.pod_state = 'uploaded') AS uploaded_count,
          COUNT(*) FILTER (WHERE d.pod_state = 'verified') AS verified_count,
          COUNT(*) FILTER (WHERE d.pod_state = 'rejected') AS rejected_count,
          COUNT(*) FILTER (
            WHERE d.attestation_version = 1
              AND d.server_validated_at IS NOT NULL
              AND d.validation_sha256 ~ '^[0-9a-f]{64}$'
              AND d.upload_confirmed_at IS NOT NULL
          ) AS attested_count,
          COUNT(*) FILTER (
            WHERE EXISTS (
              SELECT 1 FROM storage.objects o
              WHERE o.bucket_id = d.bucket_id AND o.name = d.object_path
            )
          ) AS stored_object_count
        FROM public.documents d
        WHERE d.agency_id = t.agency_id
          AND d.load_id = t.load_id
          AND d.kind = 'pod'
    ) p
    CROSS JOIN LATERAL (
        SELECT
          COUNT(*) FILTER (WHERE e.event_type = 'pod_upload_reserved') AS reserved_events,
          COUNT(*) FILTER (WHERE e.event_type = 'pod_uploaded') AS uploaded_events,
          COUNT(*) FILTER (WHERE e.event_type = 'pod_validated') AS validated_events,
          COUNT(*) FILTER (WHERE e.event_type = 'pod_verified') AS verified_events,
          COUNT(*) FILTER (WHERE e.event_type = 'pod_rejected') AS rejected_events
        FROM public.load_events e
        WHERE e.agency_id = t.agency_id
          AND e.load_id = t.load_id
    ) e
)
SELECT *,
  CASE
    WHEN load_status IS DISTINCT FROM 'delivered'
      OR document_count <> 1
      OR attested_count <> 1
      OR stored_object_count <> 1
      OR reserved_events <> 1
      OR uploaded_events <> 1
      OR validated_events <> 1
      OR verified_events + rejected_events > 1
    THEN 'FAIL — unexpected duplicate, missing document, or audit record'
    WHEN mode IN ('reserve','recover') AND
         active_count = 1 AND uploaded_count = 1 AND
         load_pod_status = 'uploaded' AND
         verified_events = 0 AND rejected_events = 0
    THEN 'PASS'
    WHEN mode = 'review' AND
        (
           (active_count = 1 AND verified_count = 1
             AND load_pod_status = 'verified' AND
             verified_events = 1 AND rejected_events = 0)
           OR
           (active_count = 0 AND rejected_count = 1
             AND load_pod_status = 'pending' AND
             verified_events = 0 AND rejected_events = 1)
        )
    THEN 'PASS'
    ELSE 'FAIL — load/document state or competing review decision mismatch'
  END AS result
FROM inspect
ORDER BY CASE mode WHEN 'reserve' THEN 1 WHEN 'recover' THEN 2 ELSE 3 END;

COMMIT;
