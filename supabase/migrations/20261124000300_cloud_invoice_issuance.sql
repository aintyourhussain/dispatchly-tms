-- Dispatchly TMS B5.6B/C — DEVELOPMENT ONLY.
-- Apply as one transaction in the Development SQL editor.
-- No invoices are issued by installing this migration.
BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
DECLARE
    r record;
    t text;
    role_name text;
BEGIN
    IF to_regclass('public.agency_carriers') IS NULL
       OR to_regclass('public.invoices') IS NULL
       OR to_regclass('public.invoice_lines') IS NULL
       OR to_regclass('public.loads') IS NULL
       OR to_regprocedure('dispatchly_private.has_role(uuid,text[])') IS NULL
       OR to_regprocedure('dispatchly_private.can_access_carrier(uuid,uuid)') IS NULL
       OR to_regprocedure('dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('public.dispatchly_create_draft_invoice(uuid,uuid,date,date)') IS NULL
       OR to_regprocedure('dispatchly_private.guard_invoice_pod_issuance()') IS NULL
       OR to_regprocedure('dispatchly_private.guard_pod_invoice_line()') IS NULL THEN
        RAISE EXCEPTION 'B56 STOP: B2/E5 prerequisites missing';
    END IF;
    IF to_regclass('dispatchly_private.b56_invoice_counters') IS NOT NULL
       OR to_regclass('dispatchly_private.b56_issuance_events') IS NOT NULL
       OR to_regprocedure('public.dispatchly_issue_invoice(uuid,uuid)') IS NOT NULL THEN
        RAISE EXCEPTION 'B56 STOP: issuance objects already exist; inspect before rerunning';
    END IF;
    FOR r IN SELECT * FROM (VALUES
        ('invoices','id'), ('invoices','agency_id'), ('invoices','carrier_id'),
        ('invoices','invoice_number'), ('invoices','status'),
        ('invoices','period_start'), ('invoices','period_end'),
        ('invoices','fee_type'), ('invoices','fee_bps'), ('invoices','weekly_fee_cents'),
        ('invoices','total_gross_cents'), ('invoices','fee_cents'),
        ('invoices','issued_at'), ('invoices','issued_date'),
        ('invoice_lines','id'), ('invoice_lines','invoice_id'),
        ('invoice_lines','agency_id'), ('invoice_lines','carrier_id'),
        ('invoice_lines','load_id'), ('invoice_lines','line_type'),
        ('invoice_lines','description'), ('invoice_lines','gross_cents'),
        ('invoice_lines','fee_bps'), ('invoice_lines','fee_cents'), ('invoice_lines','voided_at'),
        ('agency_carriers','agency_id'), ('agency_carriers','carrier_id'), ('agency_carriers','status'),
        ('loads','id'), ('loads','agency_id'), ('loads','carrier_id'),
        ('loads','delivery_date'), ('loads','gross_cents')
    ) AS required(table_name,column_name) LOOP
        IF NOT EXISTS (SELECT 1 FROM information_schema.columns c
                       WHERE c.table_schema='public' AND c.table_name=r.table_name
                         AND c.column_name=r.column_name) THEN
            RAISE EXCEPTION 'B56 STOP: missing %.%', r.table_name, r.column_name;
        END IF;
    END LOOP;
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns c
        WHERE c.table_schema='public' AND c.table_name='invoices'
          AND c.column_name='invoice_number' AND c.data_type IN ('text','character varying')
          AND (c.character_maximum_length IS NULL OR c.character_maximum_length >= 15)) THEN
        RAISE EXCEPTION 'B56 STOP: invoice_number cannot hold proposed numbering format';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns c WHERE c.table_schema='public'
        AND c.table_name='invoices' AND c.column_name='issued_at' AND c.data_type='timestamp with time zone')
       OR NOT EXISTS (SELECT 1 FROM information_schema.columns c WHERE c.table_schema='public'
        AND c.table_name='invoices' AND c.column_name='issued_date' AND c.data_type='date') THEN
        RAISE EXCEPTION 'B56 STOP: issuance date/timestamp types need review';
    END IF;
    FOREACH t IN ARRAY ARRAY['invoices','invoice_lines'] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_class WHERE oid=to_regclass('public.'||t) AND relrowsecurity) THEN
            RAISE EXCEPTION 'B56 STOP: RLS disabled on %', t;
        END IF;
        FOREACH role_name IN ARRAY ARRAY['anon','authenticated'] LOOP
            IF has_any_column_privilege(role_name,'public.'||t,'INSERT')
               OR has_any_column_privilege(role_name,'public.'||t,'UPDATE')
               OR has_table_privilege(role_name,'public.'||t,'DELETE')
               OR has_table_privilege(role_name,'public.'||t,'TRUNCATE') THEN
                RAISE EXCEPTION 'B56 STOP: % has direct write privileges on %', role_name,t;
            END IF;
        END LOOP;
    END LOOP;
    IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='public.invoices'::regclass
        AND tgname='invoices_6c3ee_guard_pod_issuance' AND tgenabled IN ('O','A')
        AND NOT tgisinternal AND tgfoid='dispatchly_private.guard_invoice_pod_issuance()'::regprocedure
        AND (tgtype::int & 1)<>0 AND (tgtype::int & 2)<>0 AND (tgtype::int & 16)<>0)
       OR NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='public.invoice_lines'::regclass
        AND tgname='invoice_lines_6c3ee_require_pod' AND tgenabled IN ('O','A')
        AND NOT tgisinternal AND tgfoid='dispatchly_private.guard_pod_invoice_line()'::regprocedure
        AND (tgtype::int & 1)<>0 AND (tgtype::int & 2)<>0 AND (tgtype::int & 4)<>0 AND (tgtype::int & 16)<>0) THEN
        RAISE EXCEPTION 'B56 STOP: existing E5 billing triggers missing or disabled';
    END IF;
    IF position('load_has_verified_pod' IN pg_get_functiondef('dispatchly_private.guard_invoice_pod_issuance()'::regprocedure))=0
       OR position('load_has_verified_pod' IN pg_get_functiondef('dispatchly_private.guard_pod_invoice_line()'::regprocedure))=0 THEN
        RAISE EXCEPTION 'B56 STOP: existing guards do not use trusted POD helper';
    END IF;
    IF position('validation_sha256' IN pg_get_functiondef('dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)'::regprocedure))=0
       OR position('attestation_version' IN pg_get_functiondef('dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)'::regprocedure))=0
       OR position('storage.objects' IN pg_get_functiondef('dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)'::regprocedure))=0 THEN
        RAISE EXCEPTION 'B56 STOP: trusted POD helper is not at the E5 baseline';
    END IF;
    -- Conservative check: stop on another callable invoice RPC rather than assume it is safe.
    IF EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
       WHERE n.nspname='public' AND p.proname ILIKE '%invoice%'
         AND p.proname NOT IN ('dispatchly_create_draft_invoice','dispatchly_preview_draft_invoice')
         AND (has_function_privilege('authenticated',p.oid,'EXECUTE') OR has_function_privilege('anon',p.oid,'EXECUTE'))) THEN
        RAISE EXCEPTION 'B56 STOP: other callable invoice RPC exists; review complete preflight report';
    END IF;
    -- Do not remove a global invoice-number uniqueness rule. Stop if one may conflict.
    IF EXISTS (SELECT 1 FROM pg_index x WHERE x.indrelid='public.invoices'::regclass
       AND x.indisunique AND pg_get_indexdef(x.indexrelid) ~* '\minvoice_number\M'
       AND NOT EXISTS (SELECT 1 FROM pg_attribute a WHERE a.attrelid=x.indrelid
                      AND a.attname='agency_id'
                      AND a.attnum IN (SELECT k.attnum FROM unnest(x.indkey::smallint[]) WITH ORDINALITY k(attnum,ord)
                                      WHERE k.ord <= x.indnkeyatts))) THEN
        RAISE EXCEPTION 'B56 STOP: global or expression invoice-number uniqueness may conflict with per-agency numbering';
    END IF;
