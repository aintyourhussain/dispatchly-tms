
-- Dispatchly TMS — Task 6C.3E-E2B
-- POD finalization, review, audit and billing checks
-- SUPABASE DEVELOPMENT ONLY

BEGIN;

-- ==================================================
-- 1. Confirm earlier migrations are installed
-- ==================================================

DO $$
BEGIN
    IF to_regprocedure(
        'public.dispatchly_reserve_pod_upload(uuid,uuid,text,text,bigint)'
    ) IS NULL THEN
        RAISE EXCEPTION 'E2A reservation RPC missing';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM storage.buckets
        WHERE id = 'dispatchly-documents'
          AND public = false
    ) THEN
        RAISE EXCEPTION 'Private POD bucket missing';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'load_events'
          AND column_name = 'actor_id'
    ) THEN
        RAISE EXCEPTION 'D4 audit migration missing';
    END IF;
END;
$$;


-- ==================================================
-- 2. Complete an existing POD upload
-- ==================================================

CREATE OR REPLACE FUNCTION
public.dispatchly_complete_pod_upload(
    p_agency_id uuid,
    p_load_id uuid,
    p_document_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_carrier_id uuid;
    v_load_status text;
    v_pod_status text;
    v_doc public.documents%ROWTYPE;
    v_metadata jsonb;
    v_size_text text;
    v_mime_type text;
BEGIN
    IF auth.uid() IS NULL
       OR NOT COALESCE(
           dispatchly_private.has_role(
               p_agency_id,
               ARRAY['owner','manager','dispatcher']::text[]
           ), false
       )
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'POD completion permission denied';
    END IF;

    -- Always lock load before document.
    SELECT carrier_id, status, pod_status
    INTO v_carrier_id, v_load_status, v_pod_status
    FROM public.loads
    WHERE id = p_load_id
      AND agency_id = p_agency_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Load not found';
    END IF;

    IF NOT COALESCE(
        dispatchly_private.can_access_carrier(
            p_agency_id, v_carrier_id
        ), false
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Carrier access denied';
    END IF;

    IF v_load_status <> 'delivered'
       OR v_pod_status = 'verified' THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Load not eligible for POD completion';
    END IF;

    SELECT *
    INTO v_doc
    FROM public.documents
    WHERE id = p_document_id
      AND agency_id = p_agency_id
      AND carrier_id = v_carrier_id
      AND load_id = p_load_id
      AND kind = 'pod'
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'POD reservation not found';
    END IF;

    IF v_doc.pod_state <> 'reserved'
       OR v_doc.uploaded_by IS DISTINCT FROM auth.uid()
       OR v_doc.reservation_expires_at <= pg_catalog.now()
    THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'POD reservation invalid or expired';
    END IF;

    -- Read Storage metadata only.
    -- Never insert or update storage.objects using SQL.
    SELECT metadata
    INTO v_metadata
    FROM storage.objects
    WHERE bucket_id = v_doc.bucket_id
      AND name = v_doc.object_path;

    IF NOT FOUND OR v_metadata IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'POD file has not been uploaded';
    END IF;

    v_size_text := v_metadata->>'size';
    v_mime_type := v_metadata->>'mimetype';

    IF v_size_text IS NULL
       OR v_size_text !~ '^[0-9]{1,12}$' THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Invalid stored file size';
    END IF;

    IF v_size_text::numeric <> v_doc.expected_size_bytes
       OR v_mime_type IS DISTINCT FROM v_doc.mime_type
    THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Stored POD metadata does not match';
    END IF;

    -- Atomically mark document and load as uploaded.
    UPDATE public.documents
    SET pod_state = 'uploaded',
        upload_confirmed_at = pg_catalog.now()
    WHERE id = p_document_id;

    UPDATE public.loads
    SET pod_status = 'uploaded'
    WHERE id = p_load_id
      AND agency_id = p_agency_id;

    INSERT INTO public.load_events (
        agency_id, carrier_id, load_id,
        event_type, note, actor_id
    )
    VALUES (
        p_agency_id, v_carrier_id, p_load_id,
        'pod_uploaded',
        'POD upload completed',
        auth.uid()
    );

    RETURN p_document_id;
END;
$$;


-- ==================================================
-- 3. Shared, internally authorized review operation
-- ==================================================

CREATE OR REPLACE FUNCTION
dispatchly_private.review_pod(
    p_agency_id uuid,
    p_load_id uuid,
    p_document_id uuid,
    p_decision text,
    p_reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_carrier_id uuid;
    v_load_status text;
    v_pod_status text;
    v_doc public.documents%ROWTYPE;
    v_reason text := NULLIF(btrim(p_reason), '');
BEGIN
    IF auth.uid() IS NULL
       OR NOT COALESCE(
           dispatchly_private.has_role(
               p_agency_id,
               ARRAY['owner','manager']::text[]
           ), false
       )
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'POD review permission denied';
    END IF;

    IF p_decision NOT IN ('verified', 'rejected')
       OR p_decision IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Invalid POD review decision';
    END IF;

    IF p_decision = 'rejected'
       AND (
           v_reason IS NULL
           OR length(v_reason) < 5
           OR length(v_reason) > 500
       ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Rejection reason must be 5-500 characters';
    END IF;

    SELECT carrier_id, status, pod_status
    INTO v_carrier_id, v_load_status, v_pod_status
    FROM public.loads
    WHERE id = p_load_id
      AND agency_id = p_agency_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Load not found';
    END IF;

    IF NOT COALESCE(
        dispatchly_private.can_access_carrier(
            p_agency_id, v_carrier_id
        ), false
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Carrier access denied';
    END IF;

    IF v_load_status <> 'delivered'
       OR v_pod_status <> 'uploaded' THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Load is not awaiting POD review';
    END IF;

    SELECT *
    INTO v_doc
    FROM public.documents
    WHERE id = p_document_id
      AND agency_id = p_agency_id
      AND carrier_id = v_carrier_id
      AND load_id = p_load_id
      AND kind = 'pod'
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'POD document not found';
    END IF;

    IF v_doc.pod_state <> 'uploaded'
       OR v_doc.upload_confirmed_at IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'POD is not awaiting review';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM storage.objects o
        WHERE o.bucket_id = v_doc.bucket_id
          AND o.name = v_doc.object_path
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'POD storage object missing';
    END IF;

    IF p_decision = 'verified' THEN
        UPDATE public.documents
        SET pod_state = 'verified',
            verified_at = pg_catalog.now(),
            reviewed_by = auth.uid(),
            reviewed_at = pg_catalog.now(),
            rejection_reason = NULL
        WHERE id = p_document_id;

        UPDATE public.loads
        SET pod_status = 'verified'
        WHERE id = p_load_id
          AND agency_id = p_agency_id;

        INSERT INTO public.load_events (
            agency_id, carrier_id, load_id,
            event_type, note, actor_id
        )
        VALUES (
            p_agency_id, v_carrier_id, p_load_id,
            'pod_verified',
            'POD approved by authorized reviewer',
            auth.uid()
        );

    ELSE
        -- Avoid changing financial history.
        IF EXISTS (
            SELECT 1 FROM public.invoice_lines
            WHERE agency_id = p_agency_id
              AND carrier_id = v_carrier_id
              AND load_id = p_load_id
        ) THEN
            RAISE EXCEPTION USING
                ERRCODE = 'P0001',
                MESSAGE = 'Cannot reject POD for invoiced load';
        END IF;

        UPDATE public.documents
        SET pod_state = 'rejected',
            verified_at = NULL,
            reviewed_by = auth.uid(),
            reviewed_at = pg_catalog.now(),
            rejection_reason = v_reason
        WHERE id = p_document_id;

        UPDATE public.loads
        SET pod_status = 'pending'
        WHERE id = p_load_id
          AND agency_id = p_agency_id;

        INSERT INTO public.load_events (
            agency_id, carrier_id, load_id,
            event_type, note, actor_id
        )
        VALUES (
            p_agency_id, v_carrier_id, p_load_id,
            'pod_rejected', v_reason, auth.uid()
        );
    END IF;

    RETURN p_document_id;
END;
$$;


-- ==================================================
-- 4. Public Verify and Reject RPCs
-- ==================================================

CREATE OR REPLACE FUNCTION
public.dispatchly_verify_pod(
    p_agency_id uuid,
    p_load_id uuid,
    p_document_id uuid
)
RETURNS uuid
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT dispatchly_private.review_pod(
        p_agency_id,
        p_load_id,
        p_document_id,
        'verified',
        NULL
    );
$$;

CREATE OR REPLACE FUNCTION
public.dispatchly_reject_pod(
    p_agency_id uuid,
    p_load_id uuid,
    p_document_id uuid,
    p_reason text
)
RETURNS uuid
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT dispatchly_private.review_pod(
        p_agency_id,
        p_load_id,
        p_document_id,
        'rejected',
        p_reason
    );
$$;


-- ==================================================
-- 5. Internal verified-POD eligibility check
-- ==================================================

CREATE OR REPLACE FUNCTION
dispatchly_private.load_has_verified_pod(
    p_agency_id uuid,
    p_carrier_id uuid,
    p_load_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.loads l
        JOIN public.documents d
          ON d.agency_id = l.agency_id
         AND d.carrier_id = l.carrier_id
         AND d.load_id = l.id
        JOIN storage.objects o
          ON o.bucket_id = d.bucket_id
         AND o.name = d.object_path
        WHERE l.id = p_load_id
          AND l.agency_id = p_agency_id
          AND l.carrier_id = p_carrier_id
          AND l.status = 'delivered'
          AND l.pod_status = 'verified'
          AND d.kind = 'pod'
          AND d.pod_state = 'verified'
          AND d.verified_at IS NOT NULL
          AND d.upload_confirmed_at IS NOT NULL
    );
$$;


-- ==================================================
-- 6. Guard load-linked invoice lines
-- ==================================================

CREATE OR REPLACE FUNCTION
dispatchly_private.guard_pod_invoice_line()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    -- Standalone weekly fees and other unlinked
    -- invoice lines are not subject to load POD rules.
    -- Voiding an existing line remains permitted.
    IF NEW.load_id IS NULL
       OR NEW.voided_at IS NOT NULL THEN
        RETURN NEW;
    END IF;

    -- Lock the referenced load against concurrent
    -- status or POD changes.
    PERFORM 1
    FROM public.loads l
    WHERE l.id = NEW.load_id
      AND l.agency_id = NEW.agency_id
      AND l.carrier_id = NEW.carrier_id
    FOR SHARE;

    IF NOT FOUND
       OR NOT dispatchly_private.load_has_verified_pod(
           NEW.agency_id,
           NEW.carrier_id,
           NEW.load_id
       )
    THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Delivered load with verified POD required for billing';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS
    invoice_lines_6c3ee_require_pod
ON public.invoice_lines;

CREATE TRIGGER invoice_lines_6c3ee_require_pod
BEFORE INSERT OR UPDATE OF
    agency_id, carrier_id, load_id,
    line_type, voided_at, invoice_id
ON public.invoice_lines
FOR EACH ROW
EXECUTE FUNCTION
    dispatchly_private.guard_pod_invoice_line();


-- ==================================================
-- 7. Guard invoice issuance and payment
-- ==================================================

CREATE OR REPLACE FUNCTION
dispatchly_private.guard_invoice_pod_issuance()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NEW.status NOT IN ('issued', 'paid') THEN
        RETURN NEW;
    END IF;

    -- A weekly-flat invoice with no linked loads
    -- is intentionally unaffected.
    IF EXISTS (
        SELECT 1
        FROM public.invoice_lines il
        WHERE il.invoice_id = NEW.id
          AND il.agency_id = NEW.agency_id
          AND il.carrier_id = NEW.carrier_id
          AND il.load_id IS NOT NULL
          AND il.voided_at IS NULL
          AND NOT dispatchly_private.load_has_verified_pod(
              il.agency_id,
              il.carrier_id,
              il.load_id
          )
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0001',
            MESSAGE = 'Cannot issue invoice: unverified POD';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS
    invoices_6c3ee_guard_pod_issuance
ON public.invoices;

CREATE TRIGGER invoices_6c3ee_guard_pod_issuance
BEFORE INSERT OR UPDATE OF status
ON public.invoices
FOR EACH ROW
EXECUTE FUNCTION
    dispatchly_private.guard_invoice_pod_issuance();


-- ==================================================
-- 8. Restrict RPC execution
-- ==================================================

REVOKE ALL ON FUNCTION
    public.dispatchly_complete_pod_upload(
        uuid,uuid,uuid
    )
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION
    public.dispatchly_verify_pod(uuid,uuid,uuid)
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION
    public.dispatchly_reject_pod(uuid,uuid,uuid,text)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_complete_pod_upload(
        uuid,uuid,uuid
    )
TO authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_verify_pod(uuid,uuid,uuid)
TO authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_reject_pod(uuid,uuid,uuid,text)
TO authenticated;

-- Internal helpers must never be exposed
-- as directly callable public RPCs.
REVOKE ALL ON FUNCTION
    dispatchly_private.review_pod(
        uuid,uuid,uuid,text,text
    )
FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION
    dispatchly_private.load_has_verified_pod(
        uuid,uuid,uuid
    )
FROM PUBLIC, anon, authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
