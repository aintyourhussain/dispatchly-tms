-- Dispatchly TMS — Task 6C.3E-E5-E FINAL DEVELOPMENT SNAPSHOT
-- READ-ONLY; run only in the Supabase DEVELOPMENT SQL Editor.
-- Complements (does not replace) the E5-D4A structural security audit.
-- No inserts, updates, deletes, RPC invocations, grants, or Vault secret reads.

BEGIN TRANSACTION READ ONLY;

DO $audit$
DECLARE
    v_count bigint;
    v_legacy bigint;
    v_abandoned bigint;
BEGIN
    IF to_regclass('public.documents') IS NULL
       OR to_regclass('public.loads') IS NULL
       OR to_regclass('storage.objects') IS NULL
       OR to_regclass('public.invoices') IS NULL
       OR to_regclass('public.invoice_lines') IS NULL THEN
        RAISE EXCEPTION 'FAIL E5-E: Required development tables missing';
    END IF;

    -- Trusted verified records must agree with their load state and
    -- private Storage object. Legacy verified records are counted separately
    -- below; the B3B cutover intentionally did not rewrite historical rows.
    SELECT COUNT(*) INTO v_count
    FROM public.documents d
    LEFT JOIN public.loads l
      ON l.id = d.load_id
     AND l.agency_id = d.agency_id
     AND l.carrier_id = d.carrier_id
    LEFT JOIN storage.objects o
      ON o.bucket_id = d.bucket_id AND o.name = d.object_path
    WHERE d.kind = 'pod'
      AND d.pod_state = 'verified'
      AND d.attestation_version = 1
      AND (l.id IS NULL OR l.status <> 'delivered'
           OR l.pod_status <> 'verified'
           OR o.id IS NULL
           OR d.validation_sha256 IS NULL
           OR d.validation_sha256 !~ '^[0-9a-f]{64}$'
           OR d.server_validated_at IS NULL
           OR d.verified_at IS NULL
           OR d.reviewed_by IS NULL
           OR d.reviewed_at IS NULL
           OR d.bucket_id <> 'dispatchly-documents');
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'FAIL E5-E: % trusted verified PODs disagree with load or Storage', v_count;
    END IF;
    RAISE NOTICE 'PASS E5-E-01: Trusted verified POD/load/Storage states agree';

    -- A load can only have one active reserved or finalized POD at a time.
    SELECT COUNT(*) INTO v_count
    FROM (
        SELECT d.agency_id, d.load_id
        FROM public.documents d
        WHERE d.kind = 'pod'
          AND (
              d.pod_state IN ('uploaded', 'verified')
              OR (d.pod_state = 'reserved'
                  AND d.reservation_expires_at > pg_catalog.now())
          )
        GROUP BY d.agency_id, d.load_id
        HAVING COUNT(*) > 1
    ) duplicates;
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'FAIL E5-E: % loads have more than one active POD', v_count;
    END IF;
    RAISE NOTICE 'PASS E5-E-02: No duplicate active POD documents';

    -- All attested, finalized records must still have their Storage object.
    SELECT COUNT(*) INTO v_count
    FROM public.documents d
    LEFT JOIN storage.objects o
      ON o.bucket_id = d.bucket_id AND o.name = d.object_path
    WHERE d.kind = 'pod'
      AND d.attestation_version = 1
      AND d.pod_state IN ('uploaded', 'verified', 'rejected')
      AND (o.id IS NULL
           OR d.validation_sha256 IS NULL
           OR d.server_validated_at IS NULL);
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'FAIL E5-E: % attested finalized PODs missing Storage/attestation', v_count;
    END IF;
    RAISE NOTICE 'PASS E5-E-03: Finalized attested PODs have Storage objects';

    SELECT COUNT(*) INTO v_count
    FROM public.documents
    WHERE kind = 'pod' AND pod_recovery_count NOT BETWEEN 0 AND 2;
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'FAIL E5-E: % PODs exceed recovery attempts', v_count;
    END IF;
    RAISE NOTICE 'PASS E5-E-04: Recovery bounds intact';

    -- Do not allow a billed load if its trusted-POD eligibility is absent.
    SELECT COUNT(*) INTO v_count
    FROM public.invoice_lines il
    JOIN public.invoices i
      ON i.id = il.invoice_id
     AND i.agency_id = il.agency_id
     AND i.carrier_id = il.carrier_id
    WHERE i.status IN ('issued', 'paid')
      AND il.load_id IS NOT NULL
      AND il.voided_at IS NULL
      AND NOT dispatchly_private.load_has_verified_pod(
          il.agency_id, il.carrier_id, il.load_id
      );
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'FAIL E5-E: % issued/paid load invoice lines lack verified attestation', v_count;
    END IF;
    RAISE NOTICE 'PASS E5-E-05: Load-linked issued/paid invoices require attested POD';

    SELECT COUNT(*) INTO v_count
    FROM (
        SELECT il.agency_id, il.carrier_id, il.load_id
        FROM public.invoice_lines il
        JOIN public.invoices i
          ON i.id = il.invoice_id
         AND i.agency_id = il.agency_id
         AND i.carrier_id = il.carrier_id
        WHERE il.load_id IS NOT NULL
          AND il.voided_at IS NULL
          AND i.status IN ('issued', 'paid')
        GROUP BY il.agency_id, il.carrier_id, il.load_id
        HAVING COUNT(DISTINCT i.id) > 1
    ) charges;
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'FAIL E5-E: % loads appear on multiple issued/paid invoices', v_count;
    END IF;
    RAISE NOTICE 'PASS E5-E-06: No double-issued load charges';

    -- Historical records may exist and must not be silently modified.
    SELECT COUNT(*) INTO v_legacy
    FROM public.documents
    WHERE kind = 'pod'
      AND pod_state = 'verified'
      AND (attestation_version IS DISTINCT FROM 1
           OR server_validated_at IS NULL
           OR validation_sha256 IS NULL);

    SELECT COUNT(*) INTO v_abandoned
    FROM public.documents
    WHERE kind = 'pod'
      AND pod_state = 'reserved'
      AND reservation_expires_at <= pg_catalog.now();

    RAISE NOTICE 'INFO E5-E: % legacy verified PODs need individual review; not automatically grandfathered', v_legacy;
    RAISE NOTICE 'INFO E5-E: % expired reservations remain; do not delete automatically', v_abandoned;
    RAISE NOTICE 'ALL E5-E FINAL DATA INVARIANTS PASSED';
END;
$audit$;

-- Read-only evidence for the sign-off record.
SELECT pod_state, COUNT(*) AS documents,
       COUNT(*) FILTER (WHERE attestation_version = 1) AS attested,
       MAX(pod_recovery_count) AS max_recovery_count
FROM public.documents
WHERE kind = 'pod'
GROUP BY pod_state ORDER BY pod_state;

SELECT event_type, COUNT(*) AS total_events
FROM public.load_events
WHERE event_type IN (
    'pod_upload_reserved', 'pod_reservation_recovered',
    'pod_uploaded', 'pod_validated', 'pod_verified', 'pod_rejected'
)
GROUP BY event_type ORDER BY event_type;

ROLLBACK;
