-- DEV ONLY. Full rollback. Use two dedicated confirmed test accounts:
-- a bootstrapped platform admin and a different applicant with NO agency memberships.
-- Run entire script at once. Do not use production users.
BEGIN;
SELECT set_config('tms.qa_admin','00000000-0000-0000-0000-000000000000',true); -- REPLACE
SELECT set_config('tms.qa_applicant','00000000-0000-0000-0000-000000000000',true); -- REPLACE
DO $$
DECLARE admin_id uuid:=current_setting('tms.qa_admin')::uuid; applicant uuid:=current_setting('tms.qa_applicant')::uuid;
BEGIN
 IF admin_id=applicant OR NOT EXISTS(SELECT 1 FROM dispatchly_private.platform_admins p JOIN auth.users u ON u.id=p.user_id WHERE p.user_id=admin_id AND p.enabled AND u.email_confirmed_at IS NOT NULL) OR NOT EXISTS(SELECT 1 FROM auth.users WHERE id=applicant AND email_confirmed_at IS NOT NULL) OR EXISTS(SELECT 1 FROM public.agency_members WHERE user_id=applicant) OR EXISTS(SELECT 1 FROM dispatchly_private.platform_admins WHERE user_id=applicant AND enabled) THEN RAISE EXCEPTION 'Configure two distinct test users: confirmed admin and confirmed membership-free applicant'; END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['platform_admins','platform_agencies','platform_events','platform_plans','platform_receipts']) t(n) CROSS JOIN unnest(ARRAY['anon','authenticated']) r(nm) CROSS JOIN unnest(ARRAY['SELECT','INSERT','UPDATE','DELETE','TRUNCATE']) p(priv) WHERE has_table_privilege(r.nm,'dispatchly_private.'||t.n,p.priv)) THEN RAISE EXCEPTION 'Unexpected private table privilege'; END IF;
 IF has_function_privilege('anon','public.dispatchly_platform_change(uuid,integer,text,text,text,bigint,timestamptz)','EXECUTE') THEN RAISE EXCEPTION 'Anonymous execute granted'; END IF;
END $$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',current_setting('tms.qa_applicant'),true),set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('tms.qa_applicant'),'role','authenticated')::text,true);
SELECT set_config('tms.qa_agency',public.dispatchly_create_agency('Platform QA rollback agency')->>'agency_id',true);
DO $$ DECLARE a uuid:=current_setting('tms.qa_agency')::uuid; c jsonb;
BEGIN
 c:=public.dispatchly_platform_context();
 IF (c->>'platform_admin')::boolean OR c#>>'{memberships,0,review_status}'<>'pending' OR (c#>>'{memberships,0,accessible}')::boolean OR EXISTS(SELECT 1 FROM public.agencies WHERE id=a) OR dispatchly_private.has_role(a,ARRAY['owner']) THEN RAISE EXCEPTION 'Pending access not blocked'; END IF;
 BEGIN PERFORM public.dispatchly_platform_plans(); RAISE EXCEPTION 'Non-admin plans allowed'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.dispatchly_platform_record_receipt(a,'denied',1,current_date); RAISE EXCEPTION 'Non-admin receipt allowed'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.dispatchly_platform_list(NULL); RAISE EXCEPTION 'Non-admin list allowed'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.dispatchly_platform_search_agencies(NULL,NULL,NULL); RAISE EXCEPTION 'Non-admin search allowed'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.dispatchly_platform_change(a,0,'approve','Unauthorized approval'); RAISE EXCEPTION 'Self-approval allowed'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN PERFORM public.dispatchly_create_agency('Duplicate QA'); RAISE EXCEPTION USING ERRCODE='XX000',MESSAGE='Duplicate agency allowed'; EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL; END;
 RAISE NOTICE 'PASS: pending application, self-approval denial, RLS denial and duplicate prevention';
