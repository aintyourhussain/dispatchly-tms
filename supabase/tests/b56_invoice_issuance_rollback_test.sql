-- DEVELOPMENT ONLY. This test rolls back all issuance/counter/audit changes.
-- Replace ONLY the owner UUID placeholder with the real Development Owner's
-- Auth user ID. Do not use an API key, password or JWT here.
-- Run the entire script in one SQL Editor execution, never individual statements.
BEGIN ISOLATION LEVEL READ COMMITTED;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '90s';
SELECT set_config('b56.test_invoice','92df1b2f-06b6-4867-a896-0eaa92de0fd7',true);
SELECT set_config('b56.test_actor','REPLACE_WITH_DEV_OWNER_UUID',true);
DO $setup$
DECLARE v public.invoices%ROWTYPE; actor uuid;
BEGIN
    actor := current_setting('b56.test_actor')::uuid;
    SELECT * INTO v FROM public.invoices WHERE id=current_setting('b56.test_invoice')::uuid;
    IF NOT FOUND OR v.status IS DISTINCT FROM 'draft' OR v.invoice_number IS NOT NULL
       OR v.fee_cents IS DISTINCT FROM 12000 OR v.total_gross_cents IS DISTINCT FROM 200000
       OR v.fee_type IS DISTINCT FROM 'percentage' THEN
        RAISE EXCEPTION 'B56 TEST STOP: expected Veser draft fixture not found';
    END IF;
    PERFORM set_config('b56.test_agency',v.agency_id::text,true);
    PERFORM set_config('b56.test_carrier',v.carrier_id::text,true);
    IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id=actor) THEN
        RAISE EXCEPTION 'B56 TEST STOP: Development user ID not found';
    END IF;
    IF has_function_privilege('anon','public.dispatchly_issue_invoice(uuid,uuid)','EXECUTE')
       OR NOT has_function_privilege('authenticated','public.dispatchly_issue_invoice(uuid,uuid)','EXECUTE')
       OR has_table_privilege('authenticated','dispatchly_private.b56_invoice_counters','UPDATE')
       OR has_table_privilege('authenticated','dispatchly_private.b56_issuance_events','INSERT') THEN
        RAISE EXCEPTION 'B56 TEST STOP: issuance permissions incorrect';
    END IF;
    RAISE NOTICE 'PASS: fixture and basic grants';
END;
$setup$;

SET LOCAL ROLE authenticated;
-- This is privileged SQL-editor identity simulation, not a real JWT test.
SELECT set_config('request.jwt.claim.sub','',true);
SELECT set_config('request.jwt.claims','{}',true);
DO $missing$
BEGIN
    BEGIN
        PERFORM public.dispatchly_issue_invoice(current_setting('b56.test_agency')::uuid,current_setting('b56.test_invoice')::uuid);
        RAISE EXCEPTION USING ERRCODE='XX000', MESSAGE='FAIL: missing user allowed';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS: missing user denied';
    END;
END;
$missing$;
SELECT set_config('request.jwt.claim.sub',current_setting('b56.test_actor'),true);
SELECT set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('b56.test_actor'),'role','authenticated')::text,true);
DO $behavior$
DECLARE result jsonb; agency uuid:=current_setting('b56.test_agency')::uuid;
        iid uuid:=current_setting('b56.test_invoice')::uuid;
        carrier uuid:=current_setting('b56.test_carrier')::uuid;
