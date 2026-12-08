-- Dispatchly TMS — E5-C1 positive integration test.
-- Development only. Creates temporary test rows inside a rolled-back transaction.
-- Requires a DELIVERED/PENDING load with an owner/manager member.
BEGIN;

DO $$
DECLARE
    v_agency uuid;
    v_carrier uuid;
    v_load uuid;
    v_user uuid;
    v_document uuid := pg_catalog.gen_random_uuid();
BEGIN
    SELECT l.agency_id, l.carrier_id, l.id, am.user_id
    INTO v_agency, v_carrier, v_load, v_user
    FROM public.loads l
    JOIN public.agency_members am
      ON am.agency_id = l.agency_id
    WHERE l.status = 'delivered'
      AND l.pod_status = 'pending'
      AND am.role IN ('owner','manager')
      AND NOT EXISTS (
          SELECT 1 FROM public.documents d
          WHERE d.load_id = l.id AND d.agency_id = l.agency_id
            AND d.kind = 'pod'
            AND (
                d.pod_state IN ('uploaded','verified')
                OR (d.pod_state = 'reserved'
                    AND d.reservation_expires_at > pg_catalog.now())
            )
      )
    LIMIT 1;

    IF v_user IS NULL THEN
        RAISE EXCEPTION 'STOP: Use a disposable delivered/pending development load without an active POD';
    END IF;

    INSERT INTO public.documents (
        id, agency_id, carrier_id, load_id, kind,
        filename, bucket_id, object_path, mime_type,
        uploaded_by, uploaded_at, pod_state,
        expected_size_bytes, reservation_expires_at,
        pod_recovery_count
    ) VALUES (
        v_document, v_agency, v_carrier, v_load, 'pod',
        'e5c-qa-test.pdf', 'dispatchly-documents',
        v_agency::text || '/' || v_carrier::text || '/' ||
            v_load::text || '/' || v_document::text || '.pdf',
        'application/pdf', v_user,
        pg_catalog.now() - INTERVAL '40 minutes',
        'reserved', 128,
        pg_catalog.now() - INTERVAL '10 minutes',
        0
    );

    PERFORM pg_catalog.set_config('qa.e5c_agency', v_agency::text, true);
    PERFORM pg_catalog.set_config('qa.e5c_load', v_load::text, true);
    PERFORM pg_catalog.set_config('qa.e5c_doc', v_document::text, true);
    PERFORM pg_catalog.set_config('qa.e5c_user', v_user::text, true);

    RAISE NOTICE 'PASS: Temporary expired reservation inserted';
END;
$$;

SET LOCAL ROLE authenticated;

DO $$
DECLARE
    v_agency uuid := pg_catalog.current_setting('qa.e5c_agency')::uuid;
    v_load uuid := pg_catalog.current_setting('qa.e5c_load')::uuid;
    v_doc uuid := pg_catalog.current_setting('qa.e5c_doc')::uuid;
    v_first jsonb;
    v_second jsonb;
    v_denied boolean := false;
    v_events_before bigint;
    v_events_after bigint;
BEGIN
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        pg_catalog.current_setting('qa.e5c_user'), true
    );

    SELECT count(*) INTO v_events_before
    FROM public.load_events
    WHERE agency_id = v_agency AND load_id = v_load
      AND event_type = 'pod_reservation_recovered';

    v_first := public.dispatchly_recover_pod_reservation(
        v_agency, v_load, v_doc
    );
    IF v_first->>'state' <> 'reserved'
       OR (v_first->>'document_id')::uuid <> v_doc
       OR (v_first->>'recovery_count')::integer <> 1
       OR (v_first->>'expires_at')::timestamptz <= pg_catalog.now() THEN
        RAISE EXCEPTION 'FAIL: Expired reservation was not reopened';
    END IF;
    RAISE NOTICE 'PASS: Original reservation reopened without new document';

    v_second := public.dispatchly_recover_pod_reservation(
        v_agency, v_load, v_doc
    );
    IF v_second->>'object_path' IS DISTINCT FROM v_first->>'object_path'
       OR (v_second->>'recovery_count')::integer <> 1 THEN
        RAISE EXCEPTION 'FAIL: Active recovery was not idempotent';
    END IF;
    RAISE NOTICE 'PASS: Repeated active recovery reuses exact object path';

    SELECT count(*) INTO v_events_after
    FROM public.load_events
    WHERE agency_id = v_agency AND load_id = v_load
      AND event_type = 'pod_reservation_recovered';
    IF v_events_after <> v_events_before + 1 THEN
        RAISE EXCEPTION 'FAIL: Recovery audit event count incorrect';
    END IF;
    RAISE NOTICE 'PASS: Exactly one recovery audit event';

    BEGIN
        PERFORM public.dispatchly_recover_pod_reservation(
            pg_catalog.gen_random_uuid(), v_load, v_doc
        );
    EXCEPTION WHEN SQLSTATE '42501' THEN
        v_denied := true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'FAIL: Cross-agency recovery was not rejected';
    END IF;
    RAISE NOTICE 'PASS: Cross-agency recovery rejected';

    RAISE NOTICE 'ALL E5-C1 RECOVERY INTEGRATION CHECKS PASSED';
END;
$$;

RESET ROLE;
ROLLBACK;
