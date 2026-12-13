-- Run in the intended Supabase SQL Editor as a database administrator.
-- Returns schema metadata and aggregate counts only. The final block emits NOTICE messages.
BEGIN TRANSACTION READ ONLY;
SET LOCAL statement_timeout = '45s';
SET LOCAL lock_timeout = '3s';

WITH expected(schema_name, table_name) AS (
    VALUES ('public', 'agencies'), ('public', 'agency_members'), ('public', 'loads'),
           ('public', 'load_stops'), ('public', 'load_events'), ('public', 'documents'),
           ('public', 'invoices'), ('public', 'invoice_lines'), ('dispatchly_private', 'b6_payments'),
           ('dispatchly_private', 'platform_agencies'),
           ('dispatchly_private', 'carrier_app_accounts'), ('dispatchly_private', 'carrier_app_access_events'),
           ('dispatchly_private', 'ai_extraction_uploads'), ('dispatchly_private', 'ai_extraction_document_leases')
)
SELECT e.*, c.oid IS NOT NULL AS present, c.relrowsecurity AS rls_enabled,
       c.relforcerowsecurity AS rls_forced, c.relacl AS grants
FROM expected e
LEFT JOIN pg_namespace n ON n.nspname = e.schema_name
LEFT JOIN pg_class c ON c.relnamespace = n.oid AND c.relname = e.table_name
ORDER BY e.schema_name, e.table_name;

SELECT table_schema, table_name, ordinal_position, column_name, data_type, udt_name,
       is_nullable, column_default
FROM information_schema.columns
WHERE (table_schema = 'public' AND table_name IN (
           'agencies', 'agency_members', 'loads', 'load_stops', 'load_events',
           'documents', 'invoices', 'invoice_lines'
       ))
   OR (table_schema = 'dispatchly_private' AND table_name IN (
           'platform_agencies', 'b6_payments', 'carrier_app_accounts', 'carrier_app_access_events',
           'ai_extraction_uploads', 'ai_extraction_document_leases'
       ))
ORDER BY table_schema, table_name, ordinal_position;

SELECT conrelid::regclass AS relation, conname, contype, convalidated,
       pg_get_constraintdef(oid, true) AS definition
FROM pg_constraint
WHERE conrelid IN (to_regclass('public.loads'), to_regclass('public.load_stops'),
                   to_regclass('public.load_events'), to_regclass('public.documents'),
                   to_regclass('public.invoice_lines'), to_regclass('dispatchly_private.b6_payments'),
                   to_regclass('dispatchly_private.ai_extraction_uploads'),
                   to_regclass('dispatchly_private.ai_extraction_document_leases'))
   OR confrelid = to_regclass('public.load_stops')
ORDER BY conrelid, conname;

SELECT indrelid::regclass AS relation, indexrelid::regclass AS index_name,
       indisunique, indisvalid, indisready, pg_get_indexdef(indexrelid) AS definition
FROM pg_index
WHERE indrelid IN (to_regclass('public.loads'), to_regclass('public.load_stops'),
                   to_regclass('public.load_events'), to_regclass('public.documents'),
                   to_regclass('public.invoice_lines'), to_regclass('dispatchly_private.ai_extraction_uploads'))
ORDER BY indrelid, indexrelid;

SELECT tgrelid::regclass AS relation, tgname, tgenabled, pg_get_triggerdef(oid, true) AS definition
FROM pg_trigger
WHERE NOT tgisinternal AND tgrelid IN (
    to_regclass('public.loads'), to_regclass('public.load_stops'), to_regclass('public.load_events'),
    to_regclass('public.documents'), to_regclass('public.invoices'), to_regclass('public.invoice_lines'),
    to_regclass('dispatchly_private.b6_payments')
)
ORDER BY tgrelid, tgname;

SELECT p.oid::regprocedure AS signature, p.prosecdef AS security_definer, p.proacl AS grants,
       pg_get_functiondef(p.oid) AS definition
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname IN ('public', 'dispatchly_private') AND p.prokind = 'f'
  AND (p.proname IN ('dispatchly_platform_context', 'dispatchly_agency_dashboard',
                     'platform_entitled', 'confirmed_email', 'can_access_carrier',
                     'replace_load_stops', 'carrier_app_load_json', 'dispatchly_operations_report',
                     'dispatchly_reserve_ai_extraction', 'dispatchly_begin_ai_extraction', 'dispatchly_end_ai_extraction')
       OR p.proname ~ '(_with_stops|load_stop|invoice_eligib|billing_eligib|pod_(final|review|attest))')
ORDER BY n.nspname, p.proname, p.oid;

SELECT schemaname, tablename, policyname, permissive, roles, cmd, qual, with_check
FROM pg_policies
WHERE (schemaname = 'public' AND tablename IN (
           'agencies', 'agency_members', 'loads', 'load_stops', 'load_events', 'documents',
           'invoices', 'invoice_lines'
       ))
   OR (schemaname = 'storage' AND tablename = 'objects' AND policyname ~ '(pod|confirmation|invoice)')
   OR (schemaname = 'dispatchly_private' AND tablename IN ('ai_extraction_uploads', 'b6_payments', 'carrier_app_accounts'))
ORDER BY schemaname, tablename, policyname;

DO $report$
DECLARE
    report jsonb;
BEGIN
    IF to_regclass('supabase_migrations.schema_migrations') IS NOT NULL THEN
        EXECUTE 'SELECT coalesce(jsonb_agg(version ORDER BY version), ''[]''::jsonb)
                 FROM supabase_migrations.schema_migrations' INTO report;
        RAISE NOTICE 'Migration versions: %', report;
    ELSE
        RAISE NOTICE 'Migration history table missing';
    END IF;

    EXECUTE $counts$
        WITH routes AS (
            SELECT l.id, count(s.load_id) AS stops,
                   count(*) FILTER (WHERE s.stop_type = 'pickup') AS pickups,
                   count(*) FILTER (WHERE s.stop_type = 'delivery') AS deliveries
            FROM public.loads l
            LEFT JOIN public.load_stops s
                ON (s.agency_id, s.carrier_id, s.load_id) = (l.agency_id, l.carrier_id, l.id)
            GROUP BY l.id
        )
        SELECT jsonb_build_object(
            'loads', count(*),
            'loads_without_stops', count(*) FILTER (WHERE stops = 0),
            'loads_missing_pickup', count(*) FILTER (WHERE stops > 0 AND pickups = 0),
            'loads_missing_delivery', count(*) FILTER (WHERE stops > 0 AND deliveries = 0),
            'duplicate_sequences', (SELECT count(*) FROM (
                SELECT 1 FROM public.load_stops GROUP BY agency_id, load_id, sequence_no HAVING count(*) > 1
            ) duplicates),
            'orphan_or_mismatched_stops', (SELECT count(*) FROM public.load_stops s
                WHERE NOT EXISTS (SELECT 1 FROM public.loads l
                    WHERE (s.agency_id, s.carrier_id, s.load_id) = (l.agency_id, l.carrier_id, l.id)))
        ) FROM routes
    $counts$ INTO report;
    RAISE NOTICE 'Route counts: %', report;
EXCEPTION WHEN undefined_table OR undefined_column THEN
    RAISE NOTICE 'Stop counts unavailable until core stop columns exist';
END
$report$;

ROLLBACK;
