-- Dispatchly TMS: safe removal of an erroneous, unused carrier.
-- Apply in DEVELOPMENT after final release migrations. No existing rows are changed.
BEGIN;
DO $$
DECLARE t text;
BEGIN
 IF to_regprocedure('dispatchly_private.has_role(uuid,text[])') IS NULL
 OR to_regprocedure('dispatchly_private.can_access_carrier(uuid,uuid)') IS NULL THEN
  RAISE EXCEPTION 'Carrier deletion prerequisites missing';
 END IF;
 FOREACH t IN ARRAY ARRAY['carriers','agency_carriers','dispatcher_assignments','loads','invoices','documents','trucks','drivers'] LOOP
  IF to_regclass('public.'||t) IS NULL THEN RAISE EXCEPTION 'Missing carrier dependency table: %',t; END IF;
 END LOOP;
 -- Do not allow destructive cascades from either carrier table.
 IF EXISTS (SELECT 1 FROM pg_constraint WHERE contype='f'
 AND confrelid IN ('public.carriers'::regclass,'public.agency_carriers'::regclass)
 AND confdeltype NOT IN ('a','r')) THEN RAISE EXCEPTION 'Unexpected cascading carrier foreign key; review before installation'; END IF;
 -- The composite foreign keys also protect against concurrent creation of dependent records.
 FOREACH t IN ARRAY ARRAY['dispatcher_assignments','loads','invoices','documents','trucks','drivers'] LOOP
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE contype='f' AND convalidated
   AND conrelid=to_regclass('public.'||t) AND confrelid='public.agency_carriers'::regclass
   AND pg_get_constraintdef(oid) LIKE 'FOREIGN KEY (agency_id, carrier_id) REFERENCES%') THEN
   RAISE EXCEPTION 'Missing validated agency-carrier foreign key: %',t;
  END IF;
 END LOOP;
 IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE contype='f' AND convalidated
 AND conrelid='public.agency_carriers'::regclass AND confrelid='public.carriers'::regclass
 AND pg_get_constraintdef(oid) LIKE 'FOREIGN KEY (carrier_id) REFERENCES%') THEN
  RAISE EXCEPTION 'Missing validated global carrier foreign key';
 END IF;
 IF has_table_privilege('authenticated','public.carriers','DELETE') OR has_table_privilege('authenticated','public.agency_carriers','DELETE')
 OR has_table_privilege('anon','public.carriers','DELETE') OR has_table_privilege('anon','public.agency_carriers','DELETE') THEN
  RAISE EXCEPTION 'Unsafe direct carrier deletion grants';
 END IF;
END $$;
CREATE TABLE dispatchly_private.carrier_removal_events (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 agency_id uuid NOT NULL,
 carrier_id uuid NOT NULL,
 actor_id uuid NOT NULL,
 removed_at timestamptz NOT NULL DEFAULT now(),
 global_identity_removed boolean NOT NULL
);
ALTER TABLE dispatchly_private.carrier_removal_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON dispatchly_private.carrier_removal_events FROM PUBLIC,anon,authenticated;
CREATE FUNCTION public.dispatchly_delete_unused_carrier(p_agency_id uuid,p_carrier_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE removed_global boolean := false;
BEGIN
 IF auth.uid() IS NULL OR NOT coalesce(dispatchly_private.has_role(p_agency_id,ARRAY['owner','manager']::text[]),false) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Carrier deletion permission denied';
 END IF;
 -- Same lock as B2 draft creation; prevents new FK children until commit.
 PERFORM 1 FROM public.agency_carriers WHERE agency_id=p_agency_id AND carrier_id=p_carrier_id FOR UPDATE;
 IF NOT FOUND OR NOT coalesce(dispatchly_private.can_access_carrier(p_agency_id,p_carrier_id),false) THEN
  RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Carrier relationship unavailable';
 END IF;
 -- Recheck authorization after waiting for the relationship lock.
 IF NOT coalesce(dispatchly_private.has_role(p_agency_id,ARRAY['owner','manager']::text[]),false) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Carrier deletion permission denied';
 END IF;
 -- Never cascade away financial, operational or access history.
 IF EXISTS (SELECT 1 FROM public.loads WHERE agency_id=p_agency_id AND carrier_id=p_carrier_id)
 OR EXISTS (SELECT 1 FROM public.invoices WHERE agency_id=p_agency_id AND carrier_id=p_carrier_id)
 OR EXISTS (SELECT 1 FROM public.documents WHERE agency_id=p_agency_id AND carrier_id=p_carrier_id)
 OR EXISTS (SELECT 1 FROM public.trucks WHERE agency_id=p_agency_id AND carrier_id=p_carrier_id)
 OR EXISTS (SELECT 1 FROM public.drivers WHERE agency_id=p_agency_id AND carrier_id=p_carrier_id)
 OR EXISTS (SELECT 1 FROM public.dispatcher_assignments WHERE agency_id=p_agency_id AND carrier_id=p_carrier_id) THEN
  RAISE EXCEPTION USING ERRCODE='23503',MESSAGE='Carrier has linked records and cannot be deleted';
 END IF;
 -- Lock global identity before removing the relationship. Other agencies retain their own records.
 PERFORM 1 FROM public.carriers WHERE id=p_carrier_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0002',MESSAGE='Carrier relationship unavailable'; END IF;
 DELETE FROM public.agency_carriers WHERE agency_id=p_agency_id AND carrier_id=p_carrier_id;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Carrier removal did not complete'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.agency_carriers WHERE carrier_id=p_carrier_id) THEN
  DELETE FROM public.carriers WHERE id=p_carrier_id;
  IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='P0001',MESSAGE='Carrier identity removal did not complete'; END IF;
  removed_global := true;
 END IF;
 INSERT INTO dispatchly_private.carrier_removal_events(agency_id,carrier_id,actor_id,global_identity_removed)
 VALUES(p_agency_id,p_carrier_id,auth.uid(),removed_global);
 RETURN p_carrier_id;
END $$;
REVOKE ALL ON FUNCTION public.dispatchly_delete_unused_carrier(uuid,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.dispatchly_delete_unused_carrier(uuid,uuid) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
