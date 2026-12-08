
-- =====================================================
-- DISPATCHLY TMS — TASK 6C.3E-C
-- Truck & Driver Assignment — Schema Preflight
-- READ ONLY | SUPABASE DEVELOPMENT
-- =====================================================

-- SECTION 1: Relevant tables
SELECT
    tablename AS table_name
FROM pg_tables
WHERE schemaname = 'public'
  AND (
      tablename IN (
          'loads',
          'trucks',
          'drivers',
          'carriers',
          'agency_carriers',
          'dispatcher_assignments',
          'agency_members'
      )
      OR tablename ILIKE '%assign%'
  )
ORDER BY tablename;


-- SECTION 2: Actual columns and data types
SELECT
    table_name,
    ordinal_position AS position,
    column_name,
    data_type,
    udt_name,
    is_nullable,
    column_default
FROM information_schema.columns
WHERE table_schema = 'public'
  AND table_name IN (
      'loads',
      'trucks',
      'drivers',
      'agency_carriers',
      'dispatcher_assignments'
  )
ORDER BY table_name, ordinal_position;


-- SECTION 3: Primary keys, foreign keys,
-- unique constraints and check constraints
SELECT
    conrelid::regclass::text AS table_name,
    conname AS constraint_name,
    contype AS constraint_type,
    pg_get_constraintdef(oid) AS definition
FROM pg_constraint
WHERE conrelid IN (
    SELECT to_regclass('public.' || name)
    FROM (
        VALUES
          ('loads'),
          ('trucks'),
          ('drivers'),
          ('agency_carriers'),
          ('dispatcher_assignments')
    ) AS t(name)
)
ORDER BY table_name, constraint_name;


-- SECTION 4: Existing indexes
SELECT
    tablename AS table_name,
    indexname AS index_name,
    indexdef AS definition
FROM pg_indexes
WHERE schemaname = 'public'
  AND tablename IN (
      'loads',
      'trucks',
      'drivers',
      'agency_carriers'
  )
ORDER BY tablename, indexname;


-- SECTION 5: RLS and direct write privileges
SELECT
    c.relname AS table_name,
    c.relrowsecurity AS rls_enabled,
    has_table_privilege(
        'authenticated', c.oid, 'SELECT'
    ) AS select_granted,
    has_table_privilege(
        'authenticated', c.oid, 'INSERT'
    ) AS direct_insert_granted,
    has_table_privilege(
        'authenticated', c.oid, 'UPDATE'
    ) AS direct_update_granted,
    has_table_privilege(
        'authenticated', c.oid, 'DELETE'
    ) AS direct_delete_granted
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relkind IN ('r', 'p')
  AND c.relname IN (
      'loads',
      'trucks',
      'drivers',
      'agency_carriers',
      'dispatcher_assignments'
  )
ORDER BY c.relname;


-- SECTION 6: Existing RLS policies
SELECT
    tablename,
    policyname,
    roles,
    cmd,
    qual,
    with_check
FROM pg_policies
WHERE schemaname = 'public'
  AND tablename IN (
      'loads',
      'trucks',
      'drivers',
      'agency_carriers',
      'dispatcher_assignments'
  )
ORDER BY tablename, policyname;


-- SECTION 7: Existing related RPC functions
SELECT
    n.nspname AS schema_name,
    p.proname AS function_name,
    pg_get_function_identity_arguments(p.oid)
      AS parameters,
    pg_get_function_result(p.oid)
      AS return_type
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname IN ('public', 'dispatchly_private')
  AND (
      p.proname LIKE 'dispatchly_%'
      OR p.proname ILIKE '%assign%'
      OR p.proname = 'has_role'
  )
ORDER BY n.nspname, p.proname;


-- SECTION 8: Existing triggers on related tables
SELECT
    c.relname AS table_name,
    t.tgname AS trigger_name,
    pg_get_triggerdef(t.oid) AS definition
FROM pg_trigger t
JOIN pg_class c ON c.oid = t.tgrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND NOT t.tgisinternal
  AND c.relname IN ('loads', 'trucks', 'drivers')
ORDER BY c.relname, t.tgname;


-- SECTION 9: Existing authorization helper
SELECT
    to_regprocedure(
      'dispatchly_private.has_role(uuid,text[])'
    ) IS NOT NULL AS authorization_helper_exists;