END $$;
SELECT set_config('request.jwt.claim.sub',current_setting('tms.qa_admin'),true),set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('tms.qa_admin'),'role','authenticated')::text,true);
DO $$ DECLARE a uuid:=current_setting('tms.qa_agency')::uuid; results jsonb;
BEGIN
 IF NOT (public.dispatchly_platform_context()->>'platform_admin')::boolean THEN RAISE EXCEPTION 'Admin role missing'; END IF;
 results:=public.dispatchly_platform_search_agencies(a::text,'pending',NULL);
 IF jsonb_array_length(results->'rows')<>1 OR (results#>>'{rows,0,id}')::uuid IS DISTINCT FROM a
    OR results->'next_cursor' IS DISTINCT FROM 'null'::jsonb THEN RAISE EXCEPTION 'Pending agency lookup failed'; END IF;
 IF jsonb_array_length(public.dispatchly_platform_search_agencies(a::text,'approved',NULL)->'rows')<>0
    OR jsonb_array_length(public.dispatchly_platform_search_agencies(a::text,'pending',a)->'rows')<>0 THEN
    RAISE EXCEPTION 'Review filter or keyset cursor ignored';
 END IF;
 PERFORM public.dispatchly_platform_change(a,0,'reject','QA reject first');
 PERFORM public.dispatchly_platform_change(a,1,'approve','QA reconsider and approve');
 BEGIN PERFORM public.dispatchly_platform_change(a,1,'suspend','Stale request'); RAISE EXCEPTION USING ERRCODE='XX000',MESSAGE='Stale update allowed'; EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL; END;
 IF EXISTS(SELECT 1 FROM public.agencies WHERE id=a) THEN RAISE EXCEPTION 'Platform admin unexpectedly gains tenant membership'; END IF;
 RAISE NOTICE 'PASS: platform admin can review; stale revision denied; no implicit tenant access';
END $$;
SELECT set_config('request.jwt.claim.sub',current_setting('tms.qa_applicant'),true),set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('tms.qa_applicant'),'role','authenticated')::text,true);
DO $$ DECLARE a uuid:=current_setting('tms.qa_agency')::uuid; BEGIN
 IF NOT dispatchly_private.has_role(a,ARRAY['owner']) OR NOT EXISTS(SELECT 1 FROM public.agencies WHERE id=a) THEN RAISE EXCEPTION 'Approved trial access missing'; END IF;
 RAISE NOTICE 'PASS: approved trial grants normal owner access';
END $$;
SELECT set_config('request.jwt.claim.sub',current_setting('tms.qa_admin'),true),set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('tms.qa_admin'),'role','authenticated')::text,true);
SELECT public.dispatchly_platform_change(current_setting('tms.qa_agency')::uuid,2,'suspend','QA suspension');
SELECT set_config('request.jwt.claim.sub',current_setting('tms.qa_applicant'),true),set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('tms.qa_applicant'),'role','authenticated')::text,true);
DO $$ DECLARE a uuid:=current_setting('tms.qa_agency')::uuid; BEGIN
 IF dispatchly_private.has_role(a,ARRAY['owner']) OR EXISTS(SELECT 1 FROM public.agencies WHERE id=a) THEN RAISE EXCEPTION 'Suspension failed'; END IF;
 BEGIN PERFORM public.dispatchly_team_settings(a); RAISE EXCEPTION 'Settings accessible'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 RAISE NOTICE 'PASS: suspension blocks role, RLS and owner settings';
