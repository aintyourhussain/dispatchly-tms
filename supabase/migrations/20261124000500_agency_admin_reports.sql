-- Development release: confirmed-email onboarding, owner-managed team, reports.
-- Existing operational RLS and billing guards are retained.
BEGIN;
DO $$ BEGIN
 IF to_regprocedure('dispatchly_private.has_role(uuid,text[])') IS NULL
 OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='invoices' AND column_name='recorded_payment_cents') THEN
  RAISE EXCEPTION 'Install existing Auth/RLS and B6 migrations first';
 END IF;
 IF EXISTS (SELECT 1 FROM unnest(ARRAY['agencies','agency_members','dispatcher_assignments']) AS t(name)
 CROSS JOIN unnest(ARRAY['INSERT','UPDATE','DELETE','TRUNCATE']) AS p(priv)
 CROSS JOIN unnest(ARRAY['anon','authenticated']) AS r(role_name)
 WHERE has_table_privilege(r.role_name,'public.'||t.name,p.priv)) THEN
  RAISE EXCEPTION 'Unexpected direct membership write privilege';
 END IF;
END $$;
CREATE TABLE dispatchly_private.team_invites (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), agency_id uuid NOT NULL REFERENCES public.agencies(id),
 email text NOT NULL, role text NOT NULL CHECK(role IN ('manager','dispatcher','accountant','viewer')),
 code_hash bytea NOT NULL UNIQUE, created_by uuid NOT NULL REFERENCES auth.users(id),
 created_at timestamptz NOT NULL DEFAULT now(), expires_at timestamptz NOT NULL,
 consumed_at timestamptz, revoked_at timestamptz
);
CREATE INDEX team_invites_agency_idx ON dispatchly_private.team_invites(agency_id,created_at DESC);
CREATE TABLE dispatchly_private.team_events (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), agency_id uuid NOT NULL REFERENCES public.agencies(id),
 actor_id uuid NOT NULL REFERENCES auth.users(id), action text NOT NULL, detail jsonb NOT NULL,
 created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE dispatchly_private.team_invites ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispatchly_private.team_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON dispatchly_private.team_invites,dispatchly_private.team_events FROM PUBLIC,anon,authenticated;

CREATE FUNCTION dispatchly_private.confirmed_email() RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE e text;
BEGIN
 SELECT lower(trim(u.email)) INTO e FROM auth.users u WHERE u.id=auth.uid() AND u.email_confirmed_at IS NOT NULL;
 IF e IS NULL OR e='' THEN RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Confirmed email required'; END IF;
 RETURN e;
