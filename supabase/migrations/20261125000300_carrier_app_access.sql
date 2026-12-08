BEGIN;

-- A login is separate from authorization. Membership is specific to the
-- relationship between one agency and one carrier, never an employee role.
CREATE TABLE dispatchly_private.carrier_app_accounts (
    agency_id uuid NOT NULL,
    carrier_id uuid NOT NULL,
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    email text NOT NULL CHECK (length(email) BETWEEN 3 AND 254 AND email = lower(btrim(email))),
    granted_at timestamptz NOT NULL DEFAULT now(),
    revoked_at timestamptz,
    PRIMARY KEY (agency_id, carrier_id, user_id),
    FOREIGN KEY (agency_id, carrier_id) REFERENCES public.agency_carriers (agency_id, carrier_id)
        ON DELETE NO ACTION
);
CREATE INDEX carrier_app_accounts_user_idx
    ON dispatchly_private.carrier_app_accounts (user_id, agency_id, carrier_id);

-- Keep the grant history even if an Auth user is later removed.
CREATE TABLE dispatchly_private.carrier_app_access_events (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    agency_id uuid NOT NULL,
    carrier_id uuid NOT NULL,
    user_id uuid NOT NULL,
    email text NOT NULL,
    actor_id uuid NOT NULL,
    action text NOT NULL CHECK (action IN ('granted', 'revoked')),
    at timestamptz NOT NULL DEFAULT clock_timestamp(),
    FOREIGN KEY (agency_id, carrier_id) REFERENCES public.agency_carriers (agency_id, carrier_id)
        ON DELETE NO ACTION
);
CREATE INDEX carrier_app_access_events_relationship_idx
    ON dispatchly_private.carrier_app_access_events (agency_id, carrier_id, at DESC, id DESC);

