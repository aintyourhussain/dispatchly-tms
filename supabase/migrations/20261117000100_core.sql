
-- Dispatchly TMS: Core Multi-Company Schema
-- Target: NEW Supabase development project only.

BEGIN;

-- 1. Dispatch agencies
CREATE TABLE public.agencies (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL,
    slug TEXT NOT NULL UNIQUE,
    status TEXT NOT NULL DEFAULT 'active'
        CHECK (status IN ('active', 'suspended')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 2. Employees belonging to an agency
CREATE TABLE public.agency_members (
    agency_id UUID NOT NULL
        REFERENCES public.agencies(id),
    user_id UUID NOT NULL
        REFERENCES auth.users(id),
    role TEXT NOT NULL CHECK (
        role IN (
            'owner', 'manager', 'dispatcher',
            'accountant', 'viewer'
        )
    ),
    status TEXT NOT NULL DEFAULT 'active'
        CHECK (status IN ('active', 'inactive')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (agency_id, user_id)
);

-- 3. Global carrier identities
CREATE TABLE public.carriers (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    legal_name TEXT NOT NULL,
    usdot TEXT,
    mc TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 4. Each agency's relationship with a carrier
CREATE TABLE public.agency_carriers (
    agency_id UUID NOT NULL
        REFERENCES public.agencies(id),
    carrier_id UUID NOT NULL
        REFERENCES public.carriers(id),

    contact_name TEXT,
    email TEXT,
    equipment TEXT,

    fee_type TEXT NOT NULL DEFAULT 'percentage'
        CHECK (fee_type IN ('percentage', 'flat')),
    fee_bps INTEGER NOT NULL DEFAULT 600
        CHECK (fee_bps BETWEEN 0 AND 2500),
    weekly_fee_cents BIGINT NOT NULL DEFAULT 30000
        CHECK (weekly_fee_cents >= 0),

    status TEXT NOT NULL DEFAULT 'active'
        CHECK (status IN ('active', 'inactive')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

    PRIMARY KEY (agency_id, carrier_id)
);

-- 5. Carriers assigned to particular dispatchers
CREATE TABLE public.dispatcher_assignments (
    agency_id UUID NOT NULL,
    carrier_id UUID NOT NULL,
    user_id UUID NOT NULL,

    PRIMARY KEY (agency_id, carrier_id, user_id),

    FOREIGN KEY (agency_id, carrier_id)
        REFERENCES public.agency_carriers(
            agency_id, carrier_id
        ),

    FOREIGN KEY (agency_id, user_id)
        REFERENCES public.agency_members(
            agency_id, user_id
        )
);

CREATE INDEX idx_agency_members_user
    ON public.agency_members(user_id);

CREATE INDEX idx_dispatcher_assignments_user
    ON public.dispatcher_assignments(user_id);

-- Deny customer API access until RLS policies
-- and application permissions are implemented.
ALTER TABLE public.agencies ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.agency_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.carriers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.agency_carriers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dispatcher_assignments
    ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    public.agencies,
    public.agency_members,
    public.carriers,
    public.agency_carriers,
    public.dispatcher_assignments
FROM PUBLIC, anon, authenticated;

COMMIT;
