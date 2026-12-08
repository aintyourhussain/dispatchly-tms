-- Platform administration: Development first. Existing active agencies are grandfathered.
BEGIN;
-- Block concurrent agency creation while existing agencies are backfilled.
LOCK TABLE public.agencies IN SHARE ROW EXCLUSIVE MODE;
DO $$ BEGIN
 IF to_regprocedure('public.dispatchly_create_agency(text)') IS NULL OR to_regprocedure('public.dispatchly_accept_team_invite(text)') IS NULL OR to_regprocedure('dispatchly_private.has_role(uuid,text[])') IS NULL THEN RAISE EXCEPTION 'Install agency administration and auth migrations first'; END IF;
 IF to_regprocedure('dispatchly_private.is_member(uuid)') IS NULL OR to_regprocedure('dispatchly_private.can_access_carrier(uuid,uuid)') IS NULL THEN RAISE EXCEPTION 'Existing authorization helpers missing'; END IF;
 IF EXISTS (SELECT 1 FROM unnest(ARRAY['agencies','agency_members']) t(n) CROSS JOIN unnest(ARRAY['anon','authenticated']) r(nm) CROSS JOIN unnest(ARRAY['INSERT','UPDATE','DELETE','TRUNCATE']) p(priv) WHERE has_table_privilege(r.nm,'public.'||t.n,p.priv)) THEN RAISE EXCEPTION 'Unexpected direct agency write privilege'; END IF;
END $$;
CREATE TABLE dispatchly_private.platform_admins (
 user_id uuid PRIMARY KEY REFERENCES auth.users(id), enabled boolean NOT NULL DEFAULT true,
 created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE dispatchly_private.platform_agencies (
 agency_id uuid PRIMARY KEY REFERENCES public.agencies(id),
 review_status text NOT NULL CHECK(review_status IN ('pending','approved','rejected')),
 subscription_status text NOT NULL CHECK(subscription_status IN ('none','trial','active','cancelled','legacy')),
 plan_name text CHECK(char_length(plan_name) BETWEEN 1 AND 80),
 monthly_cents bigint NOT NULL DEFAULT 0 CHECK(monthly_cents BETWEEN 0 AND 100000000),
 access_until timestamptz,
 revision integer NOT NULL DEFAULT 0 CHECK(revision>=0),
 updated_at timestamptz NOT NULL DEFAULT now(),
 CHECK ((subscription_status IN ('trial','active') AND access_until IS NOT NULL AND plan_name IS NOT NULL) OR subscription_status NOT IN ('trial','active'))
);
CREATE TABLE dispatchly_private.platform_events (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), agency_id uuid NOT NULL REFERENCES public.agencies(id),
 actor_id uuid NOT NULL REFERENCES auth.users(id), action text NOT NULL, reason text NOT NULL,
 before_state jsonb NOT NULL, after_state jsonb NOT NULL, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE dispatchly_private.platform_plans (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), name text NOT NULL CHECK(char_length(name) BETWEEN 1 AND 80),
 monthly_cents bigint NOT NULL CHECK(monthly_cents BETWEEN 0 AND 100000000),
 enabled boolean NOT NULL DEFAULT true, revision integer NOT NULL DEFAULT 0 CHECK(revision>=0),
 updated_at timestamptz NOT NULL DEFAULT now(), updated_by uuid NOT NULL REFERENCES auth.users(id)
);
CREATE UNIQUE INDEX platform_plan_name_unique ON dispatchly_private.platform_plans(lower(name));
CREATE TABLE dispatchly_private.platform_receipts (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), agency_id uuid NOT NULL REFERENCES public.agencies(id),
 reference text NOT NULL CHECK(char_length(reference) BETWEEN 1 AND 120),
 amount_cents bigint NOT NULL CHECK(amount_cents BETWEEN 1 AND 100000000), received_date date NOT NULL,
 recorded_by uuid NOT NULL REFERENCES auth.users(id), created_at timestamptz NOT NULL DEFAULT now(),
 UNIQUE(agency_id,reference)
);
CREATE INDEX platform_receipts_date ON dispatchly_private.platform_receipts(received_date);
ALTER TABLE dispatchly_private.platform_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispatchly_private.platform_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON dispatchly_private.platform_plans,dispatchly_private.platform_receipts FROM PUBLIC,anon,authenticated;
CREATE INDEX platform_events_agency_time ON dispatchly_private.platform_events(agency_id,created_at DESC);
ALTER TABLE dispatchly_private.platform_admins ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispatchly_private.platform_agencies ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispatchly_private.platform_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON dispatchly_private.platform_admins,dispatchly_private.platform_agencies,dispatchly_private.platform_events FROM PUBLIC,anon,authenticated;
INSERT INTO dispatchly_private.platform_agencies(agency_id,review_status,subscription_status,plan_name)
 SELECT id,'approved','legacy','Existing agency' FROM public.agencies;
