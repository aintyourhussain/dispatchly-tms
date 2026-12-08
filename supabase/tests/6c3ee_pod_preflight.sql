
-- ============================================
-- DISPATCHLY TMS — TASK 6C.3E-E
-- POD Storage and Billing Preflight
-- READ ONLY — SUPABASE DEVELOPMENT
-- ============================================

-- SECTION 1: DOCUMENT STORAGE BUCKET

SELECT
    id,
    name,
    public,
    file_size_limit,
    allowed_mime_types
FROM storage.buckets
WHERE id = 'dispatchly-documents';


-- SECTION 2: STORAGE OBJECT RLS POLICIES

SELECT
    schemaname,
    tablename,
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


-- SECTION 3: STORAGE OBJECT COUNTS

SELECT
    bucket_id,
    COUNT(*) AS total_objects,
    MAX(created_at) AS last_object_created
FROM storage.objects
WHERE bucket_id = 'dispatchly-documents'
GROUP BY bucket_id;


-- SECTION 4: EXISTING DOCUMENT CATEGORIES

SELECT
    kind,
    bucket_id,
    COUNT(*) AS total_documents,
    COUNT(*) FILTER (
        WHERE load_id IS NOT NULL
    ) AS load_documents,
    COUNT(*) FILTER (
        WHERE verified_at IS NOT NULL
    ) AS verified_documents
FROM public.documents
GROUP BY kind, bucket_id
ORDER BY kind, bucket_id;


-- SECTION 5: DOCUMENT / STORAGE CONSISTENCY

SELECT
    COUNT(*) AS total_document_records,
    COUNT(*) FILTER (
        WHERE o.id IS NOT NULL
    ) AS matching_storage_objects,
    COUNT(*) FILTER (
        WHERE o.id IS NULL
    ) AS missing_storage_objects
FROM public.documents d
LEFT JOIN storage.objects o
    ON o.bucket_id = d.bucket_id
   AND o.name = d.object_path;


-- SECTION 6: CURRENT LOAD / POD STATUS

SELECT
    status AS load_status,
    pod_status,
    COUNT(*) AS total_loads
FROM public.loads
GROUP BY status, pod_status
ORDER BY status, pod_status;


-- SECTION 7: EXISTING POD / BILLING FUNCTIONS

SELECT
    p.oid::regprocedure::text AS function_signature,
    p.prosecdef AS security_definer,
    p.proconfig AS function_settings,
    pg_get_functiondef(p.oid) AS definition
FROM pg_proc p
JOIN pg_namespace n
    ON n.oid = p.pronamespace
WHERE n.nspname IN (
    'public',
    'dispatchly_private'
)
AND (
       p.proname ILIKE '%pod%'
    OR p.proname ILIKE '%document%'
    OR p.proname ILIKE '%invoice%'
    OR p.proname ILIKE '%billing%'
)
ORDER BY function_signature;


-- SECTION 8: INVOICE LINE TYPES AND STATUS

SELECT
    line_type,
    COUNT(*) AS total_lines,
    COUNT(*) FILTER (
        WHERE load_id IS NOT NULL
    ) AS linked_loads,
    COUNT(*) FILTER (
        WHERE voided_at IS NOT NULL
    ) AS voided_lines
FROM public.invoice_lines
GROUP BY line_type
ORDER BY line_type;

SELECT
    status,
    COUNT(*) AS total_invoices
FROM public.invoices
GROUP BY status
ORDER BY status;


-- SECTION 9: LATEST DOCUMENT/INVOICE CONSTRAINTS

SELECT
    conrelid::regclass::text AS table_name,
    conname AS constraint_name,
    pg_get_constraintdef(oid) AS definition
FROM pg_constraint
WHERE conrelid IN (
    'public.documents'::regclass,
    'public.invoice_lines'::regclass,
    'public.invoices'::regclass
)
ORDER BY table_name, constraint_name;


-- SECTION 10: CURRENT WORKFLOW / BILLING TRIGGERS

SELECT
    tgrelid::regclass::text AS table_name,
    tgname AS trigger_name,
    pg_get_triggerdef(oid) AS definition
FROM pg_trigger
WHERE NOT tgisinternal
  AND tgrelid IN (
    'public.loads'::regclass,
    'public.documents'::regclass,
    'public.load_events'::regclass,
    'public.invoice_lines'::regclass,
    'public.invoices'::regclass
)
ORDER BY table_name, trigger_name;


-- SECTION 11: STORAGE PERMISSIONS

SELECT
    has_table_privilege(
        'authenticated',
        'storage.objects',
        'SELECT'
    ) AS authenticated_storage_select,

    has_table_privilege(
        'authenticated',
        'storage.objects',
        'INSERT'
    ) AS authenticated_storage_insert,

    has_table_privilege(
        'authenticated',
        'storage.objects',
        'UPDATE'
    ) AS authenticated_storage_update,

    has_table_privilege(
        'authenticated',
        'storage.objects',
        'DELETE'
    ) AS authenticated_storage_delete;


-- SECTION 12: POD DOCUMENT / LOAD ASSOCIATIONS

SELECT
    d.kind,
    l.status AS load_status,
    l.pod_status,
    COUNT(*) AS document_count,
    COUNT(*) FILTER (
        WHERE d.verified_at IS NOT NULL
    ) AS verified_count
FROM public.documents d
JOIN public.loads l
    ON l.id = d.load_id
   AND l.agency_id = d.agency_id
   AND l.carrier_id = d.carrier_id
GROUP BY
    d.kind,
    l.status,
    l.pod_status
ORDER BY
    d.kind,
    l.status,
    l.pod_status;
