-- Dispatchly TMS SQLite schema baseline.
-- Contains structure only; NO business records.
-- Use on NEW EMPTY databases only.
-- NEVER apply directly to your working database.

CREATE TABLE agencies (
            id INTEGER PRIMARY KEY, name TEXT NOT NULL
        );

CREATE TABLE brokers (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            name TEXT NOT NULL, mc TEXT DEFAULT '', email TEXT DEFAULT '',
            phone TEXT DEFAULT '', created_at TEXT NOT NULL
        );

CREATE TABLE carriers (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            agency_id INTEGER NOT NULL REFERENCES agencies(id),
            name TEXT NOT NULL, usdot TEXT DEFAULT '', mc TEXT DEFAULT '',
            contact_name TEXT DEFAULT '', email TEXT DEFAULT '', equipment TEXT DEFAULT 'Dry Van',
            fee_type TEXT NOT NULL CHECK(fee_type IN ('percentage','flat')),
            fee_bps INTEGER NOT NULL DEFAULT 600,
            weekly_fee_cents INTEGER NOT NULL DEFAULT 30000,
            status TEXT NOT NULL DEFAULT 'active' CHECK(status IN ('active','inactive')),
            created_at TEXT NOT NULL
        );

CREATE TABLE documents (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            load_id INTEGER NOT NULL REFERENCES loads(id), kind TEXT NOT NULL,
            filename TEXT NOT NULL, file_key TEXT NOT NULL UNIQUE,
            verified_at TEXT, uploaded_at TEXT NOT NULL
        );

CREATE TABLE drivers (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            carrier_id INTEGER NOT NULL REFERENCES carriers(id), name TEXT NOT NULL,
            phone TEXT DEFAULT '', status TEXT NOT NULL DEFAULT 'available', created_at TEXT NOT NULL
        );

CREATE TABLE invoice_lines (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            invoice_id INTEGER NOT NULL REFERENCES invoices(id) ON DELETE CASCADE,
            load_id INTEGER NOT NULL UNIQUE REFERENCES loads(id),
            gross_cents INTEGER NOT NULL, fee_bps INTEGER NOT NULL, fee_cents INTEGER NOT NULL
        );

CREATE TABLE invoices (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            carrier_id INTEGER NOT NULL REFERENCES carriers(id),
            invoice_number TEXT UNIQUE, period_start TEXT NOT NULL, period_end TEXT NOT NULL,
            fee_type TEXT NOT NULL, fee_bps INTEGER NOT NULL DEFAULT 0,
            total_gross_cents INTEGER NOT NULL DEFAULT 0, fee_cents INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','issued','paid')),
            issued_date TEXT, paid_date TEXT, created_at TEXT NOT NULL
        );

CREATE TABLE load_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            load_id INTEGER NOT NULL REFERENCES loads(id), event_type TEXT NOT NULL,
            note TEXT NOT NULL, created_at TEXT NOT NULL
        );

CREATE TABLE loads (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            carrier_id INTEGER NOT NULL REFERENCES carriers(id),
            broker_id INTEGER NOT NULL REFERENCES brokers(id),
            load_number TEXT NOT NULL, origin TEXT NOT NULL, destination TEXT NOT NULL,
            pickup_date TEXT NOT NULL, delivery_date TEXT NOT NULL,
            gross_cents INTEGER NOT NULL CHECK(gross_cents>=0),
            status TEXT NOT NULL DEFAULT 'booked'
              CHECK(status IN ('booked','dispatched','picked_up','in_transit','delivered','cancelled')),
            pod_status TEXT NOT NULL DEFAULT 'pending'
              CHECK(pod_status IN ('pending','uploaded','verified')),
            driver_id INTEGER REFERENCES drivers(id), truck_id INTEGER REFERENCES trucks(id),
            created_at TEXT NOT NULL, UNIQUE(agency_id, load_number)
        );

CREATE TABLE trucks (
            id INTEGER PRIMARY KEY AUTOINCREMENT, agency_id INTEGER NOT NULL REFERENCES agencies(id),
            carrier_id INTEGER NOT NULL REFERENCES carriers(id), unit_number TEXT NOT NULL,
            equipment TEXT DEFAULT 'Dry Van', status TEXT NOT NULL DEFAULT 'available', created_at TEXT NOT NULL,
            UNIQUE(agency_id, carrier_id, unit_number)
        );

CREATE INDEX ix_invoices_dates ON invoices(agency_id,carrier_id,period_start,period_end);

CREATE INDEX ix_loads_carrier ON loads(agency_id,carrier_id,delivery_date);