END;
$preflight$;

LOCK TABLE public.agency_carriers, public.invoices, public.invoice_lines IN SHARE ROW EXCLUSIVE MODE;
DO $data$
BEGIN
    IF EXISTS (SELECT 1 FROM public.invoices WHERE status='draft' AND invoice_number IS NOT NULL) THEN
        RAISE EXCEPTION 'B56 STOP: numbered legacy drafts require review';
    END IF;
    IF EXISTS (SELECT 1 FROM public.invoices WHERE status IN ('issued','paid')
               AND (invoice_number IS NULL OR btrim(invoice_number)='')) THEN
        RAISE EXCEPTION 'B56 STOP: existing issued/paid invoice without number';
    END IF;
    IF EXISTS (SELECT 1 FROM public.invoices WHERE invoice_number IS NOT NULL
               GROUP BY agency_id,invoice_number HAVING count(*)>1) THEN
        RAISE EXCEPTION 'B56 STOP: duplicate invoice numbers in existing agency data';
    END IF;
END;
$data$;

CREATE UNIQUE INDEX b56_invoice_number_per_agency_uidx
    ON public.invoices (agency_id,invoice_number) WHERE invoice_number IS NOT NULL;

CREATE TABLE dispatchly_private.b56_invoice_counters (
    agency_id uuid NOT NULL,
    issue_year integer NOT NULL CHECK (issue_year BETWEEN 1 AND 9999),
    last_number integer NOT NULL CHECK (last_number BETWEEN 0 AND 999999),
    PRIMARY KEY (agency_id,issue_year)
);
CREATE TABLE dispatchly_private.b56_issuance_events (
    invoice_id uuid PRIMARY KEY,
    agency_id uuid NOT NULL,
    carrier_id uuid NOT NULL,
    invoice_number text NOT NULL,
    issued_by uuid NOT NULL,
    issued_at timestamptz NOT NULL,
    issued_date date NOT NULL,
    total_gross_cents bigint NOT NULL,
    fee_cents bigint NOT NULL,
    UNIQUE (agency_id,invoice_number)
);
ALTER TABLE dispatchly_private.b56_invoice_counters ENABLE ROW LEVEL SECURITY;
ALTER TABLE dispatchly_private.b56_issuance_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON dispatchly_private.b56_invoice_counters, dispatchly_private.b56_issuance_events
FROM PUBLIC, anon, authenticated, service_role;

