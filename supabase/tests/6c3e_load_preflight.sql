
-- DISPATCHLY TMS — Task 6C.3E
-- Read-only PostgreSQL preflight
-- Run in Supabase DEVELOPMENT only.

-- 1. Actual load columns, data types and defaults
SELECT
    column_name,
    data_type,
    is_nullable,
    column_default
FROM information_schema.columns
WHERE table_schema = 'public'
  AND table_name = 'loads'
ORDER BY ordinal_position;

-- 2. Existing load constraints
SELECT
    conname AS constraint_name,
    contype AS constraint_type,
    pg_get_constraintdef(oid) AS definition
FROM pg_constraint
WHERE conrelid = 'public.loads'::regclass
ORDER BY conname;

-- 3. Related agency-carrier and broker constraints
SELECT
    conrelid::regclass AS table_name,
    conname,
    pg_get_constraintdef(oid) AS definition
FROM pg_constraint
WHERE conrelid IN (
    'public.agency_carriers'::regclass,
    'public.brokers'::regclass
)
ORDER BY table_name, conname;

-- 4. Current status and POD values
SELECT status, pod_status, COUNT(*) AS records
FROM public.loads
GROUP BY status, pod_status
ORDER BY status, pod_status;

-- 5. Authorization and existing write grants
SELECT
    c.relrowsecurity AS rls_enabled,
    has_table_privilege(
        'authenticated',
        'public.loads',
        'SELECT'
    ) AS authenticated_read,
    has_table_privilege(
        'authenticated',
        'public.loads',
        'INSERT'
    ) AS direct_insert,
    has_table_privilege(
        'authenticated',
        'public.loads',
        'UPDATE'
    ) AS direct_update,
    to_regprocedure(
        'dispatchly_private.has_role(uuid,text[])'
    ) IS NOT NULL AS role_helper_exists
FROM pg_class c
WHERE c.oid = 'public.loads'::regclass;