BEGIN
    IF auth.uid() IS DISTINCT FROM current_setting('b56.test_actor')::uuid THEN
        RAISE EXCEPTION 'B56 TEST STOP: user simulation failed';
    END IF;
    BEGIN
        PERFORM public.dispatchly_issue_invoice('00000000-0000-0000-0000-000000000000'::uuid,iid);
        RAISE EXCEPTION USING ERRCODE='XX000', MESSAGE='FAIL: wrong agency allowed';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'PASS: wrong agency denied';
    END;
    result:=public.dispatchly_issue_invoice(agency,iid);
    IF result->>'id' IS DISTINCT FROM iid::text OR result->>'agency_id' IS DISTINCT FROM agency::text
       OR result->>'carrier_id' IS DISTINCT FROM carrier::text OR result->>'status' IS DISTINCT FROM 'issued'
       OR coalesce(result->>'invoice_number','') !~ '^INV-[0-9]{4}-[0-9]{6}$'
       OR (result->>'fee_cents')::bigint IS DISTINCT FROM 12000
       OR (result->>'total_gross_cents')::bigint IS DISTINCT FROM 200000
       OR (result->>'issued_date')::date IS DISTINCT FROM ((result->>'issued_at')::timestamptz AT TIME ZONE 'UTC')::date
       OR split_part(result->>'invoice_number','-',2) IS DISTINCT FROM to_char((result->>'issued_date')::date,'YYYY') THEN
        RAISE EXCEPTION 'FAIL: unexpected issuance response';
    END IF;
    PERFORM set_config('b56.test_number',result->>'invoice_number',true);
    RAISE NOTICE 'PASS: successful issuance %, saved amounts unchanged',result->>'invoice_number';
    BEGIN
        PERFORM public.dispatchly_issue_invoice(agency,iid);
        RAISE EXCEPTION USING ERRCODE='XX000', MESSAGE='FAIL: duplicate issuance allowed';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
        IF SQLERRM <> 'Only draft invoices may be issued' THEN RAISE; END IF;
        RAISE NOTICE 'PASS: duplicate issuance rejected';
    END;
END;
$behavior$;

RESET ROLE;
DO $audit$
DECLARE iid uuid:=current_setting('b56.test_invoice')::uuid;
        agency uuid:=current_setting('b56.test_agency')::uuid;
        number text:=current_setting('b56.test_number');
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.invoices i WHERE i.id=iid AND i.status='issued'
        AND i.invoice_number=number AND i.fee_cents=12000 AND i.total_gross_cents=200000) THEN
        RAISE EXCEPTION 'FAIL: stored invoice mismatch';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM dispatchly_private.b56_issuance_events e
        JOIN public.invoices i ON i.id=e.invoice_id
        WHERE e.invoice_id=iid AND e.agency_id=agency AND e.carrier_id=i.carrier_id
        AND e.invoice_number=number AND e.issued_by=current_setting('b56.test_actor')::uuid
        AND e.issued_at=i.issued_at AND e.issued_date=i.issued_date
        AND e.fee_cents=12000 AND e.total_gross_cents=200000) THEN
        RAISE EXCEPTION 'FAIL: missing or inconsistent audit event';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM dispatchly_private.b56_invoice_counters c
        WHERE c.agency_id=agency AND c.issue_year=split_part(number,'-',2)::integer
        AND c.last_number=split_part(number,'-',3)::integer) THEN
        RAISE EXCEPTION 'FAIL: sequence counter mismatch';
    END IF;
    RAISE NOTICE 'PASS: invoice, audit event and counter reconcile';
    BEGIN
        UPDATE public.invoices SET fee_cents=fee_cents+1 WHERE id=iid;
        RAISE EXCEPTION USING ERRCODE='XX000', MESSAGE='FAIL: issued header changed';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
        IF SQLERRM NOT IN ('Issued invoice is locked; controlled lifecycle operations pending','Finalized invoice financial fields are locked') THEN RAISE; END IF;
        RAISE NOTICE 'PASS: issued financial header locked';
    END;
    BEGIN
        UPDATE public.invoice_lines SET description=description||' QA' WHERE invoice_id=iid;
        RAISE EXCEPTION USING ERRCODE='XX000', MESSAGE='FAIL: issued line changed';
    EXCEPTION WHEN SQLSTATE 'P0001' THEN
        IF SQLERRM NOT IN ('Issued invoice lines are locked','Finalized invoice lines are locked') THEN RAISE; END IF;
        RAISE NOTICE 'PASS: issued invoice lines locked';
    END;
    RAISE NOTICE 'ALL B56 ROLLBACK BEHAVIOR CHECKS PASSED';
END;
$audit$;
ROLLBACK;
-- Verify nothing persisted; migration itself remains installed.
SELECT i.status,i.invoice_number,i.fee_cents,i.total_gross_cents,
       NOT EXISTS (SELECT 1 FROM dispatchly_private.b56_issuance_events e WHERE e.invoice_id=i.id) AS no_issuance_event
FROM public.invoices i WHERE i.id='92df1b2f-06b6-4867-a896-0eaa92de0fd7'::uuid;
