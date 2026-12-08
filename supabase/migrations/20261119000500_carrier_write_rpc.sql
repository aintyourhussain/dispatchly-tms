
-- DISPATCHLY TMS — TASK 6C.3A
-- Secure carrier creation and agency-specific fee edits.
-- Apply ONLY to the isolated development project.

BEGIN;

-- Require the existing authorization helper.
DO $$
BEGIN
  IF to_regprocedure(
    'dispatchly_private.has_role(uuid,text[])'
  ) IS NULL THEN
    RAISE EXCEPTION
      'Task 5D authorization migration is missing';
  END IF;

  IF to_regclass('public.carriers') IS NULL
     OR to_regclass('public.agency_carriers') IS NULL THEN
    RAISE EXCEPTION
      'Carrier schema is missing';
  END IF;
END;
$$;

-- =================================================
-- CREATE A NEW CARRIER WITH AN AGENCY RELATIONSHIP
-- =================================================

CREATE FUNCTION public.dispatchly_create_carrier(
  p_agency_id uuid,
  p_legal_name text,
  p_usdot text,
  p_mc text,
  p_fee_type text,
  p_fee_bps integer,
  p_weekly_fee_cents bigint
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_carrier_id uuid;
BEGIN
  -- Never rely only on FastAPI for authorization.
  IF (SELECT auth.uid()) IS NULL
     OR NOT COALESCE(
       dispatchly_private.has_role(
         p_agency_id,
         ARRAY['owner', 'manager']::text[]
       ),
       FALSE
     ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Agency carrier-write permission denied';
  END IF;

  -- Validate legal identity.
  IF p_legal_name IS NULL
     OR length(btrim(p_legal_name)) NOT BETWEEN 2 AND 160
  THEN
    RAISE EXCEPTION USING
      ERRCODE = '22023',
      MESSAGE = 'Invalid carrier legal name';
  END IF;

  IF length(COALESCE(p_usdot, '')) > 25
     OR length(COALESCE(p_mc, '')) > 25
  THEN
    RAISE EXCEPTION USING
      ERRCODE = '22023',
      MESSAGE = 'Invalid carrier identifier length';
  END IF;

  -- Percentage is measured in basis points.
  -- 700 basis points = 7 percent.
  IF NOT (
    (
      p_fee_type = 'percentage'
      AND p_fee_bps BETWEEN 1 AND 2500
      AND p_weekly_fee_cents = 0
    )
    OR
    (
      p_fee_type = 'flat'
      AND p_fee_bps = 0
      AND p_weekly_fee_cents BETWEEN 1 AND 10000000
    )
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '22023',
      MESSAGE = 'Invalid carrier fee configuration';
  END IF;

  -- Global legal identity.
  INSERT INTO public.carriers (
    id,
    legal_name,
    usdot,
    mc
  )
  VALUES (
    gen_random_uuid(),
    btrim(p_legal_name),
    NULLIF(btrim(p_usdot), ''),
    NULLIF(btrim(p_mc), '')
  )
  RETURNING id INTO v_carrier_id;

  -- Agency-specific relationship and pricing.
  INSERT INTO public.agency_carriers (
    agency_id,
    carrier_id,
    fee_type,
    fee_bps,
    weekly_fee_cents
  )
  VALUES (
    p_agency_id,
    v_carrier_id,
    p_fee_type,
    p_fee_bps,
    p_weekly_fee_cents
  );

  RETURN v_carrier_id;
END;
$$;

-- =================================================
-- UPDATE ONLY THE AGENCY'S DISPATCH FEE AGREEMENT
-- =================================================

CREATE FUNCTION public.dispatchly_update_carrier_terms(
  p_agency_id uuid,
  p_carrier_id uuid,
  p_fee_type text,
  p_fee_bps integer,
  p_weekly_fee_cents bigint
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF (SELECT auth.uid()) IS NULL
     OR NOT COALESCE(
       dispatchly_private.has_role(
         p_agency_id,
         ARRAY['owner', 'manager']::text[]
       ),
       FALSE
     ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Agency carrier-write permission denied';
  END IF;

  IF NOT (
    (
      p_fee_type = 'percentage'
      AND p_fee_bps BETWEEN 1 AND 2500
      AND p_weekly_fee_cents = 0
    )
    OR
    (
      p_fee_type = 'flat'
      AND p_fee_bps = 0
      AND p_weekly_fee_cents BETWEEN 1 AND 10000000
    )
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '22023',
      MESSAGE = 'Invalid carrier fee configuration';
  END IF;

  UPDATE public.agency_carriers
  SET
    fee_type = p_fee_type,
    fee_bps = p_fee_bps,
    weekly_fee_cents = p_weekly_fee_cents
  WHERE agency_id = p_agency_id
    AND carrier_id = p_carrier_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0002',
      MESSAGE = 'Carrier relationship unavailable';
  END IF;

  RETURN p_carrier_id;
END;
$$;

-- No anonymous or PUBLIC function execution.
REVOKE ALL ON FUNCTION
  public.dispatchly_create_carrier(
    uuid, text, text, text, text, integer, bigint
  )
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION
  public.dispatchly_update_carrier_terms(
    uuid, uuid, text, integer, bigint
  )
FROM PUBLIC, anon, authenticated;

-- Only authenticated users may attempt the RPC.
-- Each function independently checks agency membership.
GRANT EXECUTE ON FUNCTION
  public.dispatchly_create_carrier(
    uuid, text, text, text, text, integer, bigint
  )
TO authenticated;

GRANT EXECUTE ON FUNCTION
  public.dispatchly_update_carrier_terms(
    uuid, uuid, text, integer, bigint
  )
TO authenticated;

-- Keep direct client table writes disabled.
REVOKE INSERT, UPDATE, DELETE ON
  public.carriers,
  public.agency_carriers
FROM PUBLIC, anon, authenticated;

COMMIT;
