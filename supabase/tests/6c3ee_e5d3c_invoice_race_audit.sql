-- Dispatchly TMS E5-D3C — DEV PostgreSQL read-only audit
-- No writes, migrations, or authentication changes.
-- Execute after the Python two-session race runner.

BEGIN TRANSACTION READ ONLY;

-- No load should be actively charged on two ISSUED/PAID invoices.
DO $audit$
DECLARE n bigint;
BEGIN
  SELECT count(*) INTO n
  FROM (
    SELECT il.agency_id, il.carrier_id, il.load_id
    FROM public.invoice_lines il
    JOIN public.invoices i ON i.id = il.invoice_id
      AND i.agency_id = il.agency_id
      AND i.carrier_id = il.carrier_id
    WHERE il.load_id IS NOT NULL
      AND il.voided_at IS NULL
      AND i.status IN ('issued','paid')
      AND (il.line_type = 'load_fee' OR il.fee_cents > 0)
    GROUP BY il.agency_id, il.carrier_id, il.load_id
    HAVING count(DISTINCT i.id) > 1
  ) AS duplicates;
  IF n > 0 THEN
     RAISE EXCEPTION 'FAIL: % loads charged on multiple issued/paid invoices', n;
  END IF;
  RAISE NOTICE 'PASS: No duplicate issued/paid load charges';
END;
$audit$;

-- QA invoices created by E5-D3C. They should all be VOID
-- if the runner was given --void-qa-on-pass and cleanup succeeded.
SELECT i.id, i.invoice_number, i.status,
       i.agency_id, i.carrier_id, i.created_at,
       count(il.id) AS line_count,
       count(il.id) FILTER (WHERE il.voided_at IS NULL AND il.load_id IS NOT NULL)
           AS active_load_line_count
FROM public.invoices i
LEFT JOIN public.invoice_lines il ON il.invoice_id = i.id
 AND il.agency_id = i.agency_id AND il.carrier_id = i.carrier_id
WHERE i.invoice_number LIKE 'E5D3C-QA-%'
GROUP BY i.id, i.invoice_number, i.status,
         i.agency_id, i.carrier_id, i.created_at
ORDER BY i.created_at DESC
LIMIT 40;

-- This should return no rows after successful optional cleanup.
SELECT id, invoice_number, status, created_at
FROM public.invoices
WHERE invoice_number LIKE 'E5D3C-QA-%'
  AND status IN ('issued','paid')
ORDER BY created_at DESC
LIMIT 40;

-- Supporting evidence for lock/uniqueness inspection.
SELECT indexname, indexdef
FROM pg_indexes
WHERE schemaname = 'public'
  AND tablename IN ('invoices','invoice_lines')
ORDER BY tablename, indexname;

COMMIT;
