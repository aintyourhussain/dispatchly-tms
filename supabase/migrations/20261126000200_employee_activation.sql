BEGIN;

ALTER TABLE dispatchly_private.team_invites
    ADD COLUMN employee_name text,
    ADD COLUMN employee_carrier_ids uuid[] NOT NULL DEFAULT '{}';
ALTER TABLE public.agency_members ADD COLUMN employee_name text;

CREATE FUNCTION public.dispatchly_prepare_employee(p_agency_id uuid, p_email text, p_name text,
    p_role text, p_carrier_ids uuid[])
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    email_address text := lower(btrim(p_email));
    full_name text := btrim(p_name);
    code text := replace(gen_random_uuid()::text,'-','') || replace(gen_random_uuid()::text,'-','');
    invite_id uuid;
BEGIN
    PERFORM 1 FROM public.agencies WHERE id = p_agency_id AND status = 'active' FOR UPDATE;
    IF NOT FOUND OR NOT coalesce(dispatchly_private.has_role(p_agency_id, ARRAY['owner','manager']), false)
       OR (p_role = 'manager' AND NOT coalesce(dispatchly_private.has_role(p_agency_id, ARRAY['owner']), false)) THEN
        RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Employee provisioning denied';
    END IF;
    IF email_address IS NULL OR length(email_address) > 254
       OR email_address !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
       OR full_name IS NULL OR length(full_name) NOT BETWEEN 2 AND 120
       OR p_role IS NULL OR p_role NOT IN ('manager','dispatcher','accountant','viewer')
       OR p_carrier_ids IS NULL OR cardinality(p_carrier_ids) > 100
       OR (p_role <> 'dispatcher' AND cardinality(p_carrier_ids) <> 0)
       OR EXISTS (SELECT 1 FROM unnest(p_carrier_ids) id WHERE NOT EXISTS (
            SELECT 1 FROM public.agency_carriers c WHERE c.agency_id = p_agency_id
              AND c.carrier_id = id AND c.status = 'active'
       )) THEN
        RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='Invalid employee or carrier selection';
    END IF;
    IF EXISTS (SELECT 1 FROM public.agency_members m JOIN auth.users u ON u.id = m.user_id
               WHERE m.agency_id = p_agency_id AND lower(u.email) = email_address)
       OR EXISTS (SELECT 1 FROM dispatchly_private.team_invites i
               WHERE i.agency_id = p_agency_id AND i.email = email_address
                 AND i.consumed_at IS NULL AND i.revoked_at IS NULL AND i.expires_at > now()) THEN
        RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Employee or pending invitation already exists';
    END IF;
    IF (SELECT count(*) FROM dispatchly_private.team_invites
        WHERE agency_id = p_agency_id AND employee_name IS NOT NULL AND created_at > now() - interval '1 day') >= 25 THEN
        RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Employee setup limit reached';
    END IF;
    INSERT INTO dispatchly_private.team_invites(agency_id,email,role,code_hash,created_by,expires_at,
        employee_name,employee_carrier_ids)
    VALUES(p_agency_id,email_address,p_role,sha256(convert_to(code,'UTF8')),auth.uid(),now()+interval '7 days',
        full_name,p_carrier_ids) RETURNING id INTO invite_id;
    PERFORM dispatchly_private.team_log(p_agency_id,'employee_setup_requested',
        jsonb_build_object('invite_id',invite_id,'role',p_role));
    RETURN jsonb_build_object('id',invite_id,'code',code);
END;
$$;