END $$;
SELECT set_config('request.jwt.claim.sub',current_setting('tms.qa_admin'),true),set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('tms.qa_admin'),'role','authenticated')::text,true);
SELECT public.dispatchly_platform_change(current_setting('tms.qa_agency')::uuid,3,'resume','QA restore access');
SELECT public.dispatchly_platform_change(current_setting('tms.qa_agency')::uuid,4,'activate_subscription','QA plan','Standard',4900,now()+interval '30 days');
SELECT public.dispatchly_platform_change(current_setting('tms.qa_agency')::uuid,5,'cancel_subscription','QA cancellation');
SELECT set_config('request.jwt.claim.sub',current_setting('tms.qa_applicant'),true),set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('tms.qa_applicant'),'role','authenticated')::text,true);
DO $$ DECLARE a uuid:=current_setting('tms.qa_agency')::uuid; BEGIN
 IF dispatchly_private.has_role(a,ARRAY['owner']) OR EXISTS(SELECT 1 FROM public.agencies WHERE id=a) THEN RAISE EXCEPTION 'Cancelled subscription grants access'; END IF;
 RAISE NOTICE 'PASS: cancelled subscription blocks access';
END $$;
SELECT set_config('request.jwt.claim.sub',current_setting('tms.qa_admin'),true),set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('tms.qa_admin'),'role','authenticated')::text,true);
SELECT public.dispatchly_platform_change(current_setting('tms.qa_agency')::uuid,6,'activate_subscription','QA renew','Standard',4900,now()+interval '30 days');
DO $$ DECLARE a uuid:=current_setting('tms.qa_agency')::uuid; plan_id uuid; r jsonb; label text:='QA '||gen_random_uuid()::text; BEGIN
 plan_id:=(public.dispatchly_platform_save_plan(NULL,NULL,label,4900,true)->>'id')::uuid;
 PERFORM public.dispatchly_platform_save_plan(plan_id,0,label,5900,false);
 BEGIN PERFORM public.dispatchly_platform_save_plan(plan_id,0,label,4900,true); RAISE EXCEPTION USING ERRCODE='XX000',MESSAGE='Stale plan update allowed'; EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL; END;
 r:=public.dispatchly_platform_record_receipt(a,'QA-REF',4900,(now() AT TIME ZONE 'UTC')::date);
 IF (r->>'duplicate')::boolean THEN RAISE EXCEPTION 'First receipt marked duplicate'; END IF;
 r:=public.dispatchly_platform_record_receipt(a,'QA-REF',4900,(now() AT TIME ZONE 'UTC')::date);
 IF NOT (r->>'duplicate')::boolean THEN RAISE EXCEPTION 'Receipt retry not idempotent'; END IF;
 BEGIN PERFORM public.dispatchly_platform_record_receipt(a,'QA-REF',5000,(now() AT TIME ZONE 'UTC')::date); RAISE EXCEPTION USING ERRCODE='XX000',MESSAGE='Conflicting receipt allowed'; EXCEPTION WHEN SQLSTATE 'P0001' THEN NULL; END;
 IF jsonb_array_length(public.dispatchly_platform_history(a)->'receipts')<>1 THEN RAISE EXCEPTION 'Receipt not recorded exactly once'; END IF;
 RAISE NOTICE 'PASS: plan catalog revision and receipt idempotency';
 IF jsonb_array_length(public.dispatchly_platform_history(current_setting('tms.qa_agency')::uuid)->'events')<>7 THEN RAISE EXCEPTION 'Audit history incomplete'; END IF;
 RAISE NOTICE 'PASS: seven platform audit events';
END $$;
-- Simulate elapsed time in the isolated fixture only, using the SQL Editor role.
RESET ROLE;
UPDATE dispatchly_private.platform_agencies SET access_until=now()-interval '1 day' WHERE agency_id=current_setting('tms.qa_agency')::uuid;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',current_setting('tms.qa_applicant'),true),set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('tms.qa_applicant'),'role','authenticated')::text,true);
DO $$ DECLARE a uuid:=current_setting('tms.qa_agency')::uuid; BEGIN
 IF dispatchly_private.has_role(a,ARRAY['owner']) OR EXISTS(SELECT 1 FROM public.agencies WHERE id=a) THEN RAISE EXCEPTION 'Expired subscription grants access'; END IF;
 RAISE NOTICE 'PASS: expired subscription blocks access; ALL PLATFORM ROLLBACK CHECKS PASSED';
END $$;
RESET ROLE;
ROLLBACK;
