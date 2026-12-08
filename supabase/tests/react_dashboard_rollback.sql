-- Development only. Use confirmed disposable Auth users without mobile grants.
BEGIN;
SELECT set_config('dispatchly.qa_owner', '00000000-0000-0000-0000-000000000000', true); -- replace
SELECT set_config('dispatchly.qa_dispatcher', '00000000-0000-0000-0000-000000000000', true); -- replace

DO $$
DECLARE
    a uuid := gen_random_uuid();
    b uuid := gen_random_uuid();
    c uuid := gen_random_uuid();
    d uuid := gen_random_uuid();
    broker uuid := gen_random_uuid();
    outside_broker uuid := gen_random_uuid();
    owner_id uuid := current_setting('dispatchly.qa_owner')::uuid;
    dispatcher_id uuid := current_setting('dispatchly.qa_dispatcher')::uuid;
BEGIN
    IF owner_id = dispatcher_id THEN RAISE EXCEPTION 'Use two different test accounts'; END IF;
    INSERT INTO public.agencies(id,name,slug) VALUES (a,'Dashboard QA','dash-qa-'||a),(b,'Other QA','dash-qa-'||b);
    INSERT INTO dispatchly_private.platform_agencies(agency_id,review_status,subscription_status)
        VALUES (a,'approved','legacy'),(b,'approved','legacy');
    INSERT INTO public.agency_members(agency_id,user_id,role)
        VALUES (a,owner_id,'owner'),(a,dispatcher_id,'dispatcher');
    INSERT INTO public.carriers(id,legal_name) VALUES (c,'Dashboard QA A'),(d,'Dashboard QA B');
    INSERT INTO public.agency_carriers(agency_id,carrier_id) VALUES (a,c),(a,d),(b,c);
    INSERT INTO public.dispatcher_assignments(agency_id,carrier_id,user_id) VALUES (a,c,dispatcher_id);
    INSERT INTO public.brokers(id,agency_id,name) VALUES (broker,a,'QA broker'),(outside_broker,b,'Outside QA broker');
    INSERT INTO public.loads(agency_id,carrier_id,broker_id,load_number,origin,destination,pickup_date,delivery_date,gross_cents)
        SELECT a,c,broker,'QA-'||n,'Dallas, TX','Atlanta, GA',current_date,current_date+1,10000
        FROM generate_series(1,105) n
        UNION ALL SELECT a,d,broker,'Other carrier','Dallas, TX','Atlanta, GA',current_date,current_date+1,10000
        UNION ALL SELECT b,c,outside_broker,'Other agency','Dallas, TX','Atlanta, GA',current_date,current_date+1,10000;
    PERFORM set_config('dispatchly.qa_agency', a::text, true), set_config('dispatchly.qa_other', b::text, true);
END $$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',current_setting('dispatchly.qa_dispatcher'),true);
DO $$
DECLARE result jsonb;
BEGIN
    result := public.dispatchly_agency_dashboard(current_setting('dispatchly.qa_agency')::uuid);
    IF (result->>'active_loads')::int IS DISTINCT FROM 105
       OR (result->>'active_carriers')::int IS DISTINCT FROM 1
       OR jsonb_array_length(result->'pickups') IS DISTINCT FROM 5 THEN
        RAISE EXCEPTION 'Dashboard must count the full dispatcher scope and bound schedules';
    END IF;
    BEGIN
        PERFORM public.dispatchly_agency_dashboard(current_setting('dispatchly.qa_other')::uuid);
        RAISE EXCEPTION 'Cross-agency dashboard access was allowed';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END $$;

SELECT set_config('request.jwt.claim.sub',current_setting('dispatchly.qa_owner'),true);
DO $$
BEGIN
    IF (public.dispatchly_agency_dashboard(current_setting('dispatchly.qa_agency')::uuid)->>'active_loads')::int
       IS DISTINCT FROM 106 THEN
        RAISE EXCEPTION 'Owner must see both agency carriers';
    END IF;
END $$;
RESET ROLE;
SELECT 'PASS React dashboard full counts, dispatcher scope, cross-agency denial, and bounded upcoming lists' AS result;
ROLLBACK;
