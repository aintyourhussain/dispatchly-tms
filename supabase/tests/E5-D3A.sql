-- DISPATCHLY TMS — Task 6C.3E-E5-D3A
-- Billing security and integrity PRE-FLIGHT (READ ONLY).
-- Run ONLY in Supabase DEVELOPMENT SQL Editor. Do not edit production.
-- This script DOES NOT verify concurrency or replace behavioral tests.

BEGIN TRANSACTION READ ONLY;

DO $audit$
DECLARE
    v_bad_issued bigint;
    v_duplicate_issued bigint;
    v_invalid_flat bigint;
    v_eligible bigint;
    v_untrusted bigint;
    v_trigger oid;
    v_type int;
    v_def text;
BEGIN
    IF to_regclass('public.loads') IS NULL
       OR to_regclass('public.documents') IS NULL
       OR to_regclass('public.invoices') IS NULL
       OR to_regclass('public.invoice_lines') IS NULL
    THEN
        RAISE EXCEPTION 'FAIL: Required billing tables are missing';
    END IF;

    IF to_regprocedure('dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('dispatchly_private.guard_pod_invoice_line()') IS NULL
       OR to_regprocedure('dispatchly_private.guard_invoice_pod_issuance()') IS NULL
    THEN
        RAISE EXCEPTION 'FAIL: E2B/E5-B3B billing guard functions are missing';
    END IF;

    v_def := pg_get_functiondef(
      'dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)'::regprocedure
    );
    IF position('validation_sha256' IN v_def) = 0
       OR position('attestation_version' IN v_def) = 0
       OR position('server_validated_at' IN v_def) = 0
       OR position('storage.objects' IN v_def) = 0
       OR position('delivered' IN v_def) = 0 THEN
        RAISE EXCEPTION 'FAIL: Verified POD billing helper lacks required checks';
    END IF;

    FOR v_def IN SELECT pg_get_functiondef(signature::regprocedure)
                 FROM unnest(ARRAY[
                     'dispatchly_private.guard_pod_invoice_line()',
                     'dispatchly_private.guard_invoice_pod_issuance()'
                 ]) AS signatures(signature)
    LOOP
        IF position('load_has_verified_pod' IN v_def) = 0 THEN
            RAISE EXCEPTION 'FAIL: Billing guard does not call POD eligibility function';
        END IF;
    END LOOP;

    SELECT oid, tgtype::int INTO v_trigger, v_type
    FROM pg_trigger
    WHERE tgrelid = 'public.invoice_lines'::regclass
      AND tgname = 'invoice_lines_6c3ee_require_pod'
      AND NOT tgisinternal AND tgenabled IN ('O','A');
    IF v_trigger IS NULL OR (v_type & 2) = 0
       OR (v_type & 4) = 0 OR (v_type & 16) = 0 THEN
        RAISE EXCEPTION 'FAIL: Invoice-line guard must be enabled BEFORE INSERT/UPDATE';
    END IF;

    v_trigger := NULL;
    SELECT oid, tgtype::int INTO v_trigger, v_type
    FROM pg_trigger
    WHERE tgrelid = 'public.invoices'::regclass
      AND tgname = 'invoices_6c3ee_guard_pod_issuance'
      AND NOT tgisinternal AND tgenabled IN ('O','A');
    IF v_trigger IS NULL OR (v_type & 2) = 0 OR (v_type & 16) = 0 THEN
        RAISE EXCEPTION 'FAIL: Invoice status guard must be enabled BEFORE UPDATE';
    END IF;
    RAISE NOTICE 'PASS: Trusted POD eligibility and invoice guards exist and are enabled';

    SELECT COUNT(*) INTO v_bad_issued
    FROM public.invoice_lines il
    JOIN public.invoices i ON i.id = il.invoice_id
       AND i.agency_id = il.agency_id AND i.carrier_id = il.carrier_id
    WHERE i.status IN ('issued','paid')
      AND il.load_id IS NOT NULL AND il.voided_at IS NULL
      AND NOT dispatchly_private.load_has_verified_pod(
          il.agency_id, il.carrier_id, il.load_id
      );
    IF v_bad_issued > 0 THEN
        RAISE EXCEPTION 'FAIL: % issued/paid lines lack trusted verified POD', v_bad_issued;
    END IF;
    RAISE NOTICE 'PASS: No issued/paid load fee lacks a trusted verified POD';

    SELECT COUNT(*) INTO v_duplicate_issued
    FROM (
      SELECT il.agency_id, il.carrier_id, il.load_id
      FROM public.invoice_lines il
      JOIN public.invoices i ON i.id = il.invoice_id
        AND i.agency_id = il.agency_id AND i.carrier_id = il.carrier_id
      WHERE i.status IN ('issued','paid')
        AND il.load_id IS NOT NULL AND il.voided_at IS NULL
        AND (il.line_type = 'load_fee' OR il.fee_cents > 0)
      GROUP BY il.agency_id, il.carrier_id, il.load_id
      HAVING COUNT(DISTINCT i.id) > 1
    ) AS duplicates;
    IF v_duplicate_issued > 0 THEN
        RAISE EXCEPTION 'FAIL: % loads are charged on multiple issued/paid invoices', v_duplicate_issued;
    END IF;
    RAISE NOTICE 'PASS: No duplicate issued/paid charges found in existing data';

    SELECT COUNT(*) INTO v_invalid_flat
    FROM public.invoice_lines il
    JOIN public.invoices i ON i.id = il.invoice_id
    WHERE i.status IN ('issued','paid')
      AND il.voided_at IS NULL
      AND il.line_type = 'weekly_flat'
      AND (il.load_id IS NOT NULL OR i.fee_type IS DISTINCT FROM 'flat');
    IF v_invalid_flat > 0 THEN
        RAISE EXCEPTION 'FAIL: % issued/paid flat lines have invalid load or fee type', v_invalid_flat;
    END IF;
    RAISE NOTICE 'PASS: Existing issued/paid flat-weekly lines have valid shape';

    SELECT COUNT(*) INTO v_eligible FROM public.loads l
    WHERE dispatchly_private.load_has_verified_pod(l.agency_id,l.carrier_id,l.id);
    SELECT COUNT(*) INTO v_untrusted FROM public.loads l
    WHERE NOT dispatchly_private.load_has_verified_pod(l.agency_id,l.carrier_id,l.id);
    RAISE NOTICE 'INFO: Eligible verified loads available for behavioral tests: %', v_eligible;
    RAISE NOTICE 'INFO: Ineligible loads available for negative tests: %', v_untrusted;

    IF has_table_privilege('authenticated','public.invoice_lines','INSERT')
       OR has_table_privilege('authenticated','public.invoice_lines','UPDATE')
       OR has_table_privilege('authenticated','public.invoices','INSERT')
       OR has_table_privilege('authenticated','public.invoices','UPDATE') THEN
       RAISE WARNING 'REVIEW: authenticated has a direct billing table write grant; verify RLS and API behavior';
    ELSE
       RAISE NOTICE 'PASS: Authenticated cannot directly insert/update billing tables';
    END IF;
    RAISE NOTICE 'E5-D3A STRUCTURAL AND DATA PREFLIGHT PASSED; live behavior/concurrency NOT YET VERIFIED';
END;
$audit$;

-- Evidence: candidate loads for transactional behavioral tests.
SELECT l.agency_id, l.carrier_id, l.id AS load_id,
       l.status, l.pod_status,
       dispatchly_private.load_has_verified_pod(
           l.agency_id, l.carrier_id, l.id
       ) AS eligible_for_load_billing
FROM public.loads l
ORDER BY l.created_at DESC
LIMIT 20;

-- Evidence: active invoice-lines grouped by load. Multiple DRAFTs are
-- reported for review but are NOT assumed to be double charges.
SELECT il.agency_id, il.carrier_id, il.load_id,
       COUNT(DISTINCT i.id) FILTER (
           WHERE i.status IN ('issued','paid')
       ) AS issued_or_paid_invoice_count,
       COUNT(DISTINCT i.id) FILTER (
           WHERE i.status = 'draft'
       ) AS draft_invoice_count
FROM public.invoice_lines il
JOIN public.invoices i ON i.id = il.invoice_id
WHERE il.load_id IS NOT NULL
  AND il.voided_at IS NULL
  AND i.status <> 'void'
GROUP BY il.agency_id, il.carrier_id, il.load_id
HAVING COUNT(DISTINCT i.id) > 1
ORDER BY issued_or_paid_invoice_count DESC, draft_invoice_count DESC
LIMIT 30;

-- Evidence: inspect all unique indexes, including partial predicates.
SELECT indexname, indexdef
FROM pg_indexes
WHERE schemaname = 'public' AND tablename IN ('invoice_lines','invoices')
ORDER BY tablename, indexname;

-- Evidence: current billing trigger definitions.
SELECT c.relname AS table_name, t.tgname AS trigger_name,
       pg_get_triggerdef(t.oid) AS definition
FROM pg_trigger t
JOIN pg_class c ON c.oid=t.tgrelid
JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname = 'public' AND c.relname IN ('invoices','invoice_lines')
  AND NOT t.tgisinternal
ORDER BY c.relname, t.tgname;

COMMIT;
