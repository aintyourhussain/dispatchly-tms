-- Dispatchly TMS — E5-C3 real recovery audit (READ ONLY).
-- DEVELOPMENT ONLY. Replace the DOC UUID below with one created by the
-- test_task6c3ee_e5c3_live.py runner. Never paste a JWT or secret here.

WITH chosen AS (
  SELECT d.*
  FROM public.documents d
  WHERE d.id = '00000000-0000-4000-8000-000000000000'::uuid
    AND d.kind = 'pod'
)
SELECT
  d.id AS document_id,
  l.status AS load_status,
  l.pod_status AS load_pod_status,
  d.pod_state,
  d.pod_recovery_count,
  d.upload_confirmed_at IS NOT NULL AS upload_finalized,
  d.server_validated_at IS NOT NULL AS server_attested,
  d.attestation_version,
  d.validation_sha256 ~ '^[0-9a-f]{64}$' AS has_sha256,
  (o.id IS NOT NULL) AS storage_object_exists,
  o.metadata->>'size' AS storage_size_bytes,
  o.metadata->>'mimetype' AS storage_mime,
  (SELECT COUNT(*) FROM public.documents other
   WHERE other.agency_id = d.agency_id
     AND other.carrier_id = d.carrier_id
     AND other.load_id = d.load_id
     AND other.kind = 'pod'
     AND other.pod_state IN ('uploaded','verified')) AS active_pods_for_load
FROM chosen d
JOIN public.loads l
  ON l.id = d.load_id
 AND l.agency_id = d.agency_id
 AND l.carrier_id = d.carrier_id
LEFT JOIN storage.objects o
  ON o.bucket_id = d.bucket_id
 AND o.name = d.object_path;

-- See the load's events for this POD. Replace the same UUID here.
SELECT e.event_type, e.actor_id, e.note, e.created_at
FROM public.load_events e
JOIN public.documents d
  ON d.agency_id = e.agency_id
 AND d.carrier_id = e.carrier_id
 AND d.load_id = e.load_id
WHERE d.id = '00000000-0000-4000-8000-000000000000'::uuid
  AND e.event_type IN (
    'pod_upload_reserved',
    'pod_reservation_recovered',
    'pod_uploaded',
    'pod_validated',
    'pod_verified',
    'pod_rejected'
  )
ORDER BY e.created_at;
