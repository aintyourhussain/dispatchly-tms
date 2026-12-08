
-- Dispatchly TMS — Task 6C.3E-D
-- Load Status Workflow Preflight
-- READ ONLY — Supabase Development

-- ============================================
-- 1. Existing table structures
-- ============================================

SELECT
    table_name,
    ordinal_position,
    column_name,
    data_type,
    is_nullable,
    column_default
FROM information_schema.columns
WHERE table_schema = 'public'
  AND table_name IN (
    'loads',
    'load_events',
    'documents',
    'invoices',
    'invoice_lines'
  )
ORDER BY table_name, ordinal_position;


-- ============================================
-- 2. Existing status and relational constraints
-- ============================================

SELECT
    conrelid::regclass::text AS table_name,
    conname AS constraint_name,
    contype AS constraint_type,
    pg_get_constraintdef(oid) AS definition
FROM pg_constraint
WHERE conrelid IN (
    SELECT oid
    FROM pg_class
    WHERE oid IN (
        to_regclass('public.loads'),
        to_regclass('public.load_events'),
        to_regclass('public.documents'),
        to_regclass('public.invoices'),
        to_regclass('public.invoice_lines')
    )
)
ORDER BY table_name, constraint_name;


-- ============================================
-- 3. Existing load RPC definitions
-- ============================================

SELECT
    p.oid::regprocedure::text AS function_signature,
    p.prosecdef AS security_definer,
    p.proconfig AS function_settings,
    pg_get_functiondef(p.oid) AS definition
FROM pg_proc p
JOIN pg_namespace n
  ON n.oid = p.pronamespace
WHERE n.nspname IN ('public', 'dispatchly_private')
  AND (
       p.proname IN (
          'dispatchly_create_load',
          'dispatchly_update_load',
          'dispatchly_assign_load_resources'
       )
       OR p.proname ILIKE '%status%'
       OR p.proname ILIKE '%pod%'
       OR p.proname ILIKE '%invoice%'
  )
ORDER BY function_signature;


-- ============================================
-- 4. Existing database triggers
-- ============================================

SELECT
    t.tgrelid::regclass::text AS table_name,
    t.tgname AS trigger_name,
    pg_get_triggerdef(t.oid) AS definition
FROM pg_trigger t
WHERE NOT t.tgisinternal
  AND t.tgrelid IN (
      SELECT oid FROM pg_class
      WHERE oid IN (
          to_regclass('public.loads'),
          to_regclass('public.load_events'),
          to_regclass('public.documents'),
          to_regclass('public.invoices'),
          to_regclass('public.invoice_lines')
      )
  )
ORDER BY table_name, trigger_name;


-- ============================================
-- 5. Current load/POD status distribution
-- ============================================

SELECT
    status,
    pod_status,
    COUNT(*) AS total
FROM public.loads
GROUP BY status, pod_status
ORDER BY status, pod_status;


-- ============================================
-- 6. Existing RLS policies
-- ============================================

SELECT
    tablename,
    policyname,
    permissive,
    roles,
    cmd,
    qual,
    with_check
FROM pg_policies
WHERE schemaname = 'public'
  AND tablename IN (
    'loads',
    'load_events',
    'documents',
    'invoices',
    'invoice_lines'
  )
ORDER BY tablename, policyname;


-- ============================================
-- 7. Existing object permissions
-- ============================================

SELECT
    c.relname AS table_name,
    c.relrowsecurity AS rls_enabled,
    has_table_privilege(
        'authenticated', c.oid, 'SELECT'
    ) AS authenticated_can_select,
    has_table_privilege(
        'authenticated', c.oid, 'INSERT'
    ) AS authenticated_can_insert,
    has_table_privilege(
        'authenticated', c.oid, 'UPDATE'
    ) AS authenticated_can_update
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relkind IN ('r', 'p')
  AND c.relname IN (
    'loads',
    'load_events',
    'documents',
    'invoices',
    'invoice_lines'
  )
ORDER BY table_name;
