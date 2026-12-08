
-- Task 6C.3 — Read-only carrier schema preflight.

-- Check the columns that our write APIs need.
WITH required(table_name, column_name) AS (
    VALUES
      ('agencies', 'id'),
      ('agencies', 'status'),
      ('agency_members', 'agency_id'),
      ('agency_members', 'user_id'),
      ('agency_members', 'role'),
      ('agency_members', 'status'),
      ('carriers', 'id'),
      ('carriers', 'legal_name'),
      ('carriers', 'usdot'),
      ('carriers', 'mc'),
      ('agency_carriers', 'agency_id'),
      ('agency_carriers', 'carrier_id'),
      ('agency_carriers', 'fee_type'),
      ('agency_carriers', 'fee_bps'),
      ('agency_carriers', 'weekly_fee_cents')
)
SELECT
    r.table_name,
    r.column_name,
    CASE
      WHEN c.column_name IS NULL THEN 'MISSING'
      ELSE 'PASS'
    END AS result,
    c.data_type,
    c.column_default
FROM required r
LEFT JOIN information_schema.columns c
  ON c.table_schema = 'public'
 AND c.table_name = r.table_name
 AND c.column_name = r.column_name
ORDER BY r.table_name, r.column_name;


-- Review existing CHECK, UNIQUE and FK constraints.
SELECT
    con.conrelid::regclass AS table_name,
    con.conname AS constraint_name,
    pg_get_constraintdef(con.oid) AS definition
FROM pg_constraint con
WHERE con.conrelid IN (
    'public.carriers'::regclass,
    'public.agency_carriers'::regclass
)
ORDER BY table_name, constraint_name;


-- Confirm authorization helper exists.
SELECT
    to_regprocedure(
      'dispatchly_private.has_role(uuid,text[])'
    ) IS NOT NULL AS has_role_exists;


-- Direct browser writes should still be denied.
SELECT
    has_table_privilege(
      'authenticated',
      'public.carriers', 'INSERT'
    ) AS can_insert_carriers,

    has_table_privilege(
      'authenticated',
      'public.carriers', 'UPDATE'
    ) AS can_update_carriers,

    has_table_privilege(
      'authenticated',
      'public.agency_carriers', 'INSERT'
    ) AS can_insert_agency_carriers,

    has_table_privilege(
      'authenticated',
      'public.agency_carriers', 'UPDATE'
    ) AS can_update_agency_carriers;
