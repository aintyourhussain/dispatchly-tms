-- Development only. Choose a disposable delivered load with pod_status='pending'
-- and an already verified carrier login granted access to its agency/carrier.
-- The test rolls back reservations and never creates a Storage object.
BEGIN;
SELECT set_config('tms.pod_test_user', '00000000-0000-0000-0000-000000000000', true); -- REPLACE
SELECT set_config('tms.pod_test_agency', '00000000-0000-0000-0000-000000000000', true); -- REPLACE
SELECT set_config('tms.pod_test_carrier', '00000000-0000-0000-0000-000000000000', true); -- REPLACE
SELECT set_config('tms.pod_test_load', '00000000-0000-0000-0000-000000000000', true); -- REPLACE
SET LOCAL ROLE authenticated;

DO $$
DECLARE
    account_id uuid := current_setting('tms.pod_test_user')::uuid;
    agency_id uuid := current_setting('tms.pod_test_agency')::uuid;
    carrier_id uuid := current_setting('tms.pod_test_carrier')::uuid;
    load_id uuid := current_setting('tms.pod_test_load')::uuid;
    upload_id uuid := gen_random_uuid();
    digest text := repeat('1', 64);
    reservation jsonb;
    retry jsonb;
    document_id uuid;
BEGIN
    PERFORM set_config('request.jwt.claim.sub', account_id::text, true);
    PERFORM set_config('request.jwt.claims',
        jsonb_build_object('sub', account_id, 'role', 'authenticated')::text, true);
    IF dispatchly_private.carrier_app_pod_object_access('dispatchly-documents', '', false) IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Unreserved object accepted';
    END IF;
    IF has_function_privilege(
        'authenticated', 'public.dispatchly_complete_pod_upload(uuid,uuid,uuid)', 'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'Legacy completion must stay private';
    END IF;

    BEGIN
        PERFORM public.dispatchly_reserve_pod_upload(agency_id, load_id, 'test.pdf', 'application/pdf', 100);
        RAISE EXCEPTION 'Carrier unexpectedly allowed through the staff POD route';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;

    reservation := public.dispatchly_carrier_app_reserve_pod(
        agency_id, carrier_id, load_id, 'test.pdf', 'application/pdf', 100, upload_id, digest
    );
    document_id := (reservation->>'document_id')::uuid;
    IF reservation->'created' IS DISTINCT FROM 'true'::jsonb
       OR NOT dispatchly_private.carrier_app_pod_object_access(
           'dispatchly-documents', reservation->>'object_path', false
       ) THEN
        RAISE EXCEPTION 'Reserved upload policy failed';
    END IF;
    retry := public.dispatchly_carrier_app_reserve_pod(
        agency_id, carrier_id, load_id, 'test.pdf', 'application/pdf', 100, upload_id, digest
    );
    IF retry->'created' IS DISTINCT FROM 'false'::jsonb
       OR (retry->>'document_id')::uuid IS DISTINCT FROM document_id THEN
        RAISE EXCEPTION 'Same request must return the original reservation';
    END IF;

    BEGIN
        PERFORM public.dispatchly_carrier_app_reserve_pod(
            agency_id, carrier_id, load_id, 'test.pdf', 'application/pdf', 100, upload_id, repeat('2', 64)
        );
        RAISE EXCEPTION USING ERRCODE = 'XX000', MESSAGE = 'Different bytes reused an upload identity';
    EXCEPTION WHEN raise_exception THEN NULL;
    END;
    BEGIN
        PERFORM public.dispatchly_carrier_app_reserve_pod(
            agency_id, carrier_id, load_id, 'test.pdf', 'application/pdf', 100, gen_random_uuid(), digest
        );
        RAISE EXCEPTION USING ERRCODE = 'XX000', MESSAGE = 'Duplicate competing reservation was allowed';
    EXCEPTION WHEN raise_exception THEN NULL;
    END;
    retry := public.dispatchly_carrier_app_recover_pod(agency_id, carrier_id, load_id, document_id, digest);
    IF retry->>'object_path' IS DISTINCT FROM reservation->>'object_path' THEN
        RAISE EXCEPTION 'Recovery did not use the original object path';
    END IF;

    BEGIN
        PERFORM public.dispatchly_carrier_app_complete_pod(
            agency_id, carrier_id, load_id, document_id, digest, repeat('0', 64), 100, 'application/pdf'
        );
        RAISE EXCEPTION 'False server attestation unexpectedly accepted';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM public.dispatchly_verify_pod(agency_id, load_id, document_id);
        RAISE EXCEPTION 'Carrier POD verification unexpectedly accepted';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM public.dispatchly_carrier_app_pod_download_ref(agency_id, carrier_id, load_id, document_id);
        RAISE EXCEPTION 'Unconfirmed POD is downloadable through the finalized download RPC';
    EXCEPTION WHEN no_data_found THEN NULL;
    END;
    RAISE NOTICE 'PASS: scoped mobile POD reservation, Storage policy, retry, recovery and review isolation';
END;
$$;
ROLLBACK;
