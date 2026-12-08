
-- Dispatchly TMS
-- B5.6A: Invoice Issuance Preflight
-- DEVELOPMENT ONLY
-- Read-only: no database modifications.

SELECT jsonb_pretty(
    jsonb_build_object(

        'invoice_columns', (
            SELECT jsonb_agg(
                to_jsonb(c)
                ORDER BY c.table_name, c.ordinal_position
            )
            FROM (
                SELECT
                    table_name,
                    ordinal_position,
                    column_name,
                    data_type,
                    is_nullable,
                    column_default,
                    character_maximum_length
                FROM information_schema.columns
                WHERE table_schema = 'public'
                  AND table_name IN (
                      'invoices',
                      'invoice_lines'
                  )
            ) c
        ),

        'constraints', (
            SELECT jsonb_agg(to_jsonb(c))
            FROM (
                SELECT
                    conrelid::regclass::text AS table_name,
                    conname AS constraint_name,
                    pg_get_constraintdef(oid) AS definition
                FROM pg_constraint
                WHERE conrelid IN (
                    'public.invoices'::regclass,
                    'public.invoice_lines'::regclass,
                    'public.agency_carriers'::regclass
                )
                ORDER BY conrelid, conname
            ) c
        ),

        'indexes', (
            SELECT jsonb_agg(to_jsonb(i))
            FROM (
                SELECT tablename, indexname, indexdef
                FROM pg_indexes
                WHERE schemaname = 'public'
                  AND tablename IN (
                      'invoices',
                      'invoice_lines'
                  )
                ORDER BY tablename, indexname
            ) i
        ),

        'billing_triggers', (
            SELECT jsonb_agg(to_jsonb(t))
            FROM (
                SELECT
                    tgrelid::regclass::text AS table_name,
                    tgname AS trigger_name,
                    tgenabled AS enabled,
                    pg_get_triggerdef(oid) AS definition,
                    tgfoid::regprocedure::text AS trigger_function
                FROM pg_trigger
                WHERE tgrelid IN (
                    'public.invoices'::regclass,
                    'public.invoice_lines'::regclass
                )
                  AND NOT tgisinternal
                ORDER BY tgrelid, tgname
            ) t
        ),

        'billing_guard_definitions', (
            SELECT jsonb_agg(to_jsonb(f))
            FROM (
                SELECT
                    p.oid::regprocedure::text AS signature,
                    pg_get_functiondef(p.oid) AS definition
                FROM pg_proc p
                JOIN pg_namespace n
                    ON n.oid = p.pronamespace
                WHERE n.nspname = 'dispatchly_private'
                  AND p.proname IN (
                      'guard_pod_invoice_line',
                      'guard_invoice_pod_issuance',
                      'load_has_verified_pod'
                  )
            ) f
        ),

        'existing_invoice_rpcs', (
            SELECT jsonb_agg(to_jsonb(f))
            FROM (
                SELECT
                    p.oid::regprocedure::text AS signature,
                    p.prosecdef AS security_definer,
                    has_function_privilege(
                        'authenticated',
                        p.oid,
                        'EXECUTE'
                    ) AS authenticated_execute,
                    has_function_privilege(
                        'anon',
                        p.oid,
                        'EXECUTE'
                    ) AS anon_execute
                FROM pg_proc p
                JOIN pg_namespace n
                    ON n.oid = p.pronamespace
                WHERE n.nspname = 'public'
                  AND p.proname ILIKE '%invoice%'
            ) f
        ),

        'existing_audit_tables', (
            SELECT jsonb_agg(table_name)
            FROM information_schema.tables
            WHERE table_schema = 'public'
              AND (
                  table_name ILIKE '%audit%'
                  OR table_name ILIKE '%event%'
                  OR table_name ILIKE '%sequence%'
                  OR table_name ILIKE '%counter%'
              )
        ),

        'table_permissions', (
            SELECT jsonb_agg(to_jsonb(p))
            FROM (
                SELECT
                    table_name,
                    has_table_privilege(
                        'authenticated',
                        'public.' || table_name,
                        'SELECT'
                    ) AS can_select,
                    has_table_privilege(
                        'authenticated',
                        'public.' || table_name,
                        'INSERT'
                    ) AS can_insert,
                    has_table_privilege(
                        'authenticated',
                        'public.' || table_name,
                        'UPDATE'
                    ) AS can_update,
                    has_table_privilege(
                        'authenticated',
                        'public.' || table_name,
                        'DELETE'
                    ) AS can_delete,
                    has_table_privilege(
                        'anon',
                        'public.' || table_name,
                        'SELECT'
                    ) AS anon_select
                FROM information_schema.tables
                WHERE table_schema = 'public'
                  AND table_name IN (
                      'invoices',
                      'invoice_lines'
                  )
            ) p
        ),

        'invoice_status_counts', (
            SELECT jsonb_agg(to_jsonb(s))
            FROM (
                SELECT
                    status,
                    count(*) AS invoice_count
                FROM public.invoices
                GROUP BY status
            ) s
        ),

        'duplicate_numbers_per_agency', (
            SELECT count(*)
            FROM (
                SELECT agency_id, invoice_number
                FROM public.invoices
                WHERE invoice_number IS NOT NULL
                GROUP BY agency_id, invoice_number
                HAVING count(*) > 1
            ) duplicates
        ),

        'existing_standard_number_count', (
            SELECT count(*)
            FROM public.invoices
            WHERE invoice_number ~
                '^INV-[0-9]{4}-[0-9]{6}$'
        ),

        'drafts_with_number', (
            SELECT count(*)
            FROM public.invoices
            WHERE status = 'draft'
              AND invoice_number IS NOT NULL
        ),

        'issued_without_number', (
            SELECT count(*)
            FROM public.invoices
            WHERE status IN ('issued', 'paid')
              AND (
                  invoice_number IS NULL
                  OR trim(invoice_number) = ''
              )
        )

    )
) AS b56_preflight_report;
