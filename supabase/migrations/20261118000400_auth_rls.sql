
-- DISPATCHLY TMS: PHASE 1 TASK 5D
-- Read-only multi-agency authorization
-- Development project only.

BEGIN;

-- Refuse to overwrite existing policies.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename = ANY (ARRAY[
              'agencies', 'agency_members', 'carriers',
              'agency_carriers', 'dispatcher_assignments',
              'brokers', 'drivers', 'trucks', 'loads',
              'invoices', 'invoice_lines',
              'load_events', 'documents'
          ])
    ) THEN
        RAISE EXCEPTION
          'Existing RLS policies detected. Review before applying.';
    END IF;
END;
$$;

-- Internal authorization functions.
CREATE SCHEMA IF NOT EXISTS dispatchly_private;

REVOKE ALL ON SCHEMA dispatchly_private
FROM PUBLIC, anon;

GRANT USAGE ON SCHEMA dispatchly_private
TO authenticated;

-- Is this user an active member of an active agency?
CREATE FUNCTION dispatchly_private.is_member(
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
    );
$$;

-- Does this user hold a permitted agency role?
CREATE FUNCTION dispatchly_private.has_role(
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
          AND m.role = ANY(p_roles)
    );
$$;

-- Can this user see a specific agency-carrier pair?
CREATE FUNCTION dispatchly_private.can_access_carrier(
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

-- Carrier identities are shared, but visible
-- only through an authorized agency relationship.
CREATE FUNCTION dispatchly_private.can_see_carrier(
    p_carrier UUID
)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.agency_carriers ac
        WHERE ac.carrier_id = p_carrier
          AND dispatchly_private.can_access_carrier(
              ac.agency_id, ac.carrier_id
          )
    );
$$;

-- No public execution of privileged helpers.
REVOKE ALL ON ALL FUNCTIONS
IN SCHEMA dispatchly_private
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
    dispatchly_private.is_member(UUID),
    dispatchly_private.has_role(UUID, TEXT[]),
    dispatchly_private.can_access_carrier(UUID, UUID),
    dispatchly_private.can_see_carrier(UUID)
TO authenticated;

-- Apply least-privilege database grants.
REVOKE ALL ON TABLE
    public.agencies,
    public.agency_members,
    public.carriers,
    public.agency_carriers,
    public.dispatcher_assignments,
    public.brokers,
    public.drivers,
    public.trucks,
    public.loads,
    public.invoices,
    public.invoice_lines,
    public.load_events,
    public.documents
FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE
    public.agencies,
    public.agency_members,
    public.carriers,
    public.agency_carriers,
    public.dispatcher_assignments,
    public.brokers,
    public.drivers,
    public.trucks,
    public.loads,
    public.invoices,
    public.invoice_lines,
    public.load_events,
    public.documents
TO authenticated;

-- All 13 tables must keep RLS enabled.
ALTER TABLE public.agencies ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.agency_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.carriers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.agency_carriers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dispatcher_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.brokers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.drivers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.trucks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.loads ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.invoices ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.invoice_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.load_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.documents ENABLE ROW LEVEL SECURITY;

-- Agency identity
CREATE POLICY agency_read
ON public.agencies FOR SELECT
TO authenticated
USING (dispatchly_private.is_member(id));

-- Own membership, or agency management viewing staff.
CREATE POLICY members_read
ON public.agency_members FOR SELECT
TO authenticated
USING (
    (
        user_id = (SELECT auth.uid())
        AND dispatchly_private.is_member(agency_id)
    )
    OR dispatchly_private.has_role(
        agency_id, ARRAY['owner', 'manager']
    )
);

CREATE POLICY dispatcher_assignments_read
ON public.dispatcher_assignments FOR SELECT
TO authenticated
USING (
    (
        user_id = (SELECT auth.uid())
        AND dispatchly_private.is_member(agency_id)
    )
    OR dispatchly_private.has_role(
        agency_id, ARRAY['owner', 'manager']
    )
);

CREATE POLICY carriers_read
ON public.carriers FOR SELECT
TO authenticated
USING (dispatchly_private.can_see_carrier(id));

CREATE POLICY agency_carriers_read
ON public.agency_carriers FOR SELECT
TO authenticated
USING (
    dispatchly_private.can_access_carrier(
        agency_id, carrier_id
    )
);

-- Brokers are agency-wide contacts.
CREATE POLICY brokers_read
ON public.brokers FOR SELECT
TO authenticated
USING (
    dispatchly_private.has_role(
        agency_id,
        ARRAY['owner', 'manager', 'dispatcher', 'accountant']
    )
);

-- Operational records are carrier-scoped.
CREATE POLICY drivers_read
ON public.drivers FOR SELECT
TO authenticated
USING (
    dispatchly_private.can_access_carrier(
        agency_id, carrier_id
    )
);

CREATE POLICY trucks_read
ON public.trucks FOR SELECT
TO authenticated
USING (
    dispatchly_private.can_access_carrier(
        agency_id, carrier_id
    )
);

CREATE POLICY loads_read
ON public.loads FOR SELECT
TO authenticated
USING (
    dispatchly_private.can_access_carrier(
        agency_id, carrier_id
    )
);

CREATE POLICY events_read
ON public.load_events FOR SELECT
TO authenticated
USING (
    dispatchly_private.can_access_carrier(
        agency_id, carrier_id
    )
);

CREATE POLICY documents_read
ON public.documents FOR SELECT
TO authenticated
USING (
    dispatchly_private.can_access_carrier(
        agency_id, carrier_id
    )
);

-- Financial information is limited to management
-- and accountants, not ordinary dispatchers.
CREATE POLICY invoices_read
ON public.invoices FOR SELECT
TO authenticated
USING (
    dispatchly_private.has_role(
        agency_id,
        ARRAY['owner', 'manager', 'accountant']
    )
);

CREATE POLICY invoice_lines_read
ON public.invoice_lines FOR SELECT
TO authenticated
USING (
    dispatchly_private.has_role(
        agency_id,
        ARRAY['owner', 'manager', 'accountant']
    )
);

-- No INSERT, UPDATE, or DELETE policies.
-- Browser writes remain disabled in this phase.

COMMIT;