CREATE FUNCTION dispatchly_private.platform_entitled(a uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT EXISTS(SELECT 1 FROM dispatchly_private.platform_agencies p WHERE p.agency_id=a AND p.review_status='approved' AND (p.subscription_status='legacy' OR (p.subscription_status IN ('trial','active') AND p.access_until>now())));
$$;
REVOKE ALL ON FUNCTION dispatchly_private.platform_entitled(uuid) FROM PUBLIC,anon,authenticated;
CREATE FUNCTION dispatchly_private.is_platform_admin() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT EXISTS(SELECT 1 FROM dispatchly_private.platform_admins p JOIN auth.users u ON u.id=p.user_id WHERE p.user_id=auth.uid() AND p.enabled AND u.email_confirmed_at IS NOT NULL);
$$;
REVOKE ALL ON FUNCTION dispatchly_private.is_platform_admin() FROM PUBLIC,anon,authenticated;
CREATE FUNCTION dispatchly_private.require_platform_admin() RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$ BEGIN
 IF NOT dispatchly_private.is_platform_admin() THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Platform permission denied'; END IF;
END $$;
REVOKE ALL ON FUNCTION dispatchly_private.require_platform_admin() FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION dispatchly_private.is_member(
    p_agency UUID
)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.agency_members m
        JOIN public.agencies a
          ON a.id = m.agency_id
        WHERE m.agency_id = p_agency
          AND m.user_id = (SELECT auth.uid())
          AND m.status = 'active'
          AND a.status = 'active'
          AND dispatchly_private.platform_entitled(a.id)
    );
$$;
CREATE OR REPLACE FUNCTION dispatchly_private.has_role(
    p_agency UUID,
    p_roles TEXT[]
)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.agency_members m
        JOIN public.agencies a
          ON a.id = m.agency_id
        WHERE m.agency_id = p_agency
          AND m.user_id = (SELECT auth.uid())
          AND m.status = 'active'
          AND a.status = 'active'
          AND dispatchly_private.platform_entitled(a.id)
          AND m.role = ANY(p_roles)
    );
$$;
CREATE OR REPLACE FUNCTION dispatchly_private.can_access_carrier(
    p_agency UUID,
    p_carrier UUID
)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.agency_carriers ac
        JOIN public.agency_members m
          ON m.agency_id = ac.agency_id
        JOIN public.agencies a
          ON a.id = ac.agency_id
        WHERE ac.agency_id = p_agency
          AND ac.carrier_id = p_carrier
          AND m.user_id = (SELECT auth.uid())
          AND m.status = 'active'
          AND a.status = 'active'
          AND dispatchly_private.platform_entitled(a.id)
          AND (
              m.role IN ('owner', 'manager', 'accountant')
              OR (
                  m.role = 'dispatcher'
                  AND EXISTS (
                      SELECT 1
                      FROM public.dispatcher_assignments d
                      WHERE d.agency_id = ac.agency_id
                        AND d.carrier_id = ac.carrier_id
                        AND d.user_id = m.user_id
                  )
              )
          )
    );
