# Dispatchly TMS — Current SQLite Schema

Generated from the existing local database.
This is an audit, not the final SaaS schema.

- Tables: 10
- Explicit indexes: 2

## agencies

| Column | Type | Required | Primary key |
|---|---|---|---|
| id | INTEGER | No | Yes |
| name | TEXT | Yes | No |

**Foreign keys:**
- None

## brokers

| Column | Type | Required | Primary key |
|---|---|---|---|
| id | INTEGER | No | Yes |
| agency_id | INTEGER | Yes | No |
| name | TEXT | Yes | No |
| mc | TEXT | No | No |
| email | TEXT | No | No |
| phone | TEXT | No | No |
| created_at | TEXT | Yes | No |

**Foreign keys:**
- `agency_id` → `agencies.id`

## carriers

| Column | Type | Required | Primary key |
|---|---|---|---|
| id | INTEGER | No | Yes |
| agency_id | INTEGER | Yes | No |
| name | TEXT | Yes | No |
| usdot | TEXT | No | No |
| mc | TEXT | No | No |
| contact_name | TEXT | No | No |
| email | TEXT | No | No |
| equipment | TEXT | No | No |
| fee_type | TEXT | Yes | No |
| fee_bps | INTEGER | Yes | No |
| weekly_fee_cents | INTEGER | Yes | No |
| status | TEXT | Yes | No |
| created_at | TEXT | Yes | No |

**Foreign keys:**
- `agency_id` → `agencies.id`

## documents

| Column | Type | Required | Primary key |
|---|---|---|---|
| id | INTEGER | No | Yes |
| agency_id | INTEGER | Yes | No |
| load_id | INTEGER | Yes | No |
| kind | TEXT | Yes | No |
| filename | TEXT | Yes | No |
| file_key | TEXT | Yes | No |
| verified_at | TEXT | No | No |
| uploaded_at | TEXT | Yes | No |

**Foreign keys:**
- `load_id` → `loads.id`
- `agency_id` → `agencies.id`

## drivers

| Column | Type | Required | Primary key |
|---|---|---|---|
| id | INTEGER | No | Yes |
| agency_id | INTEGER | Yes | No |
| carrier_id | INTEGER | Yes | No |
| name | TEXT | Yes | No |
| phone | TEXT | No | No |
| status | TEXT | Yes | No |
| created_at | TEXT | Yes | No |

**Foreign keys:**
- `carrier_id` → `carriers.id`
- `agency_id` → `agencies.id`

## invoice_lines

| Column | Type | Required | Primary key |
|---|---|---|---|
| id | INTEGER | No | Yes |
| agency_id | INTEGER | Yes | No |
| invoice_id | INTEGER | Yes | No |
| load_id | INTEGER | Yes | No |
| gross_cents | INTEGER | Yes | No |
| fee_bps | INTEGER | Yes | No |
| fee_cents | INTEGER | Yes | No |

**Foreign keys:**
- `load_id` → `loads.id`
- `invoice_id` → `invoices.id`
- `agency_id` → `agencies.id`

## invoices

| Column | Type | Required | Primary key |
|---|---|---|---|
| id | INTEGER | No | Yes |
| agency_id | INTEGER | Yes | No |
| carrier_id | INTEGER | Yes | No |
| invoice_number | TEXT | No | No |
| period_start | TEXT | Yes | No |
| period_end | TEXT | Yes | No |
| fee_type | TEXT | Yes | No |
| fee_bps | INTEGER | Yes | No |
| total_gross_cents | INTEGER | Yes | No |
| fee_cents | INTEGER | Yes | No |
| status | TEXT | Yes | No |
| issued_date | TEXT | No | No |
| paid_date | TEXT | No | No |
| created_at | TEXT | Yes | No |

**Foreign keys:**
- `carrier_id` → `carriers.id`
- `agency_id` → `agencies.id`

## load_events

| Column | Type | Required | Primary key |
|---|---|---|---|
| id | INTEGER | No | Yes |
| agency_id | INTEGER | Yes | No |
| load_id | INTEGER | Yes | No |
| event_type | TEXT | Yes | No |
| note | TEXT | Yes | No |
| created_at | TEXT | Yes | No |

**Foreign keys:**
- `load_id` → `loads.id`
- `agency_id` → `agencies.id`

## loads

| Column | Type | Required | Primary key |
|---|---|---|---|
| id | INTEGER | No | Yes |
| agency_id | INTEGER | Yes | No |
| carrier_id | INTEGER | Yes | No |
| broker_id | INTEGER | Yes | No |
| load_number | TEXT | Yes | No |
| origin | TEXT | Yes | No |
| destination | TEXT | Yes | No |
| pickup_date | TEXT | Yes | No |
| delivery_date | TEXT | Yes | No |
| gross_cents | INTEGER | Yes | No |
| status | TEXT | Yes | No |
| pod_status | TEXT | Yes | No |
| driver_id | INTEGER | No | No |
| truck_id | INTEGER | No | No |
| created_at | TEXT | Yes | No |

**Foreign keys:**
- `truck_id` → `trucks.id`
- `driver_id` → `drivers.id`
- `broker_id` → `brokers.id`
- `carrier_id` → `carriers.id`
- `agency_id` → `agencies.id`

## trucks

| Column | Type | Required | Primary key |
|---|---|---|---|
| id | INTEGER | No | Yes |
| agency_id | INTEGER | Yes | No |
| carrier_id | INTEGER | Yes | No |
| unit_number | TEXT | Yes | No |
| equipment | TEXT | No | No |
| status | TEXT | Yes | No |
| created_at | TEXT | Yes | No |

**Foreign keys:**
- `carrier_id` → `carriers.id`
- `agency_id` → `agencies.id`
