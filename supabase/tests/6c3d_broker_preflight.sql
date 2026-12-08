
-- Task 6C.3D — Read-only broker readiness check

WITH required(column_name) AS (
  VALUES ('id'), ('agency_id'), ('name'),
         ('mc'), ('email'), ('phone')
)
SELECT
  r.column_name,
  CASE WHEN c.column_name IS NULL
       THEN 'MISSING' ELSE 'PASS' END AS result,
  c.data_type
FROM required r
LEFT JOIN information_schema.columns c
  ON c.table_schema = 'public'
 AND c.table_name = 'brokers'
 AND c.column_name = r.column_name
ORDER BY r.column_name;

-- Current security configuration
SELECT
  c.relrowsecurity AS rls_enabled,
  has_table_privilege(
    'authenticated', 'public.brokers', 'SELECT'
  ) AS authenticated_select_granted,
  has_table_privilege(
    'authenticated', 'public.brokers', 'INSERT'
  ) AS direct_insert_granted,
  has_table_privilege(
    'authenticated', 'public.brokers', 'UPDATE'
  ) AS direct_update_granted,
  to_regprocedure(
    'dispatchly_private.has_role(uuid,text[])'
  ) IS NOT NULL AS authorization_helper_exists
FROM pg_class c
WHERE c.oid = 'public.brokers'::regclass;

-- Review actual constraints before modifying the schema
SELECT conname, pg_get_constraintdef(oid) AS definition
FROM pg_constraint
WHERE conrelid = 'public.brokers'::regclass;