ALTER TABLE dispatchly_private.carrier_app_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispatchly_private.carrier_app_access_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON dispatchly_private.carrier_app_accounts, dispatchly_private.carrier_app_access_events
    FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION dispatchly_private.carrier_app_external_user(p_user uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT NOT EXISTS (SELECT 1 FROM public.agency_members m WHERE m.user_id = p_user)
       AND NOT EXISTS (SELECT 1 FROM dispatchly_private.platform_admins a
                       WHERE a.user_id = p_user AND a.enabled);
$$;

-- Staff invitations and agency creation both write agency_members. Reject the
-- same login while it has a live grant, including when writes race one another.
CREATE FUNCTION dispatchly_private.keep_carrier_app_accounts_external()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    PERFORM 1 FROM auth.users WHERE id = NEW.user_id FOR UPDATE;
    IF EXISTS (
        SELECT 1 FROM dispatchly_private.carrier_app_accounts
        WHERE user_id = NEW.user_id AND revoked_at IS NULL
    ) THEN
        RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'Carrier App login must remain separate from agency membership';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER agency_members_keep_carrier_app_accounts_external
    BEFORE INSERT OR UPDATE OF user_id ON public.agency_members
    FOR EACH ROW EXECUTE FUNCTION dispatchly_private.keep_carrier_app_accounts_external();

CREATE FUNCTION dispatchly_private.carrier_app_has_access(p_agency uuid, p_carrier uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT EXISTS (
        SELECT 1
        FROM dispatchly_private.carrier_app_accounts g
        JOIN auth.users u ON u.id = g.user_id
        JOIN public.agency_carriers ac USING (agency_id, carrier_id)
        JOIN public.agencies a ON a.id = g.agency_id
        WHERE g.agency_id = p_agency AND g.carrier_id = p_carrier
          AND g.user_id = (SELECT auth.uid()) AND g.revoked_at IS NULL
          AND NOT coalesce((auth.jwt()->>'is_anonymous') = 'true', false)
          AND u.email_confirmed_at IS NOT NULL AND lower(btrim(u.email)) = g.email
          AND ac.status = 'active' AND a.status = 'active'
          AND dispatchly_private.platform_entitled(g.agency_id)
          AND dispatchly_private.carrier_app_external_user(g.user_id)
    );
$$;

CREATE FUNCTION dispatchly_private.require_carrier_app_access(p_agency uuid, p_carrier uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    IF NOT dispatchly_private.carrier_app_has_access(p_agency, p_carrier) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Carrier workspace access denied';
    END IF;
END;
$$;

CREATE FUNCTION public.dispatchly_carrier_app_workspaces()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
    SELECT jsonb_build_object('workspaces', coalesce(jsonb_agg(jsonb_build_object(
        'agency_id', g.agency_id, 'agency_name', a.name,
        'carrier_id', g.carrier_id, 'carrier_name', c.legal_name
    ) ORDER BY a.name, c.legal_name, a.id, c.id), '[]'::jsonb))
    FROM dispatchly_private.carrier_app_accounts g
    JOIN public.agencies a ON a.id = g.agency_id
    JOIN public.carriers c ON c.id = g.carrier_id
    WHERE g.user_id = (SELECT auth.uid()) AND g.revoked_at IS NULL
      AND dispatchly_private.carrier_app_has_access(g.agency_id, g.carrier_id);
$$;

CREATE FUNCTION public.dispatchly_carrier_app_workspace(p_agency uuid, p_carrier uuid)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    PERFORM dispatchly_private.require_carrier_app_access(p_agency, p_carrier);
    RETURN true;
END;
$$;

CREATE FUNCTION dispatchly_private.require_carrier_app_manager(p_agency uuid, p_carrier uuid)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    IF NOT dispatchly_private.has_role(p_agency, ARRAY['owner','manager']::text[]) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Carrier App access management denied';
    END IF;
    IF NOT dispatchly_private.can_access_carrier(p_agency, p_carrier) THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Carrier relationship unavailable';
    END IF;
END;
$$;

CREATE FUNCTION public.dispatchly_carrier_app_access_list(p_agency uuid, p_carrier uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
    PERFORM dispatchly_private.require_carrier_app_manager(p_agency, p_carrier);
    RETURN jsonb_build_object(
        'accounts', (SELECT coalesce(jsonb_agg(jsonb_build_object(
            'user_id', g.user_id, 'email', g.email, 'granted_at', g.granted_at, 'revoked_at', g.revoked_at,
            'status', CASE WHEN g.revoked_at IS NOT NULL THEN 'revoked'
                           WHEN ac.status <> 'active' OR u.email_confirmed_at IS NULL
                             OR lower(btrim(u.email)) IS DISTINCT FROM g.email
                             OR NOT dispatchly_private.carrier_app_external_user(g.user_id)
                           THEN 'unavailable' ELSE 'active' END
        ) ORDER BY g.email, g.user_id), '[]'::jsonb)
        FROM dispatchly_private.carrier_app_accounts g
        JOIN public.agency_carriers ac USING (agency_id, carrier_id)
        JOIN auth.users u ON u.id = g.user_id
        WHERE g.agency_id = p_agency AND g.carrier_id = p_carrier),
        'history', (SELECT coalesce(jsonb_agg(jsonb_build_object(
            'user_id', e.user_id, 'email', e.email, 'actor_id', e.actor_id, 'action', e.action, 'at', e.at
        ) ORDER BY e.at DESC, e.id DESC), '[]'::jsonb)
        FROM (SELECT * FROM dispatchly_private.carrier_app_access_events
              WHERE agency_id = p_agency AND carrier_id = p_carrier
              ORDER BY at DESC, id DESC LIMIT 100) e)
    );
END;
$$;

CREATE FUNCTION public.dispatchly_carrier_app_access_grant(p_agency uuid, p_carrier uuid, p_email text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    target_email text := lower(btrim(p_email));
    target_users uuid[];
    changed_user uuid;
BEGIN
    PERFORM dispatchly_private.require_carrier_app_manager(p_agency, p_carrier);
    IF target_email IS NULL OR length(target_email) > 254
       OR target_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'Enter a valid carrier email address';
    END IF;
    -- Serialize grants, revocations and relationship deletion.
    PERFORM 1 FROM public.agency_carriers
        WHERE agency_id = p_agency AND carrier_id = p_carrier AND status = 'active' FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Active carrier relationship unavailable';
    END IF;
    PERFORM dispatchly_private.require_carrier_app_manager(p_agency, p_carrier);
    SELECT array_agg(u.id) INTO target_users
    FROM auth.users u
    WHERE lower(btrim(u.email)) = target_email AND u.email_confirmed_at IS NOT NULL;
    IF coalesce(cardinality(target_users), 0) <> 1 THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Eligible confirmed carrier account unavailable';
    END IF;
    PERFORM 1 FROM auth.users WHERE id = target_users[1] AND email_confirmed_at IS NOT NULL
        AND lower(btrim(email)) = target_email FOR UPDATE;
    IF NOT FOUND OR NOT dispatchly_private.carrier_app_external_user(target_users[1]) THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Eligible confirmed carrier account unavailable';
    END IF;

    INSERT INTO dispatchly_private.carrier_app_accounts AS g (agency_id, carrier_id, user_id, email)
        VALUES (p_agency, p_carrier, target_users[1], target_email)
    ON CONFLICT (agency_id, carrier_id, user_id)
        DO UPDATE SET email = excluded.email, granted_at = clock_timestamp(), revoked_at = NULL
        WHERE g.revoked_at IS NOT NULL OR g.email IS DISTINCT FROM excluded.email
    RETURNING user_id INTO changed_user;

    IF changed_user IS NOT NULL THEN
        INSERT INTO dispatchly_private.carrier_app_access_events
            (agency_id, carrier_id, user_id, email, actor_id, action)
        VALUES (p_agency, p_carrier, changed_user, target_email, auth.uid(), 'granted');
    END IF;
    RETURN public.dispatchly_carrier_app_access_list(p_agency, p_carrier);
END;
$$;

CREATE FUNCTION public.dispatchly_carrier_app_access_revoke(p_agency uuid, p_carrier uuid, p_user uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
    changed_email text;
BEGIN
    PERFORM dispatchly_private.require_carrier_app_manager(p_agency, p_carrier);
    PERFORM 1 FROM public.agency_carriers
        WHERE agency_id = p_agency AND carrier_id = p_carrier FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Carrier relationship unavailable';
    END IF;
    PERFORM dispatchly_private.require_carrier_app_manager(p_agency, p_carrier);
    UPDATE dispatchly_private.carrier_app_accounts SET revoked_at = clock_timestamp()
    WHERE agency_id = p_agency AND carrier_id = p_carrier AND user_id = p_user AND revoked_at IS NULL
    RETURNING email INTO changed_email;
    IF changed_email IS NOT NULL THEN
        INSERT INTO dispatchly_private.carrier_app_access_events
            (agency_id, carrier_id, user_id, email, actor_id, action)
        VALUES (p_agency, p_carrier, p_user, changed_email, auth.uid(), 'revoked');
    ELSIF NOT EXISTS (SELECT 1 FROM dispatchly_private.carrier_app_accounts
                      WHERE agency_id = p_agency AND carrier_id = p_carrier AND user_id = p_user) THEN
        RAISE EXCEPTION USING ERRCODE = 'P0002', MESSAGE = 'Carrier app account unavailable';
    END IF;
    RETURN public.dispatchly_carrier_app_access_list(p_agency, p_carrier);
END;
$$;

REVOKE ALL ON FUNCTION dispatchly_private.carrier_app_external_user(uuid),
    dispatchly_private.keep_carrier_app_accounts_external(),
    dispatchly_private.carrier_app_has_access(uuid, uuid),
    dispatchly_private.require_carrier_app_access(uuid, uuid),
    dispatchly_private.require_carrier_app_manager(uuid, uuid)
    FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.dispatchly_carrier_app_workspaces(),
    public.dispatchly_carrier_app_workspace(uuid, uuid),
    public.dispatchly_carrier_app_access_list(uuid, uuid),
    public.dispatchly_carrier_app_access_grant(uuid, uuid, text),
    public.dispatchly_carrier_app_access_revoke(uuid, uuid, uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.dispatchly_carrier_app_workspaces(),
    public.dispatchly_carrier_app_workspace(uuid, uuid),
    public.dispatchly_carrier_app_access_list(uuid, uuid),
    public.dispatchly_carrier_app_access_grant(uuid, uuid, text),
    public.dispatchly_carrier_app_access_revoke(uuid, uuid, uuid)
    TO authenticated;

-- The restrictive relationship FKs cooperate with the existing safe-delete
-- transaction and retain access history even after revocation or Auth deletion.
NOTIFY pgrst, 'reload schema';
COMMIT;