CREATE OR REPLACE FUNCTION public.dispatchly_accept_team_invite(p_code text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE
    email_address text := dispatchly_private.confirmed_email();
    invitation dispatchly_private.team_invites%ROWTYPE;
    agency uuid;
BEGIN
    IF p_code IS NULL OR p_code !~ '^[0-9a-f]{64}$' THEN
        RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid invitation';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(auth.uid()::text,0));
    SELECT i.agency_id INTO agency FROM dispatchly_private.team_invites i
     WHERE i.code_hash=sha256(convert_to(p_code,'UTF8')) AND i.email=email_address;
    IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Invitation unavailable'; END IF;
    PERFORM 1 FROM public.agencies a WHERE a.id=agency AND a.status='active'
      AND dispatchly_private.platform_entitled(agency) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Invitation unavailable'; END IF;
    SELECT i.* INTO invitation FROM dispatchly_private.team_invites i WHERE i.agency_id=agency
      AND i.code_hash=sha256(convert_to(p_code,'UTF8')) AND i.email=email_address
      AND i.consumed_at IS NULL AND i.revoked_at IS NULL AND i.expires_at>now() FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Invitation unavailable'; END IF;
    IF EXISTS (SELECT 1 FROM public.agency_members m WHERE m.agency_id=agency AND m.user_id=auth.uid()) THEN
        RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Membership already exists';
    END IF;
    IF invitation.employee_name IS NOT NULL THEN
        IF NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id=auth.uid() AND nullif(u.encrypted_password,'') IS NOT NULL)
           OR NOT EXISTS (SELECT 1 FROM public.agency_members m WHERE m.agency_id=agency
             AND m.user_id=invitation.created_by AND m.status='active'
             AND (m.role='owner' OR (m.role='manager' AND invitation.role<>'manager'))) THEN
            RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Employee setup unavailable';
        END IF;
        IF EXISTS (SELECT 1 FROM unnest(invitation.employee_carrier_ids) id WHERE NOT EXISTS (
             SELECT 1 FROM public.agency_carriers c WHERE c.agency_id=agency AND c.carrier_id=id AND c.status='active'
        )) THEN
            RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Carrier assignment has changed';
        END IF;
    END IF;
    INSERT INTO public.agency_members(agency_id,user_id,role,status,employee_name)
    VALUES(agency,auth.uid(),invitation.role,'active',invitation.employee_name);
    IF invitation.role='dispatcher' THEN
        INSERT INTO public.dispatcher_assignments(agency_id,user_id,carrier_id)
        SELECT DISTINCT agency,auth.uid(),id FROM unnest(invitation.employee_carrier_ids) id
        ON CONFLICT DO NOTHING;
    END IF;
    UPDATE dispatchly_private.team_invites SET consumed_at=now() WHERE id=invitation.id;
    PERFORM dispatchly_private.team_log(agency,'invite_accepted',jsonb_build_object('invite_id',invitation.id));
    RETURN jsonb_build_object('agency_id',agency);
END;
$$;

CREATE FUNCTION public.dispatchly_employee_directory(p_agency_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
BEGIN
    IF NOT coalesce(dispatchly_private.has_role(p_agency_id, ARRAY['owner','manager']),false) THEN
        RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Team permission required';
    END IF;
    RETURN jsonb_build_object(
        'members',(SELECT coalesce(jsonb_agg(jsonb_build_object(
            'user_id',m.user_id,'name',m.employee_name,'email',u.email,'role',m.role,'status',m.status,
            'created_at',m.created_at,
            'carrier_ids',(SELECT coalesce(jsonb_agg(d.carrier_id),'[]'::jsonb)
                FROM public.dispatcher_assignments d WHERE d.agency_id=m.agency_id AND d.user_id=m.user_id)
        ) ORDER BY m.created_at),'[]'::jsonb) FROM public.agency_members m JOIN auth.users u ON u.id=m.user_id
        WHERE m.agency_id=p_agency_id),
        'invites',(SELECT coalesce(jsonb_agg(to_jsonb(i)),'[]'::jsonb) FROM (
            SELECT id,email,role,expires_at FROM dispatchly_private.team_invites
            WHERE agency_id=p_agency_id AND consumed_at IS NULL AND revoked_at IS NULL AND expires_at>now()
            ORDER BY created_at DESC LIMIT 100) i),
        'events',(SELECT coalesce(jsonb_agg(to_jsonb(e)),'[]'::jsonb) FROM (
            SELECT actor_id,action,created_at FROM dispatchly_private.team_events
            WHERE agency_id=p_agency_id ORDER BY created_at DESC LIMIT 50) e));
END;
$$;

REVOKE ALL ON FUNCTION public.dispatchly_prepare_employee(uuid,text,text,text,uuid[]),
    public.dispatchly_employee_directory(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.dispatchly_prepare_employee(uuid,text,text,text,uuid[]),
    public.dispatchly_employee_directory(uuid) TO authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;
