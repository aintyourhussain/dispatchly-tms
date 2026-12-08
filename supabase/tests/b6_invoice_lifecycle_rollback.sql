-- Development only. Entire script in one SQL Editor execution.
-- Requires B56 + B6 migrations. Simulated JWT claims, not real JWT or concurrency proof.
BEGIN ISOLATION LEVEL READ COMMITTED;
SET LOCAL lock_timeout='10s';
SET LOCAL statement_timeout='90s';
SELECT set_config('b6.invoice','92df1b2f-06b6-4867-a896-0eaa92de0fd7',true);
SELECT set_config('b6.actor','REPLACE_WITH_DEV_OWNER_UUID',true);
DO $$
DECLARE v public.invoices%ROWTYPE;
BEGIN
 SELECT * INTO v FROM public.invoices WHERE id=current_setting('b6.invoice')::uuid;
 IF NOT FOUND OR v.status<>'draft' OR v.invoice_number IS NOT NULL OR v.fee_cents<>12000 THEN RAISE EXCEPTION 'B6 TEST STOP: expected $120 draft fixture'; END IF;
 IF NOT EXISTS(SELECT 1 FROM auth.users WHERE id=current_setting('b6.actor')::uuid) THEN RAISE EXCEPTION 'B6 TEST STOP: use actual Development owner UUID'; END IF;
 PERFORM set_config('b6.agency',v.agency_id::text,true);
 IF has_function_privilege('anon','public.dispatchly_record_invoice_payment(uuid,uuid,uuid,bigint,text,text,date)','EXECUTE') OR has_table_privilege('authenticated','dispatchly_private.b6_payments','INSERT') THEN RAISE EXCEPTION 'B6 TEST STOP: unsafe payment grants'; END IF;
END $$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',current_setting('b6.actor'),true);
SELECT set_config('request.jwt.claims',jsonb_build_object('sub',current_setting('b6.actor'),'role','authenticated')::text,true);
DO $$
DECLARE a uuid:=current_setting('b6.agency')::uuid; i uuid:=current_setting('b6.invoice')::uuid;
 r uuid:=gen_random_uuid(); d date; x jsonb; y jsonb; n text;
BEGIN
 x:=public.dispatchly_issue_invoice(a,i); d:=(x->>'issued_date')::date; n:=x->>'invoice_number';
 IF x->>'status'<>'issued' THEN RAISE EXCEPTION 'FAIL: issuance'; END IF;
 -- Exercise unpaid void in a nested subtransaction and deliberately undo it.
 BEGIN
  x:=public.dispatchly_void_invoice(a,i,'QA rollback cancellation');
  IF x->>'status'<>'void' OR x->>'invoice_number' IS DISTINCT FROM n THEN RAISE EXCEPTION 'FAIL: void'; END IF;
  x:=public.dispatchly_invoice_payment_history(a,i);
  IF x->>'status'<>'void' OR x->>'outstanding_cents'<>'0' OR x->'void_event'='null'::jsonb THEN RAISE EXCEPTION 'FAIL: void history'; END IF;
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='Undo test cancellation';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN RAISE NOTICE 'PASS: unpaid invoice void retains number and audit'; END;
 x:=public.dispatchly_record_invoice_payment(a,i,r,6000,'ach','QA partial',d);
 IF x->>'status'<>'issued' OR x->>'recorded_payment_cents'<>'6000' OR x->>'outstanding_cents'<>'6000' THEN RAISE EXCEPTION 'FAIL: partial payment'; END IF;
 y:=public.dispatchly_record_invoice_payment(a,i,r,6000,'ach','QA partial',d);
 IF y->>'payment_id' IS DISTINCT FROM x->>'payment_id' OR y->>'recorded_payment_cents'<>'6000' THEN RAISE EXCEPTION 'FAIL: idempotency'; END IF;
 RAISE NOTICE 'PASS: partial payment and idempotent replay';
 BEGIN
  PERFORM public.dispatchly_record_invoice_payment(a,i,gen_random_uuid(),6001,'ach','QA overpay',d);
  RAISE EXCEPTION USING ERRCODE='XX000',MESSAGE='FAIL: overpayment accepted';
 EXCEPTION WHEN SQLSTATE 'P0001' THEN RAISE NOTICE 'PASS: overpayment denied'; END;
 BEGIN
  PERFORM public.dispatchly_void_invoice(a,i,'QA partially paid void');
  RAISE EXCEPTION USING ERRCODE='XX000',MESSAGE='FAIL: partially paid void allowed';
 EXCEPTION WHEN SQLSTATE 'P0001' THEN RAISE NOTICE 'PASS: partially paid void denied'; END;
 x:=public.dispatchly_record_invoice_payment(a,i,gen_random_uuid(),6000,'check','QA full',d);
 IF x->>'status'<>'paid' OR x->>'outstanding_cents'<>'0' THEN RAISE EXCEPTION 'FAIL: full payment'; END IF;
 x:=public.dispatchly_invoice_payment_history(a,i);
 IF jsonb_array_length(x->'payments')<>2 OR x->>'recorded_payment_cents'<>'12000' THEN RAISE EXCEPTION 'FAIL: history reconciliation'; END IF;
 RAISE NOTICE 'PASS: fully paid invoice and payment history';
END $$;
RESET ROLE;
DO $$
DECLARE i uuid:=current_setting('b6.invoice')::uuid;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.invoices WHERE id=i AND status='paid' AND fee_cents=12000 AND recorded_payment_cents=12000 AND paid_at IS NOT NULL) THEN RAISE EXCEPTION 'FAIL: stored lifecycle mismatch'; END IF;
 BEGIN
  UPDATE public.invoices SET fee_cents=fee_cents+1 WHERE id=i;
  RAISE EXCEPTION USING ERRCODE='XX000',MESSAGE='FAIL: financial mutation permitted';
 EXCEPTION WHEN SQLSTATE 'P0001' THEN RAISE NOTICE 'PASS: paid financial data immutable'; END;
 RAISE NOTICE 'ALL B6 ROLLBACK CHECKS PASSED';
END $$;
ROLLBACK;
SELECT status,invoice_number,fee_cents,recorded_payment_cents FROM public.invoices WHERE id='92df1b2f-06b6-4867-a896-0eaa92de0fd7';
