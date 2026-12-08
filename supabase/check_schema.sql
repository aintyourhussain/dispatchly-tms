
-- Dispatchly TMS
-- Phase 1 Task 5B: PostgreSQL Schema Verification
-- READ-ONLY: Does not modify database records.

-- CHECK 1: Verify required tables and RLS
WITH expected(table_name) AS (
    VALUES
        ('agencies'),
        ('agency_members'),
        ('carriers'),
        ('agency_carriers'),
        ('dispatcher_assignments'),
        ('brokers'),
        ('drivers'),
        ('trucks'),
        ('loads'),
        ('invoices'),
        ('invoice_lines'),
        ('load_events'),
        ('documents')
)
SELECT
    e.table_name,
    CASE
        WHEN c.oid IS NULL THEN 'MISSING'
        WHEN NOT c.relrowsecurity THEN 'RLS DISABLED'
        ELSE 'PASS'
    END AS result
FROM expected e
LEFT JOIN pg_class c
    ON c.relname = e.table_name
   AND c.relnamespace = 'public'::regnamespace
   AND c.relkind = 'r'
ORDER BY e.table_name;


-- CHECK 2: Verify billing compatibility
SELECT
    EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'invoices'
          AND column_name = 'issued_date'
    ) AS issued_date_exists,

    EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'invoices'
          AND column_name = 'paid_date'
    ) AS paid_date_exists,

    EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'invoice_lines'
          AND column_name = 'voided_at'
    ) AS voided_at_exists,

    EXISTS (
        SELECT 1
        FROM pg_indexes
        WHERE schemaname = 'public'
          AND tablename = 'invoice_lines'
          AND indexname =
              'ux_invoice_lines_active_load'
    ) AS duplicate_billing_index_exists;
