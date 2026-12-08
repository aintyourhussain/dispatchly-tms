
-- Dispatchly TMS - Task 5C
-- Read-only database readiness check.

-- 1. Check all expected tables and RLS.
WITH expected(name) AS (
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
    COUNT(c.oid) AS tables_found,
    COUNT(c.oid) FILTER (
        WHERE c.relrowsecurity
    ) AS tables_with_rls,
    COUNT(*) AS expected_tables
FROM expected e
LEFT JOIN pg_class c
    ON c.relname = e.name
   AND c.relnamespace = 'public'::regnamespace
   AND c.relkind = 'r';


-- 2. Verify invoice compatibility changes.
SELECT
    EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'invoices'
          AND column_name = 'issued_date'
    ) AS issued_date_ok,

    EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'invoices'
          AND column_name = 'paid_date'
    ) AS paid_date_ok,

    EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'invoice_lines'
          AND column_name = 'voided_at'
    ) AS voided_at_ok,

    EXISTS (
        SELECT 1 FROM pg_indexes
        WHERE schemaname = 'public'
          AND tablename = 'invoice_lines'
          AND indexname =
              'ux_invoice_lines_active_load'
    ) AS duplicate_protection_ok;


-- 3. Current customer read permissions.
SELECT
    has_table_privilege(
        'anon', 'public.loads', 'SELECT'
    ) AS anonymous_can_read,

    has_table_privilege(
        'authenticated', 'public.loads', 'SELECT'
    ) AS authenticated_can_read;


-- 4. List current RLS policies.
SELECT
    tablename,
    policyname,
    roles,
    cmd
FROM pg_policies
WHERE schemaname = 'public'
ORDER BY tablename, policyname;
