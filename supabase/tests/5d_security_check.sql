
-- Read-only security verification.

-- 1. Show all table policies.
SELECT
    tablename,
    policyname,
    cmd,
    roles
FROM pg_policies
WHERE schemaname = 'public'
  AND tablename IN (
      'agencies', 'agency_members', 'carriers',
      'agency_carriers', 'dispatcher_assignments',
      'brokers', 'drivers', 'trucks', 'loads',
      'invoices', 'invoice_lines',
      'load_events', 'documents'
  )
ORDER BY tablename, policyname;

-- 2. Check grants.
SELECT
    has_table_privilege(
        'anon', 'public.loads', 'SELECT'
    ) AS anonymous_can_read,

    has_table_privilege(
        'authenticated', 'public.loads', 'SELECT'
    ) AS authenticated_can_read,

    has_table_privilege(
        'authenticated', 'public.loads', 'INSERT'
    ) AS authenticated_can_insert,

    has_table_privilege(
        'authenticated', 'public.agency_members', 'UPDATE'
    ) AS users_can_change_roles;
