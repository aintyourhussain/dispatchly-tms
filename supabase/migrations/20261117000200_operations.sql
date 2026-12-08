
-- Dispatchly TMS: Operational Tables
-- Run after the core migration.

BEGIN;

-- 1. Brokers belong to a dispatch agency
CREATE TABLE public.brokers (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    agency_id UUID NOT NULL
        REFERENCES public.agencies(id),
    name TEXT NOT NULL,
    mc TEXT,
    email TEXT,
    phone TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (agency_id, id)
);

-- 2. Drivers belong to an agency-carrier relationship
CREATE TABLE public.drivers (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    agency_id UUID NOT NULL,
    carrier_id UUID NOT NULL,
    name TEXT NOT NULL,
    phone TEXT,
    status TEXT NOT NULL DEFAULT 'available',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

    UNIQUE (agency_id, carrier_id, id),

    FOREIGN KEY (agency_id, carrier_id)
        REFERENCES public.agency_carriers(
            agency_id, carrier_id
        )
);

-- 3. Trucks
CREATE TABLE public.trucks (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    agency_id UUID NOT NULL,
    carrier_id UUID NOT NULL,
    unit_number TEXT NOT NULL,
    equipment TEXT,
    status TEXT NOT NULL DEFAULT 'available',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

    UNIQUE (agency_id, carrier_id, id),
    UNIQUE (agency_id, carrier_id, unit_number),

    FOREIGN KEY (agency_id, carrier_id)
        REFERENCES public.agency_carriers(
            agency_id, carrier_id
        )
);

-- 4. Loads
CREATE TABLE public.loads (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    agency_id UUID NOT NULL,
    carrier_id UUID NOT NULL,
    broker_id UUID NOT NULL,
    driver_id UUID,
    truck_id UUID,

    load_number TEXT NOT NULL,
    origin TEXT NOT NULL,
    destination TEXT NOT NULL,
    pickup_date DATE NOT NULL,
    delivery_date DATE NOT NULL,

    gross_cents BIGINT NOT NULL
        CHECK (gross_cents >= 0),

    status TEXT NOT NULL DEFAULT 'booked'
        CHECK (status IN (
            'booked', 'dispatched', 'picked_up',
            'in_transit', 'delivered', 'cancelled'
        )),

    pod_status TEXT NOT NULL DEFAULT 'pending'
        CHECK (pod_status IN (
            'pending', 'uploaded', 'verified'
        )),

    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

    UNIQUE (agency_id, load_number),
    UNIQUE (agency_id, carrier_id, id),

    FOREIGN KEY (agency_id, carrier_id)
        REFERENCES public.agency_carriers(
            agency_id, carrier_id
        ),

    FOREIGN KEY (agency_id, broker_id)
        REFERENCES public.brokers(agency_id, id),

    FOREIGN KEY (agency_id, carrier_id, driver_id)
        REFERENCES public.drivers(
            agency_id, carrier_id, id
        ),

    FOREIGN KEY (agency_id, carrier_id, truck_id)
        REFERENCES public.trucks(
            agency_id, carrier_id, id
        )
);

-- 5. Weekly carrier invoices
CREATE TABLE public.invoices (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    agency_id UUID NOT NULL,
    carrier_id UUID NOT NULL,

    invoice_number TEXT,
    period_start DATE NOT NULL,
    period_end DATE NOT NULL,

    fee_type TEXT NOT NULL
        CHECK (fee_type IN ('percentage', 'flat')),
    fee_bps INTEGER NOT NULL DEFAULT 0
        CHECK (fee_bps BETWEEN 0 AND 2500),
    weekly_fee_cents BIGINT NOT NULL DEFAULT 0
        CHECK (weekly_fee_cents >= 0),

    total_gross_cents BIGINT NOT NULL DEFAULT 0
        CHECK (total_gross_cents >= 0),
    fee_cents BIGINT NOT NULL DEFAULT 0,

    status TEXT NOT NULL DEFAULT 'draft'
        CHECK (status IN (
            'draft', 'issued', 'paid', 'void'
        )),

    issued_at TIMESTAMPTZ,
    paid_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

    CHECK (period_end >= period_start),
    UNIQUE (agency_id, invoice_number),
    UNIQUE (agency_id, carrier_id, id),

    FOREIGN KEY (agency_id, carrier_id)
        REFERENCES public.agency_carriers(
            agency_id, carrier_id
        )
);