-- Include previously issued and voided numbers in the seed, never renumber them.
INSERT INTO dispatchly_private.b56_invoice_counters (agency_id,issue_year,last_number)
SELECT agency_id, split_part(invoice_number,'-',2)::integer,
       max(split_part(invoice_number,'-',3)::integer)
FROM public.invoices
WHERE invoice_number ~ '^INV-[0-9]{4}-[0-9]{6}$'
GROUP BY agency_id,split_part(invoice_number,'-',2)::integer;

CREATE FUNCTION public.dispatchly_issue_invoice(p_agency_id uuid,p_invoice_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $rpc$
DECLARE
    v_actor uuid := auth.uid();
    v_carrier uuid;
    v_invoice public.invoices%ROWTYPE;
    v_line public.invoice_lines%ROWTYPE;
    v_load public.loads%ROWTYPE;
    v_count integer := 0;
    v_gross numeric := 0;
    v_fee numeric := 0;
    v_time timestamptz;
    v_date date;
    v_year integer;
    v_next integer;
    v_number text;
BEGIN
    IF v_actor IS NULL OR NOT coalesce(dispatchly_private.has_role(
        p_agency_id,ARRAY['owner','manager','accountant']::text[]),false) THEN
        RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Invoice issuance permission denied';
    END IF;
    IF current_setting('transaction_isolation') <> 'read committed' THEN
        RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Invoice issuance requires READ COMMITTED';
    END IF;
    SELECT i.carrier_id INTO v_carrier FROM public.invoices i
      WHERE i.id=p_invoice_id AND i.agency_id=p_agency_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE='P0002', MESSAGE='Invoice not found';
    END IF;
    IF NOT coalesce(dispatchly_private.can_access_carrier(p_agency_id,v_carrier),false) THEN
        RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Invoice issuance permission denied';
    END IF;
    -- Same per-carrier lock as B2, before invoice row lock.
    PERFORM 1 FROM public.agency_carriers ac WHERE ac.agency_id=p_agency_id
        AND ac.carrier_id=v_carrier AND ac.status='active' FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Carrier is inactive or unavailable';
    END IF;
    SELECT i.* INTO v_invoice FROM public.invoices i WHERE i.id=p_invoice_id
      AND i.agency_id=p_agency_id AND i.carrier_id=v_carrier FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE='P0002', MESSAGE='Invoice not found';
    END IF;
    IF v_invoice.status IS DISTINCT FROM 'draft' THEN
        RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Only draft invoices may be issued';
    END IF;
    IF v_invoice.invoice_number IS NOT NULL OR v_invoice.issued_at IS NOT NULL
       OR v_invoice.period_start IS NULL OR v_invoice.period_end IS NULL
       OR v_invoice.period_end<>v_invoice.period_start+6
       OR v_invoice.total_gross_cents IS NULL OR v_invoice.total_gross_cents<0
       OR v_invoice.fee_cents IS NULL OR v_invoice.fee_cents<0
       OR v_invoice.fee_type IS NULL OR v_invoice.fee_type NOT IN ('percentage','flat')
       OR v_invoice.fee_bps IS NULL OR v_invoice.fee_bps NOT BETWEEN 0 AND 10000
       OR v_invoice.weekly_fee_cents IS NULL OR v_invoice.weekly_fee_cents<0 THEN
        RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Draft invoice integrity check failed';
    END IF;
    IF EXISTS (SELECT 1 FROM public.invoices i WHERE i.agency_id=p_agency_id
          AND i.carrier_id=v_carrier AND i.id<>p_invoice_id AND i.status<>'void'
          AND i.period_start<=v_invoice.period_end AND i.period_end>=v_invoice.period_start) THEN
        RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='An active invoice overlaps this billing period';
    END IF;

    -- Lock all lines, including unexpected voided lines, and reject incomplete data.
    PERFORM 1 FROM public.invoice_lines il WHERE il.invoice_id=p_invoice_id ORDER BY il.id FOR UPDATE;
    -- Lock referenced loads before eligibility checks; existing POD operations must honor their locks.
    PERFORM 1 FROM public.loads l WHERE l.agency_id=p_agency_id AND l.carrier_id=v_carrier
       AND l.id IN (SELECT il.load_id FROM public.invoice_lines il WHERE il.invoice_id=p_invoice_id)
       ORDER BY l.id FOR SHARE;
    IF EXISTS (SELECT 1 FROM public.invoice_lines il WHERE il.invoice_id=p_invoice_id
               AND il.load_id IS NOT NULL GROUP BY il.load_id HAVING count(*)>1) THEN
        RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Duplicate load in draft invoice';
    END IF;
    FOR v_line IN SELECT il.* FROM public.invoice_lines il WHERE il.invoice_id=p_invoice_id ORDER BY il.id LOOP
        v_count := v_count+1;
        IF v_count>1000 OR v_line.agency_id IS DISTINCT FROM p_agency_id
           OR v_line.carrier_id IS DISTINCT FROM v_carrier OR v_line.voided_at IS NOT NULL
           OR v_line.gross_cents IS NULL OR v_line.gross_cents<0
           OR v_line.fee_cents IS NULL OR v_line.fee_cents<0
           OR v_line.fee_bps IS NULL OR v_line.description IS NULL
           OR char_length(v_line.description)>1000 THEN
            RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Draft invoice line integrity check failed';
        END IF;
        IF v_invoice.fee_type='percentage' THEN
            IF v_line.line_type IS DISTINCT FROM 'load_fee' OR v_line.load_id IS NULL
               OR v_line.fee_bps<>v_invoice.fee_bps
               OR v_line.fee_cents<>round(v_line.gross_cents::numeric*v_invoice.fee_bps/10000) THEN
                RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Invalid saved percentage fee';
            END IF;
            SELECT l.* INTO v_load FROM public.loads l WHERE l.id=v_line.load_id
                AND l.agency_id=p_agency_id AND l.carrier_id=v_carrier;
            IF NOT FOUND OR v_load.delivery_date IS NULL
               OR v_load.delivery_date NOT BETWEEN v_invoice.period_start AND v_invoice.period_end
               OR v_load.gross_cents IS DISTINCT FROM v_line.gross_cents THEN
                RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Load changed since draft creation';
            END IF;
            IF NOT coalesce(dispatchly_private.load_has_verified_pod(p_agency_id,v_carrier,v_line.load_id),false) THEN
                RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Trusted verified POD required for issuance';
            END IF;
            IF EXISTS (SELECT 1 FROM public.invoice_lines other
                JOIN public.invoices i ON i.id=other.invoice_id AND i.agency_id=other.agency_id AND i.carrier_id=other.carrier_id
                WHERE other.agency_id=p_agency_id AND other.carrier_id=v_carrier
                  AND other.load_id=v_line.load_id AND other.invoice_id<>p_invoice_id
                  AND other.voided_at IS NULL AND i.status<>'void') THEN
                RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Load already billed on another active invoice';
            END IF;
        ELSE
            IF v_line.line_type IS DISTINCT FROM 'weekly_flat' OR v_line.load_id IS NOT NULL
               OR v_line.gross_cents<>0 OR v_line.fee_bps<>0
               OR v_line.fee_cents<>v_invoice.weekly_fee_cents THEN
                RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Invalid saved flat weekly fee';
            END IF;
        END IF;
        v_gross := v_gross+v_line.gross_cents;
        v_fee := v_fee+v_line.fee_cents;
    END LOOP;
    IF v_count=0 OR v_gross<>v_invoice.total_gross_cents OR v_fee<>v_invoice.fee_cents
       OR (v_invoice.fee_type='percentage' AND v_invoice.weekly_fee_cents<>0)
       OR (v_invoice.fee_type='flat' AND (v_count<>1 OR v_invoice.fee_bps<>0
           OR v_gross<>0 OR v_fee<>v_invoice.weekly_fee_cents)) THEN
        RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Saved invoice totals do not reconcile';
    END IF;
    -- No new numbers until validation succeeds. Counter row serializes agencies/year.
    v_time := clock_timestamp();
    v_date := (v_time AT TIME ZONE 'UTC')::date;
    v_year := extract(year FROM v_date)::integer;
    INSERT INTO dispatchly_private.b56_invoice_counters (agency_id,issue_year,last_number)
      VALUES (p_agency_id,v_year,0) ON CONFLICT (agency_id,issue_year) DO NOTHING;
    UPDATE dispatchly_private.b56_invoice_counters c SET last_number=c.last_number+1
       WHERE c.agency_id=p_agency_id AND c.issue_year=v_year AND c.last_number<999999
       RETURNING c.last_number INTO v_next;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Annual invoice number limit reached';
    END IF;
    v_number := 'INV-'||lpad(v_year::text,4,'0')||'-'||lpad(v_next::text,6,'0');
    UPDATE public.invoices i SET status='issued', invoice_number=v_number,
          issued_at=v_time, issued_date=v_date
       WHERE i.id=p_invoice_id AND i.agency_id=p_agency_id AND i.status='draft'
       RETURNING i.* INTO v_invoice;
    IF NOT FOUND OR v_invoice.status IS DISTINCT FROM 'issued'
       OR v_invoice.invoice_number IS DISTINCT FROM v_number
       OR v_invoice.issued_date IS DISTINCT FROM v_date OR v_invoice.issued_at IS DISTINCT FROM v_time
       OR v_invoice.total_gross_cents IS DISTINCT FROM v_gross OR v_invoice.fee_cents IS DISTINCT FROM v_fee THEN
        RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Invoice issuance update failed integrity checks';
    END IF;
    INSERT INTO dispatchly_private.b56_issuance_events
      (invoice_id,agency_id,carrier_id,invoice_number,issued_by,issued_at,issued_date,total_gross_cents,fee_cents)
      VALUES (p_invoice_id,p_agency_id,v_carrier,v_number,v_actor,v_time,v_date,v_gross::bigint,v_fee::bigint);
    RETURN jsonb_build_object('id',p_invoice_id,'agency_id',p_agency_id,'carrier_id',v_carrier,
        'invoice_number',v_number,'status','issued','issued_at',v_time,'issued_date',v_date,
        'fee_cents',v_fee::bigint,'total_gross_cents',v_gross::bigint);
END;
$rpc$;
REVOKE ALL ON FUNCTION public.dispatchly_issue_invoice(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.dispatchly_issue_invoice(uuid,uuid) TO authenticated;

-- Freeze B56-issued financial records. B6 must define controlled payment/void
-- transitions and any line-void metadata changes. Legacy records remain untouched.
CREATE FUNCTION dispatchly_private.b56_guard_issued_header()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $guard$
BEGIN
    IF EXISTS (SELECT 1 FROM dispatchly_private.b56_issuance_events e WHERE e.invoice_id=OLD.id) THEN
        IF TG_OP='DELETE' THEN
            RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Issued invoice cannot be deleted';
        END IF;
        IF ROW(NEW.id,NEW.agency_id,NEW.carrier_id,NEW.invoice_number,NEW.status,
               NEW.issued_at,NEW.issued_date,NEW.period_start,NEW.period_end,NEW.fee_type,
               NEW.fee_bps,NEW.weekly_fee_cents,NEW.total_gross_cents,NEW.fee_cents)
           IS DISTINCT FROM
           ROW(OLD.id,OLD.agency_id,OLD.carrier_id,OLD.invoice_number,OLD.status,
               OLD.issued_at,OLD.issued_date,OLD.period_start,OLD.period_end,OLD.fee_type,
               OLD.fee_bps,OLD.weekly_fee_cents,OLD.total_gross_cents,OLD.fee_cents) THEN
            RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Issued invoice is locked; controlled lifecycle operations pending';
        END IF;
    END IF;
    IF TG_OP='DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END;
$guard$;
CREATE FUNCTION dispatchly_private.b56_guard_issued_lines()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $guard$
DECLARE old_id uuid; new_id uuid;
BEGIN
    IF TG_OP<>'INSERT' THEN old_id:=OLD.invoice_id; END IF;
    IF TG_OP<>'DELETE' THEN new_id:=NEW.invoice_id; END IF;
    -- Lock the same parent row as issuance, so a line write cannot slip past
    -- issuance's checks; recheck event after acquiring the lock.
    PERFORM 1 FROM public.invoices i WHERE i.id=old_id OR i.id=new_id ORDER BY i.id FOR UPDATE;
    IF EXISTS (SELECT 1 FROM dispatchly_private.b56_issuance_events e
               WHERE e.invoice_id=old_id OR e.invoice_id=new_id) THEN
        RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='Issued invoice lines are locked';
    END IF;
    IF TG_OP='DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END;
$guard$;
REVOKE ALL ON FUNCTION dispatchly_private.b56_guard_issued_header(), dispatchly_private.b56_guard_issued_lines()
FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER b56_guard_issued_header BEFORE UPDATE OR DELETE ON public.invoices
FOR EACH ROW EXECUTE FUNCTION dispatchly_private.b56_guard_issued_header();
CREATE TRIGGER b56_guard_issued_lines BEFORE INSERT OR UPDATE OR DELETE ON public.invoice_lines
FOR EACH ROW EXECUTE FUNCTION dispatchly_private.b56_guard_issued_lines();

NOTIFY pgrst, 'reload schema';
COMMIT;