$$;
CREATE OR REPLACE FUNCTION public.dispatchly_create_agency(p_name text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=gen_random_uuid(); n text:=trim(p_name);
BEGIN
 PERFORM dispatchly_private.confirmed_email();
 IF n IS NULL OR char_length(n) NOT BETWEEN 2 AND 120 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid agency name'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(auth.uid()::text,0));
 IF EXISTS (SELECT 1 FROM public.agency_members WHERE user_id=auth.uid()) THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Existing members cannot self-create another agency'; END IF;
 INSERT INTO public.agencies(id,name,slug,status) VALUES(a,n,'agency-'||a::text,'suspended');
 INSERT INTO public.agency_members(agency_id,user_id,role,status) VALUES(a,auth.uid(),'owner','active');
 INSERT INTO dispatchly_private.platform_agencies(agency_id,review_status,subscription_status) VALUES(a,'pending','none');
 PERFORM dispatchly_private.team_log(a,'agency_application_submitted','{}'::jsonb);
 RETURN jsonb_build_object('agency_id',a,'review_status','pending');
END $$;

CREATE OR REPLACE FUNCTION public.dispatchly_accept_team_invite(p_code text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE e text:=dispatchly_private.confirmed_email(); v dispatchly_private.team_invites%ROWTYPE; a uuid;
BEGIN
 IF p_code IS NULL OR p_code !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid invitation'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(auth.uid()::text,0));
 SELECT agency_id INTO a FROM dispatchly_private.team_invites WHERE code_hash=sha256(convert_to(p_code,'UTF8')) AND email=e;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Invitation unavailable'; END IF;
 PERFORM 1 FROM public.agencies WHERE id=a AND status='active' AND dispatchly_private.platform_entitled(a) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Invitation unavailable'; END IF;
 SELECT * INTO v FROM dispatchly_private.team_invites WHERE code_hash=sha256(convert_to(p_code,'UTF8')) AND email=e AND agency_id=a AND consumed_at IS NULL AND revoked_at IS NULL AND expires_at>now() FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Invitation unavailable'; END IF;
 IF EXISTS (SELECT 1 FROM public.agency_members WHERE agency_id=a AND user_id=auth.uid()) THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Membership already exists'; END IF;
 INSERT INTO public.agency_members(agency_id,user_id,role,status) VALUES(a,auth.uid(),v.role,'active');
 UPDATE dispatchly_private.team_invites SET consumed_at=now() WHERE id=v.id;
 PERFORM dispatchly_private.team_log(a,'invite_accepted',jsonb_build_object('invite_id',v.id,'role',v.role));
 RETURN jsonb_build_object('agency_id',a);
END $$;

-- Verified users can see only their own membership status, even if access is blocked.
CREATE FUNCTION public.dispatchly_platform_context() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$ BEGIN
 PERFORM dispatchly_private.confirmed_email();
 RETURN jsonb_build_object('platform_admin',dispatchly_private.is_platform_admin(),'memberships',(
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',a.id,'name',a.name,'role',m.role,'membership_status',m.status,'agency_status',a.status,'review_status',p.review_status,'subscription_status',p.subscription_status,'plan_name',p.plan_name,'access_until',p.access_until,'accessible',m.status='active' AND a.status='active' AND dispatchly_private.platform_entitled(a.id)) ORDER BY a.name),'[]'::jsonb)
 FROM public.agency_members m JOIN public.agencies a ON a.id=m.agency_id LEFT JOIN dispatchly_private.platform_agencies p ON p.agency_id=a.id WHERE m.user_id=auth.uid()));
END $$;
-- Keyset pagination prevents silent truncation. Counts cover the whole platform, not a page.
CREATE FUNCTION public.dispatchly_platform_list(p_after uuid DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$ BEGIN
 PERFORM dispatchly_private.require_platform_admin();
 RETURN jsonb_build_object('summary',(SELECT jsonb_build_object('agencies',count(*),'pending',count(*) FILTER(WHERE p.review_status='pending'),'active',count(*) FILTER(WHERE a.status='active' AND dispatchly_private.platform_entitled(a.id)),'blocked',count(*) FILTER(WHERE a.status<>'active' OR NOT dispatchly_private.platform_entitled(a.id)),'recorded_receipts_month_cents',(SELECT coalesce(sum(r.amount_cents),0)::text FROM dispatchly_private.platform_receipts r WHERE r.received_date>=date_trunc('month',now() AT TIME ZONE 'UTC')::date AND r.received_date< (date_trunc('month',now() AT TIME ZONE 'UTC')+interval '1 month')::date),'estimated_mrr_cents',coalesce(sum(p.monthly_cents) FILTER(WHERE a.status='active' AND p.subscription_status='active' AND dispatchly_private.platform_entitled(a.id)),0)::text) FROM public.agencies a JOIN dispatchly_private.platform_agencies p ON p.agency_id=a.id),
 'rows',(SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY q.id),'[]'::jsonb) FROM (SELECT a.id,a.name,a.status,a.created_at,p.review_status,p.subscription_status,p.plan_name,p.monthly_cents,p.access_until,p.revision,dispatchly_private.platform_entitled(a.id) AS entitled,(SELECT count(*) FROM public.agency_members m WHERE m.agency_id=a.id AND m.status='active') AS member_count,(SELECT coalesce(jsonb_agg(u.email ORDER BY u.email),'[]'::jsonb) FROM public.agency_members m JOIN auth.users u ON u.id=m.user_id WHERE m.agency_id=a.id AND m.role='owner' AND m.status='active') AS owner_emails FROM public.agencies a JOIN dispatchly_private.platform_agencies p ON p.agency_id=a.id WHERE p_after IS NULL OR a.id>p_after ORDER BY a.id LIMIT 50) q));
END $$;
CREATE FUNCTION public.dispatchly_platform_history(p_agency_id uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$ BEGIN
 PERFORM dispatchly_private.require_platform_admin();
 RETURN jsonb_build_object('receipts',(SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.received_date DESC,r.id),'[]'::jsonb) FROM (SELECT id,reference,amount_cents,received_date,recorded_by FROM dispatchly_private.platform_receipts WHERE agency_id=p_agency_id ORDER BY received_date DESC,id LIMIT 100) r),'events',(SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY q.created_at DESC),'[]'::jsonb) FROM (SELECT action,reason,actor_id,created_at,before_state,after_state FROM dispatchly_private.platform_events WHERE agency_id=p_agency_id ORDER BY created_at DESC,id DESC LIMIT 100) q));
