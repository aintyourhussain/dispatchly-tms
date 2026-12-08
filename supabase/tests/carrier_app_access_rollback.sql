-- DEVELOPMENT only. Run the entire file in the privileged SQL Editor.
-- Use two confirmed disposable Auth accounts. The carrier account must have
-- no current/previous agency membership or enabled platform administrator role.
BEGIN;
SELECT set_config('tms.carrier_qa_owner','00000000-0000-0000-0000-000000000000',true); -- replace
SELECT set_config('tms.carrier_qa_user','00000000-0000-0000-0000-000000000000',true); -- replace

DO $$
DECLARE
    owner_id uuid := current_setting('tms.carrier_qa_owner')::uuid;
    carrier_user uuid := current_setting('tms.carrier_qa_user')::uuid;
    agency_a uuid := gen_random_uuid();
    agency_b uuid := gen_random_uuid();
    carrier_a uuid := gen_random_uuid();
    carrier_b uuid := gen_random_uuid();
    verified_email text;
BEGIN
    SELECT lower(btrim(email)) INTO verified_email FROM auth.users
        WHERE id = carrier_user AND email_confirmed_at IS NOT NULL;
    IF owner_id = carrier_user OR verified_email IS NULL
       OR NOT EXISTS (SELECT 1 FROM auth.users WHERE id = owner_id AND email_confirmed_at IS NOT NULL)
       OR NOT dispatchly_private.carrier_app_external_user(carrier_user) THEN
        RAISE EXCEPTION 'Configure distinct confirmed owner and external carrier test accounts';
    END IF;
    IF has_table_privilege('authenticated','dispatchly_private.carrier_app_accounts','SELECT')
       OR has_table_privilege('authenticated','dispatchly_private.carrier_app_access_events','SELECT')
       OR has_function_privilege('anon','public.dispatchly_carrier_app_workspace(uuid,uuid)','EXECUTE') THEN
        RAISE EXCEPTION 'Unexpected direct Carrier App privileges';
    END IF;
    INSERT INTO public.agencies (id,name,slug)
        VALUES (agency_a,'Carrier QA Agency A','carrier-qa-'||agency_a),
               (agency_b,'Carrier QA Agency B','carrier-qa-'||agency_b);
    INSERT INTO dispatchly_private.platform_agencies (agency_id,review_status,subscription_status,plan_name)
        VALUES (agency_a,'approved','legacy','QA'), (agency_b,'approved','legacy','QA');
    INSERT INTO public.agency_members (agency_id,user_id,role)
        VALUES (agency_a,owner_id,'owner'), (agency_b,owner_id,'manager');
    INSERT INTO public.carriers (id,legal_name)
        VALUES (carrier_a,'Carrier QA A'), (carrier_b,'Carrier QA B');
    INSERT INTO public.agency_carriers (agency_id,carrier_id)
        VALUES (agency_a,carrier_a), (agency_a,carrier_b), (agency_b,carrier_a);
    PERFORM set_config('tms.carrier_qa_a',agency_a::text,true),
            set_config('tms.carrier_qa_b',agency_b::text,true),
            set_config('tms.carrier_qa_c',carrier_a::text,true),
            set_config('tms.carrier_qa_other_c',carrier_b::text,true),
            set_config('tms.carrier_qa_email',verified_email,true);
END;
$$;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',current_setting('tms.carrier_qa_user'),true);
SELECT set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('tms.carrier_qa_user'),'role','authenticated')::text,true);
DO $$
BEGIN
    IF public.dispatchly_carrier_app_workspaces()->'workspaces' IS DISTINCT FROM '[]'::jsonb THEN
        RAISE EXCEPTION 'A confirmed signup gained access without a grant';
    END IF;
    BEGIN
        PERFORM public.dispatchly_carrier_app_access_grant(
            current_setting('tms.carrier_qa_a')::uuid,current_setting('tms.carrier_qa_c')::uuid,
            current_setting('tms.carrier_qa_email'));
        RAISE EXCEPTION 'Carrier was able to grant itself access';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;

SELECT set_config('request.jwt.claim.sub',current_setting('tms.carrier_qa_owner'),true);
SELECT set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('tms.carrier_qa_owner'),'role','authenticated')::text,true);
DO $$
DECLARE
    a uuid := current_setting('tms.carrier_qa_a')::uuid;
    b uuid := current_setting('tms.carrier_qa_b')::uuid;
    c uuid := current_setting('tms.carrier_qa_c')::uuid;
    email text := current_setting('tms.carrier_qa_email');
    state jsonb;
BEGIN
    BEGIN
        PERFORM public.dispatchly_carrier_app_access_grant(a,c,'nonexistent-'||gen_random_uuid()||'@example.invalid');
        RAISE EXCEPTION 'A nonexistent Auth user was eligible';
    EXCEPTION WHEN no_data_found THEN NULL;
    END;
    PERFORM public.dispatchly_carrier_app_access_grant(a,c,upper(email));
    state := public.dispatchly_carrier_app_access_grant(a,c,email);
    IF state#>>'{accounts,0,status}' IS DISTINCT FROM 'active'
       OR jsonb_array_length(state->'history')<>1 THEN
        RAISE EXCEPTION 'Grant is missing or is not idempotent';
    END IF;
    PERFORM public.dispatchly_carrier_app_access_grant(b,c,email);