END $$;
CREATE FUNCTION dispatchly_private.lock_team_owner(a uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF auth.uid() IS NULL OR NOT coalesce(dispatchly_private.has_role(a,ARRAY['owner']),false) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Owner permission required'; END IF;
 PERFORM 1 FROM public.agencies WHERE id=a AND status='active' FOR UPDATE;
 IF NOT FOUND OR NOT coalesce(dispatchly_private.has_role(a,ARRAY['owner']),false) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Owner permission required'; END IF;
END $$;
CREATE FUNCTION dispatchly_private.team_log(a uuid,act text,d jsonb) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$
 INSERT INTO dispatchly_private.team_events(agency_id,actor_id,action,detail) VALUES(a,auth.uid(),act,d);
$$;
REVOKE ALL ON FUNCTION dispatchly_private.confirmed_email(),dispatchly_private.lock_team_owner(uuid),dispatchly_private.team_log(uuid,text,jsonb) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.dispatchly_create_agency(p_name text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=gen_random_uuid(); n text:=trim(p_name);
BEGIN
 PERFORM dispatchly_private.confirmed_email();
 IF n IS NULL OR char_length(n) NOT BETWEEN 2 AND 120 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid agency name'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(auth.uid()::text,0));
 IF EXISTS (SELECT 1 FROM public.agency_members WHERE user_id=auth.uid()) THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Existing members cannot self-create another agency'; END IF;
 INSERT INTO public.agencies(id,name,slug,status) VALUES(a,n,'agency-'||a::text,'active');
 INSERT INTO public.agency_members(agency_id,user_id,role,status) VALUES(a,auth.uid(),'owner','active');
 PERFORM dispatchly_private.team_log(a,'agency_created','{}'::jsonb);
 RETURN jsonb_build_object('agency_id',a);
END $$;
CREATE FUNCTION public.dispatchly_create_team_invite(p_agency_id uuid,p_email text,p_role text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE e text:=lower(trim(p_email)); c text:=replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-',''); i uuid; expiry timestamptz:=now()+interval '7 days';
BEGIN
 PERFORM dispatchly_private.lock_team_owner(p_agency_id);
 IF e IS NULL OR char_length(e)>254 OR e !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' OR p_role IS NULL OR p_role NOT IN ('manager','dispatcher','accountant','viewer') THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid invitation'; END IF;
 IF EXISTS (SELECT 1 FROM public.agency_members m JOIN auth.users u ON u.id=m.user_id WHERE m.agency_id=p_agency_id AND lower(u.email)=e) THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='User is already a member; manage their role instead'; END IF;
 UPDATE dispatchly_private.team_invites SET revoked_at=now() WHERE agency_id=p_agency_id AND email=e AND consumed_at IS NULL AND revoked_at IS NULL;
 INSERT INTO dispatchly_private.team_invites(agency_id,email,role,code_hash,created_by,expires_at) VALUES(p_agency_id,e,p_role,sha256(convert_to(c,'UTF8')),auth.uid(),expiry) RETURNING id INTO i;
 PERFORM dispatchly_private.team_log(p_agency_id,'invite_created',jsonb_build_object('invite_id',i,'role',p_role));
 RETURN jsonb_build_object('id',i,'code',c,'expires_at',expiry);
END $$;
CREATE FUNCTION public.dispatchly_accept_team_invite(p_code text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE e text:=dispatchly_private.confirmed_email(); v dispatchly_private.team_invites%ROWTYPE; a uuid;
BEGIN
 IF p_code IS NULL OR p_code !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid invitation'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(auth.uid()::text,0));
 SELECT agency_id INTO a FROM dispatchly_private.team_invites WHERE code_hash=sha256(convert_to(p_code,'UTF8')) AND email=e;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Invitation unavailable'; END IF;
 PERFORM 1 FROM public.agencies WHERE id=a AND status='active' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Invitation unavailable'; END IF;
 SELECT * INTO v FROM dispatchly_private.team_invites WHERE code_hash=sha256(convert_to(p_code,'UTF8')) AND email=e AND agency_id=a AND consumed_at IS NULL AND revoked_at IS NULL AND expires_at>now() FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Invitation unavailable'; END IF;
 IF EXISTS (SELECT 1 FROM public.agency_members WHERE agency_id=a AND user_id=auth.uid()) THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Membership already exists'; END IF;
 INSERT INTO public.agency_members(agency_id,user_id,role,status) VALUES(a,auth.uid(),v.role,'active');
 UPDATE dispatchly_private.team_invites SET consumed_at=now() WHERE id=v.id;
 PERFORM dispatchly_private.team_log(a,'invite_accepted',jsonb_build_object('invite_id',v.id,'role',v.role));
 RETURN jsonb_build_object('agency_id',a);
END $$;
CREATE FUNCTION public.dispatchly_team_settings(p_agency_id uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NOT coalesce(dispatchly_private.has_role(p_agency_id,ARRAY['owner']),false) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Owner permission required'; END IF;
 RETURN jsonb_build_object(
 'members',(SELECT coalesce(jsonb_agg(jsonb_build_object('user_id',m.user_id,'email',u.email,'role',m.role,'status',m.status,'carrier_ids',(SELECT coalesce(jsonb_agg(d.carrier_id),'[]'::jsonb) FROM public.dispatcher_assignments d WHERE d.agency_id=m.agency_id AND d.user_id=m.user_id)) ORDER BY m.created_at),'[]'::jsonb) FROM public.agency_members m JOIN auth.users u ON u.id=m.user_id WHERE m.agency_id=p_agency_id),
 'invites',(SELECT coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) FROM (SELECT id,email,role,expires_at FROM dispatchly_private.team_invites WHERE agency_id=p_agency_id AND consumed_at IS NULL AND revoked_at IS NULL AND expires_at>now() ORDER BY created_at DESC LIMIT 100) x),
 'events',(SELECT coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) FROM (SELECT actor_id,action,detail,created_at FROM dispatchly_private.team_events WHERE agency_id=p_agency_id ORDER BY created_at DESC LIMIT 50) x));
END $$;
CREATE FUNCTION public.dispatchly_update_team_member(p_agency_id uuid,p_user_id uuid,p_role text,p_status text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE old_role text;
BEGIN
 PERFORM dispatchly_private.lock_team_owner(p_agency_id);
 IF p_role IS NULL OR p_role NOT IN ('manager','dispatcher','accountant','viewer') OR p_status IS NULL OR p_status NOT IN ('active','inactive') OR p_user_id=auth.uid() THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid role or protected membership'; END IF;
 SELECT role INTO old_role FROM public.agency_members WHERE agency_id=p_agency_id AND user_id=p_user_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Member not found'; END IF;
 IF old_role='owner' THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Owner membership is protected'; END IF;
 UPDATE public.agency_members SET role=p_role,status=p_status WHERE agency_id=p_agency_id AND user_id=p_user_id;
 IF p_role<>'dispatcher' OR p_status<>'active' THEN DELETE FROM public.dispatcher_assignments WHERE agency_id=p_agency_id AND user_id=p_user_id; END IF;
 PERFORM dispatchly_private.team_log(p_agency_id,'member_updated',jsonb_build_object('user_id',p_user_id,'role',p_role,'status',p_status));
 RETURN jsonb_build_object('ok',true);
END $$;
CREATE FUNCTION public.dispatchly_set_dispatcher_carrier(p_agency_id uuid,p_user_id uuid,p_carrier_id uuid,p_assigned boolean) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 PERFORM dispatchly_private.lock_team_owner(p_agency_id);
 IF p_assigned IS NULL OR NOT EXISTS (SELECT 1 FROM public.agency_members WHERE agency_id=p_agency_id AND user_id=p_user_id AND role='dispatcher' AND status='active') THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Active dispatcher required'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.agency_carriers WHERE agency_id=p_agency_id AND carrier_id=p_carrier_id AND (NOT p_assigned OR status='active')) THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Carrier not found'; END IF;
 IF p_assigned THEN INSERT INTO public.dispatcher_assignments(agency_id,user_id,carrier_id) VALUES(p_agency_id,p_user_id,p_carrier_id) ON CONFLICT DO NOTHING;
 ELSE DELETE FROM public.dispatcher_assignments WHERE agency_id=p_agency_id AND user_id=p_user_id AND carrier_id=p_carrier_id; END IF;
 PERFORM dispatchly_private.team_log(p_agency_id,'dispatcher_assignment',jsonb_build_object('user_id',p_user_id,'carrier_id',p_carrier_id,'assigned',p_assigned));
 RETURN jsonb_build_object('ok',true);
END $$;
CREATE FUNCTION public.dispatchly_revoke_team_invite(p_agency_id uuid,p_invite_id uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 PERFORM dispatchly_private.lock_team_owner(p_agency_id);
 UPDATE dispatchly_private.team_invites SET revoked_at=now() WHERE agency_id=p_agency_id AND id=p_invite_id AND consumed_at IS NULL AND revoked_at IS NULL;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Invitation unavailable'; END IF;
 PERFORM dispatchly_private.team_log(p_agency_id,'invite_revoked',jsonb_build_object('invite_id',p_invite_id));
 RETURN jsonb_build_object('ok',true);
END $$;
CREATE FUNCTION public.dispatchly_rename_agency(p_agency_id uuid,p_name text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE n text:=trim(p_name);
BEGIN
 PERFORM dispatchly_private.lock_team_owner(p_agency_id);
 IF n IS NULL OR char_length(n) NOT BETWEEN 2 AND 120 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid agency name'; END IF;
 UPDATE public.agencies SET name=n WHERE id=p_agency_id;
 PERFORM dispatchly_private.team_log(p_agency_id,'agency_renamed',jsonb_build_object('name',n));
 RETURN jsonb_build_object('name',n);
END $$;

-- Full-agency cohort report, not limited to the workspace's 100 rows.
-- Security INVOKER retains existing RLS. All cents returned as decimal strings for exact exports.
CREATE FUNCTION public.dispatchly_billing_report(p_agency_id uuid,p_start date,p_end date) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path='' AS $$
DECLARE result jsonb;
BEGIN
 IF NOT coalesce(dispatchly_private.has_role(p_agency_id,ARRAY['owner','manager','accountant']),false) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Finance role required'; END IF;
 IF p_start IS NULL OR p_end IS NULL OR p_end<p_start OR p_end-p_start>365 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Choose a report period of up to 366 days'; END IF;
 WITH inv AS (SELECT * FROM public.invoices WHERE agency_id=p_agency_id AND period_end BETWEEN p_start AND p_end),
 grouped AS (SELECT i.carrier_id,coalesce(c.legal_name,i.carrier_id::text) carrier_name,
 count(*) FILTER(WHERE i.status='draft') draft_count,
 count(*) FILTER(WHERE i.status='issued') issued_count,
 count(*) FILTER(WHERE i.status='paid') paid_count,
 count(*) FILTER(WHERE i.status='void') void_count,
 coalesce(sum(i.fee_cents) FILTER(WHERE i.status='draft'),0)::text draft_cents,
 coalesce(sum(i.fee_cents) FILTER(WHERE i.status IN ('issued','paid')),0)::text issued_cents,
 coalesce(sum(i.recorded_payment_cents) FILTER(WHERE i.status IN ('issued','paid')),0)::text recorded_cents,
 coalesce(sum(i.fee_cents-i.recorded_payment_cents) FILTER(WHERE i.status='issued' AND i.recorded_payment_cents IS NOT NULL),0)::text outstanding_cents,
 count(*) FILTER(WHERE i.status IN ('issued','paid') AND i.recorded_payment_cents IS NULL) unknown_balance_count
 FROM inv i LEFT JOIN public.carriers c ON c.id=i.carrier_id GROUP BY i.carrier_id,c.legal_name),
 load_counts AS (SELECT count(*) total, count(*) FILTER(WHERE status='delivered') delivered, count(*) FILTER(WHERE status='delivered' AND pod_status='verified') pod_verified, coalesce(sum(gross_cents) FILTER(WHERE status='delivered'),0)::text delivered_gross_cents FROM public.loads WHERE agency_id=p_agency_id AND delivery_date BETWEEN p_start AND p_end)
 SELECT jsonb_build_object('start',p_start,'end',p_end,'rows',(SELECT coalesce(jsonb_agg(to_jsonb(g) ORDER BY g.carrier_name,g.carrier_id),'[]'::jsonb) FROM grouped g),'loads',(SELECT to_jsonb(l) FROM load_counts l)) INTO result;
 RETURN result;
END $$;
DO $$ DECLARE sig text; BEGIN
 FOREACH sig IN ARRAY ARRAY[
 'public.dispatchly_create_agency(text)','public.dispatchly_create_team_invite(uuid,text,text)','public.dispatchly_accept_team_invite(text)','public.dispatchly_team_settings(uuid)','public.dispatchly_update_team_member(uuid,uuid,text,text)','public.dispatchly_set_dispatcher_carrier(uuid,uuid,uuid,boolean)','public.dispatchly_revoke_team_invite(uuid,uuid)','public.dispatchly_rename_agency(uuid,text)','public.dispatchly_billing_report(uuid,date,date)'] LOOP
 EXECUTE 'REVOKE ALL ON FUNCTION '||sig||' FROM PUBLIC,anon,authenticated';
 EXECUTE 'GRANT EXECUTE ON FUNCTION '||sig||' TO authenticated';
 END LOOP;
END $$;
NOTIFY pgrst,'reload schema';
COMMIT;