-- 6. Invoice line items
CREATE TABLE public.invoice_lines (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    agency_id UUID NOT NULL,
    carrier_id UUID NOT NULL,
    invoice_id UUID NOT NULL,
    load_id UUID,

    line_type TEXT NOT NULL DEFAULT 'load_fee'
        CHECK (line_type IN (
            'load_fee', 'included_load',
            'weekly_flat', 'adjustment'
        )),

    description TEXT,
    gross_cents BIGINT NOT NULL DEFAULT 0,
    fee_bps INTEGER NOT NULL DEFAULT 0,
    fee_cents BIGINT NOT NULL DEFAULT 0,

    CHECK (
        line_type NOT IN ('load_fee', 'included_load')
        OR load_id IS NOT NULL
    ),

    UNIQUE (invoice_id, load_id),

    FOREIGN KEY (agency_id, carrier_id, invoice_id)
        REFERENCES public.invoices(
            agency_id, carrier_id, id
        ),

    FOREIGN KEY (agency_id, carrier_id, load_id)
        REFERENCES public.loads(
            agency_id, carrier_id, id
        )
);

-- One flat weekly charge per invoice.
CREATE UNIQUE INDEX idx_one_flat_fee_per_invoice
    ON public.invoice_lines(invoice_id)
    WHERE line_type = 'weekly_flat';

-- 7. Load activity timeline
CREATE TABLE public.load_events (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    agency_id UUID NOT NULL,
    carrier_id UUID NOT NULL,
    load_id UUID NOT NULL,
    event_type TEXT NOT NULL,
    note TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

    FOREIGN KEY (agency_id, carrier_id, load_id)
        REFERENCES public.loads(
            agency_id, carrier_id, id
        )
);

-- 8. Document metadata
CREATE TABLE public.documents (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    agency_id UUID NOT NULL,
    carrier_id UUID NOT NULL,
    load_id UUID,
    invoice_id UUID,

    kind TEXT NOT NULL,
    filename TEXT NOT NULL,
    bucket_id TEXT NOT NULL
        DEFAULT 'dispatchly-documents',
    object_path TEXT NOT NULL,
    mime_type TEXT,

    uploaded_by UUID REFERENCES auth.users(id),
    uploaded_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    verified_at TIMESTAMPTZ,

    UNIQUE (bucket_id, object_path),

    CHECK (load_id IS NULL OR invoice_id IS NULL),

    FOREIGN KEY (agency_id, carrier_id)
        REFERENCES public.agency_carriers(
            agency_id, carrier_id
        ),

    FOREIGN KEY (agency_id, carrier_id, load_id)
        REFERENCES public.loads(
            agency_id, carrier_id, id
        ),

    FOREIGN KEY (agency_id, carrier_id, invoice_id)
        REFERENCES public.invoices(
            agency_id, carrier_id, id
        )
);

-- Query performance
CREATE INDEX idx_loads_carrier_delivery
    ON public.loads(agency_id, carrier_id, delivery_date);

CREATE INDEX idx_invoices_carrier_period
    ON public.invoices(
        agency_id, carrier_id, period_start, period_end
    );

CREATE INDEX idx_load_events_load
    ON public.load_events(agency_id, load_id);

CREATE INDEX idx_documents_load
    ON public.documents(agency_id, load_id);

-- Enable RLS on all operational tables.
ALTER TABLE public.brokers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.drivers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.trucks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.loads ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.invoices ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.invoice_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.load_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.documents ENABLE ROW LEVEL SECURITY;

-- Access policies will be implemented and tested
-- in the authentication/security phase.
REVOKE ALL ON TABLE
    public.brokers,
    public.drivers,
    public.trucks,
    public.loads,
    public.invoices,
    public.invoice_lines,
    public.load_events,
    public.documents
FROM PUBLIC, anon, authenticated;

COMMIT;
