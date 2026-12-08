-- B6: Development only; apply AFTER B5.6 issuance migration.
-- Manual USD payment ledger (not a payment processor). No legacy balances guessed.
BEGIN;
SET LOCAL lock_timeout='10s';
SET LOCAL statement_timeout='90s';
DO $$
BEGIN
 IF to_regclass('dispatchly_private.b56_issuance_events') IS NULL
 OR to_regprocedure('public.dispatchly_issue_invoice(uuid,uuid)') IS NULL
 OR to_regprocedure('dispatchly_private.b56_guard_issued_header()') IS NULL
 OR to_regprocedure('dispatchly_private.b56_guard_issued_lines()') IS NULL THEN
  RAISE EXCEPTION 'B6 STOP: install B5.6 first';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='public.invoices'::regclass AND tgname='b56_guard_issued_header' AND tgenabled IN ('O','A'))
 OR NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='public.invoice_lines'::regclass AND tgname='b56_guard_issued_lines' AND tgenabled IN ('O','A')) THEN
  RAISE EXCEPTION 'B6 STOP: B56 guards missing or disabled';
 END IF;
 IF EXISTS (SELECT 1 FROM unnest(ARRAY['anon','authenticated']) AS roles(r)
  CROSS JOIN unnest(ARRAY['public.invoices','public.invoice_lines']) AS tables(t)
  WHERE has_table_privilege(r,t,'INSERT,UPDATE,DELETE') OR has_any_column_privilege(r,t,'INSERT,UPDATE')) THEN
  RAISE EXCEPTION 'B6 STOP: direct billing writes granted';
 END IF;
 IF EXISTS (SELECT 1 FROM dispatchly_private.b56_issuance_events e JOIN public.invoices i ON i.id=e.invoice_id WHERE i.status<>'issued' OR i.paid_at IS NOT NULL OR i.paid_date IS NOT NULL) THEN
  RAISE EXCEPTION 'B6 STOP: existing B56 invoice lifecycle differs from expected baseline';
 END IF;