END $$;
CREATE FUNCTION public.dispatchly_platform_change(p_agency_id uuid,p_revision integer,p_action text,p_reason text,p_plan text DEFAULT NULL,p_monthly_cents bigint DEFAULT NULL,p_access_until timestamptz DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a public.agencies%ROWTYPE; p dispatchly_private.platform_agencies%ROWTYPE; before_json jsonb; after_json jsonb; n text:=trim(p_plan); r text:=trim(p_reason);
BEGIN
 PERFORM dispatchly_private.require_platform_admin();
 IF r IS NULL OR char_length(r) NOT BETWEEN 5 AND 500 OR p_revision IS NULL OR p_action IS NULL THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid change'; END IF;
 SELECT * INTO a FROM public.agencies WHERE id=p_agency_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Agency unavailable'; END IF;
 SELECT * INTO p FROM dispatchly_private.platform_agencies WHERE agency_id=a.id FOR UPDATE;
 IF NOT FOUND OR p.revision<>p_revision THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Refresh agency state'; END IF;
 before_json:=to_jsonb(p)||jsonb_build_object('agency_status',a.status);
 IF p_action NOT IN ('activate_subscription','set_trial') AND (p_plan IS NOT NULL OR p_monthly_cents IS NOT NULL OR p_access_until IS NOT NULL) THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Unexpected subscription fields'; END IF;
 CASE p_action
 WHEN 'approve' THEN
  IF p.review_status NOT IN ('pending','rejected') THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Agency already reviewed'; END IF;
  p.review_status:='approved'; p.subscription_status:='trial'; p.plan_name:='Trial'; p.monthly_cents:=0; p.access_until:=now()+interval '14 days'; a.status:='active';
 WHEN 'reject' THEN
  IF p.review_status<>'pending' THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Only pending applications may be rejected'; END IF;
  p.review_status:='rejected'; a.status:='suspended';
 WHEN 'suspend' THEN
  IF p.review_status<>'approved' OR a.status<>'active' THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Agency not active'; END IF;
  a.status:='suspended';
 WHEN 'resume' THEN
  IF p.review_status<>'approved' OR a.status<>'suspended' OR NOT dispatchly_private.platform_entitled(a.id) THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Approved agency with valid subscription required'; END IF;
  a.status:='active';
 WHEN 'activate_subscription','set_trial' THEN
  IF p.review_status<>'approved' OR n IS NULL OR char_length(n) NOT BETWEEN 1 AND 80 OR p_monthly_cents IS NULL OR p_monthly_cents NOT BETWEEN 0 AND 100000000 OR p_access_until IS NULL OR p_access_until<=now() OR NOT isfinite(p_access_until) OR (p_action='set_trial' AND p_monthly_cents<>0) THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid subscription'; END IF;
  p.subscription_status:=CASE WHEN p_action='set_trial' THEN 'trial' ELSE 'active' END; p.plan_name:=n; p.monthly_cents:=p_monthly_cents; p.access_until:=p_access_until;
 WHEN 'cancel_subscription' THEN
  IF p.review_status<>'approved' OR p.subscription_status NOT IN ('active','trial','legacy') THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='No subscription to cancel'; END IF;
  p.subscription_status:='cancelled';
 ELSE RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Unknown action';
 END CASE;
 UPDATE public.agencies SET status=a.status WHERE id=a.id;
 UPDATE dispatchly_private.platform_agencies SET review_status=p.review_status,subscription_status=p.subscription_status,plan_name=p.plan_name,monthly_cents=p.monthly_cents,access_until=p.access_until,revision=p.revision+1,updated_at=now() WHERE agency_id=a.id RETURNING * INTO p;
 after_json:=to_jsonb(p)||jsonb_build_object('agency_status',a.status);
 INSERT INTO dispatchly_private.platform_events(agency_id,actor_id,action,reason,before_state,after_state) VALUES(a.id,auth.uid(),p_action,r,before_json,after_json);
 RETURN jsonb_build_object('ok',true,'agency_id',a.id,'revision',p.revision);
END $$;
REVOKE ALL ON FUNCTION public.dispatchly_platform_context(),public.dispatchly_platform_list(uuid),public.dispatchly_platform_history(uuid),public.dispatchly_platform_change(uuid,integer,text,text,text,bigint,timestamptz) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.dispatchly_platform_context(),public.dispatchly_platform_list(uuid),public.dispatchly_platform_history(uuid),public.dispatchly_platform_change(uuid,integer,text,text,text,bigint,timestamptz) TO authenticated;
-- Plans are templates; editing a plan never silently changes existing subscriptions.
CREATE FUNCTION public.dispatchly_platform_plans() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$ BEGIN
 PERFORM dispatchly_private.require_platform_admin();
 RETURN jsonb_build_object('plans',(SELECT coalesce(jsonb_agg(to_jsonb(p) ORDER BY p.name),'[]'::jsonb) FROM dispatchly_private.platform_plans p));
END $$;
CREATE FUNCTION public.dispatchly_platform_save_plan(p_id uuid,p_revision integer,p_name text,p_monthly_cents bigint,p_enabled boolean) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v dispatchly_private.platform_plans%ROWTYPE; n text:=trim(p_name);
BEGIN
 PERFORM dispatchly_private.require_platform_admin();
 IF n IS NULL OR char_length(n) NOT BETWEEN 1 AND 80 OR p_monthly_cents IS NULL OR p_monthly_cents NOT BETWEEN 0 AND 100000000 OR p_enabled IS NULL OR (p_id IS NULL AND p_revision IS NOT NULL) OR (p_id IS NOT NULL AND p_revision IS NULL) THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid plan'; END IF;
 -- Serialize catalog writes and bound the catalog size; no unbounded list responses.
 LOCK TABLE dispatchly_private.platform_plans IN SHARE ROW EXCLUSIVE MODE;
 IF p_id IS NULL THEN
  IF (SELECT count(*) FROM dispatchly_private.platform_plans)>=100 THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Plan catalog full'; END IF;
  INSERT INTO dispatchly_private.platform_plans(name,monthly_cents,enabled,updated_by) VALUES(n,p_monthly_cents,p_enabled,auth.uid()) RETURNING * INTO v;
 ELSE
  UPDATE dispatchly_private.platform_plans SET name=n,monthly_cents=p_monthly_cents,enabled=p_enabled,revision=revision+1,updated_by=auth.uid(),updated_at=now() WHERE id=p_id AND revision=p_revision RETURNING * INTO v;
  IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Plan changed; refresh'; END IF;
 END IF;
 RETURN jsonb_build_object('ok',true,'id',v.id,'revision',v.revision);
END $$;
CREATE FUNCTION public.dispatchly_platform_record_receipt(p_agency_id uuid,p_reference text,p_amount_cents bigint,p_received_date date) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE ref text:=trim(p_reference); v dispatchly_private.platform_receipts%ROWTYPE;
BEGIN
 PERFORM dispatchly_private.require_platform_admin();
 IF ref IS NULL OR char_length(ref) NOT BETWEEN 1 AND 120 OR p_amount_cents IS NULL OR p_amount_cents NOT BETWEEN 1 AND 100000000 OR p_received_date IS NULL OR NOT isfinite(p_received_date) OR p_received_date>(now() AT TIME ZONE 'UTC')::date THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid receipt'; END IF;
 PERFORM 1 FROM public.agencies WHERE id=p_agency_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Agency unavailable'; END IF;
 SELECT * INTO v FROM dispatchly_private.platform_receipts WHERE agency_id=p_agency_id AND reference=ref;
 IF FOUND THEN
  IF v.amount_cents<>p_amount_cents OR v.received_date<>p_received_date THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Receipt reference already recorded with different details'; END IF;
  RETURN jsonb_build_object('ok',true,'id',v.id,'duplicate',true);
 END IF;
 INSERT INTO dispatchly_private.platform_receipts(agency_id,reference,amount_cents,received_date,recorded_by) VALUES(p_agency_id,ref,p_amount_cents,p_received_date,auth.uid()) RETURNING * INTO v;
 RETURN jsonb_build_object('ok',true,'id',v.id,'duplicate',false);
END $$;
REVOKE ALL ON FUNCTION public.dispatchly_platform_plans(),public.dispatchly_platform_save_plan(uuid,integer,text,bigint,boolean),public.dispatchly_platform_record_receipt(uuid,text,bigint,date) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.dispatchly_platform_plans(),public.dispatchly_platform_save_plan(uuid,integer,text,bigint,boolean),public.dispatchly_platform_record_receipt(uuid,text,bigint,date) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