END;
$$;

SELECT set_config('request.jwt.claim.sub',current_setting('tms.carrier_qa_user'),true);
SELECT set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('tms.carrier_qa_user'),'role','authenticated')::text,true);
DO $$
DECLARE
    a uuid := current_setting('tms.carrier_qa_a')::uuid;
    b uuid := current_setting('tms.carrier_qa_b')::uuid;
    c uuid := current_setting('tms.carrier_qa_c')::uuid;
BEGIN
    IF jsonb_array_length(public.dispatchly_carrier_app_workspaces()->'workspaces') <> 2
       OR NOT public.dispatchly_carrier_app_workspace(a,c)
       OR NOT public.dispatchly_carrier_app_workspace(b,c)
       OR EXISTS (SELECT 1 FROM public.agencies WHERE id IN (a,b))
       OR EXISTS (SELECT 1 FROM public.agency_carriers WHERE agency_id IN (a,b)) THEN
        RAISE EXCEPTION 'Carrier workspace discovery or employee RLS isolation failed';
    END IF;
    BEGIN
        PERFORM public.dispatchly_carrier_app_workspace(a,current_setting('tms.carrier_qa_other_c')::uuid);
        RAISE EXCEPTION 'Unlinked carrier workspace was visible';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM public.dispatchly_carrier_app_workspace(gen_random_uuid(),c);
        RAISE EXCEPTION 'Unlinked agency workspace was visible';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM public.dispatchly_create_agency('Carrier QA cannot create employee role');
        RAISE EXCEPTION USING ERRCODE='XX000', MESSAGE='Linked login was able to create an employee role';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL;
    END;
END;
$$;

RESET ROLE;
UPDATE public.agencies SET status='suspended' WHERE id=current_setting('tms.carrier_qa_a')::uuid;
UPDATE dispatchly_private.platform_agencies
    SET subscription_status='trial', access_until=now()-interval '1 day'
    WHERE agency_id=current_setting('tms.carrier_qa_b')::uuid;
SET LOCAL ROLE authenticated;
DO $$
DECLARE
    c uuid := current_setting('tms.carrier_qa_c')::uuid;
BEGIN
    IF public.dispatchly_carrier_app_workspaces()->'workspaces' IS DISTINCT FROM '[]'::jsonb THEN
        RAISE EXCEPTION 'Suspended or expired workspace was listed';
    END IF;
    BEGIN
        PERFORM public.dispatchly_carrier_app_workspace(current_setting('tms.carrier_qa_a')::uuid,c);
        RAISE EXCEPTION 'Suspended workspace access was allowed';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM public.dispatchly_carrier_app_workspace(current_setting('tms.carrier_qa_b')::uuid,c);
        RAISE EXCEPTION 'Expired workspace access was allowed';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;
RESET ROLE;
UPDATE public.agencies SET status='active' WHERE id=current_setting('tms.carrier_qa_a')::uuid;
UPDATE dispatchly_private.platform_agencies SET subscription_status='legacy', access_until=NULL
    WHERE agency_id=current_setting('tms.carrier_qa_b')::uuid;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',current_setting('tms.carrier_qa_owner'),true);
SELECT set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('tms.carrier_qa_owner'),'role','authenticated')::text,true);
DO $$
DECLARE
    b uuid := current_setting('tms.carrier_qa_b')::uuid;
    c uuid := current_setting('tms.carrier_qa_c')::uuid;
    u uuid := current_setting('tms.carrier_qa_user')::uuid;
    state jsonb;
BEGIN
    PERFORM public.dispatchly_carrier_app_access_revoke(b,c,u);
    state := public.dispatchly_carrier_app_access_revoke(b,c,u);
    IF state#>>'{accounts,0,status}' IS DISTINCT FROM 'revoked' OR jsonb_array_length(state->'history')<>2 THEN
        RAISE EXCEPTION 'Revocation is missing or is not idempotent';
    END IF;
    BEGIN
        PERFORM public.dispatchly_delete_unused_carrier(b,c);
        RAISE EXCEPTION 'Carrier with App Access history was deleted';
    EXCEPTION WHEN foreign_key_violation THEN NULL;
    END;
END;
$$;
SELECT set_config('request.jwt.claim.sub',current_setting('tms.carrier_qa_user'),true);
SELECT set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('tms.carrier_qa_user'),'role','authenticated')::text,true);
DO $$
BEGIN
    IF jsonb_array_length(public.dispatchly_carrier_app_workspaces()->'workspaces') <> 1 THEN
        RAISE EXCEPTION 'Revocation did not remove exactly one relationship';
    END IF;
    BEGIN
        PERFORM public.dispatchly_carrier_app_workspace(
            current_setting('tms.carrier_qa_b')::uuid,current_setting('tms.carrier_qa_c')::uuid);
        RAISE EXCEPTION 'Previously issued JWT could access a revoked relationship';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$$;

RESET ROLE;
SELECT 'PASS: Carrier App grants, role isolation, entitlement, revocation, and safe deletion' AS result;
ROLLBACK;