END $$;
LOCK TABLE public.invoices, public.invoice_lines IN SHARE ROW EXCLUSIVE MODE;
ALTER TABLE public.invoices ADD COLUMN recorded_payment_cents bigint CHECK(recorded_payment_cents>=0 AND recorded_payment_cents<=fee_cents);
-- NULL means historical/unmanaged balance; never infer payment from old status.
UPDATE public.invoices i SET recorded_payment_cents=0 WHERE EXISTS(SELECT 1 FROM dispatchly_private.b56_issuance_events e WHERE e.invoice_id=i.id);
CREATE TABLE dispatchly_private.b6_payments (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), invoice_id uuid NOT NULL REFERENCES public.invoices(id),
 agency_id uuid NOT NULL, carrier_id uuid NOT NULL, request_id uuid NOT NULL,
 amount_cents bigint NOT NULL CHECK(amount_cents>0), method text NOT NULL CHECK(method IN ('ach','wire','check','cash','card','other')),
 reference text NOT NULL CHECK(char_length(reference)<=200), received_date date NOT NULL,
 recorded_by uuid NOT NULL, recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(invoice_id,request_id)
);
CREATE TABLE dispatchly_private.b6_void_events (
 invoice_id uuid PRIMARY KEY REFERENCES public.invoices(id), agency_id uuid NOT NULL, carrier_id uuid NOT NULL,
 previous_status text NOT NULL CHECK(previous_status IN ('draft','issued')), reason text NOT NULL CHECK(char_length(reason) BETWEEN 5 AND 500),
 voided_by uuid NOT NULL, voided_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
ALTER TABLE dispatchly_private.b6_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispatchly_private.b6_void_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON dispatchly_private.b6_payments,dispatchly_private.b6_void_events FROM PUBLIC,anon,authenticated,service_role;
-- Retain B56 financial freeze, permit only reconciled lifecycle transitions.
CREATE OR REPLACE FUNCTION dispatchly_private.b56_guard_issued_header()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE managed boolean; cancelled boolean; total numeric; last_at timestamptz; last_date date;
BEGIN
 SELECT EXISTS(SELECT 1 FROM dispatchly_private.b56_issuance_events e WHERE e.invoice_id=OLD.id),
        EXISTS(SELECT 1 FROM dispatchly_private.b6_void_events e WHERE e.invoice_id=OLD.id)
 INTO managed,cancelled;
 IF TG_OP='DELETE' THEN
  IF managed OR cancelled THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Finalized invoice cannot be deleted'; END IF;
  RETURN OLD;
 END IF;
 IF NOT managed AND NOT cancelled THEN
  -- B56 writes the audit event immediately after the status update, in the same transaction.
  IF OLD.status='draft' AND NEW.status='issued' AND NEW.invoice_number ~ '^INV-[0-9]{4}-[0-9]{6}$' THEN
   NEW.recorded_payment_cents:=0;
  ELSIF NEW.recorded_payment_cents IS DISTINCT FROM OLD.recorded_payment_cents THEN
   RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Unmanaged payment balance cannot be edited';
  END IF;
  RETURN NEW;
 END IF;
 IF ROW(NEW.id,NEW.agency_id,NEW.carrier_id,NEW.invoice_number,NEW.issued_at,NEW.issued_date,NEW.period_start,NEW.period_end,NEW.fee_type,NEW.fee_bps,NEW.weekly_fee_cents,NEW.total_gross_cents,NEW.fee_cents)
 IS DISTINCT FROM ROW(OLD.id,OLD.agency_id,OLD.carrier_id,OLD.invoice_number,OLD.issued_at,OLD.issued_date,OLD.period_start,OLD.period_end,OLD.fee_type,OLD.fee_bps,OLD.weekly_fee_cents,OLD.total_gross_cents,OLD.fee_cents) THEN
  RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Finalized invoice financial fields are locked';
 END IF;
 IF OLD.status IN ('paid','void') THEN
  IF ROW(NEW.status,NEW.recorded_payment_cents,NEW.paid_at,NEW.paid_date) IS DISTINCT FROM ROW(OLD.status,OLD.recorded_payment_cents,OLD.paid_at,OLD.paid_date) THEN
   RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Final invoice status is locked';
  END IF;
  RETURN NEW;
 END IF;
 SELECT coalesce(sum(p.amount_cents),0),max(p.recorded_at),max(p.received_date) INTO total,last_at,last_date FROM dispatchly_private.b6_payments p WHERE p.invoice_id=OLD.id;
 IF cancelled THEN
  IF OLD.status NOT IN ('draft','issued') OR NEW.status<>'void' OR total<>0 OR NEW.recorded_payment_cents IS DISTINCT FROM OLD.recorded_payment_cents OR NEW.paid_at IS DISTINCT FROM OLD.paid_at OR NEW.paid_date IS DISTINCT FROM OLD.paid_date THEN
   RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Invalid void transition';
  END IF;
 ELSIF managed THEN
  IF OLD.status<>'issued' OR NEW.recorded_payment_cents IS DISTINCT FROM total OR total>OLD.fee_cents OR total<coalesce(OLD.recorded_payment_cents,0)
   OR NEW.status IS DISTINCT FROM (CASE WHEN total=OLD.fee_cents AND total>0 THEN 'paid' ELSE 'issued' END)
   OR NEW.paid_at IS DISTINCT FROM (CASE WHEN NEW.status='paid' THEN last_at ELSE NULL END)
   OR NEW.paid_date IS DISTINCT FROM (CASE WHEN NEW.status='paid' THEN last_date ELSE NULL END) THEN
   RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Payment ledger does not authorize invoice transition';
  END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION dispatchly_private.b56_guard_issued_lines()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE old_id uuid; new_id uuid; stamp timestamptz;
BEGIN
 IF TG_OP<>'INSERT' THEN old_id:=OLD.invoice_id; END IF;
 IF TG_OP<>'DELETE' THEN new_id:=NEW.invoice_id; END IF;
 PERFORM 1 FROM public.invoices i WHERE i.id=old_id OR i.id=new_id ORDER BY i.id FOR UPDATE;
 IF EXISTS(SELECT 1 FROM dispatchly_private.b56_issuance_events e WHERE e.invoice_id=old_id OR e.invoice_id=new_id)
 OR EXISTS(SELECT 1 FROM dispatchly_private.b6_void_events e WHERE e.invoice_id=old_id OR e.invoice_id=new_id) THEN
  IF TG_OP='UPDATE' THEN
   SELECT e.voided_at INTO stamp FROM dispatchly_private.b6_void_events e JOIN public.invoices i ON i.id=e.invoice_id AND i.status='void' WHERE e.invoice_id=old_id;
   IF stamp IS NOT NULL AND OLD.voided_at IS NULL AND NEW.voided_at=stamp AND (to_jsonb(NEW)-'voided_at')=(to_jsonb(OLD)-'voided_at') THEN RETURN NEW; END IF;
  END IF;
  RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Finalized invoice lines are locked';
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF;
 RETURN NEW;
END $$;
-- Shared authorization + carrier lock in the same order as B2/B56.
CREATE FUNCTION dispatchly_private.b6_lock_invoice(p_agency_id uuid,p_invoice_id uuid,p_roles text[])
RETURNS public.invoices LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v public.invoices%ROWTYPE; c uuid;
BEGIN
 IF auth.uid() IS NULL OR NOT coalesce(dispatchly_private.has_role(p_agency_id,p_roles),false) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Invoice operation denied'; END IF;
 IF current_setting('transaction_isolation')<>'read committed' THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='READ COMMITTED required'; END IF;
 SELECT carrier_id INTO c FROM public.invoices WHERE id=p_invoice_id AND agency_id=p_agency_id;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Invoice not found'; END IF;
 IF NOT coalesce(dispatchly_private.can_access_carrier(p_agency_id,c),false) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Invoice operation denied'; END IF;
 PERFORM 1 FROM public.agency_carriers WHERE agency_id=p_agency_id AND carrier_id=c FOR UPDATE;
 SELECT * INTO v FROM public.invoices WHERE id=p_invoice_id AND agency_id=p_agency_id AND carrier_id=c FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Invoice not found'; END IF;
 RETURN v;
END $$;
CREATE FUNCTION public.dispatchly_record_invoice_payment(p_agency_id uuid,p_invoice_id uuid,p_request_id uuid,p_amount_cents bigint,p_method text,p_reference text,p_received_date date)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v public.invoices%ROWTYPE; prior dispatchly_private.b6_payments%ROWTYPE; total bigint; ts timestamptz; d date; payment uuid;
BEGIN
 v:=dispatchly_private.b6_lock_invoice(p_agency_id,p_invoice_id,ARRAY['owner','manager','accountant']);
 IF p_request_id IS NULL OR p_amount_cents IS NULL OR p_amount_cents<=0 OR p_method IS NULL OR p_method NOT IN ('ach','wire','check','cash','card','other') OR p_reference IS NULL OR char_length(p_reference)>200 OR p_received_date IS NULL OR p_received_date>(clock_timestamp() AT TIME ZONE 'UTC')::date THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Invalid payment details'; END IF;
 SELECT * INTO prior FROM dispatchly_private.b6_payments WHERE invoice_id=p_invoice_id AND request_id=p_request_id;
 IF FOUND THEN
  IF ROW(prior.amount_cents,prior.method,prior.reference,prior.received_date) IS DISTINCT FROM ROW(p_amount_cents,p_method,p_reference,p_received_date) THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Payment request ID already used with different details'; END IF;
  payment:=prior.id;
 ELSE
  IF v.status<>'issued' OR v.recorded_payment_cents IS NULL OR NOT EXISTS(SELECT 1 FROM dispatchly_private.b56_issuance_events e WHERE e.invoice_id=v.id) THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Only managed issued invoices accept payments'; END IF;
  IF p_received_date<v.issued_date THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Payment date precedes issuance'; END IF;
  IF p_amount_cents>v.fee_cents-v.recorded_payment_cents THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Payment exceeds outstanding balance'; END IF;
  INSERT INTO dispatchly_private.b6_payments(invoice_id,agency_id,carrier_id,request_id,amount_cents,method,reference,received_date,recorded_by)
   VALUES(v.id,v.agency_id,v.carrier_id,p_request_id,p_amount_cents,p_method,p_reference,p_received_date,auth.uid()) RETURNING id INTO payment;
  SELECT sum(amount_cents)::bigint,max(recorded_at),max(received_date) INTO total,ts,d FROM dispatchly_private.b6_payments WHERE invoice_id=v.id;
  UPDATE public.invoices SET recorded_payment_cents=total,status=CASE WHEN total=fee_cents THEN 'paid' ELSE 'issued' END,
   paid_at=CASE WHEN total=fee_cents THEN ts ELSE NULL END,paid_date=CASE WHEN total=fee_cents THEN d ELSE NULL END WHERE id=v.id RETURNING * INTO v;
 END IF;
 RETURN jsonb_build_object('id',v.id,'agency_id',v.agency_id,'status',v.status,'payment_id',payment,'fee_cents',v.fee_cents,'recorded_payment_cents',v.recorded_payment_cents,'outstanding_cents',v.fee_cents-v.recorded_payment_cents);
END $$;
CREATE FUNCTION public.dispatchly_void_invoice(p_agency_id uuid,p_invoice_id uuid,p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v public.invoices%ROWTYPE; stamp timestamptz;
BEGIN
 v:=dispatchly_private.b6_lock_invoice(p_agency_id,p_invoice_id,ARRAY['owner','manager']);
 IF p_reason IS NULL OR char_length(btrim(p_reason)) NOT BETWEEN 5 AND 500 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='Void reason must be 5-500 characters'; END IF;
 IF NOT ((v.status='draft' AND v.invoice_number IS NULL) OR (v.status='issued' AND v.recorded_payment_cents=0 AND EXISTS(SELECT 1 FROM dispatchly_private.b56_issuance_events e WHERE e.invoice_id=v.id))) OR EXISTS(SELECT 1 FROM dispatchly_private.b6_payments p WHERE p.invoice_id=v.id) THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Only unpaid managed invoices or unnumbered drafts may be voided'; END IF;
 INSERT INTO dispatchly_private.b6_void_events(invoice_id,agency_id,carrier_id,previous_status,reason,voided_by) VALUES(v.id,v.agency_id,v.carrier_id,v.status,btrim(p_reason),auth.uid()) RETURNING voided_at INTO stamp;
 UPDATE public.invoices SET status='void' WHERE id=v.id;
 UPDATE public.invoice_lines SET voided_at=stamp WHERE invoice_id=v.id AND voided_at IS NULL;
 RETURN jsonb_build_object('id',v.id,'agency_id',v.agency_id,'status','void','invoice_number',v.invoice_number);
END $$;
CREATE FUNCTION public.dispatchly_invoice_payment_history(p_agency_id uuid,p_invoice_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE v public.invoices%ROWTYPE; rows jsonb; event jsonb; issuance jsonb;
BEGIN
 IF auth.uid() IS NULL OR NOT coalesce(dispatchly_private.has_role(p_agency_id,ARRAY['owner','manager','accountant']),false) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Invoice access denied'; END IF;
 SELECT * INTO v FROM public.invoices WHERE id=p_invoice_id AND agency_id=p_agency_id;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Invoice not found'; END IF;
 IF NOT coalesce(dispatchly_private.can_access_carrier(p_agency_id,v.carrier_id),false) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Invoice access denied'; END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(p) ORDER BY p.recorded_at,p.id),'[]'::jsonb) INTO rows FROM dispatchly_private.b6_payments p WHERE p.invoice_id=v.id AND p.agency_id=p_agency_id;
 SELECT to_jsonb(e) INTO event FROM dispatchly_private.b6_void_events e WHERE e.invoice_id=v.id AND e.agency_id=p_agency_id;
 SELECT to_jsonb(e) INTO issuance FROM dispatchly_private.b56_issuance_events e WHERE e.invoice_id=v.id AND e.agency_id=p_agency_id;
 RETURN jsonb_build_object('id',v.id,'agency_id',v.agency_id,'status',v.status,'fee_cents',v.fee_cents,'recorded_payment_cents',v.recorded_payment_cents,'outstanding_cents',CASE WHEN v.status='void' THEN 0 ELSE v.fee_cents-v.recorded_payment_cents END,'payments',rows,'void_event',event,'issuance_event',issuance);
END $$;
REVOKE ALL ON FUNCTION dispatchly_private.b6_lock_invoice(uuid,uuid,text[]) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.dispatchly_record_invoice_payment(uuid,uuid,uuid,bigint,text,text,date),public.dispatchly_void_invoice(uuid,uuid,text),public.dispatchly_invoice_payment_history(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.dispatchly_record_invoice_payment(uuid,uuid,uuid,bigint,text,text,date),public.dispatchly_void_invoice(uuid,uuid,text),public.dispatchly_invoice_payment_history(uuid,uuid) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
