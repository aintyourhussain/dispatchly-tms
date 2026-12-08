
-- DISPATCHLY TMS — E5 SECURITY PREFLIGHT
-- Read-only, Supabase Development only.
-- Run each numbered section separately.

-- 1. Bucket configuration
SELECT
    id,
    public,
    file_size_limit,
    allowed_mime_types
FROM storage.buckets
WHERE id = 'dispatchly-documents';


-- 2. Full Storage RLS policies
SELECT
    policyname,
    permissive,
    roles,
    cmd,
    qual,
    with_check
FROM pg_policies
WHERE schemaname = 'storage'
  AND tablename = 'objects'
ORDER BY policyname;


-- 3. Current POD functions and EXECUTE grants
SELECT
    p.oid::regprocedure::text AS signature,
    p.prosecdef AS security_definer,
    has_function_privilege(
        'authenticated', p.oid, 'EXECUTE'
    ) AS authenticated_execute,
    has_function_privilege(
        'anon', p.oid, 'EXECUTE'
    ) AS anonymous_execute
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname IN (
    'public', 'dispatchly_private'
)
AND (
    p.proname ILIKE '%pod%'
    OR p.proname ILIKE '%invoice%'
    OR p.proname ILIKE '%billing%'
)
ORDER BY signature;


-- 4. Exact database RPC definitions
SELECT
    p.oid::regprocedure::text AS signature,
    pg_get_functiondef(p.oid) AS definition
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname IN (
    'public', 'dispatchly_private'
)
AND p.proname IN (
    'dispatchly_reserve_pod_upload',
    'dispatchly_complete_pod_upload',
    'dispatchly_verify_pod',
    'dispatchly_reject_pod',
    'review_pod',
    'load_has_verified_pod',
    'guard_pod_invoice_line',
    'guard_invoice_pod_issuance'
)
ORDER BY signature;


-- 5. Available cryptographic and secret facilities
SELECT
    e.extname,
    e.extversion,
    n.nspname AS installed_schema
FROM pg_extension e
JOIN pg_namespace n
  ON n.oid = e.extnamespace
WHERE e.extname IN (
    'pgcrypto', 'supabase_vault', 'vault'
)
ORDER BY e.extname;

SELECT
    to_regclass(
        'vault.decrypted_secrets'
    ) IS NOT NULL AS vault_view_exists,

    to_regprocedure(
        'extensions.hmac(text,text,text)'
    ) IS NOT NULL AS extensions_hmac_exists;


-- 6. POD document state counts
SELECT
    pod_state,
    COUNT(*) AS document_count,
    COUNT(*) FILTER (
        WHERE verified_at IS NOT NULL
    ) AS verified_count,
    COUNT(*) FILTER (
        WHERE upload_confirmed_at IS NOT NULL
    ) AS finalized_count
FROM public.documents
WHERE kind = 'pod'
GROUP BY pod_state
ORDER BY pod_state;


-- 7. Expired, stranded and incomplete uploads
SELECT
    COUNT(*) FILTER (
        WHERE d.pod_state = 'reserved'
          AND d.reservation_expires_at < now()
    ) AS expired_reservations,

    COUNT(*) FILTER (
        WHERE d.pod_state = 'reserved'
          AND o.id IS NOT NULL
    ) AS reserved_with_storage_object,

    COUNT(*) FILTER (
        WHERE d.pod_state = 'reserved'
          AND o.id IS NULL
    ) AS reserved_without_storage_object,

    COUNT(*) FILTER (
        WHERE d.pod_state IN (
            'uploaded', 'verified'
        )
          AND o.id IS NULL
    ) AS finalized_missing_storage_object

FROM public.documents d
LEFT JOIN storage.objects o
  ON o.bucket_id = d.bucket_id
 AND o.name = d.object_path
WHERE d.kind = 'pod';


-- 8. Storage objects without document records
SELECT
    COUNT(*) AS unreferenced_storage_objects
FROM storage.objects o
LEFT JOIN public.documents d
  ON d.bucket_id = o.bucket_id
 AND d.object_path = o.name
WHERE o.bucket_id = 'dispatchly-documents'
  AND d.id IS NULL;


-- 9. Conflicting active PODs on the same load
SELECT
    agency_id,
    load_id,
    COUNT(*) AS active_pod_count
FROM public.documents
WHERE kind = 'pod'
  AND pod_state IN (
      'uploaded', 'verified'
  )
GROUP BY agency_id, load_id
HAVING COUNT(*) > 1;


-- 10. Invoice eligibility inconsistencies
SELECT
    COUNT(*) AS active_load_invoice_lines,

    COUNT(*) FILTER (
        WHERE l.status IS DISTINCT FROM 'delivered'
           OR l.pod_status IS DISTINCT FROM 'verified'
           OR NOT EXISTS (
               SELECT 1
               FROM public.documents d
               JOIN storage.objects o
                 ON o.bucket_id = d.bucket_id
                AND o.name = d.object_path
               WHERE d.agency_id = il.agency_id
                 AND d.carrier_id = il.carrier_id
                 AND d.load_id = il.load_id
                 AND d.kind = 'pod'
                 AND d.pod_state = 'verified'
                 AND d.verified_at IS NOT NULL
                 AND d.upload_confirmed_at IS NOT NULL
           )
    ) AS lines_missing_verified_pod

FROM public.invoice_lines il
JOIN public.loads l
  ON l.id = il.load_id
 AND l.agency_id = il.agency_id
 AND l.carrier_id = il.carrier_id
WHERE il.load_id IS NOT NULL
  AND il.voided_at IS NULL;


-- 11. Current POD/billing trigger inventory
SELECT
    tgrelid::regclass::text AS table_name,
    tgname AS trigger_name,
    pg_get_triggerdef(oid) AS definition
FROM pg_trigger
WHERE NOT tgisinternal
  AND tgrelid IN (
      'public.documents'::regclass,
      'public.loads'::regclass,
      'public.invoice_lines'::regclass,
      'public.invoices'::regclass
  )
ORDER BY table_name, trigger_name;


-- 12. Direct document write permissions
SELECT
    has_table_privilege(
        'authenticated',
        'public.documents',
        'INSERT'
    ) AS direct_insert_allowed,

    has_table_privilege(
        'authenticated',
        'public.documents',
        'UPDATE'
    ) AS direct_update_allowed,

    has_table_privilege(
        'authenticated',
        'public.documents',
        'DELETE'
    ) AS direct_delete_allowed;
